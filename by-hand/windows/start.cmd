@echo off
rem Starts a program with the settings in settings.env, and writes its output into logs\output.log. A scheduled task runs this file.
rem It belongs next to the folder releases. Change it only while the program is stopped. Guide: docs/by-hand/windows-service.md

rem The version that runs. update-task.ps1 changes this line.
set VERSION=1.0.0

rem A log of more than 10 MB is put aside at the next start, and the one that was put aside before is deleted.
rem The 0 at the end makes a number also when there is no log yet, so ten times the size is compared.
for %%F in ("%~dp0logs\output.log") do if %%~zF0 GTR 104857600 move /y "%%~F" "%~dp0logs\output.old.log" > nul
if not exist "%~dp0settings.env" (echo There is no settings.env next to start.cmd >> "%~dp0logs\output.log" & exit /b 1)
cd /d "%~dp0releases\%VERSION%" 2>> "%~dp0logs\output.log" || exit /b 1
for /f "usebackq eol=# delims=" %%L in ("%~dp0settings.env") do set "%%L"

rem CHANGE: your program. The runtime with its whole path, and then what you would type in the folder of the version.
"C:\Program Files\nodejs\node.exe" server.js >> "%~dp0logs\output.log" 2>&1
