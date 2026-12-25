; OlivOS Companion Windows installer.
; Built by .github/workflows/build.yml with Inno Setup 6.

#define MyAppName "OlivOS Companion"
#ifndef MyAppVersion
#define MyAppVersion "1.0.17"
#endif
#ifndef MyAppVersionNumeric
#define MyAppVersionNumeric MyAppVersion
#endif
#define MyAppPublisher "OlivOS-Team"
#define MyAppURL "https://github.com/OlivOS-Team/OlivOS-Companion"
#define MyAppExeName "olivos_companion.exe"

[Setup]
AppId={{06B11BD9-A802-4A8E-A132-301CBB39DDF1}
AppName={cm:MyAppName}
AppVersion={#MyAppVersion}
AppVerName={cm:MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}/issues
AppUpdatesURL={#MyAppURL}/releases
VersionInfoVersion={#MyAppVersionNumeric}
VersionInfoProductVersion={#MyAppVersionNumeric}
VersionInfoCompany={#MyAppPublisher}
VersionInfoDescription={#MyAppName} installer
VersionInfoProductName={#MyAppName}
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={cm:MyAppName}
DisableProgramGroupPage=yes
OutputDir=..\..\dist
OutputBaseFilename=olivos-companion-windows-setup-x64
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
CloseApplications=yes
RestartApplications=no
SetupLogging=yes
ShowLanguageDialog=yes
LanguageDetectionMethod=uilanguage

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"; LicenseFile: "..\..\LICENSE"
Name: "chinesesimplified"; MessagesFile: "languages\ChineseSimplified.isl"; LicenseFile: "..\..\assets\licenses\agpl-3.0-zh-CN.txt"

[CustomMessages]
english.MyAppName=OlivOS Companion
chinesesimplified.MyAppName=OlivOS 托盘
english.LaunchApp=Launch OlivOS Companion
chinesesimplified.LaunchApp=启动 OlivOS 托盘
english.ThirdPartyNotices=Third-Party Notices
chinesesimplified.ThirdPartyNotices=第三方组件声明

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Dirs]
; Local OlivOS instance sources/data default to the installation directory.
; Program Files is read-only for regular users, so grant modify access and
; keep the directory (and all user data) across upgrades/uninstalls.
Name: "{app}\userdata"; Permissions: users-modify; Flags: uninsneveruninstall

[Files]
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\..\THIRD_PARTY_NOTICES.txt"; DestDir: "{app}"; Flags: ignoreversion
Source: "redist\vc_redist.x64.exe"; DestDir: "{tmp}"; Flags: deleteafterinstall

[Icons]
Name: "{autoprograms}\{cm:MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autoprograms}\{cm:MyAppName} - {cm:ThirdPartyNotices}"; Filename: "{app}\THIRD_PARTY_NOTICES.txt"
Name: "{autodesktop}\{cm:MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{tmp}\vc_redist.x64.exe"; Parameters: "/install /quiet /norestart"; StatusMsg: "Installing Microsoft Visual C++ 2015-2022 Redistributable (x64)..."; Flags: waituntilterminated; Check: NeedsVCRedist
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchApp}"; Flags: nowait postinstall skipifsilent runasoriginaluser

[Code]
function NeedsVCRedist: Boolean;
var
  Installed: Cardinal;
begin
  if RegQueryDWordValue(HKLM64,
    'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64',
    'Installed', Installed) then
  begin
    Result := Installed <> 1;
  end
  else
  begin
    Result := True;
  end;
end;
