# Android UI automation library (uiautomator XML dump + bounds tap + input text + deadline wait).
# Dot-sourced by android_lifecycle_run.ps1 and android_lifecycle_controls.ps1.
# Never logs private values (passwords, raw XML, raw UUIDs, or secret inputs).

$script:AndroidUiDumpDevicePath = '/data/local/tmp/bh07_ui_dump_default.xml'
$script:AndroidUiDumpPathPattern = '\A/data/local/tmp/bh07_ui_dump_[a-zA-Z0-9_-]{4,32}\.xml\z'
$script:AndroidUiXmlFailures = $null
$script:AndroidUiRunDiagnostic = $null

function Set-AndroidUiDumpDevicePath {
    param([string]$RunToken)
    $clean = if ([string]::IsNullOrWhiteSpace($RunToken)) { 'default' } else { ($RunToken -replace '[^a-zA-Z0-9_-]', '') }
    if ($clean.Length -lt 4) { $clean = 'default' }
    if ($clean.Length -gt 32) { $clean = $clean.Substring(0, 32) }
    $script:AndroidUiDumpDevicePath = "/data/local/tmp/bh07_ui_dump_${clean}.xml"
    return $script:AndroidUiDumpDevicePath
}

function Remove-AndroidUiDumpFile {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [int]$TimeoutMs = 5000,
        [scriptblock]$InjectedAdbRunner = $null
    )
    $dumpPath = $script:AndroidUiDumpDevicePath
    if ($dumpPath -cnotmatch $script:AndroidUiDumpPathPattern) {
        Fail-AndroidUi 'UI_DUMP_CLEANUP_FAILED' 'Refuse removing non-private UI dump path'
    }
    $rmRes = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'rm', '-f', $dumpPath) -TimeoutMs $TimeoutMs -ActionTag 'ui-dump-rm' -InjectedAdbRunner $InjectedAdbRunner
    if ($rmRes.ExitCode -ne 0) {
        Fail-AndroidUi 'UI_DUMP_CLEANUP_FAILED' 'adb rm failed for private UI dump file'
    }
    $chkRes = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', "if [ ! -e '$dumpPath' ]; then echo ABSENT; else echo PRESENT; fi") -TimeoutMs $TimeoutMs -ActionTag 'ui-dump-verify-absent' -InjectedAdbRunner $InjectedAdbRunner
    if ($chkRes.ExitCode -ne 0 -or $chkRes.StdOut.Trim() -cne 'ABSENT') {
        Fail-AndroidUi 'UI_DUMP_CLEANUP_FAILED' 'Private UI dump file still present or verification failed'
    }
    return $true
}

