@echo off
setlocal EnableExtensions DisableDelayedExpansion
set "PATH=%SystemRoot%\System32;%SystemRoot%\System32\WindowsPowerShell\v1.0"
set "MEDIA=%~dp0"
set "TARGET=%ProgramFiles%\WinBridge\Guest"
if not exist "%ProgramFiles%\WinBridge" mkdir "%ProgramFiles%\WinBridge"
set "LOG=%ProgramFiles%\WinBridge\setup.log"
if /I "%~1"=="drivers" goto drivers
if /I "%~1"=="agent" goto agent
echo Run with drivers or agent from an elevated command prompt.
exit /b 1

:drivers
echo Installing network and serial drivers.>>"%LOG%"
pnputil.exe /add-driver "%MEDIA%$WinPEDriver$\*.inf" /subdirs /install >>"%LOG%" 2>&1
set "RESULT=%ERRORLEVEL%"
echo Driver result %RESULT%.>>"%LOG%"
if "%RESULT%"=="3010" exit /b 0
exit /b %RESULT%

:agent
rem FirstLogonCommands runs elevated. Limit privileged code to the trusted CD.
echo Granting access to the guest port for the interactive account.>>"%LOG%"
powershell.exe -NoLogo -NoProfile -NonInteractive -Command "$ErrorActionPreference='Stop'; $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value; $p=Start-Process -FilePath (Join-Path $env:MEDIA 'Guest\WinBridge.Guest.exe') -WorkingDirectory ($env:MEDIA+'Guest') -ArgumentList @('grant',$sid) -Wait -PassThru; exit $p.ExitCode" >>"%LOG%" 2>&1
if not "%ERRORLEVEL%"=="0" goto failed
if exist "%TARGET%" goto failed
robocopy.exe "%MEDIA%Guest" "%TARGET%" /E /COPY:DAT /A-:R /R:1 /W:1 /XJ /NFL /NDL /NJH /NJS >>"%LOG%" 2>&1
if errorlevel 8 goto failed
rem Explorer starts this shortcut as the signed-in user after the required restart.
powershell.exe -NoLogo -NoProfile -NonInteractive -Command "$ErrorActionPreference='Stop'; $startup=[Environment]::GetFolderPath('Startup'); $s=(New-Object -ComObject WScript.Shell).CreateShortcut((Join-Path $startup 'WinBridge Guest.lnk')); $s.TargetPath=(Join-Path $env:TARGET 'WinBridge.Guest.exe'); $s.WorkingDirectory=$env:TARGET; $s.Save()" >>"%LOG%" 2>&1
if not "%ERRORLEVEL%"=="0" goto failed
echo WinBridge installed. Restart Windows once and sign in to start the agent.>>"%LOG%"
exit /b 0

:failed
echo WinBridge setup failed with exit %ERRORLEVEL%.>>"%LOG%"
exit /b 1
