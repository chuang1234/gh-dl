@echo off
chcp 65001 >nul
setlocal
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
where pwsh >nul 2>&1 && set "PS=pwsh"
set "PS1=%~dp0gh-dl.ps1"

if "%~1"=="" goto usage

"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%PS1%" %*
if errorlevel 1 goto fail
goto end

:usage
echo.
echo   gh-dl - GitHub Release multi-mirror downloader
echo.
echo   gh-dl.bat -Repo owner/repo -List
echo   gh-dl.bat -Repo owner/repo -Asset "*x64-setup.exe"
echo   gh-dl.bat -Url "https://github.com/owner/repo/releases/download/v1.0/x.zip"
echo.
echo   See README.md for all options.
echo.
pause
goto end

:fail
echo.
echo [FAILED] see error above.
pause

:end
endlocal
