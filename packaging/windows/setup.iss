; Inno Setup script for the OpenCodeBridge Windows installer (issue #572).
; The release CI compiles it with iscc after 'flutter build windows --release'
; and the bridge-child compile (the build-windows job in
; .github/workflows/release.yml):
;
;   iscc /DMyAppVersion="X.Y.Z" /DMySetupName="opencodebridge_X.Y.Z_windows_x64-setup" ^
;        packaging\windows\setup.iss
;
; The installer packages the Flutter Windows release output verbatim (app
; exe + opencodebridge-bridge.exe + the Flutter dlls + data/): the app
; resolves everything relative to its own executable, so any install root
; works — the same property as the Linux .deb's /opt copy. Install is
; per-user (no admin): {autopf} lands in %LOCALAPPDATA%\Programs.
;
; opencode and cloudflared are NOT bundled: the app downloads them at
; runtime (issue #542).

; Build-time defines. The release CI passes all four; the defaults let the
; script compile locally against a local 'flutter build windows --release'.
#ifndef MyAppVersion
  #define MyAppVersion "0.0.0"
#endif
; VersionInfoVersion must be a bare X.Y.Z[.W] number (Inno Setup rejects
; letters and dashes); the release tags carry a pre-release suffix
; (v0.11.0-pre.2 -> 0.11.0-pre.2), so derive the numeric part by cutting at
; the first '-'. AppVersion/AppVerName keep the full string for display.
function NumericVersionPart(V: String): String;
var
  Dash: Integer;
begin
  Dash := Pos("-", V);
  if Dash > 0 then
    Result := Copy(V, 1, Dash - 1)
  else
    Result := V;
end;

#define MyAppVersionNumeric NumericVersionPart(MyAppVersion)
#ifndef MySetupName
  #define MySetupName "opencodebridge_windows_x64-setup"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\app\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\artifacts"
#endif

[Setup]
; AppId is the fixed upgrade identity: the same GUID across releases so a
; new setup.exe upgrades the previous install instead of side-by-side.
AppId={{D7A3C1E8-5F2B-4A96-8E1D-3B7C0F4A6D29}
AppName=OpenCodeBridge
AppVersion={#MyAppVersion}
AppVerName=OpenCodeBridge {#MyAppVersion}
VersionInfoVersion={#MyAppVersionNumeric}
DefaultDirName={autopf}\OpenCodeBridge
DisableDirPage=yes
DefaultGroupName=OpenCodeBridge
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
UninstallDisplayIcon={app}\opencodebridge.exe
UninstallDisplayName=OpenCodeBridge
OutputDir={#OutputDir}
OutputBaseFilename={#MySetupName}
SetupIconFile=..\..\app\windows\runner\resources\app_icon.ico
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; The release output verbatim: opencodebridge.exe, opencodebridge-bridge.exe,
; flutter_windows.dll, data/ (app.so, flutter_assets, icudtl.dat).
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\OpenCodeBridge"; Filename: "{app}\opencodebridge.exe"
Name: "{autodesktop}\OpenCodeBridge"; Filename: "{app}\opencodebridge.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\opencodebridge.exe"; Description: "{cm:LaunchProgram,OpenCodeBridge}"; Flags: nowait postinstall skipifsilent