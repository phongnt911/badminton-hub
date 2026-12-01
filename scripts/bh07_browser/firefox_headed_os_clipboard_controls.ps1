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
    Set-Item -Path Function:\script:Write-GuardedNormalizedDriverLogBase -Value (Get-Command 'Write-GuardedNormalizedDriverLog').ScriptBlock -Force
    Set-Item -Path Function:\script:Test-GuardedDriverOutcomeBase -Value (Get-Command 'Test-GuardedDriverOutcome').ScriptBlock -Force
    Import-ScriptFunctionsFromAst -ScriptPath $twophasePath -FunctionNames @(
        'Initialize-SingleLinkCheckType', 'Get-WindowsFileLinkCount', 'Assert-FileSafeSingleLink',
        'Resolve-GuardedNonReparseLeafFile',
        'Test-PositiveFiniteNumber', 'Invoke-GuardedRunCodeStage', 'New-UnrunPhaseReceipt'
    )
    Import-ScriptFunctionsFromAst -ScriptPath $osClipPath -FunctionNames @(
        'Initialize-OsClipboardWin32Type', 'Get-DefaultOsClipboardOps', 'Get-BytesHmac12Hex',
        'Test-ClipboardModifiedException', 'Write-GuardedNormalizedDriverLog', 'Test-GuardedDriverOutcome',
        'Read-ExpectedReceiverConfig', 'Read-ClipOpsSnapshot', 'New-OsClipboardStepDriverBytes',
        'Test-CohostClipboardOracle', 'Test-GuestClipboardOracle',
        'New-SanitizedVietqrReceiptBlock', 'Test-OsClipboardDriverPayload', 'New-UnrunClipboardBlock',
        'New-UnrunOsClipboardStepReceipt', 'Write-PrivateOsClipboardDriver', 'Remove-VerifiedPrivateRunArtifacts',
        'Get-PlaywrightCliSinkInventory', 'Complete-PlaywrightCliSinkAudit',
        'Invoke-OsClipboardAtomicClear', 'Invoke-OsClipboardStep', 'Invoke-OsClipboardRun'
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
    param(
        [uint64]$InitialSeq = 100,
        [string]$PreExistingText = $null,
        [int]$PreExistingOwnerPid = 0,
        [int]$PreExistingFormatCount = 0
    )
    $initFmtCount = if ($PreExistingFormatCount -gt 0) {
        $PreExistingFormatCount
    } elseif ($null -ne $PreExistingText) {
        1
    } else {
        0
    }
    $state = [hashtable]::Synchronized(@{
        Text                       = $PreExistingText
        Seq                        = $InitialSeq
        OwnerHwnd                  = if ($PreExistingOwnerPid -gt 0) { ('0x{0:X8}' -f $PreExistingOwnerPid) } else { '0x00000000' }
        OwnerPid                   = $PreExistingOwnerPid
        FormatCount                = $initFmtCount
        HasUnicodeText             = ($null -ne $PreExistingText)
        HarnessPid                 = $PID
        HarnessOwnerHwnd           = '0x00001100'
        RequireNonNullOwner        = $true
        SimulateNullOwner          = $false
        PartialWriteFailAfterEmpty = $false
        SetCalls                   = 0
        GetCalls                   = 0
        ClearCalls                 = 0
        DisposeCalls               = 0
        ThrowOnGet                 = $false
        ThrowOnSeq                 = $false
        ThrowOnSet                 = $false
        ThrowOnClear               = $false
        StickyOnClear              = $false
        StickyNonTextFormat        = $false
        FailAfterSet               = $false
        EventLog                   = [System.Collections.Generic.List[string]]::new()
    })
    $ops = [ordered]@{
        GetSnapshot = {
            $state.GetCalls++
            [void]$state.EventLog.Add('GetSnapshot')
            if ($state.ThrowOnGet) { throw 'Simulated clipboard GetText error' }
            if ($state.ThrowOnSeq) { throw 'Simulated GetClipboardSequenceNumber error' }
            return [ordered]@{
                text             = $state.Text
                has_unicode_text = [bool]$state.HasUnicodeText
                format_count     = [int]$state.FormatCount
                sequence         = [uint64]$state.Seq
                owner_hwnd       = [string]$state.OwnerHwnd
                owner_pid        = [int]$state.OwnerPid
            }
        }.GetNewClosure()
        GetText = {
            $state.GetCalls++
            [void]$state.EventLog.Add('GetText')
            if ($state.ThrowOnGet) { throw 'Simulated clipboard GetText error' }
            return $state.Text
        }.GetNewClosure()
        SetText = {
            param([string]$Value)
            $state.SetCalls++
            [void]$state.EventLog.Add('SetText')
            if ($state.ThrowOnSet) { throw 'Simulated clipboard SetText error' }
            if ($state.SimulateNullOwner) {
                $ex = [System.InvalidOperationException]::new('Simulated CLIPBOARD_OWNER_HWND_NULL before EmptyClipboard')
                $ex.Data['ClipboardModified'] = $false
                throw $ex
            }
            $state.Text = $null
            $state.HasUnicodeText = $false
            $state.FormatCount = 0
            $state.OwnerHwnd = $state.HarnessOwnerHwnd
            $state.OwnerPid = $state.HarnessPid
            $state.Seq++
            if ($state.PartialWriteFailAfterEmpty) {
                $ex = [System.ComponentModel.Win32Exception]::new(6, 'Simulated SetClipboardData failure after EmptyClipboard')
                $ex.Data['ClipboardModified'] = $true
                throw $ex
            }
            $state.Text = if ($state.FailAfterSet) { 'WRONG_SENTINEL_READBACK' } else { $Value }
            $state.HasUnicodeText = $true
            $state.FormatCount = 1
            $state.Seq++
            return [ordered]@{
                clipboard_modified = $true
                harness_owner_hwnd = $state.HarnessOwnerHwnd
                owner_hwnd         = $state.HarnessOwnerHwnd
                owner_pid          = $state.HarnessPid
                sequence           = [uint64]$state.Seq
            }
        }.GetNewClosure()
        ClearIfExpected = {
            param([int]$HarnessPid, [int[]]$AllowedPids = @())
            if ($state.ThrowOnGet) { throw 'Simulated clipboard GetText error' }
            $obsPid = [int]$state.OwnerPid
            $hasData = ($state.FormatCount -gt 0 -or $state.HasUnicodeText)
            $pidAllowed = ($obsPid -eq $HarnessPid) -or ($obsPid -gt 0 -and ($AllowedPids -contains $obsPid))
            if ($hasData -and (-not $pidAllowed)) {
                return [ordered]@{
                    action             = if ($obsPid -le 0) { 'skipped_unknown_owner' } else { 'skipped_external_owner' }
                    cleared_verified   = $false
                    observed_owner_pid = $obsPid
                    format_count_after = [int]$state.FormatCount
                    has_unicode_after  = [bool]$state.HasUnicodeText
                    sequence_after     = [uint64]$state.Seq
                }
            }
            $state.ClearCalls++
            [void]$state.EventLog.Add('Clear')
            if ($state.ThrowOnClear) { throw 'Simulated clipboard Clear error' }
            if ($state.StickyNonTextFormat) {
                $state.Text = $null
                $state.HasUnicodeText = $false
                $state.FormatCount = 1
            } elseif (-not $state.StickyOnClear) {
                $state.Text = $null
                $state.HasUnicodeText = $false
                $state.FormatCount = 0
            }
            $state.OwnerHwnd = $state.HarnessOwnerHwnd
            $state.OwnerPid = $state.HarnessPid
            $state.Seq++
            $verified = ($state.FormatCount -eq 0 -and (-not $state.HasUnicodeText) -and [string]::IsNullOrEmpty($state.Text))
            return [ordered]@{
                action             = if ($verified) { 'cleared_and_verified' } else { 'clear_leftover_formats' }
                cleared_verified   = $verified
                observed_owner_pid = $obsPid
                format_count_after = [int]$state.FormatCount
                has_unicode_after  = [bool]$state.HasUnicodeText
                sequence_after     = [uint64]$state.Seq
            }
        }.GetNewClosure()
        Clear   = {
            $state.ClearCalls++
            [void]$state.EventLog.Add('Clear')
            if ($state.ThrowOnClear) { throw 'Simulated clipboard Clear error' }
            if ($state.StickyNonTextFormat) {
                $state.Text = $null
                $state.HasUnicodeText = $false
                $state.FormatCount = 1
            } elseif (-not $state.StickyOnClear) {
                $state.Text = $null
                $state.HasUnicodeText = $false
                $state.FormatCount = 0
            }
            $state.OwnerHwnd = $state.HarnessOwnerHwnd
            $state.OwnerPid = $state.HarnessPid
            $state.Seq++
        }.GetNewClosure()
        GetSeq  = {
            if ($state.ThrowOnSeq) { throw 'Simulated GetClipboardSequenceNumber error' }
            return [uint64]$state.Seq
        }.GetNewClosure()
        Dispose = {
            $state.DisposeCalls++
            [void]$state.EventLog.Add('Dispose')
        }.GetNewClosure()
    }
    return [pscustomobject]@{
        State = $state
        Ops   = $ops
    }
}

function Set-MockClipboardWrite {
    param(
        $Adapter,
        [string]$Text,
        [int]$OwnerPid = 7001,
        [string]$OwnerHwnd = '',
        [uint64]$DeltaSeq = 1,
        [bool]$ZeroSeq = $false
    )
    $Adapter.State.Text = $Text
    $Adapter.State.HasUnicodeText = ($null -ne $Text)
    $Adapter.State.FormatCount = if ($null -ne $Text) { 1 } else { 0 }
    $Adapter.State.OwnerPid = $OwnerPid
    $Adapter.State.OwnerHwnd = if (-not [string]::IsNullOrWhiteSpace($OwnerHwnd)) {
        $OwnerHwnd
    } elseif ($OwnerPid -gt 0) {
        ('0x{0:X8}' -f $OwnerPid)
    } else {
        '0x00000000'
    }
    if ($ZeroSeq) {
        $Adapter.State.Seq = 0UL
    } else {
        $Adapter.State.Seq = ([uint64]$Adapter.State.Seq + [uint64]$DeltaSeq)
    }
}

function Invoke-Win32SeamChildProbe {
    param(
        [string]$HarnessPath,
        [string]$ScratchDir,
        [string]$Tag,
        [string]$PowerShellProbeBody
    )
    $harnessText = [System.IO.File]::ReadAllText($HarnessPath, [System.Text.UTF8Encoding]::new($false, $true))
    $mCs = [regex]::Match($harnessText, '(?s)\$src\s*=\s*@''\r?\n(.*?)\r?\n''@')
    if (-not $mCs.Success) {
        throw "Could not extract Win32Clipboard C# source from $HarnessPath"
    }
    $simCs = @'

public sealed class Bh07Oc1SimWin32 : Bh07OsClipboard.IClipboardWin32Api {
    public bool FailCreateWindow = false;
    public System.IntPtr NextHwnd = new System.IntPtr(0x1100);
    public System.IntPtr ActiveOpenHwnd = System.IntPtr.Zero;
    public System.IntPtr CurrentOwner = new System.IntPtr(0x2200);
    public uint Sequence = 100;
    public bool HasUnicode = true;
    public int FormatCount = 1;
    public string StoredText = "USER_CLIPBOARD_OC1_INTACT";
    public int EmptyCalls = 0;
    public bool UnlockReturns = true;
    public int UnlockErr = 0;
    public bool CloseReturns = true;
    public int CloseErr = 0;
    public bool FailZeroGlobalSize = false;
    public bool OmitNulTerminator = false;
    public bool FailClear = false;
    public int FailSetDataWithErr = -1;
    public int ClobberLastErrorAfterSetFail = -1;
    public byte[] CustomRawBytes = null;
    public int OpenCalls = 0;
    public uint GetLastErrorCode = 0;
    public System.Collections.Generic.List<string> Trace = new System.Collections.Generic.List<string>();

    public int LastError() { return (int)GetLastErrorCode; }
    public uint GetClipboardSequenceNumber() { return Sequence; }
    public System.IntPtr CreateMessageOwnerWindow() {
        Trace.Add("CreateMessageOwnerWindow");
        if (FailCreateWindow) { GetLastErrorCode = 1400; return System.IntPtr.Zero; }
        return NextHwnd;
    }
    public bool DestroyMessageOwnerWindow(System.IntPtr hwnd) { Trace.Add("DestroyMessageOwnerWindow"); return true; }
    public bool OpenClipboard(System.IntPtr hwndNewOwner) {
        OpenCalls++;
        Trace.Add("OpenClipboard:" + hwndNewOwner.ToInt64());
        ActiveOpenHwnd = hwndNewOwner;
        return true;
    }
    public bool CloseClipboard() {
        Trace.Add("CloseClipboard");
        if (!CloseReturns) { GetLastErrorCode = (uint)CloseErr; return false; }
        ActiveOpenHwnd = System.IntPtr.Zero;
        return true;
    }
    public bool EmptyClipboard() {
        EmptyCalls++;
        Trace.Add("EmptyClipboard");
        if (FailClear) { GetLastErrorCode = 5; return false; }
        CurrentOwner = ActiveOpenHwnd;
        StoredText = null;
        HasUnicode = false;
        FormatCount = 0;
        Sequence++;
        return true;
    }
    public System.IntPtr GetClipboardOwner() { return CurrentOwner; }
    public uint GetWindowThreadProcessId(System.IntPtr hwnd, out uint pid) {
        pid = (uint)(hwnd == NextHwnd ? 5555 : (hwnd != System.IntPtr.Zero ? 4444 : 0));
        return pid != 0 ? 1u : 0u;
    }
    public int CountClipboardFormats() { GetLastErrorCode = 0; return FormatCount; }
    public bool IsClipboardFormatAvailable(uint format) { return format == 13 && HasUnicode; }
    public byte[] ReadUnicodeRawBytes() {
        if (CustomRawBytes != null) { return CustomRawBytes; }
        if (!HasUnicode || FailZeroGlobalSize) { return new byte[0]; }
        var body = System.Text.Encoding.Unicode.GetBytes(StoredText ?? "");
        if (OmitNulTerminator) { return body; }
        var buf = new byte[body.Length + 2];
        System.Buffer.BlockCopy(body, 0, buf, 0, body.Length);
        return buf;
    }
    public bool CheckUnlockResult(out int err) { err = UnlockErr; return UnlockReturns; }
    public bool SetUnicodeTextBytes(byte[] utf16WithNul, out int win32Error) {
        win32Error = 0;
        Trace.Add("SetClipboardData");
        if (CurrentOwner == System.IntPtr.Zero || FailSetDataWithErr >= 0) {
            win32Error = (FailSetDataWithErr >= 0) ? FailSetDataWithErr : 1418;
            if (ClobberLastErrorAfterSetFail >= 0) {
                GetLastErrorCode = (uint)ClobberLastErrorAfterSetFail;
            } else {
                GetLastErrorCode = (uint)win32Error;
            }
            return false;
        }
        StoredText = System.Text.Encoding.Unicode.GetString(utf16WithNul).TrimEnd('\0');
        HasUnicode = true;
        FormatCount = 1;
        Sequence++;
        return true;
    }
}
'@
    $combinedCs = $mCs.Groups[1].Value + "`r`n" + $simCs
    $csPath = Join-Path $ScratchDir ("win32-$Tag.cs")
    $psPath = Join-Path $ScratchDir ("win32-$Tag.ps1")
    [System.IO.File]::WriteAllText($csPath, $combinedCs, [System.Text.UTF8Encoding]::new($false))
    $scriptText = @"
`$ErrorActionPreference = 'Stop'
`$csSrc = [System.IO.File]::ReadAllText('$($csPath.Replace("'", "''"))', [System.Text.UTF8Encoding]::new(`$false, `$true))
Add-Type -TypeDefinition `$csSrc -Language CSharp | Out-Null
$PowerShellProbeBody
"@
    [System.IO.File]::WriteAllText($psPath, $scriptText, [System.Text.UTF8Encoding]::new($false))
    $pwshExe = (Get-Process -Id $PID).Path
    return (Invoke-BoundedProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $psPath) -WorkDir $ScratchDir -TimeoutMs 15000)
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
        Assert-Equal $pGqMiss['measurement_contract']['vietqr_inter_step_coverage'] 'route_coverage_unverified_between_step1_run_code_end_and_step2_guard_installation' 'DryRun declares the inter-step coverage limit'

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
            $clip = New-MockClipboardAdapter -PreExistingText 'USER_PREEXISTING_CLIPBOARD_KEEP' -PreExistingOwnerPid 4444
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
            Assert-Equal $clip.State.ClearCalls 0 "precondition '$($uc.Name)' does NOT clear untouched user clipboard"
            Assert-Equal $clip.State.Text 'USER_PREEXISTING_CLIPBOARD_KEEP' "precondition '$($uc.Name)' preserves user clipboard"
            Assert-Equal $res.Receipt['clipboard_cleared_verified'] $null "precondition '$($uc.Name)' clipboard_cleared_verified=null"
            Assert-Equal $res.Receipt['clipboard_cleanup_action'] 'skipped_untouched' "precondition '$($uc.Name)' clipboard_cleanup_action=skipped_untouched"
            Assert-Equal ($cliLog -join ',') 'open,close' "precondition '$($uc.Name)' calls open then close"
            Assert-True ($res.Receipt['steps']['step1']['precondition']['reasons'] -contains $uc.Reason) "reason includes $($uc.Reason)"
        }

        # Step 2 precondition fail in guest_qr blocks step 2 driver and still clears clipboard + closes session
        $wsS2Pre = New-MockOsClipWorkspace -Name 'ws-s2-pre'
        $clipS2 = New-MockClipboardAdapter
        $stS2 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $s2Started = @{ Value = $false }
        $s1PassJson = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = 1764527890123.5; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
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
                    Set-MockClipboardWrite -Adapter $clipS2 -Text '0123456789' -OwnerPid 7001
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
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipDur -Text $chValidText -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrvFile) -WorkDir $W) }) `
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
            -InjectedCliRunner ({
                param($A, $Ar, $W, $T, $S, $Tr)
                if ($A -eq 'open') {
                    $stCh.Opened = $true
                    $stCh.SpawnedAtUtc = [datetime]::UtcNow
                    & $Tr 999 $stCh.SpawnedAtUtc
                } elseif ($A -eq 'close') {
                    $stCh.Opened = $false
                    if ($clipCh.State.OwnerPid -eq 7001) {
                        # Win32 may keep rendered data after Firefox's owner window is destroyed.
                        $clipCh.State.OwnerPid = 0
                        $clipCh.State.OwnerHwnd = '0x00000000'
                    }
                }
                return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true }
            }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipCh -Text $chText -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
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
        Assert-Equal $resCh.Receipt['clipboard_pre_close_action'] 'cleared_and_verified' "cohost clears clipboard while Firefox still owns it"
        Assert-Equal $resCh.Receipt['clipboard_cleared_verified'] $true "cohost clipboard cleared verified"
        Assert-Equal $clipCh.State.Text $null "cohost clipboard ended null"

        # Clean guest_qr PASS in same session + sequence delta != 1 recorded accurately without auto-failing
        $wsGq = New-MockOsClipWorkspace -Name 'ws-clean-guest'
        $clipGq = New-MockClipboardAdapter -InitialSeq 900
        $stGq = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $runSessions = [System.Collections.Generic.List[string]]::new()
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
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
                    Set-MockClipboardWrite -Adapter $clipGq -Text '0123456789' -OwnerPid 7001 -DeltaSeq 2
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                }
                Set-MockClipboardWrite -Adapter $clipGq -Text 'BH07 TEST REF 99' -OwnerPid 7001 -DeltaSeq 1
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
        Assert-Equal $resGq.Receipt['steps']['step2']['vietqr_block']['guard_reinstalled_in_step2'] $true 'step2 receipt records the new guard'
        Assert-Equal $resGq.Receipt['steps']['step2']['vietqr_block']['route_fulfilled_count'] 0 'step2 receipt omits step1 counts'
        Assert-True (-not $resGq.Receipt['steps']['step1']['vietqr_block'].Contains('guard_reinstalled_in_step2')) 'step1 receipt has no step2 marker'
        Assert-Equal $resGq.Receipt['clipboard_cleared_verified'] $true "guest_qr clipboard cleared verified"
        Assert-Equal $clipGq.State.Text $null "guest_qr clipboard empty after finally"
    }

    Invoke-Control 'osclip_clipboard_not_written_and_empty_fail_closed' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5

        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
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
                    Set-MockClipboardWrite -Adapter $clipC -Text '0123456789' -OwnerPid 7001
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                }
                Set-MockClipboardWrite -Adapter $clipC -Text '' -OwnerPid 7001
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
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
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
                Set-MockClipboardWrite -Adapter $clipMm -Text "0123456789`r`n" -OwnerPid 7001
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
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipForb -Text ($validSummary + "`n200,000 VN" + [char]0x0110) -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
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

        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $doc1; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s2DiffJson = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $doc2; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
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
                        Set-MockClipboardWrite -Adapter $clipDc -Text '0123456789' -OwnerPid 7001
                        return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                    }
                    Set-MockClipboardWrite -Adapter $clipDc -Text 'BH07 TEST REF 99' -OwnerPid 7001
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

