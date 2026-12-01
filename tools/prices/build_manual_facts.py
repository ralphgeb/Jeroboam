#!/usr/bin/env python3
"""content/wine_facts.yaml (hand-written "Did you know?" facts) -> content/prices/facts/places.tsv + producers.tsv (key, name, fact),
read by build_app_wines.py. Prints how many wines each table reaches.   python3 tools/prices/build_manual_facts.py"""
import csv, os, sys
import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import factkeys as K

csv.field_size_limit(10 ** 9)
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = os.path.join(ROOT, "content/prices/facts")
d = yaml.safe_load(open(os.path.join(ROOT, "content/wine_facts.yaml"), encoding="utf-8"))
os.makedirs(OUT, exist_ok=True)

places, producers = {}, {}        # key -> (name, [facts]); the same place or winery listed again adds another fact (a wine picks one by a stable hash)
def add(table, key, name, fact):
    n, facts = table.setdefault(key, (name, []))
    if fact not in facts: facts.append(fact)
for p in d["places"]:
    add(places, K.place_key(p.get("country", ""), p.get("region", ""), p.get("appellation", "")),
        ", ".join(x for x in (p.get("appellation"), p.get("region"), p.get("country")) if x), p["fact"])
for p in d["producers"]:
    for n in p["names"]:
        add(producers, K.producer_key(n), n, p["fact"])
for fn, table in (("places.tsv", places), ("producers.tsv", producers)):
    with open(os.path.join(OUT, fn), "w", encoding="utf-8") as f:
        for k, (n, facts) in sorted(table.items()):
            for fact in facts:
                f.write(f"{k}\t{n}\t{fact}\n")
    print(fn, len(table), "keys,", sum(len(v[1]) for v in table.values()), "facts")

# coverage over the wine list
n = hit_prod = hit_place = both = 0
seen_prod = set()
for r in csv.DictReader(open(os.path.join(ROOT, "content/prices/wine_details.csv"), encoding="utf-8")):
    n += 1
    c, g, a = r["country"], r["region"], r["appellation"]
    pk = K.producer_key(r["producer"]) if r["producer"] else None
    prod = pk in producers
    pl = c and any(K.place_key(*x) in places for x in ((c, g, a), (c, g, ""), (c, "", "")))
    hit_prod += prod; hit_place += bool(pl); both += bool(prod or pl)
    if prod: seen_prod.add(pk)
print(f"{n:,} wines: a winery fact for {hit_prod:,}, a place fact for {hit_place:,}, one of them for {both:,} ({100 * both / n:.0f}%); the rest fall back to the grape's fact")
print(len(seen_prod), "of", len(producers), "producer names found in the list")
