; Bambu Slice Assistant - Inno Setup script
; Build:  iscc build_installer.iss
; Output goes to ..\dist

#define MyAppName "Bambu Slice Assistant"
#define MyAppNameCN "拓竹切片助手"
#define MyAppVersion "1.0.0"
#define MyAppExeName "启动拓竹切片助手.bat"

[Setup]
AppId={{B1F3A0C8-6D2E-4B7A-9C5F-3E8A1D2F4B6C}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion} ({#MyAppNameCN})
DefaultDirName={localappdata}\Programs\{#MyAppNameCN}
DisableProgramGroupPage=yes
OutputDir=..\dist
OutputBaseFilename=BambuSliceAssistant-Setup-{#MyAppVersion}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible

[Languages]
Name: "chinesesimp"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"

[Files]
Source: "..\src\slicer_app.ps1"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\src\launch.vbs"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\src\启动拓竹切片助手.bat"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\src\使用说明.txt"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{userdesktop}\{#MyAppNameCN}"; Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"
Name: "{userprograms}\{#MyAppNameCN}\{#MyAppNameCN}"; Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "Run {#MyAppName}"; Flags: nowait postinstall skipifsilent