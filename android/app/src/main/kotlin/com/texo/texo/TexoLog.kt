package com.texo.texo

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.util.Log
import java.util.concurrent.Executors

/** Logcat + Downloads/texo.log (background thread, append). */
object TexoLog {
    private const val TAG = "TEXO"
    private val ex = Executors.newSingleThreadExecutor()
    @Volatile private var uri: Uri? = null

    fun log(ctx: Context, msg: String) {
        try { Log.d(TAG, msg) } catch (_: Throwable) {}
        try {
            val app = ctx.applicationContext ?: return
            val t = java.text.SimpleDateFormat("HH:mm:ss.SSS", java.util.Locale.US).format(java.util.Date())
            val line = "$t $msg\n"
            ex.execute { writeLine(app, line) }
        } catch (_: Throwable) {}
    }

    private fun writeLine(ctx: Context, line: String) {
        try {
            if (Build.VERSION.SDK_INT < 29) return
            val r = ctx.contentResolver
            var u = uri
            if (u == null) {
                val col = MediaStore.Downloads.EXTERNAL_CONTENT_URI
                r.query(col, arrayOf(MediaStore.Downloads._ID),
                    MediaStore.Downloads.DISPLAY_NAME + " LIKE ?", arrayOf("texo_log%"), "date_added DESC")?.use { c ->
                    if (c.moveToFirst()) u = ContentUris.withAppendedId(col, c.getLong(0))
                }
                if (u == null) {
                    val v = ContentValues().apply {
                        put(MediaStore.Downloads.DISPLAY_NAME, "texo_log.txt")
                        put(MediaStore.Downloads.MIME_TYPE, "text/plain")
                    }
                    u = r.insert(col, v)
                }
                uri = u
            }
            u?.let { x -> r.openOutputStream(x, "wa")?.use { it.write(line.toByteArray()) } }
        } catch (_: Throwable) { uri = null }
    }
}
