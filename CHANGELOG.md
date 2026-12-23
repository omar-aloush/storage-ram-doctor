# Changelog

## [1.5.0] - 2026-12-23
### Added
- `--compare PREV_JSON` (macOS) and `-CompareJson PREV_JSON` (Windows) for verified **Before → After Cleanup Receipts** inside `report.html`.
- Full Arabic (`ar`) RTL item title, impact note, and leave-alone card localization with isolated LTR number formatting.
- Promo video (`assets/demo.mp4`), looping README GIF (`assets/demo.gif`), hero banner, Before/After visual, and GitHub Actions CI (including Windows PowerShell AST validation).
- `examples/demo-snapshot.json` sanitized showcase dataset.

## [1.0.0] - 2026-12-23
### Added
- Initial cross-platform release with zero-dependency read-only scanners (`scan_mac.sh`, `scan_win.ps1`).
- Honest RAM diagnostics: `phys_footprint` / `WorkingSetPrivate` grouped app totals, swap/pagefile pressure, and Windows `PoolNonpagedBytes` kernel/driver leak detection.
- 4-tier safety model (`SAFE_AUTO`, `REVIEW_REVERSIBLE`, `HIGH_IMPACT`, `NEVER_TOUCH`) and 5 progressive reference guides.
- Offline, CSP-locked interactive HTML report with 10 languages, Arabic RTL support, dark/light themes, custom logo, and `--open`/`-Open` auto-launch.
