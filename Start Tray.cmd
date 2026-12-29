@echo off
rem Needs: pip install pystray pillow
cd /d "%~dp0windows"
start "" pythonw tray.py %*
