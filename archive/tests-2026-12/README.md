# One-off tests (archived 4 Dec 2026, after Jero 1.0 was approved)

Label-scan experiments and checks used while tuning scanning before launch. They are not run any more; the workflows were
moved out of `.github/workflows` so they no longer show in Actions. To run one again, move its workflow back and its tool
back into `tools/` (the workflows call `python3 tools/<name>.py`).

- label-compare, label-match, shortlist-test, lens-test, compare-check: scan accuracy tests (Gemini vs Claude, the label
  matcher, the shortlist, Google Lens, Claude vs Gemini online check)
- paid-scans, recent-scans, free-steps: cost and timing reports from the worker
- duo: iPhone Duo simulator experiment (use snapshots.yml instead)
- print_check.py: the fingerprint check (its workflow print-check.yml was deleted before launch)
- wine_fixes_a/b.json, price_fixes_b.json: correction batches already applied
