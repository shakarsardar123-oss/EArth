package com.texo.hand_test

import android.content.Context
import android.media.AudioManager
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestPermissions(arrayOf(android.Manifest.permission.CAMERA), 1)
        val params = window.attributes
        params.preferredRefreshRate = 120f
        window.attributes = params
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        HandEngine(this, flutterEngine.dartExecutor.binaryMessenger)
        val audio = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val stream = AudioManager.STREAM_MUSIC
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hand/volume")
            .setMethodCallHandler { call, result ->
                val top = audio.getStreamMaxVolume(stream)
                when (call.method) {
                    "get" -> result.success(audio.getStreamVolume(stream).toDouble() / top)
                    "set" -> {
                        val value = call.arguments as Double
                        audio.setStreamVolume(stream, Math.round(value * top).toInt(), AudioManager.FLAG_SHOW_UI)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