function Fail-AndroidUi {
    param(
        [string]$Code,
        [string]$Message,
        [string]$XmlSubcode
    )
    $safeCode = if ([string]::IsNullOrWhiteSpace($Code)) { 'UI_UNEXPECTED_ERROR' } else { $Code }
    $ex = [System.InvalidOperationException]::new("ANDROID_UI:${safeCode}: $Message")
    $ex.Data['AndroidUiErrorCode'] = $safeCode
    if ($XmlSubcode) { $ex.Data['AndroidUiXmlSubcode'] = $XmlSubcode }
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

function Get-LocalFileSha256Lower {
    param([string]$FilePath)
    if ([string]::IsNullOrWhiteSpace($FilePath) -or (-not (Test-Path -LiteralPath $FilePath -PathType Leaf))) {
        Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'Expected local file missing for SHA-256 verification'
    }
    $bytes = [System.IO.File]::ReadAllBytes($FilePath)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-StringSha256Lower12 {
    param([string]$Value)
    $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes(([string]$Value))
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant().Substring(0, 12)
    } finally {
        $sha.Dispose()
    }
}

function Assert-AndroidDeviceReady {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [int]$TimeoutMs = 10000,
        [string]$ExpectedAvdName = 'bh07_api36',
        [string]$PackageName = 'com.badmintonhub.badminton_hub',
        [string]$ExpectedApkFilePath = '',
        [string]$LocalRuntimeConfigPath = '',
        [string]$ApkBuildManifestPath = '',
        [scriptblock]$InjectedAdbRunner = $null
    )
    if ($DeviceSerial -cnotmatch '\Aemulator-\d+\z') {
        Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' "Refuse non-emulator target serial '$DeviceSerial'"
    }
    $approvedAvds = @('bh07_api36')
    if ([string]::IsNullOrWhiteSpace($ExpectedAvdName) -or ($approvedAvds -cnotcontains $ExpectedAvdName)) {
        Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'ExpectedAvdName must be an approved local test AVD (bh07_api36)'
    }
    $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('get-state') -TimeoutMs $TimeoutMs -ActionTag 'get-state' -InjectedAdbRunner $InjectedAdbRunner
    if ($res.ExitCode -ne 0 -or $res.StdOut.Trim() -cne 'device') {
        Fail-AndroidUi 'UI_DEVICE_NOT_READY' "Emulator '$DeviceSerial' is not in 'device' state"
    }

    $qemuRes = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'getprop', 'ro.kernel.qemu') -TimeoutMs $TimeoutMs -ActionTag 'guard-qemu' -InjectedAdbRunner $InjectedAdbRunner
    if ($qemuRes.ExitCode -ne 0 -or $qemuRes.StdOut.Trim() -cne '1') {
        Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'Target device is not an Android emulator (ro.kernel.qemu != 1)'
    }

    $avd = ''
    foreach ($prop in @('ro.boot.qemu.avd_name', 'ro.kernel.qemu.avd_name')) {
        $pRes = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'getprop', $prop) -TimeoutMs $TimeoutMs -ActionTag 'guard-avd-prop' -InjectedAdbRunner $InjectedAdbRunner
        if ($pRes.ExitCode -eq 0 -and (-not [string]::IsNullOrWhiteSpace($pRes.StdOut))) {
            $avd = $pRes.StdOut.Trim()
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($avd)) {
        $emuRes = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('emu', 'avd', 'name') -TimeoutMs $TimeoutMs -ActionTag 'guard-emu-avd' -InjectedAdbRunner $InjectedAdbRunner
        if ($emuRes.ExitCode -eq 0 -and (-not [string]::IsNullOrWhiteSpace($emuRes.StdOut))) {
            $lines = @($emuRes.StdOut -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -and $_ -cne 'OK' })
            if ($lines.Count -gt 0) { $avd = $lines[0] }
        }
    }
    if ($avd -cne $ExpectedAvdName) {
        Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' "Emulator AVD mismatch (expected '$ExpectedAvdName')"
    }

    $anonKeySha12 = ''
    if (-not [string]::IsNullOrWhiteSpace($LocalRuntimeConfigPath)) {
        if (-not (Test-Path -LiteralPath $LocalRuntimeConfigPath -PathType Leaf)) {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'Local Flutter runtime config missing'
        }
        try {
            $cfg = [System.IO.File]::ReadAllText($LocalRuntimeConfigPath, [System.Text.UTF8Encoding]::new($false)) | ConvertFrom-Json -AsHashtable
        } catch {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'Malformed local Flutter runtime config JSON'
        }
        if ($null -eq $cfg -or $cfg['APP_ENV'] -cne 'test' -or $cfg['SUPABASE_URL'] -cne 'http://127.0.0.1:54321' -or [string]::IsNullOrWhiteSpace([string]$cfg['SUPABASE_ANON_KEY'])) {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'Local Flutter runtime config does not target local test stack'
        }
        $anonKeySha12 = Get-StringSha256Lower12 -Value ([string]$cfg['SUPABASE_ANON_KEY'])
    }

    if (-not [string]::IsNullOrWhiteSpace($ExpectedApkFilePath)) {
        $expectedSha = Get-LocalFileSha256Lower -FilePath $ExpectedApkFilePath
        if ([string]::IsNullOrWhiteSpace($ApkBuildManifestPath) -or (-not (Test-Path -LiteralPath $ApkBuildManifestPath -PathType Leaf))) {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'APK test build manifest is required and missing'
        }
        try {
            $manifest = [System.IO.File]::ReadAllText($ApkBuildManifestPath, [System.Text.UTF8Encoding]::new($false)) | ConvertFrom-Json -AsHashtable
        } catch {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'Malformed APK test build manifest JSON'
        }
        if ($null -eq $manifest -or
            $manifest['package_name'] -cne $PackageName -or
            $manifest['build_mode'] -cne 'debug' -or
            $manifest['app_env'] -cne 'test' -or
            $manifest['supabase_url'] -cne 'http://127.0.0.1:54321' -or
            $manifest['apk_sha256'] -cne $expectedSha -or
            ([string]::IsNullOrEmpty($anonKeySha12)) -or
            $manifest['anon_key_sha12'] -cne $anonKeySha12) {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'APK test build manifest does not bind local APK SHA-256 and test config fingerprint'
        }

        $pmRes = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'pm', 'path', $PackageName) -TimeoutMs $TimeoutMs -ActionTag 'guard-pm-path' -InjectedAdbRunner $InjectedAdbRunner
        if ($pmRes.ExitCode -ne 0) {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' "Package '$PackageName' is not installed on target emulator"
        }
        $pkgLines = @($pmRes.StdOut -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -like 'package:*' })
        if ($pkgLines.Count -ne 1) {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' "Unexpected pm path count ($($pkgLines.Count)) for package '$PackageName'"
        }
        $remoteApkPath = $pkgLines[0].Substring(8).Trim()
        # Android installation directories can contain ~~ prefixes and base64 padding.
        if ($remoteApkPath -cnotmatch '\A/data/app/[A-Za-z0-9._/@~=-]+/base\.apk\z' -or $remoteApkPath -match '/\.\.?/') {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'Unexpected remote APK path format'
        }
        $shaRes = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'sha256sum', $remoteApkPath) -TimeoutMs $TimeoutMs -ActionTag 'guard-apk-sha256' -InjectedAdbRunner $InjectedAdbRunner
        if ($shaRes.ExitCode -ne 0) {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'Failed to compute remote APK SHA-256'
        }
        $m = [regex]::Match($shaRes.StdOut.Trim(), '^([0-9a-fA-F]{64})\b')
        if (-not $m.Success) {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'Malformed remote APK SHA-256 output'
        }
        $remoteSha = $m.Groups[1].Value.ToLowerInvariant()
        if ($remoteSha -cne $expectedSha) {
            Fail-AndroidUi 'UI_TARGET_GUARD_FAILED' 'Installed APK SHA-256 does not match local build/app/outputs/flutter-apk/app-debug.apk'
        }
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

