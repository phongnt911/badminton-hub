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

. (Join-Path $PSScriptRoot 'firefox_headed_common.ps1')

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
                            Expand-OwnedLauncherMap -LauncherMap $ownedLauncherMap -Processes $snapDuring.Processes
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
                    Expand-OwnedLauncherMap -LauncherMap $ownedLauncherMap -Processes $afterProcs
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
