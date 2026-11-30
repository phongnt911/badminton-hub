$ErrorActionPreference = 'Stop'

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$observerPath = Join-Path $PSScriptRoot 'firefox_native_window_observer.ps1'
$commonPath = Join-Path $PSScriptRoot 'firefox_headed_common.ps1'
$reproPath = Join-Path $PSScriptRoot 'firefox_native_repro.ps1'
$probePath = Join-Path $PSScriptRoot 'firefox_headed_input_probe.js'
$softConfigPath = Join-Path $repoRoot 'docs\reviews\bh07\web_v2_20261113_evidence\firefox-software-config.json'

$scratchDir = Join-Path $repoRoot '.build\bh07-firefox-native-controls-tmp'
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

try {
    Invoke-Control 'observer_selftest_redaction_and_bounds' {
        $jsonFile = Join-Path $scratchDir 'selftest-redaction.json'
        $payload = @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            foreground_hwnd          = '0x1004'
            monitors                 = @(
                @{
                    id           = 'mon-secret-name'
                    monitor_rect = @{ left = 0; top = 0; right = 1920; bottom = 1080 }
                    work_rect    = @{ left = 0; top = 0; right = 1920; bottom = 1032 }
                }
            )
            windows                  = @(
                @{
                    hwnd            = '0x2001'
                    pid             = 987654
                    title           = 'SECRET_OTHER_WINDOW_TITLE'
                    process_name    = 'secret-other-process.exe'
                    executable_path = 'C:\SecretDir\secret-other-process.exe'
                    visible         = $true
                    iconic          = $false
                    zoomed          = $false
                    dwm_cloaked     = $false
                    rect            = @{ left = 10; top = 10; right = 210; bottom = 110 }
                    monitor_id      = 'mon-secret-name'
                },
                @{
                    hwnd        = '0x1001'
                    pid         = 1001
                    title       = 'SECRET_FIREFOX_HIDDEN_1'
                    visible     = $false
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 0; top = 0; right = 100; bottom = 100 }
                    monitor_id  = 'mon-secret-name'
                },
                @{
                    hwnd        = '0x1002'
                    pid         = 1001
                    title       = 'SECRET_FIREFOX_HIDDEN_2'
                    visible     = $false
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 0; top = 0; right = 100; bottom = 100 }
                    monitor_id  = 'mon-secret-name'
                },
                @{
                    hwnd        = '0x1003'
                    pid         = 1001
                    title       = 'SECRET_FIREFOX_VISIBLE'
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 0; top = 0; right = 1296; bottom = 936 }
                    monitor_id  = 'mon-secret-name'
                },
                @{
                    hwnd        = '0x1004'
                    pid         = 1001
                    title       = 'SECRET_FIREFOX_FOREGROUND'
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 50; top = 50; right = 850; bottom = 650 }
                    monitor_id  = 'mon-secret-name'
                }
            )
        }
        $payload | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $jsonFile -Encoding UTF8

        $res = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $jsonFile, '-MaxWindows', '2')
        Assert-Equal $res.ExitCode 0 "exit code"
        Assert-Equal $res.StdErr '' "no stderr"
        $lines = @($res.StdOut -split "`r?`n" | Where-Object { $_ -ne '' })
        Assert-Equal $lines.Count 1 "single JSON line"

        foreach ($forbidden in @('SECRET_OTHER_WINDOW_TITLE', 'secret-other-process.exe', 'C:\SecretDir', '987654', 'SECRET_FIREFOX_HIDDEN_1', 'SECRET_FIREFOX_VISIBLE', 'SECRET_FIREFOX_FOREGROUND', 'mon-secret-name')) {
            Assert-True (-not $res.StdOut.Contains($forbidden)) "Output leaked forbidden string: $forbidden"
        }

        $parsed = $lines[0] | ConvertFrom-Json -AsHashtable
        Assert-Equal $parsed['ok'] $true "ok"
        Assert-Equal $parsed['stage'] 'during_probe' "stage"
        Assert-Equal $parsed['self_test'] $true "self_test"
        Assert-Equal $parsed['hwnd_count'] 4 "hwnd_count"
        Assert-Equal $parsed['visible_hwnd_count'] 2 "visible_hwnd_count"
        Assert-Equal $parsed['windows_returned'] 2 "windows_returned"
        Assert-Equal $parsed['windows_truncated'] $true "windows_truncated"
        Assert-Equal $parsed['foreground_in_target_tree'] $true "foreground_in_target_tree"
        Assert-Equal $parsed['windows'][0]['hwnd'] '0x00001004' "foreground window prioritized first"
        Assert-Equal $parsed['windows'][0]['is_foreground'] $true "foreground flag"
    }

    Invoke-Control 'observer_selftest_foreground_cloaked_iconic_occluder_and_monitor_math' {
        $jsonFile = Join-Path $scratchDir 'selftest-math.json'
        $payload = @{
            target_pids              = @(1001, 1002)
            input_desktop_accessible = $true
            monitor_count            = 1
            foreground_hwnd          = '0x9999'
            monitors                 = @(
                @{
                    id           = 'primary'
                    monitor_rect = @{ left = 0; top = 0; right = 1920; bottom = 1080 }
                    work_rect    = @{ left = 0; top = 0; right = 1920; bottom = 1032 }
                }
            )
            windows                  = @(
                @{
                    hwnd        = '0x9001'
                    pid         = 9001
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 100; top = 100; right = 500; bottom = 400 }
                },
                @{
                    hwnd        = '0x9002'
                    pid         = 9002
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $true
                    rect        = @{ left = 0; top = 0; right = 1920; bottom = 1080 }
                },
                @{
                    hwnd        = '0x9003'
                    pid         = 9003
                    visible     = $true
                    iconic      = $true
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 0; top = 0; right = 1920; bottom = 1080 }
                },
                @{
                    hwnd        = '0x9004'
                    pid         = 9004
                    visible     = $false
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 0; top = 0; right = 1920; bottom = 1080 }
                },
                @{
                    hwnd        = '0x9005'
                    pid         = 9005
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 300; top = 200; right = 700; bottom = 500 }
                },
                @{
                    hwnd        = '0x1001'
                    pid         = 1001
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 0; top = 0; right = 1000; bottom = 800 }
                },
                @{
                    hwnd        = '0x9006'
                    pid         = 9006
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 0; top = 0; right = 1000; bottom = 800 }
                },
                @{
                    hwnd        = '0x1002'
                    pid         = 1002
                    visible     = $true
                    iconic      = $false
                    zoomed      = $true
                    dwm_cloaked = $true
                    rect        = @{ left = 1500; top = 500; right = 2500; bottom = 1000 }
                }
            )
        }
        $payload | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $jsonFile -Encoding UTF8

        $res = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'after_open', '-SelfTestJson', $jsonFile)
        Assert-Equal $res.ExitCode 0 "exit code"
        $parsed = $res.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $parsed['ok'] $true "ok"
        Assert-Equal $parsed['foreground_is_null'] $false "foreground_is_null"
        Assert-Equal $parsed['foreground_in_target_tree'] $false "foreground_in_target_tree"
        Assert-Equal $parsed['windows_returned'] 2 "2 target windows"

        $w1 = $parsed['windows'] | Where-Object { $_['hwnd'] -eq '0x00001001' } | Select-Object -First 1
        Assert-True ($null -ne $w1) "w1 present"
        Assert-Equal $w1['is_foreground'] $false "w1 foreground"
        Assert-Equal $w1['occluding_window_count'] 2 "only 0x9001 and 0x9005 count as occluders"
        Assert-Equal ([int64]$w1['occluding_total_intersecting_area']) 240000 "sum intersecting area"
        Assert-Equal ([int64]$w1['occluding_union_area']) 200000 "union intersecting area"
        Assert-Equal ([double]$w1['occluding_coverage_ratio']) 0.25 "coverage ratio"
        Assert-Equal ([double]$w1['monitor_intersection']['intersection_ratio']) 1.0 "w1 full on monitor"

        $w2 = $parsed['windows'] | Where-Object { $_['hwnd'] -eq '0x00001002' } | Select-Object -First 1
        Assert-True ($null -ne $w2) "w2 present"
        Assert-Equal $w2['zoomed'] $true "w2 zoomed"
        Assert-Equal $w2['dwm_cloaked'] $true "w2 cloaked"
        Assert-Equal ([int64]$w2['monitor_intersection']['intersection_area']) 210000 "w2 partial monitor intersection area"
        Assert-Equal ([double]$w2['monitor_intersection']['intersection_ratio']) 0.42 "w2 partial monitor intersection ratio"
        Assert-Equal $w2['occluding_window_count'] 0 "w2 not occluded"
    }

    Invoke-Control 'observer_selftest_locked_desktop_and_iconic_target' {
        $jsonFile = Join-Path $scratchDir 'selftest-locked.json'
        $payload = @{
            target_pids              = @(1001)
            input_desktop_accessible = $false
            monitor_count            = 2
            foreground_hwnd          = $null
            monitors                 = @(
                @{
                    monitor_rect = @{ left = 0; top = 0; right = 1920; bottom = 1080 }
                    work_rect    = @{ left = 0; top = 0; right = 1920; bottom = 1032 }
                }
            )
            windows                  = @(
                @{
                    hwnd        = '0x9001'
                    pid         = 9001
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = -32000; top = -32000; right = -31000; bottom = -31000 }
                },
                @{
                    hwnd        = '0x1001'
                    pid         = 1001
                    visible     = $true
                    iconic      = $true
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = -32000; top = -32000; right = -31840; bottom = -31972 }
                }
            )
        }
        $payload | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $jsonFile -Encoding UTF8

        $res = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'after_probe', '-SelfTestJson', $jsonFile)
        Assert-Equal $res.ExitCode 0 "exit code"
        $parsed = $res.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $parsed['ok'] $true "ok"
        Assert-Equal $parsed['input_desktop_accessible'] $false "locked desktop"
        Assert-Equal $parsed['screen_locked_suspected'] $true "screen_locked_suspected"
        Assert-Equal $parsed['monitor_count'] 2 "monitor_count"
        Assert-Equal $parsed['foreground_is_null'] $true "foreground_is_null"
        Assert-Equal $parsed['foreground_in_target_tree'] $false "foreground_in_target_tree"
        Assert-Equal $parsed['windows_returned'] 1 "windows_returned=1"
        Assert-True ($null -ne $parsed['windows'] -and $parsed['windows'].Count -eq 1) "windows array has 1 item"
        $w = $parsed['windows'][0]
        Assert-Equal $w['iconic'] $true "iconic"
        Assert-Equal $w['occluding_window_count'] 0 "iconic window does not compute occluders"
        Assert-Equal $w['monitor_intersection']['intersects'] $false "off-screen iconic does not intersect monitor"
    }

    Invoke-Control 'observer_fail_closed_invalid_inputs_without_raw_exceptions' {
        $badStage = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'bogus_stage', '-TargetPids', '1001')
        Assert-True ($badStage.ExitCode -ne 0) "badStage nonzero exit"
        Assert-Equal $badStage.StdErr '' "badStage no stderr"
        $p1 = $badStage.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $p1['ok'] $false "badStage ok false"
        Assert-Equal $p1['error'] 'INVALID_STAGE' "badStage error enum"

        $badPids = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'after_open', '-TargetPids', 'abc,-5')
        Assert-True ($badPids.ExitCode -ne 0) "badPids nonzero exit"
        Assert-Equal $badPids.StdErr '' "badPids no stderr"
        $p2 = $badPids.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $p2['ok'] $false "badPids ok false"
        Assert-Equal $p2['error'] 'INVALID_TARGET_PIDS' "badPids error enum"

        $badMax = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'after_open', '-TargetPids', '1001', '-MaxWindows', '999')
        Assert-True ($badMax.ExitCode -ne 0) "badMax nonzero exit"
        $p3 = $badMax.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $p3['ok'] $false "badMax ok false"
        Assert-Equal $p3['error'] 'INVALID_MAX_WINDOWS' "badMax error enum"

        $missingJson = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'after_open', '-SelfTestJson', (Join-Path $scratchDir 'missing-file.json'))
        Assert-True ($missingJson.ExitCode -ne 0) "missingJson nonzero exit"
        $p4 = $missingJson.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $p4['ok'] $false "missingJson ok false"
        Assert-Equal $p4['error'] 'SELF_TEST_NOT_FOUND' "missingJson error enum"

        $malformedPath = Join-Path $scratchDir 'malformed.json'
        '{ "target_pids": [1001' | Set-Content -LiteralPath $malformedPath -Encoding UTF8
        $malformedJson = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'after_open', '-SelfTestJson', $malformedPath)
        Assert-True ($malformedJson.ExitCode -ne 0) "malformedJson nonzero exit"
        Assert-Equal $malformedJson.StdErr '' "malformedJson no raw stderr"
        $p5 = $malformedJson.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $p5['ok'] $false "malformedJson ok false"
        Assert-Equal $p5['error'] 'SELF_TEST_INVALID_JSON' "malformedJson error enum"

        $smugglePath = Join-Path $scratchDir 'smuggle-hwnd.json'
        @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            windows                  = @(
                @{
                    hwnd        = '0x1001_SECRET_SMUGGLE'
                    pid         = 1001
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 0; top = 0; right = 100; bottom = 100 }
                }
            )
        } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $smugglePath -Encoding UTF8
        $smuggleRes = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'after_open', '-SelfTestJson', $smugglePath)
        Assert-True ($smuggleRes.ExitCode -ne 0) "smuggleRes nonzero exit"
        Assert-True (-not $smuggleRes.StdOut.Contains('SECRET_SMUGGLE')) "smuggled string not echoed"
        $p6 = $smuggleRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $p6['ok'] $false "smuggleRes ok false"
        Assert-Equal $p6['error'] 'SELF_TEST_INVALID_DATA' "smuggleRes error enum"
    }

    Invoke-Control 'observer_win32_abi_compile_smoke' {
        $res = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'after_open', '-TargetPids', '2147483646')
        Assert-Equal $res.ExitCode 0 "Win32 smoke exit 0 (stdout=$($res.StdOut) stderr=$($res.StdErr))"
        Assert-Equal $res.StdErr '' "Win32 smoke no stderr"
        $lines = @($res.StdOut -split "`r?`n" | Where-Object { $_ -ne '' })
        Assert-Equal $lines.Count 1 "Win32 smoke single JSON line"
        $parsed = $lines[0] | ConvertFrom-Json -AsHashtable
        Assert-Equal $parsed['ok'] $true "Win32 smoke ok true"
        Assert-Equal $parsed['self_test'] $false "Win32 smoke not self_test"
        Assert-Equal $parsed['z_order_source'] 'win32_gettopwindow_gw_hwndnext' "direct GetTopWindow+GetWindow z-order source"
        Assert-Equal $parsed['hwnd_count'] 0 "sentinel pid matches 0 windows"
        Assert-True ($parsed['monitor_count'] -ge 0) "monitor_count >= 0"
        Assert-True ($parsed['input_desktop_accessible'] -is [bool]) "input_desktop_accessible is bool"
    }

    Invoke-Control 'nr7_fg_pid_error_and_nr14_exact_rect_stability_collision' {
        # NR7: Foreground HWND with unreadable PID (pid=0) must fail closed, never silently report foreground_in_target_tree=false with ok=true
        $fgErrPath = Join-Path $scratchDir 'selftest-fg-pid-err.json'
        @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            foreground_hwnd          = '0x9001'
            windows                  = @(
                @{
                    hwnd        = '0x9001'
                    pid         = 0
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 0; top = 0; right = 400; bottom = 400 }
                }
            )
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $fgErrPath -Encoding UTF8
        $fgRes = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $fgErrPath)
        Assert-True ($fgRes.ExitCode -ne 0) "foreground pid=0 must exit nonzero"
        $fgJson = $fgRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $fgJson['ok'] $false "foreground pid=0 ok=false"
        Assert-Equal $fgJson['error'] 'INCOMPLETE_WIN32_SNAPSHOT' "foreground pid=0 error enum"
        Assert-True ($fgJson['incomplete_reasons'] -contains 'PID_READ_ERROR') "foreground pid=0 reports PID_READ_ERROR"

        # NR14: Exact 1px vertical shift (10,20,110,120) vs (10,21,110,121) that collided under old bit-packed XOR (683628)
        $win32Type = ('Bh07NativeObserver.Win32V3' -as [type])
        if ($null -eq $win32Type) {
            $null = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'after_open', '-TargetPids', '2147483646')
            # Extract C# type definition into current process to call ArePassesConsistent directly
            $obsText = Get-Content -LiteralPath $observerPath -Raw -Encoding UTF8
            $mCs = [regex]::Match($obsText, "(?ms)\`$csharp = @'\r?\n(.*?)\r?\n'@")
            Assert-True $mCs.Success "C# block extracted"
            Add-Type -TypeDefinition $mCs.Groups[1].Value -Language CSharp
            $win32Type = ('Bh07NativeObserver.Win32V3' -as [type])
        }
        Assert-True ($null -ne $win32Type) "Bh07NativeObserver.Win32V3 compiled"
        $entryType = ('Bh07NativeObserver.WindowGeomEntry' -as [type])
        $listType = [System.Collections.Generic.List[Bh07NativeObserver.WindowGeomEntry]]
        $p1 = $listType::new()
        $e1 = [Activator]::CreateInstance($entryType)
        $e1.Hwnd = 0x1234; $e1.ZOrder = 0; $e1.Visible = $true; $e1.Iconic = $false; $e1.HasRect = $true
        $e1.Left = 10; $e1.Top = 20; $e1.Right = 110; $e1.Bottom = 120
        $p1.Add($e1)

        $p2 = $listType::new()
        $e2 = [Activator]::CreateInstance($entryType)
        $e2.Hwnd = 0x1234; $e2.ZOrder = 0; $e2.Visible = $true; $e2.Iconic = $false; $e2.HasRect = $true
        $e2.Left = 10; $e2.Top = 21; $e2.Right = 110; $e2.Bottom = 121
        $p2.Add($e2)

        $stableSame = [Bh07NativeObserver.Win32V3]::ArePassesConsistent($p1, $p1, [long]0x1234)
        $stableShifted = [Bh07NativeObserver.Win32V3]::ArePassesConsistent($p1, $p2, [long]0x1234)
        Assert-Equal $stableSame $true "identical pass1/pass2 is stable"
        Assert-Equal $stableShifted $false "1px vertical shift (10,20,110,120 vs 10,21,110,121) MUST detect instability"
    }

    Invoke-Control 'nr7_observer_win32_read_errors_and_enum_cap_fail_closed' {
        # Visible non-iconic non-target window with dwm_attr_ok=false must fail closed (never treated as verified uncloaked)
        $dwmErrPath = Join-Path $scratchDir 'selftest-dwm-err.json'
        @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            foreground_hwnd          = '0x1001'
            windows                  = @(
                @{
                    hwnd        = '0x9001'
                    pid         = 9001
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    dwm_attr_ok = $false
                    rect        = @{ left = 0; top = 0; right = 500; bottom = 500 }
                },
                @{
                    hwnd        = '0x1001'
                    pid         = 1001
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 0; top = 0; right = 800; bottom = 600 }
                }
            )
        } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $dwmErrPath -Encoding UTF8
        $dwmRes = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $dwmErrPath)
        Assert-True ($dwmRes.ExitCode -ne 0) "dwm error must exit nonzero"
        $dwmJson = $dwmRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $dwmJson['ok'] $false "dwm error ok=false"
        Assert-Equal $dwmJson['error'] 'INCOMPLETE_WIN32_SNAPSHOT' "dwm error enum"
        Assert-Equal $dwmJson['data_complete'] $false "dwm error data_complete=false"
        Assert-True ($dwmJson['non_target_dwm_errors'] -ge 1) "non_target_dwm_errors >= 1"
        Assert-True ($dwmJson['incomplete_reasons'] -contains 'DWM_ATTR_ERROR') "reason DWM_ATTR_ERROR"

        # Visible non-iconic non-target window with unreadable rect (null) must fail closed
        $rectErrPath = Join-Path $scratchDir 'selftest-rect-err.json'
        @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            windows                  = @(
                @{
                    hwnd        = '0x9001'
                    pid         = 9001
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = $null
                },
                @{
                    hwnd        = '0x1001'
                    pid         = 1001
                    visible     = $true
                    iconic      = $false
                    zoomed      = $false
                    dwm_cloaked = $false
                    rect        = @{ left = 0; top = 0; right = 800; bottom = 600 }
                }
            )
        } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $rectErrPath -Encoding UTF8
        $rectRes = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $rectErrPath)
        Assert-True ($rectRes.ExitCode -ne 0) "rect error must exit nonzero"
        $rectJson = $rectRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $rectJson['ok'] $false "rect error ok=false"
        Assert-Equal $rectJson['error'] 'INCOMPLETE_WIN32_SNAPSHOT' "rect error enum"
        Assert-True ($rectJson['non_target_rect_errors'] -ge 1) "non_target_rect_errors >= 1"

        # PID read error and callback exception counters must fail closed
        $pidErrPath = Join-Path $scratchDir 'selftest-pid-err.json'
        @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            pid_read_errors          = 1
            callback_exceptions      = 1
            windows                  = @()
        } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $pidErrPath -Encoding UTF8
        $pidRes = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $pidErrPath)
        Assert-True ($pidRes.ExitCode -ne 0) "pid/callback err nonzero"
        $pidJson = $pidRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $pidJson['ok'] $false "pid/callback err ok=false"
        Assert-Equal $pidJson['error'] 'INCOMPLETE_WIN32_SNAPSHOT' "pid/callback err enum"
        Assert-True ($pidJson['incomplete_reasons'] -contains 'PID_READ_ERROR') "PID_READ_ERROR"
        Assert-True ($pidJson['incomplete_reasons'] -contains 'CALLBACK_EXCEPTION') "CALLBACK_EXCEPTION"

        # Enum cap > 4096 must fail closed as ENUM_CAPPED
        $capList = [System.Collections.Generic.List[object]]::new()
        for ($k = 0; $k -lt 4097; $k++) {
            [void]$capList.Add(@{
                hwnd        = ('0x{0:X8}' -f (0x10000 + $k))
                pid         = 9001
                visible     = $false
                iconic      = $false
                zoomed      = $false
                dwm_cloaked = $false
                rect        = $null
            })
        }
        $capPath = Join-Path $scratchDir 'selftest-enum-cap.json'
        @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            windows                  = $capList.ToArray()
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $capPath -Encoding UTF8
        $capRes = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $capPath)
        Assert-True ($capRes.ExitCode -ne 0) "enum cap nonzero"
        $capJson = $capRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $capJson['ok'] $false "enum cap ok=false"
        Assert-Equal $capJson['error'] 'ENUM_CAPPED' "enum cap enum"
        Assert-Equal $capJson['enum_capped'] $true "enum_capped=true"
        Assert-Equal $capJson['data_complete'] $false "data_complete=false"
    }

    Invoke-Control 'nr8_observer_zorder_cloaked_target_and_lock_unknown' {
        # Cloaked visible target must NOT count as effectively shown or compute occlusion; out-of-order z_order_index must sort properly
        $zPath = Join-Path $scratchDir 'selftest-nr8.json'
        @{
            target_pids              = @(1001, 1002)
            input_desktop_accessible = $null
            monitor_count            = 1
            foreground_hwnd          = '0x1001'
            monitors                 = @(
                @{ monitor_rect = @{ left = 0; top = 0; right = 1920; bottom = 1080 } }
            )
            windows                  = @(
                @{
                    hwnd          = '0x1001'
                    pid           = 1001
                    z_order_index = 2
                    visible       = $true
                    iconic        = $false
                    zoomed        = $false
                    dwm_cloaked   = $false
                    rect          = @{ left = 0; top = 0; right = 800; bottom = 600 }
                },
                @{
                    hwnd          = '0x9001'
                    pid           = 9001
                    z_order_index = 1
                    visible       = $true
                    iconic        = $false
                    zoomed        = $false
                    dwm_cloaked   = $false
                    rect          = @{ left = 0; top = 0; right = 400; bottom = 300 }
                },
                @{
                    hwnd          = '0x1002'
                    pid           = 1002
                    z_order_index = 3
                    visible       = $true
                    iconic        = $false
                    zoomed        = $false
                    dwm_cloaked   = $true
                    rect          = @{ left = 0; top = 0; right = 800; bottom = 600 }
                }
            )
        } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $zPath -Encoding UTF8
        $zRes = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $zPath)
        Assert-Equal $zRes.ExitCode 0 "nr8 exit 0"
        $zj = $zRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $zj['occlusion_geometry_mode'] 'window_rect_bounding_box' "geometry mode documented"
        Assert-Equal $zj['input_desktop_status'] 'unknown' "null desktop => unknown"
        Assert-Equal $zj['screen_locked_suspected'] $null "null desktop => null lock"
        Assert-Equal $zj['ws_visible_hwnd_count'] 2 "both target hwnds have WS_VISIBLE"
        Assert-Equal $zj['effectively_shown_hwnd_count'] 1 "only uncloaked target is effectively shown"
        Assert-Equal $zj['visible_hwnd_count'] 1 "visible_hwnd_count excludes cloaked target"

        $t1 = $zj['windows'] | Where-Object { $_['hwnd'] -eq '0x00001001' } | Select-Object -First 1
        Assert-Equal $t1['ws_visible'] $true "t1 ws_visible"
        Assert-Equal $t1['effectively_shown'] $true "t1 effectively_shown"
        Assert-Equal $t1['occluding_window_count'] 1 "0x9001 z=1 is above 0x1001 z=2 even when listed second"

        $t2 = $zj['windows'] | Where-Object { $_['hwnd'] -eq '0x00001002' } | Select-Object -First 1
        Assert-Equal $t2['ws_visible'] $true "t2 ws_visible"
        Assert-Equal $t2['effectively_shown'] $false "t2 cloaked => not effectively shown"
        Assert-Equal $t2['occluding_window_count'] 0 "t2 cloaked => no occlusion computed"

        # Unstable snapshot during enumeration must fail closed
        $unstablePath = Join-Path $scratchDir 'selftest-unstable.json'
        @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            snapshot_stable          = $false
            windows                  = @()
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $unstablePath -Encoding UTF8
        $uRes = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $unstablePath)
        Assert-True ($uRes.ExitCode -ne 0) "unstable snapshot nonzero"
        $uj = $uRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $uj['ok'] $false "unstable snapshot ok=false"
        Assert-Equal $uj['error'] 'INCOMPLETE_WIN32_SNAPSHOT' "unstable error enum"
        Assert-True ($uj['incomplete_reasons'] -contains 'SNAPSHOT_Z_ORDER_CHANGED') "reason SNAPSHOT_Z_ORDER_CHANGED"
    }

    Invoke-Control 'runner_dry_run_default_and_software_baseline_plan_and_driver' {
        $res = Invoke-PwshScript -ScriptPath $reproPath -Arguments @('-Cases', 'default-baseline,software-baseline', '-Repeat', '2', '-Interleaved', '-DryRun')
        Assert-Equal $res.ExitCode 0 "dry run exit 0"
        Assert-Equal $res.StdErr '' "dry run no stderr"
        $plan = $res.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $plan['ok'] $true "plan ok"
        Assert-Equal $plan['dry_run'] $true "dry_run true"
        Assert-Equal $plan['repeat'] 2 "repeat 2"
        Assert-Equal $plan['order'] 'interleaved' "interleaved"
        Assert-Equal $plan['base_url'] 'http://127.0.0.1:8088' "loopback base_url"
        Assert-Equal $plan['sample_interval_ms'] 500 "500ms interval"
        Assert-Equal $plan['planned_runs'].Count 4 "4 planned runs"

        $expectedOrder = @('default-baseline', 'software-baseline', 'default-baseline', 'software-baseline')
        for ($i = 0; $i -lt 4; $i++) {
            $run = $plan['planned_runs'][$i]
            Assert-Equal $run['case'] $expectedOrder[$i] "interleaved case $i"
            Assert-Equal $run['focus_mode'] 'baseline' "focus_mode always baseline"
            Assert-True ($run['driver_path'] -like '.build/bh07-firefox-native-repro/*') "driver under .build"
            Assert-True ($run['output_json_path'] -like '.build/bh07-firefox-native-repro/*') "output json under .build"
            Assert-True ($run['config_path'] -like '.build/bh07-firefox-native-repro/*-config.json') "per-run validated config path under .build"
            Assert-Equal $run['open_argv'][0] 'npx.cmd' "open uses npx.cmd"
            Assert-Equal $run['open_argv'][1] '--no-install' "open uses --no-install"
            Assert-Equal $run['open_argv'][2] 'playwright-cli' "open uses playwright-cli"
            Assert-True ($run['open_argv'] -contains '--browser=firefox') "open browser firefox"
            Assert-True ($run['open_argv'] -contains '--headed') "open headed"
            Assert-Equal $run['run_code_argv'][4] 'run-code' "run-code verb"
            Assert-Equal $run['close_argv'][4] 'close' "close verb"
            if ($expectedOrder[$i] -eq 'default-baseline') {
                Assert-Equal $run['render_mode'] 'default' "default render_mode"
            } else {
                Assert-Equal $run['render_mode'] 'software' "software render_mode"
            }
        }

        Import-ScriptFunctionsFromAst -ScriptPath $reproPath -FunctionNames @('New-ReproDriverText')
        $origLines = (Get-Content -LiteralPath $probePath -Raw -Encoding UTF8) -split "`r?`n"
        $softDriver = New-ReproDriverText -ProbeSource (Get-Content -LiteralPath $probePath -Raw -Encoding UTF8) -RenderMode 'software' -OutDirForward '.build/bh07-firefox-native-repro/inv-test' -RunId 'run-02-software-baseline'
        Assert-True (-not ($softDriver.TrimEnd().EndsWith(';'))) "driver must not end with semicolon"
        $softLines = $softDriver -split "`n"
        Assert-Equal $softLines.Count $origLines.Count "line count identical"
        $diffCount = 0
        for ($idx = 0; $idx -lt $origLines.Count; $idx++) {
            if ($origLines[$idx] -cne $softLines[$idx]) { $diffCount++ }
        }
        Assert-Equal $diffCount 4 "software-baseline changes exactly 4 lines"
        Assert-True ($softDriver.Contains("const RENDER_MODE = 'software';")) "RENDER_MODE substituted"
        Assert-True ($softDriver.Contains('".build/bh07-firefox-native-repro/inv-test/run-02-software-baseline-home.png"')) "JSON-encoded home screenshot"

        $defDriver = New-ReproDriverText -ProbeSource (Get-Content -LiteralPath $probePath -Raw -Encoding UTF8) -RenderMode 'default' -OutDirForward '.build/bh07-firefox-native-repro/inv-test' -RunId 'run-01-default-baseline'
        $defLines = $defDriver -split "`n"
        $defDiffCount = 0
        for ($idx = 0; $idx -lt $origLines.Count; $idx++) {
            if ($origLines[$idx] -cne $defLines[$idx]) { $defDiffCount++ }
        }
        Assert-Equal $defDiffCount 3 "default-baseline changes exactly 3 lines"

        $singleRes = Invoke-PwshScript -ScriptPath $reproPath -Arguments @('-Cases', 'default-baseline', '-Repeat', '1', '-DryRun')
        Assert-Equal $singleRes.ExitCode 0 "single dry run exit 0"
        $singlePlan = $singleRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $singlePlan['cases'].Count 1 "single cases array preserved"
        Assert-Equal $singlePlan['planned_runs'].Count 1 "single planned_runs array preserved"

        $groupedRes = Invoke-PwshScript -ScriptPath $reproPath -Arguments @('-Cases', 'default-baseline,software-baseline', '-Repeat', '2', '-Order', 'grouped', '-DryRun')
        Assert-Equal $groupedRes.ExitCode 0 "grouped dry run exit 0"
        $groupedPlan = $groupedRes.StdOut | ConvertFrom-Json -AsHashtable
        $groupedOrder = @($groupedPlan['planned_runs'] | ForEach-Object { $_['case'] }) -join ','
        Assert-Equal $groupedOrder 'default-baseline,default-baseline,software-baseline,software-baseline' "grouped order"
    }

    Invoke-Control 'runner_guard_rejections_fail_closed_exact_enums' {
        $badInvocations = @(
            @{ Argv = @('-Cases', 'default-bring_to_front', '-DryRun'); Expected = 'GUARD_INVALID_CASE' },
            @{ Argv = @('-Cases', 'chromium', '-DryRun'); Expected = 'GUARD_INVALID_CASE' },
            @{ Argv = @('-Cases', 'default-baseline,default-baseline', '-DryRun'); Expected = 'GUARD_INVALID_CASE' },
            @{ Argv = @('-Cases', 'default-baseline', 'software-baseline', '-Interleaved', '-DryRun'); Expected = 'GUARD_INVALID_REPEAT' },
            @{ Argv = @('-Repeat', '0', '-DryRun'); Expected = 'GUARD_INVALID_REPEAT' },
            @{ Argv = @('-Repeat', '11', '-DryRun'); Expected = 'GUARD_INVALID_REPEAT' },
            @{ Argv = @('-Repeat', 'abc', '-DryRun'); Expected = 'GUARD_INVALID_REPEAT' },
            @{ Argv = @('-Order', 'random', '-DryRun'); Expected = 'GUARD_INVALID_ORDER' },
            @{ Argv = @('-BaseUrl', 'http://localhost:8088', '-DryRun'); Expected = 'GUARD_NON_LOOPBACK_BASE_URL' },
            @{ Argv = @('-BaseUrl', 'https://127.0.0.1:8088', '-DryRun'); Expected = 'GUARD_NON_LOOPBACK_BASE_URL' },
            @{ Argv = @('-BaseUrl', 'http://127.0.0.1:8089', '-DryRun'); Expected = 'GUARD_NON_LOOPBACK_BASE_URL' },
            @{ Argv = @('-BaseUrl', 'http://evil.invalid:8088', '-DryRun'); Expected = 'GUARD_NON_LOOPBACK_BASE_URL' },
            @{ Argv = @('-BaseUrl', 'http://user@127.0.0.1:8088', '-DryRun'); Expected = 'GUARD_NON_LOOPBACK_BASE_URL' },
            @{ Argv = @('-BaseUrl', 'http://127.0.0.1:8088/extra', '-DryRun'); Expected = 'GUARD_NON_LOOPBACK_BASE_URL' },
            @{ Argv = @('-BaseUrl', 'http://127.0.0.1:8088/#frag', '-DryRun'); Expected = 'GUARD_NON_LOOPBACK_BASE_URL' },
            @{ Argv = @('-OutDir', 'docs/reviews/bh07', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-OutDir', '../outside', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-OutDir', '.build/qa-%TEMP%/run', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-OutDir', '.build/qa^b/run', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-OutDir', '.build/qa!b/run', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-OutDir', '.build/qa&b/run', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-OutDir', '.build/qa|b/run', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-OutDir', '.build/qa<b/run', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-OutDir', '.build/qa>b/run', '-DryRun'); Expected = 'GUARD_INVALID_OUT_DIR' },
            @{ Argv = @('-SampleIntervalMs', '50', '-DryRun'); Expected = 'GUARD_INVALID_SAMPLE_INTERVAL' },
            @{ Argv = @('-MaxSamples', '0', '-DryRun'); Expected = 'GUARD_INVALID_MAX_SAMPLES' },
            @{ Argv = @('-MaxSamples', '1000', '-DryRun'); Expected = 'GUARD_INVALID_MAX_SAMPLES' },
            @{ Argv = @('-MaxWindows', '999', '-DryRun'); Expected = 'GUARD_INVALID_MAX_WINDOWS' },
            @{ Argv = @('-CaseTimeoutSeconds', '5', '-DryRun'); Expected = 'GUARD_INVALID_CASE_TIMEOUT' },
            @{ Argv = @('-ProbePath', 'evil.js', '-DryRun'); Expected = 'GUARD_UNEXPECTED_ARGS' },
            @{ Argv = @('-ObserverPath', 'evil.ps1', '-DryRun'); Expected = 'GUARD_UNEXPECTED_ARGS' },
            @{ Argv = @('-SoftwareConfigPath', 'evil.json', '-DryRun'); Expected = 'GUARD_UNEXPECTED_ARGS' }
        )
        foreach ($tc in $badInvocations) {
            $r = Invoke-PwshScript -ScriptPath $reproPath -Arguments $tc.Argv
            Assert-True ($r.ExitCode -ne 0) "Expected nonzero exit for $($tc.Argv -join ' ')"
            Assert-Equal $r.StdErr '' "Expected no raw stderr for $($tc.Argv -join ' ')"
            $j = $r.StdOut | ConvertFrom-Json -AsHashtable
            Assert-Equal $j['ok'] $false "Expected ok=false for $($tc.Argv -join ' ')"
            Assert-Equal $j['error'] $tc.Expected "Expected exact enum for $($tc.Argv -join ' ')"
        }
    }

    Invoke-Control 'nr1_pid_session_binding_ambiguity_and_timestamp' {
        Import-ScriptFunctionsFromAst -ScriptPath $commonPath -FunctionNames @('Select-PlaywrightFirefoxPids', 'Test-MsPlaywrightFirefoxPath', 'Update-TrackedFirefoxPids')
        $openUtc = [datetime]::SpecifyKind([datetime]'2026-11-30T13:00:00', [System.DateTimeKind]::Utc)
        $expectedCache = 'C:\Users\u\AppData\Local\ms-playwright'

        Assert-True (Test-MsPlaywrightFirefoxPath -ExePath 'C:\Users\u\AppData\Local\ms-playwright\firefox-1553\firefox\firefox.exe' -ExpectedCacheRoot $expectedCache) "valid cache path"
        Assert-True (-not (Test-MsPlaywrightFirefoxPath -ExePath 'C:\Temp\ms-playwright\firefox-1553\firefox\firefox.exe' -ExpectedCacheRoot $expectedCache)) "wrong cache dir rejected"
        Assert-True (-not (Test-MsPlaywrightFirefoxPath -ExePath 'C:\Users\u\AppData\Local\ms-playwright\..\other\firefox.exe' -ExpectedCacheRoot $expectedCache)) "dotdot rejected"

        $sessionA = 'bh07-ff-runA'
        $before = @(
            [pscustomobject]@{ ProcessId = 10; ParentProcessId = 1; Name = 'pwsh.exe'; ExecutablePath = 'C:\Program Files\PowerShell\7\pwsh.exe'; CommandLine = 'pwsh'; CreationTimeUtc = $openUtc.AddMinutes(-20) },
            [pscustomobject]@{ ProcessId = 90; ParentProcessId = 10; Name = 'node.exe'; ExecutablePath = 'C:\Program Files\nodejs\node.exe'; CommandLine = 'node old-daemon'; CreationTimeUtc = $openUtc.AddMinutes(-10) },
            [pscustomobject]@{ ProcessId = 100; ParentProcessId = 90; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddMinutes(-10) }
        )

        # Two roots in same cache, -1s root, non-Firefox pre-existing ancestor child, external root FIRST, owned root SECOND
        $after = @(
            $before[0], $before[1], $before[2],
            # Child of pre-existing node.exe (intermediate non-Firefox ancestor!)
            [pscustomobject]@{ ProcessId = 101; ParentProcessId = 90; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddSeconds(1) },
            # Created -1s before openUtc
            [pscustomobject]@{ ProcessId = 200; ParentProcessId = 50; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddSeconds(-1) },
            # External root in SAME cache appearing FIRST (another parallel Playwright session)
            [pscustomobject]@{ ProcessId = 250; ParentProcessId = 1; Name = 'node.exe'; ExecutablePath = 'C:\Program Files\nodejs\node.exe'; CommandLine = 'playwright-cli -s=other-session'; CreationTimeUtc = $openUtc.AddMilliseconds(100) },
            [pscustomobject]@{ ProcessId = 251; ParentProcessId = 250; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddMilliseconds(200) },
            # Owned launcher -> cli -> daemon -> firefox 300 + child 301 appearing SECOND
            [pscustomobject]@{ ProcessId = 500; ParentProcessId = 10; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = "npx.cmd -s=$sessionA"; CreationTimeUtc = $openUtc.AddMilliseconds(50) },
            [pscustomobject]@{ ProcessId = 501; ParentProcessId = 500; Name = 'node.exe'; ExecutablePath = 'C:\Program Files\nodejs\node.exe'; CommandLine = "node playwright -s=$sessionA"; CreationTimeUtc = $openUtc.AddMilliseconds(150) },
            [pscustomobject]@{ ProcessId = 300; ParentProcessId = 501; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddMilliseconds(300) },
            [pscustomobject]@{ ProcessId = 301; ParentProcessId = 300; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox -contentproc'; CreationTimeUtc = $openUtc.AddMilliseconds(400) }
        )

        $launcherMapA = @{
            500 = $openUtc.AddMilliseconds(50)
            501 = $openUtc.AddMilliseconds(150)
        }
        $selected = Select-PlaywrightFirefoxPids -BeforeProcesses $before -AfterProcesses $after -OpenStartedUtc $openUtc -ExpectedCacheRoot $expectedCache -OwnedLauncherMap $launcherMapA -SessionName $sessionA
        Assert-Equal $selected.ambiguous $false "not ambiguous"
        Assert-Equal ($selected.pids -join ',') '300,301' "only owned session tree selected"
        Assert-Equal ($selected.root_pids -join ',') '300' "only owned root 300"

        # NR1/NR9: Isolated -1s cutoff test: parent 500 (-2s) precedes child 200 (-1s) so ONLY cutoff excludes 200
        $cutoffOnlyAfter = @(
            $before[0],
            [pscustomobject]@{ ProcessId = 500; ParentProcessId = 10; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = "npx.cmd -s=$sessionA"; CreationTimeUtc = $openUtc.AddSeconds(-2) },
            [pscustomobject]@{ ProcessId = 200; ParentProcessId = 500; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddSeconds(-1) }
        )
        $cutoffRes = Select-PlaywrightFirefoxPids -BeforeProcesses $before -AfterProcesses $cutoffOnlyAfter -OpenStartedUtc $openUtc -ExpectedCacheRoot $expectedCache -OwnedLauncherMap @{ 500 = $openUtc.AddSeconds(-2) } -SessionName $sessionA
        Assert-Equal $cutoffRes.pids.Count 0 "isolated -1s cutoff candidate must be excluded"

        # NR11: Launcher PID reused with mismatched creation time must NOT anchor new Firefox root
        $reusedLauncherAfter = @(
            $before[0],
            [pscustomobject]@{ ProcessId = 500; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'unrelated'; CreationTimeUtc = $openUtc.AddSeconds(10) },
            [pscustomobject]@{ ProcessId = 310; ParentProcessId = 500; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddSeconds(11) }
        )
        $reusedLauncherRes = Select-PlaywrightFirefoxPids -BeforeProcesses $before -AfterProcesses $reusedLauncherAfter -OpenStartedUtc $openUtc -ExpectedCacheRoot $expectedCache -OwnedLauncherMap @{ 500 = $openUtc.AddMilliseconds(50) } -SessionName $sessionA
        Assert-Equal $reusedLauncherRes.pids.Count 0 "launcher PID reuse (different CreationTimeUtc) must not claim child firefox"

        # NR11: Reversed parent-child causality (parent born AFTER child) must fail closed
        $reversedEdgeAfter = @(
            $before[0],
            [pscustomobject]@{ ProcessId = 500; ParentProcessId = 10; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'npx'; CreationTimeUtc = $openUtc.AddSeconds(5) },
            [pscustomobject]@{ ProcessId = 300; ParentProcessId = 500; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddSeconds(2) }
        )
        $reversedRes = Select-PlaywrightFirefoxPids -BeforeProcesses $before -AfterProcesses $reversedEdgeAfter -OpenStartedUtc $openUtc -ExpectedCacheRoot $expectedCache -OwnedLauncherMap @{ 500 = $openUtc.AddSeconds(5) } -SessionName $sessionA
        Assert-Equal $reversedRes.pids.Count 0 "child created before parent (parentCreated > childCreated) rejected"

        # NR11: Reversed parent-child timestamp on Firefox child edge (child born before root) must exclude child
        $reversedChildAfter = @(
            $before[0],
            [pscustomobject]@{ ProcessId = 500; ParentProcessId = 10; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'npx'; CreationTimeUtc = $openUtc.AddSeconds(1) },
            [pscustomobject]@{ ProcessId = 300; ParentProcessId = 500; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddSeconds(4) },
            [pscustomobject]@{ ProcessId = 301; ParentProcessId = 300; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddSeconds(2) }
        )
        $revChildRes = Select-PlaywrightFirefoxPids -BeforeProcesses $before -AfterProcesses $reversedChildAfter -OpenStartedUtc $openUtc -ExpectedCacheRoot $expectedCache -OwnedLauncherMap @{ 500 = $openUtc.AddSeconds(1) } -SessionName $sessionA
        Assert-Equal ($revChildRes.pids -join ',') '300' "firefox child created before firefox parent excluded"

        # Two unlinked/ambiguous roots (or two linked roots) must be rejected as ambiguous
        $ambigAfter = @(
            $before[0],
            [pscustomobject]@{ ProcessId = 500; ParentProcessId = 10; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'npx'; CreationTimeUtc = $openUtc.AddMilliseconds(50) },
            [pscustomobject]@{ ProcessId = 300; ParentProcessId = 500; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddMilliseconds(200) },
            [pscustomobject]@{ ProcessId = 302; ParentProcessId = 500; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddMilliseconds(250) }
        )
        $ambigRes = Select-PlaywrightFirefoxPids -BeforeProcesses $before -AfterProcesses $ambigAfter -OpenStartedUtc $openUtc -ExpectedCacheRoot $expectedCache -OwnedLauncherMap @{ 500 = $openUtc.AddMilliseconds(50) } -SessionName $sessionA
        Assert-Equal $ambigRes.ambiguous $true "two independent roots under launcher => ambiguous"
        Assert-Equal $ambigRes.pids.Count 0 "ambiguous returns 0 pids"

        # PID reuse, reversed late child, and late competing root detection via Update-TrackedFirefoxPids
        $trackedMap = @{
            300 = $openUtc.AddMilliseconds(300)
            301 = $openUtc.AddMilliseconds(400)
        }
        $laterProcs = @(
            [pscustomobject]@{ ProcessId = 500; ParentProcessId = 10; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'npx'; CreationTimeUtc = $openUtc.AddMilliseconds(50) },
            [pscustomobject]@{ ProcessId = 300; ParentProcessId = 501; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CreationTimeUtc = $openUtc.AddMilliseconds(300) },
            # 301 was reused by an unrelated process with newer CreationTimeUtc and wrong path!
            [pscustomobject]@{ ProcessId = 301; ParentProcessId = 1; Name = 'firefox.exe'; ExecutablePath = 'C:\Program Files\Mozilla Firefox\firefox.exe'; CreationTimeUtc = $openUtc.AddSeconds(5) },
            # 302 is a valid late child spawned by 300
            [pscustomobject]@{ ProcessId = 302; ParentProcessId = 300; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CreationTimeUtc = $openUtc.AddSeconds(2) },
            # 303 has reversed CreationTimeUtc (< parent 300's CreationTimeUtc) -> must NOT be tracked!
            [pscustomobject]@{ ProcessId = 303; ParentProcessId = 300; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CreationTimeUtc = $openUtc.AddMilliseconds(100) }
        )
        $updatedTrack = Update-TrackedFirefoxPids -TrackedPidMap $trackedMap -CurrentProcesses $laterProcs -OpenStartedUtc $openUtc -ExpectedCacheRoot $expectedCache -BeforeProcesses $before -OwnedLauncherMap @{ 500 = $openUtc.AddMilliseconds(50) } -SessionName $sessionA
        Assert-Equal $updatedTrack.reused_detected $true "reused PID detected"
        Assert-Equal $updatedTrack.ambiguous_detected $false "no competing second root yet"
        Assert-Equal ($updatedTrack.active_pids -join ',') '300,302' "reused 301 and reversed-timestamp 303 dropped, late child 302 tracked"

        # NR11: Late competing second root appearing during polling must set ambiguous_detected=$true
        $laterAmbigProcs = @(
            $laterProcs[0], $laterProcs[1], $laterProcs[3],
            [pscustomobject]@{ ProcessId = 309; ParentProcessId = 500; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CreationTimeUtc = $openUtc.AddSeconds(3) }
        )
        $updatedAmbig = Update-TrackedFirefoxPids -TrackedPidMap @{ 300 = $openUtc.AddMilliseconds(300) } -CurrentProcesses $laterAmbigProcs -OpenStartedUtc $openUtc -ExpectedCacheRoot $expectedCache -BeforeProcesses $before -OwnedLauncherMap @{ 500 = $openUtc.AddMilliseconds(50) } -SessionName $sessionA
        Assert-Equal $updatedAmbig.ambiguous_detected $true "late competing root detected in Update-TrackedFirefoxPids"

        # NR11: >64 Firefox children sets pids_capped=$true in BOTH Select and Update
        $capProcs = [System.Collections.Generic.List[object]]::new()
        [void]$capProcs.Add($before[0])
        [void]$capProcs.Add([pscustomobject]@{ ProcessId = 500; ParentProcessId = 10; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'npx'; CreationTimeUtc = $openUtc.AddMilliseconds(50) })
        [void]$capProcs.Add([pscustomobject]@{ ProcessId = 300; ParentProcessId = 500; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CreationTimeUtc = $openUtc.AddMilliseconds(200) })
        for ($idx = 1; $idx -le 65; $idx++) {
            [void]$capProcs.Add([pscustomobject]@{ ProcessId = (1000 + $idx); ParentProcessId = 300; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CreationTimeUtc = $openUtc.AddMilliseconds(300 + $idx) })
        }
        $capSelectRes = Select-PlaywrightFirefoxPids -BeforeProcesses $before -AfterProcesses $capProcs.ToArray() -OpenStartedUtc $openUtc -ExpectedCacheRoot $expectedCache -OwnedLauncherMap @{ 500 = $openUtc.AddMilliseconds(50) } -SessionName $sessionA
        Assert-Equal $capSelectRes.pids_capped $true ">64 PIDs marks pids_capped=true in Select-PlaywrightFirefoxPids"
        $capUpdateRes = Update-TrackedFirefoxPids -TrackedPidMap @{ 300 = $openUtc.AddMilliseconds(200) } -CurrentProcesses $capProcs.ToArray() -OpenStartedUtc $openUtc -ExpectedCacheRoot $expectedCache -BeforeProcesses $before -OwnedLauncherMap @{ 500 = $openUtc.AddMilliseconds(50) } -SessionName $sessionA
        Assert-Equal $capUpdateRes.pids_capped $true ">64 PIDs marks pids_capped=true in Update-TrackedFirefoxPids"
    }

    Invoke-Control 'nr2_nr3_nr4_nr5_nr6_live_runner_end_to_end_behaviors' {
        Import-ScriptFunctionsFromAst -ScriptPath $commonPath -FunctionNames @(
            'Fail-Guard', 'Test-OutDirSafeAndCreateUniqueRunDir', 'Get-ExpectedPlaywrightCacheRoot',
            'Test-MsPlaywrightFirefoxPath', 'Expand-OwnedLauncherMap', 'Select-PlaywrightFirefoxPids',
            'Update-TrackedFirefoxPids', 'ConvertFrom-PlaywrightRunCodeOutput', 'Build-ObserverRollup',
            'Get-BytesSha256Hex', 'Get-TextSha256Hex', 'Write-Utf8NoBomSafe', 'Format-CmdArgument',
            'Test-SafeCmdArgument', 'Start-BoundedChildProcess', 'Complete-BoundedChildProcess',
            'Invoke-BoundedProcess', 'Invoke-ObserverSampleBounded', 'Get-LocalProcessesSnapshot',
            'Invoke-ProcessSnapshotBounded', 'Assert-WrittenFileSha256'
        )
        Import-ScriptFunctionsFromAst -ScriptPath $reproPath -FunctionNames @(
            'Invoke-ReproSchedule', 'Test-StrictSoftwareConfig', 'Test-LoopbackBaseUrl',
            'New-ReproDriverText', 'Test-ExactZeroInt', 'Test-ProbeSafetyAndOutcome'
        )

        # NR4: Strict software config validation rejects extra args/proxy/prefs
        Assert-True (Test-StrictSoftwareConfig -ConfigBytes ([System.IO.File]::ReadAllBytes($softConfigPath))) "canonical software config accepted"
        $badExtraArgsCfg = [System.Text.Encoding]::UTF8.GetBytes('{"browser":{"browserName":"firefox","launchOptions":{"headless":false,"args":["--proxy-server=http://evil"],"firefoxUserPrefs":{"gfx.webrender.software":true}}}}')
        Assert-True (-not (Test-StrictSoftwareConfig -ConfigBytes $badExtraArgsCfg)) "extra launchOptions.args rejected"
        $badExtraPrefCfg = [System.Text.Encoding]::UTF8.GetBytes('{"browser":{"browserName":"firefox","launchOptions":{"headless":false,"firefoxUserPrefs":{"gfx.webrender.software":true,"network.proxy.type":1}}}}')
        Assert-True (-not (Test-StrictSoftwareConfig -ConfigBytes $badExtraPrefCfg)) "extra firefoxUserPrefs rejected"

        # NR5: OutDir junction pointing outside .build must be rejected even for nonexistent subdir
        $juncParent = Join-Path $scratchDir 'junc-parent'
        New-Item -ItemType Directory -Force -Path $juncParent | Out-Null
        $juncLink = Join-Path $juncParent 'linked-outside'
        if (Test-Path -LiteralPath $juncLink) { [System.IO.Directory]::Delete($juncLink) }
        $juncTarget = Join-Path ([System.IO.Path]::GetTempPath()) 'bh07-junc-target-check'
        New-Item -ItemType Directory -Force -Path $juncTarget | Out-Null
        try {
            New-Item -ItemType Junction -Path $juncLink -Target $juncTarget | Out-Null
            $juncFailed = $false
            try {
                [void](Test-OutDirSafeAndCreateUniqueRunDir -RepoRoot $repoRoot -OutDir '.build/bh07-firefox-native-controls-tmp/junc-parent/linked-outside/sub' -InvocationId 'testjunc' -DryRunOnly $true)
            } catch {
                $juncFailed = $true
            }
            Assert-True $juncFailed "junction in ancestor segment must fail closed"
        } finally {
            if (Test-Path -LiteralPath $juncLink) {
                (Get-Item -LiteralPath $juncLink -Force).Delete()
            }
            if (Test-Path -LiteralPath $juncTarget) {
                Remove-Item -LiteralPath $juncTarget -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        # NR5: Path with apostrophe produces valid JS JSON-encoded literal in -DryRun and New-ReproDriverText
        $aposOut = ".build/bh07-firefox-native-controls-tmp/QA's run"
        $aposRes = Invoke-PwshScript -ScriptPath $reproPath -Arguments @('-Cases', 'default-baseline', '-Repeat', '1', '-OutDir', $aposOut, '-DryRun')
        Assert-Equal $aposRes.ExitCode 0 "apostrophe OutDir dry run ok"
        $aposPlan = $aposRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-True ($aposPlan['planned_runs'][0]['screenshots']['home'] -like "*QA's run*") "apostrophe path preserved"
        $aposDriver = New-ReproDriverText -ProbeSource (Get-Content -LiteralPath $probePath -Raw -Encoding UTF8) -RenderMode 'default' -OutDirForward "$aposOut/inv-apos" -RunId 'run-01-default-baseline'
        Assert-True ($aposDriver.Contains('".build/bh07-firefox-native-controls-tmp/QA''s run/inv-apos/run-01-default-baseline-home.png"')) "apostrophe path JSON-encoded with double quotes"
        Assert-True (-not $aposDriver.Contains("'.build/bh07-firefox-native-controls-tmp/QA's run")) "must not emit broken single-quoted JS string"

        # NR2: Two DryRun invocations generate distinct unique session names
        $d1 = (Invoke-PwshScript -ScriptPath $reproPath -Arguments @('-Cases', 'default-baseline', '-Repeat', '1', '-DryRun')).StdOut | ConvertFrom-Json -AsHashtable
        $d2 = (Invoke-PwshScript -ScriptPath $reproPath -Arguments @('-Cases', 'default-baseline', '-Repeat', '1', '-DryRun')).StdOut | ConvertFrom-Json -AsHashtable
        Assert-True ($d1['planned_runs'][0]['session'] -cne $d2['planned_runs'][0]['session']) "unique session name per invocation"

        # NR6: Isolated single-field string/type coercion traps (each tested individually!)
        $makeValidProbe = {
            @{
                diagnosticOnly   = $true
                ok               = $true
                status           = 'PASS'
                config           = @{ render_mode = 'default'; focus_mode = 'baseline'; base_origin = 'http://127.0.0.1:8088' }
                observer_summary = @{ cleaned_up = $true }
                safety_checks    = @{ auth_or_mutation_request_count = 0; auth_storage_key_count = 0; no_submit_verified = $true }
            }
        }
        $trap1 = & $makeValidProbe; $trap1['diagnosticOnly'] = 'true'
        Assert-Equal (Test-ProbeSafetyAndOutcome -ProbeResult $trap1 -ExpectedRenderMode 'default').safety_ok $false "string diagnosticOnly fails"
        $trap2 = & $makeValidProbe; $trap2['observer_summary']['cleaned_up'] = 'true'
        Assert-Equal (Test-ProbeSafetyAndOutcome -ProbeResult $trap2 -ExpectedRenderMode 'default').safety_ok $false "string cleaned_up fails"
        $trap3 = & $makeValidProbe; $trap3['safety_checks']['no_submit_verified'] = 'true'
        Assert-Equal (Test-ProbeSafetyAndOutcome -ProbeResult $trap3 -ExpectedRenderMode 'default').safety_ok $false "string no_submit_verified fails"
        $trap4 = & $makeValidProbe; $trap4['safety_checks']['auth_or_mutation_request_count'] = '0'
        Assert-Equal (Test-ProbeSafetyAndOutcome -ProbeResult $trap4 -ExpectedRenderMode 'default').safety_ok $false "string auth_or_mutation_request_count fails"
        $trap5 = & $makeValidProbe; $trap5['safety_checks']['auth_storage_key_count'] = '0'
        Assert-Equal (Test-ProbeSafetyAndOutcome -ProbeResult $trap5 -ExpectedRenderMode 'default').safety_ok $false "string auth_storage_key_count fails"
        $trap6 = & $makeValidProbe; $trap6['ok'] = 1
        Assert-Equal (Test-ProbeSafetyAndOutcome -ProbeResult $trap6 -ExpectedRenderMode 'default').probe_status 'INVALID' "int ok=1 => INVALID"

        # NR4: Post-write hash integrity check catches tampering
        $tmpHashFile = Join-Path $scratchDir 'hash-check.txt'
        Write-Utf8NoBomSafe -FilePath $tmpHashFile -Content 'original'
        Assert-WrittenFileSha256 -FilePath $tmpHashFile -ExpectedSha256 (Get-TextSha256Hex -Text 'original')
        $hashMismatchThrew = $false
        try { Assert-WrittenFileSha256 -FilePath $tmpHashFile -ExpectedSha256 ('0' * 64) } catch { $hashMismatchThrew = $true }
        Assert-True $hashMismatchThrew "Assert-WrittenFileSha256 throws on hash mismatch"

        # NR13: Real .cmd launcher round-trip preserves apostrophe + spaces, and refuses %TEMP% expansion
        $echoCmdPath = Join-Path $scratchDir 'echo-args.cmd'
        "@echo off`r`necho ARG1=[%~1]`r`necho ARG2=[%~2]`r`n" | Set-Content -LiteralPath $echoCmdPath -Encoding ASCII
        $aposArg = "--config=$aposOut/inv-test/run-01-config.json"
        $cmdOkRes = Invoke-BoundedProcess -ExePath $echoCmdPath -ArgList @('-s=bh07-test', $aposArg) -WorkDir $repoRoot -TimeoutMs 5000
        Assert-Equal $cmdOkRes.ExitCode 0 ".cmd round-trip exit 0"
        Assert-True ($cmdOkRes.Output.Contains("ARG2=[$aposArg]")) "apostrophe+space path preserved verbatim through .cmd"
        $cmdUnsafeThrew = $false
        try { [void](Invoke-BoundedProcess -ExePath $echoCmdPath -ArgList @('--config=.build/qa-%TEMP%/cfg.json') -WorkDir $repoRoot -TimeoutMs 5000) } catch { $cmdUnsafeThrew = $true }
        Assert-True $cmdUnsafeThrew ".cmd launcher rejects %TEMP% metacharacter"

        # End-to-end live runner tests using Invoke-ReproSchedule from non-repo CWD with fake launcher/observer
        $openUtcBase = [datetime]::UtcNow
        $expectedCache = if (-not [string]::IsNullOrWhiteSpace($env:PLAYWRIGHT_BROWSERS_PATH) -and $env:PLAYWRIGHT_BROWSERS_PATH -ne '0') {
            [System.IO.Path]::GetFullPath($env:PLAYWRIGHT_BROWSERS_PATH)
        } else {
            [System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'ms-playwright'))
        }

        $makeObserverOk = {
            param($StageName, $Pids, $MaxWin, $TimeoutMs)
            return [ordered]@{
                ok                        = $true
                error                     = $null
                data_complete             = $true
                incomplete_reasons        = @()
                stage                     = $StageName
                input_desktop_accessible  = $true
                input_desktop_status      = 'accessible'
                screen_locked_suspected   = $false
                monitor_count             = 1
                foreground_is_null        = $false
                foreground_in_target_tree = $true
                hwnd_count                   = 1
                visible_hwnd_count           = 1
                ws_visible_hwnd_count        = 1
                effectively_shown_hwnd_count = 1
                target_summary               = [ordered]@{
                    scope                        = 'all_target_windows_before_truncation'
                    hwnd_count                   = 1
                    ws_visible_hwnd_count        = 1
                    effectively_shown_hwnd_count = 1
                    foreground_in_target_tree    = $true
                    any_occluder                 = $false
                    any_dwm_cloaked              = $false
                    any_iconic                   = $false
                    any_zero_visible_hwnd        = $false
                }
                windows                      = @(@{ hwnd = '0x00001001'; pid = $Pids[0]; ws_visible = $true; effectively_shown = $true; iconic = $false; dwm_cloaked = $false; occluding_window_count = 0 })
            }
        }

        # Case A: Clean FAIL probe with real child process & during_probe sampling -> collection_ok=true, ok=false, verdict=FAIL, exitCode=2
        $logA = [System.Collections.Generic.List[object]]::new()
        $pwshExe = (Get-Process -Id $PID).Path
        $mockOpenState = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache; SnapCount = 0 })
        $fakeProcSnapA = {
            param([bool]$DuringOpen, [hashtable]$State)
            if (-not $State.Opened) {
                return @()
            }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'open'; CreationTimeUtc = $State.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $State.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CommandLine = 'firefox'; CreationTimeUtc = $State.SpawnedAtUtc }
            )
        }
        $failProbeJsonA = (@{
            diagnosticOnly   = $true
            ok               = $false
            status           = 'FAIL'
            failure_stage    = 'account_tab_click'
            error_code       = 'ACCOUNT_TAB_CLICK_TIMEOUT'
            config           = @{ render_mode = 'default'; focus_mode = 'baseline'; base_origin = 'http://127.0.0.1:8088' }
            observer_summary = @{ cleaned_up = $true }
            safety_checks    = @{ auth_or_mutation_request_count = 0; auth_storage_key_count = 0; no_submit_verified = $true }
        } | ConvertTo-Json -Depth 6 -Compress)
        $failScriptA = Join-Path $scratchDir 'emit-clean-fail.ps1'
        @"
