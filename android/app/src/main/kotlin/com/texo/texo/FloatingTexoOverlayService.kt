package com.texo.texo

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.PixelFormat
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.view.View
import android.widget.TextView
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.view.Gravity
import android.view.WindowManager
import kotlin.math.max
import kotlin.math.min

/**
 * Foreground service that owns the TEXO floating overlay (the pill drawn by
 * [TexoOverlayView]) and reports the REAL result of WindowManager.addView().
 */
class FloatingTexoOverlayService : Service() {

    inner class LocalBinder : Binder() {
        fun service(): FloatingTexoOverlayService = this@FloatingTexoOverlayService
    }

    private val binder = LocalBinder()

    private lateinit var windowManager: WindowManager

    private var overlayView: TexoOverlayView? = null
    private var translatedSubtitleView: TextView? = null
    private var captionView: TextView? = null
    private var captionParams: WindowManager.LayoutParams? = null
    private var captionMode = -1
    private var layoutParams: WindowManager.LayoutParams? = null

    private var isShowing = false
    private var lastOverlayError: String? = null
    private var pendingState: Map<*, *>? = null
    private var wantVisible = true
    // Bumped on every (re)start so a hide() that is still animating cannot stop a newer start.
    private var stopToken = 0

    // Keeps the accessibility service switched on while the assistant is alive.
    private val guardHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var guardOn = false
    private val guardTick = object : Runnable {
        override fun run() {
            TexoA11yGuard.ensureEnabled(applicationContext)
            guardHandler.postDelayed(this, 20000L)
        }
    }

    private fun startA11yGuard() {
        if (guardOn) return
        guardOn = true
        guardHandler.post(guardTick)
    }

    var onOverlayAction: ((String) -> Unit)? = null

