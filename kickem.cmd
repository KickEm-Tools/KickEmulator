@echo off
rem SPDX-License-Identifier: AGPL-3.0-or-later
rem Starts kickem with the Python launcher, or with python where there is no launcher.
where py >nul 2>nul
if errorlevel 1 (python "%~dp0kickem" %*) else (py -3 "%~dp0kickem" %*)
exit /b %errorlevel%
