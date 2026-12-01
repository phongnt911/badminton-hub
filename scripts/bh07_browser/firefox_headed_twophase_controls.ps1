$ErrorActionPreference = 'Stop'

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$observerPath = Join-Path $PSScriptRoot 'firefox_native_window_observer.ps1'
$scenarioTemplatePath = Join-Path $PSScriptRoot 'web_lifecycle_scenario.js'
$fixtureScriptPath = Join-Path $repoRoot 'docs\reviews\bh07\web_lifecycle_copy_20261113_evidence\lifecycle_fixture.py'
$commonPath = Join-Path $PSScriptRoot 'firefox_headed_common.ps1'
$reproPath = Join-Path $PSScriptRoot 'firefox_native_repro.ps1'
$guardedRunPath = Join-Path $PSScriptRoot 'firefox_headed_guarded_run.ps1'
$guardedControlsPath = Join-Path $PSScriptRoot 'firefox_headed_guarded_controls.ps1'
$twophasePath = Join-Path $PSScriptRoot 'firefox_headed_guarded_twophase.ps1'
$handoffPath = Join-Path $repoRoot 'docs\reviews\bh07\firefox_headed_twophase_handoff_20261201.md'

$runToken = [guid]::NewGuid().ToString('N').Substring(0, 12)
$scratchDir = Join-Path $repoRoot ".build\bh07-firefox-twophase-controls-$runToken"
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

