#!/usr/bin/env bash
# Storage & RAM Doctor — Read-only macOS Scanner (zero external dependencies)
# Uses only base macOS utilities (df, diskutil, du, vm_stat, memory_pressure,
# sysctl, top, ps, tmutil, stat, find, perl, osascript JXA).
# NEVER calls /usr/bin/python3 (avoids triggering Xcode CLT install prompt).
# Contains ZERO deletion, kill, or system-modification commands.

set -u
export LC_ALL=C

OUT_JSON=""
OUT_HTML=""
TEMPLATE_PATH=""
LARGE_MB=500
STALE_DAYS=30
MAX_DEPTH_PROJECTS=4
DU_TIMEOUT_SEC=15
LANG_CODE="auto"
AUTO_OPEN="false"
COMPARE_JSON=""

usage() {
  cat <<'EOF'
Usage: scan_mac.sh [--out-json PATH] [--out-html PATH] [--template PATH] [--lang CODE] [--compare PREV_JSON] [--open] [--large-mb N] [--stale-days N] [--du-timeout N]
Read-only macOS storage & RAM diagnostic snapshot generator (JSON schema v1.0).
If --out-json is omitted, JSON is written to stdout.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out-json) OUT_JSON="${2:-}"; shift 2 ;;
    --out-html) OUT_HTML="${2:-}"; shift 2 ;;
    --template) TEMPLATE_PATH="${2:-}"; shift 2 ;;
    --lang) LANG_CODE="${2:-auto}"; shift 2 ;;
    --compare) COMPARE_JSON="${2:-}"; shift 2 ;;
    --open) AUTO_OPEN="true"; shift 1 ;;
    --large-mb) LARGE_MB="${2:-500}"; shift 2 ;;
    --stale-days) STALE_DAYS="${2:-30}"; shift 2 ;;
    --du-timeout) DU_TIMEOUT_SEC="${2:-15}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# Auto-detect language from macOS locale when --lang auto
if [[ "$LANG_CODE" == "auto" ]]; then
  RAW_LANG="${LC_ALL:-${LANG:-}}"
  if [[ -z "$RAW_LANG" || "$RAW_LANG" == "C" || "$RAW_LANG" == "POSIX" ]]; then
    RAW_LANG=$(defaults read -g AppleLanguages 2>/dev/null | sed -nE 's/.*"([a-zA-Z]{2})([-_][^"]*)?".*/\1/p' | head -n1 || echo "en")
  fi
  LANG_CODE=$(printf '%s' "$RAW_LANG" | tr '[:upper:]' '[:lower:]' | sed -E 's/[-_.].*$//')
  [[ -z "$LANG_CODE" || "$LANG_CODE" == "c" || "$LANG_CODE" == "posix" ]] && LANG_CODE="en"
fi

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: scan_mac.sh only runs on macOS (Darwin)." >&2
  exit 1
fi

START_MS=$(perl -MTime::HiRes=time -e 'printf "%d", time()*1000' 2>/dev/null || echo 0)
STAGE=$(mktemp -d -t srd_scan.XXXXXX)
cleanup_stage() {
  # Only removes this invocation's private temporary staging directory.
  [[ -n "${STAGE:-}" && -d "$STAGE" && "$STAGE" == *srd_scan.* ]] && rm -rf "$STAGE"
}
trap cleanup_stage EXIT

touch "$STAGE/volumes.tsv" "$STAGE/findings.tsv" "$STAGE/home_dirs.tsv" \
      "$STAGE/large_files.tsv" "$STAGE/stale_deps.tsv" "$STAGE/warnings.tsv" \
      "$STAGE/snapshots.txt" "$STAGE/startup.tsv" "$STAGE/vm_configs.tsv" \
      "$STAGE/top_mem.tsv" "$STAGE/ps_list.tsv"

# Strip $HOME prefix for cleaner display (keep real path in separate col if needed)
home_display() {
  local p="$1"
  if [[ "$p" == "$HOME" ]]; then
    echo "~"
  elif [[ "$p" == "$HOME/"* ]]; then
    echo "~/${p#$HOME/}"
  else
    echo "$p"
  fi
}

# Sanitize tabs/newlines for safe TSV emission
tsv_clean() {
  printf '%s' "$1" | tr '\t\r\n' '   '
}

add_warning() {
  local code="$1" scope="$2" msg="$3"
  printf '%s\t%s\t%s\n' "$(tsv_clean "$code")" "$(tsv_clean "$(home_display "$scope")")" "$(tsv_clean "$msg")" >> "$STAGE/warnings.tsv"
}

# Check if a path is unreadable (macOS TCC / permission denied) vs missing
# Returns: 0 = ok readable, 1 = missing, 2 = permission denied
check_access() {
  local p="$1"
  if [[ ! -e "$p" ]]; then
    return 1
  fi
  if [[ -d "$p" ]]; then
    if ! ls "$p" >/dev/null 2>&1; then
      return 2
    fi
  elif [[ ! -r "$p" ]]; then
    return 2
  fi
  return 0
}

# Compute allocated KB via du -sk with strict per-probe timeout (via base Perl; no GNU timeout needed)
du_bytes() {
  local p="$1"
  local tmo="${2:-$DU_TIMEOUT_SEC}"
  local err_file="$STAGE/du_err.tmp"
  : > "$err_file"
  local kb
  kb=$(perl -e '
    my ($t, @cmd) = @ARGV;
    my $pid = fork();
    if (!defined $pid) { exit 2; }
    if ($pid == 0) { exec @cmd; exit 127; }
    local $SIG{ALRM} = sub {
      kill "TERM", $pid;
      select(undef, undef, undef, 0.2);
      kill "KILL", $pid;
      waitpid($pid, 0);
      print STDERR "SRD_TIMEOUT\n";
      exit 124;
    };
    alarm $t;
    waitpid($pid, 0);
    my $status = $?;
    alarm 0;
    exit(($status >> 8) || ($status & 127));
  ' "$tmo" du -sk "$p" 2>"$err_file" | awk 'NR==1{print $1}')
  if grep -q "SRD_TIMEOUT" "$err_file" 2>/dev/null; then
    add_warning "timeout" "$p" "Timed out after ${tmo}s (very large or dense folder); skipped to keep scan fast."
    echo ""
    return 0
  fi
  if grep -qiE "Operation not permitted|Permission denied" "$err_file" 2>/dev/null; then
    add_warning "permission_denied" "$p" "macOS TCC / permissions blocked full measurement of this folder."
  fi
  if [[ -n "${kb:-}" && "$kb" =~ ^[0-9]+$ ]]; then
    echo $((kb * 1024))
  else
    echo ""
  fi
}

# Check single file for iCloud dataless flag (SF_DATALESS = 0x40000000) or 0 blocks w/ size>0
is_dataless_file() {
  local f="$1"
  perl -e '
    my $f = shift;
    my @st = lstat($f);
    exit 1 unless @st;
    my $size = $st[7];
    my $blocks = $st[12];
    if ($size > 0 && $blocks == 0) { exit 0; }
    exit 1;
  ' "$f" 2>/dev/null && return 0
  # Check BSD SF_DATALESS flag via stat -f %f
  local flags
  flags=$(stat -f '%f' "$f" 2>/dev/null || echo 0)
  if [[ "$flags" =~ ^[0-9]+$ ]] && (( (flags & 0x40000000) != 0 )); then
    return 0
  fi
  return 1
}

FINDING_SEQ=0
add_finding() {
  local path="$1" category="$2" title="$3" tier="$4" reversible="$5" \
        impact_note="$6" official_cmd="$7" exec_cmd="$8" req_quit="$9" \
        confidence="${10}" persistence="${11}" min_bytes="${12:-52428800}" note="${13:-}"
  check_access "$path"
  local rc=$?
  if [[ $rc -eq 1 ]]; then
    return 0
  elif [[ $rc -eq 2 ]]; then
    add_warning "permission_denied" "$path" "Skipped (macOS TCC / Full Disk Access or permission denied)."
    return 0
  fi
  local bytes
  bytes=$(du_bytes "$path")
  if [[ -z "$bytes" || "$bytes" -lt "$min_bytes" ]]; then
    return 0
  fi
  FINDING_SEQ=$((FINDING_SEQ + 1))
  local prefix="Y"
  case "$tier" in
    SAFE_AUTO) prefix="S" ;;
    REVIEW_REVERSIBLE) prefix="Y" ;;
    HIGH_IMPACT) prefix="H" ;;
    NEVER_TOUCH) prefix="N" ;;
  esac
  local id="${prefix}${FINDING_SEQ}"
  local cloud="false"
  if [[ -f "$path" ]] && is_dataless_file "$path"; then
    cloud="true"
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$id" "$(tsv_clean "$category")" "$(tsv_clean "$title")" "$(tsv_clean "$(home_display "$path")")" \
    "$bytes" "allocated" "$tier" "$reversible" "$(tsv_clean "$impact_note")" \
    "$(tsv_clean "$official_cmd")" "$(tsv_clean "$exec_cmd")" "$(tsv_clean "$req_quit")" \
    "$confidence" "$(tsv_clean "$persistence|$cloud|$note")" >> "$STAGE/findings.tsv"
}

