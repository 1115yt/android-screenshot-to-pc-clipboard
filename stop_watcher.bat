@echo off
chcp 65001 >nul
set "PID_FILE=%~dp0watcher.pid"
if not exist "%PID_FILE%" (
    echo Watcher is not running.
    goto :done
)
set "WPID="
set /p WPID=<"%PID_FILE%"
if defined WPID (
    taskkill /PID %WPID% /T /F >nul 2>&1
    del "%PID_FILE%" >nul 2>&1
    echo Stopped screenshot watcher, PID %WPID%.
) else (
    del "%PID_FILE%" >nul 2>&1
    echo PID file was empty and has been cleaned up.
)
:done
timeout /t 2 >nul
