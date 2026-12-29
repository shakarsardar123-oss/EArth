package com.texo.texo

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

object FloatingTexoBridge {
    private const val CHANNEL_NAME = "com.texo.texo/floating_texo_overlay"
    private const val SHOW_TIMEOUT_MS = 5000L
    private const val POLL_INTERVAL_MS = 100L

    private var service: FloatingTexoOverlayService? = null
    private var methodChannel: MethodChannel? = null
    private var bound = false
    private var activityRef: MainActivity? = null
    // True once the new TEXO UI drives the overlay (it passes `hidden`).
    private var managed = false
    // Once the new UI has driven the pill, old live-mode show calls are never honoured again.
    private var everManaged = false

    private val mainHandler = Handler(Looper.getMainLooper())

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(
            name: ComponentName,
            binder: IBinder,
        ) {
            service = (binder as FloatingTexoOverlayService.LocalBinder).service()
            service?.onOverlayAction = { action ->
                mainHandler.post {
                    methodChannel?.invokeMethod("overlayAction", action)
                    if (action == "close") {
                        closeFromOverlay()
                    }
                }
            }
            bound = true
        }

        override fun onServiceDisconnected(name: ComponentName) {
            service = null
            bound = false
        }
    }

    fun attach(
        activity: MainActivity,
        flutterEngine: FlutterEngine,
    ) {
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME,
        )
        methodChannel = channel
        activityRef = activity
        CrashReporter.install(activity)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.texo.texo/crashlog")
            .setMethodCallHandler { call, result ->
                if (call.method == "log") {
                    CrashReporter.dart(activity, call.arguments?.toString() ?: "")
                    result.success(null)
                } else if (call.method == "line") {
                    TexoLog.log(activity, "APP ${call.arguments}")
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }
        channel.setMethodCallHandler { call, result ->
            handle(activity, call, result)
        }
    }

    fun detach(activity: MainActivity) {
        mainHandler.removeCallbacksAndMessages(null)

        if (bound) {
            try {
                activity.unbindService(connection)
            } catch (_: Throwable) {
            }
            bound = false
        }

        service?.onOverlayAction = null
        service = null
        methodChannel = null
        activityRef = null
    }

    private fun handle(
        activity: MainActivity,
        call: MethodCall,
        result: MethodChannel.Result,
    ) {
        when (call.method) {
            "hasPermission" -> {
                result.success(
                    mapOf(
                        "granted" to canDrawOverlays(activity),
                    ),
                )
            }

            "requestPermission" -> {
                if (canDrawOverlays(activity)) {
                    result.success(mapOf("granted" to true))
                } else {
                    openOverlaySettingsIntent(activity)
                    result.success(mapOf("granted" to false))
                }
            }

            "openOverlaySettings" -> {
                openOverlaySettingsIntent(activity)
                result.success(null)
            }

            "isAccessibilityEnabled" -> {
                result.success(isAccessibilityEnabled(activity))
            }

            "startWakeService" -> {
                TexoWakeService.start(activity)
                result.success(true)
            }

            "stopWakeService" -> {
                TexoWakeService.stop(activity)
                result.success(true)
            }

            "notifyAnswer" -> {
                val title = call.argument<String>("title") ?: "TEXO"
                val text = call.argument<String>("text") ?: ""
                postAnswerNotification(activity, title, text)
                result.success(true)
            }

            "openAccessibilitySettings" -> {
                try {
                    activity.startActivity(
                        Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    )
                } catch (_: Throwable) {
                }
                result.success(null)
            }

            "showOverlay" -> {
                debugToast(activity, "TEXO: bridge showOverlay called")
                if (!canDrawOverlays(activity)) {
                    debugToast(activity, "TEXO: showOverlay BLOCKED - no overlay permission")
                    result.success(
                        mapOf(
                            "shown" to false,
                            "error" to
                                "SYSTEM_ALERT_WINDOW permission not granted",
                        ),
                    )
                    return
                }

                val hiddenArg = call.argument<Boolean>("hidden")
                if (hiddenArg != null) {
                    managed = true
                    everManaged = true
                }
                if ((managed || everManaged) && hiddenArg == null) {
                    // The new UI controls the pill itself: ignore the old
                    // live-mode code that also asks to show it.
                    debugToast(activity, "TEXO: legacy showOverlay ignored")
                    result.success(mapOf("shown" to true))
                    return
                }

                val x = (call.argument<Number>("x") ?: 16).toInt()
                val y = (call.argument<Number>("y") ?: 100).toInt()

                debugToast(activity, "TEXO: showOverlay called")
                val hidden = call.argument<Boolean>("hidden") ?: false
                startAndBind(activity, x, y, hidden)

                if (hidden) {
                    result.success(mapOf("shown" to false, "hidden" to true))
                } else {
                    waitForOverlayReady(result)
                }
            }

            "hideOverlay" -> {
                debugToast(activity, "TEXO: hideOverlay called from Dart")
                managed = false
                service?.onOverlayAction = null
                service?.hide()

                if (bound) {
                    try {
                        activity.unbindService(connection)
                    } catch (_: Throwable) {
                    }
                    bound = false
                }

                service = null
                result.success(null)
            }

            "updatePosition" -> {
                val x = (call.argument<Number>("x") ?: 0).toInt()
                val y = (call.argument<Number>("y") ?: 0).toInt()

                service?.updatePosition(x, y)
                result.success(null)
            }

            "overlayState" -> {
                val map = call.arguments as? Map<*, *>
                if (map != null) {
                    service?.applyState(map)
                }
                result.success(null)
            }

            "overlayMove" -> {
                val where = call.argument<String>("where") ?: ""
                result.success(service?.movePill(where) ?: false)
            }

            "setOverlayVisible" -> {
                val visible = call.argument<Boolean>("visible") ?: true
                val s = service
                if (s != null) {
                    s.setVisible(visible)
                } else if (visible && everManaged) {
                    // The pill was closed/stopped natively; bring the service back.
                    managed = true
                    startAndBind(activity, 16, 100, false)
                }
                result.success(null)
            }

            "togglePanel" -> {
                val expanded = service?.togglePanel() ?: false
                result.success(mapOf("isExpanded" to expanded))
            }

            "isOverlayVisible" -> {
                result.success(
                    mapOf(
                        "visible" to (service?.isOverlayShowing() ?: false),
                    ),
                )
            }

            else -> result.notImplemented()
        }
    }

    private fun closeFromOverlay() {
        managed = false
        service?.onOverlayAction = null
        service?.hide()

        if (bound) {
            try {
                activityRef?.unbindService(connection)
            } catch (_: Throwable) {
            }
            bound = false
        }

        service = null
    }

    private fun waitForOverlayReady(
        result: MethodChannel.Result,
        startedAt: Long = System.currentTimeMillis(),
    ) {
        val currentService = service

        if (currentService != null) {
            if (currentService.isOverlayShowing()) {
                result.success(
                    mapOf(
                        "shown" to true,
                    ),
                )
                return
            }

            val error = currentService.overlayError()

            if (error != null) {
                result.success(
                    mapOf(
                        "shown" to false,
                        "error" to error,
                    ),
                )
                return
            }
        }

        if (System.currentTimeMillis() - startedAt >= SHOW_TIMEOUT_MS) {
            result.success(
                mapOf(
                    "shown" to false,
                    "error" to
                        "Overlay service did not create a visible window within ${SHOW_TIMEOUT_MS}ms",
                ),
            )
            return
        }

        mainHandler.postDelayed(
            {
                waitForOverlayReady(result, startedAt)
            },
            POLL_INTERVAL_MS,
        )
    }

    private fun startAndBind(
        activity: MainActivity,
        xDp: Int,
        yDp: Int,
        hidden: Boolean = false,
    ) {
        val intent =
            Intent(activity, FloatingTexoOverlayService::class.java).apply {
                putExtra(
                    FloatingTexoOverlayService.EXTRA_POS_X_DP,
                    xDp,
                )
                putExtra(
                    FloatingTexoOverlayService.EXTRA_POS_Y_DP,
                    yDp,
                )
                putExtra(FloatingTexoOverlayService.EXTRA_HIDDEN, hidden)
            }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            activity.startForegroundService(intent)
        } else {
            activity.startService(intent)
        }

        if (!bound) {
            activity.bindService(
                intent,
                connection,
                Context.BIND_AUTO_CREATE,
            )
        }
    }

    /** The answer as a notification (used when the app is not on screen). */
    private fun postAnswerNotification(ctx: Context, title: String, text: String) {
        try {
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
                nm.createNotificationChannel(
                    android.app.NotificationChannel(
                        "texo_answers", "TEXO answers",
                        android.app.NotificationManager.IMPORTANCE_DEFAULT,
                    ),
                )
            }
            val open = android.app.PendingIntent.getActivity(
                ctx, 41,
                Intent(ctx, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                android.app.PendingIntent.FLAG_UPDATE_CURRENT or android.app.PendingIntent.FLAG_IMMUTABLE,
            )
            val b = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
                android.app.Notification.Builder(ctx, "texo_answers")
            } else {
                @Suppress("DEPRECATION")
                android.app.Notification.Builder(ctx)
            }
            b.setSmallIcon(ctx.applicationInfo.icon)
                .setContentTitle(title)
                .setContentText(text.take(140))
                .setStyle(android.app.Notification.BigTextStyle().bigText(text))
                .setContentIntent(open)
                .setAutoCancel(true)
                .setOnlyAlertOnce(true)
            nm.notify(4107, b.build())
        } catch (_: Throwable) {
        }
    }

    private fun debugToast(ctx: Context, msg: String) {
        TexoLog.log(ctx, msg)
    }

    private fun isAccessibilityEnabled(activity: MainActivity): Boolean {
        val enabled = Settings.Secure.getString(
            activity.contentResolver,
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
        ) ?: return false
        return enabled.contains("TexoAccessibilityService")
    }

    private fun canDrawOverlays(activity: MainActivity): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(activity)
        } else {
            true
        }
    }

    private fun openOverlaySettingsIntent(activity: MainActivity) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val intent = Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:${activity.packageName}"),
            ).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }

            activity.startActivity(intent)
        }
    }
}