function Get-StringSha256Lower {
    param([string]$Text)
    $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes($Text)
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

function Import-TwoPhaseHarnessFunctions {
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
        'New-GuardedNormalizedDriverResult', 'New-GuardedAbortedDriverOutcome', 'Write-GuardedNormalizedDriverLog',
        'Test-GuardedDriverOutcome'
    )
    Import-ScriptFunctionsFromAst -ScriptPath $twophasePath -FunctionNames @(
        'Test-FixtureLabel', 'Initialize-SingleLinkCheckType', 'Get-WindowsFileLinkCount',
        'Assert-FileSafeSingleLink', 'Write-HandoffFileExclusiveNoAlias', 'Replace-SafeExistingHandoffFile',
        'Resolve-GuardedNonReparseLeafFile', 'Test-BuildHandoffTargetSafe', 'Test-ExactInt',
        'Test-PositiveFiniteNumber', 'Test-Phase1PreparePayload', 'Test-Phase2RetryPayload',
        'Read-VerifiedRetryDriverBuffer', 'New-CompositePhase2DriverText',
        'Get-EmbeddedRetryBytesFromCompositeText', 'Assert-CompositePhase2DriverBeforeRun',
        'Test-GuardedGateOutcome', 'Write-GuardedNormalizedGateLog', 'Invoke-GateProcessWithDeadline',
        'Invoke-GuardedDbGate', 'Invoke-GuardedRunCodeStage', 'New-UnrunPhaseReceipt',
        'New-UnrunGateReceipt', 'Invoke-GuardedTwoPhaseRun'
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
        ok                           = $Ok
        error                        = if ($Ok) { $null } else { 'INCOMPLETE_WIN32_SNAPSHOT' }
        data_complete                = $DataComplete
        incomplete_reasons           = if ($DataComplete) { @() } else { @('DWM_ATTR_ERROR') }
        snapshot_stable              = $SnapshotStable
        enum_capped                  = $EnumCapped
        stage                        = $StageName
        input_desktop_accessible     = $InputDesktopAccessible
        input_desktop_status         = if ($null -eq $InputDesktopAccessible) { 'unknown' } elseif ($InputDesktopAccessible) { 'accessible' } else { 'inaccessible_or_locked' }
        screen_locked_suspected      = $ScreenLockedSuspected
        monitor_count                = 1
        foreground_is_null           = $ForegroundIsNull
        foreground_in_target_tree    = $ForegroundInTargetTree
        hwnd_count                   = $HwndCount
        visible_hwnd_count           = $EffectivelyShownCount
        ws_visible_hwnd_count        = $WsVisibleCount
        effectively_shown_hwnd_count = $EffectivelyShownCount
        windows_returned             = 1
        windows_truncated            = $false
        windows                      = @(@{ hwnd = '0x00001001'; pid = $Pids[0]; ws_visible = ($WsVisibleCount -gt 0); effectively_shown = ($EffectivelyShownCount -gt 0); iconic = $AnyIconic; dwm_cloaked = $AnyCloaked; occluding_window_count = if ($AnyOccluder) { 1 } else { 0 } })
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

function New-MockTwoPhaseWorkspace {
    param(
        [string]$Name,
        [string]$FixtureLabel = 'firefox-r1',
        [string]$SessionId = '11111111-2222-4333-8444-555555555555',
        [switch]$OmitPrepareDriver
    )
    $mockRoot = Join-Path $scratchDir $Name
    $obsDir = Join-Path $mockRoot 'scripts\bh07_browser'
    $fixDir = Join-Path $mockRoot 'docs\reviews\bh07\web_lifecycle_copy_20261113_evidence'
    $lcDir = Join-Path $mockRoot '.build\web-lifecycle-20261113'
    New-Item -ItemType Directory -Force -Path $obsDir, $fixDir, $lcDir | Out-Null
    Copy-Item -LiteralPath $observerPath -Destination (Join-Path $obsDir 'firefox_native_window_observer.ps1') -Force
    Copy-Item -LiteralPath $scenarioTemplatePath -Destination (Join-Path $obsDir 'web_lifecycle_scenario.js') -Force
    '# mock fixture script' | Set-Content -LiteralPath (Join-Path $fixDir 'lifecycle_fixture.py') -Encoding UTF8
    $ownObj = [ordered]@{ session = $SessionId; marker = '22222222-3333-4444-8555-666666666666'; created = $true; preflight_collision_count = 0 }
    [System.IO.File]::WriteAllText((Join-Path $lcDir "$FixtureLabel-ownership.json"), ($ownObj | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
    if (-not $OmitPrepareDriver) {
        $tpl = [System.IO.File]::ReadAllText($scenarioTemplatePath, [System.Text.UTF8Encoding]::new($false))
        $prep = $tpl.Replace("const SESSION_ID = '__BH07_SESSION_ID__';", "const SESSION_ID = '$SessionId';")
        [System.IO.File]::WriteAllText((Join-Path $lcDir "$FixtureLabel-prepare.js"), $prep, [System.Text.UTF8Encoding]::new($false))
    }
    return [pscustomobject]@{
        Root          = $mockRoot
        LifecycleDir  = $lcDir
        TemplatePath  = (Join-Path $obsDir 'web_lifecycle_scenario.js')
        OwnershipJson = (Join-Path $lcDir "$FixtureLabel-ownership.json")
        PrepareJs     = (Join-Path $lcDir "$FixtureLabel-prepare.js")
        PrepareLog    = (Join-Path $lcDir "$FixtureLabel-prepare.log")
        OfflineDbJson = (Join-Path $lcDir "$FixtureLabel-offline-db.json")
        RetryJs       = (Join-Path $lcDir "$FixtureLabel-retry.js")
        RetryLog      = (Join-Path $lcDir "$FixtureLabel-retry.log")
        CompletedDbJson = (Join-Path $lcDir "$FixtureLabel-completed-db.json")
    }
}

function Write-MockGateOutputsInWorkDir {
    param(
        [string]$Action,
        [string]$WorkDir,
        [string]$FixtureLabel = 'firefox-r1',
        [string]$TemplatePath = $scenarioTemplatePath,
        [switch]$SkipRetryJs,
        [switch]$WriteDbJsonAndOwnership
    )
    $lcDir = Join-Path $WorkDir '.build\web-lifecycle-20261113'
    $prepPath = Join-Path $lcDir "$FixtureLabel-prepare.log"
    $prepRaw = [System.IO.File]::ReadAllText($prepPath, [System.Text.UTF8Encoding]::new($false))
    $prepObj = $prepRaw.Trim() | ConvertFrom-Json -AsHashtable
    $p = $prepObj['FIRST_COMPLETE_PAYLOAD']
    $sid = [string]$p['p_session_id']
    $rid = [string]$p['p_request_id']

    if ($Action -ceq 'offline') {
        if (-not $SkipRetryJs) {
            $orderedPayload = [ordered]@{
                p_session_id       = $sid
                p_expected_version = [int64]$p['p_expected_version']
                p_request_id       = $rid
            }
            $compactPayload = $orderedPayload | ConvertTo-Json -Depth 4 -Compress
            $src = [System.IO.File]::ReadAllText($TemplatePath, [System.Text.UTF8Encoding]::new($false))
            $src = $src.Replace("const SESSION_ID = '__BH07_SESSION_ID__';", "const SESSION_ID = '$sid';")
            $src = $src.Replace("const PHASE = 'prepare_offline';", "const PHASE = 'retry_online';")
            $src = $src.Replace('const FIRST_COMPLETE_PAYLOAD = null;', "const FIRST_COMPLETE_PAYLOAD = $compactPayload;")
            [System.IO.File]::WriteAllText((Join-Path $lcDir "$FixtureLabel-retry.js"), $src, [System.Text.UTF8Encoding]::new($false))
        }
        if ($WriteDbJsonAndOwnership) {
            $ownPath = Join-Path $lcDir "$FixtureLabel-ownership.json"
            if (Test-Path -LiteralPath $ownPath) {
                $ownObj = ([System.IO.File]::ReadAllText($ownPath, [System.Text.UTF8Encoding]::new($false))) | ConvertFrom-Json -AsHashtable
                $ownObj['complete_request_id'] = $rid
                [System.IO.File]::WriteAllText($ownPath, ($ownObj | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
            }
            $offObj = [ordered]@{ lifecycle = 'in_progress'; version = 2; stage = 'offline' }
            [System.IO.File]::WriteAllText((Join-Path $lcDir "$FixtureLabel-offline-db.json"), ($offObj | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
        }
    } elseif ($Action -ceq 'completed' -and $WriteDbJsonAndOwnership) {
        $compObj = [ordered]@{ lifecycle = 'completed'; version = 3; stage = 'completed' }
        [System.IO.File]::WriteAllText((Join-Path $lcDir "$FixtureLabel-completed-db.json"), ($compObj | ConvertTo-Json -Depth 4), [System.Text.UTF8Encoding]::new($false))
    }
}

function New-GateJsonString {
    param(
        [string]$FixtureLabel = 'firefox-r1',
        [string]$Stage = 'offline',
        [hashtable]$Overrides = @{},
        [string[]]$RemoveKeys = @()
    )
    $n = if ($Stage -ceq 'completed') { 1 } else { 0 }
    $obj = [ordered]@{
        label                    = $FixtureLabel
        stage                    = $Stage
        db_gate                  = 'PASS'
        lifecycle                = if ($Stage -ceq 'completed') { 'completed' } else { 'in_progress' }
        version                  = if ($Stage -ceq 'completed') { 3 } else { 2 }
        billing_input_version    = 3
        players_present          = 2
        revision_count           = 1
        charge_count             = 2
        charge_total             = 200000
        completed_audits         = $n
        complete_operations      = $n
        exact_request_operations = $n
        exact_request_audits     = $n
        charges                  = @(100000, 100000)
        payments                 = 0
        billing_current          = $true
    }
    foreach ($k in $Overrides.Keys) {
        $obj[$k] = $Overrides[$k]
    }
    foreach ($rk in $RemoveKeys) {
        if ($obj.Contains($rk)) {
            $obj.Remove($rk)
        }
    }
    return ($obj | ConvertTo-Json -Compress)
}

try {
    Invoke-Control 'twophase_cli_params_fixture_label_mode_and_path_guards' {
        $cliWs = Join-Path $scratchDir 'cli-isolated-repo'
        $cliScriptsDir = Join-Path $cliWs 'scripts\bh07_browser'
        $cliFixDir = Join-Path $cliWs 'docs\reviews\bh07\web_lifecycle_copy_20261113_evidence'
        $cliLcDir = Join-Path $cliWs '.build\web-lifecycle-20261113'
        New-Item -ItemType Directory -Force -Path $cliScriptsDir, $cliFixDir, $cliLcDir | Out-Null
        Copy-Item -LiteralPath $commonPath -Destination (Join-Path $cliScriptsDir 'firefox_headed_common.ps1') -Force
        Copy-Item -LiteralPath $guardedRunPath -Destination (Join-Path $cliScriptsDir 'firefox_headed_guarded_run.ps1') -Force
        Copy-Item -LiteralPath $twophasePath -Destination (Join-Path $cliScriptsDir 'firefox_headed_guarded_twophase.ps1') -Force
        Copy-Item -LiteralPath $observerPath -Destination (Join-Path $cliScriptsDir 'firefox_native_window_observer.ps1') -Force
        Copy-Item -LiteralPath $scenarioTemplatePath -Destination (Join-Path $cliScriptsDir 'web_lifecycle_scenario.js') -Force
        Copy-Item -LiteralPath $fixtureScriptPath -Destination (Join-Path $cliFixDir 'lifecycle_fixture.py') -Force
        $cliTwophasePath = Join-Path $cliScriptsDir 'firefox_headed_guarded_twophase.ps1'

        $tplSrc = [System.IO.File]::ReadAllText($scenarioTemplatePath, [System.Text.UTF8Encoding]::new($false))
        $cliPrep = $tplSrc.Replace("const SESSION_ID = '__BH07_SESSION_ID__';", "const SESSION_ID = '11111111-2222-4333-8444-555555555555';")
        [System.IO.File]::WriteAllText((Join-Path $cliLcDir 'firefox-r3-prepare.js'), $cliPrep, [System.Text.UTF8Encoding]::new($false))

        $okDry = Invoke-PwshScript -ScriptPath $cliTwophasePath -Arguments @('-FixtureLabel', 'firefox-r3', '-Mode', 'precondition', '-Label', 'ff2p-dry', '-DryRun') -WorkingDirectory $cliWs
        Assert-Equal $okDry.ExitCode 0 "valid DryRun exits 0 (stdout=$($okDry.StdOut))"
        Assert-Equal $okDry.StdErr '' "valid DryRun no stderr"
        $plan = $okDry.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $plan['ok'] $true "DryRun ok=true"
        Assert-Equal $plan['dry_run'] $true "DryRun dry_run=true"
        Assert-Equal $plan['fixture_label'] 'firefox-r3' "DryRun fixture_label"
        Assert-Equal $plan['phase1_driver_path'] '.build/web-lifecycle-20261113/firefox-r3-prepare.js' "DryRun phase1_driver_path"
        Assert-True ($plan['phase2_composite_driver_path'] -like '*phase2-composite.js') "DryRun plans composite phase2 driver inside run_sub_dir"
        Assert-True ($plan['gate_work_dir'] -like '*gate-ws') "DryRun plans isolated gate_work_dir inside run_sub_dir"
        Assert-Equal ($plan['offline_gate_argv'] -join ' ') 'python -I docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py offline firefox-r3' "DryRun offline gate argv exact"
        Assert-Equal ($plan['completed_gate_argv'] -join ' ') 'python -I docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py completed firefox-r3' "DryRun completed gate argv exact"
        Assert-Equal $plan['phase1_run_code_argv'][2] 'playwright-cli' "DryRun playwright-cli"
        Assert-Equal $plan['phase1_run_code_argv'][3] $plan['phase2_run_code_argv'][3] "DryRun shares same -s=session across both phases"

        $badCliCases = @(
            @{ Argv = @('-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_MISSING_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', '', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_MISSING_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', 'edge', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', 'edge-r1', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', 'edge-r2', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', 'Firefox', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', 'firefox-r4', '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', "firefox-r1`n", '-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_FIXTURE_LABEL' },
            @{ Argv = @('-FixtureLabel', 'firefox-r3', '-DryRun'); Expected = 'GUARD_MISSING_MODE' },
            @{ Argv = @('-FixtureLabel', 'firefox-r3', '-Mode', 'Precondition', '-DryRun'); Expected = 'GUARD_INVALID_MODE' },
            @{ Argv = @('-FixtureLabel', 'firefox-r3', '-Mode', 'PREF_OFF', '-DryRun'); Expected = 'GUARD_INVALID_MODE' },
            @{ Argv = @('-FixtureLabel', 'firefox-r3', '-Mode', 'precondition', '-Label', 'BAD_UPPER', '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-FixtureLabel', 'firefox-r3', '-Mode', 'precondition', '-OutDir', 'docs/reviews/bh07', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-FixtureLabel', 'firefox-r3', '-Mode', 'precondition', '-GateTimeoutSeconds', '4', '-DryRun'); Expected = 'GUARD_INVALID_GATE_TIMEOUT' },
            @{ Argv = @('-FixtureLabel', 'firefox-r3', '-Mode', 'precondition', '-GateTimeoutSeconds', '121', '-DryRun'); Expected = 'GUARD_INVALID_GATE_TIMEOUT' },
            @{ Argv = @('-FixtureLabel', 'firefox-r3', '-Mode', 'precondition', '-DriverTimeoutSeconds', '601', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER_TIMEOUT' },
            @{ Argv = @('-FixtureLabel', 'firefox-r3', '-Mode', 'precondition', '-Driver', '.build/x.js', '-DryRun'); Expected = 'GUARD_UNEXPECTED_ARGS' },
            @{ Argv = @('-FixtureLabel', 'firefox-r3', '-Mode', 'precondition', '-UnknownFlag', 'x', '-DryRun'); Expected = 'GUARD_UNEXPECTED_ARGS' }
        )
        foreach ($tc in $badCliCases) {
            $r = Invoke-PwshScript -ScriptPath $twophasePath -Arguments $tc.Argv
            Assert-True ($r.ExitCode -ne 0) "expected nonzero for $($tc.Argv -join ' ')"
            Assert-Equal $r.StdErr '' "expected no raw stderr for $($tc.Argv -join ' ')"
            $j = $r.StdOut | ConvertFrom-Json -AsHashtable
            Assert-Equal $j['ok'] $false "expected ok=false for $($tc.Argv -join ' ')"
            Assert-Equal $j['error'] $tc.Expected "expected $($tc.Expected) for $($tc.Argv -join ' ')"
        }

        Import-TwoPhaseHarnessFunctions
        $wsMissing = New-MockTwoPhaseWorkspace -Name 'ws-missing-prep' -FixtureLabel 'firefox-r1' -OmitPrepareDriver
        $threwMissing = $false
        try {
            $null = Invoke-GuardedTwoPhaseRun `
                -RepoRoot $wsMissing.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'missing-prep' `
                -OutDir '.build/out' -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 `
                -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$true
        } catch {
            $threwMissing = $true
        }
        Assert-True $threwMissing "missing prepare.js must fail closed"

        $wsJunc = New-MockTwoPhaseWorkspace -Name 'ws-junc-prep' -FixtureLabel 'firefox-r1' -OmitPrepareDriver
        Remove-Item -LiteralPath $wsJunc.LifecycleDir -Recurse -Force
        $juncTarget = Join-Path $scratchDir 'junc-target-dir'
        New-Item -ItemType Directory -Force -Path $juncTarget | Out-Null
        "async page => ({ ok: true })`n" | Set-Content -LiteralPath (Join-Path $juncTarget 'firefox-r1-prepare.js') -Encoding UTF8
        try {
            New-Item -ItemType Junction -Path $wsJunc.LifecycleDir -Target $juncTarget | Out-Null
            $threwJunc = $false
            try {
                $null = Invoke-GuardedTwoPhaseRun `
                    -RepoRoot $wsJunc.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'junc-prep' `
                    -OutDir '.build/out' -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 `
                    -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$true
            } catch {
                $threwJunc = $true
            }
            Assert-True $threwJunc "junction web-lifecycle-20261113 dir must fail closed"
        } finally {
            if (Test-Path -LiteralPath $wsJunc.LifecycleDir) { (Get-Item -LiteralPath $wsJunc.LifecycleDir -Force).Delete() }
        }
    }

    Invoke-Control 'twophase_clean_pass_same_session_two_phases_and_gates' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $sid = '11111111-2222-4333-8444-555555555555'
        $rid = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
        $timeOrigin = 1764527890123.5

        $p1Json = (@{
            ok                     = $true
            phase                  = 'prepare_offline'
            session_id             = $sid
            FIRST_COMPLETE_PAYLOAD = [ordered]@{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid }
            document_time_origin   = $timeOrigin
        } | ConvertTo-Json -Depth 5 -Compress)
        $p2Json = (@{
            ok                   = $true
            phase                = 'retry_online'
            session_id           = $sid
            document_time_origin = $timeOrigin
            full_payload_same    = $true
            request_id_same      = $true
            rpc_status           = 200
        } | ConvertTo-Json -Depth 5 -Compress)

        $p1DrvScript = Join-Path $scratchDir 'clean-p1.ps1'
        "Start-Sleep -Milliseconds 450`r`nWrite-Output '### Result'`r`nWrite-Output '$p1Json'`r`n" | Set-Content -LiteralPath $p1DrvScript -Encoding UTF8
        $p2DrvScript = Join-Path $scratchDir 'clean-p2.ps1'
        "Start-Sleep -Milliseconds 450`r`nWrite-Output '### Result'`r`nWrite-Output '$p2Json'`r`n" | Set-Content -LiteralPath $p2DrvScript -Encoding UTF8

        $realShaCheck = ${function:Assert-WrittenFileSha256}
        function Assert-WrittenFileSha256($FilePath, $ExpectedSha256) {
            if ($case -ceq 'post-cli-drift' -and $PhaseTag -ceq 'phase2' -and $runCodeSessions.Count -eq 2 -and $FilePath -like '*-phase2-composite.js') {
                # Model a post-exit digest mismatch without unlocking the actual driver.
                $ExpectedSha256 = '0' * 64
            }
            & $realShaCheck -FilePath $FilePath -ExpectedSha256 $ExpectedSha256
        }
        foreach ($case in @('precondition', 'pref_off', 'post-cli-drift')) {
            $modeCase = if ($case -ceq 'pref_off') { 'pref_off' } else { 'precondition' }
            $ws = New-MockTwoPhaseWorkspace -Name "ws-clean-$case" -FixtureLabel 'firefox-r1' -SessionId $sid
            $state = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $cliCalls = [System.Collections.Generic.List[object]]::new()
            $runCodeSessions = [System.Collections.Generic.List[string]]::new()
            $gateCalls = [System.Collections.Generic.List[object]]::new()
            $obsStages = [System.Collections.Generic.List[string]]::new()
            $compositeAtLaunch = @{}

            $cliRunner = {
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                [void]$cliCalls.Add([pscustomobject]@{ Action = $Action; WorkDir = $WorkDir; Session = $SessionName; ArgList = $ArgList })
                if ($Action -eq 'open') {
                    $state.Opened = $true; $state.SpawnedAtUtc = [datetime]::UtcNow
                    & $Tracker 999 $state.SpawnedAtUtc
                    return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true }
                }
                if ($Action -eq 'close') {
                    $state.Opened = $false
                    return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true }
                }
            }
            $startRunCode = {
                param($ArgList, $WorkDir)
                $sessArg = ($ArgList | Where-Object { $_ -like '-s=*' } | Select-Object -First 1)
                $fnArg = ($ArgList | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                [void]$runCodeSessions.Add("$sessArg|$WorkDir|$fnArg")
                if ($fnArg -like '*-prepare.js') {
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1DrvScript) -WorkDir $WorkDir)
                }
                if ($fnArg -like '*-phase2-composite.js') {
                    $path = Join-Path $WorkDir $fnArg.Substring('--filename='.Length)
                    $compositeAtLaunch.ReadOnly = (Get-Item -LiteralPath $path).IsReadOnly
                    $compositeAtLaunch.Sha = Get-FileSha256Lower -FilePath $path
                    try {
                        # Read-only alone permits this open. A live reader without exclusive sharing does not.
                        [System.IO.File]::Open($path, 'Open', 'Read', 'None').Dispose()
                        $compositeAtLaunch.Pinned = $false
                    } catch [System.IO.IOException] {
                        $compositeAtLaunch.Pinned = $true
                    }
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p2DrvScript) -WorkDir $WorkDir)
                }
                throw "Unexpected run-code driver arg: $fnArg"
            }
            $snapFn = {
                param([bool]$DuringOpen, [hashtable]$St)
                if (-not $St.Opened) { return @() }
                return @(
                    [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc },
                    [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }
                )
            }
            $obsFn = {
                param($StName, $Pids, $MaxW, $Timeout, $PhaseTag)
                [void]$obsStages.Add("$PhaseTag`:$StName")
                if ($modeCase -ceq 'pref_off') {
                    return (New-MockObserverSample -StageName $StName -AnyOccluder $true -ForegroundInTargetTree $false)
                }
                return (New-MockObserverSample -StageName $StName)
            }
            $gateFn = {
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $FixLabel)
                [void]$gateCalls.Add([pscustomobject]@{ Action = $Action; WorkDir = $WorkDir })
                Assert-True ($Action -cne 'cleanup') "cleanup action must NEVER be invoked"
                Assert-True ($WorkDir -cne $ws.Root) "gate WorkDir MUST be isolated per invocation, never shared repo root"
                Write-MockGateOutputsInWorkDir -Action $Action -WorkDir $WorkDir -FixtureLabel $FixLabel -TemplatePath $ws.TemplatePath -WriteDbJsonAndOwnership
                return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -FixtureLabel $FixLabel -Stage $Action); TimedOut = $false; CleanupOk = $true }
            }

            $lblCase = 'clean-' + $modeCase.Replace('_', '-')
            Push-Location ([System.IO.Path]::GetTempPath())
            try {
                $res = Invoke-GuardedTwoPhaseRun `
                    -RepoRoot $ws.Root -FixtureLabel 'firefox-r1' -Mode $modeCase -Label $lblCase `
                    -OutDir '.build/bh07-firefox-twophase-out' `
                    -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
                    -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 `
                    -DryRun:$false -InjectedCliRunner $cliRunner -InjectedStartRunCodeProcess $startRunCode `
                    -InjectedProcessSnapshot $snapFn -InjectedSnapshotState $state -InjectedObserverRunner $obsFn -InjectedGateRunner $gateFn
            } finally {
                Pop-Location
            }

            Assert-Equal $compositeAtLaunch.ReadOnly $true "$case phase2 CLI sees a read-only driver"
            Assert-Equal $compositeAtLaunch.Pinned $true "$case phase2 CLI reads while the driver handle is pinned"
            Assert-Equal $compositeAtLaunch.Sha $res.Receipt['handoff']['phase2_composite_driver_sha256'] "$case CLI reads the pinned composite bytes"
            if ($case -ceq 'post-cli-drift') {
                Assert-Equal $res.ExitCode 1 'tp2 post-CLI SHA mismatch fails closed'
                Assert-Equal $res.Receipt['case_error'] 'DRIVER_TAMPERED_MID_RUN' 'tp2 post-CLI SHA mismatch reason'
                Assert-Equal $res.Receipt['phases']['phase2']['run_code_exit'] 0 'tp2 CLI exited successfully before the SHA mismatch'
                Assert-Equal $res.Receipt['phases']['phase2']['driver_log_path'] $null 'tp2 post-CLI mismatch has no parsed driver log'
                Assert-Equal $res.Receipt['gates']['completed']['attempted'] $false 'tp2 post-CLI mismatch skips completed gate'
                Assert-True (-not (Test-Path -LiteralPath $ws.RetryLog)) 'tp2 post-CLI mismatch skips retry handoff'
                continue
            }

            Assert-Equal $res.ExitCode 0 "$modeCase PASS exits 0 (verdict=$($res.Receipt['verdict']) err=$($res.Receipt['case_error']))"
            Assert-Equal $res.Receipt['verdict'] 'PASS' "$modeCase verdict=PASS"
            Assert-Equal $res.Receipt['ok'] $true "$modeCase ok=true"
            Assert-Equal $res.Receipt['planned_same_session'] $true "$modeCase planned_same_session=true"
            Assert-Equal $res.Receipt['both_phases_attempted'] $true "$modeCase both_phases_attempted=true"
            Assert-Equal $res.Receipt['same_session_for_phases'] $true "$modeCase same_session_for_phases=true"
            Assert-Equal (@($cliCalls | ForEach-Object { $_.Action }) -join ',') 'open,close' "$modeCase calls single open and single close"
            Assert-Equal $runCodeSessions.Count 2 "$modeCase runs exactly 2 run-code calls (prepare + composite phase2)"
            $expectedSessPrefix = "-s=$($res.Receipt['session'])|$($ws.Root)|"
            Assert-True ($runCodeSessions[0].StartsWith($expectedSessPrefix) -and $runCodeSessions[0].EndsWith('-prepare.js')) "$modeCase phase1 prepare session"
            Assert-True ($runCodeSessions[1].StartsWith($expectedSessPrefix) -and $runCodeSessions[1].EndsWith('-phase2-composite.js')) "$modeCase phase2 runs composite driver"
            Assert-Equal (@($gateCalls | ForEach-Object { $_.Action }) -join ',') 'offline,completed' "$modeCase runs offline then completed gates (no cleanup)"
            Assert-Equal $gateCalls[0].WorkDir $gateCalls[1].WorkDir "$modeCase both gates use same isolated invocation gate WorkDir"
            Assert-True ($obsStages -contains 'phase1:after_open') "$modeCase checked phase1 precondition"
            Assert-True ($obsStages -contains 'phase2:after_open') "$modeCase checked phase2 precondition"
            Assert-Equal $res.Receipt['phases']['phase1']['verdict'] 'PASS' "$modeCase phase1 PASS"
            Assert-Equal $res.Receipt['phases']['phase2']['verdict'] 'PASS' "$modeCase phase2 PASS"
            Assert-Equal $res.Receipt['gates']['offline']['exit_code'] 0 "$modeCase offline gate exit 0"
            Assert-Equal $res.Receipt['gates']['completed']['exit_code'] 0 "$modeCase completed gate exit 0"
            Assert-Equal $res.Receipt['handoff']['prepare_log_sha256'] (Get-FileSha256Lower -FilePath $ws.PrepareLog) "$modeCase prepare_log_sha256 matches"
            Assert-Equal $res.Receipt['handoff']['retry_log_sha256'] (Get-FileSha256Lower -FilePath $ws.RetryLog) "$modeCase retry_log_sha256 matches"
            Assert-Equal $res.Receipt['handoff']['phase2_template_verified'] $true "$modeCase phase2_template_verified=true"
            Assert-Equal $res.Receipt['handoff']['phase2_driver_sha256_after_gate'] (Get-FileSha256Lower -FilePath $ws.RetryJs) "$modeCase after-gate sha matches"
            Assert-Equal $res.Receipt['handoff']['phase2_driver_sha256_pre_run'] $res.Receipt['handoff']['phase2_driver_sha256_after_gate'] "$modeCase pre-run embedded sha matches after-gate sha"
            Assert-Equal $res.Receipt['handoff']['phase2_composite_driver_sha256'] (Get-FileSha256Lower -FilePath (Join-Path $ws.Root ($res.Receipt['handoff']['phase2_composite_driver_path']))) "$modeCase composite sha matches"
            Assert-Equal $res.Receipt['handoff']['document_time_origin_same'] $true "$modeCase document_time_origin_same=true"
            Assert-True (Test-Path -LiteralPath $ws.OfflineDbJson -PathType Leaf) "$modeCase offline-db.json published safely"
            Assert-True (Test-Path -LiteralPath $ws.CompletedDbJson -PathType Leaf) "$modeCase completed-db.json published safely"
            $ownPublished = ([System.IO.File]::ReadAllText($ws.OwnershipJson, [System.Text.UTF8Encoding]::new($false))) | ConvertFrom-Json -AsHashtable
            Assert-Equal $ownPublished['complete_request_id'] $rid "$modeCase ownership complete_request_id updated safely"

            $prepLines = @(Get-Content -LiteralPath $ws.PrepareLog -Encoding UTF8)
            Assert-Equal $prepLines.Count 1 "$modeCase prepare.log has exact 1 line"
            $retLines = @(Get-Content -LiteralPath $ws.RetryLog -Encoding UTF8)
            Assert-Equal $retLines.Count 1 "$modeCase retry.log has exact 1 line"
            Assert-Equal $res.Receipt['gates']['offline']['stdout_normalized'].Contains('charges') $false "$modeCase normalized gate stdout excludes charges array"
        }
    }

    Invoke-Control 'twophase_phase1_fail_stops_before_handoff_gate_and_phase2' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $p1FailJson = (@{ ok = $false; status = 'FAIL'; error_code = 'ACCOUNT_TAB_CLICK_TIMEOUT' } | ConvertTo-Json -Compress)
        $p1FailScript = Join-Path $scratchDir 'p1-fail.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p1FailJson'`r`n" | Set-Content -LiteralPath $p1FailScript -Encoding UTF8

        $p1PassJson = (@{
            ok = $true
            FIRST_COMPLETE_PAYLOAD = @{ p_session_id = '11111111-2222-4333-8444-555555555555'; p_expected_version = 2; p_request_id = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee' }
            document_time_origin = 1764527890123.5
        } | ConvertTo-Json -Depth 4 -Compress)
        $p1PassScript = Join-Path $scratchDir 'p1-pass-occ.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p1PassJson'`r`n" | Set-Content -LiteralPath $p1PassScript -Encoding UTF8

        $p1TimeoutScript = Join-Path $scratchDir 'p1-timeout.ps1'
        "Start-Sleep -Seconds 15`r`n" | Set-Content -LiteralPath $p1TimeoutScript -Encoding UTF8

        $cases = @(
            @{ Name = 'precond-fail'; DriverScript = $p1PassScript; PreObs = (New-MockObserverSample -StageName 'after_open' -ForegroundInTargetTree $false); DuringObs = (New-MockObserverSample -StageName 'during_probe'); TimeoutSec = 10; ExpectedExit = 3; ExpectedVerdict = 'PRECONDITION_FAILED'; ExpectP1Attempted = $false },
            @{ Name = 'driver-fail'; DriverScript = $p1FailScript; PreObs = (New-MockObserverSample -StageName 'after_open'); DuringObs = (New-MockObserverSample -StageName 'during_probe'); TimeoutSec = 10; ExpectedExit = 2; ExpectedVerdict = 'FAIL'; ExpectP1Attempted = $true },
            @{ Name = 'during-occluded'; DriverScript = $p1PassScript; PreObs = (New-MockObserverSample -StageName 'after_open'); DuringObs = (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true); TimeoutSec = 10; ExpectedExit = 4; ExpectedVerdict = 'RUN_INVALID_OCCLUDED'; ExpectP1Attempted = $true },
            @{ Name = 'driver-timeout'; DriverScript = $p1TimeoutScript; PreObs = (New-MockObserverSample -StageName 'after_open'); DuringObs = (New-MockObserverSample -StageName 'during_probe'); TimeoutSec = 2; ExpectedExit = 1; ExpectedVerdict = 'ERROR'; ExpectP1Attempted = $true }
        )

        foreach ($tc in $cases) {
            $ws = New-MockTwoPhaseWorkspace -Name "ws-p1-$($tc.Name)" -FixtureLabel 'firefox-r1'
            $st = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $cliLog = [System.Collections.Generic.List[string]]::new()
            $runCodeCount = @{ Value = 0 }
            $gateCalled = @{ Value = $false }

            $res = Invoke-GuardedTwoPhaseRun `
                -RepoRoot $ws.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label "p1-$($tc.Name)" `
                -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
                -OpenTimeoutSec 10 -DriverTimeoutSec $tc.TimeoutSec -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    [void]$cliLog.Add($Action)
                    if ($Action -eq 'open') { $st.Opened = $true; $st.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                    if ($Action -eq 'close') { $st.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({
                    param($ArgList, $WorkDir)
                    $runCodeCount.Value++
                    if (-not $tc.ExpectP1Attempted) { throw 'Phase 1 driver must not run on precondition fail' }
                    if ($runCodeCount.Value -gt 1) { throw 'Phase 2 driver must not run when Phase 1 fails' }
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $tc.DriverScript) -WorkDir $WorkDir)
                }) `
                -InjectedProcessSnapshot ({
                    param([bool]$DuringOpen, [hashtable]$S)
                    if (-not $S.Opened) { return @() }
                    return @(
                        [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc },
                        [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }
                    )
                }) `
                -InjectedSnapshotState $st `
                -InjectedObserverRunner ({
                    param($StName)
                    if ($StName -ceq 'after_open') { return $tc.PreObs }
                    if ($StName -ceq 'during_probe') { return $tc.DuringObs }
                    return (New-MockObserverSample -StageName $StName)
                }) `
                -InjectedGateRunner ({
                    $gateCalled.Value = $true
                    throw 'Gate must not be called when Phase 1 fails'
                })

            Assert-Equal $res.ExitCode $tc.ExpectedExit "p1 '$($tc.Name)' exit code"
            Assert-Equal $res.Receipt['verdict'] $tc.ExpectedVerdict "p1 '$($tc.Name)' verdict"
            Assert-Equal $res.Receipt['ok'] $false "p1 '$($tc.Name)' ok=false"
            Assert-Equal $gateCalled.Value $false "p1 '$($tc.Name)' gate never called"
            Assert-Equal $res.Receipt['phases']['phase2']['attempted'] $false "p1 '$($tc.Name)' phase2 not attempted"
            Assert-Equal $res.Receipt['same_session_for_phases'] 'not_measured' "p1 '$($tc.Name)' same_session_for_phases not_measured"
            Assert-True (-not (Test-Path -LiteralPath $ws.PrepareLog)) "p1 '$($tc.Name)' prepare.log NOT written"
            Assert-True (-not (Test-Path -LiteralPath $ws.RetryLog)) "p1 '$($tc.Name)' retry.log NOT written"
            Assert-Equal ($cliLog -join ',') 'open,close' "p1 '$($tc.Name)' always calls close"
            Assert-Equal $res.Receipt['close_exit'] 0 "p1 '$($tc.Name)' close_exit=0"
        }
    }

    Invoke-Control 'twophase_bad_phase1_payload_shape_does_not_write_handoff_or_call_gate' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $sid = '11111111-2222-4333-8444-555555555555'
        $rid = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'

        $badPayloads = @(
            @{ Name = 'missing-payload'; Obj = @{ ok = $true; document_time_origin = 1000.5 } },
            @{ Name = 'extra-payload-key'; Obj = @{ ok = $true; document_time_origin = 1000.5; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid; extra = 'x' } } },
            @{ Name = 'missing-request-id'; Obj = @{ ok = $true; document_time_origin = 1000.5; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2 } } },
            @{ Name = 'bad-session-uuid'; Obj = @{ ok = $true; document_time_origin = 1000.5; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = 'not-a-uuid'; p_expected_version = 2; p_request_id = $rid } } },
            @{ Name = 'string-expected-version'; Obj = @{ ok = $true; document_time_origin = 1000.5; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = '2'; p_request_id = $rid } } },
            @{ Name = 'wrong-expected-version'; Obj = @{ ok = $true; document_time_origin = 1000.5; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 3; p_request_id = $rid } } },
            @{ Name = 'bad-request-uuid'; Obj = @{ ok = $true; document_time_origin = 1000.5; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = 'bad' } } },
            @{ Name = 'missing-time-origin'; Obj = @{ ok = $true; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid } } },
            @{ Name = 'string-time-origin'; Obj = @{ ok = $true; document_time_origin = '1000.5'; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid } } },
            @{ Name = 'bool-time-origin'; Obj = @{ ok = $true; document_time_origin = $true; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid } } },
            @{ Name = 'zero-time-origin'; Obj = @{ ok = $true; document_time_origin = 0; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid } } },
            @{ Name = 'wrong-phase'; Obj = @{ ok = $true; phase = 'retry_online'; document_time_origin = 1000.5; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid } } }
        )

        foreach ($bp in $badPayloads) {
            Assert-Equal (Test-Phase1PreparePayload -ParsedObject $bp.Obj).valid $false "unit check rejects '$($bp.Name)'"
        }

        foreach ($e2eName in @('extra-payload-key', 'string-expected-version', 'zero-time-origin')) {
            $caseObj = ($badPayloads | Where-Object { $_.Name -eq $e2eName } | Select-Object -First 1).Obj
            $jsonLine = $caseObj | ConvertTo-Json -Depth 6 -Compress
            $drv = Join-Path $scratchDir "bad-p1-$e2eName.ps1"
            "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$jsonLine'`r`n" | Set-Content -LiteralPath $drv -Encoding UTF8

            $ws = New-MockTwoPhaseWorkspace -Name "ws-badp1-$e2eName" -FixtureLabel 'firefox-r1'
            $st = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $gateCalled = @{ Value = $false }
            $cliLog = [System.Collections.Generic.List[string]]::new()

            $res = Invoke-GuardedTwoPhaseRun `
                -RepoRoot $ws.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label "badp1-$e2eName" `
                -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
                -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    [void]$cliLog.Add($Action)
                    if ($Action -eq 'open') { $st.Opened = $true; $st.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                    if ($Action -eq 'close') { $st.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({ param($A, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $drv) -WorkDir $W) }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $st `
                -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName) }) `
                -InjectedGateRunner ({ $gateCalled.Value = $true; throw 'Gate must not run on bad payload shape' })

            Assert-Equal $res.ExitCode 2 "bad payload '$e2eName' exits 2"
            Assert-Equal $res.Receipt['verdict'] 'FAIL' "bad payload '$e2eName' verdict FAIL"
            Assert-Equal $res.Receipt['handoff']['prepare_log_written'] $false "bad payload '$e2eName' prepare_log_written=false"
            Assert-True (-not (Test-Path -LiteralPath $ws.PrepareLog)) "bad payload '$e2eName' MUST NOT write prepare.log"
            Assert-Equal $gateCalled.Value $false "bad payload '$e2eName' MUST NOT call gate"
            Assert-Equal $res.Receipt['phases']['phase2']['attempted'] $false "bad payload '$e2eName' phase2 not attempted"
            Assert-Equal ($cliLog -join ',') 'open,close' "bad payload '$e2eName' always calls close"
        }
    }

    Invoke-Control 'twophase_offline_gate_failure_stops_before_phase2' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $p1PassJson = (@{
            ok = $true
            FIRST_COMPLETE_PAYLOAD = @{ p_session_id = '11111111-2222-4333-8444-555555555555'; p_expected_version = 2; p_request_id = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee' }
            document_time_origin = 1764527890123.5
        } | ConvertTo-Json -Depth 4 -Compress)
        $p1PassScript = Join-Path $scratchDir 'offgate-p1.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p1PassJson'`r`n" | Set-Content -LiteralPath $p1PassScript -Encoding UTF8

        $gateCases = @(
            @{ Name = 'nonzero-exit'; GateResult = ([pscustomobject]@{ ExitCode = 1; Output = 'AssertionError'; TimedOut = $false; CleanupOk = $true }); CreateRetryJs = $true; ExpectedExit = 2; ExpectedVerdict = 'FAIL' },
            @{ Name = 'timeout'; GateResult = ([pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true; CleanupOk = $true }); CreateRetryJs = $true; ExpectedExit = 1; ExpectedVerdict = 'ERROR' },
            @{ Name = 'mismatch-json'; GateResult = ([pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage 'offline' -Overrides @{ exact_request_operations = 1 }); TimedOut = $false; CleanupOk = $true }); CreateRetryJs = $true; ExpectedExit = 2; ExpectedVerdict = 'FAIL' },
            @{ Name = 'missing-retry-js'; GateResult = ([pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage 'offline'); TimedOut = $false; CleanupOk = $true }); CreateRetryJs = $false; ExpectedExit = 1; ExpectedVerdict = 'ERROR' }
        )

        foreach ($gc in $gateCases) {
            $ws = New-MockTwoPhaseWorkspace -Name "ws-offgate-$($gc.Name)" -FixtureLabel 'firefox-r1'
            $st = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $runCodeCount = @{ Value = 0 }
            $cliLog = [System.Collections.Generic.List[string]]::new()

            $res = Invoke-GuardedTwoPhaseRun `
                -RepoRoot $ws.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label "offgate-$($gc.Name)" `
                -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
                -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    [void]$cliLog.Add($Action)
                    if ($Action -eq 'open') { $st.Opened = $true; $st.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                    if ($Action -eq 'close') { $st.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({
                    param($A, $W)
                    $runCodeCount.Value++
                    if ($runCodeCount.Value -gt 1) { throw 'Phase 2 MUST NOT run when offline gate fails' }
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1PassScript) -WorkDir $W)
                }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $st `
                -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName) }) `
                -InjectedGateRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $FixLabel)
                    if ($Action -cne 'offline') { throw 'completed gate must not run after offline gate failure' }
                    if ($gc.CreateRetryJs) { Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $WorkDir -FixtureLabel $FixLabel -TemplatePath $ws.TemplatePath }
                    return $gc.GateResult
                })

            Assert-Equal $res.ExitCode $gc.ExpectedExit "offline gate '$($gc.Name)' exit code"
            Assert-Equal $res.Receipt['verdict'] $gc.ExpectedVerdict "offline gate '$($gc.Name)' verdict"
            Assert-Equal $runCodeCount.Value 1 "offline gate '$($gc.Name)' only ran phase 1"
            Assert-Equal $res.Receipt['phases']['phase2']['attempted'] $false "offline gate '$($gc.Name)' phase2 not attempted"
            Assert-Equal $res.Receipt['gates']['completed']['attempted'] $false "offline gate '$($gc.Name)' completed gate not attempted"
            Assert-Equal ($cliLog -join ',') 'open,close' "offline gate '$($gc.Name)' always calls close"
        }
    }

    Invoke-Control 'twophase_phase2_precondition_occlusion_and_retry_shape_fail_closed' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $sid = '11111111-2222-4333-8444-555555555555'
        $timeOrigin = 1764527890123.5
        $p1Json = (@{
            ok = $true
            FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee' }
            document_time_origin = $timeOrigin
        } | ConvertTo-Json -Depth 4 -Compress)
        $p2ValidJson = (@{
            ok = $true; phase = 'retry_online'; session_id = $sid; document_time_origin = $timeOrigin
            full_payload_same = $true; request_id_same = $true; rpc_status = 200
        } | ConvertTo-Json -Compress)
        $p2ChangedDocJson = (@{
            ok = $true; phase = 'retry_online'; session_id = $sid; document_time_origin = 9999999999999.0
            full_payload_same = $true; request_id_same = $true; rpc_status = 200
        } | ConvertTo-Json -Compress)
        $p2BadRpcJson = (@{
            ok = $true; phase = 'retry_online'; session_id = $sid; document_time_origin = $timeOrigin
            full_payload_same = $true; request_id_same = $true; rpc_status = 500
        } | ConvertTo-Json -Compress)
        $p2BadSameJson = (@{
            ok = $true; phase = 'retry_online'; session_id = $sid; document_time_origin = $timeOrigin
            full_payload_same = $false; request_id_same = $true; rpc_status = 200
        } | ConvertTo-Json -Compress)

        $p1Script = Join-Path $scratchDir 'p2case-p1.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p1Json'`r`n" | Set-Content -LiteralPath $p1Script -Encoding UTF8
        $p2ValidScript = Join-Path $scratchDir 'p2case-p2-valid.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p2ValidJson'`r`n" | Set-Content -LiteralPath $p2ValidScript -Encoding UTF8
        $p2DocScript = Join-Path $scratchDir 'p2case-p2-doc.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p2ChangedDocJson'`r`n" | Set-Content -LiteralPath $p2DocScript -Encoding UTF8
        $p2RpcScript = Join-Path $scratchDir 'p2case-p2-rpc.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p2BadRpcJson'`r`n" | Set-Content -LiteralPath $p2RpcScript -Encoding UTF8
        $p2SameScript = Join-Path $scratchDir 'p2case-p2-same.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p2BadSameJson'`r`n" | Set-Content -LiteralPath $p2SameScript -Encoding UTF8

        $p2Cases = @(
            @{ Name = 'p2-precond-occluded'; P2Script = $p2ValidScript; P2Pre = (New-MockObserverSample -StageName 'after_open' -AnyOccluder $true); P2During = (New-MockObserverSample -StageName 'during_probe'); ExpectedExit = 3; ExpectedVerdict = 'PRECONDITION_FAILED'; ExpectP2Run = $false },
            @{ Name = 'p2-precond-fg-lost'; P2Script = $p2ValidScript; P2Pre = (New-MockObserverSample -StageName 'after_open' -ForegroundInTargetTree $false); P2During = (New-MockObserverSample -StageName 'during_probe'); ExpectedExit = 3; ExpectedVerdict = 'PRECONDITION_FAILED'; ExpectP2Run = $false },
            @{ Name = 'p2-during-occluded'; P2Script = $p2ValidScript; P2Pre = (New-MockObserverSample -StageName 'after_open'); P2During = (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true); ExpectedExit = 4; ExpectedVerdict = 'RUN_INVALID_OCCLUDED'; ExpectP2Run = $true },
            @{ Name = 'p2-during-fg-lost'; P2Script = $p2ValidScript; P2Pre = (New-MockObserverSample -StageName 'after_open'); P2During = (New-MockObserverSample -StageName 'during_probe' -ForegroundInTargetTree $false); ExpectedExit = 4; ExpectedVerdict = 'RUN_INVALID_OCCLUDED'; ExpectP2Run = $true },
            @{ Name = 'p2-doc-changed'; P2Script = $p2DocScript; P2Pre = (New-MockObserverSample -StageName 'after_open'); P2During = (New-MockObserverSample -StageName 'during_probe'); ExpectedExit = 2; ExpectedVerdict = 'FAIL'; ExpectP2Run = $true },
            @{ Name = 'p2-bad-rpc'; P2Script = $p2RpcScript; P2Pre = (New-MockObserverSample -StageName 'after_open'); P2During = (New-MockObserverSample -StageName 'during_probe'); ExpectedExit = 2; ExpectedVerdict = 'FAIL'; ExpectP2Run = $true },
            @{ Name = 'p2-payload-mismatch'; P2Script = $p2SameScript; P2Pre = (New-MockObserverSample -StageName 'after_open'); P2During = (New-MockObserverSample -StageName 'during_probe'); ExpectedExit = 2; ExpectedVerdict = 'FAIL'; ExpectP2Run = $true }
        )

        foreach ($pc in $p2Cases) {
            $ws = New-MockTwoPhaseWorkspace -Name "ws-$($pc.Name)" -FixtureLabel 'firefox-r1' -SessionId $sid
            $st = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $p2Started = @{ Value = $false }
            $completedCalled = @{ Value = $false }
            $cliLog = [System.Collections.Generic.List[string]]::new()

            $res = Invoke-GuardedTwoPhaseRun `
                -RepoRoot $ws.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label $pc.Name `
                -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
                -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    [void]$cliLog.Add($Action)
                    if ($Action -eq 'open') { $st.Opened = $true; $st.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                    if ($Action -eq 'close') { $st.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({
                    param($ArgList, $WorkDir)
                    $fnArg = ($ArgList | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                    if ($fnArg -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Script) -WorkDir $WorkDir) }
                    $p2Started.Value = $true
                    if (-not $pc.ExpectP2Run) { throw "Phase 2 driver must NOT start on $($pc.Name)" }
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $pc.P2Script) -WorkDir $WorkDir)
                }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $st `
                -InjectedObserverRunner ({
                    param($StName, $Pids, $MaxW, $Timeout, $PhaseTag)
                    if ($PhaseTag -ceq 'phase2') {
                        if ($StName -ceq 'after_open') { return $pc.P2Pre }
                        if ($StName -ceq 'during_probe') { return $pc.P2During }
                    }
                    return (New-MockObserverSample -StageName $StName)
                }) `
                -InjectedGateRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $FixLabel)
                    if ($Action -ceq 'offline') {
                        Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $WorkDir -FixtureLabel $FixLabel -TemplatePath $ws.TemplatePath
                        return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -FixtureLabel $FixLabel -Stage 'offline'); TimedOut = $false; CleanupOk = $true }
                    }
                    $completedCalled.Value = $true
                    throw 'completed gate must not run when phase2 fails'
                })

            Assert-Equal $res.ExitCode $pc.ExpectedExit "$($pc.Name) exit code"
            Assert-Equal $res.Receipt['verdict'] $pc.ExpectedVerdict "$($pc.Name) verdict"
            Assert-Equal $res.Receipt['ok'] $false "$($pc.Name) ok=false"
            Assert-Equal $p2Started.Value $pc.ExpectP2Run "$($pc.Name) phase2 started=$($p2Started.Value)"
            Assert-Equal $completedCalled.Value $false "$($pc.Name) completed gate not called"
            Assert-True (-not (Test-Path -LiteralPath $ws.RetryLog)) "$($pc.Name) retry.log NOT written"
            Assert-Equal ($cliLog -join ',') 'open,close' "$($pc.Name) always calls close"
        }

        $p2TimeoutScript = Join-Path $scratchDir 'p2case-timeout.ps1'
        "Start-Sleep -Seconds 15`r`n" | Set-Content -LiteralPath $p2TimeoutScript -Encoding UTF8
        $wsP2To = New-MockTwoPhaseWorkspace -Name 'ws-p2-timeout' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stP2To = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $cliLogTo = [System.Collections.Generic.List[string]]::new()
        $resP2To = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $wsP2To.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'p2-timeout' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
            -OpenTimeoutSec 10 -DriverTimeoutSec 2 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) [void]$cliLogTo.Add($A); if ($A -eq 'open') { $stP2To.Opened = $true; $stP2To.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stP2To.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stP2To.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Script) -WorkDir $W) }
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p2TimeoutScript) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stP2To `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({ param($Act, $Argv, $WorkDir, $To, $Fix) if ($Act -ceq 'offline') { Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $WorkDir -FixtureLabel $Fix -TemplatePath $wsP2To.TemplatePath; return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage 'offline'); TimedOut = $false; CleanupOk = $true } }; throw 'completed gate must not run after phase2 timeout' })
        Assert-Equal $resP2To.ExitCode 1 "p2-timeout exits 1"
        Assert-Equal $resP2To.Receipt['verdict'] 'ERROR' "p2-timeout verdict ERROR"
        Assert-Equal $resP2To.Receipt['phases']['phase2']['case_error'] 'RUN_CODE_TIMEOUT' "p2-timeout RUN_CODE_TIMEOUT"
        Assert-Equal ($cliLogTo -join ',') 'open,close' "p2-timeout calls close"

        $wsP2Inc = New-MockTwoPhaseWorkspace -Name 'ws-p2-poff-inc' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stP2Inc = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $p2IncStarted = @{ Value = $false }
        $resP2Inc = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $wsP2Inc.Root -FixtureLabel 'firefox-r1' -Mode 'pref_off' -Label 'p2-poff-inc' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
            -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stP2Inc.Opened = $true; $stP2Inc.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stP2Inc.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stP2Inc.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Script) -WorkDir $W) }
                $p2IncStarted.Value = $true
                throw 'Phase 2 must not start on incomplete after_open'
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stP2Inc `
            -InjectedObserverRunner ({ param($St, $P, $M, $T, $Ph) if ($Ph -ceq 'phase2' -and $St -ceq 'after_open') { return (New-MockObserverSample -StageName 'after_open' -Ok $false -DataComplete $false) }; return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({ param($Act, $Argv, $WorkDir, $To, $Fix) if ($Act -ceq 'offline') { Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $WorkDir -FixtureLabel $Fix -TemplatePath $wsP2Inc.TemplatePath; return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage 'offline'); TimedOut = $false; CleanupOk = $true } }; throw 'completed gate must not run' })
        Assert-Equal $resP2Inc.ExitCode 1 "p2 pref_off incomplete after_open exits 1"
        Assert-Equal $resP2Inc.Receipt['verdict'] 'ERROR' "p2 pref_off incomplete after_open verdict ERROR"
        Assert-Equal $p2IncStarted.Value $false "p2 pref_off incomplete after_open blocks phase 2 driver"
    }

    Invoke-Control 'twophase_completed_gate_failure_blocks_pass_and_always_closes' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $sid = '11111111-2222-4333-8444-555555555555'
        $timeOrigin = 1764527890123.5
        $p1Json = (@{
            ok = $true
            FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee' }
            document_time_origin = $timeOrigin
        } | ConvertTo-Json -Depth 4 -Compress)
        $p2Json = (@{
            ok = $true; phase = 'retry_online'; session_id = $sid; document_time_origin = $timeOrigin
            full_payload_same = $true; request_id_same = $true; rpc_status = 200
        } | ConvertTo-Json -Compress)

        $p1Script = Join-Path $scratchDir 'compgate-p1.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p1Json'`r`n" | Set-Content -LiteralPath $p1Script -Encoding UTF8
        $p2Script = Join-Path $scratchDir 'compgate-p2.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p2Json'`r`n" | Set-Content -LiteralPath $p2Script -Encoding UTF8

        $compCases = @(
            @{ Name = 'nonzero-exit'; CompRes = ([pscustomobject]@{ ExitCode = 1; Output = 'AssertionError'; TimedOut = $false; CleanupOk = $true }); ExpectedExit = 2; ExpectedVerdict = 'FAIL' },
            @{ Name = 'timeout'; CompRes = ([pscustomobject]@{ ExitCode = -1; Output = ''; TimedOut = $true; CleanupOk = $true }); ExpectedExit = 1; ExpectedVerdict = 'ERROR' },
            @{ Name = 'mismatch-zero-ops'; CompRes = ([pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage 'completed' -Overrides @{ exact_request_operations = 0 }); TimedOut = $false; CleanupOk = $true }); ExpectedExit = 2; ExpectedVerdict = 'FAIL' }
        )

        foreach ($cc in $compCases) {
            $ws = New-MockTwoPhaseWorkspace -Name "ws-comp-$($cc.Name)" -FixtureLabel 'firefox-r1' -SessionId $sid
            $st = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $cliLog = [System.Collections.Generic.List[string]]::new()

            $res = Invoke-GuardedTwoPhaseRun `
                -RepoRoot $ws.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label "comp-$($cc.Name)" `
                -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
                -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    [void]$cliLog.Add($Action)
                    if ($Action -eq 'open') { $st.Opened = $true; $st.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                    if ($Action -eq 'close') { $st.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({
                    param($ArgList, $WorkDir)
                    $fnArg = ($ArgList | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                    if ($fnArg -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Script) -WorkDir $WorkDir) }
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p2Script) -WorkDir $WorkDir)
                }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $st `
                -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName) }) `
                -InjectedGateRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $FixLabel)
                    if ($Action -ceq 'offline') {
                        Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $WorkDir -FixtureLabel $FixLabel -TemplatePath $ws.TemplatePath
                        return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -FixtureLabel $FixLabel -Stage 'offline'); TimedOut = $false; CleanupOk = $true }
                    }
                    return $cc.CompRes
                })

            Assert-Equal $res.ExitCode $cc.ExpectedExit "completed gate '$($cc.Name)' exit code"
            Assert-Equal $res.Receipt['verdict'] $cc.ExpectedVerdict "completed gate '$($cc.Name)' verdict"
            Assert-Equal $res.Receipt['ok'] $false "completed gate '$($cc.Name)' ok=false"
            Assert-Equal $res.Receipt['gates']['completed']['gate_ok'] $false "completed gate '$($cc.Name)' gate_ok=false"
            Assert-Equal ($cliLog -join ',') 'open,close' "completed gate '$($cc.Name)' always calls close"
        }

        $wsPre = New-MockTwoPhaseWorkspace -Name 'ws-preopen-err' -FixtureLabel 'firefox-r1'
        $logPre = [System.Collections.Generic.List[string]]::new()
        $resPre = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $wsPre.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'preopen-err' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
            -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A) [void]$logPre.Add($A); return [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false; CleanupOk = $true } }) `
            -InjectedProcessSnapshot ({ throw 'simulated CIM error' }) `
            -InjectedObserverRunner ({ param($S) return (New-MockObserverSample -StageName $S) })
        Assert-Equal $resPre.ExitCode 1 "pre-open error exits 1"
        Assert-Equal $logPre.Count 0 "pre-open error does not call open or close"
        Assert-True (Test-Path -LiteralPath (Join-Path $wsPre.Root ($resPre.Receipt['receipt_path'])) -PathType Leaf) "pre-open error writes receipt"

        $wsMid = New-MockTwoPhaseWorkspace -Name 'ws-mid-close-throw' -FixtureLabel 'firefox-r1'
        $logMid = [System.Collections.Generic.List[string]]::new()
        $resMid = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $wsMid.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'mid-close-throw' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
            -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({
                param($A)
                [void]$logMid.Add($A)
                if ($A -eq 'open') { return [pscustomobject]@{ ExitCode = 1; Output = 'open crash'; TimedOut = $false; CleanupOk = $true } }
                if ($A -eq 'close') { throw 'simulated close throw' }
            }) `
            -InjectedProcessSnapshot ({ return @() }) `
            -InjectedObserverRunner ({ param($S) return (New-MockObserverSample -StageName $S) })
        Assert-Equal $resMid.ExitCode 1 "mid-open + close throw exits 1"
        Assert-Equal ($logMid -join ',') 'open,close' "close called in finally after mid-open failure"
        Assert-Equal $resMid.Receipt['cleanup_ok'] $false "cleanup_ok=false recorded"
        Assert-Equal $resMid.Receipt['case_error'] 'OPEN_FAILED' "primary OPEN_FAILED preserved"
    }

    Invoke-Control 'twophase_redaction_no_raw_payload_request_id_or_cli_gate_output_leak' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $secretSid = '99999999-8888-4777-8666-555555555555'
        $secretRid = 'fedcba98-7654-4321-89ab-cdef01234567'
        $canaries = @(
            $secretSid, $secretRid,
            'CANARY_OPEN_RAW_111', 'CANARY_P1_SECRET_222', 'CANARY_OFFGATE_SECRET_333',
            'CANARY_P2_SECRET_444', 'CANARY_COMPGATE_SECRET_555', 'CANARY_CLOSE_RAW_666'
        )

        $timeOrigin = 1764527890123.5
        $p1Json = (@{
            ok = $true; phase = 'prepare_offline'; session_id = $secretSid
            FIRST_COMPLETE_PAYLOAD = [ordered]@{ p_session_id = $secretSid; p_expected_version = 2; p_request_id = $secretRid }
            document_time_origin = $timeOrigin
            extra_secret = $canaries[3]
        } | ConvertTo-Json -Depth 5 -Compress)
        $p2Json = (@{
            ok = $true; phase = 'retry_online'; session_id = $secretSid; document_time_origin = $timeOrigin
            full_payload_same = $true; request_id_same = $true; rpc_status = 200
            extra_secret = $canaries[5]
        } | ConvertTo-Json -Depth 5 -Compress)

        $p1Drv = Join-Path $scratchDir 'redact-p1.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p1Json'`r`n" | Set-Content -LiteralPath $p1Drv -Encoding UTF8
        $p2Drv = Join-Path $scratchDir 'redact-p2.ps1'
        "Start-Sleep -Milliseconds 400`r`nWrite-Output '### Result'`r`nWrite-Output '$p2Json'`r`n" | Set-Content -LiteralPath $p2Drv -Encoding UTF8

        $ws = New-MockTwoPhaseWorkspace -Name 'ws-redact' -FixtureLabel 'firefox-r1' -SessionId $secretSid
        $st = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })

        $res = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $ws.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'redact-check' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
            -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') { $st.Opened = $true; $st.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $st.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = "open $($canaries[2])"; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { $st.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = "close $($canaries[7])"; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({
                param($ArgList, $WorkDir)
                $fnArg = ($ArgList | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fnArg -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Drv) -WorkDir $WorkDir) }
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p2Drv) -WorkDir $WorkDir)
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $st `
            -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName) }) `
            -InjectedGateRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $FixLabel)
                if ($Action -ceq 'offline') {
                    Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $WorkDir -FixtureLabel $FixLabel -TemplatePath $ws.TemplatePath
                    return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -FixtureLabel $FixLabel -Stage 'offline' -Overrides @{ secret_col = $canaries[4]; request_id_raw = $secretRid }); TimedOut = $false; CleanupOk = $true }
                }
                return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -FixtureLabel $FixLabel -Stage 'completed' -Overrides @{ secret_col = $canaries[6]; session_id_raw = $secretSid }); TimedOut = $false; CleanupOk = $true }
            })

        Assert-Equal $res.ExitCode 0 "redaction run exits 0"
        $receiptFileText = Get-Content -LiteralPath (Join-Path $ws.Root ($res.Receipt['receipt_path'])) -Raw -Encoding UTF8
        $stdoutText = $res.Receipt | ConvertTo-Json -Depth 12
        $runSubDirFull = Join-Path $ws.Root ($res.Receipt['run_sub_dir'])
        $allLogFiles = @(Get-ChildItem -LiteralPath $runSubDirFull -Filter '*.log' -File)
        Assert-True ($allLogFiles.Count -ge 6) "expected open, phase1, gate-offline, phase2, gate-completed, close logs"

        foreach ($c in $canaries) {
            Assert-True (-not $receiptFileText.Contains($c)) "receipt MUST NOT contain raw secret/canary '$c'"
            Assert-True (-not $stdoutText.Contains($c)) "stdout JSON MUST NOT contain raw secret/canary '$c'"
            foreach ($lf in $allLogFiles) {
                $lt = Get-Content -LiteralPath $lf.FullName -Raw -Encoding UTF8
                Assert-True (-not $lt.Contains($c)) "log '$($lf.Name)' MUST NOT contain raw secret/canary '$c'"
            }
        }

        $expectedSid12 = (Get-StringSha256Lower -Text $secretSid).Substring(0, 12)
        $expectedRid12 = (Get-StringSha256Lower -Text $secretRid).Substring(0, 12)
        Assert-Equal $res.Receipt['handoff']['session_id_sha256_12'] $expectedSid12 "session_id_sha256_12 matches"
        Assert-Equal $res.Receipt['handoff']['request_id_sha256_12'] $expectedRid12 "request_id_sha256_12 matches"
        Assert-True ($res.Receipt['handoff']['first_payload_sha256_12'] -cmatch '\A[0-9a-f]{12}\z') "first_payload_sha256_12 is 12-hex"

        $twSrc = Get-Content -LiteralPath $twophasePath -Raw -Encoding UTF8
        foreach ($banned in @('Stop-Process', 'taskkill', 'Terminate(')) {
            Assert-True (-not $twSrc.Contains($banned)) "twophase script must not contain $banned"
        }
        $tks = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($twophasePath, [ref]$tks, [ref]$errs)
        Assert-Equal $errs.Count 0 "twophase script parses cleanly"
        $writeCmds = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] -and ($n.GetCommandName() -in @('Write-Output', 'Write-Host', 'Out-Host')) }, $true))
        Assert-Equal $writeCmds.Count 2 "only 2 stdout Write-Output calls exist in twophase script"
        foreach ($wc in $writeCmds) {
            Assert-True ($wc.Extent.Text -match 'ConvertTo-Json') "stdout command '$($wc.Extent.Text)' only emits JSON"
        }
        $invFn = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GuardedTwoPhaseRun' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $invFn) "Invoke-GuardedTwoPhaseRun AST exists"
        $tryNodes = $invFn.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $n.Finally }, $true)
        $hasCloseFinally = $false
        foreach ($tn in $tryNodes) {
            if ($tn.Finally.Extent.Text -match '\$closeArgv' -and $tn.Finally.Extent.Text -match 'Invoke-BoundedProcess') {
                $hasCloseFinally = $true; break
            }
        }
        Assert-True $hasCloseFinally "Invoke-GuardedTwoPhaseRun Finally invokes closeArgv via Invoke-BoundedProcess"
    }

    Invoke-Control 'twophase_tp1_composite_driver_rejects_document_change_during_confirm' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $sid = '11111111-2222-4333-8444-555555555555'
        $rid = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
        $p1Origin = 1764527890123.5

        $tplSrc = [System.IO.File]::ReadAllText($scenarioTemplatePath, [System.Text.UTF8Encoding]::new($false))
        $compactPayload = ([ordered]@{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid } | ConvertTo-Json -Depth 4 -Compress)
        $retryJsSample = $tplSrc.Replace("const SESSION_ID = '__BH07_SESSION_ID__';", "const SESSION_ID = '$sid';").Replace("const PHASE = 'prepare_offline';", "const PHASE = 'retry_online';").Replace('const FIRST_COMPLETE_PAYLOAD = null;', "const FIRST_COMPLETE_PAYLOAD = $compactPayload;")

        # 1. Verify New-CompositePhase2DriverText binds p1Origin + expected origin BOTH before innerRetry AND before confirm click
        $compJs = New-CompositePhase2DriverText -RetryDriverText $retryJsSample -ExpectedDocumentTimeOrigin $p1Origin
        Assert-True ($compJs.StartsWith('async page => {')) "tp1 composite driver is a playwright run-code async arrow"
        Assert-True ($compJs.Contains("const EXPECTED_ORIGIN = 'http://127.0.0.1:8088';")) "tp1 composite pins exact origin"
        Assert-True ($compJs.Contains("const EXPECTED_DOC_TIME_ORIGIN = 1764527890123.5;")) "tp1 composite pins exact Phase 1 performance.timeOrigin float"
        Assert-True ($compJs.Contains("return { ok: false, status: 'FAIL', error_code: 'DOCUMENT_CHANGED' };")) "tp1 composite returns DOCUMENT_CHANGED contract on mismatch"
        Assert-True ($compJs.Contains('\u0110\u1ed3ng \u00fd')) "tp1 composite wraps confirm button click with ASCII Unicode escape for PS5.1 safety"
        Assert-True ($compJs.Contains('/*BH07_RETRY_START*/') -and $compJs.Contains('/*BH07_RETRY_END*/')) "tp1 composite wraps verbatim retry body between markers"
        $idxPreambleCheck = $compJs.IndexOf('await assertDocumentUnchanged();')
        $idxInnerCall = $compJs.IndexOf('await innerRetry(guardedPage);')
        Assert-True ($idxPreambleCheck -gt 0 -and $idxInnerCall -gt $idxPreambleCheck) "tp1 preamble check runs strictly BEFORE innerRetry"
        $extracted = Get-EmbeddedRetryBytesFromCompositeText -CompositeText $compJs
        Assert-Equal (Get-StringSha256Lower -Text ([System.Text.UTF8Encoding]::new($false).GetString($extracted))) (Get-StringSha256Lower -Text $retryJsSample) "tp1 extracted embedded bytes equal exact retry.js SHA-256"

        # Replay the actual embedded retry against an in-memory page. Its confirm can
        # re-target after the pre-click check, emit the owned fixture POST, then return.
        $clickProbe = @'
const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');

async function replay(changeDuringClick) {
  const origin = 'http://127.0.0.1:8088';
  const endpoint = 'http://127.0.0.1:54321/rest/v1/rpc/complete_session';
  let documentTime = 1764527890123.5;
  let confirms = 0;
  let responsePredicate;
  let resolveResponse;
  const posts = [];
  const page = Object.assign(new EventEmitter(), {
    url: () => origin,
    context: () => ({ setOffline: async () => {} }),
    waitForTimeout: async () => {},
    evaluate: async fn => fn.toString().includes('location_origin')
      ? { location_origin: origin, document_time_origin: documentTime }
      : documentTime,
    locator: () => ({
      first: () => ({ waitFor: async () => {}, evaluate: async () => {} }),
      ariaSnapshot: async () => [
        'T\u00e0i ch\u00ednh bu\u1ed5i', '\u0110ang hi\u1ec7u l\u1ef1c', 'Ch\u1ed1t l\u1ea1i ph\u00ed',
        'K\u1ebft th\u00fac bu\u1ed5i ch\u01a1i', 'Ch\u01b0a c\u00f3 thanh to\u00e1n.',
        'Chi ti\u1ebft bu\u1ed5i ch\u01a1i', 'BH07 V2 isolated lifecycle',
        '\u0110\u00e3 k\u1ebft th\u00fac', 'T\u1ed5ng k\u1ebft bu\u1ed5i', 'T\u00e0i ch\u00ednh t\u1ed5ng h\u1ee3p',
        'C\u00f3 m\u1eb7t 2', 'V\u1eafng 0', '\u0110\u00e3 x\u00e1c nh\u1eadn 2',
        'T\u1ed5ng chi ph\u00ed 200,000 VN\u0110', 'T\u1ed5ng ph\u1ea3i thu 200,000 VN\u0110',
        '\u0110\u00e3 thu 0 VN\u0110', 'C\u00f2n ph\u1ea3i thu 200,000 VN\u0110',
      ].join('\n'),
    }),
    waitForResponse: predicate => {
      responsePredicate = predicate;
      return new Promise(resolve => { resolveResponse = resolve; });
    },
    getByRole: (_role, { name }) => ({
      waitFor: async () => {},
      scrollIntoViewIfNeeded: async () => {},
      isEnabled: async () => true,
      click: async () => {
        if (name !== '\u0110\u1ed3ng \u00fd') return;
        await Promise.resolve();
        if (changeDuringClick) documentTime++;
        confirms++;
        posts.push(ownedPayload);
        const request = { method: () => 'POST', url: () => endpoint, postData: () => JSON.stringify(ownedPayload) };
        page.emit('request', request);
        const response = { request: () => request, url: () => endpoint, status: () => 200 };
        assert.equal(responsePredicate(response), true);
        resolveResponse(response);
      },
    }),
  });
  const result = await driver(page);
  assert.equal(confirms, 1);
  assert.deepEqual(posts, [ownedPayload]);
  return result;
}

(async () => {
  assert.equal((await replay(false)).ok, true);
  const changed = await replay(true);
  assert.deepEqual(changed, { ok: false, status: 'FAIL', error_code: 'DOCUMENT_CHANGED' });
  process.stdout.write(JSON.stringify(changed));
})().catch(err => { process.stderr.write(String(err)); process.exitCode = 1; });
'@
        $clickProbePath = Join-Path $scratchDir 'tp1-confirm-navigation.cjs'
        Write-Utf8NoBomSafe -FilePath $clickProbePath -Content "const driver = ($compJs);`nconst ownedPayload = $compactPayload;`n$clickProbe"
        $p2DocChangedJson = & node $clickProbePath
        Assert-Equal $LASTEXITCODE 0 'tp1 same-document PASS and during-confirm swap FAIL on the real embedded retry'

        # Drive the harness with the observed result, including the no-completed-gate contract.
        $p1Json = (@{
            ok = $true; phase = 'prepare_offline'; session_id = $sid
            FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid }
            document_time_origin = $p1Origin
        } | ConvertTo-Json -Depth 4 -Compress)
        $p1Script = Join-Path $scratchDir 'tp1-comp-p1.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$p1Json'`r`n" | Set-Content -LiteralPath $p1Script -Encoding UTF8
        $p2DocChangedScript = Join-Path $scratchDir 'tp1-comp-docchanged.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$p2DocChangedJson'`r`n" | Set-Content -LiteralPath $p2DocChangedScript -Encoding UTF8

        $ws = New-MockTwoPhaseWorkspace -Name 'ws-tp1-comp-docchanged' -FixtureLabel 'firefox-r1' -SessionId $sid
        $st = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $cliLog = [System.Collections.Generic.List[string]]::new()
        $seenCompDriverOnDisk = @{ Value = $false; ShaMatch = $false }

        $res = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $ws.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'tp1-docchanged' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 `
            -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) [void]$cliLog.Add($A); if ($A -eq 'open') { $st.Opened = $true; $st.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Script) -WorkDir $W) }
                if ($fn -like '*-phase2-composite.js') {
                    $compRel = $fn.Substring('--filename='.Length)
                    $compFull = Join-Path $ws.Root ($compRel.Replace('/', '\'))
                    $seenCompDriverOnDisk.Value = Test-Path -LiteralPath $compFull -PathType Leaf
                    $compTxt = [System.IO.File]::ReadAllText($compFull, [System.Text.UTF8Encoding]::new($false))
                    $embBytes = Get-EmbeddedRetryBytesFromCompositeText -CompositeText $compTxt
                    $seenCompDriverOnDisk.ShaMatch = ((Get-BytesSha256Hex -Bytes $embBytes) -ceq (Get-FileSha256Lower -FilePath $ws.RetryJs))
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p2DocChangedScript) -WorkDir $W)
                }
                throw "Unexpected driver arg: $fn"
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $st `
            -InjectedObserverRunner ({ param($StName) return (New-MockObserverSample -StageName $StName) }) `
            -InjectedGateRunner ({ param($Act, $Ar, $W, $To, $Fix) if ($Act -ceq 'offline') { Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $W -FixtureLabel $Fix -TemplatePath $ws.TemplatePath; return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage 'offline'); TimedOut = $false; CleanupOk = $true } }; throw 'completed gate must not run when composite rejects DOCUMENT_CHANGED' })

        Assert-Equal $seenCompDriverOnDisk.Value $true "tp1 generated composite driver on disk inside invocation run dir"
        Assert-Equal $seenCompDriverOnDisk.ShaMatch $true "tp1 composite driver embeds exact retry.js SHA-256 bytes"
        Assert-Equal $res.ExitCode 2 "tp1 DOCUMENT_CHANGED exits 2"
        Assert-Equal $res.Receipt['verdict'] 'FAIL' "tp1 DOCUMENT_CHANGED verdict FAIL"
        Assert-Equal $res.Receipt['case_error'] 'PHASE2_DOCUMENT_CHANGED' "tp1 DOCUMENT_CHANGED maps to PHASE2_DOCUMENT_CHANGED"
        Assert-True ($res.Receipt['handoff']['phase2_click_limit'] -like '*owned fixture*POST*') 'tp1 receipt declares the possible owned-fixture POST before FAIL'
        Assert-Equal $res.Receipt['gates']['completed']['attempted'] $false 'tp1 completed gate NOT RUN'
        Assert-True (-not (Test-Path -LiteralPath $ws.RetryLog)) "tp1 retry.log NOT written"
        Assert-Equal ($cliLog -join ',') 'open,close' "tp1 always closes session"
    }

    Invoke-Control 'twophase_tp2_single_buffer_sha_pin_and_composite_tamper_guards' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        # 1. Static check: Read-VerifiedRetryDriverBuffer reads RetryDriverPath strictly ONCE (zero TOCTOU between validate and SHA pin!)
        $tks = $null; $errs = $null
        $twAst = [System.Management.Automation.Language.Parser]::ParseFile($twophasePath, [ref]$tks, [ref]$errs)
        $rvbAst = $twAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Read-VerifiedRetryDriverBuffer' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $rvbAst) "Read-VerifiedRetryDriverBuffer function exists"
        Assert-Equal ([regex]::Matches($rvbAst.Extent.Text, 'ReadAllBytes')).Count 2 "Read-VerifiedRetryDriverBuffer reads retry and template bytes once each without re-reading retry path"
        Assert-Equal ([regex]::Matches($rvbAst.Extent.Text, 'ReadAllText|Get-Content')).Count 0 "Read-VerifiedRetryDriverBuffer performs no second text read"

        $sid = '11111111-2222-4333-8444-555555555555'
        $rid = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
        $timeOrigin = 1764527890123.5
        $p1Json = (@{ ok = $true; phase = 'prepare_offline'; session_id = $sid; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid }; document_time_origin = $timeOrigin } | ConvertTo-Json -Depth 4 -Compress)
        $p2Json = (@{ ok = $true; phase = 'retry_online'; session_id = $sid; document_time_origin = $timeOrigin; full_payload_same = $true; request_id_same = $true; rpc_status = 200 } | ConvertTo-Json -Compress)

        $p1Script = Join-Path $scratchDir 'tp2-p1.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$p1Json'`r`n" | Set-Content -LiteralPath $p1Script -Encoding UTF8
        $p2Script = Join-Path $scratchDir 'tp2-p2.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$p2Json'`r`n" | Set-Content -LiteralPath $p2Script -Encoding UTF8
        $makeSnap2 = { param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }

        # Case A1: Concurrent write to isolated gate prepare.log during offline gate is blocked at OS level by FileShare.Read pin -> zero tamper reaches Python!
        $wsA1 = New-MockTwoPhaseWorkspace -Name 'ws-tp2-prep-lock' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stA1 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $writeBlockedByLock = @{ Value = $false }
        $resA1 = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $wsA1.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'tp2-prep-lock' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stA1.Opened = $true; $stA1.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stA1.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stA1.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Script) -WorkDir $W) }; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p2Script) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeSnap2 -InjectedSnapshotState $stA1 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({
                param($Act, $Ar, $W, $To, $Fix)
                if ($Act -ceq 'offline') {
                    $gatePrep = Join-Path $W ".build\web-lifecycle-20261113\$Fix-prepare.log"
                    try {
                        $tamperedObj = [ordered]@{ ok = $true; FIRST_COMPLETE_PAYLOAD = [ordered]@{ p_session_id = $sid; p_expected_version = 2; p_request_id = '99999999-aaaa-4bbb-8ccc-dddddddddddd' }; document_time_origin = $timeOrigin }
                        [System.IO.File]::WriteAllText($gatePrep, (($tamperedObj | ConvertTo-Json -Depth 4 -Compress) + "`n"), [System.Text.UTF8Encoding]::new($false))
                    } catch [System.IO.IOException] {
                        $writeBlockedByLock.Value = $true
                    }
                    # Verify Python read-mode ReadAllBytes STILL works cleanly under FileShare.Read!
                    $readUnderPin = [System.IO.File]::ReadAllBytes($gatePrep)
                    Assert-True ($readUnderPin.Length -gt 0) "gate prepare.log remains readable under FileShare.Read lock"
                }
                Write-MockGateOutputsInWorkDir -Action $Act -WorkDir $W -FixtureLabel $Fix -TemplatePath $wsA1.TemplatePath
                return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage $Act); TimedOut = $false; CleanupOk = $true }
            })
        Assert-Equal $writeBlockedByLock.Value $true "tp2 concurrent write to isolated gate prepare.log blocked by FileShare.Read pin"
        Assert-Equal $resA1.ExitCode 0 "tp2 blocked concurrent write leaves valid pinned bytes intact"

        # Case A2: Shared prepare.log tampered during offline gate -> post-gate SHA check catches PHASE1_PREPARE_LOG_TAMPERED, stops BEFORE composite build & phase 2
        $wsA = New-MockTwoPhaseWorkspace -Name 'ws-tp2-prep-tamper' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stA = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $p2RanA = @{ Value = $false }
        $resA = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $wsA.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'tp2-prep-tamper' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stA.Opened = $true; $stA.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stA.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stA.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Script) -WorkDir $W) }; $p2RanA.Value = $true; throw 'Must not run phase2 when prepare.log was tampered' }) `
            -InjectedProcessSnapshot $makeSnap2 -InjectedSnapshotState $stA `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({
                param($Act, $Ar, $W, $To, $Fix)
                $tamperedObj = [ordered]@{ ok = $true; FIRST_COMPLETE_PAYLOAD = [ordered]@{ p_session_id = $sid; p_expected_version = 2; p_request_id = '99999999-aaaa-4bbb-8ccc-dddddddddddd' }; document_time_origin = $timeOrigin }
                [System.IO.File]::WriteAllText($wsA.PrepareLog, (($tamperedObj | ConvertTo-Json -Depth 4 -Compress) + "`n"), [System.Text.UTF8Encoding]::new($false))
                Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $W -FixtureLabel $Fix -TemplatePath $wsA.TemplatePath
                return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage 'offline'); TimedOut = $false; CleanupOk = $true }
            })
        Assert-Equal $resA.ExitCode 1 "tp2 prepare.log tamper exits 1"
        Assert-Equal $resA.Receipt['case_error'] 'PHASE1_PREPARE_LOG_TAMPERED' "tp2 prepare.log tamper exact enum"
        Assert-Equal $p2RanA.Value $false "tp2 prepare.log tamper blocks phase2"

        # Case B: retry.js produced by offline gate does not match template -> PHASE2_RETRY_TEMPLATE_MISMATCH, stops before phase 2
        $wsB = New-MockTwoPhaseWorkspace -Name 'ws-tp2-bogus-retry' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stB = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $p2RanB = @{ Value = $false }
        $resB = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $wsB.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'tp2-bogus-retry' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stB.Opened = $true; $stB.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stB.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stB.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Script) -WorkDir $W) }; $p2RanB.Value = $true; throw 'Must not run phase2 when retry.js fails template check' }) `
            -InjectedProcessSnapshot $makeSnap2 -InjectedSnapshotState $stB `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({
                param($Act, $Ar, $W, $To, $Fix)
                $gateRet = Join-Path $W ".build\web-lifecycle-20261113\$Fix-retry.js"
                [System.IO.File]::WriteAllText($gateRet, "async page => ({ ok: true })`n", [System.Text.UTF8Encoding]::new($false))
                return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage 'offline'); TimedOut = $false; CleanupOk = $true }
            })
        Assert-Equal $resB.ExitCode 1 "tp2 bogus retry.js exits 1"
        Assert-Equal $resB.Receipt['case_error'] 'PHASE2_RETRY_TEMPLATE_MISMATCH' "tp2 bogus retry.js exact enum"
        Assert-Equal $p2RanB.Value $false "tp2 bogus retry.js blocks phase2"

        # Case C: Composite driver tampered AFTER gate build and BEFORE phase 2 run-code -> DRIVER_TAMPERED_MID_RUN, 0 phase 2 run-code!
        $wsC = New-MockTwoPhaseWorkspace -Name 'ws-tp2-mid-tamper' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stC = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $p2RanC = @{ Value = $false }
        $resC = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $wsC.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'tp2-mid-tamper' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stC.Opened = $true; $stC.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stC.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stC.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Script) -WorkDir $W) }
                $p2RanC.Value = $true; throw 'Must not start composite phase 2 driver after tamper'
            }) `
            -InjectedProcessSnapshot $makeSnap2 -InjectedSnapshotState $stC `
            -InjectedObserverRunner ({
                param($St, $P, $M, $T, $Ph)
                if ($Ph -ceq 'phase2' -and $St -ceq 'after_open') {
                    # Tamper generated composite file AFTER gate SHA check, during/around phase 2 precondition!
                    $compFiles = @(Get-ChildItem -LiteralPath (Join-Path $wsC.Root '.build\out') -Recurse -Filter '*-phase2-composite.js' -File)
                    foreach ($cf in $compFiles) {
                        [System.IO.File]::WriteAllText($cf.FullName, "async page => ({ ok: true })`n", [System.Text.UTF8Encoding]::new($false))
                    }
                }
                return (New-MockObserverSample -StageName $St)
            }) `
            -InjectedGateRunner ({ param($Act, $Ar, $W, $To, $Fix) Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $W -FixtureLabel $Fix -TemplatePath $wsC.TemplatePath; return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage 'offline'); TimedOut = $false; CleanupOk = $true } })
        Assert-Equal $resC.ExitCode 1 "tp2 mid-run composite tamper exits 1"
        Assert-Equal $resC.Receipt['phases']['phase2']['case_error'] 'DRIVER_TAMPERED_MID_RUN' "tp2 mid-run composite tamper exact enum"
        Assert-Equal $p2RanC.Value $false "tp2 mid-run composite tamper blocks phase 2 run-code"

        # Case D: Pre-existing stale retry.js rejected at preflight
        $wsD = New-MockTwoPhaseWorkspace -Name 'ws-tp2-stale' -FixtureLabel 'firefox-r1' -SessionId $sid
        "async page => ({ ok: true })`n" | Set-Content -LiteralPath $wsD.RetryJs -Encoding UTF8
        $threwStale = $false
        try {
            $null = Invoke-GuardedTwoPhaseRun -RepoRoot $wsD.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'tp2-stale' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$true
        } catch { $threwStale = $true }
        Assert-True $threwStale "tp2 pre-existing stale retry.js rejected at preflight"
    }

    Invoke-Control 'twophase_tp3_gate_deadline_and_tp10_receipt_resolution' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $sid = '11111111-2222-4333-8444-555555555555'
        $rid = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
        $timeOrigin = 1764527890123.5
        $p1Json = (@{ ok = $true; phase = 'prepare_offline'; session_id = $sid; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid }; document_time_origin = $timeOrigin } | ConvertTo-Json -Depth 4 -Compress)
        $p2Json = (@{ ok = $true; phase = 'retry_online'; session_id = $sid; document_time_origin = $timeOrigin; full_payload_same = $true; request_id_same = $true; rpc_status = 200 } | ConvertTo-Json -Compress)

        $p1Script = Join-Path $scratchDir 'tp3-p1.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$p1Json'`r`n" | Set-Content -LiteralPath $p1Script -Encoding UTF8
        $p2Script = Join-Path $scratchDir 'tp3-p2.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$p2Json'`r`n" | Set-Content -LiteralPath $p2Script -Encoding UTF8
        $makeSnap3 = { param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }

        foreach ($lateAction in @('offline', 'completed')) {
            $ws3 = New-MockTwoPhaseWorkspace -Name "ws-tp3-$lateAction" -FixtureLabel 'firefox-r1' -SessionId $sid
            $st3 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $p2Started3 = @{ Value = $false }
            $launchedGate = @{}

            $lateGateChild = Join-Path $scratchDir "tp3-late-$lateAction.ps1"
            $lateOutJson = New-GateJsonString -Stage $lateAction
            "Start-Sleep -Milliseconds 1350`r`nWrite-Output '$lateOutJson'`r`nexit 0`r`n" | Set-Content -LiteralPath $lateGateChild -Encoding UTF8

            $fastGateChild = Join-Path $scratchDir "tp3-fast-$lateAction.ps1"
            $fastOffJson = New-GateJsonString -Stage 'offline'
            "Start-Sleep -Milliseconds 100`r`nWrite-Output '$fastOffJson'`r`nexit 0`r`n" | Set-Content -LiteralPath $fastGateChild -Encoding UTF8

            $res3 = Invoke-GuardedTwoPhaseRun `
                -RepoRoot $ws3.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label "tp3-$lateAction" `
                -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 1 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
                -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $st3.Opened = $true; $st3.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st3.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st3.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
                -InjectedStartRunCodeProcess ({
                    param($Ar, $W)
                    $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                    if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Script) -WorkDir $W) }
                    $p2Started3.Value = $true
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p2Script) -WorkDir $W)
                }) `
                -InjectedProcessSnapshot $makeSnap3 -InjectedSnapshotState $st3 `
                -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
                -InjectedStartGateProcess ({
                    param($Act, $Argv, $W)
                    $launchedGate[$Act] = @{ Argv = $Argv; WorkDir = $W }
                    if ($Act -ceq 'offline') { Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $W -FixtureLabel 'firefox-r1' -TemplatePath $ws3.TemplatePath }
                    $sc = if ($Act -ceq $lateAction) { $lateGateChild } else { $fastGateChild }
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $sc) -WorkDir $W)
                })

            Assert-Equal $res3.ExitCode 1 "tp3 late '$lateAction' gate MUST exit 1 ERROR"
            Assert-Equal $res3.Receipt['verdict'] 'ERROR' "tp3 late '$lateAction' verdict ERROR"
            Assert-Equal $res3.Receipt['gates'][$lateAction]['timed_out'] $true "tp3 late '$lateAction' timed_out=true"
            Assert-Equal $res3.Receipt['gates'][$lateAction]['gate_ok'] $false "tp3 late '$lateAction' gate_ok=false"
            Assert-Equal $res3.Receipt['gates'][$lateAction]['gate_error'] 'GATE_TIMEOUT' "tp3 late '$lateAction' gate_error=GATE_TIMEOUT"
            foreach ($action in $launchedGate.Keys) {
                $gateReceipt = $res3.Receipt['gates'][$action]
                Assert-Equal $gateReceipt['resolution_root'] 'repo_root' "tp10 $action gate paths resolve from the repository root"
                $receiptArgv = [string[]]$gateReceipt['gate_argv'].Clone()
                Assert-True (-not [System.IO.Path]::IsPathRooted($receiptArgv[2])) "tp10 $action fixture path is portable"
                $receiptArgv[2] = [System.IO.Path]::GetFullPath((Join-Path $ws3.Root $receiptArgv[2]))
                Assert-Equal ($receiptArgv[1..4] -join '|') ($launchedGate[$action].Argv -join '|') "tp10 $action resolved receipt argv matches launcher"
                $receiptWorkDir = [System.IO.Path]::GetFullPath((Join-Path $ws3.Root $gateReceipt['gate_work_dir']))
                Assert-Equal $receiptWorkDir $launchedGate[$action].WorkDir "tp10 $action resolved workdir matches launcher"
            }
            if ($lateAction -ceq 'offline') {
                Assert-Equal $p2Started3.Value $false "tp3 late offline gate must not start phase 2"
            }
        }

        $tp3StallTarget = Join-Path $scratchDir 'tp3-stall-target.txt'
        $tp3StallDone = Join-Path $scratchDir 'tp3-stall-done.flag'
        if (Test-Path -LiteralPath $tp3StallDone) { Remove-Item -LiteralPath $tp3StallDone -Force }
        $tp3StallScript = Join-Path $scratchDir 'tp3-stall-gate.ps1'
        $tp3StallOut = New-GateJsonString -Stage 'completed'
        "`$tTarget = [datetime]::Parse((Get-Content -LiteralPath '$tp3StallTarget' -Raw).Trim()).ToUniversalTime()`r`nwhile ([datetime]::UtcNow -lt `$tTarget) { Start-Sleep -Milliseconds 25 }`r`n[System.IO.File]::WriteAllText('$tp3StallDone', 'done')`r`nWrite-Output '$tp3StallOut'`r`nexit 0`r`n" | Set-Content -LiteralPath $tp3StallScript -Encoding UTF8
        $tp3StallRes = Invoke-GateProcessWithDeadline `
            -Action 'completed' -GateArgv @('python', '-I', 'x', 'completed', 'firefox-r1') `
            -RepoRoot $repoRoot -FixtureLabel 'firefox-r1' -PythonExe 'python' -GateTimeoutSec 1 `
            -InjectedStartGateProcess ({ param($A, $Ag, $W) [System.IO.File]::WriteAllText($tp3StallTarget, [datetime]::UtcNow.AddMilliseconds(1250).ToString('o')); return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $tp3StallScript) -WorkDir $W) }) `
            -InjectedGatePoll ({ $cap = [datetime]::UtcNow.AddSeconds(5); while ((-not (Test-Path -LiteralPath $tp3StallDone)) -and ([datetime]::UtcNow -lt $cap)) { Start-Sleep -Milliseconds 25 }; Start-Sleep -Milliseconds 200 })
        Assert-Equal $tp3StallRes.TimedOut $true "tp3 post-wait ExitTime check catches late exit even after poll stall"
        Assert-Equal $tp3StallRes.ExitCode 0 "tp3 stall child exited 0 yet TimedOut=true fails closed"
    }

    Invoke-Control 'twophase_tp4_gate_isolated_workdir_and_ntfs_hardlink_blocked' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        # Case A: Pre-existing NTFS hardlink on ownership.json rejected at preflight
        $wsLinkOwn = New-MockTwoPhaseWorkspace -Name 'ws-tp4-hardlink-own' -FixtureLabel 'firefox-r1'
        $decoyOwn = Join-Path $scratchDir 'decoy-published-evidence.txt'
        'UNMODIFIED_EVIDENCE_ARTIFACT' | Set-Content -LiteralPath $decoyOwn -Encoding UTF8
        Remove-Item -LiteralPath $wsLinkOwn.OwnershipJson -Force
        New-Item -ItemType HardLink -Path $wsLinkOwn.OwnershipJson -Target $decoyOwn | Out-Null
        $threwOwnLink = $false
        try {
            $null = Invoke-GuardedTwoPhaseRun -RepoRoot $wsLinkOwn.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'tp4-hl-own' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$true
        } catch { $threwOwnLink = $true }
        Assert-True $threwOwnLink "tp4 preflight NTFS hard link on ownership.json must fail closed"

        # Case B: Post-preflight NTFS hardlinks planted at shared ownership.json, offline-db.json, and retry.js during Phase 1!
        # Gate runs in isolated $gateWorkDir (NOT writing through shared aliases!) and harness rejects publishing aliases -> decoys UNTOUCHED!
        $sid = '11111111-2222-4333-8444-555555555555'
        $rid = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
        $timeOrigin = 1764527890123.5
        $p1Json = (@{ ok = $true; phase = 'prepare_offline'; session_id = $sid; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid }; document_time_origin = $timeOrigin } | ConvertTo-Json -Depth 4 -Compress)
        $p2Json = (@{ ok = $true; phase = 'retry_online'; session_id = $sid; document_time_origin = $timeOrigin; full_payload_same = $true; request_id_same = $true; rpc_status = 200 } | ConvertTo-Json -Compress)
        $p1Drv4 = Join-Path $scratchDir 'tp4-p1.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$p1Json'`r`n" | Set-Content -LiteralPath $p1Drv4 -Encoding UTF8
        $p2Drv4 = Join-Path $scratchDir 'tp4-p2.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$p2Json'`r`n" | Set-Content -LiteralPath $p2Drv4 -Encoding UTF8
        $makeSnap4 = { param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }

        $wsOffAlias = New-MockTwoPhaseWorkspace -Name 'ws-tp4-postpref-offline' -FixtureLabel 'firefox-r1' -SessionId $sid
        $decoyOffDb = Join-Path $scratchDir 'decoy-tp4-offdb.txt'
        $decoyRetJs = Join-Path $scratchDir 'decoy-tp4-retjs.txt'
        $decoyOwnPost = Join-Path $scratchDir 'decoy-tp4-ownpost.txt'
        'DECOY_OFFDB_SENTINEL' | Set-Content -LiteralPath $decoyOffDb -Encoding UTF8
        'DECOY_RETJS_SENTINEL' | Set-Content -LiteralPath $decoyRetJs -Encoding UTF8
        'DECOY_OWNPOST_SENTINEL' | Set-Content -LiteralPath $decoyOwnPost -Encoding UTF8
        $stB4 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $p2RanB4 = @{ Value = $false }
        $resB4 = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $wsOffAlias.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'tp4-off-alias' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stB4.Opened = $true; $stB4.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stB4.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stB4.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*-prepare.js') {
                    # Plant hardlinks AFTER preflight during Phase 1!
                    if (Test-Path -LiteralPath $wsOffAlias.OwnershipJson) { Remove-Item -LiteralPath $wsOffAlias.OwnershipJson -Force }
                    New-Item -ItemType HardLink -Path $wsOffAlias.OwnershipJson -Target $decoyOwnPost | Out-Null
                    New-Item -ItemType HardLink -Path $wsOffAlias.OfflineDbJson -Target $decoyOffDb | Out-Null
                    New-Item -ItemType HardLink -Path $wsOffAlias.RetryJs -Target $decoyRetJs | Out-Null
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Drv4) -WorkDir $W)
                }
                $p2RanB4.Value = $true; throw 'Phase 2 must not run when offline gate aliases were planted'
            }) `
            -InjectedProcessSnapshot $makeSnap4 -InjectedSnapshotState $stB4 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({
                param($Act, $Ar, $W, $To, $Fix)
                Assert-True ($W -cne $wsOffAlias.Root) "offline gate executes ONLY in isolated gate WorkDir"
                Write-MockGateOutputsInWorkDir -Action $Act -WorkDir $W -FixtureLabel $Fix -TemplatePath $wsOffAlias.TemplatePath -WriteDbJsonAndOwnership
                return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage $Act); TimedOut = $false; CleanupOk = $true }
            })
        Assert-Equal $resB4.ExitCode 1 "tp4 post-preflight offline alias exits 1 ERROR"
        Assert-Equal $p2RanB4.Value $false "tp4 post-preflight offline alias blocks Phase 2"
        Assert-Equal (Get-Content -LiteralPath $decoyOffDb -Raw -Encoding UTF8).Trim() 'DECOY_OFFDB_SENTINEL' "tp4 decoy offline-db untouched"
        Assert-Equal (Get-Content -LiteralPath $decoyRetJs -Raw -Encoding UTF8).Trim() 'DECOY_RETJS_SENTINEL' "tp4 decoy retry.js untouched"
        Assert-Equal (Get-Content -LiteralPath $decoyOwnPost -Raw -Encoding UTF8).Trim() 'DECOY_OWNPOST_SENTINEL' "tp4 decoy ownership untouched"

        # Case B2: NTFS hardlinks planted DURING offline gate execution while isolated gate runs in $gateWorkDir!
        $wsOffDuring = New-MockTwoPhaseWorkspace -Name 'ws-tp4-during-offline' -FixtureLabel 'firefox-r1' -SessionId $sid
        $decoyOffDb2 = Join-Path $scratchDir 'decoy-tp4-offdb2.txt'
        $decoyRetJs2 = Join-Path $scratchDir 'decoy-tp4-retjs2.txt'
        $decoyOwn2 = Join-Path $scratchDir 'decoy-tp4-own2.txt'
        'DECOY_OFFDB2_SENTINEL' | Set-Content -LiteralPath $decoyOffDb2 -Encoding UTF8
        'DECOY_RETJS2_SENTINEL' | Set-Content -LiteralPath $decoyRetJs2 -Encoding UTF8
        'DECOY_OWN2_SENTINEL' | Set-Content -LiteralPath $decoyOwn2 -Encoding UTF8
        $stB42 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $p2RanB42 = @{ Value = $false }
        $offGateRanIsolated = @{ Value = $false }
        $resB42 = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $wsOffDuring.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'tp4-off-during' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stB42.Opened = $true; $stB42.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stB42.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stB42.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Drv4) -WorkDir $W) }
                $p2RanB42.Value = $true; throw 'Phase 2 must not run when offline post-gate aliases exist'
            }) `
            -InjectedProcessSnapshot $makeSnap4 -InjectedSnapshotState $stB42 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({
                param($Act, $Ar, $W, $To, $Fix)
                if ($Act -ceq 'offline') {
                    Assert-True ($W -cne $wsOffDuring.Root) "offline gate executes strictly inside isolated WorkDir"
                    $offGateRanIsolated.Value = $true
                    if (Test-Path -LiteralPath $wsOffDuring.OwnershipJson) { Remove-Item -LiteralPath $wsOffDuring.OwnershipJson -Force }
                    New-Item -ItemType HardLink -Path $wsOffDuring.OwnershipJson -Target $decoyOwn2 | Out-Null
                    New-Item -ItemType HardLink -Path $wsOffDuring.OfflineDbJson -Target $decoyOffDb2 | Out-Null
                    New-Item -ItemType HardLink -Path $wsOffDuring.RetryJs -Target $decoyRetJs2 | Out-Null
                }
                Write-MockGateOutputsInWorkDir -Action $Act -WorkDir $W -FixtureLabel $Fix -TemplatePath $wsOffDuring.TemplatePath -WriteDbJsonAndOwnership
                return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage $Act); TimedOut = $false; CleanupOk = $true }
            })
        Assert-Equal $offGateRanIsolated.Value $true "tp4 during-gate offline alias test ran isolated gate"
        Assert-Equal $resB42.ExitCode 1 "tp4 during-gate offline alias exits 1 ERROR"
        Assert-Equal $p2RanB42.Value $false "tp4 during-gate offline alias blocks Phase 2"
        Assert-Equal (Get-Content -LiteralPath $decoyOffDb2 -Raw -Encoding UTF8).Trim() 'DECOY_OFFDB2_SENTINEL' "tp4 decoy offline-db2 untouched"
        Assert-Equal (Get-Content -LiteralPath $decoyRetJs2 -Raw -Encoding UTF8).Trim() 'DECOY_RETJS2_SENTINEL' "tp4 decoy retry.js2 untouched"
        Assert-Equal (Get-Content -LiteralPath $decoyOwn2 -Raw -Encoding UTF8).Trim() 'DECOY_OWN2_SENTINEL' "tp4 decoy ownership2 untouched"

        # Case C: Post-preflight NTFS hardlinks planted at shared completed-db.json and ownership.json during Phase 2!
        $wsCompAlias = New-MockTwoPhaseWorkspace -Name 'ws-tp4-postpref-completed' -FixtureLabel 'firefox-r1' -SessionId $sid
        $decoyCompDb = Join-Path $scratchDir 'decoy-tp4-compdb.txt'
        $decoyCompOwn = Join-Path $scratchDir 'decoy-tp4-compown.txt'
        'DECOY_COMPDB_SENTINEL' | Set-Content -LiteralPath $decoyCompDb -Encoding UTF8
        'DECOY_COMPOWN_SENTINEL' | Set-Content -LiteralPath $decoyCompOwn -Encoding UTF8
        $stC4 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resC4 = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $wsCompAlias.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'tp4-comp-alias' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stC4.Opened = $true; $stC4.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stC4.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stC4.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Drv4) -WorkDir $W) }
                # During Phase 2, plant hardlinks on shared completed-db.json & ownership.json!
                if (Test-Path -LiteralPath $wsCompAlias.OwnershipJson) { Remove-Item -LiteralPath $wsCompAlias.OwnershipJson -Force }
                New-Item -ItemType HardLink -Path $wsCompAlias.OwnershipJson -Target $decoyCompOwn | Out-Null
                New-Item -ItemType HardLink -Path $wsCompAlias.CompletedDbJson -Target $decoyCompDb | Out-Null
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p2Drv4) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot $makeSnap4 -InjectedSnapshotState $stC4 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({
                param($Act, $Ar, $W, $To, $Fix)
                Assert-True ($W -cne $wsCompAlias.Root) "completed gate executes ONLY in isolated gate WorkDir"
                Write-MockGateOutputsInWorkDir -Action $Act -WorkDir $W -FixtureLabel $Fix -TemplatePath $wsCompAlias.TemplatePath -WriteDbJsonAndOwnership
                return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage $Act); TimedOut = $false; CleanupOk = $true }
            })
        Assert-Equal $resC4.ExitCode 1 "tp4 post-preflight completed alias exits 1 ERROR"
        Assert-Equal (Get-Content -LiteralPath $decoyCompDb -Raw -Encoding UTF8).Trim() 'DECOY_COMPDB_SENTINEL' "tp4 decoy completed-db untouched"
        Assert-Equal (Get-Content -LiteralPath $decoyCompOwn -Raw -Encoding UTF8).Trim() 'DECOY_COMPOWN_SENTINEL' "tp4 decoy completed ownership untouched"
    }

    Invoke-Control 'twophase_tp5_gate_requires_charges_array' {
        Import-TwoPhaseHarnessFunctions
        foreach ($act in @('offline', 'completed')) {
            $missingChargesJson = New-GateJsonString -Stage $act -RemoveKeys @('charges')
            $resMiss = Test-GuardedGateOutcome -ExpectedAction $act -ExpectedFixtureLabel 'firefox-r1' -ExitCode 0 -TimedOut $false -CleanupOk $true -RawOutput $missingChargesJson
            Assert-Equal $resMiss.gate_ok $false "tp5 missing charges for '$act' MUST set gate_ok=false"
            Assert-Equal $resMiss.gate_error 'GATE_RESULT_MISMATCH' "tp5 missing charges for '$act' enum"

            foreach ($badCh in @(@(100000), @(99999, 100001), @('100000', '100000'))) {
                $badJson = New-GateJsonString -Stage $act -Overrides @{ charges = $badCh }
                $resBad = Test-GuardedGateOutcome -ExpectedAction $act -ExpectedFixtureLabel 'firefox-r1' -ExitCode 0 -TimedOut $false -CleanupOk $true -RawOutput $badJson
                Assert-Equal $resBad.gate_ok $false "tp5 bad charges for '$act' MUST set gate_ok=false"
            }

            $okJson = New-GateJsonString -Stage $act
            $resOk = Test-GuardedGateOutcome -ExpectedAction $act -ExpectedFixtureLabel 'firefox-r1' -ExitCode 0 -TimedOut $false -CleanupOk $true -RawOutput $okJson
            Assert-Equal $resOk.gate_ok $true "tp5 valid charges for '$act' passes"
            Assert-Equal $resOk.stdout_normalized.Contains('charges') $false "tp5 normalized receipt output omits charges array"
        }
    }

    Invoke-Control 'twophase_tp8_fresh_precondition_immediately_before_composite_retry' {
        Import-TwoPhaseHarnessFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        # Verify there is no separate doccheck CLI.
        $tks = $null; $errs = $null
        $twAst = [System.Management.Automation.Language.Parser]::ParseFile($twophasePath, [ref]$tks, [ref]$errs)
        $docCheckFn = $twAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -like '*DocCheck*' }, $true)
        Assert-Equal $docCheckFn.Count 0 "tp8 removes stale separate DocCheck function"

        $sid = '11111111-2222-4333-8444-555555555555'
        $rid = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
        $timeOrigin = 1764527890123.5
        $p1Json = (@{ ok = $true; phase = 'prepare_offline'; session_id = $sid; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid }; document_time_origin = $timeOrigin } | ConvertTo-Json -Depth 4 -Compress)
        $p1Script = Join-Path $scratchDir 'tp8-p1.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$p1Json'`r`n" | Set-Content -LiteralPath $p1Script -Encoding UTF8
        $realShaCheck = ${function:Assert-WrittenFileSha256}
        function Assert-WrittenFileSha256($FilePath, $ExpectedSha256) {
            & $realShaCheck -FilePath $FilePath -ExpectedSha256 $ExpectedSha256
            if ($PhaseTag -ceq 'phase2' -and $FilePath -like '*-phase2-composite.js') {
                [void]$events.Add('phase2_sha_checked')
            }
        }

        foreach ($obsModeFail in @(
            @{ Name = 'fg-lost'; Obs = (New-MockObserverSample -StageName 'after_open' -ForegroundInTargetTree $false) },
            @{ Name = 'occluded'; Obs = (New-MockObserverSample -StageName 'after_open' -AnyOccluder $true) }
        )) {
            $ws8 = New-MockTwoPhaseWorkspace -Name "ws-tp8-$($obsModeFail.Name)" -FixtureLabel 'firefox-r1' -SessionId $sid
            $st8 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $phase2Launched = @{ Value = $false }
            $events = [System.Collections.Generic.List[string]]::new()

            $res8 = Invoke-GuardedTwoPhaseRun `
                -RepoRoot $ws8.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label "tp8-$($obsModeFail.Name)" `
                -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
                -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $st8.Opened = $true; $st8.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st8.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st8.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
                -InjectedStartRunCodeProcess ({
                    param($Ar, $W)
                    $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                    if ($fn -like '*-prepare.js') { [void]$events.Add('p1_runcode'); return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $p1Script) -WorkDir $W) }
                    $phase2Launched.Value = $true; [void]$events.Add('p2_runcode')
                    throw "Phase 2 must NEVER start when immediate after_open shows $($obsModeFail.Name)"
                }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $st8 `
                -InjectedObserverRunner ({
                    param($St, $P, $M, $T, $Ph)
                    [void]$events.Add("obs:$Ph`:$St")
                    if ($Ph -ceq 'phase2' -and $St -ceq 'after_open' -and $events.Contains('phase2_sha_checked')) {
                        return $obsModeFail.Obs
                    }
                    return (New-MockObserverSample -StageName $St)
                }) `
                -InjectedGateRunner ({ param($Act, $Ar, $W, $To, $Fix) [void]$events.Add("gate:$Act"); Write-MockGateOutputsInWorkDir -Action $Act -WorkDir $W -FixtureLabel $Fix -TemplatePath $ws8.TemplatePath; return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage $Act); TimedOut = $false; CleanupOk = $true } })

            Assert-Equal $res8.ExitCode 3 "tp8 '$($obsModeFail.Name)' exits 3"
            Assert-Equal $res8.Receipt['verdict'] 'PRECONDITION_FAILED' "tp8 '$($obsModeFail.Name)' verdict PRECONDITION_FAILED"
            Assert-Equal $res8.Receipt['case_error'] 'PHASE2_PRECONDITION_FAILED' "tp8 '$($obsModeFail.Name)' PHASE2_PRECONDITION_FAILED"
            Assert-Equal $phase2Launched.Value $false "tp8 '$($obsModeFail.Name)' never starts composite retry driver"
            Assert-Equal $res8.Receipt['phases']['phase2']['attempted'] $false "tp8 '$($obsModeFail.Name)' phase2 not attempted"
            Assert-Equal ($events.ToArray()[-3..-1] -join '|') 'obs:phase2:after_open|phase2_sha_checked|obs:phase2:after_open' "tp8 '$($obsModeFail.Name)' resamples after final SHA check"
        }
    }

    Invoke-Control 'twophase_tp6_tp9_isolated_scratch_and_tp7_receipt_same_session' {
        Import-TwoPhaseHarnessFunctions
        Assert-True ($scratchDir -match 'bh07-firefox-twophase-controls-[0-9a-f]{12}\z') "tp6 scratchDir uses unique 12-hex per-run directory"

        # TP9: Verify this control script NEVER lists, reads, or references repo .build/web-lifecycle-20261113 directly!
        $ctrlTks = $null; $ctrlErrs = $null
        $ctrlAst = [System.Management.Automation.Language.Parser]::ParseFile($PSCommandPath, [ref]$ctrlTks, [ref]$ctrlErrs)
        Assert-Equal $ctrlErrs.Count 0 "control script parses cleanly"
        $forbiddenVars = @($ctrlAst.FindAll({
            param($n)
            $n -is [System.Management.Automation.Language.VariableExpressionAst] -and ($n.VariablePath.UserPath -in @('realLcDir', 'repoFixtureDir'))
        }, $true))
        Assert-Equal $forbiddenVars.Count 0 "tp9 controls contain zero reference to repo fixture dir variables"

        # Verify concurrent mock fixture writes stay isolated inside scratch workspace (never resolving into external sibling/repo paths)
        $wsIso = New-MockTwoPhaseWorkspace -Name 'ws-tp9-iso-check' -FixtureLabel 'firefox-r1'
        Assert-True ($wsIso.LifecycleDir.StartsWith($scratchDir, [System.StringComparison]::OrdinalIgnoreCase)) "tp9 mock lifecycle dir stays strictly inside per-run scratchDir"
        $siblingRaceDir = Join-Path $scratchDir 'concurrent-other-session-dir\.build\web-lifecycle-20261113'
        New-Item -ItemType Directory -Force -Path $siblingRaceDir | Out-Null
        'OTHER_SESSION_SEED' | Set-Content -LiteralPath (Join-Path $siblingRaceDir 'firefox-r1-ownership.json') -Encoding UTF8

        # TP7: Verify same_session_for_phases is 'not_measured' when phase 1 fails before phase 2
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $ws7 = New-MockTwoPhaseWorkspace -Name 'ws-tp7-unrun' -FixtureLabel 'firefox-r1'
        $st7 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $res7 = Invoke-GuardedTwoPhaseRun `
            -RepoRoot $ws7.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'tp7-unrun' `
            -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $st7.Opened = $true; $st7.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st7.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st7.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $st7 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St -ForegroundInTargetTree $false) })
        Assert-Equal $res7.ExitCode 3 "tp7 precondition fail exits 3"
        Assert-Equal $res7.Receipt['planned_same_session'] $true "tp7 planned_same_session=true"
        Assert-Equal $res7.Receipt['both_phases_attempted'] $false "tp7 both_phases_attempted=false"
        Assert-Equal $res7.Receipt['same_session_for_phases'] 'not_measured' "tp7 same_session_for_phases='not_measured'"
        Assert-Equal (Get-Content -LiteralPath (Join-Path $siblingRaceDir 'firefox-r1-ownership.json') -Raw -Encoding UTF8).Trim() 'OTHER_SESSION_SEED' "tp9 sibling concurrent session dir untouched"
    }

    Invoke-Control 'twophase_isolated_single_line_mutants' {
        Import-TwoPhaseHarnessFunctions
        $tks = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($twophasePath, [ref]$tks, [ref]$errs)
        Assert-Equal $errs.Count 0 "twophase parses cleanly for mutants"
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $fixLblAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-FixtureLabel' }, $true) | Select-Object -First 1
        $p1PayAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-Phase1PreparePayload' }, $true) | Select-Object -First 1
        $rvbAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Read-VerifiedRetryDriverBuffer' }, $true) | Select-Object -First 1
        $compGenAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'New-CompositePhase2DriverText' }, $true) | Select-Object -First 1
        $preRunAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Assert-CompositePhase2DriverBeforeRun' }, $true) | Select-Object -First 1
        $gateOutAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-GuardedGateOutcome' }, $true) | Select-Object -First 1
        $gateWaitAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GateProcessWithDeadline' }, $true) | Select-Object -First 1
        $linkAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Assert-FileSafeSingleLink' }, $true) | Select-Object -First 1
        $stageAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GuardedRunCodeStage' }, $true) | Select-Object -First 1
        $invAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-GuardedTwoPhaseRun' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $fixLblAst -and $null -ne $p1PayAst -and $null -ne $rvbAst -and $null -ne $compGenAst -and $null -ne $preRunAst -and $null -ne $gateOutAst -and $null -ne $gateWaitAst -and $null -ne $linkAst -and $null -ne $stageAst -and $null -ne $invAst) "all mutant target ASTs found"

        $sid = '11111111-2222-4333-8444-555555555555'
        $rid = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee'
        $timeOrigin = 1764527890123.5
        $p1PassJson = (@{ ok = $true; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid }; document_time_origin = $timeOrigin } | ConvertTo-Json -Depth 4 -Compress)
        $p2PassJson = (@{ ok = $true; document_time_origin = $timeOrigin; full_payload_same = $true; request_id_same = $true; rpc_status = 200 } | ConvertTo-Json -Compress)
        $mP1Pass = Join-Path $scratchDir 'mut-p1-pass.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$p1PassJson'`r`n" | Set-Content -LiteralPath $mP1Pass -Encoding UTF8
        $mP2Pass = Join-Path $scratchDir 'mut-p2-pass.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$p2PassJson'`r`n" | Set-Content -LiteralPath $mP2Pass -Encoding UTF8
        $makeMutSnap = { param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }

        # Mutant 1: Drop firefox-only regex
        $fixPat = '\$FixtureLabel\s*-cmatch\s*''\\Afirefox\(-r\[123\]\)\?\\z'''
        Assert-Equal ([regex]::Matches($fixLblAst.Extent.Text, $fixPat)).Count 1 "exact single FixtureLabel regex"
        $mutFixText = ($fixLblAst.Extent.Text -replace 'function\s+Test-FixtureLabel', 'function Test-FixtureLabelMut') -replace $fixPat, '($FixtureLabel -cmatch ''\A(edge|firefox)(-r[123])?\z'')'
        . ([scriptblock]::Create($mutFixText))
        Assert-Equal (Test-FixtureLabelMut -FixtureLabel 'edge-r1') $true "mutant dropping firefox-only check accepts edge-r1"

        # Mutant 2: Drop payload Count -ne 3 check
        $payCntPat = '\$payload\.Count\s*-ne\s*3'
        Assert-Equal ([regex]::Matches($p1PayAst.Extent.Text, $payCntPat)).Count 1 "exact single payload.Count -ne 3 check"
        $mutPayText = ($p1PayAst.Extent.Text -replace 'function\s+Test-Phase1PreparePayload', 'function Test-Phase1PreparePayloadMut') -replace $payCntPat, '$false'
        . ([scriptblock]::Create($mutPayText))
        Assert-Equal (Test-Phase1PreparePayloadMut -ParsedObject @{ ok = $true; document_time_origin = 1000.5; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid; extra = 'leak' } }).valid $true "mutant dropping payload.Count=3 leaks extra key"

        # Mutant 3: Drop Phase 1 stage_verdict -cne 'PASS' gate
        $p1GatePat = 'if\s*\(\$phase1Res\.stage_verdict\s*-cne\s*''PASS''\)'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $p1GatePat)).Count 1 "exact single phase1 PASS gate"
        $mutP1GateText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedTwoPhaseRun', 'function Invoke-GuardedTwoPhaseRunMutP1Gate') -replace $p1GatePat, 'if ($false)'
        . ([scriptblock]::Create($mutP1GateText))
        $wsM3 = New-MockTwoPhaseWorkspace -Name 'ws-mut-p1gate' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stM3 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m3GateCalled = @{ Value = $false }
        $null = Invoke-GuardedTwoPhaseRunMutP1Gate `
            -RepoRoot $wsM3.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'mut-p1gate' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM3.Opened = $true; $stM3.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM3.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM3.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mP1Pass) -WorkDir $W) }; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mP2Pass) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap -InjectedSnapshotState $stM3 `
            -InjectedObserverRunner ({ param($St, $P, $M, $T, $Ph) if ($Ph -ceq 'phase1' -and $St -ceq 'during_probe') { return (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true) }; return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({ param($Act, $Ar, $W, $To, $Fix) $m3GateCalled.Value = $true; if ($Act -ceq 'offline') { Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $W -FixtureLabel $Fix -TemplatePath $wsM3.TemplatePath }; return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage $Act); TimedOut = $false; CleanupOk = $true } })
        Assert-Equal $m3GateCalled.Value $true "mutant dropping Phase 1 PASS gate leaks offline gate despite Phase 1 occlusion"

        # Mutant 4: Drop offline gate_ok check
        $offGatePat = 'if\s*\(-not\s*\$offlineGate\.gate_ok\)'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $offGatePat)).Count 1 "exact single offline gate_ok check"
        $mutOffText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedTwoPhaseRun', 'function Invoke-GuardedTwoPhaseRunMutOff') -replace $offGatePat, 'if ($false)'
        . ([scriptblock]::Create($mutOffText))
        $wsM4 = New-MockTwoPhaseWorkspace -Name 'ws-mut-off' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stM4 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m4P2Ran = @{ Value = $false }
        $null = Invoke-GuardedTwoPhaseRunMutOff `
            -RepoRoot $wsM4.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'mut-off' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM4.Opened = $true; $stM4.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM4.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM4.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mP1Pass) -WorkDir $W) }; $m4P2Ran.Value = $true; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mP2Pass) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap -InjectedSnapshotState $stM4 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({ param($Act, $Ar, $W, $To, $Fix) if ($Act -ceq 'offline') { Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $W -FixtureLabel $Fix -TemplatePath $wsM4.TemplatePath; return [pscustomobject]@{ ExitCode = 1; Output = 'fail'; TimedOut = $false; CleanupOk = $true } }; return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage 'completed'); TimedOut = $false; CleanupOk = $true } })
        Assert-Equal $m4P2Ran.Value $true "mutant dropping offline gate_ok wrongly starts Phase 2"

        # Mutant 5: Drop the first Phase 2 check, with only that sample unfit.
        $p2PrePat = '\(-not\s*\$phase2PreconditionCheck\.passed\)'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $p2PrePat)).Count 1 "exact single Phase 2 precondition check"
        $mutP2PreText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedTwoPhaseRun', 'function Invoke-GuardedTwoPhaseRunMutP2Pre') -replace $p2PrePat, '($false)'
        . ([scriptblock]::Create($mutP2PreText))
        $wsM5 = New-MockTwoPhaseWorkspace -Name 'ws-mut-p2pre' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stM5 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m5Phase2Checks = @{ Count = 0 }
        $m5Res = Invoke-GuardedTwoPhaseRunMutP2Pre `
            -RepoRoot $wsM5.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'mut-p2pre' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM5.Opened = $true; $stM5.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM5.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM5.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mP1Pass) -WorkDir $W) }; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mP2Pass) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap -InjectedSnapshotState $stM5 `
            -InjectedObserverRunner ({
                param($St, $P, $M, $T, $Ph)
                if ($Ph -ceq 'phase2' -and $St -ceq 'after_open') {
                    $m5Phase2Checks.Count++
                    return (New-MockObserverSample -StageName $St -ForegroundInTargetTree ($m5Phase2Checks.Count -gt 1))
                }
                return (New-MockObserverSample -StageName $St)
            }) `
            -InjectedGateRunner ({ param($Act, $Ar, $W, $To, $Fix) if ($Act -ceq 'offline') { Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $W -FixtureLabel $Fix -TemplatePath $wsM5.TemplatePath }; return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage $Act); TimedOut = $false; CleanupOk = $true } })
        Assert-Equal $m5Res.Receipt['verdict'] 'PASS' "TP8 mutant dropping the first Phase 2 precondition wrongly yields PASS"

        # Mutant 6: Drop during-run occlusion check
        $durOccPat = 'if\s*\(\$obsRollup\.any_occluder_during_probe\s*-eq\s*\$true\)'
        Assert-Equal ([regex]::Matches($stageAst.Extent.Text, $durOccPat)).Count 1 "exact single during-run occluder check"
        $mutStageOccText = ($stageAst.Extent.Text -replace 'function\s+Invoke-GuardedRunCodeStage', 'function Invoke-GuardedRunCodeStageMutOcc') -replace $durOccPat, 'if ($false)'
        . ([scriptblock]::Create($mutStageOccText))
        $mutInvStageText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedTwoPhaseRun', 'function Invoke-GuardedTwoPhaseRunMutStageOcc') -replace 'Invoke-GuardedRunCodeStage', 'Invoke-GuardedRunCodeStageMutOcc'
        . ([scriptblock]::Create($mutInvStageText))
        $wsM6 = New-MockTwoPhaseWorkspace -Name 'ws-mut-dur-occ' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stM6 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m6Res = Invoke-GuardedTwoPhaseRunMutStageOcc `
            -RepoRoot $wsM6.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'mut-dur-occ' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM6.Opened = $true; $stM6.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM6.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM6.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mP1Pass) -WorkDir $W) }; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mP2Pass) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap -InjectedSnapshotState $stM6 `
            -InjectedObserverRunner ({ param($St, $P, $M, $T, $Ph) if ($Ph -ceq 'phase2' -and $St -ceq 'during_probe') { return (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true) }; return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({ param($Act, $Ar, $W, $To, $Fix) if ($Act -ceq 'offline') { Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $W -FixtureLabel $Fix -TemplatePath $wsM6.TemplatePath }; return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage $Act); TimedOut = $false; CleanupOk = $true } })
        Assert-Equal $m6Res.Receipt['verdict'] 'PASS' "mutant dropping during-run occlusion wrongly yields PASS"

        # Mutant 7a/7b: Drop completed gate_ok / Drop gate ExitCode -ne 0
        $compGatePat = 'if\s*\(-not\s*\$completedGate\.gate_ok\)'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $compGatePat)).Count 1 "exact single completed gate_ok check"
        $mutCompText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedTwoPhaseRun', 'function Invoke-GuardedTwoPhaseRunMutComp') -replace $compGatePat, 'if ($false)'
        . ([scriptblock]::Create($mutCompText))
        $wsM7 = New-MockTwoPhaseWorkspace -Name 'ws-mut-comp' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stM7 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m7Res = Invoke-GuardedTwoPhaseRunMutComp `
            -RepoRoot $wsM7.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'mut-comp' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM7.Opened = $true; $stM7.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM7.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM7.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*-prepare.js') { return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mP1Pass) -WorkDir $W) }; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mP2Pass) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap -InjectedSnapshotState $stM7 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({ param($Act, $Ar, $W, $To, $Fix) if ($Act -ceq 'offline') { Write-MockGateOutputsInWorkDir -Action 'offline' -WorkDir $W -FixtureLabel $Fix -TemplatePath $wsM7.TemplatePath; return [pscustomobject]@{ ExitCode = 0; Output = (New-GateJsonString -Stage 'offline'); TimedOut = $false; CleanupOk = $true } }; return [pscustomobject]@{ ExitCode = 1; Output = 'completed fail'; TimedOut = $false; CleanupOk = $true } })
        Assert-True ($m7Res.Receipt['verdict'] -cne 'FAIL' -and $null -eq $m7Res.Receipt['case_error']) "mutant dropping completed gate_ok loses FAIL"

        $gateExitPat = 'if\s*\(\$ExitCode\s*-ne\s*0\)'
        Assert-Equal ([regex]::Matches($gateOutAst.Extent.Text, $gateExitPat)).Count 1 "exact single ExitCode -ne 0 check"
        $mutGateExitText = ($gateOutAst.Extent.Text -replace 'function\s+Test-GuardedGateOutcome', 'function Test-GuardedGateOutcomeMutExit') -replace $gateExitPat, 'if ($false)'
        . ([scriptblock]::Create($mutGateExitText))
        Assert-Equal (Test-GuardedGateOutcomeMutExit -ExpectedAction 'completed' -ExpectedFixtureLabel 'firefox-r1' -ExitCode 1 -TimedOut $false -CleanupOk $true -RawOutput (New-GateJsonString -Stage 'completed')).gate_ok $true "mutant dropping ExitCode!=0 leaks gate_ok"

        # Mutant 8: Drop close in finally
        $closeFinallyPat = 'finally\s*\{\s*if\s*\(\$sessionAttempted\)\s*\{'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $closeFinallyPat)).Count 1 "exact single finally close gate"
        $mutCloseText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedTwoPhaseRun', 'function Invoke-GuardedTwoPhaseRunMutClose') -replace $closeFinallyPat, 'finally { if ($false -and $sessionAttempted) {'
        . ([scriptblock]::Create($mutCloseText))
        $wsM8 = New-MockTwoPhaseWorkspace -Name 'ws-mut-close' -FixtureLabel 'firefox-r1'
        $m8Log = [System.Collections.Generic.List[string]]::new()
        $null = Invoke-GuardedTwoPhaseRunMutClose -RepoRoot $wsM8.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'mut-close' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false -InjectedCliRunner ({ param($A) [void]$m8Log.Add($A); return [pscustomobject]@{ ExitCode = 1; Output = 'open fail'; TimedOut = $false; CleanupOk = $true } }) -InjectedProcessSnapshot ({ return @() }) -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) })
        Assert-True ($m8Log -notcontains 'close') "mutant dropping finally close skips close"

        # Mutant 9: Bypass gate stdout allowlist
        $normGatePat = 'stdout_normalized\s*=\s*\$normalized'
        Assert-Equal ([regex]::Matches($gateOutAst.Extent.Text, $normGatePat)).Count 1 "exact single normalized gate stdout assignment"
        $mutGateOutText = ($gateOutAst.Extent.Text -replace 'function\s+Test-GuardedGateOutcome', 'function Test-GuardedGateOutcomeMutRaw') -replace $normGatePat, 'stdout_normalized = $obj'
        . ([scriptblock]::Create($mutGateOutText))
        $mutGateOut = Test-GuardedGateOutcomeMutRaw -ExpectedAction 'offline' -ExpectedFixtureLabel 'firefox-r1' -ExitCode 0 -TimedOut $false -CleanupOk $true -RawOutput (New-GateJsonString -Stage 'offline' -Overrides @{ secret_raw = 'CANARY_GATE_LEAK_999' })
        Assert-True (($mutGateOut.stdout_normalized | ConvertTo-Json -Compress).Contains('CANARY_GATE_LEAK_999')) "mutant bypassing gate allowlist leaks canary"

        # Mutant 10: Bypass minimal 3-key handoff_json
        $handoffSerPat = '\$handoffJson\s*=\s*\$handoffObj\s*\|\s*ConvertTo-Json\s*-Depth\s*4\s*-Compress'
        Assert-Equal ([regex]::Matches($p1PayAst.Extent.Text, $handoffSerPat)).Count 1 "exact single minimal prepare handoff serialization"
        $mutP1HandoffText = ($p1PayAst.Extent.Text -replace 'function\s+Test-Phase1PreparePayload', 'function Test-Phase1PreparePayloadMutRaw') -replace $handoffSerPat, '$handoffJson = $ParsedObject | ConvertTo-Json -Depth 4 -Compress'
        . ([scriptblock]::Create($mutP1HandoffText))
        $mutP1Handoff = Test-Phase1PreparePayloadMutRaw -ParsedObject @{ ok = $true; document_time_origin = 1000.5; FIRST_COMPLETE_PAYLOAD = @{ p_session_id = $sid; p_expected_version = 2; p_request_id = $rid }; secret_extra = 'CANARY_HANDOFF_LEAK' }
        Assert-True ($mutP1Handoff.handoff_json.Contains('CANARY_HANDOFF_LEAK')) "mutant bypassing minimal handoff leaks canary"

        # TP1 Mutant: Drop assertDocumentUnchanged() call inside New-CompositePhase2DriverText -> loses pre-retry/pre-confirm guard
        $tp1CompPat = 'await\s+assertDocumentUnchanged\(\);'
        Assert-Equal ([regex]::Matches($compGenAst.Extent.Text, $tp1CompPat)).Count 3 "document checks at preamble, before click, and after click"
        $mutTp1CompText = ($compGenAst.Extent.Text -replace 'function\s+New-CompositePhase2DriverText', 'function New-CompositePhase2DriverTextMut') -replace $tp1CompPat, '/*MUT_DROPPED*/'
        . ([scriptblock]::Create($mutTp1CompText))
        $mutatedComp = New-CompositePhase2DriverTextMut -RetryDriverText "async page => ({ ok: true })`n" -ExpectedDocumentTimeOrigin $timeOrigin
        Assert-True (-not $mutatedComp.Contains('await assertDocumentUnchanged();')) "TP1 mutant drops assertDocumentUnchanged calls in generated composite JS"

        # TP2 Mutant A: Drop actualNorm -cne expectedNorm in Read-VerifiedRetryDriverBuffer -> bogus retry.js passes & gets hashed as valid
        $tp2BufPat = 'if\s*\(\(\$expectedNorm\s*-ceq\s*\$tplNorm\)\s*-or\s*\(\$actualNorm\s*-cne\s*\$expectedNorm\)\)'
        Assert-Equal ([regex]::Matches($rvbAst.Extent.Text, $tp2BufPat)).Count 1 "exact single Read-VerifiedRetryDriverBuffer template compare"
        $mutTp2BufText = ($rvbAst.Extent.Text -replace 'function\s+Read-VerifiedRetryDriverBuffer', 'function Read-VerifiedRetryDriverBufferMut') -replace $tp2BufPat, 'if ($false)'
        . ([scriptblock]::Create($mutTp2BufText))
        $wsMutTp2A = New-MockTwoPhaseWorkspace -Name 'ws-mut-tp2a' -FixtureLabel 'firefox-r1' -SessionId $sid
        [System.IO.File]::WriteAllText($wsMutTp2A.RetryJs, "async page => ({ ok: true })`n", [System.Text.UTF8Encoding]::new($false))
        $tplBytesM = [System.IO.File]::ReadAllBytes($wsMutTp2A.TemplatePath)
        $prepBytesM = [System.Text.UTF8Encoding]::new($false).GetBytes(($p1PassJson + "`n"))
        $mutRvbRes = Read-VerifiedRetryDriverBufferMut -TemplateBytes $tplBytesM -PrepareLogBytes $prepBytesM -RetryDriverPath $wsMutTp2A.RetryJs -ExpectedDirFull $wsMutTp2A.LifecycleDir -OwnershipJsonPath $wsMutTp2A.OwnershipJson
        Assert-Equal $mutRvbRes.valid $true "TP2 Mutant A dropping template check accepts bogus retry.js"

        # TP2 Mutant B: Drop embedded SHA compare in Assert-CompositePhase2DriverBeforeRun -> forged embedded retry runs
        $tp2EmbPat = 'if\s*\(\$embeddedSha\s*-cne\s*\$ExpectedRetrySha256\)'
        Assert-Equal ([regex]::Matches($preRunAst.Extent.Text, $tp2EmbPat)).Count 1 "exact single TP2 embedded SHA check in Assert-CompositePhase2DriverBeforeRun"
        $mutTp2EmbText = ($preRunAst.Extent.Text -replace 'function\s+Assert-CompositePhase2DriverBeforeRun', 'function Assert-CompositePhase2DriverBeforeRunMut') -replace $tp2EmbPat, 'if ($false)'
        . ([scriptblock]::Create($mutTp2EmbText))
        $tp2MutDir = Join-Path $scratchDir 'tp2-mutb-dir'
        New-Item -ItemType Directory -Force -Path $tp2MutDir | Out-Null
        $fakeComp = Join-Path $tp2MutDir 'fake-composite.js'
        $fakeCompTxt = "async page => { const f = (/*BH07_RETRY_START*/async page => ({ evil: true })/*BH07_RETRY_END*/); return await f(page); }`n"
        [System.IO.File]::WriteAllText($fakeComp, $fakeCompTxt, [System.Text.UTF8Encoding]::new($false))
        $fakeCompSha = Get-FileSha256Lower -FilePath $fakeComp
        $mutPreRunRes = Assert-CompositePhase2DriverBeforeRunMut -CompositeDriverFullPath $fakeComp -RunSubDirFull $tp2MutDir -ExpectedCompositeSha256 $fakeCompSha -ExpectedRetrySha256 '0000000000000000000000000000000000000000000000000000000000000000'
        Assert-Equal $mutPreRunRes.valid $true "TP2 Mutant B dropping embedded SHA check misses altered embedded retry body"

        # TP3 Mutant: Drop finalGateExitUtc -gt gateDeadline
        $tp3Pat = 'if\s*\(\$finalGateExitUtc\s*-gt\s*\$gateDeadline\)'
        Assert-Equal ([regex]::Matches($gateWaitAst.Extent.Text, $tp3Pat)).Count 1 "exact single TP3 gate deadline check"
        $mutTp3Text = ($gateWaitAst.Extent.Text -replace 'function\s+Invoke-GateProcessWithDeadline', 'function Invoke-GateProcessWithDeadlineMut') -replace $tp3Pat, 'if ($false)'
        . ([scriptblock]::Create($mutTp3Text))
        $tp3MutTarget = Join-Path $scratchDir 'mut-tp3-target.txt'
        $tp3MutDone = Join-Path $scratchDir 'mut-tp3-done.flag'
        if (Test-Path -LiteralPath $tp3MutDone) { Remove-Item -LiteralPath $tp3MutDone -Force }
        $tp3MutScript = Join-Path $scratchDir 'mut-tp3-late.ps1'
        $tp3Out = New-GateJsonString -Stage 'completed'
        "`$tTarget = [datetime]::Parse((Get-Content -LiteralPath '$tp3MutTarget' -Raw).Trim()).ToUniversalTime()`r`nwhile ([datetime]::UtcNow -lt `$tTarget) { Start-Sleep -Milliseconds 25 }`r`n[System.IO.File]::WriteAllText('$tp3MutDone', 'done')`r`nWrite-Output '$tp3Out'`r`nexit 0`r`n" | Set-Content -LiteralPath $tp3MutScript -Encoding UTF8
        $tp3MutRes = Invoke-GateProcessWithDeadlineMut -Action 'completed' -GateArgv @('python', '-I', 'x', 'completed', 'firefox-r1') -RepoRoot $repoRoot -FixtureLabel 'firefox-r1' -PythonExe 'python' -GateTimeoutSec 1 -InjectedStartGateProcess ({ param($A, $Ag, $W) [System.IO.File]::WriteAllText($tp3MutTarget, [datetime]::UtcNow.AddMilliseconds(1250).ToString('o')); return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $tp3MutScript) -WorkDir $W) }) -InjectedGatePoll ({ $cap = [datetime]::UtcNow.AddSeconds(5); while ((-not (Test-Path -LiteralPath $tp3MutDone)) -and ([datetime]::UtcNow -lt $cap)) { Start-Sleep -Milliseconds 25 }; Start-Sleep -Milliseconds 200 })
        Assert-Equal $tp3MutRes.TimedOut $false "TP3 mutant dropping ExitTime check misses late exit"

        # TP4 Mutant A: Drop NumberOfLinks -ne 1 check
        $tp4Pat = 'if\s*\(\$linkCount\s*-ne\s*1\)'
        Assert-Equal ([regex]::Matches($linkAst.Extent.Text, $tp4Pat)).Count 1 "exact single TP4 linkCount check"
        $mutTp4Text = ($linkAst.Extent.Text -replace 'function\s+Assert-FileSafeSingleLink', 'function Assert-FileSafeSingleLinkMut') -replace $tp4Pat, 'if ($false)'
        . ([scriptblock]::Create($mutTp4Text))
        $hlDir = Join-Path $scratchDir 'tp4-mut-dir'
        New-Item -ItemType Directory -Force -Path $hlDir | Out-Null
        $hlTarget = Join-Path $hlDir 'target.txt'
        $hlAlias = Join-Path $hlDir 'alias.txt'
        'hello' | Set-Content -LiteralPath $hlTarget -Encoding UTF8
        New-Item -ItemType HardLink -Path $hlAlias -Target $hlTarget | Out-Null
        $tp4MutAccepted = $false
        try {
            $null = Assert-FileSafeSingleLinkMut -FilePath $hlAlias -ExpectedDirFull $hlDir -ErrorCode 'GUARD_INVALID_HANDOFF_PATH'
            $tp4MutAccepted = $true
        } catch {}
        Assert-True $tp4MutAccepted "TP4 mutant A dropping linkCount accepts NTFS hardlink"

        # TP4 Mutant B: Replace isolated -GateWorkDir $gateWorkDirFull -> -GateWorkDir $RepoRoot -> gate runs directly against shared repoRoot!
        $tp4IsoPat = '-GateWorkDir\s+\$gateWorkDirFull'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $tp4IsoPat)).Count 2 "exact two -GateWorkDir `$gateWorkDirFull calls (offline & completed)"
        $mutTp4IsoText = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedTwoPhaseRun', 'function Invoke-GuardedTwoPhaseRunMutTp4Iso') -replace $tp4IsoPat, '-GateWorkDir $RepoRoot'
        . ([scriptblock]::Create($mutTp4IsoText))
        $wsMutTp4Iso = New-MockTwoPhaseWorkspace -Name 'ws-mut-tp4iso' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stMutTp4Iso = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $seenGateWdMut = [System.Collections.Generic.List[string]]::new()
        $null = Invoke-GuardedTwoPhaseRunMutTp4Iso `
            -RepoRoot $wsMutTp4Iso.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'mut-tp4iso' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stMutTp4Iso.Opened = $true; $stMutTp4Iso.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stMutTp4Iso.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stMutTp4Iso.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $mP1Pass) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeMutSnap -InjectedSnapshotState $stMutTp4Iso `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedGateRunner ({ param($Act, $Ar, $W, $To, $Fix) [void]$seenGateWdMut.Add($W); return [pscustomobject]@{ ExitCode = 1; Output = 'stop'; TimedOut = $false; CleanupOk = $true } })
        Assert-Equal $seenGateWdMut[0] $wsMutTp4Iso.Root "TP4 Mutant B dropping GateWorkDir isolation runs Python gate against shared RepoRoot"

        # TP5 Mutant: Drop mandatory charges check
        $tp5Pat = 'if\s*\(-not\s*\$obj\.Contains\(''charges''\)\)'
        Assert-Equal ([regex]::Matches($gateOutAst.Extent.Text, $tp5Pat)).Count 1 "exact single TP5 mandatory charges check"
        $mutTp5Text = ($gateOutAst.Extent.Text -replace 'function\s+Test-GuardedGateOutcome', 'function Test-GuardedGateOutcomeMutTp5') -replace $tp5Pat, 'if ($false)'
        . ([scriptblock]::Create($mutTp5Text))
        Assert-Equal (Test-GuardedGateOutcomeMutTp5 -ExpectedAction 'offline' -ExpectedFixtureLabel 'firefox-r1' -ExitCode 0 -TimedOut $false -CleanupOk $true -RawOutput (New-GateJsonString -Stage 'offline' -RemoveKeys @('charges'))).gate_ok $true "TP5 mutant leaks gate_ok"

        # TP7 Mutant: Force same_session_for_phases = $true
        $tp7Pat = 'same_session_for_phases\s*=\s*if\s*\(\$bothPhasesAttempted\)\s*\{[^}]+\}\s*else\s*\{\s*''not_measured''\s*\}'
        Assert-Equal ([regex]::Matches($invAst.Extent.Text, $tp7Pat)).Count 1 "exact single TP7 same_session_for_phases conditional"
        $mutTp7Text = ($invAst.Extent.Text -replace 'function\s+Invoke-GuardedTwoPhaseRun', 'function Invoke-GuardedTwoPhaseRunMutTp7') -replace $tp7Pat, 'same_session_for_phases = $true'
        . ([scriptblock]::Create($mutTp7Text))
        $wsMutTp7 = New-MockTwoPhaseWorkspace -Name 'ws-mut-tp7' -FixtureLabel 'firefox-r1' -SessionId $sid
        $stMutTp7 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $tp7MutRes = Invoke-GuardedTwoPhaseRunMutTp7 -RepoRoot $wsMutTp7.Root -FixtureLabel 'firefox-r1' -Mode 'precondition' -Label 'mut-tp7' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -GateTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -DryRun:$false -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stMutTp7.Opened = $true; $stMutTp7.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stMutTp7.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stMutTp7.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) -InjectedProcessSnapshot $makeMutSnap -InjectedSnapshotState $stMutTp7 -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St -ForegroundInTargetTree $false) })
        Assert-Equal $tp7MutRes.Receipt['same_session_for_phases'] $true "TP7 mutant marks unrun session same_session_for_phases=true"
    }
} finally {
    if (Test-Path -LiteralPath $scratchDir) {
        Remove-Item -LiteralPath $scratchDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$shaBlock = [ordered]@{
    common            = if (Test-Path -LiteralPath $commonPath) { Get-FileSha256Lower -FilePath $commonPath } else { $null }
    guarded_run       = if (Test-Path -LiteralPath $guardedRunPath) { Get-FileSha256Lower -FilePath $guardedRunPath } else { $null }
    guarded_controls  = if (Test-Path -LiteralPath $guardedControlsPath) { Get-FileSha256Lower -FilePath $guardedControlsPath } else { $null }
    twophase          = if (Test-Path -LiteralPath $twophasePath) { Get-FileSha256Lower -FilePath $twophasePath } else { $null }
    twophase_controls = Get-FileSha256Lower -FilePath $PSCommandPath
    observer          = if (Test-Path -LiteralPath $observerPath) { Get-FileSha256Lower -FilePath $observerPath } else { $null }
    repro             = if (Test-Path -LiteralPath $reproPath) { Get-FileSha256Lower -FilePath $reproPath } else { $null }
    handoff           = if (Test-Path -LiteralPath $handoffPath) { Get-FileSha256Lower -FilePath $handoffPath } else { $null }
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
