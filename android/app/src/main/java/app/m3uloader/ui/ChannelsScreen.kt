package app.m3uloader.ui

import android.text.Editable
import android.text.TextWatcher
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.TextView
import android.widget.Toast
import androidx.recyclerview.widget.RecyclerView
import app.m3uloader.model.Channel
import app.m3uloader.parse.XmltvParser
import app.m3uloader.ui.Ui.dp
import app.m3uloader.ui.Ui.slideLong
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Categories on the left, the channels of the chosen one on the right with what is on now and next,
 * and a search box. Favorites is the same page limited to favourite channels, without the categories.
 */
class ChannelsScreen(host: MainActivity, private val favoritesOnly: Boolean) : Screen(host) {
    /** A category: a label and the channels in it. */
    private class Cat(val label: String, val count: Int, val filter: (Channel) -> Boolean)

    private var channels: List<Channel> = emptyList()
    private var favs: Set<String> = emptySet()
    private var cats: List<Cat> = emptyList()
    private var catIndex = 0
    private var query = ""
    private var nnJob: Job? = null
    /** Filtering for the category just focused, held back while the column is still scrolling. */
    private var catJob: Job? = null

    private val title = Ui.title(ctx, if (favoritesOnly) "Favorites" else "Channels", 30f)
    private val empty = Ui.text(ctx, "", 18f, Ui.DIM, lines = 4)
    private val adapter = ChannelAdapter({ list, i -> host.play(list, i) }, ::toggleFav)
    private val list = ColumnList(ctx).apply {
        this.adapter = this@ChannelsScreen.adapter
        itemAnimator = null
        clipToPadding = false
        setPadding(dp(4), dp(4), dp(4), dp(24))
        descendantFocusability = ViewGroup.FOCUS_AFTER_DESCENDANTS
    }
    private val catAdapter = CatAdapter()
    private val catList = ColumnList(ctx).apply {
        adapter = catAdapter
        itemAnimator = null
        setPadding(0, dp(4), 0, dp(24)); clipToPadding = false
    }
    private val search = EditText(ctx).apply {
        hint = "Search channels"
        setHintTextColor(Ui.DIM); setTextColor(Ui.TEXT); textSize = 18f
        isSingleLine = true
        imeOptions = EditorInfo.IME_ACTION_SEARCH
        background = Ui.focusable(ctx, Ui.SURFACE, 24)
        setPadding(dp(20), dp(10), dp(20), dp(10))
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun afterTextChanged(s: Editable?) { query = s?.toString().orEmpty(); apply() }
        })
        setOnEditorActionListener { _, _, _ -> list.post { list.getChildAt(0)?.requestFocus() }; true }
    }

    private val bodyRow = Ui.horizontal(ctx, 20)

    // Back to the category these channels are from: landing on another one swapped the list.
    init { if (!favoritesOnly) list.toLeft = { catList.layoutManager?.findViewByPosition(catIndex) } }

    override val view: View = Ui.vertical(ctx, 16).apply {
        val head = Ui.horizontal(ctx, 24)
        head.addView(title, Ui.lp(0, Ui.WRAP, 1f))
        head.addView(search, Ui.lp(dp(360), Ui.WRAP))
        addView(head)
        if (!favoritesOnly) bodyRow.addView(catList, Ui.lp(dp(230), Ui.MATCH))
        val right = android.widget.FrameLayout(ctx)
        right.addView(list, android.widget.FrameLayout.LayoutParams(Ui.MATCH, Ui.MATCH))
        right.addView(empty, android.widget.FrameLayout.LayoutParams(Ui.MATCH, Ui.WRAP))
        bodyRow.addView(right, Ui.lp(0, Ui.MATCH, 1f))
        addView(bodyRow, Ui.lp(Ui.MATCH, 0, 1f))
    }

    override fun onShow() {
        watch(combine(repo.channels, repo.favorites) { c, f -> c to f }) { (c, f) ->
            channels = c; favs = f; adapter.favorites = f
            rebuildCats(); apply()
        }
        watch(repo.guideVersion) { loadNowNext() }
        launch { while (true) { delay(60_000); loadNowNext() } }
    }

    private fun rebuildCats() {
        val out = ArrayList<Cat>()
        out += Cat("All channels", channels.size) { true }
        if (!favoritesOnly) {
            // Counted in one pass: counting per row as it scrolled in froze lists of tens of thousands.
            val groups = LinkedHashMap<String, Int>()
            val sources = LinkedHashMap<String, Int>()
            var favCount = 0
            for (ch in channels) {
                ch.group?.let { groups[it] = (groups[it] ?: 0) + 1 }
                ch.sourceNames.forEach { sources[it] = (sources[it] ?: 0) + 1 }
                if (ch.key in favs) favCount++
            }
            out += Cat("Favorites", favCount) { it.key in favs }
            groups.forEach { (g, n) -> out += Cat(g, n) { it.group == g } }
            if (sources.size > 1) sources.forEach { (s, n) -> out += Cat("From $s", n) { s in it.sourceNames } }
        }
        val chosen = cats.getOrNull(catIndex)?.label
        val hadFocus = catList.hasFocus()
        cats = out
        catIndex = cats.indexOfFirst { it.label == chosen }.coerceAtLeast(0)
        catAdapter.notifyDataSetChanged()
        if (hadFocus) refocus(catList) { catIndex }
    }

    private fun applySoon() {
        catJob?.cancel()
        catJob = host.scope.launch { delay(150); apply() }
    }

    /** Into the channels of the focused category, filtering first if that is still waiting. */
    private fun enterChannels() {
        if (catJob?.isActive == true) apply()
        list.post { list.getChildAt(0)?.requestFocus() }
    }

    private fun apply() {
        catJob?.cancel()
        val cat = cats.getOrNull(catIndex)
        val q = XmltvParser.normalise(query)
        val shown = channels.filter { ch ->
            (!favoritesOnly || ch.key in favs) && (cat?.filter?.invoke(ch) ?: true) &&
                (q.isEmpty() || XmltvParser.normalise(ch.name).contains(q) || ch.number?.startsWith(query.trim()) == true)
        }
        val row = list.focusedChild?.let { list.getChildAdapterPosition(it) } ?: RecyclerView.NO_POSITION
        val key = adapter.items.getOrNull(row)?.key
        adapter.submit(shown)
        // The same channel again, or the one now in its place when it is gone.
        if (row >= 0 && shown.isNotEmpty()) refocus(list) { shown.indexOfFirst { it.key == key }.takeIf { it >= 0 } ?: row.coerceAtMost(shown.size - 1) }
        empty.text = when {
            shown.isNotEmpty() -> ""
            channels.isEmpty() -> "No channels yet. Add a source in Sources."
            favoritesOnly && favs.isEmpty() -> "No favourites yet. Hold OK on a channel to add it."
            query.isNotEmpty() -> "No channel matches \"$query\"."
            else -> "No channels here."
        }
        empty.visibility = if (shown.isEmpty()) View.VISIBLE else View.GONE
        loadNowNext()
    }

    /** After its items were replaced: puts the focus back in a list that had it, if the focused row went away. */
    private fun refocus(rv: RecyclerView, position: () -> Int) {
        rv.post {
            if (rv.hasFocus()) return@post
            val p = position()
            rv.scrollToPosition(p)
            rv.post { if (!rv.hasFocus()) rv.layoutManager?.findViewByPosition(p)?.requestFocus() }
        }
    }

    private fun loadNowNext() {
        nnJob?.cancel()
        val items = adapter.items
        nnJob = host.scope.launch {
            val nn = withContext(Dispatchers.IO) { repo.nowNext(items.take(3000)) }
            adapter.nowNext = nn
            adapter.notifyItemRangeChanged(0, adapter.itemCount)
        }
    }

    private fun toggleFav(ch: Channel) {
        val on = repo.toggleFavorite(ch.key)
        Toast.makeText(ctx, if (on) "Added ${ch.name} to Favorites" else "Removed ${ch.name} from Favorites", Toast.LENGTH_SHORT).show()
    }

    override val miniColumn get() = if (favoritesOnly) 380 else 288

    override fun setSideRoom(px: Int) {
        if (bodyRow.paddingRight == px) return
        bodyRow.setPadding(0, 0, px, 0)
        if (!favoritesOnly) catList.layoutParams = catList.layoutParams.also { it.width = ctx.dp(if (px > 0) 200 else 230) }
    }

    override fun focusFirst(): Boolean {
        // The columns in order: the categories first, at the chosen one, and the channels from there.
        if (!favoritesOnly) (catList.layoutManager?.findViewByPosition(catIndex) ?: catList.getChildAt(0))?.let { return it.requestFocus() }
        if (adapter.itemCount > 0) {
            val v = list.layoutManager?.findViewByPosition(0) ?: list.getChildAt(0)
            if (v != null) return v.requestFocus()
        }
        return search.requestFocus()
    }

    private inner class CatAdapter : RecyclerView.Adapter<CatAdapter.H>() {
        inner class H(val v: TextView) : RecyclerView.ViewHolder(v)
        private val ids = HashMap<String, Long>()
        init { setHasStableIds(true) }
        override fun getItemId(position: Int) = ids.getOrPut(cats[position].label) { ids.size.toLong() }
        override fun getItemCount() = cats.size
        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int) = H(Ui.text(ctx, "", 17f, Ui.DIM, bold = true).slideLong().apply {
            isFocusable = true; isClickable = true
            background = Ui.focusable(ctx, 0x00000000, 20, Ui.SURFACE)
            setPadding(dp(16), dp(10), dp(16), dp(10))
            layoutParams = RecyclerView.LayoutParams(Ui.MATCH, Ui.WRAP).apply { bottomMargin = dp(4) }
        })
        private fun style(h: H, position: Int) {
            h.v.isSelected = position == catIndex
            h.v.setTextColor(if (position == catIndex) Ui.TEXT else Ui.DIM)
        }
        override fun onBindViewHolder(h: H, position: Int) {
            val c = cats[position]
            h.v.text = "${c.label}  ${if (c.count > 0) c.count else ""}".trim()
            style(h, position)
            h.v.setOnFocusChangeListener { _, has ->
                val pos = h.bindingAdapterPosition
                if (has && catIndex != pos && pos >= 0) {
                    catIndex = pos
                    // Restyled in place: rebinding rows while the column scrolls can drop the focused one.
                    for (i in 0 until catList.childCount) (catList.getChildViewHolder(catList.getChildAt(i)) as H).let { style(it, it.layoutPosition) }
                    applySoon()
                }
            }
            h.v.setOnClickListener { enterChannels() }
            h.v.setOnKeyListener { _, code, e ->
                if (code == KeyEvent.KEYCODE_DPAD_RIGHT && e.action == KeyEvent.ACTION_DOWN && cats.getOrNull(catIndex)?.count != 0) { enterChannels(); true } else false
            }
        }
    }
}
