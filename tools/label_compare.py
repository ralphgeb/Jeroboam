"""Which identifies a wine label better from the photo: today's way or one Gemini call with Google Search?

Photos and right answers: tools/label_test/*.jpg + truth.json. Each photo goes through, via Jero's worker:
  A. today's way: Google Vision (web matches for the photo) -> Claude Haiku reads the photo with those matches ->
     if Claude is not sure or has no grapes, one Claude web search to check.
  B. Gemini (MODEL, or the worker's newest Flash) with the photo and Google Search grounding, in one call.
Both answer the same JSON. Scored on producer, wine name and vintage; cost and time per wine.

Run on GitHub (Actions > Label compare). Env URL, KEY, MODEL (optional), GEMINI_IN / GEMINI_OUT ($ per 1M tokens, default
1.50 / 7.50), GROUNDING (cents per grounded request after the free 5,000 a month, default 1.4). Writes label_compare.md."""
import base64, glob, json, os, re, time, unicodedata, urllib.error, urllib.request

URL, KEY = os.environ["URL"].rstrip("/"), os.environ["KEY"]
MODEL = (os.environ.get("MODEL") or "").strip()
G_IN, G_OUT = float(os.environ.get("GEMINI_IN") or 1.5), float(os.environ.get("GEMINI_OUT") or 7.5)
GROUND = float(os.environ.get("GROUNDING") or 1.4)
HERE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "label_test")
DEVICE = "00000000-0000-0000-0000-00000c0a1e57"
HAIKU_IN, HAIKU_OUT, WEB_SEARCH = 0.10, 0.50, 1.0   # $/1M tokens, cents per search
VISION = 0.35                                        # cents per Vision call

ANSWER = ('Reply with only one JSON object: {"producer": "", "name": "", "vintage": "", "region": "", "country": "", '
          '"grapes": [""], "confidence": "high|medium|low"}. "name" is the wine\'s own name as on the label (for a Bordeaux '
          'château, the château; for a Burgundy village wine, the village); "producer" is the estate that makes it, never a '
          'négociant, importer or distributor; "vintage" is the harvest year on the label ("" if none).')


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
        return {"error": f"HTTP {e.code}: {e.read()[:200].decode(errors='replace')}"}, {}


def parse(text):
    a, b = text.find("{"), text.rfind("}")
    try:
        return json.loads(text[a:b + 1]) if 0 <= a < b else {}
    except Exception:
        return {}


