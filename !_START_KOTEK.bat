@echo off
if not "%~1"=="" goto :fallback
if not exist "%~dp0utils\gui_app.ps1" goto :fallback
"%SystemRoot%\System32\fltmc.exe" >nul 2>&1
if errorlevel 1 goto :fallback
for %%I in ("%~dp0.") do set "Z2_ROOT=%%~fI"
set "Z2_ROOT_ARG=%Z2_ROOT%"
if "%Z2_ROOT_ARG:~-1%"=="\" set "Z2_ROOT_ARG=%Z2_ROOT_ARG%\"
start "" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0utils\gui_app.ps1" -Root "%Z2_ROOT_ARG%"
exit /b

:fallback
call "%~dp0utils\service.bat" %*
