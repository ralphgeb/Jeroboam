# Next update (owner's list; build only when Ralph says)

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
- Version 1.0.2 (1.0.1 is with App Review).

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
