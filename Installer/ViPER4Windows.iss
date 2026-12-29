#define MyAppName "ViPER4Windows"
#ifndef MyAppVersion
  #define MyAppVersion "2.1.5"
#endif
#ifndef MyArch
  #define MyArch "x64"
#endif
#define MyAppPublisher "ViPER4Windows"
#define MyAppExeName "ViPER4Windows.exe"

#if MyArch == "arm64"
  #define MyArchLabel "ARM64"
  #define MyArchAllowed "arm64"
  #define MyArch64BitMode "arm64"
  #ifndef MyFlutterBuildDir
    #define MyFlutterBuildDir "..\ViPER4Windows\build\windows\arm64\runner\Release"
  #endif
  #ifndef MyApoDllPath
    #define MyApoDllPath "..\ViPER4WindowsAPO\build\ARM64\Release\ViPER4WindowsAPO.dll"
  #endif
#else
  #define MyArchLabel "x64"
  #define MyArchAllowed "x64os"
  #define MyArch64BitMode "x64os"
  #ifndef MyFlutterBuildDir
    #define MyFlutterBuildDir "..\ViPER4Windows\build\windows\x64\runner\Release"
  #endif
  #ifndef MyApoDllPath
    #define MyApoDllPath "..\ViPER4WindowsAPO\build\Release\ViPER4WindowsAPO.dll"
  #endif
#endif

