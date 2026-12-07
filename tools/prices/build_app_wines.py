#!/usr/bin/env python3
"""The full wine list the app downloads (prices + details), as one compressed file: content/prices/app_wines.tsv.z
(raw deflate of a tab-separated text). Columns:
 name, producer, vintage, size_ml, usd, low_usd, high_usd, shops, cheapest_link,
 colour (r/w/p/s/o or empty), country, region, appellation, grapes (; separated), aromas (; separated), score (0-100 or empty), score_link,
 grape percents (; separated, same order as the grapes, empty when unknown),
 critics (; separated 'Wine Advocate 96', 'Jancis Robinson 17/20'), critic links (; separated, same order: the shop page quoting each score),
 food pairings (; separated, up to 4), fun fact id ('f12', or empty),
 prices by region ('|' separated 'UK:18.50:GBP:link'; regions US, UK, EU, CH, CA, AU, NZ; the region's average shop price in its own
 currency, and its cheapest shop's link without https:// — empty when it is the cheapest_link column's). The app compares menus and
 scans with shops of the same region (a European wine list is not compared with American shop prices).
The fun facts are stored once each at the end of the file, one per line: '#fact<TAB>f12<TAB>text' (a line with fewer than 8 columns, so
older apps skip it). A wine takes its own fact, else its winery's, else its place's, else its main grape's
(content/prices/facts/{labels,producers,places}.tsv from wine_facts.py, content/grapes.yaml).
Joins content/prices/wine_prices.csv with content/prices/wine_details.csv row by row (same wine/producer/vintage/size).
Run: python3 tools/prices/build_app_wines.py"""
import csv, os, re, sys, zlib
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import factkeys as K
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
csv.field_size_limit(10**9)
PRICES = os.path.join(ROOT, "content/prices/wine_prices.csv")
DETAILS = os.path.join(ROOT, "content/prices/wine_details.csv")
OUT = os.path.join(ROOT, "content/prices/app_wines.tsv.z")
GBP_TO_USD = 1.0990 / 0.83735
SKIP = re.compile(r"\b(keg|kegs|cans?|can pack|gift card|voucher|subscription|club membership)\b", re.I)
NAMED = [(re.compile(r"\bdouble magnum\b", re.I), 3000), (re.compile(r"\bmagnum\b", re.I), 1500), (re.compile(r"\bjeroboam\b", re.I), 3000),
         (re.compile(r"\brehoboam\b", re.I), 4500), (re.compile(r"\bmethuselah\b", re.I), 6000), (re.compile(r"\bimperial\b", re.I), 6000),
         (re.compile(r"\bhalf[- ]bottle\b|\bdemi\b", re.I), 375)]
def size_from_name(name):
    m = re.search(r"(\d+(?:[.,]\d+)?)\s*(litres?|liters?|ltrs?|l)\b", name, re.I)
    if m: return round(float(m.group(1).replace(",", ".")) * 1000)
    m = re.search(r"(\d+(?:[.,]\d+)?)\s*cl\b", name, re.I)
    if m: return round(float(m.group(1).replace(",", ".")) * 10)
    m = re.search(r"(\d{3,5})\s*ml\b", name, re.I)
    if m: return int(m.group(1))
    for rx, ml in NAMED:
        if rx.search(name): return ml
    return None
COL = {"red": "r", "white": "w", "rose": "p", "rosé": "p", "sparkling": "s", "orange": "o", "fortified": "f", "sweet": "d", "dessert": "d"}
clean = lambda s: (s or "").replace("\t", " ").replace("\n", " ").replace("\r", " ").strip()
def semi(s): return ";".join(x.strip() for x in re.split(r"[;,|/]", s or "") if x.strip())

def load_facts(name):
    f = os.path.join(ROOT, "content/prices/facts", name)
    out = {}
    if os.path.exists(f):
        for line in open(f, encoding="utf-8"):
            k, _, fact = line.rstrip("\n").split("\t")
            out.setdefault(k, []).append(fact)
    return out
FACT_LABEL, FACT_PRODUCER, FACT_PLACE = load_facts("labels.tsv"), load_facts("producers.tsv"), load_facts("places.tsv")
import yaml
FACT_GRAPE = {g["name"]: g["fact"] for g in yaml.safe_load(open(os.path.join(ROOT, "content/grapes.yaml"), encoding="utf-8")) if g.get("fact")}
fact_ids, fact_kinds = {}, {}
# the id says what the fact is about (owner, 2 Dec: a Saint-Aubin white showed Burgundy's Gamay ban): 'f' = this wine or its winery,
# 'p' = its place, 'g' = its grape. Apps after build 106 show only 'f' facts from the list and ask for one about the wine otherwise.
PREFIX = {"wine": "f", "winery": "f", "place": "p", "grape": "g"}
def fact_id(text, kind):
    k = (text, PREFIX[kind])
    if k not in fact_ids:
        fact_ids[k] = PREFIX[kind] + format(len(fact_ids), "x")
    fact_kinds[kind] = fact_kinds.get(kind, 0) + 1
    return fact_ids[k]
def pick(facts, seed):      # one of several facts, the same one for every vintage and size of a wine
    return facts[zlib.crc32(seed.encode("utf-8")) % len(facts)]
def fact_for(r, d, grapes):
    seed = K.label_key(r["producer"], r["wine"])
    t = FACT_LABEL.get(seed)
    if t: return fact_id(pick(t, seed), "wine")
    t = FACT_PRODUCER.get(K.producer_key(r["producer"])) if r["producer"] else None
    if t: return fact_id(pick(t, seed), "winery")
    c, rg, ap = d.get("country", ""), d.get("region", ""), d.get("appellation", "")
    for k in ((c, rg, ap), (c, rg, ""), (c, "", "")) if c else ():
        t = FACT_PLACE.get(K.place_key(*k))
        if t: return fact_id(pick(t, seed), "place")
    t = FACT_GRAPE.get(grapes[0]) if grapes else None
    return fact_id(t, "grape") if t else ""

