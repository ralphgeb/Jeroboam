"""Give every wine in the online list at least 4 aroma notes, from what Claude knows about its grapes, style, region and age
(no web search). The aromas a wine already has are kept first; only words from the app's own aroma list are used, so every one has
its icon and family colour.

  python3 tools/enrich_aromas.py            dry run
  APPLY=1 python3 tools/enrich_aromas.py    writes through POST /wine/fix
Env URL, KEY, LIMIT (max wines), ONLY (substring of a key). Uses one device number and stops when the worker's daily allowance is reached."""
import json, os, re, time, unicodedata, urllib.request, urllib.error

import yaml

URL, KEY = os.environ["URL"].rstrip("/"), os.environ["KEY"]
APPLY = os.environ.get("APPLY") == "1"
LIMIT = int(os.environ.get("LIMIT") or 10**6)
ONLY = (os.environ.get("ONLY") or "").lower()
DEVICE = "00000000-0000-0000-0000-0000000a20ad"
WANT_MIN, WANT_MAX = 4, 6


class Limit(Exception):
    pass


def call(path, body=None, timeout=60):
    h = {"x-jero-key": KEY, "content-type": "application/json", "user-agent": "jero-aromas", "x-jero-device": DEVICE}
    req = urllib.request.Request(URL + path, data=json.dumps(body).encode() if body is not None else None,
                                 method="POST" if body is not None else "GET", headers=h)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        if e.code == 429:
            raise Limit(path)
        raise


def fold(s):
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return "".join(c for c in s if c.isalnum() or c == " ")


def key(w):
    return "|".join(x.strip() for x in [fold(w.get("producer")), " ".join(fold(w.get("name")).split()), fold(w.get("vintage"))])


def vocabulary():
    vocab = []
    for group in yaml.safe_load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "content", "aromas.yaml"), encoding="utf8")):
        for cat in group.get("categories", []):
            for it in list(cat.get("items", [])) + list(cat.get("also", [])):
                if it not in vocab:
                    vocab.append(it)
    return vocab


VOCAB = vocabulary()
BY_FOLD = {fold(v): v for v in VOCAB}


def ask(w, have):
    grapes = ", ".join(f"{g} {p}%" if p else g for g, p in zip(w.get("grapes", []), (w.get("grape_percent") or []) + [None] * 9)) or "unknown"
    wine = " ".join(x for x in [w.get("producer"), w.get("name"), w.get("vintage")] if x)
    prompt = (f"Wine: {wine}. Style: {w.get('style') or 'unknown'}. Place: {', '.join(x for x in [w.get('region'), w.get('country')] if x) or 'unknown'}. "
              f"Grapes: {grapes}. Palate: {w.get('palate') or 'unknown'}. Aromas already noted: {', '.join(have) or 'none'}.\n"
              f"Using what you know about these grapes, this style, this place and the wine's age, say which aromas this wine typically shows. "
              f"Keep the aromas already noted and add typical ones so the wine has {WANT_MIN} to {WANT_MAX} in total (never fewer than {WANT_MIN}), "
              f"mixing fruit with one or two others (floral, spice, oak, earth, mineral...) as the wine suggests. "
              f"Use ONLY words from this list, spelled exactly: {', '.join(VOCAB)}.\n"
              f'Reply with only JSON: {{"notes": ["..."]}}')
    r = call("/claude", {"model": "claude-haiku-5-5", "max_tokens": 800, "thinking": {"type": "disabled"}, "output_config": {"effort": "low"},
                         "messages": [{"role": "user", "content": prompt}]}, timeout=90)
    out = "".join(b.get("text", "") for b in r.get("content", []))
    a, b = out.find("{"), out.rfind("}")
    got = json.loads(out[a:b + 1]).get("notes", []) if 0 <= a < b else []
    notes = []
    for n in have + got:                                  # what the wine already had comes first
        v = BY_FOLD.get(fold(n)) or (n if n in have else None)
        if v and v not in notes:
            notes.append(v)
    return notes[:WANT_MAX]


def main():
    rows = call("/wines/export?limit=5000")["rows"]
    todo = []
    for r in rows:
        w = json.loads(r.get("json") or "{}")
        if not w.get("name") or (ONLY and ONLY not in key(w)):
            continue
        allnotes = [n for n in (w.get("tasting_notes") or []) if n]
        have = [n for n in allnotes if len(n) <= 24 and len(n.split()) <= 3]      # real aroma words, not sentences
        if len(have) < WANT_MIN or len(have) != len(allnotes):
            todo.append((w, have))
    print(f"{len(rows)} wines, {len(todo)} with fewer than {WANT_MIN} aromas")
    done = bad = 0
    for w, have in todo[:LIMIT]:
        k = key(w)
        try:
            notes = ask(w, have)
        except Limit as e:
            print(f"STOPPED: the worker's daily allowance is reached ({e}). Run again tomorrow for the rest.")
            break
        except Exception as e:
            print(f"ERROR {k}: {str(e)[:120]}")
            bad += 1
            continue
        if len(notes) < WANT_MIN:
            print(f"TOO FEW {k}: {notes}")
            bad += 1
            continue
        print(f"{'SET' if APPLY else 'WOULD SET'} {k}: {have} -> {notes}")
        if APPLY:
            body = {"from": k, "wine": {"name": w["name"], "producer": w.get("producer", ""), "vintage": w.get("vintage", ""), "tasting_notes": notes}}
            try:
                call("/wine/fix", body)
            except Exception as e:
                print(f"  failed: {str(e)[:100]}")
                continue
        done += 1
        time.sleep(0.2)
    print(f"\nDone: {done} wines updated, {bad} not settled")


if __name__ == "__main__":
    main()
