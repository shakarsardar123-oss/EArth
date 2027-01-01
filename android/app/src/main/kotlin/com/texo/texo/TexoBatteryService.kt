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
                    main.removeCallbacks(remindFull)
                    remindFull.run()
                }
                return
            }
            saidFull = false
            main.removeCallbacks(remindFull)
            val low = "سەرۆک، مۆبایلەکەت لە سەدا ${level}ی تێدایە، تکایە شەحنی بکە."
            if (level <= 5 && !saidCritical) {
                saidCritical = true
                saidLow = true
                say("level", "n$level", "charge")
            } else if (level <= 15 && !saidLow) {
                saidLow = true
                say("level", "n$level", "charge")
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
                if (raw >= 0 && scale > 0) report()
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
                if (raw >= 0 && scale > 0) report()
            } else {
                volumeAt = now
            }
        }
    }

    private val remindFull: Runnable = object : Runnable {
        override fun run() {
            say("full")
            main.postDelayed(this, 300_000)
        }
    }

    private var session: android.media.session.MediaSession? = null
    private var keyAt = 0L

    private fun volumeKey(direction: Int) {
        val audio = getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager
        audio.adjustStreamVolume(android.media.AudioManager.STREAM_MUSIC, direction, 0)
        if (direction <= 0) return
        val now = SystemClock.elapsedRealtime()
        TexoLog.log(this, "battery: volume key with screen off")
        if (keyAt != 0L && now - keyAt < 1500) {
            keyAt = 0L
            val b = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return
            val raw = b.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = b.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
            if (raw >= 0 && scale > 0) report()
        } else {
            keyAt = now
        }
    }

    // The session only exists while the screen is off.
    private val keysReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            session?.release()
            session = null
            if (intent.action != Intent.ACTION_SCREEN_OFF) return
            val s = android.media.session.MediaSession(context, "texo_keys")
            s.setPlaybackState(
                android.media.session.PlaybackState.Builder()
                    .setState(android.media.session.PlaybackState.STATE_PLAYING, 0L, 1f)
                    .build()
            )
            s.setPlaybackToRemote(object : android.media.VolumeProvider(
                android.media.VolumeProvider.VOLUME_CONTROL_RELATIVE, 10, 5
            ) {
                override fun onAdjustVolume(direction: Int) {
                    volumeKey(direction)
                }
            })
            s.isActive = true
            session = s
        }
    }

    /** Level, then charging power and time left when plugged, then the clock. All offline. */
    private fun report() {
        val b = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return
        val raw = b.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = b.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
        if (raw < 0 || scale <= 0) return
        val clips = mutableListOf("level", "n${raw * 100 / scale}")
        if (b.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0) {
            val manager = getSystemService(Context.BATTERY_SERVICE) as BatteryManager
            var current = Math.abs(manager.getLongProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW).toDouble())
            // Some phones report milliamps instead of microamps.
            if (current < 20000) current *= 1000
            val volts = b.getIntExtra(BatteryManager.EXTRA_VOLTAGE, 0) / 1000.0
            val watts = Math.round(current / 1_000_000 * volts).toInt()
            TexoLog.log(this, "battery: watts=$watts")
            if (watts in 1..100) clips.addAll(listOf("watts_a", "n$watts", "watts_b"))
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val ms = manager.computeChargeTimeRemaining()
                if (ms > 0) {
                    val total = (ms / 60000).toInt().coerceAtLeast(1)
                    clips.add("left")
                    if (total >= 60) clips.addAll(listOf("n${(total / 60).coerceAtMost(100)}", "hours"))
                    clips.addAll(listOf("n${total % 60}", "minutes"))
                }
            }
        }
        val now = java.util.Calendar.getInstance()
        val hour = now.get(java.util.Calendar.HOUR)
        val minute = now.get(java.util.Calendar.MINUTE)
        clips.addAll(listOf("clock", "n${if (hour == 0) 12 else hour}"))
        if (minute > 0) clips.addAll(listOf("and", "n$minute", "minutes"))
        clips.add(if (now.get(java.util.Calendar.AM_PM) == java.util.Calendar.AM) "am" else "pm")
        say(*clips.toTypedArray())
    }

    private fun say(vararg clips: String) {
        TexoLog.log(this, "battery: say ${clips.joinToString(" ")}")
        Thread { play(clips) }.start()
    }

    /** Joins the recorded WAV clips and plays them as one sentence. */
    @Synchronized
    private fun play(clips: Array<out String>) {
        try {
            val pcm = java.io.ByteArrayOutputStream()
            var rate = 24000
            for (name in clips) {
                val wav = assets.open("voice/$name.wav").use { it.readBytes() }
                val head = java.nio.ByteBuffer.wrap(wav).order(java.nio.ByteOrder.LITTLE_ENDIAN)
                rate = head.getInt(24)
                var at = 12
                while (at + 8 <= wav.size) {
                    val size = head.getInt(at + 4)
                    if (String(wav, at, 4) == "data") {
                        pcm.write(wav, at + 8, minOf(size, wav.size - at - 8))
                        break
                    }
                    at += 8 + size + (size and 1)
                }
            }
            val data = pcm.toByteArray()
            val track = android.media.AudioTrack.Builder()
                .setAudioAttributes(
                    android.media.AudioAttributes.Builder()
                        .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                        .setContentType(android.media.AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                .setAudioFormat(
                    android.media.AudioFormat.Builder()
                        .setEncoding(android.media.AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(rate)
                        .setChannelMask(android.media.AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .build()
            track.play()
            track.write(data, 0, data.size)
            track.stop()
            Thread.sleep(700)
            track.release()
        } catch (t: Throwable) {
            TexoLog.log(this, "battery voice failed: $t")
        }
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
        registerReceiver(keysReceiver, screen)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_STICKY

    override fun onDestroy() {
        try {
            unregisterReceiver(receiver)
            unregisterReceiver(screenReceiver)
            unregisterReceiver(keysReceiver)
            session?.release()
            main.removeCallbacks(remindFull)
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
