$ErrorActionPreference = 'Stop'
$root = '.build/firefox-native-root-20261130/lifecycle-p1/r2'
New-Item -ItemType Directory -Force $root | Out-Null
$fp = '<orchestrator-scratchpad>/fp.py'  # redacted local path; script content in report
docker inspect -f '{{.Name}} {{.State.Status}}' bh07-android-db bh07-android-auth bh07-android-rest bh07-android-kong | Set-Content "$root/containers-initial.txt"
docker start bh07-android-db | Out-Null
for ($i = 0; $i -lt 30; $i++) { docker exec bh07-android-db pg_isready -U postgres *> $null; if ($LASTEXITCODE -eq 0) { break }; Start-Sleep 2 }
docker start bh07-android-auth bh07-android-rest bh07-android-kong | Out-Null
Start-Sleep 8
python -I $fp "$root/before-fingerprint.json"
python -I docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py seed firefox-r2
$srv = Start-Process python -ArgumentList '-I','-m','http.server','8088','--bind','127.0.0.1','--directory','build/web' -PassThru -WindowStyle Hidden -RedirectStandardError "$root/server.err" -RedirectStandardOutput "$root/server.out"
Start-Sleep 3
try {
  $prov = Get-Content .build/firefox-native-root-20261130/lifecycle-p1/build-provenance.json -Raw | ConvertFrom-Json
  $bad = 0
  foreach ($p in $prov.artifacts.PSObject.Properties) { $t = New-TemporaryFile; Invoke-WebRequest -Uri "http://127.0.0.1:8088/$($p.Name)" -OutFile $t -UseBasicParsing; if ((Get-FileHash $t).Hash.ToLower() -ne $p.Value) { $bad++ }; Remove-Item $t }
  "served_mismatch=$bad"
  if ($bad -ne 0) { throw 'served bytes mismatch' }
  pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_guarded_run.ps1 -Driver .build/web-lifecycle-20261113/firefox-r2-prepare.js -Mode precondition -Label lifecycle-p1-ff-r2 -DriverTimeoutSeconds 300 -MaxSamples 600 *> "$root/guarded-run.log"
  "guarded_exit=$LASTEXITCODE"
} finally {
  if (-not $srv.HasExited) { Stop-Process -Id $srv.Id; $srv.WaitForExit(10000) | Out-Null }
}
