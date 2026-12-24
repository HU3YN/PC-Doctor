; PC Doctor Setup: installs the portable dashboard (the folder inside
; PCDoctor-dashboard-windows.zip) for the current Windows user, with no
; administrator rights. Built by Build-Installer.ps1 with Inno Setup 6:
;
;   ISCC.exe /DAppVersion=1.0.0 /DBundleDir=<unzipped>\PCDoctor /DOutputDir=dist PCDoctor.iss
;
; What it does:
;   - copies the bundle to %LOCALAPPDATA%\Programs\PC Doctor (only this user
;     and the administrators can change files there, so the PC Doctor
;     window's open-folder guard is satisfied);
;   - a Start menu shortcut, and a desktop one if ticked;
;   - an entry in Settings > Apps (HKCU), with the uninstaller;
;   - on the last page "Diagnose this PC now" (start.pyw --diagnose: PC
;     Doctor starts and runs the whole diagnosis by itself, then opens the
;     health summary) and "Start PC Doctor", both ticked; either starts it.
; On an update it first asks a running PC Doctor to quit (the launcher's
; Local\PCDoctorQuit event) and waits for it; the data folder,
; %LOCALAPPDATA%\PC Doctor, is outside the program folder and never touched.
; The uninstaller does the same, removes the program folder and shortcuts,
; then asks whether to delete the data too (default: keep it; a silent
; uninstall always keeps it).
; Setup also points a "start with Windows" shortcut that a copy unzipped
; by hand made at the installed copy, so the old copy does not start at sign-in.

#ifndef AppVersion
  #error Pass /DAppVersion=<version> (Build-Installer.ps1 does)
#endif
#ifndef BundleDir
  #error Pass /DBundleDir=<the unzipped PCDoctor folder> (Build-Installer.ps1 does)
#endif
#ifndef OutputDir
  #define OutputDir "."
#endif

[Setup]
; The AppId never changes: it is how an update finds the copy it replaces.
AppId={{9D346251-D976-4253-BA26-F9B3A4B1FA8D}
AppName=PC Doctor
AppVersion={#AppVersion}
AppVerName=PC Doctor {#AppVersion}
AppPublisher=PC Doctor
AppPublisherURL=https://github.com/HU3YN/PC-Doctor
AppSupportURL=https://github.com/HU3YN/PC-Doctor
AppUpdatesURL=https://github.com/HU3YN/PC-Doctor/releases
VersionInfoVersion={#AppVersion}
VersionInfoDescription=PC Doctor Setup
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\PC Doctor
DisableDirPage=yes
DisableProgramGroupPage=yes
UsePreviousAppDir=no
OutputDir={#OutputDir}
OutputBaseFilename=PCDoctor-Setup-{#AppVersion}
SetupIconFile={#BundleDir}\app\launcher\pcdoctor.ico
UninstallDisplayIcon={app}\app\launcher\pcdoctor.ico
UninstallDisplayName=PC Doctor
WizardStyle=modern
Compression=lzma2/normal
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
; PC Doctor is closed by Close-PCDoctor below; Windows' Restart Manager only
; for anything else still holding a file, and nothing is started again.
CloseApplications=yes
RestartApplications=no
; A second Setup started while one runs (a double click too many) says so
; and stops, instead of both closing PC Doctor and copying the same files.
SetupMutex=PCDoctorSetup-9D346251

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Put a PC Doctor shortcut on the desktop"; GroupDescription: "Shortcuts:"

[InstallDelete]
; An update replaces the program files whole, so nothing of an older Python
; or dashboard is left beside the new one. app\collector\runs (results and
; saved event logs) is kept.
Type: filesandordirs; Name: "{app}\python"
Type: filesandordirs; Name: "{app}\tesseract"
Type: filesandordirs; Name: "{app}\app\web"
Type: filesandordirs; Name: "{app}\app\launcher"
Type: filesandordirs; Name: "{app}\app\collector\tools"
Type: filesandordirs; Name: "{app}\app\collector\licences"
Type: files; Name: "{app}\app\collector\*"

[Files]
Source: "{#BundleDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "INSTALLED.txt"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
; The same names and target as the shortcuts the PC Doctor window makes for
; a copy unzipped by hand, so these replace those instead of adding a pair.
Name: "{userprograms}\PC Doctor"; Filename: "{app}\python\pythonw.exe"; Parameters: "-I ""{app}\app\launcher\start.pyw"""; WorkingDir: "{app}"; IconFilename: "{app}\app\launcher\pcdoctor.ico"; Comment: "PC Doctor dashboard"
Name: "{userdesktop}\PC Doctor"; Filename: "{app}\python\pythonw.exe"; Parameters: "-I ""{app}\app\launcher\start.pyw"""; WorkingDir: "{app}"; IconFilename: "{app}\app\launcher\pcdoctor.ico"; Comment: "PC Doctor dashboard"; Tasks: desktopicon

[Run]
; Diagnose first, so its start is the one that runs; the second start then
; finds PC Doctor running and only brings its window back (with both ticked
; the launcher sorts it out whichever comes first). Never in a silent install.
Filename: "{app}\python\pythonw.exe"; Parameters: "-I ""{app}\app\launcher\start.pyw"" --diagnose"; WorkingDir: "{app}"; Description: "Diagnose this PC now (about 15 minutes)"; Flags: postinstall nowait skipifsilent
Filename: "{app}\python\pythonw.exe"; Parameters: "-I ""{app}\app\launcher\start.pyw"""; WorkingDir: "{app}"; Description: "Start PC Doctor"; Flags: postinstall nowait skipifsilent

[UninstallDelete]
; What PC Doctor wrote into its program folder while it ran (results and
; event logs in app\collector\runs, Python's caches). Only these folders,
; never {app} as a whole.
Type: filesandordirs; Name: "{app}\app"
Type: filesandordirs; Name: "{app}\python"
Type: filesandordirs; Name: "{app}\tesseract"

[Code]
const
  TrayMutex = 'Local\PCDoctorTray';
  QuitEventName = 'Local\PCDoctorQuit';
  EVENT_MODIFY_STATE = $0002;
  StillRunning = 'PC Doctor is still running. Quit it (in the PC Doctor window: Quit PC Doctor), then try again.';

function OpenEvent(DesiredAccess: DWORD; InheritHandle: BOOL; Name: String): THandle;
  external 'OpenEventW@kernel32.dll stdcall';
function SetEvent(Handle: THandle): BOOL;
  external 'SetEvent@kernel32.dll stdcall';
function CloseHandle(Handle: THandle): BOOL;
  external 'CloseHandle@kernel32.dll stdcall';

{ Asks a running PC Doctor to quit and waits up to 30 seconds for it.
  True when none is running (any more). }
function ClosePCDoctor: Boolean;
var
  Handle: THandle;
  Waited: Integer;
begin
  Result := True;
  if not CheckForMutexes(TrayMutex) then
    Exit;
  Log('PC Doctor is running: asking it to quit');
  Handle := OpenEvent(EVENT_MODIFY_STATE, False, QuitEventName);
  { A PC Doctor that is just starting holds its mutex a moment before it
    makes the event: give it 5 seconds. }
  Waited := 0;
  while (Handle = 0) and (Waited < 5000) and CheckForMutexes(TrayMutex) do
  begin
    Sleep(250);
    Waited := Waited + 250;
    Handle := OpenEvent(EVENT_MODIFY_STATE, False, QuitEventName);
  end;
  if Handle = 0 then
  begin
    if not CheckForMutexes(TrayMutex) then
      Exit;
    { A copy too old to be asked: the technician quits it. }
    Log('PC Doctor did not offer a way to ask it to quit');
    Result := False;
    Exit;
  end;
  SetEvent(Handle);
  CloseHandle(Handle);
  Waited := 0;
  while CheckForMutexes(TrayMutex) and (Waited < 30000) do
  begin
    Sleep(250);
    Waited := Waited + 250;
  end;
  Result := not CheckForMutexes(TrayMutex);
  if Result then
  begin
    Log('PC Doctor quit');
    { Its server has been stopped; give Windows a moment to free the files. }
    Sleep(1500);
  end else
    Log('PC Doctor did not quit within 30 seconds');
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if not ClosePCDoctor then
    Result := StillRunning;
end;

{ A "start with Windows" shortcut (the PC Doctor window makes it) that a
  copy unzipped by hand made starts that old copy: point it at this one, as
  the launcher itself does when it starts. Not logged for the uninstaller,
  which removes it only if it still starts this copy (RemoveStartupShortcut). }
procedure PointStartupShortcutHere;
var
  Link: String;
begin
  Link := ExpandConstant('{userstartup}\PC Doctor.lnk');
  if not FileExists(Link) then
    Exit;
  Log('Pointing the start-with-Windows shortcut at this copy');
  try
    CreateShellLink(Link, 'PC Doctor dashboard', ExpandConstant('{app}\python\pythonw.exe'),
      '-I "' + ExpandConstant('{app}\app\launcher\start.pyw') + '" --background',
      ExpandConstant('{app}'), ExpandConstant('{app}\app\launcher\pcdoctor.ico'), 0, SW_SHOWNORMAL);
  except
    Log('Could not change the start-with-Windows shortcut: ' + GetExceptionMessage);
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    PointStartupShortcutHere;
end;

{ A string as it is stored in UTF-16 inside a shortcut file. }
function Utf16(const S: String): String;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    Result := Result + S[I] + #0;
end;

{ The "start with Windows" shortcut the PC Doctor window makes, removed only
  when it starts this copy (a copy unzipped elsewhere keeps its own). }
procedure RemoveStartupShortcut;
var
  Link, Target, Contents: String;
  Raw: AnsiString;
begin
  Link := ExpandConstant('{userstartup}\PC Doctor.lnk');
  if not FileExists(Link) then
    Exit;
  if not LoadStringFromFile(Link, Raw) then
    Exit;
  Contents := Uppercase(String(Raw));
  Target := Uppercase(ExpandConstant('{app}\python\pythonw.exe'));
  if (Pos(Target, Contents) > 0) or (Pos(Utf16(Target), Contents) > 0) then
  begin
    Log('Removing the start-with-Windows shortcut');
    DeleteFile(Link);
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Data: String;
begin
  if CurUninstallStep = usAppMutexCheck then
  begin
    { After "Are you sure?", before any file is removed. }
    while not ClosePCDoctor do
    begin
      if UninstallSilent then
        Abort;
      if MsgBox(StillRunning, mbError, MB_RETRYCANCEL) <> IDRETRY then
        Abort;
    end;
  end;
  if CurUninstallStep = usUninstall then
    RemoveStartupShortcut;
  if CurUninstallStep = usPostUninstall then
  begin
    Data := ExpandConstant('{localappdata}\PC Doctor');
    if DirExists(Data) and not UninstallSilent then
      if MsgBox('PC Doctor is removed. Also delete your PC Doctor data?' + #13#10#13#10 +
        'That is your account, every run, photo and work-log entry, and the settings, in ' + Data + '. It cannot be undone.' + #13#10#13#10 +
        'No keeps it: installing PC Doctor again picks up where you left off.',
        mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
      begin
        if not DelTree(Data, True, True, True) then
          MsgBox('Some of it could not be deleted. Delete this folder yourself: ' + Data, mbInformation, MB_OK);
      end;
  end;
end;
