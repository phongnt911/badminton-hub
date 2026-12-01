# Android UI automation library (uiautomator XML dump + bounds tap + input text + deadline wait).
# Dot-sourced by android_lifecycle_run.ps1 and android_lifecycle_controls.ps1.
# Never logs private values (passwords, raw XML, raw UUIDs, or secret inputs).

$script:AndroidUiDumpDevicePath = '/sdcard/bh07_ui_dump.xml'

function Fail-AndroidUi {
    param(
        [string]$Code,
        [string]$Message
    )
    $safeCode = if ([string]::IsNullOrWhiteSpace($Code)) { 'UI_UNEXPECTED_ERROR' } else { $Code }
    $ex = [System.InvalidOperationException]::new("ANDROID_UI:${safeCode}: $Message")
    $ex.Data['AndroidUiErrorCode'] = $safeCode
    throw $ex
}

function Get-AndroidUiErrorCode {
    param([Exception]$Exception)
    $cur = $Exception
    while ($null -ne $cur) {
        if ($null -ne $cur.Data -and $cur.Data.Contains('AndroidUiErrorCode')) {
            $c = [string]$cur.Data['AndroidUiErrorCode']
            if (-not [string]::IsNullOrWhiteSpace($c)) {
                return $c
            }
        }
        $msg = [string]$cur.Message
        $m = [regex]::Match($msg, 'ANDROID_UI:([A-Z][A-Z0-9_]+):')
        if ($m.Success) {
            return $m.Groups[1].Value
        }
        $cur = $cur.InnerException
    }
    return 'UI_UNEXPECTED_ERROR'
}

function Resolve-AdbExecutable {
    param([string]$ExplicitAdbPath = '')
    if (-not [string]::IsNullOrWhiteSpace($ExplicitAdbPath)) {
        $cand = $ExplicitAdbPath.Trim()
        if ($cand.Contains('..') -or (-not (Test-Path -LiteralPath $cand -PathType Leaf))) {
            Fail-AndroidUi 'UI_ADB_NOT_FOUND' 'Explicit adb executable path invalid or missing'
        }
        return [System.IO.Path]::GetFullPath($cand)
    }
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $sdkAdb = Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'
        if (Test-Path -LiteralPath $sdkAdb -PathType Leaf) {
            return [System.IO.Path]::GetFullPath($sdkAdb)
        }
    }
    $cmd = Get-Command 'adb' -ErrorAction SilentlyContinue
    if ($null -ne $cmd -and (-not [string]::IsNullOrWhiteSpace($cmd.Source)) -and (Test-Path -LiteralPath $cmd.Source -PathType Leaf)) {
        return [System.IO.Path]::GetFullPath($cmd.Source)
    }
    Fail-AndroidUi 'UI_ADB_NOT_FOUND' 'adb executable not found in LOCALAPPDATA SDK or PATH'
}

