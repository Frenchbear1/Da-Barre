; Replaces earlier Da Barre installs (the Electron build and the single-file one). Your library, playlists and
; settings live in %APPDATA% and are kept; shortcuts and taskbar pins that pointed at the old program are pointed
; at this one.
!macro NSIS_HOOK_PREINSTALL
  nsExec::Exec 'taskkill /IM "Da Barre.exe" /F'
  nsExec::Exec 'taskkill /IM "DaBarre.exe" /F'
  Sleep 300
  IfFileExists "$LOCALAPPDATA\Programs\da-barre\Uninstall Da Barre.exe" 0 +2
    ExecWait '"$LOCALAPPDATA\Programs\da-barre\Uninstall Da Barre.exe" /S --keep-shortcuts'
  Delete "$LOCALAPPDATA\Programs\Da Barre\Uninstall Da Barre.exe"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\Da Barre"
!macroend

!macro NSIS_HOOK_POSTINSTALL
  nsExec::Exec `powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$$n='$INSTDIR\Da Barre.exe'; $$olds=@((Join-Path $$env:LOCALAPPDATA 'Programs\Da Barre\Da Barre.exe'), (Join-Path $$env:LOCALAPPDATA 'Programs\da-barre\Da Barre.exe')); $$sh=New-Object -ComObject WScript.Shell; foreach ($$d in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'), (Join-Path $$env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'))) { if (Test-Path $$d) { Get-ChildItem -LiteralPath $$d -Filter *.lnk -Recurse -ErrorAction SilentlyContinue | ForEach-Object { try { $$l=$$sh.CreateShortcut($$_.FullName); if (($$olds -contains $$l.TargetPath -and $$l.TargetPath -ne $$n) -or $$l.TargetPath -like '*\Pulse.exe') { $$l.TargetPath=$$n; $$l.WorkingDirectory=(Split-Path $$n); $$l.IconLocation=$$n+',0'; $$l.Save() } } catch {} } } }; foreach ($$o in $$olds) { if ($$o -ne $$n -and (Test-Path $$o)) { Remove-Item -LiteralPath $$o -Force -ErrorAction SilentlyContinue } }"`
!macroend
