# Next update (owner's list; build only when Ralph says)

## Fixes for the next update (owner, 9 Dec)
1. [done on main, not on TestFlight] Full map (France etc.): pinch, drag and +/- did nothing on some phones (owner's videos
   IMG_3314 / IMG_3220). `ZoomableWineMap` refitted on every size change and snapped back; now only on a change > 8 pt.
   Confirm on the affected phones (ask whether Display Zoom / large text is on).
2. [done on main, not on TestFlight] Drinking-window chart: the years under the finger were right, the stage was wrong, only
   on wines already past their peak (owner's Sancerre 2018: "Drink in 2026", peaked ~2022, touching 2021–2024 said "Too young").
   `phase` used the window's first year for "Too young"; it now follows the curve (before the peak: Too young while the curve is
   low, then Getting there; around the peak: At its peak; after it: Past its peak, still good; after the window: Past its best).

## Done on main, not shipped yet (5 Dec)
- End of a tasting of a cellar bottle: "Move to tastings" / "Keep in cellar"; the tasting keeps a copy (`JournalEntry.cellarCopy`)
  and its page has "Move back to cellar" at the top.
- "See all previously scanned wines" sits right under "Open your cellar" (at the bottom only when the cellar list isn't shown).
- Map explorer: grapes are raised chips with a chevron that open the grape page (area card + about card).

## Done on main, not shipped yet (7 Dec)
- Bottle page: the region's atlas map, else its hidden "More maps" map (only when the country matches), else a place card
  (flag, place, region and country).
- Onboarding: "What shall we call you?", "Where are you with wine?" (Just starting … WSET 1/2/3 … Sommelier; preselects the
  course level) and "Where do you live?" (phone's country first; sets the currency), each with Skip for now.
- Jero Plus offer opens by itself once (`jero.plusOfferShown`): after the first finished lesson or exam, or the third grape card opened.
- Grapes + Wine cards are one list: slim cards (style, name, aromas left; bunch right) that open into the full wine card,
  with "Everything about <grape>" under it. The open card also has a two-sentence summary, drinking age and where it grows. Wine cards tile removed; Wine styles moved to Explore; Glossary is a Serve tile.

- Scan a wine list (Jero Plus; `MenuReader.swift`): up to 3 photos -> Vision reads rows (columns marked " || ") -> one Gemini
  text call per ~8,500 characters (no photo, no search) sorts wines/prices/colour/grapes/shop estimate -> our wine list fills
  the real wine + shop price -> picks (Best for you, Best value, Something new, By the glass) with reasons from tastings
  (scores), cellar, taste quiz, favourite style, palate and critics; value = list price / shop price (3x typical). Value strip,
  whole list with sort + colour chips, wine sheet (why, price bars, profile, info). Last 20 lists kept on the phone.
  Cost shows in Settings > TestFlight > Scan timings ("Wine list: ...") and on the result page in TestFlight builds.
- Blind tasting entry points removed (tile, tastings welcome now points to the cellar); the code stays.
- Version 1.0.3 (1.0.2 is approved; 20 Dec).

- (7 Dec, after run 142) Wine lists, round 2: page photos kept (Documents/winelists/<id>-<n>.jpg, 2,200 px, readable) and backed up
  to iCloud as `winelist-<id>` records (Bottle type, payload `{"jeroWineList":1}`, asset = scan + pages); history and page thumbnails
  open `MenuPagesView` (zoom, pinch, double-tap). "See them on the wine list" marks Best for you / Best value / Something new on the
  photos (`MenuReader.locate`: Vision line boxes saved per page, word overlap). Value chart = Swift Charts scatter (x shop price,
  y markup ×, green-to-red background, dashed 3× line, picks bigger in their colours). Duo sideways (≥760 pt): list left, picks or
  the tapped wine right. Journal tile "Scan a List / Sorts and picks" (wraps, never cut). Cellar insights: the two top cards are the
  same height, bigger grape card, donut centred.
- Regional shop prices: app_wines.tsv.z column 22 'UK:18.50:GBP:link|EU:…' (regions US, UK, EU, CH, CA, AU, NZ). `PriceBook.price`
  prefers the phone's region (`PriceRegion.current` from Currency.code); menus compare only with shops in the list's region, else
  Gemini's local estimate. Cellar totals add `PriceInfo.usd`.

- (7 Dec, after run 143) Wine lists round 3: wines are found on the photos from Vision's own text pieces (`MenuScan.obs`, never merged
  across columns) by their rarest printed words + vintage/price on the same row, one piece per wine (`MenuReader.place`, stored as
  `MenuWine.spot`; older lists are re-read on the phone in the background, `relocate`). Shop prices are asked in a separate Gemini call
  without the list's prices (`shopEstimates`; the first pass halved the list price). Value tags are ranked within the list
  (`ValueTag(markup:place:)`, Great/Good/Fair/Pricey/Steep, "#n of N for value"). Start page: price-range chips (`MenuBudget`,
  `jero.menuBudget`) and "Scanning in" (`MenuCountry`, `jero.menuCountry`). Result: top 20 + Show all; chart leaves out the priciest
  bottles (toggle `jero.menuChartAll`); pick cards have a border in their colour (no side bar).
- Lists go to the server (`PriceCloud.shareMenu`, worker `/menu`, `/menu/page` into R2 PHOTOS `menus/<id>/<n>.jpg`, table `menus`);
  owner's page tab "Wine lists" (pages, every wine, Look up every wine -> `menu-wines.yml` / `tools/menu_wines.py`, Gemini + search
  through /gemini with the agent's own device id, results POSTed to /wine; needs the worker's GITHUB_TOKEN to start from the page).
