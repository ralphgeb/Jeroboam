#!/usr/bin/env python3
"""Fun facts for the wine list ("Did you know ..."): one surprising, true, little-known sentence per wine, winery and place,
written by Claude Haiku 5.5 through the Message Batches API (half price) and then fact-checked by a second Haiku pass.
Runs on a GitHub runner (.github/workflows/wine_facts.yml; key = the ANTHROPIC_API_KEY repository secret).

  python3 tools/prices/wine_facts.py build    <out> [smoke|full [max]]  requests.jsonl (no API call; smoke = a ~130 request sample; max = cap on the number of requests)
  python3 tools/prices/wine_facts.py generate <out>           batch 1: write the facts
  python3 tools/prices/wine_facts.py verify   <out>           batch 2: check them (true / false / unsure, and is it really fun)
  python3 tools/prices/wine_facts.py write    <out>           labels.tsv, producers.tsv, places.tsv + report.md

The facts are NOT taken from shop descriptions (those are boring and wrong for a different bottling): Claude is told only who the
subject is (name, country, region, a few of its wines) and must answer "unsure" when it does not know something specific and true.
Only facts that are "certain" when written AND "true" + "fun" when checked are kept. The app falls back from wine -> winery ->
place -> grape (content/grapes.yaml facts) so every wine has a line.
Cost (batch prices, Haiku 5.5 $0.05 / $0.25 per MTok): ~60k requests, about $2 in all.
"""
import csv, json, os, random, re, sys, time
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import factkeys as K

csv.field_size_limit(10 ** 9)
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
PRICES = os.path.join(ROOT, "content/prices/wine_prices.csv")
DETAILS = os.path.join(ROOT, "content/prices/wine_details.csv")
MODEL = "claude-haiku-5-5"
IN_PRICE, OUT_PRICE = 0.05, 0.25          # $ per million tokens, batch prices
BANNED = re.compile(r"\b(renowned|iconic|prestigious|world[- ]class|stunning|exquisite|boasts?|nestled|tasting notes?|aromas? of|palate|bouquet|vintage \d{4} (?:scored|received))\b|[0-9]{2,3} points|\$|£|€", re.I)

GEN_SYSTEM = """You write the "Did you know?" line of a wine-lover's app. Give ONE surprising, little-known, TRUE fact about the subject: a quirky story, an odd record, a famous person, a historic event, an unusual rule or tradition, the surprising origin of a name. It should make a wine lover say "I never knew that!".

Do NOT: describe taste, style, grapes, soil, climate, ageing, scores or awards; sound like a shop or a brochure (renowned, iconic, prestigious, world-class, stunning, boasts); mention prices; state the obvious ("Burgundy is known for Pinot Noir"); or repeat what the name already tells.

Truth matters far more than fun. If you do not know a specific, genuinely interesting fact about THIS subject with certainty, return an empty fact and confidence "unsure". Never invent a story, a date, a number or a person. Never guess. Many small producers have no well-known story: "unsure" is the right answer for them.

One sentence, at most 200 characters, plain English. Name the subject in the sentence. Do not start with "Did you know"."""

VERIFY_SYSTEM = """You are a careful wine historian fact-checking one sentence written for a wine app. Check every concrete claim in it (names, dates, numbers, places, who did what).
- verdict "true": you know the claim to be correct and it is about this subject.
- verdict "false": you know it is wrong, or it belongs to a different producer, wine or place.
- verdict "unsure": you cannot confirm it, or part of it looks invented.
Also say whether it is "fun": a surprising, specific detail most wine drinkers would not know (true), as opposed to something generic, obvious or promotional (false)."""

GEN_SCHEMA = {"type": "object", "additionalProperties": False, "required": ["fact", "confidence"],
              "properties": {"fact": {"type": "string"}, "confidence": {"type": "string", "enum": ["certain", "fairly sure", "unsure"]}}}
VER_SCHEMA = {"type": "object", "additionalProperties": False, "required": ["verdict", "fun"],
              "properties": {"verdict": {"type": "string", "enum": ["true", "false", "unsure"]}, "fun": {"type": "boolean"}}}