function Invoke-AdbCommand {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [string[]]$ArgList,
        [int]$TimeoutMs = 15000,
        [string]$ActionTag = 'adb',
        [scriptblock]$InjectedAdbRunner = $null
    )
    if ([string]::IsNullOrWhiteSpace($DeviceSerial) -or ($DeviceSerial -cnotmatch '\A[A-Za-z0-9._:-]{1,64}\z')) {
        Fail-AndroidUi 'UI_DEVICE_NOT_READY' 'Invalid Android device serial'
    }
    if ($null -eq $ArgList -or $ArgList.Count -eq 0) {
        Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'Empty adb argument list'
    }

    $fullArgs = [System.Collections.Generic.List[string]]::new()
    [void]$fullArgs.Add('-s')
    [void]$fullArgs.Add($DeviceSerial)
    foreach ($a in $ArgList) {
        [void]$fullArgs.Add([string]$a)
    }

    if ($null -ne $InjectedAdbRunner) {
        $res = & $InjectedAdbRunner $fullArgs.ToArray() $TimeoutMs $ActionTag
        if ($null -eq $res) {
            Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' "Injected adb runner returned null for $ActionTag"
        }
        $timedOut = ($res.PSObject.Properties['TimedOut'] -and [bool]$res.TimedOut)
        if ($timedOut) {
            Fail-AndroidUi 'UI_ADB_TIMEOUT' "adb timed out during $ActionTag"
        }
        return [pscustomobject]@{
            ExitCode = [int]$res.ExitCode
            StdOut   = if ($null -eq $res.StdOut) { '' } else { [string]$res.StdOut }
            StdErr   = if ($null -eq $res.StdErr) { '' } else { [string]$res.StdErr }
            TimedOut = $false
        }
    }

    if ([string]::IsNullOrWhiteSpace($AdbExe) -or (-not (Test-Path -LiteralPath $AdbExe -PathType Leaf))) {
        Fail-AndroidUi 'UI_ADB_NOT_FOUND' 'adb executable missing at invocation'
    }

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $AdbExe
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    foreach ($fa in $fullArgs) {
        $psi.ArgumentList.Add($fa)
    }

    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($TimeoutMs)) {
            try { $proc.Kill($true) } catch {}
            try { $proc.WaitForExit(2000) | Out-Null } catch {}
            Fail-AndroidUi 'UI_ADB_TIMEOUT' "adb timed out during $ActionTag"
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

function Assert-AndroidDeviceReady {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [int]$TimeoutMs = 10000,
        [scriptblock]$InjectedAdbRunner = $null
    )
    $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('get-state') -TimeoutMs $TimeoutMs -ActionTag 'get-state' -InjectedAdbRunner $InjectedAdbRunner
    if ($res.ExitCode -ne 0 -or $res.StdOut.Trim() -cne 'device') {
        Fail-AndroidUi 'UI_DEVICE_NOT_READY' "Emulator or device '$DeviceSerial' is not in 'device' state"
    }
}

function Parse-AndroidUiBounds {
    param([string]$BoundsRaw)
    if ([string]::IsNullOrWhiteSpace($BoundsRaw)) {
        return [ordered]@{
            raw          = ''
            left         = 0
            top          = 0
            right        = 0
            bottom       = 0
            width        = 0
            height       = 0
            center_x     = 0
            center_y     = 0
            bounds_valid = $false
        }
    }
    $m = [regex]::Match($BoundsRaw.Trim(), '\A\[(\d+),(\d+)\]\[(\d+),(\d+)\]\z')
    if (-not $m.Success) {
        return [ordered]@{
            raw          = $BoundsRaw
            left         = 0
            top          = 0
            right        = 0
            bottom       = 0
            width        = 0
            height       = 0
            center_x     = 0
            center_y     = 0
            bounds_valid = $false
        }
    }
    [int]$left = [int]::Parse($m.Groups[1].Value, [System.Globalization.CultureInfo]::InvariantCulture)
    [int]$top = [int]::Parse($m.Groups[2].Value, [System.Globalization.CultureInfo]::InvariantCulture)
    [int]$right = [int]::Parse($m.Groups[3].Value, [System.Globalization.CultureInfo]::InvariantCulture)
    [int]$bottom = [int]::Parse($m.Groups[4].Value, [System.Globalization.CultureInfo]::InvariantCulture)
    [int]$width = $right - $left
    [int]$height = $bottom - $top
    [bool]$valid = ($width -gt 0 -and $height -gt 0)
    [int]$cx = if ($valid) { [int][Math]::Floor(($left + $right) / 2.0) } else { 0 }
    [int]$cy = if ($valid) { [int][Math]::Floor(($top + $bottom) / 2.0) } else { 0 }
    return [ordered]@{
        raw          = $BoundsRaw.Trim()
        left         = $left
        top          = $top
        right        = $right
        bottom       = $bottom
        width        = $width
        height       = $height
        center_x     = $cx
        center_y     = $cy
        bounds_valid = $valid
    }
}

