package app.mesic.player.widgets

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import app.mesic.player.MainActivity
import app.mesic.player.R
import java.io.File

/** The resizable now-playing widget: cover, title, artist, previous / play / next and like. */
class NowPlayingWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, mgr: AppWidgetManager, ids: IntArray) =
        MediaWidgets.update(context, mgr, ids, compactOnly = false)

    override fun onAppWidgetOptionsChanged(context: Context, mgr: AppWidgetManager, id: Int, options: Bundle) =
        MediaWidgets.update(context, mgr, intArrayOf(id), compactOnly = false)
}

/** One row: small cover, title, artist, play / next. */
class CompactPlayerWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, mgr: AppWidgetManager, ids: IntArray) =
        MediaWidgets.update(context, mgr, ids, compactOnly = true)
}

object MediaWidgets {
    /** Below this height (dp) the full widget switches to the one-row layout. */
    private const val FULL_MIN_HEIGHT_DP = 100f

    fun update(context: Context, mgr: AppWidgetManager, ids: IntArray, compactOnly: Boolean) {
        val state = WidgetState.load(context)
        val art = loadArt(state.artPath)
        for (id in ids) {
            val views = if (compactOnly) {
                build(context, state, art, full = false)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                // Android 12+: the launcher picks the layout for the size it shows.
                RemoteViews(
                    mapOf(
                        SizeF(110f, 40f) to build(context, state, art, full = false),
                        SizeF(200f, FULL_MIN_HEIGHT_DP) to build(context, state, art, full = true),
                    ),
                )
            } else {
                val h = mgr.getAppWidgetOptions(id).getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 110)
                build(context, state, art, full = h >= FULL_MIN_HEIGHT_DP)
            }
            mgr.updateAppWidget(id, views)
        }
    }

    private fun build(context: Context, s: WidgetState, art: Bitmap?, full: Boolean): RemoteViews {
        val v = RemoteViews(context.packageName, if (full) R.layout.widget_now_playing else R.layout.widget_compact)
        v.setTextViewText(R.id.widget_title, if (s.hasTrack) s.title else context.getString(R.string.widget_nothing_playing))
        v.setTextViewText(R.id.widget_artist, if (s.hasTrack) s.artist else context.getString(R.string.widget_tap_to_open))
        if (art != null) {
            v.setImageViewBitmap(R.id.widget_art, art)
        } else {
            v.setImageViewResource(R.id.widget_art, R.drawable.widget_art_placeholder)
        }
        v.setImageViewResource(R.id.widget_play, if (s.playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play)
        v.setContentDescription(R.id.widget_play, context.getString(if (s.playing) R.string.widget_pause else R.string.widget_play))
        v.setOnClickPendingIntent(R.id.widget_root, openApp(context))
        v.setOnClickPendingIntent(R.id.widget_play, WidgetActionReceiver.intent(context, WidgetActionReceiver.TOGGLE))
        v.setOnClickPendingIntent(R.id.widget_next, WidgetActionReceiver.intent(context, WidgetActionReceiver.NEXT))
        if (full) {
            v.setOnClickPendingIntent(R.id.widget_prev, WidgetActionReceiver.intent(context, WidgetActionReceiver.PREVIOUS))
            val liked = s.liked
            if (liked == null || !s.hasTrack) {
                v.setViewVisibility(R.id.widget_like, View.GONE)
            } else {
                v.setViewVisibility(R.id.widget_like, View.VISIBLE)
                v.setImageViewResource(R.id.widget_like, if (liked) R.drawable.ic_media_favorite else R.drawable.ic_media_favorite_border)
                v.setContentDescription(
                    R.id.widget_like,
                    context.getString(if (liked) R.string.widget_unlike else R.string.widget_like),
                )
                v.setOnClickPendingIntent(R.id.widget_like, WidgetActionReceiver.intent(context, WidgetActionReceiver.LIKE))
            }
        }
        return v
    }

    private fun openApp(context: Context): PendingIntent = PendingIntent.getActivity(
        context,
        0,
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    /** The cover, decoded small: widget bitmaps travel through a size-limited binder call. */
    private fun loadArt(path: String?): Bitmap? {
        if (path == null) return null
        return try {
            val f = File(path)
            if (!f.exists()) return null
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            var sample = 1
            while (bounds.outWidth / (sample * 2) >= 256 && bounds.outHeight / (sample * 2) >= 256) sample *= 2
            BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
        } catch (_: Exception) {
            null
        }
    }
}
