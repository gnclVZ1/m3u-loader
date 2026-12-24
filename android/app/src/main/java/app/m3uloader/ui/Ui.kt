package app.m3uloader.ui

import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.StateListDrawable
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.TextView
import app.m3uloader.LoaderApp
import java.text.DateFormat
import java.util.Date

/** The small view kit every screen is built from: colours, type sizes and the focus look. */
object Ui {
    const val BG = 0xFF07050F.toInt()
    const val SURFACE = 0xFF130F24.toInt()
    const val SURFACE_2 = 0xFF1F1838.toInt()
    const val TEXT = 0xFFF0F6FF.toInt()
    const val DIM = 0xFF9D97C2.toInt()
    const val ACCENT = 0xFF00E5FF.toInt()
    const val LIVE = 0xFFFF2A8A.toInt()
    const val ERROR = 0xFFFF6B6B.toInt()
    const val OK = 0xFF3DFFA8.toInt()

    fun Context.dp(v: Number): Int = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()
    fun View.dp(v: Number): Int = context.dp(v)

    fun animations(c: Context) = (c.applicationContext as LoaderApp).repo.prefs.animations

    /** A still panel: the error box and the like. */
    fun rounded(c: Context, color: Int, radiusDp: Int = 12, strokeColor: Int = 0x8000E5FF.toInt(), strokeDp: Int = 1): Drawable =
        CutPanel(c.resources.displayMetrics.density, color, edge = strokeColor, edgeDp = strokeDp.toFloat(), cutDp = radiusDp.toFloat())

    /** Focused: a glowing cyan edge with a magenta bar. Clear focus is the main thing a 10-foot UI needs. */
    fun focusable(c: Context, normal: Int = SURFACE, radiusDp: Int = 12, selected: Int = SURFACE_2): Drawable = StateListDrawable().apply {
        val d = c.resources.displayMetrics.density
        val cut = radiusDp.coerceIn(4, 12).toFloat()
        addState(intArrayOf(android.R.attr.state_focused), CutPanel(d, 0xFF43105A.toInt(), 0xFF0C2340.toInt(), ACCENT, 2f, cut, glow = true, bar = LIVE))
        addState(intArrayOf(android.R.attr.state_selected), CutPanel(d, selected, edge = 0xCCFF2A8A.toInt(), edgeDp = 1.5f, cutDp = cut))
        addState(intArrayOf(), CutPanel(d, normal, edge = if (normal ushr 24 == 0) 0 else 0x3300E5FF, cutDp = cut))
    }

    /** Grows the focused view a little; off with Settings > Animations. */
    fun scaleOnFocus(v: View, scale: Float = 1.04f) {
        val prev = v.onFocusChangeListener
        v.setOnFocusChangeListener { view, has ->
            prev?.onFocusChange(view, has)
            if (!animations(view.context)) { view.scaleX = 1f; view.scaleY = 1f; return@setOnFocusChangeListener }
            val s = if (has) scale else 1f
            view.animate().scaleX(s).scaleY(s).setDuration(120).start()
        }
    }

    fun text(c: Context, s: CharSequence = "", sizeSp: Float = 18f, color: Int = TEXT, bold: Boolean = false, lines: Int = 1) = TextView(c).apply {
        text = s; setTextColor(color); setTextSize(TypedValue.COMPLEX_UNIT_SP, sizeSp)
        typeface = if (bold) BOLD else PLAIN
        letterSpacing = 0.02f
        if (lines > 0) { maxLines = lines; ellipsize = TextUtils.TruncateAt.END }
        includeFontPadding = false
    }

    /** A name too long for its place slides past, over and over, while it is focused or selected. */
    fun TextView.slideLong() = apply {
        isSingleLine = true
        ellipsize = TextUtils.TruncateAt.MARQUEE
        marqueeRepeatLimit = -1
    }

    val PLAIN: Typeface = Typeface.create("sans-serif-condensed", Typeface.NORMAL)
    val BOLD: Typeface = Typeface.create("sans-serif-condensed-medium", Typeface.NORMAL)

    /** A page's title: wide capitals in cyan with a hard magenta ghost beside them. */
    fun title(c: Context, s: CharSequence, sizeSp: Float) = text(c, s, sizeSp, ACCENT).apply {
        typeface = Typeface.create("sans-serif-condensed", Typeface.BOLD)
        isAllCaps = true
        letterSpacing = 0.1f
        setShadowLayer(0.5f, c.dp(2).toFloat(), c.dp(1).toFloat(), LIVE)
    }

    fun button(c: Context, label: String, onClick: () -> Unit) = text(c, label, 18f, bold = true).apply {
        isFocusable = true; isClickable = true
        background = focusable(c, SURFACE_2, 24)
        gravity = Gravity.CENTER
        setPadding(c.dp(24), c.dp(12), c.dp(24), c.dp(12))
        minWidth = c.dp(120)
        setOnClickListener { onClick() }
        scaleOnFocus(this, 1.05f)
    }

    // Children grow on focus (scaleOnFocus), so containers never clip them.
    fun vertical(c: Context, gapDp: Int = 0) = LinearLayout(c).apply {
        orientation = LinearLayout.VERTICAL
        clipChildren = false; clipToPadding = false
        if (gapDp > 0) { dividerDrawable = spacer(c, gapDp); showDividers = LinearLayout.SHOW_DIVIDER_MIDDLE }
    }
    fun horizontal(c: Context, gapDp: Int = 0) = LinearLayout(c).apply {
        orientation = LinearLayout.HORIZONTAL
        clipChildren = false; clipToPadding = false
        if (gapDp > 0) { dividerDrawable = spacer(c, gapDp); showDividers = LinearLayout.SHOW_DIVIDER_MIDDLE }
    }
    private fun spacer(c: Context, d: Int) = android.graphics.drawable.GradientDrawable().apply { setSize(c.dp(d), c.dp(d)); setColor(Color.TRANSPARENT) }

    fun lp(w: Int = ViewGroup.LayoutParams.MATCH_PARENT, h: Int = ViewGroup.LayoutParams.WRAP_CONTENT, weight: Float = 0f) =
        LinearLayout.LayoutParams(w, h, weight)

    const val MATCH = ViewGroup.LayoutParams.MATCH_PARENT
    const val WRAP = ViewGroup.LayoutParams.WRAP_CONTENT

    fun time(c: Context, t: Long): String = android.text.format.DateFormat.getTimeFormat(c).format(Date(t))
    fun dayTime(c: Context, t: Long): String = DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date(t)) + " " + time(c, t)
}
