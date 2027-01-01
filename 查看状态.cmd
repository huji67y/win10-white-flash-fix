@echo off
setlocal
set "PS1=%~dp0scripts\check-status.ps1"
if not exist "%PS1%" (
    echo [ERROR] Script not found: "%PS1%"
    echo Please extract the whole release package before running this file.
    pause
    exit /b 2
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
set "RC=%ERRORLEVEL%"
endlocal & exit /b %RC%