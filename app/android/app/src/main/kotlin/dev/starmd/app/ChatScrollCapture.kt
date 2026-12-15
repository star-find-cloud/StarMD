package dev.starmd.app

import android.annotation.TargetApi
import android.graphics.Bitmap
import android.graphics.Rect
import android.os.CancellationSignal
import android.view.ScrollCaptureCallback
import android.view.ScrollCaptureSession
import android.view.View
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.util.function.Consumer

/** One requested tile at a time. All coordinates on this channel are physical pixels. */
@TargetApi(31)
internal class ChatScrollCapture(
    private val channel: MethodChannel,
    private val viewport: View
) : ScrollCaptureCallback {
    private var active: ScrollCaptureSession? = null

    private fun invoke(method: String, arguments: Any? = null, complete: (Any?) -> Unit) {
        channel.invokeMethod(method, arguments, object : MethodChannel.Result {
            override fun success(result: Any?) = complete(result)
            override fun error(code: String, message: String?, details: Any?) = complete(null)
            override fun notImplemented() = complete(null)
        })
    }

    private fun rect(value: Any?): Rect {
        val edges = value as? List<*> ?: return Rect()
        if (edges.size != 4 || edges.any { it !is Int }) return Rect()
        return Rect(edges[0] as Int, edges[1] as Int, edges[2] as Int, edges[3] as Int)
    }

    override fun onScrollCaptureSearch(signal: CancellationSignal, onReady: Consumer<Rect>) {
        // The target itself occupies the message area. Search is in view-local pixels.
        if (!signal.isCanceled) onReady.accept(Rect(0, 0, viewport.width, viewport.height))
    }

    override fun onScrollCaptureStart(
        session: ScrollCaptureSession, signal: CancellationSignal, onReady: Runnable
    ) {
        active = session
        invoke("start") {
            if (!signal.isCanceled) onReady.run()
            else if (active === session) onScrollCaptureEnd(Runnable {})
        }
    }

    override fun onScrollCaptureImageRequest(
        session: ScrollCaptureSession, signal: CancellationSignal, captureArea: Rect,
        onComplete: Consumer<Rect>
    ) {
        if (signal.isCanceled || active !== session) return
        val request = listOf(captureArea.left, captureArea.top, captureArea.right, captureArea.bottom)
        invoke("tile", request) { result ->
            if (signal.isCanceled || active !== session) return@invoke
            val tile = result as? Map<*, *>
            val area = rect(tile?.get("area"))
            val pixels = tile?.get("rgba") as? ByteArray
            val width = tile?.get("width") as? Int ?: 0
            val height = tile?.get("height") as? Int ?: 0
            if (area.isEmpty || !captureArea.contains(area) || pixels == null ||
                width < area.width() || height < area.height() || width.toLong() * height * 4 != pixels.size.toLong()) {
                onComplete.accept(Rect())
                return@invoke
            }
            val surface = session.surface
            try {
                val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                bitmap.copyPixelsFromBuffer(ByteBuffer.wrap(pixels))
                val canvas = surface.lockHardwareCanvas()
                try {
                    val bounds = Rect(0, 0, area.width(), area.height())
                    canvas.drawBitmap(bitmap, bounds, bounds, null)
                } finally {
                    surface.unlockCanvasAndPost(canvas)
                }
                onComplete.accept(area)
            } catch (_: RuntimeException) {
                // A dismissed system capture may have already released the surface.
                onComplete.accept(Rect())
            }
        }
    }

    override fun onScrollCaptureEnd(onReady: Runnable) {
        active = null
        invoke("end") { onReady.run() }
    }
}
