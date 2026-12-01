$ErrorActionPreference = 'Stop'

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$commonPath = Join-Path $PSScriptRoot 'firefox_headed_common.ps1'
$guardedRunPath = Join-Path $PSScriptRoot 'firefox_headed_guarded_run.ps1'
$twophasePath = Join-Path $PSScriptRoot 'firefox_headed_guarded_twophase.ps1'
$observerPath = Join-Path $PSScriptRoot 'firefox_native_window_observer.ps1'
$osClipPath = Join-Path $PSScriptRoot 'firefox_headed_os_clipboard.ps1'
$templateJsPath = Join-Path $PSScriptRoot 'web_copy_os_clipboard_scenario.js'

$runToken = [guid]::NewGuid().ToString('N').Substring(0, 12)
$scratchDir = Join-Path $repoRoot ".build\bh07-firefox-os-clipboard-controls-$runToken"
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

function Import-OsClipboardAllFunctions {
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
        'Test-GuardedLabel', 'Test-StrictGuardedConfig', 'Get-GuardedModeConfigSpec',
        'Test-GuardedObserverSampleSchema', 'Test-GuardedCompleteObserverSample',
        'Test-GuardedPreconditionSample', 'ConvertFrom-GuardedRunCodeOutput',
        'New-GuardedNormalizedDriverResult', 'New-GuardedAbortedDriverOutcome',
        'Write-GuardedNormalizedDriverLog', 'Test-GuardedDriverOutcome'
    )
    Import-ScriptFunctionsFromAst -ScriptPath $twophasePath -FunctionNames @(
        'Initialize-SingleLinkCheckType', 'Get-WindowsFileLinkCount', 'Assert-FileSafeSingleLink',
        'Write-HandoffFileExclusiveNoAlias', 'Resolve-GuardedNonReparseLeafFile',
        'Test-PositiveFiniteNumber', 'Invoke-GuardedRunCodeStage', 'New-UnrunPhaseReceipt'
    )
    Import-ScriptFunctionsFromAst -ScriptPath $osClipPath -FunctionNames @(
        'Initialize-OsClipboardWin32Type', 'Get-DefaultOsClipboardOps',
        'Read-ExpectedReceiverConfig', 'New-OsClipboardStepDriverBytes',
        'Test-CohostClipboardOracle', 'Test-GuestClipboardOracle',
        'Test-OsClipboardDriverPayload', 'New-UnrunClipboardBlock',
        'New-UnrunOsClipboardStepReceipt', 'Invoke-OsClipboardStep', 'Invoke-OsClipboardRun'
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

function New-MockOsClipWorkspace {
    param(
        [string]$Name,
        [hashtable]$ExpectedReceiver = $null,
        [switch]$OmitExpectedReceiver,
        [switch]$OmitTemplate
    )
    $mockRoot = Join-Path $scratchDir $Name
    $scriptsDir = Join-Path $mockRoot 'scripts\bh07_browser'
    $lcDir = Join-Path $mockRoot '.build\web-lifecycle-20261113'
    New-Item -ItemType Directory -Force -Path $scriptsDir, $lcDir | Out-Null

    Copy-Item -LiteralPath $commonPath -Destination (Join-Path $scriptsDir 'firefox_headed_common.ps1') -Force
    Copy-Item -LiteralPath $guardedRunPath -Destination (Join-Path $scriptsDir 'firefox_headed_guarded_run.ps1') -Force
    Copy-Item -LiteralPath $twophasePath -Destination (Join-Path $scriptsDir 'firefox_headed_guarded_twophase.ps1') -Force
    Copy-Item -LiteralPath $observerPath -Destination (Join-Path $scriptsDir 'firefox_native_window_observer.ps1') -Force
    Copy-Item -LiteralPath $osClipPath -Destination (Join-Path $scriptsDir 'firefox_headed_os_clipboard.ps1') -Force
    if (-not $OmitTemplate) {
        Copy-Item -LiteralPath $templateJsPath -Destination (Join-Path $scriptsDir 'web_copy_os_clipboard_scenario.js') -Force
    }

    $expectedPath = Join-Path $lcDir 'copy-qr-private-expected.json'
    if (-not $OmitExpectedReceiver) {
        $recv = if ($null -ne $ExpectedReceiver) {
            $ExpectedReceiver
        } else {
            [ordered]@{
                bank_code      = 'VCB'
                account_number = '0123456789'
                account_name   = 'NGUYEN VAN TEST'
                reference      = 'BH07 TEST REF 99'
            }
        }
        [System.IO.File]::WriteAllText($expectedPath, ($recv | ConvertTo-Json -Depth 2), [System.Text.UTF8Encoding]::new($false))
    }

    return [pscustomobject]@{
        Root             = $mockRoot
        ScriptsDir       = $scriptsDir
        LifecycleDir     = $lcDir
        HarnessPath      = (Join-Path $scriptsDir 'firefox_headed_os_clipboard.ps1')
        TemplatePath     = (Join-Path $scriptsDir 'web_copy_os_clipboard_scenario.js')
        ExpectedJsonPath = $expectedPath
    }
}

function New-MockClipboardAdapter {
    param([uint64]$InitialSeq = 100)
    $state = [hashtable]::Synchronized(@{
        Text          = $null
        Seq           = $InitialSeq
        SetCalls      = 0
        GetCalls      = 0
        ClearCalls    = 0
        ThrowOnGet    = $false
        ThrowOnSeq    = $false
        ThrowOnSet    = $false
        ThrowOnClear  = $false
        StickyOnClear = $false
        FailAfterSet  = $false
    })
    $ops = [ordered]@{
        GetText = {
            $state.GetCalls++
            if ($state.ThrowOnGet) { throw 'Simulated clipboard GetText error' }
            return $state.Text
        }.GetNewClosure()
        SetText = {
            param([string]$Value)
            $state.SetCalls++
            if ($state.ThrowOnSet) { throw 'Simulated clipboard SetText error' }
            $state.Text = if ($state.FailAfterSet) { 'WRONG_SENTINEL_READBACK' } else { $Value }
            $state.Seq++
        }.GetNewClosure()
        Clear   = {
            $state.ClearCalls++
            if ($state.ThrowOnClear) { throw 'Simulated clipboard Clear error' }
            if (-not $state.StickyOnClear) {
                $state.Text = $null
            }
            $state.Seq++
        }.GetNewClosure()
        GetSeq  = {
            if ($state.ThrowOnSeq) { throw 'Simulated GetClipboardSequenceNumber error' }
            return [uint64]$state.Seq
        }.GetNewClosure()
    }
    return [pscustomobject]@{
        State = $state
        Ops   = $ops
    }
}

function New-ValidCohostClipboardText {
    $peopleEmoji = [char]::ConvertFromUtf32(0x1F465)
    $lines = @(
        (([char]::ConvertFromUtf32(0x1F3F8)) + ' T' + [char]0x1ED5 + 'ng k' + [char]0x1EBF + 't: UI Flow Session published to complete')
        ($peopleEmoji + ' C' + [char]0x00F3 + ' m' + [char]0x1EB7 + 't: 2 ' + [char]0x00B7 + ' V' + [char]0x1EAF + 'ng: 0 ' + [char]0x00B7 + ' ' + [char]0x0110 + [char]0x00E3 + ' x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n: 2')
    )
    return ($lines -join "`n")
}

try {
    Invoke-Control 'osclip_cli_params_mode_outdir_and_expected_receiver_guards' {
        $wsDryNoRecv = New-MockOsClipWorkspace -Name 'ws-dry-norecv' -OmitExpectedReceiver
        $dryCohost = Invoke-PwshScript -ScriptPath $wsDryNoRecv.HarnessPath -Arguments @('-DryRun', '-Mode', 'cohost_copy', '-Label', 'dry-ch') -WorkingDirectory $wsDryNoRecv.Root
        Assert-Equal $dryCohost.ExitCode 0 "DryRun cohost_copy exits 0 (stdout=$($dryCohost.StdOut))"
        Assert-Equal $dryCohost.StdErr '' "DryRun cohost_copy no stderr"
        $pCh = $dryCohost.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $pCh['ok'] $true "DryRun cohost ok=true"
        Assert-Equal $pCh['mode'] 'cohost_copy' "DryRun cohost mode"
        Assert-Equal $pCh['same_session_planned'] $false "DryRun cohost same_session_planned=false"
        Assert-Equal $pCh['step1_name'] 'cohost_copy' "DryRun cohost step1_name"
        Assert-Equal $pCh['step2_name'] $null "DryRun cohost step2_name null"
        Assert-True ($null -eq $pCh['config']['browser']['launchOptions']['firefoxUserPrefs']) "DryRun cohost default Firefox config has no firefoxUserPrefs"

        $dryGuestMissing = Invoke-PwshScript -ScriptPath $wsDryNoRecv.HarnessPath -Arguments @('-DryRun', '-Mode', 'guest_qr', '-Label', 'dry-gq') -WorkingDirectory $wsDryNoRecv.Root
        Assert-Equal $dryGuestMissing.ExitCode 0 "DryRun guest_qr succeeds even before copy-qr-private-expected.json is generated"
        $pGqMiss = $dryGuestMissing.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $pGqMiss['expected_receiver_file_present'] $false "DryRun guest_qr marks expected_receiver_file_present=false"
        Assert-Equal $pGqMiss['same_session_planned'] $true "DryRun guest_qr same_session_planned=true"
        Assert-Equal $pGqMiss['step1_name'] 'guest_copy_account' "DryRun guest_qr step1"
        Assert-Equal $pGqMiss['step2_name'] 'guest_copy_reference' "DryRun guest_qr step2"
        Assert-Equal $pGqMiss['step1_run_code_argv'][3] $pGqMiss['step2_run_code_argv'][3] "DryRun guest_qr uses exact same -s=session"

        $wsDryWithRecv = New-MockOsClipWorkspace -Name 'ws-dry-withrecv'
        $dryGuestPresent = Invoke-PwshScript -ScriptPath $wsDryWithRecv.HarnessPath -Arguments @('-DryRun', '-Mode', 'guest_qr', '-Label', 'dry-gqp') -WorkingDirectory $wsDryWithRecv.Root
        Assert-Equal $dryGuestPresent.ExitCode 0 "DryRun guest_qr with valid expected file exits 0"
        $pGqPres = $dryGuestPresent.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $pGqPres['expected_receiver_file_present'] $true "DryRun guest_qr detects expected file present"
        Assert-True (-not $dryGuestPresent.StdOut.Contains('0123456789')) "DryRun output never leaks account_number"
        Assert-True (-not $dryGuestPresent.StdOut.Contains('BH07 TEST REF 99')) "DryRun output never leaks reference"

        # Real directory junction inside .build must fail closed for -OutDir
        $juncParent = Join-Path $wsDryWithRecv.Root '.build\junc-parent'
        New-Item -ItemType Directory -Force -Path $juncParent | Out-Null
        $juncLink = Join-Path $juncParent 'linked-out'
        $juncTarget = Join-Path $scratchDir 'junc-out-target'
        New-Item -ItemType Directory -Force -Path $juncTarget | Out-Null
        try {
            New-Item -ItemType Junction -Path $juncLink -Target $juncTarget | Out-Null
            $juncRes = Invoke-PwshScript -ScriptPath $wsDryWithRecv.HarnessPath -Arguments @('-DryRun', '-Mode', 'cohost_copy', '-OutDir', '.build/junc-parent/linked-out') -WorkingDirectory $wsDryWithRecv.Root
            Assert-True ($juncRes.ExitCode -ne 0) "junction OutDir rejected"
            $juncJson = $juncRes.StdOut | ConvertFrom-Json -AsHashtable
            Assert-Equal $juncJson['error'] 'GUARD_INVALID_OUT_DIR' "junction OutDir enum"
        } finally {
            if (Test-Path -LiteralPath $juncLink) { (Get-Item -LiteralPath $juncLink -Force).Delete() }
        }

        $badCliCases = @(
            @{ Argv = @('-DryRun'); Expected = 'GUARD_MISSING_MODE' },
            @{ Argv = @('-Mode', '', '-DryRun'); Expected = 'GUARD_MISSING_MODE' },
            @{ Argv = @('-Mode', 'Cohost_Copy', '-DryRun'); Expected = 'GUARD_INVALID_MODE' },
            @{ Argv = @('-Mode', 'guest_copy_account', '-DryRun'); Expected = 'GUARD_INVALID_MODE' },
            @{ Argv = @('-Mode', 'precondition', '-DryRun'); Expected = 'GUARD_INVALID_MODE' },
            @{ Argv = @('-Mode', 'pref_off', '-DryRun'); Expected = 'GUARD_INVALID_MODE' },
            @{ Argv = @('-Mode', 'cohost_copy', '-Label', 'BAD_UPPER', '-DryRun'); Expected = 'GUARD_INVALID_LABEL' },
            @{ Argv = @('-Mode', 'cohost_copy', '-OutDir', 'docs/reviews/bh07', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-Mode', 'cohost_copy', '-OutDir', '.build/../scripts', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-Mode', 'cohost_copy', '-ClipboardTimeoutMs', '499', '-DryRun'); Expected = 'GUARD_INVALID_CLIPBOARD_TIMEOUT' },
            @{ Argv = @('-Mode', 'cohost_copy', '-ClipboardTimeoutMs', '15001', '-DryRun'); Expected = 'GUARD_INVALID_CLIPBOARD_TIMEOUT' },
            @{ Argv = @('-Mode', 'cohost_copy', '-ClipboardPollIntervalMs', '49', '-DryRun'); Expected = 'GUARD_INVALID_CLIPBOARD_POLL_INTERVAL' },
            @{ Argv = @('-Mode', 'cohost_copy', '-ClipboardPollIntervalMs', '1001', '-DryRun'); Expected = 'GUARD_INVALID_CLIPBOARD_POLL_INTERVAL' },
            @{ Argv = @('-Mode', 'cohost_copy', '-DriverTimeoutSeconds', '601', '-DryRun'); Expected = 'GUARD_INVALID_DRIVER_TIMEOUT' },
            @{ Argv = @('-Mode', 'cohost_copy', '-Driver', '.build/x.js', '-DryRun'); Expected = 'GUARD_UNEXPECTED_ARGS' },
            @{ Argv = @('-Mode', 'cohost_copy', '-UnknownFlag', 'x', '-DryRun'); Expected = 'GUARD_UNEXPECTED_ARGS' }
        )
        foreach ($tc in $badCliCases) {
            $r = Invoke-PwshScript -ScriptPath $osClipPath -Arguments $tc.Argv
            Assert-True ($r.ExitCode -ne 0) "bad CLI '$($tc.Argv -join ' ')' must exit nonzero"
            Assert-Equal $r.StdErr '' "bad CLI '$($tc.Argv -join ' ')' no raw stderr"
            $j = $r.StdOut | ConvertFrom-Json -AsHashtable
            Assert-Equal $j['ok'] $false "bad CLI '$($tc.Argv -join ' ')' ok=false"
            Assert-Equal $j['error'] $tc.Expected "bad CLI '$($tc.Argv -join ' ')' enum"
        }

        # AST check: $Mode defaults to '' and has no Mandatory attribute
        $tks = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($osClipPath, [ref]$tks, [ref]$errs)
        Assert-Equal $errs.Count 0 "harness parses cleanly"
        $modeParam = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'Mode' } | Select-Object -First 1
        Assert-True ($null -ne $modeParam) "-Mode parameter present"
        Assert-Equal $modeParam.DefaultValue.Value '' "-Mode has empty default"

        # Expected receiver file checks in non-DryRun guest_qr
        Import-OsClipboardAllFunctions
        $threwMissRecv = $false
        try {
            $null = Invoke-OsClipboardRun -RepoRoot $wsDryNoRecv.Root -Mode 'guest_qr' -Label 'miss-recv' -OutDir '.build/out' -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -DryRun:$false -InjectedCliRunner ({ throw 'open must not run when expected json missing' })
        } catch {
            $threwMissRecv = ($_.Exception.Message -eq 'REPRO_GUARD:GUARD_MISSING_EXPECTED_RECEIVER')
        }
        Assert-True $threwMissRecv "missing copy-qr-private-expected.json fails closed before browser open"

        # Hardlink on copy-qr-private-expected.json rejected
        $wsHardRecv = New-MockOsClipWorkspace -Name 'ws-hard-recv' -OmitExpectedReceiver
        $decoyRecv = Join-Path $scratchDir 'decoy-recv.json'
        '{"bank_code":"VCB","account_number":"123","account_name":"A","reference":"R"}' | Set-Content -LiteralPath $decoyRecv -Encoding UTF8
        New-Item -ItemType HardLink -Path $wsHardRecv.ExpectedJsonPath -Target $decoyRecv | Out-Null
        $threwHardRecv = $false
        try {
            $null = Read-ExpectedReceiverConfig -RepoRoot $wsHardRecv.Root -AllowMissing:$false
        } catch {
            $threwHardRecv = ($_.Exception.Message -eq 'REPRO_GUARD:GUARD_INVALID_EXPECTED_RECEIVER')
        }
        Assert-True $threwHardRecv "hardlinked copy-qr-private-expected.json fails closed"

        # Missing key / empty value rejected
        $wsBadRecv = New-MockOsClipWorkspace -Name 'ws-bad-recv' -ExpectedReceiver @{ bank_code = 'VCB'; account_number = ' '; account_name = 'N'; reference = 'R' }
        $threwBadRecv = $false
        try {
            $null = Read-ExpectedReceiverConfig -RepoRoot $wsBadRecv.Root -AllowMissing:$false
        } catch {
            $threwBadRecv = ($_.Exception.Message -eq 'REPRO_GUARD:GUARD_INVALID_EXPECTED_RECEIVER')
        }
        Assert-True $threwBadRecv "whitespace account_number in expected receiver fails closed"
    }

    Invoke-Control 'osclip_precondition_and_during_occlusion_blocks_driver_and_closes' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $unhealthyCases = @(
            @{ Name = 'occluded'; Sample = (New-MockObserverSample -StageName 'after_open' -AnyOccluder $true); Reason = 'WINDOW_OCCLUDED' },
            @{ Name = 'not-foreground'; Sample = (New-MockObserverSample -StageName 'after_open' -ForegroundInTargetTree $false); Reason = 'NOT_FOREGROUND' },
            @{ Name = 'cloaked'; Sample = (New-MockObserverSample -StageName 'after_open' -AnyCloaked $true); Reason = 'WINDOW_CLOAKED' },
            @{ Name = 'minimized'; Sample = (New-MockObserverSample -StageName 'after_open' -AnyIconic $true); Reason = 'WINDOW_MINIMIZED' },
            @{ Name = 'zero-visible'; Sample = (New-MockObserverSample -StageName 'after_open' -AnyZeroVisible $true -EffectivelyShownCount 0); Reason = 'NO_VISIBLE_WINDOW' },
            @{ Name = 'screen-locked'; Sample = (New-MockObserverSample -StageName 'after_open' -InputDesktopAccessible $false -ScreenLockedSuspected $true); Reason = 'DESKTOP_LOCKED' },
            @{ Name = 'desktop-unknown'; Sample = (New-MockObserverSample -StageName 'after_open' -InputDesktopAccessible $null); Reason = 'DESKTOP_LOCK_STATE_UNKNOWN' },
            @{ Name = 'incomplete-data'; Sample = (New-MockObserverSample -StageName 'after_open' -Ok $false -DataComplete $false); Reason = 'OBSERVER_DATA_INCOMPLETE' }
        )

        foreach ($uc in $unhealthyCases) {
            $ws = New-MockOsClipWorkspace -Name "ws-pre-$($uc.Name)"
            $clip = New-MockClipboardAdapter
            $state = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $cliLog = [System.Collections.Generic.List[string]]::new()
            $driverStarted = @{ Value = $false }

            $res = Invoke-OsClipboardRun `
                -RepoRoot $ws.Root -Mode 'cohost_copy' -Label "pre-$($uc.Name)" -OutDir '.build/out' `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 600 -ClipboardPollIntervalMs 50 -DryRun:$false `
                -InjectedCliRunner ({
                    param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                    [void]$cliLog.Add($Action)
                    if ($Action -eq 'open') { $state.Opened = $true; $state.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $state.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
                    if ($Action -eq 'close') { $state.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({ $driverStarted.Value = $true; throw 'Driver must NOT run on precondition fail' }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $state `
                -InjectedObserverRunner ({ param($St) return $uc.Sample }) `
                -InjectedClipboardOps $clip.Ops

            Assert-Equal $res.ExitCode 3 "precondition '$($uc.Name)' exits 3"
            Assert-Equal $res.Receipt['verdict'] 'PRECONDITION_FAILED' "precondition '$($uc.Name)' verdict"
            Assert-Equal $driverStarted.Value $false "precondition '$($uc.Name)' never launches driver"
            Assert-Equal $clip.State.SetCalls 0 "precondition '$($uc.Name)' never sets sentinel before step"
            Assert-True ($clip.State.ClearCalls -ge 1) "precondition '$($uc.Name)' still clears clipboard in finally"
            Assert-Equal $res.Receipt['clipboard_cleared_verified'] $true "precondition '$($uc.Name)' clipboard_cleared_verified=true"
            Assert-Equal ($cliLog -join ',') 'open,close' "precondition '$($uc.Name)' calls open then close"
            Assert-True ($res.Receipt['steps']['step1']['precondition']['reasons'] -contains $uc.Reason) "reason includes $($uc.Reason)"
        }

        # Step 2 precondition fail in guest_qr blocks step 2 driver and still clears clipboard + closes session
        $wsS2Pre = New-MockOsClipWorkspace -Name 'ws-s2-pre'
        $clipS2 = New-MockClipboardAdapter
        $stS2 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $s2Started = @{ Value = $false }
        $s1PassJson = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = 1764527890123.5; copy_clicked = $true } | ConvertTo-Json -Compress)
        $s1DrvFile = Join-Path $scratchDir 's2pre-s1.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1PassJson'`r`n" | Set-Content -LiteralPath $s1DrvFile -Encoding UTF8

        $resS2Pre = Invoke-OsClipboardRun `
            -RepoRoot $wsS2Pre.Root -Mode 'guest_qr' -Label 's2-pre-occ' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 600 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stS2.Opened = $true; $stS2.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stS2.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stS2.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*step1-guest-account*') {
                    $clipS2.State.Text = '0123456789'
                    $clipS2.State.Seq++
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1DrvFile) -WorkDir $W)
                }
                $s2Started.Value = $true
                throw 'Step 2 driver must NOT start on precondition fail'
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stS2 `
            -InjectedObserverRunner ({ param($St, $P, $M, $T, $StepTag) if ($StepTag -ceq 'guest_copy_reference' -and $St -ceq 'after_open') { return (New-MockObserverSample -StageName 'after_open' -AnyOccluder $true) }; return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipS2.Ops

        Assert-Equal $resS2Pre.ExitCode 3 "step 2 precondition fail exits 3"
        Assert-Equal $resS2Pre.Receipt['verdict'] 'PRECONDITION_FAILED' "step 2 precondition verdict"
        Assert-Equal $s2Started.Value $false "step 2 driver never started"
        Assert-Equal $resS2Pre.Receipt['clipboard_cleared_verified'] $true "step 2 precondition still clears account number from clipboard"
        Assert-Equal $clipS2.State.Text $null "clipboard empty after finally"

        # During-run occlusion invalidates run -> exit 4 RUN_INVALID_OCCLUDED
        $wsDur = New-MockOsClipWorkspace -Name 'ws-during-occ'
        $clipDur = New-MockClipboardAdapter
        $stDur = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $chPassJson = (@{ ok = $true; step = 'cohost_copy'; document_time_origin = 1764527890123.5; copy_clicked = $true } | ConvertTo-Json -Compress)
        $chDrvFile = Join-Path $scratchDir 'dur-ch.ps1'
        "Start-Sleep -Milliseconds 450`r`nWrite-Output '### Result'`r`nWrite-Output '$chPassJson'`r`n" | Set-Content -LiteralPath $chDrvFile -Encoding UTF8
        $chValidText = New-ValidCohostClipboardText

        $resDur = Invoke-OsClipboardRun `
            -RepoRoot $wsDur.Root -Mode 'cohost_copy' -Label 'dur-occ' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 600 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stDur.Opened = $true; $stDur.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stDur.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stDur.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $clipDur.State.Text = $chValidText; $clipDur.State.Seq++; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrvFile) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stDur `
            -InjectedObserverRunner ({ param($St) if ($St -ceq 'during_probe') { return (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true) }; return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipDur.Ops

        Assert-Equal $resDur.ExitCode 4 "during-run occlusion exits 4"
        Assert-Equal $resDur.Receipt['verdict'] 'RUN_INVALID_OCCLUDED' "during-run occlusion verdict"
        Assert-Equal $resDur.Receipt['clipboard_cleared_verified'] $true "during-run occlusion clears clipboard"
    }

    Invoke-Control 'osclip_clean_pass_cohost_and_guest_same_session' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5

        # Clean cohost_copy PASS
        $wsCh = New-MockOsClipWorkspace -Name 'ws-clean-cohost'
        $clipCh = New-MockClipboardAdapter -InitialSeq 500
        $stCh = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $chText = New-ValidCohostClipboardText
        $chJson = (@{ ok = $true; step = 'cohost_copy'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $chDrv = Join-Path $scratchDir 'clean-cohost.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$chJson'`r`n" | Set-Content -LiteralPath $chDrv -Encoding UTF8

        $resCh = Invoke-OsClipboardRun `
            -RepoRoot $wsCh.Root -Mode 'cohost_copy' -Label 'clean-ch' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 800 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stCh.Opened = $true; $stCh.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stCh.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stCh.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $clipCh.State.Text = $chText; $clipCh.State.Seq++; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stCh `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipCh.Ops

        Assert-Equal $resCh.ExitCode 0 "clean cohost_copy PASS exits 0 (err=$($resCh.Receipt['case_error']))"
        Assert-Equal $resCh.Receipt['verdict'] 'PASS' "clean cohost verdict PASS"
        Assert-Equal $resCh.Receipt['steps']['step1']['clipboard']['oracle_ok'] $true "cohost oracle_ok=true"
        Assert-Equal $resCh.Receipt['steps']['step1']['clipboard']['title_matched'] $true "cohost title_matched=true"
        Assert-Equal $resCh.Receipt['steps']['step1']['clipboard']['counts_matched'] $true "cohost counts_matched=true"
        Assert-Equal $resCh.Receipt['steps']['step1']['clipboard']['private_finance_absent'] $true "cohost private_finance_absent=true"
        Assert-Equal $resCh.Receipt['steps']['step1']['clipboard']['sequence_delta'] 1UL "cohost sequence_delta=1"
        Assert-Equal $resCh.Receipt['clipboard_cleared_verified'] $true "cohost clipboard cleared verified"
        Assert-Equal $clipCh.State.Text $null "cohost clipboard ended null"

        # Clean guest_qr PASS in same session + sequence delta != 1 recorded accurately without auto-failing
        $wsGq = New-MockOsClipWorkspace -Name 'ws-clean-guest'
        $clipGq = New-MockClipboardAdapter -InitialSeq 900
        $stGq = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $runSessions = [System.Collections.Generic.List[string]]::new()
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $s2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $s1Drv = Join-Path $scratchDir 'clean-g1.ps1'
        $s2Drv = Join-Path $scratchDir 'clean-g2.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s2Json'`r`n" | Set-Content -LiteralPath $s2Drv -Encoding UTF8

        $resGq = Invoke-OsClipboardRun `
            -RepoRoot $wsGq.Root -Mode 'guest_qr' -Label 'clean-gq' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 800 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stGq.Opened = $true; $stGq.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stGq.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stGq.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $sess = ($Ar | Where-Object { $_ -like '-s=*' } | Select-Object -First 1)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                [void]$runSessions.Add($sess)
                if ($fn -like '*step1-guest-account*') {
                    $clipGq.State.Text = '0123456789'
                    $clipGq.State.Seq += 2  # delta=2 (e.g. EmptyClipboard + SetClipboardData)
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                }
                $clipGq.State.Text = 'BH07 TEST REF 99'
                $clipGq.State.Seq += 1
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stGq `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipGq.Ops

        Assert-Equal $resGq.ExitCode 0 "clean guest_qr PASS exits 0 (err=$($resGq.Receipt['case_error']))"
        Assert-Equal $resGq.Receipt['verdict'] 'PASS' "clean guest_qr verdict PASS"
        Assert-Equal $resGq.Receipt['same_session_for_steps'] $true "guest_qr runs both steps in same session"
        Assert-Equal $resGq.Receipt['both_steps_attempted'] $true "guest_qr attempts both steps"
        Assert-Equal $resGq.Receipt['document_time_origin_same'] $true "guest_qr document_time_origin_same=true"
        Assert-Equal $runSessions.Count 2 "guest_qr runs 2 run-code calls"
        Assert-Equal $runSessions[0] $runSessions[1] "guest_qr shares exact -s=session across steps"
        Assert-Equal $resGq.Receipt['steps']['step1']['clipboard']['sequence_delta'] 2UL "delta=2 recorded accurately"
        Assert-Equal $resGq.Receipt['steps']['step1']['clipboard']['sequence_delta_is_one'] $false "delta!=1 flagged without failing"
        Assert-Equal $resGq.Receipt['steps']['step2']['clipboard']['sequence_delta'] 1UL "step2 delta=1"
        Assert-Equal $resGq.Receipt['steps']['step2']['clipboard']['sequence_delta_is_one'] $true "step2 delta_is_one=true"
        Assert-Equal $resGq.Receipt['clipboard_cleared_verified'] $true "guest_qr clipboard cleared verified"
        Assert-Equal $clipGq.State.Text $null "guest_qr clipboard empty after finally"
    }

    Invoke-Control 'osclip_clipboard_not_written_and_empty_fail_closed' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5

        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $s2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $chJson = (@{ ok = $true; step = 'cohost_copy'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $s1Drv = Join-Path $scratchDir 'nw-s1.ps1'
        $s2Drv = Join-Path $scratchDir 'nw-s2.ps1'
        $chDrv = Join-Path $scratchDir 'nw-ch.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s2Json'`r`n" | Set-Content -LiteralPath $s2Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$chJson'`r`n" | Set-Content -LiteralPath $chDrv -Encoding UTF8

        # Case A: Cohost clipboard stays equal to sentinel -> FAIL CLIPBOARD_NOT_WRITTEN
        $wsA = New-MockOsClipWorkspace -Name 'ws-nw-cohost'
        $clipA = New-MockClipboardAdapter
        $stA = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resA = Invoke-OsClipboardRun `
            -RepoRoot $wsA.Root -Mode 'cohost_copy' -Label 'nw-ch' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stA.Opened = $true; $stA.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stA.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stA.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stA `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipA.Ops

        Assert-Equal $resA.ExitCode 2 "unchanged cohost clipboard exits 2"
        Assert-Equal $resA.Receipt['verdict'] 'FAIL' "unchanged cohost clipboard verdict FAIL"
        Assert-Equal $resA.Receipt['case_error'] 'CLIPBOARD_NOT_WRITTEN' "unchanged cohost clipboard CLIPBOARD_NOT_WRITTEN"

        # Case B: Guest step 1 unchanged -> CLIPBOARD_NOT_WRITTEN and step 2 never starts
        $wsB = New-MockOsClipWorkspace -Name 'ws-nw-g1'
        $clipB = New-MockClipboardAdapter
        $stB = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $step2RanB = @{ Value = $false }
        $resB = Invoke-OsClipboardRun `
            -RepoRoot $wsB.Root -Mode 'guest_qr' -Label 'nw-g1' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stB.Opened = $true; $stB.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stB.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stB.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*step2*') { $step2RanB.Value = $true }; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stB `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipB.Ops

        Assert-Equal $resB.ExitCode 2 "unchanged guest step 1 exits 2"
        Assert-Equal $resB.Receipt['case_error'] 'CLIPBOARD_NOT_WRITTEN' "unchanged guest step 1 CLIPBOARD_NOT_WRITTEN"
        Assert-Equal $step2RanB.Value $false "step 2 does not run after step 1 CLIPBOARD_NOT_WRITTEN"

        # Case C: Guest step 2 becomes empty '' -> CLIPBOARD_EMPTY, FAIL exit 2
        $wsC = New-MockOsClipWorkspace -Name 'ws-empty-g2'
        $clipC = New-MockClipboardAdapter
        $stC = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resC = Invoke-OsClipboardRun `
            -RepoRoot $wsC.Root -Mode 'guest_qr' -Label 'empty-g2' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stC.Opened = $true; $stC.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stC.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stC.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*step1*') {
                    $clipC.State.Text = '0123456789'; $clipC.State.Seq++
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                }
                $clipC.State.Text = ''; $clipC.State.Seq++
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stC `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipC.Ops

        Assert-Equal $resC.ExitCode 2 "empty guest step 2 exits 2"
        Assert-Equal $resC.Receipt['verdict'] 'FAIL' "empty guest step 2 verdict FAIL"
        Assert-Equal $resC.Receipt['case_error'] 'CLIPBOARD_EMPTY' "empty guest step 2 CLIPBOARD_EMPTY"
    }

    Invoke-Control 'osclip_guest_exact_mismatch_crlf_and_whitespace_fail_closed' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5

        $badVariants = @(
            @{ Name = 'off-by-1'; Acct = '0123456788' },
            @{ Name = 'trailing-space'; Acct = '0123456789 ' },
            @{ Name = 'leading-space'; Acct = ' 0123456789' },
            @{ Name = 'trailing-lf'; Acct = "0123456789`n" },
            @{ Name = 'trailing-crlf'; Acct = "0123456789`r`n" }
        )

        foreach ($bv in $badVariants) {
            $orRes = Test-GuestClipboardOracle -ActualText $bv.Acct -ExpectedText '0123456789'
            Assert-Equal $orRes['oracle_ok'] $false "guest oracle rejects '$($bv.Name)'"
            Assert-Equal $orRes['oracle_error'] 'CLIPBOARD_VALUE_MISMATCH' "guest oracle error '$($bv.Name)'"
            Assert-Equal $orRes['comparison_rule'] 'exact_ordinal_no_trim_no_crlf_normalization' "comparison rule recorded"
        }

        # End-to-end step 1 trailing-CRLF mismatch stops before step 2 and exits 2
        $wsMm = New-MockOsClipWorkspace -Name 'ws-mm-crlf'
        $clipMm = New-MockClipboardAdapter
        $stMm = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $s2RanMm = @{ Value = $false }
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $s1Drv = Join-Path $scratchDir 'mm-s1.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8

        $resMm = Invoke-OsClipboardRun `
            -RepoRoot $wsMm.Root -Mode 'guest_qr' -Label 'mm-crlf' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stMm.Opened = $true; $stMm.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stMm.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stMm.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*step2*') { $s2RanMm.Value = $true }
                $clipMm.State.Text = "0123456789`r`n"; $clipMm.State.Seq++
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stMm `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipMm.Ops

        Assert-Equal $resMm.ExitCode 2 "CRLF mismatch exits 2"
        Assert-Equal $resMm.Receipt['verdict'] 'FAIL' "CRLF mismatch verdict FAIL"
        Assert-Equal $resMm.Receipt['case_error'] 'CLIPBOARD_VALUE_MISMATCH' "CRLF mismatch CLIPBOARD_VALUE_MISMATCH"
        Assert-Equal $s2RanMm.Value $false "step 1 mismatch stops before step 2"
    }

    Invoke-Control 'osclip_cohost_missing_counts_title_or_forbidden_patterns_fail' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $validSummary = New-ValidCohostClipboardText
        $validOracle = Test-CohostClipboardOracle -Text $validSummary
        Assert-Equal $validOracle['oracle_ok'] $true "valid summary passes (err=$($validOracle['oracle_error']) title=$($validOracle['title_matched']) counts=$($validOracle['counts_matched']))"

        # Cross-check New-ValidCohostClipboardText against real UTF-8 regex line in web_copy_qr_scenario.js
        $oldQrText = [System.IO.File]::ReadAllText((Join-Path $PSScriptRoot 'web_copy_qr_scenario.js'), [System.Text.UTF8Encoding]::new($false, $true))
        $mOld = [regex]::Match($oldQrText, "\(\?:$([char]::ConvertFromUtf32(0x1F465)) \)\?([^\[\r\n]+)\[ \\t\]\*")
        Assert-True $mOld.Success "extracted exact expected counts string from web_copy_qr_scenario.js"
        Assert-True ($validSummary.Contains($mOld.Groups[1].Value, [System.StringComparison]::Ordinal)) "New-ValidCohostClipboardText matches web_copy_qr_scenario.js exact UTF-8 counts string"

        # Without emoji prefix also valid per web_copy_qr_scenario.js hasExactCohostCounts
        $noEmojiValid = "UI Flow Session published to complete`nC" + [char]0x00F3 + " m" + [char]0x1EB7 + "t: 2 " + [char]0x00B7 + " V" + [char]0x1EAF + "ng: 0 " + [char]0x00B7 + " " + [char]0x0110 + [char]0x00E3 + " x" + [char]0x00E1 + "c nh" + [char]0x1EAD + "n: 2"
        Assert-Equal (Test-CohostClipboardOracle -Text $noEmojiValid)['oracle_ok'] $true "valid summary without emoji passes"

        $badTitle = $validSummary.Replace('UI Flow Session published to complete', 'Wrong Session Title')
        Assert-Equal (Test-CohostClipboardOracle -Text $badTitle)['oracle_error'] 'COHOST_TITLE_MISSING' "missing title rejected"

        foreach ($badCountSuffix in @('20', '23', '200', '1')) {
            $badCounts = $validSummary.Replace('x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n: 2', 'x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n: ' + $badCountSuffix)
            $rCnt = Test-CohostClipboardOracle -Text $badCounts
            Assert-Equal $rCnt['oracle_ok'] $false "bad count '$badCountSuffix' rejected"
            Assert-Equal $rCnt['oracle_error'] 'COHOST_COUNTS_MISMATCH' "bad count '$badCountSuffix' COHOST_COUNTS_MISMATCH"
        }

        $forbiddenSamples = @(
            '100,000'
            '200000'
            ('100 VN' + [char]0x0110)
            '100 vnd'
            ('T' + [char]0x00E0 + 'i ch' + [char]0x00ED + 'nh t' + [char]0x1ED5 + 'ng h' + [char]0x1EE3 + 'p')
            ('S' + [char]0x1ED1 + ' t' + [char]0x00E0 + 'i kho' + [char]0x1EA3 + 'n: 012345')
            'https://img.vietqr.io/image'
            ('S' + [char]0x0110 + 'T: 0912345678')
            'user@example.test'
            '0912345678'
            '+84912345678'
            'Member A'
            'Guest A'
            'guesta'
        )
        foreach ($fs in $forbiddenSamples) {
            $withForbidden = $validSummary + "`n" + $fs
            $rForb = Test-CohostClipboardOracle -Text $withForbidden
            Assert-Equal $rForb['oracle_ok'] $false "forbidden '$fs' rejected"
            Assert-Equal $rForb['oracle_error'] 'COHOST_FORBIDDEN_CONTENT' "forbidden '$fs' COHOST_FORBIDDEN_CONTENT"
            Assert-Equal $rForb['private_finance_absent'] $false "forbidden '$fs' private_finance_absent=false"
        }

        # End-to-end via Invoke-OsClipboardRun for Cohost forbidden -> exit 2
        $wsForb = New-MockOsClipWorkspace -Name 'ws-ch-forb'
        $clipForb = New-MockClipboardAdapter
        $stForb = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $chJson = (@{ ok = $true; step = 'cohost_copy'; document_time_origin = 1764527890123.5; copy_clicked = $true } | ConvertTo-Json -Compress)
        $chDrv = Join-Path $scratchDir 'forb-ch.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$chJson'`r`n" | Set-Content -LiteralPath $chDrv -Encoding UTF8

        $resForb = Invoke-OsClipboardRun `
            -RepoRoot $wsForb.Root -Mode 'cohost_copy' -Label 'ch-forb' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stForb.Opened = $true; $stForb.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stForb.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stForb.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $clipForb.State.Text = ($validSummary + "`n200,000 VN" + [char]0x0110); $clipForb.State.Seq++; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stForb `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipForb.Ops

        Assert-Equal $resForb.ExitCode 2 "e2e cohost forbidden exits 2"
        Assert-Equal $resForb.Receipt['verdict'] 'FAIL' "e2e cohost forbidden verdict FAIL"
        Assert-Equal $resForb.Receipt['case_error'] 'COHOST_FORBIDDEN_CONTENT' "e2e cohost forbidden enum"
    }

    Invoke-Control 'osclip_guest_document_change_between_steps_fails_and_node_probe' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $doc1 = 1764527890123.5
        $doc2 = 1764527999999.5

        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $doc1; copy_clicked = $true } | ConvertTo-Json -Compress)
        $s2DiffJson = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $doc2; copy_clicked = $true } | ConvertTo-Json -Compress)
        $s2DocErrJson = (@{ ok = $false; status = 'FAIL'; error_code = 'DOCUMENT_CHANGED'; step = 'guest_copy_reference' } | ConvertTo-Json -Compress)

        $s1Drv = Join-Path $scratchDir 'doc-s1.ps1'
        $s2DiffDrv = Join-Path $scratchDir 'doc-s2-diff.ps1'
        $s2ErrDrv = Join-Path $scratchDir 'doc-s2-err.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s2DiffJson'`r`n" | Set-Content -LiteralPath $s2DiffDrv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s2DocErrJson'`r`n" | Set-Content -LiteralPath $s2ErrDrv -Encoding UTF8

        foreach ($dc in @(
            @{ Name = 'changed-origin-val'; S2Script = $s2DiffDrv },
            @{ Name = 'driver-doc-err'; S2Script = $s2ErrDrv }
        )) {
            $wsDc = New-MockOsClipWorkspace -Name "ws-doc-$($dc.Name)"
            $clipDc = New-MockClipboardAdapter
            $stDc = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })

            $resDc = Invoke-OsClipboardRun `
                -RepoRoot $wsDc.Root -Mode 'guest_qr' -Label "doc-$($dc.Name)" -OutDir '.build/out' `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
                -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stDc.Opened = $true; $stDc.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stDc.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stDc.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
                -InjectedStartRunCodeProcess ({
                    param($Ar, $W)
                    $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                    if ($fn -like '*step1*') {
                        $clipDc.State.Text = '0123456789'; $clipDc.State.Seq++
                        return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                    }
                    $clipDc.State.Text = 'BH07 TEST REF 99'; $clipDc.State.Seq++
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $dc.S2Script) -WorkDir $W)
                }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $stDc `
                -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
                -InjectedClipboardOps $clipDc.Ops

            Assert-Equal $resDc.ExitCode 2 "doc change '$($dc.Name)' exits 2"
            Assert-Equal $resDc.Receipt['verdict'] 'FAIL' "doc change '$($dc.Name)' verdict FAIL"
            Assert-Equal $resDc.Receipt['case_error'] 'DOCUMENT_CHANGED' "doc change '$($dc.Name)' DOCUMENT_CHANGED"
            Assert-Equal $resDc.Receipt['document_time_origin_same'] $false "doc change '$($dc.Name)' document_time_origin_same=false"
        }

        # Real Node execution of generated guest_copy_reference JS driver against mocked Playwright page
        $tplBytes = [System.IO.File]::ReadAllBytes($templateJsPath)
        $step2DriverObj = New-OsClipboardStepDriverBytes -TemplateBytes $tplBytes -Step 'guest_copy_reference' -ExpectedDocTimeOrigin $doc1
        $step2NodeFile = Join-Path $scratchDir 'node-step2-driver.js'
        [System.IO.File]::WriteAllBytes($step2NodeFile, $step2DriverObj.bytes)

        $nodeProbePath = Join-Path $scratchDir 'probe-step2-continuity.mjs'
        $nodeProbeCode = @'
import fs from 'node:fs';
import assert from 'node:assert/strict';

const src = fs.readFileSync(process.argv[2], 'utf8');
const fn = eval(`(${src})`);

function makeMockPage({ url, timeOrigin, onClick }) {
  let snackShown = false;
  let gotoCount = 0;
  let copyClicks = 0;
  let submitClicks = 0;
  const baseSnap = [
    'Ph\u1ea7n ph\u00ed c\u1ee7a b\u1ea1n',
    'Chuy\u1ec3n kho\u1ea3n \u0111\u1ec3 thanh to\u00e1n',
    'Kh\u00f4ng t\u1ea3i \u0111\u01b0\u1ee3c \u1ea3nh QR. D\u00f9ng th\u00f4ng tin b\u00ean d\u01b0\u1edbi \u0111\u1ec3 chuy\u1ec3n kho\u1ea3n.',
    'M\u00e3 QR ch\u1ec9 l\u00e0 h\u01b0\u1edbng d\u1eabn chuy\u1ec3n kho\u1ea3n, KH\u00d4NG t\u1ef1 x\u00e1c nh\u1eadn \u0111\u00e3 thu. Ban qu\u1ea3n l\u00fd x\u00e1c nh\u1eadn th\u1ee7 c\u00f4ng sau khi nh\u1eadn ti\u1ec1n.',
  ].join('\n');

  const mkLoc = (kind, name) => ({
    first() { return this; },
    async count() { return kind === 'placeholder' ? 0 : 1; },
    async waitFor() {},
    async scrollIntoViewIfNeeded() {},
    async click() {
      if (kind === 'button' && name === 'Sao ch\u00e9p N\u1ed9i dung') {
        copyClicks++;
        snackShown = true;
        if (onClick) onClick();
      } else if (kind === 'button' && name === 'T\u00f4i \u0111\u00e3 chuy\u1ec3n kho\u1ea3n') {
        submitClicks++;
      }
    },
    async ariaSnapshot() {
      return snackShown ? `${baseSnap}\n\u0110\u00e3 sao ch\u00e9p N\u1ed9i dung` : baseSnap;
    },
  });

  const page = {
    url() { return url; },
    async goto() { gotoCount++; throw new Error('goto must not be called in guest_copy_reference'); },
    async route() {},
    async unroute() {},
    on() {},
    off() {},
    async waitForTimeout() {},
    async evaluate(cb) {
      globalThis.window = { location: { origin: 'http://127.0.0.1:8088' } };
      globalThis.performance = { timeOrigin };
      return cb();
    },
    locator(sel) {
      if (sel === 'body') return mkLoc('body', '');
      return mkLoc('placeholder', '');
    },
    getByRole(role, opts) { return mkLoc(role, opts && opts.name); },
    getByText(t) { return mkLoc('text', t); },
    stats() { return { gotoCount, copyClicks, submitClicks }; },
  };
  return page;
}

const sessionUrl = 'http://127.0.0.1:8088/#/sessions/10000000-0000-4000-8000-000000000099';

const pOk = makeMockPage({ url: sessionUrl, timeOrigin: 1764527890123.5 });
const rOk = await fn(pOk);
assert.equal(rOk.ok, true);
assert.equal(rOk.step, 'guest_copy_reference');
assert.equal(rOk.copy_clicked, true);
assert.equal(rOk.document_time_origin, 1764527890123.5);
assert.equal(pOk.stats().gotoCount, 0);
assert.equal(pOk.stats().copyClicks, 1);
assert.equal(pOk.stats().submitClicks, 0);

const pDoc = makeMockPage({ url: sessionUrl, timeOrigin: 1764527999999.5 });
const rDoc = await fn(pDoc);
assert.equal(rDoc.ok, false);
assert.equal(rDoc.error_code, 'DOCUMENT_CHANGED');
assert.equal(pDoc.stats().copyClicks, 0);

const pUrl = makeMockPage({ url: 'http://127.0.0.1:8088/#/sessions/99999999-0000-4000-8000-000000000000', timeOrigin: 1764527890123.5 });
const rUrl = await fn(pUrl);
assert.equal(rUrl.ok, false);
assert.equal(rUrl.error_code, 'UNEXPECTED_URL');
assert.equal(pUrl.stats().copyClicks, 0);
console.log('NODE_STEP2_PROBE_OK');
'@
        [System.IO.File]::WriteAllText($nodeProbePath, $nodeProbeCode, [System.Text.UTF8Encoding]::new($false))
        $nodeCmd = Get-Command 'node' -ErrorAction Stop
        $nodeRes = Invoke-BoundedProcess -ExePath $nodeCmd.Source -ArgList @($nodeProbePath, $step2NodeFile) -WorkDir $scratchDir -TimeoutMs 10000
        Assert-Equal $nodeRes.ExitCode 0 "Node step2 continuity probe failed: $($nodeRes.Output)"
        Assert-True ($nodeRes.Output.Contains('NODE_STEP2_PROBE_OK')) "Node step2 continuity marker present"
    }

    Invoke-Control 'osclip_clipboard_read_error_fails_closed' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5

        $chJson = (@{ ok = $true; step = 'cohost_copy'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $chDrv = Join-Path $scratchDir 'readerr-ch.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$chJson'`r`n" | Set-Content -LiteralPath $chDrv -Encoding UTF8

        # Case A: GetText throws when polling after driver exits -> FAIL CLIPBOARD_READ_FAILED (exit 2), NEVER PASS!
        $wsErr = New-MockOsClipWorkspace -Name 'ws-readerr'
        $clipErr = New-MockClipboardAdapter
        $stErr = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resErr = Invoke-OsClipboardRun `
            -RepoRoot $wsErr.Root -Mode 'cohost_copy' -Label 'read-err' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stErr.Opened = $true; $stErr.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stErr.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stErr.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $clipErr.State.ThrowOnGet = $true; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stErr `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipErr.Ops

        Assert-Equal $resErr.ExitCode 1 "persistent GetText error through finally exits 1 (cleanup_ok=false)"
        Assert-Equal $resErr.Receipt['verdict'] 'ERROR' "persistent GetText error overall verdict ERROR"
        Assert-Equal $resErr.Receipt['steps']['step1']['verdict'] 'FAIL' "step1 verdict FAIL"
        Assert-Equal $resErr.Receipt['steps']['step1']['clipboard']['oracle_error'] 'CLIPBOARD_READ_FAILED' "step1 CLIPBOARD_READ_FAILED"
        Assert-Equal $resErr.Receipt['cleanup_ok'] $false "cleanup_ok=false when finally verify fails"
        Assert-Equal $resErr.Receipt['ok'] $false "clipboard read error ok=false"
        Assert-Equal $resErr.Receipt['case_error'] 'CLIPBOARD_READ_FAILED' "clipboard read error CLIPBOARD_READ_FAILED"
    }

    Invoke-Control 'osclip_clipboard_read_error_during_poll_returns_fail_2_and_prestep_read_err_blocks_driver' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5

        $chJson = (@{ ok = $true; step = 'cohost_copy'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $chDrv = Join-Path $scratchDir 'readerr2-ch.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$chJson'`r`n" | Set-Content -LiteralPath $chDrv -Encoding UTF8

        # Case A: GetSeq throws when reading after run-code (GetText stays working in finally) -> verdict FAIL, exit 2
        $wsSeq = New-MockOsClipWorkspace -Name 'ws-seqerr'
        $clipSeq = New-MockClipboardAdapter
        $stSeq = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resSeq = Invoke-OsClipboardRun `
            -RepoRoot $wsSeq.Root -Mode 'cohost_copy' -Label 'seq-err' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stSeq.Opened = $true; $stSeq.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stSeq.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stSeq.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $clipSeq.State.Text = (New-ValidCohostClipboardText); $clipSeq.State.ThrowOnSeq = $true; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stSeq `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipSeq.Ops

        Assert-Equal $resSeq.ExitCode 2 "GetSeq read error exits 2"
        Assert-Equal $resSeq.Receipt['verdict'] 'FAIL' "GetSeq read error verdict FAIL"
        Assert-Equal $resSeq.Receipt['case_error'] 'CLIPBOARD_READ_FAILED' "GetSeq read error enum"
        Assert-Equal $resSeq.Receipt['clipboard_cleared_verified'] $true "clipboard still cleared in finally"

        # Case B: GetText fails during poll only (succeeds in Clear check) -> verdict FAIL, exit 2
        $wsPollErr = New-MockOsClipWorkspace -Name 'ws-pollerr'
        $clipPoll = New-MockClipboardAdapter
        $stPoll = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $pollSt = $clipPoll.State
        $pollOps = [ordered]@{
            GetText = { if ($pollSt.ClearCalls -gt 0) { return $pollSt.Text }; if ($pollSt.ThrowOnGet) { throw 'poll read fail' }; return $pollSt.Text }.GetNewClosure()
            SetText = $clipPoll.Ops.SetText
            Clear   = $clipPoll.Ops.Clear
            GetSeq  = $clipPoll.Ops.GetSeq
        }
        $resPollErr = Invoke-OsClipboardRun `
            -RepoRoot $wsPollErr.Root -Mode 'cohost_copy' -Label 'poll-err' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stPoll.Opened = $true; $stPoll.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stPoll.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stPoll.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $clipPoll.State.ThrowOnGet = $true; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stPoll `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $pollOps

        Assert-Equal $resPollErr.ExitCode 2 "poll GetText error exits 2"
        Assert-Equal $resPollErr.Receipt['verdict'] 'FAIL' "poll GetText error verdict FAIL"
        Assert-Equal $resPollErr.Receipt['case_error'] 'CLIPBOARD_READ_FAILED' "poll GetText error enum"
        Assert-Equal $resPollErr.Receipt['clipboard_cleared_verified'] $true "poll GetText error still clears clipboard"

        # Case C: Pre-step sentinel verification fails -> ERROR exit 1, driver NEVER launched
        $wsPreFail = New-MockOsClipWorkspace -Name 'ws-sentinel-fail'
        $clipPre = New-MockClipboardAdapter
        $clipPre.State.FailAfterSet = $true
        $stPre = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $preDrvRan = @{ Value = $false }
        $resPreFail = Invoke-OsClipboardRun `
            -RepoRoot $wsPreFail.Root -Mode 'cohost_copy' -Label 'sent-fail' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stPre.Opened = $true; $stPre.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stPre.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stPre.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ $preDrvRan.Value = $true; throw 'driver must not run when sentinel verify fails' }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stPre `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipPre.Ops

        Assert-Equal $resPreFail.ExitCode 1 "sentinel verify mismatch exits 1"
        Assert-Equal $resPreFail.Receipt['case_error'] 'CLIPBOARD_SENTINEL_VERIFY_FAILED' "sentinel verify mismatch enum"
        Assert-Equal $preDrvRan.Value $false "driver blocked on sentinel mismatch"
        Assert-True ($clipPre.State.ClearCalls -ge 1) "sentinel cleared in finally"
    }

    Invoke-Control 'osclip_finally_clears_clipboard_and_closes_on_driver_error_timeout_and_clear_failure' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        $errDrv = Join-Path $scratchDir 'fin-err.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Error 'boom'`r`nexit 1`r`n" | Set-Content -LiteralPath $errDrv -Encoding UTF8
        $toDrv = Join-Path $scratchDir 'fin-to.ps1'
        "Start-Sleep -Seconds 15`r`n" | Set-Content -LiteralPath $toDrv -Encoding UTF8

        foreach ($fc in @(
            @{ Name = 'driver-err'; Script = $errDrv; TimeoutSec = 10; ExpectedExit = 2; ExpectedVerdict = 'FAIL' },
            @{ Name = 'driver-timeout'; Script = $toDrv; TimeoutSec = 2; ExpectedExit = 1; ExpectedVerdict = 'ERROR' }
        )) {
            $ws = New-MockOsClipWorkspace -Name "ws-fin-$($fc.Name)"
            $clip = New-MockClipboardAdapter
            $st = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $cliCalls = [System.Collections.Generic.List[string]]::new()

            $res = Invoke-OsClipboardRun `
                -RepoRoot $ws.Root -Mode 'guest_qr' -Label "fin-$($fc.Name)" -OutDir '.build/out' `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec $fc.TimeoutSec -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
                -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) [void]$cliCalls.Add($A); if ($A -eq 'open') { $st.Opened = $true; $st.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
                -InjectedStartRunCodeProcess ({ param($Ar, $W) $clip.State.Text = '0123456789'; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $fc.Script) -WorkDir $W) }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $st `
                -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
                -InjectedClipboardOps $clip.Ops

            Assert-Equal $res.ExitCode $fc.ExpectedExit "$($fc.Name) exit code"
            Assert-Equal $res.Receipt['verdict'] $fc.ExpectedVerdict "$($fc.Name) verdict"
            Assert-True ($clip.State.ClearCalls -ge 1) "$($fc.Name) clipboard cleared"
            Assert-Equal $clip.State.Text $null "$($fc.Name) clipboard ends null"
            Assert-Equal $res.Receipt['clipboard_cleared_verified'] $true "$($fc.Name) clipboard_cleared_verified=true"
            Assert-Equal ($cliCalls -join ',') 'open,close' "$($fc.Name) close called"
        }

        # Clear leaves non-empty text in finally -> cleanup_ok=false, ERROR exit 1 (never PASS!)
        $wsSticky = New-MockOsClipWorkspace -Name 'ws-sticky-clear'
        $clipSticky = New-MockClipboardAdapter
        $clipSticky.State.StickyOnClear = $true
        $stSticky = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $chPassJson = (@{ ok = $true; step = 'cohost_copy'; document_time_origin = 1764527890123.5; copy_clicked = $true } | ConvertTo-Json -Compress)
        $chDrv = Join-Path $scratchDir 'sticky-ch.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$chPassJson'`r`n" | Set-Content -LiteralPath $chDrv -Encoding UTF8

        $resSticky = Invoke-OsClipboardRun `
            -RepoRoot $wsSticky.Root -Mode 'cohost_copy' -Label 'sticky-clr' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stSticky.Opened = $true; $stSticky.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stSticky.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stSticky.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $clipSticky.State.Text = (New-ValidCohostClipboardText); $clipSticky.State.Seq++; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stSticky `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipSticky.Ops

        Assert-Equal $resSticky.ExitCode 1 "sticky non-empty clipboard after clear exits 1"
        Assert-Equal $resSticky.Receipt['verdict'] 'ERROR' "sticky clipboard verdict ERROR"
        Assert-Equal $resSticky.Receipt['clipboard_cleared_verified'] $false "clipboard_cleared_verified=false"
        Assert-Equal $resSticky.Receipt['cleanup_ok'] $false "cleanup_ok=false"
        Assert-Equal $resSticky.Receipt['cleanup_error'] 'CLIPBOARD_CLEAR_NOT_EMPTY' "cleanup_error CLIPBOARD_CLEAR_NOT_EMPTY"
    }

    Invoke-Control 'osclip_receipt_and_logs_contain_zero_private_canaries' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5

        $canaries = [ordered]@{
            bank_code      = 'CANARY_BANK_9911'
            account_number = 'CANARY_ACCT_88227733'
            account_name   = 'CANARY_NAME_773344'
            reference      = 'CANARY_REF_664455'
        }
        $cliCanaries = @('CANARY_CLI_OPEN_111', 'CANARY_CLI_RUN_222', 'CANARY_CLI_CLOSE_333')
        $allCanaries = @($canaries.Values) + $cliCanaries

        $wsCan = New-MockOsClipWorkspace -Name 'ws-canaries' -ExpectedReceiver $canaries
        $clipCan = New-MockClipboardAdapter
        $stCan = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $s2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $s1Drv = Join-Path $scratchDir 'can-s1.ps1'
        $s2Drv = Join-Path $scratchDir 'can-s2.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`nWrite-Output '### Note'`r`nWrite-Output 'CANARY_CLI_RUN_222'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s2Json'`r`n" | Set-Content -LiteralPath $s2Drv -Encoding UTF8

        $resCan = Invoke-OsClipboardRun `
            -RepoRoot $wsCan.Root -Mode 'guest_qr' -Label 'canary-check' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 600 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({
                param($A, $Ar, $W, $T, $S, $Tr)
                if ($A -eq 'open') { $stCan.Opened = $true; $stCan.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stCan.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'CANARY_CLI_OPEN_111'; TimedOut = $false; CleanupOk = $true } }
                if ($A -eq 'close') { $stCan.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'CANARY_CLI_CLOSE_333'; TimedOut = $false; CleanupOk = $true } }
            }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*step1*') {
                    $clipCan.State.Text = $canaries.account_number; $clipCan.State.Seq++
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                }
                $clipCan.State.Text = $canaries.reference; $clipCan.State.Seq++
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stCan `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipCan.Ops

        Assert-Equal $resCan.ExitCode 0 "canary guest_qr run exits 0"
        $receiptJsonStr = $resCan.Receipt | ConvertTo-Json -Depth 12
        $runSubDirFull = Join-Path $wsCan.Root ($resCan.Receipt['run_sub_dir'])
        $receiptDisk = Get-Content -LiteralPath (Join-Path $wsCan.Root ($resCan.Receipt['receipt_path'])) -Raw -Encoding UTF8
        $logFiles = @(Get-ChildItem -LiteralPath $runSubDirFull -Filter '*.log' -File)
        Assert-Equal $logFiles.Count 4 "open + step1 + step2 + close logs written"

        foreach ($c in $allCanaries) {
            Assert-True (-not $receiptJsonStr.Contains($c)) "stdout receipt does not contain canary '$c'"
            Assert-True (-not $receiptDisk.Contains($c)) "disk receipt does not contain canary '$c'"
            foreach ($lf in $logFiles) {
                $lfText = Get-Content -LiteralPath $lf.FullName -Raw -Encoding UTF8
                Assert-True (-not $lfText.Contains($c)) "log '$($lf.Name)' does not contain canary '$c'"
            }
        }

        $s1Clip = $resCan.Receipt['steps']['step1']['clipboard']
        Assert-Equal $s1Clip['clipboard_length'] $canaries.account_number.Length "step1 clipboard length matches"
        Assert-Equal $s1Clip['expected_length'] $canaries.account_number.Length "step1 expected length matches"
        Assert-True ($s1Clip['clipboard_sha256_12'] -cmatch '\A[0-9a-f]{12}\z') "step1 sha256_12 format"
        Assert-Equal $s1Clip['clipboard_sha256_12'] $s1Clip['expected_sha256_12'] "step1 sha12 equals expected"
    }

    Invoke-Control 'osclip_driver_tampered_mid_run_and_hardlink_blocked' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot

        # Case A: Pre-run driver tamper (bypassing ReadOnly before Invoke-GuardedRunCodeStage or swapping file)
        $wsTmp = New-MockOsClipWorkspace -Name 'ws-mid-tamper'
        $clipTmp = New-MockClipboardAdapter
        $stTmp = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $drvRan = @{ Value = $false }
        $resTmp = Invoke-OsClipboardRun `
            -RepoRoot $wsTmp.Root -Mode 'cohost_copy' -Label 'mid-tamper' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stTmp.Opened = $true; $stTmp.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stTmp.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stTmp.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ $drvRan.Value = $true; throw 'Driver must NOT start after mid-run tamper' }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stTmp `
            -InjectedObserverRunner ({
                param($St)
                if ($St -ceq 'after_open') {
                    $drvFiles = @(Get-ChildItem -LiteralPath (Join-Path $wsTmp.Root '.build\out') -Recurse -Filter '*-step1-cohost-copy.js' -File)
                    foreach ($df in $drvFiles) {
                        if (-not $df.IsReadOnly) {
                            [System.IO.File]::WriteAllText($df.FullName, "async page => ({ ok: true })`n", [System.Text.UTF8Encoding]::new($false))
                        }
                    }
                }
                return (New-MockObserverSample -StageName $St)
            }) `
            -InjectedClipboardOps $clipTmp.Ops

        Assert-Equal $resTmp.ExitCode 1 "mid-run driver tamper exits 1"
        Assert-Equal $resTmp.Receipt['case_error'] 'DRIVER_TAMPERED_MID_RUN' "mid-run driver tamper enum"
        Assert-Equal $drvRan.Value $false "tampered driver never executed"

        # Case B: During run-code, generated driver is pinned FileShare.Read and IsReadOnly=true
        $wsPin = New-MockOsClipWorkspace -Name 'ws-pin-check'
        $clipPin = New-MockClipboardAdapter
        $stPin = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $pinObserved = @{}
        $chJson = (@{ ok = $true; step = 'cohost_copy'; document_time_origin = 1764527890123.5; copy_clicked = $true } | ConvertTo-Json -Compress)
        $chDrv = Join-Path $scratchDir 'pin-ch.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$chJson'`r`n" | Set-Content -LiteralPath $chDrv -Encoding UTF8

        $resPin = Invoke-OsClipboardRun `
            -RepoRoot $wsPin.Root -Mode 'cohost_copy' -Label 'pin-check' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stPin.Opened = $true; $stPin.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stPin.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stPin.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1).Substring('--filename='.Length)
                $full = Join-Path $W $fn
                $pinObserved.ReadOnly = (Get-Item -LiteralPath $full).IsReadOnly
                try {
                    [System.IO.File]::Open($full, 'Open', 'Read', 'None').Dispose()
                    $pinObserved.Pinned = $false
                } catch [System.IO.IOException] {
                    $pinObserved.Pinned = $true
                }
                $clipPin.State.Text = (New-ValidCohostClipboardText); $clipPin.State.Seq++
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stPin `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipPin.Ops

        Assert-Equal $resPin.ExitCode 0 "pinned driver run exits 0"
        Assert-Equal $pinObserved.ReadOnly $true "driver is IsReadOnly=true during CLI run"
        Assert-Equal $pinObserved.Pinned $true "driver has live FileShare.Read pin during CLI run"

        # Case C: Hardlinked template file rejected
        $wsHardTpl = New-MockOsClipWorkspace -Name 'ws-hard-tpl' -OmitTemplate
        $decoyTpl = Join-Path $scratchDir 'decoy-tpl.js'
        [System.IO.File]::Copy($templateJsPath, $decoyTpl, $true)
        New-Item -ItemType HardLink -Path $wsHardTpl.TemplatePath -Target $decoyTpl | Out-Null
        $threwHardTpl = $false
        try {
            $null = Invoke-OsClipboardRun -RepoRoot $wsHardTpl.Root -Mode 'cohost_copy' -Label 'hard-tpl' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -DryRun:$true
        } catch {
            $threwHardTpl = ($_.Exception.Message -eq 'REPRO_GUARD:GUARD_MISSING_SCENARIO_TEMPLATE')
        }
        Assert-True $threwHardTpl "hardlinked template rejected"
    }

    Invoke-Control 'osclip_template_static_invariants_and_win32_type_compile' {
        Import-OsClipboardAllFunctions
        $tplText = [System.IO.File]::ReadAllText($templateJsPath, [System.Text.UTF8Encoding]::new($false, $true))
        Assert-True (-not $tplText.Contains('navigator.clipboard')) "template never calls navigator.clipboard"
        Assert-True (-not $tplText.Contains('grantPermissions')) "template never calls grantPermissions"
        Assert-True (-not $tplText.Contains('clearPermissions')) "template never calls clearPermissions"
        Assert-True (-not $tplText.Contains('```')) "template contains no triple-backtick markdown fence"
        Assert-True (-not $tplText.Contains('### Result')) "template contains no ### Result marker"
        Assert-True (-not $tplText.Contains('### Error')) "template contains no ### Error marker"
        Assert-True (-not ($tplText -match 'submitPaymentBtn2?\.click\s*\(')) "template never clicks submitPaymentBtn"
        $submitStr = 'T' + [char]0x00F4 + 'i ' + [char]0x0111 + [char]0x00E3 + ' chuy' + [char]0x1EC3 + 'n kho' + [char]0x1EA3 + 'n'
        Assert-True ($tplText.Contains($submitStr)) "template verifies presence of submit payment button"
        Assert-True (-not ($tplText -match "getByRole\([^)]*$submitStr[^)]*\)\s*\.click\s*\(")) "template never directly clicks submit payment button"

        $nodeCmd = Get-Command 'node' -ErrorAction Stop
        $chkRes = Invoke-BoundedProcess -ExePath $nodeCmd.Source -ArgList @('--check', $templateJsPath) -WorkDir $repoRoot -TimeoutMs 10000
        Assert-Equal $chkRes.ExitCode 0 "node --check template passes"

        # Compile Win32 C# class without touching the user's real OS clipboard
        Initialize-OsClipboardWin32Type
        $t = 'Bh07OsClipboard.Win32Clipboard' -as [type]
        Assert-True ($null -ne $t) "Win32Clipboard C# type compiled cleanly"
        foreach ($m in @('GetClipboardSequenceNumber', 'GetText', 'SetText', 'Clear')) {
            Assert-True ($null -ne $t.GetMethod($m)) "Win32Clipboard has method $m"
        }
    }

    Invoke-Control 'osclip_isolated_single_line_mutants' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5

        $tks = $null; $errs = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($osClipPath, [ref]$tks, [ref]$errs)
        Assert-Equal $errs.Count 0 "os clipboard harness parses cleanly for mutants"

        $runAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-OsClipboardRun' }, $true) | Select-Object -First 1
        $stepAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-OsClipboardStep' }, $true) | Select-Object -First 1
        $chOracleAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-CohostClipboardOracle' }, $true) | Select-Object -First 1
        $gqOracleAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-GuestClipboardOracle' }, $true) | Select-Object -First 1
        $payAst = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-OsClipboardDriverPayload' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $runAst -and $null -ne $stepAst -and $null -ne $chOracleAst -and $null -ne $gqOracleAst -and $null -ne $payAst) "all mutant target ASTs found"

        $chValidText = New-ValidCohostClipboardText
        $chJson = (@{ ok = $true; step = 'cohost_copy'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $chDrv = Join-Path $scratchDir 'mut-ch.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$chJson'`r`n" | Set-Content -LiteralPath $chDrv -Encoding UTF8
        $makeSnapM = { param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }

        # Mutant 1: Weaken strict mode equality (-cne -> -ne case-insensitive) -> accepts 'Cohost_Copy'
        $modePat = '\$Mode\s*-cne\s*''cohost_copy''\s*-and\s*\$Mode\s*-cne\s*''guest_qr'''
        Assert-Equal ([regex]::Matches($runAst.Extent.Text, $modePat)).Count 1 "exact single mode check in Invoke-OsClipboardRun"
        $mutModeText = ($runAst.Extent.Text -replace 'function\s+Invoke-OsClipboardRun', 'function Invoke-OsClipboardRunMutMode') -replace $modePat, '$Mode -ne ''cohost_copy'' -and $Mode -ne ''guest_qr'''
        . ([scriptblock]::Create($mutModeText))
        $wsM1 = New-MockOsClipWorkspace -Name 'ws-mut1'
        $m1Res = Invoke-OsClipboardRunMutMode -RepoRoot $wsM1.Root -Mode 'Cohost_Copy' -Label 'mut1' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -DryRun:$true
        Assert-Equal $m1Res.ExitCode 0 "Mutant 1 dropping case-sensitive mode check falsely accepts 'Cohost_Copy'"

        # Mutant 2: Drop sentinel changed check in Invoke-OsClipboardStep -> unchanged sentinel leaks past CLIPBOARD_NOT_WRITTEN
        $sentPat = 'if\s*\(-not\s*\$changedFromSentinel\)'
        Assert-Equal ([regex]::Matches($stepAst.Extent.Text, $sentPat)).Count 1 "exact single changedFromSentinel check"
        $mutStepSentText = ($stepAst.Extent.Text -replace 'function\s+Invoke-OsClipboardStep', 'function Invoke-OsClipboardStepMutSent') -replace $sentPat, 'if ($false)'
        . ([scriptblock]::Create($mutStepSentText))
        $mutRunSentText = ($runAst.Extent.Text -replace 'function\s+Invoke-OsClipboardRun', 'function Invoke-OsClipboardRunMutSent') -replace 'Invoke-OsClipboardStep', 'Invoke-OsClipboardStepMutSent'
        . ([scriptblock]::Create($mutRunSentText))
        $wsM2 = New-MockOsClipWorkspace -Name 'ws-mut2'
        $clipM2 = New-MockClipboardAdapter
        $stM2 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m2Res = Invoke-OsClipboardRunMutSent -RepoRoot $wsM2.Root -Mode 'cohost_copy' -Label 'mut2' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM2.Opened = $true; $stM2.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM2.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM2.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) -InjectedProcessSnapshot $makeSnapM -InjectedSnapshotState $stM2 -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) -InjectedClipboardOps $clipM2.Ops
        Assert-True ($m2Res.Receipt['case_error'] -cne 'CLIPBOARD_NOT_WRITTEN') "Mutant 2 dropping changedFromSentinel loses CLIPBOARD_NOT_WRITTEN"

        # Mutant 3: Change guest exact Ordinal compare to .Trim() -> trailing whitespace leaks PASS
        $gqPat = '\$exactEqual\s*=\s*\[string\]::Equals\(\$ActualText,\s*\$ExpectedText,\s*\[System\.StringComparison\]::Ordinal\)'
        Assert-Equal ([regex]::Matches($gqOracleAst.Extent.Text, $gqPat)).Count 1 "exact single Guest ordinal compare"
        $mutGqText = ($gqOracleAst.Extent.Text -replace 'function\s+Test-GuestClipboardOracle', 'function Test-GuestClipboardOracleMut') -replace $gqPat, '$exactEqual = [string]::Equals($ActualText.Trim(), $ExpectedText.Trim(), [System.StringComparison]::Ordinal)'
        . ([scriptblock]::Create($mutGqText))
        Assert-Equal (Test-GuestClipboardOracleMut -ActualText "0123456789`r`n" -ExpectedText '0123456789')['oracle_ok'] $true "Mutant 3 using Trim() falsely accepts trailing CRLF"

        # Mutant 4: Drop Cohost counts regex -> wrong count '20' leaks PASS
        $cntPat = '\$countsMatched\s*=\s*\[regex\]::IsMatch\([^\r\n]+\)'
        Assert-Equal ([regex]::Matches($chOracleAst.Extent.Text, $cntPat)).Count 1 "exact single Cohost counts check"
        $mutCntText = ($chOracleAst.Extent.Text -replace 'function\s+Test-CohostClipboardOracle', 'function Test-CohostClipboardOracleMutCnt') -replace $cntPat, '$countsMatched = $true'
        . ([scriptblock]::Create($mutCntText))
        $badCntText = $chValidText.Replace('x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n: 2', 'x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n: 20')
        Assert-Equal (Test-CohostClipboardOracleMutCnt -Text $badCntText)['oracle_ok'] $true "Mutant 4 dropping counts regex leaks wrong count 20"

        # Mutant 5: Drop Cohost forbidden increment -> 200,000 VND leaks PASS
        $forbPat = '\$forbiddenMatches\+\+'
        Assert-Equal ([regex]::Matches($chOracleAst.Extent.Text, $forbPat)).Count 1 "exact single Cohost forbidden counter increment"
        $mutForbText = ($chOracleAst.Extent.Text -replace 'function\s+Test-CohostClipboardOracle', 'function Test-CohostClipboardOracleMutForb') -replace $forbPat, '# MUT_DROPPED_FORBIDDEN'
        . ([scriptblock]::Create($mutForbText))
        Assert-Equal (Test-CohostClipboardOracleMutForb -Text ($chValidText + "`n200,000 VND"))['oracle_ok'] $true "Mutant 5 dropping forbidden counter leaks finance amount"

        # Mutant 6: Drop document_time_origin equality check in Test-OsClipboardDriverPayload -> changed document leaks PASS
        $docPat = 'if\s*\(\$docOrigin\s*-ne\s*\[double\]\$ExpectedDocTimeOrigin\)'
        Assert-Equal ([regex]::Matches($payAst.Extent.Text, $docPat)).Count 1 "exact single document_time_origin check"
        $mutDocText = ($payAst.Extent.Text -replace 'function\s+Test-OsClipboardDriverPayload', 'function Test-OsClipboardDriverPayloadMut') -replace $docPat, 'if ($false)'
        . ([scriptblock]::Create($mutDocText))
        Assert-Equal (Test-OsClipboardDriverPayloadMut -ParsedObject @{ ok = $true; step = 'guest_copy_reference'; copy_clicked = $true; document_time_origin = 9999999999999.0 } -ExpectedStep 'guest_copy_reference' -ExpectedDocTimeOrigin $docOrigin)['valid'] $true "Mutant 6 dropping timeOrigin check accepts changed document"

        # Mutant 7: Drop clipReadErr check -> read exception stops returning CLIPBOARD_READ_FAILED
        $readErrPat = 'if\s*\(\$clipReadErr\)\s*\{'
        Assert-Equal ([regex]::Matches($stepAst.Extent.Text, $readErrPat)).Count 1 "exact single clipReadErr check"
        $mutStepReadText = ($stepAst.Extent.Text -replace 'function\s+Invoke-OsClipboardStep', 'function Invoke-OsClipboardStepMutRead') -replace $readErrPat, 'if ($false) {'
        . ([scriptblock]::Create($mutStepReadText))
        $mutRunReadText = ($runAst.Extent.Text -replace 'function\s+Invoke-OsClipboardRun', 'function Invoke-OsClipboardRunMutRead') -replace 'Invoke-OsClipboardStep', 'Invoke-OsClipboardStepMutRead'
        . ([scriptblock]::Create($mutRunReadText))
        $wsM7 = New-MockOsClipWorkspace -Name 'ws-mut7'
        $clipM7 = New-MockClipboardAdapter
        $stM7 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m7St = $clipM7.State
        $m7Ops = [ordered]@{
            GetText = { if ($m7St.ClearCalls -gt 0) { return $m7St.Text }; if ($m7St.ThrowOnGet) { throw 'poll read err' }; return $m7St.Text }.GetNewClosure()
            SetText = $clipM7.Ops.SetText
            Clear   = $clipM7.Ops.Clear
            GetSeq  = $clipM7.Ops.GetSeq
        }
        $m7Res = Invoke-OsClipboardRunMutRead -RepoRoot $wsM7.Root -Mode 'cohost_copy' -Label 'mut7' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM7.Opened = $true; $stM7.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM7.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM7.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) -InjectedStartRunCodeProcess ({ param($Ar, $W) $clipM7.State.ThrowOnGet = $true; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) -InjectedProcessSnapshot $makeSnapM -InjectedSnapshotState $stM7 -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) -InjectedClipboardOps $m7Ops
        Assert-True ($m7Res.Receipt['case_error'] -cne 'CLIPBOARD_READ_FAILED') "Mutant 7 dropping clipReadErr loses CLIPBOARD_READ_FAILED"

        # Mutant 8: Drop finally Clear -> private account number remains on clipboard after run
        $clrPat = '& \$clipOps\.Clear'
        Assert-Equal ([regex]::Matches($runAst.Extent.Text, $clrPat)).Count 1 "exact single finally Clear call"
        $mutClrText = ($runAst.Extent.Text -replace 'function\s+Invoke-OsClipboardRun', 'function Invoke-OsClipboardRunMutClr') -replace $clrPat, '# MUT_DROPPED_CLEAR'
        . ([scriptblock]::Create($mutClrText))
        $wsM8 = New-MockOsClipWorkspace -Name 'ws-mut8'
        $clipM8 = New-MockClipboardAdapter
        $stM8 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $null = Invoke-OsClipboardRunMutClr -RepoRoot $wsM8.Root -Mode 'cohost_copy' -Label 'mut8' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM8.Opened = $true; $stM8.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM8.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM8.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) -InjectedStartRunCodeProcess ({ param($Ar, $W) $clipM8.State.Text = $chValidText; $clipM8.State.Seq++; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) -InjectedProcessSnapshot $makeSnapM -InjectedSnapshotState $stM8 -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) -InjectedClipboardOps $clipM8.Ops
        Assert-Equal $clipM8.State.Text $chValidText "Mutant 8 dropping finally Clear leaves clipboard uncleared"
    }
} finally {
    if (Test-Path -LiteralPath $scratchDir) {
        Remove-Item -LiteralPath $scratchDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$shaBlock = [ordered]@{
    common                = if (Test-Path -LiteralPath $commonPath) { Get-FileSha256Lower -FilePath $commonPath } else { $null }
    guarded_run           = if (Test-Path -LiteralPath $guardedRunPath) { Get-FileSha256Lower -FilePath $guardedRunPath } else { $null }
    twophase              = if (Test-Path -LiteralPath $twophasePath) { Get-FileSha256Lower -FilePath $twophasePath } else { $null }
    observer              = if (Test-Path -LiteralPath $observerPath) { Get-FileSha256Lower -FilePath $observerPath } else { $null }
    os_clipboard_harness  = if (Test-Path -LiteralPath $osClipPath) { Get-FileSha256Lower -FilePath $osClipPath } else { $null }
    os_clipboard_template = if (Test-Path -LiteralPath $templateJsPath) { Get-FileSha256Lower -FilePath $templateJsPath } else { $null }
    os_clipboard_controls = Get-FileSha256Lower -FilePath $PSCommandPath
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