# 1. OS metadata
OS_NAME="macOS"
OS_VER=$(sw_vers -productVersion 2>/dev/null || echo "unknown")
OS_ARCH=$(uname -m 2>/dev/null || echo "unknown")
IS_ELEVATED="false"
[[ "$(id -u)" -eq 0 ]] && IS_ELEVATED="true"
BOOT_SEC=$(sysctl -n kern.boottime 2>/dev/null | perl -ne 'print $1 if /\bsec\s*=\s*(\d+)/')
NOW_SEC=$(date +%s)
UPTIME_SEC=0
if [[ -n "${BOOT_SEC:-}" && "$BOOT_SEC" =~ ^[0-9]+$ ]]; then
  UPTIME_SEC=$((NOW_SEC - BOOT_SEC))
fi

# 2. Storage volumes (df -k + diskutil apfs list for purgeable space)
APFS_OUT=$(diskutil apfs list 2>/dev/null || true)
BOOT_PURGEABLE=""
# Extract Container Free / Purgeable from boot container if present
if [[ -n "$APFS_OUT" ]]; then
  BOOT_TOTAL_APFS=$(printf '%s\n' "$APFS_OUT" | awk '/Capacity Ceiling:/{print $4; exit}' | tr -d '()' || true)
  BOOT_NOTALLOC_APFS=$(printf '%s\n' "$APFS_OUT" | awk '/Capacity Not Allocated:/{print $4; exit}' | tr -d '()' || true)
  BOOT_DF_AVAIL_KB=$(df -k /System/Volumes/Data 2>/dev/null | awk 'NR==2{print $4}')
  if [[ -z "${BOOT_DF_AVAIL_KB:-}" ]]; then
    BOOT_DF_AVAIL_KB=$(df -k / 2>/dev/null | awk 'NR==2{print $4}')
  fi
fi

