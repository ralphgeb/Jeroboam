// Jero's shared wine-price list: one small Cloudflare Worker with a D1 database.
// The app asks it for a price before searching anywhere else, and sends back every price it had to find itself,
// so the list grows with every lookup anyone makes. Only the wine's name, producer, vintage and price are stored:
// no photos, no accounts, nothing about the person.
//
//   GET  /price?key=<key>    -> 200 {"usd":..,"low":..,"high":..,"source":..,"shops":..} or 404
//   POST /price              -> {"key","name","producer","vintage","usd","low","high","source"}  (adds or improves)
//   POST /claude             -> the app's calls to Claude (Anthropic Messages API), forwarded with the ANTHROPIC_API_KEY secret
//   GET  /claude/ping        -> {"ok": true, "key": true|false}: is the proxy set up? (costs nothing)
//   POST /gemini {"prompt","image","model"} -> Gemini with Google Search (secret GEMINI_API_KEY): the app reads new labels with it
//   GET  /gemini/ping        -> {"ok": true, "key": true|false}
//   POST /vision {"image": base64 jpeg} -> Google Cloud Vision web detection (secret GOOGLE_VISION_KEY): page titles, urls, entities
//   GET  /vision/ping        -> {"ok": true, "key": true|false}
//   POST /lens {"image": base64 jpeg, at most ~480 KB} -> Google Lens through SerpApi (secret SERPAPI_KEY): the pages that show
//                            this bottle (title, source, link). Only for labels nothing else could name. Caps: LENS_DAILY_CALLS
//                            (all phones, default 150) and LENS_DEVICE_DAILY (per phone, default 5).
//   GET  /lens/ping          -> {"ok": true, "key": true|false}
//   POST /search {"q"}       -> Brave web search (secret BRAVE_API_KEY): top results (title, url, description); answers are kept 30 days per query and shared
//   GET  /search/ping        -> {"ok": true, "key": true|false}
//
// All of them need the header  x-jero-key: <API_KEY secret>.

const RANK = { "Wine-Searcher": 3, "CellarTracker": 3, "Shop": 2, "Estimate": 1 };
const rankOf = (s) => (s.startsWith("Average of") || s === "Shop price" ? RANK.Shop : (RANK[s] ?? 1));
const json = (obj, status = 200) => new Response(JSON.stringify(obj), { status, headers: { "content-type": "application/json" } });
const clean = (v, n = 120) => String(v ?? "").slice(0, n);

// ---- Claude proxy
// The Anthropic key lives only here (secret ANTHROPIC_API_KEY), never in the app. Only Jero-shaped requests go through:
// always Claude Haiku, short answers, at most two web searches (and only wine-price sites when the app names domains),
// and a daily spending cap per phone (DEVICE_DAILY_USD, default 0.2; TESTFLIGHT_DEVICE_DAILY_USD, default 0.5, for builds that send x-jero-tf) and for everyone together (GLOBAL_DAILY_USD, default 5).
const MODEL = "claude-haiku-5-5";
const PRICE_SITES = ["wine-searcher.com", "cellartracker.com"];
const SEARCH_USD = 0.01;
const day = () => new Date().toISOString().slice(0, 10);
const claudeError = (message, status, type = "proxy") => json({ type: "error", error: { type, message } }, status);

function shape(b) {
  if (!b || !Array.isArray(b.messages) || b.messages.length === 0 || b.messages.length > 4) return null;
  if (b.messages.some((m) => !m || (m.role !== "user" && m.role !== "assistant"))) return null;
  // at least 800 tokens: Jero's answers are short JSON, but a cut-off answer is paid for and useless
  const out = { model: MODEL, max_tokens: Math.max(800, Math.min(Number(b.max_tokens) || 1000, 3000)), messages: b.messages };
  // thinking off unless the app asks for it: Haiku thinks by default and, after a web search, can spend the whole answer on it
  // (app builds up to 83 don't send this, so the worker sets it for them)
  out.thinking = { type: b.thinking && b.thinking.type === "adaptive" ? "adaptive" : "disabled" };
  if (typeof b.system === "string") out.system = b.system.slice(0, 8000);
  out.output_config = Object.assign({ effort: "low" }, b.output_config && typeof b.output_config === "object" ? b.output_config : {});
  // thinking can only be off at effort "high" or lower
  if (out.thinking.type === "disabled" && ["xhigh", "max"].includes(out.output_config.effort)) out.output_config.effort = "high";
  if (Array.isArray(b.tools)) {
    const t = b.tools.find((x) => x && x.type === "web_search_20250305");
    if (t) {
      const tool = { type: "web_search_20250305", name: "web_search", max_uses: Math.max(1, Math.min(Number(t.max_uses) || 1, 2)) };
      if (Array.isArray(t.allowed_domains)) tool.allowed_domains = t.allowed_domains.filter((d) => PRICE_SITES.includes(d));
      if (!tool.allowed_domains || tool.allowed_domains.length) out.tools = [tool];
    }
  }
  return out;
}

// The wines table gets readable grapes, their percentages and whether they were checked online (added Nov 2026). Done once per
// worker start: missing columns are added and older rows filled from the JSON they already hold.
let winesReady = false;
async function winesColumns(env) {
  if (winesReady) return;
  // done once ever: a small marker table remembers it (otherwise every cold start would re-read the whole wines table)
  await env.DB.prepare("CREATE TABLE IF NOT EXISTS jero_meta (k TEXT PRIMARY KEY, v TEXT)").run();
  if (await env.DB.prepare("SELECT v FROM jero_meta WHERE k = 'wines_columns_v1'").first()) { winesReady = true; return; }
  for (const col of ["grapes TEXT", "grape_percent TEXT", "checked INTEGER"]) {
    try { await env.DB.prepare(`ALTER TABLE wines ADD COLUMN ${col}`).run(); } catch (e) { /* already there */ }
  }
  await env.DB.prepare(`UPDATE wines SET
      grapes = (SELECT group_concat(value, ', ') FROM json_each(wines.json, '$.grapes')),
      grape_percent = (SELECT group_concat(value, ', ') FROM json_each(wines.json, '$.grape_percent')),
      checked = CASE WHEN json_extract(wines.json, '$.checked') = 1 OR json_extract(wines.json, '$.from_database') = 1 THEN 1 ELSE 0 END
    WHERE grapes IS NULL AND json IS NOT NULL AND json_valid(json)`).run();
  await env.DB.prepare("INSERT OR REPLACE INTO jero_meta (k, v) VALUES ('wines_columns_v1', '1')").run();
  winesReady = true;
}

/// What a wine's JSON says about its grapes, for the readable columns.
// Two copies of one wine's details: the better one (checked beats unchecked) wins field by field, and anything it leaves empty
// (fun fact, aromas, food, critics' scores, drinking window...) is kept from the other, so the next person gets everything.
function mergeWineJSON(oldText, newText, newWins) {
  let o, n;
  try { o = JSON.parse(oldText || "null"); } catch { o = null; }
  try { n = JSON.parse(newText || "null"); } catch { n = null; }
  if (!o || typeof o !== "object") return newText || oldText || null;
  if (!n || typeof n !== "object") return oldText;
  const [base, other] = newWins ? [n, o] : [o, n];
  const empty = v => v === undefined || v === null || v === "" || v === 0 || (Array.isArray(v) && v.length === 0);
  const out = { ...base };
  for (const k of Object.keys(other)) {
    if (k === "list_pick" || k === "confidence") continue;
    if (k === "grape_percent" && !empty(base.grapes)) continue;   // percents belong to the grapes they came with
    if (empty(out[k]) && !empty(other[k])) out[k] = other[k];
  }
  if (out.checked !== true && (o.checked === true || n.checked === true)) out.checked = true;
  return JSON.stringify(out).slice(0, 8000);
}

function grapeColumns(text) {
  try {
    const w = JSON.parse(text || "{}");
    const g = Array.isArray(w.grapes) ? w.grapes.map(String).filter(Boolean) : [];
    const p = Array.isArray(w.grape_percent) ? w.grape_percent.map(Number) : [];
    return { grapes: g.length ? g.join(", ").slice(0, 300) : null, percent: p.length ? p.join(", ").slice(0, 100) : null,
             checked: w.checked === true || w.from_database === true ? 1 : 0 };
  } catch { return { grapes: null, percent: null, checked: 0 }; }
}

// Starts GitHub's fingerprint check (workflow_dispatch of print-check.yml on main) at most once a minute.
async function startPrintCheck(env) {
  try {
    const now = Math.floor(Date.now() / 1000);
    await env.DB.prepare("CREATE TABLE IF NOT EXISTS print_check_runs (id INTEGER PRIMARY KEY, at INTEGER)").run();
    const last = await env.DB.prepare("SELECT at FROM print_check_runs WHERE id = 1").first();
    if (last && now - last.at < 60) return;
    await env.DB.prepare("INSERT OR REPLACE INTO print_check_runs (id, at) VALUES (1, ?)").bind(now).run();
    const repo = env.GITHUB_REPO || "ralphgeb/Jeroboam";
    await fetch(`https://api.github.com/repos/${repo}/actions/workflows/print-check.yml/dispatches`, {
      method: "POST",
      headers: { "authorization": `Bearer ${env.GITHUB_TOKEN}`, "accept": "application/vnd.github+json",
                 "x-github-api-version": "2022-11-28", "user-agent": "jero-worker", "content-type": "application/json" },
      body: JSON.stringify({ ref: "main" }),
    });
  } catch (e) { /* the hourly run picks it up */ }
}

async function usage(env) {
  await env.DB.prepare(
    "CREATE TABLE IF NOT EXISTS claude_usage (day TEXT NOT NULL, device TEXT NOT NULL, usd REAL NOT NULL DEFAULT 0, calls INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (day, device))"
  ).run();
}

// Per-service counters for the owner's page: day, service (claude, claude_web, vision, brave), calls, free (cached) calls and dollars.
async function countUse(env, service, { calls = 1, cached = 0, usd = 0 } = {}) {
  try {
    await env.DB.prepare("CREATE TABLE IF NOT EXISTS service_use (day TEXT NOT NULL, service TEXT NOT NULL, calls INTEGER NOT NULL DEFAULT 0, cached INTEGER NOT NULL DEFAULT 0, usd REAL NOT NULL DEFAULT 0, PRIMARY KEY (day, service))").run();
    await env.DB.prepare(`INSERT INTO service_use (day, service, calls, cached, usd) VALUES (?, ?, ?, ?, ?)
                          ON CONFLICT(day, service) DO UPDATE SET calls = calls + excluded.calls, cached = cached + excluded.cached, usd = usd + excluded.usd`)
      .bind(day(), service, calls, cached, usd).run();
  } catch (e) { /* counting never blocks a request */ }
}

// Every paid call a phone makes, for the owner's page: which scan or wine list it belonged to and what it cost (dashboard
// "What this scan cost"). Install number, time, service, dollars and what was asked (Google's search words, model, tokens);
// nothing about the person. Rows older than 120 days are cleared now and then.
let callLogReady = false;
async function logCall(env, req, service, usd, detail = {}, purpose = "") {
  const device = clean(req.headers.get("x-jero-device"), 64);
  if (!/^[0-9A-Fa-f-]{20,64}$/.test(device)) return;
  try {
    if (!callLogReady) {
      await env.DB.prepare("CREATE TABLE IF NOT EXISTS call_log (ts INTEGER NOT NULL, device TEXT NOT NULL, service TEXT, purpose TEXT, usd REAL, detail TEXT)").run();
      await env.DB.prepare("CREATE INDEX IF NOT EXISTS call_log_dev ON call_log (device, ts)").run();
      callLogReady = true;
    }
    const now = Math.floor(Date.now() / 1000);
    await env.DB.prepare("INSERT INTO call_log (ts, device, service, purpose, usd, detail) VALUES (?, ?, ?, ?, ?, ?)")
      .bind(now, device, service, purpose, usd || 0, JSON.stringify(detail).slice(0, 2000)).run();
    if (Math.random() < 0.01) await env.DB.prepare("DELETE FROM call_log WHERE ts < ?").bind(now - 120 * 86400).run();
  } catch (e) { /* logging never blocks a request */ }
}

// the calls that belong to one scan (or wine list): the phone's calls from shortly before it was logged until just before
// its next one (scan_log is written when the wine is known; the online check, fun fact and price come after)
async function callsAround(env, device, ts, prevTs, nextTs, purpose) {
  try {
    const from = Math.max(ts - 120, prevTs ? Math.min(prevTs + 1, ts) : 0);
    const to = Math.min(ts + 300, nextTs ? Math.max(nextTs - 20, ts + 1) : Infinity);
    const q = purpose === "menu"
      ? "SELECT ts, service, usd, detail FROM call_log WHERE device = ? AND ts >= ? AND ts < ? AND purpose = 'menu' ORDER BY ts"
      : "SELECT ts, service, usd, detail FROM call_log WHERE device = ? AND ts >= ? AND ts < ? AND purpose <> 'menu' ORDER BY ts";
    const rows = (await env.DB.prepare(q).bind(device, from, Math.floor(to)).all()).results || [];
    return rows.map((r) => { let d = {}; try { d = JSON.parse(r.detail || "{}"); } catch (e) {} return { t: r.ts - ts, service: r.service, usd: r.usd, ...d }; });
  } catch (e) { return []; }
}