    companion object {
        const val EXTRA_POS_X_DP = "posXDp"
        const val EXTRA_POS_Y_DP = "posYDp"
        const val EXTRA_HIDDEN = "hidden"

        private const val NOTIFICATION_CHANNEL_ID = "texo_floating_overlay_v3"
        private const val NOTIFICATION_ID = 4201
        private const val OVERLAY_WIDTH_DP = 290f
    }

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onCreate() {
        super.onCreate()
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val fgNotification = buildNotification()
        var fgOk = false
        var fgErr = ""
        try {
            startForeground(NOTIFICATION_ID, fgNotification)
            fgOk = true
        } catch (e: Throwable) {
            fgErr = "${e::class.java.simpleName}: ${e.message}"
            debugLog("TEXO: startForeground failed: $fgErr")
            if (Build.VERSION.SDK_INT >= 34) {
                try {
                    startForeground(
                        NOTIFICATION_ID,
                        fgNotification,
                        android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
                    )
                    fgOk = true
                    debugLog("TEXO: fallback specialUse OK")
                } catch (e2: Throwable) {
                    fgErr = "${e2::class.java.simpleName}: ${e2.message}"
                    debugLog("TEXO: fallback FAILED: $fgErr")
                }
            }
        }
        if (!fgOk) {
            lastOverlayError = "startForeground failed: $fgErr"
            stopSelf()
            return START_NOT_STICKY
        }
        debugLog("TEXO: service started (foreground OK)")
        stopToken++
        startA11yGuard()

        if (intent == null) {
            // The system restarted us after the app process died: nobody drives
            // the pill any more (its buttons would do nothing), so do not show it.
            debugLog("TEXO: restarted without app, stopping")
            removeOverlayInternal()
            stopForegroundCompat()
            stopSelf()
            return START_NOT_STICKY
        }

        if (intent != null && intent.hasExtra(EXTRA_HIDDEN)) {
            wantVisible = !intent.getBooleanExtra(EXTRA_HIDDEN, false)
        }
        if (overlayView == null && wantVisible) {
            showOverlayInternal()
        }
        return START_NOT_STICKY
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Throwable) {
        }
    }

    /**
     * The app was swiped away from Recents: stop everything so the assistant
     * does not keep working (and answering) in the background.
     */
    override fun onTaskRemoved(rootIntent: Intent?) {
        debugLog("TEXO: task removed, shutting down")
        // Stop a running phone task at its next step and end the conversation.
        // The process is NOT killed: on some phones that switches the
        // accessibility service off.
        try {
            PhoneAgentBridge.requestKill()
        } catch (_: Throwable) {
        }
        try {
            onOverlayAction?.invoke("close")
        } catch (_: Throwable) {
        }
        removeOverlayInternal()
        stopForegroundCompat()
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        guardHandler.removeCallbacksAndMessages(null)
        guardOn = false
        debugLog("TEXO: service onDestroy")
        removeOverlayInternal()
        super.onDestroy()
    }

    private fun debugLog(msg: String) {
        TexoLog.log(applicationContext, msg)
    }

    // ---- API used by FloatingTexoBridge ------------------------------------------------

    fun isOverlayShowing(): Boolean = isShowing

    fun overlayError(): String? = lastOverlayError

    fun hide() {
        debugLog("TEXO: hide() called")
        val token = ++stopToken
        removeOverlayInternal(animated = true) {
            // A newer start/show arrived while the close animation ran: keep the service.
            if (token == stopToken) {
                stopForegroundCompat()
                stopSelf()
            }
        }
    }

    /**
     * Show or hide the pill WITHOUT stopping the foreground service, so the
     * app can start Live Mode while visible and only reveal the pill when the
     * user leaves the app.
     */
    fun setVisible(visible: Boolean) {
        wantVisible = visible
        if (visible) {
            if (overlayView == null) showOverlayInternal()
        } else {
            removeOverlayInternal(animated = true)
        }
    }

    /** The pill is pinned under the camera; kept for API compatibility. */
    fun updatePosition(xDp: Int, yDp: Int) {
    }

    /** Opens / closes the tools tray. */
    fun togglePanel(): Boolean = overlayView?.toggleTray() ?: false

    /** State pushed from Dart: mode, level, emoji, flags, subtitle texts. */
    fun applyState(state: Map<*, *>) {
        val merged = HashMap<Any?, Any?>()
        pendingState?.forEach { (key, value) -> merged[key] = value }
        state.forEach { (key, value) -> merged[key] = value }
        pendingState = merged
        overlayView?.applyState(merged)
        updateTranslatedSubtitle(merged)
        refreshCaption()
    }

    /** Voice command: move the pill to the top, middle or bottom. False when it is not showing. */
    fun movePill(where: String): Boolean {
        val v = overlayView ?: return false
        val p = layoutParams ?: return false
        val d = resources.displayMetrics.density
        when (where) {
            "top" -> {
                p.gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
                p.y = max(statusBarHeightPx() - (4f * d).toInt(), (18f * d).toInt())
            }
            "center" -> {
                p.gravity = Gravity.CENTER
                p.y = 0
            }
            "bottom" -> {
                p.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
                p.y = (56f * d).toInt()
            }
            else -> return false
        }
        return try {
            windowManager.updateViewLayout(v, p)
            true
        } catch (_: Throwable) {
            false
        }
    }

    // ---- window ------------------------------------------------------------------------------

    @Suppress("DEPRECATION")
    private fun overlayType(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            WindowManager.LayoutParams.TYPE_PHONE
        }

    private fun statusBarHeightPx(): Int {
        val id = resources.getIdentifier("status_bar_height", "dimen", "android")
        return if (id > 0) resources.getDimensionPixelSize(id) else (24f * resources.displayMetrics.density).toInt()
    }

    private fun showOverlayInternal() {
        stopToken++
        lastOverlayError = null
        isShowing = false

        val view = TexoOverlayView(this)
        view.listener = object : TexoOverlayView.Listener {
            override fun onAction(action: String) {
                if (action.startsWith("subsmode=")) {
                    action.substringAfter('=').toIntOrNull()?.let {
                        getSharedPreferences("texo_overlay", Context.MODE_PRIVATE)
                            .edit().putInt("subs_mode", it).apply()
                    }
                }
                if (action.startsWith("subs")) refreshCaption()
                val cb = onOverlayAction
                if (cb != null) {
                    cb(action)
                } else if (action == "close") {
                    // No app side is listening: the close button must still work.
                    hide()
                }
            }
        }
        overlayView = view
        view.setSubsMode(
            getSharedPreferences("texo_overlay", Context.MODE_PRIVATE).getInt("subs_mode", 0),
        )

        val metrics = resources.displayMetrics
        val widthPx = min(
            (OVERLAY_WIDTH_DP * metrics.density).toInt(),
            metrics.widthPixels - (16f * metrics.density).toInt(),
        )
        val topPx = max(statusBarHeightPx() - (4f * metrics.density).toInt(), (18f * metrics.density).toInt())

        val params = WindowManager.LayoutParams(
            widthPx,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
                WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
            x = 0
            y = topPx
        }
        layoutParams = params

        try {
            TexoDisplay.apply(params, this)
            windowManager.addView(view, params)
            isShowing = true
            lastOverlayError = null
            pendingState?.let {
                view.applyState(it)
                updateTranslatedSubtitle(it)
            }
            refreshCaption()
            debugLog("TEXO: overlay view added OK")
        } catch (error: Throwable) {
            isShowing = false
            lastOverlayError = buildString {
                append("WindowManager.addView failed")
                val message = error.message
                if (!message.isNullOrBlank()) {
                    append(": ")
                    append(message)
                }
                append(" [")
                append(error::class.java.simpleName)
                append("]")
            }
            debugLog("TEXO: addView FAILED: $lastOverlayError")
            overlayView = null
            layoutParams = null
        }
    }

    private fun removeOverlayInternal(animated: Boolean = false, after: (() -> Unit)? = null) {
        removeTranslatedSubtitleInternal()
        removeCaptionInternal()

        val view = overlayView
        overlayView = null
        layoutParams = null
        isShowing = false
        lastOverlayError = null

        if (view == null) {
            after?.invoke()
            return
        }
        val doRemove: () -> Unit = {
            try {
                windowManager.removeView(view)
            } catch (_: Throwable) {
            }
            after?.invoke()
        }
        if (animated) view.animateOut(doRemove) else doRemove()
    }

    private fun updateTranslatedSubtitle(state: Map<*, *>?) {
        val enabled = state?.get("trans") as? Boolean ?: false
        val subtitleText = (state?.get("translatedSubtitle") as? String)
            ?.trim().orEmpty()

        if (!wantVisible || !isShowing || !enabled || subtitleText.isBlank()) {
            removeTranslatedSubtitleInternal()
            return
        }

        val existing = translatedSubtitleView
        if (existing != null) {
            if (existing.text.toString() != subtitleText) existing.text = subtitleText
            return
        }

        val density = resources.displayMetrics.density
        fun dp(value: Int) = (value * density).toInt()

        val subtitle = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 18f
            gravity = Gravity.CENTER
            textAlignment = View.TEXT_ALIGNMENT_CENTER
            textDirection = View.TEXT_DIRECTION_RTL
            layoutDirection = View.LAYOUT_DIRECTION_RTL
            maxLines = 3
            setPadding(dp(16), dp(10), dp(16), dp(10))
            background = GradientDrawable().apply {
                setColor(Color.argb(232, 12, 16, 28))
                cornerRadius = dp(14).toFloat()
                setStroke(
                    dp(1).coerceAtLeast(1),
                    Color.argb(170, 70, 200, 255)
                )
            }
            text = subtitleText
        }

        val params = WindowManager.LayoutParams(
            (resources.displayMetrics.widthPixels - dp(32)).coerceAtLeast(dp(200)),
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            x = 0
            y = dp(76)
        }

        try {
            TexoDisplay.apply(params, this)
            windowManager.addView(subtitle, params)
            translatedSubtitleView = subtitle
            debugLog("TEXO: translated subtitle added")
        } catch (error: Throwable) {
            translatedSubtitleView = null
            debugLog("TEXO: translated subtitle failed: ${error.message}")
        }
    }

    // ---- caption window (subtitle modes 1 = bottom bar, 2 = free / draggable) ---------

    private fun removeCaptionInternal() {
        val v = captionView ?: return
        try {
            windowManager.removeView(v)
        } catch (_: Throwable) {
        }
        captionView = null
        captionParams = null
        captionMode = -1
    }

    private fun refreshCaption() {
        val view = overlayView
        val mode = view?.subsModeValue() ?: 0
        val text = view?.captionNow()?.trim().orEmpty()
        if (view == null || !wantVisible || !isShowing || !view.subsEnabled() || mode == 0 || text.isBlank()) {
            removeCaptionInternal()
            return
        }
        // Switching between modes needs a different window (touchable or not).
        if (captionView != null && captionMode != mode) removeCaptionInternal()
        val existing = captionView
        if (existing != null) {
            if (existing.text.toString() != text) existing.text = text
            return
        }

        val density = resources.displayMetrics.density
        fun dp(v: Int) = (v * density).toInt()
        val screenW = resources.displayMetrics.widthPixels
        val screenH = resources.displayMetrics.heightPixels
        val free = mode == 2

        val tv = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 17f
            gravity = Gravity.CENTER
            textAlignment = View.TEXT_ALIGNMENT_CENTER
            textDirection = View.TEXT_DIRECTION_FIRST_STRONG
            maxLines = 4
            setPadding(dp(16), dp(10), dp(16), dp(10))
            background = GradientDrawable().apply {
                setColor(Color.argb(if (free) 235 else 220, 10, 12, 20))
                cornerRadius = dp(14).toFloat()
                if (free) setStroke(dp(1).coerceAtLeast(1), Color.argb(190, 167, 139, 250))
            }
            this.text = text
        }

        val flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
            WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED or
            (if (free) WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
            else WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE)
        val width = (screenW - dp(if (free) 48 else 32)).coerceIn(dp(200), dp(560))
        val params = WindowManager.LayoutParams(
            width,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayType(),
            flags,
            PixelFormat.TRANSLUCENT,
        )
        if (free) {
            val prefs = getSharedPreferences("texo_overlay", Context.MODE_PRIVATE)
            params.gravity = Gravity.TOP or Gravity.START
            params.x = prefs.getInt("subs_free_x", (screenW - width) / 2)
            params.y = prefs.getInt("subs_free_y", (screenH * 0.55f).toInt())
            var downRawX = 0f
            var downRawY = 0f
            var startX = 0
            var startY = 0
            tv.setOnTouchListener { _, e ->
                when (e.actionMasked) {
                    android.view.MotionEvent.ACTION_DOWN -> {
                        downRawX = e.rawX
                        downRawY = e.rawY
                        startX = params.x
                        startY = params.y
                        true
                    }
                    android.view.MotionEvent.ACTION_MOVE -> {
                        params.x = (startX + (e.rawX - downRawX)).toInt().coerceIn(0, max(0, screenW - width))
                        params.y = (startY + (e.rawY - downRawY)).toInt().coerceIn(0, max(0, screenH - dp(60)))
                        try {
                            windowManager.updateViewLayout(tv, params)
                        } catch (_: Throwable) {
                        }
                        true
                    }
                    android.view.MotionEvent.ACTION_UP -> {
                        getSharedPreferences("texo_overlay", Context.MODE_PRIVATE).edit()
                            .putInt("subs_free_x", params.x).putInt("subs_free_y", params.y).apply()
                        true
                    }
                    else -> false
                }
            }
        } else {
            // Like the phone's own live caption: a bar above the navigation buttons.
            params.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            params.x = 0
            params.y = dp(28)
        }

        try {
            TexoDisplay.apply(params, this)
            windowManager.addView(tv, params)
            captionView = tv
            captionParams = params
            captionMode = mode
        } catch (error: Throwable) {
            captionView = null
            captionParams = null
            captionMode = -1
            debugLog("TEXO: caption failed: ${error.message}")
        }
    }

    private fun removeTranslatedSubtitleInternal() {
        val subtitle = translatedSubtitleView ?: return
        try {
            windowManager.removeView(subtitle)
        } catch (_: Throwable) {
        }
        translatedSubtitleView = null
    }

    // ---- notification ----------------------------------------------------------------------

    @Suppress("DEPRECATION")
    private fun legacyBuilder(): Notification.Builder = Notification.Builder(this)

    private fun buildNotification(): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channel = NotificationChannel(
                NOTIFICATION_CHANNEL_ID,
                "TEXO Live",
                NotificationManager.IMPORTANCE_LOW,
            )
            nm.createNotificationChannel(channel)
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val pending = if (launch != null) {
            PendingIntent.getActivity(
                this,
                0,
                launch,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        } else {
            null
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, NOTIFICATION_CHANNEL_ID)
        } else {
            legacyBuilder()
        }
        builder
            .setContentTitle("TEXO")
            .setContentText("Live")
            .setSmallIcon(applicationInfo.icon)
            .setOngoing(true)
        if (pending != null) builder.setContentIntent(pending)
        return builder.build()
    }
}
