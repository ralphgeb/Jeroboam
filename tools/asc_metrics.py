#!/usr/bin/env python3
"""Jero's App Store numbers for the owner's page (halopro.xyz/jero, "App Store" tab).

Runs on a GitHub runner (asc-metrics.yml, daily + by hand) with the App Store Connect API key the builds use. Reads Apple's
daily reports for the last DAYS days (they arrive about a day late):
  SALES / SUMMARY            downloads, re-downloads, updates, subscription purchases, proceeds
  SUBSCRIPTION / SUMMARY     active subscriptions (paid, free trial), billing retry, grace period
  SUBSCRIPTION_EVENT         subscribe, cancel, refund, renew... events
keeps only Jero's rows (app Apple ID / parent SKU) and POSTs one summary to the worker (POST /admin/metrics, ADMIN_KEY).
Nothing personal: Apple's reports are counts per country.

env: ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY, ASC_VENDOR_NUMBER (Payments and Financial Reports, top left),
     PRICE_DB_URL (worker), ADMIN_KEY. Without a vendor number it only checks what the key may do (probe).
Sales reports need a key with the Admin, Finance or Sales role.
"""
import csv, gzip, io, json, os, sys, time, urllib.error, urllib.parse, urllib.request
from datetime import date, timedelta

import jwt

BUNDLE = "com.ralphgeb.jero"
DAYS = int(os.environ.get("DAYS", "45"))
VENDOR = os.environ.get("ASC_VENDOR_NUMBER", "").strip()