async function adminScanCost(req, env, url) {
  const reply = (o, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "content-type": "application/json", ...ADMIN_CORS } });
  if (req.method === "OPTIONS") return new Response(null, { headers: ADMIN_CORS });
  if (!env.ADMIN_KEY || req.headers.get("x-jero-admin") !== env.ADMIN_KEY) return reply({ error: "Wrong password." }, 401);
  const key = clean(url.searchParams.get("key"), 300), menu = clean(url.searchParams.get("menu"), 40);
  const out = [];
  try {
    if (menu) {
      const m = await env.DB.prepare("SELECT device, created FROM menus WHERE id = ?").bind(menu).first();
      if (m && m.device) {
        const prev = await env.DB.prepare("SELECT MAX(created) AS t FROM menus WHERE device = ? AND created < ?").bind(m.device, m.created).first();
        const next = await env.DB.prepare("SELECT MIN(created) AS t FROM menus WHERE device = ? AND created > ?").bind(m.device, m.created).first();
        // a list is saved after it is read and priced, so its calls come before it: up to 10 minutes back
        const from = Math.max(m.created - 600, prev && prev.t ? prev.t + 1 : 0);
        const rows = (await env.DB.prepare("SELECT ts, service, usd, detail FROM call_log WHERE device = ? AND ts >= ? AND ts < ? AND purpose = 'menu' ORDER BY ts")
          .bind(m.device, from, Math.min(m.created + 300, next && next.t ? next.t - 1 : Infinity)).all()).results || [];
        const calls = rows.map((r) => { let d = {}; try { d = JSON.parse(r.detail || "{}"); } catch (e) {} return { t: r.ts - m.created, service: r.service, usd: r.usd, ...d }; });
        out.push({ ts: m.created, calls, usd: calls.reduce((a, c) => a + (c.usd || 0), 0) });
      }
    } else if (key) {
      await placeColumns(env);
      const scans = (await env.DB.prepare("SELECT ts, device, country, region, city FROM scan_log WHERE key = ? ORDER BY ts DESC LIMIT 10").bind(key).all()).results || [];
      const guess = scans.some((x) => !x.country) ? await placeGuesses(env) : {};
      for (const sc of scans) {
        const prev = await env.DB.prepare("SELECT MAX(ts) AS t FROM scan_log WHERE device = ? AND ts < ?").bind(sc.device, sc.ts).first();
        const next = await env.DB.prepare("SELECT MIN(ts) AS t FROM scan_log WHERE device = ? AND ts > ?").bind(sc.device, sc.ts).first();
        const calls = await callsAround(env, sc.device, sc.ts, prev && prev.t, next && next.t, "");
        const g = !sc.country && guess[sc.device];
        out.push({ ts: sc.ts, phone: sc.device.slice(0, 6), place: placeText(sc) || (g ? g.place + " (" + g.source + ")" : ""), calls, usd: calls.reduce((a, c) => a + (c.usd || 0), 0) });
      }
    }
  } catch (e) { return reply({ scans: out, error: String(e).slice(0, 200) }); }
  let since = null;
  try { const r = await env.DB.prepare("SELECT MIN(ts) AS t FROM call_log").first(); since = r && r.t; } catch (e) {}
  return reply({ scans: out, loggingSince: since });
}

// Where a scan or wine list comes from: Cloudflare's guess from the internet connection (country, region, city; never finer,
// often the carrier's hub city on mobile data). Owner, 8 Dec: stored with each scan and list, shown on the owner's page;
// declared in docs/privacy.html and as Coarse Location (Analytics, not linked) in App Store Connect.
function placeOf(req) {
  const cf = req.cf || {};
  return { country: clean(cf.country, 2), region: clean(cf.region, 60), city: clean(cf.city, 60) };
}
let placeReady = false;
async function placeColumns(env) {
  if (placeReady) return;
  try {
    await env.DB.prepare("CREATE TABLE IF NOT EXISTS jero_meta (k TEXT PRIMARY KEY, v TEXT)").run();
    if (!(await env.DB.prepare("SELECT v FROM jero_meta WHERE k = 'place_v1'").first())) {
      await env.DB.prepare("CREATE TABLE IF NOT EXISTS scan_log (ts INTEGER NOT NULL, device TEXT NOT NULL, key TEXT, name TEXT, producer TEXT, vintage TEXT)").run();
      await menuTable(env);
      for (const q of ["ALTER TABLE scan_log ADD COLUMN country TEXT DEFAULT ''", "ALTER TABLE scan_log ADD COLUMN region TEXT DEFAULT ''",
                       "ALTER TABLE scan_log ADD COLUMN city TEXT DEFAULT ''", "ALTER TABLE menus ADD COLUMN ip_country TEXT DEFAULT ''",
                       "ALTER TABLE menus ADD COLUMN ip_region TEXT DEFAULT ''", "ALTER TABLE menus ADD COLUMN ip_city TEXT DEFAULT ''"])
        try { await env.DB.prepare(q).run(); } catch (e) { /* already there */ }
      await env.DB.prepare("INSERT OR REPLACE INTO jero_meta (k, v) VALUES ('place_v1', '1')").run();
    }
    placeReady = true;
  } catch (e) {}
}
const placeText = (r) => [r.city, r.country].filter(Boolean).join(", ");

// Best guess for scans and lists made before 8 Dec (no city kept then), per phone, marked with where the guess comes from:
// 1. a country saved with the phone's app use (one worker version on 7 Dec), 2. its time zone: the phone's visit times (its own
// clock) lined up against the server time of its scans, 3. the country it chose for wine lists ("Where do you live?").
const TZ_NAMES = { "-10": "Hawaii", "-9": "Alaska", "-8": "US West Coast", "-7": "US Mountain", "-6": "US Central / Mexico", "-5": "US East Coast / Canada East",
  "-4": "Atlantic / Caribbean", "-3": "Brazil / Argentina", "0": "UK / Ireland / Portugal", "1": "France / Italy / Spain / Germany / Switzerland",
  "2": "Greece / Lebanon / Israel / South Africa / Eastern Europe", "3": "Turkey / Moscow / Gulf (Saudi)", "4": "UAE / Georgia / Armenia", "5.5": "India",
  "7": "Thailand / Vietnam", "8": "Singapore / Hong Kong / China", "9": "Japan / Korea", "10": "Australia (Queensland)", "10.5": "Australia (Adelaide)",
  "11": "Australia (Sydney / Melbourne)", "13": "New Zealand" };
async function placeGuesses(env) {
  const all = async (q) => { try { return (await env.DB.prepare(q).all()).results || []; } catch (e) { return []; } };
  const out = {};
  for (const r of await all("SELECT device, country FROM menus WHERE COALESCE(country, '') <> '' ORDER BY created"))
    out[r.device] = { place: r.country, source: "chosen for wine lists" };
  // time zone: the offset (whole or half hours) that puts most of the phone's scans inside its own visits
  const visits = {};
  for (const r of await all("SELECT device, day, visits FROM usage_days WHERE visits IS NOT NULL AND visits <> '[]'")) {
    let v = []; try { v = JSON.parse(r.visits || "[]"); } catch (e) {}
    const base = Date.parse(r.day + "T00:00:00Z") / 1000;
    for (const x of v) { const hm = String(x[0] || "").split(":"); if (hm.length < 2) continue;
      (visits[r.device] || (visits[r.device] = [])).push([base + (+hm[0]) * 3600 + (+hm[1]) * 60, Number(x[1]) || 0]); }
  }
  const scans = {};
  for (const r of await all("SELECT device, ts FROM scan_log")) (scans[r.device] || (scans[r.device] = [])).push(r.ts);
  for (const r of await all("SELECT device, created AS ts FROM menus")) (scans[r.device] || (scans[r.device] = [])).push(r.ts);
  for (const dev of Object.keys(visits)) {
    const ts = scans[dev]; if (!ts || !ts.length) continue;
    let best = null, second = 0;
    for (let o = -10; o <= 13; o += 0.5) {
      // local time = UTC + o, so a visit that starts at local L started at UTC L - o hours
      let hit = 0;
      for (const t of ts) if (visits[dev].some(([L, sec]) => { const st = L - o * 3600; return t >= st - 90 && t <= st + sec + 180; })) hit++;
      if (!best || hit > best.hit) { second = best ? best.hit : 0; best = { o, hit }; } else if (hit > second) second = hit;
    }
    if (best && best.hit > 0 && best.hit > second) {
      const name = TZ_NAMES[String(best.o)];
      out[dev] = { place: (name ? name + " " : "") + "(UTC" + (best.o >= 0 ? "+" : "") + best.o + ")", source: "from time zone", offset: best.o };
    }
  }
  for (const r of await all("SELECT device, country FROM usage_days WHERE COALESCE(country, '') <> '' ORDER BY day"))
    out[r.device] = { place: r.country, source: "from app use, 7 Dec" };
  return out;
}

// every Google search Gemini ran in a month (call_log), oldest first and numbered against Google's 5,000 free, each with the scan
// (wine) or wine list it belonged to.   GET /admin/searches?month=YYYY-MM  (ADMIN_KEY)
async function adminSearches(req, env, url) {
  const reply = (o, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "content-type": "application/json", ...ADMIN_CORS } });
  if (req.method === "OPTIONS") return new Response(null, { headers: ADMIN_CORS });
  if (!env.ADMIN_KEY || req.headers.get("x-jero-admin") !== env.ADMIN_KEY) return reply({ error: "Wrong password." }, 401);
  const month = /^\d{4}-\d{2}$/.test(url.searchParams.get("month") || "") ? url.searchParams.get("month") : day().slice(0, 7);
  const from = Math.floor(Date.parse(month + "-01T00:00:00Z") / 1000);
  const end = new Date(from * 1000); end.setUTCMonth(end.getUTCMonth() + 1);
  const to = Math.floor(end.getTime() / 1000);
  const all = async (q, ...a) => { try { return (await env.DB.prepare(q).bind(...a).all()).results || []; } catch (e) { return []; } };
  const calls = await all("SELECT ts, device, purpose, detail FROM call_log WHERE service = 'gemini' AND ts >= ? AND ts < ? AND detail LIKE '%\"queries\":[\"%' ORDER BY ts LIMIT 20000", from, to);
  await placeColumns(env);
  const scans = await all("SELECT ts, device, key, name, producer, vintage, country, city FROM scan_log WHERE ts >= ? AND ts < ? ORDER BY ts", from - 600, to + 600);
  const menus = await all("SELECT id, device, created, restaurant, country, ip_country, ip_city FROM menus WHERE created >= ? AND created < ? ORDER BY created", from - 600, to + 900);
  const out = [];
  for (const c of calls) {
    let d = {}; try { d = JSON.parse(c.detail || "{}"); } catch (e) {}
    const list = c.purpose === "menu";
    let what = null;
    if (list) {   // the list is saved after its prices are found: the phone's first list saved after this call (within 10 min)
      const m = menus.find((m) => m.device === c.device && m.created >= c.ts && m.created <= c.ts + 600);
      if (m) what = { menu: m.id, name: m.restaurant || "Wine list", country: m.country, place: placeText({ city: m.ip_city, country: m.ip_country }) };
    } else {      // the phone's scan nearest in time (logged up to 2 min after, or up to 5 min before this call)
      let best = null;
      for (const sc of scans) if (sc.device === c.device && sc.ts >= c.ts - 300 && sc.ts <= c.ts + 120 && (!best || Math.abs(sc.ts - c.ts) < Math.abs(best.ts - c.ts))) best = sc;
      if (best) what = { key: best.key, name: [best.producer, best.name, best.vintage].filter(Boolean).join(" "), place: placeText(best) };
    }
    for (const q of d.queries || []) out.push({ ts: c.ts, q, list, phone: c.device.slice(0, 6), what });
  }
  let since = null;
  try { const r = await env.DB.prepare("SELECT MIN(ts) AS t FROM call_log").first(); since = r && r.t; } catch (e) {}
  return reply({ month, searches: out, free: 5000, usd: GROUNDING_USD, loggingSince: since });
}

async function spent(env, d, device) {
  const row = await env.DB.prepare("SELECT usd FROM claude_usage WHERE day = ? AND device = ?").bind(d, device).first();
  return row ? row.usd : 0;
}

async function addSpend(env, d, device, usd) {
  const q = `INSERT INTO claude_usage (day, device, usd, calls) VALUES (?, ?, ?, 1)
             ON CONFLICT(day, device) DO UPDATE SET usd = usd + excluded.usd, calls = calls + 1`;
  await env.DB.batch([env.DB.prepare(q).bind(d, device, usd), env.DB.prepare(q).bind(d, "*", usd)]);
}

async function claude(req, env) {
  if (!env.ANTHROPIC_API_KEY) return claudeError("The Claude proxy is not set up yet.", 503);
  const device = String(req.headers.get("x-jero-device") || "").slice(0, 64);
  if (!/^[0-9A-Fa-f-]{20,64}$/.test(device)) return claudeError("Missing device.", 400);
  const raw = await req.text();
  if (raw.length > 3_000_000) return claudeError("Too large.", 413);
  let body;
  try { body = shape(JSON.parse(raw)); } catch { body = null; }
  if (!body) return claudeError("Not a Jero request.", 400);

  await usage(env);
  const d = day();
  // TestFlight builds send x-jero-tf: 1 and get their own, higher allowance; App Store phones keep DEVICE_DAILY_USD
  const tf = req.headers.get("x-jero-tf") === "1";
  const perDevice = tf ? Number(env.TESTFLIGHT_DEVICE_DAILY_USD || 0.5) : Number(env.DEVICE_DAILY_USD || 0.2);
  const all = Number(env.GLOBAL_DAILY_USD || 5);
  if ((await spent(env, d, device)) >= perDevice) return claudeError("Today's allowance is used up.", 429, "limit");
  if ((await spent(env, d, "*")) >= all) return claudeError("Jero's daily limit is reached. Try again tomorrow.", 429, "limit");

  const res = await fetch("https://api.anthropic.com/v1/messages", {
    method: "POST",
    headers: { "content-type": "application/json", "x-api-key": env.ANTHROPIC_API_KEY,
               "anthropic-version": req.headers.get("anthropic-version") || "2026-10-21" },
    body: JSON.stringify(body),
  });
  const text = await res.text();
  try {
    const u = JSON.parse(text).usage || {};
    const searches = (u.server_tool_use && u.server_tool_use.web_search_requests) || 0;
    const usd = (u.input_tokens || 0) * 0.10 / 1e6 + (u.output_tokens || 0) * 0.50 / 1e6 + searches * SEARCH_USD;
    if (usd > 0) await addSpend(env, d, device, usd);
    await countUse(env, "claude", { usd: usd - searches * SEARCH_USD });
    if (searches) await countUse(env, "claude_web", { calls: searches, usd: searches * SEARCH_USD });
    await logCall(env, req, "claude", usd, { model: clean(body.model, 40), tin: u.input_tokens || 0, tout: u.output_tokens || 0, searches,
      image: JSON.stringify(body.messages || []).includes('"image"') });
  } catch {}
  return new Response(text, { status: res.status, headers: { "content-type": "application/json" } });
}

