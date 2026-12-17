@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Setup-DevEnv.ps1" %*
exit /b %errorlevel%