def token():
    now = int(time.time())
    return jwt.encode({"iss": os.environ["ASC_ISSUER_ID"].strip(), "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"},
                      os.environ["ASC_PRIVATE_KEY"], algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"].strip(), "typ": "JWT"})


TOKEN = token()


def call(path, q, gz=False):
    """(status, body): body = rows (list of dicts) for a gzip report, else parsed JSON / error JSON."""
    url = "https://api.appstoreconnect.apple.com/v1/" + path + "?" + urllib.parse.urlencode(q)
    req = urllib.request.Request(url, headers={"Authorization": "Bearer " + TOKEN, "Accept": "application/a-gzip" if gz else "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            data = r.read()
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read())
        except Exception:
            return e.code, {"errors": [{"detail": str(e)}]}
    if not gz:
        return 200, json.loads(data)
    text = gzip.decompress(data).decode("utf-8", "replace")
    return 200, list(csv.DictReader(io.StringIO(text), delimiter="\t"))


def detail(body):
    try:
        e = body["errors"][0]
        return f"{e.get('code', '')}: {e.get('detail', '')}"
    except Exception:
        return str(body)[:200]


def report(kind, sub, day, versions):
    """Rows of one daily report, [] when Apple has none for that day, None + reason on an error."""
    last = None
    for v in versions:
        st, body = call("salesReports", {"filter[frequency]": "DAILY", "filter[reportType]": kind, "filter[reportSubType]": sub,
                                         "filter[vendorNumber]": VENDOR or "00000000", "filter[reportDate]": day, "filter[version]": v}, gz=True)
        if st == 200:
            return body, None
        last = (st, detail(body))
        if st == 404 and "version" not in last[1].lower():
            return [], None          # no report for that day (nothing sold yet, or not ready)
        if st in (401, 403):
            break
    return None, last


def num(x):
    try:
        return float(str(x).replace(",", ""))
    except Exception:
        return 0.0


def col(row, *names):
    for n in names:
        if n in row:
            return row[n]
    return ""


def main():
    st, apps = call("apps", {"filter[bundleId]": BUNDLE})
    if st != 200 or not apps.get("data"):
        sys.exit(f"API key does not work: {st} {detail(apps)}")
    app = apps["data"][0]
    app_id, sku, name = app["id"], app["attributes"].get("sku", ""), app["attributes"].get("name", "Jero")
    print(f"API key works: {name} (Apple ID {app_id}, SKU {sku})")

    yesterday = (date.today() - timedelta(days=2)).isoformat()
    rows, err = report("SALES", "SUMMARY", yesterday, ["1_1", "1_0"])
    if err and VENDOR and err[0] == 400 and "vendor" in err[1].lower():
        # Apple says "invalid vendor number" until the account's first daily report exists (no download or sale yet)
        print("No App Store reports yet for vendor", VENDOR, "(Apple: invalid vendor number). They start the day after the first download.")
        send({"updated": int(time.time()), "app": {"name": name, "id": app_id}, "days": [],
              "note": "Apple has no reports for this account yet. They start the day after Jero's first download on the App Store."})
        return
    if err:
        code, msg = err
        if code in (401, 403):
            print(f"SALES REPORTS: NOT ALLOWED ({code} {msg}).\nThe key needs the Admin, Finance or Sales role: App Store Connect > Users and Access > "
                  "Integrations > App Store Connect API > make a key with the Finance role, then replace the GitHub secrets.")
        else:
            print(f"SALES REPORTS: {code} {msg}")
        if not VENDOR:
            print("No vendor number yet (repo variable ASC_VENDOR_NUMBER).")
        sys.exit(1 if VENDOR else 0)
    if not VENDOR:
        print("Sales reports allowed. Add the vendor number as repo variable ASC_VENDOR_NUMBER.")
        return
    print("Sales reports: allowed.")

    rates = {"USD": 1.0}
    try:
        with urllib.request.urlopen("https://open.er-api.com/v6/latest/USD", timeout=20) as r:
            rates.update({k: float(v) for k, v in json.loads(r.read())["rates"].items()})
    except Exception as e:
        print("exchange rates not available:", e)

    def usd(amount, cur):
        rate = rates.get((cur or "USD").upper())
        return amount / rate if rate else 0.0

    days, problems = [], []
    for i in range(DAYS, 0, -1):
        d = (date.today() - timedelta(days=i)).isoformat()
        day = {"date": d, "downloads": 0, "redownloads": 0, "updates": 0, "purchases": 0, "proceeds_usd": 0.0,
               "active_paid": None, "active_trial": None, "billing_retry": None, "grace": None, "events": {}, "countries": {},
               "sub_countries": {}, "trial_countries": {}, "buy_countries": {}, "proceeds_countries": {},
               "update_versions": {}, "download_versions": {}}
        sales, err = report("SALES", "SUMMARY", d, ["1_1", "1_0"])
        if err:
            problems.append(f"{d} sales {err}")
        for r in sales or []:
            mine = col(r, "Apple Identifier") == app_id or (sku and col(r, "Parent Identifier") == sku)
            if not mine:
                continue
            t, units = col(r, "Product Type Identifier"), num(col(r, "Units"))
            if t in ("1", "1F", "1T", "F1", "1E", "1EP", "1EU"):
                day["downloads"] += units
                v = col(r, "Version").strip() or "?"
                day["download_versions"][v] = day["download_versions"].get(v, 0) + units
                c = col(r, "Country Code")
                day["countries"][c] = day["countries"].get(c, 0) + units
            elif t.startswith("3"):
                day["redownloads"] += units
            elif t.startswith("7"):
                day["updates"] += units
                v = col(r, "Version").strip() or "?"
                day["update_versions"][v] = day["update_versions"].get(v, 0) + units
            elif t.startswith("IA") or t == "FI1":
                c = col(r, "Country Code") or "?"
                if t in ("IAY", "IA1", "IA9", "IAC"):
                    day["purchases"] += units
                    day["buy_countries"][c] = day["buy_countries"].get(c, 0) + units
                money = usd(num(col(r, "Developer Proceeds")) * units, col(r, "Currency of Proceeds"))
                day["proceeds_usd"] += money
                day["proceeds_countries"][c] = round(day["proceeds_countries"].get(c, 0) + money, 2)
        subs, err = report("SUBSCRIPTION", "SUMMARY", d, ["1_4", "1_3", "1_2"])
        if err:
            problems.append(f"{d} subscriptions {err}")
        if subs is not None and subs:
            paid = trial = retry = grace = 0
            for r in subs:
                if col(r, "App Apple ID") != app_id:
                    continue
                p_, t_ = num(col(r, "Active Standard Price Subscriptions")), num(col(r, "Active Free Trial Introductory Offer Subscriptions"))
                paid += p_
                trial += t_
                c = col(r, "Country", "Country Code") or "?"
                if p_:
                    day["sub_countries"][c] = day["sub_countries"].get(c, 0) + p_
                if t_:
                    day["trial_countries"][c] = day["trial_countries"].get(c, 0) + t_
                retry += num(col(r, "Billing Retry"))
                grace += num(col(r, "Grace Period"))
            day.update(active_paid=paid, active_trial=trial, billing_retry=retry, grace=grace)
        events, err = report("SUBSCRIPTION_EVENT", "SUMMARY", d, ["1_4", "1_3", "1_2"])
        if err:
            problems.append(f"{d} events {err}")
        for r in events or []:
            if col(r, "App Apple ID") != app_id:
                continue
            ev = col(r, "Event")
            day["events"][ev] = day["events"].get(ev, 0) + num(col(r, "Quantity"))
        day["proceeds_usd"] = round(day["proceeds_usd"], 2)
        days.append(day)
        print(d, "updates", dict(day["update_versions"]), "downloads", day["downloads"], "purchases", day["purchases"], "paid subs", day["active_paid"], "events", day["events"])

    out = {"updated": int(time.time()), "app": {"name": name, "id": app_id}, "days": days, "problems": problems[-20:]}
    if problems:
        print("problems:", *problems[-10:], sep="\n  ")
    send(out)


def send(out):
    base, admin = os.environ.get("PRICE_DB_URL", "").rstrip("/"), os.environ.get("ADMIN_KEY", "")
    if not base or not admin:
        print("PRICE_DB_URL / ADMIN_KEY missing: not sent")
        return
    req = urllib.request.Request(base + "/admin/metrics", data=json.dumps(out).encode(), method="POST",
                                 headers={"content-type": "application/json", "x-jero-admin": admin, "user-agent": "jero-ci"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            print("sent to the worker:", r.status, r.read()[:200].decode())
    except urllib.error.HTTPError as e:
        print("worker said", e.code, e.read()[:300].decode(), "(paste the new worker.js into Cloudflare and Deploy)")


main()