// ---- Gemini with Google Search. The key is the secret GEMINI_API_KEY. Since 2 Dec 2026 the app reads new labels with it
// (gemini-3.5-flash-lite); the label tests (tools/label_compare.py) use it too. Calls from phones (x-jero-device) share the
// Claude allowance per phone and for everyone (DEVICE_DAILY_USD / TESTFLIGHT_DEVICE_DAILY_USD / GLOBAL_DAILY_USD), priced from
// GEMINI_PRICES below; all calls together stop at GEMINI_DAILY_CALLS a day (default 5000).
const GEMINI_PRICES = { "gemini-3.5-flash-lite": [0.30, 2.50], "gemini-4-hydrogen": [1.50, 7.50] };   // $ per 1M tokens in / out
const GROUNDING_USD = 0.014;   // per Google Search query (after Google's free 5,000 a month)
async function gemini(req, env) {
  if (!env.GEMINI_API_KEY) return claudeError("The Gemini key is not set up yet.", 503);
  let b;
  try { b = await req.json(); } catch { return claudeError("json", 400); }
  const prompt = String(b && b.prompt || "").slice(0, 12000);
  if (!prompt) return claudeError("Not a Jero request.", 400);
  await usage(env);
  const d = day();
  const row = await env.DB.prepare("SELECT calls FROM claude_usage WHERE day = ? AND device = 'gemini'").bind(d).first();
  if (row && row.calls >= Number(env.GEMINI_DAILY_CALLS || 5000)) return claudeError("Gemini's daily limit is reached.", 429, "limit");
  const device = String(req.headers.get("x-jero-device") || "").slice(0, 64);
  const isPhone = /^[0-9A-Fa-f-]{20,64}$/.test(device);
  // two separate allowances (owner, 8 Dec): bottles scanned one by one keep the daily per-phone cap; wine lists (b.purpose "menu",
  // already limited to 8 a month in the app) have their own: MENU_DEVICE_MONTHLY_USD per phone a month (default 3, a safety net)
  // and MENU_GLOBAL_DAILY_USD for everyone a day (default 10). Wine-list spend is kept under "<device>:menu" and "*menu".
  const menu = b.purpose === "menu";
  if (isPhone && menu) {
    const month = d.slice(0, 7) + "%";
    const m = await env.DB.prepare("SELECT COALESCE(SUM(usd), 0) AS usd FROM claude_usage WHERE device = ? AND day LIKE ?").bind(device + ":menu", month).first();
    if (m && m.usd >= Number(env.MENU_DEVICE_MONTHLY_USD || 3)) return claudeError("This month's wine-list allowance is used up.", 429, "limit");
    if ((await spent(env, d, "*menu")) >= Number(env.MENU_GLOBAL_DAILY_USD || 10)) return claudeError("Jero's daily wine-list limit is reached. Try again tomorrow.", 429, "limit");
  } else if (isPhone) {
    const tf = req.headers.get("x-jero-tf") === "1";
    const perDevice = tf ? Number(env.TESTFLIGHT_DEVICE_DAILY_USD || 0.5) : Number(env.DEVICE_DAILY_USD || 0.2);
    if ((await spent(env, d, device)) >= perDevice) return claudeError("Today's allowance is used up.", 429, "limit");
    if ((await spent(env, d, "*")) >= Number(env.GLOBAL_DAILY_USD || 5)) return claudeError("Jero's daily limit is reached. Try again tomorrow.", 429, "limit");
  }
  // b.lite: the cheaper, quicker Flash-Lite. b.thinking: Google's thinkingConfig, only these keys (thinking off = budget 0 or level
  // "minimal", depending on the model); Gemini thinks by default and that thinking was most of its 13 s per wine.
  // b.model: a named Gemini model for tests (tools/label_compare.py), else the lite / configured / newest Flash one
  const asked = typeof b.model === "string" && /^gemini-[a-z0-9.\-]+$/.test(b.model) ? b.model : null;
  const model = asked || (b.lite ? await geminiModel(env, true) : null) || env.GEMINI_MODEL || (await geminiModel(env));
  if (!model) return claudeError("No Gemini Flash model found for this key.", 503);
  const gen = { maxOutputTokens: Number(env.GEMINI_MAX_TOKENS || 8192) };   // Gemini's thinking counts against this limit too
  const t = b.thinking || {};
  if (Number.isInteger(t.thinkingBudget) || typeof t.thinkingLevel === "string")
    gen.thinkingConfig = Number.isInteger(t.thinkingBudget) ? { thinkingBudget: Math.max(0, Math.min(t.thinkingBudget, 4096)) }
                                                           : { thinkingLevel: String(t.thinkingLevel).slice(0, 12) };
  const res = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-goog-api-key": env.GEMINI_API_KEY },
    // b.image: a label photo (base64 JPEG) sent with the question
    body: JSON.stringify({ contents: [{ role: "user", parts: [
                             ...(typeof b.image === "string" && b.image.length > 100 && b.image.length < 4000000
                               ? [{ inline_data: { mime_type: "image/jpeg", data: b.image } }] : []),
                             { text: prompt }] }],
                           // b.search === false: no Google Search (the app's fun fact, food and price questions)
                           ...(b.search === false ? {} : { tools: [{ google_search: {} }] }),
                           generationConfig: gen }),
  });
  const text = await res.text();
  let usd = 0;
  try {
    const o = JSON.parse(text);
    const u = o.usageMetadata || {};
    const [pin, pout] = GEMINI_PRICES[model] || [1.50, 7.50];
    const queries = (((o.candidates || [])[0] || {}).groundingMetadata || {}).webSearchQueries || [];
    usd = (u.promptTokenCount || 0) * pin / 1e6 + ((u.candidatesTokenCount || 0) + (u.thoughtsTokenCount || 0)) * pout / 1e6
        + queries.length * GROUNDING_USD;
    if (isPhone && usd > 0) {
      if (menu) {
        const q = `INSERT INTO claude_usage (day, device, usd, calls) VALUES (?, ?, ?, 1)
                   ON CONFLICT(day, device) DO UPDATE SET usd = usd + excluded.usd, calls = calls + 1`;
        await env.DB.batch([env.DB.prepare(q).bind(d, device + ":menu", usd), env.DB.prepare(q).bind(d, "*menu", usd)]);
      } else await addSpend(env, d, device, usd);
    }
    // the owner page's Pricing tab: Gemini (tokens) and Google searches counted apart, bottles apart from wine lists
    const searchUsd = queries.length * GROUNDING_USD;
    await countUse(env, menu ? "gemini_list" : "gemini", { usd: usd - searchUsd });
    if (queries.length) await countUse(env, menu ? "search_list" : "search", { calls: queries.length, usd: searchUsd });
    await logCall(env, req, "gemini", usd, { model, tin: u.promptTokenCount || 0, tout: (u.candidatesTokenCount || 0) + (u.thoughtsTokenCount || 0),
      image: typeof b.image === "string" && b.image.length > 100, search: b.search !== false, queries: queries.slice(0, 12).map((x) => clean(x, 120)),
      searchUsd, ok: res.ok }, menu ? "menu" : "");
  } catch {}
  await env.DB.prepare(`INSERT INTO claude_usage (day, device, usd, calls) VALUES (?, 'gemini', ?, 1)
                        ON CONFLICT(day, device) DO UPDATE SET usd = usd + excluded.usd, calls = calls + 1`).bind(d, usd).run();
  return new Response(text, { status: res.status, headers: { "content-type": "application/json", "x-gemini-model": model } });
}

// ---- Google Cloud Vision web detection (finds the pages that show this picture; the app reads their titles to name the wine).
// Secret GOOGLE_VISION_KEY. At most VISION_DAILY_CALLS a day (default 300), counted in claude_usage (device 'vision').
async function vision(req, env) {
  if (!env.GOOGLE_VISION_KEY) return claudeError("The Vision key is not set up yet.", 503);
  let b;
  try { b = await req.json(); } catch { return claudeError("json", 400); }
  const image = String(b && b.image || "");
  if (image.length < 100 || image.length > 4000000) return claudeError("Not a Jero request.", 400);
  await usage(env);
  const d = day();
  const row = await env.DB.prepare("SELECT calls FROM claude_usage WHERE day = ? AND device = 'vision'").bind(d).first();
  if (row && row.calls >= Number(env.VISION_DAILY_CALLS || 300)) return claudeError("The daily image search limit is reached.", 429, "limit");
  const res = await fetch("https://vision.googleapis.com/v1/images:annotate?key=" + encodeURIComponent(env.GOOGLE_VISION_KEY), {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ requests: [{ image: { content: image }, features: [{ type: "WEB_DETECTION", maxResults: 10 }] }] }),
  });
  await env.DB.prepare(`INSERT INTO claude_usage (day, device, usd, calls) VALUES (?, 'vision', 0, 1)
                        ON CONFLICT(day, device) DO UPDATE SET calls = calls + 1`).bind(d).run();
  await countUse(env, "vision", { usd: 0.0035 });
  await logCall(env, req, "vision", 0.0035, { ok: res.ok });
  if (!res.ok) return claudeError("Vision answered " + res.status, 502);
  const j = await res.json();
  const w = (j.responses && j.responses[0] && j.responses[0].webDetection) || {};
  return json({
    entities: (w.webEntities || []).filter((e) => e.description).slice(0, 10).map((e) => ({ d: clean(e.description, 80), s: e.score || 0 })),
    guesses: (w.bestGuessLabels || []).slice(0, 3).map((g) => clean(g.label, 100)),
    images: [...(w.fullMatchingImages || []), ...(w.partialMatchingImages || []), ...(w.visuallySimilarImages || [])]
      .map((i) => clean(i.url, 300)).filter((u) => u.startsWith("http")).slice(0, 8),
    pages: (w.pagesWithMatchingImages || []).slice(0, 10).map((p) => ({ url: clean(p.url, 200), title: clean(p.pageTitle, 160) })),
  });
}

// ---- Google Lens through SerpApi: upload the photo (free), then one google_lens search (one SerpApi search, ~1.5 c after the
// free plan's 250 a month). Google Cloud Vision found no pages for drawn labels that Lens names at once (Aufricht, 3 Dec).
async function lens(req, env) {
  if (!env.SERPAPI_KEY) return claudeError("The Lens key is not set up yet.", 503);
  const device = String(req.headers.get("x-jero-device") || "").slice(0, 64);
  if (!/^[0-9A-Fa-f-]{20,64}$/.test(device)) return claudeError("Missing device.", 400);
  let b;
  try { b = await req.json(); } catch { return claudeError("json", 400); }
  const image = String(b && b.image || "");
  if (image.length < 100 || image.length > 700000) return claudeError("Not a Jero request.", 400);
  await usage(env);
  const d = day();
  const all = await env.DB.prepare("SELECT calls FROM claude_usage WHERE day = ? AND device = 'lens'").bind(d).first();
  if (all && all.calls >= Number(env.LENS_DAILY_CALLS || 150)) return claudeError("The daily picture search limit is reached.", 429, "limit");
  const mine = await env.DB.prepare("SELECT calls FROM claude_usage WHERE day = ? AND device = ?").bind(d, "lens:" + device).first();
  if (mine && mine.calls >= Number(env.LENS_DEVICE_DAILY || 5)) return claudeError("Your daily picture search limit is reached.", 429, "limit");
  const bytes = Uint8Array.from(atob(image), (c) => c.charCodeAt(0));
  const form = new FormData();
  form.append("api_key", env.SERPAPI_KEY);
  form.append("image", new Blob([bytes], { type: "image/jpeg" }), "label.jpg");
  const up = await fetch("https://serpapi.com/image", { method: "POST", body: form });
  if (!up.ok) return claudeError("Lens upload answered " + up.status, 502);
  const u = await up.json();
  const q = new URLSearchParams({ engine: "google_lens", api_key: env.SERPAPI_KEY, hl: "en" });
  if (u.image_id || u.id) q.set("image_id", u.image_id || u.id); else if (u.url || u.image_url) q.set("url", u.url || u.image_url);
  else return claudeError("Lens upload gave no image.", 502);
  const res = await fetch("https://serpapi.com/search.json?" + q.toString());
  const bump = `INSERT INTO claude_usage (day, device, usd, calls) VALUES (?, ?, 0, 1)
                ON CONFLICT(day, device) DO UPDATE SET calls = calls + 1`;
  await env.DB.batch([env.DB.prepare(bump).bind(d, "lens"), env.DB.prepare(bump).bind(d, "lens:" + device)]);
  await countUse(env, "lens", { usd: 0.015 });
  await logCall(env, req, "lens", 0.015, { ok: res.ok });
  if (!res.ok) return claudeError("Lens answered " + res.status, 502);
  const j = await res.json();
  const kg = Array.isArray(j.knowledge_graph) ? j.knowledge_graph : (j.knowledge_graph ? [j.knowledge_graph] : []);
  const pages = [...(j.exact_matches || []), ...(j.visual_matches || [])].slice(0, 15)
    .map((m) => ({ title: clean(m.title, 160), source: clean(m.source, 60), url: clean(m.link, 300) })).filter((m) => m.title);
  return json({ kg: kg.map((k) => clean(k.title, 120)).filter(Boolean).slice(0, 3), pages });
}

