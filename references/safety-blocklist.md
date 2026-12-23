# Safety Blocklist & Guardrails

Read this before executing **any** approved cleanup, disable, compaction, or process-stop action. These rules override convenience and user shorthand (even `approve all`).

## 1. Never-Touch Paths (Hard Blocklist)

### macOS
- `/`, `/System`, `/System/Volumes/*` (including `/System/Volumes/VM` swapfile/sleepimage), `/bin`, `/sbin`, `/usr` (except user-owned Homebrew tool commands), `/etc`, `/var/db`, `/private/var/vm`
- `$HOME` itself, `~/Desktop`, `~/Documents`, `~/Pictures`, `~/Movies`, `~/Music`
- `~/Library/Keychains`, `~/Library/Mail`, `~/Library/Messages`, `~/Library/Safari` (auth/history/personal), `~/Library/Group Containers` (unless specific cache subpath verified), `~/Library/Preferences`
- `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.kube`, `~/.config/gcloud`, `~/.azure`, `~/.docker/config.json`, any `.env` or secret files
- Active `.git` directories (never prune or delete `.git` contents directly)
- Local database data dirs (`postgres*`, `mysql`, `mariadb`, `mongodb`, `redis`, `*.sqlite*`, `*.db`)
- Browser profile data files: `Cookies`, `Login Data`, `Bookmarks`, `History`, `Web Data`, `Sessions`, `Local Storage`, `IndexedDB`, `Extensions`, `Passwords`
- iCloud Drive root (`~/Library/Mobile Documents`) — never `rm` dataless/cloud placeholders; use Finder → **Remove Download**

### Windows
- `C:\` (or any drive root), `%SystemRoot%` (`C:\Windows`), `%SystemRoot%\System32`, `%SystemRoot%\SysWOW64`
- `%SystemRoot%\WinSxS` — **NEVER delete files manually.** Only inspect/clean via `DISM`.
- `pagefile.sys`, `swapfile.sys` — OS-managed; never delete manually.
- `C:\Program Files`, `C:\Program Files (x86)`, `C:\ProgramData` root (uninstall properly via Settings/Winget instead)
- `%USERPROFILE%` root, `Desktop`, `Documents`, `Pictures`, `Videos`, `Music`, `Favorites`, `Saved Games`
- OneDrive / SharePoint / Dropbox / Google Drive synced folders — **NEVER** `Remove-Item` cloud placeholders (deletes from cloud!). Use `attrib +U -P "<path>"` ("Free up space") instead.
- `%USERPROFILE%\.ssh`, `.gnupg`, `.aws`, `.kube`, `.azure`, `Credential Manager`, `.env`
- NTFS junctions / legacy reparse points (`Documents and Settings`, `AppData\Local\Application Data`, `All Users`, `Local Settings`, `My Documents`)
- Browser profile data files (`Cookies`, `Login Data`, `Bookmarks`, `History`, `Sessions`, `Local Storage`, `IndexedDB`, `Extensions`)
- Registry hives (`HKLM\SYSTEM`, `HKLM\SAM`, `HKLM\SOFTWARE\Microsoft\Windows NT`) — never bulk-clean registry ("registry cleaners" are snake oil)

## 2. Never-Kill / Never-Disable Processes & Agents

### macOS
- **OS-critical:** `kernel_task`, `launchd`, `WindowServer`, `loginwindow`, `Finder`, `Dock`, `SystemUIServer`, `cfprefsd`, `mds`, `mds_stores`, `mdworker*`, `coreaudiod`, `bluetoothd`, `hidd`, `distnoted`, `UserEventAgent`, `notifyd`, `powerd`, `watchdogd`, `sysmond`, `tccd`, `trustd`, `securityd`
- **Security / MDM / Enterprise:** `Jamf`, `jamfDaemon`, `Kandji`, `Falcon`, `CSFalcon`, `SentinelOne`, `SentinelAgent`, `Zscaler`, `ZSATunnel`, `Intune`, `CrowdStrike`, `Little Snitch`, `XProtect`, `MRT`, `osqueryd`, `santa`

### Windows
- **OS-critical:** `System`, `Idle`, `Registry`, `Memory Compression`, `smss`, `csrss`, `wininit`, `winlogon`, `services`, `lsass`, `svchost`, `dwm`, `explorer`, `fontdrvhost`, `sihost`, `taskhostw`, `SearchHost`, `StartMenuExperienceHost`, `WmiPrvSE`, `spoolsv`
- **Security / MDM / Enterprise:** `MsMpEng`, `NisSrv`, `SecurityHealthService`, `MsSense`, `CSFalconService`, `SentinelAgent`, `ZSATunnel`, `IntuneManagementExtension`, `CbDefense`, `CylanceSvc`, `tanium`, `sysmon`

## 3. Pre-Mutation Verification Checklist

Before executing **any** approved command:
1. **Canonicalize** the path (`realpath` / `[System.IO.Path]::GetFullPath`). Verify it is non-empty, not a root dir, and stays strictly inside the approved cache/target directory.
2. **Reparse / symlink check:** Confirm neither the target nor an intermediate parent being deleted is a symlink or NTFS junction pointing elsewhere.
3. **Cloud placeholder check:** Confirm the item is not `SF_DATALESS` (macOS) or `Offline` / `RECALL_ON_DATA_ACCESS` (Windows).
4. **Running-app lock check:** If `requires_app_quit` is non-empty, prompt to quit gracefully first. Never force-kill editors, browsers, Office, or database servers without explicit approval.
5. **Trash first for user files:** Large Downloads or user-placed files go to Trash (`~/.Trash` / Finder AppleScript) or Windows Recycle Bin (`Microsoft.VisualBasic.FileIO.FileSystem::DeleteFile(..., 'SendToRecycleBin')`), never `rm -rf` or `Remove-Item -Force`.
6. **Never expand wildcards unsafely:** Quote all paths; handle spaces, apostrophes, and Unicode/RTL characters without word-splitting.
7. **Database & volume guard:** Never run `docker system prune --volumes` or `docker volume prune` unless the user individually names the volume after confirming no data is needed.
8. **Git guard:** Before removing stale `node_modules`/`target/`/`.venv/`, verify the project directory is not the active workspace and warn if modified recently (<30 days). Never delete uncommitted source files.
