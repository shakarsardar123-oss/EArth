package com.texo.texo

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock

/** Says battery warnings aloud: full, 15% and 5%. */
class TexoBatteryService : Service() {
    private var saidFull = false
    private var saidLow = false
    private var saidCritical = false
    private val main = Handler(Looper.getMainLooper())

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val raw = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
            if (raw < 0 || scale <= 0) return
            val level = raw * 100 / scale
            val plugged = intent.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
            if (plugged) {
                saidLow = false
                saidCritical = false
                if (level >= 100 && !saidFull) {
                    saidFull = true
                    say("سەرۆک، مۆبایلەکەت پڕ بووە لە شەحن، تکایە لێی بکەوە.")
                }
                return
            }
            saidFull = false
            val low = "سەرۆک، مۆبایلەکەت لە سەدا ${level}ی تێدایە، تکایە شەحنی بکە."
            if (level <= 5 && !saidCritical) {
                saidCritical = true
                saidLow = true
                say(low)
            } else if (level <= 15 && !saidLow) {
                saidLow = true
                say(low)
            }
        }
    }

    private var screenOnAt = 0L

    // Power pressed twice on a dark screen: it turns on, then off again at once.
    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val now = SystemClock.elapsedRealtime()
            if (intent.action == Intent.ACTION_SCREEN_ON) {
                screenOnAt = now
            } else if (screenOnAt != 0L && now - screenOnAt < 1500) {
                screenOnAt = 0L
                val b = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return
                val raw = b.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                val scale = b.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
                if (raw >= 0 && scale > 0) say("سەرۆک، مۆبایلەکەت لە سەدا ${raw * 100 / scale}ی تێدایە.")
            }
        }
    }

    private var volumeAt = 0L
    private var lastVolumeEvent = 0L

    // Volume up pressed twice while the screen is off.
    private val volumeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val power = context.getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
            if (power.isInteractive) return
            val value = intent.getIntExtra("android.media.EXTRA_VOLUME_STREAM_VALUE", -1)
            val before = intent.getIntExtra("android.media.EXTRA_PREV_VOLUME_STREAM_VALUE", -1)
            if (value <= before) return
            val now = SystemClock.elapsedRealtime()
            // One press can be reported once for each linked stream.
            if (now - lastVolumeEvent < 120) return
            lastVolumeEvent = now
            TexoLog.log(context, "battery: volume up with screen off")
            if (volumeAt != 0L && now - volumeAt < 1500) {
                volumeAt = 0L
                val b = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return
                val raw = b.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                val scale = b.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
                if (raw >= 0 && scale > 0) say("سەرۆک، مۆبایلەکەت لە سەدا ${raw * 100 / scale}ی تێدایە.")
            } else {
                volumeAt = now
            }
        }
    }

    private fun say(text: String) {
        TexoLog.log(this, "battery: $text")
        Thread {
            try {
                val tts = VekolTtsBridge(applicationContext)
                tts.speak(text) { _ -> main.post { tts.dispose() } }
            } catch (t: Throwable) {
                TexoLog.log(this, "battery voice failed: $t")
            }
        }.start()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel("texo_battery", "TEXO battery", NotificationManager.IMPORTANCE_MIN)
            )
            Notification.Builder(this, "texo_battery")
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val note = builder
            .setContentTitle("TEXO")
            .setContentText("چاودێریی بارگە")
            .setSmallIcon(applicationInfo.icon)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(ID, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(ID, note)
        }
        registerReceiver(receiver, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val screen = IntentFilter(Intent.ACTION_SCREEN_ON)
        screen.addAction(Intent.ACTION_SCREEN_OFF)
        registerReceiver(screenReceiver, screen)
        registerReceiver(volumeReceiver, IntentFilter("android.media.VOLUME_CHANGED_ACTION"))
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_STICKY

    override fun onDestroy() {
        try {
            unregisterReceiver(receiver)
            unregisterReceiver(screenReceiver)
            unregisterReceiver(volumeReceiver)
        } catch (_: Exception) {
        }
        super.onDestroy()
    }

    companion object {
        private const val ID = 7311

        fun start(context: Context) {
            try {
                val i = Intent(context, TexoBatteryService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(i)
                } else {
                    context.startService(i)
                }
            } catch (e: Exception) {
                TexoLog.log(context, "battery service not started: $e")
            }
        }
    }
}
