package app.mesic.player

import android.Manifest
import android.content.ContentUris
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.Settings
import android.view.WindowManager
import androidx.core.content.FileProvider
import app.mesic.player.widgets.WidgetState
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

// Shares the FlutterEngine with the background audio service (media notification, lock screen).
class MainActivity : AudioServiceActivity() {
    private var pendingPermission: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // In-app updates (lib/core/platform/updates.dart): install a downloaded release APK.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.mesic.player/updates")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path == null) {
                            result.error("args", "path missing", null)
                        } else {
                            try {
                                result.success(installApk(File(path)))
                            } catch (e: Exception) {
                                result.error("install", e.message, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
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
        // The full-screen player (lib/core/platform/window_mode.dart). Immersive mode itself is
        // set from Dart; here: keep the screen on while it plays, and battery saver.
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

    /** "started", or "permission" after sending the user to allow installs from Mesic. */
    private fun installApk(apk: File): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
            startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            return "permission"
        }
        val uri = FileProvider.getUriForFile(this, "$packageName.updates", apk)
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(intent)
        return "started"
    }

    companion object {
        private const val AUDIO_PERMISSION_REQUEST = 4207
    }
}
