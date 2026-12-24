@echo off
setlocal
set "SCRIPT_DIR=%~dp0"
set "CFG_PATH=%SCRIPT_DIR%config.json"

powershell -NoProfile -ExecutionPolicy Bypass -Command ^
    "$cfgPath = '%CFG_PATH%';" ^
    "$name = 'Phone (ADB)';" ^
    "if (Test-Path $cfgPath) { try { $j = Get-Content $cfgPath -Raw -Encoding utf8 | ConvertFrom-Json; if ($j.sendToShortcutName) { $name = [string]$j.sendToShortcutName } } catch {} };" ^
    "$sendTo = [Environment]::GetFolderPath('SendTo');" ^
    "$lnk = Join-Path $sendTo ($name + '.lnk');" ^
    "if (Test-Path $lnk) { Remove-Item -LiteralPath $lnk -Force; Write-Host ('Removed SendTo shortcut: ' + $lnk) } else { Write-Host ('Shortcut not found: ' + $lnk) }"

pause
