@echo off
chcp 65001 >nul
setlocal
rem Pick PowerShell 7 when available, else builtin Windows PowerShell 5.1
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
where pwsh >nul 2>&1 && set "PS=pwsh"

rem Reset errorlevel: "where pwsh" above may leave 1, and "start" does not clear it.
rem Without this reset the fallback branch below runs as well -> two identical windows.
verify >nul 2>&1
start "" "%PS%" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0gh-dl-ui.ps1"
if not errorlevel 1 goto end

rem Fallback: start unavailable (restricted desktop), run in foreground
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0gh-dl-ui.ps1"

:end
endlocal
