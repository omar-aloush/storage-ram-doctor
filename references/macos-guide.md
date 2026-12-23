# macOS Deep Storage & System Guide

## 1. Understanding "System Data" & APFS Free Space

macOS Finder and `df -h` often disagree because of **APFS purgeable space** and **local Time Machine snapshots**.

- **Check real APFS container usage:** `diskutil apfs list`
- **Check local Time Machine snapshots:** `tmutil listlocalsnapshots /`
- **Thin snapshots safely (if numerous/stale, `REVIEW_REVERSIBLE`):**
  ```zsh
  # Example: free up to 20 GB of local snapshots (macOS drops oldest first)
  tmutil thinlocalsnapshots / 21474836480 4
  ```
  *Tradeoff:* Removes local hourly rollback points (does **not** affect external Time Machine backup drives).
- **APFS clone caveat:** `du -sk` respects sparse files (like `Docker.raw`) better than apparent byte size, but can double-count APFS reflink clones (e.g., `pnpm` content-addressable store, Xcode copies, `cp -c`). Always label these `size_basis: "allocated"` and warn when clones may exist.
- **iCloud Drive dataless files:** A file with `SF_DATALESS` (`0x40000000`) or `st_blocks == 0 && st_size > 0` lives in the cloud. Never `rm` it. To reclaim a *downloaded* iCloud file locally without deleting it from iCloud, tell the user to right-click in Finder → **Remove Download**.

## 2. TCC / Full Disk Access Denials

Without Full Disk Access granted to the terminal/agent host, macOS blocks reads of:
- `~/Library/Containers` (some sandboxed apps)
- `~/Library/Mail`, `~/Library/Messages`, `~/Library/Safari`
- `~/Library/Group Containers` (some apps)

**Rule:** Never report blocked paths as `0 B`. Surface them in `warnings[]` with `permission_denied`. Only suggest granting Full Disk Access (System Settings → Privacy & Security → Full Disk Access) if the user explicitly wants those folders scanned—and remind them to revoke it afterward if they prefer minimal permissions.

## 3. Safe Official Cleanup Commands

