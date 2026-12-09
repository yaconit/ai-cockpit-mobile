# AI驾驶舱 移动端（cockpit_mobile）

AI驾驶舱的 Android 移动端客户端。把手机作为一台「终端设备」接入 PC 端网关（IoT 网关），实现语音对话、文字/图片/视频消息收发，并支持可选的 P2P 隧道实现外网远程接入。

底层复用 AI驾驶舱 IoT 网关的 WebSocket 协议，手机扮演「设备」角色，与 PC 端的员工（AI 助手）实时对话。

## 主要功能

- **扫码配网**：扫描 PC 端生成的配网二维码，自动获取网关地址与设备令牌，完成绑定。
- **语音对话**：按住说话上行（ASR 转文字），助手回复经 TTS 合成 PCM 下行播放，支持逐句高亮同步。
- **多模态消息**：文字、Markdown（含代码块、表格、mermaid 图离线渲染）、图片、视频、任意文件收发与预览；发图前可进图片编辑器（裁剪/标注）。
- **员工 / 会话 / 群聊 / 项目**：底部导航为「会话 / 员工 / 应用 / 项目 / 设置」；会话页统一聚合员工会话与群聊，支持项目切换；心跳/定时/任务会话以普通聊天页打开（带类型徽标，可发消息）。
- **应用（PC 挂载应用）**：列出 PC 端挂载的应用，点开在 WebView 里访问其界面——局域网直连应用端口、外网经网关反向代理（`/app/{id}/`）；列表左滑可启动/停止应用，带运行中/已停止状态徽标；应用内上传按钮支持拍照/相册/文件，选图先经图片编辑再上传。
- **静音省流**：静音时上行 mute 帧，网关跳过 TTS 合成与 PCM 下行，仅保留字幕。
- **后台保活**：前台服务 + Doze 白名单，防止 Android/MIUI 后台杀掉连接。
- **AI 驱动设备能力**：助手可经网关下行 cmd 帧驱动手机发短信、拨号、读取短信库（含验证码）、读写通讯录、无障碍操控手机（读屏/点击/滑动/输入/启动 App）。能力由设备 hello 首帧上报的 caps（`send_sms`/`dial`/`list_sms`/`contacts`/`contacts_write`/`phone_control`）经网关闸门放行；发短信在 MIUI 上会弹系统确认框（非默认短信 App 限制）。
- **通话状态显示**：原生 `TelephonyCallback`（Android 12+）监听本机通话状态（响铃/已接通/挂断），经 EventChannel 推给 App 顶部状态条实时显示。仅监听状态，不含通话音频（系统禁止第三方 App 访问通话音频流，故无法录音/转写通话内容）。需 `READ_PHONE_STATE` 权限。
- **可选 P2P 隧道**：基于 Tailscale 协议族（tsnet），用户自备控制面（Tailscale 官方或自建 Headscale），实现外网远程接入；默认不内置任何隧道，纯局域网直连。

## 技术栈

- **框架**：Flutter（Dart SDK >=3.7.2）
- **实时通信**：web_socket_channel（复用网关 WS 协议）
- **音频**：record（录音，走蓝牙 SCO）、flutter_sound / just_audio（播放）、flutter_tts
- **隧道**：tsnet（gomobile 编译的 Tailscale 协议栈，封装在 Android 原生层）
- **渲染**：flutter_markdown_plus + flutter_highlight + webview_flutter（mermaid 离线渲染）
- **存储**：shared_preferences（普通配置）、flutter_secure_storage（authKey 等敏感凭据）
- **配网**：mobile_scanner（扫码）

## 目录结构（lib/）

| 文件 | 职责 |
|---|---|
| `main.dart` | 应用入口、会话状态、TTS 静音持久化、后台恢复拉取历史 |
| `main_pair.dart` | 配网与隧道转发（等待 tsnet 转发端口就绪） |
| `iot_device_client.dart` | 设备 WS 客户端：上下行、播放控制、mute 帧 |
| `iot_frames.dart` | WS 帧处理（reply_start/end、speak_text、agent_status） |
| `iot_playback.dart` | 语音播放循环、分段高亮 |
| `iot_history.dart` | 历史消息加载与去重 |
| `device_bubbles.dart` / `chat_bubble.dart` | 气泡渲染与逐句高亮 |
| `tunnel_session.dart` / `p2p_tunnel.dart` | 隧道会话与 tsnet 状态管理 |
| `tunnel_pair_page.dart` | 隧道配置界面（控制面 URL + authKey） |
| `agent_api.dart` / `list_api.dart` | 网关 REST 接口封装 |
| `scan_page.dart` | 扫码配网 |
| `home_shell.dart` | 底部导航（会话 / 员工 / 应用 / 项目 / 设置）+ 常驻聊天页 |
| `session_list_page.dart` | 会话页：聚合员工会话与群聊、状态徽标、未读点 |
| `agent_list_page.dart` / `project_list_page.dart` | 员工列表 / 项目列表与切换 |
| `app_list_page.dart` / `app_web_page.dart` | 应用列表（左滑启停、状态徽标）/ WebView 承载应用界面（含上传文件选择器） |
| `image_editor_page.dart` | 发图前图片编辑（裁剪/标注） |
| `voice_ptt.dart` | 语音按住说话共享组件（单聊/群聊复用） |
| `iot_group.dart` / `iot_upload.dart` / `iot_cmd.dart` | 群聊协议 / 媒体与文件上传 / 设备 cmd 能力（短信·通讯录·无障碍操控） |

## 接入方式

1. **局域网直连**：手机与 PC 网关在同一网络，扫码后直连网关 LAN 地址与端口。
2. **P2P 隧道（可选）**：在隧道配置里填入自备的控制面 URL 与 authKey（Tailscale 官方或自建 Headscale），手机与网关通过隧道互联，实现外网接入。鉴权统一走网关本地令牌（id + token）。

## 构建与运行

```bash
flutter pub get
flutter run            # 连接 Android 设备运行
flutter build apk      # 出包
```

> Windows 上 `flutter clean` 后首次构建需要开启「开发者模式」（Flutter 用符号链接聚合插件原生目录）。

## 说明

- 本仓库为移动端源码，已剔除 Windows 桌面模板残留。
- 网关侧（PC 端 core）与官网服务端不在本仓库内。
