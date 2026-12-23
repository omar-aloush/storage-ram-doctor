# Storage & RAM Doctor — Read-only Windows Scanner (PowerShell 5.1+)
# Zero external dependencies, NO Add-Type C# compilation (avoids AV/EDR alerts),
# NO python calls (avoids Microsoft Store alias popup).
# Contains ZERO deletion, kill, registry-write, or elevation-prompt commands.

[CmdletBinding()]
param(
    [string]$OutJson = "",
    [string]$OutHtml = "",
    [string]$TemplatePath = "",
    [string]$Lang = "auto",
    [string]$CompareJson = "",
    [switch]$Open,
    [int]$LargeMB = 500,
    [int]$StaleDays = 30,
    [switch]$IncludeSlowAdmin
)

if ($Lang -eq "auto" -or [string]::IsNullOrEmpty($Lang)) {
    try { $Lang = (Get-Culture).TwoLetterISOLanguageName.ToLowerInvariant() } catch { $Lang = "en" }
    if ([string]::IsNullOrEmpty($Lang)) { $Lang = "en" }
} else {
    $Lang = ($Lang.ToLowerInvariant() -split '[-_]')[0]
}

$ErrorActionPreference = "SilentlyContinue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$sw = [System.Diagnostics.Stopwatch]::StartNew()

$FILE_ATTR_OFFLINE = 0x00001000
$FILE_ATTR_REPARSE = 0x00000400
$FILE_ATTR_RECALL_ON_OPEN = 0x00040000
$FILE_ATTR_RECALL_ON_DATA = 0x00400000

$warnings = New-Object System.Collections.Generic.List[object]
$findings = New-Object System.Collections.Generic.List[object]
$homeTopDirs = New-Object System.Collections.Generic.List[object]
$largeFiles = New-Object System.Collections.Generic.List[object]
$staleDeps = New-Object System.Collections.Generic.List[object]
$startupItems = New-Object System.Collections.Generic.List[object]
$vmConfigs = New-Object System.Collections.Generic.List[object]
$volumes = New-Object System.Collections.Generic.List[object]

$script:FindingSeq = 0

function Format-DisplayPath {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return "" }
    $up = $env:USERPROFILE
    if ($up -and $Path.StartsWith($up, [System.StringComparison]::OrdinalIgnoreCase)) {
        return "%USERPROFILE%" + $Path.Substring($up.Length)
    }
    return $Path
}

function Add-WarningItem {
    param([string]$Code, [string]$Scope, [string]$Message)
    $warnings.Add([pscustomobject]@{
        code    = $Code
        scope   = (Format-DisplayPath $Scope)
        message = $Message
    }) | Out-Null
}

function Test-IsReparsePoint {
    param([System.IO.FileSystemInfo]$Item)
    if ($null -eq $Item) { return $false }
    return (([int]$Item.Attributes -band $FILE_ATTR_REPARSE) -ne 0)
}

function Test-IsCloudPlaceholder {
    param([System.IO.FileSystemInfo]$Item)
    if ($null -eq $Item) { return $false }
    $attr = [int]$Item.Attributes
    if (($attr -band $FILE_ATTR_OFFLINE) -ne 0) { return $true }
    if (($attr -band $FILE_ATTR_RECALL_ON_OPEN) -ne 0) { return $true }
    if (($attr -band $FILE_ATTR_RECALL_ON_DATA) -ne 0) { return $true }
    return $false
}

# Safe iterative directory sizer: skips junctions/symlinks/reparse points and cloud placeholders!
function Get-SafeDirectorySize {
    param(
        [string]$RootPath,
        [int]$MaxFiles = 40000
    )
    $result = @{ Bytes = [int64]0; Denied = $false; CloudSkipped = 0; Truncated = $false }
    if ([string]::IsNullOrEmpty($RootPath) -or -not (Test-Path -LiteralPath $RootPath)) {
        return $result
    }
    try {
        $rootInfo = Get-Item -LiteralPath $RootPath -Force -ErrorAction Stop
    } catch {
        $result.Denied = $true
        return $result
    }
    if (-not $rootInfo.PSIsContainer) {
        if (Test-IsCloudPlaceholder $rootInfo) {
            $result.CloudSkipped = 1
        } else {
            $result.Bytes = [int64]$rootInfo.Length
        }
        return $result
    }
    if (Test-IsReparsePoint $rootInfo) {
        return $result
    }

    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($rootInfo.FullName)
    $fileCount = 0

    while ($stack.Count -gt 0) {
        $cur = $stack.Pop()
        try {
            $dirObj = New-Object System.IO.DirectoryInfo($cur)
            $entries = $dirObj.EnumerateFileSystemInfos()
            foreach ($entry in $entries) {
                if (Test-IsReparsePoint $entry) { continue }
                if ($entry -is [System.IO.DirectoryInfo]) {
                    $stack.Push($entry.FullName)
                } elseif ($entry -is [System.IO.FileInfo]) {
                    if (Test-IsCloudPlaceholder $entry) {
                        $result.CloudSkipped += 1
                        continue
                    }
                    $result.Bytes += [int64]$entry.Length
                    $fileCount += 1
                    if ($fileCount -ge $MaxFiles) {
                        $result.Truncated = $true
                        return $result
                    }
                }
            }
        } catch [System.UnauthorizedAccessException] {
            $result.Denied = $true
        } catch {
            # Ignore transient locked/deleted files during read-only scan
        }
    }
    return $result
}

