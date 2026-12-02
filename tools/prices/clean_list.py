"""Owner's clean-up of the wine list (2 Dec 2026). Patches content/prices/wine_prices.csv + wine_details.csv in place (idempotent);
run after fix_names.py, then build_app_wines.py.

1. Wines with no producer are removed (supermarket own labels, "Margaux" with no château, "02Y Rouge"...).
2. Producers in shop formatting are tidied: "Domaine Leflaive: Chevalier-Montrachet" -> "Domaine Leflaive",
   "Laberinto (Chile)" -> "Laberinto", "Michaud, Alain" -> "Alain Michaud", "Cave de Beauvoir, Aigle" -> "Cave de Beauvoir",
   "Bodegas Langa, Calatayud/Aragón" -> "Bodegas Langa".
3. Producers that are only a place were checked by Claude (tools/prices/check_place_producers.py on a runner); its answers in
   content/prices/producer_checks.json are applied: kept, replaced by the real producer, or the wine removed.

  python3 tools/prices/clean_list.py           writes both files
  DRY=1 python3 tools/prices/clean_list.py     prints only
"""
import csv, json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PRICES = os.path.join(ROOT, "content/prices/wine_prices.csv")
DETAILS = os.path.join(ROOT, "content/prices/wine_details.csv")
CHECKS = os.path.join(ROOT, "content/prices/producer_checks.json")
DRY = os.environ.get("DRY") == "1"
csv.field_size_limit(sys.maxsize)
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fix_names import words  # noqa: E402

BOTTLED = re.compile(r"^(imbottigliato|bottled|embotellado|mis en bouteille|abgef)", re.I)


def tidy(p, places):
    """The producer without a shop's extras (see the module text). Unchanged when it is already clean."""
    q = p.strip()
    if ":" in q:
        a, _, b = q.partition(":")
        q = b if BOTTLED.match(a.strip()) and b.strip() else a          # "Imbottigliato in Svizzera : Schenk Suisse SA"
    if q.startswith("("):
        q = q.replace("(", "").replace(")", "")                           # "(In) Wines" -> "In Wines"
    q = re.sub(r"\s*\([^)]*\)?\s*", " ", q).strip()                       # "(Chile)", "(Famille Mathieu)", a lone "("
    if "," in q and not re.search(r"\d,\d", q):                          # not "10,000 Hours"
        a, _, b = q.partition(",")
        a, b = a.strip(), b.strip()
        one = lambda s: len(s.split()) == 1
        if one(a) and one(b) and b[:1].isupper() and " ".join(words(b)) not in places:
            q = f"{b} {a}"                                                # "Michaud, Alain" -> "Alain Michaud"
        else:
            q = a                                                         # "Cave de Beauvoir, Aigle" -> "Cave de Beauvoir"
    if " / " in q:
        q = q.split(" / ")[0]
    if "/" in q and not re.search(r"\d/\d", q):
        q = q.split("/")[0]
    return re.sub(r"\s+", " ", q).strip(" -:,;") or p


def main():
    prices = list(csv.DictReader(open(PRICES, newline="", encoding="utf-8")))
    details = list(csv.DictReader(open(DETAILS, newline="", encoding="utf-8")))
    places = set()
    for d in details:
        places.update(" ".join(words(x)) for x in (d.get("appellation", ""), d.get("region", ""), d.get("country", "")) if x)
    checks = json.load(open(CHECKS, encoding="utf-8")) if os.path.exists(CHECKS) else {}

    removed, renamed, seen = 0, {}, {}

    def decide(r):
        """None = remove the row; else the producer it keeps."""
        p = (r["producer"] or "").strip()
        if not p:
            return None
        q = tidy(p, places)
        c = checks.get(q)
        if c is not None:
            if c.get("remove"):
                return None
            q = c.get("producer") or q
        return q

    out = {}
    for path, rows in (("prices", prices), ("details", details)):
        keep = []
        for r in rows:
            q = decide(r)
            if q is None:
                if path == "prices":
                    removed += 1
                continue
            if q != r["producer"]:
                if path == "prices":
                    renamed[r["producer"]] = q
                r["producer"] = q
            keep.append(r)
        out[path] = keep
    for a, b in sorted(renamed.items())[:60]:
        print(f"{a!r} -> {b!r}")
    print(f"\n{removed} wines removed, {len(renamed)} producers renamed ({sum(1 for r in out['prices'])} wines left)")
    if DRY:
        return
    for path, rows in ((PRICES, out["prices"]), (DETAILS, out["details"])):
        with open(path, "w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=list((prices if path == PRICES else details)[0].keys()))
            w.writeheader()
            w.writerows(rows)


if __name__ == "__main__":
    main()
