# Claude: scan accuracy + Google Vision (29 Nov 2026)

Owner of this file: the session that did the same-producer-wrong-wine safety rules, the vintage picker and Google Vision.

## Matcher safety (PriceBook / LabelMatcher / WineRecognizer)
- `PriceBook.labelDisagrees`, `contradicts`, `nameClashes`: a list wine, a remembered wine (phone/cloud) or Claude's text answer is rejected when its
  colour, grape or strong name words clash with what the label prints (Grand vs Premier Cru, Chambertin inside Gevrey-Chambertin, etc.).
- `LabelMatcher.displayName`: a quoted house name that holds the producer's word ("Joseph Faiveley") is dropped, not used as the wine name.
- `LabelMatcher.generic/nameGeneric` now include finca, quinta, herdade, cascina, podere, fattoria, masseria, azienda, agricola, castello,
  schloss, tenute, cantine, vinedos, bodegues, celler (Finca Valpiedra was missed because the label does not print "Finca").

## Vintage picker
- `VintagePickCard` (Journal.swift): decade chips + year grid + NV when the label shows no vintage; picking a year re-prices.
- The "Who made it?" card was removed on purpose: the app must find the producer itself.

## Google Vision (first check for wines not in our list)
- Worker `POST /vision {image}` (+ `GET /vision/ping`), secret GOOGLE_VISION_KEY, VISION_DAILY_CALLS (default 300, `claude_usage` device 'vision').
  Returns entities, bestGuess labels, pages (url+title) and matching image urls (full, partial, similar). check-proxy.yml tests it.
- App: `PriceCloud.vision(jpeg:)`, `WebFacts.read(urls)` (title + grape/taste sentences of up to 5 pages), `WineRecognizer.matchingPictures`
  (up to 4 matched pictures, 640 px), `WineRecognizer.visionCheck` (called first in `finish(.fresh)`): Claude (no tools, label photo + matched
  pictures + page text) says same/different wine and gives producer, name, vintage, colour, region and (only if a page states them) grapes/percent.
  A correction is accepted only when over half its long words are on the label (`lastLines`) or in the results. Grapes from pages set
  `checked`, which skips the paid web search. Otherwise `verifyOnline` as before, then `findProducerOnline` (Claude web search) only if the
  producer is still empty.
- Scan timings show "Google Vision: confirmed / corrected / no better answer / no answer" (Settings > TestFlight > Scan timings).
- Privacy page mentions Google Cloud Vision. APP_STORE_LISTING.md section 5 still needs the Google line (not done).

## Online corrections (tools/wine_fixes.json, all applied)
Vogue, Latour Bourgogne, Roumier Bonnes-Mares, Rebourseau, Sancerre x2, Louis Latour Corton, Joseph Faiveley, Perrin Les Chapouins
(grapes are the usual red Chateauneuf blend, not checked), Cantos de Valpiedra, Naranjo (orange, 40/40/20).

## Open
- Perrin-type mistake (Claude overrides a clearly printed appellation): an appellation guard on Claude's answers is not built.
- The list still says Naranjo is white; the shop list should be fixed at the source.
- TestFlight build 82 carries all of this (run 100, commit d9c2592). Worker must be re-pasted for picture matching.

