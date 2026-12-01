$ErrorActionPreference = 'Stop'
$root = '.build/firefox-native-root-20261130/lifecycle-2p/r3'
New-Item -ItemType Directory -Force $root | Out-Null
$fp = '<orchestrator-scratchpad>/fp.py'  # redacted local path; same as firefox_lifecycle_p1_20261201_evidence/fp.py
$fixture = 'docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py'
docker inspect -f '{{.Name}} {{.State.Status}}' bh07-android-db bh07-android-auth bh07-android-rest bh07-android-kong | Set-Content "$root/containers-initial.txt"
docker start bh07-android-db | Out-Null
for ($i = 0; $i -lt 30; $i++) { docker exec bh07-android-db pg_isready -U postgres *> $null; if ($LASTEXITCODE -eq 0) { break }; Start-Sleep 2 }
docker start bh07-android-auth bh07-android-rest bh07-android-kong | Out-Null
Start-Sleep 8
python -I $fp "$root/before-fingerprint.json"
python -I $fixture seed firefox-r3
if ($LASTEXITCODE -ne 0) { throw 'seed failed' }
$srv = Start-Process python -ArgumentList '-I','-m','http.server','8088','--bind','127.0.0.1','--directory','build/web' -PassThru -WindowStyle Hidden -RedirectStandardError "$root/server.err" -RedirectStandardOutput "$root/server.out"
Start-Sleep 3
try {
  $prov = Get-Content .build/firefox-native-root-20261130/lifecycle-p1/build-provenance.json -Raw | ConvertFrom-Json
  $tbl = [ordered]@{}; $bad = 0
  foreach ($p in $prov.artifacts.PSObject.Properties) { $t = New-TemporaryFile; Invoke-WebRequest -Uri "http://127.0.0.1:8088/$($p.Name)" -OutFile $t -UseBasicParsing; $h = (Get-FileHash $t).Hash.ToLower(); Remove-Item $t; $tbl[$p.Name] = $h; if ($h -ne $p.Value) { $bad++ } }
  $tbl | ConvertTo-Json | Set-Content -Encoding utf8NoBOM "$root/served-http-hashes.json"
  "served_mismatch=$bad"
  if ($bad -ne 0) { throw 'served bytes mismatch' }
  pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_guarded_twophase.ps1 -FixtureLabel firefox-r3 -Mode precondition -Label lifecycle-2p-ff-r3 -DriverTimeoutSeconds 300 -MaxSamples 600 *> "$root/twophase-run.log"
  "twophase_exit=$LASTEXITCODE"
} finally {
  if (-not $srv.HasExited) { Stop-Process -Id $srv.Id; $srv.WaitForExit(10000) | Out-Null }
  python -I $fixture cleanup firefox-r3
  "cleanup_exit=$LASTEXITCODE"
  python -I $fp "$root/after-fingerprint.json"
  docker stop bh07-android-kong bh07-android-rest bh07-android-auth bh07-android-db | Out-Null
  docker ps -a --filter "name=bh07-android" --format "{{.Names}}={{.State}}"
}
