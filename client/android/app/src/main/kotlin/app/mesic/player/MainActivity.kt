package app.mesic.player

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.provider.MediaStore
import android.view.WindowManager
import app.mesic.player.widgets.WidgetState
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Shares the FlutterEngine with the background audio service (media notification, lock screen).
class MainActivity : AudioServiceActivity() {
    private var pendingPermission: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // On this device (lib/core/local/local_library.dart): the songs already on the phone.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mesic/local_music")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasPermission" -> result.success(hasAudioPermission())
                    "requestPermission" -> {
                        if (hasAudioPermission()) {
                            result.success(true)
                        } else {
                            pendingPermission?.success(false)
                            pendingPermission = result
                            requestPermissions(arrayOf(audioPermission), AUDIO_PERMISSION_REQUEST)
                        }
                    }
                    "query" -> {
                        if (!hasAudioPermission()) {
                            result.error("permission", "No access to music", null)
                        } else {
                            Thread {
                                try {
                                    val rows = queryAudio()
                                    runOnUiThread { result.success(rows) }
                                } catch (e: Exception) {
                                    runOnUiThread { result.error("query", e.message, null) }
                                }
                            }.start()
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // Home-screen widgets and the Quick Settings tile (lib/core/platform/android_widgets.dart).
        // The application context: the engine outlives this activity during background playback.
        val app = applicationContext
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mesic/widgets")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "update" -> {
                        val m = call.arguments as? Map<*, *>
                        if (m == null) {
                            result.error("args", "state missing", null)
                        } else {
                            WidgetState.publish(app, WidgetState.fromMap(m))
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // The flash pulsing with the beat (lib/core/lights/flash_lights.dart). One per process:
        // it outlives this activity during background playback, like the engine.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mesic/torch")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "levels" -> result.success(torch(app).levels)
                    "set" -> {
                        torch(app).set((call.arguments as? Number)?.toInt() ?: 0)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        // The full-screen player and the ambient display (lib/core/platform/window_mode.dart).
        // Immersive mode itself is set from Dart; here: keep the screen on, show over the lock
        // screen, this window's brightness, charging, and battery saver.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mesic/window")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setKeepScreenOn" -> {
                        val on = call.arguments as? Boolean ?: false
                        runOnUiThread {
                            if (on) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(null)
                    }
                    "setShowWhenLocked" -> {
                        val on = call.arguments as? Boolean ?: false
                        runOnUiThread { setShowOverLockScreen(on) }
                        result.success(null)
                    }
                    "setScreenBrightness" -> {
                        val level = (call.arguments as? Number)?.toFloat() ?: -1f
                        runOnUiThread {
                            val lp = window.attributes
                            lp.screenBrightness = if (level < 0f) {
                                WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                            } else {
                                level.coerceIn(0.01f, 1f)
                            }
                            window.attributes = lp
                        }
                        result.success(null)
                    }
                    "isCharging" -> {
                        val bm = getSystemService(BATTERY_SERVICE) as? BatteryManager
                        result.success(bm?.isCharging ?: false)
                    }
                    "isPowerSave" -> {
                        val pm = getSystemService(POWER_SERVICE) as? PowerManager
                        result.success(pm?.isPowerSaveMode ?: false)
                    }
                    "setFullScreen" -> result.success(null)
                    "isFullScreen" -> result.success(false)
                    else -> result.notImplemented()
                }
            }
    }

    /** Shows this activity over the lock screen (it stays locked: leaving asks to unlock). */
    private fun setShowOverLockScreen(on: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(on)
        } else {
            @Suppress("DEPRECATION")
            if (on) {
                window.addFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
            } else {
                window.clearFlags(WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED)
            }
        }
    }

    private val audioPermission: String
        get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Manifest.permission.READ_MEDIA_AUDIO
        } else {
            Manifest.permission.READ_EXTERNAL_STORAGE
        }

    private fun hasAudioPermission(): Boolean =
        checkSelfPermission(audioPermission) == PackageManager.PERMISSION_GRANTED

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != AUDIO_PERMISSION_REQUEST) return
        val r = pendingPermission ?: return
        pendingPermission = null
        r.success(hasAudioPermission())
    }

    /** Every song MediaStore knows about: where it is and what the system read from its tags. */
    private fun queryAudio(): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        val uri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        @Suppress("DEPRECATION")
        val cols = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.DATA,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.TRACK,
            MediaStore.Audio.Media.YEAR,
            MediaStore.Audio.Media.DATE_MODIFIED,
            MediaStore.Audio.Media.SIZE,
        )
        val where = "${MediaStore.Audio.Media.IS_MUSIC} != 0"
        contentResolver.query(uri, cols, where, null, null)?.use { c ->
            while (c.moveToNext()) {
                val id = c.getLong(0)
                out.add(
                    mapOf(
                        "uri" to ContentUris.withAppendedId(uri, id).toString(),
                        "path" to c.getString(1),
                        "title" to c.getString(2),
                        "artist" to c.getString(3),
                        "album" to c.getString(4),
                        "durationMs" to c.getLong(5),
                        "track" to c.getInt(6),
                        "year" to c.getInt(7),
                        "modified" to c.getLong(8),
                        "size" to c.getLong(9),
                    ),
                )
            }
        }
        return out
    }

    companion object {
        private const val AUDIO_PERMISSION_REQUEST = 4207

        @Volatile
        private var torchLight: TorchLight? = null

        private fun torch(context: Context): TorchLight =
            torchLight ?: synchronized(this) { torchLight ?: TorchLight(context).also { torchLight = it } }
    }
}
