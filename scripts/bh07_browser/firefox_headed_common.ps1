function Fail-Guard {
    param(
        [string]$Code,
        [string]$Message
    )
    $script:GuardErrorCode = $Code
    $script:GuardErrorMsg = "Guard failed: $Message"
    throw "REPRO_GUARD:$Code"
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

function Expand-OwnedLauncherMap {
    param(
        [hashtable]$LauncherMap,
        [object[]]$Processes
    )
    if ($null -eq $LauncherMap -or $null -eq $Processes) {
        return
    }
    $added = $true
    while ($added) {
        $added = $false
        foreach ($sp in $Processes) {
            if ($null -eq $sp -or $null -eq $sp.ProcessId -or $null -eq $sp.ParentProcessId -or $null -eq $sp.CreationTimeUtc) { continue }
            $spId = [int]$sp.ProcessId
            if ($LauncherMap.ContainsKey($spId)) { continue }
            $spName = if ($sp.PSObject.Properties['Name'] -and $sp.Name) { [string]$sp.Name } else { [System.IO.Path]::GetFileName([string]$sp.ExecutablePath) }
            if ($spName.Equals('firefox.exe', [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            $pp = [int]$sp.ParentProcessId
            if ($LauncherMap.ContainsKey($pp)) {
                $spCreated = ([datetime]$sp.CreationTimeUtc).ToUniversalTime()
                $ppCreated = ([datetime]$LauncherMap[$pp]).ToUniversalTime()
                if ($spCreated -ge $ppCreated) {
                    $LauncherMap[$spId] = $spCreated
                    $added = $true
                }
            }
        }
    }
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
