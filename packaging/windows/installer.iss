; Inno Setup 6 Script for Arena DJ Soundboard (Windows 64-Bit Standalone)
#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
#ifndef StageDir
  #define StageDir "..\..\build\win64_stage"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\dist"
#endif
#ifndef IconFile
  #define IconFile "..\..\static\favicon.ico"
#endif

[Setup]
AppId={{8E5F7B42-2D6C-4D90-9A11-9D4A6A1E3B21}
AppName=Arena DJ Soundboard
AppVersion={#AppVersion}
AppVerName=Arena DJ Soundboard {#AppVersion}
AppPublisher=uWiiiDev
AppPublisherURL=https://github.com/uWiiiDev/ArenaDjSoundboard
AppSupportURL=https://github.com/uWiiiDev/ArenaDjSoundboard/issues
DefaultDirName={autopf}\Arena DJ Soundboard
DefaultGroupName=Arena DJ Soundboard
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename=Arena-DJ-Soundboard-{#AppVersion}-win64-Setup
SetupIconFile={#IconFile}
UninstallDisplayIcon={app}\ArenaDJSoundboard.exe
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
AppMutex=Local\ArenaDJSoundboard_SingleInstance_8080

[Languages]
Name: "german"; MessagesFile: "compiler:Languages\German.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "french"; MessagesFile: "compiler:Languages\French.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Arena DJ Soundboard"; Filename: "{app}\ArenaDJSoundboard.exe"; IconFilename: "{app}\ArenaDJSoundboard.exe"
Name: "{autodesktop}\Arena DJ Soundboard"; Filename: "{app}\ArenaDJSoundboard.exe"; IconFilename: "{app}\ArenaDJSoundboard.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\ArenaDJSoundboard.exe"; Description: "{cm:LaunchProgram,Arena DJ Soundboard}"; Flags: nowait postinstall skipifsilent
