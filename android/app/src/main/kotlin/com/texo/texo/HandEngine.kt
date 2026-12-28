package com.texo.texo

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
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

    init {
        if (messenger != null) EventChannel(messenger, "hand/frames").setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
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
                waitForCamera()
            } catch (e: Exception) {
                fail(e)
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        sink = null
        handler?.post {
            camera?.close()
            reader?.close()
            landmarker?.close()
            camera = null
            reader = null
            landmarker = null
            thread?.quitSafely()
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
        val fps: Range<Int>? = info.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)
            ?.maxByOrNull { it.upper * 1000 + it.lower }
        val images = ImageReader.newInstance(640, 480, ImageFormat.YUV_420_888, 2)
        reader = images
        images.setOnImageAvailableListener({ source ->
            val image = source.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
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

            override fun onDisconnected(device: CameraDevice) = device.close()

            override fun onError(device: CameraDevice, error: Int) {
                device.close()
                fail(Exception("camera error $error"))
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
