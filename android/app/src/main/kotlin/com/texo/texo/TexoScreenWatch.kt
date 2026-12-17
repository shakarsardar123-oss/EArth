package com.texo.texo

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build

/**
 * Remembers when the screen went off. If the phone was unused for over an hour
 * and is then unlocked, asks with a notification whether TEXO should report.
 */
object TexoScreenWatch {
    private const val PREFS = "texo_screen"
    private const val CH = "texo_brief"
    const val ACTION_YES = "com.texo.texo.BRIEF_YES"
    const val ACTION_NO = "com.texo.texo.BRIEF_NO"
    const val NOTIF_ID = 4242
    private const val IDLE_MS = 60L * 60L * 1000L
    private const val GAP_MS = 30L * 60L * 1000L
    private var receiver: BroadcastReceiver? = null

    @Synchronized
    fun start(ctx: Context) {
        if (receiver != null) return
        val app = ctx.applicationContext
        val r = object : BroadcastReceiver() {
            override fun onReceive(c: Context?, i: Intent?) {
                try {
                    when (i?.action) {
                        Intent.ACTION_SCREEN_OFF ->
                            app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                                .putLong("offAt", System.currentTimeMillis()).apply()
                        Intent.ACTION_USER_PRESENT -> onUnlock(app)
                    }
                } catch (_: Throwable) {
                }
            }
        }
        val f = IntentFilter()
        f.addAction(Intent.ACTION_SCREEN_OFF)
        f.addAction(Intent.ACTION_USER_PRESENT)
        if (Build.VERSION.SDK_INT >= 33) {
            app.registerReceiver(r, f, Context.RECEIVER_NOT_EXPORTED)
        } else {
            app.registerReceiver(r, f)
        }
        receiver = r
    }

    @Synchronized
    fun stop(ctx: Context) {
        val r = receiver ?: return
        try {
            ctx.applicationContext.unregisterReceiver(r)
        } catch (_: Throwable) {
        }
        receiver = null
    }

    private fun onUnlock(ctx: Context) {
        val p = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val now = System.currentTimeMillis()
        val off = p.getLong("offAt", 0L)
        val last = p.getLong("promptAt", 0L)
        p.edit().putLong("offAt", 0L).apply()
        if (off <= 0L || now - off < IDLE_MS || now - last < GAP_MS) return
        p.edit().putLong("promptAt", now).apply()
        showPrompt(ctx)
    }

    @Suppress("DEPRECATION")
    private fun showPrompt(ctx: Context) {
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(
                NotificationChannel(CH, "TEXO", NotificationManager.IMPORTANCE_HIGH)
            )
        }
        fun act(a: String, code: Int): PendingIntent = PendingIntent.getBroadcast(
            ctx, code,
            Intent(a).setClass(ctx, TexoBriefActionReceiver::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val b = if (Build.VERSION.SDK_INT >= 26) {
            Notification.Builder(ctx, CH)
        } else {
            Notification.Builder(ctx)
        }
        b.setSmallIcon(ctx.applicationInfo.icon)
        b.setContentTitle("TEXO")
        b.setContentText("گەورەم، دەتەوێت زانیاریەکانت پێبڵێم؟")
        b.setAutoCancel(true)
        b.addAction(Notification.Action.Builder(ctx.applicationInfo.icon, "بەڵێ", act(ACTION_YES, 1)).build())
        b.addAction(Notification.Action.Builder(ctx.applicationInfo.icon, "نەخێر", act(ACTION_NO, 2)).build())
        nm.notify(NOTIF_ID, b.build())
    }
}

class TexoBriefActionReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        try {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(TexoScreenWatch.NOTIF_ID)
            if (intent.action == TexoScreenWatch.ACTION_YES) {
                TexoNotifBridge.channel?.invokeMethod("briefNow", null)
            }
        } catch (_: Throwable) {
        }
    }
}
