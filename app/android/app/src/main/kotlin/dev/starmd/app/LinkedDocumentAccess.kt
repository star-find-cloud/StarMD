package dev.starmd.app

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import android.system.Os
import android.system.OsConstants
import io.flutter.plugin.common.MethodCall
import java.io.ByteArrayOutputStream
import java.io.FileDescriptor

internal class DocumentFailure(val reason: String) : Exception()

internal class LinkedDocumentAccess(private val resolver: ContentResolver) {
    private val maxBytes = 16 * 1024 * 1024

    fun execute(call: MethodCall): Any? {
        val uri = Uri.parse(call.argument<String>("uri") ?: throw DocumentFailure("invalid"))
        val grant = resolver.persistedUriPermissions.find { it.uri == uri && it.isReadPermission }
            ?: throw DocumentFailure("access")
        if (call.method == "linkedDocumentMissing") {
            val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            return resolver.query(uri, columns, null, null, null)?.use { cursor ->
                !cursor.moveToFirst() && !cursor.extras.getBoolean(DocumentsContract.EXTRA_LOADING) &&
                    !cursor.extras.containsKey(DocumentsContract.EXTRA_ERROR)
            } ?: false
        }
        if (call.method == "readLinkedDocument") {
            return resolver.openInputStream(uri)?.use { input ->
                readBounded { buffer -> input.read(buffer) }
            } ?: throw DocumentFailure("access")
        }
        if (!grant.isWritePermission) throw DocumentFailure("readonly")
        val before = call.argument<ByteArray>("baseline") ?: throw DocumentFailure("invalid")
        val after = call.argument<ByteArray>("bytes") ?: throw DocumentFailure("invalid")
        if (after.size > maxBytes) throw DocumentFailure("limit")
        // Open without truncation. Providers that cannot seek fail before a write.
        val descriptor = resolver.openFileDescriptor(uri, "rw") ?: throw DocumentFailure("access")
        descriptor.use {
            val fd = it.fileDescriptor
            Os.lseek(fd, 0, OsConstants.SEEK_SET)
            val current = readBounded { buffer -> Os.read(fd, buffer, 0, buffer.size) }
            if (!current.contentEquals(before)) throw DocumentFailure("changed")
            try {
                replaceContents(fd, after)
            } catch (failure: Exception) {
                try { replaceContents(fd, before) } catch (rollback: Exception) { failure.addSuppressed(rollback) }
                throw failure
            }
        }
        return null
    }

    private fun readBounded(read: (ByteArray) -> Int): ByteArray {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        while (true) {
            val count = read(buffer)
            if (count <= 0) break
            if (output.size() + count > maxBytes) throw DocumentFailure("limit")
            output.write(buffer, 0, count)
        }
        return output.toByteArray()
    }

    private fun replaceContents(fd: FileDescriptor, bytes: ByteArray) {
        Os.lseek(fd, 0, OsConstants.SEEK_SET)
        var offset = 0
        while (offset < bytes.size) {
            val written = Os.write(fd, bytes, offset, bytes.size - offset)
            if (written <= 0) throw DocumentFailure("storage")
            offset += written
        }
        Os.ftruncate(fd, bytes.size.toLong())
        Os.fsync(fd)
    }
}
