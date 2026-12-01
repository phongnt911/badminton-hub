$ErrorActionPreference = 'Stop'
# OS-clipboard Firefox headed runtime r1 (01/12). Harness scripts/bh07_browser/firefox_headed_os_clipboard.ps1 at 247abaa, unchanged.
# Requires: bh07-android stack running, session 0099 prepared (prep_session_0099.py), expected file present.
$root = '.build/osclip-runtime/r2'
New-Item -ItemType Directory -Force $root | Out-Null
$fp = 'docs/reviews/bh07/machine_handoff_20261201_tools/db_fingerprint.py'
$prov = '.build/lifecycle-2p-newmachine/build-provenance.json'
$expected = '.build/web-lifecycle-20261113/copy-qr-private-expected.json'
python -I $fp "$root/before-fingerprint.json"
$srv = Start-Process python -ArgumentList '-I','-m','http.server','8088','--bind','127.0.0.1','--directory','build/web' -PassThru -WindowStyle Hidden -RedirectStandardError "$root/server.err" -RedirectStandardOutput "$root/server.out"
Start-Sleep 3
try {
  $p = Get-Content $prov -Raw | ConvertFrom-Json
  $bad = 0
  foreach ($a in $p.artifacts.PSObject.Properties) { $t = New-TemporaryFile; Invoke-WebRequest -Uri "http://127.0.0.1:8088/$($a.Name)" -OutFile $t -UseBasicParsing; $h = (Get-FileHash $t).Hash.ToLower(); Remove-Item $t; if ($h -ne $a.Value) { $bad++ } }
  "served_mismatch=$bad"
  if ($bad -ne 0) { throw 'served bytes mismatch' }
  foreach ($m in @('cohost_copy', 'guest_qr')) {
    pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_os_clipboard.ps1 -Mode $m -Label "osclip-r2-$($m.Replace('_','-'))" -DriverTimeoutSeconds 300 -MaxSamples 600 *> "$root/$m-run.log"
    "${m}_exit=$LASTEXITCODE"
  }
} finally {
  if (-not $srv.HasExited) { Stop-Process -Id $srv.Id; $srv.WaitForExit(10000) | Out-Null }
  python -I $fp "$root/after-fingerprint.json"
  if (Test-Path $expected) { Remove-Item $expected }
  "expected_file_absent=$(-not (Test-Path $expected))"
}
