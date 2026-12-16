; Moga Video Edit - Inno Setup 6 script
; Build: ISCC.exe /DAppVersion=0.2.0 MogaVideoEdit.iss
#ifndef AppVersion
  #define AppVersion "0.2.0"
#endif
#define AppName "Moga Video Edit"
#define AppExe "moga_video_edit.exe"

[Setup]
AppId={{6F3B8C1E-4D52-4A9B-9E7A-2C5D0B71A3F4}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=Moga
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
UninstallDisplayIcon={app}\{#AppExe}
SetupIconFile=..\resources\MogaVideoEdit.ico
UninstallDisplayName={#AppName}
LicenseFile=..\LICENSE
InfoBeforeFile=..\THIRD-PARTY-NOTICES.txt
OutputDir=..\dist\installer
OutputBaseFilename=MogaVideoEdit-{#AppVersion}-Setup
Compression=lzma2/max
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
WizardStyle=modern
DisableProgramGroupPage=yes
ChangesAssociations=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked
Name: "assocproj"; Description: "Associate .mogaproj files with {#AppName}"; GroupDescription: "File associations:"; Flags: unchecked

[Files]
Source: "..\dist\MogaVideoEdit\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\THIRD-PARTY-NOTICES.txt"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{autoprograms}\{#AppName} - Licenses and notices"; Filename: "{app}\THIRD-PARTY-NOTICES.txt"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Registry]
Root: HKA; Subkey: "Software\Classes\.mogaproj"; ValueType: string; ValueName: ""; ValueData: "MogaVideoEdit.Project"; Flags: uninsdeletevalue; Tasks: assocproj
Root: HKA; Subkey: "Software\Classes\MogaVideoEdit.Project"; ValueType: string; ValueName: ""; ValueData: "Moga Video Edit Project"; Flags: uninsdeletekey; Tasks: assocproj
Root: HKA; Subkey: "Software\Classes\MogaVideoEdit.Project\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#AppExe},0"; Tasks: assocproj
Root: HKA; Subkey: "Software\Classes\MogaVideoEdit.Project\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#AppExe}"" ""%1"""; Tasks: assocproj

[Run]
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