Start-Sleep -Milliseconds 650
Write-Output '### Result'
Write-Output '$failProbeJsonA'
"@ | Set-Content -LiteralPath $failScriptA -Encoding UTF8

        $fakeCliA = {
            param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
            [void]$logA.Add([pscustomobject]@{ Action = $Action; WorkDir = $WorkDir; Session = $SessionName; ArgList = $ArgList })
            if ($Action -eq 'open') {
                $mockOpenState.Opened = $true
                $mockOpenState.SpawnedAtUtc = [datetime]::UtcNow
                & $Tracker 999 $mockOpenState.SpawnedAtUtc
                return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true }
            }
            if ($Action -eq 'close') {
                $mockOpenState.Opened = $false
                return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true }
            }
        }
        $startFailChildA = {
            param($ArgList, $WorkDir)
            [void]$logA.Add([pscustomobject]@{ Action = 'run-code'; WorkDir = $WorkDir; Session = 'child'; ArgList = $ArgList })
            return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $failScriptA) -WorkDir $WorkDir)
        }
        $outA = '.build/bh07-firefox-native-controls-tmp/e2e-clean-fail'
        $resA = Invoke-ReproSchedule `
            -RepoRoot $repoRoot `
            -Cases @('default-baseline') `
            -RepeatInt 1 `
            -OrderName 'grouped' `
            -OutDir $outA `
            -SampleIntervalMs 200 `
            -MaxSamples 10 `
            -MaxWindows 32 `
            -OpenTimeoutSec 10 `
            -CaseTimeoutSec 10 `
            -CloseTimeoutSec 10 `
            -ObserverTimeoutMs 2000 `
            -DryRun:$false `
            -InjectedCliRunner $fakeCliA `
            -InjectedStartRunCodeProcess $startFailChildA `
            -InjectedProcessSnapshot $fakeProcSnapA `
            -InjectedSnapshotState $mockOpenState `
            -InjectedObserverRunner $makeObserverOk
        Assert-Equal $resA.ExitCode 2 ("clean probe FAIL exits 2 (summary=" + ($resA.Summary | ConvertTo-Json -Depth 4 -Compress) + ")")
        Assert-Equal $resA.Summary['ok'] $false "clean FAIL summary.ok=false"
        Assert-Equal $resA.Summary['collection_ok'] $true "clean FAIL collection_ok=true"
        Assert-Equal $resA.Summary['verdict'] 'FAIL' "clean FAIL verdict=FAIL"
        Assert-Equal $resA.Summary['case_pass_count'] 0 "case_pass_count=0"
        Assert-Equal $resA.Summary['case_fail_count'] 1 "case_fail_count=1"
        Assert-True ($resA.Summary['runs'][0]['during_probe_sample_count'] -ge 1) "during_probe samples >= 1"
        Assert-Equal @($logA | Where-Object { $_.Action -eq 'close' }).Count 1 "close called once"
        foreach ($entry in $logA) {
            Assert-Equal $entry.WorkDir $repoRoot "all CLI actions run in repoRoot"
        }
        $openCfgArg = ($logA | Where-Object { $_.Action -eq 'open' } | Select-Object -First 1).ArgList | Where-Object { $_ -like '--config=*' } | Select-Object -First 1
        Assert-True (Test-Path -LiteralPath (Join-Path $repoRoot ($openCfgArg.Substring(9))) -PathType Leaf) "validated per-run config file exists"

        # Case B: Error BEFORE open -> close MUST NOT be called, receipt written, exit 1
        $logB = [System.Collections.Generic.List[object]]::new()
        $resB = Invoke-ReproSchedule `
            -RepoRoot $repoRoot `
            -Cases @('default-baseline') `
            -RepeatInt 1 `
            -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-err-before-open' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker) [void]$logB.Add($Action); return [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false; CleanupOk = $true } }) `
            -InjectedProcessSnapshot ({ throw 'simulated pre-open CIM failure' }) `
            -InjectedObserverRunner $makeObserverOk
        Assert-Equal $resB.ExitCode 1 "err before open exit 1"
        Assert-Equal $logB.Count 0 "neither open nor close called when pre-open failed"
        Assert-Equal $resB.Summary['collection_ok'] $false "collection_ok=false"
        Assert-True (Test-Path -LiteralPath (Join-Path $repoRoot ($resB.Summary['runs'][0]['output_json_path'])) -PathType Leaf) "receipt still written"

        # Case C: Error MID-OPEN + close throws -> close IS called, exception caught, receipt written with cleanup_ok=false
        $logC = [System.Collections.Generic.List[object]]::new()
        $resC = Invoke-ReproSchedule `
            -RepoRoot $repoRoot `
            -Cases @('default-baseline') `
            -RepeatInt 1 `
            -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-mid-open-close-err' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                [void]$logC.Add($Action)
                if ($Action -eq 'open') { return [pscustomobject]@{ ExitCode = 1; Output = 'open crash'; TimedOut = $false; CleanupOk = $true } }
                if ($Action -eq 'close') { throw 'simulated close throw' }
            }) `
            -InjectedProcessSnapshot ({ return @() }) `
            -InjectedObserverRunner $makeObserverOk
        Assert-Equal $resC.ExitCode 1 "mid-open + close throw exit 1"
        Assert-Equal ($logC -join ',') 'open,close' "close attempted after mid-open failure"
        $receiptC = (Get-Content -LiteralPath (Join-Path $repoRoot ($resC.Summary['runs'][0]['output_json_path'])) -Raw) | ConvertFrom-Json -AsHashtable
        Assert-Equal $receiptC['cleanup_ok'] $false "close failure recorded in receipt"
        Assert-Equal $receiptC['case_error'] 'OPEN_FAILED' "primary open failure preserved"

        Invoke-Control 'nr16_run_code_cleanup_flags' {
            $exitedHandle = Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-Command', 'exit 0') -WorkDir $repoRoot
            try {
                $exitedBeforeCleanup = $exitedHandle.Process.WaitForExit(5000)
            } finally {
                $exitedDone = Complete-BoundedChildProcess -Handle $exitedHandle -KillOnNotExited $true
            }
            Assert-True $exitedBeforeCleanup "fixture exited before cleanup"
            Assert-True ($exitedDone.KillAttempted -is [bool] -and -not $exitedDone.KillAttempted) "already-exited child skips kill"
            Assert-Equal $exitedDone.RootExitVerified $true "already-exited root exit verified"

            $liveHandle = Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 20') -WorkDir $repoRoot
            $liveDone = Complete-BoundedChildProcess -Handle $liveHandle -KillOnNotExited $true
            Assert-Equal $liveDone.KillAttempted $true "live child triggers kill"
            Assert-Equal $liveDone.RootExitVerified $true "live child's root exit verified after kill"
        }

        # Case D: Real hung child process bounded by CaseTimeoutSec (2s) -> terminates own hung child, collects samples, calls close, returns < 8s
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $logD = [System.Collections.Generic.List[string]]::new()
        $hungRunner = {
            param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
            [void]$logD.Add($Action)
            if ($Action -eq 'open') {
                $mockOpenState.Opened = $true
                $mockOpenState.SpawnedAtUtc = [datetime]::UtcNow
                & $Tracker 999 $mockOpenState.SpawnedAtUtc
                return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true }
            }
            if ($Action -eq 'close') {
                $mockOpenState.Opened = $false
                return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true }
            }
        }
        $startHungChildD = {
            param($ArgList, $WorkDir)
            [void]$logD.Add('run-code-start')
            return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-Command', 'Start-Sleep -Seconds 20') -WorkDir $WorkDir)
        }
        $resD = Invoke-ReproSchedule `
            -RepoRoot $repoRoot `
            -Cases @('default-baseline') `
            -RepeatInt 1 `
            -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-hung-child' `
            -SampleIntervalMs 200 -MaxSamples 50 -MaxWindows 32 -OpenTimeoutSec 10 -CaseTimeoutSec 2 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 `
            -DryRun:$false `
            -InjectedCliRunner $hungRunner `
            -InjectedStartRunCodeProcess $startHungChildD `
            -InjectedProcessSnapshot $fakeProcSnapA `
            -InjectedSnapshotState $mockOpenState `
            -InjectedObserverRunner $makeObserverOk
        $sw.Stop()
        Assert-True ($sw.Elapsed.TotalSeconds -lt 8) "hung child returned within 8s (actual=$($sw.Elapsed.TotalSeconds))"
        Assert-Equal $resD.ExitCode 1 "timeout exit 1"
        $receiptD = (Get-Content -LiteralPath (Join-Path $repoRoot ($resD.Summary['runs'][0]['output_json_path'])) -Raw) | ConvertFrom-Json -AsHashtable
        Assert-Equal $receiptD['case_error'] 'RUN_CODE_TIMEOUT' "timeout error recorded"
        Assert-Equal $receiptD['cleanup_scope']['run_code_kill_attempted'] $true "run-code kill attempted"
        Assert-Equal $receiptD['cleanup_scope']['run_code_root_exit_verified'] $true "run-code root exit verified"
        Assert-Equal $receiptD['cleanup_scope']['run_code_descendants_exit_verified'] $false "run-code descendant exit unverified"
        Assert-True ($receiptD['observer_summary']['during_probe_sample_count'] -ge 1) "during_probe samples collected before timeout"
        Assert-True ($logD -contains 'close') "close called after timeout"
        Assert-Equal $receiptD['cleanup_ok'] $true "hung child cleaned up cleanly"

        # Case E: Probe exiting in <200ms with 0 during_probe samples must fail closed
        $resE = Invoke-ReproSchedule `
            -RepoRoot $repoRoot `
            -Cases @('default-baseline') `
            -RepeatInt 1 `
            -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-zero-during' `
            -SampleIntervalMs 500 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 `
            -DryRun:$false `
            -InjectedCliRunner ({
                param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
                if ($Action -eq 'open') {
                    $mockOpenState.Opened = $true
                    $mockOpenState.SpawnedAtUtc = [datetime]::UtcNow
                    & $Tracker 999 $mockOpenState.SpawnedAtUtc
                    return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true }
                }
                if ($Action -eq 'close') {
                    $mockOpenState.Opened = $false
                    return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true }
                }
                $passOut = @{ diagnosticOnly = $true; ok = $true; status = 'PASS'; config = @{ render_mode = 'default'; focus_mode = 'baseline'; base_origin = 'http://127.0.0.1:8088' }; observer_summary = @{ cleaned_up = $true }; safety_checks = @{ auth_or_mutation_request_count = 0; auth_storage_key_count = 0; no_submit_verified = $true } }
                return [pscustomobject]@{ ExitCode = 0; Output = ("### Result`n" + ($passOut | ConvertTo-Json -Depth 6)); TimedOut = $false; CleanupOk = $true }
            }) `
            -InjectedProcessSnapshot $fakeProcSnapA `
            -InjectedSnapshotState $mockOpenState `
            -InjectedObserverRunner $makeObserverOk
        Assert-Equal $resE.ExitCode 1 "0 during_probe samples fails closed"
        Assert-Equal $resE.Summary['runs'][0]['case_error'] 'MISSING_DURING_PROBE_SAMPLES' "MISSING_DURING_PROBE_SAMPLES"
        Assert-Equal $resE.Summary['case_pass_count'] 0 "0 pass when collection incomplete"

        # Case F: Clean PASS from non-repo CWD ($env:TEMP) -> exit 0, verdict PASS, case_pass_count=1
        $passProbeJsonF = (@{
            diagnosticOnly   = $true
            ok               = $true
            status           = 'PASS'
            config           = @{ render_mode = 'software'; focus_mode = 'baseline'; base_origin = 'http://127.0.0.1:8088' }
            observer_summary = @{ cleaned_up = $true }
            safety_checks    = @{ auth_or_mutation_request_count = 0; auth_storage_key_count = 0; no_submit_verified = $true }
        } | ConvertTo-Json -Depth 6 -Compress)
        $passScriptF = Join-Path $scratchDir 'emit-clean-pass.ps1'
        @"
Start-Sleep -Milliseconds 650
Write-Output '### Result'
Write-Output '$passProbeJsonF'
"@ | Set-Content -LiteralPath $passScriptF -Encoding UTF8
        $logF = [System.Collections.Generic.List[object]]::new()
        $fakeCliF = {
            param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
            [void]$logF.Add([pscustomobject]@{ Action = $Action; WorkDir = $WorkDir; Session = $SessionName })
            if ($Action -eq 'open') {
                $mockOpenState.Opened = $true
                $mockOpenState.SpawnedAtUtc = [datetime]::UtcNow
                & $Tracker 999 $mockOpenState.SpawnedAtUtc
                return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true }
            }
            if ($Action -eq 'close') {
                $mockOpenState.Opened = $false
                return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true }
            }
        }
        $startPassChildF = {
            param($ArgList, $WorkDir)
            [void]$logF.Add([pscustomobject]@{ Action = 'run-code'; WorkDir = $WorkDir; Session = 'child' })
            return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $passScriptF) -WorkDir $WorkDir)
        }
        Push-Location ([System.IO.Path]::GetTempPath())
        try {
            $resF = Invoke-ReproSchedule `
                -RepoRoot $repoRoot `
                -Cases @('software-baseline') `
                -RepeatInt 1 `
                -OrderName 'grouped' `
                -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-clean-pass-tempcwd' `
                -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 `
                -DryRun:$false `
                -InjectedCliRunner $fakeCliF `
                -InjectedStartRunCodeProcess $startPassChildF `
                -InjectedProcessSnapshot $fakeProcSnapA `
                -InjectedSnapshotState $mockOpenState `
                -InjectedObserverRunner $makeObserverOk
        } finally {
            Pop-Location
        }
        Assert-Equal $resF.ExitCode 0 "clean PASS exits 0"
        Assert-Equal $resF.Summary['verdict'] 'PASS' "verdict PASS"
        Assert-Equal $resF.Summary['ok'] $true "summary.ok true"
        Assert-Equal $resF.Summary['case_pass_count'] 1 "case_pass_count=1"
        Assert-Equal (($logF | ForEach-Object { $_.Action } | Sort-Object -Unique) -join ',') 'close,open,run-code' "all 3 actions ran"
        foreach ($entryF in $logF) {
            Assert-Equal $entryF.WorkDir $repoRoot "all CLI actions run in repoRoot even when caller CWD is TEMP"
        }

        # Case G: Incomplete observer sample (data_complete=false) fails collection_ok -> exit 1
        $incompleteObs = {
            param($StageName, $Pids, $MaxWin, $TimeoutMs)
            return [ordered]@{
                ok = $false; error = 'INCOMPLETE_WIN32_SNAPSHOT'; data_complete = $false
                incomplete_reasons = @('DWM_ATTR_ERROR'); stage = $StageName
            }
        }
        $resG = Invoke-ReproSchedule `
            -RepoRoot $repoRoot `
            -Cases @('software-baseline') `
            -RepeatInt 1 `
            -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-incomplete-obs' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 `
            -DryRun:$false `
            -InjectedCliRunner $fakeCliA `
            -InjectedStartRunCodeProcess $startPassChildF `
            -InjectedProcessSnapshot $fakeProcSnapA `
            -InjectedSnapshotState $mockOpenState `
            -InjectedObserverRunner $incompleteObs
        Assert-Equal $resG.ExitCode 1 "incomplete observer fails closed exit 1"
        Assert-Equal $resG.Summary['collection_ok'] $false "collection_ok=false"
        Assert-Equal $resG.Summary['case_pass_count'] 0 "case_pass_count=0 when observer incomplete"
        Assert-True ($resG.Summary['runs'][0]['incomplete_sample_count'] -ge 1) "incomplete_sample_count >= 1"

        # Case H: Hung observer bounded by ObserverTimeoutMs via Invoke-BoundedProcess -> returns within deadline
        $swObs = [System.Diagnostics.Stopwatch]::StartNew()
        $hungObsScript = Join-Path $scratchDir 'hung-observer.ps1'
        'Start-Sleep -Seconds 15' | Set-Content -LiteralPath $hungObsScript -Encoding UTF8
        $hungObsRes = Invoke-ObserverSampleBounded -ObsScriptPath $hungObsScript -StageName 'during_probe' -TargetPidInts @(7001) -MaxWinInt 32 -TimeoutMs 350 -WorkDir $repoRoot
        $swObs.Stop()
        Assert-True ($swObs.Elapsed.TotalSeconds -lt 5) "hung observer bounded < 5s"
        Assert-Equal $hungObsRes['ok'] $false "hung observer ok=false"
        Assert-Equal $hungObsRes['error'] 'OBSERVER_TIMEOUT' "hung observer enum"

        # Case I (NR3): Hung CIM / process snapshot bounded by deadline -> returns PROCESS_QUERY_TIMEOUT without hanging, pre-open does not call close
        $swCim = [System.Diagnostics.Stopwatch]::StartNew()
        $hungSnapRes = Invoke-ProcessSnapshotBounded -SnapshotBlock { Start-Sleep -Seconds 15; return @() } -TimeoutMs 350
        $swCim.Stop()
        Assert-True ($swCim.Elapsed.TotalSeconds -lt 5) "hung CIM snapshot bounded < 5s"
        Assert-Equal $hungSnapRes.Ok $false "hung CIM ok=false"
        Assert-Equal $hungSnapRes.TimedOut $true "hung CIM TimedOut=true"
        Assert-Equal $hungSnapRes.Error 'PROCESS_QUERY_TIMEOUT' "hung CIM error enum"
        Assert-True ($hungSnapRes.StopSignalCompleted -is [bool]) "hung CIM exposes StopSignalCompleted bool"

        $logI = [System.Collections.Generic.List[string]]::new()
        $swI = [System.Diagnostics.Stopwatch]::StartNew()
        $resI = Invoke-ReproSchedule `
            -RepoRoot $repoRoot -Cases @('default-baseline') -RepeatInt 1 -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-cim-timeout-preopen' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 300 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($Action) [void]$logI.Add($Action); return [pscustomobject]@{ ExitCode = 0; Output = ''; TimedOut = $false; CleanupOk = $true } }) `
            -InjectedProcessSnapshot ({ param([bool]$DuringOpen, [hashtable]$State) Start-Sleep -Seconds 5; return @() }) `
            -InjectedObserverRunner $makeObserverOk
        $swI.Stop()
        Assert-True ($swI.Elapsed.TotalSeconds -lt 3) "pre-open CIM timeout bounded < 3s (not 5s sleep)"
        Assert-Equal $resI.ExitCode 1 "pre-open CIM timeout exit 1"
        Assert-Equal $logI.Count 0 "pre-open CIM timeout does not call open or close"
        Assert-Equal $resI.Summary['runs'][0]['case_error'] 'PROCESS_QUERY_TIMEOUT' "PROCESS_QUERY_TIMEOUT recorded"
        $receiptI = (Get-Content -LiteralPath (Join-Path $repoRoot ($resI.Summary['runs'][0]['output_json_path'])) -Raw) | ConvertFrom-Json -AsHashtable
        Assert-True ($receiptI['cleanup_scope']['cim_timeout_count'] -ge 1) "cleanup_scope records cim_timeout_count >= 1"
        Assert-True ($receiptI['cleanup_scope']['cim_timeout_unverified_stop_count'] -ge 0) "cleanup_scope tracks unverified runspace stops"

        # Case J (NR12): Child exits DURING process snapshot (after WaitForExit returned running) -> observer NOT invoked, 0 during_probe samples => fail closed
        $obsCallsJ = [System.Collections.Generic.List[string]]::new()
        $passScriptJ = Join-Path $scratchDir 'emit-fast-350.ps1'
        @"
Start-Sleep -Milliseconds 350
Write-Output '### Result'
Write-Output '$passProbeJsonF'
"@ | Set-Content -LiteralPath $passScriptJ -Encoding UTF8
        $startFastChildJ = { param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $passScriptJ) -WorkDir $WorkDir) }
        $mockOpenState.SnapCount = 0
        $midCimSnapJ = {
            param([bool]$DuringOpen, [hashtable]$State)
            $State.SnapCount++
            if (-not $State.Opened) { return @() }
            if ($State.SnapCount -ge 3) { Start-Sleep -Milliseconds 700 }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'open'; CreationTimeUtc = $State.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $State.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CommandLine = 'firefox'; CreationTimeUtc = $State.SpawnedAtUtc }
            )
        }
        $resJ = Invoke-ReproSchedule `
            -RepoRoot $repoRoot -Cases @('software-baseline') -RepeatInt 1 -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-mid-cim-exit' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 2000 `
            -DryRun:$false `
            -InjectedCliRunner $fakeCliA `
            -InjectedStartRunCodeProcess $startFastChildJ `
            -InjectedProcessSnapshot $midCimSnapJ `
            -InjectedSnapshotState $mockOpenState `
            -InjectedObserverRunner ({ param($StageName, $Pids, $MaxWin, $TimeoutMs) [void]$obsCallsJ.Add($StageName); return (& $makeObserverOk $StageName $Pids $MaxWin $TimeoutMs) })
        Assert-Equal $resJ.ExitCode 1 "mid-CIM child exit must fail closed"
        Assert-Equal $resJ.Summary['runs'][0]['case_error'] 'MISSING_DURING_PROBE_SAMPLES' "mid-CIM exit yields MISSING_DURING_PROBE_SAMPLES"
        Assert-Equal @($obsCallsJ | Where-Object { $_ -eq 'during_probe' }).Count 0 "observer not called after CLI exited during CIM"

        # Case K (NR12): Child exits DURING observer call -> sample marked post-exit/boundary and excluded from during_probe gate => fail closed
        $resK = Invoke-ReproSchedule `
            -RepoRoot $repoRoot -Cases @('software-baseline') -RepeatInt 1 -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-mid-obs-exit' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 2000 `
            -DryRun:$false `
            -InjectedCliRunner $fakeCliA `
            -InjectedStartRunCodeProcess $startFastChildJ `
            -InjectedProcessSnapshot $fakeProcSnapA `
            -InjectedSnapshotState $mockOpenState `
            -InjectedObserverRunner ({
                param($StageName, $Pids, $MaxWin, $TimeoutMs)
                if ($StageName -eq 'during_probe') { Start-Sleep -Milliseconds 850 }
                return (& $makeObserverOk $StageName $Pids $MaxWin $TimeoutMs)
            })
        Assert-Equal $resK.ExitCode 1 "mid-observer child exit must fail closed"
        Assert-Equal $resK.Summary['runs'][0]['case_error'] 'MISSING_DURING_PROBE_SAMPLES' "post-exit sample excluded from during_probe"
        $receiptK = (Get-Content -LiteralPath (Join-Path $repoRoot ($resK.Summary['runs'][0]['output_json_path'])) -Raw) | ConvertFrom-Json -AsHashtable
        Assert-Equal $receiptK['observer_summary']['during_probe_sample_count'] 0 "during_probe_sample_count == 0"
        Assert-True ($receiptK['observer_samples']['boundary_or_post_exit_samples'].Count -ge 1) "boundary sample recorded separately"

        # Case L (NR11): PID tree capped (>64 Firefox PIDs) must mark collection incomplete (PID_TREE_CAPPED) and exit 1
        $capSnapL = {
            param([bool]$DuringOpen, [hashtable]$State)
            if (-not $State.Opened) { return @() }
            $list = [System.Collections.Generic.List[object]]::new()
            [void]$list.Add([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'open'; CreationTimeUtc = $State.SpawnedAtUtc })
            [void]$list.Add([pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $State.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CommandLine = 'firefox'; CreationTimeUtc = $State.SpawnedAtUtc })
            for ($ci = 1; $ci -le 65; $ci++) {
                [void]$list.Add([pscustomobject]@{ ProcessId = (7100 + $ci); ParentProcessId = 7001; Name = 'firefox.exe'; ExecutablePath = (Join-Path $State.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CommandLine = 'firefox'; CreationTimeUtc = $State.SpawnedAtUtc.AddMilliseconds($ci) })
            }
            return $list.ToArray()
        }
        $resL = Invoke-ReproSchedule `
            -RepoRoot $repoRoot -Cases @('software-baseline') -RepeatInt 1 -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-pid-capped' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 -ProcessQueryTimeoutMs 2000 `
            -DryRun:$false `
            -InjectedCliRunner $fakeCliA `
            -InjectedStartRunCodeProcess $startPassChildF `
            -InjectedProcessSnapshot $capSnapL `
            -InjectedSnapshotState $mockOpenState `
            -InjectedObserverRunner $makeObserverOk
        Assert-Equal $resL.ExitCode 1 "PID_TREE_CAPPED fails closed exit 1"
        Assert-Equal $resL.Summary['collection_ok'] $false "PID_TREE_CAPPED sets collection_ok=false"
        Assert-Equal $resL.Summary['runs'][0]['case_error'] 'PID_TREE_CAPPED' "case_error == PID_TREE_CAPPED"
    }

    Invoke-Control 'nr15_pretruncation_summary_and_unknown_rollup' {
        Import-ScriptFunctionsFromAst -ScriptPath $commonPath -FunctionNames @(
            'Build-ObserverRollup', 'Start-BoundedChildProcess', 'Complete-BoundedChildProcess',
            'Invoke-BoundedProcess', 'Invoke-ProcessSnapshotBounded', 'Test-OutDirSafeAndCreateUniqueRunDir',
            'Get-ExpectedPlaywrightCacheRoot', 'Test-MsPlaywrightFirefoxPath', 'Expand-OwnedLauncherMap',
            'Select-PlaywrightFirefoxPids', 'Update-TrackedFirefoxPids', 'ConvertFrom-PlaywrightRunCodeOutput',
            'Get-BytesSha256Hex', 'Get-TextSha256Hex', 'Write-Utf8NoBomSafe', 'Format-CmdArgument',
            'Test-SafeCmdArgument', 'Invoke-ObserverSampleBounded', 'Get-LocalProcessesSnapshot',
            'Assert-WrittenFileSha256', 'Fail-Guard'
        )
        Import-ScriptFunctionsFromAst -ScriptPath $reproPath -FunctionNames @(
            'Invoke-ReproSchedule', 'Test-StrictSoftwareConfig', 'Test-LoopbackBaseUrl',
            'New-ReproDriverText', 'Test-ExactZeroInt', 'Test-ProbeSafetyAndOutcome'
        )

        # 1) Observer with MaxWindows=1, 2 target HWNDs where foreground is clear and truncated background HWND is occluded
        $occTruncPath = Join-Path $scratchDir 'selftest-nr15-occluded-trunc.json'
        @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            foreground_hwnd          = '0x1001'
            monitors                 = @(@{ monitor_rect = @{ left = 0; top = 0; right = 1920; bottom = 1080 } })
            windows                  = @(
                @{
                    hwnd = '0x9001'; pid = 9001; z_order_index = 0
                    visible = $true; iconic = $false; zoomed = $false; dwm_cloaked = $false
                    rect = @{ left = 500; top = 0; right = 900; bottom = 400 }
                },
                @{
                    hwnd = '0x1001'; pid = 1001; z_order_index = 1
                    visible = $true; iconic = $false; zoomed = $false; dwm_cloaked = $false
                    rect = @{ left = 0; top = 0; right = 400; bottom = 400 }
                },
                @{
                    hwnd = '0x1002'; pid = 1001; z_order_index = 2
                    visible = $true; iconic = $false; zoomed = $false; dwm_cloaked = $false
                    rect = @{ left = 550; top = 50; right = 850; bottom = 350 }
                }
            )
        } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $occTruncPath -Encoding UTF8

        $obsOccRes = Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $occTruncPath, '-MaxWindows', '1')
        Assert-Equal $obsOccRes.ExitCode 0 "observer truncated occluded exit 0"
        $obsOccJson = $obsOccRes.StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $obsOccJson['windows_returned'] 1 "MaxWindows=1 returned 1 detailed HWND"
        Assert-Equal $obsOccJson['windows_truncated'] $true "windows_truncated=true"
        Assert-Equal $obsOccJson['windows'][0]['hwnd'] '0x00001001' "kept foreground clear HWND"
        Assert-Equal $obsOccJson['windows'][0]['occluding_window_count'] 0 "kept HWND has 0 occluders"
        Assert-True ($obsOccJson.ContainsKey('target_summary') -and ($obsOccJson['target_summary'] -is [System.Collections.IDictionary])) "observer emits target_summary"
        Assert-Equal $obsOccJson['target_summary']['scope'] 'all_target_windows_before_truncation' "target_summary scope exact"
        Assert-Equal $obsOccJson['target_summary']['hwnd_count'] 2 "target_summary hwnd_count=2"
        Assert-Equal $obsOccJson['target_summary']['any_occluder'] $true "target_summary catches occluded truncated HWND"
        Assert-Equal $obsOccJson['target_summary']['any_dwm_cloaked'] $false "any_dwm_cloaked=false"
        Assert-Equal $obsOccJson['target_summary']['any_iconic'] $false "any_iconic=false"

        # 2) Observer with MaxWindows=1 keeping uncloaked/non-iconic fg 0x1001 while truncating cloaked 0x1002 and iconic 0x1003
        $hiddenTruncPath = Join-Path $scratchDir 'selftest-nr15-hidden-trunc.json'
        @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            foreground_hwnd          = '0x1001'
            monitors                 = @(@{ monitor_rect = @{ left = 0; top = 0; right = 1920; bottom = 1080 } })
            windows                  = @(
                @{ hwnd = '0x1001'; pid = 1001; z_order_index = 0; visible = $true; iconic = $false; zoomed = $false; dwm_cloaked = $false; rect = @{ left = 0; top = 0; right = 400; bottom = 400 } },
                @{ hwnd = '0x1002'; pid = 1001; z_order_index = 1; visible = $true; iconic = $false; zoomed = $false; dwm_cloaked = $true;  rect = @{ left = 0; top = 0; right = 400; bottom = 400 } },
                @{ hwnd = '0x1003'; pid = 1001; z_order_index = 2; visible = $true; iconic = $true;  zoomed = $false; dwm_cloaked = $false; rect = @{ left = 0; top = 0; right = 400; bottom = 400 } }
            )
        } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $hiddenTruncPath -Encoding UTF8
        $obsHidJson = (Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $hiddenTruncPath, '-MaxWindows', '1')).StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $obsHidJson['windows_returned'] 1 "hidden trunc returns 1"
        Assert-Equal $obsHidJson['target_summary']['any_dwm_cloaked'] $true "pre-truncation target_summary catches cloaked HWND"
        Assert-Equal $obsHidJson['target_summary']['any_iconic'] $true "pre-truncation target_summary catches iconic HWND"
        Assert-Equal $obsHidJson['target_summary']['effectively_shown_hwnd_count'] 1 "effectively_shown count excludes cloaked and iconic"

        # 3) Clean truncated observer sample (both unoccluded, uncloaked, non-iconic) -> any_occluder=$false
        $cleanTruncPath = Join-Path $scratchDir 'selftest-nr15-clean-trunc.json'
        @{
            target_pids              = @(1001)
            input_desktop_accessible = $true
            monitor_count            = 1
            foreground_hwnd          = '0x1001'
            monitors                 = @(@{ monitor_rect = @{ left = 0; top = 0; right = 1920; bottom = 1080 } })
            windows                  = @(
                @{ hwnd = '0x1001'; pid = 1001; z_order_index = 0; visible = $true; iconic = $false; zoomed = $false; dwm_cloaked = $false; rect = @{ left = 0; top = 0; right = 400; bottom = 400 } },
                @{ hwnd = '0x1002'; pid = 1001; z_order_index = 1; visible = $true; iconic = $false; zoomed = $false; dwm_cloaked = $false; rect = @{ left = 500; top = 50; right = 800; bottom = 350 } }
            )
        } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $cleanTruncPath -Encoding UTF8
        $obsCleanTruncJson = (Invoke-PwshScript -ScriptPath $observerPath -Arguments @('-Stage', 'during_probe', '-SelfTestJson', $cleanTruncPath, '-MaxWindows', '1')).StdOut | ConvertFrom-Json -AsHashtable
        Assert-Equal $obsCleanTruncJson['windows_truncated'] $true "clean trunc truncated=true"
        Assert-Equal $obsCleanTruncJson['target_summary']['any_occluder'] $false "clean trunc any_occluder=false"

        # 4) Standalone Build-ObserverRollup on truncated fake sample missing target_summary (Codex R3 AST probe)
        $fakeMissingSummarySample = [ordered]@{
            ok                        = $true
            data_complete             = $true
            enum_capped               = $false
            windows_truncated         = $true
            visible_hwnd_count        = 2
            foreground_in_target_tree = $true
            input_desktop_accessible  = $true
            windows                   = @(@{ hwnd = '0x00001001'; occluding_window_count = 0; dwm_cloaked = $false; iconic = $false })
        }
        $rollupMissing = Build-ObserverRollup -AfterOpenSample $obsOccJson -DuringSamples @($fakeMissingSummarySample) -AfterProbeSample $obsOccJson -IntervalMs 200 -MaxSamplesCap 10 -MaxWindowsCap 1 -Capped $false
        Assert-Equal $rollupMissing['incomplete_sample_count'] 1 "missing target_summary increments incomplete_sample_count"
        Assert-Equal $rollupMissing['missing_target_summary_count'] 1 "missing_target_summary_count=1"
        Assert-Equal $rollupMissing['excluded_missing_summary_sample_count'] 1 "excluded from during_probe negative conclusions"
        Assert-Equal $rollupMissing['any_occluder_during_probe'] 'unknown' "missing target_summary => any_occluder_during_probe='unknown'"
        Assert-Equal $rollupMissing['any_dwm_cloaked_during_probe'] 'unknown' "missing target_summary => any_dwm_cloaked='unknown'"
        Assert-Equal $rollupMissing['any_iconic_during_probe'] 'unknown' "missing target_summary => any_iconic='unknown'"
        Assert-Equal $rollupMissing['any_foreground_false_during_probe'] 'unknown' "missing target_summary => any_foreground_false='unknown'"
        Assert-Equal $rollupMissing['any_zero_visible_hwnd_during_probe'] 'unknown' "missing target_summary => any_zero_visible='unknown'"

        # Mixed: Sample 1 missing summary + Sample 2 negative target_summary -> MUST NOT conclude false ('unknown')!
        $rollupMixedNeg = Build-ObserverRollup -AfterOpenSample $obsCleanTruncJson -DuringSamples @($fakeMissingSummarySample, $obsCleanTruncJson) -AfterProbeSample $obsCleanTruncJson -IntervalMs 200 -MaxSamplesCap 10 -MaxWindowsCap 1 -Capped $false
        Assert-Equal $rollupMixedNeg['incomplete_sample_count'] 1 "mixed incomplete=1"
        Assert-Equal $rollupMixedNeg['any_occluder_during_probe'] 'unknown' "excluded missing sample prevents negative false conclusion"

        # Mixed positive: Sample 1 missing summary + Sample 2 positive occlusion -> true for occluder, unknown for others
        $rollupMixedPos = Build-ObserverRollup -AfterOpenSample $obsCleanTruncJson -DuringSamples @($fakeMissingSummarySample, $obsOccJson) -AfterProbeSample $obsCleanTruncJson -IntervalMs 200 -MaxSamplesCap 10 -MaxWindowsCap 1 -Capped $false
        Assert-Equal $rollupMixedPos['any_occluder_during_probe'] $true "positive occluder observed on valid sample stays true"
        Assert-Equal $rollupMixedPos['any_dwm_cloaked_during_probe'] 'unknown' "negative cloaked cannot be asserted with missing-summary sample"

        # 5) End-to-end Invoke-ReproSchedule MaxWindows=1 using real truncated observer outputs
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCache = Get-ExpectedPlaywrightCacheRoot
        $state15 = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCache })
        $passJson15 = (@{
            diagnosticOnly = $true; ok = $true; status = 'PASS'
            config = @{ render_mode = 'default'; focus_mode = 'baseline'; base_origin = 'http://127.0.0.1:8088' }
            observer_summary = @{ cleaned_up = $true }
            safety_checks = @{ auth_or_mutation_request_count = 0; auth_storage_key_count = 0; no_submit_verified = $true }
        } | ConvertTo-Json -Depth 6 -Compress)
        $passScript15 = Join-Path $scratchDir 'emit-pass-nr15.ps1'
        "Start-Sleep -Milliseconds 600`r`nWrite-Output '### Result'`r`nWrite-Output '$passJson15'`r`n" | Set-Content -LiteralPath $passScript15 -Encoding UTF8
        $cli15 = {
            param($Action, $ArgList, $WorkDir, $TimeoutMs, $SessionName, $Tracker)
            if ($Action -eq 'open') { $state15.Opened = $true; $state15.SpawnedAtUtc = [datetime]::UtcNow; & $Tracker 999 $state15.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'opened'; TimedOut = $false; CleanupOk = $true } }
            if ($Action -eq 'close') { $state15.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'closed'; TimedOut = $false; CleanupOk = $true } }
        }
        $snap15 = {
            param([bool]$DuringOpen, [hashtable]$State)
            if (-not $State.Opened) { return @() }
            return @(
                [pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'open'; CreationTimeUtc = $State.SpawnedAtUtc },
                [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $State.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CommandLine = 'firefox'; CreationTimeUtc = $State.SpawnedAtUtc }
            )
        }
        $startPass15 = { param($ArgList, $WorkDir) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $passScript15) -WorkDir $WorkDir) }

        # Case 15A: Real observer -MaxWindows 1 occluded background HWND -> runner surfaces any_occluder_during_probe=true
        $res15Occ = Invoke-ReproSchedule `
            -RepoRoot $repoRoot -Cases @('default-baseline') -RepeatInt 1 -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-nr15-occ-trunc' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 1 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 `
            -DryRun:$false -InjectedCliRunner $cli15 -InjectedStartRunCodeProcess $startPass15 -InjectedProcessSnapshot $snap15 -InjectedSnapshotState $state15 `
            -InjectedObserverRunner ({ param($St) if ($St -eq 'during_probe') { return $obsOccJson } return $obsCleanTruncJson })
        Assert-Equal $res15Occ.ExitCode 0 "NR15 occluded truncated PASS probe collects cleanly"
        Assert-Equal $res15Occ.Summary['collection_ok'] $true "NR15 occluded truncated collection_ok=true"
        Assert-Equal $res15Occ.Summary['runs'][0]['incomplete_sample_count'] 0 "NR15 occluded truncated incomplete=0"
        Assert-Equal $res15Occ.Summary['runs'][0]['any_occluder_during_probe'] $true "NR15 runner exposes occluded truncated HWND=true"

        # Case 15B: Missing target_summary fails collection_ok -> ExitCode=1 and 'unknown' in summary
        $res15Miss = Invoke-ReproSchedule `
            -RepoRoot $repoRoot -Cases @('default-baseline') -RepeatInt 1 -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-nr15-miss-summary' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 1 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 `
            -DryRun:$false -InjectedCliRunner $cli15 -InjectedStartRunCodeProcess $startPass15 -InjectedProcessSnapshot $snap15 -InjectedSnapshotState $state15 `
            -InjectedObserverRunner ({ param($St) if ($St -eq 'during_probe') { return $fakeMissingSummarySample } return $obsCleanTruncJson })
        Assert-Equal $res15Miss.ExitCode 1 "NR15 missing target_summary fails closed exit 1"
        Assert-Equal $res15Miss.Summary['collection_ok'] $false "NR15 missing target_summary collection_ok=false"
        Assert-Equal $res15Miss.Summary['runs'][0]['any_occluder_during_probe'] 'unknown' "NR15 summary reports unknown instead of false"

        # Case 15C: Clean truncated MaxWindows=1 -> collection_ok=true and any_occluder_during_probe=$false
        $res15Clean = Invoke-ReproSchedule `
            -RepoRoot $repoRoot -Cases @('default-baseline') -RepeatInt 1 -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-nr15-clean-trunc' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 1 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 `
            -DryRun:$false -InjectedCliRunner $cli15 -InjectedStartRunCodeProcess $startPass15 -InjectedProcessSnapshot $snap15 -InjectedSnapshotState $state15 `
            -InjectedObserverRunner ({ param($St) return $obsCleanTruncJson })
        Assert-Equal $res15Clean.ExitCode 0 "NR15 clean truncated exits 0"
        Assert-Equal $res15Clean.Summary['runs'][0]['any_occluder_during_probe'] $false "NR15 clean truncated any_occluder=false"
    }

    Invoke-Control 'nr9_isolated_mutants_and_capture_to_receipt' {
        Import-ScriptFunctionsFromAst -ScriptPath $commonPath -FunctionNames @(
            'Build-ObserverRollup', 'Start-BoundedChildProcess', 'Complete-BoundedChildProcess',
            'Invoke-BoundedProcess', 'Invoke-ProcessSnapshotBounded', 'Test-OutDirSafeAndCreateUniqueRunDir',
            'Get-ExpectedPlaywrightCacheRoot', 'Test-MsPlaywrightFirefoxPath', 'Expand-OwnedLauncherMap',
            'Select-PlaywrightFirefoxPids', 'Update-TrackedFirefoxPids', 'ConvertFrom-PlaywrightRunCodeOutput',
            'Get-BytesSha256Hex', 'Get-TextSha256Hex', 'Write-Utf8NoBomSafe', 'Format-CmdArgument',
            'Test-SafeCmdArgument', 'Invoke-ObserverSampleBounded', 'Get-LocalProcessesSnapshot',
            'Assert-WrittenFileSha256', 'Fail-Guard'
        )
        Import-ScriptFunctionsFromAst -ScriptPath $reproPath -FunctionNames @(
            'Invoke-ReproSchedule', 'Test-StrictSoftwareConfig', 'Test-LoopbackBaseUrl',
            'New-ReproDriverText', 'Test-ExactZeroInt', 'Test-ProbeSafetyAndOutcome'
        )
        Import-ScriptFunctionsFromAst -ScriptPath $observerPath -FunctionNames @(
            'Initialize-Win32ObserverType', 'Convert-Win32SnapshotToInputData', 'Build-ObserverOutput', 'Format-HwndHex',
            'Get-RectIntersection', 'Get-RectUnionArea', 'Build-MonitorIntersection', 'Fail-Observer'
        )

        # 1) NR9 / NR1 single-line cutoff mutant sensitivity check
        $tks = $null; $prsErr = $null
        $commonAst = [System.Management.Automation.Language.Parser]::ParseFile($commonPath, [ref]$tks, [ref]$prsErr)
        $selAst = $commonAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Select-PlaywrightFirefoxPids' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $selAst) "Select-PlaywrightFirefoxPids AST found"
        $cutoffCount = ([regex]::Matches($selAst.Extent.Text, 'if\s*\(\$createdUtc\s*-lt\s*\$cutoffUtc\)')).Count
        Assert-Equal $cutoffCount 1 "exact single cutoff check line in Select-PlaywrightFirefoxPids"
        $selMutText = ($selAst.Extent.Text -replace 'function\s+Select-PlaywrightFirefoxPids', 'function Select-PlaywrightFirefoxPidsMutCutoff') -replace 'if\s*\(\$createdUtc\s*-lt\s*\$cutoffUtc\)', 'if ($false)'
        . ([scriptblock]::Create($selMutText))
        $openUtc = [datetime]::SpecifyKind([datetime]'2026-11-30T13:00:00', [System.DateTimeKind]::Utc)
        $expectedCache = 'C:\Users\u\AppData\Local\ms-playwright'
        $beforeMut = @([pscustomobject]@{ ProcessId = 10; ParentProcessId = 1; Name = 'pwsh.exe'; ExecutablePath = 'C:\pwsh.exe'; CreationTimeUtc = $openUtc.AddMinutes(-10) })
        $cutoffMutAfter = @(
            $beforeMut[0],
            [pscustomobject]@{ ProcessId = 500; ParentProcessId = 10; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CommandLine = 'npx'; CreationTimeUtc = $openUtc.AddSeconds(-2) },
            [pscustomobject]@{ ProcessId = 200; ParentProcessId = 500; Name = 'firefox.exe'; ExecutablePath = "$expectedCache\firefox-1553\firefox\firefox.exe"; CommandLine = 'firefox'; CreationTimeUtc = $openUtc.AddSeconds(-1) }
        )
        $mutCutoffRes = Select-PlaywrightFirefoxPidsMutCutoff -BeforeProcesses $beforeMut -AfterProcesses $cutoffMutAfter -OpenStartedUtc $openUtc -ExpectedCacheRoot $expectedCache -OwnedLauncherMap @{ 500 = $openUtc.AddSeconds(-2) } -SessionName 'bh07-mut'
        Assert-Equal ($mutCutoffRes.pids -join ',') '200' "mutant removing cutoff line fails by claiming -1s PID 200"

        # 2) NR9 / NR7 / NR14 live C# CaptureWithResolver -> Convert-Win32SnapshotToInputData -> Build-ObserverOutput -> Invoke-ReproSchedule receipt + single-line C# mutants
        Initialize-Win32ObserverType
        $obsSrcRaw = Get-Content -LiteralPath $observerPath -Raw -Encoding UTF8
        $mCs = [regex]::Match($obsSrcRaw, "(?ms)\`$csharp = @'\r?\n(.*?)\r?\n'@")
        Assert-True $mCs.Success "observer C# block matched"
        $baseCs = $mCs.Groups[1].Value

        $makeResolver = {
            param(
                [long]$FgHwnd,
                [long]$FgPid,
                [long[]]$Pass1Order,
                [long[]]$Pass2Order,
                [hashtable]$PidsMap,
                [hashtable]$Pass1Rects,
                [hashtable]$Pass2Rects
            )
            $rState = @{ WalkPass = 0 }
            $sb = {
                param([string]$op, [long]$a1, [long]$a2)
                if ($op -ceq 'OpenInputDesktop') { return [long[]]@(1L, 0L) }
                if ($op -ceq 'CloseDesktop') { return [long[]]@(1L, 0L) }
                if ($op -ceq 'GetSystemMetrics') { return [long[]]@(1L, 0L) }
                if ($op -ceq 'GetForegroundWindow') { return [long[]]@($FgHwnd, 0L) }
                if ($op -ceq 'GetTopWindow') {
                    $rState.WalkPass++
                    $ord = if ($rState.WalkPass -eq 1) { $Pass1Order } else { $Pass2Order }
                    $first = if ($null -ne $ord -and $ord.Count -gt 0) { [long]$ord[0] } else { 0L }
                    return [long[]]@($first, 0L)
                }
                if ($op -ceq 'GetWindow') {
                    $ord = if ($rState.WalkPass -eq 1) { $Pass1Order } else { $Pass2Order }
                    $idx = [Array]::IndexOf($ord, $a1)
                    if ($idx -ge 0 -and ($idx + 1) -lt $ord.Length) {
                        return [long[]]@([long]$ord[$idx + 1], 0L)
                    }
                    return [long[]]@(0L, 0L)
                }
                if ($op -ceq 'GetWindowThreadProcessId') {
                    if ($a1 -eq $FgHwnd -and $FgHwnd -ne 0L -and (-not $PidsMap.ContainsKey($a1))) {
                        $fgt = if ($FgPid -eq 0L) { 0L } else { 1L }
                        return [long[]]@($fgt, $FgPid)
                    }
                    $p = if ($PidsMap.ContainsKey($a1)) { [long]$PidsMap[$a1] } else { 0L }
                    $pt = if ($p -eq 0L) { 0L } else { 1L }
                    return [long[]]@($pt, $p)
                }
                if ($op -ceq 'IsWindowVisible') {
                    $visL = if ($PidsMap.ContainsKey($a1)) { 1L } else { 0L }
                    return [long[]]@($visL, 0L)
                }
                if ($op -ceq 'IsIconic') { return [long[]]@(0L, 0L) }
                if ($op -ceq 'IsZoomed') { return [long[]]@(0L, 0L) }
                if ($op -ceq 'GetWindowRect') {
                    $rmap = if ($rState.WalkPass -le 1) { $Pass1Rects } else { $Pass2Rects }
                    if ($null -ne $rmap -and $rmap.ContainsKey($a1)) {
                        $rr = $rmap[$a1]
                        return [long[]]@(1L, [long]$rr[0], [long]$rr[1], [long]$rr[2], [long]$rr[3])
                    }
                    return [long[]]@(0L, 0L, 0L, 0L, 0L)
                }
                if ($op -ceq 'DwmGetWindowAttribute') { return [long[]]@(0L, 0L) }
                if ($op -ceq 'TryGetMonitorRects') { return [long[]]@(1L, 0L, 0L, 1920L, 1080L, 0L, 0L, 1920L, 1040L) }
                return [long[]]@(0L, 0L)
            }.GetNewClosure()
            return ([System.Func[string, long, long, long[]]]$sb)
        }

        # 2a) Live C# foreground PID==0 -> PidReadErrors=1 -> Build-ObserverOutput ok=false (PID_READ_ERROR)
        $resFgZero = & $makeResolver 0x9001L 0L ([long[]]@()) ([long[]]@()) @{} @{} @{}
        $snapFg = [Bh07NativeObserver.Win32V3]::CaptureWithResolver($resFgZero, [int[]]@(1001), 4096)
        Assert-Equal $snapFg.PidReadErrors 1 "live C# foreground pid=0 sets PidReadErrors=1"
        $inFg = Convert-Win32SnapshotToInputData -Snap $snapFg -TargetPidCount 1
        $outFg = Build-ObserverOutput -StageName 'during_probe' -IsSelfTest $false -ZOrderSource $inFg.z_order_source -TargetPidCount 1 `
            -InputDesktopAccessible $inFg.input_desktop_accessible -InputDesktopStatus $inFg.input_desktop_status -MonitorCount $inFg.monitor_count `
            -ForegroundIsNull $inFg.foreground_is_null -ForegroundInTargetTree $inFg.foreground_in_target_tree -EnumCapped $inFg.enum_capped `
            -SnapshotStable $inFg.snapshot_stable -CallbackExceptions $inFg.callback_exceptions -PidReadErrors $inFg.pid_read_errors `
            -NonTargetDwmErrors $inFg.non_target_dwm_errors -NonTargetRectErrors $inFg.non_target_rect_errors `
            -TargetDwmErrors $inFg.target_dwm_errors -TargetRectErrors $inFg.target_rect_errors -NormalizedWindows $inFg.windows -MaxWindowsLimit 32
        Assert-Equal $outFg['ok'] $false "live C# fg pid=0 fails closed ok=false"
        Assert-Equal $outFg['error'] 'INCOMPLETE_WIN32_SNAPSHOT' "live C# fg pid=0 error enum"
        Assert-True ($outFg['incomplete_reasons'] -contains 'PID_READ_ERROR') "live C# fg pid=0 reason"

        # 2b) Single-line C# mutant omitting foreground PidReadErrors++ MUST fail sensitivity check
        $fgPattern = '(if\s*\(fgPid\s*<=\s*0\s*\|\|\s*fgPid\s*>\s*int\.MaxValue\)\s*\{\s*)result\.PidReadErrors\+\+;'
        Assert-Equal ([regex]::Matches($baseCs, $fgPattern)).Count 1 "exact single foreground PidReadErrors++ line in C#"
        $mutFgCs = ($baseCs.Replace('namespace Bh07NativeObserver {', 'namespace Bh07NativeObserverMutFg {'))
        $mutFgCs = [regex]::Replace($mutFgCs, $fgPattern, '$1/* mutant removed PidReadErrors++ */')
        if (-not ('Bh07NativeObserverMutFg.Win32V3' -as [type])) {
            Add-Type -TypeDefinition $mutFgCs -Language CSharp
        }
        $resFgMut = & $makeResolver 0x9001L 0L ([long[]]@()) ([long[]]@()) @{} @{} @{}
        $snapFgMut = [Bh07NativeObserverMutFg.Win32V3]::CaptureWithResolver($resFgMut, [int[]]@(1001), 4096)
        Assert-Equal $snapFgMut.PidReadErrors 0 "C# mutant without foreground PidReadErrors++ wrongly drops PidReadErrors to 0"

        # 3a) Live C# 1px vertical shift in CaptureWithResolver -> SnapshotStable=false -> Build-ObserverOutput -> Invoke-ReproSchedule receipt collection_ok=false
        $resStab = & $makeResolver 0x1234L 1001L ([long[]]@(0x1234L)) ([long[]]@(0x1234L)) @{ 0x1234L = 1001L } @{ 0x1234L = @(10, 20, 110, 120) } @{ 0x1234L = @(10, 21, 110, 121) }
        $snapStab = [Bh07NativeObserver.Win32V3]::CaptureWithResolver($resStab, [int[]]@(1001), 4096)
        Assert-Equal $snapStab.SnapshotStable $false "live C# capture detects 1px shift instability"
        $inStab = Convert-Win32SnapshotToInputData -Snap $snapStab -TargetPidCount 1
        $outStab = Build-ObserverOutput -StageName 'during_probe' -IsSelfTest $false -ZOrderSource $inStab.z_order_source -TargetPidCount 1 `
            -InputDesktopAccessible $inStab.input_desktop_accessible -InputDesktopStatus $inStab.input_desktop_status -MonitorCount $inStab.monitor_count `
            -ForegroundIsNull $inStab.foreground_is_null -ForegroundInTargetTree $inStab.foreground_in_target_tree -EnumCapped $inStab.enum_capped `
            -SnapshotStable $inStab.snapshot_stable -CallbackExceptions $inStab.callback_exceptions -PidReadErrors $inStab.pid_read_errors `
            -NonTargetDwmErrors $inStab.non_target_dwm_errors -NonTargetRectErrors $inStab.non_target_rect_errors `
            -TargetDwmErrors $inStab.target_dwm_errors -TargetRectErrors $inStab.target_rect_errors -NormalizedWindows $inStab.windows -MaxWindowsLimit 32
        Assert-Equal $outStab['ok'] $false "1px capture shift produces observer ok=false"
        Assert-True ($outStab['incomplete_reasons'] -contains 'SNAPSHOT_Z_ORDER_CHANGED') "1px capture shift reason SNAPSHOT_Z_ORDER_CHANGED"

        # Pipe live unstable capture output into Invoke-ReproSchedule receipt
        $pwshExe = (Get-Process -Id $PID).Path
        $expectedCacheLive = Get-ExpectedPlaywrightCacheRoot
        $stateMut = [hashtable]::Synchronized(@{ Opened = $false; SpawnedAtUtc = [datetime]::UtcNow; ExpectedCache = $expectedCacheLive })
        $passJson9 = (@{ diagnosticOnly = $true; ok = $true; status = 'PASS'; config = @{ render_mode = 'default'; focus_mode = 'baseline'; base_origin = 'http://127.0.0.1:8088' }; observer_summary = @{ cleaned_up = $true }; safety_checks = @{ auth_or_mutation_request_count = 0; auth_storage_key_count = 0; no_submit_verified = $true } } | ConvertTo-Json -Depth 6 -Compress)
        $passScript9 = Join-Path $scratchDir 'emit-pass-nr9.ps1'
        "Start-Sleep -Milliseconds 600`r`nWrite-Output '### Result'`r`nWrite-Output '$passJson9'`r`n" | Set-Content -LiteralPath $passScript9 -Encoding UTF8
        $cleanSample9 = [ordered]@{
            ok = $true; error = $null; data_complete = $true; enum_capped = $false; input_desktop_accessible = $true; input_desktop_status = 'accessible'
            foreground_in_target_tree = $true; visible_hwnd_count = 1; windows_truncated = $false
            target_summary = [ordered]@{ scope = 'all_target_windows_before_truncation'; hwnd_count = 1; ws_visible_hwnd_count = 1; effectively_shown_hwnd_count = 1; foreground_in_target_tree = $true; any_occluder = $false; any_dwm_cloaked = $false; any_iconic = $false; any_zero_visible_hwnd = $false }
            windows = @(@{ hwnd = '0x00001234'; occluding_window_count = 0; dwm_cloaked = $false; iconic = $false })
        }
        $resStabReceipt = Invoke-ReproSchedule `
            -RepoRoot $repoRoot -Cases @('default-baseline') -RepeatInt 1 -OrderName 'grouped' `
            -OutDir '.build/bh07-firefox-native-controls-tmp/e2e-nr9-capture-to-receipt' `
            -SampleIntervalMs 200 -MaxSamples 10 -MaxWindows 32 -OpenTimeoutSec 10 -CaseTimeoutSec 10 -CloseTimeoutSec 10 -ObserverTimeoutMs 2000 `
            -DryRun:$false `
            -InjectedCliRunner ({ param($A, $Ar, $W, $T, $S, $Tr) if ($A -eq 'open') { $stateMut.Opened = $true; $stateMut.SpawnedAtUtc = [datetime]::UtcNow; & $Tr 999 $stateMut.SpawnedAtUtc; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } }; if ($A -eq 'close') { $stateMut.Opened = $false; return [pscustomobject]@{ ExitCode = 0; Output = 'ok'; TimedOut = $false; CleanupOk = $true } } }) `
            -InjectedStartRunCodeProcess ({ param($Ar, $W) return (Start-BoundedChildProcess -ExePath $pwshExe -ArgList @('-NoProfile', '-File', $passScript9) -WorkDir $W) }) `
            -InjectedProcessSnapshot ({ param([bool]$D, [hashtable]$St) if (-not $St.Opened) { return @() }; return @([pscustomobject]@{ ProcessId = 999; ParentProcessId = 1; Name = 'cmd.exe'; ExecutablePath = 'C:\Windows\System32\cmd.exe'; CreationTimeUtc = $St.SpawnedAtUtc }, [pscustomobject]@{ ProcessId = 7001; ParentProcessId = 999; Name = 'firefox.exe'; ExecutablePath = (Join-Path $St.ExpectedCache 'firefox-1553\firefox\firefox.exe'); CreationTimeUtc = $St.SpawnedAtUtc }) }) `
            -InjectedSnapshotState $stateMut `
            -InjectedObserverRunner ({ param($St) if ($St -eq 'during_probe') { return $outStab } return $cleanSample9 })
        Assert-Equal $resStabReceipt.ExitCode 1 "1px capture instability flows to receipt failure exit 1"
        Assert-Equal $resStabReceipt.Summary['collection_ok'] $false "1px capture instability collection_ok=false"
        $receiptStab = (Get-Content -LiteralPath (Join-Path $repoRoot ($resStabReceipt.Summary['runs'][0]['output_json_path'])) -Raw) | ConvertFrom-Json -AsHashtable
        Assert-Equal $receiptStab['observer_samples']['during_probe'][0]['snapshot_stable'] $false "receipt records snapshot_stable=false from live capture"

        # 3b) Single-line C# mutant disconnecting ArePassesConsistent from capture MUST fail sensitivity even though comparator remains accurate
        $stabPattern = 'if\s*\(result\.SnapshotStable\s*&&\s*!ArePassesConsistent\(pass1Entries,\s*pass2Entries,\s*\(long\)maxTargetZ\)\)'
        Assert-Equal ([regex]::Matches($baseCs, $stabPattern)).Count 1 "exact single capture stability wiring check in C#"
        $mutStabCs = ($baseCs.Replace('namespace Bh07NativeObserver {', 'namespace Bh07NativeObserverMutStab {'))
        $mutStabCs = [regex]::Replace($mutStabCs, $stabPattern, 'if (maxTargetZ < -999 /* mutant disconnected ArePassesConsistent */)')
        if (-not ('Bh07NativeObserverMutStab.Win32V3' -as [type])) {
            Add-Type -TypeDefinition $mutStabCs -Language CSharp
        }
        $resStabMut = & $makeResolver 0x1234L 1001L ([long[]]@(0x1234L)) ([long[]]@(0x1234L)) @{ 0x1234L = 1001L } @{ 0x1234L = @(10, 20, 110, 120) } @{ 0x1234L = @(10, 21, 110, 121) }
        # Comparator itself still catches shift, while disconnected capture leaks SnapshotStable=$true!
        $eM1 = [Bh07NativeObserverMutStab.WindowGeomEntry]::new(); $eM1.Hwnd = 0x1234; $eM1.ZOrder = 0; $eM1.Visible = $true; $eM1.Iconic = $false; $eM1.HasRect = $true; $eM1.Left = 10; $eM1.Top = 20; $eM1.Right = 110; $eM1.Bottom = 120
        $eM2 = [Bh07NativeObserverMutStab.WindowGeomEntry]::new(); $eM2.Hwnd = 0x1234; $eM2.ZOrder = 0; $eM2.Visible = $true; $eM2.Iconic = $false; $eM2.HasRect = $true; $eM2.Left = 10; $eM2.Top = 21; $eM2.Right = 110; $eM2.Bottom = 121
        $lM1 = [System.Collections.Generic.List[Bh07NativeObserverMutStab.WindowGeomEntry]]::new(); $lM1.Add($eM1)
        $lM2 = [System.Collections.Generic.List[Bh07NativeObserverMutStab.WindowGeomEntry]]::new(); $lM2.Add($eM2)
        Assert-Equal ([Bh07NativeObserverMutStab.Win32V3]::ArePassesConsistent($lM1, $lM2, 0)) $false "mutated class comparator remains accurate"
        $snapStabMut = [Bh07NativeObserverMutStab.Win32V3]::CaptureWithResolver($resStabMut, [int[]]@(1001), 4096)
        Assert-Equal $snapStabMut.SnapshotStable $true "disconnected capture mutant leaks SnapshotStable=true"

        # 4) NR15 single-line rollup mutant: dropping $cannotConcludeNegative wrongly concludes false on missing target_summary
        $rollupAst = $commonAst.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Build-ObserverRollup' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $rollupAst) "Build-ObserverRollup AST found"
        $negPattern = '\$cannotConcludeNegative\s*=\s*\(\$validDuringCount\s*-eq\s*0\)\s*-or\s*\(\$excludedDuringCount\s*-gt\s*0\)'
        Assert-Equal ([regex]::Matches($rollupAst.Extent.Text, $negPattern)).Count 1 "exact single negative-gate line in Build-ObserverRollup"
        $rollupMutText = ($rollupAst.Extent.Text -replace 'function\s+Build-ObserverRollup', 'function Build-ObserverRollupMutNeg') -replace $negPattern, '$cannotConcludeNegative = $false'
        . ([scriptblock]::Create($rollupMutText))
        $missS = [ordered]@{ ok = $true; data_complete = $true; enum_capped = $false; windows_truncated = $true; input_desktop_accessible = $true; windows = @(@{ hwnd = '0x1'; occluding_window_count = 0 }) }
        $okS = [ordered]@{ ok = $true; data_complete = $true; enum_capped = $false; windows_truncated = $false; input_desktop_accessible = $true; target_summary = @{ scope = 'all_target_windows_before_truncation'; hwnd_count = 1; ws_visible_hwnd_count = 1; effectively_shown_hwnd_count = 1; foreground_in_target_tree = $true; any_occluder = $false; any_dwm_cloaked = $false; any_iconic = $false; any_zero_visible_hwnd = $false }; windows = @() }
        $mutRollupRes = Build-ObserverRollupMutNeg -AfterOpenSample $okS -DuringSamples @($missS) -AfterProbeSample $okS -IntervalMs 200 -MaxSamplesCap 10 -MaxWindowsCap 1 -Capped $false
        Assert-Equal $mutRollupRes['any_occluder_during_probe'] $false "mutant without cannotConcludeNegative wrongly concludes false"
    }

    Invoke-Control 'static_safety_ast_finally_close_and_no_unowned_kill' {
        Assert-True (Test-Path -LiteralPath $observerPath -PathType Leaf) "observer exists"
        Assert-True (Test-Path -LiteralPath $commonPath -PathType Leaf) "common exists"
        Assert-True (Test-Path -LiteralPath $reproPath -PathType Leaf) "repro exists"
        $obsSrc = Get-Content -LiteralPath $observerPath -Raw -Encoding UTF8
        $commonSrc = Get-Content -LiteralPath $commonPath -Raw -Encoding UTF8
        $repSrc = Get-Content -LiteralPath $reproPath -Raw -Encoding UTF8

        foreach ($banned in @('GetWindowText', 'GetWindowTextLength', 'GetClassName', 'CopyFromScreen', 'BitBlt', 'PrintWindow', 'MainWindowTitle', 'MainModule', 'ProcessName')) {
            Assert-True (-not $obsSrc.Contains($banned)) "Observer must not reference $banned"
        }
        foreach ($bannedKill in @('Stop-Process', 'taskkill', 'Terminate(')) {
            Assert-True (-not $repSrc.Contains($bannedKill)) "Runner must not kill unowned processes via $bannedKill"
            Assert-True (-not $commonSrc.Contains($bannedKill)) "Common helpers must not kill unowned processes via $bannedKill"
        }

        # AST inspection of TryStatementAst.Finally specifically inside Invoke-ReproSchedule (no cross-block regex)
        $tokens = $null; $errs = $null
        $cTokens = $null; $cErrs = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($commonPath, [ref]$cTokens, [ref]$cErrs)
        Assert-Equal ($cErrs.Count) 0 "common script parses cleanly"
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($reproPath, [ref]$tokens, [ref]$errs)
        Assert-Equal ($errs.Count) 0 "repro script parses cleanly"
        $invokeFn = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-ReproSchedule' }, $true) | Select-Object -First 1
        Assert-True ($null -ne $invokeFn) "Invoke-ReproSchedule exists"
        $tryNodes = $invokeFn.FindAll({ param($n) $n -is [System.Management.Automation.Language.TryStatementAst] -and $null -ne $n.Finally }, $true)
        $hasCloseInFinally = $false
        foreach ($tn in $tryNodes) {
            if ($tn.Finally.Extent.Text -match '\$plan\.close_argv' -and $tn.Finally.Extent.Text -match 'Invoke-BoundedProcess') {
                $hasCloseInFinally = $true
                break
            }
        }
        Assert-True $hasCloseInFinally "Invoke-ReproSchedule TryStatementAst.Finally executes close_argv via Invoke-BoundedProcess"
    }
} finally {
    if (Test-Path -LiteralPath $scratchDir) {
        Remove-Item -LiteralPath $scratchDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$summary = [ordered]@{
    total_controls  = $script:TotalControls
    failed_controls = $script:FailedControls
    file_sha256     = [ordered]@{
        observer = Get-FileSha256Lower -FilePath $observerPath
        common   = Get-FileSha256Lower -FilePath $commonPath
        repro    = Get-FileSha256Lower -FilePath $reproPath
        controls = Get-FileSha256Lower -FilePath $PSCommandPath
        probe    = Get-FileSha256Lower -FilePath $probePath
    }
} | ConvertTo-Json -Compress
Write-Output $summary

if ($script:FailedControls -gt 0) {
    exit 1
}
exit 0
