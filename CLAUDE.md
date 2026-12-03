# CLAUDE.md — Jero (iOS wine-learning app; repo name Jeroboam)

Duolingo-style wine course (Levels 1–3, WSET-inspired) plus a wine atlas: grapes, regions with illustrated maps, aroma wheel, colors, styles, tasting guide, glossary. Owner: Ralph (no Mac; builds run in GitHub Actions, ship to TestFlight). Sister apps: Ahead (`ralphgeb/MyiOSApp`), Halo, Scout.

- App name **Jero** (short for Jeroboam). Bundle ID `com.ralphgeb.jero`, iOS 17+, iPhone only, Swift 5 mode, SwiftUI + Observation. No third-party packages.
- Project root `Jeroboam/` (XcodeGen `project.yml`; never commit a .xcodeproj).
- **More than one Claude works on this repo.** At the start of every session read `docs/handoff/` (README + every
  `claude-*.md`), and keep your own `docs/handoff/claude-<topic>.md` up to date as you work (never edit another Claude's file).

## Layout
```
content/            SOURCE of all text: YAML (course/*.yaml units, grapes, regions, aromas, colors, glossary, styles, flows, sat, pairings, levels,
                    wines.yaml = "Wines of the world" catalog; deep/<unit>.yaml = deep-dive lessons merged before "Going further";
                    photos.json = Wikimedia Commons queries)
tools/fetch_photos.py + .github/workflows/photos.yml   fetch CC/PD photos from Commons on a runner (this container's IP is
                    rate-limited) -> pushed to the `photos` branch; pick, resize to 900 px and copy into Resources/Photos
                    (+ credits.json). Lessons use `visual: "photo:<id>"`; missing ids are hidden with a warning.
                    Then run `python3 tools/compress_photos.py` (pip install pillow-heif): every <id>.jpg in Resources/Photos becomes
                    <id>.heic (quality 50, max 1,200 px; 69 -> 40 MB for 695 photos, no visible difference) and the original moves to
                    media/photos-original/ (in the repo, not in the app). `Photos.image` loads .heic, else .jpg.
tools/build_content.py   YAML -> Jeroboam/Resources/Content/{course,library}.json + validation (run after every content edit)
tools/build_maps2.py     map builder v2 (zoomable, levels 0/1/2). Sources in /home/user/ne (Natural Earth) and /home/user/geo:
                         fr/communes-<dept>.geojson (gregoiredavid/france-geojson), it_comuni.geojson (openpolis/geojson-italy),
                         ava/ (UCDavisLibrary/ava). Run: python3 tools/build_maps2.py [fr|it|us|legacy]
tools/inao_fetch.py + .github/workflows/inao.yml   INAO parcel-level AOC delimitation (data.gouv.fr, Licence Ouverte) -> `inao-data`
                         branch (Côte d'Or: Grand Crus, Premier Cru climats). NOT used by the build: the owner asked to remove the Grand cru
                         level; the data is there if climats are wanted later. tools/burgundy_fetch.py + burgundy.yml: OSM vineyard parcels (reference).
France map = ONE map (france.json). Bordeaux and Burgundy are drawn K=4 times finer inside it (`FineProj`, area records carry `k`,
                         doc has `insets` with fine coast/water/rivers and `lod` [1.9, 3.4]). The separate bordeaux/burgundy maps were removed;
                         region pages use `map: france` and the card/explorer frame the place via `MapGeometry.zoneRect`. Levels: 0 region,
                         1 sub-region, 2 appellation (village/commune). Explorer buttons Regions / Sub-regions / Appellations each show exactly
                         that level (parents hatched behind); area names are drawn inside the borders when they fit (white on solid, dark on
                         hatched or faded), else a number badge. Two-pane map layout only when the page is >= 760 pt wide (not on the upright inner screen).
Maps beyond the atlas (Settings > More maps > ExtraAtlasView): content/extra/<map>.yaml = geometry spec + guide text for one map
                         (24 maps: US states by AVA, UK, Canada, Georgia, Armenia, Switzerland, Croatia, Slovenia, Romania, Bulgaria, Moldova,
                         Turkey, Uruguay, Brazil, Mexico, China, Japan, Cyprus; no Israel). `python3 tools/build_extra_maps.py [map]` builds
                         Resources/Maps/<map>.json (geoBoundaries ADM units via `units`, AVAs via `ava`, sketches via `poly`/`within`,
                         `clip`/`minus`); build_content.py turns the same files into Resources/Content/extra.json (ContentStore.extraRegions,
                         `Region.local` = grape names without an atlas page). `tools/preview_map.py <map> out.png` draws a quick check picture.
                         Region ids must be unique across the atlas and all extras. `ContentStore.regionMatching` finds a place from a label's
                         region text (atlas and extras, else the country page); the Journal uses it.
tools/specs_fr.py        French appellations as real commune lists or commune-centroid polygons
tools/specs_world.py     Italy zones/DOCGs (comuni), US AVA lists
tools/specs_gb.py        Portugal, Spain, Germany, Austria, Hungary, Greece, Chile/Argentina, Australia, NZ, South Africa and Lebanon
                         as unions of real admin units (geoBoundaries gbOpen, ~/geo/gb/<ISO>-<ADM>.geojson; download from
                         media.githubusercontent.com/media/wmgeolab/geoBoundaries/main/releaseData/gbOpen/<ISO>/<ADM>/...simplified.geojson).
                         Modes: U(names[, clip=km around the sketch]) or S(snap units inside the sketch). Run: build_maps2.py gb lb
tools/map_specs.py       hand sketches (world map + the outlines the gb specs snap/clip to)
tools/geodata_pdo.py + .github/workflows/geodata.yml   on a runner: EU wine PDO boundaries (Candiago et al. 2022, figshare
                         5877659, CC BY 4.0) + OSM simplified land polygons -> `geo-data` branch -> extract into ~/geo/pdo.
                         ~/geo/ext/WineRegions (github.com/adynak/WineRegions, CC0): Australian GIs, Argentine regions.
                         build_maps2 replaces any area whose name (or PDO_ALIAS) matches an overlapping official
                         boundary (`pdo_geom`, list in tools/pdo_used.txt); coastlines come from OSM when a tile covers
                         the map. Maps are at least MIN_ASPECT 1.3 wide. Credits are shown under Regions & maps.
Jeroboam/Sources/        Swift app
.github/workflows/build-ios.yml   TestFlight (workflow_dispatch; needs ASC_* + APPLE_TEAM_ID secrets)
.github/workflows/preview.yml     Simulator build + screenshots (no secrets; runs on push to main), artifact "screenshots"
```

## Content rules
- Card YAML: `learn` (title/body/visual), `choice` (options + `a` = correct text), `blank` (`___` per answer, `answers`, distractor `options`), `tf` (`truth`), `match` (`pairs`, all items unique). Every question needs `explain`.
- Visual specs: `photo:<id>`, `map:<mapId>[:<area,area>]`, `grape:<id>`, `glass:<colorId>`, `glassonly:<colorId>`, `colors:white|rose|red`, `profile:<grape>`, `aromas:<grape>`, `wheel`, `flow:<flowId>`, `diagram:<vine-cycle|climate|grape-anatomy|bottle-sizes|serving-temps|sweetness|solera|wine-belt|glass-shapes|tannin-acid>`.
- Region ids == map area ids, so tapping a map area opens its guide. The builder warns about map areas without a region entry.
- Never quote WSET materials verbatim; the app says "inspired by", not affiliated.

## Journal & AI
- Journal tab has two modes: **Scan a wine** (details + average price + add to Cellar with quantity; cellar totals its value) and
  **Blind tasting** (label read but hidden; only the price shown; look/smell/taste, guess grape + country, reveal + score /100:
  grape 30, country 20, aromas 30, structure 20 — `TastingScore`). Old journal JSON stays decodable (new fields optional).
- Identification: photo -> Apple Vision OCR (free) -> label text to Claude Haiku 5.5 (`claude-haiku-5-5`, structured JSON) -> image fallback only if text is thin or confidence low.
- Average price: `WineRecognizer.averagePrice` uses Claude's web search tool (`web_search_20250305`, max 2 uses, allowed_domains
  wine-searcher.com + cellartracker.com), parses a JSON line; falls back to the model's estimate (source "Estimate").
  ≈ $0.01 per search + ~$0.002 tokens. Not verifiable from CI (no key in Debug builds) — check on TestFlight.
- Key: **Claude proxy** on the Cloudflare worker (`POST /claude`, secret `ANTHROPIC_API_KEY`, backend/cloudflare/README.md): forces Haiku,
  caps max_tokens 1,500 and web search 2, per-phone (`x-jero-device` = random `PriceCloud.installID`) and global daily $ caps in D1
  (`claude_usage`). Every call goes through `WineRecognizer.claudeRequest`. Switched on per build by the repo variable
  `CLAUDE_PROXY_READY=true` (Info.plist `JeroClaudeProxy=1`, and then JERO_API_KEY is NOT injected). Without it, the old way: GitHub
  secret `ANTHROPIC_API_KEY` -> JERO_API_KEY -> Info.plist `JeroAPIKey` (inside the binary). `check-proxy.yml` tests the worker.
  Privacy: the install number is declared as Device ID (not linked, app functionality).
