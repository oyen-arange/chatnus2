; The Windows installer, built with Inno Setup by .github/workflows/release.yml:
;   ISCC.exe /DVersion=0.2.0 tools\windows_installer.iss
; It installs for the current user, so it needs no administrator. Projects stay in
; Documents\Motive when Motive is uninstalled.
[Setup]
; Never change AppId: it is how an update finds the installed version.
AppId={{35049BA8-E295-4303-AA43-91197A2E56BE}
AppName=Motive
AppVersion={#Version}
AppPublisher=coflyn
DefaultDirName={autopf}\Motive
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
SetupIconFile=..\app\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\motive.exe
WizardStyle=modern
OutputDir=..\dist
OutputBaseFilename=Motive-{#Version}-windows-setup

[Tasks]
Name: desktopicon; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked

[Files]
Source: "..\app\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{autoprograms}\Motive"; Filename: "{app}\motive.exe"
Name: "{autodesktop}\Motive"; Filename: "{app}\motive.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\motive.exe"; Description: "{cm:LaunchProgram,Motive}"; Flags: nowait postinstall skipifsilent
