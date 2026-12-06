@echo off
set PATH=C:\Program Files\Go\bin;C:\Users\Admin\go\bin;%PATH%
set GOPROXY=https://goproxy.cn,direct
set GOPATH=C:\Users\Admin\go
set GOBIN=C:\Users\Admin\go\bin
set ANDROID_NDK_HOME=C:\Users\Admin\AppData\Local\Android\Sdk\ndk\28.2.13676358
set ANDROID_HOME=C:\Users\Admin\AppData\Local\Android\Sdk
set JAVA_TOOL_OPTIONS=-Dfile.encoding=UTF-8
cd /d D:\ai_program\3_InProgress\ai-companion\mobile\android\tsnet-go
call C:\Users\Admin\go\bin\gomobile.exe bind -target=android/arm64,android/arm,android/amd64 -androidapi=21 -o ../app/libs/tsnetgo.aar com.cockpit.tsnetgo
echo DONE_EXIT=%ERRORLEVEL%
