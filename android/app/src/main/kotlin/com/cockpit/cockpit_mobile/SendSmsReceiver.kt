package com.cockpit.cockpit_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.telephony.SmsManager

// 外部触发发短信：adb am broadcast -a com.cockpit.cockpit_mobile.SEND_SMS --es number X --es body Y
// 用设置页选中的 SIM 卡（sp ckmob_sim_sub_id）静默发出。
class SendSmsReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION) return
        val number = intent.getStringExtra("number") ?: return
        val body = intent.getStringExtra("body") ?: ""
        if (number.isEmpty()) return
        val sp = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val subId = sp.getInt("flutter.ckmob_sim_sub_id", -1)
        try {
            val mgr = if (subId >= 0) SmsManager.getSmsManagerForSubscriptionId(subId) else SmsManager.getDefault()
            val parts = mgr.divideMessage(body)
            if (parts.size <= 1) {
                mgr.sendTextMessage(number, null, body, null, null)
            } else {
                mgr.sendMultipartTextMessage(number, null, parts, null, null)
            }
        } catch (_: Exception) {}
    }

    companion object {
        const val ACTION = "com.cockpit.cockpit_mobile.SEND_SMS"
    }
}
