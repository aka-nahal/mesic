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
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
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
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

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
    /**
     * One way of drawing a widget, used from its min size (dp) up. [aspect]: width / height of
     * the blurred backdrop drawn for it on Android 12+ (before, the real size is known).
     */
    private enum class Look(val layout: Int, val aspect: Float) {
        MINI(R.layout.widget_compact, 4.5f),
        MINI_WIDE(R.layout.widget_compact, 5.5f),
        NOW(R.layout.widget_now_playing, 2.2f),
        NOW_WIDE(R.layout.widget_now_playing, 2.8f),
        NOW_TALL(R.layout.widget_now_playing_large, 0.8f),
        COVER_SMALL(R.layout.widget_cover, 1f),
        COVER(R.layout.widget_cover, 1f),
        COVER_LARGE(R.layout.widget_cover, 1f),
        STRIP(R.layout.widget_pill, 6.5f),
        ACTIONS_ROW(R.layout.widget_actions, 4.5f),
        ACTIONS_GRID(R.layout.widget_actions_grid, 1.2f),
        ;

        val isCover get() = this == COVER_SMALL || this == COVER || this == COVER_LARGE
        val isMini get() = this == MINI || this == MINI_WIDE
        val isNow get() = this == NOW || this == NOW_WIDE || this == NOW_TALL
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
        val art = Art.forPath(state.artPath)
        val looks = looks(kind)
        for (id in ids) {
            val views = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    // Android 12+: the launcher picks the layout for the size it shows, and clips
                    // it to the widget's rounded shape.
                    RemoteViews(looks.associate { (size, look) -> size to build(context, state, art, look, null) })
                } else {
                    val o = mgr.getAppWidgetOptions(id)
                    // Portrait: the widget is its min width wide and its max height tall.
                    val w = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0).toFloat()
                    val h = o.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0).toFloat()
                    val look = pick(looks, w, h)
                    // Nothing clips widgets here: the backdrop is drawn with the corners rounded.
                    val size = if (w > 0f && h > 0f) SizeF(w, h) else SizeF(look.aspect * 100f, 100f)
                    build(context, state, art, look, size)
                }
            } catch (_: Exception) {
                continue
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

    /** [size]: the widget's size in dp before Android 12 (corners baked into the backdrop). */
    private fun build(context: Context, s: WidgetState, art: Art, look: Look, size: SizeF?): RemoteViews {
        val v = RemoteViews(context.packageName, look.layout)
        v.setOnClickPendingIntent(R.id.widget_root, openApp(context))
        val tone = art.tone
        if (!look.isCover) backdrop(context, v, art, look, size)
        when (look) {
            Look.ACTIONS_ROW, Look.ACTIONS_GRID -> actions(context, v, s, tone)
            Look.STRIP -> strip(context, v, s, art, tone)
            else -> player(context, v, s, art, tone, look)
        }
        if (look.isCover && size != null) coverBeforeS(context, v, s, art, size)
        return v
    }

    /**
     * Before Android 12 nothing clips a widget to its rounded shape: the Cover widget's art is
     * drawn at the widget's shape with the shade and the corners in it, and the shade and the
     * bar along the foot (square-cornered views) are left out.
     */
    private fun coverBeforeS(context: Context, v: RemoteViews, s: WidgetState, art: Art, size: SizeF) {
        val dm = context.resources.displayMetrics
        val scale = min(1f, 320f / (size.width * dm.density))
        val w = (size.width * dm.density * scale).roundToInt().coerceAtLeast(8)
        val h = (size.height * dm.density * scale).roundToInt().coerceAtLeast(8)
        val b = art.shaped(w, h, context.resources.getDimension(R.dimen.widget_radius) * scale) ?: return
        v.setImageViewBitmap(R.id.widget_art, b)
        v.setViewVisibility(R.id.widget_scrim, View.GONE)
        v.setViewVisibility(R.id.widget_scrim_top, View.GONE)
        v.setViewVisibility(R.id.widget_progress, View.GONE)
    }

    private fun backdrop(context: Context, v: RemoteViews, art: Art, look: Look, size: SizeF?) {
        val dm = context.resources.displayMetrics
        val (w, h, radius) = if (size != null) {
            // Real size: at most 360 px wide, corners as the launcher would round them.
            val scale = min(1f, 360f / (size.width * dm.density))
            val wPx = (size.width * dm.density * scale).roundToInt().coerceAtLeast(8)
            val hPx = (size.height * dm.density * scale).roundToInt().coerceAtLeast(8)
            val r = if (look == Look.STRIP) {
                hPx / 2f
            } else {
                context.resources.getDimension(R.dimen.widget_radius) * scale
            }
            Triple(wPx, hPx, r)
        } else {
            val wPx = 180
            Triple(wPx, (wPx / look.aspect).roundToInt().coerceAtLeast(8), 0f)
        }
        val b = art.backdrop(w, h, radius)
        if (b != null) v.setImageViewBitmap(R.id.widget_bg, b)
    }

    // ---------- the player looks ----------

    private fun player(context: Context, v: RemoteViews, s: WidgetState, art: Art, tone: Tone, look: Look) {
        v.setTextViewText(R.id.widget_title, if (s.hasTrack) s.title else context.getString(R.string.widget_nothing_playing))
        v.setTextViewText(R.id.widget_artist, if (s.hasTrack) s.artist else context.getString(R.string.widget_tap_to_open))
        val bitmap = if (look.isCover) art.plain() else art.rounded()
        if (bitmap != null) {
            v.setImageViewBitmap(R.id.widget_art, bitmap)
        } else {
            v.setImageViewResource(R.id.widget_art, R.drawable.widget_art_placeholder)
        }
        playButton(context, v, s, tone)
        button(context, v, R.id.widget_next, WidgetActionReceiver.NEXT)
        button(context, v, R.id.widget_prev, WidgetActionReceiver.PREVIOUS)

        val showLike = when (look) {
            Look.MINI, Look.COVER_SMALL, Look.COVER -> false
            else -> true
        }
        like(context, v, s, tone, showLike)
        progress(v, s, tone, look)

        if (look.isNow) {
            v.setTextColor(R.id.widget_header, tone.accentOnDark)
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
        }
        when (look) {
            Look.MINI -> {}
            Look.MINI_WIDE -> v.setViewVisibility(R.id.widget_prev, View.VISIBLE)
            Look.NOW -> {}
            Look.NOW_WIDE -> {
                modes(context, v, s, tone, show = s.hasTrack)
                album(v, s)
            }
            Look.NOW_TALL -> {
                // Kept in place (invisible) without a song, so the controls stay centred.
                modes(context, v, s, tone, show = true)
                if (!s.hasTrack) {
                    v.setViewVisibility(R.id.widget_shuffle, View.INVISIBLE)
                    v.setViewVisibility(R.id.widget_repeat, View.INVISIBLE)
                }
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
                v.setViewVisibility(R.id.widget_frost, View.VISIBLE)
                v.setInt(R.id.widget_frost, "setColorFilter", tone.dark)
                if (s.liked != null && s.hasTrack) v.setViewVisibility(R.id.widget_scrim_top, View.VISIBLE)
            }
            else -> {}
        }
        if (look.isCover) {
            // The shade at the foot is the song's own dark colour.
            v.setInt(R.id.widget_scrim, "setColorFilter", tone.dark)
        }
    }

    /** A white control that sends [action]. */
    private fun button(context: Context, v: RemoteViews, id: Int, action: String) {
        v.setInt(id, "setColorFilter", Color.WHITE)
        v.setOnClickPendingIntent(id, WidgetActionReceiver.intent(context, action))
    }

    /** The round play button, filled with the song's colour. */
    private fun playButton(context: Context, v: RemoteViews, s: WidgetState, tone: Tone) {
        v.setInt(R.id.widget_play_bg, "setColorFilter", tone.accent)
        v.setImageViewResource(R.id.widget_play_icon, if (s.playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play)
        v.setInt(R.id.widget_play_icon, "setColorFilter", tone.onAccent)
        v.setContentDescription(R.id.widget_play, context.getString(if (s.playing) R.string.widget_pause else R.string.widget_play))
        v.setOnClickPendingIntent(R.id.widget_play, WidgetActionReceiver.intent(context, WidgetActionReceiver.TOGGLE))
    }

    private fun like(context: Context, v: RemoteViews, s: WidgetState, tone: Tone, show: Boolean) {
        val liked = s.liked
        if (!show || liked == null || !s.hasTrack) {
            v.setViewVisibility(R.id.widget_like, View.GONE)
            return
        }
        v.setViewVisibility(R.id.widget_like, View.VISIBLE)
        v.setImageViewResource(R.id.widget_like, if (liked) R.drawable.ic_widget_like_on else R.drawable.ic_widget_like_off)
        v.setInt(R.id.widget_like, "setColorFilter", if (liked) tone.accentOnDark else Color.WHITE)
        v.setInt(R.id.widget_like, "setImageAlpha", if (liked) 255 else 200)
        v.setContentDescription(R.id.widget_like, context.getString(if (liked) R.string.widget_unlike else R.string.widget_like))
        v.setOnClickPendingIntent(R.id.widget_like, WidgetActionReceiver.intent(context, WidgetActionReceiver.LIKE))
    }

    /** Shuffle and repeat, lit in the song's colour when on. */
    private fun modes(context: Context, v: RemoteViews, s: WidgetState, tone: Tone, show: Boolean) {
        val vis = if (show) View.VISIBLE else View.GONE
        v.setViewVisibility(R.id.widget_shuffle, vis)
        v.setViewVisibility(R.id.widget_repeat, vis)
        if (!show) return
        v.setImageViewResource(R.id.widget_shuffle, if (s.shuffle) R.drawable.ic_widget_shuffle_on else R.drawable.ic_widget_shuffle_off)
        v.setInt(R.id.widget_shuffle, "setColorFilter", if (s.shuffle) tone.accentOnDark else Color.WHITE)
        v.setInt(R.id.widget_shuffle, "setImageAlpha", if (s.shuffle) 255 else 150)
        v.setContentDescription(R.id.widget_shuffle, context.getString(if (s.shuffle) R.string.widget_shuffle_on else R.string.widget_shuffle))
        v.setOnClickPendingIntent(R.id.widget_shuffle, WidgetActionReceiver.intent(context, WidgetActionReceiver.SHUFFLE))
        val (icon, label) = when (s.repeat) {
            WidgetState.REPEAT_ALL -> R.drawable.ic_widget_repeat_on to R.string.widget_repeat_all
            WidgetState.REPEAT_ONE -> R.drawable.ic_widget_repeat_one to R.string.widget_repeat_one
            else -> R.drawable.ic_widget_repeat_off to R.string.widget_repeat
        }
        val on = s.repeat != WidgetState.REPEAT_OFF
        v.setImageViewResource(R.id.widget_repeat, icon)
        v.setInt(R.id.widget_repeat, "setColorFilter", if (on) tone.accentOnDark else Color.WHITE)
        v.setInt(R.id.widget_repeat, "setImageAlpha", if (on) 255 else 150)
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

    /**
     * How far the song is: a bar in the song's colour (as of this update; it moves on the next
     * one: play, pause, seek, next song) and, on Now playing, the elapsed time, which ticks
     * live (a Chronometer), and the length.
     */
    private fun progress(v: RemoteViews, s: WidgetState, tone: Tone, look: Look) {
        val dur = s.durationMs
        val known = s.hasTrack && dur > 0
        if (look.isNow) v.setViewVisibility(R.id.widget_progress_row, if (known) View.VISIBLE else View.GONE)
        if (!known) {
            if (!look.isNow) v.setViewVisibility(R.id.widget_progress, View.GONE)
            return
        }
        val pos = s.positionNow()
        v.setImageViewBitmap(R.id.widget_progress, Bars.progress(pos.toFloat() / dur, tone.accent))
        if (look.isNow) {
            v.setChronometer(R.id.widget_elapsed, SystemClock.elapsedRealtime() - pos, null, s.playing)
            v.setTextViewText(R.id.widget_total, clock(dur))
        }
    }

    private fun clock(ms: Long): String {
        val total = ms / 1000
        val h = total / 3600
        val m = (total / 60) % 60
        val sec = total % 60
        return if (h > 0) "%d:%02d:%02d".format(h, m, sec) else "%d:%02d".format(m, sec)
    }

    // ---------- Strip ----------

    private fun strip(context: Context, v: RemoteViews, s: WidgetState, art: Art, tone: Tone) {
        val text = if (!s.hasTrack) {
            context.getString(R.string.widget_nothing_playing)
        } else {
            SpannableStringBuilder().apply {
                append(s.title, StyleSpan(android.graphics.Typeface.BOLD), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                if (s.artist.isNotBlank()) {
                    append("  ·  ${s.artist}", ForegroundColorSpan(0xB3FFFFFF.toInt()), Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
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
        playButton(context, v, s, tone)
        button(context, v, R.id.widget_next, WidgetActionReceiver.NEXT)
    }

    // ---------- Quick actions ----------

    private fun actions(context: Context, v: RemoteViews, s: WidgetState, tone: Tone) {
        v.setInt(R.id.widget_action_play_bg, "setColorFilter", tone.accent)
        v.setImageViewResource(R.id.widget_action_play_icon, if (s.playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play)
        v.setInt(R.id.widget_action_play_icon, "setColorFilter", tone.onAccent)
        v.setTextColor(R.id.widget_action_play_label, tone.onAccent)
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
        for (icon in intArrayOf(R.id.widget_action_shuffle_icon, R.id.widget_action_search_icon, R.id.widget_action_device_icon)) {
            v.setInt(icon, "setColorFilter", Color.WHITE)
        }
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

    // ---------- the song's colours ----------

    /**
     * The colours of a song, from its cover: [accent] (vivid; the play button, the bar, lit
     * buttons), [accentOnDark] (the accent made light enough to read on the dark backdrop),
     * [dark] (a deep shade of it under text) and [onAccent] (black or white on the accent).
     */
    private data class Tone(val accent: Int, val accentOnDark: Int, val dark: Int, val onAccent: Int) {
        companion object {
            /** Mesic pink, when there is no cover or it has no colour to speak of. */
            val BRAND = of(0xFFD42A6C.toInt())

            fun of(color: Int): Tone {
                val hsv = FloatArray(3)
                Color.colorToHSV(color, hsv)
                val accent = Color.HSVToColor(floatArrayOf(hsv[0], hsv[1].coerceIn(0.45f, 0.9f), hsv[2].coerceIn(0.78f, 1f)))
                val light = Color.HSVToColor(floatArrayOf(hsv[0], hsv[1].coerceIn(0.3f, 0.6f), 1f))
                val dark = Color.HSVToColor(floatArrayOf(hsv[0], hsv[1].coerceIn(0.35f, 0.75f), 0.16f))
                val on = if (Color.luminance(accent) > 0.42f) 0xFF0B0B0C.toInt() else Color.WHITE
                return Tone(accent, light, dark, on)
            }

            /** Greys: a cover without colour keeps a quiet, neutral look. */
            val NEUTRAL = Tone(0xFFF4F4F5.toInt(), 0xFFF4F4F5.toInt(), 0xFF161618.toInt(), 0xFF0B0B0C.toInt())

            /**
             * The most vivid colour of [b]: hues weighted by saturation and by being neither
             * dark nor washed out; the most weighted hue's average colour.
             */
            fun from(b: Bitmap): Tone {
                val small = try {
                    Bitmap.createScaledBitmap(b, 28, 28, true)
                } catch (_: Exception) {
                    return BRAND
                }
                val px = IntArray(28 * 28)
                small.getPixels(px, 0, 28, 0, 0, 28, 28)
                val weight = FloatArray(24)
                val r = FloatArray(24)
                val g = FloatArray(24)
                val bl = FloatArray(24)
                val hsv = FloatArray(3)
                var colourful = 0f
                for (p in px) {
                    Color.colorToHSV(p, hsv)
                    if (hsv[2] < 0.18f) continue
                    val w = hsv[1] * hsv[1] * (1f - abs(hsv[2] - 0.72f)).coerceAtLeast(0f)
                    if (hsv[1] > 0.2f) colourful += 1f
                    val bin = ((hsv[0] / 15f).toInt()).coerceIn(0, 23)
                    weight[bin] += w
                    r[bin] += Color.red(p) * w
                    g[bin] += Color.green(p) * w
                    bl[bin] += Color.blue(p) * w
                }
                // Fewer than about 1 in 12 pixels with any colour: a black-and-white cover.
                if (colourful < px.size / 12f) return NEUTRAL
                var best = 0
                for (i in 1 until 24) if (weight[i] > weight[best]) best = i
                val w = weight[best]
                if (w <= 0f) return NEUTRAL
                return of(Color.rgb((r[best] / w).roundToInt(), (g[best] / w).roundToInt(), (bl[best] / w).roundToInt()))
            }
        }
    }

    // ---------- drawn pieces ----------

    private object Bars {
        private var key: Pair<Int, Int>? = null
        private var cached: Bitmap? = null

        /** A rounded bar [fraction] full in [color] on translucent white (stretched to fit). */
        fun progress(fraction: Float, color: Int): Bitmap {
            val w = 240
            val h = 8
            val filled = (fraction.coerceIn(0f, 1f) * w).roundToInt()
            val k = filled to color
            cached?.let { if (key == k) return it }
            val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            val c = Canvas(out)
            val p = Paint(Paint.ANTI_ALIAS_FLAG)
            p.color = 0x47FFFFFF
            c.drawRoundRect(RectF(0f, 0f, w.toFloat(), h.toFloat()), h / 2f, h / 2f, p)
            if (filled > 0) {
                p.color = color
                c.drawRoundRect(RectF(0f, 0f, max(filled, h).toFloat(), h.toFloat()), h / 2f, h / 2f, p)
            }
            key = k
            cached = out
            return out
        }
    }

    // ---------- the cover ----------

    /**
     * The cover of the song playing, in the shapes the widgets ask for, and its colours. Kept
     * between updates (the same song redraws for every play, pause and seek) and small: widget
     * bitmaps travel through a size-limited binder call, once per size a layout is for (the
     * same Bitmap object is only sent once).
     */
    private class Art private constructor(private val path: String?) {
        private var decoded = false
        private var source: Bitmap? = null
        private var roundedArt: Bitmap? = null
        private var circleArt: Bitmap? = null
        private var toneOf: Tone? = null
        private val backdrops = HashMap<Triple<Int, Int, Int>, Bitmap>()

        fun plain(): Bitmap? {
            if (!decoded) {
                decoded = true
                source = decode(path, PLAIN_PX)
            }
            return source
        }

        fun rounded(): Bitmap? = roundedArt ?: plain()?.let { clip(it, ROUNDED_PX, 0.12f) }?.also { roundedArt = it }

        fun circle(): Bitmap? = circleArt ?: plain()?.let { clip(it, SMALL_PX, 0.5f) }?.also { circleArt = it }

        val tone: Tone
            get() = toneOf ?: (plain()?.let { Tone.from(it) } ?: Tone.BRAND).also { toneOf = it }

        /**
         * The cover blurred, in its colours and darkened so white text reads on it, [w]×[h] px
         * with corners of [radius] px (0: the launcher clips it). Without a cover: a glow of
         * the brand colour on black.
         */
        fun backdrop(w: Int, h: Int, radius: Float): Bitmap? {
            val key = Triple(w, h, radius.roundToInt())
            backdrops[key]?.let { return it }
            return try {
                val t = tone
                val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                val c = Canvas(out)
                c.drawColor(t.dark)
                val src = plain()
                if (src != null) {
                    // Crop the cover to the widget's shape, shrink it to a few dozen pixels,
                    // blur that, and stretch it back: a smooth wash of the cover's colours.
                    val sw = 36
                    val sh = (sw * h / w.toFloat()).roundToInt().coerceIn(6, 96)
                    val tiny = Bitmap.createBitmap(sw, sh, Bitmap.Config.ARGB_8888)
                    val scale = max(sw / src.width.toFloat(), sh / src.height.toFloat())
                    val m = Matrix().apply {
                        setScale(scale, scale)
                        postTranslate((sw - src.width * scale) / 2f, (sh - src.height * scale) / 2f)
                    }
                    Canvas(tiny).drawBitmap(src, m, Paint(Paint.FILTER_BITMAP_FLAG))
                    blur(tiny, 3)
                    val p = Paint(Paint.FILTER_BITMAP_FLAG)
                    c.drawBitmap(tiny, Rect(0, 0, sw, sh), Rect(0, 0, w, h), p)
                    // Deepen it in the song's dark colour, more towards the foot.
                    val shade = Paint().apply {
                        shader = LinearGradient(
                            0f, 0f, 0f, h.toFloat(),
                            withAlpha(t.dark, 0.45f), withAlpha(t.dark, 0.82f), Shader.TileMode.CLAMP,
                        )
                    }
                    c.drawRect(0f, 0f, w.toFloat(), h.toFloat(), shade)
                }
                // A glow of the accent from the top left corner.
                val glow = Paint().apply {
                    shader = RadialGradient(
                        w * 0.1f, h * 0.05f, max(w, h) * 0.75f,
                        withAlpha(t.accent, if (src != null) 0.32f else 0.55f), Color.TRANSPARENT, Shader.TileMode.CLAMP,
                    )
                }
                c.drawRect(0f, 0f, w.toFloat(), h.toFloat(), glow)
                val result = if (radius > 0f) roundCorners(out, radius) else out
                backdrops[key] = result
                result
            } catch (_: Exception) {
                null
            } catch (_: OutOfMemoryError) {
                null
            }
        }

        /**
         * The cover cropped to [w]×[h] px, shaded at the foot in the song's dark colour, with
         * corners of [radius] px (the Cover widget before Android 12). Null without a cover.
         */
        fun shaped(w: Int, h: Int, radius: Float): Bitmap? {
            val src = plain() ?: return null
            return try {
                val t = tone
                val out = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                val c = Canvas(out)
                val scale = max(w / src.width.toFloat(), h / src.height.toFloat())
                val m = Matrix().apply {
                    setScale(scale, scale)
                    postTranslate((w - src.width * scale) / 2f, (h - src.height * scale) / 2f)
                }
                c.drawBitmap(src, m, Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG))
                val shade = Paint().apply {
                    shader = LinearGradient(
                        0f, h * 0.35f, 0f, h.toFloat(),
                        Color.TRANSPARENT, withAlpha(t.dark, 0.95f), Shader.TileMode.CLAMP,
                    )
                }
                c.drawRect(0f, 0f, w.toFloat(), h.toFloat(), shade)
                roundCorners(out, radius)
            } catch (_: Exception) {
                null
            } catch (_: OutOfMemoryError) {
                null
            }
        }

        companion object {
            private const val PLAIN_PX = 320
            private const val ROUNDED_PX = 240
            private const val SMALL_PX = 144

            /** The last cover drawn, kept while the same file is playing. */
            private var last: Art? = null
            private var lastKey: String? = null

            fun forPath(path: String?): Art {
                val stamp = path?.let { val f = File(it); if (f.exists()) f.lastModified() else 0L } ?: 0L
                val key = "$path@$stamp"
                last?.let { if (key == lastKey) return it }
                return Art(path).also {
                    last = it
                    lastKey = key
                }
            }

            fun withAlpha(color: Int, alpha: Float): Int =
                (color and 0x00FFFFFF) or ((alpha * 255).roundToInt().coerceIn(0, 255) shl 24)

            /** Three passes of a box blur of [radius] px, in place (≈ a Gaussian). */
            fun blur(b: Bitmap, radius: Int) {
                val w = b.width
                val h = b.height
                val px = IntArray(w * h)
                val tmp = IntArray(w * h)
                b.getPixels(px, 0, w, 0, 0, w, h)
                repeat(3) {
                    boxPass(px, tmp, w, h, radius, horizontal = true)
                    boxPass(tmp, px, w, h, radius, horizontal = false)
                }
                b.setPixels(px, 0, w, 0, 0, w, h)
            }

            private fun boxPass(src: IntArray, dst: IntArray, w: Int, h: Int, r: Int, horizontal: Boolean) {
                val lines = if (horizontal) h else w
                val len = if (horizontal) w else h
                for (line in 0 until lines) {
                    for (i in 0 until len) {
                        var a = 0
                        var red = 0
                        var green = 0
                        var blue = 0
                        var n = 0
                        for (k in -r..r) {
                            val j = (i + k).coerceIn(0, len - 1)
                            val p = if (horizontal) src[line * w + j] else src[j * w + line]
                            a += p ushr 24
                            red += (p shr 16) and 0xFF
                            green += (p shr 8) and 0xFF
                            blue += p and 0xFF
                            n++
                        }
                        val idx = if (horizontal) line * w + i else i * w + line
                        dst[idx] = ((a / n) shl 24) or ((red / n) shl 16) or ((green / n) shl 8) or (blue / n)
                    }
                }
            }

            /** [src] with its corners cut to [radius] px. */
            fun roundCorners(src: Bitmap, radius: Float): Bitmap {
                val out = Bitmap.createBitmap(src.width, src.height, Bitmap.Config.ARGB_8888)
                val p = Paint(Paint.ANTI_ALIAS_FLAG).apply { shader = BitmapShader(src, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP) }
                Canvas(out).drawRoundRect(RectF(0f, 0f, src.width.toFloat(), src.height.toFloat()), radius, radius, p)
                return out
            }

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
