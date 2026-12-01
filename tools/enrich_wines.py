"""Fill the missing details of wines in the online list the way the app does: Brave search (through our worker), read the top pages
(free), then Claude Haiku (through our worker) reports only what the text says about this exact wine.

  python3 tools/enrich_wines.py            dry run: prints what it would fill
  APPLY=1 python3 tools/enrich_wines.py    sends the fills through POST /wine/fix (only EMPTY fields are filled; nothing is overwritten)
Env URL, KEY (worker address and app key), LIMIT (max wines, default all), ONLY (substring of a key).
It uses ONE device number and stops when the worker says its daily allowance is reached (run it again tomorrow for the rest)."""
import json, os, re, time, unicodedata, urllib.request, urllib.error, html

URL, KEY = os.environ["URL"].rstrip("/"), os.environ["KEY"]
APPLY = os.environ.get("APPLY") == "1"
LIMIT = int(os.environ.get("LIMIT") or 10**6)
ONLY = (os.environ.get("ONLY") or "").lower()
DEVICE = "00000000-0000-0000-0000-00000e121c4e"


class Limit(Exception):
    pass


def call(path, body=None, headers=None, timeout=60):
    h = {"x-jero-key": KEY, "content-type": "application/json", "user-agent": "jero-enrich"}
    h.update(headers or {})
    req = urllib.request.Request(URL + path, data=json.dumps(body).encode() if body is not None else None,
                                 method="POST" if body is not None else "GET", headers=h)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        if e.code == 429:
            raise Limit(path)
        raise


def dev():
    return {"x-jero-device": DEVICE}


def fold(s):
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return "".join(c for c in s if c.isalnum() or c == " ")


def key(w):
    return "|".join(x.strip() for x in [fold(w.get("producer")), " ".join(fold(w.get("name")).split()), fold(w.get("vintage"))])


SKIP = ("wine-searcher", "vivino", "facebook", "instagram", "pinterest", "youtube", "twitter", "caskcartel", "amazon", "ebay")


def page(url):
    try:
        req = urllib.request.Request(url, headers={"user-agent": "Mozilla/5.0 (Macintosh) AppleWebKit/605 Safari/605", "accept-language": "en"})
        raw = urllib.request.urlopen(req, timeout=8).read(600000).decode("utf8", "ignore")
    except Exception:
        return ""
    title = re.search(r"<title[^>]*>(.*?)</title>", raw, re.S | re.I)
    metas = re.findall(r'<meta[^>]+(?:name|property)=["\'](?:description|og:description)["\'][^>]+content=["\'](.*?)["\']', raw, re.S | re.I)
    body = re.sub(r"<(script|style|nav|footer|header)[^>]*>.*?</\1>", " ", raw, flags=re.S | re.I)
    body = html.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", body)))
    keys = re.compile(r"grape|blend|variet|aged|oak|barrel|palate|nose|aroma|notes? of|pair|serve|drink|vineyard|harvest|soil|founded|estate|tasting", re.I)
    sents = [s.strip() for s in re.split(r"(?<=[.!?])\s+", body) if 30 < len(s) < 300 and keys.search(s)]
    head = (html.unescape(title.group(1)).strip() if title else "") + "\n" + " ".join(html.unescape(m) for m in metas[:1])
    return (head + "\n" + " ".join(sents[:14]))[:1500]


def research(w):
    wine = " ".join(x for x in [w.get("producer"), w.get("name"), w.get("vintage")] if x)
    q = " ".join(x for x in [wine, w.get("region"), "grapes tasting notes"] if x)
    res = call("/search", {"q": q}, dev()).get("results", [])
    text = "\n\n".join(f"{i+1}. {x.get('title','')}\n{x.get('url','')}\n{x.get('description','')} {' '.join(x.get('extra') or [])}" for i, x in enumerate(res))
    pages, n = "", 0
    for x in res:
        u = x.get("url", "")
        if n >= 4 or any(s in u.lower() for s in SKIP) or u.lower().endswith(".pdf"):
            continue
        t = page(u)
        if t:
            pages += f"\nSource: {u.split('/')[2]}\n{t}\n"
            n += 1
    return wine, text, pages[:6000]


