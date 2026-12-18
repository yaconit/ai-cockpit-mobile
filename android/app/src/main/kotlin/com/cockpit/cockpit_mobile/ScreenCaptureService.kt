package com.cockpit.cockpit_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import java.io.File
import java.io.FileOutputStream

// 投屏截屏（MediaProjection）：抓当前屏幕一帧存 JPEG。区别于被 MIUI 拦的无障碍 takeScreenshot。
// 首次需用户在系统「立即开始录屏」框授权（createScreenCaptureIntent），授权后 projection 缓存复用。
// Android 14+ 要求 projection 由前台服务（type=mediaProjection）承载。
class ScreenCaptureService : Service() {

    companion object {
        @Volatile
        var instance: ScreenCaptureService? = null
        fun ready(): Boolean = instance?.projection != null
    }

    private var projection: MediaProjection? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        startForegroundCompat()
    }

    private fun startForegroundCompat() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val ch = NotificationChannel("cap", "投屏截屏", NotificationManager.IMPORTANCE_LOW)
            nm.createNotificationChannel(ch)
        }
        val n: Notification = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            Notification.Builder(this, "cap").setContentTitle("投屏截屏").build()
        else
            @Suppress("DEPRECATION") Notification.Builder(this).build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(2, n, android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(2, n)
        }
    }

    fun startWithResult(resultCode: Int, data: Intent?) {
        if (data == null) return
        try {
            val mpm = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
            projection = mpm.getMediaProjection(resultCode, data)
        } catch (_: Exception) {
            projection = null
        }
    }

    // 抓一帧存 cache JPEG，返回绝对路径；失败 null。
    fun capture(): String? {
        val p = projection ?: return null
        val dm = resources.displayMetrics
        val w = dm.widthPixels
        val h = dm.heightPixels
        var reader: ImageReader? = null
        var display: VirtualDisplay? = null
        try {
            reader = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 2)
            display = p.createVirtualDisplay(
                "cap", w, h, dm.densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR,
                reader.surface, null, mainHandler,
            )
            var image = reader.acquireLatestImage()
            var tries = 0
            while (image == null && tries < 10) {
                Thread.sleep(50)
                image = reader.acquireLatestImage()
                tries++
            }
            if (image == null) return null
            val planes = image.planes
            val buffer = planes[0].buffer
            val pixelStride = planes[0].pixelStride
            val rowStride = planes[0].rowStride
            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val rowBuf = ByteArray(rowStride)
            for (y in 0 until h) {
                buffer.position(y * rowStride)
                buffer.get(rowBuf, 0, rowStride)
                // RGBA -> ARGB：逐像素重排
                var src = 0
                for (x in 0 until w) {
                    val r = rowBuf[src].toInt() and 0xFF
                    val g = rowBuf[src + 1].toInt() and 0xFF
                    val b = rowBuf[src + 2].toInt() and 0xFF
                    val a = rowBuf[src + 3].toInt() and 0xFF
                    bmp.setPixel(x, y, (a shl 24) or (r shl 16) or (g shl 8) or b)
                    src += pixelStride
                }
            }
            image.close()
            val out = File(cacheDir, "cap_${System.currentTimeMillis()}.jpg")
            FileOutputStream(out).use { bmp.compress(Bitmap.CompressFormat.JPEG, 85, it) }
            return out.absolutePath
        } catch (_: Exception) {
            return null
        } finally {
            try { display?.release() } catch (_: Exception) {}
            try { reader?.close() } catch (_: Exception) {}
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        try { projection?.stop() } catch (_: Exception) {}
        projection = null
        if (instance === this) instance = null
    }
}
