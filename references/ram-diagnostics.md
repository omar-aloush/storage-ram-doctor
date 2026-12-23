# RAM Diagnostics: Pressure vs. Healthy Caching

## 1. The #1 Rule

**Unused RAM is wasted RAM.** Modern macOS and Windows deliberately fill spare physical memory with file caches (macOS *Cached Files / Inactive*, Windows *Standby*) that are dropped **instantaneously** when an app allocates memory.

Therefore:
- **85% RAM "used" + 0 swap/pageouts + Normal pressure = HEALTHY.** Tell the user clearly *not* to waste time chasing a lower "used" number.
- **70% RAM "used" + growing swap + active paging/compression = REAL BOTTLENECK.** Focus there.

## 2. How to Read Each OS Honestly

### macOS
- **`memory_pressure` free %** — Apple's canonical headroom indicator (`NORMAL` vs `WARN` vs `CRITICAL`).
- **`vm_stat` page size** — **Never assume 4 KB!** Apple Silicon uses **16 KB** pages; Intel uses **4 KB**. Always multiply page counts by the reported page size.
- **`vm.swapusage`** — High swap used (`> 1–2 GB` on 16 GB RAM, or actively growing) paired with high `pageouts` / `Compressor` indicates real RAM pressure.
- **Accurate app footprint** — Use `top -stats pid,command,mem,cpu,state` (`phys_footprint`), which matches Activity Monitor's **Memory** column. Raw `VSZ` is meaningless; raw `RSS` double-counts shared frameworks across Electron/browser helpers.
- **`kernel_task` note:** High CPU or wired memory in `kernel_task` can be **thermal throttling** (dust, blocked vents, hot ambient, heavy external monitor load) or kernel I/O—never suggest killing it.
- **Swap on macOS:** Lives in `/System/Volumes/VM` and grows/shrinks automatically; rebooting resets stale swap only temporarily if the underlying apps/VM caps remain unchanged.

### Windows
- **Available vs. Committed vs. Commit Limit:**
  - `Available MBytes` = Free + Standby (real headroom).
  - `Committed Bytes / Commit Limit > 85%` = approaching virtual memory exhaustion (slowdowns, app crashes, browser tab discards).
- **`Pages/sec`:** Sustained high paging (alongside high disk latency/pagefile use) means active thrashing.
- **Private Working Set (`WorkingSetPrivate`):** Matches Windows Task Manager's Memory column; avoids double-counting shared DLLs across Chrome/Edge/Teams/VS Code workers.
- **`Pool Nonpaged Bytes` (Killer non-generic check!):**
  - Normal: ~200 MB – 600 MB.
  - **`> 1 GB`: Likely kernel/driver memory leak** (historically common with Killer/Realtek network drivers, RGB software, virtual audio drivers, outdated GPU drivers).
  - **`> 2 GB`: Strong leak indicator.** Recommend checking driver updates and using Windows **Poolmon** (WDK) if it grows linearly with uptime—note that restarting is only a temporary fix!
- **`Memory Compression` process:** Healthy Windows kernel feature compressing idle pages in RAM to avoid hitting the SSD pagefile. **Never** disable blindly or call it malware.

## 3. Grouping & Classifying Processes

Always aggregate multi-process apps into one row so the user sees the truth:
- **Browsers:** `Google Chrome Helper*`, `chrome.exe`, `msedge.exe`, `Brave Browser Helper*`, `Arc Helper*`, `firefox.exe`, `WebKit`/`Safari` content procs → sum memory and show process count (e.g., `Google Chrome (24 procs) — 4.8 GB`).
- **Electron / IDEs:** `Code Helper*` / `Code.exe`, `Slack Helper*`, `Discord`, `Teams` (`ms-teams.exe`), `Notion`, `Cursor`, `Electron`.
- **VMs / Containers:** `com.docker.backend`, `Virtualization`, `qemu*`, `OrbStack`, `vmmemWSL` (WSL2!).
- **Local AI runtimes:** `ollama`, `llama-server`, `LM Studio`, `mlx*`.
- **Dev servers / language servers (suspect orphans):** `node`, `python`, `java`, `go`, `ruby`, `tsserver`, `eslint`, `rust-analyzer`, `clangd`, `gradle`, `webpack`, `vite`, `next-server` — especially when **uptime > 24h**, **CPU ≈ 0%**, and **RAM > 300 MB**.

## 4. Persistent Wins (What Actually Survives Reboot)

Rank persistent RAM fixes ahead of temporary process kills:

1. **Cap WSL2 memory (Windows):** Create/edit `%USERPROFILE%\.wslconfig`:
   ```ini
   [wsl2]
   memory=4GB
   autoMemoryReclaim=gradual
   ```
   *(By default WSL2 may claim up to 50% of host RAM and hold cached Linux pages! Choose a cap sized to the user's workload—e.g. 4–8 GB on 16–32 GB machines.)*
2. **Cap Docker Desktop / OrbStack / Colima memory:** Lower memory allocation in app settings (e.g., 2–4 GB for light container dev instead of 8–16 GB).
3. **Unload idle local LLM models:** Ollama keeps models resident briefly (`OLLAMA_KEEP_ALIVE`, default 5m; check `ollama ps` and run `ollama stop <model>` if a multi-GB model is pinned).
4. **Disable unnecessary startup/login apps:** Updaters, chat apps you don't use daily, OEM utilities, game launchers (Steam/Epic/Battle.net/Discord auto-launch), Adobe/Office background helpers.
5. **Browser hygiene:** Enable **Memory Saver** (Chrome/Arc/Brave) or **Sleeping Tabs** (Edge), turn off **Continue running background apps / Startup Boost**, and audit heavy extensions (ad/video/AI extensions often allocate 100–400 MB *per tab*).
6. **Quit duplicate Electron apps:** Running Slack + Teams + Discord + Notion + Spotify desktop apps simultaneously easily consumes 2.5–4.5 GB idle; using one or two as browser tabs/PWAs saves massive RAM permanently.

## 5. Never Recommend

- `sudo purge` (macOS) — evicts useful file cache, temporarily **slows** apps down.
- `EmptyStandbyList` / third-party "RAM booster" apps (Windows) — placebo / micro-stutter generator.
- Disabling `Memory Compression` or `pagefile.sys` (Windows).
- Killing `WindowServer`, `kernel_task`, `dwm`, `svchost`, `MsMpEng`, or any app with unsaved work without graceful-quit approval.
