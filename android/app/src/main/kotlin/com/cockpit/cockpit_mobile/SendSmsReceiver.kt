package com.cockpit.cockpit_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.telephony.SmsManager
import android.util.Log

// 外部触发发短信：adb am broadcast -a com.cockpit.cockpit_mobile.SEND_SMS --es number X --es body Y
// 用设置页选中的 SIM 卡（sp ckmob_sim_sub_id）静默发出。
class SendSmsReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION) return
        val number = intent.getStringExtra("number") ?: return
        val body = intent.getStringExtra("body") ?: ""
        if (number.isEmpty()) return
        Log.i(TAG, "onReceive number=$number")
        try {
            val sp = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val raw = sp.all["flutter.ckmob_sim_sub_id"]
            val subId = (raw as? Number)?.toInt() ?: -1
            Log.i(TAG, "subId=$subId raw=$raw")
            val mgr = if (subId >= 0) SmsManager.getSmsManagerForSubscriptionId(subId) else SmsManager.getDefault()
            val parts = mgr.divideMessage(body)
            if (parts.size <= 1) {
                mgr.sendTextMessage(number, null, body, null, null)
            } else {
                mgr.sendMultipartTextMessage(number, null, parts, null, null)
            }
            Log.i(TAG, "sent ok")
        } catch (e: Exception) {
            Log.e(TAG, "send failed: ${e.message}", e)
        }
    }

    companion object {
        const val ACTION = "com.cockpit.cockpit_mobile.SEND_SMS"
        private const val TAG = "CockpitSms"
    }
}