## Apple review + data round (1–2 Dec 2026)
- Paywall: `SubscriptionStoreView` when the product loads (3 tries, 1.5 s apart); otherwise the old offer, with no made-up price
  (lesson from Ahead's 2.1(b) rejection, MyiOSApp commit c8d7092). Settings: Manage subscription / Restore purchases, Privacy, Terms.
- AI consent (`AIConsent.swift`, `jero.aiConsent`) before any scan (5.1.2(i)); "Share label photos" opt-in (`jero.sharePhotos`,
  worker POST /photo -> R2 `PHOTOS`). Worker counts every paid service per day (`service_use`), shown on halopro.xyz/jero.
- Online-check order: appellation rules -> other vintage -> Brave snippets -> free pages (shop + top 4 Brave pages) -> paid web search.
- Wine list columns 20 (food, `;`) and 21 (fun fact id) + `#fact<TAB>id<TAB>text` lines (prices session, build_app_wines.py):
  `PriceBook` reads them (`Detail.food/factID`, `facts`), `overlay`/`identity(of:)` fill food + fun fact, and `enrich` only calls
  Claude for what is still missing (usually the drinking window). Works as soon as the downloaded app_wines.tsv.z has the columns.
- Data tools: tools/enrich_wines.py, tools/enrich_aromas.py (>= 4 aromas, words from aromas.yaml), fix_wines.py price modes.
- Open: stray online row `|valbuena 5o|` (delete in D1); LogicTests.testPlaceWordIsNotAProducer fails (older than this round);
  ~47 wines still on estimated prices; De Nariz Edición Limitada needs "Not the right wine?" on the phone.
- (2 Dec) `tools/prices/fix_names.py` (run after fix_places.py, before build_app_wines.py; idempotent): a producer that is only a
  word of the wine's name gets the wine's real house (Carillon d'Angelus -> Château Angélus), Bordeaux wines named only by their
  classification get the château's name. 1,424 wines renamed on main. **Prices session: please add it to your pipeline.**
- (2 Dec) Scans: Google Vision runs from the start for each phone's first 15 cents a day and vetoes a list match its pages never
  mention; App Store web-check limit 25 cents. List matches are rejected when the label names another estate
  (`PriceBook.otherEstate`), another appellation (`otherAppellation`), or an appellation-only wine whose producer is only the
  bottler (`bottlerOnly`). `LabelMatcher.standaloneYear` beats dated lines ("prélevé le 25 avril 2023").
- (2 Dec) Owner's list clean-up: `tools/prices/clean_list.py` (after fix_names.py, before build_app_wines.py; idempotent) removes
  wines with no producer, tidies shop-formatted producers ("X: Place", "X (note)", "Surname, Firstname", "X, Town"), and applies
  `content/prices/producer_checks.json` (place-only producers checked by Claude via check-producers.yml, then trimmed by hand:
  Haiku wanted to remove real estates such as Château de Fuissé, so only producers that ARE a place name are removed).
  **Prices session: please run fix_names.py and clean_list.py in your rebuild.**
- (2 Dec) **Maps round 4** (owner's brief; the maps session was idle): `MapPlan` (MapTerms.swift) = levels per map (two for most:
  the third merges into the second; Portugal = DOCs > sub-regions; France/Italy/Spain three, TestFlight switch "Three map levels"
  for two). Hidden levels stay in the geometry (`Area.hidden`) so lessons can highlight them. Areas take their parent's colour
  with a sibling shade (`Area.tone`/`shade`). Everything above the shown level is hatched (half strength under fills); numbers,
  list and taps are for the shown level only (`numbered`, `hit(exact:)`); vines/commune lines/villages only at the deepest
  level; thumbnails: hatch 2.5 pt, always cover (no sea bands). Snapshot test `testMapsRound4`.
- (2 Dec, TestFlight build 100) Owner round 5: Plus restore fixed (own Restore button, `.currentEntitlementTask`, refresh on
  foreground), TestFlight "Start as a new customer" (`Plus.asNew` ignores the sandbox subscription until buy/restore); paywall
  0.9 detent + small logo; Settings grouped, currency code only, no Reset progress (Erase all lives in About you); every TestFlight
  tool in one TestFlight-only sheet ("TestFlight tools"); About you: three plain rows, all on by default (label photos now ON by
  default, privacy page updated), erase alert; onboarding photo card removed; maps: selected area lifted with a white edge,
  others dimmer, small More details pill, commune names white/grey without outlines.
- (2 Dec) Owner's rule: every build runs build-ios.yml with for_app_store=true (App Store review build) unless Ralph asks otherwise.
- (2 Dec, later) Owner changed his mind: keep TestFlight features on; build with for_app_store=false until he says it is the review build.
- (2 Dec, evening) Scan cost: `WineRecognizer.startScan()` per scan; `checkedThisScan` reuses a wine checked earlier in the same scan
  (Which one is it? / vintage change); at most ONE paid web search per scan (`paidThisScan`, verifyOnline + findProducerOnline);
  `known()` also matches the same name spelled differently (`compact`: letters/digits only; producer agrees or is missing).
  Maps: thick white edge only for the single selected/highlighted area. Atlas cards reverted to the earlier design (Old World extras
  kept). Journal: tonight's challenge and classics removed. Widgets dark by default; appearance change cross-fades every window.
- (2 Dec, night) `CloudWines.swift`: the whole online wines table (`/wines/export`, cached in Caches, refreshed at launch and hourly)
  is matched against the label's words FIRST (after the phone's own signature memory): producer words (more than half) + the wine's
  whole own name printed, unique best fit, `contradicts` screen, vintage from the label. Wines scanned before now cost nothing even
  when the label is read differently. `PriceBook.price(for:)` needs the wine's own name words in the shop row (Borgogno Derthona was
  priced as their Barbera d'Alba).

## 2 Dec 2026 (late): Gemini Flash-Lite reads labels
See CLAUDE.md "Gemini scans + owner round". Label test (10 photos): today's way 10/10 5.1 s 0.63 c; Gemini 4 Hydrogen 10/10 7.5 s
0.90 c; Gemini 3.5 Flash-Lite 10/10 2.5 s 0.14 c -> owner chose Flash-Lite. Old path archived in archive/label-scan-2026-12/.
Owner to-do: paste + Deploy backend/cloudflare/worker.js (Gemini per-phone caps, search:false).

## 3 Dec 2026 (run 132)
- Owner's scans: Aufricht (drawing only, no text) -> Gemini nothing; Matalaz (Oxer Wines) read as Tentenublo from the shortlist;
  Bizot named "Domaine Bizot". Fixes: Vision web detection + second Gemini call when unsure; list-pick rule in the prompt;
  grand cru names. Online rows fixed (wine_fixes.json, applied): Matalaz -> Oxer Wines, Bizot -> Echezeaux Grand Cru 2023
  (phone's OCR read 2025; label looks like 2023).
- Free tier monthly quotas (see CLAUDE.md).

## 3 Dec 2026
- Non-Latin labels -> Gemini with native name + English subtitle; 140 reference grapes; style-based profiles; widget bottle mask fix;
  map texts for all 1,266 map areas (content/area_info). Commits 4c777a6, 54e097f, 0f1f166 on main. Not on TestFlight (owner hold).

## 3 Dec (later): big houses, back-label text, map guide crash
- `LabelMatcher.isProse/frontLines`: lines of running text (5+ words, 3+ starting lower case) never carry a wine's name.
  `CloudWines.match` needs the own name in front lines (D.V. Catena label's story "married Angélica Zapata in 1934" matched
  Angélica Zapata Malbec as "Scanned before").
- `WineRecognizer.sureOfName`: own name on front lines; for a big house (>= 5 wines in our list or the scanned list,
  `PriceBook.producerRange` / `CloudWines.rangeSize`) its distinctive name words (not grape/colour) on one line or two in a row.
  `strongListMatch` requires it; an online-list hit that is not sure is read by Gemini (its answer wins if it names another wine).
- Maps: a guide opened from the full map (`MapExplorer.regionGuide`, env `inMapExplorer`) has no Full map button and its map
  taps never open a second full map (it crashed).

## 4 Dec (after run 140)
- `PriceBook.initialsMissing`: a wine named with initials (V.V.) needs them (or "Vecchie Vigne") on the label (Le Ragnaie).
- `LabelMatcher.add` skips producers with no own word ("1848 Winery" -> winery matched Taybeh Winery).
- Palestine (owner): `PriceBook.disputedPlace` (Palestinian label never takes an Israeli wine; Israeli/Palestinian list
  wines need their producer printed) -> Gemini; prompt rule; `WineRecognizer.palestine` sets country/region, drops an Israel fact.
- `CameraAccess.swift`: camera permission checked first; refused -> alert with Open Settings (no black screen).

## Mascot (benched, 4 Dec)
- Owner liked round 2 as a start but benched it: claude.ai/artifact/PftR3W7bb4ct7Brp8wCZUu ("Jero, the wine whale": glossy Bordeaux whale, 5 moods, 4 roles). Nothing in the app.

## 7 Dec 2026 (run 142, v1.0.2 TestFlight beta, TestFlight settings on)
- Bottle page: atlas map, else hidden extras map (same country only), else `PlaceCard` (flag + place + country).
- Onboarding steps 1–3: name / experience (incl. WSET 1–3, preselects course level) / country (sets currency), each "Skip for now";
  level, goal, reminders are now steps 4–6. `PlusOffer.once()` (Plus.swift, `jero.plusOfferShown`): after the first lesson/exam or the
  third grape card opened.
- Grapes + Wine cards merged (`GrapeRowCard`): slim card opens into `WineCardView(details: true)` (summary, drinking age, where it grows).
  Wine cards tile gone; Wine styles in Explore; Glossary is a Serve tile.
- Scan a wine list (`MenuReader.swift`, Jero Plus only) replaces the Blind tasting tile; blind-tasting entry points removed (code kept).
  Cost per list is recorded in Scan timings as "Wine list: <name> (N wines)".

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
- (7 Dec) Worker /admin/usage also returns `each` (one entry per install: days, time, opens, tabs, events, version, plus, daily list);
  halopro.xyz/jero Usage tab has an "Each phone" table and a day-by-day page per phone.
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
- (7 Dec) Worker /admin/usage: per phone `scans` + `scanDays` (scan_days, older builds too; phones with only scans get `noUsage`)
  and `photos`; /admin/photos?phone=<8 chars> lists that phone's label photos (+ `phone` on every row). Owner page: Scans column,
  phone page label photos, full-screen photo viewer (labels, wine-list pages).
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

## 8 Dec
- Wine list: price range shows only its own picks + a note about better ones elsewhere; one page per scan (`MenuQuota.maxPages`); 8 lists a month.
- Shop prices: `MenuReader.searchShopPrices` (shared `shop_prices` table first, then Gemini + Google Search, 12 wines a call, results shared; guess only as last resort). Not counted in the $0.25 daily bottle allowance; the worker's per-phone cap still applies.
- halopro.xyz/jero rewritten (fridgecheck `jero/index.html`): Wine searches / Wine lists / Usage / App Store. Mock test: scratchpad dash/mock.js.
- Owner must paste + deploy the worker (shop price routes, menus shopPrices). Not on TestFlight yet.

## 8 Dec: cost per scan / per wine list (worker only, no app change)
- Worker table `call_log` (ts, device, service, purpose, usd, detail JSON: model, tokens, image, search, Google queries, Brave q);
  `logCall` in claude/gemini/lens/vision/brave; rows > 120 days cleared now and then.
- `GET /admin/scancost?key=<wine key>` -> last 10 scans of that wine (scan_log) with the phone's calls from 120 s before until
  20 s before its next scan (max +300 s); `?menu=<id>` -> the list's 'menu' calls up to 10 min before it was saved.
- Owner page: "What this scan cost" in the wine drawer, "What this list cost" in the list drawer. Only from the deploy on.
- `GET /admin/searches?month=` (8 Dec): every Google search from call_log, numbered, with its scan (scan_log, -5/+2 min) or list (menu saved within 10 min); Pricing tab table.
- (8 Dec) Places: `placeOf(req)` (Cloudflare cf.country/region/city) stored in scan_log (country, region, city) and menus
  (ip_country, ip_region, ip_city), columns added once (`placeColumns`, jero_meta place_v1). /admin/scans `places`
  {scans, lists, recent}; scancost/searches/usage history carry `place`. Privacy page + listing §5 (5b Coarse Location) updated.
- (8 Dec) `placeGuesses`: scans/lists from before the city was kept get a per-phone guess (usage_days country from 7 Dec, else the time zone that lines visit times up with scan times, else the wine-list home country), always shown with its source.

## 20 Dec 2026
- Grape chips everywhere (`GrapeChip`), exam banks (`content/exams`, ~200 per level), App Store rating prompt (`ReviewPrompt`),
  wine-list tidy (standard header, failed reads refunded, eyebrow/plural fixes), prices by place (`PriceRegion.order/suits`:
  Europe -> European shops else estimate; others -> US). Snapshot test `testWineListShots`. TestFlight run 152 started.
