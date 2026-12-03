@ECHO off
SETLOCAL
set DART_EXE=%FLUTTER_ROOT%\bin\cache\dart-sdk\bin\dart.exe
"%DART_EXE%" "%~dp0windows_tool_backend.dart" %*
exit /B %ERRORLEVEL%