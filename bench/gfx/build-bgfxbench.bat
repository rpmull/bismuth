@echo off
rem Builds bgfxbench.exe against a bgfx checkout whose release libraries
rem were built with its Visual Studio project (genie vs2022, Release x64):
rem   build-bgfxbench.bat C:\path\to\bgfx
rem bx and bimg are the checkout's siblings, as bgfx's build expects.
setlocal
set BGFX=%~1
if "%BGFX%"=="" (echo usage: build-bgfxbench.bat path\to\bgfx & exit /b 2)
set LIBS=%BGFX%\.build\win64_vs2022\bin
for /f "usebackq tokens=*" %%i in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -property installationPath`) do set VS=%%i
call "%VS%\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1
cl /nologo /O2 /EHsc /MT /std:c++20 /Zc:__cplusplus /Zc:preprocessor /DNDEBUG /DBX_CONFIG_DEBUG=0 ^
  /I"%BGFX%\include" /I"%BGFX%\..\bx\include" /I"%BGFX%\..\bx\include\compat\msvc" /I"%BGFX%\..\bimg\include" ^
  /I"%BGFX%\examples\17-drawstress" "%~dp0bgfxbench.cpp" /Fe"%~dp0bgfxbench.exe" /Fo"%TEMP%\\" ^
  /link /LIBPATH:"%LIBS%" bgfxRelease.lib bimgRelease.lib bxRelease.lib user32.lib gdi32.lib psapi.lib
