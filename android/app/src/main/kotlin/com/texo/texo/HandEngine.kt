package com.texo.texo

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.ImageFormat
import android.hardware.camera2.*
import android.media.Image
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.util.Range
import com.google.mediapipe.framework.image.BitmapImageBuilder
import com.google.mediapipe.tasks.core.BaseOptions
import com.google.mediapipe.tasks.core.Delegate
import com.google.mediapipe.tasks.vision.core.RunningMode
import com.google.mediapipe.tasks.vision.handlandmarker.HandLandmarker
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class HandEngine(private val activity: Context, messenger: BinaryMessenger?) :
    EventChannel.StreamHandler {

    private var sink: EventChannel.EventSink? = null
    private val main = Handler(android.os.Looper.getMainLooper())
    var listener: ((List<DoubleArray>, List<String>, Int, Int) -> Unit)? = null
    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private var camera: CameraDevice? = null
    private var reader: ImageReader? = null
    private var landmarker: HandLandmarker? = null
    private var engine = "CPU"
    private var rotation = 270
    private var lastTime = 0L
    @Volatile private var light = 128
    @Volatile private var width = 480
    @Volatile private var height = 640

    @Volatile private var active = false
    @Volatile private var frameCount = 0
    @Volatile private var resultCount = 0
    @Volatile private var handCount = 0
    private var session: CameraCaptureSession? = null
    private var request: CaptureRequest.Builder? = null
    private var torch = false
    private var hasFlash = false

    private fun log(msg: String) = TexoLog.log(activity, "hand: $msg")

    private val reopen = Runnable {
        if (active) {
            release()
            waitForCamera()
        }
    }

    private val tick: Runnable = object : Runnable {
        override fun run() {
            if (!active) return
            log("stats frames=$frameCount results=$resultCount withHand=$handCount light=$light torch=$torch open=${camera != null}")
            if (camera != null && frameCount == 0) retry("no frames in 5s")
            frameCount = 0
            resultCount = 0
            handCount = 0
            handler?.postDelayed(this, 5000)
        }
    }

    private fun retry(why: String) {
        log("retry: $why")
        if (!active) return
        handler?.removeCallbacks(reopen)
        handler?.postDelayed(reopen, 2000)
    }

    private fun release() {
        session = null
        request = null
        camera?.close()
        camera = null
        reader?.close()
        reader = null
    }

    private fun applyTorch() {
        val r = request ?: return
        val s = session ?: return
        try {
            r.set(
                CaptureRequest.FLASH_MODE,
                if (torch && hasFlash) CaptureRequest.FLASH_MODE_TORCH else CaptureRequest.FLASH_MODE_OFF
            )
            s.setRepeatingRequest(r.build(), null, handler)
            log("torch=$torch hasFlash=$hasFlash")
        } catch (e: Exception) {
            log("torch failed: $e")
        }
    }

    init {
        if (messenger != null) {
            EventChannel(messenger, "hand/frames").setStreamHandler(this)
            MethodChannel(messenger, "hand/light").setMethodCallHandler { call, result ->
                val on = call.arguments == true
                handler?.post {
                    torch = on
                    applyTorch()
                }
                result.success(null)
            }
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        active = true
        log("start source=${if (events == null) "service" else "screen"}")
        // Only one engine may own the front camera.
        if (events != null) activity.stopService(Intent(activity, TexoHandService::class.java))
        if (activity.checkSelfPermission(android.Manifest.permission.CAMERA) != 0) {
            (activity as? Activity)?.requestPermissions(arrayOf(android.Manifest.permission.CAMERA), 71)
        }
        val t = HandlerThread("hand-engine").also { it.start() }
        thread = t
        handler = Handler(t.looper)
        handler?.post {
            try {
                landmarker = try {
                    create(Delegate.GPU).also { engine = "GPU" }
                } catch (e: Exception) {
                    create(Delegate.CPU)
                }
                log("model ready engine=$engine")
                waitForCamera()
                handler?.postDelayed(tick, 5000)
            } catch (e: Exception) {
                fail(e)
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        active = false
        log("stop")
        val old = thread
        handler?.post {
            handler?.removeCallbacks(tick)
            handler?.removeCallbacks(reopen)
            torch = false
            release()
            landmarker?.close()
            landmarker = null
            old?.quitSafely()
        }
    }

    private fun waitForCamera() {
        val granted = activity.checkSelfPermission(android.Manifest.permission.CAMERA) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED
        if (!granted) {
            handler?.postDelayed({ waitForCamera() }, 500)
            return
        }
        try {
            openCamera()
        } catch (e: Exception) {
            fail(e)
            retry("open failed")
        }
    }

    private val previous = HashMap<String, DoubleArray>()

    private fun smooth(side: String, now: DoubleArray) {
        val old = previous[side]
        if (old != null && old.size == now.size) {
            for (i in now.indices) {
                val change = now[i] - old[i]
                val weight = (0.35 + Math.abs(change) * 25).coerceAtMost(1.0)
                now[i] = old[i] + weight * change
            }
        }
        previous[side] = now.copyOf()
    }

    private fun fail(e: Exception) {
        log("error: $e")
        main.post { sink?.error("hand", e.message, null) }
    }

    private fun create(delegate: Delegate): HandLandmarker {
        val base = BaseOptions.builder()
            .setModelAssetPath("hand_landmarker.task")
            .setDelegate(delegate)
            .build()
        val options = HandLandmarker.HandLandmarkerOptions.builder()
            .setBaseOptions(base)
            .setRunningMode(RunningMode.LIVE_STREAM)
            .setNumHands(2)
            .setMinHandDetectionConfidence(0.6f)
            .setMinHandPresenceConfidence(0.6f)
            .setMinTrackingConfidence(0.6f)
            .setResultListener { result, _ ->
                resultCount++
                if (result.landmarks().isNotEmpty()) handCount++
                val hands = result.landmarks().map { hand ->
                    val out = DoubleArray(hand.size * 2)
                    hand.forEachIndexed { i, p ->
                        out[i * 2] = p.x().toDouble()
                        out[i * 2 + 1] = p.y().toDouble()
                    }
                    out
                }
                val sides = result.handedness().map { it.first().categoryName() }
                hands.forEachIndexed { i, h -> smooth(sides.getOrElse(i) { "?" }, h) }
                main.post { listener?.invoke(hands, sides, width, height) }
                val data = mapOf(
                    "hands" to hands, "sides" to sides, "engine" to engine,
                    "w" to width, "h" to height, "light" to light
                )
                main.post { sink?.success(data) }
            }
            .setErrorListener { e -> fail(e) }
            .build()
        return HandLandmarker.createFromOptions(activity, options)
    }

    @SuppressLint("MissingPermission")
    private fun openCamera() {
        val manager = activity.getSystemService(Context.CAMERA_SERVICE) as CameraManager
        val id = manager.cameraIdList.first {
            manager.getCameraCharacteristics(it)
                .get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_FRONT
        }
        val info = manager.getCameraCharacteristics(id)
        rotation = info.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 270
        hasFlash = info.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
        log("camera id=$id rotation=$rotation hasFlash=$hasFlash")
        val fps: Range<Int>? = info.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)
            ?.maxByOrNull { it.upper * 1000 + it.lower }
        val images = ImageReader.newInstance(640, 480, ImageFormat.YUV_420_888, 2)
        reader = images
        images.setOnImageAvailableListener({ source ->
            val image = source.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
                frameCount++
                val bitmap = convert(image)
                val now = maxOf(SystemClock.uptimeMillis(), lastTime + 1)
                lastTime = now
                landmarker?.detectAsync(BitmapImageBuilder(bitmap).build(), now)
            } catch (e: Exception) {
                fail(e)
            } finally {
                image.close()
            }
        }, handler)

        manager.openCamera(id, object : CameraDevice.StateCallback() {
            override fun onOpened(device: CameraDevice) {
                camera = device
                log("camera opened")
                @Suppress("DEPRECATION")
                device.createCaptureSession(
                    listOf(images.surface),
                    object : CameraCaptureSession.StateCallback() {
                        override fun onConfigured(session: CameraCaptureSession) {
                            try {
                                val request = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
                                request.addTarget(images.surface)
                                if (fps != null) {
                                    request.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, fps)
                                }
                                session.setRepeatingRequest(request.build(), null, handler)
                                this@HandEngine.session = session
                                this@HandEngine.request = request
                                applyTorch()
                            } catch (e: Exception) {
                                fail(e)
                            }
                        }

                        override fun onConfigureFailed(session: CameraCaptureSession) {
                            fail(Exception("camera session failed"))
                        }
                    },
                    handler
                )
            }

            override fun onDisconnected(device: CameraDevice) {
                device.close()
                if (camera == null || camera == device) {
                    camera = null
                    retry("camera disconnected")
                }
            }

            override fun onError(device: CameraDevice, error: Int) {
                device.close()
                fail(Exception("camera error $error"))
                if (camera == null || camera == device) {
                    camera = null
                    retry("camera error")
                }
            }
        }, handler)
    }

    private fun convert(image: Image): Bitmap {
        val step = 2
        val sw = image.width / step
        val sh = image.height / step
        val turned = rotation == 90 || rotation == 270
        val w = if (turned) sh else sw
        val h = if (turned) sw else sh
        width = w
        height = h
        val yp = image.planes[0]
        val up = image.planes[1]
        val vp = image.planes[2]
        val yb = yp.buffer
        val ub = up.buffer
        val vb = vp.buffer
        val out = IntArray(w * h)
        var sum = 0L
        for (sy in 0 until sh) {
            for (sx in 0 until sw) {
                val y = yb.get(sy * step * yp.rowStride + sx * step * yp.pixelStride).toInt() and 255
                val row = sy * step / 2
                val col = sx * step / 2
                val u = (ub.get(row * up.rowStride + col * up.pixelStride).toInt() and 255) - 128
                val v = (vb.get(row * vp.rowStride + col * vp.pixelStride).toInt() and 255) - 128
                val r = (y + (1436 * v shr 10)).coerceIn(0, 255)
                val g = (y - (352 * u + 731 * v shr 10)).coerceIn(0, 255)
                val b = (y + (1815 * u shr 10)).coerceIn(0, 255)
                val x: Int
                val z: Int
                when (rotation) {
                    90 -> { x = sh - 1 - sy; z = sx }
                    180 -> { x = sw - 1 - sx; z = sh - 1 - sy }
                    270 -> { x = sy; z = sw - 1 - sx }
                    else -> { x = sx; z = sy }
                }
                out[z * w + x] = (255 shl 24) or (r shl 16) or (g shl 8) or b
                sum += y
            }
        }
        light = (sum / (sw * sh)).toInt()
        return Bitmap.createBitmap(out, w, h, Bitmap.Config.ARGB_8888)
    }
}
