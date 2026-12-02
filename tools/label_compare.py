"""Which identifies a wine label best from the photo, and fills in everything the app shows?

Photos and right answers: tools/label_test/*.jpg + truth.json. Each photo goes through, via Jero's worker:
  today: Google Vision (web matches for the photo) -> Claude Haiku reads the photo with those matches, with the app's own
         instructions -> if Claude is not sure or has no grapes, one Claude web search to check.
  every model in MODELS (comma separated, e.g. gemini-4-hydrogen,gemini-3.5-flash-lite): one Gemini call with the photo, the
         app's instructions and Google Search.
All answer the app's fields (producer, name, vintage, region, country, style, grapes + %, tasting notes, palate, food, price,
drinking window, fun fact). Scored on producer, wine name and vintage; cost and time per wine.

Env URL, KEY, MODELS, PRICES (model=in/out $ per 1M tokens; defaults below), GROUNDING (cents per Google search query after the
free 5,000 a month, default 1.4). Writes label_compare.md (summary + every answer) and label_compare.json."""
import base64, glob, json, os, re, time, unicodedata, urllib.error, urllib.request

URL, KEY = os.environ["URL"].rstrip("/"), os.environ["KEY"]
MODELS = [m.strip() for m in (os.environ.get("MODELS") or "gemini-4-hydrogen,gemini-3.5-flash-lite").split(",") if m.strip()]
PRICES = {"gemini-4-hydrogen": (1.50, 7.50), "gemini-3.5-flash-lite": (0.30, 2.50)}
for p in (os.environ.get("PRICES") or "").split(","):
    if "=" in p:
        m, v = p.split("=", 1)
        a, b = v.split("/")
        PRICES[m.strip()] = (float(a), float(b))
GROUND = float(os.environ.get("GROUNDING") or 1.4)
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HERE = os.path.join(ROOT, "tools", "label_test")
DEVICE = "00000000-0000-0000-0000-00000c0a1e57"
HAIKU_IN, HAIKU_OUT, WEB_SEARCH = 0.10, 0.50, 1.0   # $/1M tokens, cents per search
VISION = 0.35                                        # cents per Vision call
FIELDS = ["producer", "name", "vintage", "region", "country", "style", "grapes", "grape_percent", "tasting_notes", "palate",
          "food", "price_low", "price_high", "currency", "drink_window", "fun_fact", "confidence"]


def app_instructions():
    """The app's own system text (WineRecognizer.system), so every model gets the same rules as a real scan."""
    src = open(os.path.join(ROOT, "Jeroboam", "Sources", "WineRecognizer.swift"), encoding="utf-8").read()
    m = re.search(r'private static let system = """\n(.*?)\n\s*"""', src, re.S)
    text = re.sub(r"\\\n\s*", "", m.group(1)).replace('\\"', '"')
    text = re.sub(r"list_pick:.*", "", text, flags=re.S)
    return re.sub(r"[ \t]+", " ", text).strip()


SYSTEM = app_instructions()
ANSWER = ("Reply with only one JSON object with these keys: " + ", ".join(FIELDS) +
          ". grapes, grape_percent, tasting_notes and food are lists; price_low/price_high are numbers (US dollars for one 750 ml "
          "bottle); vintage is the harvest year printed on the label (\"\" if none).")


def fold(s):
    return "".join(c for c in unicodedata.normalize("NFD", (s or "").lower()) if unicodedata.category(c) != "Mn")