function New-AndroidUiXmlReaderSettings {
    $settings = [System.Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $settings.IgnoreComments = $true
    $settings.IgnoreProcessingInstructions = $false
    return $settings
}

function Parse-AndroidUiXml {
    param([string]$XmlText)
    if ([string]::IsNullOrWhiteSpace($XmlText)) {
        Fail-AndroidUi 'UI_XML_PARSE_FAILED' 'UI hierarchy XML is empty' -XmlSubcode 'XML_EMPTY'
    }

    $doc = [System.Xml.XmlDocument]::new()
    $doc.XmlResolver = $null
    $sr = [System.IO.StringReader]::new($XmlText)
    $reader = $null
    try {
        $reader = [System.Xml.XmlReader]::Create($sr, (New-AndroidUiXmlReaderSettings))
        $doc.Load($reader)
    } catch {
        $subcode = 'XML_OTHER'
        $cause = $_.Exception.GetBaseException()
        if ($cause -is [System.Xml.XmlException]) {
            if ($cause.Message -match 'invalid (?:XML )?character|cannot be included in a name') {
                $subcode = 'XML_INVALID_CHAR'
            } elseif ($cause.Message -match 'unexpected end of file|unclosed elements|^There is an unclosed literal string\.') {
                $subcode = 'XML_UNEXPECTED_EOF'
            } elseif ($cause.Message -match '^Root element is missing\.') {
                $subcode = 'XML_EMPTY'
            }
        }
        Fail-AndroidUi 'UI_XML_PARSE_FAILED' 'Malformed or disallowed UI hierarchy XML' -XmlSubcode $subcode
    } finally {
        if ($null -ne $reader) { $reader.Dispose() }
        $sr.Dispose()
    }

    $root = $doc.DocumentElement
    if ($null -eq $root -or $root.Name -cne 'hierarchy') {
        Fail-AndroidUi 'UI_XML_PARSE_FAILED' 'Root XML element must be <hierarchy>' -XmlSubcode 'XML_ROOT_NOT_HIERARCHY'
    }

    $nodes = [System.Collections.Generic.List[object]]::new()
    $stack = [System.Collections.Generic.Stack[object]]::new()
    for ($i = $root.ChildNodes.Count - 1; $i -ge 0; $i--) {
        $child = $root.ChildNodes[$i]
        if ($child -is [System.Xml.XmlElement] -and $child.Name -ceq 'node') {
            $stack.Push([pscustomobject]@{ Element = $child; ParentId = -1; Depth = 0 })
        }
    }

    $maxWidth = 1080
    $maxHeight = 2400
    $order = 0

    while ($stack.Count -gt 0) {
        $entry = $stack.Pop()
        $el = $entry.Element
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
            NodeId      = $order
            ParentId    = [int]$entry.ParentId
            Depth       = [int]$entry.Depth
            ClassName   = $el.GetAttribute('class')
            PackageName = $el.GetAttribute('package')
            ContentDesc = ($el.GetAttribute('content-desc') -replace "`r`n", "`n")
            Text        = ($el.GetAttribute('text') -replace "`r`n", "`n")
            Hint        = ($el.GetAttribute('hint') -replace "`r`n", "`n")
            ResourceId  = $el.GetAttribute('resource-id')
            SiblingIndex = $el.GetAttribute('index')
            Clickable   = ($el.GetAttribute('clickable') -ceq 'true')
            Enabled     = $isEnabled
            Focusable   = ($el.GetAttribute('focusable') -ceq 'true')
            Focused     = ($el.GetAttribute('focused') -ceq 'true')
            BoundsRaw   = $boundsRaw
            Bounds      = $bounds
        }
        [void]$nodes.Add($nodeObj)
        $myId = $order
        $myDepth = [int]$entry.Depth + 1
        $order++

        for ($i = $el.ChildNodes.Count - 1; $i -ge 0; $i--) {
            $child = $el.ChildNodes[$i]
            if ($child -is [System.Xml.XmlElement] -and $child.Name -ceq 'node') {
                $stack.Push([pscustomobject]@{ Element = $child; ParentId = $myId; Depth = $myDepth })
            }
        }
    }

    return [pscustomobject]@{
        Nodes        = $nodes.ToArray()
        NodeCount    = $nodes.Count
        Rotation     = $root.GetAttribute('rotation')
        ScreenWidth  = $maxWidth
        ScreenHeight = $maxHeight
    }
}

function Get-AndroidUiSubtree {
    param($UiTree, $Root)

    # Parse-AndroidUiXml assigns contiguous preorder IDs; descendants end at the next sibling or ancestor.
    $UiTree.Nodes[$Root.NodeId]
    for ($i = $Root.NodeId + 1; $i -lt $UiTree.Nodes.Count -and $UiTree.Nodes[$i].Depth -gt $Root.Depth; $i++) {
        $UiTree.Nodes[$i]
    }
}

function Get-AndroidPlayerRowStatus {
    param([object[]]$Nodes, [string[]]$OtherPlayers, [string]$HeaderRegex)

    $status = $null
    $statusRegex = '^(?:Đã xác nhận · (?<attendance>Chưa điểm danh|Có mặt|Vắng)|Chờ duyệt|Danh sách chờ|Đã huỷ|Bị từ chối)(?: · [^\r\n]+)?$'
    foreach ($node in $Nodes) {
        if ($node.ContentDesc -cmatch $HeaderRegex) { return $null }
        foreach ($line in ($node.ContentDesc -split '\r?\n')) {
            if ($OtherPlayers -ccontains $line) { return $null }
            $match = [regex]::Match($line, $statusRegex)
            if ($match.Success) {
                if ($null -ne $status) { return $null }
                $status = [pscustomobject]@{ Node = $node; Attendance = $match.Groups['attendance'].Value }
            }
        }
    }
    return $status
}