// ---- Brave web search (text). Secret BRAVE_API_KEY. Each query's answer is kept 30 days in D1 (web_cache) and shared: the next phone that asks
// the same thing gets it free (`cached: true`). At most BRAVE_DAILY_CALLS real Brave calls a day (default 400), counted in claude_usage (device 'brave').
async function braveSearch(req, env) {
  if (!env.BRAVE_API_KEY) return claudeError("The search key is not set up yet.", 503);
  let b;
  try { b = await req.json(); } catch { return claudeError("json", 400); }
  const q = clean(b && b.q, 220).trim();
  if (q.length < 4) return claudeError("Not a Jero request.", 400);
  await usage(env);
  await env.DB.prepare("CREATE TABLE IF NOT EXISTS web_cache (k TEXT PRIMARY KEY, json TEXT, created INTEGER)").run();
  const k = q.toLowerCase().replace(/\s+/g, " ");
  const now = Math.floor(Date.now() / 1000);
  const row = await env.DB.prepare("SELECT json, created FROM web_cache WHERE k = ?").bind(k).first();
  if (row && now - row.created < 30 * 86400) { try { const hit = { ...JSON.parse(row.json), cached: true }; await countUse(env, "brave", { calls: 0, cached: 1 }); await logCall(env, req, "brave", 0, { q: clean(q, 120), cached: true }); return json(hit); } catch {} }
  const d = day();
  const used = await env.DB.prepare("SELECT calls FROM claude_usage WHERE day = ? AND device = 'brave'").bind(d).first();
  if (used && used.calls >= Number(env.BRAVE_DAILY_CALLS || 400)) return claudeError("The daily web search limit is reached.", 429, "limit");
  const res = await fetch("https://api.search.brave.com/res/v1/web/search?count=6&q=" + encodeURIComponent(q), {
    headers: { "x-subscription-token": env.BRAVE_API_KEY, accept: "application/json" },
  });
  await env.DB.prepare(`INSERT INTO claude_usage (day, device, usd, calls) VALUES (?, 'brave', 0, 1)
                        ON CONFLICT(day, device) DO UPDATE SET calls = calls + 1`).bind(d).run();
  await countUse(env, "brave", { usd: 0.005 });
  await logCall(env, req, "brave", 0.005, { q: clean(q, 120), ok: res.ok });
  if (!res.ok) return claudeError("Search answered " + res.status, 502);
  const j = await res.json();
  const strip = (t) => String(t || "").replace(/<[^>]+>/g, "").replace(/&quot;/g, '"').replace(/&#x27;|&#39;/g, "'").replace(/&amp;/g, "&").trim();
  const results = ((j.web && j.web.results) || []).slice(0, 6).map((r) => ({
    title: clean(strip(r.title), 160), url: clean(r.url, 200), description: clean(strip(r.description), 400),
    extra: (r.extra_snippets || []).slice(0, 2).map((x) => clean(strip(x), 300)),
  }));
  const out = { results };
  if (results.length) await env.DB.prepare("INSERT OR REPLACE INTO web_cache (k, json, created) VALUES (?, ?, ?)").bind(k, JSON.stringify(out), now).run();
  return json({ ...out, cached: false });
}

// Google renames its models often: without GEMINI_MODEL, ask Google which models this key can use and take the current Flash
// ("gemini-flash-latest" when offered, else the newest plain Flash that can generate content).
async function geminiModel(env, lite = false) {
  const r = await fetch("https://generativelanguage.googleapis.com/v1beta/models?pageSize=200", { headers: { "x-goog-api-key": env.GEMINI_API_KEY } });
  if (!r.ok) return null;
  const list = ((await r.json()).models || [])
    .filter((m) => (m.supportedGenerationMethods || []).includes("generateContent"))
    .map((m) => String(m.name || "").replace(/^models\//, ""));
  if (lite) {
    if (list.includes("gemini-flash-lite-latest")) return "gemini-flash-lite-latest";
    const l = list.filter((n) => /^gemini-[\d.]+-flash-lite(-preview)?(-\d+)?$/.test(n));
    l.sort((a, b) => parseFloat(b.slice(7)) - parseFloat(a.slice(7)) || a.length - b.length);
    return l[0] || null;
  }
  if (list.includes("gemini-flash-latest")) return "gemini-flash-latest";
  const flash = list.filter((n) => /^gemini-[\d.]+-flash(-\d+)?$/.test(n) || /^gemini-[\d.]+-flash-preview/.test(n));
  const ver = (n) => parseFloat((n.match(/gemini-([\d.]+)/) || [0, 0])[1]);
  flash.sort((a, b) => ver(b) - ver(a) || a.length - b.length);
  return flash[0] || null;
}

// the prices table keeps the shop link of each price (added once; older rows have none)
let pricesReady = false;
async function pricesColumns(env) {
  if (pricesReady) return;
  await env.DB.prepare("CREATE TABLE IF NOT EXISTS jero_meta (k TEXT PRIMARY KEY, v TEXT)").run();
  if (!(await env.DB.prepare("SELECT v FROM jero_meta WHERE k = 'prices_url_v1'").first())) {
    try { await env.DB.prepare("ALTER TABLE prices ADD COLUMN url TEXT").run(); } catch (e) { /* already there */ }
    await env.DB.prepare("INSERT OR REPLACE INTO jero_meta (k, v) VALUES ('prices_url_v1', '1')").run();
  }
  pricesReady = true;
}

// ---- corrections: a wrong wine and what it really is. Made in the app ("Not the right wine?"), on the owner's page or by
// tools/fix_wines.py. Each one is kept in wine_fixes so every phone takes it in (GET /wine/fixes?since=<id>).
function foldKey(s) {
  return String(s || "").normalize("NFKD").replace(/[\u0300-\u036f]/g, "").toLowerCase().replace(/[^\p{L}\p{N} ]/gu, "");
}
// the app's WineDB.key: producer|name|vintage, folded
function wineKey(w) {
  return [foldKey(w.producer), foldKey(w.name).split(/\s+/).filter(Boolean).join(" "), foldKey(w.vintage)].map((x) => x.trim()).join("|");
}
async function fixesTable(env) {
  await env.DB.prepare("CREATE TABLE IF NOT EXISTS wine_fixes (id INTEGER PRIMARY KEY AUTOINCREMENT, from_key TEXT NOT NULL, to_key TEXT NOT NULL, json TEXT, at INTEGER)").run();
}
// the wrong wine's row goes; its label signature, fingerprints and checks move to the right one
async function moveWine(env, ctx, from, to) {
  const old = await env.DB.prepare("SELECT sig FROM wines WHERE key = ?").bind(from).first();
  if (old && old.sig) await env.DB.prepare("UPDATE wines SET sig = COALESCE(sig, ?) WHERE key = ?").bind(old.sig, to).run();
  await env.DB.prepare("DELETE FROM wines WHERE key = ?").bind(from).run();
  try { await env.DB.prepare("UPDATE label_prints SET key = ? WHERE key = ?").bind(to, from).run(); } catch (e) {}
  try { await env.DB.prepare("DELETE FROM print_checks WHERE key = ?").bind(from).run(); } catch (e) {}
  if (env.GITHUB_TOKEN && ctx) ctx.waitUntil(startPrintCheck(env));
}
async function logFix(env, from, to, json) {
  await fixesTable(env);
  await env.DB.prepare("INSERT INTO wine_fixes (from_key, to_key, json, at) VALUES (?, ?, ?, ?)")
    .bind(from, to, json || null, Math.floor(Date.now() / 1000)).run();
}
// fixes one wine: `wine` holds the right details (only the fields to change); the rest is kept from the wrong row
async function applyFix(env, ctx, from, wine) {
  await winesColumns(env);
  const old = await env.DB.prepare("SELECT sig, json FROM wines WHERE key = ?").bind(from).first();
  let base = {};
  try { base = JSON.parse((old && old.json) || "{}"); } catch (e) {}
  const right = Object.assign({}, base, wine, { found: true });
  delete right.from_database; delete right.list_pick;
  if (Array.isArray(right.grapes) && right.grapes.length) right.checked = true;
  if (!right.name) return { error: "The wine needs a name." };
  const to = wineKey(right);
  const text = JSON.stringify(right);
  const g = grapeColumns(text);
  const now = Math.floor(Date.now() / 1000);
  await env.DB.prepare(
    `INSERT INTO wines (key, sig, name, producer, vintage, region, country, style, json, grapes, grape_percent, checked, scans, first_seen, last_seen)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?)
     ON CONFLICT(key) DO UPDATE SET sig = COALESCE(sig, excluded.sig), name = excluded.name, producer = excluded.producer,
       vintage = excluded.vintage, region = excluded.region, country = excluded.country, style = excluded.style, json = excluded.json,
       grapes = excluded.grapes, grape_percent = excluded.grape_percent, checked = excluded.checked`
  ).bind(to, (old && old.sig) || null, clean(right.name, 200), clean(right.producer, 200), clean(right.vintage, 20), clean(right.region, 200),
         clean(right.country, 100), clean(right.style, 40), text, g.grapes, g.percent, g.checked, now, now).run();
  if (to !== from) {
    // the scans of the wrong row count for the right one
    const sc = await env.DB.prepare("SELECT scans FROM wines WHERE key = ?").bind(from).first();
    if (sc && sc.scans) await env.DB.prepare("UPDATE wines SET scans = scans + ? WHERE key = ?").bind(sc.scans, to).run();
    await moveWine(env, ctx, from, to);
  }
  await logFix(env, from, to, text);
  return { ok: true, from, to };
}

// ---- the owner's page (halopro.xyz/jero): every scanned wine, and how many phones scan each day.
//   GET /admin/scans  with header  x-jero-admin: <ADMIN_KEY secret>  (a password the owner sets in Cloudflare; the app never has it)
const ADMIN_CORS = { "access-control-allow-origin": "*", "access-control-allow-headers": "x-jero-admin, content-type", "access-control-allow-methods": "GET, POST, OPTIONS" };
//   POST /admin/fix  {"from": "<wrong key>", "wine": {producer, name, vintage, region, country, style, grapes}}  (same password)
async function adminFix(req, env, ctx) {
  const reply = (o, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "content-type": "application/json", ...ADMIN_CORS } });
  if (req.method === "OPTIONS") return new Response(null, { headers: ADMIN_CORS });
  if (!env.ADMIN_KEY || req.headers.get("x-jero-admin") !== env.ADMIN_KEY) return reply({ error: "Wrong password." }, 401);
  let b;
  try { b = await req.json(); } catch (e) { return reply({ error: "json" }, 400); }
  const from = clean(b.from, 300);
  if (!from || !b.wine || typeof b.wine !== "object") return reply({ error: "bad" }, 400);
  const r = await applyFix(env, ctx, from, b.wine);
  return reply(r, r.error ? 400 : 200);
}
async function adminScans(req, env) {
  const reply = (o, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "content-type": "application/json", ...ADMIN_CORS } });
  if (req.method === "OPTIONS") return new Response(null, { headers: ADMIN_CORS });
  if (!env.ADMIN_KEY) return reply({ error: "Add a secret called ADMIN_KEY to the worker (Settings > Variables), then reload." }, 503);
  if (req.headers.get("x-jero-admin") !== env.ADMIN_KEY) return reply({ error: "Wrong password." }, 401);
  const all = async (q) => { try { return (await env.DB.prepare(q).all()).results || []; } catch (e) { return []; } };
  try { await pricesColumns(env); } catch (e) {}
  // each wine with the price phones found for it (the app keys prices by wine key + "|" + colour) and the shop's link
  let wines = await all(`SELECT w.key, w.name, w.producer, w.vintage, w.region, w.country, w.style, w.grapes, w.checked, w.scans,
      w.first_seen, w.last_seen, w.json, p.usd AS price_usd, p.source AS price_source, p.url AS price_url
    FROM wines w LEFT JOIN prices p ON p.key = w.key || '|' || lower(COALESCE(w.style, '')) ORDER BY w.last_seen DESC LIMIT 5000`);
  // the details phones found (aromas, palate, food, critics' scores, drinking window, fun fact) as plain columns
  for (const w of wines) {
    let d = {};
    try { d = JSON.parse(w.json || "{}") || {}; } catch (e) {}
    const list = v => Array.isArray(v) ? v.filter(Boolean).join(", ") : "";
    w.aromas = list(d.tasting_notes); w.palate = d.palate || ""; w.food = list(d.food);
    w.score = d.db_score || ""; w.critics = list(d.db_critics); w.drink_window = d.drink_window || ""; w.fun_fact = d.fun_fact || "";
    w.grape_percent = Array.isArray(d.grape_percent) ? d.grape_percent.join(", ") : "";
    if (!w.price_usd && d.price_low) { w.price_usd = d.price_high ? (d.price_low + d.price_high) / 2 : d.price_low; w.price_source = w.price_source || "Estimate (scan)"; }
    delete w.json;
  }
  if (!wines.length) wines = await all("SELECT key, name, producer, vintage, region, country, style, grapes, checked, scans, first_seen, last_seen FROM wines ORDER BY last_seen DESC LIMIT 5000");
  if (!wines.length) wines = await all("SELECT name, producer, vintage, region, country, style, scans, first_seen, last_seen FROM wines ORDER BY last_seen DESC LIMIT 5000");
  const days = await all("SELECT day, COUNT(*) AS phones, SUM(scans) AS scans FROM scan_days GROUP BY day ORDER BY day DESC LIMIT 90");
  const phones = await all("SELECT COUNT(DISTINCT device) AS n FROM scan_days");
  const ai = await all("SELECT day, COUNT(*) AS phones, SUM(calls) AS calls, ROUND(SUM(usd), 4) AS usd FROM claude_usage WHERE device != 'gemini' AND device NOT LIKE '%:menu' AND device != '*menu' GROUP BY day ORDER BY day DESC LIMIT 90");
  const aiPhones = await all("SELECT COUNT(DISTINCT device) AS n FROM claude_usage WHERE device != 'gemini' AND device NOT LIKE '%:menu' AND device != '*menu'");
  const services = await all("SELECT day, service, calls, cached, ROUND(usd, 4) AS usd FROM service_use ORDER BY day DESC, service LIMIT 6000");
  // for the dashboard: all-time totals per service, and phones per month (a phone scanning on many days counts once a month)
  const serviceTotals = await all("SELECT service, SUM(calls) AS calls, SUM(cached) AS cached, ROUND(SUM(usd), 4) AS usd FROM service_use GROUP BY service");
  const months = await all("SELECT substr(day, 1, 7) AS month, COUNT(DISTINCT device) AS phones, SUM(scans) AS scans FROM scan_days GROUP BY month ORDER BY month DESC LIMIT 24");
  const allDays = await all("SELECT day, COUNT(*) AS phones, SUM(scans) AS scans FROM scan_days GROUP BY day ORDER BY day DESC LIMIT 400");
  // wine lists per day, and the caps in force (Cloudflare variables, else the defaults) for the Pricing tab
  // where scans and lists come from (city from the internet connection, since 8 Dec), with the last time and its wines' keys
  await placeColumns(env);
  const places = {
    scans: await all(`SELECT country, region, city, COUNT(*) AS n, COUNT(DISTINCT device) AS phones, MAX(ts) AS last FROM scan_log
                      WHERE COALESCE(country, '') <> '' GROUP BY country, region, city ORDER BY n DESC LIMIT 400`),
    lists: await all(`SELECT ip_country AS country, ip_region AS region, ip_city AS city, COUNT(*) AS n, COUNT(DISTINCT device) AS phones, MAX(created) AS last
                      FROM menus WHERE COALESCE(ip_country, '') <> '' GROUP BY ip_country, ip_region, ip_city ORDER BY n DESC LIMIT 400`),
    recent: await all(`SELECT ts, key, name, producer, vintage, country, city, device FROM scan_log ORDER BY ts DESC LIMIT 300`),
  };
  // older scans and lists (before the city was kept): each phone's best guess, counted
  const guess = await placeGuesses(env);
  const est = {};
  const addEst = (dev) => { const g = guess[dev]; const k = g ? g.place + "|" + g.source : "Unknown|no clue";
    const o = est[k] || (est[k] = { place: g ? g.place : "Unknown", source: g ? g.source : "no clue", n: 0, phones: new Set() }); o.n++; o.phones.add(dev); };
  for (const r of await all("SELECT device FROM scan_log WHERE COALESCE(country, '') = ''")) addEst(r.device);
  for (const r of await all("SELECT device FROM menus WHERE COALESCE(ip_country, '') = ''")) addEst(r.device);
  places.estimated = Object.values(est).map((o) => ({ place: o.place, source: o.source, n: o.n, phones: o.phones.size })).sort((a, b) => b.n - a.n);
  places.recent = places.recent.map((r) => { const g = !r.country && guess[r.device];
    return { ts: r.ts, key: r.key, name: r.name, producer: r.producer, vintage: r.vintage, country: r.country, city: r.city, phone: r.device.slice(0, 6),
             guess: g ? g.place : "", source: g ? g.source : "" }; });
  // each wine's latest scan: where it was (SQLite takes the bare columns from the MAX(ts) row), else that phone's best guess
  places.byWine = {};
  for (const r of await all("SELECT key, country, city, device, MAX(ts) AS ts FROM scan_log WHERE COALESCE(key, '') <> '' GROUP BY key")) {
    if (r.country) places.byWine[r.key] = { country: r.country, city: r.city || "" };
    else if (guess[r.device]) places.byWine[r.key] = { guess: guess[r.device].place, source: guess[r.device].source };
  }
  const lists = await all("SELECT day, COUNT(*) AS lists, COUNT(DISTINCT device) AS phones, SUM(n_wines) AS wines FROM menus GROUP BY day ORDER BY day DESC LIMIT 400");
  const caps = { bottleDay: Number(env.DEVICE_DAILY_USD || 0.2), bottleDayTF: Number(env.TESTFLIGHT_DEVICE_DAILY_USD || 0.5), allDay: Number(env.GLOBAL_DAILY_USD || 5),
                 listMonth: Number(env.MENU_DEVICE_MONTHLY_USD || 3), listAllDay: Number(env.MENU_GLOBAL_DAILY_USD || 10),
                 geminiCalls: Number(env.GEMINI_DAILY_CALLS || 5000), lensDay: Number(env.LENS_DAILY_CALLS || 150), searchUSD: GROUNDING_USD, freeSearches: 5000 };
  return reply({ wines, days: allDays.length ? allDays : days, services, serviceTotals, months, phones: (phones[0] || {}).n || 0, ai,
                 aiPhones: (aiPhones[0] || {}).n || 0, lists, caps, places, at: Math.floor(Date.now() / 1000) });
}

