@echo off
if exist "%~dp0.update_in_progress" (
    chcp 65001 > nul
    "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0utils\recover_update.ps1"
    if errorlevel 1 (
        pause
        exit /b 1
    )
)
if not "%~1"=="" goto :fallback
if not exist "%~dp0utils\gui_app.ps1" goto :fallback
if exist "%~dp0utils\launch_gui.vbs" (
    start "" "%SystemRoot%\System32\wscript.exe" "%~dp0utils\launch_gui.vbs"
    exit /b
)
for %%I in ("%~dp0.") do set "Z2_ROOT=%%~fI"
set "Z2_ROOT_ARG=%Z2_ROOT%"
if "%Z2_ROOT_ARG:~-1%"=="\" set "Z2_ROOT_ARG=%Z2_ROOT_ARG%\"
set "Z2_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
set "Z2_GUI=%~dp0utils\gui_app.ps1"
"%SystemRoot%\System32\fltmc.exe" >nul 2>&1
if errorlevel 1 goto :elevate
start "" "%Z2_PS%" -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%Z2_GUI%" -Root "%Z2_ROOT_ARG%"
exit /b

:elevate
set "Z2_DIR=%Z2_ROOT%"
"%Z2_PS%" -NoProfile -WindowStyle Hidden -Command "Start-Process -FilePath $env:Z2_PS -ArgumentList ('-STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"' + $env:Z2_GUI + '\" -Root \"' + $env:Z2_ROOT_ARG + '\"') -WorkingDirectory $env:Z2_DIR -WindowStyle Hidden -Verb RunAs"
exit /b

:fallback
call "%~dp0utils\service.bat" %*
