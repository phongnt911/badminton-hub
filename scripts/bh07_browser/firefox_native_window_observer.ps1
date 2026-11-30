param(
    [string]$Stage = '',
    [string[]]$TargetPids = @(),
    [string]$SelfTestJson = '',
    [string]$MaxWindows = '32',
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$UnexpectedArgs = @()
)

$ErrorActionPreference = 'Stop'
$script:FailCode = 'OBSERVER_UNEXPECTED_ERROR'
$script:Win32LastError = $null

function Fail-Observer {
    param([string]$Code)
    $script:FailCode = $Code
    throw "OBSERVER_FAIL:$Code"
}

function Format-HwndHex {
    param([int64]$Value)
    return ('0x{0:X8}' -f $Value)
}

function Parse-HwndHexOrInt {
    param($RawValue)
    if ($null -eq $RawValue) {
        Fail-Observer 'SELF_TEST_INVALID_DATA'
    }
    if ($RawValue -is [int] -or $RawValue -is [int64]) {
        $num = [int64]$RawValue
        if ($num -le 0) {
            Fail-Observer 'SELF_TEST_INVALID_DATA'
        }
        return Format-HwndHex -Value $num
    }
    $s = [string]$RawValue
    if ($s -match '^0x([0-9A-Fa-f]{1,16})$') {
        $num = [Convert]::ToInt64($Matches[1], 16)
        if ($num -le 0) {
            Fail-Observer 'SELF_TEST_INVALID_DATA'
        }
        return Format-HwndHex -Value $num
    }
    Fail-Observer 'SELF_TEST_INVALID_DATA'
}

function Parse-IntStrict {
    param(
        $Value,
        [string]$ErrorCode
    )
    if ($Value -is [bool] -or $null -eq $Value) {
        Fail-Observer $ErrorCode
    }
    if ($Value -is [int] -or $Value -is [int64] -or $Value -is [long]) {
        return [int64]$Value
    }
    if ($Value -is [double] -or $Value -is [decimal]) {
        $d = [double]$Value
        if ([double]::IsNaN($d) -or [double]::IsInfinity($d) -or $d -ne [Math]::Truncate($d)) {
            Fail-Observer $ErrorCode
        }
        return [int64]$d
    }
    if ($Value -is [string]) {
        [int64]$parsed = 0
        if ([int64]::TryParse($Value.Trim(), [ref]$parsed)) {
            return $parsed
        }
    }
    Fail-Observer $ErrorCode
}

function Parse-RectDict {
    param(
        $RectObj,
        [string]$ErrorCode
    )
    if ($null -eq $RectObj) {
        return $null
    }
    if ($RectObj -isnot [System.Collections.IDictionary]) {
        Fail-Observer $ErrorCode
    }
    foreach ($k in @('left', 'top', 'right', 'bottom')) {
        if (-not $RectObj.Contains($k)) {
            Fail-Observer $ErrorCode
        }
    }
    $left = [int](Parse-IntStrict -Value $RectObj['left'] -ErrorCode $ErrorCode)
    $top = [int](Parse-IntStrict -Value $RectObj['top'] -ErrorCode $ErrorCode)
    $right = [int](Parse-IntStrict -Value $RectObj['right'] -ErrorCode $ErrorCode)
    $bottom = [int](Parse-IntStrict -Value $RectObj['bottom'] -ErrorCode $ErrorCode)
    return [ordered]@{
        left   = $left
        top    = $top
        right  = $right
        bottom = $bottom
        width  = [int64]$right - [int64]$left
        height = [int64]$bottom - [int64]$top
    }
}

function Get-RectIntersection {
    param($A, $B)
    if ($null -eq $A -or $null -eq $B) {
        return $null
    }
    $l = [Math]::Max([int64]$A.left, [int64]$B.left)
    $t = [Math]::Max([int64]$A.top, [int64]$B.top)
    $r = [Math]::Min([int64]$A.right, [int64]$B.right)
    $b = [Math]::Min([int64]$A.bottom, [int64]$B.bottom)
    if ($r -le $l -or $b -le $t) {
        return $null
    }
    $w = $r - $l
    $h = $b - $t
    return [ordered]@{
        left   = [int]$l
        top    = [int]$t
        right  = [int]$r
        bottom = [int]$b
        width  = $w
        height = $h
        area   = $w * $h
    }
}

function Get-RectUnionArea {
    param([object[]]$Rects)
    if ($null -eq $Rects -or $Rects.Count -eq 0) {
        return [int64]0
    }
    $xs = [System.Collections.Generic.SortedSet[int64]]::new()
    $ys = [System.Collections.Generic.SortedSet[int64]]::new()
    foreach ($rect in $Rects) {
        [void]$xs.Add([int64]$rect.left)
        [void]$xs.Add([int64]$rect.right)
        [void]$ys.Add([int64]$rect.top)
        [void]$ys.Add([int64]$rect.bottom)
    }
    $xArr = [int64[]]::new($xs.Count)
    $xs.CopyTo($xArr)
    $yArr = [int64[]]::new($ys.Count)
    $ys.CopyTo($yArr)

    [int64]$unionArea = 0
    for ($i = 0; $i -lt ($xArr.Length - 1); $i++) {
        $x0 = $xArr[$i]
        $x1 = $xArr[$i + 1]
        $dx = $x1 - $x0
        if ($dx -le 0) { continue }
        for ($j = 0; $j -lt ($yArr.Length - 1); $j++) {
            $y0 = $yArr[$j]
            $y1 = $yArr[$j + 1]
            $dy = $y1 - $y0
            if ($dy -le 0) { continue }
            $covered = $false
            foreach ($rect in $Rects) {
                if ($rect.left -le $x0 -and $rect.right -ge $x1 -and $rect.top -le $y0 -and $rect.bottom -ge $y1) {
                    $covered = $true
                    break
                }
            }
            if ($covered) {
                $unionArea += ($dx * $dy)
            }
        }
    }
    return $unionArea
}

function Build-MonitorIntersection {
    param($WindowRect, $MonitorRect, $WorkRect)
    if ($null -eq $WindowRect -or $null -eq $MonitorRect) {
        return [ordered]@{
            has_monitor              = $false
            intersects               = $false
            monitor_rect             = $null
            work_rect                = $null
            intersection_rect        = $null
            intersection_area        = [int64]0
            intersection_ratio       = 0.0
            work_intersection_area   = [int64]0
            work_intersection_ratio  = 0.0
        }
    }
    $winArea = if ($WindowRect.width -gt 0 -and $WindowRect.height -gt 0) {
        [int64]$WindowRect.width * [int64]$WindowRect.height
    } else {
        [int64]0
    }
    $monInter = if ($winArea -gt 0) { Get-RectIntersection -A $WindowRect -B $MonitorRect } else { $null }
    $workInter = if ($winArea -gt 0 -and $null -ne $WorkRect) { Get-RectIntersection -A $WindowRect -B $WorkRect } else { $null }
    $monArea = if ($null -ne $monInter) { [int64]$monInter.area } else { [int64]0 }
    $workArea = if ($null -ne $workInter) { [int64]$workInter.area } else { [int64]0 }
    $monRatio = if ($winArea -gt 0) { [Math]::Round(($monArea / [double]$winArea), 4) } else { 0.0 }
    $workRatio = if ($winArea -gt 0) { [Math]::Round(($workArea / [double]$winArea), 4) } else { 0.0 }

    return [ordered]@{
        has_monitor              = $true
        intersects               = ($monArea -gt 0)
        monitor_rect             = [ordered]@{
            left   = [int]$MonitorRect.left
            top    = [int]$MonitorRect.top
            right  = [int]$MonitorRect.right
            bottom = [int]$MonitorRect.bottom
        }
        work_rect                = if ($null -ne $WorkRect) {
            [ordered]@{
                left   = [int]$WorkRect.left
                top    = [int]$WorkRect.top
                right  = [int]$WorkRect.right
                bottom = [int]$WorkRect.bottom
            }
        } else { $null }
        intersection_rect        = if ($null -ne $monInter) {
            [ordered]@{
                left   = [int]$monInter.left
                top    = [int]$monInter.top
                right  = [int]$monInter.right
                bottom = [int]$monInter.bottom
            }
        } else { $null }
        intersection_area        = $monArea
        intersection_ratio       = $monRatio
        work_intersection_area   = $workArea
        work_intersection_ratio  = $workRatio
    }
}

