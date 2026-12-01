@echo off
chcp 65001 >nul
setlocal
rem Self-check launcher. Double-click this file: it opens a menu.
rem (.ps1 files open in Notepad by default when double-clicked, so never run them directly.)
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
where pwsh >nul 2>&1 && set "PS=pwsh"

"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0selftest.ps1" %*
if errorlevel 1 pause
endlocal
