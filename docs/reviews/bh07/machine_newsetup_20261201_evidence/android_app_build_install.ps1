# Build debug APK against the local bh07-android stack, install on emulator-5554, adb reverse 54321, launch. Run from repo root.
$la = $env:LOCALAPPDATA
$env:JAVA_HOME = (Get-ChildItem "$la\Programs\jdk17" -Directory | Select-Object -First 1).FullName
$sdk = "$la\Android\Sdk"; $env:ANDROID_HOME = $sdk
$adb = "$sdk\platform-tools\adb.exe"
$t0 = Get-Date
flutter build apk --debug --dart-define-from-file=.build/android-local-runtime/flutter-local.json 2>&1 | Select-Object -Last 5
"build_exit=$LASTEXITCODE build_s=$([int]((Get-Date)-$t0).TotalSeconds)"
$apk = 'build\app\outputs\flutter-apk\app-debug.apk'
if (-not (Test-Path $apk)) { 'apk_missing'; exit 1 }
& $adb -s emulator-5554 install -r $apk 2>&1 | Select-Object -Last 1
& $adb -s emulator-5554 reverse tcp:54321 tcp:54321
& $adb -s emulator-5554 reverse --list
& $adb -s emulator-5554 shell monkey -p com.badmintonhub.badminton_hub -c android.intent.category.LAUNCHER 1 2>&1 | Select-Object -Last 1
Start-Sleep 15
& $adb -s emulator-5554 shell pidof com.badmintonhub.badminton_hub
& $adb -s emulator-5554 exec-out screencap -p > .build\android-emulator-launch.png
"screenshot_bytes=$((Get-Item .build\android-emulator-launch.png).Length)"