function Add-FindingItem {
    param(
        [string]$Path,
        [string]$Category,
        [string]$Title,
        [string]$Tier,
        [bool]$Reversible,
        [string]$ImpactNote,
        [string]$OfficialCmd = "",
        [string]$ExecuteCmd = "",
        [string[]]$RequiresAppQuit = @(),
        [bool]$RequiresElevation = $false,
        [string]$Confidence = "high",
        [string]$Persistence = "recurs_slowly",
        [int64]$MinBytes = 52428800,
        [string]$Note = ""
    )
    if ([string]::IsNullOrEmpty($Path) -or -not (Test-Path -LiteralPath $Path)) { return }
    $sz = Get-SafeDirectorySize -RootPath $Path
    if ($sz.Denied -and $sz.Bytes -eq 0) {
        Add-WarningItem "permission_denied" $Path "Access denied (may require elevation or protected folder)."
        return
    }
    if ($sz.Bytes -lt $MinBytes) { return }

    $script:FindingSeq += 1
    $prefix = "Y"
    switch ($Tier) {
        "SAFE_AUTO"         { $prefix = "S" }
        "REVIEW_REVERSIBLE" { $prefix = "Y" }
        "HIGH_IMPACT"       { $prefix = "H" }
        "NEVER_TOUCH"       { $prefix = "N" }
    }
    $extraNote = $Note
    if ($sz.Truncated) {
        if ($extraNote) { $extraNote += " " }
        $extraNote += "Partial lower-bound estimate (large file count cap reached)."
    }
    if ($sz.CloudSkipped -gt 0) {
        if ($extraNote) { $extraNote += " " }
        $extraNote += "Excluded $($sz.CloudSkipped) cloud-only placeholder file(s)."
    }

    $findings.Add([pscustomobject]@{
        id                 = "$prefix$($script:FindingSeq)"
        category           = $Category
        title              = $Title
        path               = (Format-DisplayPath $Path)
        bytes              = [int64]$sz.Bytes
        size_basis         = "apparent"
        tier               = $Tier
        reversible         = $Reversible
        impact_note        = $ImpactNote
        official_command   = $(if ($OfficialCmd) { $OfficialCmd } else { $null })
        execute_command    = $(if ($ExecuteCmd) { $ExecuteCmd } else { $null })
        requires_app_quit  = @($RequiresAppQuit)
        requires_elevation = $RequiresElevation
        cloud_placeholder  = $false
        confidence         = $Confidence
        persistence        = $Persistence
        note               = $extraNote
    }) | Out-Null
}

# 1. OS metadata & elevation check
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$isElevated = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$osCim = Get-CimInstance -ClassName Win32_OperatingSystem
$osName = "Windows"
$osVer = [Environment]::OSVersion.Version.ToString()
$uptimeSec = 0
if ($null -ne $osCim) {
    if ($osCim.Caption) { $osName = $osCim.Caption.Trim() }
    if ($osCim.Version) { $osVer = $osCim.Version }
    if ($osCim.LastBootUpTime) {
        $uptimeSec = [int64]((Get-Date) - $osCim.LastBootUpTime).TotalSeconds
        if ($uptimeSec -lt 0) { $uptimeSec = 0 }
    }
}
$osArch = $env:PROCESSOR_ARCHITECTURE
if (-not $osArch) { $osArch = "unknown" }

