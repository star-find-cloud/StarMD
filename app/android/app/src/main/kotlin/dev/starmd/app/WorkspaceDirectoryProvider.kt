package dev.starmd.app

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.database.MatrixCursor
import android.os.Build
import android.os.CancellationSignal
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.DocumentsContract.Root
import android.provider.DocumentsProvider
import android.system.Os
import android.webkit.MimeTypeMap
import java.io.File
import java.io.FileNotFoundException
import java.util.UUID

/** A read-only SAF root scoped to the folder explicitly opened from StarMD. */
class WorkspaceDirectoryProvider : DocumentsProvider() {
    companion object {
        private const val SETTINGS = "file_manager_folder"
        private val documentColumns = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE, Document.COLUMN_FLAGS, Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED)
        private val rootColumns = arrayOf(Root.COLUMN_ROOT_ID, Root.COLUMN_DOCUMENT_ID, Root.COLUMN_TITLE,
            Root.COLUMN_FLAGS, Root.COLUMN_ICON)

        private fun visible(name: String) = name.isNotEmpty() && name != "." && name != ".." &&
            !name.equals(".git", ignoreCase = true) && !name.startsWith(".starmd-", ignoreCase = true)

        private fun workspaceFolder(context: Context, path: String): File {
            val files = context.filesDir.canonicalFile
            val folder = File(path)
            if (!folder.isAbsolute || folder.canonicalFile != folder || !folder.isDirectory ||
                !folder.startsWith(files)) throw FileNotFoundException()
            val parts = folder.relativeTo(files).invariantSeparatorsPath.split('/')
            val insideWorkspace = when (parts.first()) {
                "workspace" -> parts.drop(1).all(::visible)
                ".workspace-managed" -> parts.size >= 2 && parts[1].matches(Regex("repo-[A-Za-z0-9_-]+")) &&
                    parts.drop(2).all(::visible)
                else -> false
            }
            if (!insideWorkspace) throw FileNotFoundException()
            return folder
        }

