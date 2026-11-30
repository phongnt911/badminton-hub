param(
    [string[]]$Cases = @('default-baseline', 'software-baseline'),
    [string]$Repeat = '1',
    [string]$Order = 'grouped',
    [switch]$Interleaved,
    [string]$BaseUrl = 'http://127.0.0.1:8088',
    [string]$OutDir = '.build/bh07-firefox-native-repro',
    [string]$SampleIntervalMs = '500',
    [string]$MaxSamples = '120',
    [string]$MaxWindows = '32',
    [string]$OpenTimeoutSeconds = '60',
    [string]$CaseTimeoutSeconds = '120',
    [string]$CloseTimeoutSeconds = '30',
    [string]$ObserverTimeoutMs = '2000',
    [string]$ProcessQueryTimeoutMs = '5000',
    [switch]$DryRun,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$UnexpectedArgs = @()
)

$ErrorActionPreference = 'Stop'
$script:GuardErrorCode = 'GUARD_UNEXPECTED_ERROR'
$script:GuardErrorMsg = 'Guard failed: unexpected error'

function Fail-Guard {
    param(
        [string]$Code,
        [string]$Message
    )
    $script:GuardErrorCode = $Code
    $script:GuardErrorMsg = "Guard failed: $Message"
    throw "REPRO_GUARD:$Code"
}

function Test-LoopbackBaseUrl {
    param([string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) {
        return $false
    }
    [System.Uri]$uri = $null
    if (-not [System.Uri]::TryCreate($Url.Trim(), [System.UriKind]::Absolute, [ref]$uri)) {
        return $false
    }
    if ($uri.Scheme -cne 'http') { return $false }
    if ($uri.Host -cne '127.0.0.1') { return $false }
    if ($uri.Port -ne 8088) { return $false }
    if (-not [string]::IsNullOrEmpty($uri.UserInfo)) { return $false }
    if (-not [string]::IsNullOrEmpty($uri.Query)) { return $false }
    if (-not [string]::IsNullOrEmpty($uri.Fragment)) { return $false }
    if ($uri.AbsolutePath -ne '/' -and $uri.AbsolutePath -ne '') { return $false }
    return $true
}

function Get-ExpectedPlaywrightCacheRoot {
    if (-not [string]::IsNullOrWhiteSpace($env:PLAYWRIGHT_BROWSERS_PATH) -and $env:PLAYWRIGHT_BROWSERS_PATH -ne '0') {
        return [System.IO.Path]::GetFullPath($env:PLAYWRIGHT_BROWSERS_PATH.Trim())
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        return [System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'ms-playwright'))
    }
    return $null
}

