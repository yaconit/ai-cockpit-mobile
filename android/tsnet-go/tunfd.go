package tsnetgo

import (
	"io"
	"os"

	wgTun "github.com/tailscale/wireguard-go/tun"
)

// fdTun 把 VpnService.establish() 返回的、已配好的 tun fd 直接包成 tsnet.Server.Tun
// 期望的 tun.Device（fork 新版 slab/ReadPacket 模型）：Read/Write 直接走该 os.File，
// 不再让 wireguard-go 重新建/配 tun（CreateTUNFromFile 在 Android 上会 reopen/ioctl
// → permission denied）。BatchSize=1，每次一个包。
type fdTun struct {
	f   *os.File
	mtu int
}

func (t *fdTun) File() *os.File { return t.f }

// Read 从 f 读一个包放进 slab。包起点 = ReadPacketSpacing（slab 前 64 字节调用方预留）。
// 调用方保证 slab 至少 2*ReadPacketSpacing + BatchSize*mtu 字节。
func (t *fdTun) Read(slab []byte, packets []wgTun.ReadPacket) (int, error) {
	n, err := t.f.Read(slab[wgTun.ReadPacketSpacing:])
	if n == 0 {
		if err == io.EOF {
			return 0, io.EOF
		}
		return 0, err
	}
	packets[0] = wgTun.ReadPacket{Offset: wgTun.ReadPacketSpacing, Size: n}
	return 1, nil
}

func (t *fdTun) Write(bufs [][]byte, offset int) (int, error) {
	for i, buf := range bufs {
		if _, err := t.f.Write(buf[offset:]); err != nil {
			return i, err
		}
	}
	return len(bufs), nil
}

func (t *fdTun) MTU() (int, error)     { return t.mtu, nil }
func (t *fdTun) Name() (string, error) { return "tun0", nil }
func (t *fdTun) Events() <-chan wgTun.Event { return nil }
func (t *fdTun) Close() error          { return t.f.Close() }
func (t *fdTun) BatchSize() int        { return 1 }

// 编译期：fdTun 必须满足 tsnet 期望的 tun.Device。签名不符此处即报错。
var _ wgTun.Device = (*fdTun)(nil)
