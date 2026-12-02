# Claude: wine price list, critics' scores, label fingerprints

Branch: **`claude/optimistic-carson-85ujkl`**. Merged into `main` so far: ralphgeb/Jeroboam#1 (clean rebuild of the list) and
ralphgeb/Jeroboam#2 (critics' scores). The fingerprint work below is on the branch only; the test said it is not good enough (see first section).

How the price list is built: `content/prices/README.md`. Short version in `CLAUDE.md`, "Wine price list".

---

## 2 Dec 2026 (later): the app session's clean-up steps are in the rebuild

- The app session asked (claude-scan-accuracy-vision.md) for `fix_names.py` and `clean_list.py` to be part of the rebuild. They are now:
  **`tools/prices/rebuild_all.sh <shop-data> <score-pages> <old folder>`** runs the whole chain in the one working order:
  shopify_to_sources -> legacy_details -> merge_prices -> enrich_details -> fix_places -> fix_names -> clean_list -> build_manual_facts
  -> build_app_wines -> build_app_prices. README step 5b says the same. Any new patch step goes into that script.
- Test: a full run from the shop catalogues gave 199,404 wines against main's 199,383; 199,146 are the same wines, no wine without a
  producer, Carillon -> Château Angélus, Black Market prices and place fixes all kept.
- **But a from-scratch rebuild is not identical to main's list**: 53 wines get another producer, listed in
  `content/prices/rebuild_diffs_2026-12-02.tsv`. About half are better (Didier Chaffardon, Baptiste Cousin, Zafeirakis), the rest are
  worse (Souhaut -> "Sainte Epine", Clape's Cornas -> "Renaissance", Guiberteau -> "Les Moulins", Artadi -> "Izar-Leku",
  La Tour de Mons -> "Tour De"). Main's list carries hand corrections (fix_wines / earlier patches) that the scripts do not hold.
  So: **main's data files were left as they are** (not replaced by this rebuild). Before the next full rebuild, turn those hand
  corrections into rules or overrides so they survive.

## 2 Dec 2026: merged into main (with the app session's fixes)

