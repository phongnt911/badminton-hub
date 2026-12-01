$ErrorActionPreference = 'Stop'
# Adapted from docs/reviews/bh07/firefox_lifecycle_2p_20261201_evidence/run_2p_r3.ps1 for the new machine (01/12).
# Differences: fingerprint via handoff db_fingerprint.py; provenance generated for this machine's build; stack left running at end.
$root = '.build/lifecycle-2p-newmachine/r1'
New-Item -ItemType Directory -Force $root | Out-Null
$fp = 'docs/reviews/bh07/machine_handoff_20261201_tools/db_fingerprint.py'
$fixture = 'docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py'
$prov = '.build/lifecycle-2p-newmachine/build-provenance.json'
docker inspect -f '{{.Name}} {{.State.Status}}' bh07-android-db bh07-android-auth bh07-android-rest bh07-android-kong | Set-Content "$root/containers-initial.txt"
python -I $fp "$root/before-fingerprint.json"
python -I $fixture seed firefox-r1
if ($LASTEXITCODE -ne 0) { throw 'seed failed' }
$srv = Start-Process python -ArgumentList '-I','-m','http.server','8088','--bind','127.0.0.1','--directory','build/web' -PassThru -WindowStyle Hidden -RedirectStandardError "$root/server.err" -RedirectStandardOutput "$root/server.out"
Start-Sleep 3
try {
  $p = Get-Content $prov -Raw | ConvertFrom-Json
  $tbl = [ordered]@{}; $bad = 0
  foreach ($a in $p.artifacts.PSObject.Properties) { $t = New-TemporaryFile; Invoke-WebRequest -Uri "http://127.0.0.1:8088/$($a.Name)" -OutFile $t -UseBasicParsing; $h = (Get-FileHash $t).Hash.ToLower(); Remove-Item $t; $tbl[$a.Name] = $h; if ($h -ne $a.Value) { $bad++ } }
  $tbl | ConvertTo-Json | Set-Content -Encoding utf8NoBOM "$root/served-http-hashes.json"
  "served_mismatch=$bad"
  if ($bad -ne 0) { throw 'served bytes mismatch' }
  pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_guarded_twophase.ps1 -FixtureLabel firefox-r1 -Mode precondition -Label lifecycle-2p-nm-r1 -DriverTimeoutSeconds 300 -MaxSamples 600 *> "$root/twophase-run.log"
  "twophase_exit=$LASTEXITCODE"
} finally {
  if (-not $srv.HasExited) { Stop-Process -Id $srv.Id; $srv.WaitForExit(10000) | Out-Null }
  python -I $fixture cleanup firefox-r1
  "cleanup_exit=$LASTEXITCODE"
  python -I $fp "$root/after-fingerprint.json"
  docker ps -a --filter "name=bh07-android" --format "{{.Names}}={{.State}}"
}
