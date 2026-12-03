@echo off
SETLOCAL
pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0flutter.ps1" %*
exit /B %ERRORLEVEL%