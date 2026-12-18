package app.mesic.player.widgets

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.text.style.StyleSpan
import android.util.SizeF
import android.view.View
import android.widget.RemoteViews
import app.mesic.player.MainActivity
import app.mesic.player.R
import java.io.File
import kotlin.math.min

/** Every home-screen widget Mesic offers, with its provider (registered in the manifest). */
enum class WidgetKind(val provider: Class<out AppWidgetProvider>) {
    NOW_PLAYING(NowPlayingWidget::class.java),
    MINI(CompactPlayerWidget::class.java),
    COVER(CoverWidget::class.java),
    STRIP(StripWidget::class.java),
    ACTIONS(QuickActionsWidget::class.java),
}

/** Draws [kind] from the last [WidgetState], again whenever the launcher resizes it. */
abstract class MesicWidgetProvider(private val kind: WidgetKind) : AppWidgetProvider() {
    override fun onUpdate(context: Context, mgr: AppWidgetManager, ids: IntArray) =
        MediaWidgets.update(context, mgr, ids, kind)

    override fun onAppWidgetOptionsChanged(context: Context, mgr: AppWidgetManager, id: Int, options: Bundle) =
        MediaWidgets.update(context, mgr, intArrayOf(id), kind)
}

/**
 * Now playing, resizable: one row (the mini player), 4×2 (cover beside the song and the
 * controls, with shuffle and repeat when wide), or tall (a big cover, what plays next and
 * every control).
 */
class NowPlayingWidget : MesicWidgetProvider(WidgetKind.NOW_PLAYING)

/** Mini player: one row with a small cover, the song, play and next (wide: previous and Like). */
class CompactPlayerWidget : MesicWidgetProvider(WidgetKind.MINI)

/** Cover: the art edge to edge with play / pause; larger sizes add the song and the controls. */
class CoverWidget : MesicWidgetProvider(WidgetKind.COVER)

/** Strip: a slim capsule with a round cover, "Title · Artist", play and next. */
class StripWidget : MesicWidgetProvider(WidgetKind.STRIP)

/** Quick actions: play / pause, Shuffle Liked Songs, Search, On this device. */
class QuickActionsWidget : MesicWidgetProvider(WidgetKind.ACTIONS)

object MediaWidgets {
    /** One way of drawing a widget, used from [minSize] (dp) up. */
    private enum class Look(val layout: Int) {
        MINI(R.layout.widget_compact),
        MINI_WIDE(R.layout.widget_compact),
        NOW(R.layout.widget_now_playing),
        NOW_WIDE(R.layout.widget_now_playing),
        NOW_TALL(R.layout.widget_now_playing_large),
        COVER_SMALL(R.layout.widget_cover),
        COVER(R.layout.widget_cover),
        COVER_LARGE(R.layout.widget_cover),
        STRIP(R.layout.widget_pill),
        ACTIONS_ROW(R.layout.widget_actions),
        ACTIONS_GRID(R.layout.widget_actions_grid),
    }

    private fun looks(kind: WidgetKind): List<Pair<SizeF, Look>> = when (kind) {
        WidgetKind.NOW_PLAYING -> listOf(
            SizeF(110f, 40f) to Look.MINI,
            SizeF(280f, 40f) to Look.MINI_WIDE,
            SizeF(200f, 100f) to Look.NOW,
            SizeF(320f, 100f) to Look.NOW_WIDE,
            SizeF(200f, 250f) to Look.NOW_TALL,
        )
        WidgetKind.MINI -> listOf(
            SizeF(110f, 40f) to Look.MINI,
            SizeF(280f, 40f) to Look.MINI_WIDE,
        )
        WidgetKind.COVER -> listOf(
            SizeF(40f, 40f) to Look.COVER_SMALL,
            SizeF(140f, 110f) to Look.COVER,
            SizeF(220f, 180f) to Look.COVER_LARGE,
        )
        WidgetKind.STRIP -> listOf(SizeF(110f, 40f) to Look.STRIP)
        WidgetKind.ACTIONS -> listOf(
            SizeF(110f, 40f) to Look.ACTIONS_ROW,
            SizeF(110f, 100f) to Look.ACTIONS_GRID,
        )
    }

