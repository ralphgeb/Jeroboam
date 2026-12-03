"""Does Google Lens (through SerpApi) name the wine in a label photo?

Photos: tools/label_test/*.jpg and tools/lens_test/*.jpg with their truth.json. Each photo is uploaded to SerpApi (POST /image,
free) and searched with engine=google_lens (one search each). Prints Lens's top matches and whether the right producer / wine
word is in them. Env SERPAPI_KEY (GitHub secret; never printed)."""
import glob, io, json, os, sys, unicodedata, urllib.parse, urllib.request
from PIL import Image

KEY = os.environ.get("SERPAPI_KEY", "")
HERE = os.path.dirname(os.path.abspath(__file__))

def fold(s):
    s = unicodedata.normalize("NFKD", s or "").encode("ascii", "ignore").decode().lower()
    return "".join(c if c.isalnum() else " " for c in s)

def small(path):
    im = Image.open(path).convert("RGB"); q = 85
    im.thumbnail((1024, 1024))
    while True:
        b = io.BytesIO(); im.save(b, "JPEG", quality=q)
        if b.tell() < 480_000 or q < 40: return b.getvalue()
        q -= 10

def upload(jpeg):
    bd = "----jerolens"
    body = (f"--{bd}\r\nContent-Disposition: form-data; name=\"api_key\"\r\n\r\n{KEY}\r\n"
            f"--{bd}\r\nContent-Disposition: form-data; name=\"image\"; filename=\"label.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n").encode() \
           + jpeg + f"\r\n--{bd}--\r\n".encode()
    req = urllib.request.Request("https://serpapi.com/image", data=body, headers={"content-type": "multipart/form-data; boundary=" + bd})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.loads(r.read())

def lens(image_id=None, url=None):
    q = {"engine": "google_lens", "api_key": KEY, "hl": "en"}
    if image_id: q["image_id"] = image_id
    else: q["url"] = url
    with urllib.request.urlopen("https://serpapi.com/search.json?" + urllib.parse.urlencode(q), timeout=90) as r:
        return json.loads(r.read())

def main():
    if not KEY: sys.exit("::error::Add the GitHub secret SERPAPI_KEY first")
    truth = {}
    files = []
    for d in ("label_test", "lens_test"):
        p = os.path.join(HERE, d)
        truth.update(json.load(open(os.path.join(p, "truth.json"))))
        files += sorted(glob.glob(os.path.join(p, "*.jpg")))
    only = os.environ.get("ONLY", "").strip()
    if only: files = [f for f in files if any(o in f for o in only.split(","))]
    hits = 0
    for f in files:
        name = os.path.basename(f)[:-4]; t = truth.get(name, {})
        try:
            up = upload(small(f))
            iid = up.get("image_id") or up.get("id")
            res = lens(image_id=iid) if iid else lens(url=up.get("url") or up.get("image_url"))
            if not iid and not (up.get("url") or up.get("image_url")):
                print(f"## {name}: upload answered {list(up.keys())}"); continue
        except Exception as e:
            print(f"## {name}: error {e}"); continue
        titles = []
        kg = res.get("knowledge_graph") or []
        for k in (kg if isinstance(kg, list) else [kg]):
            if k.get("title"): titles.append("KG: " + k["title"])
        for m in (res.get("visual_matches") or [])[:12]:
            titles.append(f"{m.get('title','')} ({m.get('source','')})")
        for m in (res.get("exact_matches") or [])[:5]:
            titles.append(f"EXACT {m.get('title','')} ({m.get('source','')})")
        text = fold(" ".join(titles))
        prod = any(w in text.split() for w in t.get("producer", []))
        wine = any(w in text.split() for w in t.get("name", []))
        hits += prod
        print(f"## {name} — right: {t.get('wine','?')} — producer found: {'yes' if prod else 'NO'}, wine word: {'yes' if wine else 'no'}")
        for x in titles[:10]: print("   ", x)
        print()
    print(f"Producer named by Lens on {hits} of {len(files)} photos")

main()
