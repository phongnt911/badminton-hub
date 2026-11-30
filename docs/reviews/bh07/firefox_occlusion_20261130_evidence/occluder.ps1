param([int]$MaxSeconds = 900)
# Disposable local occluder for BH-07 Firefox occlusion experiment.
# Borderless TopMost gray window covering the primary screen; no text, no input capture beyond itself.
# Closes itself after $MaxSeconds (hard bound); visible in taskbar so the owner can close it manually.
if ($MaxSeconds -lt 10 -or $MaxSeconds -gt 900) { exit 2 }
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$f = New-Object System.Windows.Forms.Form
$f.Text = 'BH07 occluder'
$f.FormBorderStyle = 'None'
$f.StartPosition = 'Manual'
$b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$f.Bounds = $b
$f.TopMost = $true
$f.ShowInTaskbar = $true
$f.BackColor = [System.Drawing.Color]::FromArgb(64, 64, 64)
$t = New-Object System.Windows.Forms.Timer
$t.Interval = $MaxSeconds * 1000
$t.Add_Tick({ $t.Stop(); $f.Close() })
$t.Start()
[void]$f.ShowDialog()
