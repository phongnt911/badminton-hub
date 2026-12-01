param(
    [string]$FixtureLabel = 'android',
    [string]$Label = 'android-lifecycle',
    [string]$OutDir = '.build/bh07-android-lifecycle-run',
    [string]$DeviceSerial = 'emulator-5554',
    [string]$PackageName = 'com.badmintonhub.badminton_hub',
    [string]$AdbPath = '',
    [string]$ExpectedAvdName = 'bh07_api36',
    [string]$ExpectedApkRelPath = 'build/app/outputs/flutter-apk/app-debug.apk',
    [string]$LocalRuntimeConfigRelPath = '.build/android-local-runtime/flutter-local.json',
    [string]$OwnerEmail = 'ownera@example.test',
    [string]$OwnerPassword = '',
    [string]$StepTimeoutMs = '25000',
    [string]$OfflineObserveWindowMs = '1500',
    [string]$GateTimeoutSeconds = '30',
    [string]$KeepAliveDrainSeconds = '16',
    [switch]$DryRun,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$UnexpectedArgs = @()
)

$ErrorActionPreference = 'Stop'
$script:GuardErrorCode = 'GUARD_UNEXPECTED_ERROR'
$script:GuardErrorMsg = 'Guard failed: unexpected error'

. (Join-Path $PSScriptRoot 'android_ui.ps1')

function Fail-RunnerGuard {
    param(
        [string]$Code,
        [string]$Message
    )
    $script:GuardErrorCode = $Code
    $script:GuardErrorMsg = "Guard failed: $Message"
    throw "RUNNER_GUARD:$Code"
}

function Fail-LifecycleCheck {
    param(
        [string]$Code,
        [string]$Message
    )
    $ex = [System.InvalidOperationException]::new("LIFECYCLE_FAIL:${Code}: $Message")
    $ex.Data['LifecycleFailCode'] = $Code
    throw $ex
}

function Get-RunnerExceptionInfo {
    param([Exception]$Exception)
    $cur = $Exception
    while ($null -ne $cur) {
        if ($null -ne $cur.Data -and $cur.Data.Contains('LifecycleFailCode')) {
            return [pscustomobject]@{
                Category = 'FAIL'
                Code     = [string]$cur.Data['LifecycleFailCode']
                Message  = [string]$cur.Message
            }
        }
        if ($null -ne $cur.Data -and $cur.Data.Contains('AndroidUiErrorCode')) {
            $uiCode = [string]$cur.Data['AndroidUiErrorCode']
            $cat = if ($uiCode -in @(
                    'UI_ADB_NOT_FOUND', 'UI_ADB_COMMAND_FAILED', 'UI_ADB_TIMEOUT',
                    'UI_DEVICE_NOT_READY', 'UI_TARGET_GUARD_FAILED', 'UI_DUMP_FAILED',
                    'UI_DUMP_CLEANUP_FAILED', 'UI_XML_PARSE_FAILED',
                    'UI_INVALID_INPUT_TEXT', 'UI_SAFE_LOG_VIOLATION'
                )) {
                'ERROR'
            } else {
                'FAIL'
            }
            return [pscustomobject]@{
                Category = $cat
                Code     = $uiCode
                Message  = [string]$cur.Message
            }
        }
        $msg = [string]$cur.Message
        if ($msg -match 'LIFECYCLE_FAIL:([A-Z][A-Z0-9_]+):') {
            return [pscustomobject]@{
                Category = 'FAIL'
                Code     = $Matches[1]
                Message  = $msg
            }
        }
        if ($msg -match 'RUNNER_GUARD:([A-Z][A-Z0-9_]+)') {
            return [pscustomobject]@{
                Category = 'ERROR'
                Code     = $Matches[1]
                Message  = $script:GuardErrorMsg
            }
        }
        $cur = $cur.InnerException
    }
    return [pscustomobject]@{
        Category = 'ERROR'
        Code     = 'UNEXPECTED_RUNNER_ERROR'
        Message  = 'Unexpected runner error'
    }
}

function Test-AndroidFixtureLabel {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return $false }
    return ($Value -cmatch '\Aandroid(-r[1-9])?\z')
}

function Test-AndroidRunLabel {
    param([string]$Value)
    if ([string]::IsNullOrEmpty($Value)) { return $false }
    if ($Value -cnotmatch '\A[a-z0-9-]{1,40}\z') { return $false }
    if ($Value -match '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}') { return $false }
    if ($Value -match '[0-9a-fA-F]{32}') { return $false }
    return $true
}

function Get-StringSha256Hex12 {
    param([string]$Value)
    $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes(([string]$Value))
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant().Substring(0, 12)
    } finally {
        $sha.Dispose()
    }
}

function Get-FileSha256HexLower {
    param([string]$FilePath)
    $bytes = [System.IO.File]::ReadAllBytes($FilePath)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Write-Utf8NoBomSafe {
    param(
        [string]$FilePath,
        [string]$Content
    )
    $parent = Split-Path -Parent $FilePath
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }
    if (Test-Path -LiteralPath $FilePath) {
        $item = Get-Item -LiteralPath $FilePath -Force
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or $item.PSIsContainer) {
            Fail-RunnerGuard 'GUARD_INVALID_OUT_DIR' 'Refusing to write to reparse point or directory'
        }
    }
    $enc = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($FilePath, $Content, $enc)
}

