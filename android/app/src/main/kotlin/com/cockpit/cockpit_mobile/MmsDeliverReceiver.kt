package com.cockpit.cockpit_mobile

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

// 设为默认短信 App 的硬性要求：必须有一个处理 WAP_PUSH_DELIVER(MMS) 的 receiver。
class MmsDeliverReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // no-op：仅为满足「默认短信 App」声明要求。
    }
}
