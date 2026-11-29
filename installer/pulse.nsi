; Da Barre — Windows installer (per-user, no admin rights needed)
; Also moves an older "Pulse" install over: removes its program files and shortcuts (your library,
; playlists and settings live in %APPDATA% and are kept) and points your own shortcuts at Da Barre.
Unicode true
!include "MUI2.nsh"
!include "FileFunc.nsh"

!ifndef VERSION
  !define VERSION "1.0.0"
!endif
!define APP "Da Barre"
!define EXE "Da Barre.exe"
!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Da Barre"
!define OLD_UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Pulse"

Name "${APP}"
OutFile "..\desktop\dist\DaBarre-Setup.exe"
InstallDir "$LOCALAPPDATA\Programs\Da Barre"
InstallDirRegKey HKCU "Software\Da Barre" "InstallDir"
RequestExecutionLevel user
SetCompressor /SOLID lzma
BrandingText "Da Barre ${VERSION}"

VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "Da Barre"
VIAddVersionKey "FileDescription" "Da Barre Setup"
VIAddVersionKey "CompanyName" "David LaBarre"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" "© David LaBarre"

!define MUI_ICON "..\tools\pulse.ico"
!define MUI_UNICON "..\tools\pulse.ico"
!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TITLE "Install Da Barre ${VERSION}"
!define MUI_WELCOMEPAGE_TEXT "Da Barre is a lightweight player for the music and videos on your PC.$\r$\n$\r$\nIf Da Barre (or Pulse, its old name) is already installed, this updates it. Your library, playlists and settings are kept."
!define MUI_FINISHPAGE_RUN "$INSTDIR\${EXE}"
!define MUI_FINISHPAGE_RUN_TEXT "Launch Da Barre"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Var HadOldDesktop

Section "Da Barre (required)" SecMain
  SectionIn RO
  ; close a running copy (new or old name) so the files can be replaced
  nsExec::Exec 'taskkill /IM "${EXE}" /F'
  nsExec::Exec 'taskkill /IM "Pulse.exe" /F'
  Sleep 400
  SetOutPath "$INSTDIR"
  File "/oname=${EXE}" "..\desktop\dist\DaBarre.exe"
  WriteUninstaller "$INSTDIR\Uninstall Da Barre.exe"
  CreateShortcut "$SMPROGRAMS\Da Barre.lnk" "$INSTDIR\${EXE}" "" "$INSTDIR\${EXE}" 0

  ; ---- the old "Pulse" install ----
  StrCpy $HadOldDesktop "0"
  IfFileExists "$DESKTOP\Pulse.lnk" 0 +2
    StrCpy $HadOldDesktop "1"
  ; point any shortcut you made to the old app (desktop, Start menu, taskbar pins) at Da Barre
  nsExec::Exec `powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$$n='$INSTDIR\${EXE}'; $$sh=New-Object -ComObject WScript.Shell; foreach ($$d in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'), (Join-Path $$env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'))) { if (Test-Path $$d) { Get-ChildItem -LiteralPath $$d -Filter *.lnk -Recurse -ErrorAction SilentlyContinue | ForEach-Object { try { $$l=$$sh.CreateShortcut($$_.FullName); if ($$l.TargetPath -like '*\Pulse.exe') { $$l.TargetPath=$$n; $$l.WorkingDirectory=(Split-Path $$n); $$l.IconLocation=$$n+',0'; $$l.Save() } } catch {} } } }"`
  Delete "$DESKTOP\Pulse.lnk"
  Delete "$SMPROGRAMS\Pulse.lnk"
  Delete "$LOCALAPPDATA\Programs\Pulse\Pulse.exe"
  Delete "$LOCALAPPDATA\Programs\Pulse\Uninstall Pulse.exe"
  RMDir "$LOCALAPPDATA\Programs\Pulse"
  DeleteRegKey HKCU "${OLD_UNINST_KEY}"
  DeleteRegKey HKCU "Software\Pulse"

  WriteRegStr HKCU "Software\Da Barre" "InstallDir" "$INSTDIR"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayName" "Da Barre"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINST_KEY}" "Publisher" "David LaBarre"
  WriteRegStr HKCU "${UNINST_KEY}" "DisplayIcon" "$INSTDIR\${EXE}"
  WriteRegStr HKCU "${UNINST_KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINST_KEY}" "UninstallString" '"$INSTDIR\Uninstall Da Barre.exe"'
  WriteRegStr HKCU "${UNINST_KEY}" "URLInfoAbout" "https://github.com/Frenchbear1/Pulse"
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoRepair" 1
  ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
  WriteRegDWORD HKCU "${UNINST_KEY}" "EstimatedSize" $0
SectionEnd

Section "Desktop shortcut" SecDesk
  CreateShortcut "$DESKTOP\Da Barre.lnk" "$INSTDIR\${EXE}" "" "$INSTDIR\${EXE}" 0
SectionEnd

Function .onInstSuccess
  ; you had the old desktop shortcut: keep one even if the box was unticked
  StrCmp $HadOldDesktop "1" 0 +2
    CreateShortcut "$DESKTOP\Da Barre.lnk" "$INSTDIR\${EXE}" "" "$INSTDIR\${EXE}" 0
FunctionEnd

!insertmacro MUI_FUNCTION_DESCRIPTION_BEGIN
  !insertmacro MUI_DESCRIPTION_TEXT ${SecMain} "The Da Barre app and a Start Menu shortcut."
  !insertmacro MUI_DESCRIPTION_TEXT ${SecDesk} "Put a Da Barre shortcut on your desktop."
!insertmacro MUI_FUNCTION_DESCRIPTION_END

Section "Uninstall"
  nsExec::Exec 'taskkill /IM "${EXE}" /F'
  Sleep 400
  Delete "$INSTDIR\${EXE}"
  Delete "$INSTDIR\Uninstall Da Barre.exe"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\Da Barre.lnk"
  Delete "$DESKTOP\Da Barre.lnk"
  DeleteRegKey HKCU "${UNINST_KEY}"
  DeleteRegKey HKCU "Software\Da Barre"
  ; your library, playlists and settings in %APPDATA% are left in place
SectionEnd
