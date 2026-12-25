package com.prismx.app

import android.content.Context
import android.os.Environment
import androidx.annotation.Keep
import java.io.File

@Keep
interface NativeEventCallback {
    fun onTaskEvent(
        taskId: String,
        status: String,
        progress: Double,
        bytesDownloaded: Long,
        bytesTotal: Long,
        title: String,
        message: String,
        filePath: String,
        mediaKind: String,
        shouldScanMedia: Boolean
    )
}

@Keep
object NativeBridge {
    @Volatile
    private var loaded = false

    @Volatile
    private var initialized = false

    @JvmStatic
    private external fun nativeInit(dataDir: String, moviesDir: String, picturesDir: String): Boolean

    @JvmStatic
    private external fun nativeRegisterCallback(callback: NativeEventCallback)

    @JvmStatic
    private external fun nativeClearCallback(callback: NativeEventCallback)

    @JvmStatic
    private external fun nativeEnqueueText(rawText: String): String

    @JvmStatic
    private external fun nativeRetryTask(taskId: String)

    @JvmStatic
    private external fun nativePauseTask(taskId: String)

    @JvmStatic
    private external fun nativeResumeTask(taskId: String)

    @JvmStatic
    private external fun nativeCancelTask(taskId: String)

    @JvmStatic
    private external fun nativeSyncActiveTasks()

    @JvmStatic
    private external fun nativeUpdateTaskFilePath(taskId: String, filePath: String)

    @Synchronized
    fun ensureLoaded(): Boolean {
        if (loaded) return true
        return try {
            System.loadLibrary("rust_lib_prismx")
            loaded = true
            true
        } catch (_: Throwable) {
            false
        }
    }

    fun getMoviesDir(): File {
        val base = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MOVIES)
        return File(base, "PrismX")
    }

    fun getPicturesDir(): File {
        val base = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
        return File(base, "PrismX")
    }

    fun getDataDir(context: Context): File {
        return File(context.filesDir, "prismx").apply { mkdirs() }
    }

    @Synchronized
    fun ensureInit(context: Context): Boolean {
        if (!ensureLoaded()) return false
        if (initialized) return true
        val dataDir = getDataDir(context).absolutePath
        val moviesDir = getMoviesDir().absolutePath
        val picturesDir = getPicturesDir().absolutePath
        initialized = nativeInit(dataDir, moviesDir, picturesDir)
        return initialized
    }

    fun registerCallback(callback: NativeEventCallback) {
        if (ensureLoaded()) {
            nativeRegisterCallback(callback)
        }
    }

    fun clearCallback(callback: NativeEventCallback) {
        if (ensureLoaded()) {
            nativeClearCallback(callback)
        }
    }

    fun enqueueText(rawText: String): String {
        if (!ensureLoaded()) return "ERR:native library not loaded"
        return nativeEnqueueText(rawText)
    }

    fun retryTask(taskId: String) {
        if (ensureLoaded()) nativeRetryTask(taskId)
    }

    fun pauseTask(taskId: String) {
        if (ensureLoaded()) nativePauseTask(taskId)
    }

    fun resumeTask(taskId: String) {
        if (ensureLoaded()) nativeResumeTask(taskId)
    }

    fun cancelTask(taskId: String) {
        if (ensureLoaded()) nativeCancelTask(taskId)
    }

    fun syncActiveTasks() {
        if (ensureLoaded()) nativeSyncActiveTasks()
    }

    fun updateTaskFilePath(taskId: String, filePath: String) {
        if (ensureLoaded() && taskId.isNotBlank() && filePath.isNotBlank()) {
            nativeUpdateTaskFilePath(taskId, filePath)
        }
    }
}
