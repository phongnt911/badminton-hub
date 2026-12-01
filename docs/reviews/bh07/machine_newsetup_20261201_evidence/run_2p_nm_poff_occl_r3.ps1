$ErrorActionPreference = 'Stop'
# r3: run_2p_nm_poff_r2.ps1 + disposable TopMost occluder (docs/reviews/bh07/firefox_occlusion_20261130_evidence/occluder.ps1, 900 s hard bound)
# started before the harness and stopped by its own PID afterwards. Owner approved (01/12, option 2).
$root = '.build/lifecycle-2p-newmachine/r3'
New-Item -ItemType Directory -Force $root | Out-Null
$fp = 'docs/reviews/bh07/machine_handoff_20261201_tools/db_fingerprint.py'
$fixture = 'docs/reviews/bh07/web_lifecycle_copy_20261113_evidence/lifecycle_fixture.py'
$prov = '.build/lifecycle-2p-newmachine/build-provenance.json'
$occScript = 'docs/reviews/bh07/firefox_occlusion_20261130_evidence/occluder.ps1'
$occLog = [ordered]@{ occluder_sha256 = (Get-FileHash $occScript).Hash.ToLower() }
docker inspect -f '{{.Name}} {{.State.Status}}' bh07-android-db bh07-android-auth bh07-android-rest bh07-android-kong | Set-Content "$root/containers-initial.txt"
python -I $fp "$root/before-fingerprint.json"
python -I $fixture seed firefox-r3
if ($LASTEXITCODE -ne 0) { throw 'seed failed' }
$srv = Start-Process python -ArgumentList '-I','-m','http.server','8088','--bind','127.0.0.1','--directory','build/web' -PassThru -WindowStyle Hidden -RedirectStandardError "$root/server.err" -RedirectStandardOutput "$root/server.out"
$occ = $null
Start-Sleep 3
try {
  $p = Get-Content $prov -Raw | ConvertFrom-Json
  $tbl = [ordered]@{}; $bad = 0
  foreach ($a in $p.artifacts.PSObject.Properties) { $t = New-TemporaryFile; Invoke-WebRequest -Uri "http://127.0.0.1:8088/$($a.Name)" -OutFile $t -UseBasicParsing; $h = (Get-FileHash $t).Hash.ToLower(); Remove-Item $t; $tbl[$a.Name] = $h; if ($h -ne $a.Value) { $bad++ } }
  $tbl | ConvertTo-Json | Set-Content -Encoding utf8NoBOM "$root/served-http-hashes.json"
  "served_mismatch=$bad"
  if ($bad -ne 0) { throw 'served bytes mismatch' }
  $occ = Start-Process pwsh -ArgumentList '-NoProfile','-WindowStyle','Hidden','-File',$occScript,'-MaxSeconds','900' -PassThru
  Start-Sleep 3
  $occLog.occluder_pid = $occ.Id
  $occLog.alive_before_harness = -not $occ.HasExited
  $occLog.started_utc = (Get-Date).ToUniversalTime().ToString('o')
  pwsh -NoProfile -File scripts/bh07_browser/firefox_headed_guarded_twophase.ps1 -FixtureLabel firefox-r3 -Mode pref_off -Label lifecycle-2p-nm-poff-occl-r3 -DriverTimeoutSeconds 300 -MaxSamples 600 *> "$root/twophase-run.log"
  "twophase_exit=$LASTEXITCODE"
  $occLog.alive_after_harness = -not $occ.HasExited
} finally {
  if ($null -ne $occ -and -not $occ.HasExited) { Stop-Process -Id $occ.Id; $occ.WaitForExit(10000) | Out-Null }
  if ($null -ne $occ) { $occLog.stopped_exited = $occ.HasExited; $occLog.stopped_utc = (Get-Date).ToUniversalTime().ToString('o') }
  $occLog | ConvertTo-Json | Set-Content -Encoding utf8NoBOM "$root/occluder.json"
  Get-Content "$root/occluder.json"
  if (-not $srv.HasExited) { Stop-Process -Id $srv.Id; $srv.WaitForExit(10000) | Out-Null }
  python -I $fixture cleanup firefox-r3
  "cleanup_exit=$LASTEXITCODE"
  python -I $fp "$root/after-fingerprint.json"
  docker ps -a --filter "name=bh07-android" --format "{{.Names}}={{.State}}"
}
