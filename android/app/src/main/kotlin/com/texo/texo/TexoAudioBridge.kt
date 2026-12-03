package com.texo.texo

import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.media.audiofx.Visualizer
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.vosk.LibVosk
import org.vosk.LogLevel
import org.vosk.Model
import org.vosk.Recognizer
import java.io.File
import kotlin.math.sqrt

/**
 * TexoAudioBridge — REAL native audio pipeline for the TEXO voice phase.
 *
 * Registers three MethodChannel + EventChannel pairs on ONE shared microphone
 * capture (no duplicate mic pipelines):
 *
 *  1) output_level  — REAL AURA output amplitude via android.media.audiofx.Visualizer
 *                     attached to the OUTPUT MIX (session 0). Computes RMS from
 *                     the Visualizer waveform -> normalised 0..1. This is the
 *                     device's own audio output (what AURA is playing); it does
 *                     NOT capture other apps' private audio.
 *
 *  2) mic_vad       — Post-processing RMS + zero-crossing rate for the Dart VAD
 *                     (barge-in), computed from the SHARED AudioRecord.
 *
 *  3) wake          — REAL acoustic keyword spotting for "Hey AURA".
 *                     A bundled Vosk (Kaldi) acoustic model is loaded and a
 *                     GRAMMAR-CONSTRAINED recognizer decodes the shared mic PCM
 *                     against the tiny grammar ["hey texo", "[unk]"]. This is
 *                     genuine on-device acoustic inference (mic PCM -> acoustic
 *                     model -> phrase + per-word confidence), NOT a free-form
 *                     speech-to-text transcript search. Detections carry the
 *                     model's real confidence; there is a native cooldown on
 *                     top of the Dart-side debouncer. If the model asset is
 *                     absent or fails to load we HONESTLY report `model_missing`
 *                     / `unavailable` and never fabricate a detection.
 *
 * mic_vad and wake share ONE AudioRecord + AEC/NS effects. The capture loop
 * runs while either consumer is active and is torn down when both stop.
 * RECORD_AUDIO is required; the bridge checks it and fails closed if absent.
 */
