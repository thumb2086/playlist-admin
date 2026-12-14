; Inno Setup script for Playlist Administrator (Flutter)
#define MyAppName "playlist-admin"
#ifndef MyAppVersion
  #define MyAppVersion "2.0.2-beta.8"
#endif
#define MyAppPublisher "playlist-admin"
#define MyAppURL "https://github.com/thumb2086/playlist-admin"
#define MyAppExeName "playlist-admin.exe"

[Setup]
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
; per-user 安裝（免 UAC）：裝到目前使用者的 LocalAppData，更新時不需提權。
; 資料目錄（config.basePath）與安裝路徑無關，既有 Program Files 安裝會並存，
; 捷徑由安裝程式更新指向新位置，舊目錄可在系統設定中卸載。
DefaultDirName={localappdata}\Programs\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputDir=..\installer
OutputBaseFilename=playlist-admin-Setup-{#MyAppVersion}
Compression=lzma2
SolidCompression=yes
UninstallDisplayIcon={app}\{#MyAppExeName}
PrivilegesRequired=lowest

[Tasks]
Name: "npmcli"; Description: "Install npm CLI package (playlist-admin)"; GroupDescription: "Additional tools:"; Flags: checkedonce

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"

[Run]
Filename: "{cmd}"; Parameters: "/c npm install -g playlist-admin@{#MyAppVersion}"; StatusMsg: "Installing playlist-admin CLI (npm)..."; Tasks: npmcli; Flags: runhidden nowait
; 靜默更新（App 內下載完自動觸發）時也要自動拉起新版，故不加 skipifsilent；
; 手動雙擊 Setup 時結束頁仍有「啟動」勾選（postinstall 行為不變）。
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall

[UninstallRun]
Filename: "{cmd}"; Parameters: "/c npm uninstall -g playlist-admin"; Flags: runhidden