function Build-ObserverOutput {
    param(
        [string]$StageName,
        [bool]$IsSelfTest,
        [string]$ZOrderSource,
        [int]$TargetPidCount,
        $InputDesktopAccessible,
        [string]$InputDesktopStatus,
        [int]$MonitorCount,
        [bool]$ForegroundIsNull,
        [bool]$ForegroundInTargetTree,
        [bool]$EnumCapped,
        [bool]$SnapshotStable,
        [int]$CallbackExceptions,
        [int]$PidReadErrors,
        [int]$NonTargetDwmErrors,
        [int]$NonTargetRectErrors,
        [int]$TargetDwmErrors,
        [int]$TargetRectErrors,
        [object[]]$NormalizedWindows,
        [int]$MaxWindowsLimit
    )

    $orderedNormalized = @($NormalizedWindows | Sort-Object -Property @{ Expression = { [int]$_.z_order_index } })
    $aboveOccluders = [System.Collections.Generic.List[object]]::new()
    $targetRecords = [System.Collections.Generic.List[object]]::new()

    foreach ($w in $orderedNormalized) {
        if (-not $w.is_target) {
            if ($w.visible -and (-not $w.iconic) -and $w.dwm_attr_ok -and (-not $w.dwm_cloaked) -and $null -ne $w.rect -and $w.rect.width -gt 0 -and $w.rect.height -gt 0) {
                [void]$aboveOccluders.Add($w.rect)
            }
            continue
        }

        $wsVisible = [bool]$w.visible
        $isIconic = [bool]$w.iconic
        $isCloaked = [bool]$w.dwm_cloaked
        $effectivelyShown = $wsVisible -and (-not $isIconic) -and $w.dwm_attr_ok -and (-not $isCloaked)

        $occCount = 0
        [int64]$occSumArea = 0
        [int64]$occUnionArea = 0
        $occCoverage = 0.0
        $occUnionCapped = $false

        $winArea = if ($null -ne $w.rect -and $w.rect.width -gt 0 -and $w.rect.height -gt 0) {
            [int64]$w.rect.width * [int64]$w.rect.height
        } else {
            [int64]0
        }

        if ($effectivelyShown -and $winArea -gt 0 -and $aboveOccluders.Count -gt 0) {
            $clippedRects = [System.Collections.Generic.List[object]]::new()
            foreach ($occRect in $aboveOccluders) {
                $inter = Get-RectIntersection -A $w.rect -B $occRect
                if ($null -ne $inter) {
                    $occCount++
                    $occSumArea += [int64]$inter.area
                    if ($clippedRects.Count -lt 128) {
                        [void]$clippedRects.Add($inter)
                    } else {
                        $occUnionCapped = $true
                    }
                }
            }
            if ($clippedRects.Count -gt 0) {
                $occUnionArea = Get-RectUnionArea -Rects $clippedRects.ToArray()
                $occCoverage = [Math]::Round(($occUnionArea / [double]$winArea), 4)
            }
        }

        $monIntersection = Build-MonitorIntersection -WindowRect $w.rect -MonitorRect $w.monitor_rect -WorkRect $w.work_rect

        $rec = [ordered]@{
            hwnd                              = $w.hwnd
            pid                               = [int]$w.pid
            z_order_index                     = [int]$w.z_order_index
            visible                           = $wsVisible
            ws_visible                        = $wsVisible
            effectively_shown                 = $effectivelyShown
            iconic                            = $isIconic
            zoomed                            = [bool]$w.zoomed
            dwm_cloaked                       = $isCloaked
            dwm_cloaked_flags                 = [int]$w.dwm_cloaked_flags
            dwm_attr_ok                       = [bool]$w.dwm_attr_ok
            is_foreground                     = [bool]$w.is_foreground
            rect                              = $w.rect
            monitor_intersection              = $monIntersection
            occluding_window_count            = $occCount
            occluding_total_intersecting_area = $occSumArea
            occluding_union_area              = $occUnionArea
            occluding_coverage_ratio          = $occCoverage
            occluder_union_capped             = $occUnionCapped
        }
        [void]$targetRecords.Add($rec)
    }

    $totalTargetCount = $targetRecords.Count
    $wsVisibleCount = @($targetRecords | Where-Object { $_.ws_visible }).Count
    $effectivelyShownCount = @($targetRecords | Where-Object { $_.effectively_shown }).Count
    $anyForeground = $ForegroundInTargetTree -or (@($targetRecords | Where-Object { $_.is_foreground }).Count -gt 0)
    $anyTargetOccluded = @($targetRecords | Where-Object { [int]$_.occluding_window_count -gt 0 }).Count -gt 0
    $anyTargetCloaked = @($targetRecords | Where-Object { $_.dwm_cloaked -eq $true }).Count -gt 0
    $anyTargetIconic = @($targetRecords | Where-Object { $_.iconic -eq $true }).Count -gt 0

    $targetSummary = [ordered]@{
        scope                        = 'all_target_windows_before_truncation'
        hwnd_count                   = $totalTargetCount
        ws_visible_hwnd_count        = $wsVisibleCount
        effectively_shown_hwnd_count = $effectivelyShownCount
        foreground_in_target_tree    = $anyForeground
        any_occluder                 = $anyTargetOccluded
        any_dwm_cloaked              = $anyTargetCloaked
        any_iconic                   = $anyTargetIconic
        any_zero_visible_hwnd        = ($effectivelyShownCount -eq 0)
    }

    $orderedTargets = @(
        $targetRecords | Sort-Object -Property `
            @{ Expression = { if ($_.is_foreground) { 0 } else { 1 } } }, `
            @{ Expression = { if ($_.effectively_shown) { 0 } else { 1 } } }, `
            @{ Expression = { if ($_.ws_visible) { 0 } else { 1 } } }, `
            @{ Expression = { $_.z_order_index } }
    )

    $truncated = $orderedTargets.Count -gt $MaxWindowsLimit
    $boundedList = [System.Collections.Generic.List[object]]::new()
    foreach ($t in $orderedTargets) {
        if ($boundedList.Count -ge $MaxWindowsLimit) { break }
        [void]$boundedList.Add($t)
    }
    $bounded = $boundedList.ToArray()

    $incompleteReasons = [System.Collections.Generic.List[string]]::new()
    if ($EnumCapped) { [void]$incompleteReasons.Add('ENUM_CAPPED') }
    if ($PidReadErrors -gt 0) { [void]$incompleteReasons.Add('PID_READ_ERROR') }
    if ($CallbackExceptions -gt 0) { [void]$incompleteReasons.Add('CALLBACK_EXCEPTION') }
    if ($NonTargetDwmErrors -gt 0 -or $TargetDwmErrors -gt 0) { [void]$incompleteReasons.Add('DWM_ATTR_ERROR') }
    if ($NonTargetRectErrors -gt 0 -or $TargetRectErrors -gt 0) { [void]$incompleteReasons.Add('RECT_READ_ERROR') }
    if (-not $SnapshotStable) { [void]$incompleteReasons.Add('SNAPSHOT_Z_ORDER_CHANGED') }

    $dataComplete = ($incompleteReasons.Count -eq 0)
    $overallOk = $dataComplete
    $errorCode = if ($overallOk) {
        $null
    } elseif ($EnumCapped) {
        'ENUM_CAPPED'
    } else {
        'INCOMPLETE_WIN32_SNAPSHOT'
    }

    $lockSuspected = if ($null -eq $InputDesktopAccessible) { $null } else { (-not [bool]$InputDesktopAccessible) }

    return [ordered]@{
        ok                                   = $overallOk
        error                                = $errorCode
        data_complete                        = $dataComplete
        incomplete_reasons                   = [string[]]$incompleteReasons.ToArray()
        snapshot_stable                      = $SnapshotStable
        stage                                = $StageName
        timestamp_utc                        = [DateTimeOffset]::UtcNow.ToString('o')
        self_test                            = $IsSelfTest
        z_order_source                       = $ZOrderSource
        occlusion_geometry_mode              = 'window_rect_bounding_box'
        enum_windows_desktop_match_verified  = $false
        target_pid_count                     = $TargetPidCount
        input_desktop_accessible             = $InputDesktopAccessible
        input_desktop_status                 = $InputDesktopStatus
        screen_locked_suspected              = $lockSuspected
        monitor_count                        = $MonitorCount
        foreground_is_null                   = $ForegroundIsNull
        foreground_in_target_tree            = $anyForeground
        hwnd_count                           = $totalTargetCount
        visible_hwnd_count                   = $effectivelyShownCount
        ws_visible_hwnd_count                = $wsVisibleCount
        effectively_shown_hwnd_count         = $effectivelyShownCount
        windows_returned                     = $bounded.Count
        windows_truncated                    = $truncated
        enum_capped                          = $EnumCapped
        callback_exceptions                  = $CallbackExceptions
        pid_read_errors                      = $PidReadErrors
        non_target_dwm_errors                = $NonTargetDwmErrors
        non_target_rect_errors               = $NonTargetRectErrors
        target_dwm_errors                    = $TargetDwmErrors
        target_rect_errors                   = $TargetRectErrors
        target_summary                       = $targetSummary
        windows                              = $bounded
    }
}

