@echo off
set PATH=C:\flutter\bin;C:\Program Files\Go\bin;%PATH%
set PUB_HOSTED_URL=https://pub.flutter-io.cn
set FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
cd /d D:\ai_program\3_InProgress\ai-companion\mobile
call C:\flutter\bin\flutter.bat build apk --debug -v
echo FB_EXIT=%ERRORLEVEL%
