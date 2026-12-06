package com.cockpit.cockpit_mobile

import tsnetgo.TSNet

// 持有 tsnet 实例 + 管 tsnet 生命周期。
//
// 设计口径：tsnet 是 netstack 用户态协议栈，不创建系统 tun，因此本桥接
// 不注册系统 VpnService / 不申请 BIND_VPN_SERVICE —— 那只会白占设备唯一
// VPN 通道且与用户其它 VPN 冲突，对 tsnet 可达性没有任何帮助。
// 到 tailnet 的可达性由 startForward 的本地回环 TCP 转发器提供给 Dart。
//
// AAR 由 gomobile bind 生成，导出类全名为 tsnetgo.TSNet（gomobile 用 Go
// package 名作 Java 包名，非 go.mod module 路径），方法名首字母小写。
class TsnetBridge {

    private var tsnet: TSNet? = null

    @Volatile
    var starting: Boolean = false
        private set

    fun attach(ctx: android.content.Context) {
        appContext = ctx.applicationContext
    }

    private var appContext: android.content.Context? = null
    fun context(): android.content.Context =
        appContext ?: throw IllegalStateException("bridge not attached to context")

    // 登录 Headscale。loginServer/authKey/storeDir 全部由调用方运行时注入。
    // tunFd>0 时注入 VpnService 建立的 tun fd，绕过 Android 普通进程无 tun/netlink 权限。
    @Throws(Exception::class)
    fun start(loginServer: String, authKey: String, storeDir: String, hostname: String, tunFd: Int) {
        val svc = tsnet ?: TSNet().also { tsnet = it }
        starting = true
        try {
            svc.start(loginServer, authKey, storeDir, hostname, tunFd.toLong())
        } catch (e: Exception) {
            starting = false
            throw e
        }
        starting = false
    }

    fun stop() {
        tsnet?.stop()
        tsnet = null
        starting = false
    }

    fun isUp(): Boolean = tsnet?.isUp() ?: false

    fun backendState(): String = tsnet?.backendState() ?: ""

    // Go 侧 tailnetIPs() 返回空格分隔字符串（gomobile 不导出返回 slice 的方法）。
    fun tailnetIPs(): List<String> {
        val s = tsnet?.tailnetIPs() ?: return emptyList()
        return s.split(' ').filter { it.isNotEmpty() }
    }

    // 起本地回环 TCP 转发器，把 127.0.0.1:<auto> 转到 tailnet 上的 target。
    // 返回实际本地端口（Dart 把网关 host=127.0.0.1、port=<返回值> 即可直连 tailnet 网关）。
    @Throws(Exception::class)
    fun startForward(target: String, localPort: Int): Int {
        val svc = tsnet ?: throw IllegalStateException("tsnet not started")
        return svc.startForward(target, localPort.toLong()).toInt()
    }

    fun stopForward() {
        tsnet?.stopForward()
    }
}
