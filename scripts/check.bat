@echo off
setlocal
cd /d "%~dp0.."
echo [1/2] flutter analyze
call flutter analyze
if errorlevel 1 goto :fail
echo [2/2] flutter test
call flutter test
if errorlevel 1 goto :fail
echo [OK] all checks passed
exit /b 0
:fail
echo [FAIL] checks failed, do not package
exit /b 1