function Test-AndroidAppTapTarget {
    param(
        $UiTree,
        $Node,
        [string]$PackageName,
        [string]$AdbExe,
        [string]$DeviceSerial,
        [datetime]$DeadlineUtc,
        [scriptblock]$InjectedAdbRunner,
        [scriptblock]$UtcNowBlock
    )
    if ($UiTree.Rotation -cne '0' -or $Node.PackageName -cne $PackageName -or -not $Node.Bounds.bounds_valid) { return $false }
    $budget = Get-RemainingDeadlineMs -DeadlineUtc $DeadlineUtc -DefaultTimeoutMs 3000 -TimeoutTag 'checkin_touch_target' -UtcNowBlock $UtcNowBlock
    $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'dumpsys', 'input') -TimeoutMs $budget -ActionTag 'checkin_touch_target' -InjectedAdbRunner $InjectedAdbRunner
    if ($res.ExitCode -ne 0 -or -not [string]::IsNullOrWhiteSpace($res.StdErr)) {
        Fail-AndroidUi 'UI_ADB_COMMAND_FAILED' 'adb dumpsys input failed while checking the check-in touch target'
    }

    # Read display 0 from the current InputDispatcher state. A later ANR snapshot cannot establish safety.
    $dump = ($res.StdOut -csplit '(?m)^Input Dispatcher State at time of last ANR:\s*$', 2)[0]
    if ($dump -cnotmatch '(?m)^[ \t]*DispatchEnabled: true\r?$' -or $dump -cnotmatch '(?m)^[ \t]*DispatchFrozen: false\r?$') { return $false }
    $display = [regex]::Match($dump, '(?m)^[ \t]*Display: 0\r?$(?<body>[\s\S]*?)(?=^[ \t]*Display: \d+\r?$|^[ \t]*mMaximumObscuringOpacityForTouch:|\z)')
    if (-not $display.Success) { return $false }
    $body = $display.Groups['body'].Value
    $size = [regex]::Match($body, '(?m)^[ \t]*logicalSize=(\d{1,5})x(\d{1,5})\r?$')
    if (-not $size.Success -or $Node.Bounds.right -gt [int]$size.Groups[1].Value -or $Node.Bounds.bottom -gt [int]$size.Groups[2].Value) { return $false }
    $windows = [regex]::Match($body, '(?m)^[ \t]*Windows:[ \t]*\r?$(?<rows>[\s\S]*)')
    if (-not $windows.Success) { return $false }
    $x = $Node.Bounds.center_x
    $y = $Node.Bounds.center_y
    $rect = '\[(-?\d{1,6}),(-?\d{1,6})\]\[(-?\d{1,6}),(-?\d{1,6})\]'
    $package = [regex]::Escape($PackageName)
    $appName = '\A(?:[0-9a-f]+ )?' + $package + '/(?:' + $package + ')?\.MainActivity\z'
    $index = 0
    foreach ($line in [regex]::Matches($windows.Groups['rows'].Value, '(?m)^[ \t]*(\d+):[ \t]*([^\r\n]*)')) {
        # Android lists windows front to back. Any missing/unknown window above the app prevents proof.
        if ($line.Groups[1].Value -cne [string]$index) { return $false }
        $index++
        $entry = $line.Groups[2].Value
        $head = [regex]::Match($entry, '\Aname=(?<name>[^,]+), id=-?\d+, displayId=0, inputConfig=(?<flags>[^,]+), alpha=(?<alpha>\d+(?:\.\d+)?), frame=' + $rect + '(?:,|\z)')
        $region = [regex]::Match($entry, ', touchableRegion=(?<region><empty>|' + $rect + '(?:\|' + $rect + ')*)(?:,|\z)')
        if (-not $head.Success -or -not $region.Success) { return $false }
        $flags = $head.Groups['flags'].Value -split '[ \t]*\|[ \t]*'
        if ($flags -ccontains 'NOT_VISIBLE') { continue }
        $frameCoversTap = $x -ge [int]$head.Groups[1].Value -and $x -lt [int]$head.Groups[3].Value -and
            $y -ge [int]$head.Groups[2].Value -and $y -lt [int]$head.Groups[4].Value
        $hasOpacity = $head.Groups['alpha'].Value -cnotmatch '\A0(?:\.0+)?\z'
        $receivesTouch = $false
        if ($flags -cnotcontains 'NOT_TOUCHABLE' -and $flags -cnotcontains 'SPY') {
            foreach ($box in [regex]::Matches($region.Groups['region'].Value, $rect)) {
                if ($x -ge [int]$box.Groups[1].Value -and $x -lt [int]$box.Groups[3].Value -and
                    $y -ge [int]$box.Groups[2].Value -and $y -lt [int]$box.Groups[4].Value) {
                    $receivesTouch = $true
                    break
                }
            }
        }
        if ($receivesTouch) {
            return ($frameCoversTap -and $hasOpacity -and $head.Groups['name'].Value.Trim("'") -cmatch $appName -and
                $flags -cnotcontains 'NO_INPUT_CHANNEL' -and $flags -cnotcontains 'PAUSE_DISPATCHING' -and
                $flags -cnotcontains 'DROP_INPUT' -and $flags -cnotcontains 'DROP_INPUT_IF_OBSCURED' -and
                $entry -cmatch ', (?:hasToken=true|token=0x[0-9a-f]*[1-9a-f][0-9a-f]*)(?:,|\z)')
        }
        if ($frameCoversTap -and $hasOpacity -and $flags -cnotcontains 'TRUSTED_OVERLAY') {
            return $false
        }
    }
    return $false
}