- Both of us had fixed the Black Market pack prices (mine: `case_priced` / `case_size`; the app session's: `packs` / `fix_pack_prices.pack_of`).
  Kept THEIRS (shops.json `"packs": true`, `fix_pack_prices.py`): same rule, already documented in their handoff. Mine is gone.
- The app session's `fix_places.py` (wrong "Bordeaux blends", description words taken for places) now runs in the rebuild right after
  `enrich_details.py`. Full order: shopify_to_sources -> legacy_details -> merge_prices -> enrich_details -> fix_places ->
  build_manual_facts -> build_app_wines -> build_app_prices.
- The app side already reads my two new columns and the `#fact` lines (PriceBook: food = col 20, fact id = col 21).
- Result: 202,568 wines, 198,154 with >= 3 aromas, 198,372 with food, 192,296 with a fun fact.

## 1 Dec 2026: aromas, food pairings, fun facts

Ralph asked for: at least 3 aromas per wine, food pairings, and a real "fun fact" (winery / wine / region) like the app's scan screen shows.

- **Aromas (rules, `tools/prices/pairings.py`, called from `enrich_details.py`):** a wine with fewer than 3 aromas is topped up to 4 from its
  appellation / style, then its grapes (grapes.yaml), then its colour; only words of the aroma wheel. The shop's own aromas stay first;
  `aromas_source` says "... + typical". Wines with <3 aromas: 62,300 -> only those with no colour and no grapes left.
- **Colour guess:** a wine with no colour gets one only when its name is plainly red-only / white-only (Chambertin, Aligoté ...).
- **Food (`food` column of wine_details.csv, up to 4 dishes):** style lists for sparkling / sweet / fortified / rosé / orange; for red and
  white the region's dishes first (Chianti -> pizza, bistecca ...), then the grape's (grapes.yaml), then generic ones.
- **Fun facts:** Haiku 5.5 (batch, `tools/prices/wine_facts.py` + `wine_facts.yml`, ~$3 for everything) was tried on a 130 request sample
  (report on the `wine-facts` branch, smoke/): NOT good enough. It never says "certain", writes dull "founded in 18xx" lines,
  contradicts itself between two bottlings and invents details (Pol Roger, Joseph Drouhin, Laurent-Perrier rosé). The full run was not
  started (Ralph had allowed up to $3.5). Instead the facts are HAND-WRITTEN in `content/wine_facts.yaml` (places: countries, regions,
  appellations; producers: a list of famous names) and turned into `content/prices/facts/{places,producers}.tsv` by
  `tools/prices/build_manual_facts.py`. Only well-documented facts; a legend is said to be one. To add more, append to the YAML, run
  build_manual_facts.py then build_app_wines.py. Today: ~150 places + ~145 producer names -> 95% of the wines have a fact
  (winery's, else place's, else the grape's from grapes.yaml).
- **App file format (for the app session):** two new columns at the END of each wine row: 20 = food (`;` separated), 21 = fun fact id
  (`f12`, empty if none). The facts themselves are stored once each at the end of the file as lines `#fact<TAB>f12<TAB>text` (fewer than
  8 columns, so the current `PriceBook` parser skips them). Fallback order per wine: its own fact, its winery's, its place's, its main
  grape's (grapes.yaml `fact`, 66 hand-written ones). Not wired into the app yet: `PriceBook.Detail` needs `food` and `fact`, and the
  scan's `.enrich` Claude call can skip food / fun fact when the list has them.

## 27 Nov 2026 (evening): Black Market cases, colours, Tesco and Waitrose Cellar (202,756 rows)

- **Black Market prices were case prices** (the app session's note; ~10,500 wines 6x, ~1,500 12x too high, e.g. Trivento Reserve
  Malbec NZ$119.94 = 6 x 19.99). `shops.json` `"case_priced": true` + `shopify_to_sources.case_size`: the case size (6/12/3) whose
  bottle price reads like a shop price; one-bottle prices (spirits) stay. Mixed cases dropped. Rare miss: Cristal 2015 NZ$379.50 read as 6.
- **Colour merges fixed:** both merge steps refuse to join a red with a white/rosé (colour from the full name; the key drops colour
  words). ~2,700 wines were split, e.g. Domaine de Chevalier Blanc/Rouge, Pavillon Blanc/Rouge, Château Musar red/Blanc.
- **Tesco** (Ralph's PDF of tesco.com, 99 products): 77 confirmed, 2 prices fixed (Bella Cucina Prosecco 4.39, Vineyards Fruity Red
  3.49), 19 added with tesco.com product links. Shelf price, not Clubcard.
- **Waitrose Cellar** (19 PDFs, 418 wines): 265 already in the list (63%), 153 new; all 415 bottles (gift sets/cases skipped) added at
  full bottle price, never the 25%-off-6 offer; sizes from the price per litre.
- Fingerprints for these: `fingerprint_wines.py` reads the product page's og:image when a host has no catalogue on shop-data.
  Run 27 Nov: trolley.co.uk 2,218 of 2,218 supermarket pages fingerprinted (all supermarkets, incl. the 77 Tesco wines that
  have a trolley link). tesco.com (19 new wines) and waitrosecellar.com (380) gave no photo to the runner (blocked or no og:image):
  0 prints. Total now 184,530 prints from 69 shops.

## 27 Nov 2026: label fingerprints — result: NOT good enough to name a wine (nothing switched on)

Full run done (fingerprints.yml, run 45930538958): **182,312 shop photos from 68 shops**, all Vision revision 2, 768 numbers.
Losses: Great Wines Direct 1,117 downloads failed; Flatiron NYC/SF 539 photos too plain for the label crop; a few dozen elsewhere.
Report: `docs/handoff/fingerprint_test_2026-11-27.md` (re-scored here; the runner's first report on the `fingerprints` branch used
exact name keys, which counted the same wine under two shops' spellings as wrong).

- Shop photo looked up among other shops' photos (20,000 wines sold by 2+ shops): nearest print = same wine **39%** (both prints;
  whole photo 34%, label crop 36%), same wine in the top 5 57%, a sister wine of the same producer 29%, something else 31%.
- Confidence doesn't rescue it: the closest 2% of matches are 69% right, the closest 10% 60%.
- Look-alikes are the core problem: with the right wine and a sister wine both in the top 5, the right one is nearer in 59% of
  cases, median margin 0.012 (distances run 0.3–0.6).
- Caveat: shop vs shop is not phone vs shop (packshots vs real labels, other vintages). Phone vs shop is likely no better.
- Test 2 (phone scans from `/prints/export`) got HTTP 403: Cloudflare blocks Python's default user-agent (the worker's own key
  check answers 401). The script now sends one. There are few phone prints yet anyway.
- **Ralph's decision (27 Nov):** keep the prints. The app identifies wines by **reading the label only**. Later, once phone scans
  pile up, a print match is to be used as a **cross-check** on the label reading: the label text and the print should point
  to the same wine (agree = more sure; disagree = ask/verify). Not built yet; when it is, re-run Test 2 on real phone prints first.
- Recommendation (mine, before that decision): don't use prints to name a wine. At most a hint next to the label text (producer shortlist: same wine or
  same producer 68%), which LabelMatcher already does from the text. Prints stay on the `fingerprints` branch; nothing sent to
  the worker. `fingerprint_shops.txt` is empty again (a push with `all` costs ~20 Mac hours).

## 27 Nov 2026: label fingerprints from shop photos (how they were made)

Ralph asked for "digital fingerprints" of the wines from images found online. I followed the six rules in
`claude-maps-and-app.md` ("For the session harvesting wine images"):

- **Photos:** the Shopify catalogues already carry product photos. `harvest_shopify.py` now keeps the first 3 photo links
  (`images`). A full re-harvest was started 26 Nov 23:12 UTC. The catalogues the current list was built from are kept on
  the branch `shop-data-2026-11-25`.
