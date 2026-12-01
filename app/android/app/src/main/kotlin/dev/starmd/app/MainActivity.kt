package dev.starmd.app

import android.app.Activity
import android.content.Intent
import android.content.res.Configuration
import android.os.Build
import android.provider.OpenableColumns
import android.widget.TextView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pending: MethodChannel.Result? = null
    private var appearance: MethodChannel? = null

    private fun systemUiFont(): String {
        if (Build.VERSION.SDK_INT >= 34) {
            TextView(this).typeface?.systemFontFamilyName?.let { return it }
        }
        // Android resolves this logical family through the device font manager.
        return "sans-serif"
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        appearance?.invokeMethod("systemUiFontChanged", systemUiFont())
    }

    override fun onResume() {
        super.onResume()
        appearance?.invokeMethod("systemUiFontChanged", systemUiFont())
    }

    override fun cleanUpFlutterEngine(engine: FlutterEngine) {
        appearance?.setMethodCallHandler(null)
        appearance = null
        super.cleanUpFlutterEngine(engine)
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        appearance = MethodChannel(engine.dartExecutor.binaryMessenger, "starmd/appearance").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "systemUiFont") result.success(systemUiFont())
                else result.notImplemented()
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "dev.starmd/files").setMethodCallHandler { call, result ->
            when (call.method) {
                "root" -> result.success(filesDir.resolve("workspace").also { it.mkdirs() }.absolutePath)
                "pick" -> {
                    if (pending != null) { result.error("busy", null, null) }
                    else {
                        pending = result
                        try {
                            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                            }, 41)
                        } catch (_: Exception) { pending = null; result.error("picker_failed", null, null) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }
    @Deprecated("Activity result bridge")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 41) return
        val reply = pending ?: return
        pending = null
        if (resultCode != Activity.RESULT_OK) { reply.success(null); return }
        val uri = data?.data ?: run { reply.error("read_failed", null, null); return }
        // Provider I/O must not block the Android main thread.
        Thread {
            try {
                val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                    if (it.moveToFirst()) it.getString(0) else null
                } ?: "document.md"
                val bytes = contentResolver.openInputStream(uri)!!.use { input ->
                    val output = java.io.ByteArrayOutputStream()
                    val buffer = ByteArray(8192)
                    var count = input.read(buffer)
                    while (count >= 0) {
                        if (output.size() + count > 16 * 1024 * 1024) throw IllegalArgumentException()
                        output.write(buffer, 0, count)
                        count = input.read(buffer)
                    }
                    output.toByteArray()
                }
                runOnUiThread { reply.success(mapOf("name" to name, "bytes" to bytes)) }
            } catch (_: Exception) { runOnUiThread { reply.error("read_failed", null, null) } }
        }.start()
    }
}
