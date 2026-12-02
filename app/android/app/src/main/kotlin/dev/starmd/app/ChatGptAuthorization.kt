package dev.starmd.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.math.BigInteger
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.URI
import java.security.KeyFactory
import java.security.Signature
import java.security.spec.RSAPublicKeySpec

internal class ChatGptAuthorization(private val activity: Activity) : MethodChannel.MethodCallHandler {
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "openChatGptAuthorization" -> {
                    val uri = Uri.parse(call.arguments as String)
                    require(uri.scheme == "https" && uri.encodedAuthority == "auth.openai.com" &&
                        uri.encodedPath == "/api/accounts/authorize" && uri.fragment == null)
                    activity.startActivity(Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE))
                    result.success(null)
                }
                "verifyRs256" -> result.success(verifySignature(call))
                "selectProxy" -> {
                    val uri = URI(call.arguments as String)
                    require(uri.scheme == "https" && uri.rawAuthority in setOf("auth.openai.com", "api.openai.com"))
                    // A PAC selector can block while resolving the current network route.
                    Thread {
                        try {
                            result.success(proxyRoute(uri))
                        } catch (_: Exception) {
                            result.error("unavailable", null, null)
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("unavailable", null, null)
        }
    }

    private fun proxyRoute(uri: URI): String {
        val selector = ProxySelector.getDefault() ?: return "DIRECT"
        val routes = selector.select(uri).mapNotNull { proxy ->
            when (proxy.type()) {
                Proxy.Type.DIRECT -> "DIRECT"
                Proxy.Type.HTTP -> {
                    val address = proxy.address() as InetSocketAddress
                    val host = address.hostString.removeSurrounding("[", "]")
                    require(host.matches(Regex("[A-Za-z0-9.:%_-]+")) && address.port in 1..65535)
                    "PROXY ${host}:${address.port}"
                }
                else -> null
            }
        }
        require(routes.isNotEmpty())
        return routes.joinToString("; ")
    }

    private fun verifySignature(call: MethodCall): Boolean {
        val modulus = requireNotNull(call.argument<ByteArray>("modulus"))
        val exponent = requireNotNull(call.argument<ByteArray>("exponent"))
        val signature = requireNotNull(call.argument<ByteArray>("signature"))
        val data = requireNotNull(call.argument<ByteArray>("signedBytes"))
        if (modulus.size !in 256..1024 || modulus[0] >= 0 || exponent.size !in 1..4 ||
            signature.size != modulus.size || data.size > 65536) return false
        val spec = RSAPublicKeySpec(BigInteger(1, modulus), BigInteger(1, exponent))
        val key = KeyFactory.getInstance("RSA").generatePublic(spec)
        return Signature.getInstance("SHA256withRSA").run {
            initVerify(key)
            update(data)
            verify(signature)
        }
    }
}