function Get-SelfTestNormalizedInput {
    param(
        [string]$JsonPath,
        [int[]]$CliTargetPids
    )
    if ([string]::IsNullOrWhiteSpace($JsonPath)) {
        Fail-Observer 'SELF_TEST_NOT_FOUND'
    }
    if (-not (Test-Path -LiteralPath $JsonPath -PathType Leaf)) {
        Fail-Observer 'SELF_TEST_NOT_FOUND'
    }
    $item = Get-Item -LiteralPath $JsonPath -Force
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
        Fail-Observer 'SELF_TEST_READ_FAILED'
    }

    $rawText = $null
    try {
        $rawText = [System.IO.File]::ReadAllText($item.FullName, [System.Text.UTF8Encoding]::new($false, $true))
    } catch {
        Fail-Observer 'SELF_TEST_READ_FAILED'
    }

    $data = $null
    try {
        $data = $rawText | ConvertFrom-Json -AsHashtable
    } catch {
        Fail-Observer 'SELF_TEST_INVALID_JSON'
    }
    if ($data -isnot [System.Collections.IDictionary]) {
        Fail-Observer 'SELF_TEST_INVALID_DATA'
    }

    $effectivePids = $CliTargetPids
    if ($null -eq $effectivePids -or $effectivePids.Count -eq 0) {
        if (-not $data.Contains('target_pids') -or $null -eq $data['target_pids']) {
            Fail-Observer 'INVALID_TARGET_PIDS'
        }
        $rawPids = @($data['target_pids'])
        if ($rawPids.Count -eq 0 -or $rawPids.Count -gt 128) {
            Fail-Observer 'INVALID_TARGET_PIDS'
        }
        $list = [System.Collections.Generic.List[int]]::new()
        foreach ($rp in $rawPids) {
            $pv = Parse-IntStrict -Value $rp -ErrorCode 'INVALID_TARGET_PIDS'
            if ($pv -le 0 -or $pv -gt [int]::MaxValue) {
                Fail-Observer 'INVALID_TARGET_PIDS'
            }
            [void]$list.Add([int]$pv)
        }
        $effectivePids = $list.ToArray()
    }
    $targetSet = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($p in $effectivePids) { [void]$targetSet.Add($p) }

    if (-not $data.Contains('input_desktop_accessible')) {
        Fail-Observer 'SELF_TEST_INVALID_DATA'
    }
    $desktopAccessible = $data['input_desktop_accessible']
    if ($null -ne $desktopAccessible -and ($desktopAccessible -isnot [bool])) {
        Fail-Observer 'SELF_TEST_INVALID_DATA'
    }
    $desktopStatus = if ($null -eq $desktopAccessible) {
        'unknown'
    } elseif ([bool]$desktopAccessible) {
        'accessible'
    } else {
        'inaccessible_or_locked'
    }

    if (-not $data.Contains('monitor_count')) {
        Fail-Observer 'SELF_TEST_INVALID_DATA'
    }
    $monCount64 = Parse-IntStrict -Value $data['monitor_count'] -ErrorCode 'SELF_TEST_INVALID_DATA'
    if ($monCount64 -lt 0 -or $monCount64 -gt 64) {
        Fail-Observer 'SELF_TEST_INVALID_DATA'
    }
    $monCount = [int]$monCount64

    $fgHwndHex = $null
    if ($data.Contains('foreground_hwnd') -and $null -ne $data['foreground_hwnd']) {
        $fgHwndHex = Parse-HwndHexOrInt -RawValue $data['foreground_hwnd']
    }

    $snapshotStable = if ($data.Contains('snapshot_stable')) {
        if ($data['snapshot_stable'] -isnot [bool]) { Fail-Observer 'SELF_TEST_INVALID_DATA' }
        [bool]$data['snapshot_stable']
    } else {
        $true
    }
    $pidReadErrors = if ($data.Contains('pid_read_errors')) {
        $v = Parse-IntStrict -Value $data['pid_read_errors'] -ErrorCode 'SELF_TEST_INVALID_DATA'
        if ($v -lt 0) { Fail-Observer 'SELF_TEST_INVALID_DATA' }
        [int]$v
    } else { 0 }
    $callbackExceptions = if ($data.Contains('callback_exceptions')) {
        $v = Parse-IntStrict -Value $data['callback_exceptions'] -ErrorCode 'SELF_TEST_INVALID_DATA'
        if ($v -lt 0) { Fail-Observer 'SELF_TEST_INVALID_DATA' }
        [int]$v
    } else { 0 }

    $monitorsById = @{}
    $monitorsList = [System.Collections.Generic.List[object]]::new()
    if ($data.Contains('monitors') -and $null -ne $data['monitors']) {
        if ($data['monitors'] -isnot [System.Collections.IEnumerable] -or $data['monitors'] -is [string]) {
            Fail-Observer 'SELF_TEST_INVALID_DATA'
        }
        foreach ($m in @($data['monitors'])) {
            if ($m -isnot [System.Collections.IDictionary] -or (-not $m.Contains('monitor_rect'))) {
                Fail-Observer 'SELF_TEST_INVALID_DATA'
            }
            $mRect = Parse-RectDict -RectObj $m['monitor_rect'] -ErrorCode 'SELF_TEST_INVALID_DATA'
            $wRect = if ($m.Contains('work_rect') -and $null -ne $m['work_rect']) {
                Parse-RectDict -RectObj $m['work_rect'] -ErrorCode 'SELF_TEST_INVALID_DATA'
            } else {
                $mRect
            }
            $monObj = [pscustomobject]@{
                monitor_rect = $mRect
                work_rect    = $wRect
            }
            [void]$monitorsList.Add($monObj)
            if ($m.Contains('id') -and $m['id'] -is [string] -and (-not [string]::IsNullOrWhiteSpace($m['id']))) {
                $monitorsById[$m['id']] = $monObj
            }
        }
    }

    if (-not $data.Contains('windows') -or $null -eq $data['windows'] -or ($data['windows'] -is [string]) -or ($data['windows'] -isnot [System.Collections.IEnumerable])) {
        Fail-Observer 'SELF_TEST_INVALID_DATA'
    }
    $rawWindows = @($data['windows'])
    $enumCapped = $rawWindows.Count -gt 4096
    if ($data.Contains('enum_capped')) {
        if ($data['enum_capped'] -isnot [bool]) { Fail-Observer 'SELF_TEST_INVALID_DATA' }
        $enumCapped = $enumCapped -or [bool]$data['enum_capped']
    }
    $limit = [Math]::Min($rawWindows.Count, 4096)
    $normalized = [System.Collections.Generic.List[object]]::new()
    $fgInTargetTree = $false
    $seenZ = [System.Collections.Generic.HashSet[int]]::new()
    $nonTargetDwmErrors = 0
    $nonTargetRectErrors = 0
    $targetDwmErrors = 0
    $targetRectErrors = 0

    for ($idx = 0; $idx -lt $limit; $idx++) {
        $w = $rawWindows[$idx]
        if ($w -isnot [System.Collections.IDictionary]) {
            Fail-Observer 'SELF_TEST_INVALID_DATA'
        }
        foreach ($reqKey in @('hwnd', 'pid', 'visible', 'iconic', 'zoomed', 'dwm_cloaked')) {
            if (-not $w.Contains($reqKey)) {
                Fail-Observer 'SELF_TEST_INVALID_DATA'
            }
        }
        $hwndHex = Parse-HwndHexOrInt -RawValue $w['hwnd']
        $pid64 = Parse-IntStrict -Value $w['pid'] -ErrorCode 'SELF_TEST_INVALID_DATA'
        if ($pid64 -lt 0 -or $pid64 -gt [int]::MaxValue) {
            Fail-Observer 'SELF_TEST_INVALID_DATA'
        }
        if ($pid64 -eq 0) {
            $pidReadErrors++
            continue
        }
        $winPid = [int]$pid64

        $zIndex = if ($w.Contains('z_order_index') -and $null -ne $w['z_order_index']) {
            $z64 = Parse-IntStrict -Value $w['z_order_index'] -ErrorCode 'SELF_TEST_INVALID_DATA'
            if ($z64 -lt 0 -or $z64 -gt 1000000) { Fail-Observer 'SELF_TEST_INVALID_DATA' }
            [int]$z64
        } else {
            $idx
        }
        if (-not $seenZ.Add($zIndex)) {
            Fail-Observer 'SELF_TEST_INVALID_DATA'
        }

        foreach ($boolKey in @('visible', 'iconic', 'zoomed', 'dwm_cloaked')) {
            if ($w[$boolKey] -isnot [bool]) {
                Fail-Observer 'SELF_TEST_INVALID_DATA'
            }
        }
        $dwmAttrOk = if ($w.Contains('dwm_attr_ok')) {
            if ($w['dwm_attr_ok'] -isnot [bool]) { Fail-Observer 'SELF_TEST_INVALID_DATA' }
            [bool]$w['dwm_attr_ok']
        } else {
            $true
        }
        $rect = if ($w.Contains('rect')) {
            Parse-RectDict -RectObj $w['rect'] -ErrorCode 'SELF_TEST_INVALID_DATA'
        } else {
            $null
        }
        $isTarget = $targetSet.Contains($winPid)
        $isFg = ($null -ne $fgHwndHex) -and ($hwndHex -ceq $fgHwndHex)
        if ($isTarget -and $isFg) {
            $fgInTargetTree = $true
        }

        if (-not $isTarget) {
            if ([bool]$w['visible'] -and (-not [bool]$w['iconic'])) {
                if (-not $dwmAttrOk) {
                    $nonTargetDwmErrors++
                    continue
                }
                if ($null -eq $rect) {
                    $nonTargetRectErrors++
                    continue
                }
            }
            # Never carry PID, HWND, title, process name, or path for non-target processes.
            [void]$normalized.Add([pscustomobject]@{
                is_target     = $false
                z_order_index = $zIndex
                visible       = [bool]$w['visible']
                iconic        = [bool]$w['iconic']
                dwm_attr_ok   = $dwmAttrOk
                dwm_cloaked   = [bool]$w['dwm_cloaked']
                rect          = $rect
            })
            continue
        }

        if (-not $dwmAttrOk) { $targetDwmErrors++ }
        if ($null -eq $rect) { $targetRectErrors++ }

        $matchedMon = $null
        if ($w.Contains('monitor_id') -and $w['monitor_id'] -is [string] -and $monitorsById.ContainsKey($w['monitor_id'])) {
            $candidate = $monitorsById[$w['monitor_id']]
            if ($null -ne $rect -and $null -ne (Get-RectIntersection -A $rect -B $candidate.monitor_rect)) {
                $matchedMon = $candidate
            }
        } elseif ($null -ne $rect -and $monitorsList.Count -gt 0) {
            [int64]$bestArea = 0
            foreach ($monCandidate in $monitorsList) {
                $inter = Get-RectIntersection -A $rect -B $monCandidate.monitor_rect
                if ($null -ne $inter -and $inter.area -gt $bestArea) {
                    $bestArea = $inter.area
                    $matchedMon = $monCandidate
                }
            }
        }

        $cloakedFlags = if ($w.Contains('dwm_cloaked_flags') -and $null -ne $w['dwm_cloaked_flags']) {
            [int](Parse-IntStrict -Value $w['dwm_cloaked_flags'] -ErrorCode 'SELF_TEST_INVALID_DATA')
        } elseif ($dwmAttrOk -and [bool]$w['dwm_cloaked']) {
            1
        } else {
            0
        }

        [void]$normalized.Add([pscustomobject]@{
            is_target         = $true
            hwnd              = $hwndHex
            pid               = $winPid
            z_order_index     = $zIndex
            visible           = [bool]$w['visible']
            iconic            = [bool]$w['iconic']
            zoomed            = [bool]$w['zoomed']
            dwm_cloaked       = ($dwmAttrOk -and [bool]$w['dwm_cloaked'])
            dwm_cloaked_flags = $cloakedFlags
            dwm_attr_ok       = $dwmAttrOk
            is_foreground     = $isFg
            rect              = $rect
            monitor_rect      = if ($null -ne $matchedMon) { $matchedMon.monitor_rect } else { $null }
            work_rect         = if ($null -ne $matchedMon) { $matchedMon.work_rect } else { $null }
        })
    }

    return [pscustomobject]@{
        z_order_source            = 'self_test_injected'
        target_pid_count          = $targetSet.Count
        input_desktop_accessible  = $desktopAccessible
        input_desktop_status      = $desktopStatus
        monitor_count             = $monCount
        foreground_is_null        = ($null -eq $fgHwndHex)
        foreground_in_target_tree = $fgInTargetTree
        enum_capped               = $enumCapped
        snapshot_stable           = $snapshotStable
        callback_exceptions       = $callbackExceptions
        pid_read_errors           = $pidReadErrors
        non_target_dwm_errors     = $nonTargetDwmErrors
        non_target_rect_errors    = $nonTargetRectErrors
        target_dwm_errors         = $targetDwmErrors
        target_rect_errors        = $targetRectErrors
        windows                   = $normalized.ToArray()
    }
}

