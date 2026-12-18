package app.mesic.player.widgets

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.support.v4.media.MediaBrowserCompat
import android.support.v4.media.session.MediaControllerCompat
import android.view.KeyEvent
import com.ryanheise.audioservice.AudioService

/**
 * Buttons on the widgets and the tile. Play / pause / previous / next go out as media keys,
 * which reach Mesic's session (or start it again through audio_service's media button
 * receiver when nothing plays); Like, Shuffle and Repeat are the session's custom actions, as
 * on the media card (they need the app's session running).
 */
class WidgetActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            TOGGLE -> mediaKey(context, KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
            NEXT -> mediaKey(context, KeyEvent.KEYCODE_MEDIA_NEXT)
            PREVIOUS -> mediaKey(context, KeyEvent.KEYCODE_MEDIA_PREVIOUS)
            LIKE -> sendCustomAction(context.applicationContext, "like", goAsync())
            SHUFFLE -> sendCustomAction(context.applicationContext, "shuffle", goAsync())
            REPEAT -> sendCustomAction(context.applicationContext, "repeat", goAsync())
        }
    }

    companion object {
        const val TOGGLE = "app.mesic.player.widget.TOGGLE"
        const val NEXT = "app.mesic.player.widget.NEXT"
        const val PREVIOUS = "app.mesic.player.widget.PREVIOUS"
        const val LIKE = "app.mesic.player.widget.LIKE"
        const val SHUFFLE = "app.mesic.player.widget.SHUFFLE"
        const val REPEAT = "app.mesic.player.widget.REPEAT"

        fun intent(context: Context, action: String): PendingIntent = PendingIntent.getBroadcast(
            context,
            action.hashCode(),
            Intent(context, WidgetActionReceiver::class.java).setAction(action),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

        fun mediaKey(context: Context, code: Int) {
            val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
            val now = SystemClock.uptimeMillis()
            am.dispatchMediaKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0))
            am.dispatchMediaKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_UP, code, 0))
        }

        private fun sendCustomAction(context: Context, name: String, pending: PendingResult) {
            val main = Handler(Looper.getMainLooper())
            var browser: MediaBrowserCompat? = null
            val done = Runnable {
                try { browser?.disconnect() } catch (_: Exception) {}
                pending.finish()
            }
            browser = MediaBrowserCompat(
                context,
                ComponentName(context, AudioService::class.java),
                object : MediaBrowserCompat.ConnectionCallback() {
                    override fun onConnected() {
                        try {
                            MediaControllerCompat(context, browser!!.sessionToken).transportControls.sendCustomAction(name, null)
                        } catch (_: Exception) {}
                        main.postDelayed(done, 300)
                    }

                    override fun onConnectionFailed() = done.run()
                    override fun onConnectionSuspended() = done.run()
                },
                null,
            )
            browser.connect()
            // Never hold the broadcast past its window.
            main.postDelayed(done, 8000)
        }
    }
}
