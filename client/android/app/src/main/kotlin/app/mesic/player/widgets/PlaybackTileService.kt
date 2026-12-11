package app.mesic.player.widgets

import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.view.KeyEvent
import androidx.annotation.RequiresApi
import app.mesic.player.R

/** Quick Settings tile: play / pause Mesic; shows the song while it plays. */
@RequiresApi(Build.VERSION_CODES.N)
class PlaybackTileService : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        render()
    }

    override fun onClick() {
        super.onClick()
        WidgetActionReceiver.mediaKey(this, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
        // The app publishes the new state in a moment; flip the tile right away meanwhile.
        val s = WidgetState.load(this)
        render(s.copy(playing = !s.playing))
    }

    private fun render(s: WidgetState = WidgetState.load(this)) {
        val tile = qsTile ?: return
        tile.state = if (s.playing) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.icon = Icon.createWithResource(this, if (s.playing) R.drawable.ic_widget_pause else R.drawable.ic_stat_mesic)
        tile.label = getString(R.string.tile_label)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = if (s.hasTrack) s.title else getString(R.string.widget_nothing_playing)
        }
        tile.contentDescription = getString(if (s.playing) R.string.widget_pause else R.string.widget_play)
        tile.updateTile()
    }
}