// ---- Label photos (opt-in in the app: Settings > "Share label photos"). Needs an R2 bucket bound as PHOTOS; without it the route says so.
//   POST /photo?key=<wine key>  (header x-jero-device, body = JPEG, at most 400 KB) -> {"ok": true, "id"}
//   GET  /admin/photos  (ADMIN_KEY) -> list; GET /admin/photo?id=  (ADMIN_KEY) -> the JPEG
async function photoTable(env) {
  await env.DB.prepare("CREATE TABLE IF NOT EXISTS photos (id TEXT PRIMARY KEY, wine_key TEXT, device TEXT, day TEXT, bytes INTEGER, created INTEGER)").run();
}
async function savePhoto(req, env) {
  if (!env.PHOTOS) return json({ error: "Photo storage is not set up (bind an R2 bucket named PHOTOS)." }, 503);
  const device = String(req.headers.get("x-jero-device") || "").slice(0, 64);
  if (!/^[0-9A-Fa-f-]{20,64}$/.test(device)) return json({ error: "device" }, 400);
  const buf = await req.arrayBuffer();
  if (buf.byteLength < 2000 || buf.byteLength > 400000) return json({ error: "size" }, 400);
  const b = new Uint8Array(buf);
  if (!(b[0] === 0xFF && b[1] === 0xD8)) return json({ error: "Not a JPEG." }, 400);
  await photoTable(env);
  const d = day();
  const n = await env.DB.prepare("SELECT COUNT(*) AS n FROM photos WHERE day = ? AND device = ?").bind(d, device).first();
  if (n && n.n >= 20) return json({ error: "limit" }, 429);
  const tot = await env.DB.prepare("SELECT COALESCE(SUM(bytes), 0) AS s FROM photos").first();
  if (tot && tot.s > Number(env.PHOTOS_MAX_MB || 8000) * 1e6) return json({ error: "full" }, 507);
  const id = d + "/" + crypto.randomUUID() + ".jpg";
  await env.PHOTOS.put(id, buf, { httpMetadata: { contentType: "image/jpeg" } });
  const wk = clean(new URL(req.url).searchParams.get("key"), 300);
  await env.DB.prepare("INSERT INTO photos (id, wine_key, device, day, bytes, created) VALUES (?, ?, ?, ?, ?, ?)")
    .bind(id, wk, device, d, buf.byteLength, Math.floor(Date.now() / 1000)).run();
  await countUse(env, "photos", { usd: 0 });
  return json({ ok: true, id });
}
async function adminPhotos(req, env, path) {
  const ADMIN = { "access-control-allow-origin": "*", "access-control-allow-headers": "x-jero-admin, content-type", "access-control-allow-methods": "GET, OPTIONS" };
  if (req.method === "OPTIONS") return new Response(null, { headers: ADMIN });
  if (!env.ADMIN_KEY || req.headers.get("x-jero-admin") !== env.ADMIN_KEY) return new Response(JSON.stringify({ error: "Wrong password." }), { status: 401, headers: { "content-type": "application/json", ...ADMIN } });
  if (!env.PHOTOS) return new Response(JSON.stringify({ error: "Photo storage is not set up." }), { status: 503, headers: { "content-type": "application/json", ...ADMIN } });
  await photoTable(env);
  if (path === "/admin/photo") {
    const o = await env.PHOTOS.get(new URL(req.url).searchParams.get("id") || "");
    if (!o) return new Response("none", { status: 404, headers: ADMIN });
    return new Response(o.body, { headers: { "content-type": "image/jpeg", ...ADMIN } });
  }
  const dev = (new URL(req.url).searchParams.get("phone") || "").replace(/[^0-9A-Fa-f-]/g, "").slice(0, 64);
  const { results } = dev
    ? await env.DB.prepare("SELECT id, wine_key, day, bytes, substr(device, 1, 8) AS phone FROM photos WHERE device LIKE ? ORDER BY created DESC LIMIT 200").bind(dev + "%").all()
    : await env.DB.prepare("SELECT id, wine_key, day, bytes, substr(device, 1, 8) AS phone FROM photos ORDER BY created DESC LIMIT 500").all();
  const tot = await env.DB.prepare("SELECT COUNT(*) AS n, COALESCE(SUM(bytes), 0) AS s FROM photos").first();
  return new Response(JSON.stringify({ photos: results || [], count: tot.n, bytes: tot.s }), { headers: { "content-type": "application/json", ...ADMIN } });
}

// ---- Restaurant wine lists (owner, 7 Dec). The app sends each scanned list (the wines it read, the country, the currency) and its
// page photos (R2 bucket PHOTOS, keys menus/<id>/<n>.jpg). Nothing about the person: the install number only for the daily limit.
//   POST /menu {id, country, currency, restaurant, wines:[...], pages}   (app key, header x-jero-device)
//   POST /menu/page?id=&n=   body = JPEG (at most 900 KB)
//   GET  /menus/export?id=   (app key) -> {menu, wines}     POST /menu/fetched {id, done, note}  (app key; tools/menu_wines.py)
//   GET  /admin/menus  /admin/menu?id=  /admin/menu/page?id=&n=   POST /admin/menu/fetch?id=   (ADMIN_KEY; the owner's page)
// ---- Shop prices found by searching the web for a wine list's wines (owner, 8 Dec): kept per region (EU, UK, US… or the currency)
// so the next list with the same wine needs no search, and each is also offered to the shared `prices` table in dollars.
async function shopPriceTable(env) {
  await env.DB.prepare(`CREATE TABLE IF NOT EXISTS shop_prices (key TEXT, region TEXT, price REAL, currency TEXT, usd REAL, name TEXT,
    producer TEXT, vintage TEXT, url TEXT, source TEXT, hits INTEGER DEFAULT 0, updated INTEGER, PRIMARY KEY (key, region))`).run();
}
async function saveShopPrices(req, env) {
  let b;
  try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
  const region = clean(b.region, 8).toUpperCase();
  if (!/^[A-Z]{2,3}$/.test(region) || !Array.isArray(b.items)) return json({ error: "bad" }, 400);
  await shopPriceTable(env);
  await pricesColumns(env);
  const now = Math.floor(Date.now() / 1000);
  let n = 0;
  for (const it of b.items.slice(0, 80)) {
    const key = clean(it.key, 300), price = Number(it.price), usd = Number(it.usd);
    if (!key || !(price > 0 && price < 1e7)) continue;
    const url = /^https?:\/\//.test(String(it.url || "")) ? clean(it.url, 500) : null;
    await env.DB.prepare(`INSERT INTO shop_prices (key, region, price, currency, usd, name, producer, vintage, url, source, hits, updated)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?) ON CONFLICT(key, region) DO UPDATE SET price = excluded.price, currency = excluded.currency,
        usd = excluded.usd, url = COALESCE(excluded.url, url), source = excluded.source, updated = excluded.updated`)
      .bind(key, region, price, clean(it.currency, 3), usd > 0 ? usd : null, clean(it.name), clean(it.producer), clean(it.vintage, 12), url,
            clean(it.source, 40) || "Web search", now).run();
    // the shared dollar price (key = wine key + "|" + colour, as the app's cloudKey), only where nothing better is known
    if (usd > 0 && usd < 200000) {
      const ex = await env.DB.prepare("SELECT rank FROM prices WHERE key = ?").bind(key).first();
      if (!ex || ex.rank <= RANK.Shop)
        await env.DB.prepare(`INSERT INTO prices (key, name, producer, vintage, usd, low, high, source, rank, hits, updated, url)
            VALUES (?, ?, ?, ?, ?, ?, ?, 'Shop price', ?, 1, ?, ?) ON CONFLICT(key) DO UPDATE SET usd = excluded.usd, low = excluded.low,
            high = excluded.high, source = excluded.source, rank = excluded.rank, updated = excluded.updated, url = COALESCE(excluded.url, url)`)
          .bind(key, clean(it.name), clean(it.producer), clean(it.vintage, 12), usd, usd * 0.85, usd * 1.2,
                RANK.Shop, now, url).run();
    }
    n++;
  }
  return json({ ok: true, saved: n });
}
async function lookupShopPrices(req, env) {
  let b;
  try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
  const region = clean(b.region, 8).toUpperCase();
  const keys = (Array.isArray(b.keys) ? b.keys : []).slice(0, 120).map((k) => clean(k, 300)).filter(Boolean);
  if (!region || !keys.length) return json({ prices: {} });
  await shopPriceTable(env);
  const since = Math.floor(Date.now() / 1000) - 180 * 86400;    // prices older than six months are searched again
  const out = {};
  for (let i = 0; i < keys.length; i += 40) {
    const part = keys.slice(i, i + 40);
    const { results } = await env.DB.prepare(`SELECT key, price, currency, url FROM shop_prices WHERE region = ? AND updated > ?
        AND key IN (${part.map(() => "?").join(",")})`).bind(region, since, ...part).all();
    for (const r of results || []) out[r.key] = { price: r.price, currency: r.currency, url: r.url };
  }
  const found = Object.keys(out);
  if (found.length) await env.DB.prepare(`UPDATE shop_prices SET hits = hits + 1 WHERE region = ? AND key IN (${found.map(() => "?").join(",")})`)
    .bind(region, ...found).run();
  return json({ prices: out });
}

async function menuTable(env) {
  await env.DB.prepare(`CREATE TABLE IF NOT EXISTS menus (id TEXT PRIMARY KEY, device TEXT, day TEXT, country TEXT, currency TEXT,
    restaurant TEXT, n_wines INTEGER, pages INTEGER DEFAULT 0, json TEXT, created INTEGER, fetch_state TEXT DEFAULT '', fetch_note TEXT DEFAULT '')`).run();
}
async function saveMenu(req, env) {
  const device = String(req.headers.get("x-jero-device") || "").slice(0, 64);
  if (!/^[0-9A-Fa-f-]{20,64}$/.test(device)) return json({ error: "device" }, 400);
  let b;
  try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
  const id = clean(b.id, 40);
  if (!/^[0-9A-Fa-f-]{36}$/.test(id) || !Array.isArray(b.wines) || !b.wines.length) return json({ error: "bad" }, 400);
  await menuTable(env);
  const d = day();
  const n = await env.DB.prepare("SELECT COUNT(*) AS n FROM menus WHERE day = ? AND device = ?").bind(d, device).first();
  if (n && n.n >= 20) return json({ error: "limit" }, 429);
  const wines = JSON.stringify(b.wines.slice(0, 600)).slice(0, 900000);
  await env.DB.prepare(`INSERT INTO menus (id, device, day, country, currency, restaurant, n_wines, pages, json, created)
      VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?, ?) ON CONFLICT(id) DO UPDATE SET country = excluded.country, currency = excluded.currency,
      restaurant = excluded.restaurant, n_wines = excluded.n_wines, json = excluded.json`)
    .bind(id, device, d, clean(b.country, 60), clean(b.currency, 3), clean(b.restaurant, 120), Math.min(b.wines.length, 600), wines,
          Math.floor(Date.now() / 1000)).run();
  try {
    await placeColumns(env);
    const pl = placeOf(req);
    await env.DB.prepare("UPDATE menus SET ip_country = ?, ip_region = ?, ip_city = ? WHERE id = ? AND COALESCE(ip_country, '') = ''").bind(pl.country, pl.region, pl.city, id).run();
  } catch (e) {}
  await countUse(env, "menus", { usd: 0 });
  return json({ ok: true });
}
async function saveMenuPage(req, env, url) {
  if (!env.PHOTOS) return json({ error: "Photo storage is not set up (bind an R2 bucket named PHOTOS)." }, 503);
  const id = clean(url.searchParams.get("id"), 40), n = Number(url.searchParams.get("n"));
  if (!/^[0-9A-Fa-f-]{36}$/.test(id) || !(n >= 0 && n < 6)) return json({ error: "bad" }, 400);
  await menuTable(env);
  const row = await env.DB.prepare("SELECT pages FROM menus WHERE id = ?").bind(id).first();
  if (!row) return json({ error: "Send the list first." }, 404);
  const buf = await req.arrayBuffer();
  const b = new Uint8Array(buf);
  if (buf.byteLength < 2000 || buf.byteLength > 900000 || !(b[0] === 0xFF && b[1] === 0xD8)) return json({ error: "size" }, 400);
  await env.PHOTOS.put(`menus/${id}/${n}.jpg`, buf, { httpMetadata: { contentType: "image/jpeg" } });
  await env.DB.prepare("UPDATE menus SET pages = MAX(pages, ?) WHERE id = ?").bind(n + 1, id).run();
  return json({ ok: true });
}
async function adminMenus(req, env, ctx, url) {
  const reply = (o, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "content-type": "application/json", ...ADMIN_CORS } });
  if (req.method === "OPTIONS") return new Response(null, { headers: ADMIN_CORS });
  if (!env.ADMIN_KEY) return reply({ error: "Add a secret called ADMIN_KEY to the worker (Settings > Variables), then reload." }, 503);
  if (req.headers.get("x-jero-admin") !== env.ADMIN_KEY) return reply({ error: "Wrong password." }, 401);
  await menuTable(env);
  const id = clean(url.searchParams.get("id"), 40);
  if (url.pathname === "/admin/menu/page") {
    if (!env.PHOTOS) return reply({ error: "Photo storage is not set up." }, 503);
    const o = await env.PHOTOS.get(`menus/${id}/${Number(url.searchParams.get("n")) || 0}.jpg`);
    if (!o) return new Response("none", { status: 404, headers: ADMIN_CORS });
    return new Response(o.body, { headers: { "content-type": "image/jpeg", ...ADMIN_CORS } });
  }
  if (url.pathname === "/admin/menu/fetch" && req.method === "POST") {
    // the owner asks for every wine on this list to be looked up: menu-wines.yml does it (started here when the worker has a
    // GITHUB_TOKEN, else run it by hand with this id)
    await env.DB.prepare("UPDATE menus SET fetch_state = 'requested' WHERE id = ?").bind(id).run();
    let started = false;
    if (env.GITHUB_TOKEN) {
      const repo = env.GITHUB_REPO || "ralphgeb/Jeroboam";
      const r = await fetch(`https://api.github.com/repos/${repo}/actions/workflows/menu-wines.yml/dispatches`, {
        method: "POST",
        headers: { "authorization": `Bearer ${env.GITHUB_TOKEN}`, "accept": "application/vnd.github+json",
                   "x-github-api-version": "2022-11-28", "user-agent": "jero-worker", "content-type": "application/json" },
        body: JSON.stringify({ ref: "main", inputs: { menu: id } }),
      }).catch(() => null);
      started = !!(r && r.status < 300);
    }
    return reply({ ok: true, started });
  }
  if (url.pathname === "/admin/menu") {
    const row = await env.DB.prepare("SELECT * FROM menus WHERE id = ?").bind(id).first();
    if (!row) return reply({ error: "none" }, 404);
    let wines = [];
    try { wines = JSON.parse(row.json || "[]"); } catch (e) {}
    delete row.json; delete row.device;
    // which of the list's wines the wine table already knows (looked up by a phone or by the agent)
    for (const w of wines) {
      const k = wineKey(w);
      const hit = await env.DB.prepare("SELECT json, checked FROM wines WHERE key = ?").bind(k).first();
      w.key = k; w.known = !!hit; w.checked = hit ? hit.checked : 0;
      if (hit && hit.json) { try { const j = JSON.parse(hit.json); w.details = { grapes: j.grapes, drinkWindow: j.drinkWindow, funFact: j.funFact, aromas: j.aromas }; } catch (e) {} }
    }
    return reply({ menu: row, wines });
  }
  const { results } = await env.DB.prepare(`SELECT id, day, country, currency, restaurant, n_wines, pages, fetch_state, fetch_note, created
    FROM menus ORDER BY created DESC LIMIT 500`).all();
  // shop prices found by the lists' web searches, and how often a later list reused one for free
  await shopPriceTable(env);
  const sp = await env.DB.prepare("SELECT COUNT(*) AS n, COALESCE(SUM(hits), 0) AS hits FROM shop_prices").first();
  const regions = (await env.DB.prepare("SELECT region, COUNT(*) AS n FROM shop_prices GROUP BY region ORDER BY n DESC").all()).results || [];
  return reply({ menus: results || [], shopPrices: { n: sp ? sp.n : 0, reused: sp ? sp.hits : 0, regions } });
}

