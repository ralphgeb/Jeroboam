#!/usr/bin/env python3
"""Looks up every wine on a restaurant wine list that phones sent (worker table `menus`) and stores what it finds in the shared
wine table, the same way a phone's scan does (POST /wine), so the next scan of any of these wines is free and complete.

  python3 tools/menu_wines.py <menu id>      one list
  python3 tools/menu_wines.py requested      every list the owner asked for on halopro.xyz/jero (Fetch details)

Gemini with Google Search through the worker's /gemini route (its daily caps apply: the script stops when one is reached and the
list is marked "partial"; run it again another day). 8 wines per call, about 1-2 c per call. Wines the table already knows as
checked are skipped. Env URL, KEY (GitHub secrets PRICE_DB_URL / PRICE_DB_KEY)."""
import json, os, re, sys, urllib.request, urllib.error

URL, KEY = os.environ["URL"].rstrip("/"), os.environ["KEY"]
DEVICE = "00000000-0000-4000-8000-00000000a6e7"     # the agent's own allowance (not a phone's)

def call(path, body=None, headers=None):
    data = json.dumps(body).encode() if body is not None else None
    h = {"x-jero-key": KEY, "content-type": "application/json", "user-agent": "jero-menu-agent"}
    h.update(headers or {})
    req = urllib.request.Request(URL + path, data=data, method="POST" if body is not None else "GET", headers=h)
    with urllib.request.urlopen(req, timeout=120) as r:
        return json.loads(r.read().decode())

def known(key):
    try:
        j = json.loads(call("/wine?key=" + urllib.request.quote(key))["json"])
        return bool(j.get("checked")) and bool(j.get("grapes"))
    except Exception:
        return False

PROMPT = """You are a wine expert. Look up each wine below (from a restaurant wine list in {country}) with Google Search and answer
with ONE JSON object, no other text: {{"w": [{{"i": number, "name": "", "producer": "", "region": "", "country": "", "grapes": [],
"grape_percent": [], "style": "red|white|rose|sparkling|sweet|fortified|orange", "notes": ["3-5 aroma words"], "palate": "one sentence",
"food": ["up to 4"], "window": "e.g. 2024-2035", "fact": "one true sentence about this wine or estate", "price": number, "currency": "{cur}",
"sure": true|false}}]}}
name = the wine's own name or appellation; producer = the winery; price = usual shop price of a 750 ml bottle in {country}, in {cur}.
sure = false when you could not find this exact wine. Never invent: leave a field empty when unknown.

{lines}"""

def gemini(prompt):
    r = call("/gemini", {"prompt": prompt, "thinking": {"thinkingLevel": "low"}},
             headers={"x-jero-device": DEVICE, "x-jero-tf": "1"})
    if "error" in r:
        raise RuntimeError(r["error"].get("message") if isinstance(r["error"], dict) else str(r["error"]))
    text = "".join(p.get("text", "") for c in r.get("candidates", [])[:1] for p in c.get("content", {}).get("parts", [])
                   if not p.get("thought"))
    m = re.search(r"\{.*\}", text, re.S)
    return json.loads(m.group(0)) if m else {"w": []}

def identity(src, a):
    vint = str(src.get("vintage") or "")
    return {
        "found": True, "name": a.get("name") or src.get("name", ""), "producer": a.get("producer") or src.get("producer", ""),
        "region": a.get("region") or src.get("region", ""), "country": a.get("country") or src.get("country", ""),
        "grapes": a.get("grapes") or [], "vintage": vint if re.fullmatch(r"\d{4}", vint) else "",
        "style": a.get("style") or src.get("colour", ""), "tastingNotes": a.get("notes") or [], "palate": a.get("palate", ""),
        "food": a.get("food") or [], "priceLow": float(a.get("price") or 0), "priceHigh": float(a.get("price") or 0),
        "currency": a.get("currency") or "USD", "confidence": "high" if a.get("sure") else "medium", "funFact": a.get("fact", ""),
        "drinkWindow": a.get("window") or None,
        "grapePercent": [int(x) for x in a.get("grape_percent") or [] if str(x).isdigit()] or None,
        "checked": bool(a.get("sure")),
    }

def do_menu(menu):
    wines = [w for w in menu["wines"] if not known(w["key"])]
    print(f"{menu['id']}: {menu.get('restaurant') or 'wine list'} ({menu.get('country')}), {len(menu['wines'])} wines, {len(wines)} to look up")
    done = 0
    try:
        for i in range(0, len(wines), 8):
            part = wines[i:i + 8]
            lines = "\n".join(f"{j}. {w.get('producer','')} | {w.get('name','')} | {w.get('vintage','')} | {w.get('region','')} {w.get('country','')}"
                              for j, w in enumerate(part))
            ans = gemini(PROMPT.format(country=menu.get("country") or "the restaurant's country", cur=menu.get("currency") or "USD", lines=lines))
            for a in ans.get("w", []):
                try: src = part[int(a.get("i"))]
                except (TypeError, ValueError, IndexError): continue
                w = identity(src, a)
                if not w["name"]: continue
                call("/wine", {"key": src["key"], "json": json.dumps(w), "name": w["name"], "producer": w["producer"], "vintage": w["vintage"],
                               "region": w["region"], "country": w["country"], "style": w["style"], "count": False})
                done += 1
            print(f"  {min(i + 8, len(wines))}/{len(wines)} looked up")
    except (RuntimeError, urllib.error.HTTPError) as e:
        print("  stopped:", e)
        call("/menu/fetched", {"id": menu["id"], "done": False, "note": f"{done} of {len(wines)} looked up; stopped: {str(e)[:120]}"})
        return
    call("/menu/fetched", {"id": menu["id"], "done": True, "note": f"{done} of {len(wines)} looked up"})

def main():
    arg = sys.argv[1] if len(sys.argv) > 1 else "requested"
    menus = call("/menus/export" + ("" if arg == "requested" else "?id=" + arg))["menus"]
    if not menus: print("No lists to look up."); return
    for m in menus: do_menu(m)

if __name__ == "__main__":
    main()