function Parse-AndroidUiXml {
    param([string]$XmlText)
    if ([string]::IsNullOrWhiteSpace($XmlText)) {
        Fail-AndroidUi 'UI_XML_PARSE_FAILED' 'UI hierarchy XML is empty'
    }

    $doc = [System.Xml.XmlDocument]::new()
    $doc.XmlResolver = $null
    $settings = [System.Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $settings.IgnoreComments = $true
    $settings.IgnoreProcessingInstructions = $false

    $sr = [System.IO.StringReader]::new($XmlText)
    $reader = $null
    try {
        $reader = [System.Xml.XmlReader]::Create($sr, $settings)
        $doc.Load($reader)
    } catch {
        Fail-AndroidUi 'UI_XML_PARSE_FAILED' 'Malformed or disallowed UI hierarchy XML'
    } finally {
        if ($null -ne $reader) { $reader.Dispose() }
        $sr.Dispose()
    }

    $root = $doc.DocumentElement
    if ($null -eq $root -or $root.Name -cne 'hierarchy') {
        Fail-AndroidUi 'UI_XML_PARSE_FAILED' 'Root XML element must be <hierarchy>'
    }

    $nodes = [System.Collections.Generic.List[object]]::new()
    $stack = [System.Collections.Generic.Stack[System.Xml.XmlElement]]::new()
    for ($i = $root.ChildNodes.Count - 1; $i -ge 0; $i--) {
        $child = $root.ChildNodes[$i]
        if ($child -is [System.Xml.XmlElement] -and $child.Name -ceq 'node') {
            $stack.Push($child)
        }
    }

    $maxWidth = 1080
    $maxHeight = 2400
    $order = 0

    while ($stack.Count -gt 0) {
        $el = $stack.Pop()
        $boundsRaw = $el.GetAttribute('bounds')
        $bounds = Parse-AndroidUiBounds -BoundsRaw $boundsRaw
        if ($bounds.bounds_valid) {
            if ($bounds.right -gt $maxWidth) { $maxWidth = $bounds.right }
            if ($bounds.bottom -gt $maxHeight) { $maxHeight = $bounds.bottom }
        }
        $enabledAttr = $el.GetAttribute('enabled')
        $isEnabled = if ([string]::IsNullOrEmpty($enabledAttr)) { $false } else { $enabledAttr -ceq 'true' }

        $nodeObj = [pscustomobject]@{
            Order       = $order
            ClassName   = $el.GetAttribute('class')
            PackageName = $el.GetAttribute('package')
            ContentDesc = ($el.GetAttribute('content-desc') -replace "`r`n", "`n")
            Text        = ($el.GetAttribute('text') -replace "`r`n", "`n")
            Hint        = ($el.GetAttribute('hint') -replace "`r`n", "`n")
            ResourceId  = $el.GetAttribute('resource-id')
            Clickable   = ($el.GetAttribute('clickable') -ceq 'true')
            Enabled     = $isEnabled
            Focusable   = ($el.GetAttribute('focusable') -ceq 'true')
            BoundsRaw   = $boundsRaw
            Bounds      = $bounds
        }
        [void]$nodes.Add($nodeObj)
        $order++

        for ($i = $el.ChildNodes.Count - 1; $i -ge 0; $i--) {
            $child = $el.ChildNodes[$i]
            if ($child -is [System.Xml.XmlElement] -and $child.Name -ceq 'node') {
                $stack.Push($child)
            }
        }
    }

    return [pscustomobject]@{
        Nodes        = $nodes.ToArray()
        NodeCount    = $nodes.Count
        ScreenWidth  = $maxWidth
        ScreenHeight = $maxHeight
    }
}

function Get-AndroidUiDump {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [int]$TimeoutMs = 15000,
        [scriptblock]$InjectedAdbRunner = $null
    )
    $dumpRes = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'uiautomator', 'dump', $script:AndroidUiDumpDevicePath) -TimeoutMs $TimeoutMs -ActionTag 'uiautomator-dump' -InjectedAdbRunner $InjectedAdbRunner
    if ($dumpRes.ExitCode -ne 0 -or $dumpRes.StdOut -match '(?i)\bERROR:') {
        Fail-AndroidUi 'UI_DUMP_FAILED' 'adb uiautomator dump failed'
    }

    $catRes = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('exec-out', 'cat', $script:AndroidUiDumpDevicePath) -TimeoutMs $TimeoutMs -ActionTag 'uiautomator-read' -InjectedAdbRunner $InjectedAdbRunner
    if ($catRes.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($catRes.StdOut)) {
        Fail-AndroidUi 'UI_DUMP_FAILED' 'Reading dumped UI hierarchy XML failed'
    }

    return (Parse-AndroidUiXml -XmlText $catRes.StdOut)
}