# 2. Storage Volumes (boot volume deep-audited, others summarized)
$sysDrive = $env:SystemDrive
if (-not $sysDrive) { $sysDrive = "C:" }
$disks = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType=3"
foreach ($d in @($disks)) {
    if ($null -eq $d -or -not $d.Size) { continue }
    $total = [int64]$d.Size
    $free = [int64]$d.FreeSpace
    $used = $total - $free
    if ($used -lt 0) { $used = 0 }
    $isBoot = ($d.DeviceID.ToUpperInvariant() -eq $sysDrive.ToUpperInvariant())
    $pct = 0.0
    if ($total -gt 0) { $pct = [math]::Round(($free / $total) * 100.0, 1) }
    $lbl = $d.VolumeName
    if ([string]::IsNullOrEmpty($lbl)) { $lbl = $d.DeviceID }
    $volumes.Add([pscustomobject]@{
        mount           = ($d.DeviceID + "\")
        label           = $lbl
        fs              = $(if ($d.FileSystem) { $d.FileSystem } else { "NTFS" })
        is_boot         = $isBoot
        total_bytes     = $total
        used_bytes      = $used
        free_bytes      = $free
        available_bytes = $free
        purgeable_bytes = [int64]0
        free_pct        = $pct
    }) | Out-Null
}

# 3. Targeted high-yield storage probes (env vars ONLY — localized-Windows safe!)
$localApp = $env:LOCALAPPDATA
$roamingApp = $env:APPDATA
$winDir = $env:SystemRoot
$progData = $env:ProgramData
$userProf = $env:USERPROFILE

# OS temp & crash dumps
if ($env:TEMP) {
    Add-FindingItem -Path $env:TEMP -Category "os_temp" -Title "User Temp folder" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Temporary files only; skip in-use/locked files automatically." `
        -ExecuteCmd 'Get-ChildItem -LiteralPath $env:TEMP -Force | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-2) } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue' `
        -MinBytes 52428800
}
if ($localApp) {
    Add-FindingItem -Path (Join-Path $localApp "CrashDumps") -Category "logs_dumps" -Title "App crash dumps" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Safe unless actively debugging recent app crashes." -MinBytes 20971520
}
if ($winDir) {
    $winTemp = Join-Path $winDir "Temp"
    Add-FindingItem -Path $winTemp -Category "os_temp" -Title "Windows Temp folder" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "System temp files; requires admin to clean." -RequiresElevation $true -MinBytes 52428800
    Add-FindingItem -Path (Join-Path $winDir "SoftwareDistribution\Download") -Category "os_temp" -Title "Windows Update download cache" -Tier "REVIEW_REVERSIBLE" -Reversible $true `
        -ImpactNote "Prefer Settings -> Storage -> Temporary files or Disk Cleanup instead of manual removal." -RequiresElevation $true -MinBytes 209715200
    Add-FindingItem -Path (Join-Path $winDir "Minidump") -Category "logs_dumps" -Title "BSOD kernel minidumps" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Safe unless troubleshooting recent blue screens." -RequiresElevation $true -MinBytes 20971520
}
if ($progData) {
    Add-FindingItem -Path (Join-Path $progData "Microsoft\Windows\WER\ReportArchive") -Category "logs_dumps" -Title "Windows Error Reporting archive" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Archived crash telemetry reports only." -RequiresElevation $true -MinBytes 20971520
}

# OS-managed root files (NEVER delete directly!)
$hiberPath = Join-Path ($sysDrive + "\") "hiberfil.sys"
if (Test-Path -LiteralPath $hiberPath) {
    $hf = Get-Item -LiteralPath $hiberPath -Force
    if ($null -ne $hf -and $hf.Length -ge 524288000) {
        $script:FindingSeq += 1
        $findings.Add([pscustomobject]@{
            id                 = "Y$($script:FindingSeq)"
            category           = "os_managed"
            title              = "Windows hibernation file (hiberfil.sys)"
            path               = $hiberPath
            bytes              = [int64]$hf.Length
            size_basis         = "reported"
            tier               = "REVIEW_REVERSIBLE"
            reversible         = $true
            impact_note        = "Do NOT delete manually. Use 'powercfg /h /type reduced' (keeps Fast Startup) or 'powercfg /h off' (disables Hibernate & Fast Startup)."
            official_command   = "powercfg /a"
            execute_command    = "powercfg /h /type reduced"
            requires_app_quit  = @()
            requires_elevation = $true
            cloud_placeholder  = $false
            confidence         = "high"
            persistence        = "persistent_config"
            note               = "Reversible via 'powercfg /h on'."
        }) | Out-Null
    }
}
$pagePath = Join-Path ($sysDrive + "\") "pagefile.sys"
if (Test-Path -LiteralPath $pagePath) {
    $pf = Get-Item -LiteralPath $pagePath -Force
    if ($null -ne $pf -and $pf.Length -ge 524288000) {
        $script:FindingSeq += 1
        $findings.Add([pscustomobject]@{
            id                 = "N$($script:FindingSeq)"
            category           = "os_managed"
            title              = "Windows pagefile (pagefile.sys)"
            path               = $pagePath
            bytes              = [int64]$pf.Length
            size_basis         = "reported"
            tier               = "NEVER_TOUCH"
            reversible         = $false
            impact_note        = "OS-managed virtual memory. Never delete or blindly disable (breaks crash dumps & causes OOM crashes)."
            official_command   = $null
            execute_command    = $null
            requires_app_quit  = @()
            requires_elevation = $true
            cloud_placeholder  = $false
            confidence         = "high"
            persistence        = "persistent_config"
            note               = ""
        }) | Out-Null
    }
}
$winOld = Join-Path ($sysDrive + "\") "Windows.old"
if (Test-Path -LiteralPath $winOld) {
    Add-FindingItem -Path $winOld -Category "os_managed" -Title "Previous Windows build (Windows.old)" -Tier "HIGH_IMPACT" -Reversible $false `
        -ImpactNote "Needed to roll back the latest Windows upgrade. Remove only via Settings -> Storage -> Temporary files." -RequiresElevation $true -Persistence "one_time" -MinBytes 524288000
}

# Optional elevated WinSxS DISM analysis (NEVER delete WinSxS directly!)
if ($IncludeSlowAdmin -and $isElevated) {
    $dismOut = dism /Online /Cleanup-Image /AnalyzeComponentStore 2>$null
    if ($dismOut) {
        $rec = ($dismOut | Select-String -Pattern "Component Store Cleanup Recommended\s*:\s*(.+)$")
        $reclaim = ($dismOut | Select-String -Pattern "Backups and Disabled Features\s*:\s*(.+)$")
        $msg = "DISM component store checked."
        if ($rec) { $msg += " Cleanup recommended: $($rec.Matches[0].Groups[1].Value.Trim())." }
        if ($reclaim) { $msg += " Reclaimable: $($reclaim.Matches[0].Groups[1].Value.Trim())." }
        Add-WarningItem "dism_winsxs" "$winDir\WinSxS" $msg
    }
} elseif (-not $isElevated) {
    Add-WarningItem "requires_elevation" "$winDir\WinSxS" "Skipped admin-only checks (DISM Component Store, Delivery Optimization, system temp). Run elevated with -IncludeSlowAdmin if desired."
}

# Package manager & dev/AI caches
if ($localApp) {
    Add-FindingItem -Path (Join-Path $localApp "npm-cache") -Category "package_cache" -Title "npm download cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Regenerates on next npm install." -ExecuteCmd "npm cache clean --force"
    Add-FindingItem -Path (Join-Path $localApp "pnpm\store") -Category "package_cache" -Title "pnpm store" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Prune removes unreferenced packages only." -ExecuteCmd "pnpm store prune" -MinBytes 104857600
    Add-FindingItem -Path (Join-Path $localApp "Yarn\Cache") -Category "package_cache" -Title "Yarn cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Regenerates on install." -ExecuteCmd "yarn cache clean"
    Add-FindingItem -Path (Join-Path $localApp "pip\Cache") -Category "package_cache" -Title "pip download cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Regenerates on next pip install." -ExecuteCmd "pip cache purge"
    Add-FindingItem -Path (Join-Path $localApp "uv\cache") -Category "package_cache" -Title "uv Python cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Regenerates on next uv run." -ExecuteCmd "uv cache clean"
    Add-FindingItem -Path (Join-Path $localApp "go-build") -Category "package_cache" -Title "Go build cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Rebuilds automatically." -ExecuteCmd "go clean -cache" -MinBytes 104857600
    Add-FindingItem -Path (Join-Path $localApp "NuGet\v3-cache") -Category "package_cache" -Title "NuGet HTTP cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Safe download cache only." -ExecuteCmd "dotnet nuget locals http-cache --clear"
    Add-FindingItem -Path (Join-Path $localApp "ms-playwright") -Category "dev_build" -Title "Playwright browsers" -Tier "REVIEW_REVERSIBLE" -Reversible $true `
        -ImpactNote "Re-download anytime via npx playwright install." -Persistence "one_time" -MinBytes 104857600

    # GPU shader caches
    Add-FindingItem -Path (Join-Path $localApp "NVIDIA\DXCache") -Category "os_temp" -Title "NVIDIA DXCache shader cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Rebuilt automatically (brief stutter on first game launch)." -MinBytes 104857600
    Add-FindingItem -Path (Join-Path $localApp "NVIDIA\GLCache") -Category "os_temp" -Title "NVIDIA GLCache shader cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Rebuilt automatically." -MinBytes 104857600
    Add-FindingItem -Path (Join-Path $localApp "AMD\DxCache") -Category "os_temp" -Title "AMD DXCache shader cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Rebuilt automatically." -MinBytes 104857600
    Add-FindingItem -Path (Join-Path $localApp "D3DSCache") -Category "os_temp" -Title "Direct3D shader cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Rebuilt automatically." -MinBytes 104857600

    # Winget cache
    $wingetPkgs = Get-ChildItem -LiteralPath (Join-Path $localApp "Packages") -Directory -Filter "Microsoft.DesktopAppInstaller_*"
    foreach ($wp in @($wingetPkgs)) {
        Add-FindingItem -Path (Join-Path $wp.FullName "LocalCache") -Category "package_cache" -Title "Winget download cache" -Tier "SAFE_AUTO" -Reversible $true `
            -ImpactNote "Download cache only; installed apps stay intact." -MinBytes 52428800
    }
    if ($env:TEMP) {
        Add-FindingItem -Path (Join-Path $env:TEMP "WinGet") -Category "package_cache" -Title "Winget temp installers" -Tier "SAFE_AUTO" -Reversible $true `
            -ImpactNote "Old installer downloads only." -MinBytes 52428800
    }

    # Browser caches ONLY (never Default root / Cookies / Login Data / Bookmarks / Extensions!)
    $browserRoots = @(
        @{ Name = "Google Chrome"; Path = (Join-Path $localApp "Google\Chrome\User Data\Default"); Quit = "chrome" },
        @{ Name = "Microsoft Edge"; Path = (Join-Path $localApp "Microsoft\Edge\User Data\Default"); Quit = "msedge" },
        @{ Name = "Brave Browser"; Path = (Join-Path $localApp "BraveSoftware\Brave-Browser\User Data\Default"); Quit = "brave" }
    )
    foreach ($br in $browserRoots) {
        foreach ($sub in @("Cache\Cache_Data", "Code Cache", "GPUCache")) {
            $cp = Join-Path $br.Path $sub
            Add-FindingItem -Path $cp -Category "browser_cache" -Title "$($br.Name) ($sub)" -Tier "SAFE_AUTO" -Reversible $true `
                -ImpactNote "Cache subfolder only — keeps bookmarks, passwords, cookies, and sessions." `
                -RequiresAppQuit @($br.Quit) -MinBytes 52428800
        }
    }
}

if ($roamingApp) {
    foreach ($eApp in @(
        @{ Name = "VS Code"; Base = (Join-Path $roamingApp "Code"); Subs = @("Cache", "CachedData", "CachedExtensionVSIXs", "GPUCache"); Quit = "Code" },
        @{ Name = "Slack"; Base = (Join-Path $roamingApp "Slack"); Subs = @("Cache", "Code Cache", "GPUCache"); Quit = "slack" },
        @{ Name = "Discord"; Base = (Join-Path $roamingApp "discord"); Subs = @("Cache", "Code Cache", "GPUCache"); Quit = "Discord" }
    )) {
        foreach ($sub in $eApp.Subs) {
            Add-FindingItem -Path (Join-Path $eApp.Base $sub) -Category "electron_cache" -Title "$($eApp.Name) ($sub)" -Tier "SAFE_AUTO" -Reversible $true `
                -ImpactNote "Cache only — stays signed in and preserves settings." -RequiresAppQuit @($eApp.Quit) -MinBytes 52428800
        }
    }
}

if ($userProf) {
    Add-FindingItem -Path (Join-Path $userProf ".cargo\registry\cache") -Category "package_cache" -Title "Cargo crate cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Re-downloads crates on build." -MinBytes 104857600
    Add-FindingItem -Path (Join-Path $userProf ".gradle\caches") -Category "dev_build" -Title "Gradle caches" -Tier "REVIEW_REVERSIBLE" -Reversible $true `
        -ImpactNote "Re-downloading dependencies may take minutes." -MinBytes 209715200
    Add-FindingItem -Path (Join-Path $userProf ".m2\repository") -Category "dev_build" -Title "Maven local repository" -Tier "REVIEW_REVERSIBLE" -Reversible $true `
        -ImpactNote "Re-downloads on build; confirm offline work isn't needed." -MinBytes 209715200
    Add-FindingItem -Path (Join-Path $userProf ".nuget\packages") -Category "dev_build" -Title "NuGet global packages" -Tier "REVIEW_REVERSIBLE" -Reversible $true `
        -ImpactNote "Safe to restore later via dotnet restore." -MinBytes 209715200
    Add-FindingItem -Path (Join-Path $userProf "scoop\cache") -Category "package_cache" -Title "Scoop download cache" -Tier "SAFE_AUTO" -Reversible $true `
        -ImpactNote "Old installer cache only." -ExecuteCmd "scoop cache rm *" -MinBytes 52428800
    Add-FindingItem -Path (Join-Path $userProf ".android\avd") -Category "simulator_vm" -Title "Android Virtual Devices" -Tier "HIGH_IMPACT" -Reversible $false `
        -ImpactNote "Contains emulator OS images & app state." -Persistence "one_time" -MinBytes 524288000

    # Local AI models (HIGH_IMPACT)
    Add-FindingItem -Path (Join-Path $userProf ".ollama\models") -Category "ai_model" -Title "Ollama local LLM models" -Tier "HIGH_IMPACT" -Reversible $false `
        -ImpactNote "Multi-GB weights; remove individually with ollama rm <model>." -OfficialCmd "ollama list" -Persistence "one_time" -MinBytes 209715200
    Add-FindingItem -Path (Join-Path $userProf ".cache\huggingface") -Category "ai_model" -Title "HuggingFace model cache" -Tier "HIGH_IMPACT" -Reversible $false `
        -ImpactNote "May contain multi-GB model weights." -Persistence "one_time" -MinBytes 209715200
    Add-FindingItem -Path (Join-Path $userProf ".lmstudio\models") -Category "ai_model" -Title "LM Studio models" -Tier "HIGH_IMPACT" -Reversible $false `
        -ImpactNote "Multi-GB model weights." -Persistence "one_time" -MinBytes 209715200
}

# 4. WSL2 & Docker VHDX discovery (BIGGEST hidden Windows dev bloat!)
if ($localApp) {
    $vhdxTargets = New-Object System.Collections.Generic.List[string]
    $dockerWsl = Join-Path $localApp "Docker\wsl"
    if (Test-Path -LiteralPath $dockerWsl) {
        Get-ChildItem -LiteralPath $dockerWsl -Recurse -Filter "*.vhdx" -Force | ForEach-Object {
            if (-not (Test-IsReparsePoint $_)) { $vhdxTargets.Add($_.FullName) | Out-Null }
        }
    }
    $pkgsDir = Join-Path $localApp "Packages"
    if (Test-Path -LiteralPath $pkgsDir) {
        Get-ChildItem -LiteralPath $pkgsDir -Directory -Force | ForEach-Object {
            $ext4 = Join-Path $_.FullName "LocalState\ext4.vhdx"
            if (Test-Path -LiteralPath $ext4) { $vhdxTargets.Add($ext4) | Out-Null }
        }
    }
    foreach ($vp in $vhdxTargets) {
        $vi = Get-Item -LiteralPath $vp -Force
        if ($null -ne $vi -and $vi.Length -ge 209715200) {
            $script:FindingSeq += 1
            $findings.Add([pscustomobject]@{
                id                 = "H$($script:FindingSeq)"
                category           = "docker"
                title              = "WSL2 / Docker virtual disk ($($vi.Name))"
                path               = (Format-DisplayPath $vp)
                bytes              = [int64]$vi.Length
                size_basis         = "apparent"
                tier               = "REVIEW_REVERSIBLE"
                reversible         = $true
                impact_note        = "VHDX grows automatically but never auto-shrinks! Clean inside Linux/Docker first, run 'wsl --shutdown', then compact via Optimize-VHD or diskpart (Admin). Never delete this file."
                official_command   = "docker system df"
                execute_command    = $null
                requires_app_quit  = @("Docker Desktop", "vmmemWSL")
                requires_elevation = $true
                cloud_placeholder  = $false
                confidence         = "high"
                persistence        = "persistent_config"
                note               = "Check 'wsl --manage <Distro> --set-sparse true' on modern WSL2."
            }) | Out-Null
        }
    }
}

# 5. Privacy-safe user profile top-level summary + Downloads large files (skip cloud placeholders!)
if ($userProf -and (Test-Path -LiteralPath $userProf)) {
    Get-ChildItem -LiteralPath $userProf -Directory -Force | ForEach-Object {
        if (Test-IsReparsePoint $_) { return }
        $name = $_.Name
        if ($name -in @("AppData", "OneDrive") -or $name.StartsWith(".")) { return }
        $tier = "REVIEW_REVERSIBLE"
        $note = "Inspect manually before changing."
        if ($name -in @("Desktop", "Documents", "Pictures", "Videos", "Music", "Favorites", "Saved Games")) {
            $tier = "NEVER_TOUCH"
            $note = "Personal user folder — never auto-cleaned."
        } elseif ($name -eq "Downloads") {
            $note = "Review large_files list; move unwanted items to Recycle Bin."
        }
        $sz = Get-SafeDirectorySize -RootPath $_.FullName -MaxFiles 15000
        if ($sz.Bytes -ge 104857600) {
            $homeTopDirs.Add([pscustomobject]@{
                name  = $name
                bytes = [int64]$sz.Bytes
                tier  = $tier
                note  = $note
            }) | Out-Null
        }
    }

    $dlDir = Join-Path $userProf "Downloads"
    if (Test-Path -LiteralPath $dlDir) {
        $lfSeq = 0
        $minBytesLF = [int64]$LargeMB * 1048576
        Get-ChildItem -LiteralPath $dlDir -File -Recurse -Depth 2 -Force | Where-Object {
            -not (Test-IsReparsePoint $_) -and -not (Test-IsCloudPlaceholder $_) -and $_.Length -ge $minBytesLF
        } | Sort-Object Length -Descending | Select-Object -First 30 | ForEach-Object {
            $lfSeq += 1
            $age = [int]((Get-Date) - $_.LastWriteTime).TotalDays
            if ($age -lt 0) { $age = 0 }
            $largeFiles.Add([pscustomobject]@{
                id                = "Y_LF$lfSeq"
                path              = (Format-DisplayPath $_.FullName)
                bytes             = [int64]$_.Length
                age_days          = $age
                cloud_placeholder = $false
                tier              = "REVIEW_REVERSIBLE"
            }) | Out-Null
        }
    }
}

# 6. Stale project deps (node_modules, target, .venv, venv) in common dev roots
$depSeq = 0
$devRoots = @("Developer", "Projects", "Code", "Workspace", "dev", "repos", "src") | ForEach-Object {
    if ($userProf) { Join-Path $userProf $_ }
} | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
$depTargets = @("node_modules", "target", ".venv", "venv")

foreach ($root in $devRoots) {
    $q = New-Object System.Collections.Generic.Queue[object]
    $q.Enqueue(@{ Path = $root; Depth = 0 })
    while ($q.Count -gt 0 -and $depSeq -lt 20) {
        $cur = $q.Dequeue()
        if ($cur.Depth -ge 4) { continue }
        Get-ChildItem -LiteralPath $cur.Path -Directory -Force | ForEach-Object {
            if (Test-IsReparsePoint $_) { return }
            if ($depTargets -contains $_.Name) {
                $parentAge = [int]((Get-Date) - $_.Parent.LastWriteTime).TotalDays
                if ($parentAge -ge $StaleDays) {
                    $sz = Get-SafeDirectorySize -RootPath $_.FullName -MaxFiles 25000
                    if ($sz.Bytes -ge 104857600) {
                        $depSeq += 1
                        $staleDeps.Add([pscustomobject]@{
                            id       = "Y_DEP$depSeq"
                            kind     = $_.Name
                            path     = (Format-DisplayPath $_.FullName)
                            bytes    = [int64]$sz.Bytes
                            age_days = $parentAge
                            tier     = "REVIEW_REVERSIBLE"
                        }) | Out-Null
                    }
                }
            } else {
                $q.Enqueue(@{ Path = $_.FullName; Depth = ($cur.Depth + 1) })
            }
        }
    }
}

# 7. RAM, Commit Charge, Pagefile, and Nonpaged Pool (kernel/driver leak detection!)
$ramTotal = [int64]0
$ramAvail = [int64]0
$ramCached = [int64]0
$nonpaged = $null
$committed = $null
$commitLimit = $null
$pagesPerSec = $null
$swapTotal = [int64]0
$swapUsed = [int64]0

if ($null -ne $osCim) {
    $ramTotal = [int64]$osCim.TotalVisibleMemorySize * 1024
    $ramAvail = [int64]$osCim.FreePhysicalMemory * 1024
}

$memPerf = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Memory
if ($null -ne $memPerf) {
    if ($memPerf.AvailableBytes -gt 0) { $ramAvail = [int64]$memPerf.AvailableBytes }
    $ramCached = [int64]$memPerf.StandbyCacheNormalPriorityBytes + [int64]$memPerf.StandbyCacheReserveBytes + [int64]$memPerf.StandbyCacheCoreBytes
    $nonpaged = [int64]$memPerf.PoolNonpagedBytes
    $committed = [int64]$memPerf.CommittedBytes
    $commitLimit = [int64]$memPerf.CommitLimit
    $pagesPerSec = [int64]$memPerf.PagesPersec
} else {
    Add-WarningItem "perf_counter_fallback" "Memory" "Windows performance counters unavailable; nonpaged pool / standby breakdown limited."
}

$ramUsed = $ramTotal - $ramAvail
if ($ramUsed -lt 0) { $ramUsed = 0 }

$pfPerf = Get-CimInstance -ClassName Win32_PageFileUsage
foreach ($p in @($pfPerf)) {
    if ($null -eq $p) { continue }
    $swapTotal += [int64]$p.AllocatedBaseSize * 1048576
    $swapUsed += [int64]$p.CurrentUsage * 1048576
}

$availPct = 0
if ($ramTotal -gt 0) { $availPct = [int][math]::Round(($ramAvail / $ramTotal) * 100.0) }
$commitRatio = 0.0
if ($commitLimit -and $commitLimit -gt 0) { $commitRatio = $committed / $commitLimit }

$pressure = "NORMAL"
if ($availPct -lt 10 -and ($commitRatio -gt 0.9 -or ($pagesPerSec -ne $null -and $pagesPerSec -gt 500))) {
    $pressure = "CRITICAL"
} elseif ($nonpaged -ne $null -and $nonpaged -gt 2147483648) {
    $pressure = "CRITICAL"
} elseif ($availPct -lt 20 -or $commitRatio -gt 0.85 -or ($nonpaged -ne $null -and $nonpaged -gt 1073741824)) {
    $pressure = "WARN"
}

# 8. Process memory grouped by app (WorkingSetPrivate matches Task Manager!)
$metricBasis = "working_set_private"
$appGroups = @{}
$suspects = New-Object System.Collections.Generic.List[object]
$suspectSeq = 0

function Get-WinAppClass {
    param([string]$Name)
    $lc = $Name.ToLowerInvariant()
    $cls = "user_app"
    $prot = $false
    $note = ""
    if ($lc -match "^(system|idle|registry|memory compression|smss|csrss|wininit|winlogon|services|lsass|svchost|dwm|explorer|fontdrvhost|sihost|taskhostw|searchhost|startmenuexperiencehost|wmiprvse|spoolsv)$") {
        $cls = "os_critical"; $prot = $true
        if ($lc -eq "memory compression") { $note = "Healthy Windows feature compressing idle pages in RAM — never disable." }
    } elseif ($lc -match "msmpeng|nissrv|securityhealthservice|mssense|csfalcon|sentinel|zsatunnel|intune|cbdefense|cylance|tanium") {
        $cls = "security_mdm"; $prot = $true; $note = "Security / MDM agent — never disable."
    } elseif ($lc -match "^(chrome|msedge|brave|firefox|arc|opera|vivaldi)$") {
        $cls = "browser"
    } elseif ($lc -match "vmmem|docker|wsl|qemu|vmware|virtualbox") {
        $cls = "vm_container"
        if ($lc -match "vmmem") { $note = "WSL2 / Docker memory — cap via %USERPROFILE%\.wslconfig." }
    } elseif ($lc -match "ollama|llama-server|lm studio") {
        $cls = "ai_runtime"
    } elseif ($lc -match "^(code|cursor|windsurf|antigravity|devenv|idea64|pycharm64|webstorm64|rider64|datagrip64|dbeaver|postman|studio64|node|python|python3|java|go|ruby|tsserver|rust-analyzer)$") {
        $cls = "dev_tool"
    }
    return @{ Class = $cls; Protected = $prot; Note = $note }
}

$procPerf = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfProc_Process | Where-Object {
    $_.Name -ne "_Total" -and $_.Name -ne "Idle"
}
$procStartMap = @{}
Get-Process | ForEach-Object {
    $procStartMap[$_.Id] = $_
}

if (@($procPerf).Count -gt 0) {
    foreach ($pp in $procPerf) {
        $cleanName = ($pp.Name -replace '#\d+$', '')
        $mem = [int64]$pp.WorkingSetPrivate
        $cpu = [double]$pp.PercentProcessorTime
        $info = Get-WinAppClass $cleanName
        if (-not $appGroups.ContainsKey($cleanName)) {
            $appGroups[$cleanName] = [pscustomobject]@{
                name           = $cleanName
                process_count  = 0
                memory_bytes   = [int64]0
                cpu_pct        = 0.0
                classification = $info.Class
                note           = $info.Note
                is_protected   = $info.Protected
            }
        }
        $appGroups[$cleanName].process_count += 1
        $appGroups[$cleanName].memory_bytes += $mem
        $appGroups[$cleanName].cpu_pct = [math]::Round($appGroups[$cleanName].cpu_pct + $cpu, 1)

        # Suspect idle dev/runtime process
        if (-not $info.Protected -and $cleanName.ToLowerInvariant() -match "^(node|python|python3|java|ruby|go|tsserver|rust-analyzer)$") {
            $pObj = $procStartMap[[int]$pp.IDProcess]
            $elapsedStr = "unknown"
            $upSec = 0
            if ($null -ne $pObj -and $pObj.StartTime) {
                $span = (Get-Date) - $pObj.StartTime
                $upSec = [int64]$span.TotalSeconds
                $elapsedStr = ("{0}d {1:D2}:{2:D2}" -f $span.Days, $span.Hours, $span.Minutes)
            }
            if ($mem -ge 314572800 -and $upSec -ge 86400 -and $cpu -lt 1.0) {
                $suspectSeq += 1
                $suspects.Add([pscustomobject]@{
                    id           = "R$suspectSeq"
                    pid          = [int]$pp.IDProcess
                    name         = $cleanName
                    command_hint = $cleanName
                    memory_bytes = $mem
                    cpu_pct      = [math]::Round($cpu, 1)
                    elapsed      = $elapsedStr
                    reason       = "Idle dev/runtime process holding >=300 MB for >24h with near-zero CPU."
                    tier         = "REVIEW_REVERSIBLE"
                }) | Out-Null
            }
        }
    }
} else {
    $metricBasis = "private_bytes_fallback"
    Add-WarningItem "perf_counter_fallback" "Processes" "Used Get-Process PrivateMemorySize64 fallback."
    foreach ($p in (Get-Process)) {
        $cleanName = $p.ProcessName
        $mem = [int64]$p.PrivateMemorySize64
        $info = Get-WinAppClass $cleanName
        if (-not $appGroups.ContainsKey($cleanName)) {
            $appGroups[$cleanName] = [pscustomobject]@{
                name           = $cleanName
                process_count  = 0
                memory_bytes   = [int64]0
                cpu_pct        = 0.0
                classification = $info.Class
                note           = $info.Note
                is_protected   = $info.Protected
            }
        }
        $appGroups[$cleanName].process_count += 1
        $appGroups[$cleanName].memory_bytes += $mem
    }
}

$topApps = @($appGroups.Values | Sort-Object memory_bytes -Descending | Select-Object -First 15)
$suspectArr = @($suspects | Sort-Object memory_bytes -Descending)

# 9. Startup items (Win32_StartupCommand — read-only!)
$stSeq = 0
$startupCmds = Get-CimInstance -ClassName Win32_StartupCommand
foreach ($sc in @($startupCmds)) {
    if ($null -eq $sc -or -not $sc.Name) { continue }
    $stSeq += 1
    $prot = $false
    $tier = "REVIEW_REVERSIBLE"
    $note = "Disable safely via Task Manager -> Startup apps (reversible)."
    if ($sc.Name -match "SecurityHealth|Windows Defender|CrowdStrike|Sentinel|Zscaler|Intune|Realtek Audio") {
        $prot = $true; $tier = "NEVER_TOUCH"; $note = "Security / MDM / core driver helper — leave enabled."
    }
    $scope = "hkcu_run"
    if ($sc.Location -match "Startup") { $scope = "startup_folder" }
    elseif ($sc.Location -match "HKLM") { $scope = "hklm_run" }
    $startupItems.Add([pscustomobject]@{
        id           = "ST$stSeq"
        name         = $sc.Name
        scope        = $scope
        path         = $(if ($sc.Location) { $sc.Location } else { "" })
        is_protected = $prot
        running      = $false
        tier         = $tier
        note         = $note
    }) | Out-Null
}

# 10. .wslconfig check (HUGE Windows RAM optimization!)
$wslCfgPath = $(if ($userProf) { Join-Path $userProf ".wslconfig" } else { "" })
if ($wslCfgPath -and (Test-Path -LiteralPath $wslCfgPath)) {
    $rawCfg = Get-Content -LiteralPath $wslCfgPath -Raw
    $memCap = $null
    $m = [regex]::Match($rawCfg, "(?im)^\s*memory\s*=\s*([0-9.]+)\s*(GB|MB|G|M)")
    if ($m.Success) {
        $val = [double]$m.Groups[1].Value
        $unit = $m.Groups[2].Value.ToUpperInvariant()
        if ($unit.StartsWith("G")) { $memCap = [int64]($val * 1073741824) }
        else { $memCap = [int64]($val * 1048576) }
    }
    $vmConfigs.Add([pscustomobject]@{
        name               = "WSL2 (.wslconfig)"
        present            = $true
        memory_limit_bytes = $memCap
        note               = $(if ($memCap) { "Explicit memory cap detected." } else { ".wslconfig exists, but no memory= cap is set (defaults to ~50% of host RAM)." })
    }) | Out-Null
} elseif ($localApp -and ((Test-Path -LiteralPath (Join-Path $localApp "Docker\wsl")) -or (Get-Process -Name "vmmemWSL" -ErrorAction SilentlyContinue))) {
    $vmConfigs.Add([pscustomobject]@{
        name               = "WSL2 (.wslconfig)"
        present            = $false
        memory_limit_bytes = $null
        note               = "No .wslconfig cap set; WSL2 can consume ~50% of host RAM. Consider adding memory=4GB and autoMemoryReclaim=gradual."
    }) | Out-Null
}

# 11. Verdict calculation
$bootVol = $volumes | Where-Object { $_.is_boot } | Select-Object -First 1
$diskStatus = "OK"
if ($null -ne $bootVol) {
    if ($bootVol.free_pct -lt 10 -or $bootVol.free_bytes -lt 16106127360) { $diskStatus = "CRITICAL" }
    elseif ($bootVol.free_pct -lt 20 -or $bootVol.free_bytes -lt 32212254720) { $diskStatus = "WARN" }
}
$ramStatus = "OK"
if ($pressure -eq "CRITICAL") { $ramStatus = "CRITICAL" }
elseif ($pressure -eq "WARN") { $ramStatus = "WARN" }

$verdictCode = "HEALTHY"
$summary = "Disk headroom and memory pressure look healthy."
if ($diskStatus -ne "OK" -and $ramStatus -ne "OK") {
    $verdictCode = "BOTH_CRITICAL"
    $summary = "Both disk space and RAM/commit pressure need attention."
} elseif ($diskStatus -ne "OK") {
    $verdictCode = "STORAGE_TIGHT"
    $summary = "Boot storage is getting tight ($($bootVol.free_pct)% free); RAM pressure is fine."
} elseif ($ramStatus -ne "OK") {
    $verdictCode = "MEMORY_PRESSURED"
    $summary = "Memory pressure, commit ratio, or nonpaged pool is elevated; boot storage is healthy."
}

# 12. Honest "Leave This Alone" list
$leaveAlone = @(
    [pscustomobject]@{
        name  = "Windows Standby / Cached RAM"
        bytes = $ramCached
        why   = "Healthy OS cache that drops instantly when apps need memory. Never run EmptyStandbyList or RAM booster apps."
    },
    [pscustomobject]@{
        name  = "WinSxS Component Store"
        bytes = [int64]0
        why   = "Hardlinks exaggerate its size; NEVER delete WinSxS files manually. Only inspect/clean via DISM."
    },
    [pscustomobject]@{
        name  = "Memory Compression & pagefile.sys"
        bytes = $swapUsed
        why   = "OS-managed safeguards that reduce disk thrashing and prevent OOM crashes. Leave enabled."
    }
)
if ($nonpaged -ne $null -and $nonpaged -gt 1073741824) {
    Add-WarningItem "nonpaged_pool_high" "Kernel Pool" ("Pool Nonpaged Bytes is {0:N2} GB (>1 GB). Possible kernel/driver memory leak — check network/GPU/RGB drivers or inspect with Poolmon." -f ($nonpaged / 1GB))
}

$comparison = $null
if ($CompareJson -and (Test-Path -LiteralPath $CompareJson)) {
    try {
        $prevRaw = [System.IO.File]::ReadAllText($CompareJson, [System.Text.Encoding]::UTF8)
        $prev = $prevRaw | ConvertFrom-Json
        $prevBoot = $null
        if ($prev.storage -and $prev.storage.volumes) {
            $prevBoot = $prev.storage.volumes | Where-Object { $_.is_boot } | Select-Object -First 1
        }
        $prevMap = @{}
        $prevSafe = [int64]0
        $curSafe = [int64]0
        foreach ($pf in @($prev.storage.findings)) {
            if ($null -eq $pf -or $pf.category -eq "app_support_review" -or $pf.tier -eq "NEVER_TOUCH") { continue }
            $prevMap[$pf.path] = $pf
            if ($pf.tier -eq "SAFE_AUTO") { $prevSafe += [int64]$pf.bytes }
        }
        $curMap = @{}
        foreach ($cf in @($findings)) {
            if ($null -eq $cf -or $cf.category -eq "app_support_review" -or $cf.tier -eq "NEVER_TOUCH") { continue }
            $curMap[$cf.path] = $cf
            if ($cf.tier -eq "SAFE_AUTO") { $curSafe += [int64]$cf.bytes }
        }
        $resolved = New-Object System.Collections.Generic.List[string]
        $changed = New-Object System.Collections.Generic.List[object]
        foreach ($k in $prevMap.Keys) {
            $pf = $prevMap[$k]
            $beforeB = [int64]$pf.bytes
            if (-not $curMap.ContainsKey($k)) {
                $resolved.Add([string]$pf.title) | Out-Null
                $changed.Add([pscustomobject]@{ id = $pf.id; title = $pf.title; path = $k; before_bytes = $beforeB; after_bytes = [int64]0; delta_bytes = (-$beforeB) }) | Out-Null
            } else {
                $cf = $curMap[$k]
                $afterB = [int64]$cf.bytes
                $delta = $afterB - $beforeB
                if ([math]::Abs($delta) -ge 52428800) {
                    $changed.Add([pscustomobject]@{ id = $cf.id; title = $cf.title; path = $k; before_bytes = $beforeB; after_bytes = $afterB; delta_bytes = $delta }) | Out-Null
                }
            }
        }
        $diskDelta = [int64]0
        if ($null -ne $bootVol -and $null -ne $prevBoot) { $diskDelta = [int64]$bootVol.free_bytes - [int64]$prevBoot.free_bytes }
        $swapDelta = [int64]0
        $ramAvailDelta = [int64]0
        if ($null -ne $prev.ram) {
            $swapDelta = $swapUsed - [int64]$prev.ram.swap_used_bytes
            $ramAvailDelta = $ramAvail - [int64]$prev.ram.available_bytes
        }
        $comparison = [pscustomobject]@{
            previous_generated_at     = [string]$prev.generated_at
            disk_free_delta_bytes     = $diskDelta
            swap_used_delta_bytes     = $swapDelta
            ram_available_delta_bytes = $ramAvailDelta
            previous_safe_bytes       = $prevSafe
            current_safe_bytes        = $curSafe
            resolved_items            = @($resolved)
            changed_items             = @($changed | Sort-Object delta_bytes | Select-Object -First 15)
        }
    } catch {
        Add-WarningItem "compare_failed" $CompareJson "Could not parse previous scan JSON for comparison."
    }
}

$sw.Stop()

$result = [pscustomobject]@{
    schema_version   = "1.0"
    lang             = $Lang
    generated_at     = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    scan_duration_ms = [int64]$sw.ElapsedMilliseconds
    comparison       = $comparison
    os = [pscustomobject]@{
        platform       = "windows"
        name           = $osName
        version        = $osVer
        arch           = $osArch
        is_elevated    = [bool]$isElevated
        uptime_seconds = $uptimeSec
    }
    verdict = [pscustomobject]@{
        code        = $verdictCode
        summary     = $summary
        disk_status = $diskStatus
        ram_status  = $ramStatus
    }
    storage = [pscustomobject]@{
        volumes            = @($volumes)
        snapshots          = [pscustomobject]@{ count = 0; items = @() }
        findings           = @($findings | Sort-Object bytes -Descending)
        home_top_dirs      = @($homeTopDirs | Sort-Object bytes -Descending)
        stale_project_deps = @($staleDeps | Sort-Object bytes -Descending)
        large_files        = @($largeFiles | Sort-Object bytes -Descending)
    }
    ram = [pscustomobject]@{
        total_bytes             = $ramTotal
        available_bytes         = $ramAvail
        used_bytes              = $ramUsed
        active_or_in_use_bytes  = $ramUsed
        wired_or_kernel_bytes   = $(if ($nonpaged -ne $null) { $nonpaged } else { [int64]0 })
        cached_or_standby_bytes = $ramCached
        compressed_bytes        = [int64]0
        nonpaged_pool_bytes     = $nonpaged
        committed_bytes         = $committed
        commit_limit_bytes      = $commitLimit
        pages_per_sec           = $pagesPerSec
        pageouts_total          = $null
        swap_total_bytes        = $swapTotal
        swap_used_bytes         = $swapUsed
        pressure_level          = $pressure
        pressure_free_pct       = $availPct
        metric_basis            = $metricBasis
        top_apps                = @($topApps)
        suspect_processes       = @($suspectArr)
        startup_items           = @($startupItems)
        vm_configs              = @($vmConfigs)
    }
    leave_alone = @($leaveAlone)
    warnings    = @($warnings)
}

$jsonText = $result | ConvertTo-Json -Depth 6
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

if ($OutJson) {
    $parent = Split-Path -Parent $OutJson
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($OutJson, $jsonText, $utf8NoBom)
} else {
    [Console]::Out.WriteLine($jsonText)
}

if ($OutHtml) {
    if (-not $TemplatePath) {
        $TemplatePath = Join-Path (Split-Path -Parent $PSScriptRoot) "templates\report.html"
    }
    if (Test-Path -LiteralPath $TemplatePath) {
        $htmlParent = Split-Path -Parent $OutHtml
        if ($htmlParent -and -not (Test-Path -LiteralPath $htmlParent)) {
            New-Item -ItemType Directory -Path $htmlParent -Force | Out-Null
        }
        $tpl = [System.IO.File]::ReadAllText($TemplatePath, [System.Text.Encoding]::UTF8)
        $safeJson = [regex]::Replace($jsonText, "</script", "<\/script", [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        $token = "/*__SCAN_JSON__*/null"
        $idx = $tpl.IndexOf($token)
        if ($idx -ge 0) {
            $rendered = $tpl.Substring(0, $idx) + $safeJson + $tpl.Substring($idx + $token.Length)
            [System.IO.File]::WriteAllText($OutHtml, $rendered, $utf8NoBom)
            if ($Open) {
                try { Start-Process -FilePath $OutHtml | Out-Null } catch {}
            }
        } else {
            Write-Warning "Template placeholder not found in $TemplatePath"
        }
    } else {
        Write-Warning "HTML template not found at $TemplatePath; skipped HTML output."
    }
}
