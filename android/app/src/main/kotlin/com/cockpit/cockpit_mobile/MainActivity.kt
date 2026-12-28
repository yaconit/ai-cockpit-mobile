package com.cockpit.cockpit_mobile

import android.content.Intent
import android.app.Activity
import android.media.AudioManager
import android.provider.OpenableColumns
import android.net.Uri
import android.net.VpnService
import android.os.Bundle
import android.view.WindowManager
import android.telephony.SmsManager
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import android.telecom.TelecomManager
import android.os.Build
import androidx.annotation.RequiresApi
import java.io.File
import java.io.FileOutputStream
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    // start 调用挂起的 MethodChannel result（授权后才起 service 并 complete）。
    private var pendingStart: MethodChannel.Result? = null
    private var pendingCfg: PendingCfg? = null

    // 通话状态监听：原生 TelephonyCallback 把 IDLE/RINGING/OFFHOOK 推给 Dart。
    private var callSink: EventChannel.EventSink? = null
    private var fabSink: EventChannel.EventSink? = null
    private var telephonyCallback: Any? = null

    // 原生选任意文件（零依赖）：ACTION_OPEN_DOCUMENT 选中后 copy 到 cache 返回真实路径。
    // FlutterActivity 继承 android.app.Activity（非 ComponentActivity），无 registerForActivityResult，
    // 用旧式 startActivityForResult + onActivityResult。
    private var pendingFileResult: MethodChannel.Result? = null
    private var pendingCaptureResult: MethodChannel.Result? = null

    private data class PendingCfg(
        val loginServer: String,
        val authKey: String,
        val hostname: String,
        val target: String,
        val localPort: Int,
        val ownerId: String,
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // App 前台期间屏幕常亮不息屏；退到后台系统自动失效。
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // APP 启动即钉主进程为前台服务（常驻通知），防 MIUI 切后台冻结/杀进程致 ws 断连。
        try {
            startForegroundService(Intent(this, CockpitKeepAliveService::class.java))
        } catch (_: Exception) {}

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val loginServer = call.argument<String>("loginServer") ?: ""
                    val authKey = call.argument<String>("authKey") ?: ""
                    val hostname = call.argument<String>("hostname") ?: "cockpit-mobile"
                    val target = call.argument<String>("target") ?: ""
                    val localPort = call.argument<Int>("localPort") ?: 0
                    val ownerId = call.argument<String>("ownerId") ?: ""
                    pendingStart = result
                    pendingCfg = PendingCfg(loginServer, authKey, hostname, target, localPort, ownerId)
                    ensureVpnThenStart()
                }
                "hasState" -> {
                    val ownerId = call.argument<String>("ownerId") ?: ""
                    result.success(hasTsnetState(ownerId))
                }
                "clearState" -> {
                    val ownerId = call.argument<String>("ownerId") ?: ""
                    clearTsnetState(ownerId)
                    result.success(true)
                }
                "stop" -> {
                    stopVpn()
                    result.success(true)
                }
                // isUp/backendState/tailnetIPs/startForward 现属 :vpn 进程，跨进程查询
                // 在 E 验证阶段未接（先验 Up 能否成功，状态回传下一步再想办法）。
                "isUp" -> result.success(false)
                "backendState" -> result.success("")
                "tailnetIPs" -> result.success(emptyList<String>())
                "startForward" -> result.error("not_ready", "tsnet runs in :vpn process; forward not wired yet", null)
                "stopForward" -> result.success(true)
                "setCallMode" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    setCallAudioMode(on)
                    result.success(true)
                }
                "pickFile" -> {
                    if (pendingFileResult != null) {
                        result.error("busy", "上一次选择未完成", null)
                    } else {
                        pendingFileResult = result
                        try {
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                            }
                            startActivityForResult(intent, REQ_PICK_FILE)
                        } catch (e: Exception) {
                            pendingFileResult = null
                            result.error("pick_failed", e.message, null)
                        }
                    }
                }
                "openWithChooser" -> {
                    val url = call.argument<String>("url") ?: ""
                    if (url.isEmpty()) {
                        result.error("bad_arg", "empty url", null)
                    } else {
                        try {
                            // type 固定 */*：ACTION_VIEW+具体 mime 若只解析出一个 App，MIUI 会跳过
                            // createChooser 直接打开；*/* 列出所有可 VIEW 该 url 的 App，必弹选择器。
                            val intent = Intent(Intent.ACTION_VIEW)
                                .setDataAndType(Uri.parse(url), "*/*")
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(Intent.createChooser(intent, "打开方式"))
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("chooser_failed", e.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SIM_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "listSims" -> result.success(listSims())
                "dialWithSim" -> {
                    val number = call.argument<String>("number") ?: ""
                    val subId = call.argument<Int>("subId") ?: -1
                    if (number.isEmpty()) {
                        result.error("bad_arg", "empty number", null)
                    } else {
                        try {
                            val tm = getSystemService(TelecomManager::class.java)
                            if (tm == null) {
                                result.error("no_telecom", "TelecomManager unavailable", null)
                            } else {
                                val uri = Uri.parse("tel:$number")
                                tm.placeCall(uri, Bundle())
                                result.success(true)
                            }
                        } catch (e: Exception) {
                            result.error("dial_failed", e.message, null)
                        }
                    }
                }
                "smsWithSim" -> {
                    val number = call.argument<String>("number") ?: ""
                    val body = call.argument<String>("body") ?: ""
                    val subId = call.argument<Int>("subId") ?: -1
                    if (number.isEmpty()) {
                        result.error("bad_arg", "empty number", null)
                    } else {
                        try {
                            val mgr = if (subId >= 0) SmsManager.getSmsManagerForSubscriptionId(subId) else SmsManager.getDefault()
                            val parts = mgr.divideMessage(body)
                            if (parts.size <= 1) {
                                mgr.sendTextMessage(number, null, body, null, null)
                            } else {
                                mgr.sendMultipartTextMessage(number, null, parts, null, null)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("sms_failed", e.message, null)
                        }
                    }
                }
                "listSms" -> {
                    val unreadOnly = call.argument<Boolean>("unreadOnly") ?: false
                    val limit = call.argument<Int>("limit") ?: 30
                    result.success(listSms(unreadOnly, limit))
                }
                "listContacts" -> {
                    val limit = call.argument<Int>("limit") ?: 200
                    result.success(listContacts(limit))
                }
                "upsertContact" -> {
                    val id = (call.argument<Any>("contactId") as? Number)?.toLong() ?: -1L
                    val name = call.argument<String>("name") ?: ""
                    val number = call.argument<String>("number") ?: ""
                    if (name.isEmpty() && number.isEmpty()) {
                        result.error("bad_arg", "empty name and number", null)
                    } else {
                        result.success(upsertContact(id, name, number))
                    }
                }
                "deleteContact" -> {
                    val id = (call.argument<Any>("contactId") as? Number)?.toLong() ?: -1L
                    if (id < 0) {
                        result.error("bad_arg", "invalid contactId", null)
                    } else {
                        result.success(deleteContact(id))
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FAB_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> {
                    if (!android.provider.Settings.canDrawOverlays(this)) {
                        try {
                            startActivity(Intent(android.provider.Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:$packageName")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        } catch (_: Exception) {}
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        startService(Intent(this, FloatingButtonService::class.java))
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("fab_failed", e.message, null)
                    }
                }
                "hide" -> {
                    try {
                        stopService(Intent(this, FloatingButtonService::class.java))
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("fab_failed", e.message, null)
                    }
                }
                "setPhase" -> {
                    val phase = call.argument<String>("phase") ?: ""
                    FloatingButtonService.instance?.setPhase(phase)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, CALL_EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    callSink = events
                    registerCallMonitor()
                }

                override fun onCancel(arguments: Any?) {
                    unregisterCallMonitor()
                    callSink = null
                }
            }
        )

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, FAB_EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    fabSink = events
                    FloatingButtonService.tapListener = {
                        runOnUiThread { try { fabSink?.success("tap") } catch (_: Exception) {} }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    FloatingButtonService.tapListener = null
                    fabSink = null
                }
            }
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PHONE_CHANNEL).setMethodCallHandler { call, result ->
            val svc = CockpitAccessibilityService.instance
            if (call.method == "isEnabled") {
                result.success(svc != null)
                return@setMethodCallHandler
            }
            if (svc == null) {
                result.error("a11y_off", "accessibility service not enabled", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "dump" -> result.success(svc.dump(call.argument<Int>("maxNodes") ?: 200))
                "tap" -> result.success(svc.tap(call.argument<Int>("x") ?: -1, call.argument<Int>("y") ?: -1))
                "swipe" -> {
                    val d = (call.argument<Int>("durationMs") ?: 300).toLong()
                    result.success(svc.swipe(
                        call.argument<Int>("x1") ?: 0, call.argument<Int>("y1") ?: 0,
                        call.argument<Int>("x2") ?: 0, call.argument<Int>("y2") ?: 0, d))
                }
                "input" -> result.success(svc.inputText(call.argument<String>("text") ?: ""))
                "back" -> result.success(svc.pressBack())
                "home" -> result.success(svc.pressHome())
                "recents" -> result.success(svc.pressRecents())
                "launchApp" -> result.success(svc.launchApp(call.argument<String>("pkg") ?: ""))
                "screenshot" -> result.success(svc.screenshot())
                "requestCapture" -> {
                    pendingCaptureResult = result
                    try {
                        val mpm = getSystemService(MEDIA_PROJECTION_SERVICE) as android.media.projection.MediaProjectionManager
                        startActivityForResult(mpm.createScreenCaptureIntent(), REQ_CAPTURE)
                    } catch (e: Exception) {
                        pendingCaptureResult = null
                        result.error("cap_failed", e.message, null)
                    }
                }
                "captureReady" -> result.success(ScreenCaptureService.ready())
                "capture" -> {
                    val sc = ScreenCaptureService.instance
                    if (sc == null) result.error("cap_off", "capture service not running", null)
                    else result.success(sc.capture())
                }
                "listNotifications" -> {
                    val nl = CockpitNotificationListener.instance
                    if (nl == null) {
                        result.error("notif_off", "notification listener not enabled", null)
                    } else {
                        result.success(nl.list(call.argument<String>("pkg"), call.argument<Int>("limit") ?: 50))
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    // 读短信库（content://sms）：需 READ_SMS。返回 [{address, body, date, read}]，按时间倒序。
    private fun listSms(unreadOnly: Boolean, limit: Int): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        try {
            val proj = arrayOf("address", "body", "date", "read")
            val sel = if (unreadOnly) "read=0" else null
            contentResolver.query(android.provider.Telephony.Sms.CONTENT_URI, proj, sel, null, "date DESC")?.use { c ->
                var n = 0
                while (c.moveToNext() && n < limit) {
                    out.add(mapOf(
                        "address" to (c.getString(0) ?: ""),
                        "body" to (c.getString(1) ?: ""),
                        "date" to c.getLong(2),
                        "read" to (c.getInt(3) == 1),
                    ))
                    n++
                }
            }
        } catch (_: Exception) {}
        return out
    }

    // 读通讯录：需 READ_CONTACTS。聚合视图(设备本地+同步账户+已导入SIM) + SIM 原始 ADN(content://icc/adn)
    // 合并去重(按 number)。返回 [{name, number}]，按名字排序。
    private fun listContacts(limit: Int): List<Map<String, Any>> {
        val seen = HashSet<String>()
        val out = ArrayList<Map<String, Any>>()
        // 1) 聚合通讯录
        try {
            val proj = arrayOf(
                android.provider.ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
                android.provider.ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                android.provider.ContactsContract.CommonDataKinds.Phone.NUMBER,
            )
            contentResolver.query(
                android.provider.ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                proj, null, null,
                android.provider.ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME + " ASC",
            )?.use { c ->
                while (c.moveToNext() && out.size < limit) {
                    val id = c.getLong(0)
                    val name = c.getString(1) ?: ""
                    val number = c.getString(2) ?: ""
                    val key = number.filter { it.isDigit() }
                    if (key.isNotEmpty() && seen.add(key)) {
                        out.add(mapOf("id" to id, "name" to name, "number" to number))
                    }
                }
            }
        } catch (_: Exception) {}
        // 2) SIM 原始 ADN（未导入设备的 SIM 联系人）
        try {
            contentResolver.query(
                Uri.parse("content://icc/adn"), null, null, null, null,
            )?.use { c ->
                val cols = c.columnNames
                val ni = cols.indexOfFirst { it.equals("name", true) }
                val pi = cols.indexOfFirst { it.equals("number", true) }
                while (c.moveToNext() && out.size < limit) {
                    val name = if (ni >= 0) (c.getString(ni) ?: "") else ""
                    val number = if (pi >= 0) (c.getString(pi) ?: "") else ""
                    val key = number.filter { it.isDigit() }
                    if (key.isNotEmpty() && seen.add(key)) {
                        out.add(mapOf("name" to name, "number" to number))
                    }
                }
            }
        } catch (_: Exception) {}
        return out
    }

    // 新增/修改联系人：需 WRITE_CONTACTS。contactId<0=新增，>=0=改该联系人(改 name + 首个 phone)。
    // 返回 {ok, id}。
    private fun upsertContact(contactId: Long, name: String, number: String): Map<String, Any> {
        try {
            val ops = ArrayList<android.content.ContentProviderOperation>()
            if (contactId < 0) {
                val raw = android.content.ContentProviderOperation.newInsert(
                    android.provider.ContactsContract.RawContacts.CONTENT_URI
                ).withValue(android.provider.ContactsContract.RawContacts.ACCOUNT_TYPE, null)
                    .withValue(android.provider.ContactsContract.RawContacts.ACCOUNT_NAME, null).build()
                ops.add(raw)
                ops.add(
                    android.content.ContentProviderOperation.newInsert(
                        android.provider.ContactsContract.Data.CONTENT_URI
                    ).withValueBackReference(android.provider.ContactsContract.Data.RAW_CONTACT_ID, 0)
                        .withValue(android.provider.ContactsContract.Data.MIMETYPE,
                            android.provider.ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE)
                        .withValue(android.provider.ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, name).build()
                )
                ops.add(
                    android.content.ContentProviderOperation.newInsert(
                        android.provider.ContactsContract.Data.CONTENT_URI
                    ).withValueBackReference(android.provider.ContactsContract.Data.RAW_CONTACT_ID, 0)
                        .withValue(android.provider.ContactsContract.Data.MIMETYPE,
                            android.provider.ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                        .withValue(android.provider.ContactsContract.CommonDataKinds.Phone.NUMBER, number)
                        .withValue(android.provider.ContactsContract.CommonDataKinds.Phone.TYPE,
                            android.provider.ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE).build()
                )
                val res = contentResolver.applyBatch(android.provider.ContactsContract.AUTHORITY, ops)
                val id = res[0].uri?.lastPathSegment?.toLongOrNull() ?: -1L
                return mapOf("ok" to true, "id" to id)
            } else {
                // 改 name：更新 StructuredName 行
                contentResolver.update(
                    android.provider.ContactsContract.Data.CONTENT_URI,
                    android.content.ContentValues().apply {
                        put(android.provider.ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME, name)
                    },
                    "${android.provider.ContactsContract.Data.CONTACT_ID} = ? AND ${android.provider.ContactsContract.Data.MIMETYPE} = ?",
                    arrayOf(contactId.toString(), android.provider.ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE),
                )
                // 改首个 phone：先查该联系人第一个 phone 的 _id 再更新
                var phoneRowId: Long? = null
                contentResolver.query(
                    android.provider.ContactsContract.Data.CONTENT_URI,
                    arrayOf(android.provider.ContactsContract.Data._ID),
                    "${android.provider.ContactsContract.Data.CONTACT_ID} = ? AND ${android.provider.ContactsContract.Data.MIMETYPE} = ?",
                    arrayOf(contactId.toString(), android.provider.ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE),
                    null,
                )?.use { c -> if (c.moveToFirst()) phoneRowId = c.getLong(0) }
                if (phoneRowId != null) {
                    contentResolver.update(
                        android.provider.ContactsContract.Data.CONTENT_URI,
                        android.content.ContentValues().apply {
                            put(android.provider.ContactsContract.CommonDataKinds.Phone.NUMBER, number)
                        },
                        "${android.provider.ContactsContract.Data._ID} = ?",
                        arrayOf(phoneRowId.toString()),
                    )
                } else {
                    // 无 phone 行则新增一条
                    val ops = ArrayList<android.content.ContentProviderOperation>()
                    ops.add(
                        android.content.ContentProviderOperation.newInsert(
                            android.provider.ContactsContract.Data.CONTENT_URI
                        ).withValue(android.provider.ContactsContract.Data.RAW_CONTACT_ID, rawIdOf(contactId))
                            .withValue(android.provider.ContactsContract.Data.MIMETYPE,
                                android.provider.ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE)
                            .withValue(android.provider.ContactsContract.CommonDataKinds.Phone.NUMBER, number)
                            .withValue(android.provider.ContactsContract.CommonDataKinds.Phone.TYPE,
                                android.provider.ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE).build()
                    )
                    contentResolver.applyBatch(android.provider.ContactsContract.AUTHORITY, ops)
                }
                return mapOf("ok" to true, "id" to contactId)
            }
        } catch (e: Exception) {
            return mapOf("ok" to false, "error" to (e.message ?: "upsert_failed"))
        }
    }

    private fun rawIdOf(contactId: Long): Long {
        var rawId = -1L
        contentResolver.query(
            android.provider.ContactsContract.RawContacts.CONTENT_URI,
            arrayOf(android.provider.ContactsContract.RawContacts._ID),
            "${android.provider.ContactsContract.RawContacts.CONTACT_ID} = ?",
            arrayOf(contactId.toString()), null,
        )?.use { c -> if (c.moveToFirst()) rawId = c.getLong(0) }
        return rawId
    }

    // 删除联系人：需 WRITE_CONTACTS。按 contactId 删。
    private fun deleteContact(contactId: Long): Map<String, Any> {
        return try {
            val n = contentResolver.delete(
                android.provider.ContactsContract.Contacts.CONTENT_URI,
                "${android.provider.ContactsContract.Contacts._ID} = ?",
                arrayOf(contactId.toString()),
            )
            mapOf("ok" to (n > 0), "deleted" to n)
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to (e.message ?: "delete_failed"))
        }
    }

    // 本机 SIM 卡列表（双卡选哪张）：返回 [{id, label}]。需 READ_PHONE_STATE。
    private fun listSims(): List<Map<String, Any>> {
        val out = ArrayList<Map<String, Any>>()
        try {
            val sm = getSystemService(SubscriptionManager::class.java) ?: return out
            val infos: List<SubscriptionInfo>? = sm.activeSubscriptionInfoList
            infos?.forEach { info ->
                val name = info.displayName?.toString()?.takeIf { it.isNotEmpty() }
                    ?: "卡 ${info.simSlotIndex + 1}"
                out.add(mapOf("id" to info.subscriptionId, "label" to name))
            }
        } catch (_: Exception) {}
        return out
    }

    // 授权流程：需要 VPN 权限则弹授权，否则直接起 service。
    private fun ensureVpnThenStart() {
        val intent = VpnService.prepare(this)
        if (intent != null) {
            try {
                startActivityForResult(intent, VPN_REQ)
            } catch (e: Exception) {
                failStart("vpn_prepare", e.message)
            }
        } else {
            startVpnService()
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == VPN_REQ) { startVpnService(); return }
        if (requestCode == REQ_CAPTURE) {
            val r = pendingCaptureResult
            pendingCaptureResult = null
            if (resultCode == Activity.RESULT_OK && data != null) {
                try {
                    startService(Intent(this, ScreenCaptureService::class.java))
                    // service 起来后注入授权 result。稍等 onCreate 完成。
                    android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                        ScreenCaptureService.instance?.startWithResult(resultCode, data)
                        r?.success(true)
                    }, 300)
                } catch (e: Exception) {
                    r?.error("cap_start", e.message, null)
                }
            } else {
                r?.error("cap_denied", "user denied screen capture", null)
            }
            return
        }
        if (requestCode == REQ_PICK_FILE) {
            val r = pendingFileResult
            pendingFileResult = null
            val uri = data?.data
            if (resultCode != Activity.RESULT_OK || uri == null) {
                r?.success(null)
            } else {
                try {
                    r?.success(copyPickedUriToCache(uri))
                } catch (e: Exception) {
                    r?.error("copy_failed", e.message, null)
                }
            }
        }
    }

    // 起 CockpitVpnService（:vpn 进程），配置经 extras 注入；tsnet 在该进程内启动。
    private fun startVpnService() {
        val cfg = pendingCfg
        val res = pendingStart
        pendingStart = null
        pendingCfg = null
        if (cfg == null) { return }
        try {
            val i = Intent(this, CockpitVpnService::class.java)
                .putExtra(CockpitVpnService.EXTRA_LOGIN_SERVER, cfg.loginServer)
                .putExtra(CockpitVpnService.EXTRA_AUTH_KEY, cfg.authKey)
                .putExtra(CockpitVpnService.EXTRA_HOSTNAME, cfg.hostname)
                .putExtra(CockpitVpnService.EXTRA_TARGET, cfg.target)
                .putExtra(CockpitVpnService.EXTRA_LOCAL_PORT, cfg.localPort)
                .putExtra(CockpitVpnService.EXTRA_OWNER_ID, cfg.ownerId)
            startService(i)
            res?.success(true) // 已发起入网；实际 Up 结果看 :vpn 进程 tag=tsnetgo 日志
        } catch (e: Exception) {
            res?.error("vpn_start", e.message, null)
        }
    }

    // AI 播报期间切到通话模式：让系统 AEC 拿到播放参考、把喇叭里 AI 自身声从麦克风抹掉，防自录自。
    // 仍强制外放（MODE_IN_COMMUNICATION 默认会走听筒小声，setSpeakerphoneOn 保住扬声器外放）。
    @Suppress("DEPRECATION")
    private fun setCallAudioMode(on: Boolean) {
        try {
            val am = getSystemService(AudioManager::class.java) ?: return
            if (on) {
                am.mode = AudioManager.MODE_IN_COMMUNICATION
                am.isSpeakerphoneOn = true
            } else {
                am.mode = AudioManager.MODE_NORMAL
                am.isSpeakerphoneOn = false
            }
        } catch (_: Exception) {}
    }

    private fun stopVpn() {
        try {
            startService(Intent(this, CockpitVpnService::class.java).setAction(CockpitVpnService.ACTION_STOP))
        } catch (_: Exception) {}
    }

    private fun failStart(code: String, msg: String?) {
        val res = pendingStart
        pendingStart = null
        pendingCfg = null
        res?.error(code, msg, null)
    }

    // tsnet state 按 owner 分目录（R21）：filesDir/tsnet/<ownerId>/。
    // 跨进程共用同一 filesDir，主进程直接判目录内容。
    private fun stateDirFile(ownerId: String) =
        if (ownerId.isNotEmpty()) java.io.File(filesDir, "tsnet/$ownerId") else java.io.File(filesDir, "tsnet")

    // 有效 state 判据：目录存在且含 tsnet 状态文件（tailkey/tailstate 类）。不依赖具体文件名，
    // 以「目录非空」为准（tsnet 入网成功后必然落多个状态文件）。
    private fun hasTsnetState(ownerId: String): Boolean {
        val d = stateDirFile(ownerId)
        return d.isDirectory && (d.list()?.isNotEmpty() == true)
    }

    private fun clearTsnetState(ownerId: String) {
        try { stateDirFile(ownerId).deleteRecursively() } catch (_: Exception) {}
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private inner class CallStateCallback : TelephonyCallback(), TelephonyCallback.CallStateListener {
        override fun onCallStateChanged(state: Int) {
            val s = when (state) {
                TelephonyManager.CALL_STATE_RINGING -> "ringing"
                TelephonyManager.CALL_STATE_OFFHOOK -> "offhook"
                TelephonyManager.CALL_STATE_IDLE -> "idle"
                else -> "unknown"
            }
            runOnUiThread {
                try { callSink?.success(mapOf("state" to s)) } catch (_: Exception) {}
            }
        }
    }

    private fun registerCallMonitor() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        try {
            val tm = getSystemService(TelephonyManager::class.java) ?: return
            val cb = CallStateCallback()
            telephonyCallback = cb
            tm.registerTelephonyCallback(mainExecutor, cb as TelephonyCallback)
        } catch (_: Exception) {}
    }

    private fun unregisterCallMonitor() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        try {
            val tm = getSystemService(TelephonyManager::class.java) ?: return
            (telephonyCallback as? TelephonyCallback)?.let { tm.unregisterTelephonyCallback(it) }
        } catch (_: Exception) {}
        telephonyCallback = null
    }

    // 把 ACTION_OPEN_DOCUMENT 选中的 content:// Uri 拷到本 App cache 目录，返回可被 dart File 读的真实路径。
    // content Uri 不能被 dart 直接当文件读，必须落地。文件名从 OpenableColumns.DISPLAY_NAME 取（带后缀，
    // 后端按后缀定落盘扩展名）。
    private fun copyPickedUriToCache(uri: Uri): String {
        var name = "file.bin"
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) c.getString(idx)?.let { if (it.isNotEmpty()) name = it }
            }
        }
        val safe = name.replace(Regex("[/\\\\:*?\"<>|]"), "_")
        val out = File(cacheDir, "picked_${System.currentTimeMillis()}_$safe")
        contentResolver.openInputStream(uri)?.use { input ->
            FileOutputStream(out).use { output -> input.copyTo(output) }
        } ?: throw IllegalStateException("openInputStream null")
        return out.absolutePath
    }

    companion object {
        const val CHANNEL = "com.cockpit/cockpit/tsnet"
        private const val SIM_CHANNEL = "com.cockpit/cockpit/sim"
        private const val PHONE_CHANNEL = "com.cockpit/cockpit/phone"
        private const val FAB_CHANNEL = "com.cockpit/cockpit/fab"
        private const val FAB_EVENT_CHANNEL = "com.cockpit/cockpit/fab_events"
        private const val CALL_EVENT_CHANNEL = "com.cockpit/cockpit/call_events"
        private const val VPN_REQ = 0x5c01
        private const val REQ_PICK_FILE = 0x5c02
        private const val REQ_CAPTURE = 0x5c03
    }
}
