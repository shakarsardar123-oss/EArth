package com.texo.texo

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.net.Uri
import android.provider.MediaStore
import android.provider.Settings
import android.view.KeyEvent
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
        MethodChannel(messenger, "hand/action").setMethodCallHandler { call, result ->
            val ok = try {
                run(context, audio, call.arguments as String)
            } catch (e: Exception) {
                false
            }
            result.success(ok)
        }
    }

    private fun open(context: Context, intent: Intent): Boolean {
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        return true
    }

    private fun web(context: Context, url: String) =
        open(context, Intent(Intent.ACTION_VIEW, Uri.parse(url)))

    private fun run(context: Context, audio: AudioManager, name: String): Boolean =
        when (name) {
            "کامێرا" -> open(context, Intent(MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA))
            "یوتوب" -> context.packageManager
                .getLaunchIntentForPackage("com.google.android.youtube")
                ?.let { open(context, it) } ?: web(context, "https://youtube.com")
            "هۆم" -> (TexoAccessibilityService.instance == null ||
                context.startForegroundService(Intent(context, TexoHandService::class.java)) != null) && open(context, Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME))
            "براوسەر" -> web(context, "https://google.com")
            "سیتینگ" -> open(context, Intent(Settings.ACTION_SETTINGS))
            "موزیک" -> {
                val key = KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
                audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, key))
                audio.dispatchMediaKeyEvent(KeyEvent(KeyEvent.ACTION_UP, key))
                true
            }
            "شاشە" -> TexoAccessibilityService.instance
                ?.performGlobalAction(AccessibilityService.GLOBAL_ACTION_LOCK_SCREEN) ?: false
            else -> when {
                name.startsWith("https://") -> web(context, name)
                name.startsWith("save:") -> {
                    val bytes = android.util.Base64.decode(name.substring(5), android.util.Base64.DEFAULT)
                    val values = android.content.ContentValues()
                    values.put(MediaStore.MediaColumns.DISPLAY_NAME, "texo_${System.currentTimeMillis()}.png")
                    values.put(MediaStore.MediaColumns.MIME_TYPE, "image/png")
                    values.put(MediaStore.MediaColumns.RELATIVE_PATH, "Pictures/TEXO")
                    val resolver = context.contentResolver
                    val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                    uri != null && resolver.openOutputStream(uri)?.use { it.write(bytes); true } == true
                }
                else -> false
            }
        }
}