function makeMockPage({ url, timeOrigin, onClick, copyButtonHidden = false }) {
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
    async waitFor() {
      if (copyButtonHidden && name === 'Sao ch\u00e9p N\u1ed9i dung') {
        const error = new Error('simulated Playwright timeout with CANARY_COPY_BUTTON');
        error.name = 'TimeoutError';
        throw error;
      }
    },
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

  const ctx = {
    async route() {},
    on() {},
  };
  const page = {
    url() { return url; },
    context() { return ctx; },
    async goto(target) {
      assert.equal(target, 'about:blank');
      assert.equal(copyClicks, 1, 'keep the same document through copy');
      assert.equal(snackShown, true);
      gotoCount++;
      url = target;
    },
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
assert.equal(rOk.vietqr_block.guard_reinstalled_in_step2, true);
assert.equal(rOk.vietqr_block.route_fulfilled_count, 0, 'step 2 may finish without a new VietQR request');
assert.equal(pOk.stats().gotoCount, 1);
assert.equal(pOk.stats().copyClicks, 1);
assert.equal(pOk.stats().submitClicks, 0);

const pDoc = makeMockPage({ url: sessionUrl, timeOrigin: 1764527999999.5 });
const rDoc = await fn(pDoc);
assert.equal(rDoc.ok, false);
assert.equal(rDoc.error_code, 'DOCUMENT_CHANGED');
assert.equal(pDoc.stats().copyClicks, 0);
assert.equal(pDoc.stats().gotoCount, 0);

const pUrl = makeMockPage({ url: 'http://127.0.0.1:8088/#/sessions/99999999-0000-4000-8000-000000000000', timeOrigin: 1764527890123.5 });
const rUrl = await fn(pUrl);
assert.equal(rUrl.ok, false);
assert.equal(rUrl.error_code, 'UNEXPECTED_URL');
assert.equal(pUrl.stats().copyClicks, 0);
assert.equal(pUrl.stats().gotoCount, 0);

const pHidden = makeMockPage({ url: sessionUrl, timeOrigin: 1764527890123.5, copyButtonHidden: true });
await assert.rejects(fn(pHidden), { message: 'GUEST_REF_COPY_BUTTON_NOT_VISIBLE' });
assert.equal(pHidden.stats().copyClicks, 0);
assert.equal(pHidden.stats().gotoCount, 0);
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

        # Case A: GetSeq throws when reading after run-code (Clear verification in finally stays working) -> verdict FAIL, exit 2
        $wsSeq = New-MockOsClipWorkspace -Name 'ws-seqerr'
        $clipSeq = New-MockClipboardAdapter
        $seqSt = $clipSeq.State
        $seqOps = [ordered]@{
            GetSnapshot     = { if ($seqSt.ClearCalls -gt 0) { $seqSt.ThrowOnSeq = $false; return (& $clipSeq.Ops.GetSnapshot) }; if (-not $seqSt.ThrowOnSeq) { return (& $clipSeq.Ops.GetSnapshot) }; throw 'Simulated GetClipboardSequenceNumber error' }.GetNewClosure()
            GetText         = $clipSeq.Ops.GetText
            SetText         = $clipSeq.Ops.SetText
            Clear           = $clipSeq.Ops.Clear
            ClearIfExpected = { param([int]$HarnessPid, [int[]]$AllowedPids = @()) $seqSt.ThrowOnSeq = $false; return (& $clipSeq.Ops.ClearIfExpected $HarnessPid $AllowedPids) }.GetNewClosure()
            GetSeq          = { if ($seqSt.ClearCalls -gt 0) { $seqSt.ThrowOnSeq = $false; return (& $clipSeq.Ops.GetSeq) }; if (-not $seqSt.ThrowOnSeq) { return (& $clipSeq.Ops.GetSeq) }; throw 'Simulated GetClipboardSequenceNumber error' }.GetNewClosure()
            Dispose         = $clipSeq.Ops.Dispose
        }
        $stSeq = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resSeq = Invoke-OsClipboardRun `
            -RepoRoot $wsSeq.Root -Mode 'cohost_copy' -Label 'seq-err' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stSeq.Opened = $true; $stSeq.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stSeq.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stSeq.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipSeq -Text (New-ValidCohostClipboardText) -OwnerPid 7001; $clipSeq.State.ThrowOnSeq = $true; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stSeq `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $seqOps

        Assert-Equal $resSeq.ExitCode 2 "GetSeq read error exits 2"
        Assert-Equal $resSeq.Receipt['verdict'] 'FAIL' "GetSeq read error verdict FAIL"
        Assert-Equal $resSeq.Receipt['case_error'] 'CLIPBOARD_READ_FAILED' "GetSeq read error enum"
        Assert-Equal $resSeq.Receipt['clipboard_cleared_verified'] $true "clipboard still cleared in finally"

        # Case B: GetSnapshot/GetText fails during poll only (succeeds in Clear check) -> verdict FAIL, exit 2
        $wsPollErr = New-MockOsClipWorkspace -Name 'ws-pollerr'
        $clipPoll = New-MockClipboardAdapter
        $stPoll = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $pollSt = $clipPoll.State
        $pollOps = [ordered]@{
            GetSnapshot     = { if ($pollSt.ClearCalls -gt 0) { $pollSt.ThrowOnGet = $false; return (& $clipPoll.Ops.GetSnapshot) }; if (-not $pollSt.ThrowOnGet) { return (& $clipPoll.Ops.GetSnapshot) }; throw 'poll snapshot fail' }.GetNewClosure()
            GetText         = { if ($pollSt.ClearCalls -gt 0) { return $pollSt.Text }; if ($pollSt.ThrowOnGet) { throw 'poll read fail' }; return $pollSt.Text }.GetNewClosure()
            SetText         = $clipPoll.Ops.SetText
            Clear           = $clipPoll.Ops.Clear
            ClearIfExpected = { param([int]$HarnessPid, [int[]]$AllowedPids = @()) $pollSt.ThrowOnGet = $false; return (& $clipPoll.Ops.ClearIfExpected $HarnessPid $AllowedPids) }.GetNewClosure()
            GetSeq          = $clipPoll.Ops.GetSeq
            Dispose         = $clipPoll.Ops.Dispose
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
        $knownErrDrv = Join-Path $scratchDir 'fin-known-err.ps1'
        $arrayErrDrv = Join-Path $scratchDir 'fin-array-err.ps1'
        $driverErrorCanary = 'CANARY_UNLISTED_DRIVER_ERROR_9127'
        $knownCode = 'GUEST_QR_FALLBACK_OR_FEE_UI_MISSING'
        $arrayErrJson = @{ ok = $false; error_code = @('DOCUMENT_CHANGED', $driverErrorCanary) } | ConvertTo-Json -Compress
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Error'`r`nWrite-Output 'Error: $knownCode'`r`nexit 1`r`n" | Set-Content -LiteralPath $knownErrDrv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Error'`r`nWrite-Output 'Error: $knownCode $driverErrorCanary'`r`nexit 1`r`n" | Set-Content -LiteralPath $errDrv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$arrayErrJson'`r`nexit 1`r`n" | Set-Content -LiteralPath $arrayErrDrv -Encoding UTF8
        $toDrv = Join-Path $scratchDir 'fin-to.ps1'
        "Start-Sleep -Seconds 15`r`n" | Set-Content -LiteralPath $toDrv -Encoding UTF8

        foreach ($fc in @(
            @{ Name = 'driver-err'; Script = $errDrv; TimeoutSec = 10; ExpectedExit = 2; ExpectedVerdict = 'FAIL'; ErrorCode = 'UNLISTED_DRIVER_ERROR' },
            @{ Name = 'driver-known-err'; Script = $knownErrDrv; TimeoutSec = 10; ExpectedExit = 2; ExpectedVerdict = 'FAIL'; ErrorCode = $knownCode },
            @{ Name = 'driver-array-err'; Script = $arrayErrDrv; TimeoutSec = 10; ExpectedExit = 2; ExpectedVerdict = 'FAIL'; ErrorCode = 'UNLISTED_DRIVER_ERROR' },
            @{ Name = 'driver-timeout'; Script = $toDrv; TimeoutSec = 2; ExpectedExit = 1; ExpectedVerdict = 'ERROR'; ErrorCode = $null }
        )) {
            $ws = New-MockOsClipWorkspace -Name "ws-fin-$($fc.Name)"
            $clip = New-MockClipboardAdapter
            $st = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $cliCalls = [System.Collections.Generic.List[string]]::new()

            $res = Invoke-OsClipboardRun `
                -RepoRoot $ws.Root -Mode 'guest_qr' -Label "fin-$($fc.Name)" -OutDir '.build/out' `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec $fc.TimeoutSec -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
                -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) [void]$cliCalls.Add($A); if ($A -eq 'open') { $st.Opened = $true; $st.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
                -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clip -Text '0123456789' -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $fc.Script) -WorkDir $W) }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $st `
                -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
                -InjectedClipboardOps $clip.Ops

            Assert-Equal $res.ExitCode $fc.ExpectedExit "$($fc.Name) exit code"
            Assert-Equal $res.Receipt['verdict'] $fc.ExpectedVerdict "$($fc.Name) verdict"
            $step = $res.Receipt['steps']['step1']
            Assert-Equal $step['driver_error_code'] $fc.ErrorCode "$($fc.Name) safe driver error code"
            if ($null -ne $fc.ErrorCode) {
                Assert-Equal $step['driver_error'] 'DRIVER_NONZERO_EXIT' "nonzero classification preserved"
                $receiptText = Get-Content -LiteralPath (Join-Path $ws.Root ($res.Receipt['receipt_path'])) -Raw -Encoding UTF8
                $logText = Get-Content -LiteralPath (Join-Path $ws.Root ($step['driver_log_path'])) -Raw -Encoding UTF8
                $driverLog = $logText | ConvertFrom-Json -AsHashtable
                Assert-Equal $driverLog['driver_result']['driver_error_code'] $fc.ErrorCode "normalized log contains only the safe code"
                foreach ($saved in @(($res.Receipt | ConvertTo-Json -Depth 12), $receiptText, $logText)) {
                    Assert-True (-not $saved.Contains($driverErrorCanary)) "driver error canary never persisted"
                    Assert-True (-not $saved.Contains("Error: $knownCode")) "raw error message never persisted"
                }
            }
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
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipSticky -Text (New-ValidCohostClipboardText) -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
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
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s1Drv = Join-Path $scratchDir 'can-s1.ps1'
        $s2Drv = Join-Path $scratchDir 'can-s2.ps1'
        # Echo full EXPECTED_RECEIVER canary inside pipe output (must NEVER reach disk/receipt/stdout)
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`nWrite-Output '### Ran Playwright code'`r`nWrite-Output 'const EXPECTED_RECEIVER = {`"bank_code`":`"CANARY_BANK_9911`",`"account_number`":`"CANARY_ACCT_88227733`",`"account_name`":`"CANARY_NAME_773344`",`"reference`":`"CANARY_REF_664455`"};'`r`nWrite-Output '### Note'`r`nWrite-Output 'CANARY_CLI_RUN_222'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8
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
                    Set-MockClipboardWrite -Adapter $clipCan -Text $canaries.account_number -OwnerPid 7001
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                }
                Set-MockClipboardWrite -Adapter $clipCan -Text $canaries.reference -OwnerPid 7001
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

        # Scan EVERY file under .build/out (and private driver dir if any remained) except copy-qr-private-expected.json input
        $outRemainingFiles = @(Get-ChildItem -LiteralPath (Join-Path $wsCan.Root '.build\out') -Recurse -File)
        foreach ($c in $allCanaries) {
            Assert-True (-not $receiptJsonStr.Contains($c)) "stdout receipt does not contain canary '$c'"
            Assert-True (-not $receiptDisk.Contains($c)) "disk receipt does not contain canary '$c'"
            foreach ($rf in $outRemainingFiles) {
                $rfText = [System.IO.File]::ReadAllText($rf.FullName, [System.Text.UTF8Encoding]::new($false))
                Assert-True (-not $rfText.Contains($c)) "remaining out file '$($rf.Name)' does not contain canary '$c'"
            }
        }

        $privRemDir = Join-Path $wsCan.Root '.build\bh07-osclip-private'
        if (Test-Path -LiteralPath $privRemDir) {
            $privRemFiles = @(Get-ChildItem -LiteralPath $privRemDir -Recurse -File)
            Assert-Equal $privRemFiles.Count 0 "zero private driver files remain under .build/bh07-osclip-private after PASS"
        }

        $s1Clip = $resCan.Receipt['steps']['step1']['clipboard']
        Assert-Equal $s1Clip['clipboard_length'] $canaries.account_number.Length "step1 clipboard length matches"
        Assert-Equal $s1Clip['expected_length'] $canaries.account_number.Length "step1 expected length matches"
        Assert-Equal $s1Clip['clipboard_sha256_12'] $null "step1 unkeyed clipboard_sha256_12 omitted (OC6)"
        Assert-Equal $s1Clip['expected_sha256_12'] $null "step1 unkeyed expected_sha256_12 omitted (OC6)"
        Assert-True ($s1Clip['clipboard_hmac_12'] -cmatch '\A[0-9a-f]{12}\z') "step1 keyed clipboard_hmac_12 format"
        Assert-Equal $s1Clip['clipboard_hmac_12'] $s1Clip['expected_hmac_12'] "step1 hmac12 matches within run"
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
                    $drvFiles = @(Get-ChildItem -LiteralPath (Join-Path $wsTmp.Root '.build') -Recurse -Filter '*-step1-cohost-copy.js' -File)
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
                Set-MockClipboardWrite -Adapter $clipPin -Text (New-ValidCohostClipboardText) -OwnerPid 7001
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
        foreach ($m in @('GetClipboardSequenceNumber', 'CreateOwnerWindow', 'DestroyOwnerWindow', 'GetSnapshotWithOwner', 'SetTextWithOwner', 'ClearWithOwner')) {
            Assert-True ($null -ne $t.GetMethod($m)) "Win32Clipboard has method $m"
        }
    }

    Invoke-Control 'osclip_oc1_win32_owner_hwnd_required_and_null_owner_blocked' {
        Import-OsClipboardAllFunctions
        $harnessSrc = [System.IO.File]::ReadAllText($osClipPath, [System.Text.UTF8Encoding]::new($false, $true))
        Assert-True (-not $harnessSrc.Contains('OpenClipboard(IntPtr.Zero)')) "Win32 C# never calls OpenClipboard(IntPtr.Zero)"
        Assert-True ($harnessSrc.Contains('CreateWindowExW')) "Win32 C# creates a real harness-owned HWND_MESSAGE window"

        Initialize-OsClipboardWin32Type
        $iface = 'Bh07OsClipboard.IClipboardWin32Api' -as [type]
        Assert-True ($null -ne $iface) "Bh07OsClipboard.IClipboardWin32Api test seam type exists"

        # Simulate Win32 contract via C# test seam compiled cleanly in the same assembly as Win32Clipboard:
        # EmptyClipboard(NULL) causes SetClipboardData to fail, and harness MUST reject Zero owner BEFORE EmptyClipboard!
        $oc1ChildBody = @'
$simNull = [Bh07Oc1SimWin32]::new()
$threwNull = $false
$caughtMod = $null
$modifiedFlag = $false
try {
    $null = [Bh07OsClipboard.Win32Clipboard]::SetTextWithApi($simNull, [IntPtr]::Zero, 'bh07-clip-sentinel-test', [ref]$modifiedFlag)
} catch {
    $threwNull = $true
    if ($null -ne $_.Exception -and $null -ne $_.Exception.Data -and $_.Exception.Data.Contains('ClipboardModified')) {
        $caughtMod = $_.Exception.Data['ClipboardModified']
    }
}
if (-not $threwNull) { throw 'Zero owner must throw' }
if ($simNull.EmptyCalls -ne 0) { throw "EmptyCalls=$($simNull.EmptyCalls)" }
if ($simNull.StoredText -cne 'USER_CLIPBOARD_OC1_INTACT') { throw 'StoredText mutated' }
if ($caughtMod -eq $true) { throw "caughtMod=$caughtMod" }

$simOk = [Bh07Oc1SimWin32]::new()
$hwndOk = $simOk.CreateMessageOwnerWindow()
$modOk = $false
$resSet = [Bh07OsClipboard.Win32Clipboard]::SetTextWithApi($simOk, $hwndOk, 'bh07-clip-sentinel-test', [ref]$modOk)
if (-not $modOk) { throw 'modOk must be true' }
if ($simOk.CurrentOwner -ne $hwndOk) { throw 'CurrentOwner mismatch' }
if ($simOk.StoredText -cne 'bh07-clip-sentinel-test') { throw 'StoredText mismatch' }
if ($resSet.SequenceAfter -lt 102UL) { throw "SeqAfter=$($resSet.SequenceAfter)" }

# Preserve the captured native code even when the failed operation supplies no extended error.
foreach ($setError in @(1418, 0)) {
    $simClob = [Bh07Oc1SimWin32]::new()
    $hwndClob = $simClob.CreateMessageOwnerWindow()
    $simClob.FailSetDataWithErr = $setError
    $simClob.ClobberLastErrorAfterSetFail = 6
    $modClob = $false
    $caughtClob = $null
    try {
        $null = [Bh07OsClipboard.Win32Clipboard]::SetTextWithApi($simClob, $hwndClob, 'sentinel', [ref]$modClob)
    } catch {
        $caughtClob = $_.Exception.InnerException
    }
    if ($caughtClob -isnot [System.ComponentModel.Win32Exception]) { throw 'Expected Win32Exception on SetClipboardData fail' }
    if ($caughtClob.NativeErrorCode -ne $setError) { throw "Expected native code $setError, got $($caughtClob.NativeErrorCode)" }
}
Write-Output 'OC1_WIN32_SEAM_PASS'
'@
        $oc1Probe = Invoke-Win32SeamChildProbe -HarnessPath $osClipPath -ScratchDir $scratchDir -Tag 'oc1' -PowerShellProbeBody $oc1ChildBody
        Assert-Equal $oc1Probe.ExitCode 0 "OC1 Win32 C# seam failed: $($oc1Probe.Output)"
        Assert-True ($oc1Probe.Output.Contains('OC1_WIN32_SEAM_PASS')) "OC1 Win32 seam marker present"
        $setSigParams = $iface.GetMethod('SetUnicodeTextBytes').GetParameters().Count
        Assert-Equal $setSigParams 2 "OC1 SetUnicodeTextBytes must return win32Err before GlobalFree cleanup"

        # Case 3: E2E SimulateNullOwner fails closed BEFORE driver runs AND leaves pre-existing clipboard intact
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $wsOc1 = New-MockOsClipWorkspace -Name 'ws-oc1-null-owner'
        $clipOc1 = New-MockClipboardAdapter -PreExistingText 'USER_CLIPBOARD_OC1_INTACT' -PreExistingOwnerPid 4444
        $clipOc1.State.SimulateNullOwner = $true
        $stOc1 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $oc1DrvRan = @{ Value = $false }
        $resOc1 = Invoke-OsClipboardRun `
            -RepoRoot $wsOc1.Root -Mode 'cohost_copy' -Label 'oc1-null' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stOc1.Opened = $true; $stOc1.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stOc1.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stOc1.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ $oc1DrvRan.Value = $true; throw 'Driver must NOT run when sentinel owner failed' }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stOc1 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipOc1.Ops

        Assert-Equal $resOc1.ExitCode 1 "OC1 failed sentinel owner exits 1"
        Assert-Equal $resOc1.Receipt['case_error'] 'CLIPBOARD_PRE_STEP_FAILED' "OC1 case_error CLIPBOARD_PRE_STEP_FAILED"
        Assert-Equal $oc1DrvRan.Value $false "OC1 driver blocked before launch"
        Assert-Equal $clipOc1.State.ClearCalls 0 "OC1 never calls Clear when SetText failed before EmptyClipboard"
        Assert-Equal $clipOc1.State.Text 'USER_CLIPBOARD_OC1_INTACT' "OC1 pre-existing clipboard untouched"
    }

    Invoke-Control 'osclip_oc2_writer_pid_provenance_and_sequence_strictness' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s1Drv = Join-Path $scratchDir 'oc2-s1.ps1'
        $s2Drv = Join-Path $scratchDir 'oc2-s2.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s2Json'`r`n" | Set-Content -LiteralPath $s2Drv -Encoding UTF8

        # Case A: Rogue external PID 8888 writes EXACT expected value after stage -> MUST FAIL CLIPBOARD_WRITER_NOT_FIREFOX
        $wsExt = New-MockOsClipWorkspace -Name 'ws-oc2-rogue'
        $clipExt = New-MockClipboardAdapter
        $stExt = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resExt = Invoke-OsClipboardRun `
            -RepoRoot $wsExt.Root -Mode 'guest_qr' -Label 'oc2-rogue' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stExt.Opened = $true; $stExt.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stExt.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stExt.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*step2*') { Set-MockClipboardWrite -Adapter $clipExt -Text 'BH07 TEST REF 99' -OwnerPid 8888; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W) }; Set-MockClipboardWrite -Adapter $clipExt -Text '0123456789' -OwnerPid 8888; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 8888; ParentProcessId = 1; Name = 'notepad.exe'; ExecutablePath = 'C:\Windows\System32\notepad.exe'; CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stExt `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipExt.Ops
        Assert-Equal $resExt.ExitCode 2 "OC2 rogue PID writer exits 2"
        Assert-Equal $resExt.Receipt['verdict'] 'FAIL' "OC2 rogue PID writer verdict FAIL"
        Assert-Equal $resExt.Receipt['case_error'] 'CLIPBOARD_WRITER_NOT_FIREFOX' "OC2 rogue PID writer enum CLIPBOARD_WRITER_NOT_FIREFOX"
        Assert-Equal $resExt.Receipt['steps']['step1']['clipboard']['owner_in_firefox_tree'] $false "OC2 owner_in_firefox_tree=false"

        # Case B: sequence == 0 -> CLIPBOARD_SEQUENCE_INVALID
        $wsSeq0 = New-MockOsClipWorkspace -Name 'ws-oc2-seq0'
        $clipSeq0 = New-MockClipboardAdapter
        $stSeq0 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resSeq0 = Invoke-OsClipboardRun `
            -RepoRoot $wsSeq0.Root -Mode 'guest_qr' -Label 'oc2-seq0' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stSeq0.Opened = $true; $stSeq0.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stSeq0.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stSeq0.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*step2*') { Set-MockClipboardWrite -Adapter $clipSeq0 -Text 'BH07 TEST REF 99' -OwnerPid 7001 -ZeroSeq:$true; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W) }; Set-MockClipboardWrite -Adapter $clipSeq0 -Text '0123456789' -OwnerPid 7001 -ZeroSeq:$true; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stSeq0 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipSeq0.Ops
        Assert-Equal $resSeq0.ExitCode 2 "OC2 seq=0 exits 2"
        Assert-Equal $resSeq0.Receipt['case_error'] 'CLIPBOARD_SEQUENCE_INVALID' "OC2 seq=0 returns CLIPBOARD_SEQUENCE_INVALID"

        # Case C: sequence_delta == 0 -> CLIPBOARD_SEQUENCE_INVALID
        $wsD0 = New-MockOsClipWorkspace -Name 'ws-oc2-delta0'
        $clipD0 = New-MockClipboardAdapter
        $stD0 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resD0 = Invoke-OsClipboardRun `
            -RepoRoot $wsD0.Root -Mode 'guest_qr' -Label 'oc2-d0' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stD0.Opened = $true; $stD0.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stD0.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stD0.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*step2*') { Set-MockClipboardWrite -Adapter $clipD0 -Text 'BH07 TEST REF 99' -OwnerPid 7001 -DeltaSeq 0; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W) }; Set-MockClipboardWrite -Adapter $clipD0 -Text '0123456789' -OwnerPid 7001 -DeltaSeq 0; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stD0 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipD0.Ops
        Assert-Equal $resD0.ExitCode 2 "OC2 sequence_delta=0 exits 2"
        Assert-Equal $resD0.Receipt['case_error'] 'CLIPBOARD_SEQUENCE_INVALID' "OC2 sequence_delta=0 returns CLIPBOARD_SEQUENCE_INVALID"

        # Case D: missing owner provenance (OwnerPid=0) -> CLIPBOARD_OWNER_UNKNOWN
        $wsOwn0 = New-MockOsClipWorkspace -Name 'ws-oc2-own0'
        $clipOwn0 = New-MockClipboardAdapter
        $stOwn0 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resOwn0 = Invoke-OsClipboardRun `
            -RepoRoot $wsOwn0.Root -Mode 'guest_qr' -Label 'oc2-own0' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stOwn0.Opened = $true; $stOwn0.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stOwn0.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stOwn0.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*step2*') { Set-MockClipboardWrite -Adapter $clipOwn0 -Text 'BH07 TEST REF 99' -OwnerPid 0 -OwnerHwnd '0x00000000' -DeltaSeq 1; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W) }; Set-MockClipboardWrite -Adapter $clipOwn0 -Text '0123456789' -OwnerPid 0 -OwnerHwnd '0x00000000' -DeltaSeq 1; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stOwn0 `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipOwn0.Ops
        Assert-Equal $resOwn0.ExitCode 2 "OC2 missing owner exits 2"
        Assert-Equal $resOwn0.Receipt['case_error'] 'CLIPBOARD_OWNER_UNKNOWN' "OC2 missing owner returns CLIPBOARD_OWNER_UNKNOWN"

        # Case E: Newly spawned owned Firefox child PID 7002 (delta=2) attributed cleanly + stale step 2 fails mismatch
        $wsChild = New-MockOsClipWorkspace -Name 'ws-oc2-child'
        $clipChild = New-MockClipboardAdapter
        $stChild = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resChild = Invoke-OsClipboardRun `
            -RepoRoot $wsChild.Root -Mode 'guest_qr' -Label 'oc2-child' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stChild.Opened = $true; $stChild.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stChild.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stChild.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*step1*') {
                    Set-MockClipboardWrite -Adapter $clipChild -Text '0123456789' -OwnerPid 7002 -DeltaSeq 2
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                }
                Set-MockClipboardWrite -Adapter $clipChild -Text '0123456789' -OwnerPid 7002 -DeltaSeq 1
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7002; ParentProcessId = 7001; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stChild `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipChild.Ops
        Assert-Equal $resChild.Receipt['steps']['step1']['verdict'] 'PASS' "OC2 owned child Firefox PID 7002 with delta=2 PASSES step1"
        Assert-Equal $resChild.Receipt['steps']['step1']['clipboard']['owner_in_firefox_tree'] $true "OC2 step1 owner_in_firefox_tree=true"
        Assert-Equal $resChild.ExitCode 2 "OC2 stale step1 value reappearing on step2 exits 2"
        Assert-Equal $resChild.Receipt['case_error'] 'CLIPBOARD_VALUE_MISMATCH' "OC2 stale value rejected on step2"
    }

    Invoke-Control 'osclip_oc2_arm_requires_harness_pid_hwnd_and_seq_increase' {
        Import-OsClipboardAllFunctions
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        foreach ($armCase in @(
            @{ Name = 'pid0';   Pid = 0;    Hwnd = '0x00001100'; BumpSeq = $true },
            @{ Name = 'hwnd';   Pid = $PID; Hwnd = '0x00009999'; BumpSeq = $true },
            @{ Name = 'seqeq';  Pid = $PID; Hwnd = '0x00001100'; BumpSeq = $false }
        )) {
            $wsArm = New-MockOsClipWorkspace -Name "ws-oc2-arm-$($armCase.Name)"
            $clipArm = New-MockClipboardAdapter -InitialSeq 100
            $armState = $clipArm.State
            $cCase = $armCase
            $armOps = [ordered]@{
                GetSnapshot = {
                    return [ordered]@{
                        text             = $armState.Text
                        has_unicode_text = [bool]$armState.HasUnicodeText
                        format_count     = [int]$armState.FormatCount
                        sequence         = [uint64]$armState.Seq
                        owner_hwnd       = [string]$armState.OwnerHwnd
                        owner_pid        = [int]$armState.OwnerPid
                    }
                }.GetNewClosure()
                GetText = $clipArm.Ops.GetText
                SetText = {
                    param([string]$Value)
                    $armState.SetCalls++
                    $armState.Text = $Value
                    $armState.HasUnicodeText = $true
                    $armState.FormatCount = 1
                    $armState.OwnerPid = $cCase.Pid
                    $armState.OwnerHwnd = $cCase.Hwnd
                    if ($cCase.BumpSeq) { $armState.Seq++ }
                    return [ordered]@{
                        clipboard_modified = $true
                        owner_hwnd         = $cCase.Hwnd
                        harness_owner_hwnd = $armState.HarnessOwnerHwnd
                        owner_pid          = $cCase.Pid
                        sequence           = [uint64]$armState.Seq
                    }
                }.GetNewClosure()
                Clear   = $clipArm.Ops.Clear
                GetSeq  = $clipArm.Ops.GetSeq
                Dispose = $clipArm.Ops.Dispose
            }
            $stArm = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $drvRan = @{ Value = $false }
            $resArm = Invoke-OsClipboardRun `
                -RepoRoot $wsArm.Root -Mode 'cohost_copy' -Label "arm-$($armCase.Name)" -OutDir '.build/out' `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
                -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stArm.Opened = $true; $stArm.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stArm.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stArm.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
                -InjectedStartRunCodeProcess ({ $drvRan.Value = $true; throw 'driver must not run when arm provenance fails' }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $stArm `
                -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
                -InjectedClipboardOps $armOps
            Assert-Equal $drvRan.Value $false "OC2 arm ($($armCase.Name)) blocks driver execution"
            Assert-Equal $resArm.ExitCode 1 "OC2 arm ($($armCase.Name)) exits 1"
            Assert-Equal $resArm.Receipt['case_error'] 'CLIPBOARD_SENTINEL_VERIFY_FAILED' "OC2 arm ($($armCase.Name)) CLIPBOARD_SENTINEL_VERIFY_FAILED"
        }
    }

    Invoke-Control 'osclip_oc3_conditional_cleanup_order_formats_and_verdict_priority' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s1Drv = Join-Path $scratchDir 'oc3-s1.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8

        # Case A: Partial write failure (EmptyClipboard succeeded then SetClipboardData threw) -> close BEFORE Clear, Clear runs, exit 1
        $wsPart = New-MockOsClipWorkspace -Name 'ws-oc3-partial'
        $clipPart = New-MockClipboardAdapter -PreExistingText 'OLD_TEXT' -PreExistingOwnerPid 4444
        $clipPart.State.PartialWriteFailAfterEmpty = $true
        $stPart = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $eventsPart = $clipPart.State.EventLog
        $resPart = Invoke-OsClipboardRun `
            -RepoRoot $wsPart.Root -Mode 'cohost_copy' -Label 'oc3-partial' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) [void]$eventsPart.Add("cli_$A"); if ($A -eq 'open') { $stPart.Opened = $true; $stPart.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stPart.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stPart.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ throw 'driver must not run after partial SetText error' }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stPart `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipPart.Ops
        Assert-Equal $resPart.ExitCode 1 "OC3 partial SetText exits 1"
        Assert-True ($clipPart.State.ClearCalls -ge 1) "OC3 partial SetText cleans clipboard"
        $closeIdxP = $eventsPart.IndexOf('cli_close')
        $clearIdxP = $eventsPart.IndexOf('Clear')
        Assert-True ($clearIdxP -ge 0 -and $clearIdxP -lt $closeIdxP -and $eventsPart.LastIndexOf('Clear') -gt $closeIdxP) "OC3 clears before owner can disappear and rechecks after close"

        # Case B: Delayed browser write during close gets wiped because Clear runs AFTER close
        $wsLate = New-MockOsClipWorkspace -Name 'ws-oc3-late-write'
        $clipLate = New-MockClipboardAdapter
        $stLate = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $chValid = New-ValidCohostClipboardText
        $chJson = (@{ ok = $true; step = 'cohost_copy'; document_time_origin = $docOrigin; copy_clicked = $true } | ConvertTo-Json -Compress)
        $chDrv = Join-Path $scratchDir 'oc3-ch.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$chJson'`r`n" | Set-Content -LiteralPath $chDrv -Encoding UTF8
        $eventsLate = $clipLate.State.EventLog
        $resLate = Invoke-OsClipboardRun `
            -RepoRoot $wsLate.Root -Mode 'cohost_copy' -Label 'oc3-late' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({
                param($A, $Ar, $W, $T, $S, $Tr)
                [void]$eventsLate.Add("cli_$A")
                if ($A -eq 'open') { $stLate.Opened = $true; $stLate.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stLate.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }
                if ($A -eq 'close') {
                    # Browser flushes a delayed clipboard write right during close!
                    Set-MockClipboardWrite -Adapter $clipLate -Text 'LATE_SENSITIVE_FLUSH' -OwnerPid 7001
                    $stLate.Opened = $false
                    return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true }
                }
            }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipLate -Text $chValid -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stLate `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipLate.Ops
        Assert-Equal $clipLate.State.Text $null "OC3 late browser write during close is cleared after close"
        Assert-True ($eventsLate.LastIndexOf('Clear') -gt $eventsLate.IndexOf('cli_close')) "OC3 Clear runs AFTER cli_close"

        # Case C: Non-text leftover format (FormatCount=1, Text=null) fails cleanup as CLIPBOARD_CLEAR_NOT_EMPTY exit 1
        $wsFmt = New-MockOsClipWorkspace -Name 'ws-oc3-nontext'
        $clipFmt = New-MockClipboardAdapter
        $clipFmt.State.StickyNonTextFormat = $true
        $stFmt = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resFmt = Invoke-OsClipboardRun `
            -RepoRoot $wsFmt.Root -Mode 'cohost_copy' -Label 'oc3-fmt' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stFmt.Opened = $true; $stFmt.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stFmt.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stFmt.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipFmt -Text $chValid -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stFmt `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipFmt.Ops
        Assert-Equal $resFmt.ExitCode 1 "OC3 remaining non-text format fails cleanup exit 1"
        Assert-Equal $resFmt.Receipt['verdict'] 'ERROR' "OC3 non-text format verdict ERROR"
        Assert-Equal $resFmt.Receipt['clipboard_cleared_verified'] $false "OC3 non-text format cleared_verified=false"
        Assert-Equal $resFmt.Receipt['cleanup_error'] 'CLIPBOARD_CLEAR_NOT_EMPTY' "OC3 non-text format enum"

        # Case D: Cleanup failure during PRECONDITION_FAILED (step 2) or RUN_INVALID_OCCLUDED MUST exit 1 ERROR (never 3 or 4)
        $wsPriPre = New-MockOsClipWorkspace -Name 'ws-oc3-pri-pre'
        $clipPriPre = New-MockClipboardAdapter
        $clipPriPre.State.ThrowOnClear = $true
        $stPriPre = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resPriPre = Invoke-OsClipboardRun `
            -RepoRoot $wsPriPre.Root -Mode 'guest_qr' -Label 'oc3-pripre' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stPriPre.Opened = $true; $stPriPre.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stPriPre.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stPriPre.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipPriPre -Text '0123456789' -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stPriPre `
            -InjectedObserverRunner ({ param($St, $P, $M, $T, $StepTag) if ($StepTag -ceq 'guest_copy_reference' -and $St -ceq 'after_open') { return (New-MockObserverSample -StageName 'after_open' -AnyOccluder $true) }; return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipPriPre.Ops
        Assert-Equal $resPriPre.ExitCode 1 "OC3 cleanup error overrides PRECONDITION_FAILED to exit 1"
        Assert-Equal $resPriPre.Receipt['verdict'] 'ERROR' "OC3 cleanup error on precondition verdict ERROR"

        $wsPriOcc = New-MockOsClipWorkspace -Name 'ws-oc3-pri-occ'
        $clipPriOcc = New-MockClipboardAdapter
        $clipPriOcc.State.ThrowOnClear = $true
        $stPriOcc = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $chDurDrv = Join-Path $scratchDir 'oc3-dur.ps1'
        "Start-Sleep -Milliseconds 450`r`nWrite-Output '### Result'`r`nWrite-Output '$chJson'`r`n" | Set-Content -LiteralPath $chDurDrv -Encoding UTF8
        $resPriOcc = Invoke-OsClipboardRun `
            -RepoRoot $wsPriOcc.Root -Mode 'cohost_copy' -Label 'oc3-priocc' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stPriOcc.Opened = $true; $stPriOcc.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stPriOcc.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stPriOcc.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipPriOcc -Text $chValid -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDurDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stPriOcc `
            -InjectedObserverRunner ({ param($St) if ($St -ceq 'during_probe') { return (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true) }; return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipPriOcc.Ops
        Assert-Equal $resPriOcc.ExitCode 1 "OC3 cleanup error overrides RUN_INVALID_OCCLUDED to exit 1"
        Assert-Equal $resPriOcc.Receipt['verdict'] 'ERROR' "OC3 cleanup error on occluded verdict ERROR"

        # Case E: Win32 atomic inspect+EmptyClipboard method runs in ONE single OpenClipboard call + preserves unknown owner
        $oc3SeamBody = @'
$sim1 = [Bh07Oc1SimWin32]::new()
$hwnd1 = $sim1.CreateMessageOwnerWindow()
$sim1.CurrentOwner = $hwnd1
$sim1.StoredText = 'HARNESS_OWNED_DATA'
$cr1 = [Bh07OsClipboard.Win32Clipboard]::ClearIfExpectedWithApi($sim1, $hwnd1, 5555, [int[]]@())
if ($sim1.OpenCalls -ne 1) { throw "Expected single OpenClipboard call (1), got $($sim1.OpenCalls)" }
if ($cr1.Action -cne 'cleared_and_verified' -or (-not $cr1.ClearedVerified) -or $cr1.FormatCountAfter -ne 0) { throw "Unexpected ClearIfExpected result: $($cr1.Action)" }

$simUnk = [Bh07Oc1SimWin32]::new()
$hwndUnk = $simUnk.CreateMessageOwnerWindow()
$simUnk.CurrentOwner = [IntPtr]::Zero
$simUnk.HasUnicode = $true
$simUnk.FormatCount = 1
$simUnk.StoredText = 'UNKNOWN_PID_KEEP'
$crUnk = [Bh07OsClipboard.Win32Clipboard]::ClearIfExpectedWithApi($simUnk, $hwndUnk, 5555, [int[]]@())
if ($simUnk.OpenCalls -ne 1) { throw "Expected single OpenClipboard call on unknown owner, got $($simUnk.OpenCalls)" }
if ($simUnk.EmptyCalls -ne 0) { throw "Unknown non-empty owner must NOT call EmptyClipboard" }
if ($crUnk.Action -cne 'skipped_unknown_owner' -or $crUnk.ClearedVerified -ne $false) { throw "Expected skipped_unknown_owner" }
if ($simUnk.StoredText -cne 'UNKNOWN_PID_KEEP') { throw 'Unknown owner clipboard modified' }
Write-Output 'OC3_SINGLE_OPEN_CLEAR_PASS'
'@
        $oc3Probe = Invoke-Win32SeamChildProbe -HarnessPath $osClipPath -ScratchDir $scratchDir -Tag 'oc3' -PowerShellProbeBody $oc3SeamBody
        Assert-Equal $oc3Probe.ExitCode 0 "OC3 atomic ClearIfExpected C# seam failed: $($oc3Probe.Output)"
        Assert-True ($oc3Probe.Output.Contains('OC3_SINGLE_OPEN_CLEAR_PASS')) "OC3 single-open atomic clear marker present"

        # Case F: close timeout AFTER Touched=true MUST still attempt Clear and exit 1 ERROR
        $wsClsTo = New-MockOsClipWorkspace -Name 'ws-oc3-closeto'
        $clipClsTo = New-MockClipboardAdapter
        $stClsTo = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resClsTo = Invoke-OsClipboardRun `
            -RepoRoot $wsClsTo.Root -Mode 'cohost_copy' -Label 'oc3-closeto' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stClsTo.Opened = $true; $stClsTo.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stClsTo.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { return [pscustomobject]@{ ExitCode = -1; Output = 'close timeout'; TimedOut = $true; CleanupOk = $false } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipClsTo -Text $chValid -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stClsTo `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipClsTo.Ops
        Assert-Equal $resClsTo.ExitCode 1 "OC3 close timeout exits 1 ERROR"
        Assert-Equal $resClsTo.Receipt['cleanup_error'] 'CLOSE_TIMEOUT' "OC3 close timeout preserves CLOSE_TIMEOUT"
        Assert-Equal $resClsTo.Receipt['clipboard_cleared_verified'] $true "OC3 close timeout still clears Touched clipboard"
        Assert-Equal $clipClsTo.State.Text $null "OC3 clipboard nulled despite close timeout"

        # Case G: Unknown owner (OwnerPid=0) non-empty before Clear -> MUST NOT clear and MUST return cleanup ERROR exit 1
        $wsUnk = New-MockOsClipWorkspace -Name 'ws-oc3-unk'
        $clipUnk = New-MockClipboardAdapter
        $stUnk = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $resUnk = Invoke-OsClipboardRun `
            -RepoRoot $wsUnk.Root -Mode 'cohost_copy' -Label 'oc3-unk' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stUnk.Opened = $true; $stUnk.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stUnk.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { Set-MockClipboardWrite -Adapter $clipUnk -Text 'UNKNOWN_KEEP' -OwnerPid 0 -OwnerHwnd '0x00000000'; $stUnk.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipUnk -Text $chValid -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stUnk `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clipUnk.Ops
        Assert-Equal $resUnk.ExitCode 1 "OC3 unknown owner before Clear exits 1 ERROR"
        Assert-Equal $clipUnk.State.ClearCalls 1 "OC3 clears known Firefox data before close and preserves the unknown post-close write"
        Assert-Equal $clipUnk.State.Text 'UNKNOWN_KEEP' "OC3 unknown owner preserves existing clipboard content"
    }

    Invoke-Control 'osclip_oc4_private_driver_ephemeral_cleanup_across_all_exits' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5
        $canaries = [ordered]@{ bank_code = 'CAN_BANK_44'; account_number = 'CAN_ACCT_44'; account_name = 'CAN_NAME_44'; reference = 'CAN_REF_44' }
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s1Drv = Join-Path $scratchDir 'oc4-s1.ps1'
        $s2Drv = Join-Path $scratchDir 'oc4-s2.ps1'
        $failDrv = Join-Path $scratchDir 'oc4-fail.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s2Json'`r`n" | Set-Content -LiteralPath $s2Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Error 'boom'`r`nexit 1`r`n" | Set-Content -LiteralPath $failDrv -Encoding UTF8

        $observedPrivDir = @{ UsedPrivateDir = $false }
        foreach ($branch in @('pass', 'precond-fail', 'driver-fail')) {
            $wsB = New-MockOsClipWorkspace -Name "ws-oc4-$branch" -ExpectedReceiver $canaries
            $clipB = New-MockClipboardAdapter
            $stB = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $resB = Invoke-OsClipboardRun `
                -RepoRoot $wsB.Root -Mode 'guest_qr' -Label "oc4-$branch" -OutDir '.build/out' `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
                -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stB.Opened = $true; $stB.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stB.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stB.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
                -InjectedStartRunCodeProcess ({
                    param($Ar, $W)
                    $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1).Substring('--filename='.Length)
                    if ($fn -like '*bh07-osclip-private*') { $observedPrivDir.UsedPrivateDir = $true }
                    if ($branch -eq 'driver-fail') {
                        return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $failDrv) -WorkDir $W)
                    }
                    if ($fn -like '*step1*') {
                        Set-MockClipboardWrite -Adapter $clipB -Text $canaries.account_number -OwnerPid 7001
                        return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                    }
                    Set-MockClipboardWrite -Adapter $clipB -Text $canaries.reference -OwnerPid 7001
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W)
                }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $stB `
                -InjectedObserverRunner ({ param($St) if ($branch -eq 'precond-fail' -and $St -ceq 'after_open') { return (New-MockObserverSample -StageName 'after_open' -AnyOccluder $true) }; return (New-MockObserverSample -StageName $St) }) `
                -InjectedClipboardOps $clipB.Ops

            Assert-Equal $resB.Receipt['private_driver_ephemeral'] $true "OC4 ($branch) marks private_driver_ephemeral=true"
            Assert-Equal $resB.Receipt['private_driver_deleted_verified'] $true "OC4 ($branch) verifies private driver deleted"
            Assert-Equal $resB.Receipt['steps']['step1']['driver_path'] $null "OC4 ($branch) omits live private driver path"
            Assert-True (-not (($resB.Receipt['steps']['step1']['run_code_argv'] -join ' ').Contains('step1-guest-account.js'))) "OC4 ($branch) redacts --filename private path in receipt"

            $remJs = @(Get-ChildItem -LiteralPath (Join-Path $wsB.Root '.build') -Recurse -Filter '*.js' -File)
            Assert-Equal $remJs.Count 0 "OC4 ($branch) leaves 0 generated .js driver files under .build"
            $outFiles = @(Get-ChildItem -LiteralPath (Join-Path $wsB.Root '.build\out') -Recurse -File)
            foreach ($of in $outFiles) {
                $t = [System.IO.File]::ReadAllText($of.FullName, [System.Text.UTF8Encoding]::new($false))
                foreach ($cv in $canaries.Values) {
                    Assert-True (-not $t.Contains($cv)) "OC4 ($branch) artifact '$($of.Name)' has zero canary '$cv'"
                }
            }
        }
        Assert-True $observedPrivDir.UsedPrivateDir "OC4 step1 driver used ephemeral bh07-osclip-private directory"
    }

    Invoke-Control 'osclip_oc5_cli_sink_audit_and_canary_scan' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5
        $canaries = [ordered]@{ bank_code = 'OC5_BANK'; account_number = 'OC5_ACCT_9988'; account_name = 'OC5_NAME'; reference = 'OC5_REF_77' }
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s1Drv = Join-Path $scratchDir 'oc5-s1.ps1'
        $s2Drv = Join-Path $scratchDir 'oc5-s2.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s2Json'`r`n" | Set-Content -LiteralPath $s2Drv -Encoding UTF8

        foreach ($leakCase in @($false, $true)) {
            $ws5 = New-MockOsClipWorkspace -Name "ws-oc5-$leakCase" -ExpectedReceiver $canaries
            $cliSinkDir = Join-Path $ws5.Root '.playwright-cli'
            New-Item -ItemType Directory -Force -Path $cliSinkDir | Out-Null
            $preExisting = Join-Path $cliSinkDir 'page-preexisting-keep.yml'
            [System.IO.File]::WriteAllText($preExisting, "preexisting: true`n", [System.Text.UTF8Encoding]::new($false))
            $clip5 = New-MockClipboardAdapter
            $st5 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })

            $res5 = Invoke-OsClipboardRun `
                -RepoRoot $ws5.Root -Mode 'guest_qr' -Label 'oc5-sink' -OutDir '.build/out' `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
                -InjectedCliRunner ({
                    param($A, $Ar, $W, $T, $S, $Tr)
                    if ($A -eq 'open') { $st5.Opened = $true; $st5.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st5.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }
                    if ($A -eq 'close') { $st5.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }
                }) `
                -InjectedStartRunCodeProcess ({
                    param($Ar, $W)
                    $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                    if ($fn -like '*step1*') {
                        $newSinkFile = Join-Path $cliSinkDir 'console-new.log'
                        $sinkBody = if ($leakCase) { "error line with $($canaries.account_number)`n" } else { "benign console warning`n" }
                        [System.IO.File]::WriteAllText($newSinkFile, $sinkBody, [System.Text.UTF8Encoding]::new($false))
                        Set-MockClipboardWrite -Adapter $clip5 -Text $canaries.account_number -OwnerPid 7001
                        return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                    }
                    Set-MockClipboardWrite -Adapter $clip5 -Text $canaries.reference -OwnerPid 7001
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W)
                }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $st5 `
                -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
                -InjectedClipboardOps $clip5.Ops

            $audit = $res5.Receipt['cli_sink_audit']
            Assert-True ($null -ne $audit) "OC5 cli_sink_audit present"
            Assert-Equal $audit['pre_existing_count'] 1 "OC5 pre_existing_count=1"
            Assert-Equal $audit['new_or_modified_count'] 1 "OC5 new_or_modified_count=1"
            Assert-Equal $audit['private_canary_scan_performed'] $true "OC5 private_canary_scan_performed=true"
            Assert-Equal $audit['private_canary_detected'] $leakCase "OC5 detects canary=$leakCase accurately"
            Assert-Equal $audit['cleanup_deleted_new_files_count'] 0 "OC5+OC11 NEVER deletes files from .playwright-cli/"
            Assert-True (Test-Path -LiteralPath $preExisting) "OC5 pre-existing .playwright-cli file preserved"
            Assert-True (Test-Path -LiteralPath (Join-Path $cliSinkDir 'console-new.log')) "OC5+OC11 run-created .playwright-cli file preserved on disk for operator cleanup"
            if ($leakCase) {
                Assert-True ($res5.ExitCode -ne 0 -and ($res5.Receipt['verdict'] -cne 'PASS')) "OC5 canary remaining on disk forbids PASS verdict"
                Assert-Equal $res5.Receipt['case_error'] 'CLI_SINK_CANARY_DETECTED' "OC5 canary sets CLI_SINK_CANARY_DETECTED"
                Assert-True (@($audit['canary_relative_paths']) -contains '.playwright-cli/console-new.log') "OC5 records relative path '.playwright-cli/console-new.log'"
            } else {
                Assert-Equal $res5.ExitCode 0 "OC5 benign .playwright-cli file allows PASS"
            }
            $s1LogDisk = Get-Content -LiteralPath (Join-Path $ws5.Root $res5.Receipt['steps']['step1']['driver_log_path']) -Raw -Encoding UTF8 | ConvertFrom-Json -AsHashtable
            Assert-Equal $s1LogDisk['raw_output_sha256'] $null "OC5/OC6 step1 guest log omits unkeyed raw_output_sha256"
        }
    }

    Invoke-Control 'osclip_oc11_cli_sink_preserves_files_and_preinventory_error_blocks_run' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5
        $canaries = [ordered]@{ bank_code = 'OC11_BK'; account_number = 'OC11_ACCT'; account_name = 'OC11_NM'; reference = 'OC11_REF' }
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s1Drv = Join-Path $scratchDir 'oc11-s1.ps1'
        $s2Drv = Join-Path $scratchDir 'oc11-s2.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s2Json'`r`n" | Set-Content -LiteralPath $s2Drv -Encoding UTF8

        # Case A: Pre-existing & concurrent .playwright-cli files BOTH remain untouched byte-for-byte + appended canary in pre-existing triggers non-PASS
        $ws11A = New-MockOsClipWorkspace -Name 'ws-oc11-keep' -ExpectedReceiver $canaries
        $sinkDirA = Join-Path $ws11A.Root '.playwright-cli'
        New-Item -ItemType Directory -Force -Path $sinkDirA | Out-Null
        $preFile = Join-Path $sinkDirA 'other-session.log'
        $preBytes = [System.Text.UTF8Encoding]::new($false).GetBytes("other session line 1`n")
        [System.IO.File]::WriteAllBytes($preFile, $preBytes)
        $preSha = Get-BytesSha256Hex -Bytes $preBytes
        $concFile = Join-Path $sinkDirA 'concurrent-other.log'
        $concContent = "concurrent line 1`n$($canaries.reference)`n"
        $clip11A = New-MockClipboardAdapter
        $st11A = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $res11A = Invoke-OsClipboardRun `
            -RepoRoot $ws11A.Root -Mode 'guest_qr' -Label 'oc11-keep' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $st11A.Opened = $true; $st11A.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st11A.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st11A.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({
                param($Ar, $W)
                $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                if ($fn -like '*step1*') {
                    [System.IO.File]::WriteAllText($concFile, $concContent, [System.Text.UTF8Encoding]::new($false))
                    Set-MockClipboardWrite -Adapter $clip11A -Text $canaries.account_number -OwnerPid 7001
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                }
                Set-MockClipboardWrite -Adapter $clip11A -Text $canaries.reference -OwnerPid 7001
                return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W)
            }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $st11A `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clip11A.Ops

        Assert-True (Test-Path -LiteralPath $preFile) "OC11 pre-existing file preserved"
        Assert-Equal (Get-FileSha256Lower -FilePath $preFile) $preSha "OC11 pre-existing bytes unchanged"
        Assert-True (Test-Path -LiteralPath $concFile) "OC11 concurrent/new file NEVER deleted"
        Assert-Equal ([System.IO.File]::ReadAllText($concFile, [System.Text.UTF8Encoding]::new($false))) $concContent "OC11 concurrent file bytes unchanged"
        Assert-True ($res11A.ExitCode -ne 0 -and ($res11A.Receipt['verdict'] -cne 'PASS')) "OC11 canary in new .playwright-cli file prevents PASS"
        Assert-Equal $res11A.Receipt['case_error'] 'CLI_SINK_CANARY_DETECTED' "OC11 sets CLI_SINK_CANARY_DETECTED"
        Assert-True (@($res11A.Receipt['cli_sink_audit']['canary_relative_paths']) -contains '.playwright-cli/concurrent-other.log') "OC11 reports relative canary path"

        # Case B: Pre-inventory error (.playwright-cli is a file, not dir) MUST fail ERROR exit 1 BEFORE opening browser
        $ws11B = New-MockOsClipWorkspace -Name 'ws-oc11-preerr' -ExpectedReceiver $canaries
        [System.IO.File]::WriteAllText((Join-Path $ws11B.Root '.playwright-cli'), 'not-a-directory', [System.Text.UTF8Encoding]::new($false))
        $clip11B = New-MockClipboardAdapter
        $cliInvoked11B = @{ Value = $false }
        $res11B = Invoke-OsClipboardRun `
            -RepoRoot $ws11B.Root -Mode 'guest_qr' -Label 'oc11-preerr' -OutDir '.build/out' `
            -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({ $cliInvoked11B.Value = $true; throw 'open must not run when .playwright-cli pre-inventory fails' }) `
            -InjectedStartRunCodeProcess ({ throw 'driver must not run' }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) return @() }) `
            -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
            -InjectedClipboardOps $clip11B.Ops
        Assert-Equal $cliInvoked11B.Value $false "OC11 pre-inventory error blocks CLI open"
        Assert-Equal $res11B.ExitCode 1 "OC11 pre-inventory error exits 1 ERROR"
        Assert-Equal $res11B.Receipt['verdict'] 'ERROR' "OC11 pre-inventory error verdict ERROR"
        Assert-Equal $res11B.Receipt['case_error'] 'CLI_SINK_PREINVENTORY_FAILED' "OC11 pre-inventory error code"
    }

    Invoke-Control 'osclip_oc6_no_unkeyed_hashes_and_per_run_hmac_key_discarded' {
        Import-OsClipboardAllFunctions
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $docOrigin = 1764527890123.5
        $canaries = [ordered]@{ bank_code = 'OC6_BK'; account_number = '0998877665'; account_name = 'OC6_NM'; reference = 'OC6_REF_22' }
        $s1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $s1Drv = Join-Path $scratchDir 'oc6-s1.ps1'
        $s2Drv = Join-Path $scratchDir 'oc6-s2.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s1Json'`r`n" | Set-Content -LiteralPath $s1Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$s2Json'`r`n" | Set-Content -LiteralPath $s2Drv -Encoding UTF8

        $acctSha64 = Get-TextSha256Hex -Text $canaries.account_number
        $acctSha12 = $acctSha64.Substring(0, 12)
        $refSha64 = Get-TextSha256Hex -Text $canaries.reference
        $refSha12 = $refSha64.Substring(0, 12)
        $wrongSha64 = Get-TextSha256Hex -Text 'WRONG_VAL_66'
        $wrongSha12 = $wrongSha64.Substring(0, 12)

        $hmacsSeen = [System.Collections.Generic.List[string]]::new()
        foreach ($runIdx in @(1, 2, 3)) {
            $ws6 = New-MockOsClipWorkspace -Name "ws-oc6-$runIdx" -ExpectedReceiver $canaries
            $recvFileSha = Get-FileSha256Lower -FilePath $ws6.ExpectedJsonPath
            $clip6 = New-MockClipboardAdapter
            $st6 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
            $res6 = Invoke-OsClipboardRun `
                -RepoRoot $ws6.Root -Mode 'guest_qr' -Label "oc6-$runIdx" -OutDir '.build/out' `
                -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
                -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $st6.Opened = $true; $st6.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $st6.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $st6.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
                -InjectedStartRunCodeProcess ({
                    param($Ar, $W)
                    $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1)
                    if ($fn -like '*step1*') {
                        $val = if ($runIdx -eq 3) { 'WRONG_VAL_66' } else { $canaries.account_number }
                        Set-MockClipboardWrite -Adapter $clip6 -Text $val -OwnerPid 7001
                        return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s1Drv) -WorkDir $W)
                    }
                    Set-MockClipboardWrite -Adapter $clip6 -Text $canaries.reference -OwnerPid 7001
                    return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $s2Drv) -WorkDir $W)
                }) `
                -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$S) if (-not $S.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc }) }) `
                -InjectedSnapshotState $st6 `
                -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) `
                -InjectedClipboardOps $clip6.Ops

            $json6 = $res6.Receipt | ConvertTo-Json -Depth 12
            Assert-Equal $res6.Receipt['expected_receiver_sha256'] $null "OC6 run $runIdx omits unkeyed expected_receiver_sha256"
            Assert-Equal $res6.Receipt['steps']['step1']['driver_sha256'] $null "OC6 run $runIdx omits unkeyed secret driver_sha256"
            Assert-Equal $res6.Receipt['steps']['step1']['driver_raw_output_sha256'] $null "OC6 run $runIdx omits unkeyed raw_output_sha256"
            foreach ($forbiddenHash in @($recvFileSha, $acctSha64, $acctSha12, $refSha64, $refSha12, $wrongSha64, $wrongSha12)) {
                Assert-True (-not $json6.Contains($forbiddenHash)) "OC6 run $runIdx receipt never exposes unkeyed hash '$forbiddenHash'"
            }
            $c1 = $res6.Receipt['steps']['step1']['clipboard']
            Assert-Equal $c1['clipboard_sha256_12'] $null "OC6 run $runIdx clipboard_sha256_12 omitted"
            Assert-Equal $c1['expected_sha256_12'] $null "OC6 run $runIdx expected_sha256_12 omitted"
            Assert-True ($c1['clipboard_hmac_12'] -cmatch '\A[0-9a-f]{12}\z') "OC6 run $runIdx clipboard_hmac_12 valid 12-hex"
            if ($runIdx -ne 3) {
                Assert-Equal $c1['clipboard_hmac_12'] $c1['expected_hmac_12'] "OC6 run $runIdx matching HMAC correlates"
                [void]$hmacsSeen.Add([string]$c1['clipboard_hmac_12'])
            } else {
                Assert-True ($c1['clipboard_hmac_12'] -cne $c1['expected_hmac_12']) "OC6 mismatch run HMAC differs cleanly"
            }
        }
        Assert-True ($hmacsSeen[0] -cne $hmacsSeen[1]) "OC6 identical inputs across consecutive runs yield distinct ephemeral HMACs (key not reused/fixed)"

        # OC6 R2: Guest step 1 log wrapper writes omitted raw_output_sha256 BEFORE touching disk (never scrubs after write)
        # AND HMAC key Array::Clear sits in an outer finally wrapping everything after key allocation!
        $osClipSrc6 = [System.IO.File]::ReadAllText($osClipPath, [System.Text.UTF8Encoding]::new($false, $true))
        $tks6 = $null; $errs6 = $null
        $ast6 = [System.Management.Automation.Language.Parser]::ParseInput($osClipSrc6, [ref]$tks6, [ref]$errs6)
        Assert-Equal $errs6.Count 0 "OC6 source AST clean"
        $runAst6 = $ast6.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-OsClipboardRun' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $runAst6) "OC6 Invoke-OsClipboardRun AST found"
        $hasKeyWriteGuard = ($runAst6.Extent.Text -match '(?s)\$ephemeralHmacKey\s*=.*?try\s*\{.*Get-PlaywrightCliSinkInventory.*Write-Utf8NoBomSafe.*\}\s*finally\s*\{.*?\[System\.Array\]::Clear\(\$ephemeralHmacKey')
        Assert-True $hasKeyWriteGuard "OC6 ephemeralHmacKey is cleared in outermost finally wrapping sink inventory, cleanup, and receipt write"
        $wrapFnAst = $ast6.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Write-GuardedNormalizedDriverLog' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $wrapFnAst) "OC6 defines local pre-redaction Write-GuardedNormalizedDriverLog wrapper"
    }

    Invoke-Control 'osclip_oc7_win32_native_error_checks_and_clear_semantics' {
        Import-OsClipboardAllFunctions
        Initialize-OsClipboardWin32Type
        $oc7ChildBody = @'
# 1. GlobalUnlock returning false + NO_ERROR (0) succeeds
$simUlOk = [Bh07Oc1SimWin32]::new()
$simUlOk.UnlockReturns = $false; $simUlOk.UnlockErr = 0
$hwnd1 = $simUlOk.CreateMessageOwnerWindow()
$snapUlOk = [Bh07OsClipboard.Win32Clipboard]::GetSnapshotWithApi($simUlOk, $hwnd1)
if ($snapUlOk.Text -cne 'USER_CLIPBOARD_OC1_INTACT') { throw 'Unlock NO_ERROR mismatch' }

# 2. GlobalUnlock returning false + nonzero Win32 error MUST throw
$simUlErr = [Bh07Oc1SimWin32]::new()
$simUlErr.UnlockReturns = $false; $simUlErr.UnlockErr = 6
$threwUlErr = $false
try { $null = [Bh07OsClipboard.Win32Clipboard]::GetSnapshotWithApi($simUlErr, $hwnd1) } catch { $threwUlErr = $true }
if (-not $threwUlErr) { throw 'Unlock err=6 must throw' }

# 3. CloseClipboard returning false MUST throw (both read & clear)
$simClsRead = [Bh07Oc1SimWin32]::new()
$simClsRead.CloseReturns = $false; $simClsRead.CloseErr = 1418
$threwClsRead = $false
try { $null = [Bh07OsClipboard.Win32Clipboard]::GetSnapshotWithApi($simClsRead, $hwnd1) } catch { $threwClsRead = $true }
if (-not $threwClsRead) { throw 'CloseClipboard fail on read must throw' }

$simClsClear = [Bh07Oc1SimWin32]::new()
$simClsClear.CloseReturns = $false; $simClsClear.CloseErr = 1418
$threwClsClear = $false
try { [Bh07OsClipboard.Win32Clipboard]::ClearWithApi($simClsClear, $hwnd1) } catch { $threwClsClear = $true }
if (-not $threwClsClear) { throw 'CloseClipboard fail on clear must throw' }

# 4. GlobalSize == 0 while CF_UNICODETEXT available MUST throw
$simSz0 = [Bh07Oc1SimWin32]::new()
$simSz0.FailZeroGlobalSize = $true
$threwSz0 = $false
try { $null = [Bh07OsClipboard.Win32Clipboard]::GetSnapshotWithApi($simSz0, $hwnd1) } catch { $threwSz0 = $true }
if (-not $threwSz0) { throw 'GlobalSize=0 must throw' }

# 5. Missing NUL terminator in CF_UNICODETEXT buffer MUST throw
$simNoNul = [Bh07Oc1SimWin32]::new()
$simNoNul.OmitNulTerminator = $true
$threwNoNul = $false
try { $null = [Bh07OsClipboard.Win32Clipboard]::GetSnapshotWithApi($simNoNul, $hwnd1) } catch { $threwNoNul = $true }
if (-not $threwNoNul) { throw 'Missing NUL terminator must throw' }

# 6. Genuine empty Unicode NUL buffer vs genuinely empty formatCount=0
$simEmptyStr = [Bh07Oc1SimWin32]::new()
$simEmptyStr.StoredText = ''; $simEmptyStr.HasUnicode = $true; $simEmptyStr.FormatCount = 1
$snapES = [Bh07OsClipboard.Win32Clipboard]::GetSnapshotWithApi($simEmptyStr, $hwnd1)
if ($snapES.Text -cne '') { throw "Expected empty string, got $($snapES.Text)" }
if ($snapES.FormatCount -ne 1) { throw "Expected FormatCount=1, got $($snapES.FormatCount)" }

$simEmptyAll = [Bh07Oc1SimWin32]::new()
$simEmptyAll.StoredText = $null; $simEmptyAll.HasUnicode = $false; $simEmptyAll.FormatCount = 0
$snapEA = [Bh07OsClipboard.Win32Clipboard]::GetSnapshotWithApi($simEmptyAll, $hwnd1)
if ($null -ne $snapEA.Text) { throw 'Expected null text for 0 formats' }
if ($snapEA.FormatCount -ne 0) { throw "Expected FormatCount=0, got $($snapEA.FormatCount)" }

# 7. Lone UTF-16 surrogate before NUL (0x00, 0xD8, 0x00, 0x00) MUST throw via strict UnicodeEncoding
$simSurr = [Bh07Oc1SimWin32]::new()
$simSurr.HasUnicode = $true; $simSurr.FormatCount = 1
$simSurr.CustomRawBytes = [byte[]]@(0x00, 0xD8, 0x00, 0x00)
$threwSurr = $false
try { $null = [Bh07OsClipboard.Win32Clipboard]::GetSnapshotWithApi($simSurr, $hwnd1) } catch { $threwSurr = $true }
if (-not $threwSurr) { throw 'Lone UTF-16 surrogate MUST throw under strict UnicodeEncoding' }
Write-Output 'OC7_WIN32_SEAM_PASS'
'@
        $oc7Probe = Invoke-Win32SeamChildProbe -HarnessPath $osClipPath -ScratchDir $scratchDir -Tag 'oc7' -PowerShellProbeBody $oc7ChildBody
        Assert-Equal $oc7Probe.ExitCode 0 "OC7 Win32 C# seam failed: $($oc7Probe.Output)"
        Assert-True ($oc7Probe.Output.Contains('OC7_WIN32_SEAM_PASS')) "OC7 Win32 seam marker present"
    }

    Invoke-Control 'osclip_oc8_js_equivalent_phone_regex_and_counts_summary_structure' {
        Import-OsClipboardAllFunctions
        $valid = New-ValidCohostClipboardText
        $peopleEmoji = [char]::ConvertFromUtf32(0x1F465)

        # Accented Vietnamese letters touching domestic & international phone numbers MUST fail per JS \b semantics!
        $accentedPhones = @(
            ('s' + [char]0x1ED1 + '0912345678')
            ('0912345678' + [char]0x0111)
            ('g' + [char]0x1ECD + 'i+84912345678')
            ('+84912345678' + [char]0x0111)
        )
        foreach ($ap in $accentedPhones) {
            $rAp = Test-CohostClipboardOracle -Text ($valid + "`n" + $ap)
            Assert-Equal $rAp['oracle_ok'] $false "OC8 accented boundary phone '$ap' rejected"
            Assert-Equal $rAp['oracle_error'] 'COHOST_FORBIDDEN_CONTENT' "OC8 accented phone COHOST_FORBIDDEN_CONTENT"
        }

        # ASCII alphanumeric adjacent digits still not treated as word boundary per JS \b
        $benignNum = Test-CohostClipboardOracle -Text ($valid + "`nRefA0912345678B")
        Assert-Equal $benignNum['oracle_ok'] $true "OC8 ASCII alphanumeric neighbor 'RefA0912345678B' stays allowed like JS"

        # Standalone CR (\r) without LF at end MUST be rejected (matching JS regex)
        $standaloneCr = Test-CohostClipboardOracle -Text ($valid + "`r")
        Assert-Equal $standaloneCr['oracle_ok'] $false "OC8 standalone CR after counts rejected"
        Assert-Equal $standaloneCr['oracle_error'] 'COHOST_COUNTS_MISMATCH' "OC8 standalone CR returns COHOST_COUNTS_MISMATCH"

        # Proper CRLF line endings MUST pass
        $crlfValid = Test-CohostClipboardOracle -Text ($valid.Replace("`n", "`r`n") + "`r`n")
        Assert-Equal $crlfValid['oracle_ok'] $true "OC8 CRLF counts passes"

        # Conflicting duplicate attendance counts line MUST be rejected!
        $conflictCountsLine = $peopleEmoji + ' C' + [char]0x00F3 + ' m' + [char]0x1EB7 + 't: 9 ' + [char]0x00B7 + ' V' + [char]0x1EAF + 'ng: 1 ' + [char]0x00B7 + ' ' + [char]0x0110 + [char]0x00E3 + ' x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n: 0'
        $rConf = Test-CohostClipboardOracle -Text ($valid + "`n" + $conflictCountsLine)
        Assert-Equal $rConf['oracle_ok'] $false "OC8 conflicting second counts line rejected"
        Assert-Equal $rConf['oracle_error'] 'COHOST_COUNTS_MISMATCH' "OC8 conflicting second counts line COHOST_COUNTS_MISMATCH"

        # Unstructured embedded title phrase not on summary title line MUST be rejected
        $midTitle = 'Unrelated text UI Flow Session published to complete inline' + "`n" + $peopleEmoji + ' C' + [char]0x00F3 + ' m' + [char]0x1EB7 + 't: 2 ' + [char]0x00B7 + ' V' + [char]0x1EAF + 'ng: 0 ' + [char]0x00B7 + ' ' + [char]0x0110 + [char]0x00E3 + ' x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n: 2'
        $rMidT = Test-CohostClipboardOracle -Text $midTitle
        Assert-Equal $rMidT['oracle_ok'] $false "OC8 inline un-anchored title phrase rejected"
        Assert-Equal $rMidT['oracle_error'] 'COHOST_TITLE_MISSING' "OC8 un-anchored title phrase returns COHOST_TITLE_MISSING"
    }

    Invoke-Control 'osclip_oc10_vietqr_guard_reinstalled_on_fresh_guest_context_wrapper' {
        Import-OsClipboardAllFunctions
        $tplBytes = [System.IO.File]::ReadAllBytes($templateJsPath)
        $recv = [ordered]@{ bank_code = 'VCB'; account_number = '0123456789'; account_name = 'NGUYEN VAN TEST'; reference = 'BH07 TEST REF 99' }
        $doc1 = 1764527890123.5
        $s1Obj = New-OsClipboardStepDriverBytes -TemplateBytes $tplBytes -Step 'guest_copy_account' -ExpectedReceiver $recv
        $s2Obj = New-OsClipboardStepDriverBytes -TemplateBytes $tplBytes -Step 'guest_copy_reference' -ExpectedDocTimeOrigin $doc1

        $s1File = Join-Path $scratchDir 'oc10-s1.js'
        $s2File = Join-Path $scratchDir 'oc10-s2.js'
        [System.IO.File]::WriteAllBytes($s1File, $s1Obj.bytes)
        [System.IO.File]::WriteAllBytes($s2File, $s2Obj.bytes)

        $oc10ProbePath = Join-Path $scratchDir 'probe-oc10-vietqr.mjs'
        $oc10Code = @'
import fs from 'node:fs';
import assert from 'node:assert/strict';

const fn1 = eval(`(${fs.readFileSync(process.argv[2], 'utf8')})`);
const step2Source = fs.readFileSync(process.argv[3], 'utf8');
const fn2 = eval(`(${step2Source})`);

const sessionUrl = 'http://127.0.0.1:8088/#/sessions/10000000-0000-4000-8000-000000000099';
let currentUrl = 'about:blank';
let accountBtnClicked = false;
let refBtnClicked = false;
let ctxUnrouteCalls = 0;
let pageUnrouteCalls = 0;

function newContext() {
  return {
    routes: [],
    listeners: { request: [], requestfinished: [], requestfailed: [] },
    async route(pattern, handler) { this.routes.push({ pattern, handler }); },
    async unroute() { ctxUnrouteCalls++; },
    on(ev, fn) { this.listeners[ev].push(fn); },
  };
}

async function fireVietqrRequest(ctx, phaseTag) {
  const url = `https://img.vietqr.io/image/VCB-0123456789-compact2.png?amount=100000&addInfo=BH07_${phaseTag}&accountName=TEST`;
  const req = { url: () => url };
  for (const h of ctx.listeners.request) h(req);
  let fulfilled = false;
  for (const r of ctx.routes) {
    if (r.pattern === 'https://img.vietqr.io/**') {
      await r.handler({
        request: () => req,
        async fulfill(options) {
          assert.deepEqual(options, {
            status: 404,
            headers: { 'access-control-allow-origin': 'http://127.0.0.1:8088' },
            contentType: 'text/plain',
            body: '',
          });
          fulfilled = true;
        },
      });
    }
  }
  assert.equal(fulfilled, true, 'VietQR must receive a local response');
  for (const h of ctx.listeners.requestfinished) h(req);
}

const mkLoc = (kind, name) => ({
  first() { return this; },
  async count() { return kind === 'placeholder' ? 0 : 1; },
  async isVisible() { return true; },
  async waitFor() {},
  async scrollIntoViewIfNeeded() {},
  async inputValue() {
    if (name === 'Email') return 'guesta@example.test';
    if (name === 'M\u1eadt kh\u1ea9u') return 'bh07-http-pass-123456';
    return '';
  },
  async press() {},
  async pressSequentially() {},
  async click() {
    if (kind === 'button' && name === 'Sao ch\u00e9p S\u1ed1 t\u00e0i kho\u1ea3n') accountBtnClicked = true;
    if (kind === 'button' && name === 'Sao ch\u00e9p N\u1ed9i dung') refBtnClicked = true;
  },
  async ariaSnapshot() {
    if (currentUrl.endsWith('/#/')) {
      return [
        'B\u1ea1n \u0111ang xem d\u01b0\u1edbi d\u1ea1ng kh\u00e1ch',
        '\u0110\u0103ng Nh\u1eadp / \u0110\u0103ng K\u00fd',
        'guesta@example.test',
        '\u0110\u00e3 x\u00e1c th\u1ef1c',
      ].join('\n');
    }
    const base = [
      'UI Flow Session published to complete',
      'Ph\u1ea7n ph\u00ed c\u1ee7a t\u00f4i',
      'Ph\u1ea7n ph\u00ed c\u1ee7a b\u1ea1n',
      'Chuy\u1ec3n kho\u1ea3n \u0111\u1ec3 thanh to\u00e1n',
      'Kh\u00f4ng t\u1ea3i \u0111\u01b0\u1ee3c \u1ea3nh QR. D\u00f9ng th\u00f4ng tin b\u00ean d\u01b0\u1edbi \u0111\u1ec3 chuy\u1ec3n kho\u1ea3n.',
      'M\u00e3 QR ch\u1ec9 l\u00e0 h\u01b0\u1edbng d\u1eabn chuy\u1ec3n kho\u1ea3n, KH\u00d4NG t\u1ef1 x\u00e1c nh\u1eadn \u0111\u00e3 thu. Ban qu\u1ea3n l\u00fd x\u00e1c nh\u1eadn th\u1ee7 c\u00f4ng sau khi nh\u1eadn ti\u1ec1n.',
      'Ph\u1ea3i tr\u1ea3: 100,000 VN\u0110',
      '\u0110\u00e3 tr\u1ea3: 0 VN\u0110',
      'C\u00f2n l\u1ea1i: 100,000 VN\u0110',
      'Ng\u00e2n h\u00e0ng VCB S\u1ed1 t\u00e0i kho\u1ea3n 0123456789 Ch\u1ee7 t\u00e0i kho\u1ea3n NGUYEN VAN TEST S\u1ed1 ti\u1ec1n 100,000 VN\u0110 N\u1ed9i dung BH07 TEST REF 99 M\u00e3 QR ch\u1ec9 l\u00e0 h\u01b0\u1edbng d\u1eabn',
    ].join('\n');
    const extras = [];
    if (accountBtnClicked) extras.push('\u0110\u00e3 sao ch\u00e9p S\u1ed1 t\u00e0i kho\u1ea3n');
    if (refBtnClicked) extras.push('\u0110\u00e3 sao ch\u00e9p N\u1ed9i dung');
    return extras.length ? `${base}\n${extras.join('\n')}` : base;
  },
});

function makePage(ctx, requireInstalledGuard = false) {
  const assertGuardBeforePage = () => {
    if (requireInstalledGuard) {
      assert.equal(ctx.routes.length, 1, 'install the VietQR guard before touching the page');
      assert.ok(Object.values(ctx.listeners).every(handlers => handlers.length === 1), 'attach the VietQR listeners before touching the page');
    }
  };
  return {
    url() { assertGuardBeforePage(); return currentUrl; },
    context() { return ctx; },
    async goto(u) {
      assertGuardBeforePage();
      if (u === sessionUrl) {
        await fireVietqrRequest(ctx, 'step1_load');
      } else if (u === 'about:blank') {
        assert.equal(refBtnClicked, true, 'retire the fee document after copying');
        await fireVietqrRequest(ctx, 'document_unload');
      }
      currentUrl = u;
    },
    async route() { throw new Error('Must register the VietQR route on the context'); },
    async unroute() { pageUnrouteCalls++; },
    on() { assertGuardBeforePage(); },
    off() {},
    async waitForTimeout() {},
    async evaluate(cb) {
      assertGuardBeforePage();
      globalThis.window = { location: { origin: 'http://127.0.0.1:8088' } };
      globalThis.performance = { timeOrigin: 1764527890123.5 };
      globalThis.requestAnimationFrame = f => setTimeout(f, 0);
      return cb();
    },
    locator(sel) { return mkLoc(sel === 'body' ? 'body' : 'placeholder', ''); },
    getByRole(role, opts) { return mkLoc(role, opts && opts.name); },
    getByText(t) { return mkLoc('text', t); },
  };
}

const r1 = await fn1(makePage(newContext()));
assert.equal(r1.ok, true);
assert.equal(ctxUnrouteCalls, 0);
assert.equal(pageUnrouteCalls, 0);
assert.ok(r1.vietqr_block, 'vietqr_block summary missing');
assert.equal(r1.vietqr_block.route_scope, 'context');
assert.equal(r1.vietqr_block.route_kept_active_after_step, true);
assert.equal(r1.vietqr_block.route_fulfilled_count, 1);
assert.equal(r1.vietqr_block.vietqr_escaped_count, 0);

const step2Context = newContext();
const r2 = await fn2(makePage(step2Context, true));
assert.equal(r2.ok, true);
assert.equal(ctxUnrouteCalls, 0);
assert.equal(pageUnrouteCalls, 0);
assert.equal(r2.vietqr_block.route_scope, 'context');
assert.equal(r2.vietqr_block.route_kept_active_after_step, true);
assert.equal(currentUrl, 'about:blank');
assert.equal(r2.vietqr_block.guard_reinstalled_in_step2, true);
assert.equal(r2.vietqr_block.route_fulfilled_count, 1, 'count only step 2, including document teardown');
assert.equal(r2.vietqr_block.vietqr_seen_count, 1);
assert.equal(r2.vietqr_block.vietqr_escaped_count, 0);

await fireVietqrRequest(step2Context, 'pre_close_same_wrapper');

currentUrl = sessionUrl;
refBtnClicked = false;
const installCall = '? await installGuestContextVietqrGuard() : null';
assert.equal(step2Source.split(installCall).length, 2, 'one step 2 guard installation to remove');
const noInstall = eval(`(${step2Source.replace(installCall, '? null : null')})`);
await assert.rejects(noInstall(makePage(newContext(), true)), /install the VietQR guard before touching the page/);
assert.equal(refBtnClicked, false);
console.log('OC10_FRESH_WRAPPER_AND_MUTANT_OK');
'@
        [System.IO.File]::WriteAllText($oc10ProbePath, $oc10Code, [System.Text.UTF8Encoding]::new($false))
        $nodeCmd = Get-Command 'node' -ErrorAction Stop
        $oc10Res = Invoke-BoundedProcess -ExePath $nodeCmd.Source -ArgList @($oc10ProbePath, $s1File, $s2File) -WorkDir $scratchDir -TimeoutMs 10000
        Assert-Equal $oc10Res.ExitCode 0 "OC10 fresh-wrapper VietQR probe failed: $($oc10Res.Output)"
        Assert-True ($oc10Res.Output.Contains('OC10_FRESH_WRAPPER_AND_MUTANT_OK')) "OC10 fresh-wrapper and mutant marker present"

        # Harness payload validator must reject escaped VietQR requests.
        $badPay1 = Test-OsClipboardDriverPayload -ParsedObject @{ ok = $true; step = 'guest_copy_account'; document_time_origin = $doc1; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 2; vietqr_escaped_count = 1; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } -ExpectedStep 'guest_copy_account'
        Assert-Equal $badPay1['valid'] $false "OC10 harness rejects escaped VietQR request"
        Assert-Equal $badPay1['error'] 'VIETQR_REQUEST_ESCAPED' "OC10 harness returns VIETQR_REQUEST_ESCAPED"

        $vq2 = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 }
        $pay2 = @{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $doc1; copy_clicked = $true; vietqr_block = $vq2 }
        foreach ($marker in @($null, $false, 'true', 'CANARY_REINSTALL_R8', $true)) {
            if ($null -eq $marker) { $vq2.Remove('guard_reinstalled_in_step2') } else { $vq2['guard_reinstalled_in_step2'] = $marker }
            $checked = Test-OsClipboardDriverPayload -ParsedObject $pay2 -ExpectedStep 'guest_copy_reference' -ExpectedDocTimeOrigin $doc1
            Assert-Equal $checked['valid'] ($marker -is [bool] -and $marker) 'OC10 step 2 requires boolean true for reinstallation'
            Assert-Equal ($checked.vietqr_block.Contains('guard_reinstalled_in_step2')) ($marker -is [bool]) 'OC10 receipt preserves only boolean markers'
            if ($marker -is [bool]) {
                Assert-Equal $checked.vietqr_block['guard_reinstalled_in_step2'] $marker 'OC10 receipt preserves marker value'
            }
        }
    }

    Invoke-Control 'osclip_oc12_private_dir_overlap_and_unowned_cleanup_blocked' {
        Import-OsClipboardAllFunctions
        # Part A: OutDir equal to, containing, or inside .build/bh07-osclip-private MUST be rejected
        $ws12 = New-MockOsClipWorkspace -Name 'ws-oc12-guard'
        foreach ($badOut in @('.build/bh07-osclip-private', '.build', '.build/bh07-osclip-private/sub')) {
            $gRes = Invoke-PwshScript -ScriptPath $ws12.HarnessPath -Arguments @('-DryRun', '-Mode', 'cohost_copy', '-OutDir', $badOut) -WorkingDirectory $ws12.Root
            Assert-Equal $gRes.ExitCode 1 "OC12 overlapping OutDir '$badOut' exits 1"
            Assert-True ($gRes.StdOut.Contains('GUARD_INVALID_OUT_DIR')) "OC12 OutDir '$badOut' fails GUARD_INVALID_OUT_DIR"
        }

        # Part B: Remove-VerifiedPrivateRunArtifacts MUST NEVER delete unowned directory or pre-existing files not created by this run
        $unownedDir = Join-Path $scratchDir 'oc12-unowned-priv'
        New-Item -ItemType Directory -Force -Path $unownedDir | Out-Null
        $keepFile = Join-Path $unownedDir 'preexisting-step1-guest-account.js'
        [System.IO.File]::WriteAllText($keepFile, 'PREEXISTING_DO_NOT_DELETE', [System.Text.UTF8Encoding]::new($false))
        $remRes1 = Remove-VerifiedPrivateRunArtifacts -PrivateDirFull $unownedDir -PrivateRootFull $scratchDir -DirCreatedByRun:$false -ExplicitFilePaths @($keepFile)
        Assert-Equal $remRes1 $false "OC12 refuses cleanup of unowned directory (returns false)"
        Assert-True (Test-Path -LiteralPath $keepFile) "OC12 pre-existing unowned file preserved intact"
        Assert-Equal ([System.IO.File]::ReadAllText($keepFile, [System.Text.UTF8Encoding]::new($false))) 'PREEXISTING_DO_NOT_DELETE' "OC12 pre-existing bytes intact"

        # Part C: Directory created by run, but target file pre-occupied/unowned -> created dir must not recursively wipe foreign file!
        $ownedButOccupied = Join-Path $scratchDir 'oc12-owned-dir-foreign-file'
        New-Item -ItemType Directory -Force -Path $ownedButOccupied | Out-Null
        $foreignFile = Join-Path $ownedButOccupied 'foreign-existing.js'
        [System.IO.File]::WriteAllText($foreignFile, 'FOREIGN_FILE_KEEP', [System.Text.UTF8Encoding]::new($false))
        $remRes2 = Remove-VerifiedPrivateRunArtifacts -PrivateDirFull $ownedButOccupied -PrivateRootFull $scratchDir -DirCreatedByRun:$true -ExplicitFilePaths @()
        Assert-Equal $remRes2 $false "OC12 non-empty dir containing unowned file returns false without recursive wipe"
        Assert-True (Test-Path -LiteralPath $foreignFile) "OC12 foreign file inside dir NOT deleted"

        $owned = Join-Path $scratchDir 'oc12-write-ownership'
        $null = New-Item -ItemType Directory -Path $owned
        $registered = [System.Collections.Generic.List[string]]::new()
        $driverPath = Join-Path $owned 'guest.js'
        [System.IO.File]::WriteAllText($driverPath, 'PREEXISTING')
        $bytes = [System.Text.Encoding]::UTF8.GetBytes('OC12_SYNTHETIC')
        $failed = $false
        try {
            Write-PrivateOsClipboardDriver -TargetPath $driverPath -Directory $owned -Driver @{ bytes = $bytes } -CreatedFiles $registered
        } catch { $failed = $true }
        Assert-True $failed "OC12 refuses exclusive create of an occupied target"
        Assert-Equal $registered.Count 0 "OC12 does not register the occupied target"
        Assert-Equal ([System.IO.File]::ReadAllText($driverPath)) 'PREEXISTING' "OC12 preserves occupied target bytes"
        $driverPath = Join-Path $owned 'guest-bad-hash.js'
        $failed = $false
        try {
            Write-PrivateOsClipboardDriver -TargetPath $driverPath -Directory $owned -Driver @{ bytes = $bytes; sha256 = ('0' * 64) } -CreatedFiles $registered
        } catch { $failed = $true }
        Assert-True $failed "OC12 rejects a post-write verification failure"
        Assert-Equal $registered.Count 1 "OC12 registers the created driver before verification"
        Assert-Equal $registered[0] $driverPath "OC12 registers the failed driver's path"
        $null = Remove-VerifiedPrivateRunArtifacts -PrivateDirFull $owned -PrivateRootFull $scratchDir -DirCreatedByRun:$true -ExplicitFilePaths $registered.ToArray()
        Assert-True (-not (Test-Path -LiteralPath $driverPath)) "OC12 removes the driver even after verification fails"
    }

    Invoke-Control 'osclip_oc13_touched_survives_powershell_method_invocation_exception' {
        Import-OsClipboardAllFunctions
        # Must throw via real .NET method invocation from PowerShell (producing real MethodInvocationException wrapper!)
        $oc13ProbeBody = @'
$harnessAst = [System.Management.Automation.Language.Parser]::ParseFile('__HARNESS_PATH__', [ref]$null, [ref]$null)
$helperFn = $harnessAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-ClipboardModifiedException' }, $true) | Select-Object -First 1
if ($null -eq $helperFn) { throw 'Test-ClipboardModifiedException helper missing' }
. ([scriptblock]::Create($helperFn.Extent.Text))

# Case 1: Error BEFORE EmptyClipboard (IntPtr.Zero owner) -> MethodInvocationException wraps InvalidOperationException, Touched=false
$simPre = [Bh07Oc1SimWin32]::new()
$caughtPre = $null
$m = $false
try {
    $null = [Bh07OsClipboard.Win32Clipboard]::SetTextWithApi($simPre, [IntPtr]::Zero, 'sentinel', [ref]$m)
} catch {
    $caughtPre = $_.Exception
}
if ($null -eq $caughtPre) { throw 'Expected exception before EmptyClipboard' }
if ($caughtPre -isnot [System.Management.Automation.MethodInvocationException]) { throw "Expected MethodInvocationException, got $($caughtPre.GetType().FullName)" }
if ((Test-ClipboardModifiedException -Exception $caughtPre) -ne $false) { throw 'Pre-EmptyClipboard error must return ClipboardModified=false' }
if ($simPre.EmptyCalls -ne 0 -or $simPre.StoredText -cne 'USER_CLIPBOARD_OC1_INTACT') { throw 'Pre-Empty error modified clipboard' }

# Case 2: Error AFTER EmptyClipboard (CloseClipboard fails after SetClipboardData!) -> wrapped in MethodInvocationException, InnerException.Data holds ClipboardModified=true!
$simPost = [Bh07Oc1SimWin32]::new()
$hwndPost = $simPost.CreateMessageOwnerWindow()
$simPost.CloseReturns = $false; $simPost.CloseErr = 1418
$caughtPost = $null
try {
    $null = [Bh07OsClipboard.Win32Clipboard]::SetTextWithApi($simPost, $hwndPost, 'sentinel', [ref]$m)
} catch {
    $caughtPost = $_.Exception
}
if ($null -eq $caughtPost) { throw 'Expected exception on post-Empty CloseClipboard failure' }
if ($caughtPost -isnot [System.Management.Automation.MethodInvocationException]) { throw "Expected MethodInvocationException, got $($caughtPost.GetType().FullName)" }
if ((Test-ClipboardModifiedException -Exception $caughtPost) -ne $true) { throw 'Post-Empty CloseClipboard MethodInvocationException must preserve ClipboardModified=true' }
Write-Output 'OC13_METHOD_INVOCATION_PASS'
'@
        $oc13ProbeBody = $oc13ProbeBody.Replace('__HARNESS_PATH__', $osClipPath.Replace("'", "''"))
        $oc13Probe = Invoke-Win32SeamChildProbe -HarnessPath $osClipPath -ScratchDir $scratchDir -Tag 'oc13' -PowerShellProbeBody $oc13ProbeBody
        Assert-Equal $oc13Probe.ExitCode 0 "OC13 MethodInvocationException seam failed: $($oc13Probe.Output)"
        Assert-True ($oc13Probe.Output.Contains('OC13_METHOD_INVOCATION_PASS')) "OC13 seam marker present"
    }

    Invoke-Control 'osclip_oc14_vietqr_fulfill_after_await_and_strict_counters' {
        Import-OsClipboardAllFunctions
        $doc14 = 1764527890123.5
        # Case A: Harness rejects pending > 0, seen != fulfilled, or fulfill_failed > 0.
        $pendPay = Test-OsClipboardDriverPayload -ParsedObject @{
            ok = $true; step = 'guest_copy_account'; document_time_origin = $doc14; copy_clicked = $true
            vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 2; vietqr_seen_count = 3; vietqr_escaped_count = 0; vietqr_pending_count = 1; vietqr_fulfill_failed_count = 0 }
        } -ExpectedStep 'guest_copy_account'
        Assert-Equal $pendPay['valid'] $false "OC14 validator rejects seen=3,fulfilled=2,escaped=0,pending=1"
        Assert-Equal $pendPay['error'] 'VIETQR_ROUTE_INCOMPLETE' "OC14 incomplete error code"

        $fulfillFailPay = Test-OsClipboardDriverPayload -ParsedObject @{
            ok = $true; step = 'guest_copy_reference'; document_time_origin = $doc14; copy_clicked = $true
            vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 1 }
        } -ExpectedStep 'guest_copy_reference' -ExpectedDocTimeOrigin $doc14
        Assert-Equal $fulfillFailPay['valid'] $false "OC14 validator rejects fulfill_failed=1"
        Assert-Equal $fulfillFailPay['error'] 'VIETQR_ROUTE_INCOMPLETE' "OC14 rejects for fulfill failure"

        # Case B: Node probe checks local delivery, event ordering, and the UI fallback gate.
        $tplBytes14 = [System.IO.File]::ReadAllBytes($templateJsPath)
        $recv14 = [ordered]@{ bank_code = 'VCB'; account_number = '0123456789'; account_name = 'NGUYEN VAN TEST'; reference = 'BH07 TEST REF 99' }
        $s1Obj14 = New-OsClipboardStepDriverBytes -TemplateBytes $tplBytes14 -Step 'guest_copy_account' -ExpectedReceiver $recv14
        $s1F14 = Join-Path $scratchDir 'oc14-s1.js'
        [System.IO.File]::WriteAllBytes($s1F14, $s1Obj14.bytes)
        $oc14NodePath = Join-Path $scratchDir 'probe-oc14.mjs'
        $oc14Code = @'