function Find-AndroidUiNodes {
    param(
        $UiTree,
        [string]$ExactContentDesc = $null,
        [string]$RegexContentDesc = $null,
        [string[]]$SearchFields = @('ContentDesc'),
        [string]$ClassName = '',
        [switch]$RequireClickable,
        [switch]$RequireEnabled,
        [int]$MinTop = -1,
        [int]$MaxBottom = -1
    )
    if ($null -eq $UiTree -or $null -eq $UiTree.Nodes) {
        return @()
    }
    $useExact = $PSBoundParameters.ContainsKey('ExactContentDesc') -and ($null -ne $ExactContentDesc)
    $useRegex = $PSBoundParameters.ContainsKey('RegexContentDesc') -and (-not [string]::IsNullOrEmpty($RegexContentDesc))
    if (-not $useExact -and -not $useRegex) {
        Fail-AndroidUi 'UI_NODE_NOT_FOUND' 'Either ExactContentDesc or RegexContentDesc must be specified'
    }
    $exactNorm = if ($useExact) { $ExactContentDesc -replace "`r`n", "`n" } else { $null }

    $matches = [System.Collections.Generic.List[object]]::new()
    foreach ($n in $UiTree.Nodes) {
        if (-not [string]::IsNullOrWhiteSpace($ClassName) -and ($n.ClassName -cne $ClassName)) {
            continue
        }
        if ($RequireClickable -and (-not $n.Clickable)) {
            continue
        }
        if ($RequireEnabled -and (-not $n.Enabled)) {
            continue
        }
        if ($MinTop -ge 0 -and ($n.Bounds.top -lt $MinTop)) {
            continue
        }
        if ($MaxBottom -ge 0 -and ($n.Bounds.bottom -gt $MaxBottom)) {
            continue
        }

        $matched = $false
        foreach ($field in $SearchFields) {
            $val = switch ($field) {
                'ContentDesc' { [string]$n.ContentDesc }
                'Text'        { [string]$n.Text }
                'Hint'        { [string]$n.Hint }
                default       { '' }
            }
            if ($useExact -and ($val -ceq $exactNorm)) {
                $matched = $true
                break
            }
            if ($useRegex -and [regex]::IsMatch($val, $RegexContentDesc, [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)) {
                $matched = $true
                break
            }
        }
        if ($matched) {
            [void]$matches.Add($n)
        }
    }
    return $matches.ToArray()
}

function Find-AndroidUiNode {
    param(
        $UiTree,
        [string]$ExactContentDesc = $null,
        [string]$RegexContentDesc = $null,
        [string[]]$SearchFields = @('ContentDesc'),
        [string]$ClassName = '',
        [switch]$RequireClickable,
        [switch]$RequireEnabled,
        [switch]$AllowMultiple,
        [int]$PickIndex = 0,
        [int]$MinTop = -1,
        [int]$MaxBottom = -1,
        [string]$TargetTag = 'ui_node'
    )
    $findParams = @{
        UiTree       = $UiTree
        SearchFields = $SearchFields
        ClassName    = $ClassName
        MinTop       = $MinTop
        MaxBottom    = $MaxBottom
    }
    if ($PSBoundParameters.ContainsKey('ExactContentDesc')) {
        $findParams['ExactContentDesc'] = $ExactContentDesc
    }
    if ($PSBoundParameters.ContainsKey('RegexContentDesc')) {
        $findParams['RegexContentDesc'] = $RegexContentDesc
    }
    if ($RequireClickable) {
        $findParams['RequireClickable'] = $true
    }

    $candidates = @(Find-AndroidUiNodes @findParams)
    if ($candidates.Count -eq 0) {
        Fail-AndroidUi 'UI_NODE_NOT_FOUND' "Node not found for target '$TargetTag'"
    }
    if ($candidates.Count -gt 1 -and (-not $AllowMultiple)) {
        Fail-AndroidUi 'UI_NODE_AMBIGUOUS' "Multiple nodes ($($candidates.Count)) matched target '$TargetTag'"
    }
    $idx = if ($AllowMultiple) { $PickIndex } else { 0 }
    if ($idx -lt 0 -or $idx -ge $candidates.Count) {
        Fail-AndroidUi 'UI_NODE_NOT_FOUND' "PickIndex out of range for target '$TargetTag'"
    }
    $chosen = $candidates[$idx]
    if ($RequireEnabled -and (-not $chosen.Enabled)) {
        Fail-AndroidUi 'UI_NODE_DISABLED' "Node for target '$TargetTag' is disabled"
    }
    if (-not $chosen.Bounds.bounds_valid) {
        Fail-AndroidUi 'UI_BOUNDS_INVALID' "Invalid bounds for target '$TargetTag'"
    }
    return $chosen
}

function Test-AndroidUiHasNode {
    param(
        $UiTree,
        [string]$ExactContentDesc = $null,
        [string]$RegexContentDesc = $null,
        [string[]]$SearchFields = @('ContentDesc'),
        [string]$ClassName = '',
        [switch]$RequireClickable,
        [switch]$RequireEnabled,
        [int]$MinTop = -1,
        [int]$MaxBottom = -1
    )
    $findParams = @{
        UiTree       = $UiTree
        SearchFields = $SearchFields
        ClassName    = $ClassName
        MinTop       = $MinTop
        MaxBottom    = $MaxBottom
    }
    if ($PSBoundParameters.ContainsKey('ExactContentDesc')) {
        $findParams['ExactContentDesc'] = $ExactContentDesc
    }
    if ($PSBoundParameters.ContainsKey('RegexContentDesc')) {
        $findParams['RegexContentDesc'] = $RegexContentDesc
    }
    if ($RequireClickable) { $findParams['RequireClickable'] = $true }
    if ($RequireEnabled) { $findParams['RequireEnabled'] = $true }
    return (@(Find-AndroidUiNodes @findParams).Count -gt 0)
}

function Invoke-AndroidTapPoint {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [int]$X,
        [int]$Y,
        [int]$TimeoutMs = 10000,
        [string]$TargetTag = 'point',
        [scriptblock]$InjectedAdbRunner = $null
    )
    if ($X -lt 0 -or $Y -lt 0) {
        Fail-AndroidUi 'UI_BOUNDS_INVALID' "Tap coordinates must be non-negative for '$TargetTag'"
    }
    $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'input', 'tap', "$X", "$Y") -TimeoutMs $TimeoutMs -ActionTag "tap:$TargetTag" -InjectedAdbRunner $InjectedAdbRunner
    if ($res.ExitCode -ne 0) {
        Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' "adb input tap failed for '$TargetTag'"
    }
}

