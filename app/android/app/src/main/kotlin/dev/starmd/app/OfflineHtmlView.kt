package dev.starmd.app

import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.view.View
import android.webkit.ConsoleMessage
import android.webkit.PermissionRequest
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.ByteArrayInputStream
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import org.json.JSONObject

internal class OfflineHtmlViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val launch = args as Map<*, *>
        return OfflineHtmlView(
            context, messenger, launch["id"] as String, launch["url"] as String,
            launch["measureViewport"] == true
        )
    }
}

private class OfflineHtmlView(
    context: Context,
    messenger: BinaryMessenger,
    private val id: String,
    private val entry: String,
    private val measureViewport: Boolean
) : PlatformView {
    private val web = WebView(context)
    private val channel = MethodChannel(messenger, "starmd/offline-html/$id")
    private val main = Handler(Looper.getMainLooper())
    private val pending = ConcurrentHashMap.newKeySet<CompletableFuture<WebResourceResponse>>()
    @Volatile private var disposed = false
    private var ready = false
    private var measuredWidth = 0

    init {
        // This view deliberately never registers a JavaScript interface.
        web.settings.apply {
            javaScriptEnabled = true
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(true)
            allowFileAccess = false
            allowContentAccess = false
            blockNetworkLoads = true
            domStorageEnabled = false
            setGeolocationEnabled(false)
            cacheMode = WebSettings.LOAD_NO_CACHE
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
        }
        if (Build.VERSION.SDK_INT >= 26) {
            web.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        }
        if (measureViewport) {
            web.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> reportViewport() }
        }
        web.setDownloadListener { _, _, _, _, _ -> notify("blocked") }
        web.webChromeClient = object : WebChromeClient() {
            override fun onPermissionRequest(request: PermissionRequest) = request.deny()

            override fun onCreateWindow(
                view: WebView, isDialog: Boolean, isUserGesture: Boolean, resultMsg: Message
            ): Boolean {
                notify("blocked")
                return false
            }

            override fun onConsoleMessage(message: ConsoleMessage): Boolean {
                if (message.messageLevel() == ConsoleMessage.MessageLevel.ERROR &&
                    message.message().contains("Content Security Policy")) {
                    notify("blocked")
                }
                return true
            }
        }
        web.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(
                view: WebView, request: WebResourceRequest
            ): Boolean {
                notify("blocked")
                return true
            }

            override fun shouldInterceptRequest(
                view: WebView, request: WebResourceRequest
            ): WebResourceResponse {
                val url = request.url
                if (url.scheme != "starmd-offline" || url.host != id ||
                    request.method != "GET" ||
                    (request.isForMainFrame && url.toString() != entry)) {
                    notify("blocked")
                    return denied()
                }
                return load(request)
            }

            override fun onPageFinished(view: WebView, url: String) {
                if (url == entry) {
                    ready = true
                    notify("ready")
                    reportViewport()
                }
            }

            override fun onReceivedError(
                view: WebView, request: WebResourceRequest, error: WebResourceError
            ) {
                if (request.isForMainFrame) notify("failed")
            }

            override fun onReceivedHttpError(
                view: WebView, request: WebResourceRequest, response: WebResourceResponse
            ) {
                if (request.isForMainFrame) notify("failed")
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                channel.invokeMethod("failed", null)
                dispose()
                return true
            }
        }
        val uri = Uri.parse(entry)
        if (uri.scheme == "starmd-offline" && uri.host == id) {
            web.loadUrl(entry)
        } else {
            notify("failed")
        }
    }

    private fun notify(method: String) {
        main.post { if (!disposed) channel.invokeMethod(method, null) }
    }

    private fun reportViewport() {
        if (!measureViewport || !ready || disposed || web.width == 0 ||
            web.width == measuredWidth) return
        val width = web.width
        measuredWidth = width
        // Run a fixed, read-only layout probe. The document does not receive
        // an interface; only numeric measurements return to its own surface.
        web.post {
            if (!disposed && web.width == width && web.url == entry) {
                web.evaluateJavascript(viewportProbe) { result ->
                    if (disposed || web.width != width || web.url != entry) return@evaluateJavascript
                    val metrics = runCatching { JSONObject(result) }.getOrNull()
                        ?: return@evaluateJavascript
                    channel.invokeMethod("viewport", listOf(
                        "viewport", "declaredWidth", "declaredHeight", "layoutWidth"
                    ).associateWith { metrics.optDouble(it, 0.0) })
                }
            }
        }
    }

    private val viewportProbe get() = """
        (() => {
          const root = document.documentElement;
          const body = document.body;
          const viewport = root ? root.clientWidth : 0;
          let declaredWidth = 0, declaredHeight = 0;
          const meta = document.querySelector('meta[name="viewport" i]');
          for (const part of (meta?.content || '').split(/[,;]/)) {
            const match = part.match(/^\s*(width|height)\s*=\s*(\d+(?:\.\d+)?)\s*$/i);
            if (!match) continue;
            if (match[1].toLowerCase() === 'width') declaredWidth = Number(match[2]);
            else declaredHeight = Number(match[2]);
          }
          let layoutWidth = viewport;
          const columnWidth = (node) => {
            const shell = node.getBoundingClientRect();
            let previous, left = shell.left, right = shell.right, paired = false;
            for (const child of node.children) {
              if (child.matches('img,table,svg,video,canvas,iframe,script,style')) continue;
              const rect = child.getBoundingClientRect();
              if (!rect.width || !rect.height) continue;
              if (previous && (rect.left >= previous.right || rect.right <= previous.left) &&
                    rect.top < previous.bottom && rect.bottom > previous.top) {
                paired = true;
                left = Math.min(left, previous.left, rect.left);
                right = Math.max(right, previous.right, rect.right);
              }
              previous = rect;
            }
            return paired ? right - left : 0;
          };
          for (const node of [root, body]) {
            if (!node) continue;
            const minimum = getComputedStyle(node).minWidth;
            if (minimum.endsWith('px')) layoutWidth = Math.max(layoutWidth, parseFloat(minimum));
          }
          if (body) layoutWidth = Math.max(layoutWidth, columnWidth(body));
          // Only consider the page shell, not nested overflows such as a
          // wide image or a table inside an otherwise responsive page.
          const sections = body ? Array.from(body.children).filter((child) =>
            !child.matches('header,footer,script,style,template') &&
            child.getClientRects().length
          ) : [];
          for (const section of sections) {
            if (!section.matches('main') &&
                !(sections.length === 1 && section.matches('div,section,article'))) continue;
            layoutWidth = Math.max(layoutWidth, columnWidth(section));
          }
          return {viewport, declaredWidth, declaredHeight, layoutWidth};
        })()
    """.trimIndent()

    private fun denied(): WebResourceResponse =
        WebResourceResponse("text/plain", "utf-8", 403, "Blocked", emptyMap(),
            ByteArrayInputStream(ByteArray(0)))

    private fun decode(value: Any?): WebResourceResponse {
        val map = value as? Map<*, *> ?: return denied()
        val status = map["status"] as? Int ?: return denied()
        val type = map["type"] as? String ?: return denied()
        val bytes = map["bytes"] as? ByteArray ?: return denied()
        val headers = (map["headers"] as? Map<*, *>)?.entries?.associate {
            it.key.toString() to it.value.toString()
        } ?: return denied()
        val encoding = if (type.startsWith("text/") || type == "image/svg+xml") "utf-8" else null
        return WebResourceResponse(type, encoding, status,
            if (status == 200) "OK" else "Unavailable", headers, ByteArrayInputStream(bytes))
    }

    private fun load(request: WebResourceRequest): WebResourceResponse {
        if (disposed) return denied()
        val result = CompletableFuture<WebResourceResponse>()
        pending.add(result)
        main.post {
            if (disposed || result.isDone) {
                result.complete(denied())
            } else {
                channel.invokeMethod("request", mapOf(
                    "url" to request.url.toString(),
                    "method" to request.method,
                    "document" to request.isForMainFrame
                ), object : MethodChannel.Result {
                    override fun success(value: Any?) { result.complete(decode(value)) }
                    override fun error(code: String, message: String?, details: Any?) {
                        result.complete(denied())
                    }
                    override fun notImplemented() { result.complete(denied()) }
                })
            }
        }
        return try {
            result.get(10, TimeUnit.SECONDS)
        } catch (_: TimeoutException) {
            denied()
        } catch (_: ExecutionException) {
            denied()
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            denied()
        } finally {
            result.complete(denied())
            pending.remove(result)
        }
    }

    override fun getView(): View = web

    override fun dispose() {
        if (disposed) return
        disposed = true
        pending.forEach { it.complete(denied()) }
        web.stopLoading()
        (web.parent as? android.view.ViewGroup)?.removeView(web)
        web.destroy()
    }
}
