@echo off
rem git-secret-guard for cmd and PowerShell. Same commands as the Git Bash CLI.
rem Exit 3 plus a hand-off file means bash prepared a Git for Windows upgrade: run it from here, outside bash, then run the command once more.
setlocal
rem Bash gets the script with / for every \: the location walk of bin/git-secret-guard splits on / only (#90).
set "GSG_SELF=%~dp0git-secret-guard"
set "GSG_SELF=%GSG_SELF:\=/%"
for %%A in (%*) do if "%%~A"=="--system" goto :system
set "GSG_HANDOFF="
if defined LocalAppData set "GSG_HANDOFF=%LocalAppData%\git-secret-guard\git-upgrade\handoff.txt"
if defined GSG_HANDOFF if exist "%GSG_HANDOFF%" del /q "%GSG_HANDOFF%" >nul 2>&1
call "%~dp0gsg-bash.cmd" "%GSG_SELF%" %*
set "GSG_RC=%errorlevel%"
if "%GSG_RC%"=="3" if defined GSG_HANDOFF if exist "%GSG_HANDOFF%" goto :handoff
exit /b %GSG_RC%
:handoff
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0gsg-gitup.ps1" "%GSG_HANDOFF%"
set "GSG_RC=%errorlevel%"
if not "%GSG_RC%"=="0" exit /b %GSG_RC%
set "GSG_HANDOFF="
set "GSG_GIT_UPGRADED=1"
call "%~dp0gsg-bash.cmd" "%GSG_SELF%" %*
exit /b %errorlevel%
:system
rem --system runs as administrator: no PATH search and no profile, only the machine-wide Git its setup recorded, in an empty environment (#190).
set "GSG_GIT="
for /f "tokens=2,*" %%A in ('""%SystemRoot%\System32\reg.exe" query HKLM\SOFTWARE\GitForWindows /v InstallPath /reg:64 2>nul"') do if "%%A"=="REG_SZ" set "GSG_GIT=%%B"
if not defined GSG_GIT goto :nogit
if not exist "%GSG_GIT%\usr\bin\env.exe" goto :nogit
rem MSYSTEM names Git for Windows' flavour: without it and without a Git Bash parent, uname says MSYS_NT and the CLI misses Windows (#190); the value is WIN_FLAVOUR of lib/platform/win_system.sh.
"%GSG_GIT%\usr\bin\env.exe" -i TERM=cygwin MSYSTEM=MINGW64 /usr/bin/bash --noprofile --norc "%GSG_SELF%" %*
exit /b %errorlevel%
:nogit
>&2 echo git-secret-guard: no machine-wide Git for Windows: HKLM\SOFTWARE\GitForWindows InstallPath names "%GSG_GIT%", with no usr\bin\env.exe; --system needs one, install it for all users from https://git-scm.com/download/win
exit /b 1