function Invoke-AndroidTapNode {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        $Node,
        [int]$TimeoutMs = 10000,
        [string]$TargetTag = 'node',
        [scriptblock]$InjectedAdbRunner = $null
    )
    if ($null -eq $Node -or $null -eq $Node.Bounds -or (-not $Node.Bounds.bounds_valid)) {
        Fail-AndroidUi 'UI_BOUNDS_INVALID' "Cannot tap node with invalid bounds for '$TargetTag'"
    }
    Invoke-AndroidTapPoint -AdbExe $AdbExe -DeviceSerial $DeviceSerial -X ([int]$Node.Bounds.center_x) -Y ([int]$Node.Bounds.center_y) -TimeoutMs $TimeoutMs -TargetTag $TargetTag -InjectedAdbRunner $InjectedAdbRunner
}

function Invoke-AndroidSwipe {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [int]$X1,
        [int]$Y1,
        [int]$X2,
        [int]$Y2,
        [int]$DurationMs = 300,
        [int]$TimeoutMs = 10000,
        [scriptblock]$InjectedAdbRunner = $null
    )
    $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'input', 'swipe', "$X1", "$Y1", "$X2", "$Y2", "$DurationMs") -TimeoutMs $TimeoutMs -ActionTag 'swipe' -InjectedAdbRunner $InjectedAdbRunner
    if ($res.ExitCode -ne 0) {
        Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'adb input swipe failed'
    }
}