import fs from 'node:fs';
import assert from 'node:assert/strict';
const driverSource = fs.readFileSync(process.argv[2], 'utf8');

async function runMode(outcome, source = driverSource) {
  // Observe the live counter through a read-only hook in the probe's in-memory driver.
  let readFulfilledCount;
  const observeFulfilledCount = read => { readFulfilledCount = read; };
  const observedSource = source.replace('return guard;',
    'observeFulfilledCount(() => guard.routeFulfilledCount); return guard;');
  const fn1 = eval(`(${observedSource})`);
  let currentUrl = 'about:blank';
  let accountBtnClicked = false;
  let routeHandler = null;
  let routePromise = null;
  let releaseFulfill = null;
  const listeners = { request: [], requestfinished: [], requestfailed: [] };
  const ctx = {
    async route(p, h) { routeHandler = h; },
    async unroute() {},
    on(ev, f) { listeners[ev].push(f); },
    off() {},
  };
  const base = [
    'UI Flow Session published to complete',
    'Ph\u1ea7n ph\u00ed c\u1ee7a t\u00f4i', 'Ph\u1ea7n ph\u00ed c\u1ee7a b\u1ea1n',
    'Chuy\u1ec3n kho\u1ea3n \u0111\u1ec3 thanh to\u00e1n',
    outcome === 'no-fallback' ? '' : 'Kh\u00f4ng t\u1ea3i \u0111\u01b0\u1ee3c \u1ea3nh QR. D\u00f9ng th\u00f4ng tin b\u00ean d\u01b0\u1edbi \u0111\u1ec3 chuy\u1ec3n kho\u1ea3n.',
    'M\u00e3 QR ch\u1ec9 l\u00e0 h\u01b0\u1edbng d\u1eabn chuy\u1ec3n kho\u1ea3n, KH\u00d4NG t\u1ef1 x\u00e1c nh\u1eadn \u0111\u00e3 thu. Ban qu\u1ea3n l\u00fd x\u00e1c nh\u1eadn th\u1ee7 c\u00f4ng sau khi nh\u1eadn ti\u1ec1n.',
    'Ph\u1ea3i tr\u1ea3: 100,000 VN\u0110', '\u0110\u00e3 tr\u1ea3: 0 VN\u0110', 'C\u00f2n l\u1ea1i: 100,000 VN\u0110',
    'Ng\u00e2n h\u00e0ng VCB S\u1ed1 t\u00e0i kho\u1ea3n 0123456789 Ch\u1ee7 t\u00e0i kho\u1ea3n NGUYEN VAN TEST S\u1ed1 ti\u1ec1n 100,000 VN\u0110 N\u1ed9i dung BH07 TEST REF 99 M\u00e3 QR ch\u1ec9 l\u00e0 h\u01b0\u1edbng d\u1eabn',
  ].join('\n');
  const mkLoc = (k, n) => ({
    first() { return this; },
    async count() { return k === 'placeholder' ? 0 : 1; },
    async isVisible() { return true; },
    async waitFor() {},
    async scrollIntoViewIfNeeded() {},
    async inputValue() { return n === 'Email' ? 'guesta@example.test' : (n === 'M\u1eadt kh\u1ea9u' ? 'bh07-http-pass-123456' : ''); },
    async press() {},
    async pressSequentially() {},
    async click() { if (k === 'button' && n === 'Sao ch\u00e9p S\u1ed1 t\u00e0i kho\u1ea3n') accountBtnClicked = true; },
    async ariaSnapshot() {
      if (currentUrl.endsWith('/#/')) return 'B\u1ea1n \u0111ang xem d\u01b0\u1edbi d\u1ea1ng kh\u00e1ch\n\u0110\u0103ng Nh\u1eadp / \u0110\u0103ng K\u00fd\nguesta@example.test\n\u0110\u00e3 x\u00e1c th\u1ef1c';
      return accountBtnClicked ? `${base}\n\u0110\u00e3 sao ch\u00e9p S\u1ed1 t\u00e0i kho\u1ea3n` : base;
    },
  });
  const page = {
    url() { return currentUrl; },
    context() { return ctx; },
    async goto(u) {
      currentUrl = u;
      if (u.includes('/sessions/')) {
        const req = { url: () => 'https://img.vietqr.io/image/VCB-0123456789-compact2.png' };
        for (const h of listeners.request) h(req);
        if (outcome === 'unrouted') {
          for (const h of listeners.requestfinished) h(req);
          return;
        }
        routePromise = routeHandler({
          request: () => req,
          async fulfill() {
            await new Promise(res => { releaseFulfill = res; });
            if (outcome === 'reject') throw new Error('simulated fulfill failure');
          },
        });
        assert.equal(typeof releaseFulfill, 'function', 'local fulfillment must have started');
        assert.equal(readFulfilledCount(), 0, 'OC14 fulfilled count while fulfill is pending');
        if (outcome !== 'reject') {
          const event = outcome === 'failed' ? 'requestfailed' : 'requestfinished';
          for (const h of listeners[event]) h(req);
        }
        if (outcome === 'no-fallback') {
          releaseFulfill();
          await routePromise;
        }
      }
    },
    on() {}, off() {},
    async waitForTimeout(ms) {
      if (ms === 25 && outcome !== 'stuck') {
        // Complete the response only when finalization waits for the pending request.
        releaseFulfill();
        await routePromise;
      }
    },
    async evaluate(cb) { globalThis.window = { location: { origin: 'http://127.0.0.1:8088' } }; globalThis.performance = { timeOrigin: 1764527890123.5 }; globalThis.requestAnimationFrame = f => setTimeout(f, 0); return cb(); },
    locator(s) { return mkLoc(s === 'body' ? 'body' : 'placeholder', ''); },
    getByRole(r, o) { return mkLoc(r, o && o.name); },
    getByText(t) { return mkLoc('text', t); },
  };
  return fn1(page);
}

