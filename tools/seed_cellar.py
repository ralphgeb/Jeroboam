#!/usr/bin/env python3
"""Demo cellar for an Appetize build (owner, 3 Dec: Duo screenshots need a full cellar).

Runs on a GitHub runner (appetize.yml, input demo_cellar). Reads the scanned wines from the worker (/wines/export), their
shared shop prices (/prices/export) and, with the owner's ADMIN_KEY, the label photos phones shared (/admin/photos), and writes
Jeroboam/Resources/DemoCellar/cellar.json + <n>.jpg. The app loads it on first launch when Info.plist JeroDemoCellar = 1
(DemoCellar.swift). No key is written into the app.

env: PRICE_DB_URL, PRICE_DB_KEY (app key), ADMIN_KEY (optional: without it the bottles have no photos)
"""
import json, os, random, sys, unicodedata, urllib.request

BASE = os.environ["PRICE_DB_URL"].rstrip("/")
KEY = os.environ["PRICE_DB_KEY"]
ADMIN = os.environ.get("ADMIN_KEY", "")
OUT = sys.argv[1] if len(sys.argv) > 1 else "Jeroboam/Resources/DemoCellar"
WANT = int(os.environ.get("DEMO_COUNT", "36"))


def get(path, headers, raw=False):
    req = urllib.request.Request(BASE + path, headers={**headers, "user-agent": "jero-ci"})
    with urllib.request.urlopen(req, timeout=60) as r:
        data = r.read()
    return data if raw else json.loads(data)


def fold(s):
    s = unicodedata.normalize("NFD", s or "")
    s = "".join(c for c in s if unicodedata.category(c) != "Mn").lower()
    return "".join(c for c in s if c.isalnum() or c == " ")


def key(w):
    name = " ".join(fold(w.get("name", "")).split())
    return "|".join(x.strip() for x in (fold(w.get("producer", "")), name, fold(w.get("vintage", ""))))


rows = get("/wines/export?limit=3000", {"x-jero-key": KEY})["rows"]
wines = {}
for r in rows:
    try:
        w = json.loads(r["json"]) if r.get("json") else None
    except Exception:
        w = None
    if not w or not w.get("found") or not w.get("name") or not w.get("producer"):
        continue
    wines.setdefault(key(w), w)
print(f"{len(wines)} scanned wines")

prices = {}
try:
    for p in get("/prices/export?limit=20000", {"x-jero-key": KEY})["rows"]:
        if p.get("usd"):
            prices.setdefault("|".join(p["key"].split("|")[:3]), p)
except Exception as e:
    print("no prices:", e)

photos = {}
if ADMIN:
    try:
        for ph in get("/admin/photos", {"x-jero-admin": ADMIN})["photos"]:
            if ph.get("wine_key"):
                photos.setdefault(ph["wine_key"], ph["id"])
        print(f"{len(photos)} wines with a shared label photo")
    except Exception as e:
        print("photos not available:", e)
else:
    print("ADMIN_KEY not set: no label photos")

# wines with a photo first, then the rest; a mix of countries and styles
random.seed(7)
keys = list(wines)
random.shuffle(keys)
keys.sort(key=lambda k: (k not in photos, not wines[k].get("grapes")))
picked, seen = [], set()
for k in keys:
    w = wines[k]
    tag = (fold(w.get("producer", "")), fold(w.get("name", "")))
    if tag in seen:
        continue
    seen.add(tag)
    picked.append(k)
    if len(picked) >= WANT:
        break

os.makedirs(OUT, exist_ok=True)
out = []
for i, k in enumerate(picked):
    w = wines[k]
    item = {"wine": w, "quantity": random.choice([1, 1, 1, 2, 2, 3, 6]), "daysAgo": random.randint(1, 120)}
    p = prices.get(k)
    if p:
        item["price"] = {"usd": float(p["usd"]), "source": p.get("source") or "Shop price", "url": p.get("url")}
    if k in photos:
        try:
            jpg = get("/admin/photo?id=" + urllib.request.quote(photos[k]), {"x-jero-admin": ADMIN}, raw=True)
            name = f"demo{i:02d}.jpg"
            open(os.path.join(OUT, name), "wb").write(jpg)
            item["photo"] = name
        except Exception as e:
            print("photo failed:", k, e)
    if random.random() < 0.4 and p:
        item["paid"] = round(float(p["usd"]) * random.uniform(0.7, 1.1), 2)
    out.append(item)

json.dump(out, open(os.path.join(OUT, "cellar.json"), "w"), ensure_ascii=False, indent=1)
print(f"demo cellar: {len(out)} bottles, {sum(1 for o in out if 'photo' in o)} with photos, {sum(1 for o in out if 'price' in o)} priced")
if len(out) < 30:
    sys.exit("fewer than 30 wines")