function Format-AndroidInputTextArg {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) {
        Fail-AndroidUi 'UI_INVALID_INPUT_TEXT' 'Input text cannot be empty'
    }
    foreach ($ch in $Text.ToCharArray()) {
        $code = [int][char]$ch
        if ($code -lt 0x20 -or $code -ge 0x7F) {
            Fail-AndroidUi 'UI_INVALID_INPUT_TEXT' 'Input text must contain printable ASCII characters only'
        }
        if ($ch -eq '%') {
            Fail-AndroidUi 'UI_INVALID_INPUT_TEXT' 'Percent character is reserved by Android input text'
        }
    }
    # Android `input text` decodes `%s` as space; wrap in POSIX single quotes for /system/bin/sh.
    $spaceEncoded = $Text.Replace(' ', '%s')
    $shEscaped = $spaceEncoded.Replace("'", "'\''")
    return "'$shEscaped'"
}

function Send-AndroidText {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [string]$Text,
        [int]$TimeoutMs = 10000,
        [string]$FieldTag = 'text_field',
        [switch]$Sensitive,
        [scriptblock]$InjectedAdbRunner = $null
    )
    $encodedArg = Format-AndroidInputTextArg -Text $Text
    $tag = if ($Sensitive) { "input_text:$FieldTag(redacted)" } else { "input_text:$FieldTag" }
    $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'input', 'text', $encodedArg) -TimeoutMs $TimeoutMs -ActionTag $tag -InjectedAdbRunner $InjectedAdbRunner
    if ($res.ExitCode -ne 0) {
        Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' "adb input text failed for '$FieldTag'"
    }
}

function Wait-AndroidUiCondition {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [scriptblock]$Condition,
        [scriptblock]$ForbiddenCondition = $null,
        [int]$TimeoutMs = 15000,
        [int]$PollIntervalMs = 350,
        [string]$WaitTag = 'ui_condition',
        [string]$ForbiddenTag = 'forbidden_ui_state',
        [scriptblock]$InjectedAdbRunner = $null,
        [scriptblock]$SleepBlock = $null
    )
    if ($null -eq $Condition) {
        Fail-AndroidUi 'UI_WAIT_TIMEOUT' 'Condition scriptblock is required'
    }
    if ($TimeoutMs -lt 100) { $TimeoutMs = 100 }
    if ($PollIntervalMs -lt 50) { $PollIntervalMs = 50 }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $remaining = [int]($TimeoutMs - $sw.ElapsedMilliseconds)
        $dumpTimeout = [Math]::Min(15000, [Math]::Max(1500, $remaining + 500))
        $tree = Get-AndroidUiDump -AdbExe $AdbExe -DeviceSerial $DeviceSerial -TimeoutMs $dumpTimeout -InjectedAdbRunner $InjectedAdbRunner

        if ($null -ne $ForbiddenCondition) {
            $isForbidden = & $ForbiddenCondition $tree
            if ($isForbidden) {
                Fail-AndroidUi 'UI_FORBIDDEN_STATE' "Forbidden UI state observed ($ForbiddenTag) while waiting for '$WaitTag'"
            }
        }

        $matched = & $Condition $tree
        if ($matched) {
            return [pscustomobject]@{
                Tree   = $tree
                Result = $matched
            }
        }

        $remainingAfter = [int]($TimeoutMs - $sw.ElapsedMilliseconds)
        if ($remainingAfter -le 0) {
            Fail-AndroidUi 'UI_WAIT_TIMEOUT' "Timed out after ${TimeoutMs}ms waiting for '$WaitTag'"
        }
        $sleepMs = [Math]::Min($PollIntervalMs, $remainingAfter)
        if ($null -ne $SleepBlock) {
            & $SleepBlock $sleepMs
        } else {
            Start-Sleep -Milliseconds $sleepMs
        }
    }
}