function Test-MsPlaywrightFirefoxPath {
    param(
        [string]$ExePath,
        [string]$ExpectedCacheRoot = ''
    )
    if ([string]::IsNullOrWhiteSpace($ExePath)) {
        return $false
    }
    if ($ExePath.Contains('..')) {
        return $false
    }
    $full = $null
    try {
        $full = [System.IO.Path]::GetFullPath($ExePath.Trim())
    } catch {
        return $false
    }
    $fileName = [System.IO.Path]::GetFileName($full)
    if (-not $fileName.Equals('firefox.exe', [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedCacheRoot)) {
        $normCache = $null
        try {
            $normCache = [System.IO.Path]::GetFullPath($ExpectedCacheRoot.Trim()).TrimEnd([char[]]@('\', '/'))
        } catch {
            return $false
        }
        $prefix = $normCache + [System.IO.Path]::DirectorySeparatorChar
        return $full.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)
    }
    $segments = @($full.Split([char[]]@('\', '/'), [System.StringSplitOptions]::RemoveEmptyEntries))
    if ($segments.Count -lt 3) {
        return $false
    }
    for ($i = 0; $i -lt ($segments.Count - 1); $i++) {
        if ($segments[$i].Equals('ms-playwright', [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Select-PlaywrightFirefoxPids {
    param(
        [object[]]$BeforeProcesses,
        [object[]]$AfterProcesses,
        [datetime]$OpenStartedUtc,
        [string]$ExpectedCacheRoot = '',
        [hashtable]$OwnedLauncherMap = @{},
        [string]$SessionName = '',
        [string]$RunConfigRelPath = ''
    )
    $preExisting = [System.Collections.Generic.HashSet[int]]::new()
    if ($null -ne $BeforeProcesses) {
        foreach ($bp in $BeforeProcesses) {
            if ($null -ne $bp -and $null -ne $bp.ProcessId) {
                [void]$preExisting.Add([int]$bp.ProcessId)
            }
        }
    }

    $launcherMap = if ($null -ne $OwnedLauncherMap) { $OwnedLauncherMap } else { @{} }

    $afterByPid = @{}
    if ($null -ne $AfterProcesses) {
        foreach ($ap in $AfterProcesses) {
            if ($null -ne $ap -and $null -ne $ap.ProcessId) {
                $afterByPid[[int]$ap.ProcessId] = $ap
            }
        }
    }

    $cutoffUtc = $OpenStartedUtc.ToUniversalTime()
    $allValidFirefox = @{}

    foreach ($ap in $AfterProcesses) {
        if ($null -eq $ap -or $null -eq $ap.ProcessId) { continue }
        $procPid = [int]$ap.ProcessId
        if ($procPid -le 0 -or $preExisting.Contains($procPid)) { continue }

        $procName = if ($ap.PSObject.Properties['Name'] -and $ap.Name) { [string]$ap.Name } else { [System.IO.Path]::GetFileName([string]$ap.ExecutablePath) }
        if (-not $procName.Equals('firefox.exe', [System.StringComparison]::OrdinalIgnoreCase)) { continue }

        if (-not (Test-MsPlaywrightFirefoxPath -ExePath ([string]$ap.ExecutablePath) -ExpectedCacheRoot $ExpectedCacheRoot)) {
            continue
        }
        if ($null -eq $ap.CreationTimeUtc) {
            continue
        }
        $createdUtc = ([datetime]$ap.CreationTimeUtc).ToUniversalTime()
        if ($createdUtc -lt $cutoffUtc) {
            continue
        }
        $allValidFirefox[$procPid] = $ap
    }

    # Evaluate each candidate root via full ancestor chain with temporal causality and session/launcher ownership
    $ownedRoots = [System.Collections.Generic.List[int]]::new()
    foreach ($procPid in ($allValidFirefox.Keys | Sort-Object)) {
        $ap = $allValidFirefox[$procPid]
        $parentPid = if ($null -ne $ap.ParentProcessId) { [int]$ap.ParentProcessId } else { 0 }
        # Skip child firefox processes unless parent->child timestamp causality is broken
        if ($allValidFirefox.ContainsKey($parentPid)) {
            $parentCreatedCheck = ([datetime]$allValidFirefox[$parentPid].CreationTimeUtc).ToUniversalTime()
            $selfCreatedCheck = ([datetime]$ap.CreationTimeUtc).ToUniversalTime()
            if ($parentCreatedCheck -le $selfCreatedCheck) {
                continue
            }
        }

        $chainInvalid = $false
        $hasOwnedLauncherAncestor = $false
        $hasSessionCmdMatch = $false

        $selfCmd = if ($ap.PSObject.Properties['CommandLine'] -and $ap.CommandLine) { [string]$ap.CommandLine } else { '' }
        if ((-not [string]::IsNullOrWhiteSpace($SessionName) -and $selfCmd.Contains($SessionName)) -or
            (-not [string]::IsNullOrWhiteSpace($RunConfigRelPath) -and $selfCmd.Contains($RunConfigRelPath))) {
            $hasSessionCmdMatch = $true
        }

        $visited = [System.Collections.Generic.HashSet[int]]::new()
        $childCreatedUtc = ([datetime]$ap.CreationTimeUtc).ToUniversalTime()
        $currPid = $parentPid
        while ($currPid -gt 0 -and $visited.Add($currPid)) {
            if ($launcherMap.ContainsKey($currPid)) {
                $expectedLauncherUtc = ([datetime]$launcherMap[$currPid]).ToUniversalTime()
                if ($afterByPid.ContainsKey($currPid)) {
                    $anc = $afterByPid[$currPid]
                    if ($null -eq $anc.CreationTimeUtc) {
                        $chainInvalid = $true
                        break
                    }
                    $ancCreated = ([datetime]$anc.CreationTimeUtc).ToUniversalTime()
                    if ([Math]::Abs(($ancCreated - $expectedLauncherUtc).TotalMilliseconds) -gt 50 -or $ancCreated -gt $childCreatedUtc) {
                        $chainInvalid = $true
                        break
                    }
                } else {
                    if ($expectedLauncherUtc -gt $childCreatedUtc) {
                        $chainInvalid = $true
                        break
                    }
                }
                $hasOwnedLauncherAncestor = $true
                break
            }
            if ($preExisting.Contains($currPid)) {
                $chainInvalid = $true
                break
            }
            if ($afterByPid.ContainsKey($currPid)) {
                $anc = $afterByPid[$currPid]
                if ($null -eq $anc.CreationTimeUtc) {
                    $chainInvalid = $true
                    break
                }
                $ancCreated = ([datetime]$anc.CreationTimeUtc).ToUniversalTime()
                if ($ancCreated -lt $cutoffUtc -or $ancCreated -gt $childCreatedUtc) {
                    $chainInvalid = $true
                    break
                }
                $ancCmd = if ($anc.PSObject.Properties['CommandLine'] -and $anc.CommandLine) { [string]$anc.CommandLine } else { '' }
                if ((-not [string]::IsNullOrWhiteSpace($SessionName) -and $ancCmd.Contains($SessionName)) -or
                    (-not [string]::IsNullOrWhiteSpace($RunConfigRelPath) -and $ancCmd.Contains($RunConfigRelPath))) {
                    $hasSessionCmdMatch = $true
                }
                $childCreatedUtc = $ancCreated
                $currPid = if ($null -ne $anc.ParentProcessId) { [int]$anc.ParentProcessId } else { 0 }
            } else {
                break
            }
        }

        if ($chainInvalid) { continue }
        if ($hasOwnedLauncherAncestor -or $hasSessionCmdMatch) {
            [void]$ownedRoots.Add($procPid)
        }
    }

    if ($ownedRoots.Count -gt 1) {
        return [ordered]@{
            ambiguous       = $true
            root_pids       = [int[]]@()
            pids            = [int[]]@()
            pid_created_map = @{}
            pids_capped     = $false
        }
    }
    if ($ownedRoots.Count -eq 0) {
        return [ordered]@{
            ambiguous       = $false
            root_pids       = [int[]]@()
            pids            = [int[]]@()
            pid_created_map = @{}
            pids_capped     = $false
        }
    }

    $singleRoot = $ownedRoots[0]
    $ownedSet = [System.Collections.Generic.HashSet[int]]::new()
    [void]$ownedSet.Add($singleRoot)

    $added = $true
    while ($added) {
        $added = $false
        foreach ($procPid in ($allValidFirefox.Keys | Sort-Object)) {
            if ($ownedSet.Contains($procPid)) { continue }
            $pp = if ($null -ne $allValidFirefox[$procPid].ParentProcessId) { [int]$allValidFirefox[$procPid].ParentProcessId } else { 0 }
            if ($ownedSet.Contains($pp)) {
                $parentUtc = ([datetime]$allValidFirefox[$pp].CreationTimeUtc).ToUniversalTime()
                $childUtc = ([datetime]$allValidFirefox[$procPid].CreationTimeUtc).ToUniversalTime()
                if ($childUtc -lt $parentUtc) { continue }
                [void]$ownedSet.Add($procPid)
                $added = $true
            }
        }
    }

    $sortedAll = @($ownedSet | Sort-Object)
    $pidsCapped = $sortedAll.Count -gt 64
    $finalPids = if ($pidsCapped) {
        $rest = @($sortedAll | Where-Object { $_ -ne $singleRoot })
        [int[]]@(@($singleRoot) + @($rest[0..62]))
    } else {
        [int[]]$sortedAll
    }

    $createdMap = @{}
    foreach ($fp in $finalPids) {
        $createdMap[$fp] = ([datetime]$allValidFirefox[$fp].CreationTimeUtc).ToUniversalTime()
    }

    return [ordered]@{
        ambiguous       = $false
        root_pids       = [int[]]@($singleRoot)
        pids            = $finalPids
        pid_created_map = $createdMap
        pids_capped     = $pidsCapped
    }
}

function Update-TrackedFirefoxPids {
    param(
        [hashtable]$TrackedPidMap,
        [object[]]$CurrentProcesses,
        [datetime]$OpenStartedUtc,
        [string]$ExpectedCacheRoot = '',
        [object[]]$BeforeProcesses = @(),
        [hashtable]$OwnedLauncherMap = @{},
        [string]$SessionName = '',
        [string]$RunConfigRelPath = ''
    )
    $cutoffUtc = $OpenStartedUtc.ToUniversalTime()
    $byPid = @{}
    if ($null -ne $CurrentProcesses) {
        foreach ($p in $CurrentProcesses) {
            if ($null -ne $p -and $null -ne $p.ProcessId) {
                $byPid[[int]$p.ProcessId] = $p
            }
        }
    }

    $verifiedMap = @{}
    $reusedDetected = $false

    foreach ($k in ($TrackedPidMap.Keys | Sort-Object)) {
        $trackedPid = [int]$k
        $expectedCreated = ([datetime]$TrackedPidMap[$k]).ToUniversalTime()
        if (-not $byPid.ContainsKey($trackedPid)) { continue }
        $proc = $byPid[$trackedPid]
        if ($null -eq $proc.CreationTimeUtc) {
            $reusedDetected = $true
            continue
        }
        $actualCreated = ([datetime]$proc.CreationTimeUtc).ToUniversalTime()
        if ($actualCreated -ne $expectedCreated -or (-not (Test-MsPlaywrightFirefoxPath -ExePath ([string]$proc.ExecutablePath) -ExpectedCacheRoot $ExpectedCacheRoot))) {
            $reusedDetected = $true
            continue
        }
        $verifiedMap[$trackedPid] = $expectedCreated
    }

    # Pick up newly spawned child firefox.exe under verified active tree with causal timestamp check and cap tracking
    $pidsCapped = $false
    $added = $true
    while ($added) {
        $added = $false
        foreach ($pPid in ($byPid.Keys | Sort-Object)) {
            if ($verifiedMap.ContainsKey($pPid)) { continue }
            $proc = $byPid[$pPid]
            $procName = if ($proc.PSObject.Properties['Name'] -and $proc.Name) { [string]$proc.Name } else { [System.IO.Path]::GetFileName([string]$proc.ExecutablePath) }
            if (-not $procName.Equals('firefox.exe', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            $pp = if ($null -ne $proc.ParentProcessId) { [int]$proc.ParentProcessId } else { 0 }
            if (-not $verifiedMap.ContainsKey($pp)) { continue }
            if ($null -eq $proc.CreationTimeUtc) { continue }
            $cUtc = ([datetime]$proc.CreationTimeUtc).ToUniversalTime()
            if ($cUtc -lt $cutoffUtc -or $cUtc -lt $verifiedMap[$pp]) { continue }
            if (-not (Test-MsPlaywrightFirefoxPath -ExePath ([string]$proc.ExecutablePath) -ExpectedCacheRoot $ExpectedCacheRoot)) { continue }
            if ($verifiedMap.Count -ge 64) {
                $pidsCapped = $true
                break
            }
            $verifiedMap[$pPid] = $cUtc
            $added = $true
        }
        if ($pidsCapped) { break }
    }

    # Check if a competing second owned root appeared during polling (including after intermediate parent exit)
    $ambiguousDetected = $false
    if (($null -ne $OwnedLauncherMap -and $OwnedLauncherMap.Count -gt 0) -or (-not [string]::IsNullOrWhiteSpace($SessionName))) {
        $freshSel = Select-PlaywrightFirefoxPids `
            -BeforeProcesses $BeforeProcesses `
            -AfterProcesses $CurrentProcesses `
            -OpenStartedUtc $OpenStartedUtc `
            -ExpectedCacheRoot $ExpectedCacheRoot `
            -OwnedLauncherMap $OwnedLauncherMap `
            -SessionName $SessionName `
            -RunConfigRelPath $RunConfigRelPath
        if ($freshSel.ambiguous) {
            $ambiguousDetected = $true
        } elseif ($freshSel.root_pids.Count -gt 0) {
            foreach ($newRoot in $freshSel.root_pids) {
                if (-not $TrackedPidMap.ContainsKey($newRoot) -and (-not $verifiedMap.ContainsKey($newRoot))) {
                    $ambiguousDetected = $true
                    break
                }
            }
        }
        if ($freshSel.pids_capped) {
            $pidsCapped = $true
        }
    }

    $activePids = [int[]]@($verifiedMap.Keys | Sort-Object)
    return [ordered]@{
        active_pids        = $activePids
        updated_pid_map    = $verifiedMap
        reused_detected    = $reusedDetected
        ambiguous_detected = $ambiguousDetected
        pids_capped        = $pidsCapped
    }
}

function Test-StrictSoftwareConfig {
    param([byte[]]$ConfigBytes)
    if ($null -eq $ConfigBytes -or $ConfigBytes.Length -eq 0) {
        return $false
    }
    try {
        $text = [System.Text.UTF8Encoding]::new($false, $true).GetString($ConfigBytes)
        $obj = $text | ConvertFrom-Json -AsHashtable
        if ($obj -isnot [System.Collections.IDictionary] -or $obj.Count -ne 1 -or (-not $obj.Contains('browser'))) {
            return $false
        }
        $browser = $obj['browser']
        if ($browser -isnot [System.Collections.IDictionary] -or $browser.Count -ne 2 -or
            (-not $browser.Contains('browserName')) -or ($browser['browserName'] -cne 'firefox') -or
            (-not $browser.Contains('launchOptions'))) {
            return $false
        }
        $launch = $browser['launchOptions']
        if ($launch -isnot [System.Collections.IDictionary] -or $launch.Count -ne 2 -or
            (-not $launch.Contains('headless')) -or ($launch['headless'] -isnot [bool]) -or ($launch['headless'] -ne $false) -or
            (-not $launch.Contains('firefoxUserPrefs'))) {
            return $false
        }
        $prefs = $launch['firefoxUserPrefs']
        if ($prefs -isnot [System.Collections.IDictionary] -or $prefs.Count -ne 1 -or
            (-not $prefs.Contains('gfx.webrender.software')) -or
            ($prefs['gfx.webrender.software'] -isnot [bool]) -or
            ($prefs['gfx.webrender.software'] -ne $true)) {
            return $false
        }
        return $true
    } catch {
        return $false
    }
}

function Test-SafeCmdArgument {
    param([string]$Arg)
    if ($null -eq $Arg) { return $false }
    $unsafeChars = [char[]]@('%', '^', '!', '&', '|', '<', '>', '"', '`', ';', "`r", "`n", "`0")
    if ($Arg.IndexOfAny($unsafeChars) -ge 0) {
        return $false
    }
    return $true
}

function Test-OutDirSafeAndCreateUniqueRunDir {
    param(
        [string]$RepoRoot,
        [string]$OutDir,
        [string]$InvocationId,
        [bool]$DryRunOnly
    )
    if ([string]::IsNullOrWhiteSpace($OutDir) -or (-not (Test-SafeCmdArgument -Arg $OutDir))) {
        Fail-Guard 'GUARD_INVALID_OUT_DIR' '-OutDir cannot be empty or contain shell metacharacters or control characters'
    }

    $buildRoot = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot '.build'))
    $buildRootPrefix = $buildRoot + [System.IO.Path]::DirectorySeparatorChar
    $candidateOutDir = if ([System.IO.Path]::IsPathRooted($OutDir)) { $OutDir } else { Join-Path $RepoRoot $OutDir }
    $resolvedOutDir = $null
    try {
        $resolvedOutDir = [System.IO.Path]::GetFullPath($candidateOutDir)
    } catch {
        Fail-Guard 'GUARD_INVALID_OUT_DIR' 'invalid -OutDir path'
    }

    $inBuildRoot = $resolvedOutDir.Equals($buildRoot, [System.StringComparison]::OrdinalIgnoreCase) -or
        $resolvedOutDir.StartsWith($buildRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)
    if (-not $inBuildRoot) {
        Fail-Guard 'GUARD_INVALID_OUT_DIR' '-OutDir must stay under .build/'
    }

    # Walk EVERY segment from repoRoot -> .build -> resolvedOutDir to reject ancestor junctions/symlinks
    if (Test-Path -LiteralPath $buildRoot) {
        $bItem = Get-Item -LiteralPath $buildRoot -Force
        if (($bItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or (-not $bItem.PSIsContainer)) {
            Fail-Guard 'GUARD_INVALID_OUT_DIR' '.build must be a real non-reparse directory'
        }
    }
    $relFromBuild = [System.IO.Path]::GetRelativePath($buildRoot, $resolvedOutDir)
    if ($relFromBuild -ne '.') {
        $segments = $relFromBuild.Split([char[]]@('\', '/'), [System.StringSplitOptions]::RemoveEmptyEntries)
        $walk = $buildRoot
        foreach ($seg in $segments) {
            if ($seg -eq '.' -or $seg -eq '..') {
                Fail-Guard 'GUARD_INVALID_OUT_DIR' 'invalid relative segment in -OutDir'
            }
            $walk = Join-Path $walk $seg
            if (Test-Path -LiteralPath $walk) {
                $item = Get-Item -LiteralPath $walk -Force
                if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or (-not $item.PSIsContainer)) {
                    Fail-Guard 'GUARD_INVALID_OUT_DIR' 'ancestor path segment is a reparse point or non-directory'
                }
            }
        }
    }

    $runSubDirName = "inv-$InvocationId"
    $runSubDirFull = Join-Path $resolvedOutDir $runSubDirName
    if (Test-Path -LiteralPath $runSubDirFull) {
        Fail-Guard 'GUARD_INVALID_OUT_DIR' 'unique run directory already exists'
    }
    if (-not $DryRunOnly) {
        New-Item -ItemType Directory -Force -Path $resolvedOutDir | Out-Null
        [void](New-Item -ItemType Directory -Path $runSubDirFull)
    }

    $runSubDirRelForward = ([System.IO.Path]::GetRelativePath($RepoRoot, $runSubDirFull)).Replace('\', '/')
    return [ordered]@{
        out_dir_rel_forward     = ([System.IO.Path]::GetRelativePath($RepoRoot, $resolvedOutDir)).Replace('\', '/')
        run_sub_dir_full        = $runSubDirFull
        run_sub_dir_rel_forward = $runSubDirRelForward
    }
}

function Write-Utf8NoBomSafe {
    param(
        [string]$FilePath,
        [string]$Content
    )
    $parent = [System.IO.Path]::GetDirectoryName($FilePath)
    if (-not [string]::IsNullOrWhiteSpace($parent) -and (Test-Path -LiteralPath $parent)) {
        $pItem = Get-Item -LiteralPath $parent -Force
        if (($pItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'Refusing to write inside reparse point directory'
        }
    }
    if (Test-Path -LiteralPath $FilePath) {
        $fItem = Get-Item -LiteralPath $FilePath -Force
        if (($fItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'Refusing to overwrite reparse point file'
        }
    }
    [System.IO.File]::WriteAllText($FilePath, $Content, [System.Text.UTF8Encoding]::new($false))
}

function New-ReproDriverText {
    param(
        [string]$ProbeSource,
        [string]$RenderMode,
        [string]$OutDirForward,
        [string]$RunId
    )
    if ($RenderMode -cne 'default' -and $RenderMode -cne 'software') {
        throw "Invalid RenderMode: $RenderMode"
    }
    if ([string]::IsNullOrWhiteSpace($ProbeSource)) {
        throw 'Empty probe source'
    }

    $lfSource = $ProbeSource -replace "`r`n", "`n"
    if ($lfSource.TrimEnd().EndsWith(';')) {
        throw 'Probe source must not end with trailing semicolon'
    }

    $focusMarker = "  const FOCUS_MODE = 'baseline';"
    $renderMarker = "  const RENDER_MODE = 'default';"
    if (([regex]::Matches($lfSource, [regex]::Escape($focusMarker))).Count -ne 1) {
        throw 'Missing exact FOCUS_MODE baseline marker'
    }
    if (([regex]::Matches($lfSource, [regex]::Escape($renderMarker))).Count -ne 1) {
        throw 'Missing exact RENDER_MODE default marker'
    }
    foreach ($immutableMarker in @(
        "const BASE_URL = 'http://127.0.0.1:8088';",
        "const API_ORIGIN = 'http://127.0.0.1:54321';",
        "const ALLOWED_READ_RPC_PATHS = new Set();",
        "no_submit_verified: true"
    )) {
        if (-not $lfSource.Contains($immutableMarker)) {
            throw "Probe invariant missing: $immutableMarker"
        }
    }
    foreach ($bannedMarker in @('require(', 'child_process', 'force: true', '.dispatchEvent(')) {
        if ($lfSource.Contains($bannedMarker)) {
            throw "Probe contains disallowed construct: $bannedMarker"
        }
    }

    $updated = $lfSource
    if ($RenderMode -ceq 'software') {
        $updated = $updated.Replace($renderMarker, "  const RENDER_MODE = 'software';")
    }

    $homeLiteral = ("$OutDirForward/$RunId-home.png" | ConvertTo-Json -Compress)
    $loginLiteral = ("$OutDirForward/$RunId-login-synthetic.png" | ConvertTo-Json -Compress)
    $failLiteral = ("$OutDirForward/$RunId-failure.png" | ConvertTo-Json -Compress)

    $shotMap = [ordered]@{
        "'.build/bh07-firefox-headed-input/$RenderMode-baseline-home.png'"            = $homeLiteral
        "'.build/bh07-firefox-headed-input/$RenderMode-baseline-login-synthetic.png'" = $loginLiteral
        "'.build/bh07-firefox-headed-input/$RenderMode-baseline-failure.png'"         = $failLiteral
    }
    foreach ($kv in $shotMap.GetEnumerator()) {
        if (([regex]::Matches($updated, [regex]::Escape($kv.Key))).Count -ne 1) {
            throw "Missing exact screenshot marker: $($kv.Key)"
        }
        $updated = $updated.Replace($kv.Key, $kv.Value)
    }

    return $updated
}

function ConvertFrom-PlaywrightRunCodeOutput {
    param([string]$RawOutput)
    if ([string]::IsNullOrWhiteSpace($RawOutput)) {
        return $null
    }
    $text = $RawOutput -replace "`r`n", "`n"
    $candidate = $null
    $resultMatch = [regex]::Match($text, '(?ms)^### Result\n(.*?)(?=^### |\z)')
    if ($resultMatch.Success) {
        $candidate = $resultMatch.Groups[1].Value.Trim()
    } else {
        $candidate = $text.Trim()
    }
    if ([string]::IsNullOrWhiteSpace($candidate)) {
        return $null
    }
    try {
        $parsed = $candidate | ConvertFrom-Json -AsHashtable
        if ($parsed -is [System.Collections.IDictionary]) {
            return $parsed
        }
    } catch {
        return $null
    }
    return $null
}

function Test-ExactZeroInt {
    param($Val)
    if ($null -eq $Val -or ($Val -is [bool]) -or ($Val -is [string])) {
        return $false
    }
    if ($Val -is [int] -or $Val -is [int64] -or $Val -is [long]) {
        return ([int64]$Val -eq 0L)
    }
    return $false
}

function Test-ProbeSafetyAndOutcome {
    param(
        $ProbeResult,
        [string]$ExpectedRenderMode
    )
    if ($null -eq $ProbeResult -or ($ProbeResult -isnot [System.Collections.IDictionary])) {
        return [ordered]@{
            safety_ok          = $false
            probe_status       = 'INVALID'
            probe_status_valid = $false
        }
    }

    $diagOk = ($ProbeResult['diagnosticOnly'] -is [bool]) -and ($ProbeResult['diagnosticOnly'] -eq $true)
    $cfg = $ProbeResult['config']
    $cfgOk = ($cfg -is [System.Collections.IDictionary]) -and
        ($cfg['render_mode'] -is [string]) -and ($cfg['render_mode'] -ceq $ExpectedRenderMode) -and
        ($cfg['focus_mode'] -is [string]) -and ($cfg['focus_mode'] -ceq 'baseline') -and
        ($cfg['base_origin'] -is [string]) -and ($cfg['base_origin'] -ceq 'http://127.0.0.1:8088')

    $obs = $ProbeResult['observer_summary']
    $obsOk = ($obs -is [System.Collections.IDictionary]) -and
        ($obs['cleaned_up'] -is [bool]) -and ($obs['cleaned_up'] -eq $true)

    $safety = $ProbeResult['safety_checks']
    $safetyChecksOk = ($safety -is [System.Collections.IDictionary]) -and
        ($safety['no_submit_verified'] -is [bool]) -and ($safety['no_submit_verified'] -eq $true) -and
        (Test-ExactZeroInt -Val $safety['auth_or_mutation_request_count']) -and
        (Test-ExactZeroInt -Val $safety['auth_storage_key_count'])

    $allSafe = $diagOk -and $cfgOk -and $obsOk -and $safetyChecksOk

    $rawStatus = $ProbeResult['status']
    $rawOk = $ProbeResult['ok']
    $statusValid = $false
    $status = 'INVALID'
    if (($rawOk -is [bool]) -and ($rawStatus -is [string])) {
        if ($rawStatus -ceq 'PASS' -and $rawOk -eq $true) {
            $status = 'PASS'
            $statusValid = $true
        } elseif ($rawStatus -ceq 'FAIL' -and $rawOk -eq $false) {
            $status = 'FAIL'
            $statusValid = $true
        }
    }

    return [ordered]@{
        safety_ok          = $allSafe
        probe_status       = $status
        probe_status_valid = $statusValid
    }
}

function Get-BytesSha256Hex {
    param([byte[]]$Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($Bytes)
        return ([System.BitConverter]::ToString($hash)).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-TextSha256Hex {
    param([string]$Text)
    $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($Text)
    return Get-BytesSha256Hex -Bytes $bytes
}

function Assert-WrittenFileSha256 {
    param(
        [string]$FilePath,
        [string]$ExpectedSha256
    )
    $actualSha = Get-BytesSha256Hex -Bytes ([System.IO.File]::ReadAllBytes($FilePath))
    if ($actualSha -cne $ExpectedSha256) {
        throw "Written file hash mismatch: expected=$ExpectedSha256 actual=$actualSha"
    }
}

function Invoke-ProcessSnapshotBounded {
    param(
        [scriptblock]$SnapshotBlock = $null,
        [object]$SnapshotState = $null,
        [int]$TimeoutMs = 5000,
        [bool]$DuringOpen = $false
    )
    $effectiveTimeoutMs = [Math]::Max(50, $TimeoutMs)
    $ps = [powershell]::Create()
    $asyncClosed = $false
    try {
        if ($null -ne $SnapshotBlock) {
            [void]$ps.AddScript($SnapshotBlock.ToString()).AddArgument($DuringOpen).AddArgument($SnapshotState)
        } else {
            $cimScript = @'
$rows = Get-CimInstance -ClassName Win32_Process
$list = [System.Collections.Generic.List[object]]::new()
foreach ($r in $rows) {
    $createdUtc = if ($null -ne $r.CreationDate) { ([datetime]$r.CreationDate).ToUniversalTime() } else { $null }
    [void]$list.Add([pscustomobject]@{
        ProcessId       = [int]$r.ProcessId
        ParentProcessId = [int]$r.ParentProcessId
        Name            = [string]$r.Name
        ExecutablePath  = [string]$r.ExecutablePath
        CommandLine     = [string]$r.CommandLine
        CreationTimeUtc = $createdUtc
    })
}
$list.ToArray()
'@
            [void]$ps.AddScript($cimScript)
        }

        $async = $ps.BeginInvoke()
        $signaled = $async.AsyncWaitHandle.WaitOne($effectiveTimeoutMs)
        if (-not $signaled) {
            $stopCompleted = $false
            try {
                $stopAr = $ps.BeginStop($null, $null)
                [void]$stopAr.AsyncWaitHandle.WaitOne(200)
                $stopCompleted = [bool]$stopAr.IsCompleted
                if (-not $stopCompleted) {
                    $asyncClosed = $true
                    try { $null = $ps.Runspace.CloseAsync($null, $null) } catch {}
                }
            } catch {
                $asyncClosed = $true
            }
            return [pscustomobject]@{
                Ok                  = $false
                TimedOut            = $true
                Error               = 'PROCESS_QUERY_TIMEOUT'
                StopSignalCompleted = $stopCompleted
                Processes           = @()
            }
        }

        $out = $ps.EndInvoke($async)
        if ($ps.HadErrors -and $ps.Streams.Error.Count -gt 0) {
            return [pscustomobject]@{
                Ok                  = $false
                TimedOut            = $false
                Error               = 'PROCESS_QUERY_FAILED'
                StopSignalCompleted = $true
                Processes           = @()
            }
        }
        $procs = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $out) {
            if ($null -eq $item) { continue }
            if ($item -is [System.Array]) {
                foreach ($sub in $item) {
                    if ($null -ne $sub) { [void]$procs.Add($sub) }
                }
            } else {
                [void]$procs.Add($item)
            }
        }
        return [pscustomobject]@{
            Ok                  = $true
            TimedOut            = $false
            Error               = $null
            StopSignalCompleted = $true
            Processes           = $procs.ToArray()
        }
    } catch {
        return [pscustomobject]@{
            Ok                  = $false
            TimedOut            = $false
            Error               = 'PROCESS_QUERY_FAILED'
            StopSignalCompleted = $true
            Processes           = @()
        }
    } finally {
        if (-not $asyncClosed) {
            try { $ps.Dispose() } catch {}
        }
    }
}

function Get-LocalProcessesSnapshot {
    $res = Invoke-ProcessSnapshotBounded -TimeoutMs 5000 -DuringOpen $false
    if (-not $res.Ok) {
        throw $res.Error
    }
    return $res.Processes
}

function Format-CmdArgument {
    param([string]$Arg)
    if ($Arg -notmatch '[\s"&|<>^()%\!;=,`]') {
        return $Arg
    }
    return '"' + $Arg.Replace('"', '\"') + '"'
}

function Start-BoundedChildProcess {
    param(
        [string]$ExePath,
        [string[]]$ArgList,
        [string]$WorkDir
    )
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.WorkingDirectory = $WorkDir
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true

    if ($ExePath.EndsWith('.cmd', [System.StringComparison]::OrdinalIgnoreCase) -or
        $ExePath.EndsWith('.bat', [System.StringComparison]::OrdinalIgnoreCase)) {
        if (-not (Test-SafeCmdArgument -Arg $ExePath)) {
            throw 'Unsafe .cmd/.bat executable path blocked by cmd metacharacter guard'
        }
        foreach ($a in $ArgList) {
            if (-not (Test-SafeCmdArgument -Arg $a)) {
                throw 'Unsafe .cmd/.bat argument blocked by cmd metacharacter guard'
            }
        }
        $psi.FileName = if ($env:ComSpec) { $env:ComSpec } else { 'cmd.exe' }
        $cmdParts = @((Format-CmdArgument -Arg $ExePath))
        foreach ($a in $ArgList) {
            $cmdParts += (Format-CmdArgument -Arg $a)
        }
        $psi.Arguments = '/d /s /c "' + ($cmdParts -join ' ') + '"'
    } else {
        $psi.FileName = $ExePath
        foreach ($a in $ArgList) {
            $psi.ArgumentList.Add($a)
        }
    }

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    [void]$proc.Start()
    try { $proc.StandardInput.Close() } catch {}
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()

    return [pscustomobject]@{
        Process = $proc
        OutTask = $outTask
        ErrTask = $errTask
    }
}

function Complete-BoundedChildProcess {
    param(
        $Handle,
        [bool]$KillOnNotExited
    )
    $proc = $Handle.Process
    $killAttempted = $false
    $cleanupOk = $true
    if ($KillOnNotExited -and (-not $proc.HasExited)) {
        try {
            $killAttempted = $true
            $proc.Kill($true)
        } catch {}
        if (-not $proc.WaitForExit(3000)) {
            $cleanupOk = $false
        }
    }
    $rootExitVerified = $proc.HasExited
    $exitCode = if ($rootExitVerified) { [int]$proc.ExitCode } else { -1 }
    $stdoutText = ''
    $stderrText = ''
    try {
        if ($Handle.OutTask.Wait(1000)) { $stdoutText = $Handle.OutTask.Result }
    } catch {}
    try {
        if ($Handle.ErrTask.Wait(1000)) { $stderrText = $Handle.ErrTask.Result }
    } catch {}
    try { $proc.Dispose() } catch {}

    $combined = if ([string]::IsNullOrEmpty($stderrText)) {
        $stdoutText
    } elseif ([string]::IsNullOrEmpty($stdoutText)) {
        $stderrText
    } else {
        $stdoutText + "`n" + $stderrText
    }
    return [pscustomobject]@{
        ExitCode         = $exitCode
        Output           = $combined
        CleanupOk        = $cleanupOk
        KillAttempted    = $killAttempted
        RootExitVerified = $rootExitVerified
    }
}

function Invoke-BoundedProcess {
    param(
        [string]$ExePath,
        [string[]]$ArgList,
        [string]$WorkDir,
        [int]$TimeoutMs,
        [scriptblock]$OnPoll = $null
    )
    $handle = Start-BoundedChildProcess -ExePath $ExePath -ArgList $ArgList -WorkDir $WorkDir
    $proc = $handle.Process
    $procStartUtc = try { $proc.StartTime.ToUniversalTime() } catch { $null }
    if ($null -ne $OnPoll) {
        try { & $OnPoll $proc.Id $procStartUtc } catch {}
    }
    $deadline = [datetime]::UtcNow.AddMilliseconds([Math]::Max(50, $TimeoutMs))
    $timedOut = $false

    while (-not $proc.HasExited) {
        $remMs = [int]([Math]::Max(0, ($deadline - [datetime]::UtcNow).TotalMilliseconds))
        if ($remMs -le 0) {
            $timedOut = $true
            break
        }
        $sliceMs = [Math]::Min(100, $remMs)
        [void]$proc.WaitForExit($sliceMs)
        if ($null -ne $OnPoll) {
            try { & $OnPoll $proc.Id $procStartUtc } catch {}
        }
    }

    $done = Complete-BoundedChildProcess -Handle $handle -KillOnNotExited $timedOut
    return [pscustomobject]@{
        ExitCode  = $done.ExitCode
        Output    = $done.Output
        TimedOut  = $timedOut
        CleanupOk = $done.CleanupOk
    }
}

function Invoke-ObserverSampleBounded {
    param(
        [string]$ObsScriptPath,
        [string]$StageName,
        [int[]]$TargetPidInts,
        [int]$MaxWinInt,
        [int]$TimeoutMs,
        [string]$WorkDir
    )
    $pwshExe = (Get-Process -Id $PID).Path
    $pidCsv = ($TargetPidInts | ForEach-Object { [string]$_ }) -join ','
    $args = @('-NoProfile', '-File', $ObsScriptPath, '-Stage', $StageName, '-TargetPids', $pidCsv, '-MaxWindows', ([string]$MaxWinInt))
    $procRes = Invoke-BoundedProcess -ExePath $pwshExe -ArgList $args -WorkDir $WorkDir -TimeoutMs $TimeoutMs
    if ($procRes.TimedOut) {
        return [ordered]@{
            ok                 = $false
            error              = 'OBSERVER_TIMEOUT'
            data_complete      = $false
            incomplete_reasons = @('OBSERVER_TIMEOUT')
            stage              = $StageName
            cleanup_ok         = $procRes.CleanupOk
        }
    }
    $joined = ([string]$procRes.Output).Trim()
    try {
        $parsed = $joined | ConvertFrom-Json -AsHashtable
        if ($parsed -is [System.Collections.IDictionary]) {
            return $parsed
        }
    } catch {}
    return [ordered]@{
        ok                 = $false
        error              = 'OBSERVER_OUTPUT_INVALID'
        data_complete      = $false
        incomplete_reasons = @('OBSERVER_OUTPUT_INVALID')
        stage              = $StageName
    }
}

function Build-ObserverRollup {
    param(
        $AfterOpenSample,
        [object[]]$DuringSamples,
        $AfterProbeSample,
        [int]$IntervalMs,
        [int]$MaxSamplesCap,
        [int]$MaxWindowsCap,
        [bool]$Capped
    )
    $isSummaryValid = {
        param($Sample)
        if ($null -eq $Sample -or ($Sample -isnot [System.Collections.IDictionary])) { return $false }
        if (($Sample['ok'] -ne $true) -or ($Sample['data_complete'] -ne $true) -or ($Sample['enum_capped'] -eq $true)) { return $false }
        $ts = $Sample['target_summary']
        if ($null -eq $ts -or ($ts -isnot [System.Collections.IDictionary])) { return $false }
        if ($ts['scope'] -cne 'all_target_windows_before_truncation') { return $false }
        foreach ($bk in @('foreground_in_target_tree', 'any_occluder', 'any_dwm_cloaked', 'any_iconic', 'any_zero_visible_hwnd')) {
            if ($ts[$bk] -isnot [bool]) { return $false }
        }
        foreach ($ik in @('hwnd_count', 'ws_visible_hwnd_count', 'effectively_shown_hwnd_count')) {
            $iv = $ts[$ik]
            if ($null -eq $iv -or ($iv -is [bool]) -or ($iv -is [string])) { return $false }
            if (-not ($iv -is [int] -or $iv -is [int64] -or $iv -is [long]) -or [int64]$iv -lt 0) { return $false }
        }
        return $true
    }

    $allSamples = [System.Collections.Generic.List[object]]::new()
    if ($null -ne $AfterOpenSample) { [void]$allSamples.Add($AfterOpenSample) }
    foreach ($s in $DuringSamples) { [void]$allSamples.Add($s) }
    if ($null -ne $AfterProbeSample) { [void]$allSamples.Add($AfterProbeSample) }

    $errCount = 0
    $incompleteCount = 0
    $missingTargetSummaryCount = 0
    $anyDesktopLocked = $false
    $anyDesktopUnknown = $false

    foreach ($s in $allSamples) {
        if ($null -eq $s -or ($s['ok'] -ne $true)) {
            $errCount++
            $incompleteCount++
            continue
        }
        $summaryOk = & $isSummaryValid $s
        if (-not $summaryOk) {
            if (($s['data_complete'] -eq $true) -and ($s['enum_capped'] -ne $true)) {
                $missingTargetSummaryCount++
            }
            $incompleteCount++
        } elseif (($s['data_complete'] -ne $true) -or ($s['enum_capped'] -eq $true)) {
            $incompleteCount++
        }
        if ($null -eq $s['input_desktop_accessible']) {
            $anyDesktopUnknown = $true
        } elseif ($s['input_desktop_accessible'] -eq $false) {
            $anyDesktopLocked = $true
        }
    }

    # Aggregate only from pre-truncation target_summary; missing/incomplete samples are excluded from negative conclusions
    $seenFgFalse = $false
    $seenOcc = $false
    $seenCloaked = $false
    $seenIconic = $false
    $seenZeroVisible = $false
    $validDuringCount = 0
    $excludedDuringCount = 0
    foreach ($s in $DuringSamples) {
        if (-not (& $isSummaryValid $s)) {
            $excludedDuringCount++
            continue
        }
        $validDuringCount++
        $ts = $s['target_summary']
        if (-not $ts['foreground_in_target_tree']) { $seenFgFalse = $true }
        if ($ts['any_occluder']) { $seenOcc = $true }
        if ($ts['any_dwm_cloaked']) { $seenCloaked = $true }
        if ($ts['any_iconic']) { $seenIconic = $true }
        if ($ts['any_zero_visible_hwnd']) { $seenZeroVisible = $true }
    }

    $cannotConcludeNegative = ($validDuringCount -eq 0) -or ($excludedDuringCount -gt 0)
    $anyFgFalse = if ($seenFgFalse) { $true } elseif ($cannotConcludeNegative) { 'unknown' } else { $false }
    $anyOcc = if ($seenOcc) { $true } elseif ($cannotConcludeNegative) { 'unknown' } else { $false }
    $anyCloaked = if ($seenCloaked) { $true } elseif ($cannotConcludeNegative) { 'unknown' } else { $false }
    $anyIconic = if ($seenIconic) { $true } elseif ($cannotConcludeNegative) { 'unknown' } else { $false }
    $anyZeroVisible = if ($seenZeroVisible) { $true } elseif ($cannotConcludeNegative) { 'unknown' } else { $false }

    return [ordered]@{
        sample_interval_ms                    = $IntervalMs
        max_samples                           = $MaxSamplesCap
        max_windows                           = $MaxWindowsCap
        during_probe_sample_count             = $DuringSamples.Count
        valid_summary_during_sample_count     = $validDuringCount
        excluded_missing_summary_sample_count = $excludedDuringCount
        missing_target_summary_count          = $missingTargetSummaryCount
        during_probe_capped                   = $Capped
        observer_error_count                  = $errCount
        incomplete_sample_count               = $incompleteCount
        any_foreground_false_during_probe     = $anyFgFalse
        any_occluder_during_probe             = $anyOcc
        any_dwm_cloaked_during_probe          = $anyCloaked
        any_iconic_during_probe               = $anyIconic
        any_zero_visible_hwnd_during_probe    = $anyZeroVisible
        any_input_desktop_inaccessible        = $anyDesktopLocked
        any_input_desktop_unknown             = $anyDesktopUnknown
    }
}

function Invoke-ReproSchedule {
    param(
        [string]$RepoRoot,
        [string[]]$Cases,
        [int]$RepeatInt,
        [string]$OrderName,
        [string]$OutDir,
        [int]$SampleIntervalMs,
        [int]$MaxSamples,
        [int]$MaxWindows,
        [int]$OpenTimeoutSec,
        [int]$CaseTimeoutSec,
        [int]$CloseTimeoutSec,
        [int]$ObserverTimeoutMs,
        [bool]$DryRun,
        [int]$ProcessQueryTimeoutMs = 5000,
        [scriptblock]$InjectedCliRunner = $null,
        [scriptblock]$InjectedStartRunCodeProcess = $null,
        [scriptblock]$InjectedProcessSnapshot = $null,
        [object]$InjectedSnapshotState = $null,
        [scriptblock]$InjectedObserverRunner = $null
    )

    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    $fixedProbeRel = 'scripts/bh07_browser/firefox_headed_input_probe.js'
    $fixedObserverRel = 'scripts/bh07_browser/firefox_native_window_observer.ps1'
    $fixedSoftwareCfgRel = 'docs/reviews/bh07/web_v2_20261113_evidence/firefox-software-config.json'
    $fixedDefaultCfgJson = '{"browser":{"browserName":"firefox","launchOptions":{"headless":false}}}'

    $resolvedProbePath = Join-Path $RepoRoot ($fixedProbeRel.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $resolvedProbePath -PathType Leaf)) {
        Fail-Guard 'GUARD_MISSING_PROBE' 'fixed probe file not found'
    }
    $probeRawBytes = [System.IO.File]::ReadAllBytes($resolvedProbePath)
    $probeSha256 = Get-BytesSha256Hex -Bytes $probeRawBytes
    $probeSourceText = $utf8NoBom.GetString($probeRawBytes)

    $resolvedObserverPath = Join-Path $RepoRoot ($fixedObserverRel.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $resolvedObserverPath -PathType Leaf)) {
        Fail-Guard 'GUARD_MISSING_OBSERVER' 'fixed observer script not found'
    }

    $resolvedSoftCfgPath = Join-Path $RepoRoot ($fixedSoftwareCfgRel.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $resolvedSoftCfgPath -PathType Leaf)) {
        Fail-Guard 'GUARD_MISSING_SOFTWARE_CONFIG' 'fixed software config file not found'
    }
    $softCfgBytes = [System.IO.File]::ReadAllBytes($resolvedSoftCfgPath)
    if (-not (Test-StrictSoftwareConfig -ConfigBytes $softCfgBytes)) {
        Fail-Guard 'GUARD_INVALID_SOFTWARE_CONFIG' 'software config failed strict baseline schema check'
    }
    $softCfgSha256 = Get-BytesSha256Hex -Bytes $softCfgBytes
    $softCfgText = $utf8NoBom.GetString($softCfgBytes)

    $defaultCfgBytes = $utf8NoBom.GetBytes($fixedDefaultCfgJson)
    $defaultCfgSha256 = Get-BytesSha256Hex -Bytes $defaultCfgBytes

    $invocationId = ([guid]::NewGuid().ToString('N')).Substring(0, 8)
    $outInfo = Test-OutDirSafeAndCreateUniqueRunDir -RepoRoot $RepoRoot -OutDir $OutDir -InvocationId $invocationId -DryRunOnly $DryRun
    $runSubDirFull = $outInfo.run_sub_dir_full
    $runSubDirRel = $outInfo.run_sub_dir_rel_forward

    $scheduleItems = [System.Collections.Generic.List[object]]::new()
    if ($OrderName -ceq 'interleaved') {
        for ($r = 1; $r -le $RepeatInt; $r++) {
            foreach ($c in $Cases) {
                [void]$scheduleItems.Add([pscustomobject]@{ case = $c; repeat_index = $r })
            }
        }
    } else {
        foreach ($c in $Cases) {
            for ($r = 1; $r -le $RepeatInt; $r++) {
                [void]$scheduleItems.Add([pscustomobject]@{ case = $c; repeat_index = $r })
            }
        }
    }

    $plannedRuns = [System.Collections.Generic.List[object]]::new()
    $runIdx = 0
    foreach ($item in $scheduleItems) {
        $runIdx++
        $runPad = $runIdx.ToString('00')
        $caseName = $item.case
        $renderMode = if ($caseName -ceq 'software-baseline') { 'software' } else { 'default' }
        $shortCase = if ($renderMode -ceq 'software') { 'sw' } else { 'def' }
        $runId = "run-$runPad-$caseName"
        $sessionName = "bh07-ff-$invocationId-$runPad-$shortCase"
        $driverRelForward = "$runSubDirRel/$runId-driver.js"
        $cfgRelForward = "$runSubDirRel/$runId-config.json"
        $outputJsonRelForward = "$runSubDirRel/$runId.json"

        $driverText = $null
        try {
            $driverText = New-ReproDriverText -ProbeSource $probeSourceText -RenderMode $renderMode -OutDirForward $runSubDirRel -RunId $runId
        } catch {
            Fail-Guard 'GUARD_INVALID_PROBE_SOURCE' 'probe source failed canonical invariants or markers'
        }
        $driverSha256 = Get-TextSha256Hex -Text $driverText

        $cfgText = if ($renderMode -ceq 'software') { $softCfgText } else { $fixedDefaultCfgJson }
        $cfgSha = if ($renderMode -ceq 'software') { $softCfgSha256 } else { $defaultCfgSha256 }

        $openArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'open', 'about:blank', '--browser=firefox', '--headed', "--config=$cfgRelForward")
        $runCodeArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'run-code', "--filename=$driverRelForward")
        $closeArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'close')

        [void]$plannedRuns.Add([ordered]@{
            run_index        = $runIdx
            run_id           = $runId
            repeat_index     = $item.repeat_index
            case             = $caseName
            render_mode      = $renderMode
            focus_mode       = 'baseline'
            session          = $sessionName
            config_path      = $cfgRelForward
            config_sha256    = $cfgSha
            config_text      = $cfgText
            driver_path      = $driverRelForward
            driver_sha256    = $driverSha256
            driver_text      = $driverText
            output_json_path = $outputJsonRelForward
            screenshots      = [ordered]@{
                home            = "$runSubDirRel/$runId-home.png"
                login_synthetic = "$runSubDirRel/$runId-login-synthetic.png"
                failure         = "$runSubDirRel/$runId-failure.png"
            }
            open_argv        = $openArgv
            run_code_argv    = $runCodeArgv
            close_argv       = $closeArgv
            observer_stages  = @('after_open', 'during_probe', 'after_probe')
        })
    }

    if ($DryRun) {
        $dryPlanned = [System.Collections.Generic.List[object]]::new()
        foreach ($p in $plannedRuns) {
            $clone = [ordered]@{}
            foreach ($k in $p.Keys) {
                if ($k -ne 'driver_text' -and $k -ne 'config_text') {
                    $clone[$k] = $p[$k]
                }
            }
            [void]$dryPlanned.Add($clone)
        }
        $dryPlanObj = [ordered]@{
            dry_run            = $true
            ok                 = $true
            error              = $null
            invocation_id      = $invocationId
            base_url           = 'http://127.0.0.1:8088'
            order              = $OrderName
            repeat             = $RepeatInt
            cases              = [string[]]$Cases
            out_dir            = $outInfo.out_dir_rel_forward
            run_sub_dir        = $runSubDirRel
            probe_path         = $fixedProbeRel
            probe_sha256       = $probeSha256
            observer_path      = $fixedObserverRel
            sample_interval_ms = $SampleIntervalMs
            max_samples        = $MaxSamples
            max_windows        = $MaxWindows
            open_timeout_sec        = $OpenTimeoutSec
            case_timeout_sec        = $CaseTimeoutSec
            close_timeout_sec       = $CloseTimeoutSec
            observer_timeout_ms     = $ObserverTimeoutMs
            process_query_timeout_ms = $ProcessQueryTimeoutMs
            planned_runs            = [object[]]$dryPlanned.ToArray()
        }
        return [pscustomobject]@{
            ExitCode = 0
            Summary  = $dryPlanObj
        }
    }

    $npxExe = $null
    if ($null -eq $InjectedCliRunner) {
        $npxCmdInfo = Get-Command 'npx.cmd' -ErrorAction SilentlyContinue
        if ($null -eq $npxCmdInfo) {
            Fail-Guard 'GUARD_NPX_MISSING' 'npx.cmd not found on PATH'
        }
        $npxExe = $npxCmdInfo.Source
    } else {
        $npxExe = 'npx.cmd'
    }

    $expectedCacheRoot = Get-ExpectedPlaywrightCacheRoot
    $caseSummaries = [System.Collections.Generic.List[object]]::new()
    $allCollectionOk = $true

    foreach ($plan in $plannedRuns) {
        $runId = $plan.run_id
        $driverFullPath = Join-Path $RepoRoot ($plan.driver_path.Replace('/', '\'))
        $cfgFullPath = Join-Path $RepoRoot ($plan.config_path.Replace('/', '\'))
        Write-Utf8NoBomSafe -FilePath $driverFullPath -Content $plan.driver_text
        Write-Utf8NoBomSafe -FilePath $cfgFullPath -Content $plan.config_text

        Assert-WrittenFileSha256 -FilePath $cfgFullPath -ExpectedSha256 $plan.config_sha256
        Assert-WrittenFileSha256 -FilePath $driverFullPath -ExpectedSha256 $plan.driver_sha256

        $openLogFullPath = Join-Path $runSubDirFull "$runId-open.log"
        $probeLogFullPath = Join-Path $runSubDirFull "$runId-probe.log"
        $closeLogFullPath = Join-Path $runSubDirFull "$runId-close.log"
        $outputJsonFullPath = Join-Path $RepoRoot ($plan.output_json_path.Replace('/', '\'))

        $startedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
        $openExit = $null
        $runCodeExit = $null
        $closeExit = $null
        $caseError = $null
        $cleanupOk = $true
        $cleanupError = $null
        $sessionAttempted = $false
        $targetRootPids = @()
        $targetPids = @()
        $pidAmbiguous = $false
        $pidReused = $false
        $pidsCapped = $false
        $afterOpenSample = $null
        $duringSamples = [System.Collections.Generic.List[object]]::new()
        $boundarySamples = [System.Collections.Generic.List[object]]::new()
        $duringCapped = $false
        $afterProbeSample = $null
        $probeLogSha256 = $null
        $probeResult = $null
        $safetyOk = $false
        $probeStatus = 'NOT_RUN'
        $probeStatusValid = $false
        $runProcHandle = $null
        $cleanupTrack = @{
            CimTimeoutCount        = 0
            CimUnverifiedStopCount = 0
            RunCodeKillAttempted   = $false
            RunCodeRootExitVerified = $null
        }

        $getProcs = {
            param([bool]$DuringOpen = $false, [int]$BudgetMs = $ProcessQueryTimeoutMs)
            $snapOut = Invoke-ProcessSnapshotBounded -SnapshotBlock $InjectedProcessSnapshot -SnapshotState $InjectedSnapshotState -TimeoutMs $BudgetMs -DuringOpen $DuringOpen
            if ($snapOut.TimedOut) {
                $cleanupTrack.CimTimeoutCount++
                if (-not $snapOut.StopSignalCompleted) {
                    $cleanupTrack.CimUnverifiedStopCount++
                }
            }
            return $snapOut
        }
        $runObs = {
            param($StageName, $Pids, $TimeoutMs)
            if ($null -ne $InjectedObserverRunner) {
                return (& $InjectedObserverRunner $StageName $Pids $MaxWindows $TimeoutMs)
            }
            return (Invoke-ObserverSampleBounded -ObsScriptPath $resolvedObserverPath -StageName $StageName -TargetPidInts $Pids -MaxWinInt $MaxWindows -TimeoutMs $TimeoutMs -WorkDir $RepoRoot)
        }

        try {
            $beforeSnap = & $getProcs $false $ProcessQueryTimeoutMs
            if (-not $beforeSnap.Ok) {
                $caseError = $beforeSnap.Error
                throw "CASE_ABORT:$caseError"
            }
            $beforeProcs = $beforeSnap.Processes
            $openStartedUtc = [datetime]::UtcNow
            $ownedLauncherMap = @{}
            $trackLauncher = {
                param([int]$RootProcPid, [Nullable[datetime]]$RootCreatedUtc = $null)
                if ($RootProcPid -gt 0 -and (-not $ownedLauncherMap.ContainsKey($RootProcPid))) {
                    $ownedLauncherMap[$RootProcPid] = if ($null -ne $RootCreatedUtc) { ([datetime]$RootCreatedUtc).ToUniversalTime() } else { $openStartedUtc }
                }
                if ($null -eq $InjectedCliRunner) {
                    try {
                        $snapDuring = & $getProcs $true ([Math]::Min(1000, $ProcessQueryTimeoutMs))
                        if ($snapDuring.Ok) {
                            foreach ($sp in $snapDuring.Processes) {
                                if ($null -eq $sp -or $null -eq $sp.ProcessId -or $null -eq $sp.ParentProcessId -or $null -eq $sp.CreationTimeUtc) { continue }
                                $spId = [int]$sp.ProcessId
                                if ($ownedLauncherMap.ContainsKey($spId)) { continue }
                                $spName = if ($sp.PSObject.Properties['Name'] -and $sp.Name) { [string]$sp.Name } else { [System.IO.Path]::GetFileName([string]$sp.ExecutablePath) }
                                if ($spName.Equals('firefox.exe', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                                $pp = [int]$sp.ParentProcessId
                                if ($ownedLauncherMap.ContainsKey($pp)) {
                                    $spCreated = ([datetime]$sp.CreationTimeUtc).ToUniversalTime()
                                    $ppCreated = ([datetime]$ownedLauncherMap[$pp]).ToUniversalTime()
                                    if ($spCreated -ge $ppCreated) {
                                        $ownedLauncherMap[$spId] = $spCreated
                                    }
                                }
                            }
                        }
                    } catch {}
                }
            }

            $sessionAttempted = $true
            $openCmdArgs = $plan.open_argv[1..($plan.open_argv.Count - 1)]
            $openRes = if ($null -ne $InjectedCliRunner) {
                & $InjectedCliRunner 'open' $openCmdArgs $RepoRoot ($OpenTimeoutSec * 1000) $plan.session $trackLauncher
            } else {
                Invoke-BoundedProcess -ExePath $npxExe -ArgList $openCmdArgs -WorkDir $RepoRoot -TimeoutMs ($OpenTimeoutSec * 1000) -OnPoll $trackLauncher
            }
            $openExit = [int]$openRes.ExitCode
            Write-Utf8NoBomSafe -FilePath $openLogFullPath -Content ([string]$openRes.Output)
            if (-not $openRes.CleanupOk) {
                $cleanupOk = $false
                $cleanupError = 'OPEN_TIMEOUT_CLEANUP_INCOMPLETE'
            }

            if ($openRes.TimedOut) {
                $caseError = 'OPEN_TIMEOUT'
            } elseif ($openExit -ne 0) {
                $caseError = 'OPEN_FAILED'
            } else {
                $selected = $null
                $pollDeadline = [datetime]::UtcNow.AddSeconds($OpenTimeoutSec)
                for ($poll = 0; $poll -lt 10; $poll++) {
                    $remPoll = [int]([Math]::Max(200, ($pollDeadline - [datetime]::UtcNow).TotalMilliseconds))
                    $snapAfter = & $getProcs $false ([Math]::Min($ProcessQueryTimeoutMs, $remPoll))
                    if (-not $snapAfter.Ok) {
                        $caseError = $snapAfter.Error
                        break
                    }
                    $afterProcs = $snapAfter.Processes
                    $addedL = $true
                    while ($addedL) {
                        $addedL = $false
                        foreach ($sp in $afterProcs) {
                            if ($null -eq $sp -or $null -eq $sp.ProcessId -or $null -eq $sp.ParentProcessId -or $null -eq $sp.CreationTimeUtc) { continue }
                            $spId = [int]$sp.ProcessId
                            if ($ownedLauncherMap.ContainsKey($spId)) { continue }
                            $spName = if ($sp.PSObject.Properties['Name'] -and $sp.Name) { [string]$sp.Name } else { [System.IO.Path]::GetFileName([string]$sp.ExecutablePath) }
                            if ($spName.Equals('firefox.exe', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                            $pp = [int]$sp.ParentProcessId
                            if ($ownedLauncherMap.ContainsKey($pp)) {
                                $spCreated = ([datetime]$sp.CreationTimeUtc).ToUniversalTime()
                                $ppCreated = ([datetime]$ownedLauncherMap[$pp]).ToUniversalTime()
                                if ($spCreated -ge $ppCreated) {
                                    $ownedLauncherMap[$spId] = $spCreated
                                    $addedL = $true
                                }
                            }
                        }
                    }
                    $selected = Select-PlaywrightFirefoxPids `
                        -BeforeProcesses $beforeProcs `
                        -AfterProcesses $afterProcs `
                        -OpenStartedUtc $openStartedUtc `
                        -ExpectedCacheRoot $expectedCacheRoot `
                        -OwnedLauncherMap $ownedLauncherMap `
                        -SessionName $plan.session `
                        -RunConfigRelPath $plan.config_path
                    if ($selected.ambiguous) {
                        $pidAmbiguous = $true
                        break
                    }
                    if ($selected.pids_capped) {
                        $pidsCapped = $true
                        break
                    }
                    if ($selected.pids.Count -gt 0) {
                        $targetRootPids = $selected.root_pids
                        $targetPids = $selected.pids
                        break
                    }
                    Start-Sleep -Milliseconds 200
                }

                if ($null -ne $caseError) {
                    # Preserve PROCESS_QUERY_TIMEOUT / PROCESS_QUERY_FAILED from open poll
                } elseif ($pidAmbiguous) {
                    $caseError = 'AMBIGUOUS_FIREFOX_ROOT'
                } elseif ($pidsCapped) {
                    $caseError = 'PID_TREE_CAPPED'
                } elseif ($targetPids.Count -eq 0) {
                    $caseError = 'FIREFOX_PID_NOT_FOUND'
                } else {
                    $trackedPidMap = $selected.pid_created_map
                    $afterOpenSample = & $runObs 'after_open' $targetPids $ObserverTimeoutMs

                    $runCodeCmdArgs = $plan.run_code_argv[1..($plan.run_code_argv.Count - 1)]
                    $caseDeadline = [datetime]::UtcNow.AddSeconds($CaseTimeoutSec)
                    $timedOut = $false
                    $probeRawOut = ''

                    if ($null -ne $InjectedStartRunCodeProcess -or $null -eq $InjectedCliRunner) {
                        $runProcHandle = if ($null -ne $InjectedStartRunCodeProcess) {
                            & $InjectedStartRunCodeProcess $runCodeCmdArgs $RepoRoot
                        } else {
                            Start-BoundedChildProcess -ExePath $npxExe -ArgList $runCodeCmdArgs -WorkDir $RepoRoot
                        }
                        $procObj = $runProcHandle.Process

                        while (-not $procObj.HasExited) {
                            $remMs = [int]([Math]::Max(0, ($caseDeadline - [datetime]::UtcNow).TotalMilliseconds))
                            if ($remMs -le 0) {
                                $timedOut = $true
                                break
                            }
                            $waitMs = [Math]::Min($SampleIntervalMs, $remMs)
                            [void]$procObj.WaitForExit($waitMs)
                            if ($procObj.HasExited) {
                                break
                            }
                            $remAfterWait = [int]([Math]::Max(0, ($caseDeadline - [datetime]::UtcNow).TotalMilliseconds))
                            if ($remAfterWait -le 0) {
                                $timedOut = $true
                                break
                            }

                            $snapBudget = [Math]::Min($ProcessQueryTimeoutMs, $remAfterWait)
                            $snapLoop = & $getProcs $false $snapBudget
                            if (-not $snapLoop.Ok) {
                                $caseError = $snapLoop.Error
                                break
                            }
                            if ($procObj.HasExited) {
                                break
                            }

                            $trackUpdate = Update-TrackedFirefoxPids `
                                -TrackedPidMap $trackedPidMap `
                                -CurrentProcesses $snapLoop.Processes `
                                -OpenStartedUtc $openStartedUtc `
                                -ExpectedCacheRoot $expectedCacheRoot `
                                -BeforeProcesses $beforeProcs `
                                -OwnedLauncherMap $ownedLauncherMap `
                                -SessionName $plan.session `
                                -RunConfigRelPath $plan.config_path
                            $trackedPidMap = $trackUpdate.updated_pid_map
                            if ($trackUpdate.reused_detected) {
                                $pidReused = $true
                            }
                            if ($trackUpdate.ambiguous_detected) {
                                $pidAmbiguous = $true
                                $caseError = 'AMBIGUOUS_FIREFOX_ROOT'
                                break
                            }
                            if ($trackUpdate.pids_capped) {
                                $pidsCapped = $true
                                $caseError = 'PID_TREE_CAPPED'
                                break
                            }
                            if ($trackUpdate.active_pids.Count -gt 0) {
                                $targetPids = $trackUpdate.active_pids
                            } else {
                                $caseError = 'TARGET_PID_LOST'
                                break
                            }

                            $remBeforeObs = [int]([Math]::Max(0, ($caseDeadline - [datetime]::UtcNow).TotalMilliseconds))
                            if ($remBeforeObs -le 0) {
                                $timedOut = $true
                                break
                            }
                            if ($procObj.HasExited) {
                                break
                            }

                            if ($duringSamples.Count -lt $MaxSamples) {
                                $obsBudget = [Math]::Min($ObserverTimeoutMs, $remBeforeObs)
                                $sample = & $runObs 'during_probe' $trackUpdate.active_pids $obsBudget
                                $obsFinishedUtc = [datetime]::UtcNow

                                $isPostExitOrBoundary = $false
                                if ($procObj.HasExited) {
                                    try {
                                        $cliExitUtc = $procObj.ExitTime.ToUniversalTime()
                                        if ($obsFinishedUtc -ge $cliExitUtc) {
                                            $isPostExitOrBoundary = $true
                                        }
                                    } catch {
                                        $isPostExitOrBoundary = $true
                                    }
                                }

                                if ($isPostExitOrBoundary) {
                                    if ($boundarySamples.Count -lt 20) {
                                        [void]$boundarySamples.Add([ordered]@{
                                            excluded_reason = 'FINISHED_AT_OR_AFTER_CLI_EXIT'
                                            sample          = $sample
                                        })
                                    }
                                    break
                                }

                                [void]$duringSamples.Add($sample)
                            } else {
                                $duringCapped = $true
                            }
                        }

                        if ($timedOut -or ($null -ne $caseError)) {
                            if ($timedOut) {
                                $caseError = 'RUN_CODE_TIMEOUT'
                            }
                            $doneProc = Complete-BoundedChildProcess -Handle $runProcHandle -KillOnNotExited $true
                            $cleanupTrack.RunCodeKillAttempted = $doneProc.KillAttempted
                            $cleanupTrack.RunCodeRootExitVerified = $doneProc.RootExitVerified
                            $runProcHandle = $null
                            if (-not $doneProc.CleanupOk) {
                                $cleanupOk = $false
                                $cleanupError = 'RUN_CODE_CHILD_EXIT_FAILED'
                            }
                            $probeRawOut = [string]$doneProc.Output
                            Write-Utf8NoBomSafe -FilePath $probeLogFullPath -Content $probeRawOut
                            $probeLogSha256 = Get-TextSha256Hex -Text $probeRawOut
                        } else {
                            $doneProc = Complete-BoundedChildProcess -Handle $runProcHandle -KillOnNotExited $false
                            $runProcHandle = $null
                            $runCodeExit = $doneProc.ExitCode
                            $probeRawOut = [string]$doneProc.Output
                        }
                    } else {
                        $cliRes = & $InjectedCliRunner 'run-code' $runCodeCmdArgs $RepoRoot ($CaseTimeoutSec * 1000) $plan.session $trackLauncher
                        $runCodeExit = [int]$cliRes.ExitCode
                        $probeRawOut = [string]$cliRes.Output
                    }

                    if ((-not $timedOut) -and ($null -eq $caseError)) {
                        Write-Utf8NoBomSafe -FilePath $probeLogFullPath -Content $probeRawOut
                        $probeLogSha256 = Get-TextSha256Hex -Text $probeRawOut

                        $probeResult = ConvertFrom-PlaywrightRunCodeOutput -RawOutput $probeRawOut
                        $gate = Test-ProbeSafetyAndOutcome -ProbeResult $probeResult -ExpectedRenderMode $plan.render_mode
                        $safetyOk = $gate.safety_ok
                        $probeStatus = $gate.probe_status
                        $probeStatusValid = $gate.probe_status_valid

                        if ($runCodeExit -ne 0) {
                            $caseError = 'RUN_CODE_FAILED'
                        } elseif ($null -eq $probeResult) {
                            $caseError = 'PROBE_RESULT_MISSING_OR_INVALID'
                        } elseif (-not $probeStatusValid) {
                            $caseError = 'PROBE_STATUS_INVALID'
                        } elseif (-not $safetyOk) {
                            $caseError = 'PROBE_SAFETY_GATE_FAILED'
                        } elseif ($duringSamples.Count -lt 1) {
                            $caseError = 'MISSING_DURING_PROBE_SAMPLES'
                        } elseif ($pidReused) {
                            $caseError = 'FIREFOX_PID_REUSED_OR_LOST'
                        }
                    }

                    $afterSnap = & $getProcs $false $ProcessQueryTimeoutMs
                    if (-not $afterSnap.Ok) {
                        $afterProbeSample = [ordered]@{ ok = $false; error = $afterSnap.Error; data_complete = $false; incomplete_reasons = @($afterSnap.Error); stage = 'after_probe' }
                        if ($null -eq $caseError) { $caseError = $afterSnap.Error }
                    } else {
                        $afterUpdate = Update-TrackedFirefoxPids `
                            -TrackedPidMap $trackedPidMap `
                            -CurrentProcesses $afterSnap.Processes `
                            -OpenStartedUtc $openStartedUtc `
                            -ExpectedCacheRoot $expectedCacheRoot `
                            -BeforeProcesses $beforeProcs `
                            -OwnedLauncherMap $ownedLauncherMap `
                            -SessionName $plan.session `
                            -RunConfigRelPath $plan.config_path
                        if ($afterUpdate.reused_detected) { $pidReused = $true }
                        if ($afterUpdate.ambiguous_detected) {
                            $pidAmbiguous = $true
                            if ($null -eq $caseError) { $caseError = 'AMBIGUOUS_FIREFOX_ROOT' }
                        }
                        if ($afterUpdate.pids_capped) {
                            $pidsCapped = $true
                            if ($null -eq $caseError) { $caseError = 'PID_TREE_CAPPED' }
                        }
                        $afterProbeSample = if ($afterUpdate.active_pids.Count -gt 0) {
                            & $runObs 'after_probe' $afterUpdate.active_pids $ObserverTimeoutMs
                        } else {
                            [ordered]@{ ok = $false; error = 'TARGET_PID_LOST'; data_complete = $false; incomplete_reasons = @('TARGET_PID_LOST'); stage = 'after_probe' }
                        }
                    }
                }
            }
        } catch {
            if (-not $caseError) {
                $caseError = 'UNEXPECTED_RUNNER_ERROR'
            }
        } finally {
            if ($null -ne $runProcHandle) {
                try {
                    $leftoverDone = Complete-BoundedChildProcess -Handle $runProcHandle -KillOnNotExited $true
                    $cleanupTrack.RunCodeKillAttempted = $leftoverDone.KillAttempted
                    $cleanupTrack.RunCodeRootExitVerified = $leftoverDone.RootExitVerified
                    if (-not $leftoverDone.CleanupOk) {
                        $cleanupOk = $false
                        $cleanupError = 'RUN_CODE_CHILD_EXIT_FAILED'
                    }
                } catch {
                    $cleanupOk = $false
                    $cleanupError = 'RUN_CODE_CLEANUP_EXCEPTION'
                }
            }

            if ($sessionAttempted) {
                try {
                    $closeCmdArgs = $plan.close_argv[1..($plan.close_argv.Count - 1)]
                    $closeRes = if ($null -ne $InjectedCliRunner) {
                        & $InjectedCliRunner 'close' $closeCmdArgs $RepoRoot ($CloseTimeoutSec * 1000) $plan.session $null
                    } else {
                        Invoke-BoundedProcess -ExePath $npxExe -ArgList $closeCmdArgs -WorkDir $RepoRoot -TimeoutMs ($CloseTimeoutSec * 1000)
                    }
                    $closeExit = [int]$closeRes.ExitCode
                    Write-Utf8NoBomSafe -FilePath $closeLogFullPath -Content ([string]$closeRes.Output)
                    if ($closeRes.TimedOut) {
                        $cleanupOk = $false
                        $cleanupError = 'CLOSE_TIMEOUT'
                    } elseif ($closeExit -ne 0 -or (-not $closeRes.CleanupOk)) {
                        $cleanupOk = $false
                        $cleanupError = 'CLOSE_NONZERO_EXIT'
                    }
                } catch {
                    $cleanupOk = $false
                    $cleanupError = 'CLOSE_EXCEPTION'
                }
            }
        }

        $finishedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
        $obsRollup = Build-ObserverRollup `
            -AfterOpenSample $afterOpenSample `
            -DuringSamples $duringSamples.ToArray() `
            -AfterProbeSample $afterProbeSample `
            -IntervalMs $SampleIntervalMs `
            -MaxSamplesCap $MaxSamples `
            -MaxWindowsCap $MaxWindows `
            -Capped $duringCapped

        $closeConditionOk = if ($sessionAttempted) { ($closeExit -eq 0) -and $cleanupOk } else { $true }
        $collectionOk = ($null -eq $caseError) -and
            ($openExit -eq 0) -and
            ($runCodeExit -eq 0) -and
            $closeConditionOk -and
            ($targetPids.Count -gt 0) -and
            (-not $pidAmbiguous) -and
            (-not $pidReused) -and
            (-not $pidsCapped) -and
            ($duringSamples.Count -ge 1) -and
            $safetyOk -and
            $probeStatusValid -and
            ($obsRollup.observer_error_count -eq 0) -and
            ($obsRollup.incomplete_sample_count -eq 0)

        if (-not $collectionOk) {
            $allCollectionOk = $false
        }
        $caseOk = $collectionOk -and ($probeStatus -ceq 'PASS')

        $caseRecord = [ordered]@{
            schema_version      = 2
            invocation_id       = $invocationId
            run_index           = $plan.run_index
            run_id              = $runId
            repeat_index        = $plan.repeat_index
            case                = $plan.case
            render_mode         = $plan.render_mode
            focus_mode          = $plan.focus_mode
            session             = $plan.session
            base_url            = 'http://127.0.0.1:8088'
            started_at_utc      = $startedAtUtc
            finished_at_utc     = $finishedAtUtc
            probe_source_path   = $fixedProbeRel
            probe_source_sha256 = $probeSha256
            driver_path         = $plan.driver_path
            driver_sha256       = $plan.driver_sha256
            config_path         = $plan.config_path
            config_sha256       = $plan.config_sha256
            open_argv           = $plan.open_argv
            run_code_argv       = $plan.run_code_argv
            close_argv          = $plan.close_argv
            session_attempted   = $sessionAttempted
            open_exit           = $openExit
            run_code_exit       = $runCodeExit
            close_exit          = $closeExit
            cleanup_ok          = $cleanupOk
            cleanup_error       = $cleanupError
            cleanup_scope       = [ordered]@{
                cim_timeout_count                 = $cleanupTrack.CimTimeoutCount
                cim_timeout_unverified_stop_count = $cleanupTrack.CimUnverifiedStopCount
                run_code_kill_attempted           = $cleanupTrack.RunCodeKillAttempted
                run_code_root_exit_verified       = $cleanupTrack.RunCodeRootExitVerified
                run_code_descendants_exit_verified = $false
            }
            collection_ok       = $collectionOk
            case_ok             = $caseOk
            probe_status        = $probeStatus
            case_error          = $caseError
            pid_ambiguous       = $pidAmbiguous
            pid_reused_or_lost  = $pidReused
            pids_capped         = $pidsCapped
            target_root_pids    = [int[]]$targetRootPids
            target_firefox_pids = [int[]]$targetPids
            observer_summary    = $obsRollup
            observer_samples    = [ordered]@{
                after_open                     = $afterOpenSample
                during_probe                   = [object[]]$duringSamples.ToArray()
                after_probe                    = $afterProbeSample
                boundary_or_post_exit_samples  = [object[]]$boundarySamples.ToArray()
            }
            probe_log_path      = "$runSubDirRel/$runId-probe.log"
            probe_log_sha256    = $probeLogSha256
            probe_result        = $probeResult
            screenshots         = $plan.screenshots
        }

        Write-Utf8NoBomSafe -FilePath $outputJsonFullPath -Content ($caseRecord | ConvertTo-Json -Depth 12)

        [void]$caseSummaries.Add([ordered]@{
            run_index                          = $plan.run_index
            run_id                             = $runId
            case                               = $plan.case
            collection_ok                      = $collectionOk
            cleanup_ok                         = $cleanupOk
            case_ok                            = $caseOk
            probe_status                       = $probeStatus
            case_error                         = $caseError
            cleanup_error                      = $cleanupError
            failure_stage                      = if ($null -ne $probeResult) { $probeResult['failure_stage'] } else { $null }
            error_code                         = if ($null -ne $probeResult) { $probeResult['error_code'] } else { $null }
            during_probe_sample_count          = $obsRollup.during_probe_sample_count
            incomplete_sample_count            = $obsRollup.incomplete_sample_count
            any_foreground_false_during_probe  = $obsRollup.any_foreground_false_during_probe
            any_occluder_during_probe          = $obsRollup.any_occluder_during_probe
            any_dwm_cloaked_during_probe       = $obsRollup.any_dwm_cloaked_during_probe
            any_iconic_during_probe            = $obsRollup.any_iconic_during_probe
            any_zero_visible_hwnd_during_probe = $obsRollup.any_zero_visible_hwnd_during_probe
            any_input_desktop_inaccessible     = $obsRollup.any_input_desktop_inaccessible
            output_json_path                   = $plan.output_json_path
        })
    }

    $casePassCount = @($caseSummaries | Where-Object { $_.case_ok -eq $true }).Count
    $caseFailCount = @($caseSummaries | Where-Object { $_.collection_ok -eq $true -and $_.probe_status -ceq 'FAIL' }).Count
    $collectionErrorCount = @($caseSummaries | Where-Object { $_.collection_ok -ne $true }).Count
    $allCasesPassed = $allCollectionOk -and ($casePassCount -eq $caseSummaries.Count) -and ($caseSummaries.Count -gt 0)

    $verdict = if ($allCasesPassed) {
        'PASS'
    } elseif ($allCollectionOk) {
        'FAIL'
    } else {
        'ERROR'
    }

    $exitCode = if ($verdict -ceq 'PASS') {
        0
    } elseif ($verdict -ceq 'FAIL') {
        2
    } else {
        1
    }

    $summaryObj = [ordered]@{
        dry_run                = $false
        ok                     = $allCasesPassed
        collection_ok          = $allCollectionOk
        all_cases_passed       = $allCasesPassed
        verdict                = $verdict
        exit_code_convention   = '0=ALL_PASS, 2=COLLECTION_OK_PROBE_FAIL, 1=COLLECTION_OR_GUARD_ERROR'
        error                  = if ($verdict -ceq 'PASS') { $null } elseif ($verdict -ceq 'FAIL') { 'ONE_OR_MORE_PROBES_FAILED' } else { 'COLLECTION_OR_SAFETY_ERROR' }
        invocation_id          = $invocationId
        base_url               = 'http://127.0.0.1:8088'
        order                  = $OrderName
        repeat                 = $RepeatInt
        cases                  = [string[]]$Cases
        out_dir                = $outInfo.out_dir_rel_forward
        run_sub_dir            = $runSubDirRel
        probe_path             = $fixedProbeRel
        probe_sha256           = $probeSha256
        total_runs             = $caseSummaries.Count
        case_pass_count        = $casePassCount
        case_fail_count        = $caseFailCount
        collection_error_count = $collectionErrorCount
        runs                   = [object[]]$caseSummaries.ToArray()
    }
    $summaryFullPath = Join-Path $runSubDirFull 'repro-summary.json'
    Write-Utf8NoBomSafe -FilePath $summaryFullPath -Content ($summaryObj | ConvertTo-Json -Depth 10)

    return [pscustomobject]@{
        ExitCode = $exitCode
        Summary  = $summaryObj
    }
}

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))

try {
    if ($null -ne $UnexpectedArgs -and $UnexpectedArgs.Count -gt 0) {
        Fail-Guard 'GUARD_UNEXPECTED_ARGS' 'unexpected command-line arguments'
    }

    $normalizedCases = [System.Collections.Generic.List[string]]::new()
    $seenCases = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    if ($null -ne $Cases) {
        foreach ($rawCase in $Cases) {
            if ($null -eq $rawCase) { Fail-Guard 'GUARD_INVALID_CASE' 'null case value' }
            $parts = if ($rawCase.Contains(',')) { $rawCase.Split(',') } else { @($rawCase) }
            foreach ($part in $parts) {
                $c = $part.Trim()
                if ($c -cne 'default-baseline' -and $c -cne 'software-baseline') {
                    Fail-Guard 'GUARD_INVALID_CASE' 'case must be default-baseline or software-baseline'
                }
                if (-not $seenCases.Add($c)) {
                    Fail-Guard 'GUARD_INVALID_CASE' 'duplicate case in -Cases'
                }
                [void]$normalizedCases.Add($c)
            }
        }
    }
    if ($normalizedCases.Count -eq 0) {
        Fail-Guard 'GUARD_INVALID_CASE' 'at least one case is required'
    }

    [int]$repeatInt = 0
    if (-not [int]::TryParse($Repeat, [ref]$repeatInt) -or $repeatInt -lt 1 -or $repeatInt -gt 10) {
        Fail-Guard 'GUARD_INVALID_REPEAT' '-Repeat must be an integer between 1 and 10'
    }

    if ($Order -cne 'grouped' -and $Order -cne 'interleaved') {
        Fail-Guard 'GUARD_INVALID_ORDER' '-Order must be grouped or interleaved'
    }
    $effectiveOrder = if ($Interleaved) { 'interleaved' } else { $Order }

    if (-not (Test-LoopbackBaseUrl -Url $BaseUrl)) {
        Fail-Guard 'GUARD_NON_LOOPBACK_BASE_URL' 'BASE_URL must strictly match http://127.0.0.1:8088'
    }

    [int]$sampleIntervalInt = 0
    if (-not [int]::TryParse($SampleIntervalMs, [ref]$sampleIntervalInt) -or $sampleIntervalInt -lt 200 -or $sampleIntervalInt -gt 5000) {
        Fail-Guard 'GUARD_INVALID_SAMPLE_INTERVAL' '-SampleIntervalMs must be 200..5000'
    }

    [int]$maxSamplesInt = 0
    if (-not [int]::TryParse($MaxSamples, [ref]$maxSamplesInt) -or $maxSamplesInt -lt 1 -or $maxSamplesInt -gt 300) {
        Fail-Guard 'GUARD_INVALID_MAX_SAMPLES' '-MaxSamples must be 1..300'
    }

    [int]$maxWindowsInt = 0
    if (-not [int]::TryParse($MaxWindows, [ref]$maxWindowsInt) -or $maxWindowsInt -lt 1 -or $maxWindowsInt -gt 64) {
        Fail-Guard 'GUARD_INVALID_MAX_WINDOWS' '-MaxWindows must be 1..64'
    }

    [int]$openTimeoutInt = 0
    if (-not [int]::TryParse($OpenTimeoutSeconds, [ref]$openTimeoutInt) -or $openTimeoutInt -lt 10 -or $openTimeoutInt -gt 300) {
        Fail-Guard 'GUARD_INVALID_OPEN_TIMEOUT' '-OpenTimeoutSeconds must be 10..300'
    }

    [int]$caseTimeoutInt = 0
    if (-not [int]::TryParse($CaseTimeoutSeconds, [ref]$caseTimeoutInt) -or $caseTimeoutInt -lt 10 -or $caseTimeoutInt -gt 300) {
        Fail-Guard 'GUARD_INVALID_CASE_TIMEOUT' '-CaseTimeoutSeconds must be 10..300'
    }

    [int]$closeTimeoutInt = 0
    if (-not [int]::TryParse($CloseTimeoutSeconds, [ref]$closeTimeoutInt) -or $closeTimeoutInt -lt 5 -or $closeTimeoutInt -gt 120) {
        Fail-Guard 'GUARD_INVALID_CLOSE_TIMEOUT' '-CloseTimeoutSeconds must be 5..120'
    }

    [int]$obsTimeoutInt = 0
    if (-not [int]::TryParse($ObserverTimeoutMs, [ref]$obsTimeoutInt) -or $obsTimeoutInt -lt 200 -or $obsTimeoutInt -gt 10000) {
        Fail-Guard 'GUARD_INVALID_OBSERVER_TIMEOUT' '-ObserverTimeoutMs must be 200..10000'
    }

    [int]$procQueryTimeoutInt = 0
    if (-not [int]::TryParse($ProcessQueryTimeoutMs, [ref]$procQueryTimeoutInt) -or $procQueryTimeoutInt -lt 200 -or $procQueryTimeoutInt -gt 15000) {
        Fail-Guard 'GUARD_INVALID_PROCESS_QUERY_TIMEOUT' '-ProcessQueryTimeoutMs must be 200..15000'
    }

    $runResult = Invoke-ReproSchedule `
        -RepoRoot $repoRoot `
        -Cases ([string[]]$normalizedCases.ToArray()) `
        -RepeatInt $repeatInt `
        -OrderName $effectiveOrder `
        -OutDir $OutDir `
        -SampleIntervalMs $sampleIntervalInt `
        -MaxSamples $maxSamplesInt `
        -MaxWindows $maxWindowsInt `
        -OpenTimeoutSec $openTimeoutInt `
        -CaseTimeoutSec $caseTimeoutInt `
        -CloseTimeoutSec $closeTimeoutInt `
        -ObserverTimeoutMs $obsTimeoutInt `
        -DryRun ([bool]$DryRun) `
        -ProcessQueryTimeoutMs $procQueryTimeoutInt

    Write-Output ($runResult.Summary | ConvertTo-Json -Depth 10)
    exit ([int]$runResult.ExitCode)
} catch {
    $failOut = [ordered]@{
        dry_run = [bool]$DryRun
        ok      = $false
        error   = $script:GuardErrorCode
        message = $script:GuardErrorMsg
    }
    Write-Output ($failOut | ConvertTo-Json -Compress)
    exit 1
}
