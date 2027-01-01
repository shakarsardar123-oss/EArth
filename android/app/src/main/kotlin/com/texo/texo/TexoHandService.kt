package com.texo.texo

import android.accessibilityservice.GestureDescription
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import kotlin.math.hypot

class TexoHandService : Service() {
    private var engine: HandEngine? = null
    private var cursor: View? = null
    private var windows: WindowManager? = null
    private var params: WindowManager.LayoutParams? = null
    private val main = Handler(Looper.getMainLooper())
    private var x = 300f
    private var y = 600f
    private var pinched = false
    private var clicked = false
    private var holdX = Float.NaN
    private var holdY = 0f
    private var lastSwipe = 0L
    private var bothSince = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "stop") {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(
                NotificationChannel("hand", "TEXO hand", NotificationManager.IMPORTANCE_LOW))
            val stop = PendingIntent.getService(
                this, 1, Intent(this, TexoHandService::class.java).setAction("stop"),
                PendingIntent.FLAG_IMMUTABLE)
            val note = Notification.Builder(this, "hand")
                .setSmallIcon(applicationInfo.icon)
                .setContentTitle("دۆخی کۆنتڕۆڵ چالاکە")
                .addAction(Notification.Action.Builder(null, "وەستاندن", stop).build())
                .build()
            startForeground(77, note, ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA)
            if (engine == null) main.postDelayed({ begin() }, 700)
        } catch (e: Exception) {
            android.util.Log.w("TexoHand", "start failed", e)
            stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun begin() {
        val access = TexoAccessibilityService.instance
        if (access == null) {
            stopSelf()
            return
        }
        val view = object : View(access) {
            private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
            override fun onDraw(canvas: Canvas) {
                val c = width / 2f
                val spin = (SystemClock.uptimeMillis() % 3600) / 10f
                fun ring(r: Float, stroke: Float, n: Int, sweep: Float, turn: Float, color: Int) {
                    paint.style = Paint.Style.STROKE
                    paint.strokeWidth = stroke
                    paint.color = color
                    for (i in 0 until n) {
                        canvas.drawArc(c - r, c - r, c + r, c + r, turn + i * 360f / n, sweep, false, paint)
                    }
                }
                val blue = Color.rgb(30, 123, 255)
                val yellow = Color.rgb(255, 210, 63)
                val tint = if (pinched) yellow else blue
                val k = if (pinched) 0.65f else 1f
                ring(c * 0.92f * k, 4f, 36, 4f, spin, tint)
                ring(c * 0.70f * k, 8f, 3, 80f, -spin * 2, tint)
                ring(c * 0.48f * k, 6f, 8, 24f, spin * 3, yellow)
                ring(c * 0.28f * k, 6f, 2, 130f, -spin, blue)
                paint.style = Paint.Style.FILL
                paint.color = Color.WHITE
                canvas.drawCircle(c, c, 8f, paint)
            }
        }
        val layout = WindowManager.LayoutParams(
            150, 150, WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT)
        layout.gravity = Gravity.TOP or Gravity.START
        windows = access.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        x = resources.displayMetrics.widthPixels / 2f
        y = resources.displayMetrics.heightPixels / 2f
        layout.x = x.toInt() - 75
        layout.y = y.toInt() - 75
        windows?.addView(view, layout)
        arrive(access)
        cursor = view
        params = layout
        engine = HandEngine(this, null).also {
            it.listener = { hands, sides, w, h -> frame(hands, sides, w, h) }
            it.onListen(null, null)
        }
    }

    private fun frame(hands: List<DoubleArray>, sides: List<String>, w: Int, h: Int) {
        val view = cursor ?: return
        if (hands.size > 1 &&
            hypot(hands[0][0] - hands[1][0], hands[0][1] - hands[1][1]) < 0.25) {
            val now = SystemClock.uptimeMillis()
            if (bothSince == 0L) bothSince = now
            if (now - bothSince > 500) stopSelf()
            return
        }
        bothSince = 0L
        val p = hands.getOrNull(sides.indexOf("Right")) ?: run {
            holdX = Float.NaN
            return
        }
        fun dist(a: Int, b: Int) =
            hypot((p[a * 2] - p[b * 2]) * w, (p[a * 2 + 1] - p[b * 2 + 1]) * h)
        val size = maxOf(dist(0, 9), 1.0)
        val folded = intArrayOf(12, 16, 20).all { dist(0, it) < dist(0, it - 2) * 1.15 }
        if (!folded) {
            pinched = false
            holdX = Float.NaN
            view.invalidate()
            return
        }
        val ratio = dist(4, 8) / size
        val touch = ratio < (if (pinched) 0.36 else 0.26)
        if (!touch && ratio > 0.4) {
            val metrics = resources.displayMetrics
            val tx = ((1 - (p[8] + p[16]) / 2 - 0.2) / 0.6).coerceIn(0.0, 1.0) * metrics.widthPixels
            val ty = (((p[9] + p[17]) / 2 - 0.2) / 0.6).coerceIn(0.0, 1.0) * metrics.heightPixels
            // Small moves stay smooth; big moves follow at once.
            val speed = (0.55f + hypot(tx - x, ty - y).toFloat() / 500f).coerceAtMost(0.95f)
            x += (tx.toFloat() - x) * speed
            y += (ty.toFloat() - y) * speed
            params?.let {
                it.x = x.toInt() - 75
                it.y = y.toInt() - 75
                windows?.updateViewLayout(view, it)
            }
        }
        if (ratio > 0.45) clicked = false
        if (touch && !pinched) {
            tap()
            clicked = true
        }
        // Thumb and index loosely closed, then move the hand: scroll.
        drag(p, !touch && !clicked && ratio < 0.36 && dist(4, 5) > size * 0.35)
        pinched = touch
        view.invalidate()
    }

    private fun arrive(context: Context) {
        val manager = windows ?: return
        var t = 0f
        val view = object : View(context) {
            private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
            override fun onDraw(canvas: Canvas) {
                val left = (1 - t) * (1 - t) * (1 - t)
                val cx = width / 2f
                val cy = height / 2f
                paint.style = Paint.Style.STROKE
                for (i in 0 until 12) {
                    val angle = Math.toRadians(i * 30.0)
                    val far = left * height * 0.7f
                    val px = cx + (Math.cos(angle) * far).toFloat()
                    val py = cy + (Math.sin(angle) * far).toFloat()
                    val r = 50f + (i % 3) * 22f + left * 120f
                    paint.strokeWidth = 6f + (i % 3) * 3f
                    paint.color = if (i % 4 == 0) Color.rgb(255, 210, 63) else Color.rgb(56, 182, 255)
                    paint.alpha = (255 * (1 - t * t * t)).toInt()
                    canvas.drawArc(px - r, py - r, px + r, py + r, i * 30f + t * 360f, 24f, false, paint)
                }
            }
        }
        val full = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE,
            PixelFormat.TRANSLUCENT)
        manager.addView(view, full)
        android.animation.ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 900
            addUpdateListener {
                t = it.animatedValue as Float
                view.invalidate()
            }
            start()
        }
        main.postDelayed({ if (view.isAttachedToWindow) manager.removeView(view) }, 950)
    }

    private fun drag(p: DoubleArray, holding: Boolean) {
        if (!holding) {
            holdX = Float.NaN
            return
        }
        val metrics = resources.displayMetrics
        val px = ((1 - p[18] - 0.2) / 0.6).toFloat() * metrics.widthPixels
        val py = ((p[19] - 0.2) / 0.6).toFloat() * metrics.heightPixels
        if (holdX.isNaN()) {
            holdX = px
            holdY = py
            return
        }
        val dx = px - holdX
        val dy = py - holdY
        val now = SystemClock.uptimeMillis()
        if (hypot(dx, dy) < metrics.widthPixels * 0.08f || now - lastSwipe < 350) return
        val path = Path()
        path.moveTo(x, y)
        path.lineTo(
            (x + dx * 2).coerceIn(1f, metrics.widthPixels - 1f),
            (y + dy * 2).coerceIn(1f, metrics.heightPixels - 1f)
        )
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, 250))
            .build()
        TexoAccessibilityService.instance?.dispatchGesture(gesture, null, null)
        holdX = px
        holdY = py
        lastSwipe = now
    }

    private fun tap() {
        val path = Path()
        path.moveTo(x, y)
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0, 50))
            .build()
        TexoAccessibilityService.instance?.dispatchGesture(gesture, null, null)
    }

    override fun onDestroy() {
        main.removeCallbacksAndMessages(null)
        engine?.listener = null
        engine?.onCancel(null)
        engine = null
        cursor?.let { windows?.removeView(it) }
        cursor = null
        super.onDestroy()
    }
}