- Cost ≈ $0.0003–0.0005 per text lookup, ≈ $0.0005–0.0008 with the image fallback (Haiku 5.5: $0.10/MTok in, $0.50/MTok out). Prices are model estimates, not live quotes.

## Design rules (owner feedback: elegant and refined, "not too bold, not too big", coherent; Wine Folly as reference)
- Light: porcelain #F5F4F2 + Bordeaux #8B1538 (+ pink #D8285A accents). Dark: deep Bordeaux #1A0910 with beige #F0D9C4 actions.
- Type: SF Pro only, one scale (`TypeScale`): screen title 33 bold (eyebrow sits right on top), section 19 semibold, card title 17 semibold, body 16, secondary 14, caption 12.
  Every screen starts with `ScreenHeader(eyebrow:title:subtitle:)`; sections use `SectionTitle`. No uppercase poster titles, no heavy/black weights.
  `Font.display` is kept only for numbers and is scaled down.
- Lists: `GroupCard` + `IconRow` (Settings-like). Cards open with a zoom transition: `.zoomSource(ZoomID…)` on the card,
  `.zoomDestination` on the navigationDestination (iOS 18+, plain push before).
- Brand (owner's Illustrator file tools/brand/wine.ai -> wine.svg): wine splash logo + glass. `python3 tools/brand/build_brand.py`
  generates Sources/BrandShapes.swift (SplashBodyShape, SplashDropShape, GlassOutlineShape, GlassWineShape) and the app icon
  (Bordeaux ground, white splash, cork-beige droplet; rendered with cairosvg). In the app: `SplashMark` (Bordeaux on white),
  `HeroCardBackground`, `SilhouetteGlass` (every glass; wine color/level, narrower for whites and flutes). Old GrapeMark kept only as art.
- Grape pictures: Resources/Grapes/<id>.png are photo cutouts from the owner's supplied grid image (14 wine grapes have their
  own photo; other varieties reuse the closest-looking one by color). `tools/build_grapes.py` (rendered bunches) is the
  fallback generator — don't re-run it over the photos. `GrapeBadge` shows them (falls back to the drawn `GrapeCluster`).