        fun open(context: MainActivity, path: String) {
            val folder = workspaceFolder(context, path)
            val settings = context.getSharedPreferences(SETTINGS, Context.MODE_PRIVATE)
            val stat = Os.stat(folder.path)
            val previous = settings.all
            val sameFolder = previous["folder"] == folder.path &&
                previous["device"] == stat.st_dev && previous["inode"] == stat.st_ino
            val id = (if (sameFolder) previous["id"] as? String else null) ?: UUID.randomUUID().toString()
            settings.edit().putString("id", id).putString("folder", folder.path)
                .putLong("device", stat.st_dev).putLong("inode", stat.st_ino).apply()
            val authority = "${context.packageName}.directories"
            context.contentResolver.notifyChange(DocumentsContract.buildRootsUri(authority), null)
            val tree = DocumentsContract.buildTreeDocumentUri(authority, id)
            val directory = DocumentsContract.buildDocumentUriUsingTree(tree, id)
            try {
                context.startActivity(Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(directory, Document.MIME_TYPE_DIR)
                    clipData = ClipData.newRawUri(null, tree)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
                })
            } catch (_: ActivityNotFoundException) {
                // System Files can browse a provider root directly on devices
                // without an OEM activity registered for directory documents.
                try {
                    context.startActivity(Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(DocumentsContract.buildRootUri(authority, id), Root.MIME_TYPE_ITEM)
                    })
                } catch (missing: ActivityNotFoundException) {
                    if (Build.VERSION.SDK_INT < 26) throw missing
                    context.startActivity(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                        putExtra(DocumentsContract.EXTRA_INITIAL_URI, directory)
                        putExtra(DocumentsContract.EXTRA_EXCLUDE_SELF, false)
                    })
                }
            }
        }
    }

    private data class Selection(val id: String, val folder: File) {
        fun file(documentId: String): File {
            if (documentId == id) return folder
            if (!documentId.startsWith("$id/")) throw FileNotFoundException()
            val relative = documentId.substring(id.length + 1)
            if (!relative.split('/').all(::visible)) throw FileNotFoundException()
            val file = folder.resolve(relative)
            if (file.canonicalFile != file || !file.startsWith(folder) || !file.exists()) throw FileNotFoundException()
            return file
        }
    }

    private fun selection(): Selection {
        val app = requireNotNull(context)
        val values = app.getSharedPreferences(SETTINGS, Context.MODE_PRIVATE).all
        val id = values["id"] as? String ?: throw FileNotFoundException()
        val path = values["folder"] as? String ?: throw FileNotFoundException()
        val folder = workspaceFolder(app, path)
        val stat = try { Os.stat(folder.path) } catch (_: android.system.ErrnoException) { throw FileNotFoundException() }
        if (values["device"] != stat.st_dev || values["inode"] != stat.st_ino) throw FileNotFoundException()
        return Selection(id, folder)
    }

    override fun onCreate() = true

    override fun queryRoots(projection: Array<out String>?): Cursor {
        val cursor = MatrixCursor(projection ?: rootColumns)
        val root = try { selection() } catch (_: FileNotFoundException) { return cursor }
        cursor.addRow(cursor.columnNames.map { column ->
            when (column) {
                Root.COLUMN_ROOT_ID, Root.COLUMN_DOCUMENT_ID -> root.id
                Root.COLUMN_TITLE -> "StarMD · ${root.folder.name}"
                Root.COLUMN_ICON -> R.mipmap.ic_launcher
                Root.COLUMN_FLAGS -> Root.FLAG_SUPPORTS_IS_CHILD
                else -> null
            }
        })
        return cursor
    }

    private fun addFile(cursor: MatrixCursor, id: String, file: File) {
        cursor.addRow(cursor.columnNames.map { column ->
            when (column) {
                Document.COLUMN_DOCUMENT_ID -> id
                Document.COLUMN_DISPLAY_NAME -> file.name
                Document.COLUMN_MIME_TYPE -> if (file.isDirectory) Document.MIME_TYPE_DIR else
                    MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"
                Document.COLUMN_FLAGS -> 0
                Document.COLUMN_SIZE -> if (file.isFile) file.length() else null
                Document.COLUMN_LAST_MODIFIED -> file.lastModified()
                else -> null
            }
        })
    }

    override fun queryDocument(documentId: String, projection: Array<out String>?): Cursor =
        MatrixCursor(projection ?: documentColumns).also { addFile(it, documentId, selection().file(documentId)) }

    override fun queryChildDocuments(parentDocumentId: String, projection: Array<out String>?, sortOrder: String?): Cursor {
        val parent = selection().file(parentDocumentId)
        val children = parent.listFiles() ?: throw FileNotFoundException()
        return MatrixCursor(projection ?: documentColumns).also { cursor ->
            for (child in children) {
                if (visible(child.name) && child.canonicalFile == child && (child.isDirectory || child.isFile)) {
                    addFile(cursor, "$parentDocumentId/${child.name}", child)
                }
            }
        }
    }

    override fun isChildDocument(parentDocumentId: String, documentId: String): Boolean {
        val scope = selection()
        return documentId != parentDocumentId && scope.file(documentId).startsWith(scope.file(parentDocumentId))
    }

    override fun findDocumentPath(parentDocumentId: String?, childDocumentId: String): DocumentsContract.Path {
        val scope = selection()
        val parent = parentDocumentId ?: scope.id
        val file = scope.file(childDocumentId)
        if (!file.startsWith(scope.file(parent))) throw FileNotFoundException()
        val ids = generateSequence(childDocumentId) { if (it == parent) null else it.substringBeforeLast('/') }
        return DocumentsContract.Path(if (parentDocumentId == null) scope.id else null, ids.toList().asReversed())
    }

    override fun openDocument(documentId: String, mode: String, signal: CancellationSignal?): ParcelFileDescriptor {
        val file = selection().file(documentId)
        if (mode != "r" || !file.isFile) throw FileNotFoundException()
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    }
}
