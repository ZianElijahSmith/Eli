@echo off
rem Launcher for Eli on Windows: runs eli_launcher.ps1 next to this file.
rem Put this folder on your PATH (or copy eli.cmd's folder there) and type: eli
rem The script is not called eli.ps1 on purpose: PowerShell would run an eli.ps1
rem on the PATH ahead of eli.cmd, and Windows blocks scripts by default.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0eli_launcher.ps1" %*
exit /b %ERRORLEVEL%
