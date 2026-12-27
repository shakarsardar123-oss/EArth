package com.texo.texo

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.TimeInterpolator
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PathMeasure
import android.graphics.PointF
import android.graphics.RadialGradient
import android.graphics.RectF
import android.graphics.Shader
import android.os.SystemClock
import android.text.Layout
import android.text.StaticLayout
import android.text.TextDirectionHeuristics
import android.text.TextPaint
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.animation.PathInterpolator
import android.view.View
import kotlin.math.PI
import kotlin.math.ceil
import kotlin.math.exp
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin

/**
 * TEXO overlay: a dark glass pill (emoji, voice ribbon, mic / mute / close),
 * a tools tray that opens after holding the pill for 2 seconds, and a
 * subtitles card. Everything is drawn on a Canvas; the Dart side only sends
 * state (mode, level, emoji, flags) through [applyState].
 */
class TexoOverlayView(context: Context) : View(context) {

    interface Listener {
        fun onAction(action: String)
    }

    var listener: Listener? = null

    private val density = resources.displayMetrics.density
    private fun dp(v: Float): Float = v * density

    // ---- state ---------------------------------------------------------------
    private var mode = 0 // 0 listening, 1 thinking, 2 speaking
    private var targetLevel = 0f
    private var level = 0f
    private var lastLevelAt = 0L
    private var emoji = "\uD83D\uDE42"
    private var emojiChangedAt = 0L
    private var micOff = false
    private var muted = false
    private var subsOn = false
    // 0 = under the pill (top), 1 = caption bar at the bottom, 2 = free (drag anywhere)
    private var subsMode = 0
    private var subsLong = false
    private var subsSwiping = false
    private var subsBaseX = 0f
    private fun topSubs(): Boolean = subsOn && subsMode == 0
    private var transOn = false
    private var guideOn = false
    private var ku = true
    private var youText = ""
    private var aiText = ""
    private var trayOpen = false
    private var pillHidden = false
    private var hiding = false
    private var downX = 0f
    private var downY = 0f

    private var pressedKey: String? = null
    private var holding = false
    private var holdStartAt = 0L
    private var liveStartAt = SystemClock.uptimeMillis()
    private val timerPaint = TextPaint(1).apply {
        typeface = android.graphics.Typeface.MONOSPACE
        isFakeBoldText = true
        textAlign = android.graphics.Paint.Align.RIGHT
    }

    private val t0 = SystemClock.uptimeMillis()
    private var lastFrame = t0

    // ---- open / close animation (grows out of the camera, shrinks back) ------
    private var appear = 0f // 0 = tucked into the camera, 1 = fully open
    private var appearAnim: ValueAnimator? = null
    private var closing = false
    private val openEase = PathInterpolator(0.16f, 1f, 0.3f, 1f)
    private val closeEase = PathInterpolator(0.5f, 0f, 0.75f, 0f)

    private fun runAppear(to: Float, ms: Long, ease: TimeInterpolator, onEnd: (() -> Unit)?) {
        appearAnim?.cancel()
        val a = ValueAnimator.ofFloat(appear, to)
        a.duration = ms
        a.interpolator = ease
        a.addUpdateListener {
            appear = it.animatedValue as Float
            postInvalidateOnAnimation()
        }
        a.addListener(object : AnimatorListenerAdapter() {
            private var cancelled = false
            override fun onAnimationCancel(animation: Animator) { cancelled = true }
            override fun onAnimationEnd(animation: Animator) {
                if (!cancelled) onEnd?.invoke()
            }
        })
        appearAnim = a
        a.start()
    }

    fun animateOut(onEnd: () -> Unit) {
        if (closing) { onEnd(); return }
        closing = true
        runAppear(0f, 380L, closeEase, onEnd)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        liveStartAt = SystemClock.uptimeMillis()
        appear = 0f
        closing = false
        runAppear(1f, 700L, openEase, null)
    }

    // ---- geometry (filled by layoutGeo) -------------------------------------------
    private val pillRect = RectF()
    private val emojiC = PointF()
    private var emojiR = 0f
    private val micC = PointF()
    private val spkC = PointF()
    private val closeC = PointF()
    private var btnR = 0f
    private val holdRect = RectF()
    private val trayRects = arrayOf(RectF(), RectF(), RectF(), RectF(), RectF())
    private val trayKeys = arrayOf("subs0", "subs1", "subs2", "trans", "guide")
    private val trayNamesKu = arrayOf("ژێرنووس: سەرەوە", "ژێرنووس: کاپشن", "ژێرنووس: ئازاد", "تەرجومەی شاشە", "ڕێنمایی")
    private val trayNamesEn = arrayOf("Subs: top", "Subs: caption", "Subs: free", "Translate screen", "Guide me")
    private val trayScale = FloatArray(5) { 1f }
    private val trayAlpha = FloatArray(5) { 1f }
    private var trayPos = 0f
    private var trayTarget = 0
    private var trayDrag = false
    private var trayDownInTray = false
    private var trayDownPos = 0f
    private val trayRect = RectF()
    private val subsRect = RectF()

