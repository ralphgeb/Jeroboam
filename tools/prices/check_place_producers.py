"""Producers in the wine list that look like only a place ("Margaux", "Napa", "Alta Alella"): Claude says, for each, whether it is a
real winery's name (kept), who really makes the wine (replaced), or neither (the wine is removed). Runs on a runner through the
worker's /claude route (one device number; stops at the worker's daily allowance). Writes content/prices/producer_checks.json
({producer: {"ok": true} | {"producer": "..."} | {"remove": true}}), which tools/prices/clean_list.py applies.

Env URL, KEY, LIMIT (max producers, optional). Already-checked producers are skipped, so it can run again after a stop."""
import json, os, sys, time, urllib.error, urllib.request, zlib
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fix_names import HOUSE, own, words  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
LIST = os.path.join(ROOT, "content/prices/app_wines.tsv.z")
OUT = os.path.join(ROOT, "content/prices/producer_checks.json")
URL, KEY = os.environ["URL"].rstrip("/"), os.environ["KEY"]
LIMIT = int(os.environ.get("LIMIT") or 10**6)
DEVICE = "00000000-0000-0000-0000-00000c4ec4e5"
BATCH = 40


class Limit(Exception):
    pass


def claude(prompt):
    body = {"model": "claude-haiku-5-5", "max_tokens": 3000, "thinking": {"type": "disabled"}, "output_config": {"effort": "low"},
            "messages": [{"role": "user", "content": prompt}]}
    req = urllib.request.Request(URL + "/claude", data=json.dumps(body).encode(), method="POST",
                                 headers={"x-jero-key": KEY, "content-type": "application/json", "x-jero-device": DEVICE,
                                          "user-agent": "jero-producers"})
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            out = "".join(b.get("text", "") for b in json.loads(r.read()).get("content", []))
    except urllib.error.HTTPError as e:
        if e.code == 429:
            raise Limit()
        raise
    a, b = out.find("["), out.rfind("]")
    return json.loads(out[a:b + 1]) if 0 <= a < b else []


def candidates():
    rows = [l.split("\t") for l in zlib.decompress(open(LIST, "rb").read(), -15).decode().split("\n") if l and not l.startswith("#")]
    places = set()
    for f in rows:
        if len(f) > 12:
            places.update(words(f[11] + " " + f[12]))
    found = defaultdict(lambda: {"wines": [], "place": set()})
    for f in rows:
        p = f[1]
        core = set(own(p)) - HOUSE
        if p and core and core <= places:
            c = found[p]
            if len(c["wines"]) < 3 and f[0] not in c["wines"]:
                c["wines"].append(f[0])
            if len(f) > 12:
                c["place"].add(", ".join(x for x in (f[12], f[11], f[10]) if x))
    return found


def main():
    done = json.load(open(OUT, encoding="utf-8")) if os.path.exists(OUT) else {}
    todo = [(p, c) for p, c in sorted(candidates().items()) if p not in done][:LIMIT]
    print(f"{len(todo)} producers to check ({len(done)} already checked)")
    for i in range(0, len(todo), BATCH):
        part = todo[i:i + BATCH]
        lines = "\n".join(f'{n + 1}. producer "{p}" | wines: {"; ".join(c["wines"])} | place: {"; ".join(sorted(c["place"])[:2])}'
                          for n, (p, c) in enumerate(part))
        prompt = ("Each line is a producer from a wine shop list whose name looks like only a place, with some of its wines. For each, "
                  "say whether the producer is the real name of a winery or brand as printed on its labels (many wineries are named after "
                  "their place: 'Alta Alella', '1881 Napa', 'Columbia Winery'), and if it is not, who really makes these wines.\n"
                  "Answer for every line, using what you know; never guess:\n"
                  '- {"n": 1, "ok": true} when the producer is a real winery or brand name\n'
                  '- {"n": 1, "producer": "Real Winery Name"} when it is only a place and you are sure who makes the wines\n'
                  '- {"n": 1, "remove": true} when it is only a place (or a region, a négociant blend label, a shop) and you cannot tell\n'
                  "Reply with only a JSON array.\n\n" + lines)
        try:
            got = claude(prompt)
        except Limit:
            print("STOPPED: the worker's daily allowance is reached; run again tomorrow for the rest.")
            break
        except Exception as e:
            print("ERROR", str(e)[:150])
            continue
        for a in got:
            n = a.get("n")
            if not isinstance(n, int) or not 1 <= n <= len(part):
                continue
            p = part[n - 1][0]
            if a.get("ok"):
                done[p] = {"ok": True}
            elif a.get("producer"):
                done[p] = {"producer": str(a["producer"]).strip()}
            elif a.get("remove"):
                done[p] = {"remove": True}
        print(f"{min(i + BATCH, len(todo))}/{len(todo)}")
        json.dump(done, open(OUT, "w", encoding="utf-8"), ensure_ascii=False, indent=0, sort_keys=True)
        time.sleep(0.3)
    kinds = defaultdict(int)
    for v in done.values():
        kinds[next(iter(v))] += 1
    print("checked:", dict(kinds))
    print("=====CHECKS=====")
    print(json.dumps(done, ensure_ascii=False))
    print("=====END=====")


if __name__ == "__main__":
    main()
