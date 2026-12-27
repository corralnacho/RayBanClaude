@echo off
rem Like start-glasses.cmd, but with a quick model that reads the chessboard faster. For everything
rem else (homework, long questions) start-glasses.cmd gives the better answers. Only one of the two at a time.
rem Another model:  start-ajedrez.cmd sonnet
setlocal
set "RAYBANCLAUDE_MODEL=haiku"
if not "%~1"=="" set "RAYBANCLAUDE_MODEL=%~1"
set "RAYBANCLAUDE_EFFORT=low"
call "%~dp0start-glasses.cmd"
endlocal