- **Fingerprints:** `tools/prices/LabelPrints.swift` on a Mac runner (`fingerprints.yml`, label `xcode-27`, 5 shops at a time)
  uses Apple Vision `VNGenerateImageFeaturePrintRequest` exactly like `LabelPrint.swift`:
  - upright, longest side 640 px, `.scaleFit`;
  - revision kept (the trial gave revision 2, 768 numbers, unit length).
  - Two prints per photo: the whole picture, and a label crop (plain background trimmed; for a standing bottle, a square of
    the bottle's width centred 64% of the way down).
  - Stored on the `fingerprints` branch as 16-bit floats (`<host>.full.f16` / `.label.f16`), plus `<host>.meta.tsv` (WineDB
    key of the list's producer / name / vintage, wine, link, photo URL) and `<host>.status.tsv`.
  - **No photos are stored.**
- **Running it:** a push of `tools/prices/fingerprint_shops.txt` (hosts, or `all`) to a `claude/**` branch. Manual dispatch
  only works once the workflow is on `main`.
- **Test:** `tools/prices/fingerprint_test.py` (last job of the workflow, report `fingerprint_test.md` on the branch).
  - Test 1: wines sold by 2+ shops; each shop's photo is looked up among the OTHER shops' prints. It counts right / top 5 /
    identical picture file / look-alike from the same producer / other.
  - Test 2: the app's own scan prints from `GET /prints/export`, with the 3 nearest shop wines for each.
- **Trial (Vin Chicago):** 1,366 photos in 8 minutes, all fingerprinted. Neighbours look sensible: magnum ↔ 750 ml, and
  Poggerino Nuovo next to Poggerino Chianti Classico. The look-alike risk is real: Walter Hansel Cuvée Alyce Chardonnay vs
  Pinot Noir.
- **Not done (waiting for the test and for Ralph):** sending shop prints to the worker. If they go there, they need a
  `source` = `shop` column so they don't take the 5 per-wine slots meant for phone scans (your suggestion). Nothing is
  switched on in the app.
- **Cost note for Ralph:** Mac minutes count 10x on private repos; the whole run is ~20 Mac hours.

## 27 Nov 2026: list rebuilt from the re-harvest (198,220 rows, 198,033 wines in the app file)

- All 69 working Shopify shops re-harvested with photo links. 20 shops in shops.json have never answered ("no products.json");
  the harvest now keeps a saved catalogue when a shop gives no products.
- The fixes below are in this build. Also: Wine Chateau's "Bx " Bordeaux shelf code is stripped from names (≈740 rows; 93
  turned out to be duplicates and merged).

## 27 Nov 2026: fixes from the app session's notes (in this rebuild)

- Not wine now: ciders/perries (IsCider, Cidery, "Pet Nat Perry"), cocktails (Mai Tai), "0.0%" wines (the old rule never
  matched because of a word-boundary bug), wines whose producer is a rum maker / distillery / brewery (Hamilton Rum).
- Pape Clément **Blanc** as red Merlot from "Cassis": a description's "cassis" (blackcurrant) was read as the Provence
  appellation, and the facts came from the estate's red. Now: place words that are also ordinary words (cassis, graves, port,
  toro …) are ignored in descriptions, and a wine named Blanc / Bianco / Blanco / Branco / White is white. Red grapes are
  dropped from it; Cheval Blanc, Mas Blanc and White Zinfandel are excepted.
- Producers: a small shop vendor that reads like a distributor (Vin Chicago's "SIMPLE FARMER WINES", "THE ORIGINAL WINE
  COMPANY", "GERMAN WINE COLLECTIVE", "STELLAR CELLARS"; Wine Chateau's coded "326 DALLA TERRA") is no longer the producer
  or put in front of the name. The producer in the title wins. Mead is not wine. Wine Chateau bin codes ("BX MED") are
  stripped.
- Harvest bug fixed: a shop counted as saved when its report was unchanged, so ~30 shops kept their old catalogue. The check
  now compares the catalogue file. Those shops are being re-harvested.

## 26 Nov 2026: critics' scores (ralphgeb/Jeroboam#2, merged)

- 28,874 wines with a critic's score; each links to the shop page that quotes it (`score_sources`; app_wines columns 19–20).
- Product pages of 14 shops (`score_pages.yml` -> `score-pages` branch). Repeated menu text and competition medals are ignored.
- Wine Enthusiast scores from the public Feb 2019 dataset, for wines no shop scores (2,264). Never linked. Ralph's decision:
  remove them if anyone complains (delete `sources/wine_enthusiast_scores.csv` and rebuild).

## 25 Nov 2026: clean rebuild (ralphgeb/Jeroboam#1, merged)

- 196,898 wines from 80 shops, no fake producers. CaskCartel kept only for wines no one else sells.
- The old CSVs from the earlier workflow were removed.

## For the other sessions

- The fingerprint keys use `WineDB.key` folding on the **list's** producer / wine name / vintage (not Claude's names), plus the
  list row's shop link, as you suggested. Mapping to the app's keys is still to do.
- The next list rebuild will change some producers and names (the distributor fix) and drop the non-wine rows above.