// ---- Anonymous app use: one row per install number and day, replaced as the day goes on. No country or location is kept.   POST /usage {day, seconds, sessions, tabs, events,
// version, plus, tf}   GET /admin/usage (ADMIN_KEY) -> totals by day, country, tab and feature
async function usageTable(env) {
  await env.DB.prepare(`CREATE TABLE IF NOT EXISTS usage_days (day TEXT NOT NULL, device TEXT NOT NULL, country TEXT, seconds INTEGER,
    sessions INTEGER, tabs TEXT, events TEXT, version TEXT, plus INTEGER, tf INTEGER, PRIMARY KEY (day, device))`).run();
  // level, XP and test results (owner, 7 Dec), added once
  const m = await env.DB.prepare("SELECT v FROM jero_meta WHERE k = 'usage_progress_v3'").first().catch(() => null);
  if (!m) {
    for (const c of ["progress TEXT", "exams TEXT", "lessons TEXT", "cards TEXT", "quits TEXT", "visits TEXT"]) { try { await env.DB.prepare("ALTER TABLE usage_days ADD COLUMN " + c).run(); } catch (e) {} }
    await env.DB.prepare("CREATE TABLE IF NOT EXISTS jero_meta (k TEXT PRIMARY KEY, v TEXT)").run();
    await env.DB.prepare("INSERT OR REPLACE INTO jero_meta (k, v) VALUES ('usage_progress_v3', '1')").run();
  }
}
async function saveUsage(req, env) {
  const device = String(req.headers.get("x-jero-device") || "").slice(0, 64);
  if (!/^[0-9A-Fa-f-]{20,64}$/.test(device)) return json({ error: "device" }, 400);
  let b;
  try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
  const d = clean(b.day, 10);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(d)) return json({ error: "day" }, 400);
  const small = (o) => { const out = {}; for (const [k, v] of Object.entries(o || {}).slice(0, 150)) out[clean(k, 40)] = Math.max(0, Math.min(Number(v) || 0, 86400)); return JSON.stringify(out); };
  const num = (v, max) => Math.max(0, Math.min(Number(v) || 0, max));
  const exams = (Array.isArray(b.exams) ? b.exams : []).slice(0, 50).map((e) => ({ level: num(e.level, 9), score: num(e.score, 100),
    questions: num(e.questions, 200), time: clean(e.time, 5) }));
  const pr = b.progress || {};
  const progress = { xp: num(pr.xp, 1e7), streak: num(pr.streak, 1e4), bestStreak: num(pr.bestStreak, 1e4), startLevel: num(pr.startLevel, 9),
    lessons: num(pr.lessons, 1e4), perfect: num(pr.perfect, 1e4), answered: num(pr.answered, 1e7), correct: num(pr.correct, 1e7),
    practice: num(pr.practice, 1e5), badges: num(pr.badges, 500), xpToday: num(pr.xpToday, 1e5),
    settings: (() => { const o = {}; for (const [k, v] of Object.entries(pr.settings || {}).slice(0, 20)) o[clean(k, 20)] = typeof v === "boolean" ? v : typeof v === "number" ? num(v, 1e4) : clean(v, 20); return o; })(),
    levels: (Array.isArray(pr.levels) ? pr.levels : []).slice(0, 9).map((l) => ({ level: num(l.level, 9), done: num(l.done, 1e3), total: num(l.total, 1e3), open: !!l.open })) };
  const cards = {};
  for (const [k, v] of Object.entries(b.cards || {}).slice(0, 300)) if (Array.isArray(v)) cards[clean(k, 60)] = [num(v[0], 1e4), num(v[1], 1e4), clean((b.texts || {})[k], 90)];
  const quits = {};
  for (const [k, v] of Object.entries(b.quits || {}).slice(0, 100)) quits[clean(k, 70)] = num(v, 1e4);
  const visits = (Array.isArray(b.visits) ? b.visits : []).slice(0, 60).map((v) => [clean(v[0], 5), num(v[1], 86400)]);
  const lessons = {};
  for (const [k, v] of Object.entries(b.lessonScores || {}).slice(0, 200)) lessons[clean(k, 60)] = num(v, 100);
  await usageTable(env);
  await env.DB.prepare(`INSERT INTO usage_days (day, device, country, seconds, sessions, tabs, events, version, plus, tf, progress, exams, lessons, cards, quits, visits) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(day, device) DO UPDATE SET country = excluded.country, seconds = excluded.seconds, sessions = excluded.sessions, tabs = excluded.tabs,
      events = excluded.events, version = excluded.version, plus = excluded.plus, tf = excluded.tf, progress = excluded.progress, exams = excluded.exams,
      lessons = excluded.lessons, cards = excluded.cards, quits = excluded.quits, visits = excluded.visits`)
    .bind(d, device, "", Math.min(Number(b.seconds) || 0, 86400), Math.min(Number(b.sessions) || 0, 500),
          small(b.tabs), small(b.events), clean(b.version, 12), b.plus ? 1 : 0, b.tf ? 1 : 0,
          b.progress ? JSON.stringify(progress) : null, JSON.stringify(exams), JSON.stringify(lessons), JSON.stringify(cards), JSON.stringify(quits), JSON.stringify(visits)).run();
  return json({ ok: true });
}
async function adminUsage(req, env) {
  const reply = (o, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "content-type": "application/json", ...ADMIN_CORS } });
  if (req.method === "OPTIONS") return new Response(null, { headers: ADMIN_CORS });
  if (!env.ADMIN_KEY) return reply({ error: "Add a secret called ADMIN_KEY to the worker (Settings > Variables), then reload." }, 503);
  if (req.headers.get("x-jero-admin") !== env.ADMIN_KEY) return reply({ error: "Wrong password." }, 401);
  await usageTable(env);
  const days = Math.max(1, Math.min(Number(new URL(req.url).searchParams.get("days")) || 30, 400));
  // ?today=1: today only (the page's Today button); else the last `days` days
  const since = new URL(req.url).searchParams.get("today") === "1" ? day() : new Date(Date.now() - days * 864e5).toISOString().slice(0, 10);
  const { results } = await env.DB.prepare("SELECT day, device, country, seconds, sessions, tabs, events, version, plus, tf, progress, exams, lessons, cards, quits, visits FROM usage_days WHERE day >= ? ORDER BY day").bind(since).all();
  const cardsAll = {}, quitsAll = {}, perPhone = {}, byDay = {}, byCountry = {}, tabs = {}, events = {}, versions = {}, devices = new Set(), plusDevices = new Set();
  for (const r of results || []) {
    devices.add(r.device); if (r.plus) plusDevices.add(r.device);
    const dd = byDay[r.day] || (byDay[r.day] = { day: r.day, phones: 0, seconds: 0, sessions: 0 });
    dd.phones++; dd.seconds += r.seconds || 0; dd.sessions += r.sessions || 0;
    const c = byCountry[r.country || "?"] || (byCountry[r.country || "?"] = { country: r.country || "?", phones: new Set(), seconds: 0 });
    c.phones.add(r.device); c.seconds += r.seconds || 0;
    try { for (const [k, v] of Object.entries(JSON.parse(r.tabs || "{}"))) tabs[k] = (tabs[k] || 0) + v; } catch (e) {}
    try { for (const [k, v] of Object.entries(JSON.parse(r.events || "{}"))) events[k] = (events[k] || 0) + v; } catch (e) {}
    versions[r.version || "?"] = (versions[r.version || "?"] || 0) + 1;
    // each phone on its own (owner, 7 Dec): totals + every day it was used
    const p = perPhone[r.device] || (perPhone[r.device] = { phone: r.device.slice(0, 8), first: r.day, last: r.day, days: 0, seconds: 0,
      sessions: 0, tabs: {}, events: {}, version: "", plus: 0, tf: 0, daily: [], progress: null, exams: [] });
    p.days++; p.seconds += r.seconds || 0; p.sessions += r.sessions || 0;
    if (r.day < p.first) p.first = r.day;
    if (r.day >= p.last) { p.last = r.day; p.version = r.version || ""; p.plus = r.plus ? 1 : 0; p.tf = r.tf ? 1 : 0; }
    let t = {}, ev = {}, ex = [], ls = {};
    try { t = JSON.parse(r.tabs || "{}"); } catch (e) {}
    try { ev = JSON.parse(r.events || "{}"); } catch (e) {}
    try { ex = JSON.parse(r.exams || "[]"); } catch (e) {}
    try { ls = JSON.parse(r.lessons || "{}"); } catch (e) {}
    try { if (r.progress) p.progress = JSON.parse(r.progress); } catch (e) {}   // rows come oldest first: the last one wins
    for (const e of ex) p.exams.push({ day: r.day, ...e });
    // every phone's questions and quits, added up (hardest questions, where people give up)
    try { for (const [k, v] of Object.entries(JSON.parse(r.cards || "{}"))) {
      const c = cardsAll[k] || (cardsAll[k] = { id: k, text: "", asked: 0, wrong: 0, phones: new Set() });
      c.asked += v[0] || 0; c.wrong += v[1] || 0; if (v[2]) c.text = v[2]; c.phones.add(r.device);
    } } catch (e) {}
    try { for (const [k, v] of Object.entries(JSON.parse(r.quits || "{}"))) {
      const at = k.lastIndexOf("@"), what = k.slice(0, at), pos = k.slice(at + 1);
      const q = quitsAll[what] || (quitsAll[what] = { what, times: 0, at: {} });
      q.times += v; q.at[pos] = (q.at[pos] || 0) + v;
    } } catch (e) {}
    for (const [k, v] of Object.entries(t)) p.tabs[k] = (p.tabs[k] || 0) + v;
    for (const [k, v] of Object.entries(ev)) p.events[k] = (p.events[k] || 0) + v;
    let vs = [];
    try { vs = JSON.parse(r.visits || "[]"); } catch (e) {}
    p.daily.push({ day: r.day, seconds: r.seconds || 0, sessions: r.sessions || 0, tabs: t, events: ev, exams: ex, lessons: ls, visits: vs });
  }
  for (const p of Object.values(perPhone)) p.daily.sort((a, b) => b.day.localeCompare(a.day));
  // label scans per phone (counted by the worker since 28 Nov, so older builds count too) and label photos kept
  try {
    const sc = await env.DB.prepare("SELECT device, day, scans FROM scan_days WHERE day >= ?").bind(since).all();
    for (const r of sc.results || []) {
      const p = perPhone[r.device] || (perPhone[r.device] = { phone: r.device.slice(0, 8), first: r.day, last: r.day, days: 0, seconds: 0,
        sessions: 0, tabs: {}, events: {}, version: "", plus: 0, tf: 0, daily: [], progress: null, exams: [], noUsage: true });
      p.scans = (p.scans || 0) + (r.scans || 0);
      (p.scanDays || (p.scanDays = {}))[r.day] = r.scans;
      if (r.day < p.first) p.first = r.day;
      if (r.day > p.last) p.last = r.day;
    }
    const ph = await env.DB.prepare("SELECT device, COUNT(*) AS n FROM photos WHERE day >= ? GROUP BY device").bind(since).all();
    for (const r of ph.results || []) if (perPhone[r.device]) perPhone[r.device].photos = r.n;
  } catch (e) {}
  // every scan with its time (label scans since this worker, wine lists since 7 Dec): the per-phone history
  const sinceTs = Math.floor(Date.parse(since + "T00:00:00Z") / 1000);
  try {
    await placeColumns(env);
    const sl = await env.DB.prepare("SELECT ts, device, key, name, producer, vintage, country, city FROM scan_log WHERE ts >= ? ORDER BY ts DESC LIMIT 5000").bind(sinceTs).all();
    for (const r of sl.results || []) {
      const p = perPhone[r.device]; if (!p) continue;
      (p.history || (p.history = [])).push({ ts: r.ts, kind: "label", key: r.key, name: [r.producer, r.name, r.vintage].filter(Boolean).join(" "), place: placeText(r) });
      if (r.country && !p.place) p.place = placeText(r);
    }
  } catch (e) {}
  try {
    const ml = await env.DB.prepare("SELECT id, device, created, restaurant, n_wines, country, ip_country, ip_city FROM menus WHERE created >= ? ORDER BY created DESC LIMIT 2000").bind(sinceTs).all();
    for (const r of ml.results || []) {
      const p = perPhone[r.device]; if (!p) continue;
      const place = placeText({ city: r.ip_city, country: r.ip_country });
      (p.history || (p.history = [])).push({ ts: r.created, kind: "list", id: r.id, name: (r.restaurant || "Wine list") + " · " + r.n_wines + " wines" + (r.country ? " · " + r.country : ""), place });
      if (place && !p.place) p.place = place;
    }
  } catch (e) {}
  // phones with no city yet: their best guess (marked with its source)
  try { const g = await placeGuesses(env); for (const [dev, p] of Object.entries(perPhone)) if (!p.place && g[dev]) p.place = g[dev].place + " (" + g[dev].source + ")"; } catch (e) {}
  // the first day each phone was ever seen (any period), for retention
  try {
    const f = await env.DB.prepare("SELECT device, MIN(day) AS first FROM usage_days GROUP BY device").all();
    for (const r of f.results || []) if (perPhone[r.device]) perPhone[r.device].firstEver = r.first;
    const all = await env.DB.prepare("SELECT device, day FROM usage_days WHERE day >= ?").bind(new Date(Date.now() - 400 * 864e5).toISOString().slice(0, 10)).all();
    var everDays = {};
    for (const r of all.results || []) (everDays[r.device] || (everDays[r.device] = [])).push(r.day);
    for (const [d, list] of Object.entries(everDays)) if (perPhone[d]) perPhone[d].allDays = list.sort();
    // phones first seen in the period but with no row in it are impossible; cohorts are built on the page from firstEver + allDays
  } catch (e) {}
  return reply({
    days: Object.values(byDay).sort((a, b) => b.day.localeCompare(a.day)),
    countries: Object.values(byCountry).map((c) => ({ country: c.country, phones: c.phones.size, seconds: c.seconds })).sort((a, b) => b.phones - a.phones),
    tabs, events, versions, phones: devices.size, plusPhones: plusDevices.size, since,
    each: Object.values(perPhone).sort((a, b) => b.seconds - a.seconds),
    cards: Object.values(cardsAll).map((c) => ({ id: c.id, text: c.text, asked: c.asked, wrong: c.wrong, phones: c.phones.size })).filter((c) => c.asked >= 1)
      .sort((a, b) => b.wrong / b.asked - a.wrong / a.asked || b.asked - a.asked).slice(0, 300),
    quits: Object.values(quitsAll).sort((a, b) => b.times - a.times).slice(0, 200),
  });
}

