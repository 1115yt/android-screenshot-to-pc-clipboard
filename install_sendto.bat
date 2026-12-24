@echo off
setlocal
set "SCRIPT_DIR=%~dp0"
set "VBS_PATH=%SCRIPT_DIR%send_to_phone.vbs"
set "CFG_PATH=%SCRIPT_DIR%config.json"

if not exist "%VBS_PATH%" (
    echo [ERROR] send_to_phone.vbs not found in "%SCRIPT_DIR%".
    pause
    exit /b 1
)

powershell -NoProfile -ExecutionPolicy Bypass -Command ^
    "$cfgPath = '%CFG_PATH%';" ^
    "$name = 'Phone (ADB)';" ^
    "if (Test-Path $cfgPath) { try { $j = Get-Content $cfgPath -Raw -Encoding utf8 | ConvertFrom-Json; if ($j.sendToShortcutName) { $name = [string]$j.sendToShortcutName } } catch {} };" ^
    "$sendTo = [Environment]::GetFolderPath('SendTo');" ^
    "$lnk = Join-Path $sendTo ($name + '.lnk');" ^
    "$ws = New-Object -ComObject WScript.Shell;" ^
    "$sc = $ws.CreateShortcut($lnk);" ^
    "$sc.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe';" ^
    "$sc.Arguments = '\"%VBS_PATH%\"';" ^
    "$sc.WorkingDirectory = '%SCRIPT_DIR:~0,-1%';" ^
    "$sc.Description = 'Send files or folders to Android via Wireless/USB ADB';" ^
    "$sc.IconLocation = (Join-Path $env:SystemRoot 'System32\ddores.dll') + ',10';" ^
    "$sc.Save();" ^
    "Write-Host ('Installed SendTo shortcut: ' + $lnk)"

if errorlevel 1 (
    echo [ERROR] Failed to create SendTo shortcut.
    pause
    exit /b 1
)

echo Done! Right-click any file or folder -^> Send to -^> your phone.
pause
