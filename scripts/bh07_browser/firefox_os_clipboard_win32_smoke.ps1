param(
    [switch]$DryRun,
    [ValidateRange(1, 60000)]
    [int]$ChildTimeoutMs = 10000
)

$ErrorActionPreference = 'Stop'
# Preserve caller parameters BEFORE dot-sourcing harness (harness also declares [switch]$DryRun in its param block)
$smokeDryRun = [bool]$DryRun
$smokeChildTimeoutMs = [int]$ChildTimeoutMs
$harnessPath = Join-Path $PSScriptRoot 'firefox_headed_os_clipboard.ps1'
if (-not (Test-Path -LiteralPath $harnessPath -PathType Leaf)) {
    Write-Output (@{ dry_run = $smokeDryRun; ok = $false; checks = 0; failed = 1; error = 'HARNESS_MISSING' } | ConvertTo-Json -Compress)
    exit 1
}

# Reuse exact production Win32 adapter from harness (never duplicate Win32 C# compilation)
. $harnessPath

$plannedChecks = @(
    'create_owner_hwnd',
    'write_and_read_synthetic_unicode_crlf',
    'repeat_read_stable',
    'second_process_lock_fails_with_win32_error_and_preserves_clipboard',
    'external_owner_preserved_by_conditional_clear',
    'owned_clear_verifies_zero_formats_and_destroy_hwnd'
)

if ($smokeDryRun) {
    Initialize-OsClipboardWin32Type
    $hasOps = ($null -ne (Get-Command 'Get-DefaultOsClipboardOps' -ErrorAction SilentlyContinue))
    $hasClr = ($null -ne (('Bh07OsClipboard.Win32Clipboard' -as [type]).GetMethod('ClearIfExpectedWithOwner')))
    $okDry = $hasOps -and $hasClr
    Write-Output ([ordered]@{
        dry_run        = $true
        ok             = $okDry
        adapter_source = 'scripts/bh07_browser/firefox_headed_os_clipboard.ps1'
        synthetic_only = $true
        checks         = 0
        failed         = $(if ($okDry) { 0 } else { 1 })
        planned_checks = $plannedChecks
    } | ConvertTo-Json -Compress)
    exit $(if ($okDry) { 0 } else { 1 })
}

Initialize-OsClipboardWin32Type
$win32 = [Bh07OsClipboard.Win32Clipboard]
$checksRun = 0
$checksFailed = 0
$details = [System.Collections.Generic.List[object]]::new()
$hwnd = [IntPtr]::Zero
$syntheticSentinel = 'BH07-WIN32-SMOKE-T' + [char]0x1ED5 + 'ng-' + [char]0x0111 + "`r`nLine2-" + ([guid]::NewGuid().ToString('N').Substring(0, 8))
$externalSentinel = 'BH07-EXT-SYNTH-LOCK-RELEASED'

function Record-SmokeCheck {
    param([string]$Name, [bool]$Passed, $Meta = $null)
    $script:checksRun++
    if (-not $Passed) { $script:checksFailed++ }
    $entry = [ordered]@{ name = $Name; ok = $Passed }
    if ($null -ne $Meta) { $entry['meta'] = $Meta }
    [void]$script:details.Add($entry)
    Write-Output ("$Name " + $(if ($Passed) { 'PASS' } else { 'FAIL' }))
}