function ConvertTo-AndroidUiDiagnosticXml {
    param([string]$XmlText)

    # Reconstruct structural data from the readable prefix. Raw XML, comments,
    # character data and free-form attributes never cross the artifact boundary.
    $sr = [System.IO.StringReader]::new($XmlText)
    $reader = $null
    $lines = [System.Collections.Generic.List[string]]::new()
    [void]$lines.Add('<ui-dump-prefix>')
    try {
        $reader = [System.Xml.XmlReader]::Create($sr, (New-AndroidUiXmlReaderSettings))
        while ($lines.Count -le 512 -and $reader.Read()) {
            if ($reader.NodeType -ne [System.Xml.XmlNodeType]::Element) { continue }
            if ($reader.Depth -eq 0) {
                if ($reader.Name -cne 'hierarchy') { break }
                [void]$lines.Add('  <hierarchy/>')
                continue
            }
            if ($reader.Name -cne 'node') { continue }
            $attrs = @("depth=""$($reader.Depth)""")
            $class = $reader.GetAttribute('class')
            if ($class -cmatch '\Aandroid(?:x)?(?:\.[A-Za-z0-9_$]+){1,8}\z') {
                $attrs += "class=""$class"""
            }
            $bounds = $reader.GetAttribute('bounds')
            if ($bounds -cmatch '\A\[\d{1,5},\d{1,5}\]\[\d{1,5},\d{1,5}\]\z') {
                $attrs += "bounds=""$bounds"""
            }
            if ($class -cnotmatch 'EditText$') {
                foreach ($attribute in @('text', 'content-desc')) {
                    if ($null -ne $reader.GetAttribute($attribute)) {
                        $attrs += "$attribute=""&lt;redacted&gt;"""
                    }
                }
            }
            [void]$lines.Add("  <node $($attrs -join ' ')/>")
        }
    } catch {
        if ($_.Exception.GetBaseException() -isnot [System.Xml.XmlException]) { throw }
        # The malformed part and unread suffix are intentionally omitted.
    } finally {
        if ($null -ne $reader) { $reader.Dispose() }
        $sr.Dispose()
    }
    [void]$lines.Add('</ui-dump-prefix>')
    return ($lines -join [Environment]::NewLine)
}

function Save-AndroidUiLastDiagnostic {
    param([string]$RepoRoot, [string]$InvocationId, [string]$DiagnosticXml)

    if ([string]::IsNullOrEmpty($DiagnosticXml)) { return }
    if ($InvocationId -cnotmatch '\A[0-9a-f]{12}\z') { throw [IO.IOException]::new('Invalid UI diagnostic run ID') }
    $dir = [IO.Path]::GetFullPath($RepoRoot)
    $attrs = [IO.File]::GetAttributes($dir)
    if (-not ($attrs -band [IO.FileAttributes]::Directory) -or ($attrs -band [IO.FileAttributes]::ReparsePoint)) {
        throw [IO.IOException]::new('Unsafe UI diagnostic repo root')
    }
    foreach ($part in @('.build', 'android-local-private', 'ui-diag')) {
        $dir = Join-Path $dir $part
        try {
            $attrs = [IO.File]::GetAttributes($dir)
        } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
            $null = [IO.Directory]::CreateDirectory($dir)
            $attrs = [IO.File]::GetAttributes($dir)
        }
        if (-not ($attrs -band [IO.FileAttributes]::Directory) -or ($attrs -band [IO.FileAttributes]::ReparsePoint)) {
            throw [IO.IOException]::new('Unsafe UI diagnostic directory')
        }
    }

    $path = Join-Path $dir "run-$InvocationId.xml"
    try {
        $null = [IO.File]::GetAttributes($path)
        throw [IO.IOException]::new('Existing UI diagnostic target refused')
    } catch [IO.FileNotFoundException] {
        # CreateNew also refuses a link or other entry created at the target after the check.
    }
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes($DiagnosticXml)
    $stream = [IO.File]::Open($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $stream.Write($bytes, 0, $bytes.Length)
    } finally {
        $stream.Dispose()
    }
}

function Get-RemainingDeadlineMs {
    param(
        [Nullable[datetime]]$DeadlineUtc,
        [int]$DefaultTimeoutMs = 15000,
        [string]$TimeoutTag = 'ui_operation',
        [scriptblock]$UtcNowBlock = $null
    )
    if ($null -eq $DeadlineUtc) {
        return $DefaultTimeoutMs
    }
    $nowUtc = if ($null -ne $UtcNowBlock) { & $UtcNowBlock } else { [datetime]::UtcNow }
    $rem = [int][Math]::Floor(([datetime]$DeadlineUtc - $nowUtc).TotalMilliseconds)
    if ($rem -le 0) {
        Fail-AndroidUi 'UI_WAIT_TIMEOUT' "Shared deadline expired before '$TimeoutTag'"
    }
    return [Math]::Min($DefaultTimeoutMs, $rem)
}

