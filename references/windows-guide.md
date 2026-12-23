# Windows Deep Storage & System Guide

## 1. Critical Windows Traps

1. **NTFS Junctions & Reparse Points:** Legacy paths like `C:\Users\All Users`, `Documents and Settings`, and `AppData\Local\Application Data` are junctions. Never recurse into reparse points during scanning or cleanup (causes loops, double-counting, or cross-folder deletion).
2. **OneDrive Files On-Demand:** Cloud-only placeholders carry `Offline` / `RECALL_ON_DATA_ACCESS` (`0x00400000`) / `RECALL_ON_OPEN` (`0x00040000`). **Deleting them deletes the file from OneDrive cloud too.** To reclaim local space safely, dehydrate via:
   ```powershell
   attrib +U -P "<path>"
   ```
   (Right-click → **Free up space** in File Explorer.)
3. **`WinSxS` (Component Store):** Hardlinks make `WinSxS` look much larger than the unique space it uses. **Never delete files inside `C:\Windows\WinSxS` manually.**
   - Inspect (Admin only):
     ```powershell
     DISM /Online /Cleanup-Image /AnalyzeComponentStore
     ```
   - Clean **only** if DISM reports `Component Store Cleanup Recommended : Yes`:
     ```powershell
     DISM /Online /Cleanup-Image /StartComponentCleanup
     ```
     *(Do not add `/ResetBase` casually—it removes the ability to uninstall existing Windows updates.)*
4. **`pagefile.sys` & `swapfile.sys`:** OS-managed virtual memory. **Never delete or blindly disable**—disabling pagefile breaks crash dumps and causes hard OOM crashes in memory-heavy apps/games.
5. **`hiberfil.sys`:** Usually 40–75% of RAM size. Controlled only via elevated `powercfg`:
   - Reduced (keeps Fast Startup, disables full Hibernate): `powercfg /h /type reduced`
   - Off (frees full file, disables Fast Startup + Hibernate): `powercfg /h off`
   - *Reversible* via `powercfg /h on`.
6. **`C:\Windows.old`:** Previous Windows build rollback copy (`HIGH_IMPACT`, expires automatically after 10 days). Only remove via **Settings → System → Storage → Temporary files** or `cleanmgr` after confirming the user does not need to roll back.
7. **Localized Paths:** Always resolve via `$env:LOCALAPPDATA`, `$env:APPDATA`, `$env:TEMP`, `$env:USERPROFILE`, `$env:SystemRoot`, `$env:ProgramData`—never hardcode `C:\Users\...`.

## 2. High-Yield Dev Win: WSL2 & Docker VHDX Compaction

`ext4.vhdx` and `docker_data.vhdx` **grow automatically but never shrink** when files are deleted inside Linux or Docker (often trapping **10–100 GB**!).

1. **First delete unneeded files inside WSL/Docker** (e.g., `docker builder prune`, `docker image prune`, `sudo apt clean` inside WSL).
2. **Shut down WSL** (closes running Linux/Docker sessions—confirm with user first!):
   ```powershell
   wsl --shutdown
   ```
3. **Compact the VHDX** (Admin required):
   - Windows Pro/Enterprise (Hyper-V module):
     ```powershell
     Optimize-VHD -Path "<path-to-vhdx>" -Mode Full
     ```
   - Windows Home (built-in `diskpart`):
     ```text
     select vdisk file="<path-to-vhdx>"
     attach vdisk readonly
     compact vdisk
     detach vdisk
     ```
4. **Long-term prevention:** On modern WSL2, enable automatic sparse VHD (`wsl --manage <DistroName> --set-sparse true`) — verify version support first and note Microsoft still flags caveats for certain database workloads.

## 3. Safe Official Cleanup Commands

