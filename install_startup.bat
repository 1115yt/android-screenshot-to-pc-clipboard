@echo off
chcp 65001 >nul
set "TARGET=%~dp0start_watcher.vbs"
set "LNK=%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\AndroidScreenshotWatcher.lnk"
powershell -NoProfile -Command "$ws = New-Object -ComObject WScript.Shell; $s = $ws.CreateShortcut('%LNK%'); $s.TargetPath = 'wscript.exe'; $s.Arguments = '\"%TARGET%\"'; $s.WorkingDirectory = '%~dp0'; $s.Save()"
echo Startup shortcut created: %LNK%
pause
