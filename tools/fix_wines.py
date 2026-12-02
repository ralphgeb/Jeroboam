"""Fix wrongly identified wines in the online wine list (the worker's `wines` table).

  python3 tools/fix_wines.py list            every saved wine, one per line (key, scans, label words, details)
  python3 tools/fix_wines.py apply           applies tools/wine_fixes.json through the worker (POST /wine/fix): the right wine
                                             keeps the wrong row's label signature, fingerprints and scans, and the fix is logged
                                             so every phone takes it in (WineFixes in the app)
  python3 tools/fix_wines.py prices          shared shop prices whose shop link is another producer's wine (dry run)
  python3 tools/fix_wines.py drop-prices     removes those prices (phones then use the list again, or the estimate)
Env URL, KEY (the worker's address and app key; GitHub secrets PRICE_DB_URL / PRICE_DB_KEY)."""
import json, os, sys, unicodedata, urllib.request

URL, KEY = os.environ["URL"].rstrip("/"), os.environ["KEY"]

def call(path, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(URL + path, data=data, method="POST" if body is not None else "GET",
                                 headers={"x-jero-key": KEY, "content-type": "application/json", "user-agent": "jero-fix"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.loads(r.read() or b"{}")

def fold(s):
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return "".join(c for c in s if c.isalnum() or c == " ")

def key(w):
    """The app's WineDB.key: producer|name|vintage, folded."""
    return "|".join(x.strip() for x in [fold(w.get("producer")), " ".join(fold(w.get("name")).split()), fold(w.get("vintage"))])

def rows():
    return call("/wines/export?limit=5000")["rows"]

GENERIC = set("chateau bodega bodegas weingut tenuta cantina estate estates winery wineries vineyard vineyards cellars family maison "
              "casa vina vino vins wines wine domaine domaines the de du la le les des di del della da and st ste saint sainte".split())

def wrong_link(r):
    """A shop price whose link names another wine: the link's words hold none of the producer's own words (and say enough to tell)."""
    src = r.get("source") or ""
    if not (src.startswith("Shop price") or src.startswith("Cheapest of")):
        return None
    slug = fold((r.get("url") or "").rsplit("/", 1)[-1].replace("-", " ").replace("_", " "))
    words = set(w for w in slug.split() if not w.isdigit())
    if len(words) < 3:
        return None                       # "/products/12345": the link cannot tell
    prod = set(fold(r.get("producer")).split()) - GENERIC
    if not prod:
        return "no producer"
    if not prod & words:
        return "link is another producer's wine"
    return None

def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "list"
    if mode in ("prices", "drop-prices"):
        rs = call("/prices/export?limit=20000")["rows"]
        bad = [(r, why) for r in rs for why in [wrong_link(r)] if why]
        print(f"{len(rs)} shared prices, {len(bad)} with a wrong shop link")
        for r, why in bad:
            print(f"- {r['key']} | {r.get('source')} | ${r.get('usd')} | {r.get('url')} | {why}")
        if mode == "drop-prices" and bad:
            keys = [r["key"] for r, _ in bad]
            for i in range(0, len(keys), 200):
                print(call("/price/drop", {"keys": keys[i:i + 200]}))
        return
    if mode in ("caskcartel", "drop-caskcartel"):
        rs = call("/prices/export?limit=20000")["rows"]
        cc = [r for r in rs if "caskcartel" in (r.get("url") or "").lower()]
        print(f"{len(rs)} shared prices, {len(cc)} from CaskCartel")
        for r in cc:
            print(f"- {r['key']} | ${r.get('usd')} | {r.get('url')}")
        if mode == "drop-caskcartel" and cc:
            print(call("/price/drop", {"keys": [r["key"] for r in cc]}))
        return
    if mode.startswith("find:"):
        q = fold(mode[5:])
        rs = call("/prices/export?limit=20000")["rows"]
        for r in rs:
            if q in fold(" ".join(str(r.get(k) or "") for k in ("key", "name", "producer"))):
                print(f"- {r['key']} | {r.get('vintage')} | ${r.get('usd')} | {r.get('source')} | {r.get('url')}")
        for r in rows():
            if q in fold(r.get("name", "") + " " + r.get("producer", "")):
                print("wine:", (r.get("json") or "")[:400])
        return
    if mode == "estimates":
        rs = call("/prices/export?limit=20000")["rows"]
        est = [r for r in rs if (r.get("source") or "Estimate").startswith("Estimate") or not r.get("url")]
        print(f"{len(rs)} shared prices, {len(est)} are estimates or have no shop link")
        for r in est:
            print(f"- {r['key']} || {r.get('producer')} | {r.get('name')} | {r.get('vintage')} | ${r.get('usd')} | {r.get('source')}")
        return
    if mode == "setprices":
        import glob
        fx = []
        for fn in sorted(glob.glob(os.path.join(os.path.dirname(os.path.abspath(__file__)), "price_fixes*.json"))):
            fx += json.load(open(fn))
        for f in fx:
            try:
                print("set:", f["key"], call("/price", f))
            except Exception as e:
                print("failed:", f["key"], e)
        return
    if mode == "list":
        rs = rows()
        print(f"{len(rs)} wines with a label signature")
        for r in rs:
            w = json.loads(r.get("json") or "{}")
            print(f"- {key(w)}{' [DB key: ' + r['key'] + ']' if r.get('key') and r.get('key') != key(w) else ''} || label: {r.get('sig')} || {w.get('region')}, {w.get('country')} | {w.get('style')} | "
                  f"grapes {w.get('grapes')} | list {w.get('from_database')} | checked {w.get('checked')}")
            print("   vintage %s | pct %s | notes %s | palate %s | food %s | fact %s | window %s | score %s %s" % (
                w.get('vintage'), w.get('grape_percent'), w.get('tasting_notes'), w.get('palate'), w.get('food'),
                w.get('fun_fact'), w.get('drink_window'), w.get('db_score'), w.get('db_critics')))
        return
    import glob
    here = os.path.dirname(os.path.abspath(__file__))
    fixes = []
    for fn in sorted(glob.glob(os.path.join(here, "wine_fixes*.json"))):
        fixes += json.load(open(fn))
    current = {}
    for r in rows():
        w = json.loads(r.get("json") or "{}")
        current.setdefault(key(w), w)
    for f in fixes:
        # a fix runs once: a later scan can make a row with the same wrong key for a different bottle (an Ashling Park Pinot Noir
        # read as "Le Grand Noir Pinot" was turned into the earlier Climat fix's wine by a second apply)
        if f.get("applied") and mode != "log":
            continue
        if f["from"] not in current:
            # applied before the feed existed: the right wine as it is stored now goes out once more, so phones take it in
            if mode != "log" or f.get("to") not in current:
                print("skipped (already fixed):", f["from"]); continue
            f = {"from": f["from"], "wine": {k: v for k, v in current[f["to"]].items() if k not in ("from_database", "list_pick")}}
        # the worker keeps the rest of the wrong row's details, moves its label signature and fingerprints, and logs the fix so
        # every phone takes it in (GET /wine/fixes). mode "log" also sends fixes whose wrong row is already gone (applied before
        # the feed existed): the right wine is then stored as given.
        try:
            r = call("/wine/fix", {"from": f["from"], "wine": f["wine"]})
            print("fixed:", f["from"], "->", r.get("to"))
        except Exception as e:
            print("failed:", f["from"], e)

if __name__ == "__main__":
    main()
