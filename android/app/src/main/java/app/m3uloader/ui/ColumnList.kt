package app.m3uloader.ui

import android.content.Context
import android.graphics.Rect
import android.view.View
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.RecyclerView

/**
 * A vertical list that keeps the focus on Up and Down. With the button held, a press can come before
 * the next row is laid out; the focus then left the list for the rail. It waits for the next press
 * instead. Up from the first row still leaves the list.
 */
class ColumnList(c: Context) : RecyclerView(c) {
    init {
        layoutManager = object : LinearLayoutManager(c) {
            // Always at once: the animated scrolls of a held button add up, overshoot, and recycle the focused row.
            override fun requestChildRectangleOnScreen(parent: RecyclerView, child: View, rect: Rect, immediate: Boolean, focusedChildVisible: Boolean) =
                super.requestChildRectangleOnScreen(parent, child, rect, true, focusedChildVisible)
        }
    }

    /** Where Left goes from any row; without it, to whatever is level with the row. */
    var toLeft: (() -> View?)? = null

    override fun focusSearch(focused: View, direction: Int): View? {
        if (direction == View.FOCUS_LEFT) toLeft?.invoke()?.let { return it }
        val next = super.focusSearch(focused, direction)
        if (direction != View.FOCUS_UP && direction != View.FOCUS_DOWN) return next
        if (next != null && findContainingItemView(next) != null) return next
        val row = findContainingViewHolder(focused) ?: return next
        return if (direction == View.FOCUS_UP && row.layoutPosition == 0) next else focused
    }
}
