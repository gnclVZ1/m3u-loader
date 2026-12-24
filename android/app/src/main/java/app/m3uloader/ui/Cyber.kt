package app.m3uloader.ui

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RadialGradient
import android.graphics.Rect
import android.graphics.Shader
import android.graphics.drawable.Drawable

/** The neon look's shapes. Everything is plain lines and fills: no blur, no layers, cheap on a 2 GB stick. */
abstract class FlatDrawable : Drawable() {
    override fun setAlpha(alpha: Int) {}
    override fun setColorFilter(colorFilter: ColorFilter?) {}
    @Deprecated("Deprecated in Java") override fun getOpacity() = PixelFormat.TRANSLUCENT
}

/** A panel with its top-left and bottom-right corners cut off, an edge line, and optionally a glow and a bar on the left. */
class CutPanel(
    private val density: Float,
    private val from: Int,
    private val to: Int = from,
    private val edge: Int = 0,
    private val edgeDp: Float = 1f,
    private val cutDp: Float = 10f,
    private val glow: Boolean = false,
    private val bar: Int = 0,
) : FlatDrawable() {
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeJoin = Paint.Join.MITER }
    private val shape = Path()
    private val barShape = Path()

    override fun onBoundsChange(b: Rect) {
        val i = 2 * density
        val l = b.left + i; val t = b.top + i; val r = b.right - i; val m = b.bottom - i
        val c = minOf(cutDp * density, (m - t) / 2, (r - l) / 2).coerceAtLeast(0f)
        shape.rewind()
        shape.moveTo(l + c, t); shape.lineTo(r, t); shape.lineTo(r, m - c); shape.lineTo(r - c, m); shape.lineTo(l, m); shape.lineTo(l, t + c); shape.close()
        val w = 4 * density
        barShape.rewind()
        barShape.moveTo(l, t + c); barShape.lineTo(l + w, t + (c - w).coerceAtLeast(0f)); barShape.lineTo(l + w, m); barShape.lineTo(l, m); barShape.close()
        fill.color = from
        fill.shader = if (from == to) null else LinearGradient(l, 0f, r, 0f, from, to, Shader.TileMode.CLAMP)
    }

    override fun draw(canvas: Canvas) {
        if (from != 0 || to != 0) canvas.drawPath(shape, fill)
        if (glow) {
            // Wide faint lines under the edge read as light spilling from it.
            line.color = (edge and 0xFFFFFF) or 0x1F000000; line.strokeWidth = 9 * density; canvas.drawPath(shape, line)
            line.color = (edge and 0xFFFFFF) or 0x40000000; line.strokeWidth = 5 * density; canvas.drawPath(shape, line)
        }
        if (edge != 0) { line.color = edge; line.strokeWidth = edgeDp * density; canvas.drawPath(shape, line) }
        if (bar != 0) { fill.shader.let { s -> fill.shader = null; fill.color = bar; canvas.drawPath(barShape, fill); fill.shader = s; fill.color = from } }
    }
}

/** Behind every page: near-black violet, a faint grid, cyan light from the top left and magenta from the bottom right. */
class Backdrop : FlatDrawable() {
    private companion object { var cache: Bitmap? = null }
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)

    override fun draw(canvas: Canvas) {
        val b = bounds
        if (b.isEmpty) return
        // Painted once at half size; after that each frame only copies it.
        val bmp = cache?.takeIf { it.width == b.width() / 2 && it.height == b.height() / 2 } ?: paintOnce(b.width() / 2, b.height() / 2).also { cache = it }
        canvas.drawBitmap(bmp, null, b, paint)
    }

    private fun paintOnce(w: Int, h: Int): Bitmap {
        val bmp = Bitmap.createBitmap(w.coerceAtLeast(1), h.coerceAtLeast(1), Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp); val p = Paint(Paint.DITHER_FLAG); val fw = w.toFloat(); val fh = h.toFloat()
        p.shader = LinearGradient(0f, 0f, 0f, fh, 0xFF0B0718.toInt(), 0xFF05040B.toInt(), Shader.TileMode.CLAMP); c.drawRect(0f, 0f, fw, fh, p)
        p.shader = RadialGradient(fw * .1f, 0f, fw * .55f, 0x2600E5FF, 0, Shader.TileMode.CLAMP); c.drawRect(0f, 0f, fw, fh, p)
        p.shader = RadialGradient(fw, fh, fw * .6f, 0x3DFF2A8A, 0, Shader.TileMode.CLAMP); c.drawRect(0f, 0f, fw, fh, p)
        p.shader = null; p.color = 0x0D7DF3FF
        val step = w / 24f
        var x = step; while (x < w) { c.drawRect(x, 0f, x + 1, fh, p); x += step }
        var y = step; while (y < h) { c.drawRect(0f, y, fw, y + 1, p); y += step }
        return bmp
    }
}

/** The menu on the left: a darker glass with a neon line down its right side. */
class RailPanel(private val density: Float) : FlatDrawable() {
    private val p = Paint()
    override fun draw(canvas: Canvas) {
        val b = bounds; val r = b.right.toFloat()
        p.shader = null; p.color = 0x99070510.toInt(); canvas.drawRect(b, p)
        p.shader = LinearGradient(0f, b.top.toFloat(), 0f, b.bottom.toFloat(), intArrayOf(Ui.ACCENT, Ui.LIVE, 0x00FF2A8A), floatArrayOf(0f, .6f, 1f), Shader.TileMode.CLAMP)
        canvas.drawRect(r - 1.5f * density, b.top.toFloat(), r, b.bottom.toFloat(), p)
    }
}
