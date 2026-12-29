@echo off
title AirPods hand mouse
cd /d "%~dp0windows"
rem Flick down and back = left click, roll your wrist = right click.
rem Add --swap-xy, --invert-x or --invert-y if the cursor goes the wrong way.
python receiver.py --head-clicks %*
pause
