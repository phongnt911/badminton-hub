$ErrorActionPreference = 'Stop'
$b = '.build/bh07-firefox-headed-input'
$out = '.build/firefox-native-root-20261130/occlusion/pref'
New-Item -ItemType Directory -Force $out | Out-Null
$src = [IO.File]::ReadAllText("$b/driver-occlusion-off-final.js")
$cases = @(
  @{ name = 'occl30-prefoff-1'; cfg = "$b/occlusion-off-final-config.json" },
  @{ name = 'occl30-prefon-1';  cfg = "$b/occlusion-on-control-config.json" },
  @{ name = 'occl30-prefoff-2'; cfg = "$b/occlusion-off-final-config.json" },
  @{ name = 'occl30-prefon-2';  cfg = "$b/occlusion-on-control-config.json" }
)
$before = @(Get-CimInstance Win32_Process -Filter "Name='firefox.exe'" | Where-Object { $_.ExecutablePath -like '*ms-playwright*' }).Count
if ($before -ne 0) { throw 'pre-existing ms-playwright firefox' }
$occ = Start-Process pwsh -ArgumentList '-NoProfile','-WindowStyle','Hidden','-File','.build/firefox-native-root-20261130/occluder.ps1','-MaxSeconds','900' -PassThru
Start-Sleep 3
$results = @()
try {
  foreach ($c in $cases) {
    $drv = "$out/driver-$($c.name).js"
    [IO.File]::WriteAllText($drv, $src.Replace('occlusion-off-final', $c.name))
    $s = "-s=bh07-ff30-$($c.name)"
    $r = [ordered]@{ case = $c.name; config = $c.cfg; config_sha256 = (Get-FileHash $c.cfg).Hash.ToLower(); driver_sha256 = (Get-FileHash $drv).Hash.ToLower(); occluder_alive = -not $occ.HasExited }
    try {
      npx.cmd --no-install playwright-cli $s open about:blank --browser=firefox --headed "--config=$($c.cfg)" *> "$out/$($c.name)-open.log"
      $r.open_exit = $LASTEXITCODE
      Start-Sleep 2
      $pids = @(Get-CimInstance Win32_Process -Filter "Name='firefox.exe'" | Where-Object { $_.ExecutablePath -like '*ms-playwright*' } | ForEach-Object { $_.ProcessId })
      $r.firefox_pid_count = $pids.Count
      $obs = pwsh -NoProfile -File scripts/bh07_browser/firefox_native_window_observer.ps1 -Stage after_open -TargetPids ($pids -join ',') | Out-String
      $obs | Set-Content "$out/$($c.name)-observer.json"
      $oj = $obs | ConvertFrom-Json
      $r.observer_ok = $oj.ok; $r.foreground_in_target_tree = $oj.foreground_in_target_tree; $r.any_occluder = $oj.target_summary.any_occluder
      npx.cmd --no-install playwright-cli $s run-code "--filename=$drv" *> "$out/$($c.name)-probe.log"
      $r.probe_exit = $LASTEXITCODE
    } finally {
      npx.cmd --no-install playwright-cli $s close *> "$out/$($c.name)-close.log"
      $r.close_exit = $LASTEXITCODE
    }
    $results += $r
  }
} finally {
  if (-not $occ.HasExited) { Stop-Process -Id $occ.Id; $occ.WaitForExit(10000) | Out-Null }
}
$results | ConvertTo-Json -Depth 3 | Set-Content -Encoding utf8NoBOM "$out/pref-invocations.json"
$results | ForEach-Object { "{0} open={1} fg={2} occl={3} probe_exit={4} close={5}" -f $_.case, $_.open_exit, $_.foreground_in_target_tree, $_.any_occluder, $_.probe_exit, $_.close_exit }
