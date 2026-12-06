package com.cockpit.cockpit_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.Log

// tsnet 在本 VpnService 进程内启动（E 变体 + androidbin 绕过 netlink）。
//
// establish() 成功后本进程进入 VPN 上下文，tsnet 用 fdTun 直接读写这个已配好的 tun fd。
// 登录握手（profile 迁移 → register/auth）需要进程存活；MIUI 等会回收无前台服务的
// started-service，故 establish 成功后立刻 startForeground 把 :vpn 进程钉成前台服务。
class CockpitVpnService : VpnService() {

    private val bridge = TsnetBridge()
    private var tunFd: ParcelFileDescriptor? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            bridge.stop()
            stopSelf()
            return START_NOT_STICKY
        }
        val loginServer = intent?.getStringExtra(EXTRA_LOGIN_SERVER) ?: ""
        val authKey = intent?.getStringExtra(EXTRA_AUTH_KEY) ?: ""
        val hostname = intent?.getStringExtra(EXTRA_HOSTNAME) ?: "cockpit-mobile"
        val target = intent?.getStringExtra(EXTRA_TARGET) ?: ""
        val localPort = intent?.getIntExtra(EXTRA_LOCAL_PORT, 0) ?: 0
        val ownerId = intent?.getStringExtra(EXTRA_OWNER_ID) ?: ""
        // R21：tsnet state 按 owner 分目录，不得共用（登录 B 会覆写 A 的 node 密钥）。
        val stateDir = if (ownerId.isNotEmpty()) filesDir.path + "/tsnet/" + ownerId else filesDir.path + "/tsnet"
        try {
            val builder = Builder()
                .setSession("AI Cockpit")
                .addAddress(TUN_ADDR, TUN_PREFIX)
                .addRoute(TAILNET_V4, TAILNET_V4_PREFIX)
                .addRoute(TAILNET_V6, TAILNET_V6_PREFIX)
            val fd = builder.establish()
            if (fd == null) {
                return START_NOT_STICKY
            }
            tunFd = fd
            // establish 成功后、起 tsnet 前，尽早钉前台，避免登录握手期间被回收。
            startForeground(NOTIF_ID, buildNotification())
            bridge.attach(applicationContext)
            Thread {
                try {
                    bridge.start(loginServer, authKey, stateDir, hostname, fd.fd)
                    // up OK 后在 :vpn 进程起本地回环转发器（loopback 全设备共享，
                    // 主进程连 127.0.0.1:<localPort> 即经 ts.Dial 达 tailnet 网关）。
                    if (target.isNotEmpty()) {
                        val port = bridge.startForward(target, localPort)
                        Log.i("tsnetgo", "forward listening 127.0.0.1:$port -> $target")
                    }
                } catch (e: Exception) {
                    // Go 侧 start 内部已打 up FAILED 日志
                }
            }.start()
        } catch (e: Exception) {
            return START_NOT_STICKY
        }
        return START_STICKY
    }

    override fun onDestroy() {
        bridge.stop()
        @Suppress("DEPRECATION")
        stopForeground(true)
        super.onDestroy()
    }

    private fun buildNotification(): Notification {
        ensureChannel()
        val pi = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE
        )
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
                .setContentTitle("AI驾驶舱")
                .setContentText("驾驶舱安全连接已开启")
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentIntent(pi)
                .setOngoing(true)
                .build()
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
                .setContentTitle("AI驾驶舱")
                .setContentText("驾驶舱安全连接已开启")
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentIntent(pi)
                .setOngoing(true)
                .build()
        }
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val ch = NotificationChannel(CHANNEL_ID, "驾驶舱连接", NotificationManager.IMPORTANCE_LOW)
        ch.setShowBadge(false)
        nm.createNotificationChannel(ch)
    }

    companion object {
        const val ACTION_STOP = "com.cockpit.cockpit_mobile.ACTION_STOP"
        const val EXTRA_LOGIN_SERVER = "login_server"
        const val EXTRA_AUTH_KEY = "auth_key"
        const val EXTRA_HOSTNAME = "hostname"
        const val EXTRA_TARGET = "target"
        const val EXTRA_LOCAL_PORT = "local_port"
        const val EXTRA_OWNER_ID = "owner_id"

        private const val CHANNEL_ID = "cockpit_vpn"
        private const val NOTIF_ID = 0x5c02

        private const val TUN_ADDR = "100.64.10.10"
        private const val TUN_PREFIX = 32
        private const val TAILNET_V4 = "100.64.0.0"
        private const val TAILNET_V4_PREFIX = 10
        private const val TAILNET_V6 = "fd7a::"
        private const val TAILNET_V6_PREFIX = 48
    }
}
