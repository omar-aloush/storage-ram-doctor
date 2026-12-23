---
name: storage-ram-doctor
description: >-
  Cross-platform (macOS and Windows) read-only storage and RAM diagnostic doctor
  that detects real disk bloat, APFS/Time Machine snapshots, WSL2/Docker VHDX
  growth, dev/AI caches, memory pressure, swap thrashing, kernel/driver leaks,
  and persistent startup RAM hogs. Produces a tiered, non-destructive,
  reversible action plan (plus an optional offline interactive HTML report) and
  never runs deletions or kills processes without explicit per-item approval.
  Use when the user asks to free disk space, analyze storage/"System Data",
  diagnose high RAM usage or sluggishness, inspect startup/background bloat, or
  safely optimize a Mac or Windows PC.
---

# Storage & RAM Doctor

A safety-first, OS-aware diagnostic and cleanup planner for **macOS** and **Windows**. It combines persistent **storage** analysis with honest **RAM/memory-pressure** diagnostics in one read-only pass, then delivers a prioritized, reversible action plan grounded in measured data—never generic guesswork.

## Core Principles

1. **Read-only first.** Never delete files, prune caches, disable startup items, modify configs, or terminate processes during the audit phase.
2. **Honest about RAM.** High "RAM Used" alone is healthy (both OSes fill free RAM with reusable file/standby cache). Diagnose **pressure, swap/pagefile thrashing, compressed memory, kernel non-paged pool leaks, grouped app footprints, and persistent startup/VM limits**—never recommend `sudo purge` or RAM-booster utilities.
3. **Prefer official tool cleaners** over raw path deletion (`brew cleanup`, `xcrun simctl`, `npm cache clean`, `pip cache purge`, `docker builder prune`, `DISM`, OneDrive `attrib +U -P`).
4. **Zero-dependency native scanning.** Use the bundled scripts (no Python, Node, `jq`, or Homebrew required—avoids macOS Xcode CLT and Windows Microsoft Store stub popups).
5. **Privacy discipline.** Never list or read personal documents/secrets. Aggregate home directories by category; expose individual paths only for matched caches, known dev/VM artifacts, or large (>500 MB) files in Downloads/temp candidates.
6. **Match the user's language.** Always write your response in the exact same language the user used (e.g., Arabic, Spanish, French, German, Turkish, Chinese, Japanese, English), and pass `--lang <code>` / `-Lang <code>` (ISO 639-1, e.g., `ar`, `en`, `es`, `fr`) to the scanner so the interactive HTML report opens in the user's language (including automatic RTL mirroring for Arabic).
7. **Verify before & after.** Re-measure free disk, swap, and pressure after approved actions. Separate **one-time relief** from **persistent wins**.

## Workflow

### Step 1: Detect OS & Run Read-Only Audit

