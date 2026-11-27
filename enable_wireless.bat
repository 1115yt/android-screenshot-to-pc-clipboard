@echo off
chcp 65001 >nul
set "ADB=adb"
where adb >nul 2>&1
if errorlevel 1 (
    if exist "%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe" (
        set "ADB=%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe"
    ) else (
        echo [ERROR] adb.exe not found in PATH or default Android SDK path.
        pause
        exit /b 1
    )
)

echo Enabling wireless ADB on TCP port 5555...
"%ADB%" tcpip 5555
timeout /t 2 /nobreak >nul

for /f "tokens=2 delims= " %%a in ('"%ADB%" shell "ip -f inet addr show wlan0 | grep inet"') do (
    for /f "tokens=1 delims=/" %%b in ("%%a") do set "PHONE_IP=%%b"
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
