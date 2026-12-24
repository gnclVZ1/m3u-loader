package app.m3uloader.ui

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import app.m3uloader.R
import app.m3uloader.LoaderApp
import app.m3uloader.model.Channel
import app.m3uloader.player.Mini
import app.m3uloader.player.MiniView
import app.m3uloader.player.PlayerActivity
import app.m3uloader.ui.Ui.dp
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * The app's window: a navigation rail on the left and one page beside it. Moving focus along the
 * rail switches the page; Right enters it; Back returns to the rail, and Back on the rail leaves.
 * Inside a page of channels the rail slides out to a thin strip, which makes room for the small picture.
 */
class MainActivity : Activity() {
    val scope = MainScope()
    val repo get() = (application as LoaderApp).repo

    enum class Page(val label: String) { HOME("Home"), CHANNELS("Channels"), FAVORITES("Favorites"), SOURCES("Sources"), SETTINGS("Settings") }

    private lateinit var content: FrameLayout
    private lateinit var rail: LinearLayout
    private lateinit var railTitle: TextView
    private var railAway = false
    private lateinit var status: TextView
    private lateinit var mini: MiniView
    /** Where the focus was before it went to the small picture. */
    private var beforeMini: View? = null
    private val navItems = LinkedHashMap<Page, TextView>()
    private val screens = HashMap<Page, Screen>()
    private var current: Page? = null
    /**
     * Between leaving this window and getting it back, Android may hand focus to the first rail
     * item (when the view that had it was rebuilt meanwhile). That must not switch the page.
     */
    private var restoring = false
    /** "Play a channel when the app opens" has already fired for this launch. */
    private var autoPlayed = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // When a focused view is removed (a list rebuilt after a refresh), Android hands focus to the first
        // thing in the window, the rail's Home item, and that switched the page. Offer it the current page's item.
        val root = object : LinearLayout(this) {
            override fun onRequestFocusInDescendants(direction: Int, previous: android.graphics.Rect?): Boolean =
                current?.let { navItems[it]?.requestFocus() } ?: super.onRequestFocusInDescendants(direction, previous)

            // Left from a page goes to that page's item, not to whichever is level with the row: that switched the page.
            override fun focusSearch(focused: View?, direction: Int): View? {
                val next = super.focusSearch(focused, direction)
                val fromRail = navItems.values.any { it === focused }
                return if (!fromRail && navItems.values.any { it === next }) current?.let { navItems[it] } ?: next else next
            }
        }.apply { background = Backdrop() }

        rail = Ui.vertical(this, 6).apply {
            setPadding(dp(20), dp(28), dp(12), dp(20))
            background = RailPanel(resources.displayMetrics.density)
        }
        railTitle = Ui.title(this, getString(R.string.app_name), 22f).apply { setPadding(dp(12), 0, 0, dp(18)) }
        rail.addView(railTitle)
        Page.entries.forEach { p ->
            val item = Ui.text(this, p.label, 19f, Ui.DIM, bold = true).apply {
                isFocusable = true; isClickable = true
                background = Ui.focusable(this@MainActivity, 0x00000000, 22, Ui.SURFACE)
                setPadding(dp(16), dp(10), dp(16), dp(10))
                setOnFocusChangeListener { _, has -> if (has && !restoring) show(p); refreshNavColors() }
                setOnClickListener { focusContent() }
                // Right always enters the page at its first control, not whatever sits nearest.
                setOnKeyListener { _, code, e -> code == KeyEvent.KEYCODE_DPAD_RIGHT && e.action == KeyEvent.ACTION_DOWN && focusContent() }
                id = View.generateViewId()
            }
            navItems[p] = item
            rail.addView(item, Ui.lp(Ui.MATCH, Ui.WRAP))
        }
        // The rail ends at both ends instead of wandering into the page.
        navItems.values.first().let { it.nextFocusUpId = it.id }
        navItems.values.last().let { it.nextFocusDownId = it.id }
        rail.addView(View(this), Ui.lp(Ui.MATCH, 0, 1f))
        status = Ui.text(this, "", 13f, Ui.DIM, lines = 3).apply { setPadding(dp(12), 0, dp(4), 0) }
        rail.addView(status, Ui.lp(Ui.MATCH, Ui.WRAP))
        root.addView(rail, LinearLayout.LayoutParams(dp(RAIL), Ui.MATCH))

