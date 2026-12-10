@echo off
setlocal
cd /d "%~dp0"

rem Builds CursorLock.exe with the C# compiler that ships with .NET Framework 4.
rem No SDK, no Visual Studio, no internet needed.

set "CSC=%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if not exist "%CSC%" set "CSC=%WINDIR%\Microsoft.NET\Framework\v4.0.30319\csc.exe"
if not exist "%CSC%" (
    echo [ERROR] .NET Framework 4 compiler not found: %CSC%
    pause
    exit /b 1
)

echo Compiling with %CSC%
"%CSC%" /nologo /codepage:65001 /target:winexe /optimize+ /platform:anycpu /out:"..\CursorLock.exe" /win32icon:"..\icon.ico" /reference:System.dll /reference:System.Windows.Forms.dll /reference:System.Drawing.dll CursorLock.cs

if errorlevel 1 (
    echo.
    echo [FAILED] Build error, see messages above.
    pause
    exit /b 1
)

echo.
echo [OK] ..\CursorLock.exe
echo Note: the exe reads icon.ico from its own folder at startup.
pause
