@echo off
chcp 65001 >nul
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
where pwsh >nul 2>&1 && set "PS=pwsh"
set "PS1=%~dp0gh-dl.ps1"

if "%~1"=="" goto menu

"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
if errorlevel 1 goto fail
goto end

:menu
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0gh-dl-menu.ps1"
if errorlevel 1 goto fail
goto end

:fail
echo.
echo [FAILED] see error above.
pause

:end
endlocal
