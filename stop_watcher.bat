@echo off
chcp 65001 >nul
set "PID_FILE=%~dp0watcher.pid"
if exist "%PID_FILE%" (
    set /p WPID=<"%PID_FILE%"
    taskkill /PID %WPID% /T /F >nul 2>&1
    del "%PID_FILE%" >nul 2>&1
    echo Stopped screenshot watcher (PID %WPID%).
) else (
    echo Watcher is not running.
)
timeout /t 2 >nul
