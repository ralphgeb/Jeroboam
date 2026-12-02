"""Names some shops filed wrongly in the wine list (content/prices/wine_prices.csv + wine_details.csv, patched in place, idempotent;
run after fix_places.py, then build_app_wines.py):

1. A producer that is only a word of the wine's own name ("Carillon" for "Carillon d'Angelus") when other shops file the same wine
   under one real producer (Château Angélus): every row of that wine gets the real producer. A scan of Carillon d'Angélus showed
   producer "Carillon", wine "d'Angelus".
2. Bordeaux wines named only by their classification and place ("3ème Grand Cru Classé", "2e Grand Cru classé Saint-Estèphe AC"):
   the wine's name is the château's.

  python3 tools/prices/fix_names.py          writes both files and prints what changed
  DRY=1 python3 tools/prices/fix_names.py    prints only
"""
import csv, os, re, sys, unicodedata
from collections import Counter, defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PRICES = os.path.join(ROOT, "content/prices/wine_prices.csv")
DETAILS = os.path.join(ROOT, "content/prices/wine_details.csv")
DRY = os.environ.get("DRY") == "1"
csv.field_size_limit(sys.maxsize)

SMALL = {"le", "la", "les", "l", "d", "de", "du", "des", "et", "the", "of", "di", "del", "della"}
NOISE = {"half", "magnum", "jeroboam", "imperial", "double", "bottle", "case", "owc", "nv", "ml", "cl", "75cl", "150cl", "37", "5cl",
         "red", "rouge", "wine", "vin", "stained", "label"}
CLASS = {"grand", "cru", "crus", "classe", "classes", "premier", "1er", "2e", "3e", "4e", "5e", "2eme", "3eme", "4eme", "5eme",
         "deuxieme", "troisieme", "quatrieme", "cinquieme", "second", "superieur", "superieure", "bourgeois", "exceptionnel",
         "appellation", "controlee", "aoc", "ac", "aop", "en", "1855", "medoc", "saint", "st", "a", "b", "chateau", "mis", "bouteille", "au"}
HOUSE = {"chateau", "domaine", "clos", "maison", "famille", "vignobles"}
# words a shop may add to a house's short name without making it another house ("Alias" -> "Alias Wines")
ADDS = HOUSE | {"wines", "wine", "winery", "estate", "estates", "vineyards", "vineyard", "cellars", "fils", "co", "family", "bodega",
                "bodegas", "cantina", "tenuta", "weingut", "domaines", "and", "et", "azienda", "agricola", "chateaux", "pere"}


def words(s):
    s = unicodedata.normalize("NFD", s or "")
    s = "".join(c for c in s if unicodedata.category(c) != "Mn").lower()
    return [w for w in re.split(r"[^a-z0-9]+", s) if w]


def own(s):
    """The words that make a name: no years, sizes, articles or shop extras."""
    return [w for w in words(s) if w not in SMALL and w not in NOISE and not re.fullmatch(r"(19|20)\d\d|\d+", w)]


def wine_key(name):
    return " ".join(own(name))


def producer_map(rows):
    """(wine key) -> real producer, for wines that some shops file under a word of their own name."""
    by_wine = defaultdict(Counter)
    for r in rows:
        k = wine_key(r["wine"])
        if len(k.split()) >= 2 and r["producer"]:
            by_wine[k][r["producer"]] += 1
    fixes = {}
    for k, producers in by_wine.items():
        name = set(k.split())
        short = [p for p in producers if set(own(p)) and set(own(p)) <= name and not (set(own(p)) & HOUSE)]
        if not short:
            continue
        real = [p for p in producers if p not in short]
        # the real ones must all be the same house (accents, "Château"/"Chateau" aside)
        houses = {" ".join(w for w in own(p) if w not in HOUSE) for p in real}
        if len(houses) != 1 or not real:
            continue
        best = Counter({p: producers[p] for p in real}).most_common(1)[0][0]
        if any(c in best for c in ":,("):
            continue
        core = set(own(best)) - HOUSE
        for p in short:
            sp = set(own(p)) - HOUSE
            # Carillon d'Angelus -> Château Angélus (its word is in the wine's name), Alias -> Alias Wines (only a house word added);
            # never Aldo Conterno -> Giacomo Conterno or Allegrini -> Franco Allegrini (another person)
            if (core and core <= name) or (core >= sp and core - sp <= ADDS):
                fixes[(k, p)] = best
    return fixes


def bordeaux_name(r, details):
    """The château's name for a Bordeaux wine named only by its classification and place, else None."""
    d = details.get((r["wine"], r["producer"], r["vintage"], r["size_ml"]))
    if not d or d.get("region") != "Bordeaux" or not r["producer"]:
        return None
    if not set(own(r["producer"])) & HOUSE and not own(r["producer"]):
        return None
    place = set(words(" ".join([d.get("appellation", ""), d.get("region", ""), d.get("country", ""), "estephe emilion julien"])))
    # only classification and place words: nothing of any estate's own name (a mis-filed producer is not given a new wine name)
    left = [w for w in own(r["wine"]) if w not in CLASS and w not in place]
    if left or not own(r["wine"]):
        return None
    return r["producer"]


def main():
    prices = list(csv.DictReader(open(PRICES, newline="", encoding="utf-8")))
    details = list(csv.DictReader(open(DETAILS, newline="", encoding="utf-8")))
    dkey = {(d["wine"], d["producer"], d["vintage"], d["size_ml"]): d for d in details}
    pfix = producer_map(prices)
    change = {}          # (wine, producer, vintage, size) -> (new wine, new producer)
    for r in prices:
        k = (r["wine"], r["producer"], r["vintage"], r["size_ml"])
        wine, producer = r["wine"], r["producer"]
        producer = pfix.get((wine_key(wine), producer), producer)
        nb = bordeaux_name({**r, "producer": r["producer"]}, dkey)
        if nb:
            wine = nb
        if (wine, producer) != (r["wine"], r["producer"]):
            change[k] = (wine, producer)
    shown = set()
    for k, (w, p) in sorted(change.items()):
        if (k[0], k[1]) not in shown:
            shown.add((k[0], k[1]))
            print(f"{k[1]!r} / {k[0]!r}  ->  {p!r} / {w!r}")
    print(f"\n{len(change)} rows ({len(shown)} wines) renamed")
    if DRY:
        return
    for path, rows in ((PRICES, prices), (DETAILS, details)):
        cols = list(rows[0].keys())
        for r in rows:
            k = (r["wine"], r["producer"], r["vintage"], r["size_ml"])
            if k in change:
                r["wine"], r["producer"] = change[k]
        with open(path, "w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=cols)
            w.writeheader()
            w.writerows(rows)


if __name__ == "__main__":
    main()
