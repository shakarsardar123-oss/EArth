package com.texo.texo

import android.app.Activity
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.provider.MediaStore
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

/** Lists and opens the user's apps for the hand-control wheel. */
object TexoHandApps {
    fun register(activity: Activity, messenger: BinaryMessenger) {
        MethodChannel(messenger, "hand/apps").setMethodCallHandler { call, result ->
            when (call.method) {
                "list" -> Thread {
                    val apps = try {
                        list(activity)
                    } catch (e: Exception) {
                        emptyList<Map<String, Any>>()
                    }
                    activity.runOnUiThread { result.success(apps) }
                }.start()
                "open" -> result.success(open(activity, call.arguments as? String ?: ""))
                "play" -> result.success(
                    play(activity, call.argument<String>("query") ?: "", call.argument<String>("app") ?: "")
                )
                else -> result.notImplemented()
            }
        }
    }

    private fun list(activity: Activity): List<Map<String, Any>> {
        val pm = activity.packageManager
        val main = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        return pm.queryIntentActivities(main, 0)
            .distinctBy { it.activityInfo.packageName }
            .filter { it.activityInfo.packageName != activity.packageName }
            .map {
                val info = it.activityInfo.applicationInfo
                val name = it.activityInfo.packageName
                @Suppress("DEPRECATION")
                val game = info.category == ApplicationInfo.CATEGORY_GAME ||
                    (info.flags and ApplicationInfo.FLAG_IS_GAME) != 0
                val music = info.category == ApplicationInfo.CATEGORY_AUDIO ||
                    name.contains("music") || name.contains("spotify")
                val drawable = it.loadIcon(pm)
                val bitmap = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888)
                drawable.setBounds(0, 0, 96, 96)
                drawable.draw(Canvas(bitmap))
                val png = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, png)
                mapOf(
                    "id" to name,
                    "name" to it.loadLabel(pm).toString(),
                    "game" to game,
                    "music" to music,
                    "icon" to png.toByteArray()
                )
            }
            .sortedBy { (it["name"] as String).lowercase() }
    }

    /** YouTube Music can start playing from a search; YouTube shows results. */
    private fun play(activity: Activity, query: String, app: String): Boolean {
        val wantsYoutube = app.equals("youtube", ignoreCase = true)
        val music = Intent(MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH)
            .putExtra("query", query)
            .putExtra(MediaStore.EXTRA_MEDIA_FOCUS, "vnd.android.cursor.item/*")
        val youtube = Intent(Intent.ACTION_SEARCH)
            .setPackage("com.google.android.youtube")
            .putExtra("query", query)
        val tries = if (wantsYoutube) {
            listOf(youtube)
        } else {
            listOf(
                Intent(music).setPackage("com.google.android.apps.youtube.music"),
                music,
                youtube,
            )
        }
        for (intent in tries) {
            try {
                activity.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                return true
            } catch (e: Exception) {
                // Try the next player.
            }
        }
        return false
    }

    private fun open(activity: Activity, what: String): Boolean {
        return try {
            val intent = when (what) {
                "camera" -> Intent(MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA)
                "browser" -> Intent(Intent.ACTION_VIEW, Uri.parse("https://www.google.com"))
                "settings" -> Intent(Settings.ACTION_SETTINGS)
                else -> activity.packageManager.getLaunchIntentForPackage(what)
            } ?: return false
            activity.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (e: Exception) {
            false
        }
    }
}