function Resolve-SafeRepoFile {
    param(
        [string]$RepoRoot,
        [string]$RelPath,
        [string]$ErrorCode
    )
    $canonRepo = [System.IO.Path]::GetFullPath($RepoRoot)
    $segments = @($RelPath.Split([char[]]@('\', '/'), [System.StringSplitOptions]::RemoveEmptyEntries))
    if ($segments.Count -eq 0 -or ($segments -contains '..') -or ($segments -contains '.')) {
        Fail-RunnerGuard $ErrorCode "Invalid relative path: $RelPath"
    }
    $walk = $canonRepo
    for ($i = 0; $i -lt $segments.Count; $i++) {
        $walk = [System.IO.Path]::GetFullPath((Join-Path $walk $segments[$i]))
        if (-not (Test-Path -LiteralPath $walk)) {
            Fail-RunnerGuard $ErrorCode "Required file missing: $RelPath"
        }
        $item = Get-Item -LiteralPath $walk -Force
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or ($null -ne $item.LinkTarget)) {
            Fail-RunnerGuard $ErrorCode "Reparse point rejected on path: $RelPath"
        }
        $isLast = ($i -eq ($segments.Count - 1))
        if ($isLast -and $item.PSIsContainer) {
            Fail-RunnerGuard $ErrorCode "Expected file but found directory: $RelPath"
        }
        if ((-not $isLast) -and (-not $item.PSIsContainer)) {
            Fail-RunnerGuard $ErrorCode "Expected directory in path: $RelPath"
        }
    }
    return $walk
}

function Resolve-SafeOutDir {
    param(
        [string]$RepoRoot,
        [string]$OutDirArg
    )
    if ([string]::IsNullOrWhiteSpace($OutDirArg) -or $OutDirArg.Contains('..') -or [System.IO.Path]::IsPathRooted($OutDirArg)) {
        Fail-RunnerGuard 'GUARD_INVALID_OUT_DIR' '-OutDir must be a relative path under .build/'
    }
    $segments = @($OutDirArg.Trim().Split([char[]]@('\', '/'), [System.StringSplitOptions]::RemoveEmptyEntries))
    if ($segments.Count -lt 2 -or $segments[0] -cne '.build') {
        Fail-RunnerGuard 'GUARD_INVALID_OUT_DIR' '-OutDir must live strictly under .build/'
    }
    if ($segments[1] -ceq 'bh07-android-lifecycle') {
        Fail-RunnerGuard 'GUARD_INVALID_OUT_DIR' '-OutDir cannot overlap fixture receipt directory .build/bh07-android-lifecycle'
    }
    $canonRepo = [System.IO.Path]::GetFullPath($RepoRoot)
    $buildPath = [System.IO.Path]::GetFullPath((Join-Path $canonRepo '.build'))
    if (Test-Path -LiteralPath $buildPath) {
        $bItem = Get-Item -LiteralPath $buildPath -Force
        if (($bItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or (-not $bItem.PSIsContainer)) {
            Fail-RunnerGuard 'GUARD_INVALID_OUT_DIR' '.build must be a real non-reparse directory'
        }
    }
    $walk = $canonRepo
    foreach ($seg in $segments) {
        if ($seg -ceq '.' -or $seg -ceq '..') {
            Fail-RunnerGuard 'GUARD_INVALID_OUT_DIR' 'Invalid segment in -OutDir'
        }
        $walk = [System.IO.Path]::GetFullPath((Join-Path $walk $seg))
        if (Test-Path -LiteralPath $walk) {
            $item = Get-Item -LiteralPath $walk -Force
            if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or (-not $item.PSIsContainer)) {
                Fail-RunnerGuard 'GUARD_INVALID_OUT_DIR' '-OutDir path segment must be a real directory'
            }
        }
    }
    return [ordered]@{
        out_dir_full        = $walk
        out_dir_rel_forward = ($segments -join '/')
    }
}

function Test-AndroidExactInt {
    param($Val)
    if ($null -eq $Val -or ($Val -is [bool]) -or ($Val -is [string])) { return $false }
    return ($Val -is [int] -or $Val -is [int64] -or $Val -is [long])
}

function Invoke-AndroidFixtureCommand {
    param(
        [string]$Action,
        [string]$FixtureLabel,
        [string]$FixtureScriptFullPath,
        [string]$RepoRoot,
        [string[]]$ExtraArgs = @(),
        [string]$PythonExe = 'python',
        [int]$TimeoutSec = 30,
        [scriptblock]$InjectedFixtureRunner = $null
    )
    $argv = @('-I', $FixtureScriptFullPath, $Action, $FixtureLabel) + $ExtraArgs
    if ($null -ne $InjectedFixtureRunner) {
        $res = & $InjectedFixtureRunner $Action $FixtureLabel $FixtureScriptFullPath $RepoRoot ($TimeoutSec * 1000) $ExtraArgs
        return [pscustomobject]@{
            ExitCode = [int]$res.ExitCode
            StdOut   = if ($null -eq $res.StdOut) { '' } else { [string]$res.StdOut }
            StdErr   = if ($null -eq $res.StdErr) { '' } else { [string]$res.StdErr }
            TimedOut = [bool]($res.PSObject.Properties['TimedOut'] -and $res.TimedOut)
        }
    }

    $pyCmd = Get-Command $PythonExe -ErrorAction SilentlyContinue
    if ($null -eq $pyCmd) {
        Fail-RunnerGuard 'GUARD_MISSING_PYTHON' 'python executable not found in PATH'
    }
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $pyCmd.Source
    $psi.WorkingDirectory = $RepoRoot
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    foreach ($a in $argv) {
        $psi.ArgumentList.Add($a)
    }
    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($TimeoutSec * 1000)) {
            try { $proc.Kill($true) } catch {}
            try { $proc.WaitForExit(2000) | Out-Null } catch {}
            return [pscustomobject]@{
                ExitCode = -1
                StdOut   = ''
                StdErr   = ''
                TimedOut = $true
            }
        }
        [void]$outTask.Wait(2000)
        [void]$errTask.Wait(2000)
        return [pscustomobject]@{
            ExitCode = [int]$proc.ExitCode
            StdOut   = $outTask.Result
            StdErr   = $errTask.Result
            TimedOut = $false
        }
    } finally {
        $proc.Dispose()
    }
}

function Parse-StrictSingleJsonObject {
    param([string]$CandidateText)
    $candidate = $CandidateText.Trim()
    $jsonOpts = [System.Text.Json.JsonDocumentOptions]::new()
    $jsonOpts.MaxDepth = 32
    $doc = [System.Text.Json.JsonDocument]::Parse($candidate, $jsonOpts)
    try {
        if ($doc.RootElement.ValueKind -ne [System.Text.Json.JsonValueKind]::Object) {
            return $null
        }
        $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
        foreach ($prop in $doc.RootElement.EnumerateObject()) {
            if (-not $names.Add($prop.Name)) {
                return $null
            }
        }
    } finally {
        $doc.Dispose()
    }
    $obj = $candidate | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
    if ($null -eq $obj -or ($obj -isnot [System.Collections.IDictionary])) {
        return $null
    }
    return $obj
}

function Test-AndroidGateOutcome {
    param(
        [string]$ExpectedAction,
        [string]$ExpectedFixtureLabel,
        [string]$ExpectedSessionSha12 = '',
        [string]$ExpectedRunId = '',
        $ProcResult
    )
    if ($ExpectedAction -cne 'offline' -and $ExpectedAction -cne 'completed') {
        return [ordered]@{ gate_ok = $false; category = 'ERROR'; gate_error = 'GATE_INVALID_ACTION'; summary = $null }
    }
    if ($null -eq $ProcResult) {
        return [ordered]@{ gate_ok = $false; category = 'ERROR'; gate_error = 'GATE_RUNNER_NULL'; summary = $null }
    }
    if ($ProcResult.TimedOut) {
        return [ordered]@{ gate_ok = $false; category = 'ERROR'; gate_error = 'GATE_TIMEOUT'; summary = $null }
    }

    $parsedErrObj = $null
    if (-not [string]::IsNullOrWhiteSpace($ProcResult.StdOut)) {
        try { $parsedErrObj = Parse-StrictSingleJsonObject -CandidateText $ProcResult.StdOut } catch { $parsedErrObj = $null }
    }

    if ($ProcResult.ExitCode -ne 0) {
        $errKind = if ($null -ne $parsedErrObj -and $parsedErrObj.Contains('error_kind')) { [string]$parsedErrObj['error_kind'] } else { '' }
        if ($errKind -ceq 'oracle' -or $ProcResult.ExitCode -eq 2) {
            return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_NONZERO_EXIT'; summary = $null }
        }
        return [ordered]@{ gate_ok = $false; category = 'ERROR'; gate_error = 'FIXTURE_COLLECTION_ERROR'; summary = $null }
    }
    if ([string]::IsNullOrWhiteSpace($ProcResult.StdOut)) {
        return [ordered]@{ gate_ok = $false; category = 'ERROR'; gate_error = 'GATE_OUTPUT_EMPTY'; summary = $null }
    }

    $obj = $parsedErrObj
    if ($null -eq $obj) {
        return [ordered]@{ gate_ok = $false; category = 'ERROR'; gate_error = 'GATE_OUTPUT_INVALID'; summary = $null }
    }

    $expLifecycle = if ($ExpectedAction -ceq 'offline') { 'in_progress' } else { 'completed' }
    $expVersion = if ($ExpectedAction -ceq 'offline') { 2L } else { 3L }
    $expDone = if ($ExpectedAction -ceq 'offline') { 0L } else { 1L }

    $strChecks = @(
        @{ Key = 'label'; Expected = $ExpectedFixtureLabel },
        @{ Key = 'stage'; Expected = $ExpectedAction },
        @{ Key = 'db_gate'; Expected = 'PASS' },
        @{ Key = 'lifecycle'; Expected = $expLifecycle }
    )
    foreach ($sc in $strChecks) {
        if ((-not $obj.Contains($sc.Key)) -or ($obj[$sc.Key] -isnot [string]) -or ($obj[$sc.Key] -cne $sc.Expected)) {
            return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_RESULT_MISMATCH'; summary = $null }
        }
    }
    if ((-not $obj.Contains('session_sha12')) -or ($obj['session_sha12'] -isnot [string]) -or ($obj['session_sha12'] -cnotmatch '\A[0-9a-f]{12}\z')) {
        return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_RESULT_MISMATCH'; summary = $null }
    }
    if (-not [string]::IsNullOrEmpty($ExpectedSessionSha12) -and ($obj['session_sha12'] -cne $ExpectedSessionSha12)) {
        return [ordered]@{ gate_ok = $false; category = 'ERROR'; gate_error = 'GATE_SESSION_SHA12_MISMATCH'; summary = $null }
    }
    if (-not [string]::IsNullOrEmpty($ExpectedRunId) -and ((-not $obj.Contains('run_id')) -or ([string]$obj['run_id'] -cne $ExpectedRunId))) {
        return [ordered]@{ gate_ok = $false; category = 'ERROR'; gate_error = 'GATE_RUN_ID_MISMATCH'; summary = $null }
    }

    $intChecks = @(
        @{ Key = 'version'; Expected = $expVersion; Min = $null },
        @{ Key = 'billing_input_version'; Expected = $null; Min = 1L },
        @{ Key = 'players_present'; Expected = 2L; Min = $null },
        @{ Key = 'revision_count'; Expected = 1L; Min = $null },
        @{ Key = 'charge_count'; Expected = 2L; Min = $null },
        @{ Key = 'charge_total'; Expected = 200000L; Min = $null },
        @{ Key = 'completed_audits'; Expected = $expDone; Min = $null },
        @{ Key = 'complete_operations'; Expected = $expDone; Min = $null },
        @{ Key = 'owner_request_matched_pairs'; Expected = $expDone; Min = $null },
        @{ Key = 'unmapped_session_audits'; Expected = 0L; Min = $null },
        @{ Key = 'total_session_audits'; Expected = $null; Min = 0L },
        @{ Key = 'total_session_operations'; Expected = $null; Min = 0L },
        @{ Key = 'matched_session_op_audit_pairs'; Expected = $null; Min = 0L },
        @{ Key = 'payments'; Expected = 0L; Min = $null }
    )
    foreach ($ic in $intChecks) {
        if (-not $obj.Contains($ic.Key)) {
            return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_RESULT_MISMATCH'; summary = $null }
        }
        $iv = $obj[$ic.Key]
        if (-not (Test-AndroidExactInt -Val $iv)) {
            return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_RESULT_MISMATCH'; summary = $null }
        }
        if ($null -ne $ic.Expected -and ([int64]$iv -ne [int64]$ic.Expected)) {
            return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_RESULT_MISMATCH'; summary = $null }
        }
        if ($null -ne $ic.Min -and ([int64]$iv -lt [int64]$ic.Min)) {
            return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_RESULT_MISMATCH'; summary = $null }
        }
    }

    if (([int64]$obj['total_session_audits'] -ne [int64]$obj['total_session_operations']) -or
        ([int64]$obj['total_session_audits'] -ne [int64]$obj['matched_session_op_audit_pairs'])) {
        return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_RESULT_MISMATCH'; summary = $null }
    }

    if ($ExpectedAction -ceq 'completed') {
        if ($obj['request_id_continuity'] -cne 'not_observed_ui_only' -or $obj['payload_continuity'] -cne 'not_observed_ui_only') {
            return [ordered]@{ gate_ok = $false; category = 'ERROR'; gate_error = 'GATE_OUTPUT_INVALID'; summary = $null }
        }
    }

    if ((-not $obj.Contains('billing_current')) -or ($obj['billing_current'] -isnot [bool]) -or ($obj['billing_current'] -ne $true)) {
        return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_RESULT_MISMATCH'; summary = $null }
    }
    if (-not $obj.Contains('charges')) {
        return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_RESULT_MISMATCH'; summary = $null }
    }
    $ch = $obj['charges']
    if (($null -eq $ch) -or (-not (($ch -is [System.Array]) -or ($ch -is [System.Collections.IList]))) -or ($ch.Count -ne 2)) {
        return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_RESULT_MISMATCH'; summary = $null }
    }
    foreach ($cv in $ch) {
        if ((-not (Test-AndroidExactInt -Val $cv)) -or ([int64]$cv -ne 100000L)) {
            return [ordered]@{ gate_ok = $false; category = 'FAIL'; gate_error = 'GATE_RESULT_MISMATCH'; summary = $null }
        }
    }

    $normalized = [ordered]@{
        label                          = [string]$obj['label']
        stage                          = [string]$obj['stage']
        db_gate                        = [string]$obj['db_gate']
        session_sha12                  = [string]$obj['session_sha12']
        lifecycle                      = [string]$obj['lifecycle']
        version                        = [int64]$obj['version']
        billing_input_version          = [int64]$obj['billing_input_version']
        players_present                = [int64]$obj['players_present']
        revision_count                 = [int64]$obj['revision_count']
        charge_count                   = [int64]$obj['charge_count']
        charge_total                   = [int64]$obj['charge_total']
        completed_audits               = [int64]$obj['completed_audits']
        complete_operations            = [int64]$obj['complete_operations']
        owner_request_matched_pairs    = [int64]$obj['owner_request_matched_pairs']
        total_session_audits           = [int64]$obj['total_session_audits']
        total_session_operations       = [int64]$obj['total_session_operations']
        matched_session_op_audit_pairs = [int64]$obj['matched_session_op_audit_pairs']
        unmapped_session_audits        = [int64]$obj['unmapped_session_audits']
        payments                       = [int64]$obj['payments']
        billing_current                = [bool]$obj['billing_current']
    }
    return [ordered]@{ gate_ok = $true; category = 'PASS'; gate_error = $null; summary = $normalized }
}

function Get-AndroidReverse54321Snapshot {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [scriptblock]$InjectedAdbRunner = $null
    )
    $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('reverse', '--list') -TimeoutMs 10000 -ActionTag 'reverse-list' -InjectedAdbRunner $InjectedAdbRunner
    if ($res.ExitCode -ne 0) {
        Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'adb reverse --list failed'
    }
    $present = $false
    foreach ($line in ($res.StdOut -split "`r?`n")) {
        $trim = $line.Trim()
        if ([string]::IsNullOrWhiteSpace($trim)) { continue }
        $m = [regex]::Match($trim, '^\S+\s+(tcp:\S+)\s+(\S+)\s*$')
        if ($m.Success -and $m.Groups[1].Value -ceq 'tcp:54321') {
            if ($m.Groups[2].Value -cne 'tcp:54321') {
                Fail-RunnerGuard 'REVERSE_CONFLICT' 'Conflicting adb reverse mapping already exists on tcp:54321'
            }
            $present = $true
        }
    }
    return $present
}

function Test-AndroidReverse54321Active {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [scriptblock]$InjectedAdbRunner = $null
    )
    $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('reverse', '--list') -TimeoutMs 10000 -ActionTag 'reverse-list' -InjectedAdbRunner $InjectedAdbRunner
    if ($res.ExitCode -ne 0) {
        Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'adb reverse --list failed'
    }
    return ([regex]::IsMatch($res.StdOut, '(?m)\btcp:54321\s+tcp:54321\b'))
}

function Set-AndroidReverse54321 {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [scriptblock]$InjectedAdbRunner = $null
    )
    $alreadyActive = Get-AndroidReverse54321Snapshot -AdbExe $AdbExe -DeviceSerial $DeviceSerial -InjectedAdbRunner $InjectedAdbRunner
    if (-not $alreadyActive) {
        $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('reverse', '--no-rebind', 'tcp:54321', 'tcp:54321') -TimeoutMs 10000 -ActionTag 'reverse-add' -InjectedAdbRunner $InjectedAdbRunner
        if ($res.ExitCode -ne 0) {
            Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'adb reverse --no-rebind tcp:54321 tcp:54321 failed'
        }
    }
    if (-not (Test-AndroidReverse54321Active -AdbExe $AdbExe -DeviceSerial $DeviceSerial -InjectedAdbRunner $InjectedAdbRunner)) {
        Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'adb reverse tcp:54321 verification failed after add'
    }
}