Save scan artifacts to a temporary directory (do not pollute the user's repo or home directory). Determine the user's ISO 639-1 language code (`<LANG_CODE>`, e.g., `en`, `ar`, `es`, `fr`, `de`, `pt`, `tr`, `ru`, `zh`, `ja`, or `auto` if unclear). Run **only** the read-only scanner for the detected OS—passing `--open` / `-Open` by default so the visual HTML report opens automatically for the user:

- **macOS:**
  ```zsh
  OUT_DIR="$(mktemp -d -t storage-ram-doctor)"
  bash "<SKILL_DIR>/scripts/scan_mac.sh" \
    --out-json "$OUT_DIR/scan.json" \
    --out-html "$OUT_DIR/report.html" \
    --template "<SKILL_DIR>/templates/report.html" \
    --lang "<LANG_CODE>" \
    --open
  ```
- **Windows (PowerShell 5.1+):**
  ```powershell
  $outDir = Join-Path $env:TEMP ("storage-ram-doctor-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
  New-Item -ItemType Directory -Path $outDir -Force | Out-Null
  powershell -NoProfile -ExecutionPolicy Bypass -File "<SKILL_DIR>\scripts\scan_win.ps1" `
    -OutJson "$outDir\scan.json" `
    -OutHtml "$outDir\report.html" `
    -TemplatePath "<SKILL_DIR>\templates\report.html" `
    -Lang "<LANG_CODE>" `
    -Open
  ```
  *(Pass `-IncludeSlowAdmin` only if the user explicitly wants elevated checks like `DISM /AnalyzeComponentStore`.)*

If a script cannot run (e.g., locked-down corporate ExecutionPolicy), fall back to the read-only inspection commands in the matching OS guide—never invent numbers.

### Step 2: Load Only Relevant References

Read only what the snapshot calls for:
- Always read [safety-blocklist.md](./references/safety-blocklist.md) before proposing any cleanup command.
- On macOS, read [macos-guide.md](./references/macos-guide.md).
- On Windows, read [windows-guide.md](./references/windows-guide.md).
- If `ram.pressure_level` is `WARN`/`CRITICAL`, swap/pagefile is active, `nonpaged_pool_bytes` is elevated, or the user asked about slowness/RAM, read [ram-diagnostics.md](./references/ram-diagnostics.md).
- For field meanings or report customization, see [json-schema.md](./references/json-schema.md).

### Step 3: Present the 5-Part Diagnostic Plan

Read `$OUT_DIR/scan.json` and respond using this exact structure:

1. **System Verdict Banner** — OS, disk total/used/free (with APFS purgeable/snapshot note on macOS), RAM total/pressure/swap, and verdict (`HEALTHY` | `STORAGE_TIGHT` | `MEMORY_PRESSURED` | `BOTH_CRITICAL`). Call out any partial-scan warnings (e.g., macOS TCC/Full Disk Access or Windows non-admin limits).
2. **Where It's Actually Going** — Compact tables for:
   - **Storage Top Offenders** (size, size basis, category)
   - **RAM Top Offenders** (grouped by app family—never 40 raw helper rows)
   - **Startup / Background Agents & VM Caps** (`.wslconfig`, Docker, LaunchAgents, Run keys)
3. **Prioritized Action Plan (Ordered by Impact ÷ Risk)** — Every actionable item gets its ID (`S1`, `Y1`, `H1`, `R1`, `ST1`), Risk Tier, Size/RAM impact, Reversible (`Yes`/`No`), Tradeoff/Side Effect (e.g., "re-downloads on next build", "won't sign you out", "breaks Hibernate"), Persistence (`one-time` vs. `persistent`), and Exact Command.
4. **Leave This Alone** — Explicitly explain 2–3 large or scary-looking items that are healthy or OS-managed (e.g., cached/standby RAM, `kernel_task`, `Memory Compression`, `WinSxS` raw files, `pagefile.sys`, cloud placeholders).
5. **Approval & Report Link** — Link to the generated offline interactive `report.html` (zero external network calls, checkboxes to select items and copy commands) and tell the user they can approve selectively by ID (e.g., `approve S1, S2, Y1` or `approve safe`).

### Step 4: Safety Tiers (Strict Gate)

| Tier | Meaning | Execution Rule |
| :--- | :--- | :--- |
| `SAFE_AUTO` | Regenerable caches, old logs, crash dumps, shader caches, download caches | Group-approvable (`approve safe`) once user explicitly confirms |
| `REVIEW_REVERSIBLE` | DerivedData, simulators, Docker build cache/dangling images, VHDX compaction, stale project deps (>30d), Trash/Recycle Bin, large old Downloads, startup disables, OneDrive dehydration, snapshot thinning, `hiberfil.sys` | Per-item confirmation; Trash / disable / dehydrate before delete |
| `HIGH_IMPACT` | Docker volumes (databases!), local LLM models, VM disks, chat media caches, `Windows.old`, app uninstalls, browser profiles | Individual confirmation with explicit warning of loss/re-download cost |
| `NEVER_TOUCH` | OS roots, `WinSxS` raw files, SIP paths, `pagefile.sys`/`swapfile.sys`, Documents/Desktop/Pictures, `.ssh`/`.gnupg`/keychain/`.env`, browser cookies/passwords/sessions, active Git repos, DB data dirs, cloud-placeholder unlinks, critical OS & security/MDM processes | **Refuse to delete or kill**, even if asked casually—explain the risk and any safe OS-native alternative |

### Step 5: Execute Approved Items (Only After Explicit User Approval)

Before running **any** approved mutation:
1. Re-verify every target path against [safety-blocklist.md](./references/safety-blocklist.md) (canonical resolved path, not empty, not `/`, `$HOME`, or drive root, not a symlink/junction escaping scope, not a cloud placeholder).
2. Check if target apps are currently running (`requires_app_quit`). Ask to quit gracefully first (`osascript ... quit` / `.CloseMainWindow()`)—never force-kill apps with unsaved work.
3. Run dry-run preview where supported (`brew cleanup -n`, `xcrun simctl`, listing counts/MB). Never use `docker system prune --volumes` or raw `rm -rf` on user data folders.
4. For user files (e.g., large old Downloads), move to **Trash / Recycle Bin** instead of permanent deletion.
5. Re-run the scanner with `--compare "$OUT_DIR/scan.json"` (macOS) or `-CompareJson "$outDir\scan.json"` (Windows) and `--open` / `-Open` (save as `scan_after.json` / `report_after.html`) so the HTML report displays a **Before → After Cleanup Receipt**, and summarize:
   - Disk freed now (note APFS delayed reclamation if free space hasn't jumped immediately)
   - Live RAM freed now (if idle dev processes were closed)
   - Persistent savings expected after next reboot (startup items, VM caps)
   - Skipped/failed items and why

## Anti-Patterns (Never Do)

- Never run `sudo purge` (macOS) or `EmptyStandbyList` / "RAM cleaner" scripts (Windows).
- Never delete `WinSxS`, `pagefile.sys`, `swapfile.sys`, `/System`, or `~/Library/Containers` blindly.
- Never `rm` / `Remove-Item` iCloud or OneDrive cloud placeholders (deletes from cloud!).
- Never clear browser `Cookies`, `Login Data`, `Bookmarks`, `History`, `Sessions`, `Local Storage`, `IndexedDB`, or `Extensions`.
- Never disable Windows Defender, `SysMain` (Superfetch) blindly, CrowdStrike, SentinelOne, Jamf, Kandji, Intune, or Zscaler.
- Never run `python3` on macOS or `python` on Windows inside automation without verifying it is a real install (not an OS stub).