def post(path, body, timeout=120):
    req = urllib.request.Request(URL + path, data=json.dumps(body).encode(), method="POST",
                                 headers={"x-jero-key": KEY, "content-type": "application/json", "x-jero-device": DEVICE,
                                          "user-agent": "jero-label-compare"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read() or b"{}"), dict(r.headers)
    except urllib.error.HTTPError as e:
        return {"error": f"HTTP {e.code}: {e.read()[:300].decode(errors='replace')}"}, {}
    except Exception as e:
        return {"error": str(e)}, {}


def parse(text):
    a, b = text.find("{"), text.rfind("}")
    try:
        return json.loads(text[a:b + 1]) if 0 <= a < b else {}
    except Exception:
        return {}


def claude(content, tools=None, max_tokens=1500):
    body = {"model": "claude-haiku-5-5", "max_tokens": max_tokens, "thinking": {"type": "disabled"}, "system": SYSTEM,
            "output_config": {"effort": "low"}, "messages": [{"role": "user", "content": content}]}
    if tools:
        body["tools"] = tools
    r, _ = post("/claude", body)
    text = "".join(b.get("text", "") for b in r.get("content", []) if isinstance(b, dict))
    u = r.get("usage", {})
    cents = (u.get("input_tokens", 0) * HAIKU_IN + u.get("output_tokens", 0) * HAIKU_OUT) / 1e6 * 100
    searches = (u.get("server_tool_use") or {}).get("web_search_requests", 0)
    return parse(text), cents + searches * WEB_SEARCH, r.get("error")


def today(b64):
    t = time.time()
    cents = VISION
    v, _ = post("/vision", {"image": b64})
    lines = [p.get("title", "") for p in v.get("pages", [])][:10] + ["entity: " + e.get("d", "") for e in v.get("entities", [])][:8]
    lines += ["best guess: " + g for g in v.get("guesses", [])]
    evidence = "\n".join(l for l in lines if l.strip()) or "(no matches)"
    img = {"type": "image", "source": {"type": "base64", "media_type": "image/jpeg", "data": b64}}
    ans, c, err = claude([img, {"type": "text", "text": "Identify the wine in this label photo. A Google image search for this "
                                "photo found these pages (use them, but the label's own words win):\n" + evidence + "\n\n" + ANSWER}])
    cents += c
    steps = "Vision + Claude"
    if err:
        return {"error": err}, cents, time.time() - t, steps
    if ans.get("confidence") != "high" or not ans.get("grapes"):
        wine = " ".join(str(x) for x in [ans.get("producer"), ans.get("name"), ans.get("vintage")] if x)
        checked, c, _ = claude([{"type": "text", "text": f"Use web search to check this wine: {wine}. Correct the producer, name, "
                                 "vintage, grapes or price only if a page for this exact wine says so.\n" + ANSWER}],
                               tools=[{"type": "web_search_20250305", "name": "web_search", "max_uses": 1}], max_tokens=2000)
        cents += c
        steps += " + paid search"
        for k, v2 in checked.items():
            if v2 and (not ans.get(k) or k in ("grapes", "grape_percent")):
                ans[k] = v2
    return ans, cents, time.time() - t, steps


def gemini(b64, model):
    t = time.time()
    body = {"prompt": SYSTEM + "\n\nIdentify the wine in this label photo. Search the web if you need to confirm the producer, the "
                      "wine's name, the vintage, its grapes or its price.\n" + ANSWER,
            "image": b64, "model": model, "thinking": {"thinkingLevel": "low"}}
    r, headers = post("/gemini", body)
    if r.get("error") and "thinking" in json.dumps(r).lower():          # a model without thinking levels
        body.pop("thinking")
        r, headers = post("/gemini", body)
    if r.get("error"):
        err = r["error"] if isinstance(r["error"], str) else json.dumps(r["error"])[:300]
        return {"error": err}, 0, 0, time.time() - t, 0
    cand = (r.get("candidates") or [{}])[0]
    text = "".join(p.get("text", "") for p in (cand.get("content") or {}).get("parts", []) if isinstance(p, dict) and not p.get("thought"))
    u = r.get("usageMetadata", {})
    pin, pout = PRICES.get(model, (0, 0))
    out_tokens = u.get("candidatesTokenCount", 0) + u.get("thoughtsTokenCount", 0)
    cents = (u.get("promptTokenCount", 0) * pin + out_tokens * pout) / 1e6 * 100
    queries = len((cand.get("groundingMetadata") or {}).get("webSearchQueries") or [])
    return parse(text), cents, queries, time.time() - t, out_tokens


def score(ans, truth):
    p, n = fold(str(ans.get("producer", ""))), fold(str(ans.get("name", "")) + " " + str(ans.get("producer", "")))
    prod = all(w in p or w in n for w in truth["producer"])
    name = all(w in n for w in truth["name"])
    v = truth.get("vintage")
    vin = None if v is None else (str(ans.get("vintage") or "").strip() == v)
    return prod, name, vin


def mark(x):
    return "—" if x is None else ("✓" if x else "✗")


def lst(x):
    return ", ".join(str(i) for i in x) if isinstance(x, list) else str(x or "")


def describe(a):
    if a.get("error"):
        return [f"- Error: {a['error']}"]
    grapes = a.get("grapes") or []
    pct = a.get("grape_percent") or []
    g = ", ".join(f"{x} {p}%" if i < len(pct) and len(grapes) > 1 else str(x) for i, (x, p) in
                  enumerate(zip(grapes, pct + [None] * len(grapes)))) if grapes else ""
    lo, hi = a.get("price_low") or 0, a.get("price_high") or 0
    price = f"${lo:g}–{hi:g}" if lo and hi else (f"${hi or lo:g}" if hi or lo else "")
    rows = [("Wine", " · ".join(str(a.get(k)) for k in ("producer", "name", "vintage") if a.get(k))),
            ("Place", ", ".join(str(a.get(k)) for k in ("region", "country") if a.get(k))),
            ("Style", a.get("style")), ("Grapes", g), ("Aromas", lst(a.get("tasting_notes"))), ("Palate", a.get("palate")),
            ("Food", lst(a.get("food"))), ("Price", price), ("Drink", a.get("drink_window")), ("Fun fact", a.get("fun_fact")),
            ("Confidence", a.get("confidence"))]
    return [f"- **{k}:** {v}" for k, v in rows if v]


def main():
    truth = json.load(open(os.path.join(HERE, "truth.json"), encoding="utf-8"))
    names = ["Today's way"] + MODELS
    tot = {n: {"wine": 0, "vin": 0, "cents": 0.0, "ground": 0.0, "sec": 0.0, "queries": 0} for n in names}
    wines = []
    for f in sorted(glob.glob(os.path.join(HERE, "*.jpg"))):
        key = os.path.basename(f)[:-4]
        t = truth[key]
        b64 = base64.b64encode(open(f, "rb").read()).decode()
        entry = {"key": key, "truth": t["wine"], "answers": {}}
        a, ac, at, steps = today(b64)
        entry["answers"]["Today's way"] = {"answer": a, "cents": ac, "ground": 0, "sec": at, "how": steps}
        for m in MODELS:
            g, gc, q, gt, _ = gemini(b64, m)
            entry["answers"][m] = {"answer": g, "cents": gc, "ground": GROUND * q, "sec": gt,
                                   "how": f"1 call, {q} Google search{'es' if q != 1 else ''}", "queries": q}
            time.sleep(0.5)
        for n, r in entry["answers"].items():
            s = score(r["answer"], t)
            r["score"] = s
            tot[n]["wine"] += bool(s[0] and s[1])
            tot[n]["vin"] += bool(s[2])
            tot[n]["cents"] += r["cents"]
            tot[n]["ground"] += r["ground"]
            tot[n]["sec"] += r["sec"]
            tot[n]["queries"] += r.get("queries", 0)
        print(key, {n: (r["answer"].get("name") or r["answer"].get("error"), r["score"]) for n, r in entry["answers"].items()}, flush=True)
        wines.append(entry)
    n = len(wines)
    vin_n = sum(1 for w in wines if truth[w["key"]].get("vintage") is not None)
    out = ["# Label test: today's way vs " + " vs ".join(MODELS) + "\n",
           f"{n} label photos, each through every way with the app's own instructions. Marks: producer / wine / vintage.\n",
           "## Summary\n", "| | " + " | ".join(names) + " |", "|---" * (len(names) + 1) + "|",
           "| Right wine | " + " | ".join(f"{tot[x]['wine']} of {n}" for x in names) + " |",
           "| Right vintage | " + " | ".join(f"{tot[x]['vin']} of {vin_n}" for x in names) + " |",
           "| Time per wine | " + " | ".join(f"{tot[x]['sec'] / n:.1f} s" for x in names) + " |",
           "| Cost per wine | " + " | ".join(f"{tot[x]['cents'] / n:.2f}¢" for x in names) + " |",
           "| Google searches used | — | " + " | ".join(str(tot[x]["queries"]) for x in MODELS) + " |",
           "| Cost per wine after the free 5,000 searches a month | — | " +
           " | ".join(f"{(tot[x]['cents'] + tot[x]['ground']) / n:.2f}¢" for x in MODELS) + " |",
           "", "Prices: Claude Haiku $0.10/$0.50 per 1M tokens + 1¢ a web search; Google Vision 0.35¢; " +
           "; ".join(f"{m} ${PRICES.get(m, (0, 0))[0]:g}/${PRICES.get(m, (0, 0))[1]:g} per 1M tokens" for m in MODELS) +
           f"; Google search {GROUND}¢ a query after the free 5,000 a month.", ""]
    for w in wines:
        out.append(f"## {w['truth']}\n")
        for nme, r in w["answers"].items():
            s = r["score"]
            out.append(f"**{nme}** — {mark(s[0])}{mark(s[1])}{mark(s[2])} · {r['sec']:.1f} s · {r['cents']:.2f}¢"
                       + (f" (+{r['ground']:.1f}¢ search after free tier)" if r["ground"] else "") + f" · {r['how']}\n")
            out += describe(r["answer"]) + [""]
    open("label_compare.md", "w").write("\n".join(out) + "\n")
    json.dump({"models": names, "totals": tot, "wines": wines}, open("label_compare.json", "w"), ensure_ascii=False, indent=1)
    print("\n".join(out[:16]))


if __name__ == "__main__":
    main()
