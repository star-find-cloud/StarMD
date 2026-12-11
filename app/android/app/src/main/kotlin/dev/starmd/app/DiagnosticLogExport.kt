package dev.starmd.app

import android.app.Activity
import android.content.Intent
import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException

internal class DiagnosticLogExport(private val activity: Activity) : MethodChannel.MethodCallHandler {
    companion object {
        const val REQUEST_CODE = 43
    }

    private class Request(val content: String, val result: MethodChannel.Result)

    private var pending: Request? = null

    @Suppress("DEPRECATION")
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "exportDiagnosticLog") {
            result.notImplemented()
            return
        }
        val content = call.arguments as? String
        if (content == null) {
            result.error("invalid_input", null, null)
            return
        }
        if (pending != null) {
            result.error("busy", null, null)
            return
        }

        val request = Request(content, result)
        pending = request
        try {
            activity.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "text/plain"
                putExtra(Intent.EXTRA_TITLE, "StarMD-diagnostics.txt")
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            }, REQUEST_CODE)
        } catch (_: Exception) {
            fail(request, "picker_failed")
        }
    }

    fun onActivityResult(resultCode: Int, data: Intent?) {
        val request = pending ?: return
        if (resultCode == Activity.RESULT_CANCELED) {
            pending = null
            request.result.success(false)
            return
        }
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || uri.scheme != "content") {
            fail(request, "storage")
            return
        }

        Thread {
            try {
                val header = installedVersionHeader()
                val output = activity.contentResolver.openOutputStream(uri, "wt")
                    ?: throw IOException()
                output.bufferedWriter(Charsets.UTF_8).use { writer ->
                    writer.write(header)
                    writer.write(request.content.ifEmpty { "events=0\n" })
                }
                activity.runOnUiThread {
                    if (pending === request) {
                        pending = null
                        request.result.success(true)
                    }
                }
            } catch (_: Exception) {
                activity.runOnUiThread { fail(request, "storage") }
            }
        }.start()
    }

    @Suppress("DEPRECATION")
    private fun installedVersionHeader(): String {
        val info = activity.packageManager.getPackageInfo(activity.packageName, 0)
        val version = info.versionName?.replace(Regex("[^a-zA-Z0-9.+_-]"), "_") ?: "unknown"
        val build = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
        return "StarMD versionName=$version versionCode=$build androidApi=${Build.VERSION.SDK_INT}\n"
    }

    fun dispose() {
        pending?.let { fail(it, "storage") }
    }

    private fun fail(request: Request, code: String) {
        if (pending !== request) return
        pending = null
        request.result.error(code, null, null)
    }
}