// ---- App Store numbers for the owner's page (App Store tab). asc-metrics.yml (GitHub, daily) reads Apple's sales and
// subscription reports and POSTs one summary here; the page GETs it. Both need the ADMIN_KEY password.
//   POST /admin/metrics {updated, app, days: [...]}     GET /admin/metrics -> the same
async function adminMetrics(req, env) {
  const reply = (o, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "content-type": "application/json", ...ADMIN_CORS } });
  if (req.method === "OPTIONS") return new Response(null, { headers: ADMIN_CORS });
  if (!env.ADMIN_KEY) return reply({ error: "Add a secret called ADMIN_KEY to the worker (Settings > Variables), then reload." }, 503);
  if (req.headers.get("x-jero-admin") !== env.ADMIN_KEY) return reply({ error: "Wrong password." }, 401);
  await env.DB.prepare("CREATE TABLE IF NOT EXISTS jero_meta (k TEXT PRIMARY KEY, v TEXT)").run();
  if (req.method === "POST") {
    const body = await req.text();
    if (body.length > 900000) return reply({ error: "too big" }, 413);
    try { JSON.parse(body); } catch (e) { return reply({ error: "json" }, 400); }
    await env.DB.prepare("INSERT INTO jero_meta (k, v) VALUES ('asc_metrics', ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v").bind(body).run();
    return reply({ ok: true });
  }
  const row = await env.DB.prepare("SELECT v FROM jero_meta WHERE k = 'asc_metrics'").first();
  return new Response(row ? row.v : JSON.stringify({ days: [], none: true }), { headers: { "content-type": "application/json", ...ADMIN_CORS } });
}

// ---- tracked links for posts (Reddit etc.): https://<worker>/go/<name> counts the click and sends the person on.
// Kept per click: time, rough place (Cloudflare's country/city of the connection), phone or computer, the site it came from,
// and whether it was a link-preview robot (Reddit, Facebook, Slack… fetch the link to draw a preview; not counted as people).
// No IP address and nothing that identifies a person. Links are made on the owner's page (POST /admin/links, ADMIN_KEY).
const BOT_UA = /bot|crawl|spider|preview|facebookexternalhit|embedly|slack|discord|whatsapp|telegram|twitter|skype|curl|wget|python|headless|monitor/i;
async function linkTables(env) {
  await env.DB.prepare("CREATE TABLE IF NOT EXISTS links (slug TEXT PRIMARY KEY, url TEXT NOT NULL, note TEXT DEFAULT '', created INTEGER)").run();
  await env.DB.prepare(`CREATE TABLE IF NOT EXISTS link_clicks (ts INTEGER NOT NULL, slug TEXT NOT NULL, country TEXT, region TEXT, city TEXT,
                        kind TEXT, os TEXT, ref TEXT, bot INTEGER DEFAULT 0, visitor TEXT)`).run();
  await env.DB.prepare("CREATE INDEX IF NOT EXISTS link_clicks_slug ON link_clicks (slug, ts)").run();
}
async function goLink(req, env, ctx, slug) {
  let row = null;
  try { row = await env.DB.prepare("SELECT url FROM links WHERE slug = ?").bind(slug).first(); } catch (e) {}
  if (!row) return new Response("This link does not exist.", { status: 404, headers: { "content-type": "text/plain; charset=utf-8" } });
  const ua = req.headers.get("user-agent") || "", p = placeOf(req);
  const os = /iPhone|iPad|iPod/i.test(ua) ? "iOS" : /Android/i.test(ua) ? "Android" : /Macintosh|Mac OS X/i.test(ua) ? "Mac" : /Windows/i.test(ua) ? "Windows" : /Linux|CrOS/i.test(ua) ? "Linux" : "Other";
  const kind = /Mobi|iPhone|Android/i.test(ua) ? "phone" : /iPad|Tablet/i.test(ua) ? "tablet" : "computer";
  let ref = ""; try { ref = new URL(req.headers.get("referer") || "").hostname.replace(/^www\./, ""); } catch (e) {}
  if (/reddit/i.test(ua)) ref = ref || "reddit app";
  // same browser twice in a day = one visitor: a hash of the connection + browser + day, never stored in the clear
  const raw = (req.headers.get("cf-connecting-ip") || "") + "|" + ua + "|" + day();
  const visitor = [...new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(raw)))].slice(0, 6).map((b) => b.toString(16).padStart(2, "0")).join("");
  ctx.waitUntil(env.DB.prepare("INSERT INTO link_clicks (ts, slug, country, region, city, kind, os, ref, bot, visitor) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
    .bind(Math.floor(Date.now() / 1000), slug, p.country, p.region, p.city, kind, os, clean(ref, 80), BOT_UA.test(ua) ? 1 : 0, visitor).run().catch(() => {}));
  return new Response(null, { status: 302, headers: { location: row.url, "cache-control": "no-store" } });
}
//   GET  /admin/links                         every link with its clicks (people / robots), last 300 clicks
//   POST /admin/links {slug, url, note}       make or change a link;  {slug, remove: true} deletes it and its clicks
async function adminLinks(req, env) {
  const reply = (o, s = 200) => new Response(JSON.stringify(o), { status: s, headers: { "content-type": "application/json", ...ADMIN_CORS } });
  if (req.method === "OPTIONS") return new Response(null, { headers: ADMIN_CORS });
  if (!env.ADMIN_KEY || req.headers.get("x-jero-admin") !== env.ADMIN_KEY) return reply({ error: "Wrong password." }, 401);
  await linkTables(env);
  if (req.method === "POST") {
    const b = await req.json().catch(() => ({}));
    const slug = String(b.slug || "").toLowerCase().replace(/[^a-z0-9-]/g, "").slice(0, 40);
    if (!slug) return reply({ error: "Give the link a short name (letters, numbers, dashes)." }, 400);
    if (b.remove) {
      await env.DB.prepare("DELETE FROM links WHERE slug = ?").bind(slug).run();
      await env.DB.prepare("DELETE FROM link_clicks WHERE slug = ?").bind(slug).run();
      return reply({ ok: true });
    }
    let u; try { u = new URL(String(b.url || "")); } catch (e) { return reply({ error: "The destination must be a full web address (https://…)." }, 400); }
    if (u.protocol !== "https:") return reply({ error: "The destination must start with https://" }, 400);
    await env.DB.prepare("INSERT INTO links (slug, url, note, created) VALUES (?, ?, ?, ?) ON CONFLICT(slug) DO UPDATE SET url = excluded.url, note = excluded.note")
      .bind(slug, u.toString(), clean(b.note || "", 120), Math.floor(Date.now() / 1000)).run();
    return reply({ ok: true, slug });
  }
  const all = async (q, ...a) => { try { return (await env.DB.prepare(q).bind(...a).all()).results || []; } catch (e) { return []; } };
  const links = await all(`SELECT l.slug, l.url, l.note, l.created,
      (SELECT COUNT(*) FROM link_clicks c WHERE c.slug = l.slug AND c.bot = 0) AS clicks,
      (SELECT COUNT(DISTINCT visitor) FROM link_clicks c WHERE c.slug = l.slug AND c.bot = 0) AS people,
      (SELECT COUNT(*) FROM link_clicks c WHERE c.slug = l.slug AND c.bot = 1) AS bots,
      (SELECT MAX(ts) FROM link_clicks c WHERE c.slug = l.slug AND c.bot = 0) AS last
    FROM links l ORDER BY l.created DESC`);
  const clicks = await all("SELECT ts, slug, country, region, city, kind, os, ref, bot, visitor FROM link_clicks ORDER BY ts DESC LIMIT 2000");
  return reply({ links, clicks, at: Math.floor(Date.now() / 1000) });
}