function Get-AndroidUiDump {
    param(
        [string]$AdbExe,
        [string]$DeviceSerial,
        [int]$TimeoutMs = 15000,
        [Nullable[datetime]]$DeadlineUtc = $null,
        [string]$WaitTag = 'ui_dump',
        [scriptblock]$InjectedAdbRunner = $null,
        [scriptblock]$UtcNowBlock = $null
    )
    $nowFn = if ($null -ne $UtcNowBlock) { $UtcNowBlock } else { { [datetime]::UtcNow } }
    $dumpPath = $script:AndroidUiDumpDevicePath
    if ($dumpPath -cnotmatch $script:AndroidUiDumpPathPattern) {
        Fail-AndroidUi 'UI_DUMP_FAILED' 'Refuse resetting non-private UI dump path'
    }
    $invokeDumpAdb = {
        param([string]$ActionTag, [string[]]$AdbArgs)
        $budget = Get-RemainingDeadlineMs -DeadlineUtc $DeadlineUtc -DefaultTimeoutMs $TimeoutMs -TimeoutTag "$WaitTag`:$ActionTag" -UtcNowBlock $nowFn
        try {
            Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList $AdbArgs -TimeoutMs $budget -ActionTag $ActionTag -InjectedAdbRunner $InjectedAdbRunner
        } catch {
            # The last fraction of a millisecond cannot fund another ADB command.
            if ($null -ne $DeadlineUtc -and (Get-AndroidUiErrorCode -Exception $_.Exception) -ceq 'UI_ADB_TIMEOUT' -and
                ([datetime]$DeadlineUtc - (& $nowFn)).TotalMilliseconds -lt 1) {
                Fail-AndroidUi 'UI_WAIT_TIMEOUT' "Shared deadline expired during $ActionTag for '$WaitTag'"
            }
            throw
        }
    }

    $rmRes = & $invokeDumpAdb 'ui-dump-reset' @('shell', 'rm', '-f', $dumpPath)
    if ($rmRes.ExitCode -ne 0 -or -not [string]::IsNullOrWhiteSpace($rmRes.StdOut + $rmRes.StdErr)) {
        Fail-AndroidUi 'UI_DUMP_FAILED' 'Could not remove the previous UI hierarchy file'
    }

    $dumpRes = & $invokeDumpAdb 'uiautomator-dump' @('shell', 'uiautomator', 'dump', $dumpPath)
    if ($dumpRes.StdOut -match 'null root node' -or $dumpRes.StdErr -match 'null root node') {
        Fail-AndroidUi 'UI_DUMP_NOT_READY' 'uiautomator returned no root node'
    }
    if ($dumpRes.ExitCode -ne 0 -or $dumpRes.StdOut -match '\bERROR:' -or $dumpRes.StdErr -match '\bERROR:') {
        Fail-AndroidUi 'UI_DUMP_FAILED' 'adb uiautomator dump failed'
    }
    $confirmation = '(?m)^UI hier(?:chary|archy) dumped to:[ \t]+' + [regex]::Escape($dumpPath) + '[ \t]*\r?$'
    if ($dumpRes.StdOut -cnotmatch $confirmation) {
        Fail-AndroidUi 'UI_DUMP_NOT_READY' 'uiautomator did not confirm the expected dump path'
    }

    $catRes = & $invokeDumpAdb 'uiautomator-read' @('exec-out', 'cat', $dumpPath)
    if ($catRes.ExitCode -ne 0 -or -not [string]::IsNullOrWhiteSpace($catRes.StdErr) -or $catRes.StdOut -cnotmatch '\A[\s\uFEFF]*<') {
        Fail-AndroidUi 'UI_DUMP_FAILED' 'Reading dumped UI hierarchy XML failed'
    }

    if ($null -ne $DeadlineUtc -and ((& $nowFn) -gt [datetime]$DeadlineUtc)) {
        Fail-AndroidUi 'UI_WAIT_TIMEOUT' "UI dump finished past shared deadline for '$WaitTag'"
    }

    if ($null -ne $script:AndroidUiRunDiagnostic) {
        $script:AndroidUiRunDiagnostic.Xml = $null
        try {
            $script:AndroidUiRunDiagnostic.Xml = ConvertTo-AndroidUiDiagnosticXml -XmlText $catRes.StdOut
        } catch {
            # A diagnostic must never replace the UI collection result.
        }
    }
    try {
        $parsed = Parse-AndroidUiXml -XmlText $catRes.StdOut
    } catch {
        if ($null -ne $script:AndroidUiXmlFailures -and (Get-AndroidUiErrorCode -Exception $_.Exception) -ceq 'UI_XML_PARSE_FAILED') {
            $diag = [ordered]@{
                wait_tag            = $WaitTag
                subcode             = $_.Exception.Data['AndroidUiXmlSubcode']
                length_chars        = $catRes.StdOut.Length
                has_xml_declaration = $catRes.StdOut -cmatch '\A\uFEFF?\s*<\?xml(?=\s)'
                artifact_path       = $null
                artifact_error      = $null
            }
            try {
                $safeXml = ConvertTo-AndroidUiDiagnosticXml -XmlText $catRes.StdOut
            } catch {
                $safeXml = $null
                $diag.artifact_error = 'XML_REDACTION_FAILED'
            }
            [void]$script:AndroidUiXmlFailures.Add([pscustomobject]@{ Receipt = $diag; Xml = $safeXml })
        }
        throw
    }
    if ($null -ne $DeadlineUtc -and ((& $nowFn) -gt [datetime]$DeadlineUtc)) {
        Fail-AndroidUi 'UI_WAIT_TIMEOUT' "UI dump parse finished past shared deadline for '$WaitTag'"
    }
    return $parsed
}