function Find-AndroidUiNodeWithScroll {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [string]$ExactContentDesc = $null,
        [string]$RegexContentDesc = $null,
        [string[]]$SearchFields = @('ContentDesc'),
        [string]$ClassName = '',
        [switch]$RequireClickable,
        [switch]$RequireEnabled,
        [switch]$AllowMultiple,
        [ValidateSet('Down', 'Up')]
        [string]$Direction = 'Down',
        [int]$MaxSwipes = 5,
        [string]$TargetTag = 'scroll_target',
        [scriptblock]$InjectedAdbRunner = $null,
        [scriptblock]$SleepBlock = $null
    )
    for ($attempt = 0; $attempt -le $MaxSwipes; $attempt++) {
        $tree = Get-AndroidUiDump -AdbExe $AdbExe -DeviceSerial $DeviceSerial -TimeoutMs 15000 -InjectedAdbRunner $InjectedAdbRunner
        $findArgs = @{
            UiTree       = $tree
            SearchFields = $SearchFields
            ClassName    = $ClassName
        }
        if ($PSBoundParameters.ContainsKey('ExactContentDesc')) { $findArgs['ExactContentDesc'] = $ExactContentDesc }
        if ($PSBoundParameters.ContainsKey('RegexContentDesc')) { $findArgs['RegexContentDesc'] = $RegexContentDesc }
        if ($RequireClickable) { $findArgs['RequireClickable'] = $true }
        $matches = @(Find-AndroidUiNodes @findArgs)
        if ($matches.Count -gt 0) {
            if ($matches.Count -gt 1 -and (-not $AllowMultiple)) {
                Fail-AndroidUi 'UI_NODE_AMBIGUOUS' "Multiple nodes ($($matches.Count)) matched target '$TargetTag'"
            }
            $node = $matches[0]
            if ($RequireEnabled -and (-not $node.Enabled)) {
                Fail-AndroidUi 'UI_NODE_DISABLED' "Node for target '$TargetTag' is disabled"
            }
            if (-not $node.Bounds.bounds_valid) {
                Fail-AndroidUi 'UI_BOUNDS_INVALID' "Invalid bounds for target '$TargetTag'"
            }
            return [pscustomobject]@{
                Tree = $tree
                Node = $node
            }
        }
        if ($attempt -lt $MaxSwipes) {
            $cx = [int][Math]::Floor($tree.ScreenWidth / 2.0)
            $yHigh = [int][Math]::Floor($tree.ScreenHeight * 0.72)
            $yLow = [int][Math]::Floor($tree.ScreenHeight * 0.28)
            if ($Direction -ceq 'Down') {
                Invoke-AndroidSwipe -AdbExe $AdbExe -DeviceSerial $DeviceSerial -X1 $cx -Y1 $yHigh -X2 $cx -Y2 $yLow -DurationMs 280 -InjectedAdbRunner $InjectedAdbRunner
            } else {
                Invoke-AndroidSwipe -AdbExe $AdbExe -DeviceSerial $DeviceSerial -X1 $cx -Y1 $yLow -X2 $cx -Y2 $yHigh -DurationMs 280 -InjectedAdbRunner $InjectedAdbRunner
            }
            if ($null -ne $SleepBlock) {
                & $SleepBlock 250
            } else {
                Start-Sleep -Milliseconds 250
            }
        }
    }
    Fail-AndroidUi 'UI_NODE_NOT_FOUND' "Node not found after $MaxSwipes scroll(s) for '$TargetTag'"
}
