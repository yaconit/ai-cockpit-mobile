package com.cockpit.cockpit_mobile

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import java.util.concurrent.ConcurrentLinkedDeque

// 通知监听：读所有 App（含微信）发出的系统通知，不受微信屏蔽读屏限制。
// 需主公在「设置→通知管理→通知使用权」授权本 App。实例经 companion 暴露给 MethodChannel。
class CockpitNotificationListener : NotificationListenerService() {

    companion object {
        @Volatile
        var instance: CockpitNotificationListener? = null

        fun enabled(): Boolean = instance != null
    }

    // 保留最近 N 条活跃通知快照（onNotificationPosted 时抓，remove 时不清，按 key 去重更新）。
    private data class Snap(
        val key: String,
        val pkg: String,
        val title: String,
        val text: String,
        val postTime: Long,
    )

    private val snaps = ConcurrentLinkedDeque<Snap>()

    override fun onListenerConnected() {
        super.onListenerConnected()
        instance = this
        try {
            activeNotifications?.forEach { capture(it) }
        } catch (_: Exception) {}
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        if (instance === this) instance = null
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        sbn ?: return
        capture(sbn)
    }

    private fun capture(sbn: StatusBarNotification) {
        val extras = sbn.notification?.extras
        val title = extras?.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
        val text = extras?.getCharSequence(Notification.EXTRA_TEXT)?.toString()
            ?: extras?.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString() ?: ""
        val snap = Snap(sbn.key, sbn.packageName, title, text, sbn.postTime)
        snaps.removeIf { it.key == snap.key }
        snaps.addLast(snap)
        while (snaps.size > 200) snaps.pollFirst()
    }

    // 返回 [{pkg,title,text,time}]，按时间倒序，可按包名过滤。
    fun list(pkgFilter: String?, limit: Int): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        val it = snaps.descendingIterator()
        var n = 0
        while (it.hasNext() && n < limit) {
            val s = it.next()
            if (pkgFilter != null && pkgFilter.isNotEmpty() && !s.pkg.contains(pkgFilter)) continue
            out.add(mapOf(
                "pkg" to s.pkg,
                "title" to s.title,
                "text" to s.text,
                "time" to s.postTime,
            ))
            n++
        }
        return out
    }
}
