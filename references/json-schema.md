# Normalized Snapshot JSON Schema (`v1.0`)

Both `scripts/scan_mac.sh` and `scripts/scan_win.ps1` emit this identical schema so `SKILL.md` and `templates/report.html` work cross-platform with zero branching.

## Top-Level Fields

| Field | Type | Description |
| :--- | :--- | :--- |
| `schema_version` | string | Always `"1.0"`. |
| `lang` | string | ISO 639-1 language code for report localization (e.g., `"en"`, `"ar"`, `"es"`, `"fr"`, `"de"`, `"pt"`, `"tr"`, `"ru"`, `"zh"`, `"ja"`). Auto-detected from OS locale when omitted. |
| `generated_at` | string | ISO-8601 UTC timestamp. |
| `scan_duration_ms` | number | Wall-clock duration of the scan in milliseconds. |
| `comparison` | object \| null | Optional Before → After diff populated when `--compare PREV_JSON` / `-CompareJson` is passed: `{ previous_generated_at, disk_free_delta_bytes, swap_used_delta_bytes, ram_available_delta_bytes, previous_safe_bytes, current_safe_bytes, resolved_items[], changed_items[] }`. |
| `os` | object | `{ platform ("macos"\|"windows"), name, version, arch, is_elevated, uptime_seconds }`. Hostname is intentionally omitted for privacy. |
| `verdict` | object | `{ code, summary, disk_status, ram_status }`. `code` is one of `HEALTHY`, `STORAGE_TIGHT`, `MEMORY_PRESSURED`, `BOTH_CRITICAL`. Status values: `OK`, `WARN`, `CRITICAL`. |
| `storage` | object | `{ volumes[], snapshots, findings[], home_top_dirs[], stale_project_deps[], large_files[] }`. |
| `ram` | object | `{ total_bytes, available_bytes, used_bytes, active_or_in_use_bytes, wired_or_kernel_bytes, cached_or_standby_bytes, compressed_bytes, nonpaged_pool_bytes, committed_bytes, commit_limit_bytes, pages_per_sec, pageouts_total, swap_total_bytes, swap_used_bytes, pressure_level, pressure_free_pct, metric_basis, top_apps[], suspect_processes[], startup_items[], vm_configs[] }`. |
| `leave_alone` | array | `[{ name, bytes, why }]` — healthy/OS-managed items explicitly highlighted so users do not touch them. |
| `warnings` | array | `[{ code, scope, message }]` — e.g., `permission_denied`, `requires_elevation`, `partial_scan`, `cloud_placeholder`, `perf_counter_fallback`. |

## Storage Findings (`storage.findings[]`)

```json
{
  "id": "S1",
  "category": "package_cache",
  "title": "Homebrew download cache",
  "path": "~/Library/Caches/Homebrew",
  "bytes": 2147483648,
  "size_basis": "allocated",
  "tier": "SAFE_AUTO",
  "reversible": true,
  "impact_note": "Safe to clear; re-downloads only if reinstalling packages.",
  "official_command": "brew cleanup --prune=all -n",
  "execute_command": "brew cleanup --prune=all",
  "requires_app_quit": [],
  "requires_elevation": false,
  "cloud_placeholder": false,
  "confidence": "high",
  "persistence": "recurs_slowly",
  "note": ""
}
```

### Enum Values

- **`tier`**: `SAFE_AUTO` | `REVIEW_REVERSIBLE` | `HIGH_IMPACT` | `NEVER_TOUCH`
- **`size_basis`**:
  - `allocated` — actual disk blocks consumed (macOS `du -sk`, respects sparse files; note APFS clone caveat).
  - `apparent` — logical file bytes (Windows default; cloud placeholders excluded/flagged).
  - `reported` — reported by OS tool (`diskutil`, `DISM`, `Win32_LogicalDisk`).
- **`category`**: `os_temp`, `browser_cache`, `electron_cache`, `package_cache`, `dev_build`, `simulator_vm`, `ai_model`, `docker`, `chat_media`, `logs_dumps`, `trash`, `large_download`, `stale_project_dep`, `os_managed`, `app_support_review`, `cloud_placeholder`.
- **`persistence`**: `one_time` | `recurs_slowly` | `persistent_config`.
- **`confidence`**: `high` | `medium` | `low`.

## RAM Fields

- **`metric_basis`**:
  - `phys_footprint` (macOS `top -stats mem`, matching Activity Monitor's Memory column).
  - `rss_grouped` (macOS fallback if `top` parsing fails).
  - `working_set_private` (Windows `Win32_PerfFormattedData_PerfProc_Process.WorkingSetPrivate`, matching Task Manager).
  - `private_bytes_fallback` (Windows fallback if perf counters are unavailable).
- **`pressure_level`**: `NORMAL` | `WARN` | `CRITICAL` | `UNKNOWN`.
- **`top_apps[].classification`**: `user_app` | `browser` | `dev_tool` | `vm_container` | `ai_runtime` | `os_critical` | `security_mdm` | `background_agent`.

## Verdict Thresholds (Default)

- **Disk (`disk_status`)**:
  - `CRITICAL`: boot volume `< 10%` free **or** `< 15 GB` free
  - `WARN`: boot volume `< 20%` free **or** `< 30 GB` free
  - `OK`: otherwise
- **RAM (`ram_status`)**:
  - `CRITICAL`: `pressure_level == "CRITICAL"` **or** (available `< 10%` and active swap/pagefile pressure) **or** `nonpaged_pool_bytes > 2 GB`
  - `WARN`: `pressure_level == "WARN"` **or** (macOS swap used `> 1 GB` / Windows commit ratio `> 85%`) **or** `nonpaged_pool_bytes > 1 GB`
  - `OK`: otherwise
- **Combined (`verdict.code`)**:
  - Both `WARN`/`CRITICAL` (with at least one `CRITICAL` or both `WARN` and tight) → `BOTH_CRITICAL` if either is `CRITICAL`, else check primary issue:
    - Disk `WARN`/`CRITICAL` and RAM `OK` → `STORAGE_TIGHT`
    - RAM `WARN`/`CRITICAL` and Disk `OK` → `MEMORY_PRESSURED`
    - Both `OK` → `HEALTHY`
    - Both `WARN` → `BOTH_CRITICAL` (signals dual attention needed)
