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

internal class OfflineHtmlViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val launch = args as Map<*, *>
        return OfflineHtmlView(
            context, messenger, launch["id"] as String, launch["url"] as String
        )
    }
}

private class OfflineHtmlView(
    context: Context,
    messenger: BinaryMessenger,
    private val id: String,
    private val entry: String
) : PlatformView {
    private val web = WebView(context)
    private val channel = MethodChannel(messenger, "starmd/offline-html/$id")
    private val main = Handler(Looper.getMainLooper())
    private val pending = ConcurrentHashMap.newKeySet<CompletableFuture<WebResourceResponse>>()
    @Volatile private var disposed = false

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
                if (url == entry) notify("ready")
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
