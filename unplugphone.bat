@echo off
rem UnplugPhone - double-click launcher for Windows.
rem Any arguments are passed straight to unplugphone.ps1, e.g.:
rem   unplugphone.bat -ScreenOff
rem   unplugphone.bat -Usb
setlocal
set "HERE=%~dp0"
set "PSEXE=powershell"
where pwsh >nul 2>&1
if not errorlevel 1 set "PSEXE=pwsh"
"%PSEXE%" -NoProfile -ExecutionPolicy Bypass -File "%HERE%unplugphone.ps1" %*
if errorlevel 1 pause
endlocal
