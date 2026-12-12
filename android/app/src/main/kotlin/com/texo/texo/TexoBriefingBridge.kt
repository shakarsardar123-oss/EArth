package com.texo.texo

import android.app.DownloadManager
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Environment
import android.provider.CallLog
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

object TexoBriefingBridge {
    fun register(ctx: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.texo.texo/briefing").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "missedCalls" -> result.success(missed(ctx, (call.argument<Number>("since") ?: 0).toLong()))
                    "a11yOn" -> result.success(TexoA11yGuard.ensureEnabled(ctx))
                    "download" -> result.success(download(ctx, call.argument<String>("url") ?: ""))
                    else -> result.notImplemented()
                }
            } catch (t: Throwable) {
                result.error("briefing", t.message, null)
            }
        }
    }

    private fun missed(ctx: Context, since: Long): List<String>? {
        if (ctx.checkSelfPermission("android.permission.READ_CALL_LOG") == PackageManager.PERMISSION_GRANTED) {
            val out = mutableListOf<String>()
            ctx.contentResolver.query(
                CallLog.Calls.CONTENT_URI,
                arrayOf(CallLog.Calls.CACHED_NAME, CallLog.Calls.NUMBER),
                "${CallLog.Calls.TYPE} = ? AND ${CallLog.Calls.DATE} > ?",
                arrayOf(CallLog.Calls.MISSED_TYPE.toString(), since.toString()),
                "${CallLog.Calls.DATE} DESC"
            )?.use { c ->
                while (c.moveToNext()) {
                    val name = c.getString(0)
                    val number = c.getString(1) ?: ""
                    out.add(if (name.isNullOrBlank()) number else name)
                }
            }
            return out
        }
        return null
    }

    private fun download(ctx: Context, url: String): Boolean {
        val uri = Uri.parse(url)
        val name = uri.lastPathSegment ?: return false
        val dir = when {
            name.endsWith(".mp3", true) -> Environment.DIRECTORY_MUSIC
            name.endsWith(".mp4", true) -> Environment.DIRECTORY_MOVIES
            else -> return false
        }
        val request = DownloadManager.Request(uri)
            .setTitle(name)
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
            .setDestinationInExternalPublicDir(dir, "Texo downloads/$name")
        (ctx.getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager).enqueue(request)
        return true
    }
}
