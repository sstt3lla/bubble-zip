# Installs the built Bubble Zip, opens it, installs it again over itself and removes it, checking each step.
# Only for a throwaway machine: it changes the PC it runs on. Pictures of the windows go to .\screens.
$ErrorActionPreference = 'Stop'
if (-not $env:GITHUB_ACTIONS) { throw 'Only for a GitHub machine.' }
$app = "$env:ProgramFiles\Bubble Zip"
$installer = (Get-ChildItem build\Bubble-Zip-*-x64.exe).FullName
New-Item -ItemType Directory -Force screens | Out-Null
$bad = 0
function Check($name, $ok, $note = '') { if ($ok) { "ok    $name" } else { "FAIL  $name  $note"; $script:bad++ } }
function Run($file, $arguments) { (Start-Process $file $arguments -Wait -PassThru).ExitCode }

Add-Type -AssemblyName System.Drawing
Add-Type 'using System; using System.Runtime.InteropServices; public static class W {
  public struct R { public int L, T, Ri, B; }
  [DllImport("user32")] public static extern bool GetWindowRect(IntPtr w, out R r);
  [DllImport("user32")] public static extern bool SetProcessDPIAware();
  [DllImport("user32")] public static extern bool PrintWindow(IntPtr w, IntPtr dc, uint flags); }'
[W]::SetProcessDPIAware() | Out-Null

function Open($name, $arguments) {
  $p = Start-Process "$app\BubbleZip.exe" $arguments -PassThru
  foreach ($i in 1..40) { Start-Sleep -Milliseconds 500; $p.Refresh(); if ($p.HasExited -or $p.MainWindowHandle -ne 0) { break } }
  Start-Sleep 3
  $p.Refresh()
  Check "opens: $name" (-not $p.HasExited -and $p.MainWindowHandle -ne 0) "exit code $($p.ExitCode)"
  if (-not $p.HasExited -and $p.MainWindowHandle -ne 0) {
    $r = New-Object W+R
    [W]::GetWindowRect($p.MainWindowHandle, [ref]$r) | Out-Null
    $b = New-Object Drawing.Bitmap ($r.Ri - $r.L), ($r.B - $r.T)
    $g = [Drawing.Graphics]::FromImage($b)
    $dc = $g.GetHdc(); [W]::PrintWindow($p.MainWindowHandle, $dc, 2) | Out-Null; $g.ReleaseHdc($dc)
    $b.Save("$pwd\screens\$name.png")
    "      window $($b.Width) x $($b.Height), memory $([int]($p.WorkingSet64 / 1MB)) MB"
  }
  $p
}

'== install'
Check 'the installer finishes' ((Run $installer '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=screens\install.log') -eq 0)
Check 'the service runs' ((Get-Service BubbleZip -ErrorAction SilentlyContinue).Status -eq 'Running')
$menu = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs"
Check 'the Start menu' ((Get-ChildItem $menu -Filter 'Bubble Zip*.lnk').Count -eq 2)
Check 'version' ((Get-Item "$app\BubbleZip.exe").VersionInfo.ProductVersion -eq (Get-Content VERSION).Trim())

'== open'
foreach ($s in @(@('home', '--scenario demo --language ru'), @('rules-dark', '--scenario demo --tab rules --appearance dark'), @('setup', '--scenario conflicts --setup 2 --language ru'))) {
  $p = Open $s[0] $s[1]
  if ($p -is [array]) { $p | Where-Object { $_ -is [string] }; $p = $p[-1] }
  if (-not $p.HasExited) { $p.Kill(); $p.WaitForExit() }
}
$real = Open 'first-start' '--language ru'
$real | Where-Object { $_ -is [string] }
$real = @($real)[-1]

'== install over itself while open'
Check 'the installer finishes' ((Run $installer '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /LOG=screens\again.log') -eq 0)
Check 'the old window is closed' $real.HasExited
Check 'the service runs' ((Get-Service BubbleZip).Status -eq 'Running')

'== remove'
Check 'the uninstaller finishes' ((Run "$app\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART') -eq 0)
foreach ($i in 1..20) { if (-not (Test-Path "$app\BubbleZip.exe")) { break }; Start-Sleep -Milliseconds 500 }
Check 'no service' (-not (Get-Service BubbleZip -ErrorAction SilentlyContinue))
Check 'no files' (-not (Test-Path "$app\BubbleZip.exe"))
Check 'no folder of the service' (-not (Test-Path "$env:ProgramData\BubbleZip\service"))
netsh wfp show filters file=screens\filters.xml | Out-Null
Check 'no filters' (-not (Select-String -Path screens\filters.xml -Pattern 'Bubble ?Zip' -Quiet))
Remove-Item screens\filters.xml
Check 'internet' ((Invoke-WebRequest https://github.com -UseBasicParsing).StatusCode -eq 200)

$log = "$env:APPDATA\Bubble Zip"
if (Test-Path $log) { Get-ChildItem $log -Recurse -Filter '*.log' | ForEach-Object { "== $($_.Name)"; Get-Content $_ -Tail 40 } }
if ($bad) {
  '== crashes'
  Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = '.NET Runtime' } -MaxEvents 2 -ErrorAction SilentlyContinue | ForEach-Object { $_.Message }
}
if ($bad) { "== $bad failed"; exit 1 }
'== all good'
