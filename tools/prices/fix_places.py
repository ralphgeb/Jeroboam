"""Places some shops filed wrongly: a "Bordeaux blend" from California or Australia tagged Bordeaux, France; a word in a description
read as a place ("fully" -> Fully in Valais, "fino", "palette"). Patches content/prices/wine_details.csv in place (idempotent);
run after enrich_details.py, then build_app_wines.py. Found when DAOU Soul of a Lion (Paso Robles) showed "Paso Robles, Bordeaux, France"."""
import collections, csv, os

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PATH = os.path.join(ROOT, "content/prices/wine_details.csv")
CALIFORNIA = {"Paso Robles", "Yountville", "Sonoma County", "Knights Valley", "Rutherford", "Diamond Mountain", "Santa Cruz Mountains",
              "Howell Mountain", "Alexander Valley", "Napa Valley", "Oakville", "Stags Leap District", "Mount Veeder", "Spring Mountain District",
              "St. Helena", "Calistoga", "Atlas Peak", "Coombsville", "Russian River Valley", "Dry Creek Valley", "Sta. Rita Hills",
              "Santa Ynez Valley", "Santa Maria Valley", "Carneros", "Los Carneros", "Moon Mountain District", "Chalk Hill"}
ITALY = {"Bolgheri": "Tuscany", "Valpolicella": "Veneto", "Toscana": "Tuscany", "Maremma": "Tuscany"}
NOT_PLACES = {"Fully", "Fino", "Palette"}   # words of a description, not this wine's place

def stray_valais(r):
    """Left behind by the "Fully" fix before 2 Dec 2026: the appellation was cleared but Valais, Switzerland stayed (every Mouton
    Rothschild, Rauzan-Ségla, Caymus, Penfolds... showed Valais)."""
    return r["region"] == "Valais" and r["appellation"] == "" and not any(w in (r["wine"] + " " + r["producer"]).lower()
        for w in ("valais", "wallis", "fendant", "petite arvine", "arvine", "humagne", "cornalin", "amigne", "heida", "sion"))


def main():
    rows = list(csv.DictReader(open(PATH, newline="", encoding="utf-8")))
    cols = list(rows[0].keys())
    n = 0
    # where each producer's other wines are: a description word must not move a whole château to Switzerland
    home = {}
    for r in rows:
        if r["country"] and not stray_valais(r) and r["appellation"] not in NOT_PLACES:
            home.setdefault(r["producer"].lower(), collections.Counter())[(r["country"], r["region"])] += 1
    def place_of(r):
        c = home.get(r["producer"].lower())
        return c.most_common(1)[0][0] if c else ("", "")
    for r in rows:
        if stray_valais(r):
            r["country"], r["region"] = place_of(r)
            n += 1
            continue
        a, before = r["appellation"], (r["country"], r["region"], r["appellation"])
        name = (r["wine"] + " " + r["producer"]).lower()
        # a description word taken for a place, whatever the region: kept only when the wine's name says it
        if a in NOT_PLACES and a.lower() not in name:
            r["appellation"] = ""
            # the region and country came from the same word: the producer's other wines say where it really is
            r["country"], r["region"] = place_of(r)
            if "vega sicilia" in name: r["country"], r["region"] = "Spain", "Ribera del Duero"
            if (r["country"], r["region"], r["appellation"]) != before: n += 1
            continue
        if r["region"] != "Bordeaux":
            continue
        if a in CALIFORNIA:
            r["country"], r["region"] = "United States", "California"
        elif a in ITALY:
            r["country"], r["region"] = "Italy", ITALY[a]
        elif a == "Australia":
            r["country"], r["region"], r["appellation"] = "Australia", "", ""
        elif a in NOT_PLACES:
            if "vega sicilia" in (r["wine"] + " " + r["producer"]).lower():
                r["country"], r["region"], r["appellation"] = "Spain", "Ribera del Duero", ""
            elif r["country"] != "France":
                r["region"], r["appellation"] = "", ""
            else:
                r["appellation"] = ""
        if (r["country"], r["region"], r["appellation"]) != before:
            n += 1
    w = csv.DictWriter(open(PATH, "w", newline="", encoding="utf-8"), fieldnames=cols)
    w.writeheader(); w.writerows(rows)
    print(f"{n} rows with a wrong place fixed")

if __name__ == "__main__":
    main()