| Target | Risk Tier | Dry-Run / Inspect | Execute (After Approval) | Notes |
| :--- | :--- | :--- | :--- | :--- |
| **Homebrew cache & old versions** | `SAFE_AUTO` | `brew cleanup --prune=all -n` | `brew cleanup --prune=all` | Keeps currently linked formulae |
| **npm cache** | `SAFE_AUTO` | `du -sh ~/.npm/_cacache` | `npm cache clean --force` | Only removes download cache |
| **pnpm store** | `SAFE_AUTO` | `pnpm store path` | `pnpm store prune` | Removes unreferenced packages only |
| **yarn cache** | `SAFE_AUTO` | `yarn cache dir` | `yarn cache clean` | Regenerates on install |
| **bun cache** | `SAFE_AUTO` | `du -sh ~/.bun/install/cache` | `rm -rf ~/.bun/install/cache/*` | Download cache only |
| **pip cache** | `SAFE_AUTO` | `pip3 cache info` | `pip3 cache purge` | Confirm `pip3` isn't macOS CLT stub |
| **uv cache** | `SAFE_AUTO` | `uv cache dir` | `uv cache clean` | Regenerates on next run |
| **Go build cache** | `SAFE_AUTO` | `go env GOCACHE` | `go clean -cache` | Do **not** run `-modcache` without review |
| **Cargo registry cache** | `SAFE_AUTO` | `du -sh ~/.cargo/registry/cache` | `rm -rf ~/.cargo/registry/cache/*` | Safe; re-downloads as needed |
| **CocoaPods cache** | `SAFE_AUTO` | `pod cache list` | `pod cache clean --all` | Re-downloads pods |
| **Gradle / Maven caches** | `REVIEW_REVERSIBLE` | `du -sh ~/.gradle/caches ~/.m2/repository` | Delete old versions only (or full clear if offline rebuild ok) | Can take minutes to re-download |
| **Playwright / Puppeteer** | `REVIEW_REVERSIBLE` | `du -sh ~/Library/Caches/ms-playwright ~/.cache/puppeteer` | Clear unused browser revisions | Re-download via `npx playwright install` |
| **Xcode DerivedData** | `REVIEW_REVERSIBLE` | `du -sh ~/Library/Developer/Xcode/DerivedData` | Quit Xcode → delete contents | Clean rebuild required on next open |
| **Xcode iOS DeviceSupport** | `REVIEW_REVERSIBLE` | `ls -lh ~/Library/Developer/Xcode/iOS\ DeviceSupport` | Move old iOS version folders to Trash | Re-fetched when device reconnects |
| **Unavailable Simulators** | `REVIEW_REVERSIBLE` | `xcrun simctl list devices unavailable` | `xcrun simctl delete unavailable` | Safe; keeps active runtimes |
| **Simulator runtimes** | `HIGH_IMPACT` | `xcrun simctl runtime list` | `xcrun simctl runtime delete <id>` | Multi-GB re-download per runtime |
| **Docker build cache & dangling** | `REVIEW_REVERSIBLE` | `docker system df` | `docker builder prune` / `docker image prune` | **Never** add `--volumes` without per-volume approval |
| **Docker Desktop disk cap** | `REVIEW_REVERSIBLE` | Check `~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw` | Docker Settings → Resources → Disk image limit | Sparse file: check `du -sh`, not `ls -lh`! |
| **OrbStack / Colima / UTM** | `HIGH_IMPACT` | Check `du -sh` of disk images | Manage inside respective app | Contains active VM/container state |
| **Ollama / LM Studio / HF models** | `HIGH_IMPACT` | `ollama list` / `du -sh ~/.ollama ~/.cache/huggingface` | `ollama rm <model>` | Multi-GB re-download |
| **User logs & crash reports** | `SAFE_AUTO` | `du -sh ~/Library/Logs ~/Library/Logs/DiagnosticReports` | Delete old logs (>14–30 days) | Keep recent logs if debugging crashes |
| **Trash** | `REVIEW_REVERSIBLE` | `du -sh ~/.Trash` | Empty Trash via Finder | Irreversible once emptied |

## 4. Browser & Electron Cache Subpaths Only

Always quit the app gracefully first. Target **only** these subpaths:
- **Chrome:** `~/Library/Caches/Google/Chrome`
- **Brave:** `~/Library/Caches/BraveSoftware/Brave-Browser`
- **Edge:** `~/Library/Caches/Microsoft Edge`
- **Arc:** `~/Library/Caches/company.thebrowser.Browser`
- **VS Code:** `~/Library/Application Support/Code/Cache`, `Code/CachedData`, `Code/CachedExtensionVSIXs`, `Code/GPUCache` (never `User/` settings or extensions!)
- **Slack / Discord / Teams:** Only `Cache`, `Code Cache`, `GPUCache`, `Service Worker/CacheStorage` inside their app support dir—never cookies/auth tokens.
- **Spotify:** `~/Library/Caches/com.spotify.client` (note: offline downloaded music lives in storage cache—flag if huge!).

## 5. Startup / LaunchAgents Hygiene

- User agents: `~/Library/LaunchAgents/*.plist`
- System agents/daemons: `/Library/LaunchAgents`, `/Library/LaunchDaemons` (requires `sudo` — review only, never blindly unload MDM/security/audio drivers)
- Safe disable (reversible): `launchctl bootout gui/$(id -u) "<plist>"` and disable login item in **System Settings → General → Login Items & Extensions** (preferred because macOS persists the choice across reboots).
- **Never** touch `/System/Library/LaunchAgents` or `/System/Library/LaunchDaemons`.

## 6. Orphaned App Leftovers

Cross-reference large folders in `~/Library/Application Support` and `~/Library/Caches` against installed bundles in `/Applications` and `~/Applications`. Always classify as `REVIEW_REVERSIBLE` (`confidence: "low"` or `"medium"`) because CLI tools, browser helpers, plugins, and license managers don't always have an `.app` bundle.
