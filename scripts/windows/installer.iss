; The Windows installer. scripts\windows\build_installer.ps1 calls it with the version.
#ifndef Version
  #error Use scripts\windows\build_installer.ps1
#endif
#define Name "RestoreAI Studio"

[Setup]
AppId={{7D0B5C1E-3B0F-4E61-9C0B-5A8E0F6B21D4}
AppName={#Name}
AppVersion={#Version}
AppPublisher={#Name}
VersionInfoVersion={#Version}
; For the current user, so no administrator is needed. The person can choose "for all users" instead.
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
DefaultDirName={autopf}\{#Name}
DisableProgramGroupPage=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
SourceDir=..\..
OutputDir=dist
OutputBaseFilename=RestoreAI-Studio-{#Version}-Setup
SetupIconFile=apps\windows\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\restoreai_studio.exe
UninstallDisplayName={#Name}
Compression=lzma2/normal
SolidCompression=yes
LZMAUseSeparateProcess=yes
WizardStyle=modern
CloseApplications=force
RestartApplications=no

[Tasks]
Name: desktop; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked

[InstallDelete]
; Files of an older version must not mix with the new ones. Only folders of the program; projects are elsewhere.
Type: filesandordirs; Name: "{app}\python"
Type: filesandordirs; Name: "{app}\ai_engine"
Type: filesandordirs; Name: "{app}\windows_engine"
Type: filesandordirs; Name: "{app}\cloud"
Type: filesandordirs; Name: "{app}\database"
Type: filesandordirs; Name: "{app}\models"
Type: filesandordirs; Name: "{app}\scripts"
Type: filesandordirs; Name: "{app}\docs"
Type: filesandordirs; Name: "{app}\data"

[Files]
Source: "dist\RestoreAI\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{autoprograms}\{#Name}"; Filename: "{app}\restoreai_studio.exe"
Name: "{autodesktop}\{#Name}"; Filename: "{app}\restoreai_studio.exe"; Tasks: desktop

[Run]
Filename: "{app}\restoreai_studio.exe"; Description: "{cm:LaunchProgram,{#Name}}"; Flags: nowait postinstall skipifsilent

[Code]
procedure CurUninstallStepChanged(Step: TUninstallStep);
var
  Data: String;
begin
  Data := ExpandConstant('{localappdata}\RestoreAI');
  if (Step = usPostUninstall) and DirExists(Data) then
    SuppressibleMsgBox('Your projects, results and downloaded AI models were kept in:' + #13#10 + Data + #13#10 + #13#10 +
      'Delete this folder yourself if you do not need them any more.', mbInformation, MB_OK, IDOK);
end;
