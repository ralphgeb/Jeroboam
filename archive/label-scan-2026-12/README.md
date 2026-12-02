# Label scanning: the work before Gemini (Dec 2026)

Kept so we can come back to it. On 2 Dec 2026 the owner chose **Gemini 3.5 Flash-Lite** to read new labels in the app.

## What is here
- `WineRecognizer-before-gemini.swift.txt`: the app's scan code just before the switch (build 105).
- `results-3-ways.md`: the full test of 10 label photos, with every field the app shows, for:
  - today's way (Google Vision, then Claude Haiku reading the photo, then one paid web search when unsure);
  - Gemini 4 Hydrogen;
  - Gemini 3.5 Flash-Lite.

## The way before Gemini (still in the code)
Set `WineRecognizer.useGemini = false` to go back to it.
1. The phone's own memory of the label, then the online list of scanned wines (`CloudWines`), then our wine list (`LabelMatcher`).
2. Google Vision (worker `/vision`, 0.35 c) on the photo, but only for a weak list match or an unknown wine, and only within the day's first 15 cents.
3. Claude Haiku: a text call and a photo call side by side, with the Vision evidence, the shortlist and misread hints.
4. `finish`: Vision's pages decide the grapes, otherwise one paid web search (`verifyOnline`). A separate Claude call adds the fun fact and food (`enrich`).

## The test (10 photos, results-3-ways.md)
| | Today's way | Gemini 4 Hydrogen | Gemini 3.5 Flash-Lite |
|---|---|---|---|
| Right wine and vintage | 10/10 | 10/10 | 10/10 |
| Time per wine | 5.1 s | 7.5 s | 2.5 s |
| Cost per wine | 0.63 c | 0.90 c | 0.14 c |

Re-run it: Actions > "Label compare" (`.github/workflows/label-compare.yml`, `tools/label_compare.py`).
- Photos and right answers are in `tools/label_test/` (`truth.json`).
- Input `models` takes a comma-separated list of Gemini model names.
EOF
