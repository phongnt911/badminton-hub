# Tap "Khám phá buổi công khai" on guest home and count Kong requests that follow. Run from repo root.
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
$since = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
& $adb shell input tap 540 430
Start-Sleep 12
$log = docker logs --since $since bh07-android-kong 2>&1 | Select-String -Pattern '"(GET|POST|HEAD|OPTIONS) '
"kong_requests_after_tap=$(@($log).Count)"
@($log) | ForEach-Object { if ($_ -match '"(\w+) (/[^ ?]*)[^"]*" (\d{3})') { "$($Matches[1]) $($Matches[2]) $($Matches[3])" } } | Group-Object | ForEach-Object { "$($_.Count)x $($_.Name)" }
& $adb exec-out screencap -p > .build\android-conn-tap.png
