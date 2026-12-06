package com.cockpit.cockpit_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

// 设为默认短信 App 的硬性要求：必须有一个处理 SMS_DELIVER 的 receiver（系统投递短信给默认 App）。
// 本 App 不接管短信展示，收到即忽略（验证码提取仍由 SmsReceiver 走 SMS_RECEIVED 广播）。
class SmsDeliverReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // no-op：仅为满足「默认短信 App」声明要求。
    }
}
