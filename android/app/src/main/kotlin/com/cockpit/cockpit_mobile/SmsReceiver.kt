package com.cockpit.cockpit_mobile

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.app.Notification
import android.provider.Telephony

// 收到短信时提取验证码并发系统通知提醒主公手动填。静态注册，App 后台/未运行也能收。
class SmsReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        val msgs = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
        val body = msgs.joinToString("") { it.messageBody ?: "" }
        val sender = msgs.firstOrNull()?.originatingAddress ?: ""
        val code = extractCode(body) ?: return
        notifyCode(context, sender, code, body)
    }

    // 验证码提取：短信含验证码类关键词时，取其中 4-8 位连续数字。
    private fun extractCode(body: String): String? {
        val kw = Regex("验证码|校验码|校验码|动态密码|短信密码|code|Code|CODE|OTP|otp|passcode|verification")
        if (!kw.containsMatchIn(body)) return null
        val codes = Regex("\\d{4,8}").findAll(body).map { it.value }.toList()
        return codes.maxByOrNull { it.length }
    }

    private fun notifyCode(context: Context, sender: String, code: String, body: String) {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val chId = "cockpit_otp"
        nm.createNotificationChannel(
            NotificationChannel(chId, "验证码提醒", NotificationManager.IMPORTANCE_HIGH)
        )
        val tap = PendingIntent.getActivity(
            context, 0,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val title = if (sender.isNotEmpty()) "验证码（来自 $sender）" else "验证码"
        val n = Notification.Builder(context, chId)
            .setSmallIcon(context.applicationInfo.icon)
            .setContentTitle(title)
            .setContentText("$code（点击复制后填入）")
            .setStyle(Notification.BigTextStyle().bigText("$code\n$body"))
            .setAutoCancel(true)
            .setContentIntent(tap)
            .build()
        nm.notify(System.currentTimeMillis().toInt(), n)
    }
}
