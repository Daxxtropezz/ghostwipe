@echo off
title Restart to UEFI Firmware Settings

:: Check for administrator privileges
net session >nul 2>&1
if %errorlevel% neq 0 (
    echo Requesting administrator privileges...
    powershell -NoProfile -Command "Start-Process '%~f0' -Verb RunAs"
    exit /b
)

echo Restarting into UEFI Firmware Settings...
shutdown /r /fw /t 0
