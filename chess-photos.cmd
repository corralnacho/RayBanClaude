@echo off
rem Keeps the chess photos this PC cannot read (at most 50, only on this PC). To switch it off, delete the folder it names.
setlocal
cd /d "%~dp0"
for /d %%D in ("%LOCALAPPDATA%\Microsoft\WinGet\Packages\Oven-sh.Bun_*") do set "PATH=%%D\bun-windows-x64;%PATH%"
set "PATH=%LOCALAPPDATA%\Microsoft\WinGet\Links;%USERPROFILE%\.bun\bin;%PATH%"
bun channel\chess-photos.ts
endlocal
pause
