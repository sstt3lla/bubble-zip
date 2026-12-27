; The Windows installer of Bubble Zip (Inno Setup 6.3 or later). Built by .github/workflows/windows-installer.yml:
;   iscc /DAppVersion=2.8.0 /DArch=x64 /DSource=<folder with the published app> /O<output> BubbleZip.iss
; Installs over an older version without lowering the wall: only the service rests for a moment, and what
; Windows holds of the wall stays.

#define Service "BubbleZipService.exe"

[Setup]
AppId={{6E0F1B0C-7C0B-4E52-9C0E-3B1E5A5D2F71}
AppName=Bubble Zip
AppVersion={#AppVersion}
AppPublisher=Bubble Zip
VersionInfoVersion={#AppVersion}
VersionInfoProductTextVersion={#AppVersion}
DefaultDirName={autopf}\Bubble Zip
; The service runs from here with the highest rights: the folder has to be one that only administrators change.
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=admin
MinVersion=10.0.17763
#if Arch == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#else
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
#endif
OutputBaseFilename=Bubble-Zip-{#AppVersion}-{#Arch}
SetupIconFile=..\src\BubbleZip.App\Assets\BubbleZip.ico
UninstallDisplayIcon={app}\BubbleZip.exe
UninstallDisplayName=Bubble Zip
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
CloseApplications=no
SetupLogging=yes

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[CustomMessages]
en.TurnOff=turn protection off
ru.TurnOff=выключить защиту
en.TurnOffNote=When Bubble Zip does not open and there is no internet. Your real IP address becomes visible.
ru.TurnOffNote=Когда Bubble Zip не открывается и нет интернета. Настоящий IP-адрес станет виден.
en.ServiceFailed=The Bubble Zip service did not start. Restart the PC and run this installer again.
ru.ServiceFailed=Служба Bubble Zip не запустилась. Перезагрузи компьютер и запусти установщик ещё раз.
en.RemoveFailed=Bubble Zip could not take its protection down, so nothing was removed. Restart the PC and try again.
ru.RemoveFailed=Не получилось снять защиту Bubble Zip, поэтому ничего не удалено. Перезагрузи компьютер и попробуй ещё раз.
en.RemoveData=Delete your connections, rules and settings too?
ru.RemoveData=Удалить и твои подключения, правила и настройки?

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"

[InstallDelete]
Type: files; Name: "{app}\*.dll"
Type: filesandordirs; Name: "{app}\engines"
Type: filesandordirs; Name: "{app}\rules"

[Files]
Source: "{#Source}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Bubble Zip"; Filename: "{app}\BubbleZip.exe"
Name: "{autoprograms}\Bubble Zip - {cm:TurnOff}"; Filename: "{app}\{#Service}"; Parameters: "off --wait"; Comment: "{cm:TurnOffNote}"
Name: "{autodesktop}\Bubble Zip"; Filename: "{app}\BubbleZip.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\BubbleZip.exe"; Description: "{cm:LaunchProgram,Bubble Zip}"; Flags: nowait postinstall skipifsilent runasoriginaluser

[Code]
var
  Resting, Installed: Boolean;

function Run(FileName, Parameters: String): Integer;
begin
  if not Exec(FileName, Parameters, '', SW_HIDE, ewWaitUntilTerminated, Result) then Result := -1;
end;

procedure CloseApp;
begin
  Run(ExpandConstant('{sys}\taskkill.exe'), '/F /IM BubbleZip.exe');
  Run(ExpandConstant('{sys}\taskkill.exe'), '/F /IM bubblezip-mcp.exe');
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  CloseApp;
  { Waits until the service has closed the tunnel. The wall stays up. }
  Resting := Run(ExpandConstant('{sys}\net.exe'), 'stop BubbleZip') = 0;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep <> ssPostInstall then exit;
  Installed := Run(ExpandConstant('{app}\{#Service}'), 'install') = 0;
  if not Installed then SuppressibleMsgBox(CustomMessage('ServiceFailed'), mbError, MB_OK, IDOK);
end;

{ An installation that did not come to its end leaves the old service working. }
procedure DeinitializeSetup;
begin
  if Resting and not Installed then Run(ExpandConstant('{sys}\net.exe'), 'start BubbleZip');
end;

procedure CurUninstallStepChanged(Step: TUninstallStep);
begin
  if Step = usUninstall then
  begin
    CloseApp;
    { Takes the wall down and puts back what Bubble Zip had turned off. Without it the PC would stay closed for good. }
    if Run(ExpandConstant('{app}\{#Service}'), 'uninstall') <> 0 then
    begin
      SuppressibleMsgBox(CustomMessage('RemoveFailed'), mbError, MB_OK, IDOK);
      Abort;
    end;
    RegDeleteValue(HKEY_CURRENT_USER, 'Software\Microsoft\Windows\CurrentVersion\Run', 'Bubble Zip');
  end;
  if (Step = usPostUninstall) and DirExists(ExpandConstant('{userappdata}\Bubble Zip')) then
    if SuppressibleMsgBox(CustomMessage('RemoveData'), mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES then
      DelTree(ExpandConstant('{userappdata}\Bubble Zip'), True, True, True);
end;
