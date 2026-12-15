package dev.starmd.app

import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.ScrollView
import io.flutter.plugin.common.MethodChannel

/**
 * Some system screenshot tools inspect native ViewGroups before they offer
 * scrolling. Mirror the chat bounds and physical scroll metrics. Flutter continues to
 * draw, receive touch gestures and own the accessible message tree.
 */
internal class ChatViewport(
    private val host: FrameLayout,
    private val channel: MethodChannel
) : FrameLayout(host.context) {
    private var maxOffset = 0

    init {
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        if (Build.VERSION.SDK_INT >= 31) {
            scrollCaptureHint = View.SCROLL_CAPTURE_HINT_INCLUDE
            setScrollCaptureCallback(ChatScrollCapture(channel, this))
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "viewport" -> updateViewport(call.arguments as Map<*, *>?)
                "offset" -> syncOffset(call.arguments as Int)
                else -> return@setMethodCallHandler result.notImplemented()
            }
            result.success(null)
        }
    }

    private fun updateViewport(viewport: Map<*, *>?) {
        if (viewport == null) {
            host.removeView(this)
            maxOffset = 0
            syncOffset(0)
            return
        }
        maxOffset = viewport["maxOffset"] as Int
        syncOffset(viewport["offset"] as Int)
        val bounds = viewport["bounds"] as List<*>
        val x = bounds[0] as Int
        val y = bounds[1] as Int
        val w = (bounds[2] as Int) - x
        val h = (bounds[3] as Int) - y
        val old = layoutParams as? FrameLayout.LayoutParams
        if (parent != null && old != null && old.leftMargin == x && old.topMargin == y &&
            old.width == w && old.height == h) return
        val params = FrameLayout.LayoutParams(w, h, Gravity.TOP or Gravity.LEFT)
        params.leftMargin = x
        params.topMargin = y
        if (parent == null) host.addView(this, params) else layoutParams = params
    }

    // Only reflect positions actually reached by Flutter. Calling our own
    // scrollTo here would send the same movement back to Dart.
    private fun syncOffset(offset: Int) = super.scrollTo(0, offset)

    override fun computeVerticalScrollRange() = height + maxOffset

    override fun canScrollVertically(direction: Int) =
        if (direction < 0) scrollY > 0 else scrollY < maxOffset

    override fun getAccessibilityClassName(): CharSequence = ScrollView::class.java.name

    override fun onInitializeAccessibilityEvent(event: AccessibilityEvent) {
        super.onInitializeAccessibilityEvent(event)
        event.isScrollable = maxOffset > 0
        event.maxScrollY = maxOffset
    }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        info.isScrollable = maxOffset > 0
        if (canScrollVertically(-1)) {
            info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD)
            info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_UP)
        }
        if (canScrollVertically(1)) {
            info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD)
            info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_DOWN)
        }
    }

    override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean {
        val delta = when (action) {
            AccessibilityNodeInfo.ACTION_SCROLL_FORWARD,
            AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_DOWN.id -> height
            AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD,
            AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_UP.id -> -height
            else -> return super.performAccessibilityAction(action, arguments)
        }
        if (!canScrollVertically(delta)) return false
        scrollBy(0, delta)
        return true
    }

    override fun scrollBy(x: Int, y: Int) {
        if (y != 0 && canScrollVertically(y)) channel.invokeMethod("scrollBy", y)
    }

    override fun scrollTo(x: Int, y: Int) {
        if (maxOffset > 0) channel.invokeMethod("scrollTo", y.coerceIn(0, maxOffset))
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        host.removeView(this)
    }
}