export default {
  async fetch(req, env, ctx) {
    if (new URL(req.url).pathname.startsWith("/go/")) return goLink(req, env, ctx, decodeURIComponent(new URL(req.url).pathname.slice(4)).toLowerCase().replace(/[^a-z0-9-]/g, ""));
    if (new URL(req.url).pathname === "/admin/links") return adminLinks(req, env);
    if (new URL(req.url).pathname === "/admin/metrics") return adminMetrics(req, env);
    if (new URL(req.url).pathname === "/admin/photos" || new URL(req.url).pathname === "/admin/photo") return adminPhotos(req, env, new URL(req.url).pathname);
    if (new URL(req.url).pathname === "/admin/scans") return adminScans(req, env);
    if (new URL(req.url).pathname === "/admin/scancost") return adminScanCost(req, env, new URL(req.url));
    if (new URL(req.url).pathname === "/admin/searches") return adminSearches(req, env, new URL(req.url));
    if (new URL(req.url).pathname.startsWith("/admin/menu")) return adminMenus(req, env, ctx, new URL(req.url));
    if (new URL(req.url).pathname === "/admin/usage") return adminUsage(req, env);
    if (new URL(req.url).pathname === "/admin/fix") return adminFix(req, env, ctx);
    if (req.headers.get("x-jero-key") !== env.API_KEY) return json({ error: "no" }, 401);
    const url = new URL(req.url);

    if (url.pathname === "/photo" && req.method === "POST") return savePhoto(req, env);
    if (url.pathname === "/shopprices" && req.method === "POST") return saveShopPrices(req, env);
    if (url.pathname === "/shopprices/lookup" && req.method === "POST") return lookupShopPrices(req, env);
    if (url.pathname === "/menu" && req.method === "POST") return saveMenu(req, env);
    if (url.pathname === "/usage" && req.method === "POST") return saveUsage(req, env);
    if (url.pathname === "/menu/page" && req.method === "POST") return saveMenuPage(req, env, url);
    if (url.pathname === "/menus/export") {
      await menuTable(env);
      const id = clean(url.searchParams.get("id"), 40);
      const rows = id ? [await env.DB.prepare("SELECT * FROM menus WHERE id = ?").bind(id).first()].filter(Boolean)
                      : ((await env.DB.prepare("SELECT * FROM menus WHERE fetch_state = 'requested' ORDER BY created LIMIT 20").all()).results || []);
      return json({ menus: rows.map((r) => { let w = []; try { w = JSON.parse(r.json || "[]"); } catch (e) {} delete r.json; delete r.device;
                                              return { ...r, wines: w.map((x) => ({ ...x, key: wineKey(x) })) }; }) });
    }
    if (url.pathname === "/menu/fetched" && req.method === "POST") {
      await menuTable(env);
      let b; try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
      await env.DB.prepare("UPDATE menus SET fetch_state = ?, fetch_note = ? WHERE id = ?")
        .bind(b.done ? "done" : "partial", clean(b.note, 300), clean(b.id, 40)).run();
      return json({ ok: true });
    }
    if (url.pathname === "/claude/ping") return json({ ok: true, key: !!env.ANTHROPIC_API_KEY });
    if (url.pathname === "/gemini/ping") {
      const model = env.GEMINI_API_KEY ? (env.GEMINI_MODEL || (await geminiModel(env))) : null;
      const lite = env.GEMINI_API_KEY ? await geminiModel(env, true) : null;
      return json({ ok: true, key: !!env.GEMINI_API_KEY, model, lite });
    }
    if (url.pathname === "/gemini") {
      if (req.method !== "POST") return json({ error: "method" }, 405);
      return gemini(req, env);
    }
    if (url.pathname === "/vision/ping") return json({ ok: true, key: !!env.GOOGLE_VISION_KEY });
    if (url.pathname === "/search/ping") return json({ ok: true, key: !!env.BRAVE_API_KEY });
    if (url.pathname === "/search") {
      if (req.method !== "POST") return json({ error: "method" }, 405);
      return braveSearch(req, env);
    }
    if (url.pathname === "/lens/ping") return json({ ok: true, key: !!env.SERPAPI_KEY });
    if (url.pathname === "/lens") {
      if (req.method !== "POST") return json({ error: "method" }, 405);
      return lens(req, env);
    }
    if (url.pathname === "/vision") {
      if (req.method !== "POST") return json({ error: "method" }, 405);
      return vision(req, env);
    }
    if (url.pathname === "/claude") {
      if (req.method !== "POST") return json({ error: "method" }, 405);
      return claude(req, env);
    }

    // ---- wines: every scan adds to a counter and keeps what Claude found out (so the next person's scan costs nothing)
    //   GET  /wine?sig=<label signature>  or  ?key=<wine key>   -> 200 {"json": "<identity>"} or 404
    //   POST /wine  {"key","sig","json","name","producer","vintage","region","country","style"}  -> adds the wine or counts one more scan
    // ---- label fingerprints (the app's LabelPrint: Apple Vision feature prints, 32-bit floats, base64), at most 5 per wine.
    //   POST /print {"key","rev","dims","vec"}   GET /prints/export?limit=  (for tests run on GitHub)
    if (url.pathname === "/print" && req.method === "POST") {
      let b;
      try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
      const key = clean(b.key, 300), vec = String(b.vec || "");
      const rev = Number(b.rev) | 0, dims = Number(b.dims) | 0;
      if (!key || !vec || vec.length > 20000 || dims <= 0 || dims > 8192) return json({ error: "bad" }, 400);
      await env.DB.prepare(`CREATE TABLE IF NOT EXISTS label_prints (id INTEGER PRIMARY KEY AUTOINCREMENT, key TEXT NOT NULL,
                            rev INTEGER, dims INTEGER, vec TEXT NOT NULL, created INTEGER)`).run();
      await env.DB.prepare("CREATE INDEX IF NOT EXISTS label_prints_key ON label_prints (key)").run();
      await env.DB.prepare("INSERT INTO label_prints (key, rev, dims, vec, created) VALUES (?, ?, ?, ?, ?)")
        .bind(key, rev, dims, vec, Math.floor(Date.now() / 1000)).run();
      // keep the 5 newest of each wine
      await env.DB.prepare(`DELETE FROM label_prints WHERE key = ? AND id NOT IN
                            (SELECT id FROM label_prints WHERE key = ? ORDER BY id DESC LIMIT 5)`).bind(key, key).run();
      // TestFlight fingerprint check: ask GitHub to compare this print now (print-check.yml), instead of waiting for its timer.
      // Needs the secret GITHUB_TOKEN (fine-grained: this repo, Actions read/write). GitHub queues at most one waiting run.
      if (env.GITHUB_TOKEN) ctx.waitUntil(startPrintCheck(env));
      return json({ ok: true });
    }
    if (url.pathname === "/prints/export") {
      const limit = Math.max(1, Math.min(20000, Number(url.searchParams.get("limit")) || 5000));
      try {
        const since = Number(url.searchParams.get("since")) || 0;
        const { results } = await env.DB.prepare("SELECT id, key, rev, dims, vec, created FROM label_prints WHERE created >= ? ORDER BY id DESC LIMIT ?").bind(since, limit).all();
        return json({ rows: results || [] });
      } catch { return json({ rows: [] }); }
    }

    // ---- fingerprint check (TestFlight only, while testing): GitHub's print-check.yml compares each phone print with the shop
    //   photos' prints and posts the 3 nearest; the app lists them (Settings > TestFlight > Fingerprint check).
    //   POST /prints/checks {"checks":[{"id","key","created","results"}]}   GET /prints/checks?limit=40
    if (url.pathname === "/prints/checks") {
      await env.DB.prepare(`CREATE TABLE IF NOT EXISTS print_checks (id INTEGER PRIMARY KEY, key TEXT, created INTEGER,
                            results TEXT, checked INTEGER)`).run();
      if (req.method === "POST") {
        let b;
        try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
        const list = Array.isArray(b.checks) ? b.checks.slice(0, 500) : [];
        const now = Math.floor(Date.now() / 1000);
        for (const c of list) {
          await env.DB.prepare("INSERT OR REPLACE INTO print_checks (id, key, created, results, checked) VALUES (?, ?, ?, ?, ?)")
            .bind(Number(c.id) | 0, clean(c.key, 300), Number(c.created) | 0, JSON.stringify(c.results || {}).slice(0, 8000), now).run();
        }
        return json({ ok: true, saved: list.length });
      }
      const limit = Math.max(1, Math.min(200, Number(url.searchParams.get("limit")) || 40));
      const { results } = await env.DB.prepare("SELECT id, key, created, results, checked FROM print_checks ORDER BY created DESC LIMIT ?").bind(limit).all();
      return json({ rows: results || [] });
    }

    // ---- for tests run on GitHub (tools/label_match_test.py): the scanned wines that have a label signature, newest first
    //   GET /wines/export?limit=1000 -> {"rows": [{"sig","name","producer","vintage","json"}]}
    if (url.pathname === "/wines/export") {
      const limit = Math.max(1, Math.min(5000, Number(url.searchParams.get("limit")) || 1000));
      const { results } = await env.DB.prepare(
        "SELECT sig, name, producer, vintage, json FROM wines WHERE sig IS NOT NULL AND sig != '' ORDER BY last_seen DESC LIMIT ?"
      ).bind(limit).all();
      return json({ rows: results || [] });
    }

    //   GET /prices/export?limit=5000 -> {"rows": [{"key","name","producer","vintage","usd","source","url"}]}  (tools/fix_wines.py)
    if (url.pathname === "/prices/export") {
      await pricesColumns(env);
      const limit = Math.max(1, Math.min(20000, Number(url.searchParams.get("limit")) || 5000));
      const { results } = await env.DB.prepare(
        "SELECT key, name, producer, vintage, usd, source, url FROM prices ORDER BY updated DESC LIMIT ?").bind(limit).all();
      return json({ rows: results || [] });
    }
    //   POST /price/drop {"keys": ["<price key>", ...]} -> removes shared prices found wrong (another house's wine and its link)
    if (url.pathname === "/price/drop" && req.method === "POST") {
      let b;
      try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
      const keys = (Array.isArray(b.keys) ? b.keys : []).map(k => clean(k, 300)).filter(Boolean).slice(0, 500);
      for (const k of keys) await env.DB.prepare("DELETE FROM prices WHERE key = ?").bind(k).run();
      return json({ ok: true, dropped: keys.length });
    }

    // ---- a wine corrected by hand in the app: drop the wrong wine, give its label signature, fingerprints and checks to the right one
    //   POST /wine/correct {"from": "<wrong key>", "to": "<corrected key>"}
    if (url.pathname === "/wine/correct" && req.method === "POST") {
      let b;
      try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
      const from = clean(b.from, 300), to = clean(b.to, 300);
      if (!from || !to || from === to) return json({ error: "bad" }, 400);
      await moveWine(env, ctx, from, to);
      // every phone takes the correction in: the right wine as it is now stored
      const now = await env.DB.prepare("SELECT json FROM wines WHERE key = ?").bind(to).first();
      await logFix(env, from, to, now && now.json);
      return json({ ok: true });
    }
    //   POST /wine/fix {"from": "<wrong key>", "wine": {...fields to change}}  (tools/fix_wines.py)
    if (url.pathname === "/wine/fix" && req.method === "POST") {
      let b;
      try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
      const from = clean(b.from, 300);
      if (!from || !b.wine || typeof b.wine !== "object") return json({ error: "bad" }, 400);
      const r = await applyFix(env, ctx, from, b.wine);
      return json(r, r.error ? 400 : 200);
    }
    //   GET /wine/fixes?since=<id> -> {"fixes": [{"id", "from", "to", "json"}]}: corrections since the phone's last look
    if (url.pathname === "/wine/fixes") {
      await fixesTable(env);
      const since = Number(url.searchParams.get("since")) || 0;
      const { results } = await env.DB.prepare("SELECT id, from_key AS \"from\", to_key AS \"to\", json FROM wine_fixes WHERE id > ? ORDER BY id LIMIT 500")
        .bind(since).all();
      return json({ fixes: results || [] });
    }

    if (url.pathname === "/wine") {
      if (req.method === "GET") {
        // ?sib=producer|name : another vintage of the same wine that was checked online (its grapes are known)
        const sib = clean(url.searchParams.get("sib"), 300);
        if (sib) {
          const like = sib.replace(/[\\%_]/g, "\\$&") + "|%";
          const row = await env.DB.prepare("SELECT json FROM wines WHERE key LIKE ? ESCAPE '\\' AND checked = 1 AND grapes IS NOT NULL AND grapes <> '' ORDER BY scans DESC LIMIT 1").bind(like).first();
          return row && row.json ? json({ json: row.json }) : json({ error: "none" }, 404);
        }
        const sig = clean(url.searchParams.get("sig"), 300), key = clean(url.searchParams.get("key"), 300);
        if (!sig && !key) return json({ error: "key" }, 400);
        const row = sig
          ? await env.DB.prepare("SELECT json FROM wines WHERE sig = ? ORDER BY scans DESC LIMIT 1").bind(sig).first()
          : await env.DB.prepare("SELECT json FROM wines WHERE key = ?").bind(key).first();
        return row && row.json ? json({ json: row.json }) : json({ error: "none" }, 404);
      }
      if (req.method === "POST") {
        let b;
        try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
        const key = clean(b.key, 300);
        if (!key || !clean(b.name)) return json({ error: "bad" }, 400);
        await winesColumns(env);
        const now = Math.floor(Date.now() / 1000);
        // keep every detail either copy has (the better copy wins where both have one)
        const prev = await env.DB.prepare("SELECT json, checked FROM wines WHERE key = ?").bind(key).first();
        const incoming = b.json ? String(b.json).slice(0, 8000) : null;
        const newWins = grapeColumns(incoming).checked >= ((prev && prev.checked) || 0);
        const merged = prev && prev.json ? mergeWineJSON(prev.json, incoming, newWins) : incoming;
        const g = grapeColumns(merged);
        // a scan counts once: the app also sends the wine again after checking it, with "count": false (older builds send no flag)
        const add = b.count === false ? 0 : 1;
        // how many phones scan each day (the app's random install number; nothing else about the phone)
        const dev = clean(req.headers.get("x-jero-device"), 64);
        if (add && dev) {
          try {
            await env.DB.prepare("CREATE TABLE IF NOT EXISTS scan_days (day TEXT NOT NULL, device TEXT NOT NULL, scans INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (day, device))").run();
            await env.DB.prepare("INSERT INTO scan_days (day, device, scans) VALUES (?, ?, 1) ON CONFLICT(day, device) DO UPDATE SET scans = scans + 1")
              .bind(new Date().toISOString().slice(0, 10), dev).run();
            // each scan with its time, for the owner's per-phone history (install number + the wine; nothing about the person)
            await env.DB.prepare("CREATE TABLE IF NOT EXISTS scan_log (ts INTEGER NOT NULL, device TEXT NOT NULL, key TEXT, name TEXT, producer TEXT, vintage TEXT)").run();
            await placeColumns(env);
            const pl = placeOf(req);
            await env.DB.prepare("INSERT INTO scan_log (ts, device, key, name, producer, vintage, country, region, city) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
              .bind(now, dev, key, clean(b.name, 120), clean(b.producer, 120), clean(b.vintage, 8), pl.country, pl.region, pl.city).run();
          } catch (e) {}
        }
        // a checked wine's grapes replace an unchecked guess, never the other way round; region and country fill in when known
        await env.DB.prepare(
          `INSERT INTO wines (key, sig, name, producer, vintage, region, country, style, json, grapes, grape_percent, checked, scans, first_seen, last_seen)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT(key) DO UPDATE SET scans = scans + ?, last_seen = excluded.last_seen,
             sig = COALESCE(excluded.sig, sig),
             region = COALESCE(NULLIF(excluded.region, ''), region), country = COALESCE(NULLIF(excluded.country, ''), country),
             style = COALESCE(NULLIF(excluded.style, ''), style),
             json = COALESCE(excluded.json, json),
             grapes = COALESCE(excluded.grapes, grapes),
             grape_percent = COALESCE(excluded.grape_percent, grape_percent),
             checked = MAX(COALESCE(checked, 0), excluded.checked)`
        ).bind(key, b.sig ? clean(b.sig, 300) : null, clean(b.name), clean(b.producer), clean(b.vintage, 12), clean(b.region), clean(b.country, 60),
               clean(b.style, 20), merged, g.grapes, g.percent, g.checked, add, now, now, add).run();
        return json({ ok: true });
      }
      return json({ error: "method" }, 405);
    }

    if (url.pathname !== "/price") return json({ error: "not found" }, 404);

    if (req.method === "GET") {
      const key = clean(url.searchParams.get("key"), 300);
      if (!key) return json({ error: "key" }, 400);
      await pricesColumns(env);
      const row = await env.DB.prepare("SELECT usd, low, high, source, rank, hits, url FROM prices WHERE key = ?").bind(key).first();
      if (!row) return json({ error: "none" }, 404);
      await env.DB.prepare("UPDATE prices SET hits = hits + 1 WHERE key = ?").bind(key).run();
      return json(row);
    }

    if (req.method === "POST") {
      let b;
      try { b = await req.json(); } catch { return json({ error: "json" }, 400); }
      const key = clean(b.key, 300), usd = Number(b.usd);
      if (!key || !(usd > 0 && usd < 200000)) return json({ error: "bad" }, 400);
      const source = clean(b.source, 40) || "Estimate";
      const rank = rankOf(source);
      const low = Number(b.low) > 0 ? Number(b.low) : usd * 0.85, high = Number(b.high) > 0 ? Number(b.high) : usd * 1.2;
      await pricesColumns(env);
      const existing = await env.DB.prepare("SELECT rank FROM prices WHERE key = ?").bind(key).first();
      // a better source replaces a worse one; an estimate never replaces a real price
      if (existing && existing.rank > rank) return json({ ok: true, kept: true });
      await env.DB.prepare(
        `INSERT INTO prices (key, name, producer, vintage, usd, low, high, source, rank, hits, updated, url)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?)
         ON CONFLICT(key) DO UPDATE SET usd = excluded.usd, low = excluded.low, high = excluded.high,
           source = excluded.source, rank = excluded.rank, updated = excluded.updated, url = COALESCE(excluded.url, url)`
      ).bind(key, clean(b.name), clean(b.producer), clean(b.vintage, 12), usd, low, high, source, rank, Math.floor(Date.now() / 1000),
             /^https?:\/\//.test(String(b.url || "")) ? clean(b.url, 500) : null).run();
      return json({ ok: true });
    }
    return json({ error: "method" }, 405);
  },
};
