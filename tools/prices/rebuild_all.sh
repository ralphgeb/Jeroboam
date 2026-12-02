#!/usr/bin/env bash
# The whole wine-list rebuild, in the one order that keeps every fix (the patch steps change the generated files in place, so a rebuild
# that skips one undoes it). Usage: tools/prices/rebuild_all.sh <shop-data dir> <score-pages dir> <folder with the previous csv files>
# Add every new patch step HERE (and to content/prices/README.md), not only to a handoff note.
set -euo pipefail
SD="${1:?shop-data dir}"; SP="${2:?score-pages dir}"; OLD="${3:?folder with the previous wine_prices.csv + wine_details.csv}"
cd "$(dirname "$0")/../.."
python3 tools/prices/shopify_to_sources.py "$SD"                                   # catalogues -> offers (Black Market packs: shops.json "packs")
python3 tools/prices/legacy_details.py content/prices/sources/shopify_shops.csv.gz "$OLD"
python3 tools/prices/merge_prices.py content/prices/wine_prices.csv                 # colours kept apart
python3 tools/prices/enrich_details.py "$SD" "$SP"                                 # details, aromas >= 3 + food (pairings.py), colour guess
python3 tools/prices/fix_places.py                                                 # wrong places (Bordeaux blends from elsewhere, description words)
python3 tools/prices/fix_names.py                                                  # app session, 2 Dec: real houses for wrongly named producers
python3 tools/prices/clean_list.py                                                 # app session, 2 Dec: no-producer wines out, producers tidied, producer_checks.json
python3 tools/prices/build_manual_facts.py                                         # content/wine_facts.yaml -> facts/*.tsv
python3 tools/prices/build_app_wines.py
python3 tools/prices/build_app_prices.py