dets = {}
with open(DETAILS, newline="", encoding="utf-8") as f:
    for r in csv.DictReader(f):
        dets[(r["wine"], r["producer"], r["vintage"], r["size_ml"])] = r
REGION = {"US": "US", "UK": "UK", "Zealand": "NZ", "Canada": "CA", "Australia": "AU", "Switzerland": "CH",
          "IT": "EU", "FR": "EU", "Netherlands": "EU", "Ireland": "EU", "Germany": "EU", "EU": "EU"}
SHOP = re.compile(r"([^;()]+?)\s*\(([^()]*)\):\s*([\d.]+)\s*([A-Z]{3})")

def regional(r):
    """'UK:18.50:GBP:|EU:22.00:EUR:shop.eu/x': each region's average price in its own currency and its cheapest shop's link."""
    links = {}
    for part in (r.get("links") or "").split(" ; "):
        if ": " in part:
            name, url = part.split(": ", 1); links.setdefault(name.strip(), url.strip())
    regs = {}
    for m in SHOP.finditer(r.get("prices") or ""):
        reg = REGION.get(m.group(2).split()[-1])
        if not reg: continue
        try: v = float(m.group(3))
        except ValueError: continue
        if v <= 0: continue
        regs.setdefault(reg, []).append((v, m.group(4), links.get(m.group(1).strip(), "")))
    main = clean(r.get("cheapest_link")).replace("https://", "", 1)
    out = []
    for reg, xs in sorted(regs.items()):
        cur = max(set(c for _, c, _ in xs), key=[c for _, c, _ in xs].count)
        vs = [(v, l) for v, c, l in xs if c == cur]
        avg = sum(v for v, _ in vs) / len(vs)
        link = clean(min(vs)[1]).replace("https://", "", 1)
        out.append(f"{reg}:{avg:.2f}:{cur}:{'' if link == main else link}")
    return "|".join(out)

out, n, withd = [], 0, 0
with open(PRICES, newline="", encoding="utf-8") as f:
    for r in csv.DictReader(f):
        try: usd = float(r["avg_price_usd"] or 0)
        except ValueError: continue
        if usd <= 0 or SKIP.search(r["wine"]): continue
        d = dets.get((r["wine"], r["producer"], r["vintage"], r["size_ml"]), {})
        named = size_from_name(r["wine"])
        size = int(float(r["size_ml"] or 750))
        if named and named != size: size = named
        if size > 18000: continue
        lo = float(r["min_price_gbp"] or 0) * GBP_TO_USD
        hi = float(r["max_price_gbp"] or 0) * GBP_TO_USD
        sc = ""
        try:
            v = float(d.get("avg_score") or 0)
            sc = str(round(v)) if v >= 50 else ""
        except ValueError: pass
        slink = clean((d.get("score_links") or "").split(";")[0].split(" ")[0]).replace("https://", "", 1) if sc else ""
        # blend percentages ("Merlot 60%, Cabernet Franc 40%") give the grapes in order, and the percent column
        pairs = re.findall(r"([^,%]+?)\s+(\d{1,3})%", d.get("grape_blend") or "")
        # every critic's score and the shop page that quotes it (same order): 'Wine Advocate 96;Vinous 95;Jancis Robinson 17/20'
        crits = clinks = ""
        if sc:
            src = dict(x.split(": ", 1) for x in (d.get("score_sources") or "").split(" ; ") if ": " in x)
            names, urls = [], []
            for part in (d.get("scores") or "").split(" ; "):
                m = re.match(r"(.+?): ([\d.]+)(/20)?$", part.strip())
                if not m: continue
                v = float(m.group(2)); names.append(f"{m.group(1)} {v:g}{m.group(3) or ''}")
                urls.append(clean(src.get(m.group(1), "")).replace("https://", "", 1))
            crits, clinks = ";".join(names[:8]), ";".join(urls[:8])
        gr = semi(clean(d.get("grapes"))); pct = ""
        if pairs and 95 <= sum(int(p) for _, p in pairs) <= 105:
            gr = ";".join(g.strip() for g, _ in pairs); pct = ";".join(p for _, p in pairs)
        row = [clean(r["wine"]), clean(r["producer"]), clean(r["vintage"]), str(size), f"{usd:.0f}", f"{lo:.0f}", f"{hi:.0f}", clean(r["shops_count"]),
               clean(r.get("cheapest_link")).replace("https://", "", 1),
               COL.get((d.get("color") or "").strip().lower(), ""), clean(d.get("country")), clean(d.get("region")), clean(d.get("appellation")),
               gr, semi(clean(d.get("aromas"))), sc, slink, pct, crits, clinks,
               ";".join(x.strip() for x in clean(d.get("food")).split(";") if x.strip()),
               fact_for(r, d, [g for g in gr.split(";") if g]), regional(r)]
        if any(row[9:20]): withd += 1
        out.append("\t".join(row))
        n += 1
out += [f"#fact\t{i}\t{clean(t)}" for (t, _), i in fact_ids.items()]
print("fun facts:", len(fact_ids), "different, used by wine / winery / place / grape =", fact_kinds)
text = "\n".join(out) + "\n"
c = zlib.compressobj(9, zlib.DEFLATED, -15)
blob = c.compress(text.encode("utf-8")) + c.flush()
open(OUT, "wb").write(blob)
print(n, "wines,", withd, "with details;", round(len(text) / 1e6, 1), "MB text ->", round(len(blob) / 1e6, 1), "MB file")
