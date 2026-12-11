#define MyAppName "墨屿酒馆"
#define MyAppExeName "tavern_app.exe"
#ifndef MyAppVersion
  #define MyAppVersion "0.2.0"
#endif

[Setup]
AppId={{8F9D4E1A-3B2C-4A7E-9D1F-6C5B4A3E2D10}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} 桌面剧场版 {#MyAppVersion}
AppPublisher=Moyu Books · 墨屿酒馆
AppPublisherURL=https://tavern.moyubooks.icu
AppSupportURL=https://tavern.moyubooks.icu
AppUpdatesURL=https://tavern.moyubooks.icu
; 原生 64 位安装程序：准确管理 64 位 tavern_app.exe 进程与文件锁
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; 默认纯当前用户级安装（无需管理员权限、不弹 UAC），仅命令行显式 /ALLUSERS 才提权
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=commandline
DefaultDirName={localappdata}\Programs\MoyuTavern
DefaultGroupName=墨屿酒馆
DisableWelcomePage=no
DisableDirPage=no
AlwaysShowDirOnReadyPage=yes
DisableProgramGroupPage=yes
AllowNoIcons=yes
UninstallFilesDir={app}
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName}（桌面剧场版）
OutputDir=..\..\..\
OutputBaseFilename=MoyuTavern-Setup-win64
SetupIconFile=..\runner\resources\app_icon.ico
; 二次元星夜高定主题（Inno Setup 6.7 原生现代暗夜星蓝 + 暗黑标题栏 + 无老式凹凸线 + 2x 超清夜樱少女立绘海报）
WizardStyle=modern dark polar includetitlebar hidebevels
WizardSizePercent=120,115
WizardImageFile=wizard_banner.png
WizardSmallImageFile=wizard_small.png
WizardImageBackColor=clNone
WizardSmallImageBackColor=clNone
WizardImageStretch=yes
Compression=lzma2/fast
LZMANumBlockThreads=4
SolidCompression=yes
CloseApplications=yes
CloseApplicationsFilter=*.exe,*.dll
RestartApplications=no

[Languages]
Name: "chinesesimplified"; MessagesFile: "compiler:Default.isl,ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\{#MyAppExeName}"; Flags: nowait skipifnotsilent

[Code]
function IsDirWritable(const TargetDir: string): Boolean;
var
  ProbeDir: string;
  ParentDir: string;
  TestFile: string;
begin
  Result := False;
  ProbeDir := RemoveBackslashUnlessRoot(Trim(TargetDir));
  if ProbeDir = '' then
    Exit;

  while (ProbeDir <> '') and (not DirExists(ProbeDir)) do
  begin
    ParentDir := ExtractFileDir(ProbeDir);
    if ParentDir = ProbeDir then
      Break;
    ProbeDir := ParentDir;
  end;

  if (ProbeDir = '') or (not DirExists(ProbeDir)) then
    Exit;

  TestFile := AddBackslash(ProbeDir) + '.moyu_write_probe.tmp';
  if SaveStringToFile(TestFile, 'ok', False) then
  begin
    DeleteFile(TestFile);
    Result := True;
  end;
end;

function PickWritableUserDir(): string;
var
  Cand1, Cand2, Cand3: string;
begin
  Cand1 := ExpandConstant('{localappdata}\Programs\MoyuTavern');
  if IsDirWritable(Cand1) then
  begin
    Result := Cand1;
    Exit;
  end;

  Cand2 := ExpandConstant('{localappdata}\MoyuTavern');
  if IsDirWritable(Cand2) then
  begin
    Result := Cand2;
    Exit;
  end;

  Cand3 := ExpandConstant('{userdocs}\MoyuTavern');
  Result := Cand3;
end;

procedure InitializeWizard();
var
  CurrentDir: string;
begin
  { 二次元剧场高定字体与樱粉星辉主标题点缀 }
  WizardForm.WelcomeLabel1.Font.Name := 'Microsoft YaHei UI';
  WizardForm.WelcomeLabel1.Font.Size := 16;
  WizardForm.WelcomeLabel1.Font.Style := [fsBold];
  WizardForm.WelcomeLabel1.Font.Color := $00B492FB; { 柔星樱粉 #FB92B4 (BGR) }

  WizardForm.FinishedHeadingLabel.Font.Name := 'Microsoft YaHei UI';
  WizardForm.FinishedHeadingLabel.Font.Size := 16;
  WizardForm.FinishedHeadingLabel.Font.Style := [fsBold];
  WizardForm.FinishedHeadingLabel.Font.Color := $00B492FB;

  WizardForm.WelcomeLabel2.Font.Name := 'Microsoft YaHei UI';
  WizardForm.WelcomeLabel2.Font.Size := 9;
  WizardForm.FinishedLabel.Font.Name := 'Microsoft YaHei UI';
  WizardForm.FinishedLabel.Font.Size := 9;

  { 非管理员安装时自动检测历史/默认路径是否可写，不可写则无缝切回个人可写目录 }
  if not IsAdminInstallMode then
  begin
    CurrentDir := WizardForm.DirEdit.Text;
    if not IsDirWritable(CurrentDir) then
      WizardForm.DirEdit.Text := PickWritableUserDir();
  end;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  SafeDir: string;
begin
  Result := True;
  if (CurPageID = wpSelectDir) and (not IsAdminInstallMode) then
  begin
    if not IsDirWritable(WizardDirValue) then
    begin
      SafeDir := PickWritableUserDir();
      if MsgBox(
        '当前所选安装目录需要管理员权限才能写入：' + #13#10 +
        WizardDirValue + #13#10#13#10 +
        '是否自动切换到免管理员权限的用户目录继续安装？' + #13#10 +
        SafeDir,
        mbConfirmation,
        MB_YESNO
      ) = IDYES then
      begin
        WizardForm.DirEdit.Text := SafeDir;
        Result := True;
      end
      else
        Result := False;
    end;
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  ResultCode: Integer;
begin
  Result := '';
  { 温和关闭当前用户正在运行的旧版酒馆并等待释放 libmpv/WebView2 等 DLL 锁，避免非管理员覆盖报 Code 5 }
  Exec(
    ExpandConstant('{sys}\taskkill.exe'),
    '/IM {#MyAppExeName}',
    '',
    SW_HIDE,
    ewWaitUntilTerminated,
    ResultCode
  );
  if ResultCode = 0 then
  begin
    Sleep(500);
    Exec(
      ExpandConstant('{sys}\taskkill.exe'),
      '/F /T /IM {#MyAppExeName}',
      '',
      SW_HIDE,
      ewWaitUntilTerminated,
      ResultCode
    );
    Sleep(350);
  end
  else
  begin
    Sleep(250);
  end;
end;
