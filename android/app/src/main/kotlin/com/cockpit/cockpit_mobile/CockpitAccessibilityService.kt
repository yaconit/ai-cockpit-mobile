package com.cockpit.cockpit_mobile

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.view.Display
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

// 手机操控无障碍服务：读屏 dump + 注入点击/滑动 + 输入文本 + 返回/主页/最近键 + 启动 App。
// 实例经 companion 暴露给 MainActivity 的 MethodChannel（AccessibilityService 是独立组件，
// 不能被 Activity 直接 new，只能在 onServiceConnected 时自存静态引用）。
class CockpitAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: CockpitAccessibilityService? = null

        fun enabled(): Boolean = instance != null
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {}

    override fun onInterrupt() {}

    override fun onUnbind(intent: Intent?): Boolean {
        instance = null
        return super.onUnbind(intent)
    }

    // 读当前窗口可见节点：text + contentDescription + bounds + clickable，限 maxNodes 防超大。
    fun dump(maxNodes: Int): List<Map<String, Any>> {
        val root = rootInActiveWindow ?: return emptyList()
        val out = ArrayList<Map<String, Any>>()
        walk(root, out, maxNodes)
        return out
    }

    private fun walk(node: AccessibilityNodeInfo?, out: MutableList<Map<String, Any>>, max: Int) {
        if (node == null || out.size >= max) return
        val text = node.text?.toString() ?: ""
        val desc = node.contentDescription?.toString() ?: ""
        if (text.isNotEmpty() || desc.isNotEmpty() || node.isClickable) {
            val b = Rect()
            node.getBoundsInScreen(b)
            val cx = (b.left + b.right) / 2
            val cy = (b.top + b.bottom) / 2
            out.add(
                mapOf(
                    "text" to text,
                    "desc" to desc,
                    "cx" to cx,
                    "cy" to cy,
                    "clickable" to node.isClickable,
                )
            )
        }
        for (i in 0 until node.childCount) {
            walk(node.getChild(i), out, max)
        }
    }

    // 注入点击（dispatchGesture，API 24+）。
    fun tap(x: Int, y: Int): Boolean {
        val path = Path().apply { moveTo(x.toFloat(), y.toFloat()) }
        val stroke = GestureDescription.StrokeDescription(path, 0, 80)
        return dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
    }

    // 注入滑动：从 (x1,y1) 到 (x2,y2)，durationMs。
    fun swipe(x1: Int, y1: Int, x2: Int, y2: Int, durationMs: Long): Boolean {
        val path = Path().apply {
            moveTo(x1.toFloat(), y1.toFloat())
            lineTo(x2.toFloat(), y2.toFloat())
        }
        val stroke = GestureDescription.StrokeDescription(path, 0, durationMs.coerceAtLeast(1))
        return dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
    }

    // 输入文本到当前聚焦节点（ACTION_SET_TEXT）。无聚焦可编辑节点返回 false。
    fun inputText(text: String): Boolean {
        val root = rootInActiveWindow ?: return false
        val focus = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT) ?: return false
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        }
        return focus.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    fun pressBack(): Boolean = performGlobalAction(GLOBAL_ACTION_BACK)

    fun pressHome(): Boolean = performGlobalAction(GLOBAL_ACTION_HOME)

    fun pressRecents(): Boolean = performGlobalAction(GLOBAL_ACTION_RECENTS)

    // 按包名启动 App。
    fun launchApp(pkg: String): Boolean {
        val intent = packageManager.getLaunchIntentForPackage(pkg) ?: return false
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(intent)
        return true
    }

    // 截全屏（无障碍 takeScreenshot，API 30+，无需投屏授权）。存 cache JPEG，返回绝对路径；失败返回 null。
    // callback 必须用非主线程 executor：screenshot() 在主线程被 MethodChannel 调用并 latch.await，
    // 若 callback 排主线程则永远等不到回调（自等）→ 必超时返回 null。
    private val shotExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()

    fun screenshot(): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        val latch = CountDownLatch(1)
        val bmpRef = AtomicReference<Bitmap?>(null)
        try {
            takeScreenshot(Display.DEFAULT_DISPLAY, shotExecutor, object : TakeScreenshotCallback {
                override fun onSuccess(screenshot: ScreenshotResult) {
                    try {
                        val hw = Bitmap.wrapHardwareBuffer(screenshot.hardwareBuffer, screenshot.colorSpace)
                        bmpRef.set(hw?.copy(Bitmap.Config.ARGB_8888, false))
                    } catch (_: Exception) {}
                    latch.countDown()
                }
                override fun onFailure(errorCode: Int) {
                    latch.countDown()
                }
            })
        } catch (_: Exception) {
            return null
        }
        if (!latch.await(3, TimeUnit.SECONDS)) return null
        val bmp = bmpRef.get() ?: return null
        val out = File(cacheDir, "screenshot_${System.currentTimeMillis()}.jpg")
        return try {
            FileOutputStream(out).use { bmp.compress(Bitmap.CompressFormat.JPEG, 85, it) }
            out.absolutePath
        } catch (_: Exception) {
            null
        }
    }
}
