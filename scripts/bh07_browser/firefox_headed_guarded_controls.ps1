$ErrorActionPreference = 'Stop'

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$observerPath = Join-Path $PSScriptRoot 'firefox_native_window_observer.ps1'
$commonPath = Join-Path $PSScriptRoot 'firefox_headed_common.ps1'
$reproPath = Join-Path $PSScriptRoot 'firefox_native_repro.ps1'
$guardedRunPath = Join-Path $PSScriptRoot 'firefox_headed_guarded_run.ps1'

$scratchDir = Join-Path $repoRoot '.build\bh07-firefox-guarded-controls-tmp'
New-Item -ItemType Directory -Force -Path $scratchDir | Out-Null

$script:TotalControls = 0
$script:FailedControls = 0

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )
    if (-not $Condition) {
        throw "Assertion failed: $Message"
    }
}

function Assert-Equal {
    param(
        $Actual,
        $Expected,
        [string]$Message
    )
    if ($Actual -ne $Expected) {
        throw "Assertion failed ($Message): expected '$Expected', actual '$Actual'"
    }
}

function Get-FileSha256Lower {
    param([string]$FilePath)
    $bytes = [System.IO.File]::ReadAllBytes($FilePath)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Invoke-PwshScript {
    param(
        [string]$ScriptPath,
        [string[]]$Arguments = @(),
        [string]$WorkingDirectory = $repoRoot
    )
    if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
        throw "Script missing: $ScriptPath"
    }
    $pwshExe = (Get-Process -Id $PID).Path
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $pwshExe
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.ArgumentList.Add('-NoProfile')
    $psi.ArgumentList.Add('-File')
    $psi.ArgumentList.Add($ScriptPath)
    foreach ($arg in $Arguments) {
        $psi.ArgumentList.Add($arg)
    }

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    [void]$proc.Start()
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    if (-not $proc.WaitForExit(30000)) {
        try { $proc.Kill($true) } catch {}
        throw "Timed out running $ScriptPath"
    }
    [void]$stdoutTask.Wait()
    [void]$stderrTask.Wait()
    return [pscustomobject]@{
        ExitCode = $proc.ExitCode
        StdOut   = $stdoutTask.Result.Trim()
        StdErr   = $stderrTask.Result.Trim()
    }
}

function Import-ScriptFunctionsFromAst {
    param(
        [string]$ScriptPath,
        [string[]]$FunctionNames
    )
    if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
        throw "Script missing for AST import: $ScriptPath"
    }
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($ScriptPath, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) {
        throw "Parse errors in $ScriptPath"
    }
    $defs = $ast.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and ($FunctionNames -contains $node.Name)
    }, $true)
    $foundNames = @($defs | ForEach-Object { $_.Name })
    foreach ($fn in $FunctionNames) {
        if ($foundNames -notcontains $fn) {
            throw "Missing function '$fn' in $ScriptPath"
        }
    }
    foreach ($def in $defs) {
        $fnText = $def.Extent.Text -replace '^\s*function\s+', 'function script:'
        $sb = [scriptblock]::Create($fnText)
        . $sb
    }
}

function Invoke-Control {
    param(
        [string]$Name,
        [scriptblock]$Body
    )
    $script:TotalControls++
    try {
        & $Body
        Write-Output "$Name PASS"
    } catch {
        $script:FailedControls++
        Write-Output "$Name FAIL: $($_.Exception.Message)"
    }
}

function Import-GuardedHarnessFunctions {
    Import-ScriptFunctionsFromAst -ScriptPath $commonPath -FunctionNames @(
        'Fail-Guard', 'Get-ExpectedPlaywrightCacheRoot', 'Test-MsPlaywrightFirefoxPath',
        'Expand-OwnedLauncherMap', 'Select-PlaywrightFirefoxPids', 'Update-TrackedFirefoxPids',
        'Test-SafeCmdArgument', 'Test-OutDirSafeAndCreateUniqueRunDir', 'Write-Utf8NoBomSafe',
        'ConvertFrom-PlaywrightRunCodeOutput', 'Get-BytesSha256Hex', 'Get-TextSha256Hex',
        'Assert-WrittenFileSha256', 'Invoke-ProcessSnapshotBounded', 'Get-LocalProcessesSnapshot',
        'Format-CmdArgument', 'Start-BoundedChildProcess', 'Complete-BoundedChildProcess',
        'Invoke-BoundedProcess', 'Invoke-ObserverSampleBounded', 'Build-ObserverRollup'
    )
    Import-ScriptFunctionsFromAst -ScriptPath $guardedRunPath -FunctionNames @(
        'Test-GuardedLabel', 'Resolve-GuardedDriverFile', 'Test-StrictGuardedConfig',
        'Get-GuardedModeConfigSpec', 'Test-GuardedObserverSampleSchema', 'Test-GuardedCompleteObserverSample',
        'Test-GuardedPreconditionSample', 'ConvertFrom-GuardedRunCodeOutput',
        'New-GuardedNormalizedDriverResult', 'New-GuardedAbortedDriverOutcome', 'Write-GuardedNormalizedDriverLog', 'Test-GuardedDriverOutcome', 'Invoke-GuardedRun'
    )
}

function New-MockObserverSample {
    param(
        [string]$StageName = 'after_open',
        [int[]]$Pids = @(7001),
        [bool]$Ok = $true,
        [bool]$DataComplete = $true,
        [bool]$EnumCapped = $false,
        [bool]$SnapshotStable = $true,
        $InputDesktopAccessible = $true,
        [bool]$ScreenLockedSuspected = $false,
        [bool]$ForegroundIsNull = $false,
        [bool]$ForegroundInTargetTree = $true,
        [bool]$AnyOccluder = $false,
        [bool]$AnyCloaked = $false,
        [bool]$AnyIconic = $false,
        [bool]$AnyZeroVisible = $false,
        [int]$HwndCount = 1,
        [int]$WsVisibleCount = 1,
        [int]$EffectivelyShownCount = 1,
        [bool]$OmitTargetSummary = $false
    )
    $sample = [ordered]@{
        ok                        = $Ok
        error                     = if ($Ok) { $null } else { 'INCOMPLETE_WIN32_SNAPSHOT' }
        data_complete             = $DataComplete
        incomplete_reasons        = if ($DataComplete) { @() } else { @('DWM_ATTR_ERROR') }
        snapshot_stable           = $SnapshotStable
        enum_capped               = $EnumCapped
        stage                     = $StageName
        input_desktop_accessible  = $InputDesktopAccessible
        input_desktop_status      = if ($null -eq $InputDesktopAccessible) { 'unknown' } elseif ($InputDesktopAccessible) { 'accessible' } else { 'inaccessible_or_locked' }
        screen_locked_suspected   = $ScreenLockedSuspected
        monitor_count             = 1
        foreground_is_null        = $ForegroundIsNull
        foreground_in_target_tree = $ForegroundInTargetTree
        hwnd_count                = $HwndCount
        visible_hwnd_count        = $EffectivelyShownCount
        ws_visible_hwnd_count     = $WsVisibleCount
        effectively_shown_hwnd_count = $EffectivelyShownCount
        windows_returned          = 1
        windows_truncated         = $false
        windows                   = @(@{ hwnd = '0x00001001'; pid = $Pids[0]; ws_visible = ($WsVisibleCount -gt 0); effectively_shown = ($EffectivelyShownCount -gt 0); iconic = $AnyIconic; dwm_cloaked = $AnyCloaked; occluding_window_count = if ($AnyOccluder) { 1 } else { 0 } })
    }
    if (-not $OmitTargetSummary) {
        $sample['target_summary'] = [ordered]@{
            scope                        = 'all_target_windows_before_truncation'
            hwnd_count                   = $HwndCount
            ws_visible_hwnd_count        = $WsVisibleCount
            effectively_shown_hwnd_count = $EffectivelyShownCount
            foreground_in_target_tree    = $ForegroundInTargetTree
            any_occluder                 = $AnyOccluder
            any_dwm_cloaked              = $AnyCloaked
            any_iconic                   = $AnyIconic
            any_zero_visible_hwnd        = $AnyZeroVisible
        }
    }
    return $sample
}

