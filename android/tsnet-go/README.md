# tsnet-go — Android tsnet AAR 薄封装

把 tailscale 的 `tsnet`（netstack 用户态组网栈）经 `gomobile bind` 编成 Android AAR，
供 Kotlin（TsnetBridge / MainActivity）以 MethodChannel 调用，实现驾驶舱 App 免装第三方
Tailscale App、自己接入自建 Headscale。

## 产物落点
AAR 必须生成到 `android/app/libs/tsnetgo.aar`，`app/build.gradle.kts` 已用
`implementation(files("libs/tsnetgo.aar"))` 引用它。

## 生成命令（运维侧构建链）
前置：本机需 Go（含 gomobile）+ Android NDK（已在 flutter.ndkVersion）。

```bash
# 1) 装 gomobile（一次性）
go install golang.org/x/mobile/cmd/gomobile@latest
gomobile init -ndk <NDK_PATH>   # 例: D:/.../ndk/28.2.13676358

# 2) 在本目录 (android/tsnet-go) 拉依赖
go mod download

# 3) bind 成 AAR，输出到 app/libs
gomobile bind -target=android/arm64,android/arm,android/x86_64 \
  -o ../app/libs/tsnetgo.aar \
  com.cockpit.tsnetgo
```

`gomobile bind` 的入参是 Go 包路径（= go.mod module 名 `com.cockpit.tsnetgo`），
但**导出的 Java 类包名取 Go 源文件的 `package` 声明名**（本包为 `tsnetgo`），
所以 Kotlin 侧 `import tsnetgo.TSNet`（不是 com.cockpit.tsnetgo.TSNet）。
方法名首字母小写（start/stop/isUp/backendState/startForward/stopForward/tailnetIPs）；
`startForward(String,long)` 返回 `long`；gomobile 不导出返回 slice 的方法，
故 `TailnetIPs()` 在 Go 侧返回空格分隔 string，Kotlin 侧 split。

## ⚠ 重要修正（v1.106.2 + VpnService tun 注入）
早期版本（tsnet v1.78.1）不注册 VpnService 的做法在 **Android 上跑不通**：
tsnet 初始化时 netmon 要枚举 host 路由/接口（Go net 读 netlink route socket），
Android 普通 App 进程被 SELinux 拒 → `netlinkrib: permission denied`，Up() 挂。

现方案（走 E）：
- tsnet 升到 **v1.106.2**（v1.78.1 无 Server.Tun 字段；Tun 字段 v1.106.x 起有）。
- 新增 `CockpitVpnService`（VpnService）：`establish()` 建 tun，把 fd 经回调交回 MainActivity。
- Go `Start(..., tunFd int)`：tunFd>0 时 `wgTun.CreateTUNFromFile(os.NewFile(tunFd), 1280)`
  包成 tun.Device 注入 `tsnet.Server.Tun`，绕过 netlink/tun 权限。注意 Server.Tun 类型是
  `github.com/tailscale/wireguard-go/tun`（tailscale fork）。
- Manifest 加 `BIND_VPN_SERVICE` + 注册 CockpitVpnService（android:permission=BIND_VPN_SERVICE）。
- 首次登录会弹系统「允许建立 VPN 连接」授权（MainActivity 走 VpnService.prepare + onActivityResult）。

> netmon 枚举这一步发生在 tun 之前，注入 tun 能否绕过 netlinkrib 需实测；若仍失败转 D（ipnlocal）。

## 构建链坑（运维侧）
- 必须 `go build -mod=mod`（tailscale 1.84+/1.106.x 间接依赖 go-json-experiment/json 快照，
  纯 readonly 会因 go.sum 缺项失败）。
- 若报 `undefined: json.SkipFunc`：在 go.mod 加 replace 把 go-json-experiment 钉到可用版本。
- NDK r28c 需 -androidapi=21；gomobile bind 需 go.mod 含 tool gobind；
  javac 需 JAVA_TOOL_OPTIONS=-Dfile.encoding=UTF-8。

## 导出 Java 签名（gomobile 实测，改 Kotlin 前必核）
- 导出类包名 = Go package 名 `tsnetgo`（非 module 路径）→ Kotlin `import tsnetgo.TSNet`。
- 方法名首字母小写：start/stop/isUp/backendState/startForward/stopForward/tailnetIPs。
- `start(loginServer, authKey, storeDir, hostname string, tunFd int)`（tunFd 为 int，Go 侧接）。
- `startForward(String, long) -> long`；gomobile 不导出返回 slice 的方法，
  TailnetIPs 返回空格分隔 string。
- 验证：解 aar 取 classes.jar，`javap -classpath classes.jar tsnetgo.TSNet` 看真实签名。

## 凭据
- `loginServer`（Headscale URL，默认 https://hs.yaconit.com）与 `authKey`（预认证 key）
  **运行时注入**，不写进源码/注释/仓库。authKey 由运维侧生成后经 App 配置项传入。