function Get-AndroidLineRegex {
    # Flutter merges container semantics (Card/ListTile) into one content-desc joined by newlines; match one whole line.
    param([string]$Value)
    return '(?:^|\n)' + [regex]::Escape($Value) + '(?:\r?\n|$)'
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

function Get-AndroidFinalizeReasonDialog {
    param($UiTree, [string]$PackageName, [string]$TextOnlyFieldPath = '')

    $confirm = @(Find-AndroidUiNodes -UiTree $UiTree -ExactContentDesc 'Xác nhận' -RequireClickable -RequireEnabled | Where-Object {
        $_.PackageName -ceq $PackageName -and $_.Bounds.bounds_valid
    })
    if ($confirm.Count -ne 1) { return $null }
    for ($id = $confirm[0].ParentId; $id -ge 0; $id = $root.ParentId) {
        $root = $UiTree.Nodes[$id]
        $dialogNodes = @(Get-AndroidUiSubtree -UiTree $UiTree -Root $root | Where-Object { $_.PackageName -ceq $PackageName })
        $titles = @(Find-AndroidUiNodes -UiTree @{ Nodes = $dialogNodes } -RegexContentDesc (Get-AndroidLineRegex 'Chốt phí') -SearchFields @('ContentDesc', 'Text') | Where-Object {
            -not $_.Clickable -and $_.ClassName -cne 'android.widget.EditText'
        })
        if ($titles.Count -eq 0) { continue }
        if ($titles.Count -ne 1) { return $null }

        $fields = @($dialogNodes | Where-Object { $_.ClassName -ceq 'android.widget.EditText' })
        $label = Get-AndroidLineRegex 'Lý do *'
        $labeled = @(Find-AndroidUiNodes -UiTree @{ Nodes = $fields } -RegexContentDesc $label -SearchFields @('Hint', 'ContentDesc', 'Text'))
        $stableLabel = $false
        if ($labeled.Count -eq 1) {
            $field = $labeled[0]
            $stableLabel = $field.Hint -cmatch $label -or $field.ContentDesc -cmatch $label
        } elseif ($labeled.Count -eq 0 -and $fields.Count -eq 1) {
            $field = $fields[0]
            $labels = @(Find-AndroidUiNodes -UiTree @{ Nodes = $dialogNodes } -RegexContentDesc $label -SearchFields @('ContentDesc', 'Text') | Where-Object {
                $_.ClassName -cne 'android.widget.EditText'
            })
            $stableLabel = $labels.Count -eq 1
            if (-not $stableLabel -and -not $TextOnlyFieldPath) { return $null }
        } else {
            return $null
        }
        if (-not $field.Enabled -or -not $field.Bounds.bounds_valid) { return $null }
        # Some dumps expose the label only as placeholder text. Once it disappears,
        # follow that field only if it is still the sole editor at the same path.
        $path = ''
        if (-not $stableLabel -and $fields.Count -eq 1) {
            $node = $field
            $indexes = while ($null -ne $node) {
                $node.SiblingIndex
                $node = if ($node.ParentId -ge 0) { $UiTree.Nodes[$node.ParentId] }
            }
            if (@($indexes | Where-Object { $_ -cnotmatch '\A\d+\z' }).Count -eq 0) {
                $path = "dialog-depth-$($root.Depth):$($indexes -join '/')"
            }
        }
        if (-not $stableLabel -and $labeled.Count -eq 0 -and (-not $path -or $path -cne $TextOnlyFieldPath)) { return $null }
        return [pscustomobject]@{
            Field             = $field
            Focused           = $field.Focused -and @($UiTree.Nodes | Where-Object { $_.ClassName -ceq 'android.widget.EditText' -and $_.Focused }).Count -eq 1
            ConfirmButton     = $confirm[0]
            TextOnlyFieldPath = $path
        }
    }
    return $null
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
        [Nullable[datetime]]$DeadlineUtc = $null,
        [string]$TargetTag = 'point',
        [scriptblock]$InjectedAdbRunner = $null,
        [scriptblock]$UtcNowBlock = $null
    )
    if ($X -lt 0 -or $Y -lt 0) {
        Fail-AndroidUi 'UI_BOUNDS_INVALID' "Tap coordinates must be non-negative for '$TargetTag'"
    }
    $effTimeout = Get-RemainingDeadlineMs -DeadlineUtc $DeadlineUtc -DefaultTimeoutMs $TimeoutMs -TimeoutTag "tap:$TargetTag" -UtcNowBlock $UtcNowBlock
    $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'input', 'tap', "$X", "$Y") -TimeoutMs $effTimeout -ActionTag "tap:$TargetTag" -InjectedAdbRunner $InjectedAdbRunner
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
        [Nullable[datetime]]$DeadlineUtc = $null,
        [string]$TargetTag = 'node',
        [scriptblock]$InjectedAdbRunner = $null,
        [scriptblock]$UtcNowBlock = $null
    )
    if ($null -eq $Node -or $null -eq $Node.Bounds -or (-not $Node.Bounds.bounds_valid)) {
        Fail-AndroidUi 'UI_BOUNDS_INVALID' "Cannot tap node with invalid bounds for '$TargetTag'"
    }
    Invoke-AndroidTapPoint -AdbExe $AdbExe -DeviceSerial $DeviceSerial -X ([int]$Node.Bounds.center_x) -Y ([int]$Node.Bounds.center_y) -TimeoutMs $TimeoutMs -DeadlineUtc $DeadlineUtc -TargetTag $TargetTag -InjectedAdbRunner $InjectedAdbRunner -UtcNowBlock $UtcNowBlock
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
        [Nullable[datetime]]$DeadlineUtc = $null,
        [scriptblock]$InjectedAdbRunner = $null,
        [scriptblock]$UtcNowBlock = $null
    )
    $effTimeout = Get-RemainingDeadlineMs -DeadlineUtc $DeadlineUtc -DefaultTimeoutMs $TimeoutMs -TimeoutTag 'swipe' -UtcNowBlock $UtcNowBlock
    $res = Invoke-AdbCommand -AdbExe $AdbExe -DeviceSerial $DeviceSerial -ArgList @('shell', 'input', 'swipe', "$X1", "$Y1", "$X2", "$Y2", "$DurationMs") -TimeoutMs $effTimeout -ActionTag 'swipe' -InjectedAdbRunner $InjectedAdbRunner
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
        [Nullable[datetime]]$DeadlineUtc = $null,
        [int]$PollIntervalMs = 350,
        [string]$WaitTag = 'ui_condition',
        [string]$ForbiddenTag = 'forbidden_ui_state',
        [scriptblock]$InjectedAdbRunner = $null,
        [scriptblock]$SleepBlock = $null,
        [scriptblock]$UtcNowBlock = $null
    )
    if ($null -eq $Condition) {
        Fail-AndroidUi 'UI_WAIT_TIMEOUT' 'Condition scriptblock is required'
    }
    $nowFn = if ($null -ne $UtcNowBlock) { $UtcNowBlock } else { { [datetime]::UtcNow } }
    if ($PollIntervalMs -lt 50) { $PollIntervalMs = 50 }

    if ($null -ne $DeadlineUtc) {
        $deadlineUtc = [datetime]$DeadlineUtc
        $null = Get-RemainingDeadlineMs -DeadlineUtc $deadlineUtc -DefaultTimeoutMs $TimeoutMs -TimeoutTag $WaitTag -UtcNowBlock $nowFn
    } else {
        if ($TimeoutMs -lt 100) { $TimeoutMs = 100 }
        $deadlineUtc = (& $nowFn).AddMilliseconds($TimeoutMs)
    }

    $lastRetryableError = $null
    while ($true) {
        $tree = $null
        try {
            $tree = Get-AndroidUiDump -AdbExe $AdbExe -DeviceSerial $DeviceSerial -TimeoutMs $TimeoutMs -DeadlineUtc $deadlineUtc -WaitTag $WaitTag -InjectedAdbRunner $InjectedAdbRunner -UtcNowBlock $nowFn
            $lastRetryableError = $null
        } catch {
            $code = Get-AndroidUiErrorCode -Exception $_.Exception
            if ($code -ceq 'UI_WAIT_TIMEOUT' -and $null -ne $lastRetryableError) { throw $lastRetryableError }
            if ($code -cnotin @('UI_XML_PARSE_FAILED', 'UI_DUMP_NOT_READY')) { throw }
            $lastRetryableError = $_.Exception
        }

        if ($null -ne $tree) {
            if ($null -ne $ForbiddenCondition -and (& $ForbiddenCondition $tree)) {
                Fail-AndroidUi 'UI_FORBIDDEN_STATE' "Forbidden UI state observed ($ForbiddenTag) while waiting for '$WaitTag'"
            }
            $matched = & $Condition $tree
            if ($matched) {
                if ((& $nowFn) -gt $deadlineUtc) {
                    Fail-AndroidUi 'UI_WAIT_TIMEOUT' "Condition matched past shared deadline waiting for '$WaitTag'"
                }
                return [pscustomobject]@{
                    Tree   = $tree
                    Result = $matched
                }
            }
        }

        $remainingAfter = [int][Math]::Floor(($deadlineUtc - (& $nowFn)).TotalMilliseconds)
        if ($remainingAfter -le 0) {
            if ($null -ne $lastRetryableError) { throw $lastRetryableError }
            Fail-AndroidUi 'UI_WAIT_TIMEOUT' "Timed out waiting for '$WaitTag'"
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
        [int]$TimeoutMs = 15000,
        [Nullable[datetime]]$DeadlineUtc = $null,
        [string]$TargetTag = 'scroll_target',
        [scriptblock]$InjectedAdbRunner = $null,
        [scriptblock]$SleepBlock = $null,
        [scriptblock]$UtcNowBlock = $null,
        [switch]$RetryXmlParse
    )
    $nowFn = if ($null -ne $UtcNowBlock) { $UtcNowBlock } else { { [datetime]::UtcNow } }
    $sharedDeadline = if ($null -ne $DeadlineUtc) { [datetime]$DeadlineUtc } else { (& $nowFn).AddMilliseconds([Math]::Max(100, $TimeoutMs)) }
    for ($attempt = 0; $attempt -le $MaxSwipes; $attempt++) {
        $dumpArgs = @{
            AdbExe = $AdbExe; DeviceSerial = $DeviceSerial; TimeoutMs = $TimeoutMs
            DeadlineUtc = $sharedDeadline; WaitTag = $TargetTag
            InjectedAdbRunner = $InjectedAdbRunner; UtcNowBlock = $nowFn
        }
        $tree = if ($RetryXmlParse) {
            # Keep dump readiness and XML parse retries inside the same poll budget.
            (Wait-AndroidUiCondition @dumpArgs -Condition { $true } -SleepBlock $SleepBlock).Tree
        } else {
            Get-AndroidUiDump @dumpArgs
        }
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
            if ((& $nowFn) -gt $sharedDeadline) {
                Fail-AndroidUi 'UI_WAIT_TIMEOUT' "Scroll lookup matched past shared deadline for '$TargetTag'"
            }
            return [pscustomobject]@{
                Tree = $tree
                Node = $node
            }
        }
        if ($attempt -lt $MaxSwipes) {
            $swipeBudget = Get-RemainingDeadlineMs -DeadlineUtc $sharedDeadline -DefaultTimeoutMs 5000 -TimeoutTag "$TargetTag`:swipe" -UtcNowBlock $nowFn
            $cx = [int][Math]::Floor($tree.ScreenWidth / 2.0)
            $yHigh = [int][Math]::Floor($tree.ScreenHeight * 0.72)
            $yLow = [int][Math]::Floor($tree.ScreenHeight * 0.28)
            if ($Direction -ceq 'Down') {
                Invoke-AndroidSwipe -AdbExe $AdbExe -DeviceSerial $DeviceSerial -X1 $cx -Y1 $yHigh -X2 $cx -Y2 $yLow -DurationMs 280 -TimeoutMs $swipeBudget -DeadlineUtc $sharedDeadline -InjectedAdbRunner $InjectedAdbRunner -UtcNowBlock $nowFn
            } else {
                Invoke-AndroidSwipe -AdbExe $AdbExe -DeviceSerial $DeviceSerial -X1 $cx -Y1 $yLow -X2 $cx -Y2 $yHigh -DurationMs 280 -TimeoutMs $swipeBudget -DeadlineUtc $sharedDeadline -InjectedAdbRunner $InjectedAdbRunner -UtcNowBlock $nowFn
            }
            $sleepBudget = Get-RemainingDeadlineMs -DeadlineUtc $sharedDeadline -DefaultTimeoutMs 250 -TimeoutTag "$TargetTag`:wait" -UtcNowBlock $nowFn
            $sleepMs = [Math]::Min(250, $sleepBudget)
            if ($null -ne $SleepBlock) {
                & $SleepBlock $sleepMs
            } else {
                Start-Sleep -Milliseconds $sleepMs
            }
        }
    }
    Fail-AndroidUi 'UI_NODE_NOT_FOUND' "Node not found after $MaxSwipes scroll(s) for '$TargetTag'"
}
