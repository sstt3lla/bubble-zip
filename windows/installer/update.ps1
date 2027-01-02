# Installs Bubble Zip over itself while the protection is on and looks for a way around it all that time.
# Only for a throwaway machine: it changes the network of the PC it runs on. Needs the installer in .\build
# and windows/tests/BubbleZip.Live published to .\live.
$ErrorActionPreference = 'Stop'
if (-not $env:GITHUB_ACTIONS) { throw 'Only for a GitHub machine.' }
$app = "$env:ProgramFiles\Bubble Zip"
$installer = (Get-ChildItem build\Bubble-Zip-*-x64.exe).FullName
$quiet = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
function Install { $p = Start-Process $installer $quiet -PassThru; if (-not $p.WaitForExit(180000) -or $p.ExitCode -ne 0) { throw 'the installer did not finish' } }

'== install'
Install
# The service answers only BubbleZip.exe of its own folder, so the check takes its place until the update puts the app back.
Get-Process BubbleZip -ErrorAction SilentlyContinue | Stop-Process -Force
Stop-Service BubbleZip
Copy-Item live\* $app -Recurse -Force
Start-Service BubbleZip
# If something hangs behind the wall, this opens the network again.
Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', "Start-Sleep 400; & '$app\BubbleZipService.exe' off"

'== protection on'
& "$app\BubbleZip.exe" protect
if ($LASTEXITCODE) { exit 1 }

'== update'
# Under another name, or the installer would close it together with the app.
Copy-Item live\BubbleZip.exe live\watch.exe
$watch = Start-Process live\watch.exe 'watch', 'ready', 'stop' -PassThru -NoNewWindow
$null = $watch.Handle
foreach ($i in 1..100) { if (Test-Path ready) { break }; Start-Sleep -Milliseconds 200 }
if (-not (Test-Path ready)) { throw 'the watch did not start' }
Start-Sleep 2
try { Install } finally { Start-Sleep 3; New-Item stop | Out-Null }
if (-not $watch.WaitForExit(120000) -or $watch.ExitCode -ne 0) { '== failed'; exit 1 }
if ((Get-Item "$app\BubbleZip.dll").Length -eq (Get-Item live\BubbleZip.dll).Length) { 'FAIL  the app was not replaced'; exit 1 }
'== all good'
