; Installer display name. Change this line to use your company's product name.
#define ProductName "企业 RustDesk"
#ifndef RustDeskVersion
  #error Build with build-rustdesk-innosetup.bat
#endif
#ifndef RustDeskExe
  #error Build with build-rustdesk-innosetup.bat
#endif

#define ServerHost GetEnv("RUSTDESK_SETUP_HOST")
#define ServerKey GetEnv("RUSTDESK_SETUP_KEY")
#if ServerHost == "" || ServerKey == ""
  #error Fill in server-config.txt and build with build-rustdesk-innosetup.bat
#endif

[Setup]
AppId=EnterpriseRustDesk
AppName={#ProductName}
AppVersion={#RustDeskVersion}
VersionInfoVersion={#RustDeskVersion}
VersionInfoProductVersion={#RustDeskVersion}
VersionInfoProductName={#ProductName}
VersionInfoDescription={#ProductName} Setup
CreateAppDir=no
Uninstallable=yes
CreateUninstallRegKey=yes
UninstallFilesDir={commonpf64}\EnterpriseRustDesk
PrivilegesRequired=admin
MinVersion=10.0.10240
ArchitecturesAllowed=x64compatible and not arm64
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=output
OutputBaseFilename=RustDesk-{#RustDeskVersion}-x86_64-Setup
Compression=lzma2
SolidCompression=yes
CloseApplications=no
RestartApplications=no
DisableWelcomePage=no

#define ChineseMessagesFile AddBackslash(SourcePath) + "Languages\ChineseSimplified.isl"

[Languages]
Name: "zhcn"; MessagesFile: "{#ChineseMessagesFile}"

[Files]
Source: "{#RustDeskExe}"; Flags: dontcopy

[Code]
const
  ServiceAlreadyRunning = 1056;
  ServiceMarkedForDeletion = 1072;
  RustDeskRegistryKey = 'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\RustDesk';

var
  RustDeskLaunchDir: String;

procedure ExecuteAndCheck(const FileName, Params, WorkingDir, FailureMessage: String);
var
  ExitCode: Integer;
begin
  if not Exec(FileName, Params, WorkingDir, SW_HIDE, ewWaitUntilTerminated, ExitCode) then
    RaiseException(FailureMessage + Format('（Windows 错误 %d）', [ExitCode]));
  if ExitCode <> 0 then
    RaiseException(FailureMessage + Format('（退出码 %d）', [ExitCode]));
end;

procedure ExecutePowerShell(const Command, WorkingDir, FailureMessage: String);
begin
  ExecuteAndCheck(ExpandConstant('{sys}\WindowsPowerShell\v1.0\powershell.exe'),
    '-NoLogo -NoProfile -NonInteractive -Command "' +
    '$ErrorActionPreference = ''Stop''; ' + Command + '"', WorkingDir, FailureMessage);
end;

procedure RunRustDeskInstaller;
begin
  ExtractTemporaryFile('{#RustDeskExe}');
  // The portable EXE spawns the installer and exits. Wait for that child, excluding the tray process it starts.
  ExecutePowerShell(
    '$path = Join-Path (Get-Location) ''{#RustDeskExe}''; ' +
    '$launcher = Start-Process -FilePath $path -ArgumentList ''--silent-install'' -WindowStyle Hidden -PassThru; ' +
    'if (!$launcher.WaitForExit(300000) -or $launcher.ExitCode -ne 0) { exit 1 }; ' +
    '$children = Get-CimInstance Win32_Process -Filter (''ParentProcessId='' + $launcher.Id); ' +
    'foreach ($process in $children) { ' +
      'if ($process.Name -ne ''rustdesk.exe'') { continue }; ' +
      '$child = Get-Process -Id $process.ProcessId -ErrorAction SilentlyContinue; ' +
      'if (!$child) { continue }; ' +
      '$null = $child.Handle; ' +
      'if (!$child.WaitForExit(300000) -or $child.ExitCode -ne 0) { exit 1 } ' +
    '}', ExpandConstant('{tmp}'), 'RustDesk 安装失败或等待超时');
end;

function InstalledRustDeskDir: String;
var
  Version: String;
begin
  if not RegQueryStringValue(HKLM64, RustDeskRegistryKey, 'DisplayVersion', Version) or
    (Version <> '{#RustDeskVersion}') or
    not RegQueryStringValue(HKLM64, RustDeskRegistryKey, 'InstallLocation', Result) or
    (Result = '') or not FileExists(AddBackslash(Result) + 'RustDesk.exe') then
    RaiseException('未找到已安装的 RustDesk {#RustDeskVersion}。请检查内层安装结果。');
end;

procedure EnsureRustDeskService(const InstalledDir: String);
var
  RustDeskPath: String;
  ExitCode: Integer;
  Attempt: Integer;
begin
  RustDeskPath := AddBackslash(InstalledDir) + 'RustDesk.exe';
  // The inner EXE can leave its temporary import service pending deletion.
  // The installed runner can register the permanent service once that name is free.
  for Attempt := 1 to 20 do begin
    if not Exec(RustDeskPath, '--service-control create-service RustDesk "' + RustDeskPath + '"',
      InstalledDir, SW_HIDE, ewWaitUntilTerminated, ExitCode) then
      RaiseException(Format('无法运行 RustDesk 服务注册工具（Windows 错误 %d）。', [ExitCode]));
    if (ExitCode = 0) or (ExitCode = ServiceAlreadyRunning) then begin
      ExecutePowerShell('(Get-Service -Name RustDesk).WaitForStatus(' +
        '''Running'', [TimeSpan]::FromSeconds(20))', '', 'RustDesk 服务未进入运行状态');
      Exit;
    end;
    if (ExitCode <> ServiceMarkedForDeletion) or (Attempt = 20) then
      RaiseException(Format('RustDesk 服务注册或启动失败（Windows 错误 %d）。', [ExitCode]));
    Sleep(500);
  end;
end;

function ReadNetworkOption(const ConfigFile, OptionName: String): String;
begin
  Result := Trim(GetIniString('options', OptionName, '', ConfigFile));
  if (Length(Result) >= 2) and (Result[1] = '''') and (Result[Length(Result)] = '''') then
    Result := Copy(Result, 2, Length(Result) - 2);
end;

procedure ApplyServerConfig(const InstalledDir: String);
var
  ConfigFile: String;
  Attempt: Integer;
begin
  ExecuteAndCheck(AddBackslash(InstalledDir) + 'RustDesk.exe',
    '--config "host={#ServerHost},key={#ServerKey}"', InstalledDir, 'RustDesk 服务器配置导入失败');

  // RustDesk can return success from the CLI before the service has persisted its settings.
  ConfigFile := ExpandConstant('{win}\ServiceProfiles\LocalService\AppData\Roaming\RustDesk\config\RustDesk2.toml');
  for Attempt := 1 to 20 do begin
    if (ReadNetworkOption(ConfigFile, 'custom-rendezvous-server') = '{#ServerHost}') and
      (ReadNetworkOption(ConfigFile, 'key') = '{#ServerKey}') then
      Exit;
    Sleep(250);
  end;
  RaiseException('无法确认 RustDesk 服务已保存 ID 服务器和公钥。');
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  InstalledDir: String;
  LaunchError: Integer;
  LaunchMessage: String;
begin
  if CurStep = ssDone then begin
    if (RustDeskLaunchDir <> '') and not WizardSilent then begin
      if not ExecAsOriginalUser(AddBackslash(RustDeskLaunchDir) + 'RustDesk.exe', '',
        RustDeskLaunchDir, SW_SHOWNORMAL, ewNoWait, LaunchError) then begin
        LaunchMessage := Format('RustDesk 已安装，但无法自动打开（Windows 错误 %d）。请从开始菜单打开 RustDesk。', [LaunchError]);
        Log(LaunchMessage);
        if not WizardSilent then
          SuppressibleMsgBox(LaunchMessage, mbInformation, MB_OK, IDOK);
      end;
    end;
    Exit;
  end;
  if CurStep <> ssPostInstall then
    Exit;

  WizardForm.StatusLabel.Caption := '正在安装 RustDesk…';
  WizardForm.StatusLabel.Update;
  RunRustDeskInstaller;
  InstalledDir := InstalledRustDeskDir;

  WizardForm.StatusLabel.Caption := '正在启动 RustDesk 服务…';
  WizardForm.StatusLabel.Update;
  EnsureRustDeskService(InstalledDir);

  WizardForm.StatusLabel.Caption := '正在应用 RustDesk 服务器配置…';
  WizardForm.StatusLabel.Update;
  ApplyServerConfig(InstalledDir);
  RustDeskLaunchDir := InstalledDir;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  InstalledDir, NativeExe: String;
  Attempt, ExitCode: Integer;
begin
  if CurUninstallStep <> usUninstall then
    Exit;

  NativeExe := '';
  if RegKeyExists(HKLM64, RustDeskRegistryKey) then begin
    if not RegQueryStringValue(HKLM64, RustDeskRegistryKey, 'InstallLocation', InstalledDir) or
      (InstalledDir = '') then
      RaiseException('无法读取 RustDesk 安装目录。请修复 RustDesk 后再卸载。');
    NativeExe := AddBackslash(InstalledDir) + 'RustDesk.exe';
    if not FileExists(NativeExe) then
      RaiseException('无法找到 RustDesk 原生卸载程序。请修复 RustDesk 后再卸载。');
    // Use the vendor's uninstall command so it can remove its own service, shortcuts, and drivers.
    ExecuteAndCheck(NativeExe, '--uninstall', ExpandConstant('{sys}'), 'RustDesk 原生卸载命令执行失败');
  end;

  // RustDesk delegates the removal to a helper. Wait for the removal itself.
  for Attempt := 1 to 30 do begin
    if not RegKeyExists(HKLM64, RustDeskRegistryKey) and
      ((NativeExe = '') or not FileExists(NativeExe)) and
      Exec(ExpandConstant('{sys}\sc.exe'), 'query RustDesk', '', SW_HIDE,
        ewWaitUntilTerminated, ExitCode) and (ExitCode = 1060) then
      Exit;
    Sleep(1000);
  end;
  RaiseException('尚未确认 RustDesk 已卸载。请重试卸载或检查 RustDesk 服务。');
end;
