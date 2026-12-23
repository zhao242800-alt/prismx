package com.prismx.app

import android.content.ContentValues
import android.content.Context
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import androidx.annotation.Keep
import java.io.File
import java.util.concurrent.ConcurrentHashMap

@Keep
object MediaStoreHelper {
    private const val PREFS_NAME = "prismx_storage_prefs"
    private const val KEY_MOVIES = "movies_target"
    private const val KEY_PICTURES = "pictures_target"

    const val DEFAULT_MOVIES = "Movies/PrismX"
    const val DEFAULT_PICTURES = "Pictures/PrismX"

    private val lock = Any()
    private val committedPaths = ConcurrentHashMap<String, String>()

    fun getTarget(context: Context, mediaKind: String): String {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        return if (mediaKind == "image") {
            prefs.getString(KEY_PICTURES, null)?.takeIf { it.isNotBlank() } ?: DEFAULT_PICTURES
        } else {
            prefs.getString(KEY_MOVIES, null)?.takeIf { it.isNotBlank() } ?: DEFAULT_MOVIES
        }
    }

    fun setTarget(context: Context, mediaKind: String, target: String) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val key = if (mediaKind == "image") KEY_PICTURES else KEY_MOVIES
        val defaultVal = if (mediaKind == "image") DEFAULT_PICTURES else DEFAULT_MOVIES
        prefs.edit().putString(key, target.ifBlank { defaultVal }).apply()
    }

    fun formatLabel(target: String): String {
        if (target.startsWith("content://")) {
            return try {
                val uri = Uri.parse(target)
                val docId = DocumentsContract.getTreeDocumentId(uri)
                val clean = docId.substringAfter(':', docId)
                if (clean.isNotBlank()) clean else "自定义目录"
            } catch (_: Throwable) {
                "自定义目录"
            }
        }
        return target
    }

    fun commitToGallery(
        context: Context,
        sourcePath: String,
        mediaKind: String,
        targetOverride: String? = null,
        displayNameOverride: String? = null
    ): String {
        if (sourcePath.isBlank()) return sourcePath
        synchronized(lock) {
            committedPaths[sourcePath]?.let { existing ->
                if (existing.startsWith("content://") || File(existing).exists()) {
                    return existing
                }
            }

            val src = File(sourcePath)
            if (!src.exists()) {
                return sourcePath
            }

            val fileName = displayNameOverride?.takeIf { it.isNotBlank() } ?: src.name
            val isImage = mediaKind == "image"
            val mimeType = when {
                fileName.endsWith(".png", true) -> "image/png"
                fileName.endsWith(".webp", true) -> "image/webp"
                fileName.endsWith(".gif", true) -> "image/gif"
                isImage -> "image/jpeg"
                else -> "video/mp4"
            }
            val target = targetOverride?.takeIf { it.isNotBlank() } ?: getTarget(context, mediaKind)

            // 1. Custom folder via SAF tree URI (content://)
            if (target.startsWith("content://")) {
                val safResult = saveToSafTree(context, Uri.parse(target), src, fileName, mimeType)
                if (safResult != null) {
                    cleanupStagedSource(src)
                    rememberCommit(sourcePath, safResult)
                    return safResult
                }
            }

            // 2. Relative path via MediaStore on Android 10+
            val cleanRelPath = normalizeRelativePath(target, isImage)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val useDownloads = cleanRelPath.startsWith("Download", ignoreCase = true)
                val collection: Uri = when {
                    useDownloads -> MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                    isImage -> MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                    else -> MediaStore.Video.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                }
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                    put(MediaStore.MediaColumns.MIME_TYPE, mimeType)
                    put(MediaStore.MediaColumns.RELATIVE_PATH, cleanRelPath)
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
                val resolver = context.contentResolver
                val itemUri = resolver.insert(collection, values)
                if (itemUri != null) {
                    return try {
                        resolver.openOutputStream(itemUri)?.use { out ->
                            src.inputStream().use { input ->
                                input.copyTo(out)
                            }
                        } ?: throw IllegalStateException("Cannot open MediaStore output stream")

                        val complete = ContentValues().apply {
                            put(MediaStore.MediaColumns.IS_PENDING, 0)
                        }
                        resolver.update(itemUri, complete, null, null)

                        var resolvedPath = itemUri.toString()
                        resolver.query(
                            itemUri,
                            arrayOf(MediaStore.MediaColumns.DATA),
                            null,
                            null,
                            null
                        )?.use { cursor ->
                            if (cursor.moveToFirst()) {
                                val idx = cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
                                if (idx >= 0) {
                                    val data = cursor.getString(idx)
                                    if (!data.isNullOrBlank()) {
                                        resolvedPath = data
                                    }
                                }
                            }
                        }

                        if (resolvedPath != sourcePath) {
                            cleanupStagedSource(src)
                        }
                        rememberCommit(sourcePath, resolvedPath)
                        resolvedPath
                    } catch (_: Throwable) {
                        resolver.delete(itemUri, null, null)
                        sourcePath
                    }
                }
            } else {
                // Android 9 and below: direct public folder
                val root = Environment.getExternalStorageDirectory()
                val targetDir = File(root, cleanRelPath).apply { mkdirs() }
                val dest = File(targetDir, fileName)
                return try {
                    src.copyTo(dest, overwrite = true)
                    cleanupStagedSource(src)
                    MediaScannerConnection.scanFile(context, arrayOf(dest.absolutePath), null, null)
                    rememberCommit(sourcePath, dest.absolutePath)
                    dest.absolutePath
                } catch (_: Throwable) {
                    sourcePath
                }
            }
            return sourcePath
        }
    }

    private fun normalizeRelativePath(raw: String, isImage: Boolean): String {
        val cleaned = raw.trim().trim('/').replace('\\', '/')
        if (cleaned.startsWith("Movies", true) ||
            cleaned.startsWith("Pictures", true) ||
            cleaned.startsWith("DCIM", true) ||
            cleaned.startsWith("Download", true)
        ) {
            return cleaned
        }
        return if (isImage) DEFAULT_PICTURES else DEFAULT_MOVIES
    }

    private fun rememberCommit(sourcePath: String, finalPath: String) {
        if (committedPaths.size > 200) {
            committedPaths.clear()
        }
        committedPaths[sourcePath] = finalPath
    }

    private fun cleanupStagedSource(src: File) {
        src.delete()
        val parent = src.parentFile
        if (parent != null && parent.parentFile?.name == "staging") {
            parent.delete()
        }
    }

    fun deleteMedia(context: Context, pathOrUri: String): Boolean {
        if (pathOrUri.isBlank()) return false
        if (pathOrUri.startsWith("content://")) {
            return try {
                val uri = Uri.parse(pathOrUri)
                if (DocumentsContract.isDocumentUri(context, uri)) {
                    DocumentsContract.deleteDocument(context.contentResolver, uri)
                } else {
                    context.contentResolver.delete(uri, null, null) > 0
                }
            } catch (_: Throwable) {
                false
            }
        }
        val file = File(pathOrUri)
        val deleted = if (file.exists()) file.delete() else true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                @Suppress("DEPRECATION")
                val selection = "${MediaStore.MediaColumns.DATA} = ?"
                val args = arrayOf(pathOrUri)
                context.contentResolver.delete(
                    MediaStore.Video.Media.EXTERNAL_CONTENT_URI, selection, args
                )
                context.contentResolver.delete(
                    MediaStore.Images.Media.EXTERNAL_CONTENT_URI, selection, args
                )
                context.contentResolver.delete(
                    MediaStore.Downloads.EXTERNAL_CONTENT_URI, selection, args
                )
            } catch (_: Throwable) {}
        } else {
            MediaScannerConnection.scanFile(context, arrayOf(pathOrUri), null, null)
        }
        return deleted
    }

    private fun saveToSafTree(
        context: Context,
        treeUri: Uri,
        src: File,
        fileName: String,
        mimeType: String
    ): String? {
        var docUri: Uri? = null
        return try {
            val docId = DocumentsContract.getTreeDocumentId(treeUri)
            val parentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
            docUri = DocumentsContract.createDocument(
                context.contentResolver,
                parentUri,
                mimeType,
                fileName
            ) ?: return null
            context.contentResolver.openOutputStream(docUri)?.use { out ->
                src.inputStream().use { input ->
                    input.copyTo(out)
                }
            } ?: run {
                try {
                    DocumentsContract.deleteDocument(context.contentResolver, docUri)
                } catch (_: Throwable) {}
                return null
            }
            docUri.toString()
        } catch (_: Throwable) {
            docUri?.let {
                try {
                    DocumentsContract.deleteDocument(context.contentResolver, it)
                } catch (_: Throwable) {}
            }
            null
        }
    }
}