| Target | Risk Tier | Command / Method | Notes |
| :--- | :--- | :--- | :--- |
| **User Temp (`%TEMP%`)** | `SAFE_AUTO` | Remove files older than 24–72h (skip locked files silently) | In-use files stay untouched |
| **Crash Dumps / WER** | `SAFE_AUTO` | Clear `%LOCALAPPDATA%\CrashDumps` & `ProgramData\Microsoft\Windows\WER\ReportArchive` | Keep recent dumps if actively debugging BSODs |
| **Delivery Optimization** | `SAFE_AUTO` | `Delete-DeliveryOptimizationCache` (Admin) or Settings → Storage | Windows Update peer cache |
| **Windows Update cache** | `REVIEW_REVERSIBLE` | Storage Sense / Disk Cleanup (Admin) | Safer than manually stopping `wuauserv` unless update is stuck |
| **GPU Shader Caches** | `SAFE_AUTO` | Clear NVIDIA `DXCache`/`GLCache`, AMD `DxCache`, `D3DSCache` (apps closed) | Rebuilt automatically; brief stutter first launch |
| **Winget download cache** | `SAFE_AUTO` | Clear `%LOCALAPPDATA%\Packages\Microsoft.DesktopAppInstaller_*\LocalCache` or `%TEMP%\WinGet` | Re-downloads only on reinstall |
| **Scoop / Chocolatey cache** | `SAFE_AUTO` | `scoop cache rm *` / clear `choco` cache | Official cache cleanup |
| **npm / pnpm / yarn / bun** | `SAFE_AUTO` | `npm cache clean --force`, `pnpm store prune`, `yarn cache clean` | Download caches only |
| **pip / uv / conda** | `SAFE_AUTO` | `pip cache purge`, `uv cache clean`, `conda clean --all --dry-run` | Confirm `pip` isn't MS Store stub |
| **NuGet cache** | `SAFE_AUTO` | `dotnet nuget locals http-cache --clear` (prefer over clearing `global-packages` if offline) | Official .NET CLI |
| **Cargo / Go / Gradle / Maven** | `SAFE_AUTO` / `REVIEW` | `go clean -cache`; Cargo registry cache; Gradle/Maven old versions | Gradle/Maven re-download can be slow |
| **Docker build cache / dangling** | `REVIEW_REVERSIBLE` | `docker builder prune` / `docker image prune` | Never add `--volumes` without per-volume approval |
| **Recycle Bin** | `REVIEW_REVERSIBLE` | `Clear-RecycleBin -Confirm:$true` | Irreversible once emptied |
| **Local LLM models** | `HIGH_IMPACT` | `ollama rm <model>`, LM Studio / HuggingFace cache | Multi-GB re-download |
| **Android AVDs** | `HIGH_IMPACT` | Remove unused virtual devices in Android Studio Device Manager | Contains app/emulator state |

## 4. Browser & Electron Cache Subpaths Only

Quit the app completely first (check Edge/Chrome **Startup Boost** and "Continue running background apps"!). Target **only** cache subfolders—never `User Data\Default` root:
- `Cache`, `Cache\Cache_Data`, `Code Cache`, `GPUCache`, `GrShaderCache`, `ShaderCache`, `Service Worker\CacheStorage`

## 5. Startup & Background Hygiene

- **Inspect:** `Win32_StartupCommand`, `HKCU:\Software\Microsoft\Windows\CurrentVersion\Run`, `HKLM:\Software\Microsoft\Windows\CurrentVersion\Run`, Startup folders, non-Microsoft Auto services, logon Scheduled Tasks.
- **Reversible disable:** Prefer **Task Manager → Startup apps** (sets `StartupApproved\Run` cleanly so it's reversible in one toggle!) over deleting registry keys.
- **Browser background apps:** Disable "Startup boost" and "Continue running background extensions and apps when closed" in Edge/Chrome Settings → System.
- **Do NOT blindly disable:** `SysMain` (Superfetch — helps SSD/RAM preloading on modern Windows unless thrashing a dying HDD), `Windows Search` (unless actively spinning CPU/disk), `MsMpEng` (Defender), or corporate MDM/EDR services.

## 6. Windows ExecutionPolicy & Admin Handling

- Default to running unprivileged first; report admin-only probes as `requires_elevation` warnings instead of popping UAC uninvited.
- Invocation uses `-NoProfile -ExecutionPolicy Bypass -File ...`. On Constrained Language Mode / AppLocker corporate machines, report the restriction gracefully and fall back to read-only built-in cmdlets (`Get-PSDrive`, `Get-Process`).
