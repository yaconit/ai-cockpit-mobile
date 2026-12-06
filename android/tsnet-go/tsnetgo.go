// Package tsnetgo 把 tailscale tsnet 包成 gomobile 可绑定的薄接口，
// 供 Android(Kotlin) 侧以 VPNService 形式接入自建 Headscale 组网。
//
// 关键约束：tsnet 是 netstack 用户态协议栈，不会创建系统 tun，
// 因此 Dart/系统层裸 socket 无法直接连到 tailnet 内地址(100.64.x.x)。
// 对外提供 StartForward：在 127.0.0.1 起本地 TCP 监听，经 tsnet Dialer
// 转发到 tailnet 目标(如 100.64.0.1:31003)。App 把网关 host/port 指到
// 该本地端口即透明达 tailnet 网关。
package tsnetgo

import (
	"context"
	"fmt"
	"io"
	"net"
	"os"
	"strings"
	"sync"
	"time"

	"tailscale.com/tsnet"

	// 注册 netmon fallback（synthetic interface getter，用不出包的 UDP socket 问内核出口
	// 替代读 route socket），绕过 Android 对 NETLINK_ROUTE 的 SELinux 拒绝。
	// tsnet 默认不 link 此包，需 blank import opt-in。GOOS=linux/android build tag。
	_ "tailscale.com/feature/androidbin"
)

// TSNet 是 gomobile 导出的入口类型。
type TSNet struct {
	srv *tsnet.Server

	mu       sync.Mutex
	up       bool
	fwdLn    net.Listener
	fwdStop  chan struct{}
	fwdPort  int
}

// Start 用 loginServer(=Headscale URL) + authKey + storeDir(App 私有可写目录)
// 启动 tsnet 并登录组网。阻塞直到登录成功或超时。
// tunFd>0 时把该 fd（Android VpnService.establish() 返回的 ParcelFileDescriptor.fd）
// 包成 tun.Device 注入 tsnet.Server.Tun，绕过 Android 普通进程无 tun/netlink 权限。
// tunFd<=0 则用 tsnet 默认 tun（Android 上会 netlinkrib: permission denied）。
func (t *TSNet) Start(loginServer, authKey, storeDir, hostname string, tunFd int) error {
	// §2.3.4：stateDir 已有有效 state → 免 key 复用（同 state 重登不换 node/IP，U3）。
	// 无 state 且无 authKey 才判失败。判据 = 目录存在且非空（与原生 hasState 同口径）。
	hasState := false
	if entries, err := os.ReadDir(storeDir); err == nil && len(entries) > 0 {
		hasState = true
	}
	if loginServer == "" || (authKey == "" && !hasState) {
		return fmt.Errorf("loginServer required; authKey required when no existing state")
	}
	t.mu.Lock()
	if t.up {
		t.mu.Unlock()
		return nil
	}
	// androidbin 让 tsnet 走 GOOS=linux 分支，logpolicy.GetStateDir 会试 /var/lib、
	// UserCacheDir、Getwd、MkdirTemp——Android 上全失败 → panic "no safe place found
	// to store log state"。STATE_DIRECTORY 非空即短路 GetStateDir，直接用可写目录。
	os.Setenv("STATE_DIRECTORY", storeDir)
	// LogsDir 读 TS_LOGS_DIR（不是 STATE_DIRECTORY），android 无 GOOS case 会落到
	// UserCacheDir/Getwd/MkdirTemp 全失败 → panic。同设 TS_LOGS_DIR 短路 LogsDir。
	// LogsDir 会 os.Stat 检查目录存在，先 MkdirAll 保证首次也命中短路。
	os.MkdirAll(storeDir, 0700)
	os.Setenv("TS_LOGS_DIR", storeDir)
	t.srv = &tsnet.Server{
		ControlURL: loginServer,
		AuthKey:    authKey,
		Dir:        storeDir,
		Hostname:   hostname,
		Logf:       logf,
	}
	if tunFd > 0 {
		f := os.NewFile(uintptr(tunFd), "vpn-tun")
		// 直接包一个读写该已配好 fd 的 tun.Device（不能再走 CreateTUNFromFile，
		// 它会重新建/配 tun → Android permission denied）。
		t.srv.Tun = &fdTun{f: f, mtu: 1280}
		logf("tun injected: fd=%d", tunFd)
	}
	t.mu.Unlock()

	logf("start: controlURL=%s storeDir=%s hostname=%s authKeyLen=%d tunFd=%d", loginServer, storeDir, hostname, len(authKey), tunFd)
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	if _, err := t.srv.Up(ctx); err != nil {
		logf("up FAILED: %v", err)
		return fmt.Errorf("tsnet up: %w", err)
	}
	logf("up OK")
	t.mu.Lock()
	t.up = true
	t.mu.Unlock()
	return nil
}