const okRes = await runMode('ok');
assert.equal(okRes.vietqr_block.route_fulfilled_count, 1);
assert.equal(okRes.vietqr_block.vietqr_seen_count, 1);
assert.equal(okRes.vietqr_block.vietqr_pending_count, 0);
assert.equal(okRes.vietqr_block.vietqr_fulfill_failed_count, 0);

for (const outcome of ['reject', 'unrouted', 'failed']) {
  await assert.rejects(runMode(outcome), { message: 'VIETQR_ROUTE_FAILED' });
}
await assert.rejects(runMode('stuck'), { message: 'VIETQR_ROUTE_COUNTERS_INCOMPLETE' });

const earlyIncrement = driverSource.replace(
  /(await route\.fulfill\([\s\S]*?\);)\s+(guard\.routeFulfilledCount\+\+;)/,
  '$2\n        $1',
);
await assert.rejects(runMode('stuck', earlyIncrement), {
  code: 'ERR_ASSERTION',
  actual: 1,
  expected: 0,
  message: /^OC14 fulfilled count while fulfill is pending/,
});

const realNow = Date.now;
let now = realNow();
Date.now = () => (now += 500);
try {
  await assert.rejects(runMode('no-fallback'), { message: 'GUEST_QR_FALLBACK_OR_FEE_UI_MISSING' });
} finally {
  Date.now = realNow;
}
console.log('OC14_FULFILL_AWAIT_AND_FALLBACK_OK');
'@
        [System.IO.File]::WriteAllText($oc14NodePath, $oc14Code, [System.Text.UTF8Encoding]::new($false))
        $nodeCmd = Get-Command 'node' -ErrorAction Stop
        $oc14NodeRes = Invoke-BoundedProcess -ExePath $nodeCmd.Source -ArgList @($oc14NodePath, $s1F14) -WorkDir $scratchDir -TimeoutMs 10000
        Assert-Equal $oc14NodeRes.ExitCode 0 "OC14 Node fulfillment probe failed: $($oc14NodeRes.Output)"
        Assert-True ($oc14NodeRes.Output.Contains('OC14_FULFILL_AWAIT_AND_FALLBACK_OK')) "OC14 marker present"
    }

    Invoke-Control 'osclip_oc15_vietqr_block_allowlist_only_on_pass_and_fail' {
        Import-OsClipboardAllFunctions
        $doc15 = 1764527890123.5
        $failIn = @{
            ok = $true; step = 'guest_copy_account'; document_time_origin = $doc15; copy_clicked = $true
            vietqr_block = @{
                route_scope = 'CANARY_RAW_SCOPE_15'
                route_kept_active_after_step = 'CANARY_RAW_BOOL_15'
                route_fulfilled_count = 1
                vietqr_seen_count = 1
                vietqr_escaped_count = 0
                canary_extra = 'CANARY_EXTRA_KEY_15'
            }
        }
        $payFail = Test-OsClipboardDriverPayload -ParsedObject $failIn -ExpectedStep 'guest_copy_account'
        Assert-Equal $payFail['valid'] $false "OC15 bad vietqr_block rejected"
        $failJson = ($payFail.vietqr_block | ConvertTo-Json -Depth 6 -Compress)
        foreach ($canary in @('CANARY_RAW_SCOPE_15', 'CANARY_RAW_BOOL_15', 'CANARY_EXTRA_KEY_15', 'canary_extra')) {
            Assert-True (-not $failJson.Contains($canary)) "OC15 FAIL vietqr_block never copies '$canary'"
        }

        $passIn = @{
            ok = $true; step = 'guest_copy_account'; document_time_origin = $doc15; copy_clicked = $true
            vietqr_block = @{
                route_scope = 'context'
                route_kept_active_after_step = $true
                route_fulfilled_count = 1
                vietqr_seen_count = 1
                vietqr_escaped_count = 0
                vietqr_pending_count = 0
                vietqr_fulfill_failed_count = 0
                canary_extra = 'CANARY_EXTRA_PASS_15'
            }
        }
        $payPass = Test-OsClipboardDriverPayload -ParsedObject $passIn -ExpectedStep 'guest_copy_account'
        Assert-Equal $payPass['valid'] $true "OC15 PASS allows valid typed allowlist fields"
        $passJson = ($payPass.vietqr_block | ConvertTo-Json -Depth 6 -Compress)
        Assert-True (-not $passJson.Contains('CANARY_EXTRA_PASS_15')) "OC15 PASS vietqr_block strips extra keys"
    }

    Invoke-Control 'osclip_win32_smoke_script_dryrun_and_contract' {
        $smokePath = Join-Path $PSScriptRoot 'firefox_os_clipboard_win32_smoke.ps1'
        Assert-True (Test-Path -LiteralPath $smokePath -PathType Leaf) "Win32 smoke script exists at $smokePath"
        $smokeText = [System.IO.File]::ReadAllText($smokePath, [System.Text.UTF8Encoding]::new($false, $true))
        Assert-True ($smokeText.Contains('firefox_headed_os_clipboard.ps1')) "smoke script reuses production Win32 adapter from firefox_headed_os_clipboard.ps1"
        Assert-True (-not $smokeText.Contains('Add-Type')) "smoke script does NOT duplicate Add-Type Win32 C# definitions"
        $drySmoke = Invoke-PwshScript -ScriptPath $smokePath -Arguments @('-DryRun') -WorkingDirectory (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
        Assert-Equal $drySmoke.ExitCode 0 "Win32 smoke -DryRun exits 0: $($drySmoke.StdOut) $($drySmoke.StdErr)"
        $dryObj = $drySmoke.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $dryObj['dry_run'] $true "Win32 smoke DryRun flag=true"
        Assert-Equal ([int]$dryObj['checks']) 0 "Win32 smoke DryRun checks=0"
        Assert-Equal ([int]$dryObj['failed']) 0 "Win32 smoke DryRun failed=0"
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
        Write-Output "  mutant M1 PASS: weak mode check accepted Cohost_Copy with ExitCode=0"

        # Mutant 2: Drop sentinel changed check in Invoke-OsClipboardStep -> assert driver ran, sentinel kept, and exact oracle outcome COHOST_TITLE_MISSING
        $sentPat = 'if\s*\(-not\s*\$changedFromSentinel\)'
        Assert-Equal ([regex]::Matches($stepAst.Extent.Text, $sentPat)).Count 1 "exact single changedFromSentinel check"
        $mutStepSentText = ($stepAst.Extent.Text -replace 'function\s+Invoke-OsClipboardStep', 'function Invoke-OsClipboardStepMutSent') -replace $sentPat, 'if ($false)'
        . ([scriptblock]::Create($mutStepSentText))
        $mutRunSentText = ($runAst.Extent.Text -replace 'function\s+Invoke-OsClipboardRun', 'function Invoke-OsClipboardRunMutSent') -replace 'Invoke-OsClipboardStep', 'Invoke-OsClipboardStepMutSent'
        . ([scriptblock]::Create($mutRunSentText))
        $wsM2 = New-MockOsClipWorkspace -Name 'ws-mut2'
        $clipM2 = New-MockClipboardAdapter
        $stM2 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m2DriverStarted = @{ Value = $false }
        $m2Res = Invoke-OsClipboardRunMutSent -RepoRoot $wsM2.Root -Mode 'cohost_copy' -Label 'mut2' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM2.Opened = $true; $stM2.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM2.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM2.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) -InjectedStartRunCodeProcess ({ param($Ar, $W) $m2DriverStarted.Value = $true; Set-MockClipboardWrite -Adapter $clipM2 -Text $clipM2.State.Text -OwnerPid 7001 -DeltaSeq 1; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) -InjectedProcessSnapshot $makeSnapM -InjectedSnapshotState $stM2 -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) -InjectedClipboardOps $clipM2.Ops
        Assert-Equal $m2DriverStarted.Value $true "Mutant 2 actually ran driver"
        Assert-Equal $m2Res.Receipt['steps']['step1']['clipboard']['clipboard_changed_from_sentinel'] $false "Mutant 2 intermediate state recorded sentinel unchanged"
        Assert-Equal $m2Res.ExitCode 2 "Mutant 2 leaked past sentinel gate to oracle exit 2"
        Assert-Equal $m2Res.Receipt['case_error'] 'COHOST_TITLE_MISSING' "Mutant 2 specific alternative outcome COHOST_TITLE_MISSING reached"
        Write-Output "  mutant M2 PASS: sentinel unchanged reached Cohost oracle and produced COHOST_TITLE_MISSING"

        # Mutant 3: Change guest exact Ordinal compare to .Trim() -> trailing whitespace leaks PASS
        $gqPat = '\$exactEqual\s*=\s*\[string\]::Equals\(\$ActualText,\s*\$ExpectedText,\s*\[System\.StringComparison\]::Ordinal\)'
        Assert-Equal ([regex]::Matches($gqOracleAst.Extent.Text, $gqPat)).Count 1 "exact single Guest ordinal compare"
        $mutGqText = ($gqOracleAst.Extent.Text -replace 'function\s+Test-GuestClipboardOracle', 'function Test-GuestClipboardOracleMut') -replace $gqPat, '$exactEqual = [string]::Equals($ActualText.Trim(), $ExpectedText.Trim(), [System.StringComparison]::Ordinal)'
        . ([scriptblock]::Create($mutGqText))
        Assert-Equal (Test-GuestClipboardOracleMut -ActualText "0123456789`r`n" -ExpectedText '0123456789')['oracle_ok'] $true "Mutant 3 using Trim() falsely accepts trailing CRLF"
        Write-Output "  mutant M3 PASS: Trim() mutant falsely accepted trailing CRLF"

        # Mutant 4: Drop Cohost counts regex -> wrong count '20' leaks PASS
        $cntPat = '\$countsMatched\s*=\s*\[regex\]::IsMatch\([^\r\n]+\)'
        Assert-Equal ([regex]::Matches($chOracleAst.Extent.Text, $cntPat)).Count 1 "exact single Cohost counts check"
        $mutCntText = ($chOracleAst.Extent.Text -replace 'function\s+Test-CohostClipboardOracle', 'function Test-CohostClipboardOracleMutCnt') -replace $cntPat, '$countsMatched = $true'
        . ([scriptblock]::Create($mutCntText))
        $badCntText = $chValidText.Replace('x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n: 2', 'x' + [char]0x00E1 + 'c nh' + [char]0x1EAD + 'n: 20')
        Assert-Equal (Test-CohostClipboardOracleMutCnt -Text $badCntText)['oracle_ok'] $true "Mutant 4 dropping counts regex leaks wrong count 20"
        Write-Output "  mutant M4 PASS: dropped counts check leaked wrong count 20"

        # Mutant 5: Drop Cohost forbidden increment -> 200,000 VND leaks PASS
        $forbPat = '\$forbiddenMatches\+\+'
        Assert-Equal ([regex]::Matches($chOracleAst.Extent.Text, $forbPat)).Count 1 "exact single Cohost forbidden counter increment"
        $mutForbText = ($chOracleAst.Extent.Text -replace 'function\s+Test-CohostClipboardOracle', 'function Test-CohostClipboardOracleMutForb') -replace $forbPat, '# MUT_DROPPED_FORBIDDEN'
        . ([scriptblock]::Create($mutForbText))
        Assert-Equal (Test-CohostClipboardOracleMutForb -Text ($chValidText + "`n200,000 VND"))['oracle_ok'] $true "Mutant 5 dropping forbidden counter leaks finance amount"
        Write-Output "  mutant M5 PASS: dropped forbidden increment leaked 200,000 VND"

        # Mutant 6: Drop document_time_origin equality check in Test-OsClipboardDriverPayload -> changed document leaks PASS
        $docPat = 'if\s*\(\$docOrigin\s*-ne\s*\[double\]\$ExpectedDocTimeOrigin\)'
        Assert-Equal ([regex]::Matches($payAst.Extent.Text, $docPat)).Count 1 "exact single document_time_origin check"
        $mutDocText = ($payAst.Extent.Text -replace 'function\s+Test-OsClipboardDriverPayload', 'function Test-OsClipboardDriverPayloadMut') -replace $docPat, 'if ($false)'
        . ([scriptblock]::Create($mutDocText))
        Assert-Equal (Test-OsClipboardDriverPayloadMut -ParsedObject @{ ok = $true; step = 'guest_copy_reference'; copy_clicked = $true; document_time_origin = 9999999999999.0; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } -ExpectedStep 'guest_copy_reference' -ExpectedDocTimeOrigin $docOrigin)['valid'] $true "Mutant 6 dropping timeOrigin check accepts changed document"
        Write-Output "  mutant M6 PASS: dropped document_time_origin check accepted mismatched origin"

        # Mutant 7: Drop clipReadErr check -> assert driver ran, poll throw injected, and exact wrong fallback CLIPBOARD_EMPTY reached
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
        $m7DriverStarted = @{ Value = $false }
        $m7PollThrows = @{ Count = 0 }
        $m7Ops = [ordered]@{
            GetSnapshot     = { if ($m7St.ClearCalls -gt 0) { $m7St.ThrowOnGet = $false; return (& $clipM7.Ops.GetSnapshot) }; if (-not $m7St.ThrowOnGet) { return (& $clipM7.Ops.GetSnapshot) }; $m7PollThrows.Count++; throw 'poll read err' }.GetNewClosure()
            GetText         = { if ($m7St.ClearCalls -gt 0) { return $m7St.Text }; if ($m7St.ThrowOnGet) { $m7PollThrows.Count++; throw 'poll read err' }; return $m7St.Text }.GetNewClosure()
            SetText         = $clipM7.Ops.SetText
            Clear           = $clipM7.Ops.Clear
            ClearIfExpected = { param([int]$HarnessPid, [int[]]$AllowedPids = @()) $m7St.ThrowOnGet = $false; return (& $clipM7.Ops.ClearIfExpected $HarnessPid $AllowedPids) }.GetNewClosure()
            GetSeq          = $clipM7.Ops.GetSeq
            Dispose         = $clipM7.Ops.Dispose
        }
        $m7Res = Invoke-OsClipboardRunMutRead -RepoRoot $wsM7.Root -Mode 'cohost_copy' -Label 'mut7' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM7.Opened = $true; $stM7.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM7.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM7.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) -InjectedStartRunCodeProcess ({ param($Ar, $W) $m7DriverStarted.Value = $true; $clipM7.State.ThrowOnGet = $true; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) -InjectedProcessSnapshot $makeSnapM -InjectedSnapshotState $stM7 -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) -InjectedClipboardOps $m7Ops
        Assert-Equal $m7DriverStarted.Value $true "Mutant 7 actually ran driver"
        Assert-True ($m7PollThrows.Count -ge 1) "Mutant 7 injected at least 1 poll read exception ($($m7PollThrows.Count))"
        Assert-Equal $m7Res.ExitCode 2 "Mutant 7 exited 2 via wrong classification"
        Assert-Equal $m7Res.Receipt['case_error'] 'CLIPBOARD_EMPTY' "Mutant 7 misclassified read error as CLIPBOARD_EMPTY"
        Write-Output "  mutant M7 PASS: dropped clipReadErr misclassified injected read exception as CLIPBOARD_EMPTY"

        # Mutant 8: Drop the post-close Clear -> a late clipboard write remains despite the pre-close clear
        $clrPat = '\$atomicClearRes\s*=\s*Invoke-OsClipboardAtomicClear[^\r\n]+'
        Assert-Equal ([regex]::Matches($runAst.Extent.Text, $clrPat)).Count 1 "exact single finally Invoke-OsClipboardAtomicClear call"
        $mutClrText = ($runAst.Extent.Text -replace 'function\s+Invoke-OsClipboardRun', 'function Invoke-OsClipboardRunMutClr') -replace $clrPat, '$atomicClearRes = [ordered]@{ action = ''cleared_and_verified''; cleared_verified = $true }'
        . ([scriptblock]::Create($mutClrText))
        $wsM8 = New-MockOsClipWorkspace -Name 'ws-mut8'
        $clipM8 = New-MockClipboardAdapter
        $stM8 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m8Res = Invoke-OsClipboardRunMutClr -RepoRoot $wsM8.Root -Mode 'cohost_copy' -Label 'mut8' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false `
            -InjectedCliRunner ({
                param($A, $Ar, $W, $T, $S, $Tr)
                if ($A -eq 'open') {
                    $stM8.Opened = $true
                    $stM8.SpawnedAtUtc = [datetime]::UtcNow
                    & $Tr 999 $stM8.SpawnedAtUtc
                } elseif ($A -eq 'close') {
                    Set-MockClipboardWrite -Adapter $clipM8 -Text 'M8_LATE_SYNTHETIC_WRITE' -OwnerPid 7001
                    $stM8.Opened = $false
                }
                return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true }
            }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipM8 -Text $chValidText -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) `
            -InjectedProcessSnapshot $makeSnapM -InjectedSnapshotState $stM8 -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) -InjectedClipboardOps $clipM8.Ops
        Assert-Equal $m8Res.Receipt['clipboard_pre_close_action'] 'cleared_and_verified' "Mutant 8 still clears before close"
        Assert-Equal $m8Res.ExitCode 0 "Mutant 8 incorrectly reports PASS"
        Assert-Equal $clipM8.State.Text 'M8_LATE_SYNTHETIC_WRITE' "Mutant 8 leaves the late write"
        Write-Output "  mutant M8 PASS: dropped post-close Clear left the late write"

        # Mutant 9 (OC2): Drop Firefox PID tree ownership verification -> rogue PID 8888 falsely PASSes as Firefox
        $ownPat = '\$ownerInFirefoxTree\s*=\s*\(\$verifiedPids\s*-contains\s*\$ownerPidSeen\)'
        Assert-Equal ([regex]::Matches($stepAst.Extent.Text, $ownPat)).Count 1 "exact single ownerInFirefoxTree check"
        $mutStepOwnText = ($stepAst.Extent.Text -replace 'function\s+Invoke-OsClipboardStep', 'function Invoke-OsClipboardStepMutOwn') -replace $ownPat, '$ownerInFirefoxTree = $true'
        . ([scriptblock]::Create($mutStepOwnText))
        $mutRunOwnText = ($runAst.Extent.Text -replace 'function\s+Invoke-OsClipboardRun', 'function Invoke-OsClipboardRunMutOwn') -replace 'Invoke-OsClipboardStep', 'Invoke-OsClipboardStepMutOwn'
        . ([scriptblock]::Create($mutRunOwnText))
        $wsM9 = New-MockOsClipWorkspace -Name 'ws-mut9'
        $clipM9 = New-MockClipboardAdapter
        $stM9 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $snapWithRogue = {
            param([bool]$D, [hashtable]$S)
            if (-not $S.Opened) { return @() }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $S.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $S.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $S.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 8888; ParentProcessId = 1; Name = 'notepad.exe'; ExecutablePath = 'C:\Windows\System32\notepad.exe'; CreationTimeUtc = $S.SpawnedAtUtc }
            )
        }
        $m9Res = Invoke-OsClipboardRunMutOwn -RepoRoot $wsM9.Root -Mode 'cohost_copy' -Label 'mut9' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM9.Opened = $true; $stM9.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM9.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM9.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipM9 -Text $chValidText -OwnerPid 8888; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) -InjectedProcessSnapshot $snapWithRogue -InjectedSnapshotState $stM9 -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) -InjectedClipboardOps $clipM9.Ops
        Assert-Equal $m9Res.Receipt['steps']['step1']['clipboard']['owner_pid'] 8888 "Mutant 9 intermediate owner_pid=8888"
        Assert-Equal $m9Res.Receipt['steps']['step1']['clipboard']['owner_in_firefox_tree'] $true "Mutant 9 intermediate owner_in_firefox_tree falsely true"
        Assert-Equal $m9Res.Receipt['steps']['step1']['clipboard']['oracle_ok'] $true "Mutant 9 step1 oracle_ok=true for rogue PID 8888"
        Assert-Equal $m9Res.Receipt['steps']['step1']['verdict'] 'PASS' "Mutant 9 step1 verdict PASS for rogue PID 8888 instead of FAIL"
        Assert-Equal $m9Res.Receipt['steps']['step1']['case_error'] $null "Mutant 9 step1 omits CLIPBOARD_WRITER_NOT_FIREFOX"
        Assert-Equal $clipM9.State.ClearCalls 0 "Mutant 9 finally ClearIfExpected still preserves rogue PID 8888"
        Assert-Equal $m9Res.Receipt['cleanup_error'] 'CLIPBOARD_OWNER_LOST_BEFORE_CLEAR' "Mutant 9 finally sees unflagged rogue owner"
        Write-Output "  mutant M9 PASS: dropped Firefox PID ownership check caused step1 to PASS rogue PID 8888"

        # Mutant 10 (OC2): Drop sequence_delta >= 1 check -> DeltaSeq=0 falsely PASSes
        $seqDeltaPat = 'if\s*\(\$null\s*-eq\s*\$seqDelta\s*-or\s*\$seqDelta\s*-lt\s*1UL\)'
        Assert-Equal ([regex]::Matches($stepAst.Extent.Text, $seqDeltaPat)).Count 1 "exact single seqDelta check"
        $mutStepSeqText = ($stepAst.Extent.Text -replace 'function\s+Invoke-OsClipboardStep', 'function Invoke-OsClipboardStepMutSeq') -replace $seqDeltaPat, 'if ($false)'
        . ([scriptblock]::Create($mutStepSeqText))
        $mutRunSeqText = ($runAst.Extent.Text -replace 'function\s+Invoke-OsClipboardRun', 'function Invoke-OsClipboardRunMutSeq') -replace 'Invoke-OsClipboardStep', 'Invoke-OsClipboardStepMutSeq'
        . ([scriptblock]::Create($mutRunSeqText))
        $wsM10 = New-MockOsClipWorkspace -Name 'ws-mut10'
        $clipM10 = New-MockClipboardAdapter
        $stM10 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m10Res = Invoke-OsClipboardRunMutSeq -RepoRoot $wsM10.Root -Mode 'cohost_copy' -Label 'mut10' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM10.Opened = $true; $stM10.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM10.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM10.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipM10 -Text $chValidText -OwnerPid 7001 -DeltaSeq 0; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDrv) -WorkDir $W) }) -InjectedProcessSnapshot $makeSnapM -InjectedSnapshotState $stM10 -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) -InjectedClipboardOps $clipM10.Ops
        Assert-Equal ([int64]$m10Res.Receipt['steps']['step1']['clipboard']['sequence_delta']) 0 "Mutant 10 intermediate sequence_delta=0"
        Assert-Equal $m10Res.Receipt['steps']['step1']['clipboard']['sequence_delta_is_one'] $false "Mutant 10 intermediate sequence_delta_is_one=false"
        Assert-Equal $m10Res.ExitCode 0 "Mutant 10 exits 0 PASS with sequence_delta=0"
        Assert-Equal $m10Res.Receipt['verdict'] 'PASS' "Mutant 10 verdict PASS with sequence_delta=0"
        Write-Output "  mutant M10 PASS: dropped sequence_delta>=1 check accepted delta=0 as PASS"

        # Mutant 11 (OC3): Drop Touched conditional cleanup guard -> precondition fail wipes untouched user clipboard
        $touchClrPat = 'if\s*\(\$clipboardTouchState\[''Touched''\]\s*-eq\s*\$true\)\s*\{\s*try\s*\{'
        Assert-Equal ([regex]::Matches($runAst.Extent.Text, $touchClrPat)).Count 1 "exact single finally Touched Clear guard"
        $mutTouchText = ($runAst.Extent.Text -replace 'function\s+Invoke-OsClipboardRun', 'function Invoke-OsClipboardRunMutTouch') -replace $touchClrPat, 'if ($true) { try {'
        . ([scriptblock]::Create($mutTouchText))
        $wsM11 = New-MockOsClipWorkspace -Name 'ws-mut11'
        $clipM11 = New-MockClipboardAdapter -PreExistingText 'USER_CLIPBOARD_KEEP' -PreExistingOwnerPid $PID
        $stM11 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m11Res = Invoke-OsClipboardRunMutTouch -RepoRoot $wsM11.Root -Mode 'cohost_copy' -Label 'mut11' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM11.Opened = $true; $stM11.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM11.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM11.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) -InjectedStartRunCodeProcess ({ throw 'driver must not run' }) -InjectedProcessSnapshot $makeSnapM -InjectedSnapshotState $stM11 -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St -AnyOccluder $true) }) -InjectedClipboardOps $clipM11.Ops
        Assert-Equal $m11Res.ExitCode 3 "Mutant 11 intermediate precondition exits 3"
        Assert-Equal $clipM11.State.SetCalls 0 "Mutant 11 intermediate SetCalls=0 (clipboard untouched)"
        Assert-Equal $clipM11.State.ClearCalls 1 "Mutant 11 unconditionally ran Clear on untouched clipboard"
        Assert-Equal $clipM11.State.Text $null "Mutant 11 wiped USER_CLIPBOARD_KEEP"
        Write-Output "  mutant M11 PASS: dropped Touched guard wiped untouched pre-existing clipboard"

        # Mutant 12 (OC3): Invert verdict priority (RUN_INVALID_OCCLUDED before ERROR) -> cleanup error masked as exit 4
        $priPat = '\$verdict\s*=\s*if\s*\(-not\s*\$overallInfraOk\)\s*\{\s*''ERROR''\s*\}\s*elseif\s*\(\$overallRunInvalidOccluded\)\s*\{\s*''RUN_INVALID_OCCLUDED''\s*\}'
        Assert-Equal ([regex]::Matches($runAst.Extent.Text, $priPat)).Count 1 "exact single verdict precedence branch"
        $mutPriText = ($runAst.Extent.Text -replace 'function\s+Invoke-OsClipboardRun', 'function Invoke-OsClipboardRunMutPri') -replace $priPat, '$verdict = if ($overallRunInvalidOccluded) { ''RUN_INVALID_OCCLUDED'' } elseif (-not $overallInfraOk) { ''ERROR'' }'
        . ([scriptblock]::Create($mutPriText))
        $wsM12 = New-MockOsClipWorkspace -Name 'ws-mut12'
        $clipM12 = New-MockClipboardAdapter
        $clipM12.State.ThrowOnClear = $true
        $stM12 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $chDurDrvM12 = Join-Path $scratchDir 'mut12-dur.ps1'
        "Start-Sleep -Milliseconds 450`r`nWrite-Output '### Result'`r`nWrite-Output '$chJson'`r`n" | Set-Content -LiteralPath $chDurDrvM12 -Encoding UTF8
        $m12Res = Invoke-OsClipboardRunMutPri -RepoRoot $wsM12.Root -Mode 'cohost_copy' -Label 'mut12' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM12.Opened = $true; $stM12.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM12.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM12.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) -InjectedStartRunCodeProcess ({ param($Ar, $W) Set-MockClipboardWrite -Adapter $clipM12 -Text $chValidText -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $chDurDrvM12) -WorkDir $W) }) -InjectedProcessSnapshot $makeSnapM -InjectedSnapshotState $stM12 -InjectedObserverRunner ({ param($St) if ($St -ceq 'during_probe') { return (New-MockObserverSample -StageName 'during_probe' -AnyOccluder $true) }; return (New-MockObserverSample -StageName $St) }) -InjectedClipboardOps $clipM12.Ops
        Assert-Equal $m12Res.Receipt['cleanup_ok'] $false "Mutant 12 intermediate cleanup_ok=false"
        Assert-Equal $m12Res.Receipt['cleanup_error'] 'CLIPBOARD_CLEAR_FAILED' "Mutant 12 intermediate cleanup_error=CLIPBOARD_CLEAR_FAILED"
        Assert-Equal $m12Res.Receipt['run_invalid_occluded'] $true "Mutant 12 intermediate run_invalid_occluded=true"
        Assert-Equal $m12Res.Receipt['verdict'] 'RUN_INVALID_OCCLUDED' "Mutant 12 masked ERROR as RUN_INVALID_OCCLUDED"
        Assert-Equal $m12Res.ExitCode 4 "Mutant 12 masked exit 1 as exit 4"
        Write-Output "  mutant M12 PASS: reordered verdict precedence masked cleanup ERROR behind exit 4"

        # Mutant 13 (OC4): Stub private driver cleanup -> private .js driver containing secret remains on disk
        $privClrPat = '\$privateDriverDeletedVerified\s*=\s*Remove-VerifiedPrivateRunArtifacts[^\r\n]+'
        Assert-Equal ([regex]::Matches($runAst.Extent.Text, $privClrPat)).Count 1 "exact single Remove-VerifiedPrivateRunArtifacts call"
        $mutPrivText = ($runAst.Extent.Text -replace 'function\s+Invoke-OsClipboardRun', 'function Invoke-OsClipboardRunMutPriv') -replace $privClrPat, '$privateDriverDeletedVerified = $true'
        . ([scriptblock]::Create($mutPrivText))
        $m13Canaries = [ordered]@{ bank_code = 'M13_BANK'; account_number = 'M13_ACCT_777'; account_name = 'M13_OWNER'; reference = 'M13_REF_888' }
        $wsM13 = New-MockOsClipWorkspace -Name 'ws-mut13' -ExpectedReceiver $m13Canaries
        $clipM13 = New-MockClipboardAdapter
        $stM13 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $m13S1Json = (@{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $m13S2Json = (@{ ok = $true; step = 'guest_copy_reference'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; guard_reinstalled_in_step2 = $true; route_fulfilled_count = 0; vietqr_seen_count = 0; vietqr_escaped_count = 0; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } | ConvertTo-Json -Compress)
        $m13S1Drv = Join-Path $scratchDir 'mut13-s1.ps1'
        $m13S2Drv = Join-Path $scratchDir 'mut13-s2.ps1'
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$m13S1Json'`r`n" | Set-Content -LiteralPath $m13S1Drv -Encoding UTF8
        "Start-Sleep -Milliseconds 350`r`nWrite-Output '### Result'`r`nWrite-Output '$m13S2Json'`r`n" | Set-Content -LiteralPath $m13S2Drv -Encoding UTF8
        $m13Res = Invoke-OsClipboardRunMutPriv -RepoRoot $wsM13.Root -Mode 'guest_qr' -Label 'mut13' -OutDir '.build/out' -SampleIntervalMs 150 -MaxSamples 20 -MaxWindows 32 -OpenTimeoutSec 10 -DriverTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 5000 -ClipboardTimeoutMs 500 -ClipboardPollIntervalMs 50 -DryRun:$false -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stM13.Opened = $true; $stM13.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stM13.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stM13.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) -InjectedStartRunCodeProcess ({ param($Ar, $W) $fn = ($Ar | Where-Object { $_ -like '--filename=*' } | Select-Object -First 1); if ($fn -like '*step2*') { Set-MockClipboardWrite -Adapter $clipM13 -Text $m13Canaries.reference -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $m13S2Drv) -WorkDir $W) }; Set-MockClipboardWrite -Adapter $clipM13 -Text $m13Canaries.account_number -OwnerPid 7001; return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $m13S1Drv) -WorkDir $W) }) -InjectedProcessSnapshot $makeSnapM -InjectedSnapshotState $stM13 -InjectedObserverRunner ({ param($St) return (New-MockObserverSample -StageName $St) }) -InjectedClipboardOps $clipM13.Ops
        $m13LeftJs = @(Get-ChildItem -LiteralPath (Join-Path $wsM13.Root '.build') -Recurse -Filter '*.js' -File)
        Assert-Equal $m13Res.Receipt['private_driver_deleted_verified'] $true "Mutant 13 intermediate claimed private_driver_deleted_verified=true"
        Assert-Equal $m13Res.ExitCode 0 "Mutant 13 intermediate exited 0 PASS"
        Assert-True ($m13LeftJs.Count -ge 1) "Mutant 13 left private .js driver files on disk ($($m13LeftJs.Count))"
        $m13Joined = ($m13LeftJs | ForEach-Object { [System.IO.File]::ReadAllText($_.FullName, [System.Text.UTF8Encoding]::new($false)) }) -join "`n"
        Assert-True ($m13Joined.Contains('M13_ACCT_777')) "Mutant 13 leaked secret M13_ACCT_777 in leftover ephemeral .js driver"
        Write-Output "  mutant M13 PASS: stubbed private cleanup left M13_ACCT_777 inside disk .js driver"

        # Mutant 14 (OC8): Revert ASCII phone boundary to .NET \b -> misses 'số0912345678' and leaks PASS
        $phonePat = [regex]::Escape('(?<![A-Za-z0-9_])0[0-9]{8,10}(?![A-Za-z0-9_])')
        Assert-Equal ([regex]::Matches($chOracleAst.Extent.Text, $phonePat)).Count 1 "exact single ASCII phone boundary regex"
        $mutPhoneText = ($chOracleAst.Extent.Text -replace 'function\s+Test-CohostClipboardOracle', 'function Test-CohostClipboardOracleMutPhone') -replace $phonePat, '\b0[0-9]{8,10}\b'
        . ([scriptblock]::Create($mutPhoneText))
        $unicodePhoneInput = $chValidText + "`ns" + [char]0x1ED1 + '0912345678'
        $m14Out = Test-CohostClipboardOracleMutPhone -Text $unicodePhoneInput
        Assert-Equal $m14Out['forbidden_match_count'] 0 "Mutant 14 intermediate .NET \b missed Unicode-adjacent phone"
        Assert-Equal $m14Out['oracle_ok'] $true "Mutant 14 falsely passed oracle_ok=true on s[1ED1]0912345678"
        Write-Output "  mutant M14 PASS: .NET \b boundary mutant missed Unicode-adjacent phone digits"

        # Mutant 15 (OC10): Drop vietqr_escaped_count > 0 check -> escaped VietQR request falsely validates
        $vqEscPat = 'if\s*\(\$escCnt\s*-gt\s*0\)\s*\{'
        Assert-Equal ([regex]::Matches($payAst.Extent.Text, $vqEscPat)).Count 1 "exact single vietqr_escaped_count check"
        $mutVqText = ($payAst.Extent.Text -replace 'function\s+Test-OsClipboardDriverPayload', 'function Test-OsClipboardDriverPayloadMutVq') -replace $vqEscPat, 'if ($false) {'
        . ([scriptblock]::Create($mutVqText))
        $m15Out = Test-OsClipboardDriverPayloadMutVq -ParsedObject @{ ok = $true; step = 'guest_copy_account'; document_time_origin = $docOrigin; copy_clicked = $true; vietqr_block = @{ route_scope = 'context'; route_kept_active_after_step = $true; route_fulfilled_count = 1; vietqr_seen_count = 1; vietqr_escaped_count = 1; vietqr_pending_count = 0; vietqr_fulfill_failed_count = 0 } } -ExpectedStep 'guest_copy_account'
        Assert-Equal $m15Out['vietqr_block']['vietqr_escaped_count'] 1 "Mutant 15 intermediate vietqr_escaped_count=1 preserved"
        Assert-Equal $m15Out['valid'] $true "Mutant 15 falsely returned valid=true when VietQR escaped"
        Write-Output "  mutant M15 PASS: dropped vietqr_escaped_count>0 check accepted escaped VietQR request"
    }
} finally {
    if (Test-Path -LiteralPath $scratchDir) {
        Remove-Item -LiteralPath $scratchDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$smokeScriptPath = Join-Path $PSScriptRoot 'firefox_os_clipboard_win32_smoke.ps1'
$shaBlock = [ordered]@{
    common                 = if (Test-Path -LiteralPath $commonPath) { Get-FileSha256Lower -FilePath $commonPath } else { $null }
    guarded_run            = if (Test-Path -LiteralPath $guardedRunPath) { Get-FileSha256Lower -FilePath $guardedRunPath } else { $null }
    twophase               = if (Test-Path -LiteralPath $twophasePath) { Get-FileSha256Lower -FilePath $twophasePath } else { $null }
    observer               = if (Test-Path -LiteralPath $observerPath) { Get-FileSha256Lower -FilePath $observerPath } else { $null }
    os_clipboard_harness   = if (Test-Path -LiteralPath $osClipPath) { Get-FileSha256Lower -FilePath $osClipPath } else { $null }
    os_clipboard_template  = if (Test-Path -LiteralPath $templateJsPath) { Get-FileSha256Lower -FilePath $templateJsPath } else { $null }
    os_clipboard_win32_smoke = if (Test-Path -LiteralPath $smokeScriptPath) { Get-FileSha256Lower -FilePath $smokeScriptPath } else { $null }
    os_clipboard_controls  = Get-FileSha256Lower -FilePath $PSCommandPath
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