function Initialize-Win32ObserverType {
    if (-not ('Bh07NativeObserver.Win32V3' -as [type])) {
        $csharp = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

namespace Bh07NativeObserver {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct MONITORINFO {
        public int cbSize;
        public RECT rcMonitor;
        public RECT rcWork;
        public uint dwFlags;
    }

    public struct WindowGeomEntry {
        public long Hwnd;
        public int ZOrder;
        public bool Visible;
        public bool Iconic;
        public bool HasRect;
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    public sealed class WindowRecord {
        public bool IsTarget;
        public long HwndValue;
        public int Pid;
        public int ZOrderIndex;
        public bool Visible;
        public bool Iconic;
        public bool Zoomed;
        public bool DwmCloaked;
        public int DwmCloakedFlags;
        public bool DwmAttrOk;
        public bool IsForeground;
        public bool HasRect;
        public RECT Rect;
        public bool HasMonitor;
        public RECT MonitorRect;
        public RECT WorkRect;
    }

    public sealed class SnapshotResult {
        public bool EnumOk;
        public int EnumLastError;
        public int CallbackEntered;
        public int CallbackExceptions;
        public int PidReadErrors;
        public int NonTargetDwmErrors;
        public int NonTargetRectErrors;
        public int TargetDwmErrors;
        public int TargetRectErrors;
        public bool SnapshotStable;
        public bool HasInputDesktopState;
        public bool InputDesktopAccessible;
        public int OpenDesktopLastError;
        public int MonitorCount;
        public bool ForegroundIsNull;
        public bool ForegroundInTargetTree;
        public bool EnumCapped;
        public List<WindowRecord> Windows;
    }

    public static class Win32V3 {
        private const int DWMWA_CLOAKED = 14;
        private const int SM_CMONITORS = 80;
        private const uint MONITOR_DEFAULTTONULL = 0;
        private const uint DESKTOP_READOBJECTS = 0x0001;
        private const int ERROR_ACCESS_DENIED = 5;
        private const int ERROR_INVALID_WINDOW_HANDLE = 1400;
        private const uint GW_HWNDNEXT = 2;

        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll", SetLastError = true)]
        private static extern IntPtr GetTopWindow(IntPtr hWnd);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern IntPtr GetWindow(IntPtr hWnd, uint uCmd);

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool IsIconic(IntPtr hWnd);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool IsZoomed(IntPtr hWnd);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);

        [DllImport("dwmapi.dll")]
        private static extern int DwmGetWindowAttribute(IntPtr hwnd, int dwAttribute, out int pvAttribute, int cbAttribute);

        [DllImport("user32.dll")]
        private static extern IntPtr MonitorFromWindow(IntPtr hwnd, uint dwFlags);

        [DllImport("user32.dll", EntryPoint = "GetMonitorInfoW", CharSet = CharSet.Unicode)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetMonitorInfoW(IntPtr hMonitor, ref MONITORINFO lpmi);

        [DllImport("user32.dll")]
        private static extern int GetSystemMetrics(int nIndex);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern IntPtr OpenInputDesktop(uint dwFlags, [MarshalAs(UnmanagedType.Bool)] bool fInherit, uint dwDesiredAccess);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool CloseDesktop(IntPtr hDesktop);

        private static long[] RealWin32Call(string op, long a1, long a2) {
            if (op == "OpenInputDesktop") {
                IntPtr h = OpenInputDesktop((uint)a1, false, (uint)a2);
                int err = Marshal.GetLastWin32Error();
                return new long[] { h.ToInt64(), err };
            }
            if (op == "CloseDesktop") {
                CloseDesktop(new IntPtr(a1));
                return new long[] { 1L, 0L };
            }
            if (op == "GetSystemMetrics") {
                return new long[] { GetSystemMetrics((int)a1), 0L };
            }
            if (op == "GetForegroundWindow") {
                return new long[] { GetForegroundWindow().ToInt64(), 0L };
            }
            if (op == "GetTopWindow") {
                IntPtr h = GetTopWindow(new IntPtr(a1));
                int err = Marshal.GetLastWin32Error();
                return new long[] { h.ToInt64(), err };
            }
            if (op == "GetWindow") {
                IntPtr h = GetWindow(new IntPtr(a1), (uint)a2);
                int err = Marshal.GetLastWin32Error();
                return new long[] { h.ToInt64(), err };
            }
            if (op == "GetWindowThreadProcessId") {
                uint pid = 0;
                uint tid = GetWindowThreadProcessId(new IntPtr(a1), out pid);
                return new long[] { tid, pid };
            }
            if (op == "IsWindowVisible") {
                return new long[] { IsWindowVisible(new IntPtr(a1)) ? 1L : 0L, 0L };
            }
            if (op == "IsIconic") {
                return new long[] { IsIconic(new IntPtr(a1)) ? 1L : 0L, 0L };
            }
            if (op == "IsZoomed") {
                return new long[] { IsZoomed(new IntPtr(a1)) ? 1L : 0L, 0L };
            }
            if (op == "GetWindowRect") {
                RECT r;
                bool ok = GetWindowRect(new IntPtr(a1), out r);
                return new long[] { ok ? 1L : 0L, r.Left, r.Top, r.Right, r.Bottom };
            }
            if (op == "DwmGetWindowAttribute") {
                int flags = 0;
                int hr = DwmGetWindowAttribute(new IntPtr(a1), (int)a2, out flags, sizeof(int));
                return new long[] { hr, flags };
            }
            if (op == "TryGetMonitorRects") {
                IntPtr hMon = MonitorFromWindow(new IntPtr(a1), MONITOR_DEFAULTTONULL);
                if (hMon != IntPtr.Zero) {
                    var mi = new MONITORINFO();
                    mi.cbSize = Marshal.SizeOf(typeof(MONITORINFO));
                    if (GetMonitorInfoW(hMon, ref mi)) {
                        return new long[] {
                            1L,
                            mi.rcMonitor.Left, mi.rcMonitor.Top, mi.rcMonitor.Right, mi.rcMonitor.Bottom,
                            mi.rcWork.Left, mi.rcWork.Top, mi.rcWork.Right, mi.rcWork.Bottom
                        };
                    }
                }
                return new long[] { 0L, 0L };
            }
            throw new ArgumentException("Unknown Win32 op: " + op);
        }

        public static bool ArePassesConsistent(IList<WindowGeomEntry> pass1, IList<WindowGeomEntry> pass2, long maxTargetZ) {
            if (maxTargetZ < 0) {
                return true;
            }
            if (pass1 == null || pass2 == null) {
                return false;
            }
            var p1 = new List<WindowGeomEntry>();
            for (int i = 0; i < pass1.Count; i++) {
                if ((long)pass1[i].ZOrder <= maxTargetZ) {
                    p1.Add(pass1[i]);
                }
            }
            var p2 = new List<WindowGeomEntry>();
            for (int i = 0; i < pass2.Count; i++) {
                if ((long)pass2[i].ZOrder <= maxTargetZ) {
                    p2.Add(pass2[i]);
                }
            }
            if (p1.Count != p2.Count) {
                return false;
            }
            for (int i = 0; i < p1.Count; i++) {
                WindowGeomEntry a = p1[i];
                WindowGeomEntry b = p2[i];
                if (a.Hwnd != b.Hwnd || a.ZOrder != b.ZOrder || a.Visible != b.Visible || a.Iconic != b.Iconic || a.HasRect != b.HasRect) {
                    return false;
                }
                if (a.HasRect && (a.Left != b.Left || a.Top != b.Top || a.Right != b.Right || a.Bottom != b.Bottom)) {
                    return false;
                }
            }
            return true;
        }

        public static SnapshotResult CaptureSnapshot(int[] targetPids, int maxDesktopEnum) {
            return CaptureWithResolver(RealWin32Call, targetPids, maxDesktopEnum);
        }

        public static SnapshotResult CaptureWithResolver(Func<string, long, long, long[]> resolver, int[] targetPids, int maxDesktopEnum) {
            if (resolver == null) {
                throw new ArgumentNullException("resolver");
            }
            var targetSet = new HashSet<int>(targetPids ?? new int[0]);
            var result = new SnapshotResult {
                EnumOk = false,
                SnapshotStable = true,
                HasInputDesktopState = false,
                InputDesktopAccessible = false,
                MonitorCount = 0,
                ForegroundIsNull = true,
                ForegroundInTargetTree = false,
                EnumCapped = false,
                Windows = new List<WindowRecord>()
            };

            long[] deskRes = resolver("OpenInputDesktop", 0L, (long)DESKTOP_READOBJECTS);
            IntPtr hDesk = new IntPtr(deskRes[0]);
            int deskErr = (int)deskRes[1];
            if (hDesk != IntPtr.Zero) {
                result.HasInputDesktopState = true;
                result.InputDesktopAccessible = true;
                result.OpenDesktopLastError = 0;
                resolver("CloseDesktop", hDesk.ToInt64(), 0L);
            } else {
                result.OpenDesktopLastError = deskErr;
                if (deskErr == ERROR_ACCESS_DENIED || deskErr == 0) {
                    result.HasInputDesktopState = true;
                    result.InputDesktopAccessible = false;
                } else {
                    result.HasInputDesktopState = false;
                }
            }

            int smMon = (int)resolver("GetSystemMetrics", (long)SM_CMONITORS, 0L)[0];
            result.MonitorCount = smMon > 0 ? smMon : 0;

            IntPtr fgBefore = new IntPtr(resolver("GetForegroundWindow", 0L, 0L)[0]);
            result.ForegroundIsNull = (fgBefore == IntPtr.Zero);
            if (fgBefore != IntPtr.Zero) {
                long fgPid = resolver("GetWindowThreadProcessId", fgBefore.ToInt64(), 0L)[1];
                if (fgPid <= 0 || fgPid > int.MaxValue) {
                    result.PidReadErrors++;
                } else if (targetSet.Contains((int)fgPid)) {
                    result.ForegroundInTargetTree = true;
                }
            }

            var pass1Entries = new List<WindowGeomEntry>();
            int maxTargetZ = -1;
            var seen1 = new HashSet<long>();
            long[] topRes = resolver("GetTopWindow", 0L, 0L);
            IntPtr cur = new IntPtr(topRes[0]);
            int topErr = (int)topRes[1];
            if (cur == IntPtr.Zero) {
                result.EnumOk = (topErr == 0);
                result.EnumLastError = result.EnumOk ? 0 : topErr;
            } else {
                result.EnumOk = true;
                while (cur != IntPtr.Zero) {
                    if (!seen1.Add(cur.ToInt64())) {
                        result.SnapshotStable = false;
                        break;
                    }
                    if (result.CallbackEntered >= maxDesktopEnum) {
                        result.EnumCapped = true;
                        break;
                    }
                    int currentZ = result.CallbackEntered;
                    result.CallbackEntered++;
                    try {
                        long rawPid = resolver("GetWindowThreadProcessId", cur.ToInt64(), 0L)[1];
                        if (rawPid <= 0 || rawPid > int.MaxValue) {
                            result.PidReadErrors++;
                        } else {
                            int pid = (int)rawPid;
                            bool isTarget = targetSet.Contains(pid);
                            bool visible = (resolver("IsWindowVisible", cur.ToInt64(), 0L)[0] != 0);
                            bool iconic = (resolver("IsIconic", cur.ToInt64(), 0L)[0] != 0);

                            long[] dwmRes = resolver("DwmGetWindowAttribute", cur.ToInt64(), (long)DWMWA_CLOAKED);
                            int hr = (int)dwmRes[0];
                            int cloakedFlags = (int)dwmRes[1];
                            bool dwmOk = (hr == 0);
                            bool dwmCloaked = dwmOk && (cloakedFlags != 0);

                            long[] rectRes = resolver("GetWindowRect", cur.ToInt64(), 0L);
                            bool hasRect = (rectRes[0] != 0);
                            RECT rect = hasRect
                                ? new RECT { Left = (int)rectRes[1], Top = (int)rectRes[2], Right = (int)rectRes[3], Bottom = (int)rectRes[4] }
                                : new RECT();

                            if (visible && !iconic) {
                                pass1Entries.Add(new WindowGeomEntry {
                                    Hwnd = cur.ToInt64(),
                                    ZOrder = currentZ,
                                    Visible = visible,
                                    Iconic = iconic,
                                    HasRect = hasRect,
                                    Left = hasRect ? rect.Left : 0,
                                    Top = hasRect ? rect.Top : 0,
                                    Right = hasRect ? rect.Right : 0,
                                    Bottom = hasRect ? rect.Bottom : 0
                                });
                            }

                            if (isTarget) {
                                if (currentZ > maxTargetZ) maxTargetZ = currentZ;
                                if (!dwmOk) result.TargetDwmErrors++;
                                if (!hasRect) result.TargetRectErrors++;

                                bool zoomed = (resolver("IsZoomed", cur.ToInt64(), 0L)[0] != 0);
                                long[] monRes = resolver("TryGetMonitorRects", cur.ToInt64(), 0L);
                                bool hasMonitor = (monRes[0] != 0);
                                RECT monRect = hasMonitor
                                    ? new RECT { Left = (int)monRes[1], Top = (int)monRes[2], Right = (int)monRes[3], Bottom = (int)monRes[4] }
                                    : new RECT();
                                RECT workRect = hasMonitor
                                    ? new RECT { Left = (int)monRes[5], Top = (int)monRes[6], Right = (int)monRes[7], Bottom = (int)monRes[8] }
                                    : new RECT();

                                result.Windows.Add(new WindowRecord {
                                    IsTarget = true,
                                    HwndValue = cur.ToInt64(),
                                    Pid = pid,
                                    ZOrderIndex = currentZ,
                                    Visible = visible,
                                    Iconic = iconic,
                                    Zoomed = zoomed,
                                    DwmCloaked = dwmCloaked,
                                    DwmCloakedFlags = dwmOk ? cloakedFlags : 0,
                                    DwmAttrOk = dwmOk,
                                    IsForeground = (fgBefore != IntPtr.Zero && cur == fgBefore),
                                    HasRect = hasRect,
                                    Rect = rect,
                                    HasMonitor = hasMonitor,
                                    MonitorRect = monRect,
                                    WorkRect = workRect
                                });
                            } else if (visible && !iconic) {
                                if (!dwmOk) {
                                    result.NonTargetDwmErrors++;
                                } else if (!hasRect) {
                                    result.NonTargetRectErrors++;
                                } else if (!dwmCloaked && (rect.Right > rect.Left) && (rect.Bottom > rect.Top)) {
                                    // Retain only anonymous bounding box geometry for verified visible non-cloaked windows.
                                    result.Windows.Add(new WindowRecord {
                                        IsTarget = false,
                                        HwndValue = 0,
                                        Pid = 0,
                                        ZOrderIndex = currentZ,
                                        Visible = true,
                                        Iconic = false,
                                        Zoomed = false,
                                        DwmCloaked = false,
                                        DwmCloakedFlags = 0,
                                        DwmAttrOk = true,
                                        IsForeground = false,
                                        HasRect = true,
                                        Rect = rect,
                                        HasMonitor = false
                                    });
                                }
                            }
                        }
                    } catch {
                        result.CallbackExceptions++;
                    }

                    long[] nextRes = resolver("GetWindow", cur.ToInt64(), (long)GW_HWNDNEXT);
                    IntPtr nextHwnd = new IntPtr(nextRes[0]);
                    int nextErr = (int)nextRes[1];
                    if (nextHwnd == IntPtr.Zero && nextErr != 0) {
                        if (nextErr == ERROR_INVALID_WINDOW_HANDLE) {
                            result.SnapshotStable = false;
                        } else {
                            result.EnumOk = false;
                            result.EnumLastError = nextErr;
                        }
                        break;
                    }
                    cur = nextHwnd;
                }
            }

            if (result.EnumOk && !result.EnumCapped && result.CallbackEntered > 0 && result.SnapshotStable) {
                IntPtr fgAfter = new IntPtr(resolver("GetForegroundWindow", 0L, 0L)[0]);
                if (fgAfter != fgBefore) {
                    result.SnapshotStable = false;
                } else if (maxTargetZ >= 0) {
                    var pass2Entries = new List<WindowGeomEntry>();
                    var seen2 = new HashSet<long>();
                    int z2 = 0;
                    long[] top2Res = resolver("GetTopWindow", 0L, 0L);
                    IntPtr cur2 = new IntPtr(top2Res[0]);
                    int top2Err = (int)top2Res[1];
                    if (cur2 == IntPtr.Zero && top2Err != 0) {
                        result.SnapshotStable = false;
                    } else {
                        while (cur2 != IntPtr.Zero && z2 <= maxTargetZ && z2 < maxDesktopEnum) {
                            if (!seen2.Add(cur2.ToInt64())) {
                                result.SnapshotStable = false;
                                break;
                            }
                            try {
                                bool vis2 = (resolver("IsWindowVisible", cur2.ToInt64(), 0L)[0] != 0);
                                bool icon2 = (resolver("IsIconic", cur2.ToInt64(), 0L)[0] != 0);
                                if (vis2 && !icon2) {
                                    long[] r2Res = resolver("GetWindowRect", cur2.ToInt64(), 0L);
                                    bool hr2 = (r2Res[0] != 0);
                                    pass2Entries.Add(new WindowGeomEntry {
                                        Hwnd = cur2.ToInt64(),
                                        ZOrder = z2,
                                        Visible = vis2,
                                        Iconic = icon2,
                                        HasRect = hr2,
                                        Left = hr2 ? (int)r2Res[1] : 0,
                                        Top = hr2 ? (int)r2Res[2] : 0,
                                        Right = hr2 ? (int)r2Res[3] : 0,
                                        Bottom = hr2 ? (int)r2Res[4] : 0
                                    });
                                }
                            } catch {
                                result.SnapshotStable = false;
                            }
                            z2++;
                            long[] nxt2Res = resolver("GetWindow", cur2.ToInt64(), (long)GW_HWNDNEXT);
                            IntPtr nxt2 = new IntPtr(nxt2Res[0]);
                            int nxt2Err = (int)nxt2Res[1];
                            if (nxt2 == IntPtr.Zero && nxt2Err != 0) {
                                result.SnapshotStable = false;
                                break;
                            }
                            cur2 = nxt2;
                        }
                    }
                    if (result.SnapshotStable && !ArePassesConsistent(pass1Entries, pass2Entries, (long)maxTargetZ)) {
                        result.SnapshotStable = false;
                    }
                }
            }

            return result;
        }
    }
}
'@
        try {
            Add-Type -TypeDefinition $csharp -Language CSharp
        } catch {
            Fail-Observer 'WIN32_UNAVAILABLE'
        }
    }
}

function Convert-Win32SnapshotToInputData {
    param(
        $Snap,
        [int]$TargetPidCount
    )
    if ($null -eq $Snap) {
        Fail-Observer 'WIN32_CAPTURE_FAILED'
    }
    if (-not $Snap.EnumOk) {
        $script:Win32LastError = [int]$Snap.EnumLastError
        Fail-Observer 'ENUM_WINDOWS_FAILED'
    }

    $normalized = [System.Collections.Generic.List[object]]::new()
    foreach ($rec in $Snap.Windows) {
        $rectObj = if ($rec.HasRect) {
            [ordered]@{
                left   = [int]$rec.Rect.Left
                top    = [int]$rec.Rect.Top
                right  = [int]$rec.Rect.Right
                bottom = [int]$rec.Rect.Bottom
                width  = [int64]$rec.Rect.Right - [int64]$rec.Rect.Left
                height = [int64]$rec.Rect.Bottom - [int64]$rec.Rect.Top
            }
        } else { $null }

        if (-not $rec.IsTarget) {
            [void]$normalized.Add([pscustomobject]@{
                is_target     = $false
                z_order_index = [int]$rec.ZOrderIndex
                visible       = [bool]$rec.Visible
                iconic        = [bool]$rec.Iconic
                dwm_attr_ok   = [bool]$rec.DwmAttrOk
                dwm_cloaked   = [bool]$rec.DwmCloaked
                rect          = $rectObj
            })
            continue
        }

        $monRectObj = if ($rec.HasMonitor) {
            [ordered]@{
                left   = [int]$rec.MonitorRect.Left
                top    = [int]$rec.MonitorRect.Top
                right  = [int]$rec.MonitorRect.Right
                bottom = [int]$rec.MonitorRect.Bottom
            }
        } else { $null }
        $workRectObj = if ($rec.HasMonitor) {
            [ordered]@{
                left   = [int]$rec.WorkRect.Left
                top    = [int]$rec.WorkRect.Top
                right  = [int]$rec.WorkRect.Right
                bottom = [int]$rec.WorkRect.Bottom
            }
        } else { $null }

        [void]$normalized.Add([pscustomobject]@{
            is_target         = $true
            hwnd              = Format-HwndHex -Value $rec.HwndValue
            pid               = [int]$rec.Pid
            z_order_index     = [int]$rec.ZOrderIndex
            visible           = [bool]$rec.Visible
            iconic            = [bool]$rec.Iconic
            zoomed            = [bool]$rec.Zoomed
            dwm_cloaked       = [bool]$rec.DwmCloaked
            dwm_cloaked_flags = [int]$rec.DwmCloakedFlags
            dwm_attr_ok       = [bool]$rec.DwmAttrOk
            is_foreground     = [bool]$rec.IsForeground
            rect              = $rectObj
            monitor_rect      = $monRectObj
            work_rect         = $workRectObj
        })
    }

    $desktopVal = if ($Snap.HasInputDesktopState) { [bool]$Snap.InputDesktopAccessible } else { $null }
    $desktopStatus = if (-not $Snap.HasInputDesktopState) {
        'unknown'
    } elseif ($Snap.InputDesktopAccessible) {
        'accessible'
    } else {
        'inaccessible_or_locked'
    }

    return [pscustomobject]@{
        z_order_source            = 'win32_gettopwindow_gw_hwndnext'
        target_pid_count          = $TargetPidCount
        input_desktop_accessible  = $desktopVal
        input_desktop_status      = $desktopStatus
        monitor_count             = [int]$Snap.MonitorCount
        foreground_is_null        = [bool]$Snap.ForegroundIsNull
        foreground_in_target_tree = [bool]$Snap.ForegroundInTargetTree
        enum_capped               = [bool]$Snap.EnumCapped
        snapshot_stable           = [bool]$Snap.SnapshotStable
        callback_exceptions       = [int]$Snap.CallbackExceptions
        pid_read_errors           = [int]$Snap.PidReadErrors
        non_target_dwm_errors     = [int]$Snap.NonTargetDwmErrors
        non_target_rect_errors    = [int]$Snap.NonTargetRectErrors
        target_dwm_errors         = [int]$Snap.TargetDwmErrors
        target_rect_errors        = [int]$Snap.TargetRectErrors
        windows                   = $normalized.ToArray()
    }
}

function Get-Win32NormalizedInput {
    param([int[]]$ValidTargetPids)
    if (-not $IsWindows) {
        Fail-Observer 'WIN32_UNAVAILABLE'
    }
    Initialize-Win32ObserverType
    $snap = $null
    try {
        $snap = [Bh07NativeObserver.Win32V3]::CaptureSnapshot($ValidTargetPids, 4096)
    } catch {
        Fail-Observer 'WIN32_CAPTURE_FAILED'
    }
    return (Convert-Win32SnapshotToInputData -Snap $snap -TargetPidCount $ValidTargetPids.Count)
}

$allowedStages = @('after_open', 'during_probe', 'after_probe')
$validatedStage = $null
$isSelfTestMode = -not [string]::IsNullOrWhiteSpace($SelfTestJson)

try {
    if ($null -ne $UnexpectedArgs -and $UnexpectedArgs.Count -gt 0) {
        Fail-Observer 'INVALID_ARGUMENTS'
    }

    if ([string]::IsNullOrWhiteSpace($Stage) -or ($allowedStages -cnotcontains $Stage)) {
        Fail-Observer 'INVALID_STAGE'
    }
    $validatedStage = $Stage

    [int]$maxWinInt = 0
    if (-not [int]::TryParse($MaxWindows, [ref]$maxWinInt) -or $maxWinInt -lt 1 -or $maxWinInt -gt 64) {
        Fail-Observer 'INVALID_MAX_WINDOWS'
    }

    $parsedPids = [System.Collections.Generic.List[int]]::new()
    $seenPids = [System.Collections.Generic.HashSet[int]]::new()
    if ($null -ne $TargetPids -and $TargetPids.Count -gt 0) {
        foreach ($rawItem in $TargetPids) {
            if ($null -eq $rawItem) { Fail-Observer 'INVALID_TARGET_PIDS' }
            $tokens = if ($rawItem.Contains(',')) { $rawItem.Split(',') } else { @($rawItem) }
            foreach ($tok in $tokens) {
                $trimmed = $tok.Trim()
                [int]$pidInt = 0
                if ([string]::IsNullOrEmpty($trimmed) -or (-not [int]::TryParse($trimmed, [ref]$pidInt)) -or $pidInt -le 0) {
                    Fail-Observer 'INVALID_TARGET_PIDS'
                }
                if ($seenPids.Add($pidInt)) {
                    [void]$parsedPids.Add($pidInt)
                }
            }
        }
        if ($parsedPids.Count -gt 128) {
            Fail-Observer 'INVALID_TARGET_PIDS'
        }
    }

    if (-not $isSelfTestMode -and $parsedPids.Count -eq 0) {
        Fail-Observer 'INVALID_TARGET_PIDS'
    }

    $inputData = if ($isSelfTestMode) {
        Get-SelfTestNormalizedInput -JsonPath $SelfTestJson -CliTargetPids $parsedPids.ToArray()
    } else {
        Get-Win32NormalizedInput -ValidTargetPids $parsedPids.ToArray()
    }

    $resultObj = Build-ObserverOutput `
        -StageName $validatedStage `
        -IsSelfTest $isSelfTestMode `
        -ZOrderSource $inputData.z_order_source `
        -TargetPidCount $inputData.target_pid_count `
        -InputDesktopAccessible $inputData.input_desktop_accessible `
        -InputDesktopStatus $inputData.input_desktop_status `
        -MonitorCount $inputData.monitor_count `
        -ForegroundIsNull $inputData.foreground_is_null `
        -ForegroundInTargetTree $inputData.foreground_in_target_tree `
        -EnumCapped $inputData.enum_capped `
        -SnapshotStable $inputData.snapshot_stable `
        -CallbackExceptions $inputData.callback_exceptions `
        -PidReadErrors $inputData.pid_read_errors `
        -NonTargetDwmErrors $inputData.non_target_dwm_errors `
        -NonTargetRectErrors $inputData.non_target_rect_errors `
        -TargetDwmErrors $inputData.target_dwm_errors `
        -TargetRectErrors $inputData.target_rect_errors `
        -NormalizedWindows $inputData.windows `
        -MaxWindowsLimit $maxWinInt

    Write-Output ($resultObj | ConvertTo-Json -Depth 8 -Compress)
    if ($resultObj['ok'] -eq $true) {
        exit 0
    }
    exit 1
} catch {
    $errCode = if ($script:FailCode) { $script:FailCode } else { 'OBSERVER_UNEXPECTED_ERROR' }
    $failObj = [ordered]@{
        ok                        = $false
        error                     = $errCode
        win32_last_error          = $script:Win32LastError
        data_complete             = $false
        incomplete_reasons        = [string[]]@($errCode)
        stage                     = $validatedStage
        timestamp_utc             = [DateTimeOffset]::UtcNow.ToString('o')
        self_test                 = $isSelfTestMode
        target_pid_count          = 0
        input_desktop_accessible  = $null
        input_desktop_status      = 'unknown'
        screen_locked_suspected   = $null
        monitor_count             = $null
        foreground_is_null        = $null
        foreground_in_target_tree = $null
        hwnd_count                = 0
        visible_hwnd_count        = 0
        ws_visible_hwnd_count     = 0
        effectively_shown_hwnd_count = 0
        windows_returned          = 0
        windows_truncated         = $false
        enum_capped               = $false
        windows                   = [object[]]@()
    }
    Write-Output ($failObj | ConvertTo-Json -Depth 6 -Compress)
    exit 1
}