FORMAT = """Reply with only one JSON object and nothing else:
{"confirmed": true or false, "region": "", "country": "", "grapes": ["..."], "grape_percent": [100], "tasting_notes": ["aroma words, 3-6"], "palate": "one sentence on sweetness, acidity, tannin, body", "food": ["2-4 pairings"], "drink_window": "2025-2035", "fun_fact": "one or two true sentences about this wine, its producer or its place"}
Set confirmed to false if the text is not about this exact wine. Fill ONLY what the text states; use "" or [] for everything else. Never fill gaps from memory."""


def ask(wine, region, text, pages):
    prompt = f"Wine: {wine}{' (' + region + ')' if region else ''}.\nBelow are web search results and text from pages. Report only what they say about this exact wine.\n\n{text}\n\n{pages}\n\n{FORMAT}"
    r = call("/claude", {"model": "claude-haiku-5-5", "max_tokens": 1500, "thinking": {"type": "disabled"}, "output_config": {"effort": "low"},
                         "messages": [{"role": "user", "content": prompt}]}, dev(), timeout=90)
    out = "".join(b.get("text", "") for b in r.get("content", []))
    a, b = out.find("{"), out.rfind("}")
    return json.loads(out[a:b + 1]) if 0 <= a < b else {}


EMPTY = lambda v: v in (None, "", 0) or (isinstance(v, list) and not v)
FIELDS = ["region", "country", "grapes", "tasting_notes", "palate", "food", "drink_window", "fun_fact"]


def main():
    rows = call("/wines/export?limit=5000")["rows"]
    todo = []
    for r in rows:
        w = json.loads(r.get("json") or "{}")
        if not w.get("name"):
            continue
        missing = [f for f in FIELDS if EMPTY(w.get(f))]
        if not missing or (ONLY and ONLY not in key(w)):
            continue
        todo.append((w, missing))
    print(f"{len(rows)} wines, {len(todo)} with missing details")
    filled = unresolved = 0
    for w, missing in todo[:LIMIT]:
        k = key(w)
        if not w.get("producer"):
            print(f"SKIP (no producer) {k}: missing {missing}")
            unresolved += 1
            continue
        try:
            wine, text, pages = research(w)
            if not text and not pages:
                print(f"NOTHING FOUND {k}")
                unresolved += 1
                continue
            got = ask(wine, w.get("region") or "", text, pages)
        except Limit as e:
            print(f"STOPPED: the worker's daily allowance is reached ({e}). Run again tomorrow for the rest.")
            break
        except Exception as e:
            print(f"ERROR {k}: {str(e)[:120]}")
            unresolved += 1
            continue
        if not got.get("confirmed"):
            print(f"NOT CONFIRMED {k}")
            unresolved += 1
            continue
        new = {f: got[f] for f in missing if not EMPTY(got.get(f))}
        if "grapes" in new and isinstance(got.get("grape_percent"), list) and len(got["grape_percent"]) == len(new["grapes"]):
            new["grape_percent"] = got["grape_percent"]
        if not new:
            print(f"NOTHING NEW {k}")
            unresolved += 1
            continue
        print(f"{'FILL' if APPLY else 'WOULD FILL'} {k}: " + json.dumps(new, ensure_ascii=False)[:500])
        if APPLY:
            body = {"from": k, "wine": dict({"name": w["name"], "producer": w.get("producer", ""), "vintage": w.get("vintage", "")}, **new)}
            try:
                call("/wine/fix", body)
            except Exception as e:
                print(f"  failed: {str(e)[:100]}")
                continue
        filled += 1
        time.sleep(0.3)
    print(f"\nDone: {filled} wines filled, {unresolved} could not be settled")


if __name__ == "__main__":
    main()