def build(out, smoke=False, max_req=None):
    os.makedirs(out, exist_ok=True)
    det = {}
    for r in csv.DictReader(open(DETAILS, encoding="utf-8")):
        det[(r["wine"], r["producer"], r["vintage"], r["size_ml"])] = r
    prod_wines, prod_place, labels, places = defaultdict(set), defaultdict(Counter), {}, {}
    for r in csv.DictReader(open(PRICES, encoding="utf-8")):
        d = det.get((r["wine"], r["producer"], r["vintage"], r["size_ml"]), {})
        p = (r.get("producer") or "").strip()
        place = (d.get("country", ""), d.get("region", ""), d.get("appellation", ""))
        if place[0]:
            for k in (place, place[:2] + ("",), place[:1] + ("", "")):
                places.setdefault(K.place_key(*k), k)
        if not p:
            continue
        prod_wines[p].add(r["wine"])
        if place[0]:
            prod_place[p][(place[0], place[1])] += 1
        shops = int(float(r.get("shops_count") or 1)); usd = float(r.get("avg_price_usd") or 0)
        lk = K.label_key(p, r["wine"])
        cur = labels.get(lk)
        if not cur or (shops, usd) > (cur["shops"], cur["usd"]):
            labels[lk] = {"producer": p, "wine": r["wine"], "place": place, "shops": shops, "usd": usd}
    reqs = []
    for p, ws in prod_wines.items():
        if len(p) < 3:
            continue
        c = prod_place[p].most_common(1)
        where = ", ".join(x for x in (c[0][0][1], c[0][0][0]) if x) if c else ""
        names = "; ".join(sorted(ws, key=len)[:5])
        reqs.append({"id": "p:" + K.producer_key(p), "kind": "producer", "name": p, "n": len(ws),
                     "user": f"Subject: the wine producer \"{p}\"" + (f" ({where})" if where else "") + f"\nSome of its wines: {names}"})
    for lk, v in labels.items():
        if v["shops"] >= 3 or v["usd"] >= 100:
            pl = ", ".join(x for x in (v["place"][2], v["place"][1], v["place"][0]) if x)
            reqs.append({"id": "l:" + lk, "kind": "label", "name": v["wine"], "n": v["shops"],
                         "user": f"Subject: the wine \"{v['wine']}\" by {v['producer']}" + (f" ({pl})" if pl else "")})
    for k, (c, r, a) in places.items():
        name = ", ".join(x for x in (a, r, c) if x)
        reqs.append({"id": "w:" + k, "kind": "place", "name": name, "n": 3 - sum(1 for x in (r, a) if x),
                     "user": f"Subject: the wine place \"{name}\"" + (" (an appellation / vineyard area)" if a else " (a wine region)" if r else " (a wine country)")})
    if max_req and len(reqs) > max_req:      # budget: places first, then the winery / wine with the most bottles and shops
        places_ = [r for r in reqs if r["kind"] == "place"]
        rest = sorted((r for r in reqs if r["kind"] != "place"), key=lambda r: -r["n"])
        reqs = places_ + rest[: max_req - len(places_)]
        print(f"budget cap: {max_req} requests kept (the least known wineries and wines are left out)")
    kinds = Counter(r["kind"] for r in reqs)
    print("requests", dict(kinds))
    if smoke:            # a quick sample to read before spending on everything: famous + obscure of each kind
        rng = random.Random(5); pick = []
        for kind, n in (("producer", 60), ("label", 40), ("place", 30)):
            group = sorted((r for r in reqs if r["kind"] == kind), key=lambda r: -r["n"])
            pick += group[: n // 2] + rng.sample(group[n // 2:], n - n // 2)
        reqs = pick
        print("smoke sample", len(reqs))
    with open(os.path.join(out, "requests.jsonl"), "w", encoding="utf-8") as f:
        for r in reqs:
            f.write(json.dumps(r) + "\n")


def batches(client, out, name, system, schema, items, effort="low"):
    """items: [{'id','user'}] -> {id: parsed json} ; runs 10k-request batches and waits for them"""
    from anthropic.types.message_create_params import MessageCreateParamsNonStreaming
    from anthropic.types.messages.batch_create_params import Request
    ids, results, usage = {}, {}, {"in": 0, "out": 0}
    jobs = []
    for s in range(0, len(items), 10000):
        chunk = items[s:s + 10000]
        reqs = []
        for i, it in enumerate(chunk):
            cid = f"r{s + i}"
            ids[cid] = it["id"]
            reqs.append(Request(custom_id=cid, params=MessageCreateParamsNonStreaming(
                model=MODEL, max_tokens=300, thinking={"type": "disabled"},
                output_config={"effort": effort, "format": {"type": "json_schema", "schema": schema}},
                system=system, messages=[{"role": "user", "content": it["user"]}])))
        b = client.messages.batches.create(requests=reqs)
        print(name, "batch", b.id, len(reqs)); sys.stdout.flush(); jobs.append(b.id)
    for bid in jobs:
        while True:
            b = client.messages.batches.retrieve(bid)
            if b.processing_status == "ended":
                break
            print(name, bid, b.processing_status, b.request_counts.processing, "left"); sys.stdout.flush()
            time.sleep(60)
        for res in client.messages.batches.results(bid):
            if res.result.type != "succeeded":
                continue
            m = res.result.message
            usage["in"] += m.usage.input_tokens; usage["out"] += m.usage.output_tokens
            if m.stop_reason != "end_turn":
                continue
            try:
                results[ids[res.custom_id]] = json.loads(next(c.text for c in m.content if c.type == "text"))
            except (ValueError, StopIteration):
                pass
    cost = usage["in"] / 1e6 * IN_PRICE + usage["out"] / 1e6 * OUT_PRICE
    print(f"{name}: {len(results)}/{len(items)} answered, tokens in {usage['in']:,} out {usage['out']:,} = ${cost:.2f}")
    return results, cost


def generate(out):
    import anthropic
    client = anthropic.Anthropic()
    reqs = [json.loads(l) for l in open(os.path.join(out, "requests.jsonl"), encoding="utf-8")]
    res, cost = batches(client, out, "generate", GEN_SYSTEM, GEN_SCHEMA, reqs)
    with open(os.path.join(out, "generated.jsonl"), "w", encoding="utf-8") as f:
        for r in reqs:
            g = res.get(r["id"])
            if g:
                f.write(json.dumps({**r, "fact": (g.get("fact") or "").strip(), "confidence": g.get("confidence")}) + "\n")
    open(os.path.join(out, "cost.txt"), "a").write(f"generate {cost:.2f}\n")


def usable(fact):
    return 30 <= len(fact) <= 240 and not BANNED.search(fact)


def verify(out):
    import anthropic
    client = anthropic.Anthropic()
    gen = [json.loads(l) for l in open(os.path.join(out, "generated.jsonl"), encoding="utf-8")]
    todo = [g for g in gen if g["confidence"] == "certain" and usable(g["fact"])]
    print(len(todo), "of", len(gen), "facts go to the fact check")
    items = [{"id": g["id"], "user": f"Subject: {g['name']} ({g['kind']})\nSentence: {g['fact']}"} for g in todo]
    res, cost = batches(client, out, "verify", VERIFY_SYSTEM, VER_SCHEMA, items)
    with open(os.path.join(out, "verified.jsonl"), "w", encoding="utf-8") as f:
        for g in todo:
            v = res.get(g["id"])
            if v:
                f.write(json.dumps({**g, "verdict": v["verdict"], "fun": v["fun"]}) + "\n")
    open(os.path.join(out, "cost.txt"), "a").write(f"verify {cost:.2f}\n")


def write(out):
    gen = [json.loads(l) for l in open(os.path.join(out, "generated.jsonl"), encoding="utf-8")]
    ver = [json.loads(l) for l in open(os.path.join(out, "verified.jsonl"), encoding="utf-8")]
    keep = [v for v in ver if v["verdict"] == "true" and v["fun"]]
    files = {"producer": "producers.tsv", "label": "labels.tsv", "place": "places.tsv"}
    n = Counter()
    for kind, fn in files.items():
        with open(os.path.join(out, fn), "w", encoding="utf-8") as f:
            for v in sorted((x for x in keep if x["kind"] == kind), key=lambda x: x["id"]):
                f.write(f"{v['id'][2:]}\t{v['name']}\t{re.sub(chr(9)+'|'+chr(10), ' ', v['fact'])}\n"); n[kind] += 1
    asked = Counter(g["kind"] for g in gen); certain = Counter(g["kind"] for g in gen if g["confidence"] == "certain")
    lines = ["# Fun facts report", "", "| kind | asked | certain | kept after the fact check |", "|---|---|---|---|"]
    lines += [f"| {k} | {asked[k]:,} | {certain[k]:,} | {n[k]:,} |" for k in files]
    lines += ["", "Verdicts: " + str(dict(Counter((v["verdict"], v["fun"]) for v in ver))), "",
              "Cost: " + (open(os.path.join(out, "cost.txt")).read().replace("\n", "; ") if os.path.exists(os.path.join(out, "cost.txt")) else ""), "",
              "## Sample of kept facts", ""]
    rng = random.Random(1)
    for v in rng.sample(keep, min(40, len(keep))):
        lines.append(f"- **{v['name']}** ({v['kind']}): {v['fact']}")
    lines += ["", "## Sample of rejected facts (certain when written, failed the check)", ""]
    rej = [v for v in ver if not (v["verdict"] == "true" and v["fun"])]
    for v in rng.sample(rej, min(25, len(rej))):
        lines.append(f"- {v['name']} [{v['verdict']}, fun={v['fun']}]: {v['fact']}")
    open(os.path.join(out, "report.md"), "w", encoding="utf-8").write("\n".join(lines) + "\n")
    print("\n".join(lines[:12]))


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "build": build(sys.argv[2], len(sys.argv) > 3 and sys.argv[3] == "smoke", int(sys.argv[4]) if len(sys.argv) > 4 and sys.argv[4] else None)
    elif cmd == "generate": generate(sys.argv[2])
    elif cmd == "verify": verify(sys.argv[2])
    elif cmd == "write": write(sys.argv[2])
    else: sys.exit(__doc__)
