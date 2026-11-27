@echo off
chcp 65001 >nul
set "ADB="
for /f "delims=" %%i in ('where adb 2^>nul') do (
    if not defined ADB set "ADB=%%i"
)
if not defined ADB (
    if exist "%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe" (
        set "ADB=%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe"
    )
)
if not defined ADB (
    echo [ERROR] adb.exe not found in PATH or default Android SDK path.
    pause
    exit /b 1
)

echo Enabling wireless ADB on TCP port 5555...
"%ADB%" tcpip 5555
timeout /t 2 /nobreak >nul

set "PHONE_IP="
for /f "usebackq delims=" %%i in (`powershell -NoProfile -Command "$out = & '%ADB%' shell 'ip -f inet addr show wlan0' 2>$null | Out-String; if ($out -match 'inet\s+(\d+\.\d+\.\d+\.\d+)/') { $Matches[1] }"`) do (
    set "PHONE_IP=%%i"
)

if defined PHONE_IP (
    echo Detected phone Wi-Fi IP: %PHONE_IP%
    >"%~dp0phone_ip.txt" <nul set /p="%PHONE_IP%"
    "%ADB%" connect %PHONE_IP%:5555
    echo Done! You can unplug the USB cable now.
) else (
    echo Failed to detect phone Wi-Fi IP. Make sure USB debugging is authorized and Wi-Fi is connected.
)
pause
