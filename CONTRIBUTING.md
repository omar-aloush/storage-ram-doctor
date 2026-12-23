# Contributing to Storage & RAM Doctor

Thank you for helping make safe PC & Mac diagnostics better for everyone!

## High-Impact Ways to Contribute

1. **Windows 10/11 live test reports:** Run `scripts/scan_win.ps1` on a real Windows machine and open an issue with any PowerShell 5.1 quirks, OneDrive placeholder edge cases, or WSL2 VHDX / perf-counter differences (redact personal paths!).
2. **New cache rules:** PRs adding safe, well-scoped developer/AI tool caches (with official tool cleanup commands over raw `rm -rf`).
3. **Full item translations:** Expand `AR_ITEMS`-style item localization in `templates/report.html` to Spanish, French, German, Portuguese, Turkish, Russian, Chinese, or Japanese.
4. **macOS edge cases:** Report APFS snapshot, Time Machine, OrbStack/Colima, or TCC quirks across macOS releases.

## Safety Rules for All PRs

- Scanner scripts (`scan_mac.sh`, `scan_win.ps1`) MUST remain **strictly read-only** with **zero external dependencies** (no `python3` on macOS, no `Add-Type`/`python` on Windows).
- Never recommend `sudo purge`, `EmptyStandbyList`, raw `WinSxS` deletion, or deleting cloud placeholders.
- Keep `templates/report.html` 100% offline (no external fonts, CDNs, or telemetry) and maintain the CSP meta header.
- Run CI checks locally before opening a PR (`bash -n scripts/scan_mac.sh`, `xmllint`, JS parse check).
