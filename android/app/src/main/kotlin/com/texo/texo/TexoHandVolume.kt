package com.texo.texo

import android.content.Context
import android.media.AudioManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

object TexoHandVolume {
    fun register(context: Context, messenger: BinaryMessenger) {
        val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val stream = AudioManager.STREAM_MUSIC
        MethodChannel(messenger, "hand/volume").setMethodCallHandler { call, result ->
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