- Anonymous usage (`Usage.swift`, `jero.shareUsage`): seconds/day, per tab, sessions, event counts; sent on background to `/usage`
  (table `usage_days`, country = request.cf.country). Owner's page tab "Usage". Privacy manifest: Product Interaction + Analytics,
  Coarse Location (Analytics); APP_STORE_LISTING §5 and docs/privacy.html updated.
- Owner must paste the new worker.js into Cloudflare and Deploy (menus, usage). App Privacy answers in App Store Connect need the
  Analytics purpose + Coarse Location before the next App Store submission.
- (7 Dec) Owner: usage can't be switched off (no setting), and no country/location is kept (worker stores ''; no Coarse Location;
  App Privacy answers unchanged). Wine list page asks "Where do you live?" (`HomeCountrySheet`) before the first scan when About you has no
  country and Scanning in is Automatic.
- (7 Dec, after run 144) Wine list: currency = Scanning in country's, else home's (About you); price chips only on the result page
  under "Choose your price"; quiz card (`MenuQuizCard`) on the start page for people with no quiz, cellar or tastings; stats = wines
  (2/3) + avg markup; list shows 10, then "See the other N wines"; chart legend in a grid; photo marks are icon badges on the box's
  left edge; a wine's second line (name over producer) joins its box; no TestFlight cost line on the result.
- (7 Dec) Usage also sends a progress snapshot (xp, streak, lessons, levels done/total/open, answers right) + each mock exam
  (`Usage.exam`, level/score/questions/time; `Session.examLevel`) + lesson scores of the day (`Usage.lesson`). Worker usage_days
  columns progress/exams/lessons (added once, jero_meta usage_progress_v1). Owner page: Level/XP/Lessons/Tests columns, phone page
  Progress + Mock exams, Mock exams card by level.
- (7 Dec) Wine list start page: "Scanning in" card removed (home's shops + currency; the Where do you live sheet still asks when
  About you has no country); how-it-works strip shorter.
- (7 Dec) Usage round 2: onboarding steps (`ob:N`, `ob:done`), first-try answers per question (`Day.cards` [asked, wrong] +
  question words `texts`), where people leave a lesson/practice/exam (`Day.quits` "what@q/total"), Plus offer reason/bought/closed
  (`offer:`/`bought:`/`closed:` + category, PlusSheet onAppear/onDisappear, Plus.activate), screens used (`use:` via `Usage.seen`,
  once per visit) + tasting saved / cellar add / taste quiz done, settings snapshot (appearance, reminders, text size, AI, iCloud,
  VoiceOver…). Worker: cards/quits columns (jero_meta usage_progress_v2), totals `cards`/`quits`, per phone `firstEver` + `allDays`.
- (7 Dec) Wine list start page on the open Duo: pages on the left (`MenuPagesPane`), controls on the right, like ScanFlow.
  Wine lists capped at 10 a month for everyone (`MenuQuota`, Keychain "menuScans" = "yyyy-MM:n", spent when reading starts;
  alert "You've reached this month's limit"). Label scans: $0.25 a day for every build (`DailyBudget.limitUSD`), and once reached
  NO scan runs that day (`identifyFast` throws .limit; card "You've reached your limit for the day. Your quota resets at midnight").
  Fun facts + drinking-window alerts at noon, never earlier (`GameProgress.factHour`); "Daily fun fact" in Settings.
