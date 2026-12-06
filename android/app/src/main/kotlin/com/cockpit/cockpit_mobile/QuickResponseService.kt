package com.cockpit.cockpit_mobile

import android.app.Service
import android.content.Intent
import android.os.IBinder
import android.telephony.SmsManager
import android.util.Log

// 设为默认短信 App 的硬性要求：必须有一个处理 SENDTO(sms/smsto/mms) 的 headless service。
// 本 App 成为默认短信 App 后，系统发短信走这里 = 无 UI 静默发送（不弹确认框）。
class QuickResponseService : Service() {

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            val number = intent?.data?.schemeSpecificPart ?: ""
            val body = intent?.getStringExtra("sms_body") ?: ""
            if (number.isNotEmpty()) {
                val mgr = SmsManager.getDefault()
                val parts = mgr.divideMessage(body)
                if (parts.size <= 1) {
                    mgr.sendTextMessage(number, null, body, null, null)
                } else {
                    mgr.sendMultipartTextMessage(number, null, parts, null, null)
                }
                Log.i(TAG, "quick send ok number=$number")
            }
        } catch (e: Exception) {
            Log.e(TAG, "quick send failed: ${e.message}", e)
        }
        stopSelf()
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        private const val TAG = "CockpitSms"
    }
}
