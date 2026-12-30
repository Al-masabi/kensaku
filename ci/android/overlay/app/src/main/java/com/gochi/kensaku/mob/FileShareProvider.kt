package com.gochi.kensaku.mob

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.MimeTypeMap
import java.io.File
import java.io.FileNotFoundException

/**
 * Read-only provider that turns a real filesystem path into a `content://`
 * URI so ACTION_VIEW intents can hand files to other apps — modern Android
 * rejects `file://` URIs across app boundaries. Serves only paths under the
 * shared-storage tree or the app's own data directory.
 */
class FileShareProvider : ContentProvider() {

    override fun onCreate(): Boolean = true

    override fun getType(uri: Uri): String {
        val file = resolve(uri) ?: return "application/octet-stream"
        return mimeFor(file)
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor? {
        if (!mode.contains("r") || mode.contains("w") || mode.contains("a") || mode.contains("t")) {
            throw SecurityException("FileShareProvider is read-only")
        }
        val file = resolve(uri) ?: throw FileNotFoundException("Not shared: $uri")
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?
    ): Cursor {
        val columns = (projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE))
            .filter {
                it == OpenableColumns.DISPLAY_NAME ||
                    it == OpenableColumns.SIZE ||
                    it == "*"
            }
            .ifEmpty { listOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE) }
            .toTypedArray()
        val cursor = MatrixCursor(columns)
        val file = resolve(uri)
        val row = columns.map { column ->
            when (column) {
                OpenableColumns.DISPLAY_NAME -> file?.name ?: ""
                OpenableColumns.SIZE -> file?.length() ?: 0L
                else -> null
            }
        }.toTypedArray()
        cursor.addRow(row)
        return cursor
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? =
        throw UnsupportedOperationException("read-only")

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("read-only")

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?
    ): Int = throw UnsupportedOperationException("read-only")

    /** Maps `content://…/p/<encoded path>` back to a served file. */
    private fun resolve(uri: Uri): File? {
        val segments = uri.pathSegments
        if (segments.size != 2 || segments[0] != "p") return null
        val file = File(segments[1])
        return try {
            val canonical = file.canonicalPath
            val ctx = context ?: return null
            val own = ctx.dataDir.canonicalPath
            if (canonical.startsWith("/storage/") || canonical.startsWith(own)) {
                if (canonical == "/storage" || canonical == own) return null
                File(canonical)
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    companion object {
        const val AUTHORITY = "com.gochi.kensaku.share"

        fun uriFor(context: Context, file: File): Uri {
            val path = file.canonicalPath
            return Uri.Builder()
                .scheme("content")
                .authority(AUTHORITY)
                .appendPath("p")
                .appendPath(path) // one encoded segment; the provider decodes it
                .build()
        }

        fun mimeFor(file: File): String {
            if (file.isDirectory) return DocumentsContract.Document.MIME_TYPE_DIR
            val ext = file.name.substringAfterLast('.', "").lowercase()
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)?.let { return it }
            return when (ext) {
                "md", "markdown" -> "text/markdown"
                "epub" -> "application/epub+zip"
                "rtf" -> "application/rtf"
                "odt" -> "application/vnd.oasis.opendocument.text"
                "ods" -> "application/vnd.oasis.opendocument.spreadsheet"
                "odp" -> "application/vnd.oasis.opendocument.presentation"
                "csv" -> "text/csv"
                "json", "jsonl" -> "application/json"
                "rs", "kt", "java", "py", "js", "ts", "tsx", "jsx", "css", "sh", "c", "cpp", "h", "yml", "yaml", "toml" -> "text/plain"
                "7z" -> "application/x-7z-compressed"
                else -> "application/octet-stream"
            }
        }
    }
}

/**
 * Opens or reveals a path in another app. Returns null on success, otherwise a
 * short error code ("no-app" / "missing") that the web UI maps to a translated
 * message.
 */
object FileOpener {
    private const val TAG = "KensakuOpen"
    private const val DOCUMENTS_AUTHORITY = "com.android.externalstorage.documents"

    fun open(activity: Activity, path: String): String? {
        val file = File(path)
        if (!file.exists()) return result("view", "missing")
        val uri = FileShareProvider.uriFor(activity, file)
        val type = FileShareProvider.mimeFor(file)
        // An unknown extension has no handler of its own; let the user pick
        // any app that takes arbitrary files before giving up.
        val types = if (type == "application/octet-stream") listOf(type, "*/*") else listOf(type)
        for (candidate in types) {
            val intent = Intent(Intent.ACTION_VIEW)
            intent.setDataAndType(uri, candidate)
            intent.addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK
            )
            if (start(activity, intent)) return result("view type=$candidate", null)
        }
        return result("view type=$type", "no-app")
    }

    /**
     * Shows the containing folder in the system Files app. That app can only
     * browse the system's own documents provider, so the folder is named by its
     * document id there ("primary:Download/x"), not by a URI of ours.
     */
    fun showInFolder(activity: Activity, path: String): String? {
        val file = File(path)
        val dir = if (file.isDirectory) file else file.parentFile
        if (dir == null || !dir.isDirectory) return result("show", "missing")
        val id = documentId(dir.canonicalPath) ?: return result("show", "no-app")
        val intent = Intent(Intent.ACTION_VIEW)
        intent.setDataAndType(
            DocumentsContract.buildDocumentUri(DOCUMENTS_AUTHORITY, id),
            DocumentsContract.Document.MIME_TYPE_DIR
        )
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return result("show", if (start(activity, intent)) null else "no-app")
    }

    private fun start(activity: Activity, intent: Intent): Boolean = try {
        activity.startActivity(intent)
        true
    } catch (_: ActivityNotFoundException) {
        false
    }

    /** "/storage/emulated/0/a/b" -> "primary:a/b", "/storage/1A2B-3C4D/a" -> "1A2B-3C4D:a". */
    private fun documentId(path: String): String? {
        val primary = Environment.getExternalStorageDirectory().canonicalPath
        if (path == primary) return "primary:"
        if (path.startsWith("$primary/")) return "primary:" + path.substring(primary.length + 1)
        val rest = path.removePrefix("/storage/")
        if (rest == path || rest.isEmpty() || rest.startsWith("emulated")) return null
        return rest.substringBefore('/') + ":" + rest.substringAfter('/', "")
    }

    /** One logcat line per attempt. No path: file names are private. */
    private fun result(what: String, error: String?): String? {
        Log.i(TAG, if (error == null) "opened $what" else "failed $what error=$error")
        return error
    }
}