# Collect Finder/NSURL purgeable estimate via JXA (fast, zero CLT popup)
PURGEABLE_BYTES=$(osascript -l JavaScript -e '
ObjC.import("Foundation");
try {
  var url = $.NSURL.fileURLWithPath("/");
  var ref = Ref();
  url.getResourceValueForKeyError(ref, $.NSURLVolumeAvailableCapacityForImportantUsageKey, null);
  var imp = ref[0] ? Number(ref[0].js) : 0;
  var ref2 = Ref();
  url.getResourceValueForKeyError(ref2, $.NSURLVolumeAvailableCapacityKey, null);
  var raw = ref2[0] ? Number(ref2[0].js) : 0;
  if (imp > raw && raw > 0) { Math.round(imp - raw); } else { 0; }
} catch (e) { 0; }
' 2>/dev/null || echo 0)
[[ ! "${PURGEABLE_BYTES:-0}" =~ ^[0-9]+$ ]] && PURGEABLE_BYTES=0

# Boot volume row (use /System/Volumes/Data on modern macOS if present so Used reflects real data)
BOOT_VOL_PATH="/"
[[ -d "/System/Volumes/Data" ]] && BOOT_VOL_PATH="/System/Volumes/Data"
BOOT_DF=$(df -k "$BOOT_VOL_PATH" 2>/dev/null | awk 'NR==2{print $2"\t"$3"\t"$4"\t"$1}')
if [[ -n "$BOOT_DF" ]]; then
  BT_KB=$(echo "$BOOT_DF" | cut -f1)
  BU_KB=$(echo "$BOOT_DF" | cut -f2)
  BF_KB=$(echo "$BOOT_DF" | cut -f3)
  BT=$((BT_KB * 1024))
  BF=$((BF_KB * 1024))
  # On APFS container sharing, used = total - free gives user-understandable total pressure
  BU=$((BT - BF))
  (( BU < 0 )) && BU=$((BU_KB * 1024))
  BAVAIL=$((BF + PURGEABLE_BYTES))
  (( BAVAIL > BT )) && BAVAIL=$BT
  LABEL=$(diskutil info / 2>/dev/null | awk -F: '/Volume Name:/{gsub(/^[ \t]+/, "", $2); print $2; exit}' || echo "Macintosh HD")
  FS_TYPE=$(diskutil info / 2>/dev/null | awk -F: '/File System Personality:/{gsub(/^[ \t]+/, "", $2); print $2; exit}' || echo "APFS")
  [[ -z "$LABEL" ]] && LABEL="Macintosh HD"
  [[ -z "$FS_TYPE" ]] && FS_TYPE="APFS"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "/" "$(tsv_clean "$LABEL")" "$(tsv_clean "$FS_TYPE")" "true" \
    "$BT" "$BU" "$BF" "$BAVAIL" "$PURGEABLE_BYTES" >> "$STAGE/volumes.tsv"
fi

# External volumes summary (free space only — do NOT deep-scan external drives)
if [[ -d /Volumes ]]; then
  for v in /Volumes/*; do
    [[ -d "$v" && ! -L "$v" ]] || continue
    v_dev=$(df -k "$v" 2>/dev/null | awk 'NR==2{print $1}')
    b_dev=$(df -k / 2>/dev/null | awk 'NR==2{print $1}')
    [[ -z "$v_dev" || "$v_dev" == "$b_dev" ]] && continue
    v_line=$(df -k "$v" 2>/dev/null | awk 'NR==2{print $2"\t"$3"\t"$4}')
    [[ -z "$v_line" ]] && continue
    vt=$(($(echo "$v_line" | cut -f1) * 1024))
    vu=$(($(echo "$v_line" | cut -f2) * 1024))
    vf=$(($(echo "$v_line" | cut -f3) * 1024))
    [[ "$vt" -le 0 ]] && continue
    vlabel=$(basename "$v")
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$(tsv_clean "$v")" "$(tsv_clean "$vlabel")" "External" "false" \
      "$vt" "$vu" "$vf" "$vf" "0" >> "$STAGE/volumes.tsv"
  done
fi

# 3. Time Machine local snapshots
if command -v tmutil >/dev/null 2>&1; then
  tmutil listlocalsnapshots / 2>/dev/null | grep -E '^com\.apple\.TimeMachine\.' > "$STAGE/snapshots.txt" || true
fi
SNAP_COUNT=$(wc -l < "$STAGE/snapshots.txt" | tr -d ' ')
if [[ "${SNAP_COUNT:-0}" -gt 0 ]]; then
  add_warning "apfs_snapshots" "/" "Found ${SNAP_COUNT} local Time Machine snapshot(s); macOS reclaims them automatically under pressure, or you can thin them with tmutil thinlocalsnapshots."
fi

# 4. Targeted high-yield storage probes (minimum 50 MB threshold except Trash/Logs/critical items)
# Package & dev caches
add_finding "$HOME/Library/Caches/Homebrew" "package_cache" "Homebrew download cache" "SAFE_AUTO" "true" \
  "Re-downloads only if a formula is reinstalled." "brew cleanup --prune=all -n" "brew cleanup --prune=all" "" "high" "recurs_slowly" 52428800
add_finding "$HOME/.npm/_cacache" "package_cache" "npm download cache" "SAFE_AUTO" "true" \
  "Regenerates automatically on next npm install." "du -sh ~/.npm/_cacache" "npm cache clean --force" "" "high" "recurs_slowly" 52428800
add_finding "$HOME/Library/pnpm/store" "package_cache" "pnpm content-addressable store" "SAFE_AUTO" "true" \
  "APFS clones may make du overcount; prune removes only unreferenced packages." "pnpm store path" "pnpm store prune" "" "high" "recurs_slowly" 104857600
add_finding "$HOME/Library/Caches/Yarn" "package_cache" "Yarn cache" "SAFE_AUTO" "true" \
  "Regenerates on install." "yarn cache dir" "yarn cache clean" "" "high" "recurs_slowly" 52428800
add_finding "$HOME/.bun/install/cache" "package_cache" "Bun package cache" "SAFE_AUTO" "true" \
  "Regenerates on next bun install." "" "rm -rf \"$HOME/.bun/install/cache\"/*" "" "high" "recurs_slowly" 52428800
add_finding "$HOME/Library/Caches/pip" "package_cache" "pip download cache" "SAFE_AUTO" "true" \
  "Regenerates on next pip install." "du -sh ~/Library/Caches/pip" "rm -rf \"$HOME/Library/Caches/pip\"/*" "" "high" "recurs_slowly" 52428800
add_finding "$HOME/.cache/uv" "package_cache" "uv Python cache" "SAFE_AUTO" "true" \
  "Regenerates on next uv run/sync." "uv cache dir" "uv cache clean" "" "high" "recurs_slowly" 52428800
add_finding "$HOME/Library/Caches/go-build" "package_cache" "Go build cache" "SAFE_AUTO" "true" \
  "Rebuilds automatically; does not delete module cache." "go env GOCACHE" "go clean -cache" "" "high" "recurs_slowly" 104857600
add_finding "$HOME/.cargo/registry/cache" "package_cache" "Cargo crate download cache" "SAFE_AUTO" "true" \
  "Re-downloads crates if needed." "" "rm -rf \"$HOME/.cargo/registry/cache\"/*" "" "high" "recurs_slowly" 104857600
add_finding "$HOME/Library/Caches/CocoaPods" "package_cache" "CocoaPods cache" "SAFE_AUTO" "true" \
  "Re-downloads pods when running pod install." "pod cache list" "pod cache clean --all" "" "high" "recurs_slowly" 52428800
add_finding "$HOME/.pub-cache" "package_cache" "Dart/Flutter pub cache" "REVIEW_REVERSIBLE" "true" \
  "Re-downloads packages on next flutter pub get." "" "" "" "medium" "recurs_slowly" 209715200
add_finding "$HOME/.gradle/caches" "dev_build" "Gradle caches" "REVIEW_REVERSIBLE" "true" \
  "Safe to rebuild, but re-downloading dependencies can take minutes." "" "" "" "high" "recurs_slowly" 209715200
add_finding "$HOME/.m2/repository" "dev_build" "Maven local repository" "REVIEW_REVERSIBLE" "true" \
  "Re-downloads on next Maven build; confirm offline work isn't needed." "" "" "" "medium" "recurs_slowly" 209715200

# Browsers & Playwright/Puppeteer (strictly cache subdirs only — NEVER cookies/profiles!)
add_finding "$HOME/Library/Caches/Google/Chrome" "browser_cache" "Google Chrome cache" "SAFE_AUTO" "true" \
  "Cache only — does NOT delete bookmarks, passwords, cookies, or sessions." "" "rm -rf \"$HOME/Library/Caches/Google/Chrome\"/*" "Google Chrome" "high" "recurs_slowly" 104857600
add_finding "$HOME/Library/Caches/BraveSoftware/Brave-Browser" "browser_cache" "Brave browser cache" "SAFE_AUTO" "true" \
  "Cache only — keeps profiles, cookies, bookmarks, and extensions." "" "rm -rf \"$HOME/Library/Caches/BraveSoftware/Brave-Browser\"/*" "Brave Browser" "high" "recurs_slowly" 104857600
add_finding "$HOME/Library/Caches/Microsoft Edge" "browser_cache" "Microsoft Edge cache" "SAFE_AUTO" "true" \
  "Cache only — keeps profiles, cookies, and bookmarks." "" "rm -rf \"$HOME/Library/Caches/Microsoft Edge\"/*" "Microsoft Edge" "high" "recurs_slowly" 104857600
add_finding "$HOME/Library/Caches/company.thebrowser.Browser" "browser_cache" "Arc browser cache" "SAFE_AUTO" "true" \
  "Cache only — keeps tabs, spaces, cookies, and logins." "" "rm -rf \"$HOME/Library/Caches/company.thebrowser.Browser\"/*" "Arc" "high" "recurs_slowly" 104857600
add_finding "$HOME/Library/Caches/Firefox" "browser_cache" "Firefox cache" "SAFE_AUTO" "true" \
  "Cache only — keeps profiles, cookies, and bookmarks." "" "rm -rf \"$HOME/Library/Caches/Firefox\"/*" "Firefox" "high" "recurs_slowly" 104857600
add_finding "$HOME/Library/Caches/ms-playwright" "dev_build" "Playwright headless browsers" "REVIEW_REVERSIBLE" "true" \
  "Re-download anytime via npx playwright install." "" "" "" "high" "one_time" 104857600
add_finding "$HOME/.cache/puppeteer" "dev_build" "Puppeteer headless browsers" "REVIEW_REVERSIBLE" "true" \
  "Re-download anytime via puppeteer." "" "" "" "high" "one_time" 104857600

# Electron / IDE / Desktop caches (subpaths only)
add_finding "$HOME/Library/Application Support/Code/Cache" "electron_cache" "VS Code cache" "SAFE_AUTO" "true" \
  "Cache only — keeps settings, snippets, and extensions." "" "rm -rf \"$HOME/Library/Application Support/Code/Cache\"/*" "Visual Studio Code" "high" "recurs_slowly" 52428800
add_finding "$HOME/Library/Application Support/Code/CachedData" "electron_cache" "VS Code compiled code cache" "SAFE_AUTO" "true" \
  "Regenerates on launch." "" "rm -rf \"$HOME/Library/Application Support/Code/CachedData\"/*" "Visual Studio Code" "high" "recurs_slowly" 52428800
add_finding "$HOME/Library/Application Support/Code/CachedExtensionVSIXs" "electron_cache" "VS Code downloaded extension VSIXs" "SAFE_AUTO" "true" \
  "Old installer archives only; installed extensions remain intact." "" "rm -rf \"$HOME/Library/Application Support/Code/CachedExtensionVSIXs\"/*" "Visual Studio Code" "high" "recurs_slowly" 52428800
add_finding "$HOME/Library/Application Support/Slack/Cache" "electron_cache" "Slack cache" "SAFE_AUTO" "true" \
  "Cache only — stays signed in." "" "rm -rf \"$HOME/Library/Application Support/Slack/Cache\"/*" "Slack" "high" "recurs_slowly" 52428800
add_finding "$HOME/Library/Application Support/Slack/Service Worker/CacheStorage" "electron_cache" "Slack service worker cache" "SAFE_AUTO" "true" \
  "Regenerates on launch." "" "rm -rf \"$HOME/Library/Application Support/Slack/Service Worker/CacheStorage\"/*" "Slack" "high" "recurs_slowly" 52428800
add_finding "$HOME/Library/Application Support/discord/Cache" "electron_cache" "Discord cache" "SAFE_AUTO" "true" \
  "Cache only — stays signed in." "" "rm -rf \"$HOME/Library/Application Support/discord/Cache\"/*" "Discord" "high" "recurs_slowly" 52428800
add_finding "$HOME/Library/Caches/com.spotify.client" "electron_cache" "Spotify cache (may include offline songs)" "REVIEW_REVERSIBLE" "true" \
  "May temporarily remove cached offline tracks (re-downloads from Spotify)." "" "" "Spotify" "high" "recurs_slowly" 209715200

# Xcode & Apple Developer
add_finding "$HOME/Library/Developer/Xcode/DerivedData" "dev_build" "Xcode DerivedData" "REVIEW_REVERSIBLE" "true" \
  "Safe to clear; projects perform a clean rebuild on next open." "" "rm -rf \"$HOME/Library/Developer/Xcode/DerivedData\"/*" "Xcode" "high" "recurs_slowly" 104857600
add_finding "$HOME/Library/Developer/Xcode/iOS DeviceSupport" "dev_build" "Xcode iOS DeviceSupport symbols" "REVIEW_REVERSIBLE" "true" \
  "Safe to remove old iOS versions; re-fetched when device reconnects." "" "" "Xcode" "high" "recurs_slowly" 209715200
add_finding "$HOME/Library/Developer/Xcode/Archives" "dev_build" "Xcode Archives (app builds)" "HIGH_IMPACT" "false" \
  "Contains signed app archives/dSYMs needed for crash symbolication." "" "" "" "high" "one_time" 209715200
add_finding "$HOME/Library/Developer/CoreSimulator/Devices" "simulator_vm" "iOS/macOS Simulator devices" "REVIEW_REVERSIBLE" "false" \
  "Prefer deleting only unavailable simulators via xcrun simctl." "xcrun simctl list devices unavailable" "xcrun simctl delete unavailable" "Simulator" "high" "recurs_slowly" 209715200
add_finding "/Library/Developer/CoreSimulator/Volumes" "simulator_vm" "Simulator runtime volumes" "HIGH_IMPACT" "false" \
  "Each runtime is multi-GB to re-download; remove unused ones via simctl." "xcrun simctl runtime list" "" "" "high" "one_time" 524288000
add_finding "$HOME/.android/avd" "simulator_vm" "Android Virtual Devices (emulators)" "HIGH_IMPACT" "false" \
  "Contains emulator OS images & app state." "" "" "" "high" "one_time" 524288000

# Docker / VMs (sparse disk images — du -sk reports actual allocated bytes!)
add_finding "$HOME/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw" "docker" "Docker Desktop VM disk (sparse)" "HIGH_IMPACT" "false" \
  "Check docker system df first. NEVER auto-prune volumes (databases live inside!)." "docker system df" "" "" "high" "persistent_config" 209715200 "Sparse file: allocated size shown via du."
add_finding "$HOME/.orbstack/data" "simulator_vm" "OrbStack VM & container data" "HIGH_IMPACT" "false" \
  "Contains active containers, images, and volumes." "" "" "" "high" "persistent_config" 209715200
add_finding "$HOME/.colima" "simulator_vm" "Colima VM disk data" "HIGH_IMPACT" "false" \
  "Contains Linux VM disks & container state." "" "" "" "high" "persistent_config" 209715200
add_finding "$HOME/Library/Containers/com.utmapp.UTM/Data/Documents" "simulator_vm" "UTM virtual machines" "HIGH_IMPACT" "false" \
  "Contains full VM disk images." "" "" "" "high" "one_time" 524288000

# Local AI Models (HIGH_IMPACT — huge re-downloads!)
add_finding "$HOME/.ollama/models" "ai_model" "Ollama local LLM models" "HIGH_IMPACT" "false" \
  "Multi-GB model weights; remove individually with ollama rm <model>." "ollama list" "" "" "high" "one_time" 209715200
add_finding "$HOME/.cache/huggingface" "ai_model" "HuggingFace model & dataset cache" "HIGH_IMPACT" "false" \
  "May contain multi-GB downloaded models." "" "" "" "high" "one_time" 209715200
add_finding "$HOME/.lmstudio/models" "ai_model" "LM Studio local models" "HIGH_IMPACT" "false" \
  "Multi-GB model weights." "" "" "" "high" "one_time" 209715200

# Logs, Crash reports, Trash, OS-managed VM
add_finding "$HOME/Library/Logs/DiagnosticReports" "logs_dumps" "User crash & diagnostic reports" "SAFE_AUTO" "true" \
  "Safe unless actively debugging recent app crashes." "" "rm -rf \"$HOME/Library/Logs/DiagnosticReports\"/*" "" "high" "recurs_slowly" 10485760
add_finding "$HOME/Library/Logs" "logs_dumps" "User application logs" "SAFE_AUTO" "true" \
  "Clear only logs older than 14 days." "find ~/Library/Logs -type f -mtime +14 -print" "" "" "medium" "recurs_slowly" 104857600
add_finding "$HOME/.Trash" "trash" "Trash bin" "REVIEW_REVERSIBLE" "false" \
  "Emptying Trash is irreversible — skim contents first." "du -sh ~/.Trash" "" "" "high" "one_time" 104857600
add_finding "/System/Volumes/VM" "os_managed" "macOS virtual memory (swap/sleepimage)" "NEVER_TOUCH" "false" \
  "OS-managed volume. Never delete manually; reduces automatically after reboot or lower memory pressure." "" "" "" "high" "one_time" 524288000

# Summary of overall ~/Library/Caches (only reported as context if large)
add_finding "$HOME/Library/Caches" "app_support_review" "Total ~/Library/Caches (includes items listed above)" "REVIEW_REVERSIBLE" "true" \
  "Overview total — DO NOT wipe blindly; clean individual matched items above." "" "" "" "medium" "recurs_slowly" 1073741824 "Aggregate overview (may overlap individual cache findings)."

# Check chat media caches (HIGH_IMPACT — may contain unsaved attachments)
add_finding "$HOME/Library/Group Containers/group.net.whatsapp.WhatsApp.shared" "chat_media" "WhatsApp Desktop local media/data" "HIGH_IMPACT" "false" \
  "May contain chat media & local history. Manage inside WhatsApp Settings -> Storage." "" "" "" "high" "one_time" 524288000
add_finding "$HOME/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram" "chat_media" "Telegram local media cache" "HIGH_IMPACT" "false" \
  "Manage cache limit inside Telegram Settings -> Data and Storage." "" "" "" "high" "recurs_slowly" 524288000

# Note TCC access to Containers/Mail/Messages without dumping personal content
for tcc_dir in "$HOME/Library/Containers" "$HOME/Library/Mail" "$HOME/Library/Messages" "$HOME/Library/Safari"; do
  if [[ -d "$tcc_dir" ]] && ! ls "$tcc_dir" >/dev/null 2>&1; then
    add_warning "permission_denied" "$tcc_dir" "Skipped (macOS TCC / Full Disk Access not granted)."
  fi
done

# 5. Privacy-safe Home top-level breakdown (name + size only, NO personal filenames)
# Skip iCloud Mobile Documents / Library/CloudStorage to prevent slow cloud walks
for d in "$HOME"/*; do
  [[ -d "$d" && ! -L "$d" ]] || continue
  base=$(basename "$d")
  case "$base" in
    Desktop|Documents|Pictures|Movies|Music)
      tier="NEVER_TOUCH"
      note="Personal user folder — never auto-cleaned."
      ;;
    Downloads)
      tier="REVIEW_REVERSIBLE"
      note="Check large_files list below; move unwanted items to Trash."
      ;;
    Library)
      tier="REVIEW_REVERSIBLE"
      note="System/app support, caches, containers — inspect specific findings."
      ;;
    Applications)
      tier="REVIEW_REVERSIBLE"
      note="User-installed apps."
      ;;
    *)
      tier="REVIEW_REVERSIBLE"
      note="User folder — inspect manually before changing."
      ;;
  esac
  # Skip massive Library full walk to keep scan fast (<25s); use targeted findings instead
  if [[ "$base" == "Library" ]]; then
    continue
  fi
  if ! ls "$d" >/dev/null 2>&1; then
    add_warning "permission_denied" "$d" "Skipped top-level home folder (permission denied / TCC)."
    continue
  fi
  sz=$(du_bytes "$d" 3)
  if [[ -n "$sz" && "$sz" -ge 104857600 ]]; then
    printf '%s\t%s\t%s\t%s\n' "$(tsv_clean "$base")" "$sz" "$tier" "$(tsv_clean "$note")" >> "$STAGE/home_dirs.tsv"
  fi
done

# 6. Large files in ~/Downloads (> LARGE_MB, skip dataless cloud placeholders & symlinks)
LF_SEQ=0
if [[ -d "$HOME/Downloads" ]] && ls "$HOME/Downloads" >/dev/null 2>&1; then
  MIN_KB=$((LARGE_MB * 1024))
  while IFS= read -r -d '' f; do
    (( LF_SEQ >= 30 )) && break
    [[ -f "$f" && ! -L "$f" ]] || continue
    cloud="false"
    is_dataless_file "$f" && cloud="true"
    st_info=$(perl -e '
      my @st = lstat(shift);
      if (@st) { print $st[12]*512, "\t", $st[9]; }
    ' "$f" 2>/dev/null || echo "")
    [[ -z "$st_info" ]] && continue
    fbytes=$(echo "$st_info" | cut -f1)
    mtime=$(echo "$st_info" | cut -f2)
    [[ "$cloud" == "true" ]] && continue
    (( fbytes < LARGE_MB * 1048576 )) && continue
    age_days=$(( (NOW_SEC - mtime) / 86400 ))
    (( age_days < 0 )) && age_days=0
    LF_SEQ=$((LF_SEQ + 1))
    printf 'Y_LF%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$LF_SEQ" "$(tsv_clean "$(home_display "$f")")" "$fbytes" "$age_days" "$cloud" "REVIEW_REVERSIBLE" >> "$STAGE/large_files.tsv"
  done < <(find "$HOME/Downloads" -maxdepth 3 -type f -size "+${MIN_KB}k" -print0 2>/dev/null)
fi

# 7. Stale dev project dependencies (node_modules, target, .venv, venv) in common dev roots
DEP_SEQ=0
for root in "$HOME/Developer" "$HOME/Projects" "$HOME/Code" "$HOME/Workspace" "$HOME/dev" "$HOME/repos" "$HOME/src"; do
  [[ -d "$root" && ! -L "$root" ]] || continue
  while IFS= read -r -d '' d; do
    [[ -d "$d" && ! -L "$d" ]] || continue
    # Skip nested node_modules inside node_modules
    case "$d" in
      */node_modules/*/node_modules|*/.venv/*/node_modules) continue ;;
    esac
    parent=$(dirname "$d")
    pmtime=$(stat -f '%m' "$parent" 2>/dev/null || echo "$NOW_SEC")
    age_days=$(( (NOW_SEC - pmtime) / 86400 ))
    (( age_days < STALE_DAYS )) && continue
    dbytes=$(du_bytes "$d")
    [[ -z "$dbytes" || "$dbytes" -lt 104857600 ]] && continue
    DEP_SEQ=$((DEP_SEQ + 1))
    kind=$(basename "$d")
    printf 'Y_DEP%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$DEP_SEQ" "$(tsv_clean "$kind")" "$(tsv_clean "$(home_display "$d")")" "$dbytes" "$age_days" "REVIEW_REVERSIBLE" >> "$STAGE/stale_deps.tsv"
    (( DEP_SEQ >= 20 )) && break 2
  done < <(find "$root" -maxdepth "$MAX_DEPTH_PROJECTS" -type d \( -name node_modules -o -name target -o -name .venv -o -name venv \) -prune -print0 2>/dev/null)
done

# 8. RAM & Pressure diagnostics (dynamic page size! NEVER assume 4096!)
TOTAL_RAM=$(sysctl -n hw.memsize 2>/dev/null || echo 0)
VM_STAT=$(vm_stat 2>/dev/null || true)
PAGE_SIZE=$(printf '%s\n' "$VM_STAT" | awk '/page size of/{for(i=1;i<=NF;i++) if($i~/^[0-9]+$/){print $i; exit}}')
[[ -z "${PAGE_SIZE:-}" || ! "$PAGE_SIZE" =~ ^[0-9]+$ ]] && PAGE_SIZE=4096

vm_pages() {
  local label="$1"
  printf '%s\n' "$VM_STAT" | awk -v lbl="$label" 'index($0, lbl)==1{gsub(/[^0-9]/,"",$NF); print $NF; exit}'
}
P_FREE=$(vm_pages "Pages free:")
P_ACTIVE=$(vm_pages "Pages active:")
P_INACTIVE=$(vm_pages "Pages inactive:")
P_SPEC=$(vm_pages "Pages speculative:")
P_PURGEABLE=$(vm_pages "Pages purgeable:")
P_WIRED=$(vm_pages "Pages wired down:")
P_COMPRESSED=$(vm_pages "Pages occupied by compressor:")
P_PAGEOUTS=$(vm_pages "Pageouts:")
for vname in P_FREE P_ACTIVE P_INACTIVE P_SPEC P_PURGEABLE P_WIRED P_COMPRESSED P_PAGEOUTS; do
  eval "val=\${$vname:-0}; [[ -z \"\$val\" || ! \"\$val\" =~ ^[0-9]+$ ]] && $vname=0"
done

RAM_FREE_ONLY=$(( (P_FREE + P_SPEC) * PAGE_SIZE ))
RAM_ACTIVE=$((P_ACTIVE * PAGE_SIZE))
RAM_WIRED=$((P_WIRED * PAGE_SIZE))
RAM_CACHED=$(( (P_INACTIVE + P_PURGEABLE) * PAGE_SIZE ))
RAM_COMPRESSED=$((P_COMPRESSED * PAGE_SIZE))
# Available = free + speculative + inactive (reclaimable cache)
RAM_AVAILABLE=$(( RAM_FREE_ONLY + P_INACTIVE * PAGE_SIZE ))
(( RAM_AVAILABLE > TOTAL_RAM )) && RAM_AVAILABLE=$TOTAL_RAM
RAM_USED=$(( TOTAL_RAM - RAM_AVAILABLE ))
(( RAM_USED < 0 )) && RAM_USED=0

# Swap usage (handles M/G/K/B)
SWAP_RAW=$(sysctl -n vm.swapusage 2>/dev/null || true)
SWAP_TOTAL=$(printf '%s' "$SWAP_RAW" | perl -ne 'print int($1 * ($2 eq "G" ? 1073741824 : $2 eq "M" ? 1048576 : $2 eq "K" ? 1024 : 1)) if /total\s*=\s*([0-9.]+)([KMGB])/' 2>/dev/null || echo 0)
SWAP_USED=$(printf '%s' "$SWAP_RAW" | perl -ne 'print int($1 * ($2 eq "G" ? 1073741824 : $2 eq "M" ? 1048576 : $2 eq "K" ? 1024 : 1)) if /used\s*=\s*([0-9.]+)([KMGB])/' 2>/dev/null || echo 0)
[[ -z "${SWAP_TOTAL:-}" ]] && SWAP_TOTAL=0
[[ -z "${SWAP_USED:-}" ]] && SWAP_USED=0

# Memory pressure free %
MP_OUT=$(memory_pressure -Q 2>/dev/null || memory_pressure 2>/dev/null || true)
MP_FREE_PCT=$(printf '%s\n' "$MP_OUT" | sed -nE 's/.*System-wide memory free percentage:[[:space:]]*([0-9]+)%.*/\1/p' | head -n1)
PRESSURE_LEVEL="UNKNOWN"
if [[ -n "${MP_FREE_PCT:-}" && "$MP_FREE_PCT" =~ ^[0-9]+$ ]]; then
  if (( MP_FREE_PCT >= 35 )); then
    PRESSURE_LEVEL="NORMAL"
  elif (( MP_FREE_PCT >= 18 )); then
    PRESSURE_LEVEL="WARN"
  else
    PRESSURE_LEVEL="CRITICAL"
  fi
else
  MP_FREE_PCT=""
  # Fallback heuristic using available % + swap
  if (( TOTAL_RAM > 0 )); then
    pct=$(( RAM_AVAILABLE * 100 / TOTAL_RAM ))
    MP_FREE_PCT="$pct"
    if (( pct < 10 && SWAP_USED > 2147483648 )); then PRESSURE_LEVEL="CRITICAL"
    elif (( pct < 20 || SWAP_USED > 1073741824 )); then PRESSURE_LEVEL="WARN"
    else PRESSURE_LEVEL="NORMAL"; fi
  fi
fi

# 9. Process memory via top phys_footprint (matches Activity Monitor!) + ps full comm/etime
METRIC_BASIS="phys_footprint"
top -l 1 -n 140 -stats pid,mem,cpu 2>/dev/null | awk '
  /^PID/{seen=1; next}
  seen && $1 ~ /^[0-9]+$/ {
    pid=$1; mem=$2; cpu=$3;
    gsub(/[^0-9.]/, "", cpu);
    print pid"\t"mem"\t"cpu
  }
' > "$STAGE/top_mem.tsv" 2>/dev/null || true

if [[ ! -s "$STAGE/top_mem.tsv" ]]; then
  METRIC_BASIS="rss_grouped"
fi

# ps gives untruncated comm path, rss (KB), cpu, elapsed time
ps -axo pid=,rss=,pcpu=,etime=,comm= 2>/dev/null | perl -ne '
  if (/^\s*(\d+)\s+(\d+)\s+([0-9.]+)\s+(\S+)\s+(.*)$/) {
    print "$1\t$2\t$3\t$4\t$5\n";
  }
' > "$STAGE/ps_list.tsv" 2>/dev/null || true

# 10. Startup / LaunchAgents inventory (user LaunchAgents + note system LaunchAgents count)
ST_SEQ=0
for plist in "$HOME"/Library/LaunchAgents/*.plist; do
  [[ -f "$plist" ]] || continue
  label=$(basename "$plist" .plist)
  running="false"
  launchctl list 2>/dev/null | awk '{print $3}' | grep -Fxq "$label" && running="true"
  protected="false"
  tier="REVIEW_REVERSIBLE"
  note="User LaunchAgent — disable in System Settings Login Items or launchctl bootout."
  case "$label" in
    com.apple.*|*jamf*|*kandji*|*crowdstrike*|*falcon*|*sentinel*|*zscaler*|*intune*)
      protected="true"
      tier="NEVER_TOUCH"
      note="System, security, or MDM agent — leave untouched."
      ;;
  esac
  ST_SEQ=$((ST_SEQ + 1))
  printf 'ST%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$ST_SEQ" "$(tsv_clean "$label")" "user_launch_agent" "$(tsv_clean "$(home_display "$plist")")" \
    "$protected" "$running" "$tier" "$(tsv_clean "$note")" >> "$STAGE/startup.tsv"
done

# 11. VM/AI runtime config observations
if [[ -f "$HOME/.docker/daemon.json" || -d "$HOME/Library/Containers/com.docker.docker" ]]; then
  printf '%s\t%s\t%s\t%s\n' \
    "Docker Desktop" "true" "" "Check Docker Desktop -> Settings -> Resources -> Memory & Disk image limits." >> "$STAGE/vm_configs.tsv"
fi
if [[ -d "$HOME/.orbstack" ]]; then
  printf '%s\t%s\t%s\t%s\n' \
    "OrbStack" "true" "" "OrbStack dynamically adjusts memory; check Settings if memory cap is needed." >> "$STAGE/vm_configs.tsv"
fi
if [[ -d "$HOME/.ollama/models" ]]; then
  printf '%s\t%s\t%s\t%s\n' \
    "Ollama" "true" "" "Idle models unload per OLLAMA_KEEP_ALIVE (default 5m). Check 'ollama ps' for loaded models." >> "$STAGE/vm_configs.tsv"
fi

# 12. Serialize normalized JSON cleanly via built-in macOS JXA (zero CLT popup, guaranteed valid UTF-8 JSON!)
END_MS=$(perl -MTime::HiRes=time -e 'printf "%d", time()*1000' 2>/dev/null || echo "$START_MS")
DURATION_MS=$((END_MS - START_MS))
(( DURATION_MS < 0 )) && DURATION_MS=0
GENERATED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)

export SRD_STAGE="$STAGE" SRD_GEN_AT="$GENERATED_AT" SRD_DUR_MS="$DURATION_MS" \
       SRD_LANG="$LANG_CODE" SRD_COMPARE_JSON="$COMPARE_JSON" \
       SRD_OS_NAME="$OS_NAME" SRD_OS_VER="$OS_VER" SRD_OS_ARCH="$OS_ARCH" \
       SRD_IS_ELEV="$IS_ELEVATED" SRD_UPTIME="$UPTIME_SEC" \
       SRD_RAM_TOTAL="$TOTAL_RAM" SRD_RAM_AVAIL="$RAM_AVAILABLE" SRD_RAM_USED="$RAM_USED" \
       SRD_RAM_ACTIVE="$RAM_ACTIVE" SRD_RAM_WIRED="$RAM_WIRED" SRD_RAM_CACHED="$RAM_CACHED" \
       SRD_RAM_COMP="$RAM_COMPRESSED" SRD_PAGEOUTS="$P_PAGEOUTS" \
       SRD_SWAP_TOTAL="$SWAP_TOTAL" SRD_SWAP_USED="$SWAP_USED" \
       SRD_PRESSURE="$PRESSURE_LEVEL" SRD_PRESSURE_PCT="${MP_FREE_PCT:-}" \
       SRD_METRIC_BASIS="$METRIC_BASIS" SRD_PAGE_SIZE="$PAGE_SIZE"

osascript -l JavaScript <<'JXA_EOF' > "$STAGE/scan.json"
ObjC.import("Foundation");

function readLines(path) {
  var nsStr = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
  if (!nsStr || nsStr.isNil()) return [];
  var s = ObjC.unwrap(nsStr);
  if (!s) return [];
  return s.split(/\r?\n/).filter(function (l) { return l.length > 0; });
}

function env(k, defVal) {
  var e = $.NSProcessInfo.processInfo.environment.objectForKey(k);
  return e && !e.isNil() ? ObjC.unwrap(e) : (defVal || "");
}

function parseMemStr(s) {
  if (!s) return 0;
  var m = String(s).match(/^([0-9.]+)([BKMGTP]?)/i);
  if (!m) return 0;
  var v = parseFloat(m[1]);
  var u = (m[2] || "B").toUpperCase();
  if (u === "K") return Math.round(v * 1024);
  if (u === "M") return Math.round(v * 1048576);
  if (u === "G") return Math.round(v * 1073741824);
  if (u === "T") return Math.round(v * 1099511627776);
  return Math.round(v);
}

function parseEtimeSeconds(e) {
  // [[dd-]hh:]mm:ss
  if (!e) return 0;
  var days = 0, rest = e;
  if (e.indexOf("-") !== -1) {
    var parts = e.split("-");
    days = parseInt(parts[0], 10) || 0;
    rest = parts[1];
  }
  var segs = rest.split(":").map(function (x) { return parseInt(x, 10) || 0; });
  if (segs.length === 3) return days * 86400 + segs[0] * 3600 + segs[1] * 60 + segs[2];
  if (segs.length === 2) return days * 86400 + segs[0] * 60 + segs[1];
  return days * 86400;
}

function appGroupAndClass(comm) {
  var c = comm || "unknown";
  // Extract *.app bundle name if present
  var appMatch = c.match(/\/([^\/]+)\.app\//);
  var base = appMatch ? appMatch[1] : c.split("/").pop();
  // Collapse browser & Electron helpers into parent app
  var name = base
    .replace(/ Helper.*$/i, "")
    .replace(/ Networking$/i, "")
    .replace(/ Graphics and Media$/i, "")
    .replace(/ Web Content$/i, "")
    .replace(/ GPU Process$/i, "");
  if (/^com\.apple\.WebKit/i.test(name)) name = "Safari / WebKit";

  var lc = name.toLowerCase();
  var cls = "user_app";
  var prot = false;
  var note = "";

  if (/^(kernel_task|launchd|windowserver|loginwindow|finder|dock|systemuiserver|cfprefsd|mds|mds_stores|mdworker|coreaudiod|bluetoothd|hidd|distnoted|usereventagent|notifyd|powerd|watchdogd|sysmond|tccd|trustd|securityd|airportd|configd)/.test(lc)) {
    cls = "os_critical"; prot = true;
    if (lc === "kernel_task") note = "System/thermal throttling process — never kill.";
    else if (lc === "windowserver") note = "Core graphics compositor — high with many displays/windows.";
  } else if (/jamf|kandji|crowdstrike|csfalcon|falcon|sentinel|zscaler|intune|osquery|santa|xprotect|mrt/.test(lc)) {
    cls = "security_mdm"; prot = true; note = "Security / MDM agent — never disable.";
  } else if (/chrome|safari|brave|edge|firefox|arc|opera|vivaldi|zen browser/.test(lc)) {
    cls = "browser";
  } else if (/docker|orbstack|colima|qemu|virtualization|utm|parallels|vmware/.test(lc)) {
    cls = "vm_container";
  } else if (/ollama|llama-server|lm studio|mlx/.test(lc)) {
    cls = "ai_runtime";
  } else if (/^(code|visual studio code|cursor|windsurf|antigravity|intellij|pycharm|webstorm|goland|rider|datagrip|dbeaver|tableplus|postman|insomnia|android studio|xcode|simulator|node|python|python3|java|go|ruby|tsserver|rust-analyzer|clangd|gradle)$/.test(lc)) {
    cls = "dev_tool";
  } else if (/agent|daemon|helper|updater/.test(lc)) {
    cls = "background_agent";
  }
  return { name: name, cls: cls, protected: prot, note: note };
}

var stage = env("SRD_STAGE");

// Volumes
var volumes = readLines(stage + "/volumes.tsv").map(function (l) {
  var c = l.split("\t");
  var total = Number(c[4]) || 0;
  var free = Number(c[6]) || 0;
  return {
    mount: c[0], label: c[1], fs: c[2], is_boot: c[3] === "true",
    total_bytes: total, used_bytes: Number(c[5]) || 0,
    free_bytes: free, available_bytes: Number(c[7]) || 0,
    purgeable_bytes: Number(c[8]) || 0,
    free_pct: total > 0 ? Math.round((free / total) * 1000) / 10 : 0
  };
});

// Snapshots
var snapItems = readLines(stage + "/snapshots.txt");

// Findings (sorted largest first)
var findings = readLines(stage + "/findings.tsv").map(function (l) {
  var c = l.split("\t");
  var tail = (c[13] || "one_time|false|").split("|");
  var reqQuit = c[11] ? c[11].split(",").filter(Boolean) : [];
  return {
    id: c[0], category: c[1], title: c[2], path: c[3],
    bytes: Number(c[4]) || 0, size_basis: c[5] || "allocated",
    tier: c[6], reversible: c[7] === "true",
    impact_note: c[8],
    official_command: c[9] || null,
    execute_command: c[10] || null,
    requires_app_quit: reqQuit,
    requires_elevation: false,
    cloud_placeholder: tail[1] === "true",
    confidence: c[12] || "medium",
    persistence: tail[0] || "one_time",
    note: tail.slice(2).join("|")
  };
}).sort(function (a, b) { return b.bytes - a.bytes; });

var homeTopDirs = readLines(stage + "/home_dirs.tsv").map(function (l) {
  var c = l.split("\t");
  return { name: c[0], bytes: Number(c[1]) || 0, tier: c[2], note: c[3] || "" };
}).sort(function (a, b) { return b.bytes - a.bytes; });

var largeFiles = readLines(stage + "/large_files.tsv").map(function (l) {
  var c = l.split("\t");
  return {
    id: c[0], path: c[1], bytes: Number(c[2]) || 0,
    age_days: Number(c[3]) || 0, cloud_placeholder: c[4] === "true",
    tier: c[5] || "REVIEW_REVERSIBLE"
  };
}).sort(function (a, b) { return b.bytes - a.bytes; });

var staleDeps = readLines(stage + "/stale_deps.tsv").map(function (l) {
  var c = l.split("\t");
  return {
    id: c[0], kind: c[1], path: c[2], bytes: Number(c[3]) || 0,
    age_days: Number(c[4]) || 0, tier: c[5] || "REVIEW_REVERSIBLE"
  };
}).sort(function (a, b) { return b.bytes - a.bytes; });

var startupItems = readLines(stage + "/startup.tsv").map(function (l) {
  var c = l.split("\t");
  return {
    id: c[0], name: c[1], scope: c[2], path: c[3],
    is_protected: c[4] === "true", running: c[5] === "true",
    tier: c[6], note: c[7] || ""
  };
});

var vmConfigs = readLines(stage + "/vm_configs.tsv").map(function (l) {
  var c = l.split("\t");
  return { name: c[0], present: c[1] === "true", memory_limit_bytes: null, note: c[3] || "" };
});

var warnings = readLines(stage + "/warnings.tsv").map(function (l) {
  var c = l.split("\t");
  return { code: c[0], scope: c[1], message: c[2] };
});

// Process memory grouping (top phys_footprint preferred, ps rss fallback)
var topMemMap = {};
readLines(stage + "/top_mem.tsv").forEach(function (l) {
  var c = l.split("\t");
  topMemMap[c[0]] = { mem: parseMemStr(c[1]), cpu: parseFloat(c[2]) || 0 };
});
var metricBasis = env("SRD_METRIC_BASIS", "phys_footprint");

var appGroups = {};
var suspects = [];
var suspectSeq = 0;

readLines(stage + "/ps_list.tsv").forEach(function (l) {
  var c = l.split("\t");
  var pid = Number(c[0]) || 0;
  var rssBytes = (Number(c[1]) || 0) * 1024;
  var psCpu = parseFloat(c[2]) || 0;
  var etime = c[3] || "";
  var comm = c[4] || "";
  var tm = topMemMap[String(pid)];
  var memBytes = (metricBasis === "phys_footprint" && tm && tm.mem > 0) ? tm.mem : rssBytes;
  var cpu = (tm && tm.cpu >= 0) ? tm.cpu : psCpu;

  var info = appGroupAndClass(comm);
  if (!appGroups[info.name]) {
    appGroups[info.name] = {
      name: info.name, process_count: 0, memory_bytes: 0,
      cpu_pct: 0, classification: info.cls, note: info.note, is_protected: info.protected
    };
  }
  appGroups[info.name].process_count += 1;
  appGroups[info.name].memory_bytes += memBytes;
  appGroups[info.name].cpu_pct = Math.round((appGroups[info.name].cpu_pct + cpu) * 10) / 10;

  // Suspect idle dev/runtime process heuristic: >300 MB, >24h uptime, cpu < 1%
  var base = comm.split("/").pop().toLowerCase();
  var upSec = parseEtimeSeconds(etime);
  if (!info.protected && /^(node|python|python3|java|ruby|go|tsserver|rust-analyzer|clangd|webpack|vite)$/.test(base)) {
    if (memBytes >= 314572800 && upSec >= 86400 && cpu < 1.0) {
      suspectSeq += 1;
      suspects.push({
        id: "R" + suspectSeq, pid: pid, name: base,
        command_hint: base, memory_bytes: memBytes,
        cpu_pct: Math.round(cpu * 10) / 10, elapsed: etime,
        reason: "Idle dev/runtime process holding >=300 MB for >24h with near-zero CPU.",
        tier: "REVIEW_REVERSIBLE"
      });
    }
  }
});

var topApps = Object.keys(appGroups).map(function (k) { return appGroups[k]; })
  .sort(function (a, b) { return b.memory_bytes - a.memory_bytes; })
  .slice(0, 15);
suspects.sort(function (a, b) { return b.memory_bytes - a.memory_bytes; });

var ramTotal = Number(env("SRD_RAM_TOTAL")) || 0;
var ramAvail = Number(env("SRD_RAM_AVAIL")) || 0;
var ramUsed = Number(env("SRD_RAM_USED")) || 0;
var ramActive = Number(env("SRD_RAM_ACTIVE")) || 0;
var ramWired = Number(env("SRD_RAM_WIRED")) || 0;
var ramCached = Number(env("SRD_RAM_CACHED")) || 0;
var ramComp = Number(env("SRD_RAM_COMP")) || 0;
var swapTotal = Number(env("SRD_SWAP_TOTAL")) || 0;
var swapUsed = Number(env("SRD_SWAP_USED")) || 0;
var pressure = env("SRD_PRESSURE", "UNKNOWN");
var pressurePctRaw = env("SRD_PRESSURE_PCT", "");
var pressurePct = pressurePctRaw === "" ? null : Number(pressurePctRaw);

// Verdict calculation
var boot = volumes.find(function (v) { return v.is_boot; }) || null;
var diskStatus = "OK";
if (boot) {
  if (boot.free_pct < 10 || boot.free_bytes < 16106127360) diskStatus = "CRITICAL";
  else if (boot.free_pct < 20 || boot.free_bytes < 32212254720) diskStatus = "WARN";
}
var ramStatus = "OK";
if (pressure === "CRITICAL" || (ramTotal > 0 && ramAvail / ramTotal < 0.1 && swapUsed > 1073741824)) {
  ramStatus = "CRITICAL";
} else if (pressure === "WARN" || swapUsed > 1073741824) {
  ramStatus = "WARN";
}

var verdictCode = "HEALTHY";
var summary = "Disk headroom and memory pressure look healthy.";
if (diskStatus !== "OK" && ramStatus !== "OK") {
  verdictCode = "BOTH_CRITICAL";
  summary = "Both disk space and RAM/swap pressure need attention.";
} else if (diskStatus !== "OK") {
  verdictCode = "STORAGE_TIGHT";
  summary = "Boot storage is getting tight (" + (boot ? boot.free_pct + "% free" : "low free space") + "); RAM pressure is fine.";
} else if (ramStatus !== "OK") {
  verdictCode = "MEMORY_PRESSURED";
  summary = "Memory pressure or swap usage is elevated; boot storage is healthy.";
}

var leaveAlone = [
  {
    name: "macOS Cached / Inactive Memory",
    bytes: ramCached,
    why: "Healthy file cache kept in RAM to speed up apps; macOS drops it instantly under demand. Never run 'sudo purge' or RAM boosters."
  },
  {
    name: "macOS /System & Swap Volume",
    bytes: swapUsed,
    why: "OS-managed (SIP protected / automatic swap). Lowering real memory pressure shrinks swap automatically; never delete manually."
  }
];
if (snapItems.length > 0) {
  leaveAlone.push({
    name: "Time Machine Local Snapshots (" + snapItems.length + ")",
    bytes: 0,
    why: "Automatically reclaimed by macOS when free space gets low; only thin manually if urgently tight."
  });
}

var comparison = null;
var cmpPath = env("SRD_COMPARE_JSON", "");
if (cmpPath) {
  try {
    var prevNs = $.NSString.stringWithContentsOfFileEncodingError(cmpPath, $.NSUTF8StringEncoding, null);
    if (prevNs && !prevNs.isNil()) {
      var prev = JSON.parse(ObjC.unwrap(prevNs));
      var prevBoot = ((prev.storage && prev.storage.volumes) || []).find(function (v) { return v.is_boot; }) || null;
      var prevFindings = (prev.storage && prev.storage.findings) || [];
      var prevMap = {};
      var prevSafe = 0, curSafe = 0;
      prevFindings.forEach(function (f) {
        if (f.category === "app_support_review" || f.tier === "NEVER_TOUCH") return;
        prevMap[f.path] = f;
        if (f.tier === "SAFE_AUTO") prevSafe += (Number(f.bytes) || 0);
      });
      var curMap = {};
      findings.forEach(function (f) {
        if (f.category === "app_support_review" || f.tier === "NEVER_TOUCH") return;
        curMap[f.path] = f;
        if (f.tier === "SAFE_AUTO") curSafe += (Number(f.bytes) || 0);
      });
      var resolved = [];
      var changed = [];
      Object.keys(prevMap).forEach(function (p) {
        var pf = prevMap[p];
        var cf = curMap[p];
        var beforeB = Number(pf.bytes) || 0;
        var afterB = cf ? (Number(cf.bytes) || 0) : 0;
        var delta = afterB - beforeB;
        if (!cf) {
          resolved.push(pf.title);
          changed.push({ id: pf.id, title: pf.title, path: p, before_bytes: beforeB, after_bytes: 0, delta_bytes: -beforeB });
        } else if (Math.abs(delta) >= 52428800) {
          changed.push({ id: cf.id, title: cf.title, path: p, before_bytes: beforeB, after_bytes: afterB, delta_bytes: delta });
        }
      });
      changed.sort(function (a, b) { return a.delta_bytes - b.delta_bytes; });
      comparison = {
        previous_generated_at: prev.generated_at || "",
        disk_free_delta_bytes: (boot && prevBoot) ? (boot.free_bytes - (Number(prevBoot.free_bytes) || 0)) : 0,
        swap_used_delta_bytes: prev.ram ? (swapUsed - (Number(prev.ram.swap_used_bytes) || 0)) : 0,
        ram_available_delta_bytes: prev.ram ? (ramAvail - (Number(prev.ram.available_bytes) || 0)) : 0,
        previous_safe_bytes: prevSafe,
        current_safe_bytes: curSafe,
        resolved_items: resolved,
        changed_items: changed.slice(0, 15)
      };
    }
  } catch (e) {
    warnings.push({ code: "compare_failed", scope: cmpPath, message: "Could not parse previous scan JSON for comparison." });
  }
}

var out = {
  schema_version: "1.0",
  lang: env("SRD_LANG", "en"),
  generated_at: env("SRD_GEN_AT"),
  scan_duration_ms: Number(env("SRD_DUR_MS")) || 0,
  comparison: comparison,
  os: {
    platform: "macos",
    name: env("SRD_OS_NAME", "macOS"),
    version: env("SRD_OS_VER", "unknown"),
    arch: env("SRD_OS_ARCH", "unknown"),
    is_elevated: env("SRD_IS_ELEV") === "true",
    uptime_seconds: Number(env("SRD_UPTIME")) || 0
  },
  verdict: {
    code: verdictCode,
    summary: summary,
    disk_status: diskStatus,
    ram_status: ramStatus
  },
  storage: {
    volumes: volumes,
    snapshots: { count: snapItems.length, items: snapItems },
    findings: findings,
    home_top_dirs: homeTopDirs,
    stale_project_deps: staleDeps,
    large_files: largeFiles
  },
  ram: {
    total_bytes: ramTotal,
    available_bytes: ramAvail,
    used_bytes: ramUsed,
    active_or_in_use_bytes: ramActive,
    wired_or_kernel_bytes: ramWired,
    cached_or_standby_bytes: ramCached,
    compressed_bytes: ramComp,
    nonpaged_pool_bytes: null,
    committed_bytes: null,
    commit_limit_bytes: null,
    pages_per_sec: null,
    pageouts_total: Number(env("SRD_PAGEOUTS")) || 0,
    swap_total_bytes: swapTotal,
    swap_used_bytes: swapUsed,
    pressure_level: pressure,
    pressure_free_pct: pressurePct,
    metric_basis: metricBasis,
    top_apps: topApps,
    suspect_processes: suspects,
    startup_items: startupItems,
    vm_configs: vmConfigs
  },
  leave_alone: leaveAlone,
  warnings: warnings
};

JSON.stringify(out, null, 2);
JXA_EOF

# Output JSON
if [[ -n "$OUT_JSON" ]]; then
  mkdir -p "$(dirname "$OUT_JSON")"
  cp "$STAGE/scan.json" "$OUT_JSON"
else
  cat "$STAGE/scan.json"
fi

# Optionally generate self-contained offline HTML report (zero Python / zero CDN)
if [[ -n "$OUT_HTML" ]]; then
  if [[ -z "$TEMPLATE_PATH" ]]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    TEMPLATE_PATH="$SCRIPT_DIR/../templates/report.html"
  fi
  if [[ -f "$TEMPLATE_PATH" ]]; then
    mkdir -p "$(dirname "$OUT_HTML")"
    SRD_JSON_FILE="$STAGE/scan.json" SRD_TPL_FILE="$TEMPLATE_PATH" SRD_HTML_OUT="$OUT_HTML" perl -e '
      use strict; use warnings;
      local $/;
      open my $jf, "<:raw", $ENV{SRD_JSON_FILE} or die $!;
      my $json = <$jf>; close $jf;
      # Prevent accidental </script> breakout inside inline JSON
      $json =~ s{</script}{<\\/script}gi;
      open my $tf, "<:raw", $ENV{SRD_TPL_FILE} or die $!;
      my $html = <$tf>; close $tf;
      my $token = "/*__SCAN_JSON__*/null";
      my $pos = index($html, $token);
      die "Template placeholder not found\n" if $pos < 0;
      substr($html, $pos, length($token), $json);
      open my $of, ">:raw", $ENV{SRD_HTML_OUT} or die $!;
      print $of $html; close $of;
    '
    if [[ "$AUTO_OPEN" == "true" ]] && command -v open >/dev/null 2>&1; then
      open "$OUT_HTML" >/dev/null 2>&1 || true
    fi
  else
    echo "Warning: HTML template not found at $TEMPLATE_PATH; skipped HTML output." >&2
  fi
fi
