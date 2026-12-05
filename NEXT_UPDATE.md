# Next update (owner's list; build only when Ralph says)

## Wine card: map or place card
- Scanned wine from a country with NO map: instead of the map tile on the wine card (WineGlance region map), show a card with
  the country (flag) and the place (region / appellation as scanned).
- Scanned wine from an area that only has one of the hidden maps (Resources/Maps extras from content/extra/*.yaml, the
  TestFlight-only "More maps"): show that map, framed on the area (`ContentStore.regionMatching` already finds extras).

## Done on main, not shipped yet (5 Dec)
- End of a tasting of a cellar bottle: "Move to tastings" / "Keep in cellar"; the tasting keeps a copy (`JournalEntry.cellarCopy`)
  and its page has "Move back to cellar" at the top.
- "See all previously scanned wines" sits right under "Open your cellar" (at the bottom only when the cellar list isn't shown).
- Map explorer: grapes are raised chips with a chevron that open the grape page (area card + about card).