- Flavor icons: `FlavorIcons.swift`, one line icon per descriptor on a 24-pt grid (`FlavorGlyph.kind(for:)`); new aroma names need a mapping.
- Maps: white focus country with a soft lift shadow, grey neighbours, blue sea, 13-color palette; areas are inset and rounded (`soften`).
  Every map is built with 50% extra context (`MAP_PAD` 0.5, same detail per degree) so the full map can cover a phone screen centered on the region. Cards use `WineMapView(fill: true)` (centered on the areas, always covering);
  the full map opens centered, can't zoom out past "cover", detail levels are relative to the whole-map zoom (`lodBase`),
  and has a collapsible numbered list card (`MapListCard`). Lebanon cazas are trimmed to vineyard zones (`specs_gb.LEBANON.zones`).
  Atlas hierarchy (`specs_gb.HIERARCHY`, modelled on the owner's printed-atlas photos): level 0 = big wine regions from
  provinces/states (Spain's autonomous regions, Chile/Argentina regions, Australian states, Austrian Länder…), level 1 =
  appellations inside (existing regions find their parent by overlap; extra ones via B(lat, lon, km) snapped to municipalities).
  Province tints (`tints`) are drawn only on maps without a level-0 hierarchy. Keep the original bold palette (owner's choice).
- Quiz visuals in question cards use `hideAnswers` (no grape names, no map callouts or area names, smaller maps, colour ladder without
  names, wine belt without latitude numbers or caption). Answer feedback always shows the whole explanation (no "Why?"); long ones
  scroll inside the panel (max 300 pt), followed by the full diagram/colour picture.
- Practice: `QuizGenerator` has ~30 templates across grapes/regions/maps/colors/aromas/styles/pairings/labels/terms and a
  repeat memory (`QuizMemory`, last 400). Every unit ends with a "Going further" lesson (source in content/extras/*.yaml,
  merged into the unit files).
  Areas show small numbered badges only; tapping shows the name in a callout box (tap again to open). Legends list number + name.
- Learn tab: streak bar scrolls away; level tabs (+ compact level title once scrolled) stay pinned.
  Practice/Atlas/Journal use `CollapsingPage` (big title collapses into a top bar with the profile avatar).
- Thumbnails (`WineMapView(thumbnail: true)`): whole country, big regions only as solid shapes, soft halo on small ones.
- Maps, atlas style (owner's choice, "like the Rioja card"): big regions with appellations inside are pale washes,
  appellations strong; level-0 regions without children are a soft wash; highlighted areas full color.
  French and Italian detail maps draw rivers/estuaries as water (`water_polys`: buffered NE centerlines + smoothed estuary).
  The explorer frames the map between the header (120) and the list card (200).
- Quiz feedback: compact panel, answers scroll into view; wrong = #E5484D, right = teal.
- Atlas: "Wines of the world" (`Wines.swift`, 76 wines, tappable grapes/region/style); style pages list their wines.
- Journal: `JournalExtras` (how it works, palate passport, tonight's challenge, classics carousel).
- Brand board (round 1: identity, 20 logo directions, mascot "Jero" the puppy): claude.ai/artifact/LyWjNCyGSqKQ9jCXADvFJn
- Color chart: square swatches, no corner radius, four per row.

## Debug screenshots
DEBUG builds accept `-screen <name>` (onboarding, welcomeback, learn, lesson, photo, wines, wine, style, journalempty, feedback, blank, match, complete, practice, library, grapes, grape, regions, region, map, explorer, tuscany, lebanon, portugal, icons, aromas, colors, styles, tasting, cards, boldness, labels, guide, journal, tastings, scan, blind, profile); journal screens seed sample bottles — see `DebugScreens.swift`. Not compiled into Release.

## Release procedure
**Owner (2 Dec 2026, later the same day): keep the TestFlight features on for now** — builds run with for_app_store=false.
Tick "For App Store review" only for the build actually sent to App Review (Ralph will say).
Same as Ahead: push to `main`, run build-ios.yml; never claim an upload without evidence. The TestFlight build number is NOT the run
number: Xcode's upload renumbers to the next free number (run 80 = build 65). `asc-status.yml` lists the latest builds and their state.

## Status
- **Jero Plus** ($0.99/month, `com.ralphgeb.jero.plus.monthly`, `Plus.swift`, gates in `Gates.swift`): Levels 2–3 + their guidebooks,
  countries other than France/Italy, 5 free cards per Atlas section (`AtlasQuota`, pill top-right), Journal (free users see
  `JournalStore.sample` greyed under a lock). StoreKit 2 when the product loads, else Halo-style test checkout. `.plusSheetHost()`
  on every presentation layer. TestFlight-only Settings section (`Distribution.isTestFlight`). The build workflow creates the
  subscription group/product/localization via the ASC API (state MISSING_METADATA until a review screenshot is added in ASC).
  Simulator = Plus unless the screen is a free one (`paywall`, `freelearn`, `journallocked`, `freeregions`) or `-free`.
- Notifications (`Notifications` in Progress.swift): morning fun fact (content/facts.yaml, 137) + evening practice, 28 days ahead.
- Study guide: build_content.py generates per-level units (Grape files, Appellations, Words to know; `unit.study`), open as soon as
  the level is, not counted for level progress. L1 "Scores & critics", L3 "The story of wine" + a history lesson per L3 region unit;
  region pages show `region_history.yaml`.
- Photos: every picture is used once (builder drops repeats; new ones assigned in content/photo_assign.yaml). Great wines to try:
  content/greatwines.yaml (25), bottle photos cropped to 0.78 portrait (`tw-*`).
- Maps: France and Italy have 3 levels (regions → zones → appellations/villages); explorer switch Regions/Zones/Appellations, opens on
  the deepest; Piedmont's Barolo village is `barolo-village` so the DOCG shows. Maps obey the phone rule in `Proj`.
- Journal ratings are on the 100-point scale (`points`; old 1–10 converted); `RatingGuideSheet` on the first blind tasting.
- TestFlight build 17 uploaded (run 17). Runs 13–14 failed on a stale provisioning profile (workflow now clears profiles).
- Lebanon map: 4 level-0 regions + 4 winery-cluster zones + 54 wineries. Logo: keep current mark for now.

## Screenshots (fast path)
- **Duo/foldable and layout pictures:** `snapshots.yml` (manual, ~12 min on runner label `xcode-27`) runs `JeroSnapshots` (XCTest in `Jeroboam/SnapshotTests`): real views hosted in an offscreen window at the iPhone Duo's point sizes (outside 466x678, inside 669x951 upright, 951x669 sideways) inside an ordinary iPhone simulator, written to the `snapshots` branch (jpg). Add a test per screen. No Duo simulator needed.
- **Do not use the Duo simulator for screenshots** (`duo.yml` is kept only for experiments): `simctl launch` hangs, the inside display stays black until unfolded by hand (no programmatic unfold), and runs take 50+ minutes. Duo simulator needs Xcode 27.1+.
- Wide layout: `Adaptive.swift` (`isWide` = window width >= 640 pt): picture left / text right in `LearnCard`, map left + list right in `MapExplorer`, adaptive grids. Landscape is allowed in project.yml.
- CI runner label `xcode-27` = macOS 27 + Xcode 27.x (used by build-ios.yml, preview.yml).

## Added in builds 53+ (search, prices, Oregon)
- Search: `Search.swift` (fold/matches/rank, `SearchBar`, `AtlasSearchResults`). RootView decides the rail layout from a keyboard-independent size (`stableSize`); the keyboard used to flip the layout and pop pages.
- Great wines: country chips start with **All**, which turns on by itself when you search (results from every country).
- Only France is free in the Atlas (`Plus.freeCountries`). All five mock exams are open.
- Prices: shop list (`PriceBook`, per-750 ml, vintage first, cheapest link) -> shared Cloudflare list (`PriceCloud`, secrets PRICE_DB_URL / PRICE_DB_KEY; backend/cloudflare) -> Great wines -> estimate. Whatever is found is shared; `PriceCloud.seedOnce()` sends a phone's known prices once. `PriceUpdater` downloads `content/prices/app_wines.tsv.z` (7 MB) right after install and then every 6 h when it changed;
  NO price list ships in the app any more (it was 29 MB): until the download, lookups use the cloud list and the estimate
  (see content/prices/LIVE_PRICES.md). `build_app_prices.py` writes a reference copy to content/prices/prices.tsv.
- Map explorer "More details" button (France etc.) toggles commune lines + names.
- Journal wine page: `WineGlance` (4 compact tiles + 2:1 region map), then `WineInfoCard` holds grapes, drink window, fun fact. Heat map = blurred + alpha-threshold blobs in 3 bands.
- Atlas extras with `atlas: true`: georgia, moldova, great-lakes (Midwest), oregon (Oregon & Washington, ~38 AVAs).

## Added in builds 62+ (cellar, history, anonymous wine DB)
- Journal: first 6 cellar bottles + "Open your cellar" -> `CellarView.swift` (valuation, average bottle, filters/sort, `paidUSD` per bottle, gain/loss). `ScanHistory.swift` lists every scan from `WineDB` (`noteScan`, `history()`), kept even when a bottle/tasting is deleted. `Flags.swift` + countries card in `JournalInsights`; heat map = `HeatImage` density bitmap (sigma 6.5).
- Mock exams: 4 versions per level (`QuizGenerator.exam(level:version:)`, `ExamShuffleRNG`), 20 fixed lesson questions each + 10 generated. Practice shows a version picker.
- Anonymous wine DB: Cloudflare table `wines` (backend/cloudflare/schema.sql + worker.js `/wine`); app: `PriceCloud.shareWine/wine(sig:)`, called from `WineDB.noteScan` and `WineRecognizer.identify(image:)` (cloud hit = free scan). Privacy page updated; App Store "App Privacy" answers must say anonymous usage data.
- Widget look: App Group NOT registered (build 60 failed on it); widgets follow the phone's appearance. Needs `group.com.ralphgeb.jero` registered in the developer portal before an in-app picker can come back.
- Snapshot workflow now makes `build/` so test.log is published to the `snapshots` branch.

## Added in builds 69+ (web check, budget, cellar graphs, settings)
- New wines (not fully in the wine DB, `fromDatabase != true`, not `checked`): `WineRecognizer.verifyOnline` = free pages first (`WebFacts.swift`: known shop link + DuckDuckGo html results, cut to grape/taste sentences) read by Haiku with no tools; only if grapes stay unconfirmed, ONE paid web search (~1.2 c). Unconfirmed fields stay Claude's guess (`checked = true`). Result shared to the cloud wines table.
- `DailyBudget` ($0.20/day/phone, $0.50 in TestFlight builds, UserDefaults `jero.spend.<date>`): only new-wine work counts; DB/cloud/local hits are free. Reached -> `RecognizerError.limit`. TestFlight Settings switch `jero.testLimit` pretends it is reached.
- App Group `group.com.ralphgeb.jero` is registered and in both entitlements; Settings > Widgets picker (Automatic/Light/Dark) writes `widgetTheme` (`WidgetSettings`), widget reads `SharedTheme`.
- Settings is one card under "About you" (`settingsCard()` in ProfileView); More maps, Foldable preview and lookup cost line live in the TestFlight section (TestFlight-only); footer shows "Jero(TM)".
- Cellar: stat tiles open graphs (`CellarCharts.swift`, Swift Charts); list/tiles open a bottle via `navigationDestination(item:)`; `Thumb` crops with `Color.clear.overlay`.
- Wine DB: `tools/prices/build_app_wines.py` now writes 18 columns (col 17 = grape percents); `JournalStore.refreshFromShopList()` re-prices shop-priced bottles and re-applies DB details when the list is updated.

## Maps, round 3 (three levels everywhere, official boundaries)
- **Draw order:** `MapGeometry` sorts areas by level, then by size (largest first): regions always sit behind their appellations,
  whatever the JSON order. Sub-areas without their own page open their parent's guide (`regionForMapArea` also matches `highlight`).
- **`build_south` (build_maps2.py, specs in `tools/specs_south.py`)**: generic three-level builder used for Chile, Argentina,
  New Zealand, South Africa, Germany, Austria and South Australia (`python3 tools/build_maps2.py chile` etc.). Area units:
  name lists of the country's base admin level, `("ADM2", [...])`, `{"pdo": name, "cc": "DE"}` (EU PDO boundary),
  `{"file": "Australia/..."}` (WineRegions GI), `{"cell": (lat, lon)}` (the parent shared out by Voronoi cells: German Bereiche),
  `{"c", "r", "free": True, "vin": km}` (a circle shared with neighbouring circles, trimmed to the real vineyards), plus
  Argentina departments-within-province / OSM districts and NZ IPONZ GIs (`SOUTH_UNITS`). Containers with no units are the union
  of their children. `atlas_colors` gives touching areas of one level different colors (also used by the extras builder).
- New map layers: `vines` (OSM landuse=vineyard parcels, drawn darker from 1.3x zoom), `pois` (OSM wineries; dots from 2.6x when
  there are more than 60), `communes`/`villages` (the comunas/departments the areas are made of, and town names).
- **Source data for these maps**: `tools/southern_fetch.py` + `.github/workflows/southern.yml` (runs on push of either file to a
  claude/** branch, or by hand) -> `southern-data` branch: IPONZ GI geodata, OSM vineyards/wineries/places, Argentine districts,
  reference texts (Chile Decree 464, Argentina IG list, SA Wine of Origin booklet). Extract into ~/geo/south.
  Chile = Decree 464 comuna lists (regions > valleys > zones/areas). South Africa: Wine of Origin has no open GIS data;
  districts snap to municipal wards, wards are circles trimmed to vineyards.
- **Extras builder**: `pdo: {cc, names, skip}` adds every official EU PDO of the country, nested under the smallest area that
  holds it (Romania, Bulgaria, Croatia, Slovenia, Cyprus; Bulgarian/Greek names transliterated); `pdo_name` makes a region take
  its official boundary; `ava_auto: {states}` adds every AVA of the states; `auto_nest: true` nests AVAs inside AVAs; circles share
  ground by Voronoi. Japan is in the main Atlas (`atlas: true`).
- `build_gb` nested denominations (a pago inside a DO) are now one level deeper (Spain and Greece have level 2).
  `pdo_used.txt` is merged across runs (building one map keeps the others' credits).
- Sources: geoBoundaries (CC BY 4.0), EU PDO boundaries (Candiago et al. 2022, CC BY 4.0), UC Davis AVA project (CC0),
  adynak/WineRegions (CC0), IPONZ (NZ Crown copyright, CC BY 4.0), OpenStreetMap (ODbL) — credits page should list OSM and IPONZ.

## App round (release fixes, sync, accessibility) — not yet on TestFlight
- **Paywall:** the test checkout (`TestCheckoutSheet`) only opens in TestFlight/debug builds (`Distribution.isTestFlight`); an App
  Store copy that cannot load the product shows "The App Store can't be reached" and Plus turned on by the test checkout in a
  non-test copy is withdrawn by `Plus.refresh()`.
- **No Sign in with Apple** (entitlement removed; old stored ids are deleted). Settings > About you > "Sync with iCloud" switch
  (`Account.syncEnabled`, on by default) + "Erase all my data" (phone + iCloud; the subscription is left to the App Store).
  A new phone (not onboarded) looks for its progress first (`CloudSync.restore`, onboarding shows "Looking for your progress…").
- **Sync:** progress/profile/avatar in the iCloud key-value store, merged field by field (`ProgressData.merged`: never goes
  backwards). Tastings and bottles with full-size photos in CloudKit (`JournalCloud`, private DB, zone "Journal", record types
  Tasting/Bottle with `payload` Bytes + `photo` Asset; only changed records go up; remote edits/deletions come down).
  CloudKit is only in builds where the repo variable **CLOUDKIT_READY=true** (build-ios.yml adds the entitlements and Info.plist
  `JeroCloudKit=1`). One-time setup before turning it on: developer portal > Identifiers > iCloud Containers >
  `iCloud.com.ralphgeb.jero`; App ID com.ralphgeb.jero > iCloud > CloudKit + that container; run a debug build once on a device
  signed in to iCloud (creates the record types in Development), then CloudKit Console > Deploy Schema Changes to Production.
  Until CloudKit has synced once on a phone, the journal also keeps going through the key-value store (`JournalCloud.working`).
- **Progress saves** are coalesced (`GameProgress.save` -> next run-loop; `saveNow()` on going to the background).
- **Spaced review:** a corrected mistake comes back after 1, 3, 7, 21 days (`ProgressData.reviews`, optional; `GameProgress.dueReviews`
  feeds Practice > Review mistakes).
- **Lessons:** multiple choice and true/false are select-then-Check (same Check button as fill-in-the-blank).
- **Dynamic Type:** `Font.jero(size:weight:design:)` = `.system` scaled by `TypeScale.factor` (the reader's text size, 0.88–1.24).
  Used for reading text (252 sites); map canvases, diagrams, badges, label art, pinned bars, the Duo rail and Adaptive layouts
  keep fixed `.system(size:)`. Journal.swift and CellarView.swift are not converted yet (pricing work in progress there).
  New screens should use `.jero` for text, `.system` inside fixed-size frames.
- **Accessibility:** VoiceOver names on icon-only buttons (map zoom/close, close buttons, label steppers); Reduce Motion stops the
  lesson pulse, limit-card glow and loading shimmer. Navigation bar titles are SF Pro (no serif).
- **Maps:** Atlas thumbnails decode their map off the main thread (`MapGeometry.load`); full maps unchanged.
- **Privacy manifest** declares Photos, Other User Content and Product Interaction (not linked, app functionality) + App Group
  defaults reason 1C8F.1; the widget has its own manifest. Keep APP_STORE_LISTING.md §5 and docs/privacy.html in step.
- **Tests:** `SnapshotTests/LogicTests.swift` (merge, spaced review, streak freeze, blind score) runs with snapshots.yml.
- Still to do: the Claude API behind the Cloudflare worker (key out of the binary), pre-rendered map thumbnails (maps step 2),
  string catalog for localization, splitting Journal.swift.

## Wine price list (rebuilt Nov 2026, content/prices/README.md)
- ~203k wines from 80 shops (+ Tesco and Waitrose Cellar shelf checks). Black Market prices cases (`case_priced`); merge keeps colours apart. Shopify shops are listed in `tools/prices/shops.json` and harvested on a runner (`harvest_shops.yml`, one job per shop)
  into the `shop-data` branch; `shopify_to_sources.py` -> `legacy_details.py` -> `merge_prices.py` -> `enrich_details.py` -> `build_app_wines.py` / `build_app_prices.py`.
- Cleaning rules in `tools/prices/wine_clean.py`: no non-wine (spirits, beer, food, sets, tastings, alcohol-free), no fake producers (importers,
  consignor codes, agent numbers, shop names, "Chateau"), per-bottle prices from every price option. Blocked shops: In Vintage Tokyo, Nourished Communities, Good Earth Shop.
- CaskCartel only as a last resort: kept only for a wine + vintage + size no other shop sells (`price_note = high reseller price`).
- Removed: the `*_shopify_new.csv` companion files and their workflow (wrong shops, importer producers, copied descriptions) and the old per-source
  CSVs (`us_wine_shops`, `europe_wine_shops`, `more_wine_shops*`; all re-harvested). Non-Shopify English wineries live in `sources/other_shops.csv`.

- **Aromas, food, fun facts (1 Dec 2026):** `tools/prices/pairings.py` (called by enrich_details.py) tops every wine up to >= 3 aromas (shop aromas first, then
  appellation / grape / colour; only aroma-wheel words) and writes up to 4 food pairings (`food` column). Fun facts are hand-written in
  `content/wine_facts.yaml` (a Haiku batch test was not good enough) -> `tools/prices/build_manual_facts.py` -> `content/prices/facts/*.tsv`;
  a wine gets its winery's fact, else its place's, else its grape's. `app_wines.tsv.z` has two new columns at the end of each wine row
  (20 = food `;`-separated, 21 = fact id) and the facts once each as `#fact<TAB>id<TAB>text` lines at the end. The app does not read them yet.
  `wine_details.csv` no longer writes `notes` (GitHub's 100 MB file limit).

## Aromas from the wine list
- `wine_details.csv` uses 134 aroma words. Wheel families in content/aromas.yaml carry `also: [...]` (Cherry, Citrus, Plum, Graphite,
  Iron, Olive, Tea, Anise, Sage, Rosemary, Pine, Bay leaf, Cinnamon, Ginger, Tar, Jasmine, Dried fruit, Beeswax, Blood orange):
  matched by `ContentStore.aromaCategory` (family colour, blind-tasting aroma score), never drawn on the wheel.
  FlavorIcons keywords: "iron" -> pebbles, "beeswax" -> honeycomb. Check new aroma words against both after a price-list rebuild.

## Builds 78–80 (Nov 2026)
- Build 78: app round + maps cleanup + price list (196,898 wines). Run 80 (TestFlight build 65): first build with CloudKit (CLOUDKIT_READY=true,
  container iCloud.com.ralphgeb.jero registered), Sync now animation, full-screen label photo (`PhotoViewer.swift`, `TappablePhoto`),
  iCloud photo uploads capped at 1 MB (`JournalCloud.uploadCopy`). Run 79 failed only on the CloudKit step's path (fixed).

## Welcome back (after build 66, not yet on TestFlight)
- A fresh install whose iCloud holds onboarded progress sets `Account.returning` (UserDefaults `jero.returning`, in `CloudSync.pull`).
  RootView keeps OnboardingView up while it is set: first page ("We found your progress", auto-advances after 1.6 s) ->
  step 10 Welcome back, <name> (avatar, Level/XP/Lessons, Change picture) -> step 11 "How would you like to pick up?"
  (carry on / placement quiz) -> step 12 quiz result (only ever unlocks more levels). Debug screen `welcomeback`.
- Repeat scans: `WineRecognizer.known` looks a wine up by producer/name/vintage (phone, then cloud `?key=`) before `verifyOnline`.
- Launch race after a reinstall: `refreshFromShopList`/`repriceShopBottlesOnce` are @MainActor; the CloudKit pull applies its
  changes to the journal as it is after the network wait.

## Cellar & journal round (not yet on TestFlight, not compiled yet)
- **Drinking-window alerts** (`DrinkAlerts.swift`): `DrinkWindow.years/phase` parse "2025–2035", "Now–2032", "by 2030". A cellar
  bottle gets 3 alerts a month apart (first Friday, at the fun-fact hour; "It's ready" / "Plan it" / "Don't miss it"), starting when
  its window opens (or the month after it was added), squeezed into short windows; same-month bottles share one; tasted or removed
  bottles stop. Max 6 pending (`drink-0..5`, iOS limit 64 with the 56 daily ones); that morning's fun fact steps aside.
  Settings > Notifications > Drinking-window alerts (`jero.drinkAlerts`). `Notifications.journalChanged()` reschedules after edits.
- **Journal world map** (JournalInsights): `MapDot` (colour = dominant style, size by count), filter All / In my cellar / Tasted
  (`MapFilter`), styles `WineMapStyle` dots (default) / glow (mono Bordeaux heat) / countries (shaded by count, outlines from
  `Resources/Maps/world-countries.json`, built by `tools/build_world_countries.py` from Natural Earth 50m). TestFlight shows a style
  picker (`jero.wineMapStyle`). Full map: tap a dot -> place card (wines + "Open the map of X").
- **Wine profile** (`WineProfile.swift`): expected sweetness/body/tannin/acidity/alcohol from grapes (blend %), style and cool/warm
  place; `BottleProfileCard` on the bottle page, with your tasting's marks (brass) beside it.
- **Journal charts** (`JournalCharts.swift`): insight sentence, taste fingerprint radar, month by month (+ average score line),
  blind-tasting progress with trend, grape ring (tap a slice), cellar readiness bar.
- **Collection** (`Collection.swift`): `Tried.of(entries)` — only journal TASTINGS count (not cellar bottles): grapes, regions,
  countries, classics (name on label, or place + grape). `TriedTick` on grape cards, country cards and `WineRow`. `CollectionView`
  stamp album (Grapes / Countries / Classics, counters, milestones) in Journal (`CollectionCard`) and Profile (above Achievements);
  wide windows (Duo sideways) show the stamp on the right (`rightPane`), else a sheet. `CollectionMilestone.all` (8) are also
  Achievements; checked when a tasting is added.
- **Top bar**: `StreakXPPill` (flame + XP) stays next to the avatar in the collapsed bar of Practice, and always in Atlas and Journal.

## Faster scans (not yet on TestFlight)
- `WineRecognizer.identifyFast(image:|text:)` returns the bottle as soon as it is known (phone DB; else the cloud list with a 0.8 s head
  start raced against Claude, first answer wins) with `pending`; `finish(_:)` then does the by-name lookup / online check.
  `identify(...)` = both in one go. ScanFlow/TastingFlow show `provisional(r)` (unconfirmed grapes/notes hidden) + `CheckingNote`,
  and run the price search side by side with `finish`. `PriceBook.warm()` builds the wine-list index in the background at launch and
  after each download.

## Grapes without a lookup, Gemini test (after build 83)
- `content/grape_rules.yaml` (-> library.json `grapeRules`, validated: every grape must have a page): appellations whose grape is
  fixed by law (`full: true` = 100%, else the required main grape, no percent). `WineRecognizer.certainGrapes` checks it, then the
  grape printed on the label (grape names + aka, minus family-name nicknames Breton/Bouchet/Rolle/Jaen; "di Montepulciano" is the
  town), at the start of `verifyOnline`: no free pages, no paid search. Tested on 16,834 wines with shop-described blends:
  42% settled for free, main grape right 99.6%. Stricter than the price list's MONO table (no "usually" rules).
- Gemini test: worker route `/gemini` (secret GEMINI_API_KEY) + `tools/compare_wine_check.py` / `compare-check.yml` compare
  Claude + web search with Gemini + Google Search on wines with known grapes. Not used by the app.
- **Haiku 5.5 thinks by default** (adaptive): with web search, short max_tokens were spent on thinking and the answer was empty
  (stop_reason max_tokens). Every app call now sends `thinking: {type: "disabled"}` (`WineRecognizer.noThinking`) + effort low with
  1,500–2,000 max_tokens, and the worker forces the same (thinking off unless "adaptive", effort low, max_tokens 800–3,000) so
  older builds are fixed too. The worker picks the Gemini model itself (Google's model list; GEMINI_MODEL overrides).

## Journal & profile round (27 Nov, not yet on TestFlight)
- Journal: the world map and its pickers (All/In my cellar/Tasted, Dots/Glow/Countries) are gone. `JournalInsights(tasted:)` follows
  the Cellar | Tastings switch: Tastings = insight sentence, styles, grape, taste fingerprint, months, blind progress, grape ring, body;
  Cellar = styles, grape, readiness, grape ring, price, body, months. Countries card stays (no map behind it).
- Tasting a wine that is in the cellar ends with "Remove (one) from cellar" (`JournalStore.takeOne`, `cellarBottle(for:)`).
- Profile: `CollectionAndAchievementsTiles` (two cards side by side) -> `CollectionView` / `AchievementsView` (`AchievementsRoute`).
  Duo sideways: settings + the two cards on the left, the chosen page on the right with a Collection | Achievements switch (`sidePane`).
- Wine profile (`BottleProfileCard`) also on the scan result (after the check), tastings, Wines of the world and Great wines pages
  (`Wine.identity`, `GreatWine.identity`).
- Scan timing: `ScanClock` records each step (label, phone/cloud lookup, Claude, name lookup, free pages, paid search, price);
  last 30 scans in Settings > TestFlight > Scan timings (`ScanTimingsView`), never in the scan screen. The label is read once.

## Faster scans, round 2 (27 Nov, not yet on TestFlight)
- Scan timings showed Claude was the wait (text 3.8 s; text then photo ~10 s). Now: text and photo calls start together
  (`identifyFresh`), a "medium" text answer is accepted when its producer and name are printed on the label (`textIsEnough`),
  and the photo sent is really 1,024 px (renderer scale 1; it was 3x).
- **Label -> our wine list before Claude** (`LabelMatcher.swift`, built in `PriceBook.loadIfNeeded`, used by
  `PriceBook.wine(fromLabel:)` in `identifyFast(image:)` right after the phone's own memory). Rules: producer = more than half of
  its words on the label (place words, Château/Bodegas… not counted); the wine's own name entirely on the label (shop extras like
  Magnum/Trento DOC/(Italy) ignored; colour/tier words kept); a name of only weak words also needs its appellation; ties -> nil;
  one-letter OCR slips for 6+ letter words. Clean display name (`displayName`), vintage from the label. Then `.enrich` pending:
  one text-only Claude call fills fun fact, food, palate, drinking window (never grapes or tasting notes). Tested on 32 real
  scans (tools/label_match_test.py, label-match.yml, worker `GET /wines/export`): 7 found, 0 wrong picks. LogicTests cover it.
- Worker wines table: `grapes`, `grape_percent`, `checked` columns (added and back-filled by the worker); a scan counts once
  (`count` flag: only `WineDB.noteScan` sends true).
- **Label fingerprints (step 1, collecting only)**: `LabelPrint.swift` makes an Apple Vision feature print of each photo scan
  (on the phone, 640 px, 32-bit floats) and `PriceCloud.sharePrint` sends it with the wine key (`WineDB.noteScan`). Worker table
  `label_prints` (at most 5 per wine), `POST /print`, `GET /prints/export`. Not used for matching yet: once a few hundred exist,
  measure same-label vs look-alike distances, then match (with the label text as a check). Privacy page + listing §5 updated.
- **Fingerprint check (TestFlight only, while testing)**: `print-check.yml` (started by the worker on each `POST /print` via secret
  GITHUB_TOKEN, at most once a minute; hourly backup; shop prints cached; DELETE the workflow to stop)
  runs `tools/print_check.py`: new phone prints (worker `/prints/export?since=`) vs the 182k shop-photo prints on the `fingerprints`
  branch (made by the prices session, `tools/prices/fingerprint_test.py` helpers) -> 3 nearest wines (label crops and whole photos)
  -> worker `POST /prints/checks` (table `print_checks`). App: Settings > TestFlight > Fingerprint check (`FingerprintCheckView`).
  Shop-vs-shop test result: 39% right (look-alikes); Ralph's plan: prints only as a cross-check on the label reading later.
- Label matcher fix (Guigal Côtes du Rhône read as Château d'Ampuis): the "bottled by" line counts for the producer only; wines named
  by producer + appellation can match; named cuvées beat them; phones forget remembered label links once (`forgetLabelLinksOnce`).
- **Scan list backed up to iCloud**: `WineDB.backupData()/merge(backup:)`; `JournalCloud.push` sends the whole list (details, price,
  label thumb; not the label-text links) as one record `scan-history` of the existing `Bottle` type, the list in its `photo` asset
  (payload `{"jeroScanList":1}`, which no build decodes as a bottle). Pull merges it (newest copy of a wine wins, scan counts max).
  `WineDB.noteScan` schedules a push.

## Release readiness (27 Nov) — full to-do list: docs/LAUNCH_CHECKLIST.md
- **App Store builds:** run build-ios.yml with **"For App Store review"** ticked (`JERO_STORE_BUILD=1` -> Info.plist `JeroStoreBuild`):
  `Distribution.isTestFlight` is then always false. App Review runs with a sandbox receipt like TestFlight, so a normal build would
  show reviewers the TestFlight section and the free test checkout. TestFlight builds: leave it unticked.
- Before launch: delete `print-check.yml` (and the worker's GITHUB_TOKEN), raise the worker's GLOBAL_DAILY_USD, consider Workers Paid.
- Cellar page: no subtitle, tighter gaps; stat-tile chart panel uses `Reveal` (real height, clipped) instead of the scale transition.
- **Streak freezes**: start with 1; earn one every 7 days in a row, on finishing a level (`completeLesson` unlock), and for a mock
  exam at 70%+ (`Session.isExam`, `examPassed`, once a week); hold 2 (3 with Plus, `maxFreezes`); one covers exactly one missed
  day (used by the next lesson). Lesson end screen says when one was earned (`Reward.earnedFreeze`); the streak flame is a
  snowflake while a freeze covers yesterday (`freezeCoversYesterday`); Profile > Streak freezes tile opens `StreakFreezeSheet`.
- **New journal & taste quiz** (`TasteQuiz.swift`): an empty journal shows `JournalWelcome` (hero "Scan your first bottle", the
  taste quiz, what the journal will show) + JournalExtras; no made-up example charts any more (`JournalInsights` shows only real
  wines). `TasteQuizView`: 6 everyday questions -> `TasteStyle` (9 styles) with 3 grapes and a classic from Wines of the world;
  saved in `jero.tasteQuiz`. Once the journal has wines, `TasteQuizCard` sits at the bottom.
  TestFlight Settings "Fresh journal" (`jero.freshJournal`, `JournalPreview`): the journal shows an empty in-memory store
  (`JournalStore.blank()`) and its own quiz result; nothing is deleted.
- Label matcher: when no producer is on the label, a rare own-name word used by ONE producer in the list + its appellation on the
  label finds the wine (Rayas "La Pialade"). `textIsEnough` needs the producer printed even at "high" confidence (else the photo
  answer decides: a confident "Château de la Gardine" for La Pialade).
- **Correcting a wine** (bottle page > "Not the right wine?"): `CellarDetailView.relook` identifies it again from the typed names
  (list first, else Claude + online check), replaces its details (typed name/producer/changed fields win), re-prices it, and updates
  tastings of the same wrong wine. `WineDB.correct` moves the label signatures, sends the corrected wine with its signature, renames
  scan timings (`ScanClock.rename`) and calls worker `POST /wine/correct` (drops the wrong wine row, moves its sig and
  `label_prints` to the right key, deletes its `print_checks` so the fingerprint check runs again).
- Scan list removals sync: `WineDB.Store.removed` (key -> date) is filled by `correct`; the iCloud backup is now
  `Backup{wines, removed}` (old builds' plain list still decodes); `merge` applies removals (unless scanned again later) and never
  re-adds a removed wine from an older copy. Claude's instructions: name the real estate of a known cuvée whose label hides the
  producer (La Pialade = Château Rayas), else leave producer empty with low confidence; never guess a producer from the region.
- **Shortlist for Claude**: `LabelMatcher.shortlist` (up to 10 list wines with a word of their own name on the label + producer, a
  second name word or the appellation) is added to both Claude calls (`shortlistText`); Claude answers `list_pick` (0 = none) and still
  identifies the wine itself. A pick is used only if `LabelMatcher.supports` it (whole own name printed, or producer + part of it);
  then the list's facts replace Claude's (Claude's fun fact/palate/food/window kept). Test: tools/shortlist_test.py, shortlist-test.yml.
- **Tasting round (27 Nov)**: tasting a cellar bottle goes straight to Look (setting the photo no longer jumped to the identify page);
  identify page = Start button first, wine card under it, name field only when the label wasn't read; aroma families two per row and
  the tapped one opens right under its row (`familyButton`); notes take up to 3 photos (`NotePhotosRow`, 900 px JPEG in
  `JournalEntry.notePhotos`, synced in the CloudKit payload, left out of the key-value fallback); after Save a pop-up asks Remove one /
  Remove all / Keep in cellar; a bottle page whose bottle is gone dismisses itself (no blank page); "Taste this bottle" sits near the
  top of the bottle page; empty Cellar / Tastings tabs show `CellarWelcome` / `TastingsWelcome` (TastingExtras.swift).

## Misread labels (27 Nov, not yet on TestFlight)
- `LabelMatcher.misreads(lines:)`: a 6+ letter label word the list never uses, 1 letter (or 2, same first letter, worth 1/20) off a
  known word, the commoner word winning by 5x ("RESENE" -> reserve). Common label words (`labelCommon`, generic/weak/noise) never count.
  The corrected word is used by the list lookup; `identifyFresh` names the slips for Claude and never settles a misread label from the
  text answer (the photo answer, already running, decides; ~2 s more on those scans, no extra calls). Python twin in
  tools/label_match_test.py (report section "Misread check").
- Relaxed list tier: if no wine's own name is fully printed, one whose name minus weak words is printed with its producer counts (no ties).
- Vintage = latest year printed ("since 1928"); Claude's year < 1950 or > next year is replaced. `enrich` fills an empty region/country.
- Known data bug (prices session): Black Market (NZ) prices are 6/3/12-packs stored as bottle prices (~10k rows, e.g. Trivento Reserve
  Malbec 119.94 NZD = 6 x 19.99). Pack size shows only in the price ending.
- **Second label read** (`WineRecognizer.readText`): first plain Vision read, then a second one with `customWords` =
  `LabelMatcher.hints` (the list words the first read's words are or are 1–2 letters from, + the producer's name words), language
  correction on (en/fr/it/es/de/pt) and `regionOfInterest` = the text area. `mergeReads`: second read's lines first, first-read lines
  only when the second missed them (a misread next to its corrected word is dropped).
- **Producer's range for Claude**: `LabelMatcher.shortlist` adds up to 15 wines of the producer printed on the label (1–2 producers)
  after the scored ones.
- **"Which one is it?"**: when the text answer and the photo answer name different wines (`WineRecognizer.sameWine`), the photo's is
  shown and the other is `RecognitionResult.alternative`; ScanFlow shows `WhichWineCard`; choosing re-runs `finish` + price
  (`run` guard) and corrects the scan list (`WineDB.correct`) if it was already noted. Tasting flow ignores the alternative.

## Tastings round (27 Nov evening)
- Tastings tab: same compact list / cards switch as the cellar (`LayoutSwitch`, `EntryRow`, `jero.tastingsCompact`), newest first.
- Tasting page (`EntryDetailView`): Your notes card (notes, stood out, colour, photos) -> palate ONCE (`BottleProfileCard` expected vs
  yours; plain bars only when the wine is unknown) -> `AromaCompareCard` (this wine's aromas, ✓ found / half = same family, then
  "you also noted") -> WineInfoCard, price, score. WineGlance is no longer on the tasting page.
- End of a tasting: profile vs yours + aromas card, then (if the wine is in the cellar) a card with Remove 1 bottle / Keep in cellar
  (`cellarChoice`; the pop-up is gone).
- Scan result: `WineInfoCard(checking:)` shows skeletons where grapes/notes will appear, `ProfileSkeleton` holds the profile card's
  place, and ScanFlow animates checking/wine/pricing changes.
- Correcting a bottle: the old price is dropped at once (unless "You paid"), price tile (`WineGlance(pricing:)`) + card show loading,
  and the new wine's price replaces it even when none is found (`refresh(corrected:)`). There is no cellar home-screen widget.

## Black Market packs, scattered producers, refills (28 Nov)
- **Black Market (NZ) pack prices fixed in the data**: `tools/prices/fix_pack_prices.py` (run after merge_prices.py; idempotent) divides
  each Black Market price by its pack (6/3/12/2 from the price ending, else 6) and recomputes the row; shops.json `"packs": true` makes
  shopify_to_sources.py do the same on a full rebuild. 11,384 rows (Calvet Prestige 119.94 -> 19.99 NZD). app_wines.tsv.z rebuilt.
- **LabelMatcher.scattered**: a producer whose words are on the label but never together on one line is not it ("WAIRAU Cove" +
  "Waihopai RIVER" is not Wairau River). `contradicts(producer:name:lines:)` (longerName or scattered) also screens a wine remembered
  for the label on the phone (`WineDB.entry(forSignature:)`) or online (`PriceCloud.wine(sig:)`). Label links reset once more
  (`jero.labelLinksReset2`).
- **Refill**: a remembered wine missing grapes/region/fun fact/drinking window gets `Pending.refill` on a re-scan: one Claude call for
  the facts (`enrich(force:)`), and the online grape check once per wine per phone (`jero.refilledWines`).

## Owner round (28 Nov)
- Achievement badges: every achievement has its own form + metal in `AchievementBadge.style` (the later ones were all silver).
- TestFlight cost line: "All time: N lookups · ≈ $X" + "Today: N scans · $Y (daily limit)" (`DailyBudget.scansToday`, counted in `WineDB.noteScan`).
- **Owner's scans page: halopro.xyz/jero** (repo ralphgeb/FridgeCheck, default branch `claude/loving-carson-pfwq6a`, folder `jero/`):
  asks for the worker address + password once (browser only), shows totals, scans/phones per day, every wine (search, sort, CSV for Excel).
  Worker `GET /admin/scans` (header `x-jero-admin` = secret **ADMIN_KEY**, CORS open) returns wines + `scan_days` (day, device, scans).
  Counted scans now send `x-jero-device` (install number) -> table `scan_days`. Privacy: Device ID purposes App Functionality + Analytics.
- Drinking window chart: `DrinkWindowChart.Life` = the wine's life from its vintage (rise to a peak at vintage + 55% of its life up to
  the window's end, fade after), window shaded, "Peaked ~1998" / "Peak ~2031" / "At its peak now".
- Tasting: no "Try looking for" hints while smelling. Last page = `TastedHero` (photo, colour seen, points, XP) -> blind score card ->
  `TastedAromasCard` (your aromas as icon tiles, green right / red not in the wine, then "You missed") -> palate you vs the wine
  (your bars only when the wine's profile is unknown) -> blind: wine card + price. Pinned footer: in the cellar = Remove 1 bottle /
  Keep in cellar (each finishes); else Done. The tasting page uses `TastedAromasCard` too. `matchGrape` reads "Ruländer (Pinot Gris)".
- (28 Nov, after build 92) Matcher: `LabelMatcher.linking` words (nel, della, des, the…) are never a wine's own name (Tignanello's back
  text matched a gift box "Antinori nel Chianti Classico"). `supports` (Claude's list pick) now needs more than half the producer's
  words printed and a name of only weak words needs its appellation (Whispering Angel, signed "Sacha Lichine", became "The Pale Rosé
  by Sacha Lichine"). `textIsEnough` needs the wine's own name printed at any confidence. `PriceBook.cleanGrapes` reads
  "Grenache^Cinsault;Cinsault;Rose Blend" as Grenache, Cinsault; a label printing rosé/rosato/rosado is never filed as red.
  Not on TestFlight yet (owner: hold until his next batch).
- **Corrections reach every phone** (`WineFixes.swift`): worker table `wine_fixes` (id, from_key, to_key, json) is filled by
  `/wine/correct` (app), `/wine/fix` (tools/fix_wines.py, app key) and `/admin/fix` (owner's page, ADMIN_KEY), all through
  `applyFix`/`moveWine` (right wine keeps the wrong row's signature, prints and scans). Phones fetch `GET /wine/fixes?since=` at
  launch (after the price list) and on return to the foreground (hourly): `WineDB.takeFix` moves the scan-list entry and label links
  (no upload), cellar bottles and tastings with the wrong key get the right wine (`WineFixes.merged` keeps vintage/fun fact/notes the
  fix leaves empty; your notes, photos, paid price and score stay), a cellar bottle whose wine changed is re-priced from the list,
  scan timings renamed. halopro.xyz/jero has a Fix button per wine. fix-wines.yml modes: list / apply / log (resend earlier fixes).
- Compact lists show the producer: cellar rows (Journal + CellarView, "Producer · vintage · region"), cellar cards and tasting
  cards (producer above the name), tasting rows. "Not the right wine?" is also on the scan result (ScanFlow `correct`, before or
  after adding) and on every page of Everything you've scanned (`HistoryDetail.correct`); all use `WineRelook.lookUp` (typed names
  win, list first, else Claude + online check), `WineDB.correct` (online list + feed for other phones) and re-price.

## RELEASE STATUS (4 Dec 2026, read this first)
- **Jero 1.0 is approved by App Review**: build 110 = build-ios.yml run 135 (commit 5dc5c7c, "For App Store review" ticked).
- **v1.0.1 in progress on `main`** (MARKETING_VERSION 1.0.1): every map has two levels (`MapPlan.threeLevels = false`, the TestFlight
  switch is gone: regions, then sub-regions + appellations as one level, bigger drawn under smaller); paywall subscribe button
  is the main one, Restore purchases a small link under it (`safeAreaInset` on `SubscriptionStoreView`).
- Free-tier counters, the free level (`Plus.freeLevel`) and the install number live in the Keychain (`SecureStore.swift`).
- v1.0.1 free tier (owner, 3 Dec): **10 scans a month** (`AtlasQuota` scans 10; count shown in the Scan button, `ScanQuota.detail`);
  free users can still add bottles to the cellar and see the first rows (prices blurred), but bottle pages, "Open your cellar"
  (CellarView) and the charts below are Jero Plus, also for lapsed subscribers (`PlusGate(plusOnly:)`, `.plusLocked()` in
  Gates.swift = Halo-style blur + lock, tap opens the paywall). Blind tasting stays Plus. Scan history stays free.
- One-off scan tests and their workflows (label-match, shortlist-test, lens-test, compare-check, label-compare, paid-scans,
  recent-scans, free-steps, duo, print_check) moved to `archive/tests-2026-12/` (README there). print-check.yml was deleted.
- v1.0.1 also: Practice has no "Regions & countries" topic (it crashed; regions questions are out of the daily mix and exams too);
  mock exams: free users get only their free level's exam (`Plus.freeLevel`), the others open the paywall.
- Appetize builds can carry a demo cellar (appetize.yml input demo_cellar, `tools/seed_cellar.py`, `DemoCellar.swift`; needs the
  GitHub secret ADMIN_KEY for label photos).

## WHERE THINGS STAND (28 Nov)
- SHIPPED 28 Nov 23:02: run 95 UPLOAD SUCCEEDED (TestFlight) from `main` with EVERYTHING below (Ste Michelle/saints/placeNamed, founding years, price
  makerFits/noRealProducer, stale shop prices replaced, fix_wines applied flag). A new session: confirm "Upload succeeded" in the
  latest build-ios.yml job log before telling the owner it is on TestFlight.
- OPEN FOR THE NEXT SESSION: (1) owner pastes the branch worker (backend/cloudflare/worker.js) into Cloudflare and Deploys (adds
  /prices/export + /price/drop); then run fix-wines.yml mode `prices` (dry run), show the owner, then `drop-prices`. (2) Ashling Park
  Estate South Downs Pinot Noir became Climat online (see below); the scanning phone should use "Not the right wine?".
  (3) Keep fixing owner-reported mis-scans: add to tools/wine_fixes.json (no "applied"), run fix-wines `apply`, then set "applied": true.
- (before) SHIPPED 28 Nov 16:46: EVERYTHING in this file is on `main` and on TestFlight (run 94, upload succeeded), including every
  "not on TestFlight yet" item below (Le Grand Noir/grape words, linking words, corrections feed, price links, cloud merge).
- (earlier) SHIPPED 28 Nov 15:14: run 93.
- Working branch of the app session: `claude/vibrant-ramanujan-g4uz35`. Previous TestFlight upload: run 92
  (28 Nov 10:40). **Built and tested on the branch but NOT on main or TestFlight** (owner: hold until his next batch, ship when he
  says "send it"): linking words (Tignanello), signature/list-pick rules + text shortcut needs the name (Whispering Angel),
  grape-field cleanup, rosé never red, corrections feed (`WineFixes`), producer in compact lists, "Not the right wine?" on the scan
  result + scanned-wines pages. To ship: merge the branch into `main` (fast-forward), run build-ios.yml with for_app_store=false,
  confirm "Upload succeeded" in the job log.
- DONE 28 Nov 15:04: worker with the corrections feed deployed, ADMIN_KEY set, the 24 corrections logged (fix-wines `log`).
- (was) **Owner still has to do (Cloudflare dashboard)**: (1) paste the branch's `backend/cloudflare/worker.js` and Deploy (it has
  /admin/scans, /admin/fix, /wine/fix, /wine/fixes, the wine_fixes and scan_days tables); (2) add the secret `ADMIN_KEY`
  (his own password) under the worker's Settings > Variables and Secrets. Check with check-proxy.yml (correction route line).
- **After the worker is deployed**: run fix-wines.yml with mode `log` (workflow_dispatch input) so the 24 corrections made on 28 Nov
  (tools/wine_fixes.json, each with its `to` key) are logged in the feed and phones take them into their journals.
- halopro.xyz/jero (repo ralphgeb/FridgeCheck, default branch `claude/loving-carson-pfwq6a`, folder `jero/`): asks for the worker
  address (the same as GitHub secret PRICE_DB_URL, e.g. https://<name>.<account>.workers.dev) + the ADMIN_KEY password.
- Prices session: Black Market pack prices were fixed by the app session (fix_pack_prices.py); the owner may tell the prices Claude.
- Open ideas not built: scored matcher with a real-scan test set (labels + right answers), live camera multi-frame reading,
  "Is this right?" one-tap confirm after a scan, label fingerprints as a cross-check (39% right in the shop test).
- (28 Nov, after run 93) `LabelMatcher.grapeWords`: a producer whose own words are only grape/colour words ("Le Grand Noir" -> noir)
  needs its whole name printed (a DAOU Pinot Noir became Le Grand Noir). Online list corrected (fix-wines apply). Not on TestFlight yet.
- `tools/prices/fix_places.py` (run after enrich_details.py, idempotent): "Bordeaux blends" from California/Italy/Australia filed as
  Bordeaux, France get their real country/region (DAOU Soul of a Lion showed "Paso Robles, Bordeaux · France"); description words read
  as places (Fully, Fino, Palette) are dropped unless the wine's name has them. 682 rows; app_wines.tsv.z rebuilt (on the branch).
- (28 Nov, after run 93) Cloud prices keep the shop link: worker `prices.url` column (added on first use, `jero_meta` prices_url_v1),
  `PriceCloud.share` sends `url`; `/admin/scans` joins prices (key + "|" + style) -> `price_usd`, `price_source`, `price_url`, shown
  on halopro.xyz/jero (Price, Price from, Shop link). Needs the branch worker pasted again in Cloudflare. Older rows have no link.
  Climat Santa Maria Valley Pinot Noir (read as Le Grand Noir) corrected online. Not on TestFlight yet.
- (28 Nov) Worker `POST /wine` merges the stored details with the new copy field by field (`mergeWineJSON`: the checked copy wins
  where both have a value; fun fact, aromas, food, critics' scores, drinking window... are never lost to a thinner copy).
  `/admin/scans` flattens each wine's json into aromas/palate/food/score/critics/drink_window/fun_fact/grape_percent and uses the
  scan's own estimate when no price was shared; halopro.xyz/jero shows them. Corrected price list (fix_places) pushed to main.
- (28 Nov, after run 94) Chateau Ste Michelle Chardonnay scanned as "Columbia Winery Chardonnay 1967": (1) a producer named only by its
  place (`placeNamed`: Columbia Winery in Columbia Valley) needs its whole name printed, generic words included; (2) `LabelMatcher.saints`
  (st/ste/saint/sainte…) are dropped from producer words (script labels lose "Ste"); (3) `LabelMatcher.years/founding`: a year after
  ESTD/est/since/founded/depuis/dal/desde/seit… is never the vintage (`isFoundingYear` also clears Claude's year). Online row fixed.
- tools/fix_wines.py: entries with `"applied": true` are skipped by `apply` (set it on every entry once applied). Without it a second apply
  re-ran the Climat fix on a NEW "le grand noir|pinot|" row (an Ashling Park Estate South Downs Pinot Noir, sig "ashling downs estate
  noir park pinot south"), which became Climat online; its label signature was dropped (Climat kept its own). The phone that scanned it
  gets Climat via the feed and should use "Not the right wine?".
- (28 Nov) Wrong shop link/price for wines named by a place ("Drink Washington State" filed as producer "Wahluke Slope"): PriceBook rows keep
  their producer (`Row.maker`); `price(for:)` and `details(for:)` need more than half of the row's producer words in the wine
  (`makerFits`: generic/noise/saints not counted), and give nothing when the wine's producer is empty or only its place without a
  Château/Winery/Domaine word (`noRealProducer`) — the estimate is shown instead.
- Worker `GET /prices/export` + `POST /price/drop {keys}` (app key); fix-wines.yml modes `prices` (dry run) / `drop-prices` remove shared
  shop prices whose link slug has none of the producer's own words (`wrong_link` in tools/fix_wines.py). Needs the branch worker pasted.

## Apple review round (1 Dec)
- Paywall: when the product loads, `PlusSheet.storeOffer` = Apple's `SubscriptionStoreView` (name, length, price, renewal terms,
  Restore Purchases, privacy + terms links; Guideline 3.1.2), our comparison table as marketing content. The custom offer + test
  checkout only shows when the product does not load (TestFlight test checkout; App Store copies say the store can't be reached).
- AI consent (Guideline 5.1.2(i)): `AIConsent` (`jero.aiConsent`, off until agreed). `WineRecognizer.isAvailable` needs it; the
  capture screen shows `AIConsentCard` (Allow + privacy link) until agreed; Settings > Identify wines with AI switches it.
- Full-width photos use `Color.clear.frame(height:).overlay { Image… scaledToFill }.clipped()`: a bare scaledToFill image made
  the whole page wider than the screen (sideways sliding cards).

## Gemini scans + owner round (2 Dec 2026, run 129)
- **New labels are read by Gemini 3.5 Flash-Lite** (`WineRecognizer.useGemini`, `geminiRead`, `geminiJSON`): one call through the
  worker `/gemini` with the photo, the phone's label text, our shortlist and Google Search. Order unchanged before it: phone memory ->
  `CloudWines` -> our wine list. A weak list match is checked by Gemini (its answer wins if it names another wine). Pending `.read`
  just keeps + shares the answer. Claude (old Vision + text/photo path) is only the fallback when Gemini gives nothing.
  Fun fact/food/window (`enrich`) and the price estimate (`quickEstimate`) ask Gemini with `search: false` first, Claude after.
  ~0.15 c per new wine; Google Search 1.4 c a query after 5,000 free/month, cap 1,500/day (plan: worker turns search off near it).
- Worker `/gemini`: per-phone + global $ caps like `/claude` (GEMINI_PRICES), `search:false`, prompt up to 12,000 chars,
  GEMINI_DAILY_CALLS default 5000. **Owner must paste + Deploy the worker** for caps/search flag (scans work with the old one).
- Earlier scan way + the 3-way label test: `archive/label-scan-2026-12/` (README, results, old WineRecognizer). Test: label-compare.yml.
- Wine list: `fix_places.py` no longer leaves Valais, Switzerland on wines whose "Fully" was a description word (283 rows: Mouton,
  Rauzan-Ségla, Caymus, Penfolds…); place comes from the producer's other rows. Fact ids by kind: `f` wine/winery, `p` place,
  `g` grape; the app shows only `f` list facts (`PriceBook.fact`), otherwise Gemini/Claude write one about the wine (prompt: this
  wine or estate first, its appellation only if nothing is known). fix-wines.yml mode `places` / `places-apply`.
- Settings > Privacy row (`PrivacySettingsView`: AI + share label photos); About you keeps iCloud sync + erase.
- Profile picture: camera badge picks, `SquareCropView` (AvatarCrop.swift) crops to a square, tapping the picture opens `PhotoViewer`.
- Scan/tasting: the label photo is a `TappablePhoto` while the wine is looked up (not in blind tastings).
- Atlas grapes: 19 added from scanned wines (Graciano, Grenache Blanc, Bourboulenc, Counoise, Falanghina, Biancolella, Carricante,
  Sagrantino, Rondinella, Hondarrabi Zuri, Bobal, Sumoll, Arinto, Loureiro, Trincadeira, Castelão, Alicante Bouschet, Petite Sirah,
  País), pictures reused from look-alike grapes; aka Garnatxa, Carinyena, Ruländer.

## Free tier + picture search (3 Dec 2026, run 132)
- **Free tier, counted per calendar month** (`AtlasQuota`, Plus.swift; `limit(section)`, month roll in `jero.quotaMonth`,
  `QuotaTick` observable so pills/locks update live; `freeUse(section,id,reason:)` in Gates.swift): 5 cards per atlas section,
  aroma wheel families (`aromas`; the list below shows a family's aromas only once opened), wine colors (`colors`), wine cards
  (`cards`, 5 swipes), label decoder 2 (`labels`), **wine scans 2** (`ScanQuota` in Journal.swift, spent when identify starts).
  Journal is open for free (own cellar); blind tasting is Plus. Food & wine: only Red meat free. QuotaPill uses `.fixedSize()`.
- **Picture search when Gemini is unsure** (`WineRecognizer.geminiDoubtful` / `webMatch`): Gemini no answer, low confidence, or
  none of its producer/name words printed on the label -> Google Vision web detection (worker /vision, 0.35 c, once per scan)
  -> Gemini again with the page titles. Gemini prompt: list picks only when the producer or own name is printed.
- `LabelMatcher.displayName`: a list wine named only by a Burgundy grand cru gets "<name> Grand Cru" (Echezeaux Bizot).
- (3 Dec, later) **Google Lens via SerpApi** (worker `POST /lens`, secret SERPAPI_KEY in Cloudflare + GitHub; caps LENS_DAILY_CALLS 150,
  LENS_DEVICE_DAILY 5): `webMatch` tries Lens first (~1.5 c, free plan 250/month), Vision only if Lens gives nothing. Test:
  tools/lens_test.py + lens-test.yml (`only` input); Lens named the drawn Aufricht label at once. Paywall: product loaded at launch,
  one detent (0.9) from the start. Crop: picture in an overlay so the frame stays put. Not on TestFlight yet (owner: hold).

## Labels, grapes, map texts (3 Dec 2026, not on TestFlight)
- **Non-Latin labels** (Greek, Cyrillic, Georgian, Armenian, CJK…): Vision reads them with an extra `otherScripts` pass; `foreign`
  scans skip CloudWines/the list and go to Gemini. `WineIdentity.labelName` (as printed) + `labelEnglish`; cards show the printed
  name with an italic English line (`printedTitle` / `englishTitle`). `Script.real` drops Latin text misread as look-alike letters.
- **Grapes**: `content/grapes_more.yaml` = 140 reference grapes (`extra: true`: no study/quiz use, level 5, `picture` = look-alike
  image). `GrapeIndex` matches names/aka (+ mojibake repair); 99.4% of list grape names now find a page.
- **Profiles**: `WineProfile.byStyle` estimates from colour/style when no grape is known (`fromStyleOnly` caption).
- **Map texts**: `content/area_info/*.yaml` (`id: {soil?, grapes?, fact}`), 1,266 areas = every map area. Area ids are global
  (Greek `candia` clashes with Italy's Candia dei Colli Apuani, so it has none). library.json +200 KB.
- Widget bottles: `build_widget_data.py bottle_shape` fills the silhouette between full-width rows.
- Appetize: run appetize.yml (Release simulator .app, no secrets) -> artifact Jero-simulator.zip.
- (3 Dec, run 133) Duo fixes: `sessionPane` gives the left half windowWidth/2 (Learn/Practice fill their half, streak pill sits by
  the avatar); `halfPage(right:)` can show a page on the right (How to taste steps, Pairing wines for the chosen dish); panes paint
  porcelain behind the safe areas (no white bars); CollectionView is one column with stamp sheets; full map cards keep clear of the
  closed Duo's rail column (`railColumn` env).