def claude(content, tools=None, max_tokens=1200):
    body = {"model": "claude-haiku-5-5", "max_tokens": max_tokens, "thinking": {"type": "disabled"},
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
    first, c, err = claude([img, {"type": "text", "text": "Identify the wine in this label photo. A Google image search for this "
                                  "photo found these pages (use them, but the label's own words win):\n" + evidence + "\n\n" + ANSWER}])
    cents += c
    ans, steps = first, "Vision + Claude"
    if err:
        return {"error": err}, cents, time.time() - t, steps
    if ans.get("confidence") != "high" or not ans.get("grapes"):
        wine = " ".join(x for x in [ans.get("producer"), ans.get("name"), ans.get("vintage")] if x)
        checked, c, _ = claude([{"type": "text", "text": f"Use web search to check this wine: {wine}. Correct the producer, name, "
                                 "vintage or grapes only if a page for this exact wine says so.\n" + ANSWER}],
                               tools=[{"type": "web_search_20250305", "name": "web_search", "max_uses": 1}], max_tokens=2000)
        cents += c
        steps += " + paid search"
        for k, v2 in checked.items():
            if v2 and (k not in ans or not ans[k] or k == "grapes"):
                ans[k] = v2
    return ans, cents, time.time() - t, steps


def gemini(b64):
    t = time.time()
    body = {"prompt": "Identify the wine in this label photo. Search the web for it to confirm the producer, the wine's name, "
                      "the vintage and its grapes.\n" + ANSWER,
            "image": b64, "thinking": {"thinkingLevel": "low"}}
    if MODEL.lower() in ("lite", "flash-lite"):
        body["lite"] = True                      # the worker picks Google's newest Flash-Lite (the cheap one)
    elif MODEL:
        body["model"] = MODEL
    r, headers = post("/gemini", body)
    if r.get("error"):
        return {"error": r["error"]}, 0, time.time() - t, "", 0
    cand = (r.get("candidates") or [{}])[0]
    text = "".join(p.get("text", "") for p in (cand.get("content") or {}).get("parts", []) if isinstance(p, dict))
    u = r.get("usageMetadata", {})
    out_tokens = u.get("candidatesTokenCount", 0) + u.get("thoughtsTokenCount", 0)
    cents = (u.get("promptTokenCount", 0) * G_IN + out_tokens * G_OUT) / 1e6 * 100
    queries = len((cand.get("groundingMetadata") or {}).get("webSearchQueries") or [])
    model = headers.get("x-gemini-model") or headers.get("X-Gemini-Model") or r.get("modelVersion", "")
    return parse(text), cents, time.time() - t, model, queries


def score(ans, truth):
    p, n = fold(ans.get("producer", "")), fold(ans.get("name", "") + " " + ans.get("producer", ""))
    prod = all(w in p or w in n for w in truth["producer"])
    name = all(w in n for w in truth["name"])
    v = truth.get("vintage")
    vin = None if v is None else (str(ans.get("vintage") or "").strip() == v)
    return prod, name, vin


def mark(x):
    return "—" if x is None else ("✓" if x else "✗")


def main():
    truth = json.load(open(os.path.join(HERE, "truth.json"), encoding="utf-8"))
    rows, tot = [], {"A": [0, 0, 0.0, 0.0], "B": [0, 0, 0.0, 0.0]}   # right wines, right vintages, cents, seconds
    gemini_model = ""
    for f in sorted(glob.glob(os.path.join(HERE, "*.jpg"))):
        key = os.path.basename(f)[:-4]
        t = truth[key]
        b64 = base64.b64encode(open(f, "rb").read()).decode()
        a, ac, at, asteps = today(b64)
        g, gc, gt, model, queries = gemini(b64)
        gemini_model = gemini_model or model
        gc_paid = gc + GROUND * max(1, queries)
        sa, sg = score(a, t), score(g, t)
        for k, s, c, sec in (("A", sa, ac, at), ("B", sg, gc_paid, gt)):
            tot[k][0] += s[0] and s[1]
            tot[k][1] += bool(s[2]) if s[2] is not None else 0
            tot[k][2] += c
            tot[k][3] += sec
        fmt = lambda x: " ".join(str(x.get(k) or "") for k in ("producer", "name", "vintage")).strip() or x.get("error", "?")
        rows.append(f"| {t['wine']} | {fmt(a)} | {mark(sa[0])}{mark(sa[1])}{mark(sa[2])} | {ac:.2f}¢ · {at:.1f}s · {asteps} "
                    f"| {fmt(g)} | {mark(sg[0])}{mark(sg[1])}{mark(sg[2])} | {gc:.2f}¢ + search · {gt:.1f}s · {queries} searches |")
        print(key, "today:", fmt(a), sa, "| gemini:", fmt(g), sg, flush=True)
        time.sleep(0.5)
    n = len(rows)
    vin_n = sum(1 for t in truth.values() if t.get("vintage") is not None)
    out = [f"# Label test: today's way vs Gemini ({gemini_model or 'model?'}) with Google Search\n",
           f"{n} label photos. Marks: producer / wine / vintage (— = no vintage to check).\n",
           "| Right answer | Today's way | | Cost · time | Gemini | | Cost · time |", "|---|---|---|---|---|---|---|"] + rows
    out += ["", "| | Today's way | Gemini |", "|---|---|---|",
            f"| Right wine (producer and name) | {tot['A'][0]} of {n} | {tot['B'][0]} of {n} |",
            f"| Right vintage | {tot['A'][1]} of {vin_n} | {tot['B'][1]} of {vin_n} |",
            f"| Average cost per wine | {tot['A'][2] / n:.2f}¢ | {tot['B'][2] / n:.2f}¢ (incl. {GROUND}¢ a search after the free 5,000 a month) |",
            f"| Average time per wine | {tot['A'][3] / n:.1f} s | {tot['B'][3] / n:.1f} s |"]
    open("label_compare.md", "w").write("\n".join(out) + "\n")
    print("\n".join(out))


if __name__ == "__main__":
    main()