    fun update(context: Context, mgr: AppWidgetManager, ids: IntArray, kind: WidgetKind) {
        val state = WidgetState.load(context)
        val art = Art(state.artPath)
        val looks = looks(kind)
        for (id in ids) {
            val views = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                // Android 12+: the launcher picks the layout for the size it shows.
                RemoteViews(looks.associate { (size, look) -> size to build(context, state, art, look) })
            } else {
                val o = mgr.getAppWidgetOptions(id)
                // Portrait: the widget is its min width wide and its max height tall.
                val w = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0).toFloat()
                val h = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0).toFloat()
                build(context, state, art, pick(looks, w, h))
            }
            try {
                mgr.updateAppWidget(id, views)
            } catch (_: Exception) {
                // A widget removed meanwhile, or a launcher that refused the update.
            }
        }
    }

    /** As Android 12+ does: the closest look that fits [w]×[h] dp, else the smallest. */
    private fun pick(looks: List<Pair<SizeF, Look>>, w: Float, h: Float): Look {
        if (w <= 0f || h <= 0f) return looks.first().second
        return looks
            .filter { (s, _) -> s.width <= w && s.height <= h }
            .minByOrNull { (s, _) -> (w - s.width) * (w - s.width) + (h - s.height) * (h - s.height) }
            ?.second ?: looks.first().second
    }

    private fun build(context: Context, s: WidgetState, art: Art, look: Look): RemoteViews {
        val v = RemoteViews(context.packageName, look.layout)
        v.setOnClickPendingIntent(R.id.widget_root, openApp(context))
        when (look) {
            Look.ACTIONS_ROW, Look.ACTIONS_GRID -> actions(context, v, s)
            Look.STRIP -> strip(context, v, s, art)
            else -> player(context, v, s, art, look)
        }
        return v
    }

    // ---------- the player looks ----------

    private fun player(context: Context, v: RemoteViews, s: WidgetState, art: Art, look: Look) {
        val cover = look == Look.COVER_SMALL || look == Look.COVER || look == Look.COVER_LARGE
        v.setTextViewText(R.id.widget_title, if (s.hasTrack) s.title else context.getString(R.string.widget_nothing_playing))
        v.setTextViewText(R.id.widget_artist, if (s.hasTrack) s.artist else context.getString(R.string.widget_tap_to_open))
        // Small covers are rounded here too (before Android 12 nothing clips them); covers that
        // fill a box of any shape are clipped by their view instead.
        val bitmap = if (look == Look.MINI || look == Look.MINI_WIDE) art.rounded() else art.plain()
        if (bitmap != null) {
            v.setImageViewBitmap(R.id.widget_art, bitmap)
        } else {
            v.setImageViewResource(R.id.widget_art, R.drawable.widget_art_placeholder)
        }
        playButton(context, v, s)
        v.setOnClickPendingIntent(R.id.widget_next, WidgetActionReceiver.intent(context, WidgetActionReceiver.NEXT))
        v.setOnClickPendingIntent(R.id.widget_prev, WidgetActionReceiver.intent(context, WidgetActionReceiver.PREVIOUS))

        val showLike = when (look) {
            Look.MINI, Look.COVER_SMALL, Look.COVER -> false
            else -> true
        }
        like(context, v, s, showLike)

        when (look) {
            Look.MINI -> {}
            Look.MINI_WIDE -> v.setViewVisibility(R.id.widget_prev, View.VISIBLE)
            Look.NOW -> {}
            Look.NOW_WIDE -> {
                modes(context, v, s, show = s.hasTrack)
                album(v, s)
            }
            Look.NOW_TALL -> {
                // Kept in place (invisible) without a song, so the controls stay centred.
                modes(context, v, s, show = true)
                if (!s.hasTrack) {
                    v.setViewVisibility(R.id.widget_shuffle, View.INVISIBLE)
                    v.setViewVisibility(R.id.widget_repeat, View.INVISIBLE)
                }
                v.setTextViewText(
                    R.id.widget_header,
                    context.getString(
                        when {
                            !s.hasTrack -> R.string.tile_label
                            s.playing -> R.string.widget_header_now_playing
                            else -> R.string.widget_header_paused
                        },
                    ),
                )
                val line = listOf(s.artist, s.album).filter { it.isNotBlank() }.joinToString(" · ")
                if (s.hasTrack) v.setTextViewText(R.id.widget_artist, line)
                val next = s.upNext
                if (s.hasTrack && !next.isNullOrBlank()) {
                    v.setTextViewText(R.id.widget_up_next, context.getString(R.string.widget_up_next, next))
                    v.setViewVisibility(R.id.widget_up_next, View.VISIBLE)
                } else {
                    v.setViewVisibility(R.id.widget_up_next, View.GONE)
                }
            }
            // Just the button, at the bottom right.
            Look.COVER_SMALL -> v.setViewVisibility(R.id.widget_text, View.INVISIBLE)
            Look.COVER -> {}
            Look.COVER_LARGE -> {
                v.setViewVisibility(R.id.widget_prev, View.VISIBLE)
                v.setViewVisibility(R.id.widget_next, View.VISIBLE)
                if (s.liked != null && s.hasTrack) v.setViewVisibility(R.id.widget_scrim_top, View.VISIBLE)
            }
            else -> {}
        }
        if (cover && bitmap == null) {
            // No art: the placeholder is light in light mode, so no scrim over it.
            v.setViewVisibility(R.id.widget_scrim, View.GONE)
        }
    }

    private fun playButton(context: Context, v: RemoteViews, s: WidgetState) {
        v.setImageViewResource(R.id.widget_play, if (s.playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play)
        v.setContentDescription(R.id.widget_play, context.getString(if (s.playing) R.string.widget_pause else R.string.widget_play))
        v.setOnClickPendingIntent(R.id.widget_play, WidgetActionReceiver.intent(context, WidgetActionReceiver.TOGGLE))
    }

    private fun like(context: Context, v: RemoteViews, s: WidgetState, show: Boolean) {
        val liked = s.liked
        if (!show || liked == null || !s.hasTrack) {
            v.setViewVisibility(R.id.widget_like, View.GONE)
            return
        }
        v.setViewVisibility(R.id.widget_like, View.VISIBLE)
        v.setImageViewResource(R.id.widget_like, if (liked) R.drawable.ic_widget_like_on else R.drawable.ic_widget_like_off)
        v.setContentDescription(R.id.widget_like, context.getString(if (liked) R.string.widget_unlike else R.string.widget_like))
        v.setOnClickPendingIntent(R.id.widget_like, WidgetActionReceiver.intent(context, WidgetActionReceiver.LIKE))
    }

    /** Shuffle and repeat, lit in the accent color when on. */
    private fun modes(context: Context, v: RemoteViews, s: WidgetState, show: Boolean) {
        val vis = if (show) View.VISIBLE else View.GONE
        v.setViewVisibility(R.id.widget_shuffle, vis)
        v.setViewVisibility(R.id.widget_repeat, vis)
        if (!show) return
        v.setImageViewResource(R.id.widget_shuffle, if (s.shuffle) R.drawable.ic_widget_shuffle_on else R.drawable.ic_widget_shuffle_off)
        v.setContentDescription(R.id.widget_shuffle, context.getString(if (s.shuffle) R.string.widget_shuffle_on else R.string.widget_shuffle))
        v.setOnClickPendingIntent(R.id.widget_shuffle, WidgetActionReceiver.intent(context, WidgetActionReceiver.SHUFFLE))
        val (icon, label) = when (s.repeat) {
            WidgetState.REPEAT_ALL -> R.drawable.ic_widget_repeat_on to R.string.widget_repeat_all
            WidgetState.REPEAT_ONE -> R.drawable.ic_widget_repeat_one to R.string.widget_repeat_one
            else -> R.drawable.ic_widget_repeat_off to R.string.widget_repeat
        }
        v.setImageViewResource(R.id.widget_repeat, icon)
        v.setContentDescription(R.id.widget_repeat, context.getString(label))
        v.setOnClickPendingIntent(R.id.widget_repeat, WidgetActionReceiver.intent(context, WidgetActionReceiver.REPEAT))
    }

    private fun album(v: RemoteViews, s: WidgetState) {
        if (s.hasTrack && s.album.isNotBlank()) {
            v.setTextViewText(R.id.widget_album, s.album)
            v.setViewVisibility(R.id.widget_album, View.VISIBLE)
        } else {
            v.setViewVisibility(R.id.widget_album, View.GONE)
        }
    }

    // ---------- Strip ----------

    private fun strip(context: Context, v: RemoteViews, s: WidgetState, art: Art) {
        val text = if (!s.hasTrack) {
            context.getString(R.string.widget_nothing_playing)
        } else {
            SpannableStringBuilder().apply {
                append(s.title, StyleSpan(android.graphics.Typeface.BOLD), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                if (s.artist.isNotBlank()) {
                    append("  ·  ${s.artist}", ForegroundColorSpan(context.getColor(R.color.widget_on_surface_variant)), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
            }
        }
        v.setTextViewText(R.id.widget_title, text)
        val bitmap = art.circle()
        if (bitmap != null) {
            v.setImageViewBitmap(R.id.widget_art, bitmap)
        } else {
            v.setImageViewResource(R.id.widget_art, R.drawable.widget_art_placeholder_circle)
        }
        playButton(context, v, s)
        v.setOnClickPendingIntent(R.id.widget_next, WidgetActionReceiver.intent(context, WidgetActionReceiver.NEXT))
    }

    // ---------- Quick actions ----------

    private fun actions(context: Context, v: RemoteViews, s: WidgetState) {
        v.setImageViewResource(R.id.widget_action_play_icon, if (s.playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play)
        v.setTextViewText(
            R.id.widget_action_play_label,
            context.getString(
                when {
                    s.playing -> R.string.widget_pause
                    s.hasTrack -> R.string.widget_resume
                    else -> R.string.widget_play
                },
            ),
        )
        v.setContentDescription(
            R.id.widget_action_play,
            if (s.hasTrack) "${context.getString(if (s.playing) R.string.widget_pause else R.string.widget_resume)}: ${s.title}" else context.getString(R.string.widget_play),
        )
        v.setOnClickPendingIntent(R.id.widget_action_play, WidgetActionReceiver.intent(context, WidgetActionReceiver.TOGGLE))
        v.setOnClickPendingIntent(R.id.widget_action_shuffle, link(context, "mesic://shortcut/shuffle-liked"))
        v.setOnClickPendingIntent(R.id.widget_action_search, link(context, "mesic://shortcut/search"))
        v.setOnClickPendingIntent(R.id.widget_action_device, link(context, "mesic://shortcut/device"))
    }

    // ---------- intents ----------

    private fun openApp(context: Context): PendingIntent = PendingIntent.getActivity(
        context,
        0,
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    /** Opens the app on a `mesic://shortcut/…` link, as the launcher shortcuts do (deep_links.dart). */
    private fun link(context: Context, url: String): PendingIntent = PendingIntent.getActivity(
        context,
        url.hashCode(),
        Intent(Intent.ACTION_VIEW, Uri.parse(url), context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    // ---------- the cover ----------

    /**
     * The cover, decoded once per update and only in the shapes a layout asks for. Kept small:
     * widget bitmaps travel through a size-limited binder call, once per size a layout is for
     * (the same Bitmap object is only sent once).
     */
    private class Art(private val path: String?) {
        private var decoded = false
        private var source: Bitmap? = null
        private var roundedArt: Bitmap? = null
        private var circleArt: Bitmap? = null

        fun plain(): Bitmap? {
            if (!decoded) {
                decoded = true
                source = decode(path, PLAIN_PX)
            }
            return source
        }

        fun rounded(): Bitmap? = roundedArt ?: plain()?.let { clip(it, SMALL_PX, 0.22f) }?.also { roundedArt = it }

        fun circle(): Bitmap? = circleArt ?: plain()?.let { clip(it, SMALL_PX, 0.5f) }?.also { circleArt = it }

        companion object {
            private const val PLAIN_PX = 360
            private const val SMALL_PX = 160

            fun decode(path: String?, max: Int): Bitmap? {
                if (path == null) return null
                return try {
                    val f = File(path)
                    if (!f.exists()) return null
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(path, bounds)
                    var sample = 1
                    while (bounds.outWidth / (sample * 2) >= max && bounds.outHeight / (sample * 2) >= max) sample *= 2
                    val b = BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: return null
                    val side = min(b.width, b.height)
                    if (side <= max) return b
                    val scale = max.toFloat() / side
                    Bitmap.createScaledBitmap(b, (b.width * scale).toInt().coerceAtLeast(1), (b.height * scale).toInt().coerceAtLeast(1), true)
                } catch (_: Exception) {
                    null
                } catch (_: OutOfMemoryError) {
                    null
                }
            }

            /** [src] centre-cropped to a [size]² square with corners of [radius] × size (0.5: a circle). */
            fun clip(src: Bitmap, size: Int, radius: Float): Bitmap? = try {
                val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
                val scale = size / min(src.width, src.height).toFloat()
                val shader = BitmapShader(src, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP).apply {
                    setLocalMatrix(
                        Matrix().apply {
                            setScale(scale, scale)
                            postTranslate((size - src.width * scale) / 2f, (size - src.height * scale) / 2f)
                        },
                    )
                }
                val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG).apply { this.shader = shader }
                val r = size * radius
                Canvas(out).drawRoundRect(0f, 0f, size.toFloat(), size.toFloat(), r, r, paint)
                out
            } catch (_: Exception) {
                null
            } catch (_: OutOfMemoryError) {
                null
            }
        }
    }
}
