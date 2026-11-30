param(
    [string]$Driver = '',
    [string]$Mode = '',
    [string]$Label = 'guarded',
    [string]$OutDir = '.build/bh07-firefox-headed-guarded',
    [string]$SampleIntervalMs = '500',
    [string]$MaxSamples = '360',
    [string]$MaxWindows = '32',
    [string]$OpenTimeoutSeconds = '60',
    [string]$DriverTimeoutSeconds = '180',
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

function Test-GuardedLabel {
    param([string]$Label)
    if ([string]::IsNullOrEmpty($Label)) {
        return $false
    }
    return ($Label -cmatch '\A[a-z0-9-]{1,40}\z')
}

function Resolve-GuardedDriverFile {
    param(
        [string]$RepoRoot,
        [string]$DriverPath
    )
    if ([string]::IsNullOrWhiteSpace($DriverPath) -or (-not (Test-SafeCmdArgument -Arg $DriverPath))) {
        Fail-Guard 'GUARD_INVALID_DRIVER' '-Driver is required, must be a .js file under .build/, and cannot contain shell metacharacters'
    }
    $rawSegments = @($DriverPath.Trim().Split([char[]]@('\', '/'), [System.StringSplitOptions]::RemoveEmptyEntries))
    if ($rawSegments -contains '..') {
        Fail-Guard 'GUARD_INVALID_DRIVER' '-Driver cannot contain parent traversal segments (..)'
    }

    $buildRoot = [System.IO.Path]::GetFullPath((Join-Path $RepoRoot '.build'))
    $buildRootPrefix = $buildRoot + [System.IO.Path]::DirectorySeparatorChar
    $candidate = if ([System.IO.Path]::IsPathRooted($DriverPath.Trim())) { $DriverPath.Trim() } else { Join-Path $RepoRoot $DriverPath.Trim() }
    $resolved = $null
    try {
        $resolved = [System.IO.Path]::GetFullPath($candidate)
    } catch {
        Fail-Guard 'GUARD_INVALID_DRIVER' 'invalid -Driver path'
    }

    if (-not $resolved.StartsWith($buildRootPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        Fail-Guard 'GUARD_INVALID_DRIVER' '-Driver must resolve strictly inside .build/'
    }
    if (-not ([System.IO.Path]::GetExtension($resolved)).Equals('.js', [System.StringComparison]::OrdinalIgnoreCase)) {
        Fail-Guard 'GUARD_INVALID_DRIVER' '-Driver must have .js extension'
    }

    if (-not (Test-Path -LiteralPath $buildRoot)) {
        Fail-Guard 'GUARD_INVALID_DRIVER' '.build directory does not exist'
    }
    $bItem = Get-Item -LiteralPath $buildRoot -Force
    if (($bItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0 -or (-not $bItem.PSIsContainer)) {
        Fail-Guard 'GUARD_INVALID_DRIVER' '.build must be a real non-reparse directory'
    }

    $relFromBuild = [System.IO.Path]::GetRelativePath($buildRoot, $resolved)
    $segments = @($relFromBuild.Split([char[]]@('\', '/'), [System.StringSplitOptions]::RemoveEmptyEntries))
    if ($segments.Count -eq 0) {
        Fail-Guard 'GUARD_INVALID_DRIVER' '-Driver cannot be .build root'
    }

    $walk = $buildRoot
    for ($i = 0; $i -lt $segments.Count; $i++) {
        $seg = $segments[$i]
        if ($seg -eq '.' -or $seg -eq '..') {
            Fail-Guard 'GUARD_INVALID_DRIVER' 'invalid segment in -Driver path'
        }
        $walk = Join-Path $walk $seg
        if (-not (Test-Path -LiteralPath $walk)) {
            Fail-Guard 'GUARD_INVALID_DRIVER' '-Driver path does not exist'
        }
        $item = Get-Item -LiteralPath $walk -Force
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            Fail-Guard 'GUARD_INVALID_DRIVER' '-Driver path or ancestor segment cannot be a junction/reparse point'
        }
        $isLast = ($i -eq ($segments.Count - 1))
        if ($isLast) {
            if ($item.PSIsContainer) {
                Fail-Guard 'GUARD_INVALID_DRIVER' '-Driver must be a file, not a directory'
            }
        } else {
            if (-not $item.PSIsContainer) {
                Fail-Guard 'GUARD_INVALID_DRIVER' 'intermediate segment in -Driver path is not a directory'
            }
        }
    }

    $bytes = $null
    try {
        $bytes = [System.IO.File]::ReadAllBytes($resolved)
        $null = [System.Text.UTF8Encoding]::new($false, $true).GetString($bytes)
    } catch {
        Fail-Guard 'GUARD_INVALID_DRIVER' '-Driver must be a readable valid UTF-8 file'
    }
    if ($null -eq $bytes -or $bytes.Length -eq 0) {
        Fail-Guard 'GUARD_INVALID_DRIVER' '-Driver file cannot be empty'
    }

    $relForward = ([System.IO.Path]::GetRelativePath($RepoRoot, $resolved)).Replace('\', '/')
    if (-not (Test-SafeCmdArgument -Arg $relForward)) {
        Fail-Guard 'GUARD_INVALID_DRIVER' 'normalized -Driver path contains unsafe cmd characters'
    }

    return [ordered]@{
        full_path   = $resolved
        rel_forward = $relForward
        sha256      = (Get-BytesSha256Hex -Bytes $bytes)
    }
}

function Test-StrictGuardedConfig {
    param(
        [byte[]]$ConfigBytes,
        [string]$Mode
    )
    if ($null -eq $ConfigBytes -or $ConfigBytes.Length -eq 0) {
        return $false
    }
    if ($Mode -cne 'precondition' -and $Mode -cne 'pref_off') {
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
        if ($launch -isnot [System.Collections.IDictionary] -or
            (-not $launch.Contains('headless')) -or ($launch['headless'] -isnot [bool]) -or ($launch['headless'] -ne $false)) {
            return $false
        }
        if ($Mode -ceq 'precondition') {
            return ($launch.Count -eq 1)
        }
        if ($launch.Count -ne 2 -or (-not $launch.Contains('firefoxUserPrefs'))) {
            return $false
        }
        $prefs = $launch['firefoxUserPrefs']
        $prefKey = 'widget.windows.window_occlusion_tracking.enabled'
        if ($prefs -isnot [System.Collections.IDictionary] -or $prefs.Count -ne 1 -or
            (-not $prefs.Contains($prefKey)) -or
            ($prefs[$prefKey] -isnot [bool]) -or
            ($prefs[$prefKey] -ne $false)) {
            return $false
        }
        return $true
    } catch {
        return $false
    }
}

function Get-GuardedModeConfigSpec {
    param([string]$Mode)
    if ($Mode -cne 'precondition' -and $Mode -cne 'pref_off') {
        Fail-Guard 'GUARD_INVALID_MODE' '-Mode must be precondition or pref_off'
    }
    if ($Mode -ceq 'precondition') {
        $cfgObj = [ordered]@{
            browser = [ordered]@{
                browserName   = 'firefox'
                launchOptions = [ordered]@{
                    headless = $false
                }
            }
        }
        $cfgJson = '{"browser":{"browserName":"firefox","launchOptions":{"headless":false}}}'
        return [ordered]@{
            config_obj         = $cfgObj
            config_json        = $cfgJson
            config_sha256      = (Get-TextSha256Hex -Text $cfgJson)
            declared_deviation = $null
        }
    }

    $cfgObjOff = [ordered]@{
        browser = [ordered]@{
            browserName   = 'firefox'
            launchOptions = [ordered]@{
                headless         = $false
                firefoxUserPrefs = [ordered]@{
                    'widget.windows.window_occlusion_tracking.enabled' = $false
                }
            }
        }
    }
    $cfgJsonOff = '{"browser":{"browserName":"firefox","launchOptions":{"headless":false,"firefoxUserPrefs":{"widget.windows.window_occlusion_tracking.enabled":false}}}}'
    return [ordered]@{
        config_obj         = $cfgObjOff
        config_json        = $cfgJsonOff
        config_sha256      = (Get-TextSha256Hex -Text $cfgJsonOff)
        declared_deviation = [ordered]@{
            is_deviation        = $true
            pref_name           = 'widget.windows.window_occlusion_tracking.enabled'
            pref_value          = $false
            default_value       = $true
            approval_source     = 'Owner approval in 2026-11-30 session after docs/reviews/bh07/firefox_occlusion_runtime_20261130.md (not a file-based risk acceptance; repo occlusion report records only the diagnostic proposal)'
            rationale_reference = 'docs/reviews/bh07/firefox_occlusion_runtime_20261130.md'
            description         = 'Declared deviation from default headed Firefox launch config (headless:false, no firefoxUserPrefs): sets widget.windows.window_occlusion_tracking.enabled=false to disable Windows native occlusion tracking (rationale in docs/reviews/bh07/firefox_occlusion_runtime_20261130.md; authorized by owner in 2026-11-30 session); results under pref_off do not establish unoccluded default-browser behavior.'
        }
    }
}

function Test-GuardedObserverSampleSchema {
    param(
        $Sample,
        [string]$ExpectedStage = ''
    )
    if ($null -eq $Sample -or ($Sample -isnot [System.Collections.IDictionary])) {
        return $false
    }
    $requiredBoolKeys = @(
        'ok', 'data_complete', 'snapshot_stable', 'enum_capped',
        'foreground_is_null', 'foreground_in_target_tree', 'windows_truncated'
    )
    foreach ($bk in $requiredBoolKeys) {
        if ((-not $Sample.Contains($bk)) -or ($Sample[$bk] -isnot [bool])) {
            return $false
        }
    }

    if (-not [string]::IsNullOrEmpty($ExpectedStage)) {
        if ((-not $Sample.Contains('stage')) -or ($Sample['stage'] -isnot [string]) -or ($Sample['stage'] -cne $ExpectedStage)) {
            return $false
        }
    } else {
        if ((-not $Sample.Contains('stage')) -or ($Sample['stage'] -isnot [string]) -or ([string]::IsNullOrWhiteSpace($Sample['stage']))) {
            return $false
        }
    }

    if (-not $Sample.Contains('input_desktop_accessible')) {
        return $false
    }
    $ida = $Sample['input_desktop_accessible']
    if ($null -ne $ida -and ($ida -isnot [bool])) {
        return $false
    }

    if ((-not $Sample.Contains('input_desktop_status')) -or ($Sample['input_desktop_status'] -isnot [string])) {
        return $false
    }
    $ids = [string]$Sample['input_desktop_status']
    if ($null -eq $ida) {
        if ($ids -cne 'unknown') { return $false }
    } elseif ([bool]$ida) {
        if ($ids -cne 'accessible') { return $false }
    } else {
        if ($ids -cne 'inaccessible_or_locked') { return $false }
    }

    if (-not $Sample.Contains('screen_locked_suspected')) {
        return $false
    }
    $sls = $Sample['screen_locked_suspected']
    if ($ida -is [bool]) {
        if ($sls -isnot [bool]) { return $false }
    } else {
        if ($null -ne $sls -and ($sls -isnot [bool])) { return $false }
    }

    foreach ($ik in @('monitor_count', 'hwnd_count', 'visible_hwnd_count', 'ws_visible_hwnd_count', 'effectively_shown_hwnd_count', 'windows_returned')) {
        if (-not $Sample.Contains($ik)) { return $false }
        $iv = $Sample[$ik]
        if ($null -eq $iv -or ($iv -is [bool]) -or ($iv -is [string]) -or (-not ($iv -is [int] -or $iv -is [int64] -or $iv -is [long])) -or [int64]$iv -lt 0) {
            return $false
        }
    }

    if ((-not $Sample.Contains('target_summary')) -or ($null -eq $Sample['target_summary']) -or ($Sample['target_summary'] -isnot [System.Collections.IDictionary])) {
        return $false
    }
    $ts = $Sample['target_summary']
    if ((-not $ts.Contains('scope')) -or ($ts['scope'] -isnot [string]) -or ($ts['scope'] -cne 'all_target_windows_before_truncation')) {
        return $false
    }
    foreach ($tbk in @('foreground_in_target_tree', 'any_occluder', 'any_dwm_cloaked', 'any_iconic', 'any_zero_visible_hwnd')) {
        if ((-not $ts.Contains($tbk)) -or ($ts[$tbk] -isnot [bool])) {
            return $false
        }
    }
    foreach ($tik in @('hwnd_count', 'ws_visible_hwnd_count', 'effectively_shown_hwnd_count')) {
        if (-not $ts.Contains($tik)) { return $false }
        $tiv = $ts[$tik]
        if ($null -eq $tiv -or ($tiv -is [bool]) -or ($tiv -is [string]) -or (-not ($tiv -is [int] -or $tiv -is [int64] -or $tiv -is [long])) -or [int64]$tiv -lt 0) {
            return $false
        }
    }

    if (($ts['foreground_in_target_tree'] -ne $Sample['foreground_in_target_tree']) -or
        ([int64]$ts['hwnd_count'] -ne [int64]$Sample['hwnd_count']) -or
        ([int64]$ts['ws_visible_hwnd_count'] -ne [int64]$Sample['ws_visible_hwnd_count']) -or
        ([int64]$ts['effectively_shown_hwnd_count'] -ne [int64]$Sample['effectively_shown_hwnd_count'])) {
        return $false
    }

    return $true
}

function Test-GuardedCompleteObserverSample {
    param(
        $Sample,
        [string]$ExpectedStage = ''
    )
    if (-not (Test-GuardedObserverSampleSchema -Sample $Sample -ExpectedStage $ExpectedStage)) {
        return $false
    }
    if (($Sample['ok'] -ne $true) -or ($Sample['data_complete'] -ne $true) -or ($Sample['enum_capped'] -eq $true) -or ($Sample['snapshot_stable'] -ne $true)) {
        return $false
    }
    return $true
}

function Test-GuardedPreconditionSample {
    param($Sample)
    $reasons = [System.Collections.Generic.List[string]]::new()
    if (-not (Test-GuardedObserverSampleSchema -Sample $Sample -ExpectedStage 'after_open')) {
        [void]$reasons.Add('OBSERVER_DATA_INCOMPLETE')
        return [ordered]@{ passed = $false; reasons = [string[]]$reasons.ToArray(); data_complete = $false }
    }
    if (($Sample['ok'] -ne $true) -or ($Sample['data_complete'] -ne $true) -or ($Sample['enum_capped'] -eq $true) -or ($Sample['snapshot_stable'] -ne $true)) {
        [void]$reasons.Add('OBSERVER_DATA_INCOMPLETE')
        return [ordered]@{ passed = $false; reasons = [string[]]$reasons.ToArray(); data_complete = $false }
    }

    $ts = $Sample['target_summary']

    if ($Sample['input_desktop_accessible'] -isnot [bool]) {
        [void]$reasons.Add('DESKTOP_LOCK_STATE_UNKNOWN')
    } elseif ($Sample['input_desktop_accessible'] -ne $true) {
        [void]$reasons.Add('DESKTOP_LOCKED')
    } elseif ($Sample['screen_locked_suspected'] -eq $true) {
        [void]$reasons.Add('DESKTOP_LOCKED')
    }

    if ((-not $ts['foreground_in_target_tree']) -or ($Sample['foreground_is_null'] -eq $true)) {
        [void]$reasons.Add('NOT_FOREGROUND')
    }
    if ($ts['any_occluder'] -eq $true) {
        [void]$reasons.Add('WINDOW_OCCLUDED')
    }
    if ($ts['any_dwm_cloaked'] -eq $true) {
        [void]$reasons.Add('WINDOW_CLOAKED')
    }
    if ($ts['any_iconic'] -eq $true) {
        [void]$reasons.Add('WINDOW_MINIMIZED')
    }
    if (($ts['any_zero_visible_hwnd'] -eq $true) -or ([int64]$ts['effectively_shown_hwnd_count'] -lt 1) -or ([int64]$ts['hwnd_count'] -lt 1)) {
        [void]$reasons.Add('NO_VISIBLE_WINDOW')
    }

    return [ordered]@{
        passed        = ($reasons.Count -eq 0)
        reasons       = [string[]]$reasons.ToArray()
        data_complete = $true
    }
}

function ConvertFrom-GuardedRunCodeOutput {
    param([string]$RawOutput)

    $info = [ordered]@{
        has_result_header    = $false
        result_header_count  = 0
        has_error_header     = $false
        result_kind          = 'empty'
        parse_ok             = $false
        parsed_object        = $null
        scalar_explicit_fail = $false
    }
    if ([string]::IsNullOrWhiteSpace($RawOutput)) {
        return $info
    }

    $firstLine, $body = $RawOutput -split '\r\n|\n|\r', 2
    if ($firstLine -cne '### Result') {
        $info.has_error_header = $firstLine -cmatch '^### Error(?:\b|$)'
        $info.result_kind = 'missing_result_header'
        return $info
    }

    $info.has_result_header = $true
    $info.result_header_count = 1

    # A section heading at the start of a line cannot occur inside valid JSON.
    # Use the first boundary only. Everything after it is CLI display text.
    $boundary = [regex]::Match([string]$body, '(?:\A|(?<=[\r\n]))### [^\r\n]*')
    $candidate = if ($boundary.Success) { $body.Substring(0, $boundary.Index) } else { [string]$body }
    if ($boundary.Success -and $boundary.Value -cmatch '^### Result[ \t]*$') {
        $info.result_header_count = 2
        $info.result_kind = 'ambiguous_result_headers'
        return $info
    }
    if ($boundary.Success -and $boundary.Value -cmatch '^### Error(?:\b|$)') {
        $info.has_error_header = $true
        $info.result_kind = 'error_header_after_result'
        return $info
    }
    if ([string]::IsNullOrWhiteSpace($candidate)) {
        $info.result_kind = 'empty_result_body'
        return $info
    }

    try {
        # ConvertFrom-Json accepts extensions such as comments and trailing commas.
        $jsonOptions = [System.Text.Json.JsonDocumentOptions]::new()
        $jsonOptions.MaxDepth = 1024
        $json = [System.Text.Json.JsonDocument]::Parse($candidate, $jsonOptions)
        try {
            if ($json.RootElement.ValueKind -eq [System.Text.Json.JsonValueKind]::Object) {
                $names = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
                foreach ($property in $json.RootElement.EnumerateObject()) {
                    if (-not $names.Add($property.Name)) {
                        $info.result_kind = 'ambiguous_json_properties'
                        return $info
                    }
                }
            }
        } finally {
            $json.Dispose()
        }
        $parsed = $candidate | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
    } catch {
        $info.result_kind = 'invalid_json_or_unquoted_text'
        $info.scalar_explicit_fail = $candidate.Trim() -in @('FAIL', 'FALSE', 'ERROR', 'INVALID')
        return $info
    }

    $info.parse_ok = $true
    if ($null -eq $parsed) {
        $info.result_kind = 'json_null'
    } elseif ($parsed -is [System.Collections.IDictionary]) {
        $info.result_kind = 'json_object'
        $info.parsed_object = $parsed
    } elseif (($parsed -is [System.Array]) -or ($parsed -is [System.Collections.IList])) {
        $info.result_kind = 'json_array'
    } else {
        $info.result_kind = 'json_scalar'
        if ($parsed -is [bool]) {
            $info.scalar_explicit_fail = -not $parsed
        } elseif ($parsed -is [string]) {
            $info.scalar_explicit_fail = $parsed.Trim() -in @('FAIL', 'FALSE', 'ERROR', 'INVALID')
        }
    }
    return $info
}

function New-GuardedNormalizedDriverResult {
    param(
        [string]$ClassifiedOutcome,
        [string]$ResultKind,
        [bool]$HasResultHeader,
        [int]$ResultHeaderCount,
        [bool]$HasErrorHeader,
        [bool]$OkPresent = $false,
        $OkValue = $null,
        [bool]$StatusPresent = $false,
        $StatusToken = $null
    )
    return [ordered]@{
        contract             = 'guarded_driver_outcome_v1'
        classified_outcome   = $ClassifiedOutcome
        result_kind          = $ResultKind
        has_result_header    = $HasResultHeader
        result_header_count  = $ResultHeaderCount
        has_error_header     = $HasErrorHeader
        ok_field_present     = $OkPresent
        ok_field_value       = $OkValue
        status_field_present = $StatusPresent
        status_token         = $StatusToken
    }
}

function New-GuardedAbortedDriverOutcome {
    param([string]$ClassifiedOutcome)

    return New-GuardedNormalizedDriverResult `
        -ClassifiedOutcome $ClassifiedOutcome `
        -ResultKind 'not_evaluated' `
        -HasResultHeader $false `
        -ResultHeaderCount 0 `
        -HasErrorHeader $false
}

function Write-GuardedNormalizedDriverLog {
    param(
        [string]$LogFilePath,
        [string]$RawOutput,
        [bool]$TimedOut,
        [bool]$Aborted,
        $ExitCode,
        [bool]$DriverOk,
        $DriverError,
        $DriverResult,
        [string]$Stage = 'run_code',
        [string]$Contract = 'guarded_driver_log_v1'
    )
    $rawStr = if ($null -eq $RawOutput) { '' } else { [string]$RawOutput }
    $rawBytes = [System.Text.UTF8Encoding]::new($false).GetBytes($rawStr)
    $rawSha256 = Get-BytesSha256Hex -Bytes $rawBytes
    $normStr = $rawStr -replace "`r`n", "`n"
    $rawLineCount = if ($rawStr.Length -eq 0) { 0 } else { (@($normStr -split "`n")).Count }
    $logObj = [ordered]@{
        contract          = $Contract
        stage             = $Stage
        timed_out         = $TimedOut
        aborted           = $Aborted
        exit_code         = $ExitCode
        raw_byte_length   = $rawBytes.Length
        raw_line_count    = $rawLineCount
        raw_output_sha256 = $rawSha256
        driver_ok         = $DriverOk
        driver_error      = $DriverError
        driver_result     = $DriverResult
    }
    $logJson = $logObj | ConvertTo-Json -Depth 8
    Write-Utf8NoBomSafe -FilePath $LogFilePath -Content $logJson
    $writtenSha = Get-BytesSha256Hex -Bytes ([System.IO.File]::ReadAllBytes($LogFilePath))
    return [ordered]@{
        log_sha256        = $writtenSha
        raw_output_sha256 = $rawSha256
    }
}

function Test-GuardedDriverOutcome {
    param(
        [int]$ExitCode,
        [string]$RawOutput
    )
    $parsedInfo = ConvertFrom-GuardedRunCodeOutput -RawOutput $RawOutput
    $obj = $parsedInfo.parsed_object

    $hasOk = $false
    $okTypeValid = $false
    $okVal = $null
    $hasStatus = $false
    $statusTypeValid = $false
    $statusToken = $null
    $hasNonNullErrorField = $false

    if ($null -ne $obj -and ($obj -is [System.Collections.IDictionary])) {
        if ($obj.Contains('ok')) {
            $hasOk = $true
            if ($obj['ok'] -is [bool]) {
                $okTypeValid = $true
                $okVal = [bool]$obj['ok']
            }
        }
        if ($obj.Contains('status')) {
            $hasStatus = $true
            if ($obj['status'] -is [string]) {
                $statusTypeValid = $true
                $stNorm = ([string]$obj['status']).Trim().ToUpperInvariant()
                $statusToken = switch -Exact ($stNorm) {
                    'PASS'    { 'PASS' }
                    'FAIL'    { 'FAIL' }
                    'ERROR'   { 'ERROR' }
                    'INVALID' { 'INVALID' }
                    default   { 'OTHER_STRING' }
                }
            } else {
                $statusToken = 'NON_STRING'
            }
        }
        if (($obj.Contains('error') -and $null -ne $obj['error']) -or ($obj.Contains('error_code') -and $null -ne $obj['error_code'])) {
            $hasNonNullErrorField = $true
        }
    }

    if ($ExitCode -ne 0) {
        return [ordered]@{
            driver_ok     = $false
            driver_error  = 'DRIVER_NONZERO_EXIT'
            driver_result = (New-GuardedNormalizedDriverResult -ClassifiedOutcome 'FAIL' -ResultKind $parsedInfo.result_kind -HasResultHeader $parsedInfo.has_result_header -ResultHeaderCount $parsedInfo.result_header_count -HasErrorHeader $parsedInfo.has_error_header -OkPresent $hasOk -OkValue $okVal -StatusPresent $hasStatus -StatusToken $statusToken)
        }
    }
    if ($parsedInfo.has_error_header) {
        return [ordered]@{
            driver_ok     = $false
            driver_error  = 'DRIVER_OUTPUT_ERROR_HEADER'
            driver_result = (New-GuardedNormalizedDriverResult -ClassifiedOutcome 'FAIL' -ResultKind $parsedInfo.result_kind -HasResultHeader $parsedInfo.has_result_header -ResultHeaderCount $parsedInfo.result_header_count -HasErrorHeader $true -OkPresent $hasOk -OkValue $okVal -StatusPresent $hasStatus -StatusToken $statusToken)
        }
    }
    if ((-not $parsedInfo.has_result_header) -or ($parsedInfo.result_header_count -ne 1) -or (-not $parsedInfo.parse_ok)) {
        $errCode = if ($parsedInfo.result_header_count -gt 1) {
            'DRIVER_RESULT_AMBIGUOUS'
        } elseif ($parsedInfo.scalar_explicit_fail) {
            'DRIVER_REPORTED_FAIL'
        } else {
            'DRIVER_RESULT_MISSING_OR_INVALID'
        }
        $cls = if ($parsedInfo.scalar_explicit_fail) { 'FAIL' } else { 'INVALID' }
        return [ordered]@{
            driver_ok     = $false
            driver_error  = $errCode
            driver_result = (New-GuardedNormalizedDriverResult -ClassifiedOutcome $cls -ResultKind $parsedInfo.result_kind -HasResultHeader $parsedInfo.has_result_header -ResultHeaderCount $parsedInfo.result_header_count -HasErrorHeader $false)
        }
    }
    if ($parsedInfo.result_kind -cne 'json_object') {
        $errCode = if ($parsedInfo.scalar_explicit_fail) { 'DRIVER_REPORTED_FAIL' } else { 'DRIVER_RESULT_NON_OBJECT' }
        $cls = if ($parsedInfo.scalar_explicit_fail) { 'FAIL' } else { 'INVALID' }
        return [ordered]@{
            driver_ok     = $false
            driver_error  = $errCode
            driver_result = (New-GuardedNormalizedDriverResult -ClassifiedOutcome $cls -ResultKind $parsedInfo.result_kind -HasResultHeader $true -ResultHeaderCount 1 -HasErrorHeader $false)
        }
    }
    if ((-not $hasOk) -and (-not $hasStatus)) {
        return [ordered]@{
            driver_ok     = $false
            driver_error  = 'DRIVER_RESULT_UNCLASSIFIED'
            driver_result = (New-GuardedNormalizedDriverResult -ClassifiedOutcome 'INVALID' -ResultKind 'json_object' -HasResultHeader $true -ResultHeaderCount 1 -HasErrorHeader $false)
        }
    }
    if ($hasOk -and ((-not $okTypeValid) -or ($okVal -ne $true))) {
        return [ordered]@{
            driver_ok     = $false
            driver_error  = 'DRIVER_REPORTED_FAIL'
            driver_result = (New-GuardedNormalizedDriverResult -ClassifiedOutcome 'FAIL' -ResultKind 'json_object' -HasResultHeader $true -ResultHeaderCount 1 -HasErrorHeader $false -OkPresent $true -OkValue $okVal -StatusPresent $hasStatus -StatusToken $statusToken)
        }
    }
    if ($hasStatus -and ((-not $statusTypeValid) -or ($statusToken -cne 'PASS'))) {
        return [ordered]@{
            driver_ok     = $false
            driver_error  = 'DRIVER_REPORTED_FAIL'
            driver_result = (New-GuardedNormalizedDriverResult -ClassifiedOutcome 'FAIL' -ResultKind 'json_object' -HasResultHeader $true -ResultHeaderCount 1 -HasErrorHeader $false -OkPresent $hasOk -OkValue $okVal -StatusPresent $true -StatusToken $statusToken)
        }
    }
    if ($hasNonNullErrorField) {
        return [ordered]@{
            driver_ok     = $false
            driver_error  = 'DRIVER_REPORTED_FAIL'
            driver_result = (New-GuardedNormalizedDriverResult -ClassifiedOutcome 'FAIL' -ResultKind 'json_object' -HasResultHeader $true -ResultHeaderCount 1 -HasErrorHeader $false -OkPresent $hasOk -OkValue $okVal -StatusPresent $hasStatus -StatusToken $statusToken)
        }
    }

    return [ordered]@{
        driver_ok     = $true
        driver_error  = $null
        driver_result = (New-GuardedNormalizedDriverResult -ClassifiedOutcome 'PASS' -ResultKind 'json_object' -HasResultHeader $true -ResultHeaderCount 1 -HasErrorHeader $false -OkPresent $hasOk -OkValue $okVal -StatusPresent $hasStatus -StatusToken $statusToken)
    }
}

function Invoke-GuardedRun {
    param(
        [string]$RepoRoot,
        [string]$DriverPath,
        [string]$Mode,
        [string]$Label,
        [string]$OutDir,
        [int]$SampleIntervalMs,
        [int]$MaxSamples,
        [int]$MaxWindows,
        [int]$OpenTimeoutSec,
        [int]$DriverTimeoutSec,
        [int]$CloseTimeoutSec,
        [int]$ObserverTimeoutMs,
        [int]$ProcessQueryTimeoutMs = 5000,
        [bool]$DryRun = $false,
        [scriptblock]$InjectedCliRunner = $null,
        [scriptblock]$InjectedStartRunCodeProcess = $null,
        [scriptblock]$InjectedProcessSnapshot = $null,
        [object]$InjectedSnapshotState = $null,
        [scriptblock]$InjectedObserverRunner = $null
    )

    if (-not (Test-GuardedLabel -Label $Label)) {
        Fail-Guard 'GUARD_INVALID_LABEL' '-Label must match [a-z0-9-]{1,40}'
    }
    $driverInfo = Resolve-GuardedDriverFile -RepoRoot $RepoRoot -DriverPath $DriverPath
    $modeSpec = Get-GuardedModeConfigSpec -Mode $Mode

    $fixedObserverRel = 'scripts/bh07_browser/firefox_native_window_observer.ps1'
    $resolvedObserverPath = Join-Path $RepoRoot ($fixedObserverRel.Replace('/', '\'))
    if (-not (Test-Path -LiteralPath $resolvedObserverPath -PathType Leaf)) {
        Fail-Guard 'GUARD_MISSING_OBSERVER' 'fixed observer script not found'
    }

    $invocationId = ([guid]::NewGuid().ToString('N')).Substring(0, 12)
    $outInfo = Test-OutDirSafeAndCreateUniqueRunDir -RepoRoot $RepoRoot -OutDir $OutDir -InvocationId $invocationId -DryRunOnly $DryRun
    $runSubDirFull = $outInfo.run_sub_dir_full
    $runSubDirRel = $outInfo.run_sub_dir_rel_forward

    $modeTag = if ($Mode -ceq 'pref_off') { 'poff' } else { 'prec' }
    $sessionName = "bh07-ffg-$invocationId-$modeTag"
    $runId = "run-$Label-$invocationId"
    $cfgRelForward = "$runSubDirRel/$runId-config.json"
    $receiptRelForward = "$runSubDirRel/guarded-receipt.json"
    $openLogRelForward = "$runSubDirRel/$runId-open.log"
    $driverLogRelForward = "$runSubDirRel/$runId-driver.log"
    $closeLogRelForward = "$runSubDirRel/$runId-close.log"

    $openArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'open', 'about:blank', '--browser=firefox', '--headed', "--config=$cfgRelForward")
    $runCodeArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'run-code', "--filename=$($driverInfo.rel_forward)")
    $closeArgv = @('npx.cmd', '--no-install', 'playwright-cli', "-s=$sessionName", 'close')

    if ($DryRun) {
        $dryPlan = [ordered]@{
            schema_version       = 1
            dry_run              = $true
            ok                   = $true
            error                = $null
            invocation_id        = $invocationId
            label                = $Label
            mode                 = $Mode
            declared_deviation   = $modeSpec.declared_deviation
            session              = $sessionName
            out_dir              = $outInfo.out_dir_rel_forward
            run_sub_dir          = $runSubDirRel
            receipt_path         = $receiptRelForward
            driver_path          = $driverInfo.rel_forward
            driver_sha256        = $driverInfo.sha256
            config               = $modeSpec.config_obj
            config_path          = $cfgRelForward
            config_sha256        = $modeSpec.config_sha256
            observer_path        = $fixedObserverRel
            open_argv            = $openArgv
            run_code_argv        = $runCodeArgv
            close_argv           = $closeArgv
            timeouts             = [ordered]@{
                sample_interval_ms       = $SampleIntervalMs
                max_samples              = $MaxSamples
                max_windows              = $MaxWindows
                open_timeout_sec         = $OpenTimeoutSec
                driver_timeout_sec       = $DriverTimeoutSec
                close_timeout_sec        = $CloseTimeoutSec
                observer_timeout_ms      = $ObserverTimeoutMs
                process_query_timeout_ms = $ProcessQueryTimeoutMs
            }
        }
        return [pscustomobject]@{
            ExitCode = 0
            Receipt  = $dryPlan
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

    $cfgFullPath = Join-Path $RepoRoot ($cfgRelForward.Replace('/', '\'))
    Write-Utf8NoBomSafe -FilePath $cfgFullPath -Content $modeSpec.config_json
    Assert-WrittenFileSha256 -FilePath $cfgFullPath -ExpectedSha256 $modeSpec.config_sha256
    if (-not (Test-StrictGuardedConfig -ConfigBytes ([System.IO.File]::ReadAllBytes($cfgFullPath)) -Mode $Mode)) {
        Fail-Guard 'GUARD_INVALID_CONFIG' 'written guarded config failed strict schema validation'
    }

    $openLogFullPath = Join-Path $RepoRoot ($openLogRelForward.Replace('/', '\'))
    $driverLogFullPath = Join-Path $RepoRoot ($driverLogRelForward.Replace('/', '\'))
    $closeLogFullPath = Join-Path $RepoRoot ($closeLogRelForward.Replace('/', '\'))
    $receiptFullPath = Join-Path $RepoRoot ($receiptRelForward.Replace('/', '\'))

    $expectedCacheRoot = Get-ExpectedPlaywrightCacheRoot
    $startedAtUtc = [DateTimeOffset]::UtcNow.ToString('o')
    $openExit = $null
    $runCodeExit = $null
    $closeExit = $null
    $caseError = $null
    $cleanupOk = $true
    $cleanupError = $null
    $sessionAttempted = $false
    $driverAttempted = $false
    $preconditionFailed = $false
    $preconditionCheck = $null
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
    $observerSchemaOk = $true
    $driverLogSha256 = $null
    $driverRawSha256 = $null
    $driverOk = $false
    $driverError = $null
    $driverResult = $null
    $runProcHandle = $null
    $cleanupTrack = @{
        CimTimeoutCount         = 0
        CimUnverifiedStopCount  = 0
        RunCodeKillAttempted    = $false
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
            throw "GUARDED_ABORT:$caseError"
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
        $openCmdArgs = $openArgv[1..($openArgv.Count - 1)]
        $openRes = if ($null -ne $InjectedCliRunner) {
            & $InjectedCliRunner 'open' $openCmdArgs $RepoRoot ($OpenTimeoutSec * 1000) $sessionName $trackLauncher
        } else {
            Invoke-BoundedProcess -ExePath $npxExe -ArgList $openCmdArgs -WorkDir $RepoRoot -TimeoutMs ($OpenTimeoutSec * 1000) -OnPoll $trackLauncher
        }
        $openExit = [int]$openRes.ExitCode
        $openStageOk = (($openExit -eq 0) -and (-not $openRes.TimedOut))
        $openErrTag = if ($openRes.TimedOut) { 'OPEN_TIMEOUT' } elseif ($openExit -ne 0) { 'OPEN_FAILED' } else { $null }
        $null = Write-GuardedNormalizedDriverLog -LogFilePath $openLogFullPath -RawOutput ([string]$openRes.Output) -TimedOut ([bool]$openRes.TimedOut) -Aborted $false -ExitCode $openExit -DriverOk $openStageOk -DriverError $openErrTag -DriverResult $null -Stage 'open' -Contract 'guarded_cli_stage_log_v1'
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
                    -SessionName $sessionName `
                    -RunConfigRelPath $cfgRelForward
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
                $afterOpenComplete = Test-GuardedCompleteObserverSample -Sample $afterOpenSample -ExpectedStage 'after_open'
                $preconditionCheck = Test-GuardedPreconditionSample -Sample $afterOpenSample

                if (-not $afterOpenComplete) {
                    if ($Mode -ceq 'precondition') {
                        $preconditionFailed = $true
                        $caseError = 'PRECONDITION_FAILED'
                    } else {
                        $observerSchemaOk = $false
                        $caseError = 'OBSERVER_SCHEMA_INVALID'
                    }
                } elseif ($Mode -ceq 'precondition' -and (-not $preconditionCheck.passed)) {
                    $preconditionFailed = $true
                    $caseError = 'PRECONDITION_FAILED'
                } else {
                    # Verify driver file was neither altered nor swapped to a reparse point before run-code
                    try {
                        $drvItemNow = Get-Item -LiteralPath $driverInfo.full_path -Force
                        if (($drvItemNow.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                            throw 'Driver became reparse point'
                        }
                        Assert-WrittenFileSha256 -FilePath $driverInfo.full_path -ExpectedSha256 $driverInfo.sha256
                    } catch {
                        $caseError = 'DRIVER_TAMPERED_MID_RUN'
                    }

                    if ($null -eq $caseError) {
                        $driverAttempted = $true
                        $runCodeCmdArgs = $runCodeArgv[1..($runCodeArgv.Count - 1)]
                        $driverDeadline = [datetime]::UtcNow.AddSeconds($DriverTimeoutSec)
                        $timedOut = $false
                        $driverRawOut = ''

                        if ($null -ne $InjectedStartRunCodeProcess -or $null -eq $InjectedCliRunner) {
                            $runProcHandle = if ($null -ne $InjectedStartRunCodeProcess) {
                                & $InjectedStartRunCodeProcess $runCodeCmdArgs $RepoRoot
                            } else {
                                Start-BoundedChildProcess -ExePath $npxExe -ArgList $runCodeCmdArgs -WorkDir $RepoRoot
                            }
                            $procObj = $runProcHandle.Process

                            while (-not $procObj.HasExited) {
                                $remMs = [int]([Math]::Max(0, ($driverDeadline - [datetime]::UtcNow).TotalMilliseconds))
                                if ($remMs -le 0) {
                                    $timedOut = $true
                                    break
                                }
                                $waitMs = [Math]::Min($SampleIntervalMs, $remMs)
                                [void]$procObj.WaitForExit($waitMs)
                                if ($procObj.HasExited) { break }

                                $remAfterWait = [int]([Math]::Max(0, ($driverDeadline - [datetime]::UtcNow).TotalMilliseconds))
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
                                if ($procObj.HasExited) { break }

                                $trackUpdate = Update-TrackedFirefoxPids `
                                    -TrackedPidMap $trackedPidMap `
                                    -CurrentProcesses $snapLoop.Processes `
                                    -OpenStartedUtc $openStartedUtc `
                                    -ExpectedCacheRoot $expectedCacheRoot `
                                    -BeforeProcesses $beforeProcs `
                                    -OwnedLauncherMap $ownedLauncherMap `
                                    -SessionName $sessionName `
                                    -RunConfigRelPath $cfgRelForward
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

                                $remBeforeObs = [int]([Math]::Max(0, ($driverDeadline - [datetime]::UtcNow).TotalMilliseconds))
                                if ($remBeforeObs -le 0) {
                                    $timedOut = $true
                                    break
                                }
                                if ($procObj.HasExited) { break }

                                if ($duringSamples.Count -lt $MaxSamples) {
                                    $obsBudget = [Math]::Min($ObserverTimeoutMs, $remBeforeObs)
                                    $obsStartedUtc = [datetime]::UtcNow
                                    $sample = & $runObs 'during_probe' $trackUpdate.active_pids $obsBudget
                                    $obsFinishedUtc = [datetime]::UtcNow

                                    $isPostExitOrBoundary = $false
                                    $cliExitUtc = $null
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
                                                excluded_reason       = 'FINISHED_AT_OR_AFTER_CLI_EXIT'
                                                started_utc           = $obsStartedUtc.ToString('o')
                                                finished_utc          = $obsFinishedUtc.ToString('o')
                                                cli_exit_utc          = if ($null -ne $cliExitUtc) { $cliExitUtc.ToString('o') } else { $null }
                                                started_before_exit   = if ($null -ne $cliExitUtc) { $obsStartedUtc -lt $cliExitUtc } else { $true }
                                                capture_time_verified = $false
                                                sample                = $sample
                                            })
                                        }
                                        break
                                    }

                                    [void]$duringSamples.Add($sample)
                                } else {
                                    $duringCapped = $true
                                }
                            }

                            if ((-not $timedOut) -and ($null -eq $caseError)) {
                                $deadlineExceeded = $false
                                if (-not $procObj.HasExited) {
                                    $deadlineExceeded = $true
                                } else {
                                    try {
                                        $finalCliExitUtc = $procObj.ExitTime.ToUniversalTime()
                                        if ($finalCliExitUtc -gt $driverDeadline) {
                                            $deadlineExceeded = $true
                                        }
                                    } catch {
                                        $deadlineExceeded = $true
                                    }
                                }
                                if ($deadlineExceeded) {
                                    $timedOut = $true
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
                                $driverRawOut = [string]$doneProc.Output
                                $abortedOutcome = if ($timedOut) { 'TIMEOUT' } else { 'ABORTED' }
                                $driverError = if ($timedOut) { 'DRIVER_TIMEOUT' } else { 'DRIVER_ABORTED' }
                                $driverResult = New-GuardedAbortedDriverOutcome -ClassifiedOutcome $abortedOutcome
                                $logWrite = Write-GuardedNormalizedDriverLog `
                                    -LogFilePath $driverLogFullPath `
                                    -RawOutput $driverRawOut `
                                    -TimedOut $timedOut `
                                    -Aborted (-not $timedOut) `
                                    -ExitCode $runCodeExit `
                                    -DriverOk $false `
                                    -DriverError $driverError `
                                    -DriverResult $driverResult
                                $driverLogSha256 = $logWrite.log_sha256
                                $driverRawSha256 = $logWrite.raw_output_sha256
                            } else {
                                $doneProc = Complete-BoundedChildProcess -Handle $runProcHandle -KillOnNotExited $false
                                $runProcHandle = $null
                                $runCodeExit = $doneProc.ExitCode
                                $driverRawOut = [string]$doneProc.Output
                            }
                        } else {
                            $cliRes = & $InjectedCliRunner 'run-code' $runCodeCmdArgs $RepoRoot ($DriverTimeoutSec * 1000) $sessionName $trackLauncher
                            $runCodeExit = [int]$cliRes.ExitCode
                            $driverRawOut = [string]$cliRes.Output
                            if ($cliRes.TimedOut) {
                                $timedOut = $true
                                $caseError = 'RUN_CODE_TIMEOUT'
                                $driverError = 'DRIVER_TIMEOUT'
                                $driverResult = New-GuardedAbortedDriverOutcome -ClassifiedOutcome 'TIMEOUT'
                                $logWrite = Write-GuardedNormalizedDriverLog `
                                    -LogFilePath $driverLogFullPath `
                                    -RawOutput $driverRawOut `
                                    -TimedOut $true `
                                    -Aborted $false `
                                    -ExitCode $runCodeExit `
                                    -DriverOk $false `
                                    -DriverError $driverError `
                                    -DriverResult $driverResult
                                $driverLogSha256 = $logWrite.log_sha256
                                $driverRawSha256 = $logWrite.raw_output_sha256
                            }
                        }

                        if ((-not $timedOut) -and ($null -eq $caseError)) {
                            $outcome = Test-GuardedDriverOutcome -ExitCode $runCodeExit -RawOutput $driverRawOut
                            $driverOk = [bool]$outcome.driver_ok
                            $driverError = $outcome.driver_error
                            $driverResult = $outcome.driver_result

                            $logWrite = Write-GuardedNormalizedDriverLog `
                                -LogFilePath $driverLogFullPath `
                                -RawOutput $driverRawOut `
                                -TimedOut $false `
                                -Aborted $false `
                                -ExitCode $runCodeExit `
                                -DriverOk $driverOk `
                                -DriverError $driverError `
                                -DriverResult $driverResult
                            $driverLogSha256 = $logWrite.log_sha256
                            $driverRawSha256 = $logWrite.raw_output_sha256

                            if ($pidReused) {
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
                                -SessionName $sessionName `
                                -RunConfigRelPath $cfgRelForward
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
                if ($null -eq $driverLogSha256) {
                    $leftoverRaw = [string]$leftoverDone.Output
                    if ($null -eq $driverResult) {
                        $driverError = 'DRIVER_ABORTED'
                        $driverResult = New-GuardedAbortedDriverOutcome -ClassifiedOutcome 'ABORTED'
                    }
                    $logWrite = Write-GuardedNormalizedDriverLog `
                        -LogFilePath $driverLogFullPath `
                        -RawOutput $leftoverRaw `
                        -TimedOut $false `
                        -Aborted $true `
                        -ExitCode $leftoverDone.ExitCode `
                        -DriverOk $false `
                        -DriverError $driverError `
                        -DriverResult $driverResult
                    $driverLogSha256 = $logWrite.log_sha256
                    $driverRawSha256 = $logWrite.raw_output_sha256
                }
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
                $closeCmdArgs = $closeArgv[1..($closeArgv.Count - 1)]
                $closeRes = if ($null -ne $InjectedCliRunner) {
                    & $InjectedCliRunner 'close' $closeCmdArgs $RepoRoot ($CloseTimeoutSec * 1000) $sessionName $null
                } else {
                    Invoke-BoundedProcess -ExePath $npxExe -ArgList $closeCmdArgs -WorkDir $RepoRoot -TimeoutMs ($CloseTimeoutSec * 1000)
                }
                $closeExit = [int]$closeRes.ExitCode
                $closeStageOk = (($closeExit -eq 0) -and (-not $closeRes.TimedOut) -and ([bool]$closeRes.CleanupOk))
                $closeErrTag = if ($closeRes.TimedOut) { 'CLOSE_TIMEOUT' } elseif ($closeExit -ne 0 -or (-not $closeRes.CleanupOk)) { 'CLOSE_NONZERO_EXIT' } else { $null }
                $null = Write-GuardedNormalizedDriverLog -LogFilePath $closeLogFullPath -RawOutput ([string]$closeRes.Output) -TimedOut ([bool]$closeRes.TimedOut) -Aborted $false -ExitCode $closeExit -DriverOk $closeStageOk -DriverError $closeErrTag -DriverResult $null -Stage 'close' -Contract 'guarded_cli_stage_log_v1'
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

    $invalidReasons = [System.Collections.Generic.List[string]]::new()
    $runInvalidOccluded = $false
    if (-not $preconditionFailed) {
        if (($null -ne $afterOpenSample) -and (-not (Test-GuardedCompleteObserverSample -Sample $afterOpenSample -ExpectedStage 'after_open'))) {
            $observerSchemaOk = $false
        }
        foreach ($ds in $duringSamples) {
            if (-not (Test-GuardedCompleteObserverSample -Sample $ds -ExpectedStage 'during_probe')) {
                $observerSchemaOk = $false
                break
            }
        }
        foreach ($bs in $boundarySamples) {
            if ($bs.capture_time_verified -ne $true) {
                $bSample = $bs.sample
                if (-not (Test-GuardedCompleteObserverSample -Sample $bSample -ExpectedStage 'during_probe')) {
                    $observerSchemaOk = $false
                    if ($null -eq $caseError) { $caseError = 'BOUNDARY_OBSERVER_DATA_INCOMPLETE' }
                    continue
                }
                if ($Mode -ceq 'precondition') {
                    $bts = $bSample['target_summary']
                    if ($bts['any_occluder'] -eq $true) { [void]$invalidReasons.Add('BOUNDARY_RUN_OCCLUDED') }
                    if ((-not $bts['foreground_in_target_tree']) -or ($bSample['foreground_is_null'] -eq $true)) { [void]$invalidReasons.Add('BOUNDARY_RUN_FOREGROUND_LOST') }
                    if ($bts['any_dwm_cloaked'] -eq $true) { [void]$invalidReasons.Add('BOUNDARY_RUN_CLOAKED') }
                    if ($bts['any_iconic'] -eq $true) { [void]$invalidReasons.Add('BOUNDARY_RUN_MINIMIZED') }
                    if (($bts['any_zero_visible_hwnd'] -eq $true) -or ([int64]$bts['effectively_shown_hwnd_count'] -lt 1) -or ([int64]$bts['hwnd_count'] -lt 1)) { [void]$invalidReasons.Add('BOUNDARY_RUN_NO_VISIBLE_WINDOW') }
                    if ($bSample['input_desktop_accessible'] -isnot [bool]) {
                        [void]$invalidReasons.Add('BOUNDARY_RUN_DESKTOP_LOCK_UNKNOWN')
                    } elseif ($bSample['input_desktop_accessible'] -ne $true -or ($bSample['screen_locked_suspected'] -eq $true)) {
                        [void]$invalidReasons.Add('BOUNDARY_RUN_DESKTOP_LOCKED')
                    }
                }
            }
        }
        if (($null -ne $afterProbeSample) -and (-not (Test-GuardedCompleteObserverSample -Sample $afterProbeSample -ExpectedStage 'after_probe'))) {
            $observerSchemaOk = $false
        }
    }

    if ($Mode -ceq 'precondition' -and (-not $preconditionFailed)) {
        if ($obsRollup.any_occluder_during_probe -eq $true) {
            [void]$invalidReasons.Add('DURING_RUN_OCCLUDED')
        }
        if ($obsRollup.any_foreground_false_during_probe -eq $true) {
            [void]$invalidReasons.Add('DURING_RUN_FOREGROUND_LOST')
        }
        if ($obsRollup.any_dwm_cloaked_during_probe -eq $true) {
            [void]$invalidReasons.Add('DURING_RUN_CLOAKED')
        }
        if ($obsRollup.any_iconic_during_probe -eq $true) {
            [void]$invalidReasons.Add('DURING_RUN_MINIMIZED')
        }
        if ($obsRollup.any_zero_visible_hwnd_during_probe -eq $true) {
            [void]$invalidReasons.Add('DURING_RUN_NO_VISIBLE_WINDOW')
        }
        $duringLockSeen = $false
        $duringLockUnknownSeen = $false
        $duringFgNullSeen = $false
        foreach ($ds in $duringSamples) {
            if ($null -eq $ds -or ($ds -isnot [System.Collections.IDictionary])) { continue }
            if ($ds['foreground_is_null'] -eq $true) {
                $duringFgNullSeen = $true
            }
            if ($ds['input_desktop_accessible'] -isnot [bool]) {
                $duringLockUnknownSeen = $true
            } elseif ($ds['input_desktop_accessible'] -ne $true -or ($ds['screen_locked_suspected'] -eq $true)) {
                $duringLockSeen = $true
            }
        }
        if ($duringFgNullSeen) { [void]$invalidReasons.Add('DURING_RUN_FOREGROUND_LOST') }
        if ($duringLockSeen) { [void]$invalidReasons.Add('DURING_RUN_DESKTOP_LOCKED') }
        if ($duringLockUnknownSeen) { [void]$invalidReasons.Add('DURING_RUN_DESKTOP_LOCK_UNKNOWN') }

        if ($invalidReasons.Count -gt 0) {
            $runInvalidOccluded = $true
        }
    }

    $closeConditionOk = if ($sessionAttempted) { ($closeExit -eq 0) -and $cleanupOk } else { $true }
    $duringRequiredOk = ($duringSamples.Count -ge 1) -and (-not $duringCapped)
    if ((-not $duringRequiredOk) -and ($null -eq $caseError) -and (-not $preconditionFailed)) {
        $caseError = if ($duringCapped) { 'DURING_RUN_SAMPLES_CAPPED' } else { 'MISSING_DURING_RUN_SAMPLES' }
    }
    if ((-not $observerSchemaOk) -and ($null -eq $caseError) -and (-not $preconditionFailed)) {
        $caseError = 'OBSERVER_SCHEMA_INVALID'
    }
    $collectionOk = (-not $preconditionFailed) -and
        ($null -eq $caseError) -and
        ($openExit -eq 0) -and
        $driverAttempted -and
        ($null -ne $runCodeExit) -and
        $closeConditionOk -and
        ($targetPids.Count -gt 0) -and
        (-not $pidAmbiguous) -and
        (-not $pidReused) -and
        (-not $pidsCapped) -and
        $duringRequiredOk -and
        $observerSchemaOk -and
        ($obsRollup.observer_error_count -eq 0) -and
        ($obsRollup.incomplete_sample_count -eq 0)

    $verdict = if ($preconditionFailed) {
        'PRECONDITION_FAILED'
    } elseif ($runInvalidOccluded) {
        'RUN_INVALID_OCCLUDED'
    } elseif (-not $collectionOk) {
        'ERROR'
    } elseif (-not $driverOk) {
        'FAIL'
    } else {
        'PASS'
    }

    $exitCode = switch ($verdict) {
        'PASS'                { 0 }
        'FAIL'                { 2 }
        'PRECONDITION_FAILED' { 3 }
        'RUN_INVALID_OCCLUDED' { 4 }
        default               { 1 }
    }

    $receiptObj = [ordered]@{
        schema_version       = 1
        dry_run              = $false
        invocation_id        = $invocationId
        label                = $Label
        mode                 = $Mode
        ok                   = ($verdict -ceq 'PASS')
        verdict              = $verdict
        exit_code            = $exitCode
        exit_code_convention = '0=PASS, 1=GUARD_OR_COLLECTION_ERROR, 2=DRIVER_FAILED, 3=PRECONDITION_FAILED, 4=RUN_INVALID_OCCLUDED'
        collection_ok        = $collectionOk
        run_invalid_occluded = $runInvalidOccluded
        invalid_reasons      = [string[]]$invalidReasons.ToArray()
        declared_deviation   = $modeSpec.declared_deviation
        session              = $sessionName
        started_at_utc       = $startedAtUtc
        finished_at_utc      = $finishedAtUtc
        out_dir              = $outInfo.out_dir_rel_forward
        run_sub_dir          = $runSubDirRel
        receipt_path         = $receiptRelForward
        driver_path          = $driverInfo.rel_forward
        driver_sha256        = $driverInfo.sha256
        config               = $modeSpec.config_obj
        config_path          = $cfgRelForward
        config_sha256        = $modeSpec.config_sha256
        open_argv            = $openArgv
        run_code_argv        = $runCodeArgv
        close_argv           = $closeArgv
        session_attempted    = $sessionAttempted
        driver_attempted     = $driverAttempted
        open_exit            = $openExit
        run_code_exit        = $runCodeExit
        close_exit           = $closeExit
        driver_ok            = $driverOk
        driver_error         = $driverError
        driver_result        = $driverResult
        driver_log_path        = if ($driverAttempted) { $driverLogRelForward } else { $null }
        driver_log_sha256      = $driverLogSha256
        driver_raw_output_sha256 = $driverRawSha256
        case_error             = $caseError
        cleanup_ok           = $cleanupOk
        cleanup_error        = $cleanupError
        cleanup_scope        = [ordered]@{
            cim_timeout_count                  = $cleanupTrack.CimTimeoutCount
            cim_timeout_unverified_stop_count  = $cleanupTrack.CimUnverifiedStopCount
            run_code_kill_attempted            = $cleanupTrack.RunCodeKillAttempted
            run_code_root_exit_verified        = $cleanupTrack.RunCodeRootExitVerified
            run_code_descendants_exit_verified = $false
        }
        pid_ambiguous        = $pidAmbiguous
        pid_reused_or_lost   = $pidReused
        pids_capped          = $pidsCapped
        target_root_pids     = [int[]]$targetRootPids
        target_firefox_pids  = [int[]]$targetPids
        precondition         = [ordered]@{
            enforced = ($Mode -ceq 'precondition')
            checked  = ($null -ne $preconditionCheck)
            passed   = if ($null -ne $preconditionCheck) { [bool]$preconditionCheck.passed } else { $false }
            reasons  = if ($null -ne $preconditionCheck) { [string[]]$preconditionCheck.reasons } else { @() }
        }
        observer_summary     = $obsRollup
        observer_samples     = [ordered]@{
            precondition                  = $afterOpenSample
            during_run_count              = $duringSamples.Count
            during_run_capped             = $duringCapped
            during_run                    = [object[]]$duringSamples.ToArray()
            after_run                     = $afterProbeSample
            boundary_or_post_exit_samples = [object[]]$boundarySamples.ToArray()
        }
        timeouts             = [ordered]@{
            sample_interval_ms       = $SampleIntervalMs
            max_samples              = $MaxSamples
            max_windows              = $MaxWindows
            open_timeout_sec         = $OpenTimeoutSec
            driver_timeout_sec       = $DriverTimeoutSec
            close_timeout_sec        = $CloseTimeoutSec
            observer_timeout_ms      = $ObserverTimeoutMs
            process_query_timeout_ms = $ProcessQueryTimeoutMs
        }
    }

    Write-Utf8NoBomSafe -FilePath $receiptFullPath -Content ($receiptObj | ConvertTo-Json -Depth 12)

    return [pscustomobject]@{
        ExitCode = $exitCode
        Receipt  = $receiptObj
    }
}

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))

try {
    if ($null -ne $UnexpectedArgs -and $UnexpectedArgs.Count -gt 0) {
        Fail-Guard 'GUARD_UNEXPECTED_ARGS' 'unexpected command-line arguments'
    }

    if ([string]::IsNullOrWhiteSpace($Mode)) {
        Fail-Guard 'GUARD_MISSING_MODE' '-Mode is required (precondition or pref_off)'
    }
    if ($Mode -cne 'precondition' -and $Mode -cne 'pref_off') {
        Fail-Guard 'GUARD_INVALID_MODE' '-Mode must be strictly precondition or pref_off'
    }

    if (-not (Test-GuardedLabel -Label $Label)) {
        Fail-Guard 'GUARD_INVALID_LABEL' '-Label must match [a-z0-9-]{1,40}'
    }

    [int]$sampleIntervalInt = 0
    if (-not [int]::TryParse($SampleIntervalMs, [ref]$sampleIntervalInt) -or $sampleIntervalInt -lt 200 -or $sampleIntervalInt -gt 5000) {
        Fail-Guard 'GUARD_INVALID_SAMPLE_INTERVAL' '-SampleIntervalMs must be 200..5000'
    }

    [int]$maxSamplesInt = 0
    if (-not [int]::TryParse($MaxSamples, [ref]$maxSamplesInt) -or $maxSamplesInt -lt 1 -or $maxSamplesInt -gt 1200) {
        Fail-Guard 'GUARD_INVALID_MAX_SAMPLES' '-MaxSamples must be 1..1200'
    }

    [int]$maxWindowsInt = 0
    if (-not [int]::TryParse($MaxWindows, [ref]$maxWindowsInt) -or $maxWindowsInt -lt 1 -or $maxWindowsInt -gt 64) {
        Fail-Guard 'GUARD_INVALID_MAX_WINDOWS' '-MaxWindows must be 1..64'
    }

    [int]$openTimeoutInt = 0
    if (-not [int]::TryParse($OpenTimeoutSeconds, [ref]$openTimeoutInt) -or $openTimeoutInt -lt 10 -or $openTimeoutInt -gt 300) {
        Fail-Guard 'GUARD_INVALID_OPEN_TIMEOUT' '-OpenTimeoutSeconds must be 10..300'
    }

    [int]$driverTimeoutInt = 0
    if (-not [int]::TryParse($DriverTimeoutSeconds, [ref]$driverTimeoutInt) -or $driverTimeoutInt -lt 10 -or $driverTimeoutInt -gt 600) {
        Fail-Guard 'GUARD_INVALID_DRIVER_TIMEOUT' '-DriverTimeoutSeconds must be 10..600'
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

    $runResult = Invoke-GuardedRun `
        -RepoRoot $repoRoot `
        -DriverPath $Driver `
        -Mode $Mode `
        -Label $Label `
        -OutDir $OutDir `
        -SampleIntervalMs $sampleIntervalInt `
        -MaxSamples $maxSamplesInt `
        -MaxWindows $maxWindowsInt `
        -OpenTimeoutSec $openTimeoutInt `
        -DriverTimeoutSec $driverTimeoutInt `
        -CloseTimeoutSec $closeTimeoutInt `
        -ObserverTimeoutMs $obsTimeoutInt `
        -ProcessQueryTimeoutMs $procQueryTimeoutInt `
        -DryRun ([bool]$DryRun)

    Write-Output ($runResult.Receipt | ConvertTo-Json -Depth 12)
    exit ([int]$runResult.ExitCode)
} catch {
    $failOut = [ordered]@{
        dry_run = [bool]$DryRun
        ok      = $false
        verdict = 'ERROR'
        error   = $script:GuardErrorCode
        message = $script:GuardErrorMsg
    }
    Write-Output ($failOut | ConvertTo-Json -Compress)
    exit 1
}