$childProc = $null
try {
    $hwnd = $win32::CreateOwnerWindow()
    $hwndHex = ('0x{0:X8}' -f $hwnd.ToInt64())
    Record-SmokeCheck -Name 'create_owner_hwnd' -Passed ($hwnd -ne [IntPtr]::Zero) -Meta @{ owner_hwnd = $hwndHex }

    $preSeq = [uint64]$win32::GetClipboardSequenceNumber()
    $setRes = $win32::SetTextWithOwner($hwnd, $syntheticSentinel)
    $snap1 = $win32::GetSnapshotWithOwner($hwnd)
    $ordMatch1 = [string]::Equals([string]$snap1.Text, $syntheticSentinel, [System.StringComparison]::Ordinal)
    $seqOk1 = ($snap1.Sequence -ne 0UL) -and ($snap1.Sequence -ne $preSeq) -and ($setRes.SequenceAfter -ne $preSeq)
    $ownOk1 = ($snap1.OwnerPid -eq $PID) -and ($snap1.OwnerHwndHex -ceq $hwndHex)
    Record-SmokeCheck -Name 'write_and_read_synthetic_unicode_crlf' -Passed ($ordMatch1 -and $seqOk1 -and $ownOk1) -Meta @{
        ordinal_match    = $ordMatch1
        seq_nonzero_inc  = $seqOk1
        owner_pid_match  = ($snap1.OwnerPid -eq $PID)
        owner_hwnd_match = ($snap1.OwnerHwndHex -ceq $hwndHex)
    }

    $snap2 = $win32::GetSnapshotWithOwner($hwnd)
    $stableOk = [string]::Equals([string]$snap2.Text, $syntheticSentinel, [System.StringComparison]::Ordinal) -and ($snap2.Sequence -eq $snap1.Sequence) -and
        ($snap2.OwnerPid -eq $PID) -and ($snap2.OwnerHwndHex -ceq $hwndHex)
    Record-SmokeCheck -Name 'repeat_read_stable' -Passed $stableOk -Meta @{ seq_equal = ($snap2.Sequence -eq $snap1.Sequence) }

    # Second PowerShell process reusing production Bh07OsClipboard.Win32Clipboard locks OS clipboard, then writes external synthetic owner
    $pwshExe = (Get-Process -Id $PID).Path
    $childCode = @"
`$ErrorActionPreference = 'Stop'
. '$($harnessPath.Replace("'", "''"))'
Initialize-OsClipboardWin32Type
`$api = [Bh07OsClipboard.Win32Clipboard].GetField('RealApi', [System.Reflection.BindingFlags]'NonPublic,Static').GetValue(`$null)
`$chHwnd = [Bh07OsClipboard.Win32Clipboard]::CreateOwnerWindow()
try {
    if (-not `$api.OpenClipboard(`$chHwnd)) { throw ('CHILD_OPEN_FAILED:' + `$api.LastError()) }
    [Console]::Out.WriteLine('LOCK_READY')
    [Console]::Out.Flush()
    `$cmd1 = [Console]::In.ReadLine()
    if (`$cmd1 -ne 'UNLOCK_ONLY') { throw 'UNEXPECTED_CMD1' }
    if (-not `$api.CloseClipboard()) { throw 'CHILD_CLOSE_FAILED' }
    [Console]::Out.WriteLine('UNLOCKED')
    [Console]::Out.Flush()
    `$cmd2 = [Console]::In.ReadLine()
    if (`$cmd2 -ne 'DO_EXT_WRITE') { throw 'UNEXPECTED_CMD2' }
    `$null = [Bh07OsClipboard.Win32Clipboard]::SetTextWithOwner(`$chHwnd, '$externalSentinel')
    [Console]::Out.WriteLine('EXT_WRITTEN')
    [Console]::Out.Flush()
    `$null = [Console]::In.ReadLine()
    `$childClear = [Bh07OsClipboard.Win32Clipboard]::ClearIfExpectedWithOwner(`$chHwnd, `$PID, [int[]]@())
    if (-not `$childClear.ClearedVerified) { throw 'CHILD_CLEAR_NOT_VERIFIED' }
} finally {
    if (`$chHwnd -ne [IntPtr]::Zero) { [Bh07OsClipboard.Win32Clipboard]::DestroyOwnerWindow(`$chHwnd) }
}
"@
    $encChild = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($childCode))
    $psi = [System.Diagnostics.ProcessStartInfo]::new($pwshExe, "-NoProfile -EncodedCommand $encChild")
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $childProc = [System.Diagnostics.Process]::Start($psi)

    $readyTask = $childProc.StandardOutput.ReadLineAsync()
    if (-not $readyTask.Wait($smokeChildTimeoutMs)) { throw 'CHILD_LOCK_TIMEOUT' }
    if ($readyTask.Result -cne 'LOCK_READY') { throw "CHILD_LOCK_UNEXPECTED:$($readyTask.Result)" }

    $lockErrCode = 0
    $lockModified = $null
    $threwLock = $false
    try {
        $null = $win32::SetTextWithOwner($hwnd, 'MUST_NOT_OVERWRITE_WHILE_LOCKED')
    } catch {
        $threwLock = $true
        $lockModified = (Test-ClipboardModifiedException -Exception $_.Exception)
        $cur = $_.Exception
        while ($null -ne $cur) {
            if ($cur -is [System.ComponentModel.Win32Exception]) { $lockErrCode = $cur.NativeErrorCode; break }
            $cur = $cur.InnerException
        }
    }

    $childProc.StandardInput.WriteLine('UNLOCK_ONLY')
    $childProc.StandardInput.Flush()
    $unlockTask = $childProc.StandardOutput.ReadLineAsync()
    if (-not $unlockTask.Wait($smokeChildTimeoutMs)) { throw 'CHILD_UNLOCK_TIMEOUT' }
    if ($unlockTask.Result -cne 'UNLOCKED') { throw "CHILD_UNLOCK_UNEXPECTED:$($unlockTask.Result)" }

    $afterLockSnap = $win32::GetSnapshotWithOwner($hwnd)
    $preservedDuringLock = [string]::Equals([string]$afterLockSnap.Text, $syntheticSentinel, [System.StringComparison]::Ordinal) -and
        ($afterLockSnap.Sequence -eq $snap2.Sequence) -and ($afterLockSnap.OwnerHwndHex -ceq $hwndHex) -and ($afterLockSnap.OwnerPid -eq $PID)
    Record-SmokeCheck -Name 'second_process_lock_fails_with_win32_error_and_preserves_clipboard' -Passed ($threwLock -and $lockErrCode -ne 0 -and (-not $lockModified) -and $preservedDuringLock) -Meta @{
        threw     = $threwLock
        win32_err = $lockErrCode
        modified  = $lockModified
        preserved = $preservedDuringLock
    }

    $childProc.StandardInput.WriteLine('DO_EXT_WRITE')
    $childProc.StandardInput.Flush()
    $extTask = $childProc.StandardOutput.ReadLineAsync()
    if (-not $extTask.Wait($smokeChildTimeoutMs)) { throw 'CHILD_EXT_WRITE_TIMEOUT' }
    if ($extTask.Result -cne 'EXT_WRITTEN') { throw "CHILD_EXT_UNEXPECTED:$($extTask.Result)" }

    $externalSnap = $win32::GetSnapshotWithOwner($hwnd)
    $ownerChanged = ($externalSnap.OwnerPid -eq $childProc.Id) -and ($externalSnap.OwnerHwndHex -cne $hwndHex) -and ($externalSnap.OwnerHwndHex -cne '0x00000000')
    $sequenceChanged = ($externalSnap.Sequence -ne 0UL) -and ($externalSnap.Sequence -ne $afterLockSnap.Sequence)
    $skipRes = $win32::ClearIfExpectedWithOwner($hwnd, $PID, [int[]]@())
    $afterSkipSnap = $win32::GetSnapshotWithOwner($hwnd)
    $preservedExt = [string]::Equals($afterSkipSnap.Text, $externalSentinel, [System.StringComparison]::Ordinal) -and
        ($afterSkipSnap.Sequence -eq $externalSnap.Sequence) -and ($afterSkipSnap.OwnerPid -eq $externalSnap.OwnerPid) -and
        ($afterSkipSnap.OwnerHwndHex -ceq $externalSnap.OwnerHwndHex) -and ($afterSkipSnap.FormatCount -eq $externalSnap.FormatCount)
    $skipOk = ($skipRes.Action -ceq 'skipped_external_owner') -and (-not $skipRes.ClearedVerified) -and
        ($skipRes.ObservedOwnerPid -eq $childProc.Id) -and ($skipRes.SequenceAfter -eq $externalSnap.Sequence)
    Record-SmokeCheck -Name 'external_owner_preserved_by_conditional_clear' -Passed ($ownerChanged -and $sequenceChanged -and $skipOk -and $preservedExt) -Meta @{
        action        = [string]$skipRes.Action
        observed_pid  = [int]$skipRes.ObservedOwnerPid
        preserved_fmt = [int]$afterSkipSnap.FormatCount
        owner_changed = $ownerChanged
        sequence_changed = $sequenceChanged
        exact_data_preserved = $preservedExt
    }

    $childProc.StandardInput.WriteLine('CLEANUP_AND_EXIT')
    $childProc.StandardInput.Flush()
    if (-not $childProc.WaitForExit($smokeChildTimeoutMs)) { throw 'CHILD_EXIT_TIMEOUT' }
    if ($childProc.ExitCode -ne 0) { throw "CHILD_EXIT_NONZERO:$($childProc.ExitCode)" }

    $null = $win32::SetTextWithOwner($hwnd, $syntheticSentinel)
    $clrRes = $win32::ClearIfExpectedWithOwner($hwnd, $PID, [int[]]@())
    $finalSnap = $win32::GetSnapshotWithOwner($hwnd)
    $clrOk = ($clrRes.Action -ceq 'cleared_and_verified') -and $clrRes.ClearedVerified -and ($clrRes.FormatCountAfter -eq 0) -and (-not $clrRes.HasUnicodeAfter) -and ($finalSnap.FormatCount -eq 0) -and (-not $finalSnap.HasUnicodeText) -and ($null -eq $finalSnap.Text)
    if ($clrOk) {
        $win32::DestroyOwnerWindow($hwnd)
        $hwnd = [IntPtr]::Zero
    }
    Record-SmokeCheck -Name 'owned_clear_verifies_zero_formats_and_destroy_hwnd' -Passed $clrOk -Meta @{
        action       = [string]$clrRes.Action
        format_after = [int]$finalSnap.FormatCount
        has_unicode  = [bool]$finalSnap.HasUnicodeText
        owner_destroyed = ($hwnd -eq [IntPtr]::Zero)
        child_exit = 0
    }
} finally {
    if ($null -ne $childProc) {
        try {
            if (-not $childProc.HasExited) {
                $childProc.StandardInput.Close()
                if (-not $childProc.WaitForExit($smokeChildTimeoutMs)) {
                    $childProc.Kill($true)
                    [void]$childProc.WaitForExit($smokeChildTimeoutMs)
                }
            }
        } finally {
            $childProc.Dispose()
        }
    }
    if ($hwnd -ne [IntPtr]::Zero) {
        try {
            $curClr = $win32::ClearIfExpectedWithOwner($hwnd, $PID, [int[]]@())
        } catch {}
        try { $win32::DestroyOwnerWindow($hwnd) } catch {}
    }
}

Write-Output ([ordered]@{
    dry_run = $false
    ok      = ($checksFailed -eq 0)
    checks  = $checksRun
    failed  = $checksFailed
    results = $details
} | ConvertTo-Json -Depth 6 -Compress)
exit $(if ($checksFailed -eq 0) { 0 } else { 1 })
