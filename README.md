<div align="center">

<img src="assets/hero-banner.svg" alt="Storage & RAM Doctor — Safe disk & real RAM diagnostics for macOS and Windows" width="100%" />

<br />

[![CI](https://img.shields.io/github/actions/workflow/status/omar-aloush/storage-ram-doctor/ci.yml?style=for-the-badge&label=CI&color=10B981)](https://github.com/omar-aloush/storage-ram-doctor/actions/workflows/ci.yml)
[![Stars](https://img.shields.io/github/stars/omar-aloush/storage-ram-doctor?style=for-the-badge&color=FBBF24)](https://github.com/omar-aloush/storage-ram-doctor/stargazers)
[![Zero Deps](https://img.shields.io/badge/Dependencies-Zero-4F46E5?style=for-the-badge)](scripts/)
[![Platforms](https://img.shields.io/badge/OS-macOS%20%7C%20Windows-0D9488?style=for-the-badge)](#platform-coverage)
[![License: MIT](https://img.shields.io/badge/License-MIT-64748B?style=for-the-badge)](LICENSE)

<br />

### Stop trusting risky `rm -rf` advice and fake RAM boosters.
One read-only Agent Skill for **macOS & Windows** that finds real storage bloat, exposes hidden swap pressure and kernel driver leaks, renders an **offline interactive HTML report in 10 languages (including Arabic RTL)**, and verifies every win with a **Before → After receipt**.

**Works with:** `Claude Code` · `Antigravity` · `Cursor` · `OpenAI Codex` · `Windsurf` · `OpenCode`

[Quick Install](#-quick-install) · [See It In Action](#-see-it-in-action) · [Screenshots](#-real-screenshots) · [Safety Model](#-safety-model) · [Marketing Plan](MARKETING_PLAN.md)

</div>

---

## ⚡ Quick Install

```bash
npx skills add omar-aloush/storage-ram-doctor
```

<details>
<summary>Other install options (Antigravity plugin, manual, standalone CLI test)</summary>

- **Antigravity Plugin / Global Skill:** copy this folder into `~/.gemini/config/skills/storage-ram-doctor/` (macOS/Linux) or `%USERPROFILE%\.gemini\config\skills\storage-ram-doctor\` (Windows).
- **Project-local:** copy into `.agents/skills/storage-ram-doctor/`, `.claude/skills/storage-ram-doctor/`, or `.cursor/skills/storage-ram-doctor/`.
- **Manual read-only test (macOS):**
  ```zsh
  OUT_DIR="$(mktemp -d -t storage-ram-doctor)"
  bash scripts/scan_mac.sh --out-json "$OUT_DIR/scan.json" --out-html "$OUT_DIR/report.html" --lang auto --open
  ```
- **Manual read-only test (Windows PowerShell 5.1+):**
  ```powershell
  $outDir = Join-Path $env:TEMP "storage-ram-doctor-test"
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\scan_win.ps1 -OutJson "$outDir\scan.json" -OutHtml "$outDir\report.html" -Lang auto -Open
  ```

</details>

---

## 🎬 See It In Action

<div align="center">

<img src="assets/demo.gif" alt="Storage & RAM Doctor live promo demo" width="880" />

<sub>15-second 1080p animated demo with sound: <a href="assets/demo.mp4"><strong>assets/demo.mp4</strong></a></sub>

<br /><br />

<img src="assets/before-after.svg" alt="Generic AI cleanup advice vs Storage & RAM Doctor" width="100%" />

</div>

---

## 📸 Real Screenshots

Rendered directly from [`examples/demo-snapshot.json`](examples/demo-snapshot.json) (sanitized real-world Mac run: **+13.3 GiB freed, 272,449 cache files pruned, open Brave Browser safely skipped**).

<table>
<tr>
<td width="33%" align="center">
  <img src="assets/screenshot-dark.png" alt="Dark mode Before to After Cleanup Receipt" width="100%" /><br/>
  <sub><strong>Dark Mode</strong> · Verified Before → After Receipt</sub>
</td>
<td width="33%" align="center">
  <img src="assets/screenshot-light.png" alt="Light mode overview" width="100%" /><br/>
  <sub><strong>Light Mode</strong> · Plain-English Health Overview</sub>
</td>
<td width="33%" align="center">
  <img src="assets/screenshot-ar.png" alt="Native Arabic RTL report" width="100%" /><br/>
  <sub><strong>العربية (Full RTL)</strong> · Native Localized Report</sub>
</td>
</tr>
</table>

---

## ✨ Why It Beats Generic Cleanup Tools & Skills

| Superpower | What It Does |
| :--- | :--- |
| **Zero Dependencies, Zero Popups** | Native `bash` + `perl` + built-in `osascript -l JavaScript` on macOS (avoids `/usr/bin/python3` Xcode CLT popups) and pure **PowerShell 5.1+** on Windows (no `Add-Type` AV alerts, no MS Store `python` stub). |
| **Honest RAM Diagnostics** | Separates healthy OS file/standby cache from **real swap thrashing, compressed memory, grouped app footprints** (`phys_footprint` / `WorkingSetPrivate`), **Windows `PoolNonpagedBytes` driver leaks**, and persistent startup / `.wslconfig` caps. |
| **Read-Only + 4-Tier Safety Gate** | Never deletes or kills anything during audit. Separates `SAFE_AUTO`, `REVIEW_REVERSIBLE`, `HIGH_IMPACT`, and `NEVER_TOUCH` — and prefers official tool cleaners (`brew cleanup`, `pnpm store prune`, `xcrun simctl`, `DISM`, OneDrive `attrib +U -P`). |
| **10 Languages + Arabic RTL** | Matches the user's language automatically (`en`, `ar`, `es`, `fr`, `de`, `pt`, `tr`, `ru`, `zh`, `ja`) with full mirrored Arabic RTL layout and a live switcher dropdown. |
| **Offline Interactive HTML Report** | Single-file, CSP-locked, zero CDNs, zero telemetry. Opens automatically (`--open` / `-Open`) with checkboxes, category bars, expandable command details, and copyable approval IDs. |
| **Verified Before → After Receipt** | Re-run with `--compare prev.json` / `-CompareJson prev.json` to prove exact disk GB freed, swap delta, available RAM delta, and resolved items. |

---

## 🛡️ Safety Model

- **Hard blocklist:** Never touches `/System`, `WinSxS` raw files, `pagefile.sys`, `swapfile.sys`, personal Documents/Desktop/Pictures, `.ssh`/`.gnupg`/`.env`, browser cookies/passwords/sessions, or Docker DB volumes.
- **Cloud placeholder guard:** Detects iCloud `SF_DATALESS` and Windows OneDrive `Offline`/`RECALL_ON_DATA_ACCESS` files so you never accidentally delete files from the cloud.
- **Running-app protection:** Skips caches of open browsers/apps (e.g., leaves Brave untouched while open) instead of crashing active tabs.
- **Anti-placebo guarantee:** Never recommends `sudo purge`, `EmptyStandbyList`, registry cleaners, or disabling Windows Defender / MDM agents.

See [`references/safety-blocklist.md`](references/safety-blocklist.md) for the complete guardrail specification.

---

## Platform Coverage

- **macOS:** Live-tested on Apple Silicon (APFS purgeable space, Time Machine local snapshots, TCC permission warnings, Homebrew, npm/pnpm/yarn/bun/pip/uv/CocoaPods/Gradle/Cargo/Go, Xcode DerivedData & Simulators, Colima/OrbStack/Docker, Ollama/LM Studio/HF, LaunchAgents).
- **Windows 10/11:** AST-validated in GitHub Actions CI (`windows-latest`), designed for localized paths, NTFS junction loop safety, OneDrive dehydration, optional elevated `DISM /AnalyzeComponentStore`, `hiberfil.sys`, **WSL2/Docker VHDX compaction**, `.wslconfig` memory caps, and `PoolNonpagedBytes` driver-leak detection. **Looking for Windows live-test reports — see [`CONTRIBUTING.md`](CONTRIBUTING.md)!**

---

## Contributing & License

Contributions (especially Windows 10/11 live reports and additional language packs) are warmly welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).
Released under the [MIT License](LICENSE).

<div align="center">
<sub>If Storage &amp; RAM Doctor saved your disk or caught a hidden RAM leak, consider giving it a ⭐ on GitHub!</sub>
</div>