        content = FrameLayout(this).apply { setPadding(dp(24), dp(28), dp(32), dp(20)) }
        root.addView(content, LinearLayout.LayoutParams(0, Ui.MATCH, 1f))
        mini = MiniView(this).apply {
            setOnClickListener { Mini.session?.let { PlayerActivity.start(this@MainActivity, playing(it), playing(it).indexOfFirst { c -> c.key == it.channel.key }) } }
        }
        val window = FrameLayout(this)
        window.addView(root, FrameLayout.LayoutParams(Ui.MATCH, Ui.MATCH))
        window.addView(mini, FrameLayout.LayoutParams(0, 0))
        setContentView(window)
        window.viewTreeObserver.addOnGlobalFocusChangeListener { _, now -> if (now != null) slideRail() }

        scope.launch {
            repo.refresh.collect { st ->
                status.text = st.message
                status.setTextColor(if (!st.running && st.errors > 0) Ui.ERROR else Ui.DIM)
            }
        }

        val start = intent.getStringExtra(EXTRA_PAGE)?.let { runCatching { Page.valueOf(it) }.getOrNull() } ?: Page.HOME
        navItems.getValue(start).requestFocus()
        show(start)

        if (!repo.prefs.onboarded) startActivity(Intent(this, OnboardingActivity::class.java))
        else {
            repo.refreshIfStale()
            // savedInstanceState == null: a fresh launch, not Android rebuilding the window, so
            // coming back from the player with Back leaves you on the hub instead of looping.
            // An explicit page (EXTRA_PAGE) means the caller asked for that screen, so opening the
            // player over it would throw the request away.
            val askedForPage = intent.hasExtra(EXTRA_PAGE)
            if (savedInstanceState == null && !askedForPage && repo.prefs.autoPlay) autoPlayWhenReady()
        }
    }

    override fun onResume() {
        super.onResume()
        current?.let { screens[it]?.onShow() }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus || !restoring) return
        content.post {
            restoring = false
            val f = currentFocus
            val cur = current ?: return@post
            if (f == null || (navItems.values.any { it === f } && f !== navItems[cur])) navItems.getValue(cur).requestFocus()
        }
    }

    override fun onStart() {
        super.onStart()
        Mini.onChange = ::showMini
        showMini()
    }

    override fun onStop() {
        // Out of sight (Home, another app): the small channel stops too. The full player has taken it by now.
        Mini.close()
        Mini.onChange = null
        super.onStop()
    }

    /** The list the small channel was playing from, so Up and Down still change channel; else just it. */
    private fun playing(s: Mini.Session): List<Channel> =
        PlayerActivity.Queue.channels.takeIf { l -> l.any { it.key == s.channel.key } } ?: listOf(s.channel)

    private fun showMini() {
        if (mini.hasFocus()) leaveMini()
        mini.bind(Mini.session)
        insetForMini()
    }

    private fun leaveMini() {
        val back = beforeMini?.takeIf { it.isAttachedToWindow && it.isShown }
        if (back?.requestFocus() != true && !focusContent()) current?.let { navItems.getValue(it).requestFocus() }
    }

    /** Out to a strip while the focus is inside a page of channels, back as soon as it returns to the rail. */
    private fun slideRail() {
        val focus = currentFocus ?: return
        val away = navItems.values.none { it === focus } && (current?.let { screens[it] }?.miniColumn ?: 0) > 0
        if (away == railAway) return
        railAway = away
        // Moved, not narrowed: the items keep their size, so they can still take the focus.
        rail.layoutParams = (rail.layoutParams as LinearLayout.LayoutParams).apply { marginStart = if (away) dp(STRIP - RAIL) else 0 }
        railTitle.alpha = if (away) 0f else 1f
        status.alpha = railTitle.alpha
        insetForMini()
    }

    /** Places the small picture and keeps room for it, so it never covers what is selected. */
    private fun insetForMini() {
        val on = Mini.session != null
        val s = current?.let { screens[it] } ?: return
        val column = s.miniColumn
        val width = if (column > 0) column else MiniView.WIDTH
        val height = dp(mini.resize(width))
        mini.layoutParams = FrameLayout.LayoutParams(dp(width + 8), height, Gravity.END or if (column > 0) Gravity.TOP else Gravity.BOTTOM).apply {
            if (column > 0) setMargins(0, dp(88), dp(32), 0) else setMargins(0, 0, dp(20), dp(16))
        }
        s.setSideRoom(if (on && railAway) dp(width + 20) else 0)
        content.setPadding(content.paddingLeft, content.paddingTop, content.paddingRight, dp(20) + if (on && column == 0) height else 0)
    }

    override fun onPause() {
        restoring = true
        current?.let { screens[it]?.onHide() }
        super.onPause()
    }

    override fun onDestroy() { scope.cancel(); super.onDestroy() }

    fun show(p: Page) {
        if (current == p) return
        current?.let { screens[it]?.onHide() }
        current = p
        val s = screens.getOrPut(p) {
            when (p) {
                Page.HOME -> HomeScreen(this)
                Page.CHANNELS -> ChannelsScreen(this, favoritesOnly = false)
                Page.FAVORITES -> ChannelsScreen(this, favoritesOnly = true)
                Page.SOURCES -> SourcesScreen(this)
                Page.SETTINGS -> SettingsScreen(this)
            }
        }
        content.removeAllViews()
        // A margin inside the page where focused controls can grow (scaleOnFocus) without being cut.
        s.view.setPadding(dp(8), s.view.paddingTop, dp(8), s.view.paddingBottom)
        (s.view as? android.view.ViewGroup)?.clipToPadding = false
        content.addView(s.view, FrameLayout.LayoutParams(Ui.MATCH, Ui.MATCH))
        // The rail item to the left of the page is the current one, so Left from the page returns to it.
        s.view.nextFocusLeftId = navItems.getValue(p).id
        navItems.values.forEach { it.nextFocusRightId = View.NO_ID }
        insetForMini()
        slideRail()
        s.onShow()
        refreshNavColors()
    }

    private fun refreshNavColors() {
        navItems.forEach { (p, v) ->
            v.isSelected = p == current && !v.isFocused
            v.setTextColor(if (p == current || v.isFocused) Ui.TEXT else Ui.DIM)
        }
    }

    fun focusContent(): Boolean = current?.let { screens[it]?.focusFirst() } ?: false

    fun go(p: Page) { navItems.getValue(p).requestFocus(); show(p); content.post { focusContent() } }

    /**
     * Start the player once the channels are in: the last channel watched, or the first of the list,
     * which ChannelMerger has already ordered by channel number. Waits rather than giving up, because
     * on a cold start the channels are still being read from the database.
     */
    private fun autoPlayWhenReady() {
        scope.launch {
            val all = repo.channels.first { it.isNotEmpty() }
            if (autoPlayed || isFinishing || isDestroyed) return@launch
            autoPlayed = true
            val last = repo.recents().firstOrNull()
            val index = last?.let { l -> all.indexOfFirst { it.key == l.key } }?.takeIf { it >= 0 } ?: 0
            play(all, index)
        }
    }

    fun play(list: List<Channel>, index: Int) {
        if (list.isEmpty()) return
        PlayerActivity.start(this, list, index)
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode == KeyEvent.KEYCODE_BACK) {
            if (mini.hasFocus()) { leaveMini(); Mini.close(); return true }
            val focus = currentFocus
            if (focus != null && navItems.values.none { it === focus }) {
                current?.let { navItems.getValue(it).requestFocus() }
                return true
            }
            if (Mini.session != null) { Mini.close(); return true }
        }
        // Right from a channel goes to the small picture; any other direction comes back.
        if (Mini.session != null && keyCode == KeyEvent.KEYCODE_DPAD_RIGHT && currentFocus is ChannelRow) {
            beforeMini = currentFocus
            return mini.requestFocus()
        }
        if (mini.hasFocus() && keyCode in KeyEvent.KEYCODE_DPAD_UP..KeyEvent.KEYCODE_DPAD_RIGHT) { leaveMini(); return true }
        return super.onKeyDown(keyCode, event)
    }

    companion object {
        const val EXTRA_PAGE = "page"
        /** The rail's width, and what is left of it inside a page of channels. */
        private const val RAIL = 210
        private const val STRIP = 28
    }
}

/** Gravity helper for one-off centred text. */
internal fun TextView.centered(): TextView = apply { gravity = Gravity.CENTER }