    private var captionLayout: StaticLayout? = null
    private var captionBuilt = ""
    private val capPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }

    // Typewriter + scroll state for the caption plate under the pill.
    private var aiShown = ""            // the part of the answer typed out so far
    private val revealRunnable = Runnable { stepReveal() }
    private var capScroll = 0f
    private var capUserScrolled = false
    private var capFullH = 0f
    private var capVisH = 0f
    private var capDrag = false
    private var capDragY = 0f
    private var capSwapAt = 0L
    private val capBar = RectF()
    private var youLayout: StaticLayout? = null
    private var aiLayout: StaticLayout? = null
    private var layoutWidth = -1
    private var layoutDirty = true

    // ---- paints ---------------------------------------------------------------------
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val emojiPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val labelPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        textAlign = Paint.Align.CENTER
        color = Color.parseColor("#A9C7D6")
    }
    private val ip = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
        strokeWidth = 1.9f
    }
    private val ipText = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val tmpRect = RectF()
    private val tmpPath = Path()
    private val segPath = Path()
    private val arcA = RectF()
    private val arcB = RectF()

    // Shaders are expensive to create: keep the ones that only change when the
    // geometry or colours change (creating them every frame caused jank).
    private var waveEnv = FloatArray(0)
    private var waveEnvW = -1f
    private var waveShader: LinearGradient? = null
    private var waveShaderV = -1
    private var waveShaderL = 0f
    private var waveShaderR = 0f
    private var gfShader: LinearGradient? = null
    private var gfTop = 0f
    private var gfBottom = 0f
    private var gfC1 = 0
    private var gfC2 = 0
    private var emojiShader: RadialGradient? = null
    private var emojiShaderX = 0f
    private var emojiShaderY = 0f
    private var emojiShaderR = 0f
    private val trayShaders = arrayOfNulls<LinearGradient>(5)
    private val trayShaderRects = arrayOf(RectF(), RectF(), RectF(), RectF(), RectF())

    private val youPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.parseColor("#CCE6F7FF") }
    private val aiPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
    private val tagPaint = TextPaint(Paint.ANTI_ALIAS_FLAG).apply { isFakeBoldText = true }

    // TEXO: every state is blue; only the inactive state is grey.
    private val ringColors = intArrayOf(
        Color.parseColor("#22D3EE"),
        Color.parseColor("#22D3EE"),
        Color.parseColor("#22D3EE"),
        Color.parseColor("#8A8FA8"),
    )
    private val waveColors = arrayOf(
        intArrayOf(Color.parseColor("#22D3EE"), Color.parseColor("#3B82F6"), Color.parseColor("#BFF6FF")),
        intArrayOf(Color.parseColor("#BFF6FF"), Color.parseColor("#22D3EE"), Color.parseColor("#38BDF8"), Color.parseColor("#0891B2")),
        intArrayOf(Color.parseColor("#22D3EE"), Color.parseColor("#7AA7FF"), Color.parseColor("#3B82F6")),
        intArrayOf(Color.parseColor("#6B7090"), Color.parseColor("#6B7090")),
    )
    // k, speed, phase, amplitude, width (dp), alpha
    private val layers = arrayOf(
        floatArrayOf(0.06f, 1.6f, 0f, 1f, 2.2f, 1f),
        floatArrayOf(0.09f, -2.1f, 2f, 0.7f, 1.6f, 0.8f),
        floatArrayOf(0.045f, 1.1f, 4f, 0.5f, 1.3f, 0.6f),
    )

    companion object {
        private const val PILL_H = 52f
        private const val TRAY_H = 58f
        private const val GAP = 6f
        private const val PAD = 3f
        private const val HOLD_MS = 1000L
        private const val TRAY_IDLE_MS = 15000L
        private const val TRAY_STEP = 104f
        private const val TRAY_DRAG = 70f
        private const val SWIPE_DP = 36f
        private const val HANDLE_H = 22f
    }

    // ---- public API -------------------------------------------------------------------

    private var userBg: Int? = null
    private var userFg: Int? = null

    private fun applyPalette() {
        val bg = userBg ?: Color.parseColor("#FF07131F")
        val fg = TexoColors.readable(userFg ?: Color.WHITE, bg)
        capPaint.color = fg
        aiPaint.color = fg
        youPaint.color = withAlpha(fg, 0.8f)
        invalidate()
    }

    fun applyState(m: Map<*, *>) {
        (m["bgName"] as? String)?.let { n -> TexoColors.parse(n)?.let { userBg = it; applyPalette() } }
        (m["fgName"] as? String)?.let { n -> TexoColors.parse(n)?.let { userFg = it; applyPalette() } }
        (m["mode"] as? String)?.let {
            mode = when (it) {
                "thinking" -> 1
                "speaking" -> 2
                else -> 0
            }
        }
        (m["level"] as? Number)?.let {
            targetLevel = it.toFloat().coerceIn(0f, 1f)
            lastLevelAt = SystemClock.uptimeMillis()
        }
        (m["emoji"] as? String)?.let {
            if (it.isNotEmpty() && it != emoji) {
                emoji = it
                emojiChangedAt = SystemClock.uptimeMillis()
            }
        }
        (m["micOff"] as? Boolean)?.let { micOff = it }
        (m["muted"] as? Boolean)?.let { muted = it }
        (m["trans"] as? Boolean)?.let { transOn = it }
        (m["guide"] as? Boolean)?.let { guideOn = it }
        (m["lang"] as? String)?.let { ku = it != "en" }
        (m["liveStartMs"] as? Number)?.let {
            liveStartAt = SystemClock.uptimeMillis() - (System.currentTimeMillis() - it.toLong()).coerceAtLeast(0L)
        }
        var texts = false
        (m["you"] as? String)?.let {
            if (it != youText) {
                youText = it
                texts = true
            }
        }
        (m["ai"] as? String)?.let {
            if (it != aiText) {
                aiText = it
                texts = true
                startReveal()
            }
        }
        (m["subs"] as? Boolean)?.let {
            if (it != subsOn) {
                subsOn = it
                layoutDirty = true
                requestLayout()
            }
        }
        if (texts) {
            layoutDirty = true
            if (topSubs()) requestLayout()
        }
        invalidate()
    }

    fun subsEnabled(): Boolean = subsOn
    fun subsModeValue(): Int = subsMode
    fun captionNow(): String = captionText()

    fun setSubsMode(m: Int) {
        val v = ((m % 3) + 3) % 3
        if (v == subsMode) return
        subsMode = v
        layoutDirty = true
        requestLayout()
        invalidate()
    }

    fun toggleTray(): Boolean {
        setTray(!trayOpen)
        return trayOpen
    }

    // ---- measuring / geometry ------------------------------------------------------------

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        var h = 0f
        if (!pillHidden) {
            h = dp(PILL_H) + 2f * dp(PAD)
            if (trayOpen) h += dp(GAP + TRAY_H + 6f)
        } else {
            h = dp(HANDLE_H)
        }
        if (topSubs()) {
            val sh = subsHeight(w)
            if (sh > 0f) h += dp(GAP) + sh
        }
        setMeasuredDimension(w, max(1, ceil(h).toInt()))
    }

    /** What the caption shows: the assistant while it speaks, the user otherwise. */
    private fun captionText(): String = when {
        mode == 2 && aiShown.isNotBlank() -> aiShown
        mode != 2 && youText.isNotBlank() -> youText
        aiShown.isNotBlank() -> aiShown
        else -> youText
    }

    /** The answer appears word by word; a new answer starts from an empty plate. */
    private fun startReveal() {
        removeCallbacks(revealRunnable)
        if (aiText.isEmpty()) {
            aiShown = ""
            return
        }
        if (aiShown.isEmpty() || !aiText.startsWith(aiShown)) {
            aiShown = ""
            capScroll = 0f
            capUserScrolled = false
            capSwapAt = SystemClock.uptimeMillis()
        }
        post(revealRunnable)
    }

    private fun stepReveal() {
        if (aiShown.length >= aiText.length) return
        var i = aiShown.length
        while (i < aiText.length && (aiText[i] == ' ' || aiText[i] == '\n')) i++
        while (i < aiText.length && aiText[i] != ' ' && aiText[i] != '\n') i++
        aiShown = aiText.substring(0, i)
        layoutDirty = true
        if (topSubs()) requestLayout()
        invalidate()
        if (aiShown.length < aiText.length) postDelayed(revealRunnable, 45L)
    }

    /** Your words: 2 lines. The answer: 3 lines. The rest scrolls. */
    private fun visibleCapHeight(l: StaticLayout): Float {
        val maxLines = if (aiShown.isNotBlank() && captionText() == aiShown) 3 else 2
        return if (l.lineCount <= maxLines) l.height.toFloat()
        else l.getLineBottom(maxLines - 1).toFloat()
    }

    private fun ensureLayouts(w: Int) {
        val text = captionText()
        if (!layoutDirty && layoutWidth == w && text == captionBuilt) return
        layoutWidth = w
        layoutDirty = false
        captionBuilt = text
        val inner = max(40, (w - 2f * dp(PAD) - dp(28f)).toInt())
        capPaint.textSize = dp(14f)
        captionLayout =
            if (text.isBlank()) null
            else buildLayout(text, capPaint, inner, Layout.Alignment.ALIGN_CENTER, Int.MAX_VALUE)
    }

    private fun buildLayout(
        text: String,
        paint: TextPaint,
        width: Int,
        align: Layout.Alignment = Layout.Alignment.ALIGN_NORMAL,
        maxLines: Int = 4,
    ): StaticLayout {
        val b = StaticLayout.Builder.obtain(text, 0, text.length, paint, width)
            .setAlignment(align)
            .setTextDirection(TextDirectionHeuristics.FIRSTSTRONG_LTR)
            .setLineSpacing(0f, 1.25f)
        if (maxLines != Int.MAX_VALUE) {
            b.setMaxLines(maxLines).setEllipsize(android.text.TextUtils.TruncateAt.END)
        }
        return b.build()
    }

    private fun subsHeight(w: Int): Float {
        ensureLayouts(w)
        val l = captionLayout ?: return 0f
        return visibleCapHeight(l) + dp(16f)
    }

    private fun layoutGeo(w: Float) {
        val pad = dp(PAD)
        pillRect.set(pad, pad, w - pad, pad + dp(PILL_H))
        val cy = pillRect.centerY()
        emojiR = dp(17f)
        emojiC.set(pillRect.left + dp(8f) + emojiR, cy)
        btnR = dp(14f)
        closeC.set(pillRect.right - dp(8f) - btnR, cy)
        spkC.set(closeC.x - 2f * btnR - dp(6f), cy)
        micC.set(spkC.x - 2f * btnR - dp(6f), cy)
        holdRect.set(emojiC.x - emojiR, pillRect.top, micC.x - btnR - dp(4f), pillRect.bottom)
        if (trayOpen) {
            val top = pillRect.bottom + dp(GAP)
            trayRect.set(pad, top, w - pad, top + dp(TRAY_H))
            val bw = dp(88f)
            val bh = dp(46f)
            val tcy = trayRect.centerY()
            for (i in 0..4) {
                val d = i - trayPos
                val ad = kotlin.math.abs(d)
                val cx = trayRect.centerX() + d * dp(TRAY_STEP)
                trayRects[i].set(cx - bw / 2f, tcy - bh / 2f, cx + bw / 2f, tcy + bh / 2f)
                trayScale[i] = if (ad < 1f) 1.32f - 0.50f * ad else 0.82f - 0.16f * (min(ad, 2f) - 1f)
                trayAlpha[i] = (1f - 0.5f * ad).coerceIn(0.15f, 1f)
            }
        }
    }

    // ---- touch -----------------------------------------------------------------------------

    private fun trayHit(i: Int, x: Float, y: Float): Boolean {
        val r = trayRects[i]
        val sc = trayScale[i]
        return r.contains(r.centerX() + (x - r.centerX()) / sc, r.centerY() + (y - r.centerY()) / sc)
    }

    private fun hit(x: Float, y: Float): String? {
        if (pillHidden) return null
        val slop = btnR + dp(5f)
        if (hypot(x - micC.x, y - micC.y) <= slop) return "mic"
        if (hypot(x - spkC.x, y - spkC.y) <= slop) return "mute"
        if (hypot(x - closeC.x, y - closeC.y) <= slop) return "close"
        if (trayOpen) {
            val c0 = (trayPos + 0.5f).toInt().coerceIn(0, 4)
            if (trayHit(c0, x, y)) return trayKeys[c0]
            for (i in 0..4) if (trayHit(i, x, y)) return trayKeys[i]
        }
        if (holdRect.contains(x, y)) return "hold"
        return null
    }

    private val holdRunnable = Runnable {
        holding = false
        pressedKey = null
        performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
        if (trayOpen) {
            setTray(false)
            listener?.onAction("tray_close")
        } else {
            setTray(true)
            listener?.onAction("tray_open")
        }
    }
    private val trayHideRunnable = Runnable { setTray(false) }
    private fun cycleSubsMode(dir: Int) {
        subsMode = ((subsMode + dir) % 3 + 3) % 3
        if (!subsOn) subsOn = true
        performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
        layoutDirty = true
        requestLayout()
        invalidate()
        listener?.onAction("subsmode=" + subsMode)
        listener?.onAction("subs=1")
    }

    private fun setTray(open: Boolean) {
        removeCallbacks(trayHideRunnable)
        if (open == trayOpen) {
            if (open) postDelayed(trayHideRunnable, TRAY_IDLE_MS)
            return
        }
        trayOpen = open
        requestLayout()
        invalidate()
        if (open) postDelayed(trayHideRunnable, TRAY_IDLE_MS)
    }

    private fun cancelHold() {
        removeCallbacks(holdRunnable)
        holding = false
    }

    private fun hidePill() {
        if (hiding || pillHidden) return
        hiding = true
        cancelHold()
        pressedKey = null
        removeCallbacks(trayHideRunnable)
        trayOpen = false
        requestLayout()
        listener?.onAction("hide")
        // Shrinks back into the camera, then only a small handle stays so the
        // pill can always be pulled back down (or tapped).
        runAppear(0f, 320L, closeEase) {
            pillHidden = true
            hiding = false
            requestLayout()
            invalidate()
        }
    }

    private fun showPill() {
        hiding = false
        pillHidden = false
        requestLayout()
        invalidate()
        runAppear(1f, 520L, openEase, null)
        listener?.onAction("show")
    }

    private fun fire(key: String) {
        val ti = trayKeys.indexOf(key)
        if (ti >= 0 && ti != (trayPos + 0.5f).toInt().coerceIn(0, 4)) {
            // A side card: bring it to the front first.
            trayTarget = ti
            performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
            setTray(true)
            invalidate()
            return
        }
        when (key) {
            "mic" -> {
                micOff = !micOff
                listener?.onAction("mic=" + (if (micOff) "1" else "0"))
            }
            "mute" -> {
                muted = !muted
                listener?.onAction("mute=" + (if (muted) "1" else "0"))
            }
            "close" -> listener?.onAction("close")
            "subs0", "subs1", "subs2" -> {
                val m = key.substring(4).toInt()
                if (subsOn && subsMode == m) {
                    subsOn = false
                    layoutDirty = true
                    requestLayout()
                    listener?.onAction("subs=0")
                } else {
                    subsMode = m
                    subsOn = true
                    layoutDirty = true
                    requestLayout()
                    listener?.onAction("subsmode=" + m)
                    listener?.onAction("subs=1")
                }
                setTray(true)
            }
            "trans" -> {
                transOn = !transOn
                listener?.onAction("translate=" + (if (transOn) "1" else "0"))
                setTray(true)
            }
            "guide" -> {
                guideOn = !guideOn
                listener?.onAction("guide=" + (if (guideOn) "1" else "0"))
                setTray(true)
            }
        }
    }

    override fun onTouchEvent(e: MotionEvent): Boolean {
        layoutGeo(width.toFloat())
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (topSubs() && !pillHidden && capFullH > capVisH + 1f && subsRect.contains(e.x, e.y)) {
                    // Dragging on the caption scrolls it (up and down).
                    capDrag = true
                    capDragY = e.y
                    pressedKey = null
                    return true
                }
                val k = hit(e.x, e.y)
                pressedKey = k
                downX = e.x
                downY = e.y
                subsLong = false
                if (k == "hold") {
                    holding = true
                    holdStartAt = SystemClock.uptimeMillis()
                    postDelayed(holdRunnable, HOLD_MS)
                } else if (trayOpen) {
                    trayDownInTray = trayRect.contains(e.x, e.y)
                    trayDownPos = trayPos
                    trayDrag = false
                    setTray(true)
                }
                invalidate()
                return true
            }
            MotionEvent.ACTION_MOVE -> {
                if (capDrag) {
                    val d = e.y - capDragY
                    capDragY = e.y
                    val maxScroll = max(0f, capFullH - capVisH)
                    capScroll = (capScroll - d).coerceIn(0f, maxScroll)
                    capUserScrolled = capScroll < maxScroll - 2f
                    invalidate()
                    return true
                }
                if (trayOpen && trayDownInTray) {
                    val tdx = e.x - downX
                    if (trayDrag || kotlin.math.abs(tdx) > dp(10f)) {
                        trayDrag = true
                        cancelHold()
                        pressedKey = null
                        trayPos = (trayDownPos - tdx / dp(TRAY_DRAG)).coerceIn(0f, 4f)
                        setTray(true)
                        invalidate()
                        return true
                    }
                }
                val dy = e.y - downY
                if (!pillHidden && !hiding && dy < -dp(SWIPE_DP)) {
                    hidePill()
                    return true
                }
                if (pillHidden && dy > dp(SWIPE_DP)) {
                    showPill()
                    return true
                }
                // Swipe right / left on the subtitles button: next / previous mode.
                if (pressedKey == "subs" || subsSwiping) {
                    if (subsSwiping) return true // one step per swipe: lift the finger first
                    val dx = e.x - subsBaseX
                    if (kotlin.math.abs(dx) > dp(26f)) {
                        subsSwiping = true
                        subsLong = true
                        pressedKey = "subs"
                        cycleSubsMode(if (dx > 0f) 1 else -1)
                        return true
                    }
                }
                val k = hit(e.x, e.y)
                if (k != pressedKey) {
                    cancelHold()
                    pressedKey = null
                    invalidate()
                }
                return true
            }
            MotionEvent.ACTION_UP -> {
                if (capDrag) {
                    capDrag = false
                    return true
                }
                trayDownInTray = false
                if (trayDrag) {
                    trayDrag = false
                    trayTarget = (trayPos + 0.5f).toInt().coerceIn(0, 4)
                    cancelHold()
                    pressedKey = null
                    invalidate()
                    return true
                }
                val k = pressedKey
                cancelHold()
                pressedKey = null
                if (pillHidden) {
                    // A tap on the handle brings the pill back.
                    if (hypot(e.x - downX, e.y - downY) < dp(10f)) showPill()
                } else if (!hiding && !subsLong && k != null && k != "hold") {
                    fire(k)
                }
                subsLong = false
                subsSwiping = false
                invalidate()
                return true
            }
            MotionEvent.ACTION_CANCEL -> {
                trayDrag = false
                trayDownInTray = false
                capDrag = false
                cancelHold()
                pressedKey = null
                invalidate()
                return true
            }
        }
        return super.onTouchEvent(e)
    }

    override fun onDetachedFromWindow() {
        appearAnim?.cancel()
        removeCallbacks(holdRunnable)
        removeCallbacks(trayHideRunnable)
        removeCallbacks(revealRunnable)
        super.onDetachedFromWindow()
    }

    // ---- drawing ---------------------------------------------------------------------------

    private fun visual(): Int = if (mode == 0 && micOff) 3 else mode

    private fun withAlpha(color: Int, a: Float): Int =
        Color.argb((a.coerceIn(0f, 1f) * 255f).toInt(), Color.red(color), Color.green(color), Color.blue(color))

    private fun label(): String = when {
        mode == 0 && micOff -> if (ku) "مایک داخراوە" else "Mic is off"
        mode == 2 && muted -> if (ku) "بێدەنگە — ژێرنووس" else "Muted — subtitles"
        mode == 1 -> if (ku) "بیر دەکەمەوە..." else "Thinking..."
        mode == 2 -> if (ku) "قسە دەکەم..." else "Speaking..."
        else -> if (ku) "گوێم لێتە..." else "Listening..."
    }

    override fun onDraw(canvas: Canvas) {
        val now = SystemClock.uptimeMillis()
        val t = (now - t0) / 1000f
        val dt = min(0.05f, (now - lastFrame) / 1000f)
        lastFrame = now
        if (now - lastLevelAt > 1500L) targetLevel = 0f
        level += (targetLevel - level) * (1f - exp(-dt * (if (targetLevel > level) 14f else 6f)))

        val w = width.toFloat()
        if (trayOpen && !trayDrag) {
            val tdiff = trayTarget - trayPos
            trayPos = if (kotlin.math.abs(tdiff) < 0.002f) trayTarget.toFloat()
            else trayPos + tdiff * (1f - exp(-dt * 14f))
        }
        layoutGeo(w)
        if (!pillHidden) {
            val e = appear.coerceIn(0f, 1f)
            if (e < 0.999f) {
                val layer = canvas.saveLayerAlpha(
                    0f, 0f, w, height.toFloat(),
                    (min(1f, e * 2.2f) * 255f).toInt(),
                )
                canvas.translate(0f, -(1f - e) * dp(16f))
                canvas.scale(0.12f + 0.88f * e, 0.30f + 0.70f * e, w / 2f, pillRect.top)
                drawPill(canvas, t, now)
                if (trayOpen) drawTray(canvas)
                canvas.restoreToCount(layer)
            } else {
                drawPill(canvas, t, now)
                if (trayOpen) drawTray(canvas)
            }
        }
        if (pillHidden) drawHandle(canvas, w)
        if (topSubs()) drawSubs(canvas, w)
        // ~60 frames per second while the pill is on screen; when only the
        // handle / caption is shown nothing animates, so no redraw loop at all.
        if (!pillHidden) postInvalidateOnAnimation()
    }

    private fun drawHandle(c: Canvas, w: Float) {
        val barW = dp(44f)
        val barH = dp(6f)
        val cx = w / 2f
        val top = dp(6f)
        tmpRect.set(cx - barW / 2f, top, cx + barW / 2f, top + barH)
        tmpRect.inset(-dp(6f), -dp(3f))
        fill.shader = null
        fill.color = Color.parseColor("#E6000000")
        c.drawRoundRect(tmpRect, dp(9f), dp(9f), fill)
        tmpRect.set(cx - barW / 2f, top, cx + barW / 2f, top + barH)
        fill.color = Color.parseColor("#22D3EE")
        c.drawRoundRect(tmpRect, barH / 2f, barH / 2f, fill)
        fill.color = Color.WHITE
        c.drawCircle(cx, top + barH / 2f, barH * 0.75f, fill)
    }

    private fun gradientFill(r: RectF, top: Int, bottom: Int) {
        // An old, faded colour on this paint would fade the gradient too.
        fill.color = Color.BLACK
        var sh = gfShader
        if (sh == null || gfTop != r.top || gfBottom != r.bottom || gfC1 != top || gfC2 != bottom) {
            sh = LinearGradient(0f, r.top, 0f, r.bottom, top, bottom, Shader.TileMode.CLAMP)
            gfShader = sh
            gfTop = r.top
            gfBottom = r.bottom
            gfC1 = top
            gfC2 = bottom
        }
        fill.shader = sh
    }

    private fun drawPill(c: Canvas, t: Float, now: Long) {
        val v = visual()
        val r = pillRect.height() / 2f

        stroke.shader = null
        hudPanel(pillRect, dp(16f))
        gradientFill(pillRect, userBg ?: Color.parseColor("#F507182A"), userBg ?: Color.parseColor("#F5030911"))
        c.drawPath(hudPath, fill)
        fill.shader = null
        stroke.color = withAlpha(ringColors[v], 0.22f)
        stroke.strokeWidth = dp(5f)
        c.drawPath(hudPath, stroke)
        stroke.color = withAlpha(ringColors[v], 0.85f)
        stroke.strokeWidth = dp(1.2f)
        c.drawPath(hudPath, stroke)
        // Bright corner brackets.
        stroke.color = ringColors[v]
        stroke.strokeWidth = dp(2.4f)
        val k = dp(16f)
        val q = dp(9f)
        c.drawLine(pillRect.left, pillRect.top + k, pillRect.left + k, pillRect.top, stroke)
        c.drawLine(pillRect.left + k, pillRect.top, pillRect.left + k + q, pillRect.top, stroke)
        c.drawLine(pillRect.right, pillRect.bottom - k, pillRect.right - k, pillRect.bottom, stroke)
        c.drawLine(pillRect.right - k, pillRect.bottom, pillRect.right - k - q, pillRect.bottom, stroke)

        if (holding) {
            val prog = ((now - holdStartAt) / HOLD_MS.toFloat()).coerceIn(0f, 1f)
            tmpRect.set(pillRect)
            tmpRect.inset(-dp(2f), -dp(2f))
            val rr = tmpRect.height() / 2f
            tmpPath.reset()
            tmpPath.moveTo(tmpRect.centerX(), tmpRect.top)
            tmpPath.lineTo(tmpRect.right - rr, tmpRect.top)
            arcA.set(tmpRect.right - 2f * rr, tmpRect.top, tmpRect.right, tmpRect.bottom)
            tmpPath.arcTo(arcA, -90f, 180f)
            tmpPath.lineTo(tmpRect.left + rr, tmpRect.bottom)
            arcB.set(tmpRect.left, tmpRect.top, tmpRect.left + 2f * rr, tmpRect.bottom)
            tmpPath.arcTo(arcB, 90f, 180f)
            tmpPath.lineTo(tmpRect.centerX(), tmpRect.top)
            val pm = PathMeasure(tmpPath, false)
            segPath.reset()
            pm.getSegment(0f, pm.length * prog, segPath, true)
            stroke.color = Color.parseColor("#22D3EE")
            stroke.strokeWidth = dp(3f)
            c.drawPath(segPath, stroke)
        }

        drawEmoji(c, v, now)
        drawWave(c, v, t)
        drawTimer(c, now)

        val micBg = if (micOff) Color.parseColor("#33FF5A6E") else Color.parseColor("#295DD6FF")
        val micBorder = if (micOff) Color.parseColor("#80FF788C") else Color.parseColor("#735DD6FF")
        drawButton(c, micC, micBg, micBorder, pressedKey == "mic")
        drawMic(c, micC.x, micC.y, dp(15f), Color.WHITE, micOff)

        val spkBg = if (muted) Color.parseColor("#33FFB454") else Color.parseColor("#1AFFFFFF")
        val spkBorder = if (muted) Color.parseColor("#8CFFC46B") else Color.parseColor("#29FFFFFF")
        drawButton(c, spkC, spkBg, spkBorder, pressedKey == "mute")
        drawSpeaker(c, spkC.x, spkC.y, dp(15f), Color.WHITE, muted)

        drawButton(c, closeC, Color.parseColor("#33FF5A6E"), Color.parseColor("#80FF788C"), pressedKey == "close")
        drawClose(c, closeC.x, closeC.y, dp(13f), Color.parseColor("#FFD3DA"))
    }

    private fun drawTimer(c: Canvas, now: Long) {
        val sec = ((now - liveStartAt) / 1000L).coerceAtLeast(0L)
        val h = sec / 3600L
        val m = (sec % 3600L) / 60L
        val ss = sec % 60L
        val txt = if (h > 0L) "%d:%02d:%02d".format(h, m, ss) else "%02d:%02d".format(m, ss)
        timerPaint.textSize = dp(12f)
        val tw = timerPaint.measureText(txt)
        val right = micC.x - btnR - dp(7f)
        val cy = pillRect.centerY()
        tmpRect.set(right - tw - dp(8f), cy - dp(10f), right + dp(4f), cy + dp(10f))
        fill.shader = null
        fill.color = userBg ?: Color.parseColor("#FF07131F")
        c.drawRoundRect(tmpRect, dp(10f), dp(10f), fill)
        timerPaint.color = if (micOff) Color.parseColor("#FF6B7A") else Color.WHITE
        c.drawText(txt, right, cy + dp(4.2f), timerPaint)
    }

    private val hudPath = android.graphics.Path()

    private fun hudPanel(r: RectF, cut: Float) {
        hudPath.reset()
        hudPath.moveTo(r.left + cut, r.top)
        hudPath.lineTo(r.right - cut, r.top)
        hudPath.lineTo(r.right, r.top + cut)
        hudPath.lineTo(r.right, r.bottom - cut)
        hudPath.lineTo(r.right - cut, r.bottom)
        hudPath.lineTo(r.left + cut, r.bottom)
        hudPath.lineTo(r.left, r.bottom - cut)
        hudPath.lineTo(r.left, r.top + cut)
        hudPath.close()
    }

    private val reactorRect = RectF()
    private var coreShader: RadialGradient? = null
    private var coreX = 0f
    private var coreY = 0f
    private var coreR = 0f

    private fun drawReactor(c: Canvas, cx: Float, cy: Float, r: Float, color: Int, now: Long) {
        val t = now / 1000f
        val pulse = (sin(t * 2.4f) + 1f) / 2f
        stroke.shader = null
        // Halo that swells with the voice.
        fill.shader = null
        fill.color = withAlpha(color, 0.16f + 0.2f * level)
        c.drawCircle(cx, cy, r * (1.12f + 0.2f * level), fill)
        fill.color = Color.parseColor("#FF07182A")
        c.drawCircle(cx, cy, r, fill)
        // Outer dashed ring, turning.
        stroke.color = withAlpha(color, 0.9f)
        stroke.strokeWidth = dp(1.2f)
        reactorRect.set(cx - r, cy - r, cx + r, cy + r)
        for (i in 0 until 12) c.drawArc(reactorRect, t * 40f + i * 30f, 18f, false, stroke)
        // Segments turning the other way.
        stroke.color = withAlpha(color, 0.45f + 0.4f * level)
        stroke.strokeWidth = r * 0.2f
        reactorRect.set(cx - r * 0.72f, cy - r * 0.72f, cx + r * 0.72f, cy + r * 0.72f)
        for (i in 0 until 8) c.drawArc(reactorRect, -t * 28f + i * 45f, 34f, false, stroke)
        // Glowing core with the T mark.
        val core = r * 0.46f
        var sh = coreShader
        if (sh == null || coreX != cx || coreY != cy || coreR != core) {
            sh = RadialGradient(
                cx, cy, core, intArrayOf(Color.WHITE, Color.parseColor("#BFF6FF"), Color.parseColor("#0E7490")),
                floatArrayOf(0f, 0.45f, 1f), Shader.TileMode.CLAMP,
            )
            coreShader = sh
            coreX = cx
            coreY = cy
            coreR = core
        }
        fill.color = Color.BLACK
        fill.shader = sh
        c.drawCircle(cx, cy, core * (0.94f + 0.06f * pulse), fill)
        fill.shader = null
        stroke.color = Color.parseColor("#06222F")
        stroke.strokeWidth = r * 0.09f
        c.drawLine(cx - core * 0.45f, cy - core * 0.3f, cx + core * 0.45f, cy - core * 0.3f, stroke)
        c.drawLine(cx, cy - core * 0.3f, cx, cy + core * 0.48f, stroke)
    }

    private fun drawEmoji(c: Canvas, v: Int, now: Long) {
        val cx = emojiC.x
        val cy = emojiC.y
        val reaction = emoji in listOf(
            "\uD83D\uDE34", "\uD83E\uDD71", "\uD83D\uDCA4", "\uD83C\uDFC3", "\uD83D\uDCA8", "\uD83D\uDE80",
            "\uD83E\uDD29", "\uD83D\uDE03", "\uD83E\uDD73", "\uD83C\uDF1E", "\uD83E\uDD2B", "\uD83D\uDE36", "\uD83E\uDD10",
        )
        if (!reaction) {
            drawReactor(c, cx, cy, emojiR, ringColors[v], now)
            drawMutedBadge(c, cx, cy)
            return
        }
        var es = emojiShader
        if (es == null || emojiShaderX != cx || emojiShaderY != cy || emojiShaderR != emojiR) {
            es = RadialGradient(
                cx - emojiR * 0.3f, cy - emojiR * 0.4f, emojiR * 1.3f,
                withAlpha(Color.WHITE, 0.16f), withAlpha(Color.WHITE, 0.05f), Shader.TileMode.CLAMP,
            )
            emojiShader = es
            emojiShaderX = cx
            emojiShaderY = cy
            emojiShaderR = emojiR
        }
        fill.shader = es
        c.drawCircle(cx, cy, emojiR, fill)
        fill.shader = null
        stroke.shader = null
        stroke.color = withAlpha(ringColors[v], 0.22f)
        stroke.strokeWidth = dp(4f)
        c.drawCircle(cx, cy, emojiR, stroke)
        stroke.color = ringColors[v]
        stroke.strokeWidth = dp(2f)
        c.drawCircle(cx, cy, emojiR - dp(1f), stroke)

        val p = min(1f, (now - emojiChangedAt) / 550f)
        val tt = p - 1f
        val s = if (p >= 1f) 1f else 0.3f + 0.7f * (tt * tt * (3.5f * tt + 2.5f) + 1f)
        // Every face moves according to the state: it breathes while listening,
        // tilts while thinking, bounces with the voice while speaking, sways when
        // asleep, shakes when running and jumps when happy.
        val ts = now / 1000f
        var mx = 0f
        var my = 0f
        var rot = 0f
        var grow = 1f
        val sleepy = emoji == "\uD83D\uDE34" || emoji == "\uD83E\uDD71" || emoji == "\uD83D\uDCA4"
        val running = emoji == "\uD83C\uDFC3" || emoji == "\uD83D\uDCA8" || emoji == "\uD83D\uDE80"
        val joyful = emoji == "\uD83E\uDD29" || emoji == "\uD83D\uDE03" || emoji == "\uD83E\uDD73" || emoji == "\uD83C\uDF1E"
        if (!TexoFaces.supports(emoji)) when {
            sleepy -> {
                my = sin(ts * 1.1f) * dp(1.6f)
                rot = sin(ts * 0.9f) * 5f
                grow = 1f + 0.05f * sin(ts * 1.1f)
            }
            running -> {
                mx = sin(ts * 15f) * dp(2.6f)
                rot = sin(ts * 15f) * 6f
            }
            joyful -> {
                my = -kotlin.math.abs(sin(ts * 6f)) * dp(3.2f)
                grow = 1f + 0.08f * kotlin.math.abs(sin(ts * 6f))
            }
            v == 1 -> {
                rot = sin(ts * 5f) * 9f
                my = -kotlin.math.abs(sin(ts * 3f)) * dp(1.2f)
            }
            mode == 2 -> {
                grow = 1f + 0.14f * level + 0.04f * sin(ts * 9f)
                my = -level * dp(1.8f) * kotlin.math.abs(sin(ts * 7f))
            }
            else -> {
                my = sin(ts * 2.2f) * dp(1.1f)
                grow = 1f + 0.035f * sin(ts * 2.2f)
            }
        }
        c.save()
        c.translate(mx, my)
        c.rotate(rot, cx, cy)
        c.scale(s * grow, s * grow, cx, cy)
        val since = (now - emojiChangedAt) / 1000f
        if (!TexoFaces.draw(c, emoji, cx, cy, emojiR * 0.70f, since, ts, level)) {
            emojiPaint.textSize = dp(19f)
            val fm = emojiPaint.fontMetrics
            c.drawText(emoji, cx, cy - (fm.ascent + fm.descent) / 2f, emojiPaint)
        }
        c.restore()
        drawMutedBadge(c, cx, cy)
    }

    private fun drawMutedBadge(c: Canvas, cx: Float, cy: Float) {
        if (muted) {
            val bx = cx + emojiR * 0.72f
            val by = cy + emojiR * 0.72f
            fill.color = Color.parseColor("#FFB454")
            c.drawCircle(bx, by, dp(7f), fill)
            ip.color = Color.parseColor("#3A2300")
            ip.strokeWidth = dp(2f)
            c.drawLine(bx - dp(2.8f), by - dp(2.8f), bx + dp(2.8f), by + dp(2.8f), ip)
            ip.strokeWidth = 1.9f
        }
    }

    private val bars = FloatArray(32)
    private var barAt = 0L

    private fun drawWave(c: Canvas, v: Int, t: Float) {
        val wL = emojiC.x + emojiR + dp(10f)
        val wR = micC.x - btnR - dp(8f)
        val wW = wR - wL
        if (wW < dp(30f)) return
        val cy = pillRect.centerY() - dp(5f)
        val eff = when {
            v == 3 -> 0.02f
            v == 1 -> 0.16f + 0.05f * sin(t * 2.4f)
            else -> level
        } * (if (muted && mode == 2) 0.35f else 1f)
        val amp = dp(11f)
        val wDp = wW / density

        val step = SystemClock.uptimeMillis()
        if (step - barAt >= 60L) {
            barAt = step
            System.arraycopy(bars, 1, bars, 0, bars.size - 1)
            bars[bars.size - 1] = eff
        }
        stroke.shader = null
        stroke.strokeWidth = dp(2.4f)
        val gap = wW / bars.size
        for (i in bars.indices) {
            val h = dp(2f) + bars[i] * amp * 2f
            val x = wL + gap * (i + 0.5f)
            stroke.color = withAlpha(ringColors[v], 0.2f + 0.8f * i / bars.size)
            c.drawLine(x, cy - h / 2f, x, cy + h / 2f, stroke)
        }

        labelPaint.textSize = dp(10f)
        c.drawText(label(), (wL + wR) / 2f, pillRect.centerY() + dp(15f), labelPaint)
    }

    private fun drawButton(c: Canvas, p: PointF, bg: Int, border: Int, pressed: Boolean) {
        val r = if (pressed) btnR * 0.92f else btnR
        fill.shader = null
        fill.color = bg
        c.drawCircle(p.x, p.y, r * 0.8f, fill)
        stroke.shader = null
        stroke.color = border
        stroke.strokeWidth = r * 0.14f
        reactorRect.set(p.x - r * 0.93f, p.y - r * 0.93f, p.x + r * 0.93f, p.y + r * 0.93f)
        for (i in 0 until 8) c.drawArc(reactorRect, i * 45f + 4f, 37f, false, stroke)
        stroke.strokeWidth = dp(1f)
        c.drawCircle(p.x, p.y, r * 0.8f, stroke)
    }

    private inline fun icon(c: Canvas, cx: Float, cy: Float, size: Float, color: Int, block: () -> Unit) {
        c.save()
        c.translate(cx - size / 2f, cy - size / 2f)
        c.scale(size / 24f, size / 24f)
        ip.color = color
        ip.strokeWidth = 1.9f
        block()
        c.restore()
    }

    private fun drawMic(c: Canvas, cx: Float, cy: Float, size: Float, color: Int, off: Boolean) {
        icon(c, cx, cy, size, color) {
            tmpRect.set(9f, 3f, 15f, 15f)
            c.drawRoundRect(tmpRect, 3f, 3f, ip)
            tmpRect.set(5f, 4f, 19f, 18f)
            c.drawArc(tmpRect, 0f, 180f, false, ip)
            c.drawLine(12f, 18f, 12f, 21f, ip)
            if (off) {
                ip.color = Color.parseColor("#FF8FA0")
                ip.strokeWidth = 2.4f
                c.drawLine(4f, 4f, 20f, 20f, ip)
            }
        }
    }

    private fun drawSpeaker(c: Canvas, cx: Float, cy: Float, size: Float, color: Int, off: Boolean) {
        icon(c, cx, cy, size, color) {
            tmpPath.reset()
            tmpPath.moveTo(5f, 10f)
            tmpPath.lineTo(5f, 14f)
            tmpPath.lineTo(8f, 14f)
            tmpPath.lineTo(12f, 17.5f)
            tmpPath.lineTo(12f, 6.5f)
            tmpPath.lineTo(8f, 10f)
            tmpPath.close()
            c.drawPath(tmpPath, ip)
            if (!off) {
                tmpRect.set(12f - 4.5f, 12f - 4.5f, 12f + 4.5f, 12f + 4.5f)
                c.drawArc(tmpRect, -42f, 84f, false, ip)
                tmpRect.set(12f - 7.5f, 12f - 7.5f, 12f + 7.5f, 12f + 7.5f)
                c.drawArc(tmpRect, -42f, 84f, false, ip)
            } else {
                ip.color = Color.parseColor("#FFC46B")
                ip.strokeWidth = 2.4f
                c.drawLine(4f, 4f, 20f, 20f, ip)
            }
        }
    }

    private fun drawClose(c: Canvas, cx: Float, cy: Float, size: Float, color: Int) {
        icon(c, cx, cy, size, color) {
            ip.strokeWidth = 2.3f
            c.drawLine(6f, 6f, 18f, 18f, ip)
            c.drawLine(18f, 6f, 6f, 18f, ip)
        }
    }

    private fun drawTray(c: Canvas) {
        val rad = dp(20f)
        gradientFill(trayRect, Color.parseColor("#FF07131F"), Color.parseColor("#FF030911"))
        c.drawRoundRect(trayRect, rad, rad, fill)
        fill.shader = null
        stroke.shader = null
        stroke.color = withAlpha(Color.WHITE, 0.14f)
        stroke.strokeWidth = dp(1f)
        c.drawRoundRect(trayRect, rad, rad, stroke)

        val c0 = (trayPos + 0.5f).toInt().coerceIn(0, 4)
        val traySv = c.save()
        c.clipRect(trayRect.left, trayRect.top - dp(10f), trayRect.right, trayRect.bottom + dp(10f))
        for (i in 0 until c0) drawTrayCard(c, i)
        for (i in 4 downTo c0 + 1) drawTrayCard(c, i)
        drawTrayCard(c, c0)
        c.restoreToCount(traySv)

        for (d in 0..4) {
            fill.shader = null
            fill.color = withAlpha(Color.WHITE, if (d == c0) 0.95f else 0.28f)
            c.drawCircle(trayRect.centerX() + (d - 2) * dp(7f), trayRect.bottom - dp(3f), dp(1.6f), fill)
        }
        labelPaint.isFakeBoldText = false
        labelPaint.color = Color.parseColor("#A9C7D6")
    }

    private fun drawTrayCard(c: Canvas, i: Int) {
        val r = trayRects[i]
        val on = when (i) {
            0, 1, 2 -> subsOn && subsMode == i
            3 -> transOn
            else -> guideOn
        }
        val pressed = pressedKey == trayKeys[i]
        val sv = c.saveLayerAlpha(
            r.left - dp(24f), r.top - dp(10f), r.right + dp(24f), r.bottom + dp(10f),
            (trayAlpha[i] * 255f).toInt(),
        )
        c.scale(trayScale[i], trayScale[i], r.centerX(), r.centerY())
        tmpRect.set(r)
        if (pressed) tmpRect.inset(dp(2f), dp(2f))
        if (on) {
            var ts = trayShaders[i]
            if (ts == null || trayShaderRects[i] != tmpRect) {
                ts = LinearGradient(
                    tmpRect.left, tmpRect.top, tmpRect.right, tmpRect.bottom,
                    Color.parseColor("#8C0891B2"), Color.parseColor("#4D22D3EE"), Shader.TileMode.CLAMP,
                )
                trayShaders[i] = ts
                trayShaderRects[i].set(tmpRect)
            }
            fill.shader = ts
        } else {
            fill.shader = null
            fill.color = Color.parseColor("#12FFFFFF")
        }
        c.drawRoundRect(tmpRect, dp(14f), dp(14f), fill)
        fill.shader = null
        stroke.color = if (on) Color.parseColor("#E622D3EE") else withAlpha(Color.WHITE, 0.14f)
        c.drawRoundRect(tmpRect, dp(14f), dp(14f), stroke)

        val fg = if (on) Color.WHITE else Color.parseColor("#CFEFF7")
        val ix = r.centerX()
        val iy = r.top + dp(15f)
        when (i) {
            0, 1, 2 -> drawSubsModeIcon(c, ix, iy, dp(18f), fg, i)
            3 -> drawTransIcon(c, ix, iy, dp(18f), fg)
            else -> drawGuideIcon(c, ix, iy, dp(18f), fg)
        }
        labelPaint.textSize = dp(10f)
        labelPaint.isFakeBoldText = true
        labelPaint.color = fg
        c.drawText(if (ku) trayNamesKu[i] else trayNamesEn[i], r.centerX(), r.bottom - dp(8f), labelPaint)
        c.restoreToCount(sv)
    }

    // One icon per subtitle mode, so the button itself tells where the text will be.
    private fun drawSubsModeIcon(c: Canvas, cx: Float, cy: Float, size: Float, color: Int, mode: Int = subsMode) {
        icon(c, cx, cy, size, color) {
            when (mode) {
                0 -> { // text under the pill, at the top
                    tmpRect.set(6f, 3f, 18f, 8f)
                    c.drawRoundRect(tmpRect, 2.5f, 2.5f, ip)
                    c.drawLine(5f, 13f, 19f, 13f, ip)
                    c.drawLine(8f, 18f, 16f, 18f, ip)
                }
                1 -> { // caption bar at the bottom
                    tmpRect.set(3f, 12f, 21f, 21f)
                    c.drawRoundRect(tmpRect, 3f, 3f, ip)
                    c.drawLine(7f, 16.5f, 11f, 16.5f, ip)
                    c.drawLine(13f, 16.5f, 17f, 16.5f, ip)
                    c.drawLine(8f, 5f, 16f, 5f, ip)
                }
                else -> { // free: drag anywhere
                    c.drawLine(12f, 3f, 12f, 21f, ip)
                    c.drawLine(3f, 12f, 21f, 12f, ip)
                    c.drawLine(12f, 3f, 9.5f, 5.8f, ip)
                    c.drawLine(12f, 3f, 14.5f, 5.8f, ip)
                    c.drawLine(12f, 21f, 9.5f, 18.2f, ip)
                    c.drawLine(12f, 21f, 14.5f, 18.2f, ip)
                    c.drawLine(3f, 12f, 5.8f, 9.5f, ip)
                    c.drawLine(3f, 12f, 5.8f, 14.5f, ip)
                    c.drawLine(21f, 12f, 18.2f, 9.5f, ip)
                    c.drawLine(21f, 12f, 18.2f, 14.5f, ip)
                }
            }
        }
    }

    private fun drawSubsIcon(c: Canvas, cx: Float, cy: Float, size: Float, color: Int) {
        icon(c, cx, cy, size, color) {
            tmpRect.set(3f, 5f, 21f, 19f)
            c.drawRoundRect(tmpRect, 3.5f, 3.5f, ip)
            c.drawLine(7f, 10.5f, 11f, 10.5f, ip)
            c.drawLine(13f, 10.5f, 17f, 10.5f, ip)
            c.drawLine(7f, 14f, 9.5f, 14f, ip)
            c.drawLine(12f, 14f, 17f, 14f, ip)
        }
    }

    private fun drawTransIcon(c: Canvas, cx: Float, cy: Float, size: Float, color: Int) {
        icon(c, cx, cy, size, color) {
            ipText.color = color
            ipText.isFakeBoldText = true
            ipText.textSize = 13f
            c.drawText("ک", 7.5f, 11.5f, ipText)
            ipText.textSize = 12f
            c.drawText("A", 16.5f, 19.5f, ipText)
            tmpRect.set(3f, 3f, 21f, 21f)
            c.drawArc(tmpRect, 200f, 70f, false, ip)
        }
    }

    private fun drawGuideIcon(c: Canvas, cx: Float, cy: Float, size: Float, color: Int) {
        icon(c, cx, cy, size, color) {
            c.drawCircle(6f, 18f, 2.2f, ip)
            c.drawCircle(18f, 6f, 2.2f, ip)
            tmpPath.reset()
            tmpPath.moveTo(8f, 17.5f)
            tmpPath.cubicTo(14f, 17.5f, 10f, 6.5f, 16f, 6.3f)
            c.drawPath(tmpPath, ip)
        }
    }

    private fun drawSubs(c: Canvas, w: Float) {
        ensureLayouts(w.toInt())
        val l = captionLayout ?: return
        var top = if (pillHidden) dp(HANDLE_H) + dp(GAP) else pillRect.bottom + dp(GAP)
        if (!pillHidden && trayOpen) top = trayRect.bottom + dp(GAP)

        val visH = visibleCapHeight(l)
        capFullH = l.height.toFloat()
        capVisH = visH
        val maxScroll = max(0f, capFullH - visH)
        // Follow the newest line while text is arriving, unless the user scrolled up.
        if (!capUserScrolled) capScroll = maxScroll
        capScroll = capScroll.coerceIn(0f, maxScroll)

        val h = visH + dp(16f)
        // The plate is only as wide as the text, so it reads like a caption.
        var tw = 0f
        for (i in 0 until l.lineCount) tw = max(tw, l.getLineWidth(i))
        val plateW = min(w - 2f * dp(PAD), tw + dp(28f))
        val left = (w - plateW) / 2f

        // New text fades and slides in.
        val age = SystemClock.uptimeMillis() - capSwapAt
        val p = (age / 260f).coerceIn(0f, 1f)
        val slide = (1f - p) * dp(8f)
        subsRect.set(left, top + slide, left + plateW, top + slide + h)

        val rad = dp(14f)
        fill.shader = null
        fill.color = Color.parseColor("#E6000000")
        fill.alpha = (230f * p).toInt()
        c.drawRoundRect(subsRect, rad, rad, fill)
        fill.alpha = 255

        c.save()
        c.clipRect(subsRect.left + dp(6f), subsRect.top + dp(8f), subsRect.right - dp(6f), subsRect.top + dp(8f) + visH)
        c.translate(subsRect.centerX() - l.width / 2f, subsRect.top + dp(8f) - capScroll)
        capPaint.alpha = (255f * p).toInt()
        l.draw(c)
        capPaint.alpha = 255
        c.restore()

        // A thin scroll bar when there is more text than the plate shows.
        if (maxScroll > 1f) {
            val trackH = visH
            val barH = max(dp(14f), trackH * (visH / capFullH))
            val barTop = subsRect.top + dp(8f) + (trackH - barH) * (capScroll / maxScroll)
            capBar.set(subsRect.right - dp(7f), barTop, subsRect.right - dp(4f), barTop + barH)
            fill.color = withAlpha(Color.WHITE, 0.35f)
            c.drawRoundRect(capBar, dp(2f), dp(2f), fill)
        }
        if (p < 1f) postInvalidateOnAnimation()
    }
}