- (7 Dec) Wine list picks: always 3 (best for you, best value, something new; By the glass pick removed); with a price range,
  `MenuPicks.better` = the whole list's picks outside the range that beat the ones inside ("Better options outside this price range").
  `place`: best of printed/own-name words, recall + 0.25 x precision, sure pass (>= 0.5, one line per wine) then a relaxed pass
  (shared/weaker lines) so every wine gets a box. `MenuReader.straighten`: page edges -> CIPerspectiveCorrection, then text slope
  (fast Vision, weighted median of long lines, 0.4–20 deg) -> rotated; the straightened page is the one kept. Usage `visits`
  [minute, seconds]; worker scan_log (every counted label scan with time + wine) + menus -> per phone `history`; owner page History.

- Wine list (8 Dec): with a price range chosen, only its own three picks show; better wines from other ranges are no longer cards, just a note "There are better options in other price ranges (100–150)."
- Wine list (8 Dec): one page per scan for now (`MenuQuota.maxPages = 1`, was 3).
- Wine list (8 Dec): shop prices come from a web search (Gemini + Google Search, 12 wines a call, `MenuReader.searchShopPrices`); found prices are kept per region in the worker table `shop_prices` (`/shopprices`, `/shopprices/lookup`, reused for six months) and in the shared `prices` table in dollars; the old guess only where nothing is found. The search does not count against the daily $0.25 bottle-scan allowance (`geminiJSON(daily: false)`), but the worker per-phone cap still applies. 8 wine lists a month (was 10). Needs the new worker pasted + deployed.
- Owner page halopro.xyz/jero redesigned (8 Dec): four tabs — Wine searches (KPIs, chart, the wine database as a photo gallery/table with a detail drawer, countries with flags, grapes, styles donut, prices, regions, label photos, costs), Wine lists (cards with first page, detail drawer, shop prices kept by region from `/admin/menus` shopPrices), Usage (Overview / Phones / Learning / Plus & retention; phone details in a drawer), App Store.
- (8 Dec, later) Two allowances: bottle scans keep the per-phone daily cap ($0.20 server, $0.25 app); wine-list calls send `purpose: "menu"` and use their own (worker MENU_DEVICE_MONTHLY_USD 3 a phone a month, MENU_GLOBAL_DAILY_USD 10), not counted in the daily one. Price step: shared prices -> Gemini estimate with a "sure" flag (no search) -> ONE searched call for at most 10 unsure wines (dearest first).
- Owner page (8 Dec): each wine and wine list shows what it cost, step by step (worker call_log, /admin/scancost). Needs the worker pasted + deployed.
- (8 Dec) Owner changed his mind: each label scan (scan_log) and wine list (menus ip_*) now keeps the city/region/country from Cloudflare (req.cf), shown on the owner page. docs/privacy.html says so; App Privacy needs Coarse Location (Analytics, not linked). Usage rows still store no country.
- (9 Dec) Full map: pinch/drag/+/- did nothing on some phones (owner's videos). ZoomableWineMap refitted on every size change; wobbling sizes snapped it back. Now refits only when the size changes by more than 8 pt (`fittedSize`). Not on TestFlight yet.

## 20 Dec (owner round)
- Grapes are the same raised, tappable chips everywhere (`GrapeChip` / `GrapeChipLabel` in WineCards.swift): map cards, bottle /
  scan / tasting pages (with blend %), Wines of the world, Great wines, taste quiz result.
- Mock exams: exam-only question banks `content/exams/l<n>.yaml` (-> course.json `levels[].exam`, `Level.exam`), mixed into the
  exam pool: about 200 questions per level (L1 202, L2 203, L3 201, L4 268, L5 223).
- App Store rating: Apple's pop-up (`ReviewPrompt`, AppReview.swift) after 5 good moments (lesson/exam at 80%+, saved tasting),
  3+ days after first launch, once per version, at most every 4 months.
- Wine lists: the result page uses the standard ScreenHeader; a list that can't be read gives its monthly scan back.
- Shop prices by place (owner): Europe (UK, EU, CH and other European currencies) sees European shops (own country first);
  a wine with only US prices gets the estimate (for a shop in Europe) instead. Everyone else sees US shops (`PriceRegion.order`,
  `PriceRegion.suits` screens stored and shared prices).
