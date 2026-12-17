@echo off
setlocal EnableExtensions
chcp 65001 >nul
cd /d "%~dp0"
title WoW Combat Bridge 2.6.28 - Debug
if not exist "%~dp0.venv\Scripts\python.exe" (
  echo Please run Start_WoWCombatBridge.bat once first so the isolated environment is created.
  pause
  exit /b 1
)
"%~dp0.venv\Scripts\python.exe" -X faulthandler -u "%~dp0WoWCombatBridge.py"
echo.
echo Program exited with code %ERRORLEVEL%.
pause
