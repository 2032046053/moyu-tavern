#define MyAppName "Moyu Tavern"
#define MyAppExeName "tavern_app.exe"
#ifndef MyAppVersion
  #define MyAppVersion "0.2.0"
#endif

[Setup]
AppId={{8F9D4E1A-3B2C-4A7E-9D1F-6C5B4A3E2D10}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher=Moyu Books
AppPublisherURL=https://tavern.moyubooks.icu
DefaultDirName={localappdata}\Programs\MoyuTavern
DefaultGroupName=Moyu Tavern
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
OutputDir=..\..\..\
OutputBaseFilename=MoyuTavern-Setup-win64
SetupIconFile=..\runner\resources\app_icon.ico
Compression=lzma2/fast
LZMANumBlockThreads=4
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