// Stop 关闭转发器与 tsnet。
func (t *TSNet) Stop() {
	t.mu.Lock()
	srv := t.srv
	t.mu.Unlock()
	t.StopForward()
	if srv != nil {
		srv.Close()
	}
}

// IsUp 返回是否已登录入网。
func (t *TSNet) IsUp() bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.up
}

// TailnetIPs 返回本机在 tailnet 上分配到的 IP，空格分隔(如 "100.64.0.7 fd7a::1")。
// 未就绪时返回空串。（gomobile 不导出返回 slice 的方法，故用 string 回传，Kotlin 侧 split。）
func (t *TSNet) TailnetIPs() string {
	t.mu.Lock()
	srv := t.srv
	t.mu.Unlock()
	if srv == nil {
		return ""
	}
	lc, err := srv.LocalClient()
	if err != nil {
		return ""
	}
	st, err := lc.Status(context.Background())
	if err != nil || st == nil {
		return ""
	}
	ips := st.TailscaleIPs
	if len(ips) == 0 && st.Self != nil {
		ips = st.Self.TailscaleIPs
	}
	out := make([]string, 0, len(ips))
	for _, ip := range ips {
		out = append(out, ip.String())
	}
	return strings.Join(out, " ")
}

// BackendState 返回 tsnet 后端状态字符串(NoState/NeedsLogin/Running 等)。
func (t *TSNet) BackendState() string {
	t.mu.Lock()
	srv := t.srv
	t.mu.Unlock()
	if srv == nil {
		return ""
	}
	lc, err := srv.LocalClient()
	if err != nil {
		return ""
	}
	st, err := lc.Status(context.Background())
	if err != nil || st == nil {
		return ""
	}
	return st.BackendState
}

// StartForward 在本地 127.0.0.1 起 TCP 监听，把连接转发到 tailnet 上的 target(如 "100.64.0.1:31003")。
// localPort 传 0 则自动分配，返回实际监听端口。重复调用会先停旧转发器。
func (t *TSNet) StartForward(target string, localPort int) (int, error) {
	t.mu.Lock()
	srv := t.srv
	t.mu.Unlock()
	if srv == nil {
		return 0, fmt.Errorf("tsnet not started")
	}
	if target == "" {
		return 0, fmt.Errorf("target is required")
	}
	t.StopForward()

	ln, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", localPort))
	if err != nil {
		return 0, fmt.Errorf("listen: %w", err)
	}
	stop := make(chan struct{})
	t.mu.Lock()
	t.fwdLn = ln
	t.fwdStop = stop
	t.fwdPort = ln.Addr().(*net.TCPAddr).Port
	t.mu.Unlock()

	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				select {
				case <-stop:
					return
				default:
					return
				}
			}
			go t.pipe(srv, conn, target, stop)
		}
	}()
	return t.fwdPort, nil
}

func (t *TSNet) pipe(srv *tsnet.Server, local net.Conn, target string, stop chan struct{}) {
	defer local.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	remote, err := srv.Dial(ctx, "tcp", target)
	cancel()
	if err != nil {
		return
	}
	defer remote.Close()

	done := make(chan struct{}, 2)
	go func() { io.Copy(remote, local); done <- struct{}{} }()
	go func() { io.Copy(local, remote); done <- struct{}{} }()
	select {
	case <-done:
	case <-stop:
	}
}

// StopForward 停止本地转发监听。
func (t *TSNet) StopForward() {
	t.mu.Lock()
	ln := t.fwdLn
	stop := t.fwdStop
	t.fwdLn = nil
	t.fwdStop = nil
	t.fwdPort = 0
	t.mu.Unlock()
	if stop != nil {
		close(stop)
	}
	if ln != nil {
		ln.Close()
	}
}
