@echo off
:: Double-clickable wrapper for Fix-UnrealLfsAssets.ps1
::
:: Bypasses the execution policy for this single invocation only; it does not
:: change any machine or user setting. Any arguments are forwarded, e.g.
::     Fix-UnrealLfsAssets.cmd -SkipFetch

setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Fix-UnrealLfsAssets.ps1" %*
set "EXITCODE=%ERRORLEVEL%"

:: Keep the window open when launched from Explorer so the report is readable.
echo %CMDCMDLINE% | find /i "/c" >nul && pause

exit /b %EXITCODE%
