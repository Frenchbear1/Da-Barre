; Moves an older Da Barre (the single-file Neutralino build) over to this install. Your library, playlists and
; settings live in %APPDATA% and are kept; shortcuts you pinned to the old program are pointed at this one.
!macro customInit
  nsExec::Exec 'taskkill /IM "Da Barre.exe" /F'
  nsExec::Exec 'taskkill /IM "DaBarre.exe" /F'
  Sleep 300
  Delete "$LOCALAPPDATA\Programs\Da Barre\Uninstall Da Barre.exe"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\Da Barre"
!macroend

!macro customInstall
  nsExec::Exec `powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$$n='$INSTDIR\Da Barre.exe'; $$old=Join-Path $$env:LOCALAPPDATA 'Programs\Da Barre\Da Barre.exe'; if ($$n -ne $$old) { $$sh=New-Object -ComObject WScript.Shell; foreach ($$d in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'), (Join-Path $$env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'))) { if (Test-Path $$d) { Get-ChildItem -LiteralPath $$d -Filter *.lnk -Recurse -ErrorAction SilentlyContinue | ForEach-Object { try { $$l=$$sh.CreateShortcut($$_.FullName); if ($$l.TargetPath -eq $$old -or $$l.TargetPath -like '*\Pulse.exe') { $$l.TargetPath=$$n; $$l.WorkingDirectory=(Split-Path $$n); $$l.IconLocation=$$n+',0'; $$l.Save() } } catch {} } } }; if (Test-Path $$old) { Remove-Item -LiteralPath $$old -Force -ErrorAction SilentlyContinue } }"`
!macroend
