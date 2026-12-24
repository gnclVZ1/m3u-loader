package app.m3uloader.player

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.ui.PlayerView
import app.m3uloader.model.Channel
import app.m3uloader.ui.Ui
import app.m3uloader.ui.Ui.dp

/**
 * The channel that keeps playing small over the lists after Back. The running player itself moves
 * between the two screens, so the stream is never opened twice: many accounts allow one connection.
 */
object Mini {
    class Session(val player: ExoPlayer, val channel: Channel, val streamIndex: Int)

    var session: Session? = null; private set
    /** Told when a session starts or ends; set by the screen that shows it. */
    var onChange: (() -> Unit)? = null

    private val main = Handler(Looper.getMainLooper())
    private var retries = 0
    private val restart = Runnable { session?.player?.run { seekToDefaultPosition(); prepare(); play() } }
    private val listener = object : Player.Listener {
        override fun onPlaybackStateChanged(state: Int) {
            if (state == Player.STATE_READY) retries = 0
            if (state == Player.STATE_ENDED) recover()
        }
        override fun onPlayerError(error: PlaybackException) = recover()
    }

    private fun recover() {
        if (++retries > 4) { close(); return }
        main.removeCallbacks(restart)
        main.postDelayed(restart, 1500L * retries)
    }

    fun start(s: Session) {
        close()
        session = s; retries = 0
        s.player.addListener(listener)
        onChange?.invoke()
    }

    /** Gives the running player back if it is on this channel. */
    fun take(key: String): Session? = session?.takeIf { it.channel.key == key }?.also { end(it) }

    fun close() { session?.let { end(it); it.player.release() } }

    private fun end(s: Session) {
        main.removeCallbacks(restart)
        s.player.removeListener(listener)
        session = null
        onChange?.invoke()
    }
}

/** The small picture: focusable, with the channel's name and how to make it big again. */
@OptIn(UnstableApi::class)
class MiniView(c: Context) : FrameLayout(c) {
    private val video = PlayerView(c).apply { useController = false; isFocusable = false; setShutterBackgroundColor(0xFF000000.toInt()) }
    private val label = Ui.text(c, "", 13f, bold = true)
    // Beside the name, not after it: a long name must not push the way back to full screen out of sight.
    private val bar = Ui.horizontal(c, 8).apply {
        setPadding(dp(8), 0, dp(8), 0)
        addView(label, Ui.lp(0, Ui.WRAP, 1f))
        addView(Ui.text(c, "Right, then OK: full screen", 12f, Ui.ACCENT))
    }

    init {
        isFocusable = true; isClickable = true
        background = Ui.focusable(c, Ui.SURFACE_2, 4)
        setPadding(dp(4), dp(4), dp(4), dp(4))
        addView(video, LayoutParams(Ui.MATCH, dp(WIDTH * 9 / 16)))
        addView(bar, LayoutParams(Ui.MATCH, dp(LABEL), android.view.Gravity.BOTTOM))
        visibility = View.GONE
    }

    /** Sets the picture's width; returns the whole view's height. Both in dp. */
    fun resize(width: Int): Int {
        val h = dp(width * 9 / 16)
        if (video.layoutParams.height != h) video.layoutParams = video.layoutParams.apply { height = h }
        return width * 9 / 16 + LABEL + 8
    }

    fun bind(s: Mini.Session?) {
        video.player = s?.player
        keepScreenOn = s != null
        label.text = s?.let { it.channel.name } ?: ""
        visibility = if (s == null) View.GONE else View.VISIBLE
    }

    companion object {
        const val WIDTH = 288
        const val LABEL = 26
    }
}