[Setup]
AppId={{D7E3A1B2-5F4C-4D8E-9A6B-3C2D1E0F4A5B}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion} ({#MyArchLabel})
AppPublisher={#MyAppPublisher}
AppPublisherURL=https://github.com/br0kenman/ViPER4Windows
AppSupportURL=https://github.com/br0kenman/ViPER4Windows
AppUpdatesURL=https://github.com/br0kenman/ViPER4Windows
VersionInfoVersion={#MyAppVersion}.0
VersionInfoProductVersion={#MyAppVersion}.0
VersionInfoCompany={#MyAppPublisher}
VersionInfoProductName={#MyAppName}
VersionInfoDescription=ViPER4Windows Audio Mastering Workstation Setup ({#MyArchLabel})
VersionInfoCopyright=Copyright (C) ViPER4Windows Contributors
VersionInfoOriginalFileName=ViPER4Windows_Setup_{#MyArchLabel}.exe
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputDir=..\build\installer
OutputBaseFilename=ViPER4Windows_Setup_{#MyArchLabel}
SetupIconFile=..\ViPER4Windows\assets\app_icon.ico
Compression=zip/9
SolidCompression=no
WizardStyle=modern
PrivilegesRequired=admin
ArchitecturesAllowed={#MyArchAllowed}
ArchitecturesInstallIn64BitMode={#MyArch64BitMode}
UninstallDisplayName={#MyAppName}
UninstallDisplayIcon={app}\{#MyAppExeName}
MinVersion=10.0.17763
AppMutex=Global\ViPER4Windows_SingleInstance
CloseApplications=yes
RestartApplications=no
AlwaysRestart=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Dirs]
Name: "{commonappdata}\ViPER4Windows"; Permissions: admins-full system-full service-full users-readexec

[InstallDelete]
Type: files; Name: "{app}\dartjni.dll"

[Files]
Source: "{#MyFlutterBuildDir}\{#MyAppExeName}"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#MyFlutterBuildDir}\*.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#MyFlutterBuildDir}\data\*"; DestDir: "{app}\data"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#MyApoDllPath}"; DestDir: "{app}"; Flags: ignoreversion restartreplace uninsrestartdelete

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Messages]
FinishedLabel=Setup has finished installing [name] on your computer.%n%nA reboot is recommended for the audio driver to load cleanly on all endpoints.

[Code]
const
  ViperClsid = '{B5A2C3D4-E6F7-4A8B-9C0D-1E2F3A4B5C6D}';
  SC_MANAGER_CONNECT = $0001;
  SERVICE_QUERY_STATUS = $0004;
  SERVICE_START = $0010;
  SERVICE_STOP = $0020;
  SERVICE_CONTROL_STOP = $00000001;
  SERVICE_STOPPED = $00000001;
  SERVICE_RUNNING = $00000004;
  INVALID_FILE_ATTRIBUTES = $FFFFFFFF;

type
  TServiceStatus = record
    dwServiceType: DWORD;
    dwCurrentState: DWORD;
    dwControlsAccepted: DWORD;
    dwWin32ExitCode: DWORD;
    dwServiceSpecificExitCode: DWORD;
    dwCheckPoint: DWORD;
    dwWaitHint: DWORD;
  end;

function OpenSCManager(lpMachineName: DWORD; lpDatabaseName: string; dwDesiredAccess: DWORD): THandle;
  external 'OpenSCManagerW@advapi32.dll stdcall';
function OpenService(hSCManager: THandle; lpServiceName: string; dwDesiredAccess: DWORD): THandle;
  external 'OpenServiceW@advapi32.dll stdcall';
function ControlService(hService: THandle; dwControl: DWORD; var lpServiceStatus: TServiceStatus): Integer;
  external 'ControlService@advapi32.dll stdcall';
function StartService(hService: THandle; dwNumServiceArgs: DWORD; lpServiceArgVectors: DWORD): Integer;
  external 'StartServiceW@advapi32.dll stdcall';
function QueryServiceStatus(hService: THandle; var lpServiceStatus: TServiceStatus): Integer;
  external 'QueryServiceStatus@advapi32.dll stdcall';
function CloseServiceHandle(hSCObject: THandle): Integer;
  external 'CloseServiceHandle@advapi32.dll stdcall';
function GetFileAttributesW(lpFileName: string): DWORD;
  external 'GetFileAttributesW@kernel32.dll stdcall';

function IsReparsePointPath(const Path: String): Boolean;
var
  Attrs: DWORD;
begin
  Attrs := GetFileAttributesW(Path);
  Result := (Attrs <> INVALID_FILE_ATTRIBUTES) and ((Attrs and FILE_ATTRIBUTE_REPARSE_POINT) <> 0);
end;

var
  AudioServiceStopped: Boolean;

procedure StopAudioService();
var
  hSCM, hSvc: THandle;
  Status: TServiceStatus;
  WaitTicks: Integer;
begin
  hSCM := OpenSCManager(0, 'ServicesActive', SC_MANAGER_CONNECT);
  if hSCM = 0 then
    Exit;
  try
    hSvc := OpenService(hSCM, 'Audiosrv', SERVICE_STOP or SERVICE_QUERY_STATUS);
    if hSvc = 0 then
      Exit;
    try
      if ControlService(hSvc, SERVICE_CONTROL_STOP, Status) <> 0 then
        AudioServiceStopped := True;
      WaitTicks := 0;
      while WaitTicks < 10 do
      begin
        Sleep(500);
        if (QueryServiceStatus(hSvc, Status) <> 0) and (Status.dwCurrentState = SERVICE_STOPPED) then
        begin
          AudioServiceStopped := True;
          Break;
        end;
        WaitTicks := WaitTicks + 1;
      end;
      // Allow audiodg.exe to finish unloading ViPER4WindowsAPO.dll before file copy.
      Sleep(1000);
    finally
      CloseServiceHandle(hSvc);
    end;
  finally
    CloseServiceHandle(hSCM);
  end;
end;

procedure StartAudioService();
var
  hSCM, hSvc: THandle;
  Status: TServiceStatus;
  WaitTicks: Integer;
begin
  hSCM := OpenSCManager(0, 'ServicesActive', SC_MANAGER_CONNECT);
  if hSCM = 0 then
    Exit;
  try
    hSvc := OpenService(hSCM, 'Audiosrv', SERVICE_START or SERVICE_QUERY_STATUS);
    if hSvc = 0 then
      Exit;
    try
      StartService(hSvc, 0, 0);
      WaitTicks := 0;
      while WaitTicks < 10 do
      begin
        Sleep(300);
        if (QueryServiceStatus(hSvc, Status) <> 0) and (Status.dwCurrentState = SERVICE_RUNNING) then
        begin
          AudioServiceStopped := False;
          Break;
        end;
        WaitTicks := WaitTicks + 1;
      end;
    finally
      CloseServiceHandle(hSvc);
    end;
  finally
    CloseServiceHandle(hSCM);
  end;
end;

procedure CleanupInnoTempFiles();
var
  FindRec: TFindRec;
  AppDir: String;
begin
  AppDir := ExpandConstant('{app}');
  if FindFirst(AppDir + '\is-*.tmp', FindRec) then
  begin
    try
      repeat
        if ((FindRec.Attributes and FILE_ATTRIBUTE_DIRECTORY) = 0) and
           ((FindRec.Attributes and FILE_ATTRIBUTE_REPARSE_POINT) = 0) then
          DeleteFile(AppDir + '\' + FindRec.Name);
      until not FindNext(FindRec);
    finally
      FindClose(FindRec);
    end;
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  // Stop Windows Audio service via official SCM API so audiodg.exe releases ViPER4WindowsAPO.dll.
  StopAudioService();
  // Clean up any leftover Inno temp files from earlier locked installs natively.
  CleanupInnoTempFiles();
  Result := '';
end;

procedure RegisterAPODriver();
var
  DllPath, ApoRegPath, AudioPath: String;
begin
  DllPath := ExpandConstant('{app}\ViPER4WindowsAPO.dll');

  // COM class registration (InprocServer32)
  ApoRegPath := 'SOFTWARE\Classes\CLSID\' + ViperClsid + '\InprocServer32';
  RegWriteStringValue(HKLM, 'SOFTWARE\Classes\CLSID\' + ViperClsid, '', 'ViPER4Windows MFX');
  RegWriteStringValue(HKLM, ApoRegPath, '', DllPath);
  RegWriteStringValue(HKLM, ApoRegPath, 'ThreadingModel', 'Both');

  // APO metadata registration (AudioEngine)
  ApoRegPath := 'SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\' + ViperClsid;
  RegWriteStringValue(HKLM, ApoRegPath, 'FriendlyName', 'ViPER4Windows Audio Effect');
  RegWriteStringValue(HKLM, ApoRegPath, 'Copyright', 'ViPER4Windows');
  RegWriteDWordValue(HKLM, ApoRegPath, 'MajorVersion', 1);
  RegWriteDWordValue(HKLM, ApoRegPath, 'MinorVersion', 0);
  RegWriteDWordValue(HKLM, ApoRegPath, 'Flags', 15);
  RegWriteDWordValue(HKLM, ApoRegPath, 'MinInputConnections', 1);
  RegWriteDWordValue(HKLM, ApoRegPath, 'MaxInputConnections', 1);
  RegWriteDWordValue(HKLM, ApoRegPath, 'MinOutputConnections', 1);
  RegWriteDWordValue(HKLM, ApoRegPath, 'MaxOutputConnections', 1);
  RegWriteDWordValue(HKLM, ApoRegPath, 'MaxInstances', $FFFFFFFF);
  RegWriteDWordValue(HKLM, ApoRegPath, 'NumAPOInterfaces', 1);
  RegWriteStringValue(HKLM, ApoRegPath, 'APOInterface0', '{FD7F2B29-24D0-4B5C-B177-592C39F9CA10}');

  // APO registration (Windows Audio subsystem)
  ApoRegPath := 'SOFTWARE\Microsoft\Windows\CurrentVersion\Audio\AudioProcessingObjects\' + ViperClsid;
  RegWriteDWordValue(HKLM, ApoRegPath, 'Flags', 15);

  // Disable protected audio for unsigned APO
  AudioPath := 'SOFTWARE\Microsoft\Windows\CurrentVersion\Audio';
  RegWriteDWordValue(HKLM, AudioPath, 'DisableProtectedAudioDG', 1);
end;

procedure RestoreOrDeleteStringProp(const FxSubKey, PropName, BackupKey, BackupName: String);
var
  CurVal, OrigVal: String;
begin
  if RegQueryStringValue(HKLM, FxSubKey, PropName, CurVal) and
     (CompareText(Trim(CurVal), ViperClsid) = 0) then
  begin
    if (BackupName <> '') and
       RegQueryStringValue(HKLM, BackupKey, BackupName, OrigVal) and
       (Trim(OrigVal) <> '') and
       (CompareText(Trim(OrigVal), ViperClsid) <> 0) then
      RegWriteStringValue(HKLM, FxSubKey, PropName, Trim(OrigVal))
    else
      RegDeleteValue(HKLM, FxSubKey, PropName);
  end;
end;

function FilterTokensExcludingViper(const RawVal, Delim: String; var FoundViper: Boolean): String;
var
  Rem, Token, Cleaned: String;
  P: Integer;
begin
  Cleaned := '';
  Rem := RawVal;
  while Rem <> '' do
  begin
    P := Pos(Delim, Rem);
    if P > 0 then
    begin
      Token := Copy(Rem, 1, P - 1);
      Delete(Rem, 1, P);
    end
    else
    begin
      Token := Rem;
      Rem := '';
    end;
    Token := Trim(Token);
    if Token <> '' then
    begin
      if CompareText(Token, ViperClsid) = 0 then
        FoundViper := True
      else if Cleaned <> '' then
        Cleaned := Cleaned + #0 + Token
      else
        Cleaned := Token;
    end;
  end;
  Result := Cleaned;
end;

procedure RestoreOrDeleteMultiProp(const FxSubKey, PropName, BackupKey, BackupName: String);
var
  CurVal, OrigVal, Cleaned: String;
  IsMultiSz, HasValue, FoundViper, IgnoredFlag: Boolean;
begin
  IsMultiSz := RegQueryMultiStringValue(HKLM, FxSubKey, PropName, CurVal);
  HasValue := IsMultiSz;
  if not HasValue then
    HasValue := RegQueryStringValue(HKLM, FxSubKey, PropName, CurVal);
  if not HasValue then
    Exit;

  FoundViper := False;
  Cleaned := FilterTokensExcludingViper(CurVal, #0, FoundViper);
  if not FoundViper then
    Exit;

  if Cleaned <> '' then
  begin
    if IsMultiSz then
      RegWriteMultiStringValue(HKLM, FxSubKey, PropName, Cleaned)
    else
      RegWriteStringValue(HKLM, FxSubKey, PropName, Cleaned);
    Exit;
  end;

  if (BackupName <> '') and
     RegQueryStringValue(HKLM, BackupKey, BackupName, OrigVal) and
     (Trim(OrigVal) <> '') then
  begin
    IgnoredFlag := False;
    Cleaned := FilterTokensExcludingViper(OrigVal, '|', IgnoredFlag);
    if Cleaned <> '' then
    begin
      RegWriteMultiStringValue(HKLM, FxSubKey, PropName, Cleaned);
      Exit;
    end;
  end;

  RegDeleteValue(HKLM, FxSubKey, PropName);
end;

procedure UnregisterEndpointsNative();
var
  RenderRoot, ViperRegPath, EpId, FxSubKey, TitleVal: String;
  Endpoints: TArrayOfString;
  I: Integer;
begin
  RenderRoot := 'SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render';
  ViperRegPath := 'SOFTWARE\ViPER4Windows';

  if RegGetSubkeyNames(HKLM, RenderRoot, Endpoints) then
  begin
    for I := 0 to GetArrayLength(Endpoints) - 1 do
    begin
      EpId := Endpoints[I];
      FxSubKey := RenderRoot + '\' + EpId + '\FxProperties';
      if RegKeyExists(HKLM, FxSubKey) then
      begin
        RestoreOrDeleteStringProp(FxSubKey, '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},1', ViperRegPath, '');
        RestoreOrDeleteStringProp(FxSubKey, '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},2', ViperRegPath, '');
        RestoreOrDeleteStringProp(FxSubKey, '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},5', ViperRegPath, 'OrigSFX_' + EpId);
        RestoreOrDeleteStringProp(FxSubKey, '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},6', ViperRegPath, 'OrigMFX_' + EpId);
        RestoreOrDeleteMultiProp(FxSubKey, '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},13', ViperRegPath, '');
        RestoreOrDeleteMultiProp(FxSubKey, '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},14', ViperRegPath, 'OrigCompMFX_' + EpId);
        RestoreOrDeleteMultiProp(FxSubKey, '{d3993a3f-99c2-4402-b5ec-a92a0367664b},5', ViperRegPath, '');
        RestoreOrDeleteMultiProp(FxSubKey, '{d3993a3f-99c2-4402-b5ec-a92a0367664b},6', ViperRegPath, '');
        RestoreOrDeleteMultiProp(FxSubKey, '{d3993a3f-99c2-4402-b5ec-a92a0367664b},7', ViperRegPath, '');
        if RegQueryStringValue(HKLM, FxSubKey, '{b725f130-47ef-101a-a5f1-02608c9eebac},10', TitleVal) and
           (CompareText(Trim(TitleVal), 'ViPER4Windows') = 0) then
          RegDeleteValue(HKLM, FxSubKey, '{b725f130-47ef-101a-a5f1-02608c9eebac},10');
      end;
    end;
  end;

  if RegKeyExists(HKLM, ViperRegPath) then
    RegDeleteKeyIncludingSubkeys(HKLM, ViperRegPath);
end;

procedure UnregisterAPODriver();
var
  ApoRegPath: String;
begin
  // Restore FxProperties natively via Inno Setup registry API (no temp PowerShell script).
  UnregisterEndpointsNative();

  // Remove COM CLSID registration
  ApoRegPath := 'SOFTWARE\Classes\CLSID\' + ViperClsid;
  if RegKeyExists(HKLM, ApoRegPath) then
    RegDeleteKeyIncludingSubkeys(HKLM, ApoRegPath);

  // Remove AudioEngine APO metadata
  ApoRegPath := 'SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\' + ViperClsid;
  if RegKeyExists(HKLM, ApoRegPath) then
    RegDeleteKeyIncludingSubkeys(HKLM, ApoRegPath);

  // Remove Audio subsystem APO registration
  ApoRegPath := 'SOFTWARE\Microsoft\Windows\CurrentVersion\Audio\AudioProcessingObjects\' + ViperClsid;
  if RegKeyExists(HKLM, ApoRegPath) then
    RegDeleteKeyIncludingSubkeys(HKLM, ApoRegPath);

  // Remove DisableProtectedAudioDG
  RegDeleteValue(HKLM, 'SOFTWARE\Microsoft\Windows\CurrentVersion\Audio', 'DisableProtectedAudioDG');

  // Restart Windows Audio service via official Win32 SCM API.
  StopAudioService();
  StartAudioService();
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
  begin
    RegisterAPODriver();
    // Restart Windows Audio so audiodg.exe loads the updated APO DLL immediately.
    StartAudioService();
  end;
end;

procedure DeinitializeSetup();
begin
  // Safety net: if setup aborted after stopping Audiosrv, restore audio service cleanly.
  if AudioServiceStopped then
    StartAudioService();
end;

procedure RemoveAutostartShortcut();
var
  StartupVbs: String;
begin
  RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'ViPER4Windows');
  StartupVbs := ExpandConstant('{userappdata}\Microsoft\Windows\Start Menu\Programs\Startup\ViPER4Windows.vbs');
  if FileExists(StartupVbs) then
    DeleteFile(StartupVbs);
end;

procedure RemoveUserData();
var
  UserDir, ProgramDataDir: String;
begin
  UserDir := ExpandConstant('{userappdata}\ViPER4Windows');
  ProgramDataDir := ExpandConstant('{commonappdata}\ViPER4Windows');
  if DirExists(UserDir) and (not IsReparsePointPath(UserDir)) then
    DelTree(UserDir, True, True, True);
  if DirExists(ProgramDataDir) and (not IsReparsePointPath(ProgramDataDir)) then
    DelTree(ProgramDataDir, True, True, True);
end;

var
  RemoveUserDataChosen: Boolean;

function InitializeUninstall(): Boolean;
var
  Response: Integer;
  Labels: TArrayOfString;
begin
  SetArrayLength(Labels, 3);
  Labels[0] := 'Remove ViPER4Windows' + #13#10 +
               'Keep my settings, presets, profiles, and logs.';
  Labels[1] := 'Remove ViPER4Windows and my data' + #13#10 +
               'Also delete settings, presets, profiles, and logs.';
  Labels[2] := 'Cancel';
  Response := TaskDialogMsgBox(
    'Uninstall ViPER4Windows',
    'The audio driver registration and the autostart shortcut will be ' +
    'cleaned up automatically. Choose whether to also remove your saved ' +
    'settings, presets, profiles, and logs.',
    mbConfirmation,
    MB_YESNOCANCEL,
    Labels,
    0);
  case Response of
    IDYES:
      begin
        RemoveUserDataChosen := False;
        Result := True;
      end;
    IDNO:
      begin
        RemoveUserDataChosen := True;
        Result := True;
      end;
  else
    Result := False;
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    // Stop Windows Audio before file deletion so ViPER4WindowsAPO.dll is released cleanly.
    StopAudioService();
  end
  else if CurUninstallStep = usPostUninstall then
  begin
    UnregisterAPODriver();
    RemoveAutostartShortcut();
    if RemoveUserDataChosen then
      RemoveUserData();
  end;
end;

procedure DeinitializeUninstall();
begin
  // Safety net: if uninstall aborted after stopping Audiosrv, restore audio service cleanly.
  if AudioServiceStopped then
    StartAudioService();
end;
