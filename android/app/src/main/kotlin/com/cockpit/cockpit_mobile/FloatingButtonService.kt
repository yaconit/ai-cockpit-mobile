package com.cockpit.cockpit_mobile

import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.graphics.PixelFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.IBinder
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.WindowManager
import android.widget.TextView
import kotlin.math.abs

class FloatingButtonService : Service() {

    private lateinit var wm: WindowManager
    private var ball: BallView? = null
    private var lp: WindowManager.LayoutParams? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        wm = getSystemService(WINDOW_SERVICE) as WindowManager
        showBall()
    }

    fun setPhase(phase: String) {
        val b = ball ?: return
        val icon = when (phase) {
            "listening" -> "👂"
            "speaking" -> "🗣️"
            "thinking" -> "🤔"
            "offline" -> "😿"
            "connecting" -> "⏳"
            else -> "😺"
        }
        mainHandler.post { try { b.text = icon } catch (_: Exception) {} }
    }

    private fun dp(v: Float): Int =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics).toInt()

    private fun screenW(): Int = resources.displayMetrics.widthPixels

    private fun showBall() {
        if (ball != null) return
        val size = dp(56f)
        val tv = BallView(this)
        tv.text = "😺"
        tv.textSize = 26f
        tv.gravity = Gravity.CENTER
        val bg = android.graphics.drawable.GradientDrawable()
        bg.shape = android.graphics.drawable.GradientDrawable.OVAL
        bg.setColor(Color.parseColor("#E62563EB"))
        tv.background = bg
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else
            @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE
        val params = WindowManager.LayoutParams(
            size, size, type,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT,
        )
        params.gravity = Gravity.TOP or Gravity.START
        params.x = screenW() - size - dp(8f)
        params.y = dp(120f)
        lp = params
        try {
            wm.addView(tv, params)
            ball = tv
        } catch (_: Exception) {
            ball = null
        }
    }

    private inner class BallView(context: Context) : TextView(context) {
        private var downX = 0f
        private var downY = 0f
        private var downTime = 0L
        private var startParamX = 0
        private var startParamY = 0
        private var dragging = false
        private var collapsed = false

        init {
            setOnTouchListener { _, e -> onTouch(e) }
        }

        private fun onTouch(e: MotionEvent): Boolean {
            val p = lp ?: return false
            when (e.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX
                    downY = e.rawY
                    downTime = System.currentTimeMillis()
                    startParamX = p.x
                    startParamY = p.y
                    dragging = false
                    return true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = e.rawX - downX
                    val dy = e.rawY - downY
                    if (!dragging && (abs(dx) > dp(8f) || abs(dy) > dp(8f))) dragging = true
                    if (dragging) {
                        p.x = startParamX + dx.toInt()
                        p.y = startParamY + dy.toInt()
                        try { wm.updateViewLayout(this, p) } catch (_: Exception) {}
                    }
                    return true
                }
                MotionEvent.ACTION_UP -> {
                    if (dragging) snapToEdge()
                    else if (System.currentTimeMillis() - downTime < 400) onTap()
                    else launchApp()
                    return true
                }
            }
            return false
        }

        private fun onTap() {
            val p = lp ?: return
            if (collapsed) {
                p.x = screenW() - width - dp(8f)
                alpha = 1f
                collapsed = false
                try { wm.updateViewLayout(this, p) } catch (_: Exception) {}
                return
            }
            try { tapListener?.invoke() } catch (_: Exception) {}
        }

        private fun launchApp() {
            val i = Intent(this@FloatingButtonService, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)
            try { startActivity(i) } catch (_: Exception) {}
        }

        private fun snapToEdge() {
            val p = lp ?: return
            val size = width
            val cx = p.x + size / 2
            val peek = dp(7f)
            if (cx < screenW() / 2) {
                p.x = -(size - peek)
            } else {
                p.x = screenW() - peek
            }
            collapsed = true
            alpha = 0.45f
            try { wm.updateViewLayout(this, p) } catch (_: Exception) {}
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        ball?.let { try { wm.removeView(it) } catch (_: Exception) {} }
        ball = null
        if (instance === this) instance = null
    }

    companion object {
        var instance: FloatingButtonService? = null
        var tapListener: (() -> Unit)? = null
        private val mainHandler = Handler(Looper.getMainLooper())
    }
}
