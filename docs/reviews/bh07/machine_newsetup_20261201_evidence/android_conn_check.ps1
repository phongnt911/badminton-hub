# Restart local stack + emulator, launch app, and check that app requests reach Kong via adb reverse. Run from repo root.
$ErrorActionPreference = 'Continue'
$sdk = "$env:LOCALAPPDATA\Android\Sdk"; $adb = "$sdk\platform-tools\adb.exe"
docker start bh07-android-db | Out-Null
for ($i = 0; $i -lt 30; $i++) { docker exec bh07-android-db pg_isready -U postgres *> $null; if ($LASTEXITCODE -eq 0) { break }; Start-Sleep 2 }
docker start bh07-android-auth bh07-android-rest bh07-android-kong | Out-Null
Start-Sleep 8
python -I "$PSScriptRoot\health.py"
if (-not ((& $adb devices) -match 'emulator-\d+\s+device')) {
  Start-Process "$sdk\emulator\emulator.exe" -ArgumentList '-avd','bh07_api36','-no-snapshot-save','-no-boot-anim','-no-audio' -WindowStyle Minimized | Out-Null
  & $adb wait-for-device
  $deadline = (Get-Date).AddSeconds(300)
  do { Start-Sleep 3; $b = (& $adb shell getprop sys.boot_completed 2>$null).Trim() } while ($b -ne '1' -and (Get-Date) -lt $deadline)
  "boot_completed=$b"
}
& $adb reverse tcp:54321 tcp:54321 | Out-Null
"reverse=$((& $adb reverse --list) -join ';')"
$since = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
& $adb shell am force-stop com.badmintonhub.badminton_hub
& $adb shell monkey -p com.badmintonhub.badminton_hub -c android.intent.category.LAUNCHER 1 *> $null
Start-Sleep 25
"app_pid=$(& $adb shell pidof com.badmintonhub.badminton_hub)"
$log = docker logs --since $since bh07-android-kong 2>&1 | Select-String -Pattern '"(GET|POST|HEAD|OPTIONS) '
"kong_requests_since_launch=$(@($log).Count)"
@($log) | ForEach-Object { if ($_ -match '"(\w+) (/[^ ?]*)[^"]*" (\d{3})') { "$($Matches[1]) $($Matches[2]) $($Matches[3])" } } | Group-Object | ForEach-Object { "$($_.Count)x $($_.Name)" }
& $adb exec-out screencap -p > .build\android-conn.png
