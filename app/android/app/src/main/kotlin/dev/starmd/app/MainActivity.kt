package dev.starmd.app

import android.app.Activity
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.widget.FrameLayout
import android.widget.TextView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

class MainActivity : FlutterActivity() {
    private var pending: MethodChannel.Result? = null
    private var appearance: MethodChannel? = null
    private var chatGpt: MethodChannel? = null
    private var credentials: MethodChannel? = null
    private var diagnostics: MethodChannel? = null
    private var diagnosticExport: DiagnosticLogExport? = null
    private var chatViewport: ChatViewport? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        flutterEngine?.let { engine ->
            val view = findViewById<FrameLayout>(FLUTTER_VIEW_ID)
            val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "starmd/chat_scroll_capture")
            chatViewport = ChatViewport(view, channel)
        }
    }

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
        chatViewport?.dispose()
        chatViewport = null
        diagnostics?.setMethodCallHandler(null)
        diagnostics = null
        diagnosticExport?.dispose()
        diagnosticExport = null
        chatGpt?.setMethodCallHandler(null)
        chatGpt = null
        credentials?.setMethodCallHandler(null)
        credentials = null
        appearance?.setMethodCallHandler(null)
        appearance = null
        super.cleanUpFlutterEngine(engine)
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        chatGpt = MethodChannel(engine.dartExecutor.binaryMessenger, "starmd/chatgpt").also {
            it.setMethodCallHandler(ChatGptAuthorization(this))
        }
        val messenger = engine.dartExecutor.binaryMessenger
        engine.platformViewsController.registry.registerViewFactory(
            "starmd/offline-html", OfflineHtmlViewFactory(messenger)
        )
        diagnosticExport = DiagnosticLogExport(this)
        diagnostics = MethodChannel(messenger, "starmd/diagnostics").also {
            it.setMethodCallHandler(diagnosticExport)
        }
        credentials = MethodChannel(
            messenger, "starmd/credentials",
            StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue()
        ).also { it.setMethodCallHandler(AndroidCredentialStore(applicationContext)) }
        appearance = MethodChannel(engine.dartExecutor.binaryMessenger, "starmd/appearance").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "systemUiFont") result.success(systemUiFont())
                else result.notImplemented()
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "dev.starmd/files").setMethodCallHandler { call, result ->
            when (call.method) {
                "showLinkedDocumentLocation" -> {
                    val uri = (call.arguments as? String)?.let { Uri.parse(it) }
                    try {
                        if (uri == null || !contentResolver.persistedUriPermissions.any {
                                it.uri == uri && it.isReadPermission
                            }) {
                            result.error("access", null, null)
                        } else if (Build.VERSION.SDK_INT < 26) {
                            result.error("file_manager_unavailable", null, null)
                        } else {
                            startActivity(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                                putExtra(DocumentsContract.EXTRA_INITIAL_URI, uri)
                            })
                            result.success(null)
                        }
                    } catch (_: SecurityException) {
                        result.error("access", null, null)
                    } catch (_: android.content.ActivityNotFoundException) {
                        result.error("file_manager_unavailable", null, null)
                    }
                }
                "openWebLink" -> {
                    val uri = (call.arguments as? String)?.let { Uri.parse(it) }
                    if (uri == null || uri.scheme !in setOf("http", "https") || uri.host.isNullOrEmpty()) {
                        result.error("invalid_link", null, null)
                    } else try {
                        startActivity(Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE))
                        result.success(null)
                    } catch (_: android.content.ActivityNotFoundException) {
                        result.error("unavailable", null, null)
                    } catch (_: SecurityException) {
                        result.error("unavailable", null, null)
                    }
                }
                "openDirectory" -> {
                    val path = call.arguments as? String
                    if (path == null) {
                        result.error("invalid_directory", null, null)
                    } else try {
                        WorkspaceDirectoryProvider.open(this, path)
                        result.success(null)
                    } catch (_: java.io.FileNotFoundException) {
                        result.error("invalid_directory", null, null)
                    } catch (_: Exception) {
                        result.error("file_manager_unavailable", null, null)
                    }
                }
                "root" -> result.success(filesDir.resolve("workspace").absolutePath)
                "readLinkedDocument", "writeLinkedDocument", "linkedDocumentMissing" -> {
                    Thread {
                        try {
                            val value = LinkedDocumentAccess(contentResolver).execute(call)
                            runOnUiThread { result.success(value) }
                        } catch (failure: DocumentFailure) {
                            runOnUiThread { result.error(failure.reason, null, null) }
                        } catch (_: SecurityException) {
                            runOnUiThread { result.error("access", null, null) }
                        } catch (_: java.io.FileNotFoundException) {
                            runOnUiThread { result.error("access", null, null) }
                        } catch (_: Exception) {
                            runOnUiThread { result.error("storage", null, null) }
                        }
                    }.start()
                }
                "pick", "pickLinkedDocument" -> {
                    if (pending != null) { result.error("busy", null, null) }
                    else {
                        pending = result
                        try {
                            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "*/*"
                                if (call.method == "pickLinkedDocument") addFlags(
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                                )
                            }, if (call.method == "pick") 41 else 42)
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
        if (requestCode == DiagnosticLogExport.REQUEST_CODE) {
            diagnosticExport?.onActivityResult(resultCode, data)
            return
        }
        if (requestCode != 41 && requestCode != 42) return
        val reply = pending ?: return
        pending = null
        if (resultCode != Activity.RESULT_OK) { reply.success(null); return }
        val uri = data?.data ?: run { reply.error("read_failed", null, null); return }
        // Provider I/O must not block the Android main thread.
        Thread {
            try {
                val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                    if (it.moveToFirst()) it.getString(0) else null
                } ?: if (requestCode == 41) "document.md" else throw DocumentFailure("invalid")
                if (requestCode == 42) {
                    if (uri.scheme != "content" || !listOf(".md", ".markdown").any { name.endsWith(it, true) }) {
                        throw DocumentFailure("invalid")
                    }
                    val modes = data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                    if (modes and Intent.FLAG_GRANT_READ_URI_PERMISSION == 0) throw DocumentFailure("access")
                    contentResolver.takePersistableUriPermission(uri, modes)
                    runOnUiThread { reply.success(mapOf("name" to name, "uri" to uri.toString())) }
                    return@Thread
                }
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
            } catch (failure: DocumentFailure) {
                runOnUiThread { reply.error(failure.reason, null, null) }
            } catch (_: SecurityException) {
                runOnUiThread { reply.error("access", null, null) }
            } catch (_: Exception) { runOnUiThread { reply.error("read_failed", null, null) } }
        }.start()
    }
}
