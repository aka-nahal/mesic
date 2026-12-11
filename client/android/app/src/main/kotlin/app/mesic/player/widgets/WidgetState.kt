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
) {
    fun save(context: Context) {
        prefs(context).edit()
            .putBoolean("hasTrack", hasTrack)
            .putString("title", title)
            .putString("artist", artist)
            .putString("artPath", artPath)
            .putBoolean("playing", playing)
            .putInt("liked", when (liked) { null -> -1; true -> 1; false -> 0 })
            .apply()
    }

    companion object {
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
            )
        }

        fun fromMap(m: Map<*, *>): WidgetState = WidgetState(
            hasTrack = m["hasTrack"] as? Boolean ?: false,
            title = m["title"] as? String ?: "",
            artist = m["artist"] as? String ?: "",
            artPath = m["artPath"] as? String,
            playing = m["playing"] as? Boolean ?: false,
            liked = m["liked"] as? Boolean,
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
            for (cls in listOf(NowPlayingWidget::class.java, CompactPlayerWidget::class.java)) {
                val ids = mgr.getAppWidgetIds(ComponentName(context, cls))
                if (ids.isNotEmpty()) MediaWidgets.update(context, mgr, ids, compactOnly = cls == CompactPlayerWidget::class.java)
            }
        }
    }
}
