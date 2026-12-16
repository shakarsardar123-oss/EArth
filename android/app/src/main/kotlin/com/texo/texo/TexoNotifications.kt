package com.texo.texo

import android.app.Notification
import android.content.Context
import android.content.Intent
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

class TexoNotifService : NotificationListenerService() {
    override fun onListenerConnected() {
        try {
            val list = activeNotifications ?: return
            for (n in list) TexoNotifStore.add(applicationContext, n)
        } catch (_: Throwable) {
        }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        try {
            TexoNotifStore.add(applicationContext, sbn)
        } catch (_: Throwable) {
        }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        try {
            TexoNotifStore.remove(applicationContext, sbn.key)
        } catch (_: Throwable) {
        }
    }
}

object TexoNotifStore {
    private const val PREFS = "texo_notifs"
    private const val KEY = "items"
    private const val MAX = 1500
    private const val KEEP_MS = 7L * 24L * 60L * 60L * 1000L

    private val watched = setOf(
        "com.snapchat.android", "com.facebook.orca", "com.facebook.katana",
        "com.instagram.android", "com.zhiliaoapp.musically", "com.ss.android.ugc.trill",
        "org.telegram.messenger", "com.whatsapp", "com.google.android.gm",
        "com.google.android.apps.messaging", "com.samsung.android.messaging",
        "com.android.mms"
    )
    private val otp = Regex("(?i)(code|otp|verification|کۆد).*\\b\\d{4,8}\\b|\\b\\d{4,8}\\b.*(code|otp|verification|کۆد)")

    private fun load(ctx: Context): JSONArray =
        JSONArray(ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(KEY, "[]"))

    private fun save(ctx: Context, arr: JSONArray) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString(KEY, arr.toString()).apply()
    }

    @Synchronized
    fun add(ctx: Context, sbn: StatusBarNotification) {
        if (sbn.packageName == ctx.packageName) return
        val n = sbn.notification
        if (n.flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        val cat = n.category ?: ""
        val wanted = watched.contains(sbn.packageName) ||
            cat == "msg" || cat == "email" || cat == "call" || cat == "social"
        if (!wanted) return
        val ex = n.extras
        val title = ex.getCharSequence(Notification.EXTRA_TITLE)?.toString() ?: ""
        var text = (ex.getCharSequence(Notification.EXTRA_BIG_TEXT)
            ?: ex.getCharSequence(Notification.EXTRA_TEXT))?.toString() ?: ""
        if (otp.containsMatchIn(text)) text = "[کۆدی پشتڕاستکردنەوە]"
        val time = sbn.postTime
        val cutoff = System.currentTimeMillis() - KEEP_MS
        val old = load(ctx)
        val out = JSONArray()
        for (i in 0 until old.length()) {
            val o = old.getJSONObject(i)
            if (o.optLong("time") < cutoff) continue
            if (o.optString("key") == sbn.key) {
                if (o.optLong("time") == time && o.optString("text") == text) return
                o.put("stale", true)
            }
            out.put(o)
        }
        val item = JSONObject()
        item.put("key", sbn.key)
        item.put("pkg", sbn.packageName)
        item.put("cat", cat)
        item.put("title", title)
        item.put("text", text)
        item.put("time", time)
        item.put("removed", false)
        item.put("stale", false)
        out.put(item)
        val trimmed = JSONArray()
        val start = if (out.length() > MAX) out.length() - MAX else 0
        for (i in start until out.length()) trimmed.put(out.get(i))
        save(ctx, trimmed)
    }

    @Synchronized
    fun remove(ctx: Context, key: String) {
        val all = load(ctx)
        for (i in 0 until all.length()) {
            val o = all.getJSONObject(i)
            if (o.optString("key") == key) o.put("removed", true)
        }
        save(ctx, all)
    }

    @Synchronized
    fun list(ctx: Context, since: Long, all: Boolean): String {
        val src = load(ctx)
        val out = JSONArray()
        for (i in 0 until src.length()) {
            val o = src.getJSONObject(i)
            if (o.optLong("time") <= since) continue
            if (!all && (o.optBoolean("removed") || o.optBoolean("stale"))) continue
            out.put(o)
        }
        return out.toString()
    }

    @Synchronized
    fun clear(ctx: Context) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove(KEY).apply()
    }
}

object TexoNotifBridge {
    fun register(ctx: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.texo.texo/notifs").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "enabled" -> result.success(enabled(ctx))
                    "openSettings" -> {
                        val i = Intent("android.settings.ACTION_NOTIFICATION_LISTENER_SETTINGS")
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        ctx.startActivity(i)
                        result.success(true)
                    }
                    "list" -> result.success(
                        TexoNotifStore.list(ctx, (call.argument<Number>("since") ?: 0).toLong(), call.argument<Boolean>("all") ?: false)
                    )
                    "clear" -> {
                        TexoNotifStore.clear(ctx)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (t: Throwable) {
                result.error("notifs", t.message, null)
            }
        }
    }

    private fun enabled(ctx: Context): Boolean {
        val flat = android.provider.Settings.Secure.getString(
            ctx.contentResolver, "enabled_notification_listeners"
        ) ?: ""
        return flat.contains(ctx.packageName)
    }
}
