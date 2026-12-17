@echo off
setlocal EnableExtensions
chcp 65001 >nul
cd /d "%~dp0"
title WoW Combat Bridge 2.6.28 - Unified

set "APP_DIR=%~dp0"
set "LOG=%APP_DIR%startup.log"
set "PY_CMD="
>"%LOG%" echo WoW Combat Bridge 2.6.28 startup log
>>"%LOG%" echo Date: %DATE% %TIME%
>>"%LOG%" echo Folder: %APP_DIR%

echo ========================================================
echo   WoW Combat Bridge 2.6.28
echo   Combat macro + BGM + Fishing / process-audio monitor
echo ========================================================
echo.
echo Folder: %APP_DIR%
echo.

if not exist "%APP_DIR%WoWCombatBridge.py" (
  echo ERROR: WoWCombatBridge.py not found. Extract the complete package first.
  >>"%LOG%" echo ERROR: WoWCombatBridge.py not found.
  goto :FAIL
)

where py.exe >nul 2>&1
if not errorlevel 1 set "PY_CMD=py -3"
if not defined PY_CMD (
  where python.exe >nul 2>&1
  if not errorlevel 1 set "PY_CMD=python"
)
if not defined PY_CMD (
  echo ERROR: Python 3.10+ was not found. Install 64-bit Python 3.10 or newer.
  >>"%LOG%" echo ERROR: Python was not found.
  goto :FAIL
)

%PY_CMD% -c "import sys, struct, tkinter; print(sys.version); assert sys.version_info >= (3,10), 'Python 3.10+'; assert struct.calcsize('P') == 8, '64-bit Python required'" >>"%LOG%" 2>&1
if errorlevel 1 (
  echo ERROR: Need 64-bit Python 3.10+ with Tkinter. See startup.log.
  goto :FAIL
)

if not exist "%APP_DIR%.venv\Scripts\python.exe" (
  echo [1/3] Creating isolated Python environment...
  >>"%LOG%" echo [1/3] Creating isolated Python environment...
  %PY_CMD% -m venv "%APP_DIR%.venv" >>"%LOG%" 2>&1
  if errorlevel 1 goto :FAIL
)

if not exist "%APP_DIR%.venv\Scripts\python.exe" goto :FAIL

echo [2/3] Checking audio dependencies...
>>"%LOG%" echo [2/3] Checking audio dependencies...
"%APP_DIR%.venv\Scripts\python.exe" -c "import pygame; from process_audio_capture import ProcessAudioCapture, PacCaptureMode; print('pygame', pygame.version.ver); print('process-audio-capture import OK')" >>"%LOG%" 2>&1
if errorlevel 1 (
  echo Installing required audio components. This may need an internet connection...
  >>"%LOG%" echo Installing required audio components...
  "%APP_DIR%.venv\Scripts\python.exe" -m pip install --upgrade pip >>"%LOG%" 2>&1
  if errorlevel 1 goto :PIP_FAIL
  "%APP_DIR%.venv\Scripts\python.exe" -m pip install -r "%APP_DIR%requirements.txt" >>"%LOG%" 2>&1
  if errorlevel 1 goto :PIP_FAIL
  "%APP_DIR%.venv\Scripts\python.exe" -c "import pygame; from process_audio_capture import ProcessAudioCapture, PacCaptureMode; print('pygame', pygame.version.ver); print('process-audio-capture import OK')" >>"%LOG%" 2>&1
  if errorlevel 1 goto :PIP_FAIL
)

echo [3/3] Starting WoW Combat Bridge...
>>"%LOG%" echo [3/3] Starting WoW Combat Bridge...
set "PYTHONFAULTHANDLER=1"
"%APP_DIR%.venv\Scripts\python.exe" -X faulthandler -u "%APP_DIR%WoWCombatBridge.py" >>"%LOG%" 2>&1
set "APP_EXIT=%ERRORLEVEL%"
echo.
echo WoW Combat Bridge exited with code %APP_EXIT%.
echo Full log: "%LOG%"
echo.
echo Press any key to close this window.
pause >nul
exit /b %APP_EXIT%

:PIP_FAIL
echo.
echo ERROR: Could not install pygame or process-audio-capture.
echo Check your internet connection and startup.log.
>>"%LOG%" echo ERROR: Dependency installation failed.
:FAIL
set "APP_EXIT=1"
echo.
echo STARTUP FAILED. See startup.log in this folder.
echo.
if exist "%LOG%" type "%LOG%"
echo.
echo Press any key to close this window.
pause >nul
exit /b %APP_EXIT%