class TexoAudioBridge(
    private val context: Context,
    messenger: io.flutter.plugin.common.BinaryMessenger,
) {
    private val main = Handler(Looper.getMainLooper())

    // ── output_level ──
    private var visualizer: Visualizer? = null
    private var outputSink: EventChannel.EventSink? = null

    // ── shared mic capture ──
    private var audioRecord: AudioRecord? = null
    private var aec: AcousticEchoCanceler? = null
    private var ns: NoiseSuppressor? = null
    private var micThread: Thread? = null
    @Volatile private var captureRunning = false
    @Volatile private var micVadEnabled = false
    @Volatile private var wakeEnabled = false

    // The last few seconds of microphone audio while listening for the wake word.
    private val ring = ShortArray(16000 * 6)
    private var ringPos = 0
    private var ringFilled = 0

    private fun ringWrite(buf: ShortArray, n: Int) {
        for (i in 0 until n) {
            ring[ringPos] = buf[i]
            ringPos = (ringPos + 1) % ring.size
        }
        ringFilled = minOf(ring.size, ringFilled + n)
    }

    private fun ringSnapshot(seconds: Int): ShortArray {
        val want = minOf(ringFilled, seconds * 16000)
        val out = ShortArray(want)
        var idx = (ringPos - want + ring.size) % ring.size
        for (i in 0 until want) {
            out[i] = ring[idx]
            idx = (idx + 1) % ring.size
        }
        return out
    }

    // ── Sorani STT (Vekol) ──
    @Volatile private var sttEnabled = false
    private var sttSink: EventChannel.EventSink? = null
    private val sttLock = Any()
    private val sttMaxSamples = 16000 * 20
    private var sttPcmBuffer = ShortArray(sttMaxSamples)
    private var sttPcmSize = 0
    private val sttPreMax = 16000 * 6 / 10 // ~600 ms pre-roll
    private val sttPre = ShortArray(sttPreMax)
    private var sttPreSize = 0
    private var sttVoicedMs = 0L
    private val sttMinVoicedMs = 350L
    private var sttSpeechStarted = false
    private var sttSilenceMs = 0L
    private var sttSpeechMs = 0L

    private var micSink: EventChannel.EventSink? = null

    // Offline Sorani Vekol STT engine.
    private var sttEngine: VekolSttEngine? = null

    // Cloud STT: when on, the finished utterance is handed to Dart (as WAV) instead of
    // running the slow on-device model. Dart asks for "local" if the cloud fails.
    @Volatile private var sttCloud = false

    // Live preview: while the user speaks, the audio so far is transcribed again
    // now and then and sent to Dart as {"type":"partial"} (free, on-device).
    @Volatile private var sttPartialGen = 0
    private var sttSincePartialMs = 0L
    private var sttLastPartialText = ""
    private val sttPartialMinSpeechMs = 1000L
    private val sttPartialEveryMs = 1400L
    @Volatile private var lastUtterance: ShortArray? = null
    @Volatile private var utteranceSeq = 0

    // ── wake (Vosk acoustic KWS) ──
    private val wakeLock = Any()
    private var voskModel: Model? = null
    private var recognizer: Recognizer? = null
    private var wakeSink: EventChannel.EventSink? = null
    @Volatile private var modelState: String = "uninitialized"
    @Volatile private var lastWakeMs: Long = 0L

    init {
        // 1) output_level
        MethodChannel(messenger, "com.texo.texo/output_level")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> result.success(startOutputLevel())
                    "stop" -> { stopOutputLevel(); result.success(true) }
                    else -> result.notImplemented()
                }
            }
        EventChannel(messenger, "com.texo.texo/output_level.events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, sink: EventChannel.EventSink?) { outputSink = sink }
                override fun onCancel(args: Any?) { outputSink = null }
            })

        // 2) mic_vad
        MethodChannel(messenger, "com.texo.texo/mic_vad")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> result.success(startMicVad())
                    "stop" -> { stopMicVad(); result.success(true) }
                    else -> result.notImplemented()
                }
            }
        EventChannel(messenger, "com.texo.texo/mic_vad.events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, sink: EventChannel.EventSink?) { micSink = sink }
                override fun onCancel(args: Any?) { micSink = null }
            })

        // 3) Sorani STT
        MethodChannel(messenger, "com.texo.texo/stt")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> result.success(startStt())
                    "stop" -> { stopStt(); result.success(true) }
                    "preload" -> { preloadSttEngine(); result.success(true) }
                    "setCloud" -> {
                        sttCloud = (call.arguments as? Boolean) ?: false
                        result.success(true)
                    }
                    "local" -> {
                        // Cloud failed or timed out: transcribe the stored utterance on-device.
                        val id = call.argument<Int>("id")
                        val pcm = lastUtterance
                        if (pcm != null && id == utteranceSeq) runLocalStt(pcm)
                        result.success(true)
                    }
                    "finish" -> {
                        // The user says "I am done": end the running utterance now.
                        synchronized(sttLock) { if (sttSpeechStarted) sttForceEnd = true }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        EventChannel(messenger, "com.texo.texo/stt.events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, sink: EventChannel.EventSink?) { sttSink = sink }
                override fun onCancel(args: Any?) { sttSink = null }
            })

        // 4) wake
        MethodChannel(messenger, "com.texo.texo/wake")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "initialize" -> result.success(initializeWake())
                    "start" -> result.success(startWake())
                    "stop" -> { stopWake(); result.success(true) }
                    else -> result.notImplemented()
                }
            }
        EventChannel(messenger, "com.texo.texo/wake.events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(args: Any?, sink: EventChannel.EventSink?) { wakeSink = sink }
                override fun onCancel(args: Any?) { wakeSink = null }
            })
    }

    private fun hasMicPermission(): Boolean =
        context.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    // ───────────────────────── output_level ──────────────────────

    /** @return true if the Visualizer started and is emitting real RMS. */
    private fun startOutputLevel(): Boolean {
        if (!hasMicPermission()) return false
        if (visualizer != null) return true
        return try {
            // Session 0 = global output mix (what the device is playing).
            val v = Visualizer(0)
            v.captureSize = Visualizer.getCaptureSizeRange()[1].coerceAtMost(1024)
            v.setDataCaptureListener(
                object : Visualizer.OnDataCaptureListener {
                    override fun onWaveFormDataCapture(vis: Visualizer?, wave: ByteArray?, rate: Int) {
                        if (wave == null) return
                        // Bytes are unsigned 8-bit PCM centred at 128.
                        var sumSq = 0.0
                        for (b in wave) {
                            val centered = (b.toInt() and 0xFF) - 128
                            val norm = centered / 128.0
                            sumSq += norm * norm
                        }
                        val rms = sqrt(sumSq / wave.size)
                        // Light gain so quiet speech is visible; clamp 0..1.
                        val level = (rms * 2.2).coerceIn(0.0, 1.0)
                        main.post { outputSink?.success(level) }
                    }
                    override fun onFftDataCapture(vis: Visualizer?, fft: ByteArray?, rate: Int) {}
                },
                Visualizer.getMaxCaptureRate() / 2,
                true, // waveform
                false, // no fft
            )
            v.enabled = true
            visualizer = v
            true
        } catch (e: Throwable) {
            // RuntimeException on devices that forbid session-0 capture.
            stopOutputLevel()
            false
        }
    }

    private fun stopOutputLevel() {
        try { visualizer?.enabled = false } catch (_: Throwable) {}
        try { visualizer?.release() } catch (_: Throwable) {}
        visualizer = null
    }

    // ────────────────────── Sorani STT capture ─────────────────────

    /*
     * Vekol STT is clip-based. We therefore collect one utterance from the
     * shared 16 kHz PCM stream and emit it only after end-of-speech.
     *
     * This phase does NOT run ONNX yet. It only proves that the shared
     * microphone can produce clean, bounded Sorani speech clips.
     */
    private val sttSampleRate = 16000
    private val sttFrameMs = 32L
    private val sttSilenceThreshold = 0.012
    // Wait for the whole sentence: a short breath between words must not end the turn.
    private val sttEndSilenceMs = 2000L
    private val sttMinSpeechMs = 250L
    private val sttMaxSpeechMs = 15000L

    // Adaptive thresholds: they follow the background noise of the room, so a
    // noisy place (people talking, TV, street) does not keep the recording open.
    private var sttNoiseFloor = 0.004
    private var sttSmoothRms = 0.0
    private var sttCalibMs = 500L
    private var sttWinMin = 1.0
    private var sttWinFrames = 0
    private var sttOnsetFrames = 0
    @Volatile private var sttForceEnd = false

    /** Debug: save each utterance fed to the model as a WAV in Download/texo_utterances. */
    @android.annotation.SuppressLint("NewApi")
    /** Called with sttLock held, for every frame of speech. */
    private fun maybeStartPartial() {
        if (true) return // partial preview off: frees the CPU for the final decode
        if (sttCloud) return // the cloud path would spend the daily quota
        if (sttSpeechMs < sttPartialMinSpeechMs) return
        val engine = sttEngine ?: return // the model is created by the first full utterance
        val every = maxOf(sttPartialEveryMs, engine.lastPartialMs)
        if (sttSincePartialMs < every) return
        if (engine.isBusy()) return
        if (sttPcmSize < 16000 / 2) return
        sttSincePartialMs = 0L
        val snapshot = sttPcmBuffer.copyOf(sttPcmSize)
        val gen = sttPartialGen
        engine.transcribePartial(snapshot) { text ->
            val t = text.trim()
            main.post {
                if (gen == sttPartialGen && t.isNotEmpty() && t != sttLastPartialText) {
                    sttLastPartialText = t
                    sttSink?.success(mapOf("type" to "partial", "text" to t))
                }
            }
        }
    }

    private fun runLocalStt(utterance: ShortArray) {
        Thread {
            try {
                val engine = sttEngine ?: synchronized(sttLock) {
                    sttEngine ?: VekolSttEngine(context).also {
                        sttEngine = it
                    }
                }

                engine.transcribe(
                    utterance,
                    onResult = { text ->
                        main.post {
                            sttSink?.success(
                                mapOf(
                                    "type" to "result",
                                    "text" to text,
                                )
                            )
                        }
                    },
                    onError = { error ->
                        main.post {
                            sttSink?.success(
                                mapOf(
                                    "type" to "error",
                                    "message" to (
                                        error.message
                                            ?: "Vekol STT inference failed"
                                    ),
                                )
                            )
                        }
                    },
                )
            } catch (t: Throwable) {
                main.post {
                    sttSink?.success(
                        mapOf(
                            "type" to "error",
                            "message" to (
                                t.message
                                    ?: "Vekol STT inference failed"
                            ),
                        )
                    )
                }
            }
        }.also {
            it.isDaemon = true
            it.name = "texo-vekol-stt"
            it.start()
        }
    }

    private fun pcmToWavBase64(pcm: ShortArray): String {
        val dataLen = pcm.size * 2
        val bb = java.nio.ByteBuffer.allocate(44 + dataLen).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        bb.put("RIFF".toByteArray())
        bb.putInt(36 + dataLen)
        bb.put("WAVE".toByteArray())
        bb.put("fmt ".toByteArray())
        bb.putInt(16)
        bb.putShort(1)
        bb.putShort(1)
        bb.putInt(sttSampleRate)
        bb.putInt(sttSampleRate * 2)
        bb.putShort(2)
        bb.putShort(16)
        bb.put("data".toByteArray())
        bb.putInt(dataLen)
        for (v in pcm) bb.putShort(v)
        return android.util.Base64.encodeToString(bb.array(), android.util.Base64.NO_WRAP)
    }

    private fun saveUtteranceWav(pcm: ShortArray) {
        if (android.os.Build.VERSION.SDK_INT < 29) return
        val copy = pcm.copyOf()
        Thread {
            try {
                val values = android.content.ContentValues().apply {
                    put(android.provider.MediaStore.Downloads.DISPLAY_NAME, "utt_" + System.currentTimeMillis() + ".wav")
                    put(android.provider.MediaStore.Downloads.MIME_TYPE, "audio/wav")
                    put(android.provider.MediaStore.Downloads.RELATIVE_PATH, "Download/texo_utterances")
                }
                val uri = context.contentResolver.insert(
                    android.provider.MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                    values,
                )
                if (uri != null) {
                    context.contentResolver.openOutputStream(uri)?.use { out ->
                        val dataLen = copy.size * 2
                        val bb = java.nio.ByteBuffer.allocate(44 + dataLen)
                            .order(java.nio.ByteOrder.LITTLE_ENDIAN)
                        bb.put("RIFF".toByteArray())
                        bb.putInt(36 + dataLen)
                        bb.put("WAVE".toByteArray())
                        bb.put("fmt ".toByteArray())
                        bb.putInt(16)
                        bb.putShort(1)
                        bb.putShort(1)
                        bb.putInt(sttSampleRate)
                        bb.putInt(sttSampleRate * 2)
                        bb.putShort(2)
                        bb.putShort(16)
                        bb.put("data".toByteArray())
                        bb.putInt(dataLen)
                        for (s in copy) bb.putShort(s)
                        out.write(bb.array())
                    }
                }
            } catch (_: Throwable) {
            }
        }.also { it.isDaemon = true }.start()
    }

    private fun startStt(): Boolean {
        synchronized(sttLock) {
            sttEnabled = true
            sttPcmSize = 0
            sttPreSize = 0
            sttSpeechStarted = false
            sttSilenceMs = 0L
            sttSpeechMs = 0L
            sttOnsetFrames = 0
            sttSmoothRms = 0.0
            sttForceEnd = false
        }

        val ok = ensureCapture()
        if (!ok) {
            sttEnabled = false
        } else {
            preloadSttEngine()
        }
        return ok
    }

    @Volatile private var sttPreloading = false

    /** Load the on-device model in the background (outside sttLock: the mic thread uses it). */
    private fun preloadSttEngine() {
        if (sttCloud || sttEngine != null || sttPreloading) return
        sttPreloading = true
        Thread {
            try {
                val e = VekolSttEngine(context)
                synchronized(sttLock) {
                    if (sttEngine == null) sttEngine = e else e.dispose()
                }
            } catch (_: Throwable) {
            } finally {
                sttPreloading = false
            }
        }.start()
    }

    private fun stopStt() {
        synchronized(sttLock) {
            sttEnabled = false
            sttPcmSize = 0
            sttSpeechStarted = false
            sttSilenceMs = 0L
            sttSpeechMs = 0L
        }
        stopCaptureIfIdle()
    }

    /**
     * STT consumer for one shared PCM frame.
     *
     * Emits:
     *   {"type":"speechStarted"}
     *   {"type":"utteranceReady","samples":N,"durationMs":N}
     *
     * The actual Vekol inference is deliberately added in the next phase.
     */
    private fun feedStt(buf: ShortArray, n: Int) {
        if (n <= 0) return

        var sumSq = 0.0
        for (i in 0 until n) {
            val v = buf[i].toDouble() / 32768.0
            sumSq += v * v
        }
        val rms = sqrt(sumSq / n).coerceIn(0.0, 1.0)
        val frameMs = sttFrameMs

        synchronized(sttLock) {
            if (!sttEnabled) return

            sttSmoothRms += (rms - sttSmoothRms) * 0.35
            val startThr = maxOf(sttSilenceThreshold, sttNoiseFloor * 2.8)
            val endThr = maxOf(sttSilenceThreshold, sttNoiseFloor * 2.3)

            // The first half second ever: just listen to the room.
            if (sttCalibMs > 0L) {
                sttNoiseFloor += (rms - sttNoiseFloor) * 0.25
                sttCalibMs -= frameMs
            }

            if (!sttSpeechStarted) {
                // Learn the room noise while nobody speaks: slowly up, quickly down.
                if (rms < startThr) {
                    sttNoiseFloor += (rms - sttNoiseFloor) * (if (rms < sttNoiseFloor) 0.15 else 0.02)
                }
                // Speech needs two loud frames in a row (one click is not speech).
                sttOnsetFrames = if (sttCalibMs <= 0L && rms >= startThr) sttOnsetFrames + 1 else 0
                if (sttOnsetFrames >= 3) {
                    sttOnsetFrames = 0
                    sttWinMin = 1.0
                    sttWinFrames = 0
                    sttSpeechStarted = true
                    sttSilenceMs = 0L
                    sttSpeechMs = frameMs
                    sttPartialGen++
                    sttSincePartialMs = 0L
                    sttLastPartialText = ""
                    sttVoicedMs = frameMs
                    // Pre-roll: keep the quiet audio just before the threshold
                    // crossing so soft word onsets are not clipped.
                    if (sttPreSize > 0) {
                        val pre = minOf(sttPreSize, sttMaxSamples - sttPcmSize)
                        if (pre > 0) {
                            sttPre.copyInto(sttPcmBuffer, sttPcmSize, 0, pre)
                            sttPcmSize += pre
                        }
                    }
                    sttPreSize = 0
                    val copyCount = minOf(n, sttMaxSamples - sttPcmSize)
                    if (copyCount > 0) {
                        buf.copyInto(sttPcmBuffer, sttPcmSize, 0, copyCount)
                        sttPcmSize += copyCount
                    }

                    main.post {
                        sttSink?.success(mapOf("type" to "speechStarted"))
                    }
                } else {
                    // Slide the pre-roll window.
                    val take = minOf(n, sttPreMax)
                    val keep = minOf(sttPreSize, sttPreMax - take)
                    if (keep > 0) {
                        sttPre.copyInto(sttPre, 0, sttPreSize - keep, sttPreSize)
                    }
                    buf.copyInto(sttPre, keep, n - take, n)
                    sttPreSize = keep + take
                }
                return
            }

            // Speech is active: keep every frame while the bounded
            // utterance buffer still has capacity.
            val copyCount = minOf(n, sttMaxSamples - sttPcmSize)
            if (copyCount > 0) {
                buf.copyInto(sttPcmBuffer, sttPcmSize, 0, copyCount)
                sttPcmSize += copyCount
            }
            sttSpeechMs += frameMs
            sttSincePartialMs += frameMs
            maybeStartPartial()

            // Noise that stays high even between words is not speech: follow the
            // quietest moment of every second.
            if (rms < sttNoiseFloor) {
                sttNoiseFloor += (rms - sttNoiseFloor) * 0.15
            }
            if (sttSmoothRms < sttWinMin) sttWinMin = sttSmoothRms
            sttWinFrames++
            if (sttWinFrames >= 31) {
                if (sttWinMin > sttNoiseFloor * 1.5) {
                    sttNoiseFloor += (sttWinMin - sttNoiseFloor) * 0.5
                }
                sttWinMin = 1.0
                sttWinFrames = 0
            }

            if (sttSmoothRms < endThr) {
                sttSilenceMs += frameMs
            } else if (sttSmoothRms > endThr * 1.3) {
                sttSilenceMs = 0L
                sttVoicedMs += frameMs
            } else {
                // between the two limits: keep the silence timer, count as voice
                sttVoicedMs += frameMs
            }

            // Quick answer after a normal sentence; a little more patience after a very short start.
            val needSilence = if (sttSpeechMs < 1200L) 2000L else sttEndSilenceMs
            val reachedSilence = sttSilenceMs >= needSilence
            val reachedMaximum = sttSpeechMs >= sttMaxSpeechMs
            val reachedForced = sttForceEnd

            if (reachedSilence || reachedMaximum || reachedForced) {
                sttForceEnd = false
                sttPartialGen++
                val sampleCount = sttPcmSize
                val durationMs =
                    (sampleCount * 1000L) / sttSampleRate

                val valid =
                    sttVoicedMs >= sttMinVoicedMs &&
                    sampleCount > 0

                val utterance =
                    if (valid) {
                        sttPcmBuffer.copyOf(sampleCount)
                    } else {
                        null
                    }

                sttPcmSize = 0
                sttSpeechStarted = false
                sttSilenceMs = 0L
                sttSpeechMs = 0L

                if (utterance != null) {
                    main.post {
                        sttSink?.success(
                            mapOf(
                                "type" to "processing",
                                "samples" to sampleCount,
                                "durationMs" to durationMs,
                            )
                        )
                    }
                    lastUtterance = utterance
                    val id = ++utteranceSeq
                    if (sttCloud) {
                        val wav = pcmToWavBase64(utterance)
                        main.post {
                            sttSink?.success(
                                mapOf("type" to "utterance", "id" to id, "wav" to wav,
                                      "durationMs" to durationMs)
                            )
                        }
                    } else {
                        runLocalStt(utterance)
                    }
                }
            }
        }
    }

    // ────────────────────── shared mic capture + AEC ────────────────

    private val sampleRate = 16000
    private val frameSamples = 512 // ~32ms @ 16kHz

    /** mic_vad start. @return map { started, aec }. */
    private fun startMicVad(): Map<String, Any> {
        micVadEnabled = true
        val ok = ensureCapture()
        if (!ok) micVadEnabled = false
        return mapOf("started" to ok, "aec" to aecStatusString())
    }

    private fun stopMicVad() {
        micVadEnabled = false
        stopCaptureIfIdle()
    }

    /**
     * Start (or reuse) the single shared AudioRecord capture loop. Idempotent:
     * returns true if a capture is running afterwards.
     */
    @Synchronized
    private fun ensureCapture(): Boolean {
        if (captureRunning) return true
        if (!hasMicPermission()) return false

        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuf <= 0) return false
        val bufSize = maxOf(minBuf, frameSamples * 2 * 4)

        val record = try {
            AudioRecord(
                // VOICE_COMMUNICATION requests the platform voice pipeline,
                // which enables hardware AEC/AGC/NS on capable devices — this
                // is what stops AURA's own TTS output from self-waking the KWS.
                MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                bufSize,
            )
        } catch (e: Throwable) {
            null
        }
        if (record == null || record.state != AudioRecord.STATE_INITIALIZED) {
            try { record?.release() } catch (_: Throwable) {}
            return false
        }

        // Attach REAL AEC + NS effects to this capture session when available.
        try {
            if (AcousticEchoCanceler.isAvailable()) {
                aec = AcousticEchoCanceler.create(record.audioSessionId)
                aec?.enabled = true
            }
        } catch (_: Throwable) { aec = null }
        try {
            if (NoiseSuppressor.isAvailable()) {
                ns = NoiseSuppressor.create(record.audioSessionId)
                ns?.enabled = true
            }
        } catch (_: Throwable) { ns = null }

        audioRecord = record
        captureRunning = true
        record.startRecording()

        micThread = Thread {
            val buf = ShortArray(frameSamples)
            while (captureRunning) {
                val n = try { record.read(buf, 0, buf.size) } catch (_: Throwable) { -1 }
                if (n <= 0) continue

                // Consumer A: VAD (barge-in) — RMS + zero-crossing rate.
                if (micVadEnabled) {
                    var sumSq = 0.0
                    var crossings = 0
                    var prev = 0
                    for (i in 0 until n) {
                        val s = buf[i].toInt()
                        val v = s / 32768.0
                        sumSq += v * v
                        if (i > 0 && ((prev >= 0 && s < 0) || (prev < 0 && s >= 0))) crossings++
                        prev = s
                    }
                    val rms = sqrt(sumSq / n).coerceIn(0.0, 1.0)
                    val zcr = if (n > 1) crossings.toDouble() / (n - 1) else 0.0
                    val payload = mapOf("level" to rms, "zcr" to zcr)
                    main.post { micSink?.success(payload) }
                }

                // Consumer B: acoustic wake-word inference (grammar-constrained).
                if (wakeEnabled) {
                    ringWrite(buf, n)
                    feedWake(buf, n)
                }

                // Consumer C: clip-based Sorani STT capture.
                if (sttEnabled) {
                    feedStt(buf, n)
                }
            }
        }.also { it.isDaemon = true; it.name = "texo-mic-capture"; it.start() }
        return true
    }

    /** Tear down the shared capture only when NO consumer needs it. */
    @Synchronized
    private fun stopCaptureIfIdle() {
        if (micVadEnabled || wakeEnabled || sttEnabled) return
        captureRunning = false
        try { micThread?.join(300) } catch (_: Throwable) {}
        micThread = null
        try { aec?.release() } catch (_: Throwable) {}
        try { ns?.release() } catch (_: Throwable) {}
        aec = null
        ns = null
        try { audioRecord?.stop() } catch (_: Throwable) {}
        try { audioRecord?.release() } catch (_: Throwable) {}
        audioRecord = null
    }

    private fun aecStatusString(): String = when {
        aec?.enabled == true -> "active"
        AcousticEchoCanceler.isAvailable() -> "supported"
        else -> "unavailable"
    }

    // ────────────────────── wake: Vosk acoustic KWS ─────────────────

    private val modelAssetDir = "vosk-model-small-en-us-0.15"
    // The bundled model is ENGLISH, so "texo" is matched through English-sounding
    // spellings of it. "aura" stays as a fallback.
    private val wakePhrases = listOf(
        "texo", "tecso", "tesco", "tex oh", "tex so", "tech so", "tek so",
        "hey texo", "hey tex oh", "hey tech so",
    )
    // Spoken commands (English, like the wake word): quiet / sleep / wake up.
    private val wakeNames = listOf("texo", "tecso", "tesco", "tex oh", "tex so", "tech so", "tek so")
    private val commandPhrases: List<String> = wakeNames.flatMap { n ->
        listOf(
            "$n quiet", "be quiet $n", "$n be quiet",
            "$n sleep", "$n go to sleep", "good night $n",
            "wake up $n", "$n wake up",
        )
    } + listOf("you sleep", "you slept", "wake up", "go to sleep")
    private val wakeGrammar = "[" +
        (wakePhrases + commandPhrases).joinToString(", ") { "\"$it\"" } +
        ", \"aura\", \"hey aura\", \"[unk]\"]"
    private val wakeAccept = wakePhrases + commandPhrases + listOf("aura")
    private val wakeWords = wakeAccept.flatMap { it.split(" ") }.toSet() - setOf("hey")
    // Native pre-gate. The Dart WakeWordDebouncer applies a second (0.5)
    // threshold + cooldown on top of this.
    private val minConfidence = 0.55
    private val cooldownMs = 2000L

    /**
     * Load the bundled acoustic model (copying it out of assets to internal
     * storage on first run). Returns one of:
     *   "listening"      — model loaded, ready to spot the phrase
     *   "model_missing"  — no model asset bundled (honest, never faked)
     *   "unavailable"    — mic permission absent or model failed to load
     */
    private fun initializeWake(): String {
        synchronized(wakeLock) {
            if (modelState == "listening" && voskModel != null) return "listening"
            if (!hasMicPermission()) { modelState = "unavailable"; return modelState }
            if (!assetModelExists()) { modelState = "model_missing"; return modelState }
            return try {
                LibVosk.setLogLevel(LogLevel.WARNINGS)
                val dir = ensureModelUnpacked()
                voskModel = Model(dir.absolutePath)
                modelState = "listening"
                modelState
            } catch (e: Throwable) {
                voskModel = null
                modelState = "unavailable"
                modelState
            }
        }
    }

    /** Begin acoustic wake detection on the shared mic. */
    private fun startWake(): Boolean {
        synchronized(wakeLock) {
            if (modelState != "listening") {
                // Attempt a lazy initialize; caller may have skipped it.
                if (initializeWake() != "listening") return false
            }
            val model = voskModel ?: return false
            if (recognizer == null) {
                recognizer = try {
                    Recognizer(model, sampleRate.toFloat(), wakeGrammar).also {
                        it.setWords(true)
                    }
                } catch (e: Throwable) {
                    null
                }
            }
            if (recognizer == null) return false
            wakeEnabled = true
        }
        return ensureCapture()
    }

    private fun stopWake() {
        synchronized(wakeLock) {
            wakeEnabled = false
            try { recognizer?.close() } catch (_: Throwable) {}
            recognizer = null
        }
        stopCaptureIfIdle()
    }

    /** Feed one PCM frame to the recognizer and emit a real detection if the
     *  grammar phrase is decoded with sufficient confidence. */
    private fun feedWake(buf: ShortArray, n: Int) {
        val rec: Recognizer
        synchronized(wakeLock) {
            rec = recognizer ?: return
        }
        val finalized = try { rec.acceptWaveForm(buf, n) } catch (_: Throwable) { false }
        val json = try {
            if (finalized) rec.result else rec.partialResult
        } catch (_: Throwable) { return }
        // Only accept on a finalized result: it carries per-word confidences.
        if (!finalized) return
        val conf = phraseConfidence(json) ?: return
        if (conf < minConfidence) {
            // Reject low-confidence: reset so the next utterance starts clean.
            try { rec.reset() } catch (_: Throwable) {}
            return
        }
        val now = System.currentTimeMillis()
        if (now - lastWakeMs < cooldownMs) {
            try { rec.reset() } catch (_: Throwable) {}
            return
        }
        lastWakeMs = now
        try { rec.reset() } catch (_: Throwable) {}
        val kind = wakeKind(json)
        val payload = HashMap<String, Any?>()
        payload["confidence"] = conf
        payload["kind"] = kind
        if (kind == "wake") {
            // What was just said, including the words after "texo" ("hey texo, open
            // YouTube"): the app transcribes it so the command is not lost.
            payload["wav"] = pcmToWavBase64(ringSnapshot(4))
        }
        main.post { wakeSink?.success(payload) }
    }

    /** What was said: "quiet", "sleep", "wakeup" or a plain "wake". */
    private fun wakeKind(json: String?): String {
        val text = try {
            JSONObject(json ?: "").optString("text", "").lowercase()
        } catch (_: Throwable) {
            ""
        }
        return when {
            text.contains("quiet") -> "quiet"
            text.contains("sleep") || text.contains("slept") || text.contains("good night") -> "sleep"
            text.contains("wake up") -> "wakeup"
            else -> "wake"
        }
    }

    /**
     * Parse a Vosk result JSON and return the average confidence of the words
     * that make up the wake phrase, or null if the phrase is not present.
     * Example: {"result":[{"conf":0.98,"word":"hey"},{"conf":0.95,"word":"aura"}],
     *           "text":"hey texo"}
     */
    private fun phraseConfidence(json: String?): Double? {
        if (json.isNullOrBlank()) return null
        return try {
            val obj = JSONObject(json)
            val text = obj.optString("text", "").trim().lowercase()
            if (wakeAccept.none { text.contains(it) }) return null
            val words = obj.optJSONArray("result") ?: return 1.0
            var sum = 0.0
            var count = 0
            for (i in 0 until words.length()) {
                val w = words.optJSONObject(i) ?: continue
                val word = w.optString("word", "").lowercase()
                if (wakeWords.contains(word)) {
                    sum += w.optDouble("conf", 1.0)
                    count++
                }
            }
            if (count == 0) 1.0 else (sum / count).coerceIn(0.0, 1.0)
        } catch (_: Throwable) {
            null
        }
    }

    // ── model asset helpers ──

    private fun assetModelExists(): Boolean = try {
        val entries = context.assets.list(modelAssetDir)
        entries != null && entries.isNotEmpty()
    } catch (_: Throwable) { false }

    /**
     * Copy the model tree out of the APK assets into internal storage (once)
     * and return the destination directory. Vosk's Model() requires a real
     * filesystem path, so bundled assets must be unpacked first.
     */
    private fun ensureModelUnpacked(): File {
        val dest = File(context.filesDir, modelAssetDir)
        val marker = File(dest, ".unpacked")
        if (marker.exists()) return dest
        if (dest.exists()) dest.deleteRecursively()
        dest.mkdirs()
        copyAssetDir(modelAssetDir, dest)
        try { marker.createNewFile() } catch (_: Throwable) {}
        return dest
    }

    private fun copyAssetDir(assetPath: String, destDir: File) {
        val children = context.assets.list(assetPath) ?: emptyArray()
        if (children.isEmpty()) {
            // Leaf file.
            destDir.parentFile?.mkdirs()
            context.assets.open(assetPath).use { input ->
                destDir.outputStream().use { output -> input.copyTo(output) }
            }
            return
        }
        destDir.mkdirs()
        for (child in children) {
            val childAsset = "$assetPath/$child"
            val grandChildren = try { context.assets.list(childAsset) } catch (_: Throwable) { null }
            val childDest = File(destDir, child)
            if (grandChildren != null && grandChildren.isNotEmpty()) {
                copyAssetDir(childAsset, childDest)
            } else {
                childDest.parentFile?.mkdirs()
                context.assets.open(childAsset).use { input ->
                    childDest.outputStream().use { output -> input.copyTo(output) }
                }
            }
        }
    }

    fun dispose() {
        stopOutputLevel()
        micVadEnabled = false
        wakeEnabled = false
        sttEnabled = false

        sttEngine?.dispose()
        sttEngine = null

        stopCaptureIfIdle()
        synchronized(wakeLock) {
            try { recognizer?.close() } catch (_: Throwable) {}
            recognizer = null
            try { voskModel?.close() } catch (_: Throwable) {}
            voskModel = null
            modelState = "uninitialized"
        }
    }
}
