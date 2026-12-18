package app.mesic.player.widgets

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.service.quicksettings.TileService

/**
 * What the home-screen widgets and the Quick Settings tile show: the song playing, written by
 * the app (lib/core/platform/android_widgets.dart over the "mesic/widgets" channel) and kept in
 * SharedPreferences so widgets can redraw while the app is not running.
 */
data class WidgetState(
    val hasTrack: Boolean = false,
    val title: String = "",
    val artist: String = "",
    /** A cover file the app wrote for the media controls (lib/core/player/media_art.dart). */
    val artPath: String? = null,
    val playing: Boolean = false,
    /** null: the song can't be liked (on this device, signed out, guest). */
    val liked: Boolean? = null,
    val album: String = "",
    val shuffle: Boolean = false,
    /** [REPEAT_OFF], [REPEAT_ALL] or [REPEAT_ONE]. */
    val repeat: Int = REPEAT_OFF,
    /** "Title · Artist" of the song after this one; null when nothing follows. */
    val upNext: String? = null,
    /** Where the song was ([positionMs]) at [positionAt] (wall clock, ms); its length, 0 if unknown. */
    val positionMs: Long = 0,
    val positionAt: Long = 0,
    val durationMs: Long = 0,
) {
    /** Where the song is now: it moved on since [positionAt] while playing. */
    fun positionNow(now: Long = System.currentTimeMillis()): Long {
        val moved = if (playing && positionAt > 0) (now - positionAt).coerceAtLeast(0L) else 0L
        val p = (positionMs + moved).coerceAtLeast(0)
        return if (durationMs > 0) p.coerceAtMost(durationMs) else p
    }

    fun save(context: Context) {
        prefs(context).edit()
            .putBoolean("hasTrack", hasTrack)
            .putString("title", title)
            .putString("artist", artist)
            .putString("artPath", artPath)
            .putBoolean("playing", playing)
            .putInt("liked", when (liked) { null -> -1; true -> 1; false -> 0 })
            .putString("album", album)
            .putBoolean("shuffle", shuffle)
            .putInt("repeat", repeat)
            .putString("upNext", upNext)
            .putLong("positionMs", positionMs)
            .putLong("positionAt", positionAt)
            .putLong("durationMs", durationMs)
            .apply()
    }

    companion object {
        const val REPEAT_OFF = 0
        const val REPEAT_ALL = 1
        const val REPEAT_ONE = 2

        private fun prefs(context: Context) = context.getSharedPreferences("mesic_widgets", Context.MODE_PRIVATE)

        fun load(context: Context): WidgetState {
            val p = prefs(context)
            return WidgetState(
                hasTrack = p.getBoolean("hasTrack", false),
                title = p.getString("title", "") ?: "",
                artist = p.getString("artist", "") ?: "",
                artPath = p.getString("artPath", null),
                playing = p.getBoolean("playing", false),
                liked = when (p.getInt("liked", -1)) { 1 -> true; 0 -> false; else -> null },
                album = p.getString("album", "") ?: "",
                shuffle = p.getBoolean("shuffle", false),
                repeat = p.getInt("repeat", REPEAT_OFF),
                upNext = p.getString("upNext", null),
                positionMs = p.getLong("positionMs", 0),
                positionAt = p.getLong("positionAt", 0),
                durationMs = p.getLong("durationMs", 0),
            )
        }

        fun fromMap(m: Map<*, *>): WidgetState = WidgetState(
            hasTrack = m["hasTrack"] as? Boolean ?: false,
            title = m["title"] as? String ?: "",
            artist = m["artist"] as? String ?: "",
            artPath = m["artPath"] as? String,
            playing = m["playing"] as? Boolean ?: false,
            liked = m["liked"] as? Boolean,
            album = m["album"] as? String ?: "",
            shuffle = m["shuffle"] as? Boolean ?: false,
            repeat = when (m["repeat"] as? String) { "all" -> REPEAT_ALL; "one" -> REPEAT_ONE; else -> REPEAT_OFF },
            upNext = m["upNext"] as? String,
            positionMs = (m["positionMs"] as? Number)?.toLong() ?: 0,
            positionAt = (m["positionAt"] as? Number)?.toLong() ?: 0,
            durationMs = (m["durationMs"] as? Number)?.toLong() ?: 0,
        )

        /** Stores [state] and redraws every widget and the tile. */
        fun publish(context: Context, state: WidgetState) {
            val app = context.applicationContext
            state.save(app)
            refreshWidgets(app)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                try {
                    TileService.requestListeningState(app, ComponentName(app, PlaybackTileService::class.java))
                } catch (_: Exception) {
                    // The tile isn't added (or the system refused): nothing to update.
                }
            }
        }

        fun refreshWidgets(context: Context) {
            val mgr = AppWidgetManager.getInstance(context)
            for (kind in WidgetKind.entries) {
                val ids = mgr.getAppWidgetIds(ComponentName(context, kind.provider))
                if (ids.isNotEmpty()) MediaWidgets.update(context, mgr, ids, kind)
            }
        }
    }
}