function Remove-AndroidReverse54321 {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [scriptblock]$InjectedAdbRunner = $null
    )
    $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('reverse', '--remove', 'tcp:54321') -TimeoutMs 10000 -ActionTag 'reverse-remove' -InjectedAdbRunner $InjectedAdbRunner
    if ($res.ExitCode -ne 0) {
        Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'adb reverse --remove tcp:54321 failed'
    }
    if (Test-AndroidReverse54321Active -AdbExe $AdbExe -DeviceSerial $DeviceSerial -InjectedAdbRunner $InjectedAdbRunner) {
        Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'adb reverse tcp:54321 remained active after remove'
    }
}

function Assert-TextRedacted {
    param(
        [string]$Text,
        [string[]]$Canaries = @()
    )
    if ([string]::IsNullOrEmpty($Text)) {
        return
    }
    if ([regex]::IsMatch($Text, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')) {
        Fail-RunnerGuard 'RECEIPT_REDACTION_FAILED' 'Raw UUID detected in redacted output'
    }
    if ([regex]::IsMatch($Text, '(?i)eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}')) {
        Fail-RunnerGuard 'RECEIPT_REDACTION_FAILED' 'JWT-like token detected in redacted output'
    }
    foreach ($c in $Canaries) {
        if (-not [string]::IsNullOrWhiteSpace($c) -and $Text.Contains($c, [System.StringComparison]::OrdinalIgnoreCase)) {
            Fail-RunnerGuard 'RECEIPT_REDACTION_FAILED' 'Private canary detected in redacted output'
        }
    }
}

function New-StepStatusRecord {
    param([string]$Name)
    return [ordered]@{
        step      = $Name
        attempted = $false
        status    = 'NOT_RUN'
        code      = $null
    }
}

function Get-ScopedPlayerRowRegion {
    param(
        $UiTree,
        [string]$PlayerName,
        [string[]]$AllPlayerNames
    )
    $playerMatches = @(Find-AndroidUiNodes -UiTree $UiTree -ExactContentDesc $PlayerName)
    if ($playerMatches.Count -eq 0) {
        return $null
    }
    if ($playerMatches.Count -gt 1) {
        Fail-LifecycleCheck 'UI_NODE_AMBIGUOUS' "Multiple player name rows matched '$PlayerName'"
    }
    $pNode = $playerMatches[0]
    if (-not $pNode.Bounds.bounds_valid) {
        return $null
    }

    $viewportBottom = [int][Math]::Floor($UiTree.ScreenHeight * 0.92)
    $boundaryTop = $viewportBottom

    foreach ($other in $AllPlayerNames) {
        if ($other -ceq $PlayerName) { continue }
        foreach ($on in @(Find-AndroidUiNodes -UiTree $UiTree -ExactContentDesc $other)) {
            if ($on.Bounds.top -gt $pNode.Bounds.top -and $on.Bounds.top -lt $boundaryTop) {
                $boundaryTop = [int]$on.Bounds.top
            }
        }
    }
    foreach ($sep in @(Find-AndroidUiNodes -UiTree $UiTree -RegexContentDesc '^(?:Tổng kết buổi|Tài chính|Chốt phí|Chi phí)')) {
        if ($sep.Bounds.top -gt $pNode.Bounds.top -and $sep.Bounds.top -lt $boundaryTop) {
            $boundaryTop = [int]$sep.Bounds.top
        }
    }

    return [ordered]@{
        Node   = $pNode
        MinTop = [int]$pNode.Bounds.top
        MaxTop = [int]$boundaryTop
    }
}

function Complete-PlayerCheckIn {
    param(
        [string]$PlayerName,
        [string]$NextPlayerName = '',
        [string[]]$PeerPlayerNames = @('Member A', 'Guest A'),
        [string]$AdbExe,
        [string]$DeviceSerial,
        [int]$StepTimeoutMs,
        [Nullable[datetime]]$DeadlineUtc = $null,
        [scriptblock]$InjectedAdbRunner,
        [scriptblock]$SleepBlock
    )
    $allPlayers = @($PeerPlayerNames)
    if ($allPlayers -notcontains $PlayerName) { $allPlayers += $PlayerName }
    if (-not [string]::IsNullOrWhiteSpace($NextPlayerName) -and ($allPlayers -notcontains $NextPlayerName)) { $allPlayers += $NextPlayerName }

    $sharedDeadline = if ($null -ne $DeadlineUtc) { [datetime]$DeadlineUtc } else { [datetime]::UtcNow.AddMilliseconds([Math]::Max(500, $StepTimeoutMs)) }
    $chosenBtn = $null
    $alreadyPresent = $false

    for ($scrollAttempt = 0; $scrollAttempt -le 5; $scrollAttempt++) {
        $tree = Get-AndroidUiDump -AdbExe $AdbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -DeadlineUtc $sharedDeadline -WaitTag "checkin_find:$PlayerName" -InjectedAdbRunner $InjectedAdbRunner
        $region = Get-ScopedPlayerRowRegion -UiTree $tree -PlayerName $PlayerName -AllPlayerNames $allPlayers
        if ($null -ne $region) {
            $presentMatches = @(Find-AndroidUiNodes -UiTree $tree -RegexContentDesc 'Đã xác nhận · Có mặt' -MinTop $region.MinTop -MaxBottom $region.MaxTop)
            $btnMatches = @(Find-AndroidUiNodes -UiTree $tree -ExactContentDesc 'Có mặt' -RequireClickable -RequireEnabled -MinTop $region.MinTop -MaxBottom $region.MaxTop | Where-Object {
                $_.Bounds.bounds_valid -and $_.Bounds.height -ge 24 -and $_.Bounds.bottom -le $region.MaxTop
            })
            if ($btnMatches.Count -gt 1) {
                Fail-LifecycleCheck 'UI_NODE_AMBIGUOUS' "Multiple 'Có mặt' buttons inside row for $PlayerName"
            }
            if ($btnMatches.Count -eq 1) {
                $chosenBtn = $btnMatches[0]
                break
            }
            if ($presentMatches.Count -eq 1) {
                $alreadyPresent = $true
                break
            }
        }
        if ($scrollAttempt -lt 5) {
            $swipeBudget = Get-RemainingDeadlineMs -DeadlineUtc $sharedDeadline -DefaultTimeoutMs 5000 -TimeoutTag "checkin_scroll:$PlayerName"
            $cx = [int][Math]::Floor($tree.ScreenWidth / 2.0)
            $yHigh = [int][Math]::Floor($tree.ScreenHeight * 0.72)
            $yLow = [int][Math]::Floor($tree.ScreenHeight * 0.30)
            Invoke-AndroidSwipe -AdbExe $AdbExe -DeviceSerial $DeviceSerial -X1 $cx -Y1 $yHigh -X2 $cx -Y2 $yLow -DurationMs 280 -TimeoutMs $swipeBudget -InjectedAdbRunner $InjectedAdbRunner
            $sleepBudget = Get-RemainingDeadlineMs -DeadlineUtc $sharedDeadline -DefaultTimeoutMs 250 -TimeoutTag "checkin_wait:$PlayerName"
            & $SleepBlock ([Math]::Min(250, $sleepBudget))
        }
    }

    if ($alreadyPresent) {
        return
    }
    if ($null -eq $chosenBtn) {
        Fail-LifecycleCheck 'UI_NODE_NOT_FOUND' "Check-in button 'Có mặt' not cleanly visible for $PlayerName"
    }
    Invoke-AndroidTapNode -AdbExe $AdbExe -DeviceSerial $DeviceSerial -Node $chosenBtn -TargetTag "checkin:$PlayerName" -InjectedAdbRunner $InjectedAdbRunner

    $remAfterTap = Get-RemainingDeadlineMs -DeadlineUtc $sharedDeadline -DefaultTimeoutMs $StepTimeoutMs -TimeoutTag "checked_in:$PlayerName"
    $null = Wait-AndroidUiCondition -AdbExe $AdbExe -DeviceSerial $DeviceSerial -TimeoutMs $remAfterTap -WaitTag "checked_in:$PlayerName" -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $SleepBlock -Condition ({
        param($t)
        $reg = Get-ScopedPlayerRowRegion -UiTree $t -PlayerName $PlayerName -AllPlayerNames $allPlayers
        if ($null -eq $reg) { return $false }
        $stillBtn = @(Find-AndroidUiNodes -UiTree $t -ExactContentDesc 'Có mặt' -RequireClickable -MinTop $reg.MinTop -MaxBottom $reg.MaxTop)
        $presentText = @(Find-AndroidUiNodes -UiTree $t -RegexContentDesc 'Đã xác nhận · Có mặt' -MinTop $reg.MinTop -MaxBottom $reg.MaxTop)
        return ($stillBtn.Count -eq 0 -and $presentText.Count -eq 1)
    }).GetNewClosure()
}

function Invoke-AndroidLifecycleRun {
    param(
        [string]$RepoRoot,
        [string]$FixtureLabel,
        [string]$Label,
        [string]$OutDir,
        [string]$DeviceSerial,
        [string]$PackageName,
        [string]$AdbPath,
        [string]$ExpectedAvdName = 'bh07_api36',
        [string]$ExpectedApkRelPath = 'build/app/outputs/flutter-apk/app-debug.apk',
        [string]$LocalRuntimeConfigRelPath = '.build/android-local-runtime/flutter-local.json',
        [string]$OwnerEmail,
        [string]$OwnerPassword,
        [int]$StepTimeoutMs,
        [int]$OfflineObserveWindowMs = 1500,
        [int]$GateTimeoutSeconds,
        [int]$KeepAliveDrainSeconds,
        [bool]$DryRun,
        [scriptblock]$InjectedAdbRunner = $null,
        [scriptblock]$InjectedFixtureRunner = $null,
        [scriptblock]$InjectedSleepBlock = $null,
        [scriptblock]$InjectedUtcNowBlock = $null
    )

    if ([string]::IsNullOrWhiteSpace($FixtureLabel)) {
        Fail-RunnerGuard 'GUARD_MISSING_FIXTURE_LABEL' '-FixtureLabel is required (android or android-r1..r9)'
    }
    if (-not (Test-AndroidFixtureLabel -Value $FixtureLabel)) {
        Fail-RunnerGuard 'GUARD_INVALID_FIXTURE_LABEL' '-FixtureLabel must match android(-r[1-9])?'
    }
    if (-not (Test-AndroidRunLabel -Value $Label)) {
        Fail-RunnerGuard 'GUARD_INVALID_LABEL' '-Label must match [a-z0-9-]{1,40} without UUID'
    }
    if ([string]::IsNullOrWhiteSpace($DeviceSerial) -or ($DeviceSerial -cnotmatch '\Aemulator-\d+\z')) {
        Fail-RunnerGuard 'GUARD_INVALID_DEVICE_SERIAL' '-DeviceSerial must match emulator-<port>'
    }
    if ($PackageName -cne 'com.badmintonhub.badminton_hub') {
        Fail-RunnerGuard 'GUARD_INVALID_PACKAGE' '-PackageName must be com.badmintonhub.badminton_hub'
    }
    if ([string]::IsNullOrWhiteSpace($OwnerEmail) -or ($OwnerEmail -cnotmatch '\A[a-z0-9._%+-]+@example\.test\z')) {
        Fail-RunnerGuard 'GUARD_INVALID_OWNER_EMAIL' '-OwnerEmail must be a local @example.test account'
    }

    $outInfo = Resolve-SafeOutDir -RepoRoot $RepoRoot -OutDirArg $OutDir
    $uiLibFullPath = Resolve-SafeRepoFile -RepoRoot $RepoRoot -RelPath 'scripts/bh07_android/android_ui.ps1' -ErrorCode 'GUARD_MISSING_UI_LIB'
    $fixtureScriptFullPath = Resolve-SafeRepoFile -RepoRoot $RepoRoot -RelPath 'scripts/bh07_android/android_lifecycle_fixture.py' -ErrorCode 'GUARD_MISSING_FIXTURE_SCRIPT'

    $uiLibSha256 = Get-FileSha256HexLower -FilePath $uiLibFullPath
    $fixtureSha256 = Get-FileSha256HexLower -FilePath $fixtureScriptFullPath

    $resolvedPassword = if (-not [string]::IsNullOrEmpty($OwnerPassword)) {
        $OwnerPassword
    } elseif (-not [string]::IsNullOrEmpty($env:BH07_ANDROID_OWNER_PASSWORD)) {
        $env:BH07_ANDROID_OWNER_PASSWORD
    } else {
        'bh07-http-pass-123456'
    }

    $invocationId = [guid]::NewGuid().ToString('N').Substring(0, 12)
    $fixtureRunId = "arun-$invocationId"
    $labelSha12 = Get-StringSha256Hex12 -Value $Label
    $sessionTitle = 'BH07 Android V2 lifecycle'
    $finalizeReason = 'BH07 V2 Android finalize'
    $obsWindowMs = [Math]::Max(200, [Math]::Min($StepTimeoutMs, $OfflineObserveWindowMs))

    $declaredLimits = [ordered]@{
        offline_simulation               = 'adb reverse --remove tcp:54321 removes emulator loopback tunnel for tcp:54321 across all processes on emulator-5554; does not disable OS Wi-Fi/cellular interfaces'
        device_scope                     = 'Android emulator (bh07_api36) used in place of physical device; requires owner scope acceptance per bh07_readiness.md section 4.3'
        request_id_and_payload_continuity = 'NOT RUN in UI-only mode: unmodified debug APK + Kong do not emit client p_request_id or payload for failed offline HTTP call; DB gate verifies 0 -> 1 completion transition and 1:1 session audit/operation integrity only'
        offline_ui_sampling              = "Polled XML UI across fixed ${obsWindowMs}ms observation window plus final pre-reconnect dump; transient success toast strictly between two XML polls stays NOT RUN"
        test_credential_argv_telemetry   = 'Synthetic local test credential temporarily crosses adb shell input text argv; excluded from harness logs and receipts'
        ui_prep_scope                    = 'Start, dynamic row-scoped attendance check-in, and charge finalization run via real Android app UI before offline completion test'
    }

    if ($DryRun) {
        $plan = [ordered]@{
            schema_version            = 1
            dry_run                   = $true
            ok                        = $true
            invocation_id             = $invocationId
            run_id                    = $fixtureRunId
            fixture_label             = $FixtureLabel
            label                     = $Label
            label_sha12               = $labelSha12
            device_serial             = $DeviceSerial
            expected_avd              = $ExpectedAvdName
            package_name              = $PackageName
            actor_role                = 'owner_a'
            password_source           = if (-not [string]::IsNullOrEmpty($OwnerPassword)) { 'parameter' } elseif (-not [string]::IsNullOrEmpty($env:BH07_ANDROID_OWNER_PASSWORD)) { 'env:BH07_ANDROID_OWNER_PASSWORD' } else { 'local_test_default' }
            out_dir                   = $outInfo.out_dir_rel_forward
            ui_lib_path               = 'scripts/bh07_android/android_ui.ps1'
            ui_lib_sha256             = $uiLibSha256
            fixture_script_path       = 'scripts/bh07_android/android_lifecycle_fixture.py'
            fixture_script_sha256     = $fixtureSha256
            planned_reverse_spec      = 'tcp:54321'
            offline_observe_window_ms = $obsWindowMs
            keep_alive_drain_sec      = $KeepAliveDrainSeconds
            planned_steps             = @(
                'target_guards_emulator_avd_apk_local_config_docker',
                'snapshot_reverse_no_rebind',
                'seed_fixture_pre_journal',
                'a_cold_start_pm_clear_owner_login',
                'b_open_fixture_start_dynamic_checkin_finalize',
                'c_offline_remove_reverse_observe_window_and_db_gate',
                'd_restore_reverse_retry_same_session_and_db_gate',
                'e_force_stop_reopen_still_authenticated',
                'f_logout_guest_state_no_session_residual',
                'cleanup_restore_initial_reverse_delete_fixture_verify_private_dump_absent'
            )
            declared_limits           = $declaredLimits
            exit_code_convention      = '0=PASS, 1=GUARD_OR_COLLECTION_ERROR, 2=FAIL'
        }
        $planJson = $plan | ConvertTo-Json -Depth 8
        try {
            Assert-TextRedacted -Text $planJson -Canaries @($resolvedPassword, $OwnerEmail)
        } catch {
            $safeDryErr = [ordered]@{
                schema_version       = 1
                dry_run              = $true
                ok                   = $false
                verdict              = 'ERROR'
                invocation_id        = $invocationId
                label_sha12          = $labelSha12
                error                = 'RECEIPT_REDACTION_FAILED'
                exit_code_convention = '0=PASS, 1=GUARD_OR_COLLECTION_ERROR, 2=FAIL'
            }
            return [pscustomobject]@{
                ExitCode = 1
                Receipt  = $safeDryErr
            }
        }
        return [pscustomobject]@{
            ExitCode = 0
            Receipt  = $plan
        }
    }

    $expectedApkFullPath = Resolve-SafeRepoFile -RepoRoot $RepoRoot -RelPath $ExpectedApkRelPath -ErrorCode 'UI_TARGET_GUARD_FAILED'
    $localRuntimeCfgFullPath = Resolve-SafeRepoFile -RepoRoot $RepoRoot -RelPath $LocalRuntimeConfigRelPath -ErrorCode 'UI_TARGET_GUARD_FAILED'

    $adbExe = if ($null -ne $InjectedAdbRunner) { 'mock-adb' } else { Resolve-AdbExecutable -ExplicitAdbPath $AdbPath }
    $sleepFn = if ($null -ne $InjectedSleepBlock) { $InjectedSleepBlock } else { { param([int]$ms) Start-Sleep -Milliseconds $ms } }
    $nowUtcFn = if ($null -ne $InjectedUtcNowBlock) { $InjectedUtcNowBlock } else { { [datetime]::UtcNow } }
    $null = Set-AndroidUiDumpDevicePath -RunToken $invocationId

    $runSubDirRel = "$($outInfo.out_dir_rel_forward)/run-$invocationId"
    $runSubDirFull = Join-Path $outInfo.out_dir_full "run-$invocationId"
    New-Item -ItemType Directory -Force -Path $runSubDirFull | Out-Null
    $receiptRelForward = "$runSubDirRel/$Label-receipt.json"
    $receiptFullPath = Join-Path $runSubDirFull "$Label-receipt.json"

    $startedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
    $steps = [ordered]@{
        seed   = New-StepStatusRecord 'seed'
        step_a = New-StepStatusRecord 'a_cold_start_and_login'
        step_b = New-StepStatusRecord 'b_prepare_start_checkin_finalize'
        step_c = New-StepStatusRecord 'c_offline_attempt_and_gate'
        step_d = New-StepStatusRecord 'd_retry_online_and_gate'
        step_e = New-StepStatusRecord 'e_force_stop_and_reopen'
        step_f = New-StepStatusRecord 'f_logout_and_guest_check'
    }

    $sessionSha12 = $null
    $offlineGateReceipt = [ordered]@{ attempted = $false; gate_ok = $false; gate_error = $null; counts = $null }
    $completedGateReceipt = [ordered]@{ attempted = $false; gate_ok = $false; gate_error = $null; counts = $null }

    $deviceReady = $false
    $reverseSnapshotTaken = $false
    $initialReverse54321Present = $null
    $fixtureSeedAttempted = $false
    $cleanupReverseRestored = $false
    $cleanupDumpVerifiedAbsent = $false
    $cleanupFixtureRan = $false
    $cleanupVerifiedAbsent = $false
    $cleanupErrors = [System.Collections.Generic.List[string]]::new()

    $runCategory = 'PASS'
    $caseError = $null

    try {
        Assert-AndroidDeviceReady `
            -AdbExe $adbExe `
            -DeviceSerial $DeviceSerial `
            -TimeoutMs 10000 `
            -ExpectedAvdName $ExpectedAvdName `
            -PackageName $PackageName `
            -ExpectedApkFilePath $expectedApkFullPath `
            -LocalRuntimeConfigPath $localRuntimeCfgFullPath `
            -InjectedAdbRunner $InjectedAdbRunner
        $deviceReady = $true

        $initialReverse54321Present = Get-AndroidReverse54321Snapshot -AdbExe $adbExe -DeviceSerial $DeviceSerial -InjectedAdbRunner $InjectedAdbRunner
        $reverseSnapshotTaken = $true
        if (-not $initialReverse54321Present) {
            Set-AndroidReverse54321 -AdbExe $adbExe -DeviceSerial $DeviceSerial -InjectedAdbRunner $InjectedAdbRunner
        }

        # Seed fixture (mark attempted BEFORE invoking seed so crash after SQL COMMIT triggers cleanup)
        $steps.seed.attempted = $true
        $fixtureSeedAttempted = $true
        $seedRes = Invoke-AndroidFixtureCommand -Action 'seed' -FixtureLabel $FixtureLabel -FixtureScriptFullPath $fixtureScriptFullPath -RepoRoot $RepoRoot -ExtraArgs @('--run-id', $fixtureRunId) -TimeoutSec $GateTimeoutSeconds -InjectedFixtureRunner $InjectedFixtureRunner
        if ($seedRes.TimedOut -or $seedRes.ExitCode -ne 0) {
            $steps.seed.status = 'ERROR'
            $steps.seed.code = if ($seedRes.TimedOut) { 'SEED_TIMEOUT' } else { 'SEED_FAILED' }
            Fail-RunnerGuard $steps.seed.code 'Fixture seed failed'
        }
        $seedObj = Parse-StrictSingleJsonObject -CandidateText $seedRes.StdOut
        if ($null -eq $seedObj -or $seedObj['seed'] -cne 'PASS' -or ($seedObj['session_sha12'] -cnotmatch '\A[0-9a-f]{12}\z') -or ([string]$seedObj['run_id'] -cne $fixtureRunId)) {
            $steps.seed.status = 'ERROR'
            $steps.seed.code = 'SEED_OUTPUT_INVALID'
            Fail-RunnerGuard 'SEED_OUTPUT_INVALID' 'Fixture seed returned unexpected output'
        }
        $sessionSha12 = [string]$seedObj['session_sha12']
        $steps.seed.status = 'PASS'
        $steps.seed.code = 'OK'

        # Step (a): clean cold start + Owner A login
        $steps.step_a.attempted = $true
        $clearRes = Invoke-AdbCommand -AdbExe $adbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'pm', 'clear', $PackageName) -TimeoutMs 15000 -ActionTag 'pm-clear' -InjectedAdbRunner $InjectedAdbRunner
        if ($clearRes.ExitCode -ne 0) {
            Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'pm clear failed'
        }
        Set-AndroidReverse54321 -AdbExe $adbExe -DeviceSerial $DeviceSerial -InjectedAdbRunner $InjectedAdbRunner

        $launchRes = Invoke-AdbCommand -AdbExe $adbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'monkey', '-p', $PackageName, '-c', 'android.intent.category.LAUNCHER', '1') -TimeoutMs 15000 -ActionTag 'launch-app' -InjectedAdbRunner $InjectedAdbRunner
        if ($launchRes.ExitCode -ne 0) {
            Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'Launching app failed'
        }

        $guestHomeWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'guest_home' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -RegexContentDesc '^Tài Khoản(?:\r?\n|$)') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Bạn đang xem dưới dạng khách')
        })
        $accountTabNode = Find-AndroidUiNode -UiTree $guestHomeWait.Tree -RegexContentDesc '^Tài Khoản(?:\r?\n|$)' -TargetTag 'account_tab'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $accountTabNode -TargetTag 'account_tab' -InjectedAdbRunner $InjectedAdbRunner

        $accountGuestWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'account_guest' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Bạn đang xem dưới dạng khách') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đăng Nhập / Đăng Ký')
        })
        $loginEntryBtn = Find-AndroidUiNode -UiTree $accountGuestWait.Tree -ExactContentDesc 'Đăng Nhập / Đăng Ký' -TargetTag 'login_entry_btn'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $loginEntryBtn -TargetTag 'login_entry_btn' -InjectedAdbRunner $InjectedAdbRunner

        $authScreenWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'auth_screen' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Email' -SearchFields @('ContentDesc', 'Hint', 'Text') -ClassName 'android.widget.EditText') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Mật khẩu' -SearchFields @('ContentDesc', 'Hint', 'Text') -ClassName 'android.widget.EditText')
        })

        $emailField = Find-AndroidUiNode -UiTree $authScreenWait.Tree -ExactContentDesc 'Email' -SearchFields @('ContentDesc', 'Hint', 'Text') -ClassName 'android.widget.EditText' -TargetTag 'login_email_field'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $emailField -TargetTag 'login_email_field' -InjectedAdbRunner $InjectedAdbRunner
        & $sleepFn 250
        Send-AndroidText -AdbExe $adbExe -DeviceSerial $DeviceSerial -Text $OwnerEmail -FieldTag 'login_email' -Sensitive -InjectedAdbRunner $InjectedAdbRunner
        & $sleepFn 250

        $pwTree = Get-AndroidUiDump -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -InjectedAdbRunner $InjectedAdbRunner
        $pwField = Find-AndroidUiNode -UiTree $pwTree -ExactContentDesc 'Mật khẩu' -SearchFields @('ContentDesc', 'Hint', 'Text') -ClassName 'android.widget.EditText' -TargetTag 'login_password_field'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $pwField -TargetTag 'login_password_field' -InjectedAdbRunner $InjectedAdbRunner
        & $sleepFn 250
        Send-AndroidText -AdbExe $adbExe -DeviceSerial $DeviceSerial -Text $resolvedPassword -FieldTag 'login_password' -Sensitive -InjectedAdbRunner $InjectedAdbRunner
        & $sleepFn 250

        $submitFound = Find-AndroidUiNodeWithScroll -AdbExe $adbExe -DeviceSerial $DeviceSerial -ExactContentDesc 'Đăng Nhập' -RequireClickable -RequireEnabled -Direction 'Down' -MaxSwipes 2 -TimeoutMs $StepTimeoutMs -TargetTag 'login_submit_button' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $submitFound.Node -TargetTag 'login_submit_button' -InjectedAdbRunner $InjectedAdbRunner

        $authedAccountWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'owner_authenticated' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc $OwnerEmail) -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đã xác thực')
        })
        $steps.step_a.status = 'PASS'
        $steps.step_a.code = 'OK'

        # Step (b): Open fixture session -> Start -> Dynamic check-in -> Finance -> Chốt phí
        $steps.step_b.attempted = $true
        $sessionsTabNode = Find-AndroidUiNode -UiTree $authedAccountWait.Tree -RegexContentDesc '^Buổi Chơi(?:\r?\n|$)' -TargetTag 'sessions_tab'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $sessionsTabNode -TargetTag 'sessions_tab' -InjectedAdbRunner $InjectedAdbRunner

        $null = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'owner_sessions_home' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Buổi tôi quản lý') -and
            (Test-AndroidUiHasNode -UiTree $t -RegexContentDesc ([regex]::Escape($sessionTitle)))
        })

        $cardFound = Find-AndroidUiNodeWithScroll -AdbExe $adbExe -DeviceSerial $DeviceSerial -RegexContentDesc ([regex]::Escape($sessionTitle)) -Direction 'Down' -MaxSwipes 5 -TimeoutMs $StepTimeoutMs -TargetTag 'fixture_session_card' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $cardFound.Node -TargetTag 'fixture_session_card' -InjectedAdbRunner $InjectedAdbRunner

        $detailPublishedWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'session_detail_published' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Chi tiết buổi chơi') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc $sessionTitle) -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đã công bố') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Bắt đầu buổi chơi' -RequireClickable -RequireEnabled)
        })
        $startBtn = Find-AndroidUiNode -UiTree $detailPublishedWait.Tree -ExactContentDesc 'Bắt đầu buổi chơi' -RequireClickable -RequireEnabled -TargetTag 'start_session_button'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $startBtn -TargetTag 'start_session_button' -InjectedAdbRunner $InjectedAdbRunner

        $inProgWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'session_in_progress' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đang diễn ra') -and
            (-not (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Bắt đầu buổi chơi'))
        })

        # AN6: Determine player check-in order dynamically from visible UI rows instead of hardcoding Member -> Guest.
        $checkInDeadline = [datetime]::UtcNow.AddMilliseconds($StepTimeoutMs)
        $pendingPlayers = [System.Collections.Generic.List[string]]::new()
        [void]$pendingPlayers.Add('Member A')
        [void]$pendingPlayers.Add('Guest A')
        $seedPlayerOrder = @()
        $initialNodes = @()
        foreach ($pName in $pendingPlayers) {
            foreach ($n in @(Find-AndroidUiNodes -UiTree $inProgWait.Tree -ExactContentDesc $pName)) {
                $initialNodes += [pscustomobject]@{ Name = $pName; Top = $n.Bounds.top }
            }
        }
        $orderedVisible = @($initialNodes | Sort-Object -Property Top | ForEach-Object { $_.Name })
        foreach ($ov in $orderedVisible) {
            if ($seedPlayerOrder -notcontains $ov) { $seedPlayerOrder += $ov }
        }
        foreach ($pName in $pendingPlayers) {
            if ($seedPlayerOrder -notcontains $pName) { $seedPlayerOrder += $pName }
        }
        foreach ($pName in $seedPlayerOrder) {
            Complete-PlayerCheckIn `
                -PlayerName $pName `
                -PeerPlayerNames @('Member A', 'Guest A') `
                -AdbExe $adbExe `
                -DeviceSerial $DeviceSerial `
                -StepTimeoutMs $StepTimeoutMs `
                -DeadlineUtc $checkInDeadline `
                -InjectedAdbRunner $InjectedAdbRunner `
                -SleepBlock $sleepFn
        }

        $financeTileFound = Find-AndroidUiNodeWithScroll -AdbExe $adbExe -DeviceSerial $DeviceSerial -RegexContentDesc 'Tài chính & thu tiền' -Direction 'Up' -MaxSwipes 5 -TimeoutMs $StepTimeoutMs -TargetTag 'finance_entry_tile' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $financeTileFound.Node -TargetTag 'finance_entry_tile' -InjectedAdbRunner $InjectedAdbRunner

        $financePreWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'finance_pre_finalize' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Tài chính buổi') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Chưa chốt phí') -and
            (Test-AndroidUiHasNode -UiTree $t -RegexContentDesc 'Chi phí \(200,000 VNĐ\)') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Chốt phí' -RequireClickable -RequireEnabled)
        })
        $finalizeBtn = Find-AndroidUiNode -UiTree $financePreWait.Tree -ExactContentDesc 'Chốt phí' -RequireClickable -RequireEnabled -TargetTag 'finalize_button'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $finalizeBtn -TargetTag 'finalize_button' -InjectedAdbRunner $InjectedAdbRunner

        $reasonWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'finalize_reason_dialog' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Lý do *' -SearchFields @('ContentDesc', 'Hint', 'Text') -ClassName 'android.widget.EditText') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Xác nhận' -RequireClickable -RequireEnabled)
        })
        $reasonField = Find-AndroidUiNode -UiTree $reasonWait.Tree -ExactContentDesc 'Lý do *' -SearchFields @('ContentDesc', 'Hint', 'Text') -ClassName 'android.widget.EditText' -TargetTag 'finalize_reason_field'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $reasonField -TargetTag 'finalize_reason_field' -InjectedAdbRunner $InjectedAdbRunner
        & $sleepFn 200
        Send-AndroidText -AdbExe $adbExe -DeviceSerial $DeviceSerial -Text $finalizeReason -FieldTag 'finalize_reason' -InjectedAdbRunner $InjectedAdbRunner
        & $sleepFn 200

        $confirmFinalizeTree = Get-AndroidUiDump -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -InjectedAdbRunner $InjectedAdbRunner
        $confirmFinalizeBtn = Find-AndroidUiNode -UiTree $confirmFinalizeTree -ExactContentDesc 'Xác nhận' -RequireClickable -RequireEnabled -TargetTag 'confirm_finalize_button'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $confirmFinalizeBtn -TargetTag 'confirm_finalize_button' -InjectedAdbRunner $InjectedAdbRunner

        $null = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'finance_finalized' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Tài chính buổi') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đang hiệu lực') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Chốt lại phí') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Kết thúc buổi chơi' -RequireClickable -RequireEnabled)
        })
        $steps.step_b.status = 'PASS'
        $steps.step_b.code = 'OK'

        # Step (c): Offline via removing adb reverse tcp:54321 -> complete -> full observation window -> offline DB gate -> final pre-reconnect check
        $steps.step_c.attempted = $true
        if ($KeepAliveDrainSeconds -gt 0) {
            & $sleepFn ($KeepAliveDrainSeconds * 1000)
        }
        Remove-AndroidReverse54321 -AdbExe $adbExe -DeviceSerial $DeviceSerial -InjectedAdbRunner $InjectedAdbRunner

        $completeBtnFound = Find-AndroidUiNodeWithScroll -AdbExe $adbExe -DeviceSerial $DeviceSerial -ExactContentDesc 'Kết thúc buổi chơi' -RequireClickable -RequireEnabled -Direction 'Down' -MaxSwipes 2 -TimeoutMs $StepTimeoutMs -TargetTag 'complete_button_offline' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $completeBtnFound.Node -TargetTag 'complete_button_offline' -InjectedAdbRunner $InjectedAdbRunner

        $confirmOfflineWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'confirm_complete_offline_dialog' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đồng ý' -RequireClickable -RequireEnabled)
        })
        $confirmOfflineBtn = Find-AndroidUiNode -UiTree $confirmOfflineWait.Tree -ExactContentDesc 'Đồng ý' -RequireClickable -RequireEnabled -TargetTag 'confirm_complete_offline'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $confirmOfflineBtn -TargetTag 'confirm_complete_offline' -InjectedAdbRunner $InjectedAdbRunner

        $testOfflineForbidden = {
            param($t)
            return (
                (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đã kết thúc buổi chơi.') -or
                (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đã kết thúc') -or
                (Test-AndroidUiHasNode -UiTree $t -RegexContentDesc '^Tổng kết buổi(?:\r?\n|$)') -or
                (Test-AndroidUiHasNode -UiTree $t -RegexContentDesc '^Hoàn tất buổi thành công(?:\r?\n|$)')
            )
        }
        $testOfflineErrorScreen = {
            param($t)
            return (
                (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đã xảy ra lỗi. Vui lòng thử lại sau.') -and
                (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Tài chính buổi') -and
                (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Kết thúc buổi chơi' -RequireClickable -RequireEnabled)
            )
        }

        $obsStartUtc = & $nowUtcFn
        $obsDeadlineUtc = $obsStartUtc.AddMilliseconds($obsWindowMs)
        $hardDeadlineUtc = $obsStartUtc.AddMilliseconds([Math]::Max($obsWindowMs, $StepTimeoutMs))
        $pollMs = [Math]::Max(50, [Math]::Min(150, [int][Math]::Floor($obsWindowMs / 3.0)))
        $minSamples = [Math]::Max(3, [int][Math]::Ceiling($obsWindowMs / [double]$pollMs))
        $sampleCount = 0
        $errorSeen = $false
        $lastSampleTree = $null

        while ($true) {
            $sampleDeadline = if ($null -eq $InjectedUtcNowBlock) { $hardDeadlineUtc } else { [datetime]::UtcNow.AddMilliseconds($StepTimeoutMs) }
            $lastSampleTree = Get-AndroidUiDump -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -DeadlineUtc $sampleDeadline -WaitTag 'offline_observe' -InjectedAdbRunner $InjectedAdbRunner
            $sampleCount++

            if (& $testOfflineForbidden $lastSampleTree) {
                Fail-LifecycleCheck 'OFFLINE_FAKE_SUCCESS' 'App reported completion success during offline observation window'
            }
            if (& $testOfflineErrorScreen $lastSampleTree) {
                $errorSeen = $true
            }

            $nowUtc = & $nowUtcFn
            $elapsedMs = ($nowUtc - $obsStartUtc).TotalMilliseconds
            $clockStatic = ($elapsedMs -lt 1 -and $sampleCount -ge 2 -and ($null -ne $InjectedAdbRunner))
            if ($nowUtc -ge $obsDeadlineUtc -and $sampleCount -ge 2) {
                break
            }
            if ($clockStatic -and $sampleCount -ge $minSamples) {
                break
            }
            if ($sampleCount -ge 40) {
                break
            }
            & $sleepFn $pollMs
        }

        if (-not $errorSeen) {
            Fail-LifecycleCheck 'OFFLINE_ERROR_MISSING' 'Expected offline error message did not appear on finance screen'
        }

        $offlineGateReceipt.attempted = $true
        $offProc = Invoke-AndroidFixtureCommand -Action 'offline' -FixtureLabel $FixtureLabel -FixtureScriptFullPath $fixtureScriptFullPath -RepoRoot $RepoRoot -ExtraArgs @('--run-id', $fixtureRunId, '--expected-session-sha12', $sessionSha12) -TimeoutSec $GateTimeoutSeconds -InjectedFixtureRunner $InjectedFixtureRunner
        $offEval = Test-AndroidGateOutcome -ExpectedAction 'offline' -ExpectedFixtureLabel $FixtureLabel -ExpectedSessionSha12 $sessionSha12 -ExpectedRunId $fixtureRunId -ProcResult $offProc
        $offlineGateReceipt.gate_ok = $offEval.gate_ok
        $offlineGateReceipt.gate_error = $offEval.gate_error
        $offlineGateReceipt.counts = $offEval.summary
        if (-not $offEval.gate_ok) {
            if ($offEval.category -ceq 'ERROR') {
                Fail-RunnerGuard $offEval.gate_error 'Offline DB gate collection failed'
            }
            Fail-LifecycleCheck $offEval.gate_error 'Offline DB gate failed'
        }

        # Re-check UI immediately before reconnecting adb reverse
        $preReconnectTree = Get-AndroidUiDump -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -InjectedAdbRunner $InjectedAdbRunner
        if (& $testOfflineForbidden $preReconnectTree) {
            Fail-LifecycleCheck 'OFFLINE_FAKE_SUCCESS' 'App transitioned to completion success before reconnect'
        }
        $steps.step_c.status = 'PASS'
        $steps.step_c.code = 'OK'

        # Step (d): Restore adb reverse -> retry in SAME app session -> completed UI + summary + completed DB gate
        $steps.step_d.attempted = $true
        Set-AndroidReverse54321 -AdbExe $adbExe -DeviceSerial $DeviceSerial -InjectedAdbRunner $InjectedAdbRunner

        $completeRetryFound = Find-AndroidUiNodeWithScroll -AdbExe $adbExe -DeviceSerial $DeviceSerial -ExactContentDesc 'Kết thúc buổi chơi' -RequireClickable -RequireEnabled -Direction 'Down' -MaxSwipes 2 -TimeoutMs $StepTimeoutMs -TargetTag 'complete_button_retry' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $completeRetryFound.Node -TargetTag 'complete_button_retry' -InjectedAdbRunner $InjectedAdbRunner

        $confirmRetryWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'confirm_complete_retry_dialog' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đồng ý' -RequireClickable -RequireEnabled)
        })
        $confirmRetryBtn = Find-AndroidUiNode -UiTree $confirmRetryWait.Tree -ExactContentDesc 'Đồng ý' -RequireClickable -RequireEnabled -TargetTag 'confirm_complete_retry'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $confirmRetryBtn -TargetTag 'confirm_complete_retry' -InjectedAdbRunner $InjectedAdbRunner

        $completedDetailWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'completed_detail' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Chi tiết buổi chơi') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đã kết thúc') -and
            (Test-AndroidUiHasNode -UiTree $t -RegexContentDesc '^Tổng kết buổi(?:\r?\n|$)')
        })
        $summaryEntryNode = Find-AndroidUiNode -UiTree $completedDetailWait.Tree -RegexContentDesc '^Tổng kết buổi(?:\r?\n|$)' -TargetTag 'summary_entry_tile'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $summaryEntryNode -TargetTag 'summary_entry_tile' -InjectedAdbRunner $InjectedAdbRunner

        $null = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'completed_summary' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -RegexContentDesc '^Tổng kết buổi(?:\r?\n|$)') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc $sessionTitle) -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đã kết thúc') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Tài chính tổng hợp') -and
            (Test-AndroidUiHasNode -UiTree $t -RegexContentDesc '200,000 VNĐ')
        })

        $completedGateReceipt.attempted = $true
        $compProc = Invoke-AndroidFixtureCommand -Action 'completed' -FixtureLabel $FixtureLabel -FixtureScriptFullPath $fixtureScriptFullPath -RepoRoot $RepoRoot -ExtraArgs @('--run-id', $fixtureRunId, '--expected-session-sha12', $sessionSha12) -TimeoutSec $GateTimeoutSeconds -InjectedFixtureRunner $InjectedFixtureRunner
        $compEval = Test-AndroidGateOutcome -ExpectedAction 'completed' -ExpectedFixtureLabel $FixtureLabel -ExpectedSessionSha12 $sessionSha12 -ExpectedRunId $fixtureRunId -ProcResult $compProc
        $completedGateReceipt.gate_ok = $compEval.gate_ok
        $completedGateReceipt.gate_error = $compEval.gate_error
        $completedGateReceipt.counts = $compEval.summary
        if (-not $compEval.gate_ok) {
            if ($compEval.category -ceq 'ERROR') {
                Fail-RunnerGuard $compEval.gate_error 'Completed DB gate collection failed'
            }
            Fail-LifecycleCheck $compEval.gate_error 'Completed DB gate failed'
        }
        $steps.step_d.status = 'PASS'
        $steps.step_d.code = 'OK'

        # Step (e): Force-stop then relaunch app -> must remain logged in (reopen)
        $steps.step_e.attempted = $true
        $stopRes = Invoke-AdbCommand -AdbExe $adbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'am', 'force-stop', $PackageName) -TimeoutMs 15000 -ActionTag 'force-stop' -InjectedAdbRunner $InjectedAdbRunner
        if ($stopRes.ExitCode -ne 0) {
            Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'am force-stop failed'
        }
        $relaunchRes = Invoke-AdbCommand -AdbExe $adbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'monkey', '-p', $PackageName, '-c', 'android.intent.category.LAUNCHER', '1') -TimeoutMs 15000 -ActionTag 'reopen-app' -InjectedAdbRunner $InjectedAdbRunner
        if ($relaunchRes.ExitCode -ne 0) {
            Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'Re-launching app after force-stop failed'
        }

        try {
            $null = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'reopen_owner_home' -ForbiddenTag 'reopen_lost_session' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -ForbiddenCondition ({
                param($t)
                (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Bạn đang xem dưới dạng khách')
            }) -Condition ({
                param($t)
                (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Buổi tôi quản lý') -and
                (Test-AndroidUiHasNode -UiTree $t -RegexContentDesc '^Tài Khoản(?:\r?\n|$)')
            })
        } catch {
            $uCode = Get-AndroidUiErrorCode -Exception $_.Exception
            if ($uCode -ceq 'UI_FORBIDDEN_STATE') {
                Fail-LifecycleCheck 'REOPEN_NOT_LOGGED_IN' 'Reopened app fell back to guest state'
            }
            throw
        }

        $reopenCard = Find-AndroidUiNodeWithScroll -AdbExe $adbExe -DeviceSerial $DeviceSerial -RegexContentDesc ([regex]::Escape($sessionTitle)) -Direction 'Down' -MaxSwipes 5 -TimeoutMs $StepTimeoutMs -TargetTag 'reopen_session_card' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn
        $rowMinTop = [Math]::Max(0, [int]$reopenCard.Node.Bounds.top - 40)
        $rowMaxBottom = [int]$reopenCard.Node.Bounds.bottom + 80
        if (-not (Test-AndroidUiHasNode -UiTree $reopenCard.Tree -RegexContentDesc 'Đã kết thúc' -MinTop $rowMinTop -MaxBottom $rowMaxBottom)) {
            Fail-LifecycleCheck 'REOPEN_COMPLETED_STATUS_MISSING' 'Completed status chip missing for fixture session after reopen'
        }

        $reopenAccountTab = Find-AndroidUiNode -UiTree $reopenCard.Tree -RegexContentDesc '^Tài Khoản(?:\r?\n|$)' -TargetTag 'reopen_account_tab'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $reopenAccountTab -TargetTag 'reopen_account_tab' -InjectedAdbRunner $InjectedAdbRunner

        $reopenAuthAccountWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'reopen_account_authed' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc $OwnerEmail) -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đã xác thực')
        })
        $steps.step_e.status = 'PASS'
        $steps.step_e.code = 'OK'

        # Step (f): Logout -> back to Guest state, zero residual session data
        $steps.step_f.attempted = $true
        $logoutTile = Find-AndroidUiNode -UiTree $reopenAuthAccountWait.Tree -RegexContentDesc '^Đăng xuất(?:\r?\n|$)' -TargetTag 'logout_tile'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $logoutTile -TargetTag 'logout_tile' -InjectedAdbRunner $InjectedAdbRunner

        $logoutDialogWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'logout_confirm_dialog' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đăng Xuất' -RequireClickable -RequireEnabled)
        })
        $confirmLogoutBtn = Find-AndroidUiNode -UiTree $logoutDialogWait.Tree -ExactContentDesc 'Đăng Xuất' -RequireClickable -RequireEnabled -TargetTag 'confirm_logout_button'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $confirmLogoutBtn -TargetTag 'confirm_logout_button' -InjectedAdbRunner $InjectedAdbRunner

        $accountAfterLogoutWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'account_guest_after_logout' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Bạn đang xem dưới dạng khách') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đăng Nhập / Đăng Ký')
        })
        if ((Test-AndroidUiHasNode -UiTree $accountAfterLogoutWait.Tree -ExactContentDesc $OwnerEmail) -or
            (Test-AndroidUiHasNode -UiTree $accountAfterLogoutWait.Tree -ExactContentDesc 'Đã xác thực')) {
            Fail-LifecycleCheck 'LOGOUT_RESIDUAL_DATA' 'Authenticated identity remained visible after logout'
        }

        $homeTabAfterLogout = Find-AndroidUiNode -UiTree $accountAfterLogoutWait.Tree -RegexContentDesc '^Buổi Chơi(?:\r?\n|$)' -TargetTag 'home_tab_after_logout'
        Invoke-AndroidTapNode -AdbExe $adbExe -DeviceSerial $DeviceSerial -Node $homeTabAfterLogout -TargetTag 'home_tab_after_logout' -InjectedAdbRunner $InjectedAdbRunner

        $homeAfterLogoutWait = Wait-AndroidUiCondition -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs $StepTimeoutMs -WaitTag 'home_guest_after_logout' -InjectedAdbRunner $InjectedAdbRunner -SleepBlock $sleepFn -Condition ({
            param($t)
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Bạn đang xem dưới dạng khách') -and
            (Test-AndroidUiHasNode -UiTree $t -ExactContentDesc 'Đăng nhập')
        })
        if ((Test-AndroidUiHasNode -UiTree $homeAfterLogoutWait.Tree -ExactContentDesc 'Buổi tôi quản lý') -or
            (Test-AndroidUiHasNode -UiTree $homeAfterLogoutWait.Tree -ExactContentDesc 'Lịch sử buổi') -or
            (Test-AndroidUiHasNode -UiTree $homeAfterLogoutWait.Tree -RegexContentDesc ([regex]::Escape($sessionTitle)))) {
            Fail-LifecycleCheck 'LOGOUT_RESIDUAL_DATA' 'Managed session data remained visible on home screen after logout'
        }
        $steps.step_f.status = 'PASS'
        $steps.step_f.code = 'OK'
    } catch {
        $info = Get-RunnerExceptionInfo -Exception $_.Exception
        $runCategory = $info.Category
        $caseError = $info.Code
        foreach ($key in @($steps.Keys)) {
            if ($steps[$key].attempted -and $steps[$key].status -ceq 'NOT_RUN') {
                $steps[$key].status = $runCategory
                $steps[$key].code = $caseError
            }
        }
    } finally {
        if ($deviceReady) {
            if ($reverseSnapshotTaken) {
                try {
                    if ($initialReverse54321Present) {
                        Set-AndroidReverse54321 -AdbExe $adbExe -DeviceSerial $DeviceSerial -InjectedAdbRunner $InjectedAdbRunner
                    } else {
                        $stillActive = Get-AndroidReverse54321Snapshot -AdbExe $adbExe -DeviceSerial $DeviceSerial -InjectedAdbRunner $InjectedAdbRunner
                        if ($stillActive) {
                            Remove-AndroidReverse54321 -AdbExe $adbExe -DeviceSerial $DeviceSerial -InjectedAdbRunner $InjectedAdbRunner
                        }
                    }
                    $cleanupReverseRestored = $true
                } catch {
                    [void]$cleanupErrors.Add('REVERSE_RESTORE_FAILED')
                    $cleanupReverseRestored = $false
                }
            } else {
                $cleanupReverseRestored = $true
            }
            try {
                $cleanupDumpVerifiedAbsent = Remove-AndroidUiDumpFile -AdbExe $adbExe -DeviceSerial $DeviceSerial -TimeoutMs 10000 -InjectedAdbRunner $InjectedAdbRunner
            } catch {
                [void]$cleanupErrors.Add('UI_DUMP_CLEANUP_FAILED')
                $cleanupDumpVerifiedAbsent = $false
            }
        }
        $ownershipPath = Join-Path $RepoRoot ".build/bh07-android-lifecycle/$FixtureLabel-ownership.json"
        if ($fixtureSeedAttempted -or (Test-Path -LiteralPath $ownershipPath -PathType Leaf)) {
            $cleanupFixtureRan = $true
            try {
                $clnArgs = @('--run-id', $fixtureRunId)
                if (-not [string]::IsNullOrEmpty($sessionSha12)) {
                    $clnArgs += @('--expected-session-sha12', $sessionSha12)
                }
                $clnRes = Invoke-AndroidFixtureCommand -Action 'cleanup' -FixtureLabel $FixtureLabel -FixtureScriptFullPath $fixtureScriptFullPath -RepoRoot $RepoRoot -ExtraArgs $clnArgs -TimeoutSec $GateTimeoutSeconds -InjectedFixtureRunner $InjectedFixtureRunner
                if ($clnRes.TimedOut -or $clnRes.ExitCode -ne 0) {
                    [void]$cleanupErrors.Add('FIXTURE_CLEANUP_FAILED')
                } else {
                    $clnObj = Parse-StrictSingleJsonObject -CandidateText $clnRes.StdOut
                    $validBool = ($null -ne $clnObj) -and ($clnObj['verified_absent'] -is [bool]) -and ($clnObj['verified_absent'] -eq $true)
                    $validHash = [string]::IsNullOrEmpty($sessionSha12) -or (($null -ne $clnObj) -and ($clnObj['session_sha12'] -is [string]) -and ($clnObj['session_sha12'] -ceq $sessionSha12))
                    $validRun = ($null -ne $clnObj) -and ($clnObj['run_id'] -is [string]) -and ($clnObj['run_id'] -ceq $fixtureRunId)
                    if ($null -ne $clnObj -and $clnObj['cleanup'] -ceq 'PASS' -and $validBool -and $validHash -and $validRun) {
                        $cleanupVerifiedAbsent = $true
                    } else {
                        [void]$cleanupErrors.Add('FIXTURE_CLEANUP_UNVERIFIED')
                    }
                }
            } catch {
                [void]$cleanupErrors.Add('FIXTURE_CLEANUP_EXCEPTION')
            }
        }
    }

    $finishedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')

    $reverseOk = if ($reverseSnapshotTaken) { $cleanupReverseRestored } else { $true }
    $dumpOk = if ($deviceReady) { $cleanupDumpVerifiedAbsent } else { $true }
    $fixtureCleanupOk = if ($fixtureSeedAttempted) { $cleanupFixtureRan -and $cleanupVerifiedAbsent } else { $true }
    $cleanupOk = $reverseOk -and $dumpOk -and $fixtureCleanupOk -and ($cleanupErrors.Count -eq 0)

    $allStepsPassed = ($steps.seed.status -ceq 'PASS') -and
        ($steps.step_a.status -ceq 'PASS') -and
        ($steps.step_b.status -ceq 'PASS') -and
        ($steps.step_c.status -ceq 'PASS') -and
        ($steps.step_d.status -ceq 'PASS') -and
        ($steps.step_e.status -ceq 'PASS') -and
        ($steps.step_f.status -ceq 'PASS') -and
        ($offlineGateReceipt.gate_ok -eq $true) -and
        ($completedGateReceipt.gate_ok -eq $true)

    $verdict = if (-not $cleanupOk) {
        'ERROR'
    } elseif ($runCategory -ceq 'ERROR') {
        'ERROR'
    } elseif ($runCategory -ceq 'FAIL') {
        'FAIL'
    } elseif ($allStepsPassed) {
        'PASS'
    } else {
        'ERROR'
    }

    $exitCode = switch ($verdict) {
        'PASS'  { 0 }
        'FAIL'  { 2 }
        default { 1 }
    }

    $receiptObj = [ordered]@{
        schema_version            = 1
        dry_run                   = $false
        invocation_id             = $invocationId
        run_id                    = $fixtureRunId
        fixture_label             = $FixtureLabel
        label                     = $Label
        label_sha12               = $labelSha12
        device_serial             = $DeviceSerial
        expected_avd              = $ExpectedAvdName
        package_name              = $PackageName
        actor_role                = 'owner_a'
        session_sha12             = $sessionSha12
        request_id_continuity     = 'not_observed_ui_only'
        payload_continuity        = 'not_observed_ui_only'
        oracle_scope              = 'db_state_transition_0_to_1_only'
        ok                        = ($verdict -ceq 'PASS')
        verdict                   = $verdict
        exit_code                 = $exitCode
        exit_code_convention      = '0=PASS, 1=GUARD_OR_COLLECTION_ERROR, 2=FAIL'
        case_error                = $caseError
        started_at_utc            = $startedAtUtc
        finished_at_utc           = $finishedAtUtc
        out_dir                   = $outInfo.out_dir_rel_forward
        run_sub_dir               = $runSubDirRel
        receipt_path              = $receiptRelForward
        ui_lib_sha256             = $uiLibSha256
        fixture_script_sha256     = $fixtureSha256
        steps                     = $steps
        gates                     = [ordered]@{
            offline   = $offlineGateReceipt
            completed = $completedGateReceipt
        }
        cleanup                   = [ordered]@{
            cleanup_ok                 = $cleanupOk
            reverse_initial_present    = $initialReverse54321Present
            reverse_restored           = $cleanupReverseRestored
            ui_dump_verified_absent    = $cleanupDumpVerifiedAbsent
            fixture_cleanup_attempted  = $cleanupFixtureRan
            fixture_cleanup_ran        = $cleanupFixtureRan
            fixture_verified_absent    = $cleanupVerifiedAbsent
            cleanup_errors             = $cleanupErrors.ToArray()
        }
        declared_limits           = $declaredLimits
    }

    $receiptJson = $receiptObj | ConvertTo-Json -Depth 10
    try {
        Assert-TextRedacted -Text $receiptJson -Canaries @($resolvedPassword, $OwnerEmail)
    } catch {
        $safeFail = [ordered]@{
            schema_version       = 1
            dry_run              = $false
            invocation_id        = $invocationId
            run_id               = $fixtureRunId
            fixture_label        = $FixtureLabel
            label_sha12          = $labelSha12
            ok                   = $false
            verdict              = 'ERROR'
            exit_code            = 1
            case_error           = 'RECEIPT_REDACTION_FAILED'
            exit_code_convention = '0=PASS, 1=GUARD_OR_COLLECTION_ERROR, 2=FAIL'
        }
        Write-Utf8NoBomSafe -FilePath $receiptFullPath -Content ($safeFail | ConvertTo-Json -Depth 4)
        return [pscustomobject]@{
            ExitCode = 1
            Receipt  = $safeFail
        }
    }

    Write-Utf8NoBomSafe -FilePath $receiptFullPath -Content $receiptJson
    return [pscustomobject]@{
        ExitCode = $exitCode
        Receipt  = $receiptObj
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
    try {
        if ($null -ne $UnexpectedArgs -and $UnexpectedArgs.Count -gt 0) {
            Fail-RunnerGuard 'GUARD_UNEXPECTED_ARGS' 'Unexpected command-line arguments'
        }
        [int]$stepTimeoutInt = 0
        if (-not [int]::TryParse($StepTimeoutMs, [ref]$stepTimeoutInt) -or $stepTimeoutInt -lt 3000 -or $stepTimeoutInt -gt 120000) {
            Fail-RunnerGuard 'GUARD_INVALID_STEP_TIMEOUT' '-StepTimeoutMs must be 3000..120000'
        }
        [int]$obsWindowInt = 0
        if (-not [int]::TryParse($OfflineObserveWindowMs, [ref]$obsWindowInt) -or $obsWindowInt -lt 300 -or $obsWindowInt -gt 30000) {
            Fail-RunnerGuard 'GUARD_INVALID_OBSERVE_WINDOW' '-OfflineObserveWindowMs must be 300..30000'
        }
        [int]$gateTimeoutInt = 0
        if (-not [int]::TryParse($GateTimeoutSeconds, [ref]$gateTimeoutInt) -or $gateTimeoutInt -lt 5 -or $gateTimeoutInt -gt 120) {
            Fail-RunnerGuard 'GUARD_INVALID_GATE_TIMEOUT' '-GateTimeoutSeconds must be 5..120'
        }
        [int]$drainInt = 0
        if (-not [int]::TryParse($KeepAliveDrainSeconds, [ref]$drainInt) -or $drainInt -lt 0 -or $drainInt -gt 60) {
            Fail-RunnerGuard 'GUARD_INVALID_DRAIN_SECONDS' '-KeepAliveDrainSeconds must be 0..60'
        }

        $runOut = Invoke-AndroidLifecycleRun `
            -RepoRoot $repoRoot `
            -FixtureLabel $FixtureLabel `
            -Label $Label `
            -OutDir $OutDir `
            -DeviceSerial $DeviceSerial `
            -PackageName $PackageName `
            -AdbPath $AdbPath `
            -ExpectedAvdName $ExpectedAvdName `
            -ExpectedApkRelPath $ExpectedApkRelPath `
            -LocalRuntimeConfigRelPath $LocalRuntimeConfigRelPath `
            -OwnerEmail $OwnerEmail `
            -OwnerPassword $OwnerPassword `
            -StepTimeoutMs $stepTimeoutInt `
            -OfflineObserveWindowMs $obsWindowInt `
            -GateTimeoutSeconds $gateTimeoutInt `
            -KeepAliveDrainSeconds $drainInt `
            -DryRun ([bool]$DryRun)

        Write-Output ($runOut.Receipt | ConvertTo-Json -Depth 10)
        exit ([int]$runOut.ExitCode)
    } catch {
        $info = Get-RunnerExceptionInfo -Exception $_.Exception
        $errObj = [ordered]@{
            dry_run     = [bool]$DryRun
            ok          = $false
            verdict     = 'ERROR'
            label_sha12 = (Get-StringSha256Hex12 -Value $Label)
            error       = $info.Code
            message     = $script:GuardErrorMsg
        }
        $errJson = $errObj | ConvertTo-Json -Compress
        $canList = @($OwnerEmail)
        if (-not [string]::IsNullOrEmpty($OwnerPassword)) { $canList += $OwnerPassword }
        if (-not [string]::IsNullOrEmpty($env:BH07_ANDROID_OWNER_PASSWORD)) { $canList += $env:BH07_ANDROID_OWNER_PASSWORD }
        try {
            Assert-TextRedacted -Text $errJson -Canaries $canList
            Write-Output $errJson
        } catch {
            $fixedErr = ([ordered]@{
                dry_run     = [bool]$DryRun
                ok          = $false
                verdict     = 'ERROR'
                label_sha12 = (Get-StringSha256Hex12 -Value $Label)
                error       = 'RECEIPT_REDACTION_FAILED'
                message     = 'Error output blocked by redaction guard'
            } | ConvertTo-Json -Compress)
            Write-Output $fixedErr
        }
        exit 1
    }
}
