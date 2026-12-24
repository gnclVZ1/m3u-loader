package app.m3uloader.ui

import android.view.View
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.launch

/** One page of the main window. Collections run while the page is shown and stop when it is hidden. */
abstract class Screen(val host: MainActivity) {
    val ctx get() = host
    val repo get() = host.repo
    abstract val view: View
    private val jobs = ArrayList<Job>()

    open fun onShow() {}
    open fun onHide() { jobs.forEach { it.cancel() }; jobs.clear() }
    /** The small picture's width in dp on a page that gives it a column on the right; 0 to have it in the bottom corner. */
    open val miniColumn: Int get() = 0
    /** Keeps this much free on the right for that column. */
    open fun setSideRoom(px: Int) {}
    /** Moves focus into the page; false if it has nothing focusable. */
    abstract fun focusFirst(): Boolean

    protected fun <T> watch(flow: Flow<T>, block: (T) -> Unit) { jobs += host.scope.launch { flow.collect { block(it) } } }
    protected fun launch(block: suspend () -> Unit): Job = host.scope.launch { block() }.also { jobs += it }
}