try {
    $validDriverPath = Join-Path $scratchDir 'valid-driver.js'
    "async page => ({ ok: true, url: page.url() })`n" | Set-Content -LiteralPath $validDriverPath -Encoding UTF8
    $validDriverRel = '.build/bh07-firefox-guarded-controls-tmp/valid-driver.js'

    Invoke-Control 'guarded_mode_required_and_strict_validation' {
        $rMissing = Invoke-PwshScript -ScriptPath $guardedRunPath -Arguments @('-Driver', $validDriverRel, '-DryRun')
        Assert-True ($rMissing.ExitCode -ne 0) "missing -Mode must fail"
        Assert-Equal $rMissing.StdErr '' "missing -Mode no raw stderr"
        $jMissing = $rMissing.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $jMissing['ok'] $false "missing -Mode ok=false"
        Assert-Equal $jMissing['error'] 'GUARD_MISSING_MODE' "missing -Mode enum"

        foreach ($badMode in @('', '   ', 'Precondition', 'PREF_OFF', 'default', 'software')) {
            $rBad = Invoke-PwshScript -ScriptPath $guardedRunPath -Arguments @('-Driver', $validDriverRel, '-Mode', $badMode, '-DryRun')
            Assert-True ($rBad.ExitCode -ne 0) "bad -Mode '$badMode' must fail"
            Assert-Equal $rBad.StdErr '' "bad -Mode '$badMode' no stderr"
            $jBad = $rBad.StdOut | ConvertFrom-Json -AsHashtable
            Assert-Equal $jBad['ok'] $false "bad -Mode '$badMode' ok=false"
            $expectedEnum = if ([string]::IsNullOrWhiteSpace($badMode)) { 'GUARD_MISSING_MODE' } else { 'GUARD_INVALID_MODE' }
            Assert-Equal $jBad['error'] $expectedEnum "bad -Mode '$badMode' exact enum"
        }

        # AST must verify $Mode param has empty default '' and no [Parameter(Mandatory)] raw binder bypass
        $tks = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($guardedRunPath, [ref]$tks, [ref]$errs)
        Assert-Equal $errs.Count 0 "guarded script parses cleanly"
        $modeParam = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Mode' } | Select-Object -First 1
        Assert-True ($null -ne $modeParam) "-Mode parameter present"
        Assert-Equal $modeParam.DefaultValue.Value '' "-Mode has empty string default (no mode default)"
    }

    Invoke-Control 'guarded_driver_label_outdir_and_timeout_guards' {
        $nonJsFile = Join-Path $scratchDir 'not-js.txt'
        'hello' | Set-Content -LiteralPath $nonJsFile -Encoding UTF8
        $emptyJsFile = Join-Path $scratchDir 'empty.js'
        [System.IO.File]::WriteAllBytes($emptyJsFile, [byte[]]@())
        $dirAsJs = Join-Path $scratchDir 'folder.js'
        New-Item -ItemType Directory -Force -Path $dirAsJs | Out-Null
        $aposJs = Join-Path $scratchDir "QA's driver.js"
        "async page => ({ ok: true })`n" | Set-Content -LiteralPath $aposJs -Encoding UTF8

        # Valid apostrophe+space driver and boundary 40-char label pass DryRun
        $label40 = 'a' * 40
        $okDry = Invoke-PwshScript -ScriptPath $guardedRunPath -Arguments @('-Driver', ".build/bh07-firefox-guarded-controls-tmp/QA's driver.js", '-Mode', 'precondition', '-Label', $label40, '-DryRun')
        Assert-Equal $okDry.ExitCode 0 "valid driver+40char label DryRun exits 0 (stdout=$($okDry.StdOut))"
        Assert-Equal $okDry.StdErr '' "valid DryRun no stderr"
        $okPlan = $okDry.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $okPlan['ok'] $true "valid DryRun ok=true"
        Assert-Equal $okPlan['label'] $label40 "label preserved"
        Assert-Equal $okPlan['driver_path'] ".build/bh07-firefox-guarded-controls-tmp/QA's driver.js" "driver_path normalized"
        Assert-Equal $okPlan['mode'] 'precondition' "mode precondition"

        # Real directory junction under .build pointing outside MUST be rejected for -Driver and -OutDir
        $juncParent = Join-Path $scratchDir 'junc-driver-parent'
        New-Item -ItemType Directory -Force -Path $juncParent | Out-Null
        $juncLink = Join-Path $juncParent 'linked-dir'
        if (Test-Path -LiteralPath $juncLink) { [System.IO.Directory]::Delete($juncLink) }
        $juncTarget = Join-Path ([System.IO.Path]::GetTempPath()) 'bh07-guarded-junc-target'
        New-Item -ItemType Directory -Force -Path $juncTarget | Out-Null
        $outsideJs = Join-Path $juncTarget 'outside.js'
        "async page => ({ ok: true })`n" | Set-Content -LiteralPath $outsideJs -Encoding UTF8
        try {
            New-Item -ItemType Junction -Path $juncLink -Target $juncTarget | Out-Null
            $juncDrvRes = Invoke-PwshScript -ScriptPath $guardedRunPath -Arguments @('-Driver', '.build/bh07-firefox-guarded-controls-tmp/junc-driver-parent/linked-dir/outside.js', '-Mode', 'precondition', '-DryRun')
            Assert-True ($juncDrvRes.ExitCode -ne 0) "driver inside junction must fail"
            $juncDrvJson = $juncDrvRes.StdOut | ConvertFrom-Json -AsHashtable
            Assert-Equal $juncDrvJson['error'] 'GUARD_INVALID_DRIVER' "junction driver enum"

            $juncOutRes = Invoke-PwshScript -ScriptPath $guardedRunPath -Arguments @('-Driver', $validDriverRel, '-Mode', 'precondition', '-OutDir', '.build/bh07-firefox-guarded-controls-tmp/junc-driver-parent/linked-dir/out', '-DryRun')
            Assert-True ($juncOutRes.ExitCode -ne 0) "outdir inside junction must fail"
            $juncOutJson = $juncOutRes.StdOut | ConvertFrom-Json -AsHashtable
            Assert-Equal $juncOutJson['error'] 'GUARD_INVALID_OUT_DIR' "junction outdir enum"
        } finally {
            if (Test-Path -LiteralPath $juncLink) {
                (Get-Item -LiteralPath $juncLink -Force).Delete()
            }
            if (Test-Path -LiteralPath $juncTarget) {
                Remove-Item -LiteralPath $juncTarget -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        $badInvocations = @(
            @{ Argv = @('-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER' },
            @{ Argv = @('-Driver', '', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER' },
            @{ Argv = @('-Driver', '.build/bh07-firefox-guarded-controls-tmp/missing.js', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER' },
            @{ Argv = @('-Driver', '.build/bh07-firefox-guarded-controls-tmp/not-js.txt', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER' },
            @{ Argv = @('-Driver', '.build/bh07-firefox-guarded-controls-tmp/empty.js', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER' },
            @{ Argv = @('-Driver', '.build/bh07-firefox-guarded-controls-tmp/folder.js', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER' },
            @{ Argv = @('-Driver', 'scripts/bh07_browser/web_lifecycle_scenario.js', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER' },
            @{ Argv = @('-Driver', '.build/../scripts/bh07_browser/web_lifecycle_scenario.js', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER' },
            @{ Argv = @('-Driver', '.build/bh07-firefox-guarded-controls-tmp/../bh07-firefox-guarded-controls-tmp/valid-driver.js', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER' },
            @{ Argv = @('-Driver', '.build/a%TEMP%.js', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-Label', '', '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-Label', 'BAD_UPPER', '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-Label', 'bad_under', '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-Label', 'bad space', '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-Label', 'bad.dot', '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-Label', 'bad/slash', '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-Label', ('a' * 41), '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-Label', "abc`n", '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-OutDir', 'docs/reviews/bh07', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-OutDir', '.build/qa-%TEMP%/run', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-SampleIntervalMs', '50', '-DryRun'); Expected = 'GUARD_INVALID_SAMPLE_INTERVAL' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-SampleIntervalMs', '5001', '-DryRun'); Expected = 'GUARD_INVALID_SAMPLE_INTERVAL' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-MaxSamples', '0', '-DryRun'); Expected = 'GUARD_INVALID_MAX_SAMPLES' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-MaxSamples', '1201', '-DryRun'); Expected = 'GUARD_INVALID_MAX_SAMPLES' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-MaxWindows', '65', '-DryRun'); Expected = 'GUARD_INVALID_MAX_WINDOWS' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-OpenTimeoutSeconds', '9', '-DryRun'); Expected = 'GUARD_INVALID_OPEN_TIMEOUT' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-OpenTimeoutSeconds', '301', '-DryRun'); Expected = 'GUARD_INVALID_OPEN_TIMEOUT' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-DriverTimeoutSeconds', '9', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER_TIMEOUT' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-DriverTimeoutSeconds', '601', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER_TIMEOUT' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-CloseTimeoutSeconds', '4', '-DryRun'); Expected = 'GUARD_INVALID_CLOSE_TIMEOUT' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-CloseTimeoutSeconds', '121', '-DryRun'); Expected = 'GUARD_INVALID_CLOSE_TIMEOUT' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-ObserverTimeoutMs', '10001', '-DryRun'); Expected = 'GUARD_INVALID_OBSERVER_TIMEOUT' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-ProcessQueryTimeoutMs', '15001', '-DryRun'); Expected = 'GUARD_INVALID_PROCESS_QUERY_TIMEOUT' },
            @{ Argv = @('-Driver', $validDriverRel, '-Mode', 'precondition', '-UnknownFlag', 'x', '-DryRun'); Expected = 'GUARD_UNEXPECTED_ARGS' }
        )
        foreach ($tc in $badInvocations) {
            $r = Invoke-PwshScript -ScriptPath $guardedRunPath -Arguments $tc.Argv
            Assert-True ($r.ExitCode -ne 0) "expected nonzero for $($tc.Argv -join ' ')"
            Assert-Equal $r.StdErr '' "expected no stderr for $($tc.Argv -join ' ')"
            $j = $r.StdOut | ConvertFrom-Json -AsHashtable
            Assert-Equal $j['ok'] $false "expected ok=false for $($tc.Argv -join ' ')"
            Assert-Equal $j['error'] $tc.Expected "expected $($tc.Expected) for $($tc.Argv -join ' ')"
        }
    }

    Invoke-Control 'guarded_precondition_blocks_driver_on_all_unhealthy_states_and_closes_session' {
        Import-GuardedHarnessFunctions
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $unhealthyCases = @(
            @{ Name = 'occluded'; Sample = (New-MockObserverSample -StageName 'after_open' -AnyOccluder $true); Reason = 'WINDOW_OCCLUDED' },
            @{ Name = 'not-foreground'; Sample = (New-MockObserverSample -StageName 'after_open' -ForegroundInTargetTree $false); Reason = 'NOT_FOREGROUND' },
            @{ Name = 'cloaked'; Sample = (New-MockObserverSample -StageName 'after_open' -AnyCloaked $true); Reason = 'WINDOW_CLOAKED' },
            @{ Name = 'minimized'; Sample = (New-MockObserverSample -StageName 'after_open' -AnyIconic $true); Reason = 'WINDOW_MINIMIZED' },
            @{ Name = 'zero-visible'; Sample = (New-MockObserverSample -StageName 'after_open' -AnyZeroVisible $true -EffectivelyShownCount 0); Reason = 'NO_VISIBLE_WINDOW' },
            @{ Name = 'screen-locked'; Sample = (New-MockObserverSample -StageName 'after_open' -InputDesktopAccessible $false -ScreenLockedSuspected $true); Reason = 'DESKTOP_LOCKED' },
            @{ Name = 'desktop-unknown'; Sample = (New-MockObserverSample -StageName 'after_open' -InputDesktopAccessible $null); Reason = 'DESKTOP_LOCK_STATE_UNKNOWN' },
            @{ Name = 'incomplete-data'; Sample = (New-MockObserverSample -StageName 'after_open' -Ok $false -DataComplete $false); Reason = 'OBSERVER_DATA_INCOMPLETE' },
            @{ Name = 'missing-summary'; Sample = (New-MockObserverSample -StageName 'after_open' -OmitTargetSummary $true); Reason = 'OBSERVER_DATA_INCOMPLETE' }
        )

        foreach ($uc in $unhealthyCases) {
            $state = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $cliLog = [System.Collections.Generic.List[string]]::new()
            $driverStarted = @{ Value = $false }

            $res = Invoke-GuardedRun `
                -RepoRoot $repoRoot `
                -DriverPath $validDriverRel `
                -Mode 'precondition' `
                -Label "prec-$($uc.Name)" `
                -OutDir '.build/bh07-firefox-guarded-controls-tmp/prec-blocks' `
                -SampleIntervalMs 200 -MaxSamples 20 -MaxWindows 32 `
                -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
                -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    [void]$cliLog.Add($Action)
                    if ($Action -eq 'open') {
                        $state.Opened = $true
                        $state.SpawnedAtUtc = [datetime]::UtcNow
                        & $Tracker 999 $state.SpawnedAtUtc
                        return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true }
                    }
                    if ($Action -eq 'close') {
                        $state.Opened = $false
                        return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true }
                    }
                }) `
                -InjectedStartRunCodeProcess ({
                    param($ArgList, $WorkDir)
                    $driverStarted.Value = $true
                    throw 'DRIVER MUST NOT BE STARTED WHEN PRECONDITION FAILS'
                }) `
                -InjectedProcessSnapshot ({
                    param([bool]$DuringOpen, [hashtable]$St)
                    if (-not $St.Opened) { return @() }
                    return @(
                        [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'open'; CreationTimeUtc = $St.SpawnedAtUtc },
                        [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CommandLine = 'firefox'; CreationTimeUtc = $St.SpawnedAtUtc }
                    )
                }) `
                -InjectedSnapshotState $state `
                -InjectedObserverRunner ({ param($StName) return $uc.Sample })

            Assert-Equal $res.ExitCode 3 "precondition '$($uc.Name)' must exit 3"
            Assert-Equal $res.Receipt['verdict'] 'PRECONDITION_FAILED' "precondition '$($uc.Name)' verdict"
            Assert-Equal $res.Receipt['ok'] $false "precondition '$($uc.Name)' ok=false"
            Assert-Equal $driverStarted.Value $false "precondition '$($uc.Name)' must NOT run driver"
            Assert-Equal $res.Receipt['driver_attempted'] $false "precondition '$($uc.Name)' driver_attempted=false"
            Assert-Equal ($cliLog -join ',') 'open,close' "precondition '$($uc.Name)' calls open then close only"
            Assert-Equal $res.Receipt['cleanup_ok'] $true "precondition '$($uc.Name)' cleanup_ok=true"
            Assert-Equal $res.Receipt['close_exit'] 0 "precondition '$($uc.Name)' close_exit=0"
            Assert-Equal $res.Receipt['precondition']['passed'] $false "precondition '$($uc.Name)' passed=false"
            Assert-True ($res.Receipt['precondition']['reasons'] -contains $uc.Reason) "precondition '$($uc.Name)' includes $($uc.Reason)"
            Assert-True ($null -eq $res.Receipt['config']['browser']['launchOptions']['firefoxUserPrefs']) "precondition config has no firefoxUserPrefs"
            Assert-True (Test-Path -LiteralPath (Join-Path $repoRoot ($res.Receipt['receipt_path'])) -PathType Leaf) "receipt written for $($uc.Name)"
        }
    }

    Invoke-Control 'guarded_during_run_occlusion_or_fg_loss_invalidates_even_when_driver_passes' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)
        $slowPassScript = Join-Path $scratchDir 'driver-slow-pass.ps1'
        "Start-Sleep -Milliseconds 700`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $slowPassScript -Encoding UTF8

        $fastPassScript = Join-Path $scratchDir 'driver-fast-pass.ps1'
        "Write-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $fastPassScript -Encoding UTF8

        $duringFailModes = @(
            @{ Name = 'occluded'; BadSample = (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true); ExpectedReason = 'DURING_RUN_OCCLUDED' },
            @{ Name = 'fg-lost'; BadSample = (New-MockObserverSample -StageName 'during_probe' -ForegroundInTargetTree $false); ExpectedReason = 'DURING_RUN_FOREGROUND_LOST' },
            @{ Name = 'cloaked'; BadSample = (New-MockObserverSample -StageName 'during_probe' -AnyCloaked $true); ExpectedReason = 'DURING_RUN_CLOAKED' },
            @{ Name = 'minimized'; BadSample = (New-MockObserverSample -StageName 'during_probe' -AnyIconic $true); ExpectedReason = 'DURING_RUN_MINIMIZED' },
            @{ Name = 'locked'; BadSample = (New-MockObserverSample -StageName 'during_probe' -InputDesktopAccessible $false -ScreenLockedSuspected $true); ExpectedReason = 'DURING_RUN_DESKTOP_LOCKED' }
        )

        foreach ($dm in $duringFailModes) {
            $state = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache; DuringCount = 0 })
            $res = Invoke-GuardedRun `
                -RepoRoot $repoRoot `
                -DriverPath $validDriverRel `
                -Mode 'precondition' `
                -Label "during-$($dm.Name)" `
                -OutDir '.build/bh07-firefox-guarded-controls-tmp/during-invalid' `
                -SampleIntervalMs 200 -MaxSamples 20 -MaxWindows 32 `
                -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
                -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    if ($Action -eq 'open') { $state.Opened = $true; $state.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $state.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                    if ($Action -eq 'close') { $state.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $slowPassScript) -WorkDir $WorkDir) }) `
                -InjectedProcessSnapshot ({
                    param([bool]$DuringOpen, [hashtable]$St)
                    if (-not $St.Opened) { return @() }
                    return @(
                        [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                        [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                    )
                }) `
                -InjectedSnapshotState $state `
                -InjectedObserverRunner ({
                    param($StName)
                    if ($StName -eq 'during_probe') {
                        $state.DuringCount++
                        if ($state.DuringCount -eq 2) { return $dm.BadSample }
                    }
                    return (New-MockObserverSample -StageName $StName)
                })

            Assert-Equal $res.ExitCode 4 "during-run '$($dm.Name)' must exit 4 (not PASS)"
            Assert-Equal $res.Receipt['ok'] $false "during-run '$($dm.Name)' ok=false"
            Assert-Equal $res.Receipt['verdict'] 'RUN_INVALID_OCCLUDED' "during-run '$($dm.Name)' verdict RUN_INVALID_OCCLUDED"
            Assert-Equal $res.Receipt['run_invalid_occluded'] $true "during-run '$($dm.Name)' run_invalid_occluded=true"
            Assert-Equal $res.Receipt['run_code_exit'] 0 "driver itself exited 0"
            Assert-Equal $res.Receipt['driver_ok'] $true "driver_ok=true yet verdict is NOT PASS"
            Assert-True ($res.Receipt['invalid_reasons'] -contains $dm.ExpectedReason) "reason includes $($dm.ExpectedReason)"
            Assert-Equal $res.Receipt['close_exit'] 0 "close called"
        }

        # Incomplete during-run sample in precondition mode must NOT report PASS
        $stateInc = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resInc = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'during-incomplete' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/during-incomplete' `
            -SampleIntervalMs 200 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $stateInc.Opened = $true; $stateInc.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $stateInc.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $stateInc.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $slowPassScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $stateInc `
            -InjectedObserverRunner ({
                param($StName)
                if ($StName -eq 'during_probe') { return (New-MockObserverSample -StageName 'during_probe' -OmitTargetSummary $true) }
                return (New-MockObserverSample -StageName $StName)
            })
        Assert-True ($resInc.ExitCode -ne 0) "incomplete during_run sample must exit nonzero"
        Assert-Equal $resInc.Receipt['ok'] $false "incomplete during_run ok=false"
        Assert-Equal $resInc.Receipt['collection_ok'] $false "incomplete during_run collection_ok=false"

        # Fast driver exiting with 0 during_run samples in precondition mode must fail closed (cannot prove unoccluded during run)
        $resZero = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'during-zero' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/during-zero' `
            -SampleIntervalMs 500 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $stateInc.Opened = $true; $stateInc.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $stateInc.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $stateInc.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $fastPassScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $stateInc `
            -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName) })
        Assert-True ($resZero.ExitCode -ne 0) "0 during_run samples in precondition mode must fail closed"
        Assert-Equal $resZero.Receipt['case_error'] 'MISSING_DURING_RUN_SAMPLES' "MISSING_DURING_RUN_SAMPLES recorded"
    }

    Invoke-Control 'guarded_precondition_clean_pass_and_driver_failures' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $expectedDriverSha = Get-FileSha256Lower -FilePath $validDriverPath

        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)
        $slowPassScript = Join-Path $scratchDir 'clean-pass-driver.ps1'
        "Start-Sleep -Milliseconds 650`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $slowPassScript -Encoding UTF8

        $failExitScript = Join-Path $scratchDir 'clean-fail-exit-driver.ps1'
        "Start-Sleep -Milliseconds 650`r`nWrite-Error 'driver assertion failed'`r`nexit 1`r`n" | Set-Content -LiteralPath $failExitScript -Encoding UTF8

        $oc3TrapJson = (@{ ok = $false; status = 'FAIL'; error_code = 'ACCOUNT_TAB_CLICK_TIMEOUT' } | ConvertTo-Json -Compress)
        $oc3TrapScript = Join-Path $scratchDir 'clean-oc3-fail-driver.ps1'
        "Start-Sleep -Milliseconds 650`r`nWrite-Output '### Result'`r`nWrite-Output '$oc3TrapJson'`r`n" | Set-Content -LiteralPath $oc3TrapScript -Encoding UTF8

        $state = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $cliLog = [System.Collections.Generic.List[object]]::new()

        $cliRunner = {
            param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
            [void]$cliLog.Add([pscustomobject]@{ Action = $Action; WorkDir = $WorkDir; Session = $SessionName; ArgList = $ArgList })
            if ($Action -eq 'open') { $state.Opened = $true; $state.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $state.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
            if ($Action -eq 'close') { $state.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
        }
        $snapFn = {
            param([bool]$DuringOpen, [hashtable]$St)
            if (-not $St.Opened) { return @() }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CommandLine = 'firefox'; CreationTimeUtc = $St.SpawnedAtUtc }
            )
        }
        $obsFn = { param($StName) return (New-MockObserverSample -StageName $StName) }

        # Subcase A: Clean PASS from non-repo CWD ($env:TEMP)
        Push-Location ([System.IO.Path]::GetTempPath())
        try {
            $resPass = Invoke-GuardedRun `
                -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'clean-pass' `
                -OutDir '.build/bh07-firefox-guarded-controls-tmp/clean-pass' `
                -SampleIntervalMs 200 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
                -DryRun:$false -InjectedCliRunner $cliRunner `
                -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) [void]$cliLog.Add([pscustomobject]@{ Action = 'run-code'; WorkDir = $WorkDir; Session = 'child'; ArgList = $ArgList }); return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $slowPassScript) -WorkDir $WorkDir) }) `
                -InjectedProcessSnapshot $snapFn -InjectedSnapshotState $state -InjectedObserverRunner $obsFn
        } finally {
            Pop-Location
        }
        Assert-Equal $resPass.ExitCode 0 "clean precondition PASS exits 0"
        Assert-Equal $resPass.Receipt['verdict'] 'PASS' "verdict PASS"
        Assert-Equal $resPass.Receipt['ok'] $true "ok true"
        Assert-Equal $resPass.Receipt['mode'] 'precondition' "mode precondition"
        Assert-Equal $resPass.Receipt['driver_sha256'] $expectedDriverSha "driver_sha256 matches file"
        Assert-True ($null -eq $resPass.Receipt['declared_deviation']) "precondition declared_deviation is null"
        Assert-Equal $resPass.Receipt['run_invalid_occluded'] $false "run_invalid_occluded false"
        Assert-Equal $resPass.Receipt['precondition']['passed'] $true "precondition passed true"
        Assert-True ($resPass.Receipt['observer_samples']['during_run_count'] -ge 1) "during_run_count >= 1"
        Assert-Equal $resPass.Receipt['open_exit'] 0 "open_exit=0"
        Assert-Equal $resPass.Receipt['run_code_exit'] 0 "run_code_exit=0"
        Assert-Equal $resPass.Receipt['close_exit'] 0 "close_exit=0"
        Assert-Equal $resPass.Receipt['cleanup_ok'] $true "cleanup_ok=true"
        $cfgFilePath = Join-Path $repoRoot ($resPass.Receipt['config_path'])
        Assert-True (Test-StrictGuardedConfig -ConfigBytes ([System.IO.File]::ReadAllBytes($cfgFilePath)) -Mode 'precondition') "written config matches strict precondition schema"
        Assert-Equal (Get-FileSha256Lower -FilePath $cfgFilePath) $resPass.Receipt['config_sha256'] "config_sha256 matches written file"
        foreach ($ce in $cliLog) {
            Assert-Equal $ce.WorkDir $repoRoot "all CLI actions run in repoRoot"
        }

        # Subcase B: Driver throws / exits non-zero -> collection_ok=true, verdict=FAIL, exit 2
        $resFailExit = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'fail-exit' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/fail-exit' `
            -SampleIntervalMs 200 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false -InjectedCliRunner $cliRunner `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $failExitScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot $snapFn -InjectedSnapshotState $state -InjectedObserverRunner $obsFn
        Assert-Equal $resFailExit.ExitCode 2 "driver exit 1 -> verdict FAIL exit 2"
        Assert-Equal $resFailExit.Receipt['verdict'] 'FAIL' "verdict FAIL"
        Assert-Equal $resFailExit.Receipt['collection_ok'] $true "collection_ok true on clean driver fail"
        Assert-Equal $resFailExit.Receipt['driver_ok'] $false "driver_ok false"
        Assert-Equal $resFailExit.Receipt['run_code_exit'] 1 "run_code_exit 1"
        Assert-True ($resFailExit.Receipt['session'] -cne $resPass.Receipt['session']) "unique session per invocation"

        # Subcase C: OC3 trap - driver exits 0 with JSON ok=false/status=FAIL -> verdict=FAIL, exit 2
        $resOc3 = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'oc3-trap' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/oc3-trap' `
            -SampleIntervalMs 200 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false -InjectedCliRunner $cliRunner `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $oc3TrapScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot $snapFn -InjectedSnapshotState $state -InjectedObserverRunner $obsFn
        Assert-Equal $resOc3.ExitCode 2 "OC3 exit 0 with ok=false -> verdict FAIL exit 2"
        Assert-Equal $resOc3.Receipt['verdict'] 'FAIL' "OC3 verdict FAIL"
        Assert-Equal $resOc3.Receipt['driver_ok'] $false "OC3 driver_ok false"
    }

    Invoke-Control 'guarded_pref_off_config_declared_deviation_and_observer_recording' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        # DryRun pref_off checks config and declared_deviation
        $dryRes = Invoke-PwshScript -ScriptPath $guardedRunPath -Arguments @('-Driver', $validDriverRel, '-Mode', 'pref_off', '-Label', 'lifecycle-p1', '-DryRun')
        Assert-Equal $dryRes.ExitCode 0 "pref_off DryRun exits 0"
        $dryPlan = $dryRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $dryPlan['mode'] 'pref_off' "DryRun mode pref_off"
        Assert-Equal $dryPlan['config']['browser']['launchOptions']['headless'] $false "pref_off headless=false"
        Assert-Equal $dryPlan['config']['browser']['launchOptions']['firefoxUserPrefs']['widget.windows.window_occlusion_tracking.enabled'] $false "pref_off exact pref false"
        Assert-True ($null -ne $dryPlan['declared_deviation']) "DryRun declared_deviation present"
        Assert-Equal $dryPlan['declared_deviation']['is_deviation'] $true "DryRun is_deviation=true"
        Assert-Equal $dryPlan['declared_deviation']['pref_name'] 'widget.windows.window_occlusion_tracking.enabled' "DryRun pref_name"
        Assert-Equal $dryPlan['declared_deviation']['pref_value'] $false "DryRun pref_value=false"

        # Strict config validator negative checks
        $badPrefTrue = [System.Text.Encoding]::UTF8.GetBytes('{"browser":{"browserName":"firefox","launchOptions":{"headless":false,"firefoxUserPrefs":{"widget.windows.window_occlusion_tracking.enabled":true}}}}')
        Assert-True (-not (Test-StrictGuardedConfig -ConfigBytes $badPrefTrue -Mode 'pref_off')) "pref=true rejected for pref_off"
        $badExtraPref = [System.Text.Encoding]::UTF8.GetBytes('{"browser":{"browserName":"firefox","launchOptions":{"headless":false,"firefoxUserPrefs":{"widget.windows.window_occlusion_tracking.enabled":false,"gfx.webrender.software":true}}}}')
        Assert-True (-not (Test-StrictGuardedConfig -ConfigBytes $badExtraPref -Mode 'pref_off')) "extra pref rejected for pref_off"
        $badPrecondPrefs = [System.Text.Encoding]::UTF8.GetBytes('{"browser":{"browserName":"firefox","launchOptions":{"headless":false,"firefoxUserPrefs":{"widget.windows.window_occlusion_tracking.enabled":false}}}}')
        Assert-True (-not (Test-StrictGuardedConfig -ConfigBytes $badPrecondPrefs -Mode 'precondition')) "prefs rejected for precondition"

        # Live pref_off with OCCLUDED observer samples -> still runs driver, records observer samples, records declared_deviation, returns PASS when driver exits 0
        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)
        $passScript = Join-Path $scratchDir 'prefoff-pass-driver.ps1'
        "Start-Sleep -Milliseconds 650`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $passScript -Encoding UTF8

        $state = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resPrefOff = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'pref_off' -Label 'prefoff-occl' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/prefoff-occl' `
            -SampleIntervalMs 200 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $state.Opened = $true; $state.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $state.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $state.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $passScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $state `
            -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName -AnyOccluder $true -ForegroundInTargetTree $false) })

        Assert-Equal $resPrefOff.ExitCode 0 "pref_off PASS despite occlusion exits 0"
        Assert-Equal $resPrefOff.Receipt['verdict'] 'PASS' "pref_off verdict PASS"
        Assert-Equal $resPrefOff.Receipt['ok'] $true "pref_off ok=true"
        Assert-Equal $resPrefOff.Receipt['mode'] 'pref_off' "mode pref_off"
        Assert-Equal $resPrefOff.Receipt['run_invalid_occluded'] $false "pref_off does not set run_invalid_occluded"
        Assert-Equal $resPrefOff.Receipt['precondition']['enforced'] $false "precondition not enforced in pref_off"
        Assert-True ($null -ne $resPrefOff.Receipt['declared_deviation']) "declared_deviation present in receipt"
        Assert-Equal $resPrefOff.Receipt['declared_deviation']['is_deviation'] $true "is_deviation=true"
        Assert-Equal $resPrefOff.Receipt['declared_deviation']['pref_name'] 'widget.windows.window_occlusion_tracking.enabled' "pref_name exact"
        Assert-Equal $resPrefOff.Receipt['declared_deviation']['pref_value'] $false "pref_value=false"
        Assert-True (-not [string]::IsNullOrWhiteSpace([string]$resPrefOff.Receipt['declared_deviation']['description'])) "declared_deviation has description"
        Assert-Equal $resPrefOff.Receipt['observer_samples']['precondition']['target_summary']['any_occluder'] $true "pref_off recorded precondition observer occlusion"
        Assert-Equal $resPrefOff.Receipt['observer_summary']['any_occluder_during_probe'] $true "pref_off recorded during_run observer occlusion"
        Assert-True ($resPrefOff.Receipt['observer_samples']['during_run_count'] -ge 1) "pref_off recorded during_run samples"
        $cfgPathOff = Join-Path $repoRoot ($resPrefOff.Receipt['config_path'])
        Assert-True (Test-StrictGuardedConfig -ConfigBytes ([System.IO.File]::ReadAllBytes($cfgPathOff)) -Mode 'pref_off') "written pref_off config valid"
        Assert-Equal (Get-FileSha256Lower -FilePath $cfgPathOff) $resPrefOff.Receipt['config_sha256'] "pref_off config sha256 matches"
    }

    Invoke-Control 'guarded_finally_cleanup_timeouts_and_no_unowned_kill' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        # Case A: Pre-open snapshot failure -> close MUST NOT be called, receipt written, exit 1
        $logA = [System.Collections.Generic.List[string]]::new()
        $resPreErr = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'pre-open-err' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/pre-open-err' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($Action) [void]$logA.Add($Action); return [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false; CleanupOk = $true } }) `
            -InjectedProcessSnapshot ({ throw 'simulated pre-open CIM failure' }) `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })
        Assert-Equal $resPreErr.ExitCode 1 "pre-open error exits 1"
        Assert-Equal $logA.Count 0 "neither open nor close called when pre-open failed"
        Assert-True (Test-Path -LiteralPath (Join-Path $repoRoot ($resPreErr.Receipt['receipt_path'])) -PathType Leaf) "receipt written on pre-open fail"

        # Case B: Open fails + close throws -> close IS attempted in finally, cleanup_ok=false, exit 1
        $logB = [System.Collections.Generic.List[string]]::new()
        $resMidErr = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'mid-open-close-err' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mid-open-close-err' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action)
                [void]$logB.Add($Action)
                if ($Action -eq 'open') { return [pscustomobject]@{ ExitCode = 1; Output = 'open crash'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { throw 'simulated close throw' }
            }) `
            -InjectedProcessSnapshot ({ return @() }) `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })
        Assert-Equal $resMidErr.ExitCode 1 "mid-open + close throw exits 1"
        Assert-Equal ($logB -join ',') 'open,close' "close called in finally after mid-open failure"
        Assert-Equal $resMidErr.Receipt['cleanup_ok'] $false "cleanup_ok=false recorded"
        Assert-Equal $resMidErr.Receipt['case_error'] 'OPEN_FAILED' "primary OPEN_FAILED preserved"

        # Case C: Hung run-code child bounded by DriverTimeoutSeconds=2 -> kills owned child, runs close in finally, < 8s
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $logC = [System.Collections.Generic.List[string]]::new()
        $stateC = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resHung = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'hung-driver' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/hung-driver' `
            -SampleIntervalMs 200 -MaxSamples 50 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 2 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                [void]$logC.Add($Action)
                if ($Action -eq 'open') { $stateC.Opened = $true; $stateC.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $stateC.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $stateC.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({
                param($ArgList, $WorkDir)
                [void]$logC.Add('run-code-start')
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 20') -WorkDir $WorkDir)
            }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $stateC `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })
        $sw.Stop()
        Assert-True ($sw.Elapsed.TotalSeconds -lt 8) "hung driver returned within 8s"
        Assert-Equal $resHung.ExitCode 1 "hung driver exits 1"
        Assert-Equal $resHung.Receipt['case_error'] 'RUN_CODE_TIMEOUT' "RUN_CODE_TIMEOUT recorded"
        Assert-Equal $resHung.Receipt['cleanup_scope']['run_code_kill_attempted'] $true "run_code_kill_attempted=true"
        Assert-Equal $resHung.Receipt['cleanup_scope']['run_code_root_exit_verified'] $true "run_code_root_exit_verified=true"
        Assert-Equal $resHung.Receipt['cleanup_scope']['run_code_descendants_exit_verified'] $false "descendants_exit_verified=false"
        Assert-True ($logC -contains 'close') "close called in finally after timeout"
        Assert-Equal $resHung.Receipt['cleanup_ok'] $true "hung child cleaned up cleanly"

        # Case D: Static AST safety check (no Stop-Process/taskkill/Terminate, TryStatementAst.Finally invokes close via Invoke-BoundedProcess)
        $guardedSrc = Get-Content -LiteralPath $guardedRunPath -Raw -Encoding UTF8
        $commonSrc = Get-Content -LiteralPath $commonPath -Raw -Encoding UTF8
        foreach ($bannedKill in @('Stop-Process', 'taskkill', 'Terminate(')) {
            Assert-True (-not $guardedSrc.Contains($bannedKill)) "Guarded runner must not call $bannedKill"
            Assert-True (-not $commonSrc.Contains($bannedKill)) "Common helper must not call $bannedKill"
        }
        $tks = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($guardedRunPath, [ref]$tks, [ref]$errs)
        Assert-Equal $errs.Count 0 "guarded runner parses cleanly"
        $invokeFn = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GuardedRun' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $invokeFn) "Invoke-GuardedRun exists"
        $tryNodes = $invokeFn.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $n.Finally }, $true)
        $hasCloseInFinally = $false
        foreach ($tn in $tryNodes) {
            if ($tn.Finally.Extent.Text -match '\$closeArgv' -and $tn.Finally.Extent.Text -match 'Invoke-BoundedProcess') {
                $hasCloseInFinally = $true
                break
            }
        }
        Assert-True $hasCloseInFinally "Invoke-GuardedRun TryStatementAst.Finally runs closeArgv via Invoke-BoundedProcess"
    }

    Invoke-Control 'guarded_isolated_single_line_mutants' {
        Import-GuardedHarnessFunctions
        $tks = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($guardedRunPath, [ref]$tks, [ref]$errs)
        Assert-Equal $errs.Count 0 "guarded runner parses cleanly"
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        # Mutant 1: Drop ReparsePoint check in Resolve-GuardedDriverFile -> leaks junction driver
        $drvFnAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Resolve-GuardedDriverFile' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $drvFnAst) "Resolve-GuardedDriverFile AST found"
        $reparsePat = 'if\s*\(\(\$item\.Attributes\s*-band\s*\[System\.IO\.FileAttributes\]::ReparsePoint\)\s*-ne\s*0\)'
        Assert-True (([regex]::Matches($drvFnAst.Extent.Text, $reparsePat)).Count -ge 1) "ReparsePoint check present in Resolve-GuardedDriverFile"
        $drvMutText = ($drvFnAst.Extent.Text -replace 'function\s+Resolve-GuardedDriverFile', 'function Resolve-GuardedDriverFileMut') -replace $reparsePat, 'if ($false)'
        . ([scriptblock]::Create($drvMutText))
        $mjParent = Join-Path $scratchDir 'mut-junc'
        New-Item -ItemType Directory -Force -Path $mjParent | Out-Null
        $mjLink = Join-Path $mjParent 'link'
        if (Test-Path -LiteralPath $mjLink) { [System.IO.Directory]::Delete($mjLink) }
        $mjTarget = Join-Path ([System.IO.Path]::GetTempPath()) 'bh07-mut-junc-target'
        New-Item -ItemType Directory -Force -Path $mjTarget | Out-Null
        "async page => ({ ok: true })`n" | Set-Content -LiteralPath (Join-Path $mjTarget 'x.js') -Encoding UTF8
        try {
            New-Item -ItemType Junction -Path $mjLink -Target $mjTarget | Out-Null
            $mutAcceptedJunction = $false
            try {
                $null = Resolve-GuardedDriverFileMut -RepoRoot $repoRoot -DriverPath '.build/bh07-firefox-guarded-controls-tmp/mut-junc/link/x.js'
                $mutAcceptedJunction = $true
            } catch {}
            Assert-True $mutAcceptedJunction "mutant dropping ReparsePoint check wrongly accepts junction driver"
        } finally {
            if (Test-Path -LiteralPath $mjLink) { (Get-Item -LiteralPath $mjLink -Force).Delete() }
            if (Test-Path -LiteralPath $mjTarget) { Remove-Item -LiteralPath $mjTarget -Recurse -Force -ErrorAction SilentlyContinue }
        }

        # Mutant 2: Drop Label strict regex check -> wrongly accepts invalid uppercase/newline label
        $lblFnAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-GuardedLabel' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $lblFnAst) "Test-GuardedLabel AST found"
        $lblPat = '\$Label\s*-cmatch\s*''\\A\[a-z0-9-\]\{1,40\}\\z'''
        Assert-Equal ([regex]::Matches($lblFnAst.Extent.Text, $lblPat)).Count 1 "exact single label regex line"
        $lblMutText = ($lblFnAst.Extent.Text -replace 'function\s+Test-GuardedLabel', 'function Test-GuardedLabelMut') -replace $lblPat, '$true'
        . ([scriptblock]::Create($lblMutText))
        Assert-Equal (Test-GuardedLabelMut -Label 'BAD_UPPER') $true "mutant dropping label regex wrongly accepts BAD_UPPER"

        # Mutant 3: Drop any_occluder check in Test-GuardedPreconditionSample -> fails to reject occluded precondition
        $preFnAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-GuardedPreconditionSample' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $preFnAst) "Test-GuardedPreconditionSample AST found"
        $occPrePat = 'if\s*\(\$ts\[''any_occluder''\]\s*-eq\s*\$true\)'
        Assert-Equal ([regex]::Matches($preFnAst.Extent.Text, $occPrePat)).Count 1 "exact single any_occluder check in precondition"
        $preMutText = ($preFnAst.Extent.Text -replace 'function\s+Test-GuardedPreconditionSample', 'function Test-GuardedPreconditionSampleMut') -replace $occPrePat, 'if ($false)'
        . ([scriptblock]::Create($preMutText))
        $occPreRes = Test-GuardedPreconditionSampleMut -Sample (New-MockObserverSample -StageName 'after_open' -AnyOccluder $true)
        Assert-Equal $occPreRes['passed'] $true "mutant dropping any_occluder check wrongly passes occluded precondition"

        # Mutant 4: Drop during-run invalidation check in Invoke-GuardedRun -> wrongly reports PASS when occluded during run
        $invFnAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GuardedRun' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $invFnAst) "Invoke-GuardedRun AST found"
        $duringOccPat = 'if\s*\(\$obsRollup\.any_occluder_during_probe\s*-eq\s*\$true\)'
        Assert-Equal ([regex]::Matches($invFnAst.Extent.Text, $duringOccPat)).Count 1 "exact single during-run occluder invalidation check"
        $invMutText = ($invFnAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutOcc') -replace $duringOccPat, 'if ($false)'
        . ([scriptblock]::Create($invMutText))

        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)
        $mutPassScript = Join-Path $scratchDir 'mut-during-pass.ps1'
        "Start-Sleep -Milliseconds 650`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $mutPassScript -Encoding UTF8
        $stM = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $mutDuringRes = Invoke-GuardedRunMutOcc `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'mut-occ' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-during-occ' `
            -SampleIntervalMs 200 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $stM.Opened = $true; $stM.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $stM.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $stM.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mutPassScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $stM `
            -InjectedObserverRunner ({
                param($StName)
                if ($StName -eq 'during_probe') { return (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true) }
                return (New-MockObserverSample -StageName $StName)
            })
        Assert-Equal $mutDuringRes.Receipt['verdict'] 'PASS' "mutant dropping during-run any_occluder check wrongly yields PASS"

        # Mutant 5: Drop declared_deviation in Get-GuardedModeConfigSpec -> pref_off loses declared_deviation
        $cfgFnAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-GuardedModeConfigSpec' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $cfgFnAst) "Get-GuardedModeConfigSpec AST found"
        $devPat = 'is_deviation\s*=\s*\$true'
        Assert-Equal ([regex]::Matches($cfgFnAst.Extent.Text, $devPat)).Count 1 "exact single is_deviation = true in Get-GuardedModeConfigSpec"
        $cfgMutText = ($cfgFnAst.Extent.Text -replace 'function\s+Get-GuardedModeConfigSpec', 'function Get-GuardedModeConfigSpecMut') -replace 'declared_deviation\s*=\s*\[ordered\]@\{[\s\S]*?\r?\n\s*\}', 'declared_deviation = $null'
        . ([scriptblock]::Create($cfgMutText))
        $mutSpec = Get-GuardedModeConfigSpecMut -Mode 'pref_off'
        Assert-True ($null -eq $mutSpec['declared_deviation']) "mutant dropping declared_deviation omits it for pref_off"

        # Mutant 6: Drop close_argv invocation in Invoke-GuardedRun finally -> skips close after failure
        $closeCallPat = '\$closeRes\s*=\s*if\s*\(\$null\s*-ne\s*\$InjectedCliRunner\)'
        Assert-Equal ([regex]::Matches($invFnAst.Extent.Text, $closeCallPat)).Count 1 "exact single close call in Invoke-GuardedRun finally"
        $invMutCloseText = ($invFnAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutClose') -replace 'if\s*\(\$sessionAttempted\)\s*\{', 'if ($false -and $sessionAttempted) {'
        . ([scriptblock]::Create($invMutCloseText))
        $mutCloseLog = [System.Collections.Generic.List[string]]::new()
        $null = Invoke-GuardedRunMutClose `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'mut-close' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-close' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action)
                [void]$mutCloseLog.Add($Action)
                return [pscustomobject]@{ ExitCode = 1; Output = 'open fail'; TimedOut = $false; CleanupOk = $true }
            }) `
            -InjectedProcessSnapshot ({ return @() }) `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })
        Assert-True ($mutCloseLog -notcontains 'close') "mutant removing finally close skips close"

        # Mutant 7: Drop strict mode check in Get-GuardedModeConfigSpec -> wrongly accepts bogus mode
        $modeCheckPat = 'if\s*\(\$Mode\s*-cne\s*''precondition''\s*-and\s*\$Mode\s*-cne\s*''pref_off''\)'
        Assert-Equal ([regex]::Matches($cfgFnAst.Extent.Text, $modeCheckPat)).Count 1 "exact single mode check in Get-GuardedModeConfigSpec"
        $cfgMutModeText = ($cfgFnAst.Extent.Text -replace 'function\s+Get-GuardedModeConfigSpec', 'function Get-GuardedModeConfigSpecMutMode') -replace $modeCheckPat, 'if ($false)'
        . ([scriptblock]::Create($cfgMutModeText))
        $bogusSpec = Get-GuardedModeConfigSpecMutMode -Mode 'bogus_mode'
        Assert-True ($null -ne $bogusSpec) "mutant dropping mode check fails to reject bogus_mode"

        # Mutant 8: Drop during-run foreground loss check in Invoke-GuardedRun -> wrongly yields PASS when foreground lost
        $duringFgPat = 'if\s*\(\$obsRollup\.any_foreground_false_during_probe\s*-eq\s*\$true\)'
        Assert-Equal ([regex]::Matches($invFnAst.Extent.Text, $duringFgPat)).Count 1 "exact single during-run foreground check"
        $invMutFgText = ($invFnAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutFg') -replace $duringFgPat, 'if ($false)'
        . ([scriptblock]::Create($invMutFgText))
        $stFg = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $mutFgRes = Invoke-GuardedRunMutFg `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'mut-fg' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-during-fg' `
            -SampleIntervalMs 200 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $stFg.Opened = $true; $stFg.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $stFg.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $stFg.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mutPassScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $stFg `
            -InjectedObserverRunner ({
                param($StName)
                if ($StName -eq 'during_probe') { return (New-MockObserverSample -StageName 'during_probe' -ForegroundInTargetTree $false) }
                return (New-MockObserverSample -StageName $StName)
            })
        Assert-Equal $mutFgRes.Receipt['verdict'] 'PASS' "mutant dropping during-run foreground check wrongly yields PASS"

        # Mutant 9: Drop pref_off user pref in Test-StrictGuardedConfig -> accepts pref_off config missing widget.windows.window_occlusion_tracking.enabled=false
        $strictFnAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-StrictGuardedConfig' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $strictFnAst) "Test-StrictGuardedConfig AST found"
        $prefCheckPat = '\(\$prefs\[\$prefKey\]\s*-ne\s*\$false\)'
        Assert-Equal ([regex]::Matches($strictFnAst.Extent.Text, $prefCheckPat)).Count 1 "exact single pref=false check in Test-StrictGuardedConfig"
        $strictMutText = ($strictFnAst.Extent.Text -replace 'function\s+Test-StrictGuardedConfig', 'function Test-StrictGuardedConfigMut') -replace $prefCheckPat, '$false'
        . ([scriptblock]::Create($strictMutText))
        $badPrefBytes = [System.Text.Encoding]::UTF8.GetBytes('{"browser":{"browserName":"firefox","launchOptions":{"headless":false,"firefoxUserPrefs":{"widget.windows.window_occlusion_tracking.enabled":true}}}}')
        Assert-Equal (Test-StrictGuardedConfigMut -ConfigBytes $badPrefBytes -Mode 'pref_off') $true "mutant dropping pref=false check wrongly accepts pref=true"
    }

    Invoke-Control 'guarded_gh1_max_samples_cap_and_pref_off_require_during_samples' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)
        $slowScript = Join-Path $scratchDir 'gh1-slow-pass.ps1'
        "Start-Sleep -Milliseconds 650`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $slowScript -Encoding UTF8
        $fastScript = Join-Path $scratchDir 'gh1-fast-pass.ps1'
        "Write-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $fastScript -Encoding UTF8

        $makeSnap = {
            param([bool]$DuringOpen, [hashtable]$St)
            if (-not $St.Opened) { return @() }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
            )
        }

        # Subcase A: precondition -MaxSamples 1 with 1 clean sample while driver stays alive past next tick -> MUST block PASS
        $stCap = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resCap = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'gh1-maxsamples-cap' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh1-cap' `
            -SampleIntervalMs 200 -MaxSamples 1 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $stCap.Opened = $true; $stCap.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $stCap.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $stCap.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $slowScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot $makeSnap -InjectedSnapshotState $stCap `
            -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName) })
        Assert-Equal $resCap.Receipt['observer_samples']['during_run_count'] 1 "MaxSamples=1 recorded 1 sample"
        Assert-Equal $resCap.Receipt['observer_samples']['during_run_capped'] $true "during_run_capped=true"
        Assert-True ($resCap.ExitCode -ne 0) "capped during_run must exit nonzero (actual=$($resCap.ExitCode) verdict=$($resCap.Receipt['verdict']))"
        Assert-True ($resCap.Receipt['verdict'] -cne 'PASS') "capped during_run must NOT report PASS"
        Assert-Equal $resCap.Receipt['ok'] $false "capped during_run ok=false"
        Assert-Equal $resCap.Receipt['collection_ok'] $false "capped during_run collection_ok=false"
        Assert-Equal $resCap.Receipt['case_error'] 'DURING_RUN_SAMPLES_CAPPED' "case_error=DURING_RUN_SAMPLES_CAPPED"

        # Subcase B: pref_off fast driver exiting before first tick (0 during_run samples) -> MUST block PASS
        $stZero = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resPrefZero = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'pref_off' -Label 'gh1-prefoff-zero' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh1-prefoff-zero' `
            -SampleIntervalMs 500 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $stZero.Opened = $true; $stZero.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $stZero.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $stZero.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $fastScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot $makeSnap -InjectedSnapshotState $stZero `
            -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName) })
        Assert-Equal $resPrefZero.Receipt['observer_samples']['during_run_count'] 0 "pref_off zero during samples"
        Assert-True ($resPrefZero.ExitCode -ne 0) "pref_off with 0 during_run samples must exit nonzero (actual=$($resPrefZero.ExitCode) verdict=$($resPrefZero.Receipt['verdict']))"
        Assert-True ($resPrefZero.Receipt['verdict'] -cne 'PASS') "pref_off 0 samples must NOT report PASS"
        Assert-Equal $resPrefZero.Receipt['ok'] $false "pref_off 0 samples ok=false"
        Assert-Equal $resPrefZero.Receipt['collection_ok'] $false "pref_off 0 samples collection_ok=false"
        Assert-Equal $resPrefZero.Receipt['case_error'] 'MISSING_DURING_RUN_SAMPLES' "pref_off 0 samples MISSING_DURING_RUN_SAMPLES"

        # Subcase C: pref_off with >=1 complete occluded during sample -> still PASS with declared_deviation
        $stOffOk = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resPrefOffFull = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'pref_off' -Label 'gh1-prefoff-full' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh1-prefoff-full' `
            -SampleIntervalMs 200 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $stOffOk.Opened = $true; $stOffOk.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $stOffOk.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $stOffOk.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $slowScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot $makeSnap -InjectedSnapshotState $stOffOk `
            -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName -AnyOccluder $true) })
        Assert-Equal $resPrefOffFull.ExitCode 0 "pref_off with complete occluded during samples still PASSES"
        Assert-Equal $resPrefOffFull.Receipt['verdict'] 'PASS' "pref_off full occluded verdict PASS"
        Assert-True ($null -ne $resPrefOffFull.Receipt['declared_deviation']) "pref_off declared_deviation retained"
    }

    Invoke-Control 'guarded_gh2_boundary_occluded_sample_blocks_precondition_pass' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)

        $bndFlag1 = Join-Path $scratchDir 'gh2-occ-start-exit.flag'
        if (Test-Path -LiteralPath $bndFlag1) { Remove-Item -LiteralPath $bndFlag1 -Force }
        $driverBoundary = Join-Path $scratchDir 'gh2-boundary-pass.ps1'
        "while (-not (Test-Path -LiteralPath '$bndFlag1')) { Start-Sleep -Milliseconds 25 }`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $driverBoundary -Encoding UTF8

        $stB = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache; DuringCalls = 0; Flag = $bndFlag1 })
        $resB = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'gh2-boundary-occ' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh2-boundary' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $stB.Opened = $true; $stB.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $stB.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $stB.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $driverBoundary) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $stB `
            -InjectedObserverRunner ({
                param($StName)
                if ($StName -eq 'during_probe') {
                    $stB.DuringCalls++
                    if ($stB.DuringCalls -eq 2) {
                        [System.IO.File]::WriteAllText($stB.Flag, 'exit-now')
                        Start-Sleep -Milliseconds 500
                        return (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true)
                    }
                }
                return (New-MockObserverSample -StageName $StName)
            })

        Assert-Equal $resB.Receipt['observer_samples']['during_run_count'] 1 "1 clean sample in during_run"
        Assert-Equal $resB.Receipt['observer_samples']['boundary_or_post_exit_samples'].Count 1 "1 occluded boundary sample captured"
        Assert-Equal $resB.Receipt['observer_samples']['boundary_or_post_exit_samples'][0]['excluded_reason'] 'FINISHED_AT_OR_AFTER_CLI_EXIT' "native boundary classification preserved"
        Assert-Equal $resB.ExitCode 4 "occluded boundary sample started before exit must return RUN_INVALID_OCCLUDED exit 4 (actual=$($resB.ExitCode) verdict=$($resB.Receipt['verdict']))"
        Assert-Equal $resB.Receipt['verdict'] 'RUN_INVALID_OCCLUDED' "verdict RUN_INVALID_OCCLUDED"
        Assert-Equal $resB.Receipt['ok'] $false "ok=false"
        Assert-Equal $resB.Receipt['run_invalid_occluded'] $true "run_invalid_occluded=true"

        # Clean boundary sample + 1 clean during sample -> still PASS
        $bndFlagClean = Join-Path $scratchDir 'gh2-clean-start-exit.flag'
        if (Test-Path -LiteralPath $bndFlagClean) { Remove-Item -LiteralPath $bndFlagClean -Force }
        $driverBoundaryClean = Join-Path $scratchDir 'gh2-boundary-clean-pass.ps1'
        "while (-not (Test-Path -LiteralPath '$bndFlagClean')) { Start-Sleep -Milliseconds 25 }`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $driverBoundaryClean -Encoding UTF8
        $stBClean = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache; DuringCalls = 0; Flag = $bndFlagClean })
        $resBClean = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'gh2-boundary-clean' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh2-boundary-clean' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $stBClean.Opened = $true; $stBClean.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $stBClean.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $stBClean.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $driverBoundaryClean) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $stBClean `
            -InjectedObserverRunner ({
                param($StName)
                if ($StName -eq 'during_probe') {
                    $stBClean.DuringCalls++
                    if ($stBClean.DuringCalls -eq 2) {
                        [System.IO.File]::WriteAllText($stBClean.Flag, 'exit-now')
                        Start-Sleep -Milliseconds 500
                    }
                }
                return (New-MockObserverSample -StageName $StName)
            })
        Assert-Equal $resBClean.ExitCode 0 "clean boundary sample with >=1 clean during sample still PASSES"
        Assert-Equal $resBClean.Receipt['verdict'] 'PASS' "clean boundary verdict PASS"
    }

    Invoke-Control 'guarded_gh3_driver_result_contract_and_fail_cases' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $failOutputs = @(
            @{ Name = 'status-only-FAIL'; Raw = "### Result`n{`"status`":`"FAIL`"}" },
            @{ Name = 'status-only-fail-lower'; Raw = "### Result`n{`"status`":`"fail`"}" },
            @{ Name = 'status-only-error-lower'; Raw = "### Result`n{`"status`":`"error`"}" },
            @{ Name = 'status-unknown-string'; Raw = "### Result`n{`"status`":`"unexpected`"}" },
            @{ Name = 'ok-only-false'; Raw = "### Result`n{`"ok`":false}" },
            @{ Name = 'ok-true-with-status-fail'; Raw = "### Result`n{`"ok`":true,`"status`":`"fail`"}" },
            @{ Name = 'scalar-json-FAIL'; Raw = "### Result`n`"FAIL`"" },
            @{ Name = 'scalar-unquoted-FAIL'; Raw = "### Result`nFAIL" },
            @{ Name = 'scalar-json-false'; Raw = "### Result`nfalse" },
            @{ Name = 'scalar-json-PASS'; Raw = "### Result`n`"PASS`"" },
            @{ Name = 'scalar-json-true'; Raw = "### Result`ntrue" },
            @{ Name = 'missing-result-header'; Raw = 'plain stdout without header' },
            @{ Name = 'empty-output'; Raw = '' },
            @{ Name = 'malformed-json'; Raw = "### Result`n{not-valid-json" },
            @{ Name = 'unclassified-empty-object'; Raw = "### Result`n{}" },
            @{ Name = 'duplicate-result-headers'; Raw = "### Result`n{`"ok`":true}`n### Result`n{`"ok`":false}" }
        )

        foreach ($tc in $failOutputs) {
            $outOutcome = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $tc.Raw
            Assert-Equal $outOutcome.driver_ok $false "outcome '$($tc.Name)' must set driver_ok=false"
        }

        # End-to-end check on representative GH3 cases with exit 0
        foreach ($e2eName in @('status-only-fail-lower', 'scalar-json-FAIL', 'scalar-unquoted-FAIL', 'missing-result-header', 'unclassified-empty-object')) {
            $e2eCase = $failOutputs | Where-Object { $_.Name -eq $e2eName } | Select-Object -First 1
            $drvScript = Join-Path $scratchDir "gh3-$e2eName.ps1"
            $b64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($e2eCase.Raw))
            "Start-Sleep -Milliseconds 500`r`n[Console]::Write([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$b64')))`r`n" | Set-Content -LiteralPath $drvScript -Encoding UTF8

            $st3 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $lbl3 = ("gh3-$e2eName").ToLowerInvariant()
            $res3 = Invoke-GuardedRun `
                -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label $lbl3 `
                -OutDir ".build/bh07-firefox-guarded-controls-tmp/$lbl3" `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
                -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    if ($Action -eq 'open') { $st3.Opened = $true; $st3.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st3.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                    if ($Action -eq 'close') { $st3.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $drvScript) -WorkDir $WorkDir) }) `
                -InjectedProcessSnapshot ({
                    param([bool]$DuringOpen, [hashtable]$St)
                    if (-not $St.Opened) { return @() }
                    return @(
                        [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                        [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                    )
                }) `
                -InjectedSnapshotState $st3 `
                -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName) })

            Assert-Equal $res3.ExitCode 2 "GH3 e2e '$e2eName' must exit 2 FAIL (actual=$($res3.ExitCode) verdict=$($res3.Receipt['verdict']))"
            Assert-Equal $res3.Receipt['verdict'] 'FAIL' "GH3 e2e '$e2eName' verdict=FAIL"
            Assert-Equal $res3.Receipt['driver_ok'] $false "GH3 e2e '$e2eName' driver_ok=false"
        }

        # Valid contracts MUST pass (both unit & e2e); error_code with ok=true must still FAIL
        $errFieldOutcome = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput "### Result`n{`"ok`":true,`"error_code`":`"ACCOUNT_TAB_CLICK_TIMEOUT`"}"
        Assert-Equal $errFieldOutcome.driver_ok $false "ok=true with non-null error_code must fail"
        foreach ($validRaw in @("### Result`n{`"ok`":true,`"status`":`"PASS`"}", "### Result`n{`"ok`":true}", "### Result`n{`"status`":`"PASS`"}")) {
            $okOut = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $validRaw
            Assert-Equal $okOut.driver_ok $true "valid contract must pass: $validRaw"
        }
        $okOnlyScript = Join-Path $scratchDir 'gh3-ok-only-pass.ps1'
        "Start-Sleep -Milliseconds 500`r`nWrite-Output '### Result'`r`nWrite-Output '{`"ok`":true}'`r`n" | Set-Content -LiteralPath $okOnlyScript -Encoding UTF8
        $st3Ok = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $res3Ok = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'gh3-ok-only-pass' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh3-ok-only-pass' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $st3Ok.Opened = $true; $st3Ok.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st3Ok.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $st3Ok.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $okOnlyScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $st3Ok `
            -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName) })
        Assert-Equal $res3Ok.ExitCode 0 "GH3 e2e ok-only PASS exits 0"
        Assert-Equal $res3Ok.Receipt['verdict'] 'PASS' "GH3 e2e ok-only verdict=PASS"
        Assert-Equal $res3Ok.Receipt['driver_ok'] $true "GH3 e2e ok-only driver_ok=true"
    }

    Invoke-Control 'guarded_gh4_no_raw_driver_output_in_receipt_or_stdout_only_ignored_log_with_sha' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $canaries = @('CANARY_BEARER_TOKEN_987654', 'CANARY_BANK_9704000011112222', 'canary.user.99@example.test', 'CANARY_ERR_STACK_LEAK_4455')

        $passCanaryJson = (@{
            ok           = $true
            status       = 'PASS'
            token        = $canaries[0]
            bank_account = $canaries[1]
            contact      = $canaries[2]
            extra_notes  = $canaries[3]
        } | ConvertTo-Json -Compress)
        $passCanaryScript = Join-Path $scratchDir 'gh4-pass-canary.ps1'
        "Start-Sleep -Milliseconds 500`r`nWrite-Output '### Result'`r`nWrite-Output '$passCanaryJson'`r`n" | Set-Content -LiteralPath $passCanaryScript -Encoding UTF8

        $failJsonCanaryJson = (@{
            ok           = $false
            status       = 'FAIL'
            token        = $canaries[0]
            bank_account = $canaries[1]
            contact      = $canaries[2]
            error_code   = $canaries[3]
        } | ConvertTo-Json -Compress)
        $failJsonCanaryScript = Join-Path $scratchDir 'gh4-fail-json-canary.ps1'
        "Start-Sleep -Milliseconds 500`r`nWrite-Output '### Result'`r`nWrite-Output '$failJsonCanaryJson'`r`n" | Set-Content -LiteralPath $failJsonCanaryScript -Encoding UTF8

        $canaryJoined = $canaries -join ' '
        $errCanaryScript = Join-Path $scratchDir 'gh4-err-canary.ps1'
        "Start-Sleep -Milliseconds 500`r`nWrite-Output '### Error'`r`nWrite-Output 'Error: $canaryJoined'`r`nexit 1`r`n" | Set-Content -LiteralPath $errCanaryScript -Encoding UTF8

        $timeoutCanaryScript = Join-Path $scratchDir 'gh4-timeout-canary.ps1'
        $abortCanaryScript = Join-Path $scratchDir 'gh14-abort-canary.ps1'
        $abortReady = Join-Path $scratchDir "gh14-abort-output-ready-$([guid]::NewGuid().ToString('N'))"
        $partialCode = @('### Ran Playwright code', '```js', 'await (async page => {', '  /*', '### Result', '{"ok":true}', '### Error', $canaryJoined, '') -join "`n"
        $timeoutOutput = "### Result`n{`"ok`":true}`n$partialCode"
        $timeoutOutputB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($timeoutOutput))
        $abortOutputB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($partialCode))
        "[Console]::Write([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$timeoutOutputB64')))`r`nStart-Sleep -Seconds 20`r`n" | Set-Content -LiteralPath $timeoutCanaryScript -Encoding UTF8
        "[Console]::Write([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$abortOutputB64')))`r`n[Console]::Out.Flush()`r`nNew-Item -ItemType File -Path '$abortReady' | Out-Null`r`nStart-Sleep -Seconds 20`r`n" | Set-Content -LiteralPath $abortCanaryScript -Encoding UTF8

        $assertUnevaluatedHeadings = {
            param($DriverResult, [string]$Outcome, [string]$Location)
            Assert-Equal $DriverResult['classified_outcome'] $Outcome "GH14 $Location outcome"
            Assert-Equal $DriverResult['result_kind'] 'not_evaluated' "GH14 $Location result kind"
            Assert-Equal $DriverResult['has_result_header'] $false "GH14 $Location has_result_header"
            Assert-Equal $DriverResult['result_header_count'] 0 "GH14 $Location result_header_count"
            Assert-Equal $DriverResult['has_error_header'] $false "GH14 $Location has_error_header"
        }

        $casesGh4 = @(
            @{ Name = 'pass-canary'; Script = $passCanaryScript; TimeoutSec = 10; ExpectedVerdict = 'PASS' },
            @{ Name = 'fail-json-canary'; Script = $failJsonCanaryScript; TimeoutSec = 10; ExpectedVerdict = 'FAIL' },
            @{ Name = 'err-canary'; Script = $errCanaryScript; TimeoutSec = 10; ExpectedVerdict = 'FAIL' },
            @{ Name = 'timeout-canary'; Script = $timeoutCanaryScript; TimeoutSec = 2; ExpectedVerdict = 'ERROR' }
        )

        foreach ($tc in $casesGh4) {
            $st4 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $res4 = Invoke-GuardedRun `
                -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label "gh4-$($tc.Name)" `
                -OutDir ".build/bh07-firefox-guarded-controls-tmp/gh4-$($tc.Name)" `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec $tc.TimeoutSec -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
                -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    if ($Action -eq 'open') { $st4.Opened = $true; $st4.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st4.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                    if ($Action -eq 'close') { $st4.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $tc.Script) -WorkDir $WorkDir) }) `
                -InjectedProcessSnapshot ({
                    param([bool]$DuringOpen, [hashtable]$St)
                    if (-not $St.Opened) { return @() }
                    return @(
                        [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                        [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                    )
                }) `
                -InjectedSnapshotState $st4 `
                -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName) })

            Assert-Equal $res4.Receipt['verdict'] $tc.ExpectedVerdict "GH4 '$($tc.Name)' verdict"
            $receiptPath = Join-Path $repoRoot ($res4.Receipt['receipt_path'])
            $receiptText = Get-Content -LiteralPath $receiptPath -Raw -Encoding UTF8
            $stdoutJson = $res4.Receipt | ConvertTo-Json -Depth 12
            foreach ($c in $canaries) {
                Assert-True (-not $receiptText.Contains($c)) "GH4 '$($tc.Name)' receipt MUST NOT contain canary '$c'"
                Assert-True (-not $stdoutJson.Contains($c)) "GH4 '$($tc.Name)' stdout JSON MUST NOT contain canary '$c'"
            }
            $logRel = [string]$res4.Receipt['driver_log_path']
            Assert-True ($logRel.StartsWith('.build/')) "GH4 '$($tc.Name)' driver_log_path stays under ignored .build/"
            $logFull = Join-Path $repoRoot $logRel
            Assert-True (Test-Path -LiteralPath $logFull -PathType Leaf) "GH4 '$($tc.Name)' log file exists"
            Assert-Equal (Get-FileSha256Lower -FilePath $logFull) $res4.Receipt['driver_log_sha256'] "GH4 '$($tc.Name)' driver_log_sha256 matches file"
            $logText = Get-Content -LiteralPath $logFull -Raw -Encoding UTF8
            foreach ($c in $canaries) {
                Assert-True (-not $logText.Contains($c)) "GH4 '$($tc.Name)' driver log on disk MUST NOT contain canary '$c'"
            }
            $logJson = $logText | ConvertFrom-Json -AsHashtable
            Assert-Equal $logJson['contract'] 'guarded_driver_log_v1' "GH4 '$($tc.Name)' log contract is guarded_driver_log_v1"
            Assert-True ($res4.Receipt['driver_raw_output_sha256'] -cmatch '\A[0-9a-f]{64}\z') "GH4 '$($tc.Name)' driver_raw_output_sha256 is 64-hex"
            $allowedResultKeys = @('contract', 'classified_outcome', 'result_kind', 'has_result_header', 'result_header_count', 'has_error_header', 'ok_field_present', 'ok_field_value', 'status_field_present', 'status_token')
            $dr = $res4.Receipt['driver_result']
            Assert-True ($null -ne $dr) "GH4 '$($tc.Name)' normalized driver_result present"
            Assert-Equal $dr['contract'] 'guarded_driver_outcome_v1' "GH4 '$($tc.Name)' driver_result contract"
            if ($tc.Name -eq 'timeout-canary') {
                Assert-Equal $res4.ExitCode 1 'GH14 timeout exits 1'
                Assert-Equal $res4.Receipt['case_error'] 'RUN_CODE_TIMEOUT' 'GH14 timeout retains case error'
                Assert-Equal $res4.Receipt['driver_error'] 'DRIVER_TIMEOUT' 'GH14 timeout retains driver error'
                Assert-Equal $res4.Receipt['driver_raw_output_sha256'] (Get-TextSha256Hex -Text $timeoutOutput) 'GH14 timeout captured both real and fake headings'
                & $assertUnevaluatedHeadings $dr 'TIMEOUT' 'timeout receipt'
                & $assertUnevaluatedHeadings $logJson['driver_result'] 'TIMEOUT' 'timeout log'
            }
            foreach ($k in $dr.Keys) {
                Assert-True ($allowedResultKeys -contains $k) "GH4 '$($tc.Name)' driver_result key '$k' in allowlist"
            }
        }

        # Also verify finally-cleanup abort path (exception inside loop while driver handle live) leaves zero canaries on disk/receipt/stdout
        $st4Fin = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $res4Fin = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'gh4-finally-abort' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh4-finally-abort' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $st4Fin.Opened = $true; $st4Fin.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st4Fin.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $st4Fin.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $abortCanaryScript) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $st4Fin `
            -InjectedObserverRunner ({
                param($StName)
                if ($StName -eq 'during_probe') {
                    $readyDeadline = [datetime]::UtcNow.AddSeconds(4)
                    while ((-not (Test-Path -LiteralPath $abortReady)) -and ([datetime]::UtcNow -lt $readyDeadline)) {
                        Start-Sleep -Milliseconds 25
                    }
                    throw 'simulated observer crash during loop'
                }
                return (New-MockObserverSample -StageName $StName)
            })
        Assert-Equal $res4Fin.ExitCode 1 "GH4 finally-abort exits 1"
        Assert-Equal $res4Fin.Receipt['verdict'] 'ERROR' "GH4 finally-abort verdict=ERROR"
        Assert-Equal $res4Fin.Receipt['case_error'] 'UNEXPECTED_RUNNER_ERROR' 'GH14 abort retains case error'
        Assert-Equal $res4Fin.Receipt['driver_error'] 'DRIVER_ABORTED' 'GH14 abort retains driver error'
        Assert-Equal $res4Fin.Receipt['driver_raw_output_sha256'] (Get-TextSha256Hex -Text $partialCode) 'GH14 abort captured the fake headings'
        & $assertUnevaluatedHeadings $res4Fin.Receipt['driver_result'] 'ABORTED' 'abort receipt'
        $finRecText = Get-Content -LiteralPath (Join-Path $repoRoot ($res4Fin.Receipt['receipt_path'])) -Raw -Encoding UTF8
        $finLogFull = Join-Path $repoRoot ($res4Fin.Receipt['driver_log_path'])
        $finLogText = Get-Content -LiteralPath $finLogFull -Raw -Encoding UTF8
        $finLogJson = $finLogText | ConvertFrom-Json -AsHashtable
        & $assertUnevaluatedHeadings $finLogJson['driver_result'] 'ABORTED' 'abort log'
        $finStdJson = $res4Fin.Receipt | ConvertTo-Json -Depth 12
        foreach ($c in $canaries) {
            Assert-True (-not $finRecText.Contains($c)) "GH4 finally-abort receipt MUST NOT contain canary '$c'"
            Assert-True (-not $finStdJson.Contains($c)) "GH4 finally-abort stdout MUST NOT contain canary '$c'"
            Assert-True (-not $finLogText.Contains($c)) "GH4 finally-abort disk log MUST NOT contain canary '$c'"
        }
        Assert-Equal (Get-FileSha256Lower -FilePath $finLogFull) $res4Fin.Receipt['driver_log_sha256'] "GH4 finally-abort log sha matches disk bytes"
        Assert-True ($res4Fin.Receipt['driver_raw_output_sha256'] -cmatch '\A[0-9a-f]{64}\z') "GH4 finally-abort raw sha 64-hex"

        # AST check: guarded runner only emits normalized receipt JSON or Fail-Guard JSON to stdout (no raw output) and never writes raw $driverLogFullPath directly
        $tks4 = $null; $errs4 = $null
        $ast4 = [System.Management.Automation.Language.Parser]::ParseFile($guardedRunPath, [ref]$tks4, [ref]$errs4)
        Assert-Equal $errs4.Count 0 "guarded runner parses cleanly for GH4 AST check"
        $writeCmds = @($ast4.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and ($n.GetCommandName() -in @('Write-Output', 'Write-Host', 'Out-Host')) }, $true))
        Assert-Equal $writeCmds.Count 2 "only 2 stdout Write-Output calls exist in guarded runner"
        foreach ($wc in $writeCmds) {
            Assert-True ($wc.Extent.Text -match 'ConvertTo-Json') "stdout command '$($wc.Extent.Text)' only emits structured JSON"
            Assert-True ($wc.Extent.Text -notmatch 'driverRawOut|RawOutput') "stdout command does not emit raw driver output"
        }
        $rawLogWrites = @($ast4.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and ($n.GetCommandName() -eq 'Write-Utf8NoBomSafe') -and ($n.Extent.Text -match 'driverLogFullPath') }, $true))
        Assert-Equal $rawLogWrites.Count 0 "Write-Utf8NoBomSafe must not be called directly on driverLogFullPath outside Write-GuardedNormalizedDriverLog"
    }

    Invoke-Control 'guarded_gh5_strict_observer_schema_validation_precondition_and_during_run' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)
        $slowScript5 = Join-Path $scratchDir 'gh5-pass.ps1'
        "Start-Sleep -Milliseconds 550`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $slowScript5 -Encoding UTF8

        $cloneSample = {
            param($Base)
            $copy = [ordered]@{}
            foreach ($k in $Base.Keys) { $copy[$k] = $Base[$k] }
            return $copy
        }

        $skewMutations = @(
            @{ Name = 'missing-enum_capped'; Mutate = { param($s) $s.Remove('enum_capped') } },
            @{ Name = 'missing-snapshot_stable'; Mutate = { param($s) $s.Remove('snapshot_stable') } },
            @{ Name = 'false-snapshot_stable'; Mutate = { param($s) $s['snapshot_stable'] = $false } },
            @{ Name = 'wrong-type-enum_capped'; Mutate = { param($s) $s['enum_capped'] = 'false' } },
            @{ Name = 'wrong-type-snapshot_stable'; Mutate = { param($s) $s['snapshot_stable'] = 'true' } },
            @{ Name = 'missing-screen_locked_suspected'; Mutate = { param($s) $s.Remove('screen_locked_suspected') } },
            @{ Name = 'wrong-type-screen_locked_suspected'; Mutate = { param($s) $s['screen_locked_suspected'] = 'false' } },
            @{ Name = 'null-screen_locked_suspected-when-accessible'; Mutate = { param($s) $s['screen_locked_suspected'] = $null } },
            @{ Name = 'missing-foreground_is_null'; Mutate = { param($s) $s.Remove('foreground_is_null') } },
            @{ Name = 'wrong-type-foreground_is_null'; Mutate = { param($s) $s['foreground_is_null'] = 'false' } },
            @{ Name = 'missing-input_desktop_status'; Mutate = { param($s) $s.Remove('input_desktop_status') } },
            @{ Name = 'wrong-stage'; Mutate = { param($s) $s['stage'] = 'other_stage' } }
        )

        # Check all skew mutations fail precondition (after_open)
        foreach ($sm in $skewMutations) {
            $sPre = & $cloneSample (New-MockObserverSample -StageName 'after_open')
            & $sm.Mutate $sPre
            $preRes = Test-GuardedPreconditionSample -Sample $sPre
            Assert-Equal $preRes.passed $false "GH5 precondition must reject '$($sm.Name)'"
            Assert-True ($preRes.reasons -contains 'OBSERVER_DATA_INCOMPLETE') "GH5 precondition '$($sm.Name)' returns OBSERVER_DATA_INCOMPLETE"
        }

        # Check representative skew mutations fail during_probe (never PASS)
        foreach ($dName in @('missing-enum_capped', 'missing-snapshot_stable', 'false-snapshot_stable', 'missing-screen_locked_suspected', 'wrong-type-screen_locked_suspected', 'wrong-stage')) {
            $smD = $skewMutations | Where-Object { $_.Name -eq $dName } | Select-Object -First 1
            $st5 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $lbl5 = ("gh5-$($dName.ToLowerInvariant().Replace('_', '-'))")
            $res5 = Invoke-GuardedRun `
                -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label $lbl5 `
                -OutDir ".build/bh07-firefox-guarded-controls-tmp/$lbl5" `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
                -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    if ($Action -eq 'open') { $st5.Opened = $true; $st5.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st5.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                    if ($Action -eq 'close') { $st5.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $slowScript5) -WorkDir $WorkDir) }) `
                -InjectedProcessSnapshot ({
                    param([bool]$DuringOpen, [hashtable]$St)
                    if (-not $St.Opened) { return @() }
                    return @(
                        [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                        [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                    )
                }) `
                -InjectedSnapshotState $st5 `
                -InjectedObserverRunner ({
                    param($StName)
                    $sample = New-MockObserverSample -StageName $StName
                    if ($StName -eq 'during_probe') {
                        & $smD.Mutate $sample
                    }
                    return $sample
                })
            Assert-True ($res5.ExitCode -ne 0) "GH5 during_probe '$dName' must exit nonzero (actual=$($res5.ExitCode) verdict=$($res5.Receipt['verdict']))"
            Assert-True ($res5.Receipt['verdict'] -cne 'PASS') "GH5 during_probe '$dName' must NOT report PASS"
            Assert-Equal $res5.Receipt['collection_ok'] $false "GH5 during_probe '$dName' collection_ok=false"
        }

        # Real observer (selftest clean + live Win32 sentinel PID) must pass schema validator
        $obsSelfPath = Join-Path $scratchDir 'gh5-real-obs-selftest.json'
        @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            foreground_hwnd          = '0x1001'
            monitors                 = @(@{ monitor_rect = @{ left = 0; top = 0; right = 1920; bottom = 1080 } })
            windows                  = @(@{ hwnd = '0x1001'; pid = 1001; visible = $true; iconic = $false; zoomed = $false; dwm_cloaked = $false; rect = @{ left = 0; top = 0; right = 800; bottom = 600 } })
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $obsSelfPath -Encoding UTF8
        $realObsOpen = (Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'after_open', '-SelfTestJson', $obsSelfPath)).StdOut | ConvertFrom-Json -AsHashtable
        $realObsPreCheck = Test-GuardedPreconditionSample -Sample $realObsOpen
        Assert-Equal $realObsPreCheck.passed $true "real observer after_open selftest passes strict schema+precondition"
        $realObsDuring = (Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $obsSelfPath)).StdOut | ConvertFrom-Json -AsHashtable
        Assert-True (Test-GuardedCompleteObserverSample -Sample $realObsDuring -ExpectedStage 'during_probe') "real observer during_probe selftest passes strict schema"
        $liveSmokeRes = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-TargetPids', '2147483646')
        Assert-Equal $liveSmokeRes.ExitCode 0 "real observer Win32 smoke exits 0"
        $liveSmokeJson = $liveSmokeRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-True (Test-GuardedCompleteObserverSample -Sample $liveSmokeJson -ExpectedStage 'during_probe') "real Win32 observer output passes Test-GuardedCompleteObserverSample"
    }

    Invoke-Control 'guarded_gh6_deviation_approval_source_and_rationale' {
        Import-GuardedHarnessFunctions
        $specOff = Get-GuardedModeConfigSpec -Mode 'pref_off'
        $dev = $specOff['declared_deviation']
        Assert-True ($null -ne $dev) "declared_deviation present for pref_off"
        Assert-True (-not $dev.Contains('approved_reference')) "declared_deviation must not cite occlusion report as approved_reference"
        Assert-Equal $dev['rationale_reference'] 'docs/reviews/bh07/firefox_occlusion_runtime_20261130.md' "rationale_reference points to occlusion experiment report"
        $appSrc = [string]$dev['approval_source']
        Assert-True (-not [string]::IsNullOrWhiteSpace($appSrc)) "approval_source is non-empty"
        Assert-True ($appSrc -match '2026-11-30|30/11') "approval_source states 2026-11-30 / 30/11 owner session"
        Assert-True ($appSrc -match 'owner') "approval_source states owner authorization"
    }

    Invoke-Control 'guarded_gh1_to_gh6_isolated_single_line_mutants' {
        Import-GuardedHarnessFunctions
        $tks = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($guardedRunPath, [ref]$tks, [ref]$errs)
        Assert-Equal $errs.Count 0 "guarded runner parses cleanly for GH1-GH6 mutants"
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $invAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GuardedRun' }, $true) | Select-Object -First 1
        $preAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-GuardedPreconditionSample' }, $true) | Select-Object -First 1
        $outAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-GuardedDriverOutcome' }, $true) | Select-Object -First 1
        $cfgAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-GuardedModeConfigSpec' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $invAst -and $null -ne $preAst -and $null -ne $outAst -and $null -ne $cfgAst) "ASTs found for GH1-GH6 mutants"

        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)
        $mutSlow = Join-Path $scratchDir 'ghmut-slow.ps1'
        "Start-Sleep -Milliseconds 600`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $mutSlow -Encoding UTF8
        $mutFast = Join-Path $scratchDir 'ghmut-fast.ps1'
        "Write-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $mutFast -Encoding UTF8
        $makeMutSnap = {
            param([bool]$DuringOpen, [hashtable]$St)
            if (-not $St.Opened) { return @() }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
            )
        }

        # GH1 Mutant A: Drop (-not $duringCapped) in $duringRequiredOk -> MaxSamples=1 leaks PASS
        $duringReqPat = '\$duringRequiredOk\s*=\s*\(\$duringSamples\.Count\s*-ge\s*1\)\s*-and\s*\(-not\s*\$duringCapped\)'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $duringReqPat)).Count 1 "exact single duringRequiredOk gate"
        $mutCapText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutCap') -replace $duringReqPat, '$duringRequiredOk = ($duringSamples.Count -ge 1) -and ($true)'
        . ([scriptblock]::Create($mutCapText))
        $stCapM = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resMutCap = Invoke-GuardedRunMutCap `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'mut-gh1-cap' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-gh1-cap' `
            -SampleIntervalMs 200 -MaxSamples 1 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stCapM.Opened = $true; $stCapM.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stCapM.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stCapM.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mutSlow) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap -InjectedSnapshotState $stCapM `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })
        Assert-Equal $resMutCap.Receipt['verdict'] 'PASS' "GH1 mutant dropping -not duringCapped wrongly yields PASS"

        # GH1 Mutant B: Restore precondition-only exemption on $duringRequiredOk -> pref_off 0 samples leaks PASS
        $mutPrefZeroText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutPrefZero') -replace $duringReqPat, '$duringRequiredOk = if ($Mode -ceq ''precondition'') { ($duringSamples.Count -ge 1) -and (-not $duringCapped) } else { $true }'
        . ([scriptblock]::Create($mutPrefZeroText))
        $stPzM = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resMutPz = Invoke-GuardedRunMutPrefZero `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'pref_off' -Label 'mut-gh1-pz' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-gh1-pz' `
            -SampleIntervalMs 500 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stPzM.Opened = $true; $stPzM.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stPzM.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stPzM.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mutFast) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap -InjectedSnapshotState $stPzM `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })
        Assert-Equal $resMutPz.Receipt['verdict'] 'PASS' "GH1 mutant exempting pref_off from duringRequiredOk wrongly yields PASS"

        # GH2 Mutant: Drop unverified boundary sample check -> occluded boundary sample leaks PASS
        $bndPat = 'if\s*\(\$bs\.capture_time_verified\s*-ne\s*\$true\)'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $bndPat)).Count 1 "exact single boundary check"
        $mutBndText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutBnd') -replace $bndPat, 'if ($false)'
        . ([scriptblock]::Create($mutBndText))
        $mutBndFlag = Join-Path $scratchDir 'ghmut-bnd-exit.flag'
        if (Test-Path -LiteralPath $mutBndFlag) { Remove-Item -LiteralPath $mutBndFlag -Force }
        $mutBndDrv = Join-Path $scratchDir 'ghmut-bnd-driver.ps1'
        "while (-not (Test-Path -LiteralPath '$mutBndFlag')) { Start-Sleep -Milliseconds 25 }`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $mutBndDrv -Encoding UTF8
        $stBndM = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache; Calls = 0; Flag = $mutBndFlag })
        $resMutBnd = Invoke-GuardedRunMutBnd `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'mut-gh2-bnd' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-gh2-bnd' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stBndM.Opened = $true; $stBndM.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stBndM.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stBndM.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mutBndDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap -InjectedSnapshotState $stBndM `
            -InjectedObserverRunner ({
                param($St)
                if ($St -eq 'during_probe') {
                    $stBndM.Calls++
                    if ($stBndM.Calls -eq 2) {
                        [System.IO.File]::WriteAllText($stBndM.Flag, 'exit-now')
                        Start-Sleep -Milliseconds 500
                        return (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true)
                    }
                }
                return (New-MockObserverSample -StageName $St)
            })
        Assert-Equal $resMutBnd.Receipt['verdict'] 'PASS' "GH2 mutant dropping boundary check wrongly yields PASS"

        # GH3 Mutants: drop status check, non-object check, and unclassified object check
        $stPat = 'if\s*\(\$hasStatus\s*-and\s*\(\(-not\s*\$statusTypeValid\)\s*-or\s*\(\$statusToken\s*-cne\s*''PASS''\)\)\)'
        Assert-Equal ([regex]::Matches($outAst.Extent.Text, $stPat)).Count 1 "exact single status check in Test-GuardedDriverOutcome"
        $mutStText = ($outAst.Extent.Text -replace 'function\s+Test-GuardedDriverOutcome', 'function Test-GuardedDriverOutcomeMutStatus') -replace $stPat, 'if ($false)'
        . ([scriptblock]::Create($mutStText))
        Assert-Equal (Test-GuardedDriverOutcomeMutStatus -ExitCode 0 -RawOutput "### Result`n{`"status`":`"fail`"}").driver_ok $true "GH3 mutant dropping status gate leaks driver_ok=true"

        $nonObjPat = 'if\s*\(\$parsedInfo\.result_kind\s*-cne\s*''json_object''\)'
        Assert-Equal ([regex]::Matches($outAst.Extent.Text, $nonObjPat)).Count 1 "exact single non-object check"
        $unclsPat = 'if\s*\(\(-not\s*\$hasOk\)\s*-and\s*\(-not\s*\$hasStatus\)\)'
        Assert-Equal ([regex]::Matches($outAst.Extent.Text, $unclsPat)).Count 1 "exact single unclassified object check"
        $mutUnclsText = ($outAst.Extent.Text -replace 'function\s+Test-GuardedDriverOutcome', 'function Test-GuardedDriverOutcomeMutUncls') -replace $unclsPat, 'if ($false)'
        . ([scriptblock]::Create($mutUnclsText))
        Assert-Equal (Test-GuardedDriverOutcomeMutUncls -ExitCode 0 -RawOutput "### Result`n{}").driver_ok $true "GH3 mutant dropping unclassified gate leaks driver_ok=true"
        $mutScalarText = ($outAst.Extent.Text -replace 'function\s+Test-GuardedDriverOutcome', 'function Test-GuardedDriverOutcomeMutScalar') -replace $nonObjPat, 'if ($false)'
        . ([scriptblock]::Create($mutScalarText))
        Assert-True ((Test-GuardedDriverOutcomeMutScalar -ExitCode 0 -RawOutput "### Result`n`"FAIL`"").driver_error -cne 'DRIVER_REPORTED_FAIL') "GH3 mutant dropping non-object check loses DRIVER_REPORTED_FAIL classification"

        $missHdrPat = 'if\s*\(\(-not\s*\$parsedInfo\.has_result_header\)\s*-or\s*\(\$parsedInfo\.result_header_count\s*-ne\s*1\)\s*-or\s*\(-not\s*\$parsedInfo\.parse_ok\)\)'
        Assert-Equal ([regex]::Matches($outAst.Extent.Text, $missHdrPat)).Count 1 "exact single missing/invalid header check"
        $mutMissHdrText = ($outAst.Extent.Text -replace 'function\s+Test-GuardedDriverOutcome', 'function Test-GuardedDriverOutcomeMutMissHdr') -replace $missHdrPat, 'if ($false)'
        . ([scriptblock]::Create($mutMissHdrText))
        Assert-True ((Test-GuardedDriverOutcomeMutMissHdr -ExitCode 0 -RawOutput 'plain text').driver_error -cne 'DRIVER_RESULT_MISSING_OR_INVALID') "GH3 mutant dropping header/parse check loses DRIVER_RESULT_MISSING_OR_INVALID"

        # GH4 Mutant: bypass normalized driver_result allowlist and leak raw $obj -> canary appears
        $normPassPat = 'driver_result\s*=\s*\(New-GuardedNormalizedDriverResult\s+-ClassifiedOutcome\s+''PASS''[^\r\n]+\)'
        Assert-Equal ([regex]::Matches($outAst.Extent.Text, $normPassPat)).Count 1 "exact single PASS driver_result allowlist construction"
        $mutRawText = ($outAst.Extent.Text -replace 'function\s+Test-GuardedDriverOutcome', 'function Test-GuardedDriverOutcomeMutRaw') -replace $normPassPat, 'driver_result = $obj'
        . ([scriptblock]::Create($mutRawText))
        $mutRawRes = Test-GuardedDriverOutcomeMutRaw -ExitCode 0 -RawOutput "### Result`n{`"ok`":true,`"status`":`"PASS`",`"token`":`"CANARY_BEARER_TOKEN_987654`"}"
        Assert-True (($mutRawRes.driver_result | ConvertTo-Json -Compress).Contains('CANARY_BEARER_TOKEN_987654')) "GH4 mutant bypassing allowlist leaks canary token"

        # GH5 Mutants: drop precondition schema check & drop during-run schema check
        $preSchemaPat = 'if\s*\(-not\s*\(Test-GuardedObserverSampleSchema\s+-Sample\s+\$Sample\s+-ExpectedStage\s+''after_open''\)\)'
        Assert-Equal ([regex]::Matches($preAst.Extent.Text, $preSchemaPat)).Count 1 "exact single precondition schema check"
        $mutPreSchText = ($preAst.Extent.Text -replace 'function\s+Test-GuardedPreconditionSample', 'function Test-GuardedPreconditionSampleMutSch') -replace $preSchemaPat, 'if ($false)'
        . ([scriptblock]::Create($mutPreSchText))
        $skewPre = New-MockObserverSample -StageName 'after_open'
        $skewPre.Remove('enum_capped'); $skewPre.Remove('screen_locked_suspected')
        Assert-Equal (Test-GuardedPreconditionSampleMutSch -Sample $skewPre).passed $true "GH5 mutant dropping precondition schema validator wrongly passes skewed sample"
        $preStabPat = '\(\$Sample\[''snapshot_stable''\]\s*-ne\s*\$true\)'
        Assert-Equal ([regex]::Matches($preAst.Extent.Text, $preStabPat)).Count 1 "exact single precondition snapshot_stable check"
        $mutPreStabText = ($preAst.Extent.Text -replace 'function\s+Test-GuardedPreconditionSample', 'function Test-GuardedPreconditionSampleMutStab') -replace $preStabPat, '$false'
        . ([scriptblock]::Create($mutPreStabText))
        Assert-Equal (Test-GuardedPreconditionSampleMutStab -Sample (New-MockObserverSample -StageName 'after_open' -SnapshotStable $false)).passed $true "GH5 mutant dropping precondition snapshot_stable check wrongly passes snapshot_stable=false"

        $durSchemaPat = 'if\s*\(-not\s*\(Test-GuardedCompleteObserverSample\s+-Sample\s+\$ds\s+-ExpectedStage\s+''during_probe''\)\)'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $durSchemaPat)).Count 1 "exact single during-run schema check"
        $mutDurSchText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutDurSch') -replace $durSchemaPat, 'if ($false)'
        . ([scriptblock]::Create($mutDurSchText))
        $stSchM = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resMutDurSch = Invoke-GuardedRunMutDurSch `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'mut-gh5-dur' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-gh5-dur' `
            -SampleIntervalMs 200 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stSchM.Opened = $true; $stSchM.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stSchM.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stSchM.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mutSlow) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap -InjectedSnapshotState $stSchM `
            -InjectedObserverRunner ({
                param($St)
                $s = New-MockObserverSample -StageName $St
                if ($St -eq 'during_probe') { $s['snapshot_stable'] = $false }
                return $s
            })
        Assert-Equal $resMutDurSch.Receipt['verdict'] 'PASS' "GH5 mutant dropping during-run schema validator wrongly yields PASS on snapshot_stable=false"

        # GH6 Mutant: revert approval_source back to approved_reference = occlusion report -> fails GH6 gate
        $appPat = 'approval_source\s*=\s*''[^'']+'''
        Assert-Equal ([regex]::Matches($cfgAst.Extent.Text, $appPat)).Count 1 "exact single approval_source line"
        $mutCfgText = ($cfgAst.Extent.Text -replace 'function\s+Get-GuardedModeConfigSpec', 'function Get-GuardedModeConfigSpecMutGh6') -replace $appPat, 'approved_reference = ''docs/reviews/bh07/firefox_occlusion_runtime_20261130.md'''
        . ([scriptblock]::Create($mutCfgText))
        $mutDev = (Get-GuardedModeConfigSpecMutGh6 -Mode 'pref_off')['declared_deviation']
        Assert-True ($mutDev.Contains('approved_reference') -and (-not $mutDev.Contains('approval_source'))) "GH6 mutant reverting to approved_reference caught"
    }

    Invoke-Control 'guarded_gh7_single_element_array_rejected_under_driver_contract' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        foreach ($arrCase in @(
            @{ Name = 'arr-ok'; Raw = "### Result`n[{`"ok`":true}]" },
            @{ Name = 'arr-ok-pass'; Raw = "### Result`n[{`"ok`":true,`"status`":`"PASS`"}]" }
        )) {
            $outArr = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $arrCase.Raw
            Assert-Equal $outArr.driver_ok $false "GH7 '$($arrCase.Name)' must set driver_ok=false"
            Assert-Equal $outArr.driver_error 'DRIVER_RESULT_NON_OBJECT' "GH7 '$($arrCase.Name)' error enum"
            Assert-Equal $outArr.driver_result['result_kind'] 'json_array' "GH7 '$($arrCase.Name)' result_kind=json_array"
        }

        $arrScript = Join-Path $scratchDir 'gh7-single-array.ps1'
        "Start-Sleep -Milliseconds 450`r`nWrite-Output '### Result'`r`nWrite-Output '[{`"ok`":true}]'`r`n" | Set-Content -LiteralPath $arrScript -Encoding UTF8
        $objScript = Join-Path $scratchDir 'gh7-single-object.ps1'
        "Start-Sleep -Milliseconds 450`r`nWrite-Output '### Result'`r`nWrite-Output '{`"ok`":true}'`r`n" | Set-Content -LiteralPath $objScript -Encoding UTF8

        $makeSnap7 = {
            param([bool]$DuringOpen, [hashtable]$St)
            if (-not $St.Opened) { return @() }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
            )
        }

        $stArr = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resArr = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'gh7-single-array' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh7-single-array' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stArr.Opened = $true; $stArr.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stArr.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stArr.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $arrScript) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeSnap7 -InjectedSnapshotState $stArr `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })
        Assert-Equal $resArr.ExitCode 2 "GH7 e2e [{'ok':true}] with exit 0 MUST fail with exit 2 (actual=$($resArr.ExitCode) verdict=$($resArr.Receipt['verdict']))"
        Assert-Equal $resArr.Receipt['verdict'] 'FAIL' "GH7 e2e [{'ok':true}] verdict=FAIL"
        Assert-Equal $resArr.Receipt['driver_ok'] $false "GH7 e2e [{'ok':true}] driver_ok=false"

        $stObj = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resObj = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'gh7-single-object' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh7-single-object' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stObj.Opened = $true; $stObj.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stObj.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stObj.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $objScript) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeSnap7 -InjectedSnapshotState $stObj `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })
        Assert-Equal $resObj.ExitCode 0 "GH7 paired object {'ok':true} MUST PASS exit 0"
        Assert-Equal $resObj.Receipt['verdict'] 'PASS' "GH7 paired object {'ok':true} verdict=PASS"
    }

    Invoke-Control 'guarded_gh5_pref_off_blocks_driver_on_incomplete_or_unstable_after_open' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)
        $slow5b = Join-Path $scratchDir 'gh5-prefoff-pass.ps1'
        "Start-Sleep -Milliseconds 450`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $slow5b -Encoding UTF8

        $makeBadAfterOpenCases = @(
            @{ Name = 'incomplete'; Sample = (New-MockObserverSample -StageName 'after_open' -Ok $false -DataComplete $false) },
            @{ Name = 'unstable'; Sample = (New-MockObserverSample -StageName 'after_open' -SnapshotStable $false) },
            @{ Name = 'missing-enum'; Sample = (& { $s = New-MockObserverSample -StageName 'after_open'; $s.Remove('enum_capped'); $s }) }
        )

        foreach ($bc in $makeBadAfterOpenCases) {
            $st5b = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $drvStarted5b = @{ Value = $false }
            $cliLog5b = [System.Collections.Generic.List[string]]::new()
            $res5b = Invoke-GuardedRun `
                -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'pref_off' -Label "gh5-poff-$($bc.Name)" `
                -OutDir ".build/bh07-firefox-guarded-controls-tmp/gh5-poff-$($bc.Name)" `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
                -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    [void]$cliLog5b.Add($Action)
                    if ($Action -eq 'open') { $st5b.Opened = $true; $st5b.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st5b.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }
                    if ($Action -eq 'close') { $st5b.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({
                    param($ArgList, $WorkDir)
                    $drvStarted5b.Value = $true
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $slow5b) -WorkDir $WorkDir)
                }) `
                -InjectedProcessSnapshot ({
                    param([bool]$DuringOpen, [hashtable]$St)
                    if (-not $St.Opened) { return @() }
                    return @(
                        [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                        [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                    )
                }) `
                -InjectedSnapshotState $st5b `
                -InjectedObserverRunner ({
                    param($StName)
                    if ($StName -eq 'after_open') { return $bc.Sample }
                    return (New-MockObserverSample -StageName $StName)
                })
            Assert-Equal $drvStarted5b.Value $false "GH5 pref_off '$($bc.Name)' MUST NOT start driver when after_open fails completeness/schema"
            Assert-Equal $res5b.Receipt['driver_attempted'] $false "GH5 pref_off '$($bc.Name)' driver_attempted=false"
            Assert-Equal ($cliLog5b -join ',') 'open,close' "GH5 pref_off '$($bc.Name)' calls open then close only"
            Assert-Equal $res5b.ExitCode 1 "GH5 pref_off '$($bc.Name)' exits 1 ERROR"
            Assert-Equal $res5b.Receipt['verdict'] 'ERROR' "GH5 pref_off '$($bc.Name)' verdict=ERROR"
            Assert-Equal $res5b.Receipt['case_error'] 'OBSERVER_SCHEMA_INVALID' "GH5 pref_off '$($bc.Name)' case_error=OBSERVER_SCHEMA_INVALID"
        }

        # Complete occluded after_open in pref_off MUST STILL allow driver to run and PASS
        $st5Ok = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $res5Ok = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'pref_off' -Label 'gh5-poff-occ-ok' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh5-poff-occ-ok' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $st5Ok.Opened = $true; $st5Ok.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st5Ok.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $st5Ok.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $slow5b) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $st5Ok `
            -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName -AnyOccluder $true -ForegroundInTargetTree $false) })
        Assert-Equal $res5Ok.ExitCode 0 "pref_off with complete occluded after_open still runs driver and PASSES"
        Assert-Equal $res5Ok.Receipt['verdict'] 'PASS' "pref_off complete occluded verdict=PASS"
    }

    Invoke-Control 'guarded_gh8_cli_exit_after_deadline_blocks_pass' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)

        $makeSnap8 = {
            param([bool]$DuringOpen, [hashtable]$St)
            if (-not $St.Opened) { return @() }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
            )
        }

        # Subcase A: CLI exits 0 AFTER DriverTimeoutSec=2 deadline (at +2300ms) while observer #2 finishes at +2650ms -> MUST NOT PASS
        $afterTargetFile = Join-Path $scratchDir 'gh8-after-target.txt'
        $afterDrv = Join-Path $scratchDir 'gh8-after-deadline.ps1'
        "`$tTarget = [datetime]::Parse((Get-Content -LiteralPath '$afterTargetFile' -Raw).Trim()).ToUniversalTime()`r`nwhile ([datetime]::UtcNow -lt `$tTarget) { Start-Sleep -Milliseconds 25 }`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $afterDrv -Encoding UTF8

        $st8After = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache; Calls = 0; StartUtc = [datetime]::UtcNow })
        $res8After = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'gh8-after-deadline' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh8-after-deadline' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 2 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $st8After.Opened = $true; $st8After.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st8After.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st8After.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $now = [datetime]::UtcNow
                $st8After.StartUtc = $now
                [System.IO.File]::WriteAllText($afterTargetFile, $now.AddMilliseconds(2300).ToString('o'))
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $afterDrv) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot $makeSnap8 -InjectedSnapshotState $st8After `
            -InjectedObserverRunner ({
                param($St)
                if ($St -eq 'during_probe') {
                    $st8After.Calls++
                    if ($st8After.Calls -eq 2) {
                        $obsEnd = $st8After.StartUtc.AddMilliseconds(2650)
                        while ([datetime]::UtcNow -lt $obsEnd) { Start-Sleep -Milliseconds 25 }
                    }
                }
                return (New-MockObserverSample -StageName $St)
            })
        Assert-Equal $res8After.ExitCode 1 "GH8 CLI exit after deadline MUST exit 1 ERROR (actual=$($res8After.ExitCode) verdict=$($res8After.Receipt['verdict']))"
        Assert-Equal $res8After.Receipt['verdict'] 'ERROR' "GH8 after-deadline verdict=ERROR"
        Assert-Equal $res8After.Receipt['ok'] $false "GH8 after-deadline ok=false"
        Assert-Equal $res8After.Receipt['case_error'] 'RUN_CODE_TIMEOUT' "GH8 after-deadline case_error=RUN_CODE_TIMEOUT"

        # Subcase B: CLI exits 0 BEFORE DriverTimeoutSec=2 deadline (at +1650ms) while observer #2 finishes at +2450ms -> MUST PASS
        $beforeTargetFile = Join-Path $scratchDir 'gh8-before-target.txt'
        $beforeDrv = Join-Path $scratchDir 'gh8-before-deadline.ps1'
        "`$tTarget = [datetime]::Parse((Get-Content -LiteralPath '$beforeTargetFile' -Raw).Trim()).ToUniversalTime()`r`nwhile ([datetime]::UtcNow -lt `$tTarget) { Start-Sleep -Milliseconds 25 }`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $beforeDrv -Encoding UTF8

        $st8Before = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache; Calls = 0; StartUtc = [datetime]::UtcNow })
        $res8Before = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'gh8-before-deadline' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh8-before-deadline' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 2 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $st8Before.Opened = $true; $st8Before.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st8Before.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st8Before.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $now = [datetime]::UtcNow
                $st8Before.StartUtc = $now
                [System.IO.File]::WriteAllText($beforeTargetFile, $now.AddMilliseconds(1650).ToString('o'))
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $beforeDrv) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot $makeSnap8 -InjectedSnapshotState $st8Before `
            -InjectedObserverRunner ({
                param($St)
                if ($St -eq 'during_probe') {
                    $st8Before.Calls++
                    if ($st8Before.Calls -eq 2) {
                        $obsEnd = $st8Before.StartUtc.AddMilliseconds(2450)
                        while ([datetime]::UtcNow -lt $obsEnd) { Start-Sleep -Milliseconds 25 }
                    }
                }
                return (New-MockObserverSample -StageName $St)
            })
        Assert-Equal $res8Before.ExitCode 0 "GH8 CLI exit before deadline with clean samples MUST PASS exit 0 (actual=$($res8Before.ExitCode) case_error=$($res8Before.Receipt['case_error']))"
        Assert-Equal $res8Before.Receipt['verdict'] 'PASS' "GH8 before-deadline verdict=PASS"
    }

    Invoke-Control 'guarded_gh9_pref_off_boundary_sample_failure_blocks_pass_while_occluded_valid_passes' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)

        $makeSnap9 = {
            param([bool]$DuringOpen, [hashtable]$St)
            if (-not $St.Opened) { return @() }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
            )
        }

        $timeoutBoundarySample = [ordered]@{
            ok                 = $false
            error              = 'OBSERVER_TIMEOUT'
            data_complete      = $false
            incomplete_reasons = @('OBSERVER_TIMEOUT')
            stage              = 'during_probe'
            cleanup_ok         = $true
        }
        $skewBoundarySample = New-MockObserverSample -StageName 'during_probe'
        $skewBoundarySample.Remove('enum_capped')

        foreach ($badCase in @(
            @{ Name = 'timeout'; Sample = $timeoutBoundarySample },
            @{ Name = 'skewed'; Sample = $skewBoundarySample }
        )) {
            $flag9 = Join-Path $scratchDir "gh9-$($badCase.Name).flag"
            if (Test-Path -LiteralPath $flag9) { Remove-Item -LiteralPath $flag9 -Force }
            $drv9 = Join-Path $scratchDir "gh9-$($badCase.Name).ps1"
            "while (-not (Test-Path -LiteralPath '$flag9')) { Start-Sleep -Milliseconds 25 }`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $drv9 -Encoding UTF8

            $st9 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache; Calls = 0; Flag = $flag9 })
            $res9 = Invoke-GuardedRun `
                -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'pref_off' -Label "gh9-$($badCase.Name)" `
                -OutDir ".build/bh07-firefox-guarded-controls-tmp/gh9-$($badCase.Name)" `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
                -DryRun:$false `
                -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $st9.Opened = $true; $st9.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st9.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st9.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
                -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $drv9) -WorkDir $W) }) `
                -InjectedProcessSnapshot $makeSnap9 -InjectedSnapshotState $st9 `
                -InjectedObserverRunner ({
                    param($St)
                    if ($St -eq 'during_probe') {
                        $st9.Calls++
                        if ($st9.Calls -eq 2) {
                            [System.IO.File]::WriteAllText($st9.Flag, 'exit-now')
                            Start-Sleep -Milliseconds 450
                            return $badCase.Sample
                        }
                    }
                    return (New-MockObserverSample -StageName $St)
                })
            Assert-Equal $res9.Receipt['observer_samples']['during_run_count'] 1 "GH9 '$($badCase.Name)' 1 during_run sample"
            Assert-Equal $res9.Receipt['observer_samples']['boundary_or_post_exit_samples'].Count 1 "GH9 '$($badCase.Name)' 1 boundary sample"
            Assert-Equal $res9.ExitCode 1 "GH9 pref_off '$($badCase.Name)' boundary failure MUST exit 1 ERROR (actual=$($res9.ExitCode) verdict=$($res9.Receipt['verdict']))"
            Assert-Equal $res9.Receipt['verdict'] 'ERROR' "GH9 pref_off '$($badCase.Name)' verdict=ERROR"
            Assert-Equal $res9.Receipt['ok'] $false "GH9 pref_off '$($badCase.Name)' ok=false"
            Assert-Equal $res9.Receipt['collection_ok'] $false "GH9 pref_off '$($badCase.Name)' collection_ok=false"
            Assert-Equal $res9.Receipt['case_error'] 'BOUNDARY_OBSERVER_DATA_INCOMPLETE' "GH9 pref_off '$($badCase.Name)' case_error=BOUNDARY_OBSERVER_DATA_INCOMPLETE"
        }

        # Parallel control: pref_off with 1 valid during sample + 1 valid OCCLUDED boundary sample -> MUST still PASS
        $flag9Occ = Join-Path $scratchDir 'gh9-valid-occluded.flag'
        if (Test-Path -LiteralPath $flag9Occ) { Remove-Item -LiteralPath $flag9Occ -Force }
        $drv9Occ = Join-Path $scratchDir 'gh9-valid-occluded.ps1'
        "while (-not (Test-Path -LiteralPath '$flag9Occ')) { Start-Sleep -Milliseconds 25 }`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $drv9Occ -Encoding UTF8

        $st9Occ = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache; Calls = 0; Flag = $flag9Occ })
        $res9Occ = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'pref_off' -Label 'gh9-valid-occ' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh9-valid-occ' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $st9Occ.Opened = $true; $st9Occ.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st9Occ.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st9Occ.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $drv9Occ) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeSnap9 -InjectedSnapshotState $st9Occ `
            -InjectedObserverRunner ({
                param($St)
                if ($St -eq 'during_probe') {
                    $st9Occ.Calls++
                    if ($st9Occ.Calls -eq 2) {
                        [System.IO.File]::WriteAllText($st9Occ.Flag, 'exit-now')
                        Start-Sleep -Milliseconds 450
                        return (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true -ForegroundInTargetTree $false)
                    }
                }
                return (New-MockObserverSample -StageName $St)
            })
        Assert-Equal $res9Occ.ExitCode 0 "GH9 pref_off with valid occluded boundary sample MUST still PASS exit 0"
        Assert-Equal $res9Occ.Receipt['verdict'] 'PASS' "GH9 pref_off valid occluded boundary verdict=PASS"
        Assert-Equal $res9Occ.Receipt['run_invalid_occluded'] $false "GH9 pref_off run_invalid_occluded=false"
        Assert-True ($null -ne $res9Occ.Receipt['declared_deviation']) "GH9 pref_off declared_deviation retained"
    }

    Invoke-Control 'guarded_r2_isolated_single_line_mutants' {
        Import-GuardedHarnessFunctions
        $tks = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($guardedRunPath, [ref]$tks, [ref]$errs)
        Assert-Equal $errs.Count 0 "guarded runner parses cleanly for R2 mutants"
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $convAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'ConvertFrom-GuardedRunCodeOutput' }, $true) | Select-Object -First 1
        $outAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-GuardedDriverOutcome' }, $true) | Select-Object -First 1
        $logAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Write-GuardedNormalizedDriverLog' }, $true) | Select-Object -First 1
        $invAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GuardedRun' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $convAst -and $null -ne $outAst -and $null -ne $logAst -and $null -ne $invAst) "ASTs found for R2 mutants"

        $makeMutSnapR2 = {
            param([bool]$DuringOpen, [hashtable]$St)
            if (-not $St.Opened) { return @() }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
            )
        }
        $passOutJson = (@{ ok = $true; status = 'PASS' } | ConvertTo-Json -Compress)

        # R2 Mutant 1 (GH7): Drop -NoEnumerate -> [{"ok":true}] unwraps to json_object and leaks driver_ok=true
        $noEnumPat = 'ConvertFrom-Json\s+-AsHashtable\s+-NoEnumerate'
        Assert-Equal ([regex]::Matches($convAst.Extent.Text, $noEnumPat)).Count 1 "exact single -NoEnumerate in ConvertFrom-GuardedRunCodeOutput"
        $mutConvText = ($convAst.Extent.Text -replace 'function\s+ConvertFrom-GuardedRunCodeOutput', 'function ConvertFrom-GuardedRunCodeOutputMutNoEnum') -replace $noEnumPat, 'ConvertFrom-Json -AsHashtable'
        . ([scriptblock]::Create($mutConvText))
        $mutOutArrText = ($outAst.Extent.Text -replace 'function\s+Test-GuardedDriverOutcome', 'function Test-GuardedDriverOutcomeMutNoEnum') -replace 'ConvertFrom-GuardedRunCodeOutput', 'ConvertFrom-GuardedRunCodeOutputMutNoEnum'
        . ([scriptblock]::Create($mutOutArrText))
        $mutArrOutcome = Test-GuardedDriverOutcomeMutNoEnum -ExitCode 0 -RawOutput "### Result`n[{`"ok`":true}]"
        Assert-Equal $mutArrOutcome.driver_ok $true "GH7 mutant dropping -NoEnumerate leaks driver_ok=true on [{'ok':true}]"

        # R2 Mutant 2 (GH4 disk log): Bypass $logJson in Write-GuardedNormalizedDriverLog -> canary leaks onto disk log
        $logWritePat = 'Write-Utf8NoBomSafe\s+-FilePath\s+\$LogFilePath\s+-Content\s+\$logJson'
        Assert-Equal ([regex]::Matches($logAst.Extent.Text, $logWritePat)).Count 1 "exact single normalized log write line"
        $mutLogText = ($logAst.Extent.Text -replace 'function\s+Write-GuardedNormalizedDriverLog', 'function Write-GuardedNormalizedDriverLogMutRaw') -replace $logWritePat, 'Write-Utf8NoBomSafe -FilePath $LogFilePath -Content $rawStr'
        . ([scriptblock]::Create($mutLogText))
        $mutLogFile = Join-Path $scratchDir 'gh4-mut-disk.log'
        $null = Write-GuardedNormalizedDriverLogMutRaw -LogFilePath $mutLogFile -RawOutput "### Result`n{`"token`":`"CANARY_BEARER_TOKEN_987654`"}" -TimedOut $false -Aborted $false -ExitCode 0 -DriverOk $true -DriverError $null -DriverResult $null
        Assert-True ((Get-Content -LiteralPath $mutLogFile -Raw -Encoding UTF8).Contains('CANARY_BEARER_TOKEN_987654')) "GH4 mutant bypassing normalized log write leaks canary to disk"

        # R2 Mutant 3 (GH5 pref_off after_open): Drop if (-not $afterOpenComplete) -> pref_off starts driver on incomplete after_open
        $afterOpenGatePat = 'if\s*\(-not\s*\$afterOpenComplete\)'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $afterOpenGatePat)).Count 1 "exact single afterOpenComplete gate"
        $mutAoText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutAo') -replace $afterOpenGatePat, 'if ($false)'
        . ([scriptblock]::Create($mutAoText))
        $aoDrv = Join-Path $scratchDir 'gh5-mut-ao.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $aoDrv -Encoding UTF8
        $stAoM = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $aoStarted = @{ Value = $false }
        $resMutAo = Invoke-GuardedRunMutAo `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'pref_off' -Label 'mut-gh5-ao' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-gh5-ao' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stAoM.Opened = $true; $stAoM.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stAoM.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stAoM.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $aoStarted.Value = $true; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $aoDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnapR2 -InjectedSnapshotState $stAoM `
            -InjectedObserverRunner ({ param($St) if ($St -eq 'after_open') { return (New-MockObserverSample -StageName 'after_open' -Ok $false -DataComplete $false) }; return (New-MockObserverSample -StageName $St) })
        Assert-Equal $aoStarted.Value $true "GH5 mutant dropping afterOpenComplete gate wrongly starts driver in pref_off"

        # R2 Mutant 4 (GH8): Drop $finalCliExitUtc -gt $driverDeadline check -> post-deadline exit 0 leaks PASS
        $dlPat = 'if\s*\(\$finalCliExitUtc\s*-gt\s*\$driverDeadline\)'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $dlPat)).Count 1 "exact single finalCliExitUtc deadline check"
        $mutDlText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutDl') -replace $dlPat, 'if ($false)'
        . ([scriptblock]::Create($mutDlText))
        $dlTargetFile = Join-Path $scratchDir 'gh8-mut-target.txt'
        $dlDrv = Join-Path $scratchDir 'gh8-mut-drv.ps1'
        "`$tTarget = [datetime]::Parse((Get-Content -LiteralPath '$dlTargetFile' -Raw).Trim()).ToUniversalTime()`r`nwhile ([datetime]::UtcNow -lt `$tTarget) { Start-Sleep -Milliseconds 25 }`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $dlDrv -Encoding UTF8
        $stDlM = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache; Calls = 0; StartUtc = [datetime]::UtcNow })
        $resMutDl = Invoke-GuardedRunMutDl `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'mut-gh8-dl' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-gh8-dl' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 2 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stDlM.Opened = $true; $stDlM.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stDlM.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stDlM.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $now = [datetime]::UtcNow; $stDlM.StartUtc = $now
                [System.IO.File]::WriteAllText($dlTargetFile, $now.AddMilliseconds(2300).ToString('o'))
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $dlDrv) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot $makeMutSnapR2 -InjectedSnapshotState $stDlM `
            -InjectedObserverRunner ({
                param($St)
                if ($St -eq 'during_probe') {
                    $stDlM.Calls++
                    if ($stDlM.Calls -eq 2) {
                        $obsEnd = $stDlM.StartUtc.AddMilliseconds(2650)
                        while ([datetime]::UtcNow -lt $obsEnd) { Start-Sleep -Milliseconds 25 }
                    }
                }
                return (New-MockObserverSample -StageName $St)
            })
        Assert-Equal $resMutDl.Receipt['verdict'] 'PASS' "GH8 mutant dropping finalCliExitUtc deadline check wrongly yields PASS"

        # R2 Mutant 5 (GH9): Drop Test-GuardedCompleteObserverSample on boundary sample -> pref_off timeout at boundary leaks PASS
        $bndSchemaPat = 'if\s*\(-not\s*\(Test-GuardedCompleteObserverSample\s+-Sample\s+\$bSample\s+-ExpectedStage\s+''during_probe''\)\)'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $bndSchemaPat)).Count 1 "exact single boundary schema completeness check"
        $mutBndSchText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutBndSch') -replace $bndSchemaPat, 'if ($false)'
        . ([scriptblock]::Create($mutBndSchText))
        $flag9M = Join-Path $scratchDir 'gh9-mut.flag'
        if (Test-Path -LiteralPath $flag9M) { Remove-Item -LiteralPath $flag9M -Force }
        $drv9M = Join-Path $scratchDir 'gh9-mut.ps1'
        "while (-not (Test-Path -LiteralPath '$flag9M')) { Start-Sleep -Milliseconds 25 }`r`nWrite-Output '### Result'`r`nWrite-Output '$passOutJson'`r`n" | Set-Content -LiteralPath $drv9M -Encoding UTF8
        $st9M = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache; Calls = 0; Flag = $flag9M })
        $resMutBndSch = Invoke-GuardedRunMutBndSch `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'pref_off' -Label 'mut-gh9-bnd' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-gh9-bnd' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $st9M.Opened = $true; $st9M.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st9M.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st9M.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $drv9M) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnapR2 -InjectedSnapshotState $st9M `
            -InjectedObserverRunner ({
                param($St)
                if ($St -eq 'during_probe') {
                    $st9M.Calls++
                    if ($st9M.Calls -eq 2) {
                        [System.IO.File]::WriteAllText($st9M.Flag, 'exit-now')
                        Start-Sleep -Milliseconds 450
                        return [ordered]@{ ok = $false; error = 'OBSERVER_TIMEOUT'; data_complete = $false; incomplete_reasons = @('OBSERVER_TIMEOUT'); stage = 'during_probe' }
                    }
                }
                return (New-MockObserverSample -StageName $St)
            })
        Assert-Equal $resMutBndSch.Receipt['verdict'] 'PASS' "GH9 mutant dropping boundary schema check wrongly yields PASS in pref_off"
    }

    Invoke-Control 'guarded_gh10_gh13_reprinted_code_and_result_prefix' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        # Synthetic fixtures modeled verbatim on real playwright-cli 0.1.22 run-code output format (lines 1-50 & 1085-1128 of pass/fail samples, without reading .build at runtime)
        $realPassJson = '{"diagnosticOnly":true,"ok":true,"status":"PASS","failure_stage":null,"error_code":null,"config":{"render_mode":"default","focus_mode":"baseline","browser_name":"firefox","bring_to_front_calls":0,"base_origin":"http://127.0.0.1:8088","no_submit":true,"no_headless_fallback":true,"no_force_or_dom_click_for_app":true},"total_duration_ms":4627,"observer_summary":{"installed":true,"cleaned_up":true,"capped":false},"safety_checks":{"auth_or_mutation_request_count":0,"auth_storage_key_count":0,"no_submit_verified":true},"recorded_console_summary":{"error_count":0,"warning_count":3,"pageerror_count":0},"screenshots":[{"stage":"home_guest","path":".build/bh07-firefox-native-repro/inv-0724c02b/run-01-default-baseline-home.png","taken":true,"error_code":null}]}'
        $realFailJson = '{"diagnosticOnly":true,"ok":false,"status":"FAIL","failure_stage":"account_tab_click","error_code":"ACCOUNT_TAB_CLICK_TIMEOUT","config":{"render_mode":"default","focus_mode":"baseline","browser_name":"firefox","bring_to_front_calls":0,"base_origin":"http://127.0.0.1:8088","no_submit":true,"no_headless_fallback":true,"no_force_or_dom_click_for_app":true},"total_duration_ms":16589,"observer_summary":{"installed":true,"cleaned_up":true,"capped":false},"safety_checks":{"auth_or_mutation_request_count":0,"auth_storage_key_count":0,"no_submit_verified":true},"recorded_console_summary":{"error_count":0,"warning_count":3,"pageerror_count":0},"screenshots":[{"stage":"failure","path":".build/bh07-firefox-native-repro/inv-9385d2d1/run-01-default-baseline-failure.png","taken":true,"error_code":null}]}'

        $sampleCodeHead = @(
            '```js',
            'await (async page => {',
            "  const FOCUS_MODE = 'baseline';",
            "  const RENDER_MODE = 'default';",
            "  const BASE_URL = 'http://127.0.0.1:8088';"
        ) -join "`n"
        $sampleCodeTail = @(
            '  return {',
            '    diagnosticOnly: true,',
            '    ok: overallOk,',
            "    status: overallOk ? 'PASS' : 'FAIL',",
            '  };',
            '})(page);',
            '```',
            '### Page',
            '- Page URL: http://127.0.0.1:8088/',
            '- Page Title: Badminton Nha Trang Hub',
            '- Console: 0 errors, 3 warnings',
            '### Events',
            '- New console entries: .playwright-cli\console-2026-11-30T15-47-48-495Z.log#L1-L3'
        ) -join "`n"

        $cliPassEnvelope = "### Result`n$realPassJson`n### Ran Playwright code`n$sampleCodeHead`n$sampleCodeTail"
        $cliFailEnvelope = "### Result`n$realFailJson`n### Ran Playwright code`n$sampleCodeHead`n$sampleCodeTail"

        $passOut = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $cliPassEnvelope
        Assert-Equal $passOut.driver_ok $true "real CLI PASS envelope must set driver_ok=true"
        Assert-Equal $passOut.driver_result['classified_outcome'] 'PASS' "real CLI PASS classified PASS"

        $failOut = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $cliFailEnvelope
        Assert-Equal $failOut.driver_ok $false "real CLI FAIL envelope must set driver_ok=false"
        Assert-Equal $failOut.driver_error 'DRIVER_REPORTED_FAIL' "real CLI FAIL error=DRIVER_REPORTED_FAIL"

        # Case 1 (GH10): Driver has NO return (no top-level ### Result), reprinted code comment has ### Result / {"ok":true} / ### Notes -> MUST FAIL
        $fakeResultComment = @(
            '  /*',
            '### Result',
            '{"ok":true}',
            '### Notes',
            '  */'
        ) -join "`n"
        $noReturnFakeCommentEnvelope = @(
            '### Ran Playwright code',
            $sampleCodeHead,
            $fakeResultComment,
            '})(page);',
            '```',
            '### Page',
            '- Page URL: http://127.0.0.1:8088/',
            '- Page Title: Badminton Nha Trang Hub',
            '- Console: 0 errors, 0 warnings',
            '### Events',
            '- New console entries: .playwright-cli\console-synthetic.log#L1-L1'
        ) -join "`n"
        $noRetUnit = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $noReturnFakeCommentEnvelope
        Assert-Equal $noRetUnit.driver_ok $false "GH10 no-return with comment ### Result MUST set driver_ok=false"
        Assert-Equal $noRetUnit.driver_error 'DRIVER_RESULT_MISSING_OR_INVALID' "GH10 no-return error=DRIVER_RESULT_MISSING_OR_INVALID"

        # Case 2 (GH10): Driver DOES return { ok: true } AND has SAME comment inside ### Ran Playwright code -> MUST PASS
        $returnWithFakeCommentEnvelope = @(
            '### Result',
            '{"ok":true}',
            '### Ran Playwright code',
            $sampleCodeHead,
            $fakeResultComment,
            '  return { ok: true };',
            '})(page);',
            '```',
            '### Page',
            '- Page URL: http://127.0.0.1:8088/',
            '- Page Title: Badminton Nha Trang Hub',
            '- Console: 0 errors, 0 warnings',
            '### Events',
            '- New console entries: .playwright-cli\console-synthetic.log#L1-L1'
        ) -join "`n"
        $withRetUnit = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $returnWithFakeCommentEnvelope
        Assert-Equal $withRetUnit.driver_ok $true "GH10 real return with comment ### Result MUST set driver_ok=true (err=$($withRetUnit.driver_error))"

        $nestedFenceComment = @('  /* Markdown example:', '```json', '{"ok":false}', '### Result', '{"ok":false}', '### Error', '### Ran Playwright code', '```', '  */') -join "`n"
        $nestedFenceEnvelope = $returnWithFakeCommentEnvelope.Replace($fakeResultComment, $nestedFenceComment)
        $nestedFenceOutcome = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $nestedFenceEnvelope
        Assert-Equal $nestedFenceOutcome.driver_ok $true 'GH13 a valid Result survives fences and fake headings in the reprinted comment'
        Assert-Equal $nestedFenceOutcome.driver_result['result_header_count'] 1 'GH13 only the initial Result is counted'
        Assert-Equal $nestedFenceOutcome.driver_result['has_error_header'] $false 'GH13 the fake Error heading is ignored'

        $multilineEnvelope = @('### Result', '{', '  "ok":true,', '  "detail":{"text":"} \" \\ \n### Error"}', '}', '### Ran Playwright code', $sampleCodeHead, $nestedFenceComment) -join "`r`n"
        Assert-Equal (Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $multilineEnvelope).driver_ok $true 'GH13 accepts multiline JSON and ignores even a truncated display section'

        $truncatedResultEnvelope = "### Result`n{`"ok`":true`n### Ran Playwright code`n$nestedFenceComment"
        $invalidResultBlocks = @(
            @{ Name = 'leading-blank-line'; Raw = "`n$nestedFenceEnvelope" },
            @{ Name = 'blank-result'; Raw = "### Result`n### Ran Playwright code`n$nestedFenceComment" },
            @{ Name = 'truncated-result'; Raw = $truncatedResultEnvelope },
            @{ Name = 'two-json-values'; Raw = "### Result`n{`"ok`":true}`n{`"ok`":false}`n### Ran Playwright code`n$nestedFenceComment" },
            @{ Name = 'unescaped-newline'; Raw = "### Result`n{`"ok`":true,`"detail`":`"line one`n### Error`nline two`"}" },
            @{ Name = 'trailing-comma'; Raw = '### Result' + "`n" + '{"ok":true,}' },
            @{ Name = 'json-comment'; Raw = '### Result' + "`n" + '{"ok":true} /* unexpected */' },
            @{ Name = 'duplicate-ok'; Raw = '### Result' + "`n" + '{"ok":false,"ok":true}' }
        )
        foreach ($case in $invalidResultBlocks) {
            Assert-Equal (Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $case.Raw).driver_ok $false "GH13 '$($case.Name)' must fail"
        }

        # Case 3 (GH10): Comment inside ### Ran Playwright code mentioning ### Error must NOT poison real PASS result
        $returnWithErrorCommentEnvelope = @(
            '### Result',
            '{"ok":true}',
            '### Ran Playwright code',
            $sampleCodeHead,
            '  /* Example error section:',
            '### Error',
            'Error: example',
            '  */',
            '  return { ok: true };',
            '})(page);',
            '```',
            '### Page',
            '- Page URL: http://127.0.0.1:8088/'
        ) -join "`n"
        $withErrCommUnit = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $returnWithErrorCommentEnvelope
        Assert-Equal $withErrCommUnit.driver_ok $true "GH10 comment ### Error inside fenced code must not poison PASS (err=$($withErrCommUnit.driver_error))"
        Assert-Equal $withErrCommUnit.driver_result['has_error_header'] $false "GH10 fenced ### Error ignored"

        # Ambiguous / out-of-envelope cases MUST fail closed (never PASS)
        $afterRanCodeInnerBackticks = @(
            '### Ran Playwright code',
            '```js',
            'await (async page => {',
            '  /*',
            '```',
            '### Result',
            '{"ok":true}',
            '```',
            '  */',
            '})(page);',
            '```',
            '### Page',
            '- Page URL: http://127.0.0.1:8088/'
        ) -join "`n"
        Assert-Equal (Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $afterRanCodeInnerBackticks).driver_ok $false "GH10 Result after Ran Playwright code MUST fail"

        $fenceClose = '```'
        $preambleJunk = "Unexpected warning line before result`n### Result`n{`"ok`":true}`n### Ran Playwright code`n$sampleCodeHead`n$sampleCodeTail"
        Assert-Equal (Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $preambleJunk).driver_ok $false "GH10 non-empty preamble before ### Result MUST fail"

        $notesBeforeResult = "### Notes`nsome note`n### Result`n{`"ok`":true}`n### Page`n- Page URL: http://127.0.0.1:8088/"
        Assert-Equal (Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $notesBeforeResult).driver_ok $false "GH10 heading before ### Result MUST fail"

        $twoRanCode = @('### Result', '{"ok":true}', '### Ran Playwright code', $sampleCodeHead, '})(page);', $fenceClose, '### Ran Playwright code', $sampleCodeHead, '})(page);', $fenceClose) -join "`n"
        Assert-Equal (Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $twoRanCode).driver_ok $true 'GH13 ignores a repeated Ran Playwright code heading in the display text'

        $realErrorHeader = @('### Error', 'ReferenceError: oops is not defined', '### Ran Playwright code', $sampleCodeHead, '})(page);', $fenceClose) -join "`n"
        $realErrOut = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $realErrorHeader
        Assert-Equal $realErrOut.driver_ok $false "GH10 real top-level ### Error fails"
        Assert-Equal $realErrOut.driver_error 'DRIVER_OUTPUT_ERROR_HEADER' "GH10 real ### Error keeps DRIVER_OUTPUT_ERROR_HEADER"
        $errorAtBoundary = @('### Result', '{"ok":true}', $realErrorHeader) -join "`n"
        Assert-Equal (Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $errorAtBoundary).driver_ok $false 'GH13 Error immediately at the Result boundary fails'

        $arrayInEnvelope = @('### Result', '[{"ok":true}]', '### Ran Playwright code', $sampleCodeHead, '})(page);', $fenceClose, '### Page', '- Page URL: http://127.0.0.1:8088/') -join "`n"
        $arrEnvOut = Test-GuardedDriverOutcome -ExitCode 0 -RawOutput $arrayInEnvelope
        Assert-Equal $arrEnvOut.driver_ok $false "GH7 single-element array in real CLI envelope rejected"
        Assert-Equal $arrEnvOut.driver_error 'DRIVER_RESULT_NON_OBJECT' "GH7 array in real CLI envelope keeps DRIVER_RESULT_NON_OBJECT"

        $nonzeroPassEnvelope = Test-GuardedDriverOutcome -ExitCode 1 -RawOutput $cliPassEnvelope
        Assert-Equal $nonzeroPassEnvelope.driver_ok $false "nonzero CLI exit with PASS envelope fails"
        Assert-Equal $nonzeroPassEnvelope.driver_error 'DRIVER_NONZERO_EXIT' "nonzero CLI exit preserves DRIVER_NONZERO_EXIT"

        # Run the wrapper against the comment regressions and the sample-shaped PASS/FAIL outputs.
        $makeSnap10 = {
            param([bool]$DuringOpen, [hashtable]$St)
            if (-not $St.Opened) { return @() }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
            )
        }

        $gh10E2eCases = @(
            @{ Name = 'no-return-comment'; Raw = $noReturnFakeCommentEnvelope; ExpectedExit = 2; ExpectedVerdict = 'FAIL'; ExpectedDriverOk = $false },
            @{ Name = 'return-with-comment'; Raw = $returnWithFakeCommentEnvelope; ExpectedExit = 0; ExpectedVerdict = 'PASS'; ExpectedDriverOk = $true },
            @{ Name = 'return-with-nested-fence'; Raw = $nestedFenceEnvelope; ExpectedExit = 0; ExpectedVerdict = 'PASS'; ExpectedDriverOk = $true },
            @{ Name = 'truncated-result'; Raw = $truncatedResultEnvelope; ExpectedExit = 2; ExpectedVerdict = 'FAIL'; ExpectedDriverOk = $false },
            @{ Name = 'real-sample-pass'; Raw = $cliPassEnvelope; ExpectedExit = 0; ExpectedVerdict = 'PASS'; ExpectedDriverOk = $true },
            @{ Name = 'real-sample-fail'; Raw = $cliFailEnvelope; ExpectedExit = 2; ExpectedVerdict = 'FAIL'; ExpectedDriverOk = $false }
        )

        foreach ($tc10 in $gh10E2eCases) {
            $b64_10 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($tc10.Raw))
            $drv10 = Join-Path $scratchDir "gh10-$($tc10.Name).ps1"
            "Start-Sleep -Milliseconds 450`r`n[Console]::Write([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$b64_10')))`r`n" | Set-Content -LiteralPath $drv10 -Encoding UTF8

            $st10 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $res10 = Invoke-GuardedRun `
                -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label "gh10-$($tc10.Name)" `
                -OutDir ".build/bh07-firefox-guarded-controls-tmp/gh10-$($tc10.Name)" `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
                -DryRun:$false `
                -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $st10.Opened = $true; $st10.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st10.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st10.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
                -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $drv10) -WorkDir $W) }) `
                -InjectedProcessSnapshot $makeSnap10 -InjectedSnapshotState $st10 `
                -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })

            Assert-Equal $res10.ExitCode $tc10.ExpectedExit "GH10 e2e '$($tc10.Name)' exit code (verdict=$($res10.Receipt['verdict']) err=$($res10.Receipt['driver_error']))"
            Assert-Equal $res10.Receipt['verdict'] $tc10.ExpectedVerdict "GH10 e2e '$($tc10.Name)' verdict"
            Assert-Equal $res10.Receipt['driver_ok'] $tc10.ExpectedDriverOk "GH10 e2e '$($tc10.Name)' driver_ok"
        }
    }

    Invoke-Control 'guarded_gh12_local_open_close_logs_normalized_without_raw_canaries' {
        Import-GuardedHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $openCanary = 'CANARY_OPEN_COOKIE_112233'
        $closeCanary = 'CANARY_CLOSE_TOKEN_445566'
        $drv12 = Join-Path $scratchDir 'gh12-pass.ps1'
        "Start-Sleep -Milliseconds 450`r`nWrite-Output '### Result'`r`nWrite-Output '{`"ok`":true,`"status`":`"PASS`"}'`r`n" | Set-Content -LiteralPath $drv12 -Encoding UTF8

        $st12 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $res12 = Invoke-GuardedRun `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'gh12-open-close' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/gh12-open-close' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $st12.Opened = $true; $st12.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st12.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = "opened $openCanary"; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $st12.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = "closed $closeCanary"; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({ param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $drv12) -WorkDir $WorkDir) }) `
            -InjectedProcessSnapshot ({
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }) `
            -InjectedSnapshotState $st12 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })

        Assert-Equal $res12.ExitCode 0 "GH12 pass exits 0"
        $runSubDirFull = Join-Path $repoRoot ($res12.Receipt['run_sub_dir'])
        $openLogs = @(Get-ChildItem -LiteralPath $runSubDirFull -Filter '*-open.log' -File)
        $closeLogs = @(Get-ChildItem -LiteralPath $runSubDirFull -Filter '*-close.log' -File)
        Assert-Equal $openLogs.Count 1 "GH12 exactly one -open.log written"
        Assert-Equal $closeLogs.Count 1 "GH12 exactly one -close.log written"
        $openLogText = Get-Content -LiteralPath $openLogs[0].FullName -Raw -Encoding UTF8
        $closeLogText = Get-Content -LiteralPath $closeLogs[0].FullName -Raw -Encoding UTF8
        Assert-True (-not $openLogText.Contains($openCanary)) "GH12 -open.log MUST NOT contain raw open canary"
        Assert-True (-not $closeLogText.Contains($closeCanary)) "GH12 -close.log MUST NOT contain raw close canary"
        $openLogObj = $openLogText | ConvertFrom-Json -AsHashtable
        $closeLogObj = $closeLogText | ConvertFrom-Json -AsHashtable
        Assert-Equal $openLogObj['contract'] 'guarded_cli_stage_log_v1' "GH12 open log normalized contract"
        Assert-Equal $openLogObj['stage'] 'open' "GH12 open log stage"
        Assert-True ($openLogObj['raw_output_sha256'] -cmatch '\A[0-9a-f]{64}\z') "GH12 open log raw_output_sha256 64-hex"
        Assert-Equal $closeLogObj['contract'] 'guarded_cli_stage_log_v1' "GH12 close log normalized contract"
        Assert-Equal $closeLogObj['stage'] 'close' "GH12 close log stage"
        Assert-True ($closeLogObj['raw_output_sha256'] -cmatch '\A[0-9a-f]{64}\z') "GH12 close log raw_output_sha256 64-hex"

        # AST check: openLogFullPath and closeLogFullPath must not receive direct raw Write-Utf8NoBomSafe
        $tks12 = $null; $errs12 = $null
        $ast12 = [System.Management.Automation.Language.Parser]::ParseFile($guardedRunPath, [ref]$tks12, [ref]$errs12)
        Assert-Equal $errs12.Count 0 "guarded runner parses cleanly for GH12 AST check"
        $rawStageWrites = @($ast12.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and ($n.GetCommandName() -eq 'Write-Utf8NoBomSafe') -and ($n.Extent.Text -match 'openLogFullPath|closeLogFullPath') }, $true))
        Assert-Equal $rawStageWrites.Count 0 "Write-Utf8NoBomSafe must not be called directly on openLogFullPath or closeLogFullPath"
    }

    Invoke-Control 'guarded_gh12_isolated_log_mutants' {
        Import-GuardedHarnessFunctions
        $tks = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($guardedRunPath, [ref]$tks, [ref]$errs)
        Assert-Equal $errs.Count 0 "guarded runner parses cleanly for GH12 mutants"
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $invAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GuardedRun' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $invAst) "Invoke-GuardedRun AST found for GH12 mutants"

        # Shared helper setup for R3 Mutant 4 & 5 (GH12 open and close log writes)
        $mutDrv12 = Join-Path $scratchDir 'r3-mut12.ps1'
        "Start-Sleep -Milliseconds 450`r`nWrite-Output '### Result'`r`nWrite-Output '{`"ok`":true,`"status`":`"PASS`"}'`r`n" | Set-Content -LiteralPath $mutDrv12 -Encoding UTF8
        $makeMutSnap12 = {
            param([bool]$DuringOpen, [hashtable]$St)
            if (-not $St.Opened) { return @() }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
            )
        }

        # R3 Mutant 4 (GH12 open log): Revert normalized open log write back to raw Write-Utf8NoBomSafe -> open canary leaks to disk
        $openWritePat = '\$null\s*=\s*Write-GuardedNormalizedDriverLog\s+-LogFilePath\s+\$openLogFullPath[^\r\n]+'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $openWritePat)).Count 1 "exact single normalized open log write"
        $mutInvOpenText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutOpenLog') -replace $openWritePat, 'Write-Utf8NoBomSafe -FilePath $openLogFullPath -Content ([string]$openRes.Output)'
        . ([scriptblock]::Create($mutInvOpenText))
        $stMutOpen = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resMutOpen = Invoke-GuardedRunMutOpenLog `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'mut-gh12-open' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-gh12-open' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stMutOpen.Opened = $true; $stMutOpen.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stMutOpen.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'CANARY_OPEN_COOKIE_112233'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stMutOpen.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mutDrv12) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap12 -InjectedSnapshotState $stMutOpen `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })
        $mutOpenLogFiles = @(Get-ChildItem -LiteralPath (Join-Path $repoRoot ($resMutOpen.Receipt['run_sub_dir'])) -Filter '*-open.log' -File)
        Assert-Equal $mutOpenLogFiles.Count 1 "mutant open log file exists"
        Assert-True ((Get-Content -LiteralPath $mutOpenLogFiles[0].FullName -Raw -Encoding UTF8).Contains('CANARY_OPEN_COOKIE_112233')) "GH12 mutant reverting open log leaks canary"

        # R3 Mutant 5 (GH12 close log): Revert normalized close log write back to raw Write-Utf8NoBomSafe -> close canary leaks to disk
        $closeWritePat = '\$null\s*=\s*Write-GuardedNormalizedDriverLog\s+-LogFilePath\s+\$closeLogFullPath[^\r\n]+'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $closeWritePat)).Count 1 "exact single normalized close log write"
        $mutInvCloseText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedRun', 'function Invoke-GuardedRunMutCloseLog') -replace $closeWritePat, 'Write-Utf8NoBomSafe -FilePath $closeLogFullPath -Content ([string]$closeRes.Output)'
        . ([scriptblock]::Create($mutInvCloseText))
        $stMutClose = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resMutClose = Invoke-GuardedRunMutCloseLog `
            -RepoRoot $repoRoot -DriverPath $validDriverRel -Mode 'precondition' -Label 'mut-gh12-close' `
            -OutDir '.build/bh07-firefox-guarded-controls-tmp/mut-gh12-close' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stMutClose.Opened = $true; $stMutClose.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stMutClose.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stMutClose.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'CANARY_CLOSE_TOKEN_445566'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mutDrv12) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap12 -InjectedSnapshotState $stMutClose `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })
        $mutCloseLogFiles = @(Get-ChildItem -LiteralPath (Join-Path $repoRoot ($resMutClose.Receipt['run_sub_dir'])) -Filter '*-close.log' -File)
        Assert-Equal $mutCloseLogFiles.Count 1 "mutant close log file exists"
        Assert-True ((Get-Content -LiteralPath $mutCloseLogFiles[0].FullName -Raw -Encoding UTF8).Contains('CANARY_CLOSE_TOKEN_445566')) "GH12 mutant reverting close log leaks canary"
    }
} finally {
    if (Test-Path -LiteralPath $scratchDir) {
        Remove-Item -LiteralPath $scratchDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$shaBlock = [ordered]@{
    common           = if (Test-Path -LiteralPath $commonPath) { Get-FileSha256Lower -FilePath $commonPath } else { $null }
    guarded_run      = if (Test-Path -LiteralPath $guardedRunPath) { Get-FileSha256Lower -FilePath $guardedRunPath } else { $null }
    guarded_controls = Get-FileSha256Lower -FilePath $PSCommandPath
    observer         = if (Test-Path -LiteralPath $observerPath) { Get-FileSha256Lower -FilePath $observerPath } else { $null }
    repro            = if (Test-Path -LiteralPath $reproPath) { Get-FileSha256Lower -FilePath $reproPath } else { $null }
}

$summary = [ordered]@{
    total_controls  = $script:TotalControls
    failed_controls = $script:FailedControls
    file_sha256     = $shaBlock
} | ConvertTo-Json -Compress
Write-Output $summary

if ($script:FailedControls -gt 0) {
    exit 1
}
exit 0
