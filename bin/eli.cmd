@echo off
rem Launcher for Eli on Windows: runs eli.ps1 next to this file.
rem Put this folder on your PATH (or copy eli.cmd's folder there) and type: eli
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0eli.ps1" %*
exit /b %ERRORLEVEL%
