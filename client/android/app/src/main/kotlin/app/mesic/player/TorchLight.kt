package app.mesic.player

import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

// The camera flash as a light (lib/core/lights/flash_lights.dart): off, or on at a level from 1
// to [levels]. Android 13+ phones whose camera reports brightness levels dim it; others only
// switch it on and off (levels == 1). No camera permission: the camera itself is never opened.
//
// Calls go to a thread of their own, and only the latest level is applied, so a slow camera
// service never holds up the caller or builds a backlog.
class TorchLight(context: Context) {
    private val cameras = context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
    private val cameraId: String? = findCamera()

    /** Brightness levels the flash offers (0: no flash). */
    val levels: Int = cameraId?.let { levelsOf(it) } ?: 0

    private val thread = HandlerThread("mesic-torch").apply { start() }
    private val handler = Handler(thread.looper)
    private val wanted = AtomicInteger(0)
    private val queued = AtomicBoolean(false)
    private var applied = 0

    /** Another app holds the camera (or the flash), so it can't be used right now. */
    @Volatile
    private var busy = false

    init {
        val id = cameraId
        if (id != null) {
            cameras?.registerTorchCallback(object : CameraManager.TorchCallback() {
                override fun onTorchModeUnavailable(camera: String) {
                    if (camera == id) busy = true
                }

                override fun onTorchModeChanged(camera: String, enabled: Boolean) {
                    if (camera != id) return
                    busy = false
                    // Turned off from outside (the Quick Settings tile): set it again next time.
                    if (!enabled) applied = 0
                }
            }, handler)
        }
    }

    /** Off (0) or on at [level] (clamped to 1..[levels]). Returns at once. */
    fun set(level: Int) {
        wanted.set(level.coerceIn(0, levels.coerceAtLeast(0)))
        if (queued.compareAndSet(false, true)) handler.post { applyLevel() }
    }

    private fun applyLevel() {
        queued.set(false)
        val id = cameraId ?: return
        val cm = cameras ?: return
        val level = wanted.get()
        if (level == applied || busy) return
        try {
            when {
                level <= 0 -> cm.setTorchMode(id, false)
                levels > 1 && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ->
                    cm.turnOnTorchWithStrengthLevel(id, level)
                else -> cm.setTorchMode(id, true)
            }
            applied = level
        } catch (_: Exception) {
            // In use by the camera, or gone: the next level tries again.
            applied = -1
        }
    }

    /** The back camera with a flash, else any camera with one. */
    private fun findCamera(): String? {
        val cm = cameras ?: return null
        return try {
            val withFlash = cm.cameraIdList.filter {
                cm.getCameraCharacteristics(it).get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            }
            withFlash.firstOrNull {
                cm.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) ==
                    CameraCharacteristics.LENS_FACING_BACK
            } ?: withFlash.firstOrNull()
        } catch (_: Exception) {
            null
        }
    }

    private fun levelsOf(id: String): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return 1
        return try {
            val max = cameras?.getCameraCharacteristics(id)?.get(CameraCharacteristics.FLASH_INFO_STRENGTH_MAXIMUM_LEVEL)
            if (max != null && max > 1) max else 1
        } catch (_: Exception) {
            1
        }
    }
}
