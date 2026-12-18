; Inno Setup 6 script — build: iscc installer\windows\TVTouchHost.iss (sau khi publish win-x64 vào ..\out\host-win-x64)
#define AppName "TVTouch Host"
#define AppVersion "1.0.0"
#define SrcDir "..\..\..\out\host-win-x64"

[Setup]
AppId={{6B1E2F4A-7C1D-4E55-9B7A-54565455434B}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher=TVTouch
DefaultDirName={autopf}\TVTouch Host
DefaultGroupName={#AppName}
OutputBaseFilename=TVTouchHost-{#AppVersion}-setup
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
PrivilegesRequired=admin
Compression=lzma2
SolidCompression=yes
SetupIconFile=..\..\src\Host.App\Assets\tvtouch.ico
UninstallDisplayIcon={app}\TVTouchHost.exe

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked

[Files]
Source: "{#SrcDir}\TVTouchHost.exe"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\TVTouchHost.exe"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\TVTouchHost.exe"; Tasks: desktopicon

[Run]
; Mở cổng tường lửa cho mạng Private (TCP 47800, UDP 47801)
Filename: "netsh"; Parameters: "advfirewall firewall add rule name=""TVTouch Host TCP"" dir=in action=allow protocol=TCP localport=47800 profile=private"; Flags: runhidden
Filename: "netsh"; Parameters: "advfirewall firewall add rule name=""TVTouch Host UDP"" dir=in action=allow protocol=UDP localport=47801 profile=private"; Flags: runhidden
Filename: "{app}\TVTouchHost.exe"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "netsh"; Parameters: "advfirewall firewall delete rule name=""TVTouch Host TCP"""; Flags: runhidden; RunOnceId: "fwtcp"
Filename: "netsh"; Parameters: "advfirewall firewall delete rule name=""TVTouch Host UDP"""; Flags: runhidden; RunOnceId: "fwudp"

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueName: "TVTouchHost"; Flags: uninsdeletevalue dontcreatekey
