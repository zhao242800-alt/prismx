package com.prismx.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import androidx.annotation.Keep
import androidx.core.app.NotificationCompat
import androidx.core.content.FileProvider
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

class DownloadForegroundService : Service(), NativeEventCallback {

    companion object {
        const val ACTION_ENQUEUE = "com.prismx.app.ACTION_ENQUEUE"
        const val ACTION_RETRY = "com.prismx.app.ACTION_RETRY"
        const val ACTION_CANCEL = "com.prismx.app.ACTION_CANCEL"
        const val EXTRA_RAW_TEXT = "extra_raw_text"
        const val EXTRA_TASK_ID = "extra_task_id"

        private const val CHANNEL_PROGRESS = "prismx_downloads_progress"
        private const val CHANNEL_RESULT = "prismx_downloads_result"
        private const val SUMMARY_ID = 1001
    }

    private lateinit var nm: NotificationManager
    private val activeTaskIds = ConcurrentHashMap.newKeySet<String>()
    private val taskNotifIds = ConcurrentHashMap<String, Int>()
    private val nextNotifId = AtomicInteger(2000)
    private val commitExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate() {
        super.onCreate()
        nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        createChannels()
        NativeBridge.ensureInit(this)
        NativeBridge.registerCallback(this)
        startForegroundSafely(buildSummaryNotification("PrismX 正在准备下载..."))
    }

    override fun onDestroy() {
        NativeBridge.clearCallback(this)
        commitExecutor.shutdown()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!NativeBridge.ensureInit(this)) {
            postResultNotification("err_init", "PrismX 初始化失败", "无法加载 Rust 核心引擎", null, null, null)
            stopSelfIfIdle()
            return START_NOT_STICKY
        }
        NativeBridge.registerCallback(this)

        when (intent?.action) {
            ACTION_ENQUEUE -> {
                val raw = intent.getStringExtra(EXTRA_RAW_TEXT) ?: ""
                if (raw.isNotBlank()) {
                    val res = NativeBridge.enqueueText(raw)
                    if (!res.startsWith("OK:")) {
                        val err = res.removePrefix("ERR:")
                        postResultNotification("err_${System.currentTimeMillis()}", "未识别到 X 链接", err, null, null, null)
                    } else if (activeTaskIds.isNotEmpty()) {
                        startForegroundSafely(buildSummaryNotification("PrismX 后台下载中 (${activeTaskIds.size})"))
                    }
                }
            }
            ACTION_RETRY -> {
                val tid = intent.getStringExtra(EXTRA_TASK_ID) ?: ""
                if (tid.isNotBlank()) {
                    NativeBridge.retryTask(tid)
                    if (activeTaskIds.isNotEmpty()) {
                        startForegroundSafely(buildSummaryNotification("PrismX 正在重试 (${activeTaskIds.size})"))
                    }
                }
            }
            ACTION_CANCEL -> {
                val tid = intent.getStringExtra(EXTRA_TASK_ID) ?: ""
                if (tid.isNotBlank()) {
                    NativeBridge.cancelTask(tid)
                    activeTaskIds.remove(tid)
                    nm.cancel(notifIdFor(tid))
                }
            }
        }
        stopSelfIfIdle()
        return START_NOT_STICKY
    }

    @Keep
    override fun onTaskEvent(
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
    ) {
        when (status) {
            "queued", "parsing", "downloading" -> {
                activeTaskIds.add(taskId)
                val pct = (progress * 100.0).toInt().coerceIn(0, 100)
                val cancelIntent = Intent(this, DownloadForegroundService::class.java).apply {
                    action = ACTION_CANCEL
                    putExtra(EXTRA_TASK_ID, taskId)
                }
                val cancelPi = PendingIntent.getService(
                    this,
                    taskId.hashCode(),
                    cancelIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                val builder = NotificationCompat.Builder(this, CHANNEL_PROGRESS)
                    .setSmallIcon(android.R.drawable.stat_sys_download)
                    .setContentTitle(title)
                    .setContentText(message)
                    .setOngoing(true)
                    .setOnlyAlertOnce(true)
                    .setProgress(100, pct, status == "parsing" || bytesTotal == 0L)
                    .addAction(android.R.drawable.ic_menu_close_clear_cancel, "取消", cancelPi)
                    .setContentIntent(openAppPendingIntent())
                nm.notify(notifIdFor(taskId), builder.build())
                startForegroundSafely(buildSummaryNotification("PrismX 后台下载中 (${activeTaskIds.size})"))
            }
            "completed" -> {
                commitExecutor.execute {
                    var finalPath = filePath
                    if (shouldScanMedia && filePath.isNotBlank()) {
                        try {
                            finalPath = MediaStoreHelper.commitToGallery(this, filePath, mediaKind)
                            if (finalPath != filePath) {
                                NativeBridge.updateTaskFilePath(taskId, finalPath)
                            }
                        } catch (t: Throwable) {
                            Log.e("PrismX", "commitToGallery failed", t)
                        }
                    }
                    activeTaskIds.remove(taskId)
                    nm.cancel(notifIdFor(taskId))
                    postResultNotification(taskId, title, message, finalPath, mediaKind, null)
                    mainHandler.post { stopSelfIfIdle() }
                }
            }
            "skipped" -> {
                activeTaskIds.remove(taskId)
                nm.cancel(notifIdFor(taskId))
                postResultNotification(taskId, title, message, filePath.ifBlank { null }, mediaKind.ifBlank { null }, null)
                mainHandler.post { stopSelfIfIdle() }
            }
            "failed" -> {
                activeTaskIds.remove(taskId)
                nm.cancel(notifIdFor(taskId))
                postResultNotification(taskId, title, message, null, null, taskId)
                mainHandler.post { stopSelfIfIdle() }
            }
            "cancelled" -> {
                activeTaskIds.remove(taskId)
                nm.cancel(notifIdFor(taskId))
                mainHandler.post { stopSelfIfIdle() }
            }
        }
    }

    private fun postResultNotification(
        key: String,
        title: String,
        message: String,
        filePath: String?,
        mediaKind: String?,
        retryTaskId: String?
    ) {
        val builder = NotificationCompat.Builder(this, CHANNEL_RESULT)
            .setSmallIcon(
                if (retryTaskId != null) android.R.drawable.stat_notify_error
                else android.R.drawable.stat_sys_download_done
            )
            .setContentTitle(title)
            .setContentText(message)
            .setStyle(NotificationCompat.BigTextStyle().bigText(message))
            .setAutoCancel(true)

        val contentUri: Uri? = if (!filePath.isNullOrBlank()) {
            if (filePath.startsWith("content://")) {
                Uri.parse(filePath)
            } else {
                val file = File(filePath)
                if (file.exists()) {
                    FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
                } else {
                    null
                }
            }
        } else {
            null
        }
        if (contentUri != null) {
            val mime = if (mediaKind == "image") "image/*" else "video/*"
            val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(contentUri, mime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            val pi = PendingIntent.getActivity(
                this,
                key.hashCode(),
                viewIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            builder.setContentIntent(pi)
        } else {
            builder.setContentIntent(openAppPendingIntent())
        }

        if (!retryTaskId.isNullOrBlank()) {
            val retryIntent = Intent(this, DownloadForegroundService::class.java).apply {
                action = ACTION_RETRY
                putExtra(EXTRA_TASK_ID, retryTaskId)
            }
            val retryPi = PendingIntent.getService(
                this,
                (retryTaskId + "_retry").hashCode(),
                retryIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            builder.addAction(android.R.drawable.ic_popup_sync, "重试", retryPi)
        }

        nm.notify(notifIdFor(key), builder.build())
    }

    private fun buildSummaryNotification(text: String): Notification {
        return NotificationCompat.Builder(this, CHANNEL_PROGRESS)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("PrismX")
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openAppPendingIntent())
            .build()
    }

    private fun openAppPendingIntent(): PendingIntent {
        val intent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        return PendingIntent.getActivity(
            this,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun notifIdFor(key: String): Int {
        return taskNotifIds.getOrPut(key) { nextNotifId.incrementAndGet() }
    }

    private fun startForegroundSafely(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(SUMMARY_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(SUMMARY_ID, notification)
        }
    }

    private fun stopSelfIfIdle() {
        if (activeTaskIds.isEmpty()) {
            taskNotifIds.clear()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
            stopSelf()
        } else {
            startForegroundSafely(buildSummaryNotification("PrismX 后台下载中 (${activeTaskIds.size})"))
        }
    }

    private fun createChannels() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val progressChannel = NotificationChannel(
                CHANNEL_PROGRESS,
                "下载进度",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "显示后台下载实时进度"
            }
            val resultChannel = NotificationChannel(
                CHANNEL_RESULT,
                "下载结果",
                NotificationManager.IMPORTANCE_DEFAULT
            ).apply {
                description = "下载完成、跳过或失败提示"
            }
            nm.createNotificationChannel(progressChannel)
            nm.createNotificationChannel(resultChannel)
        }
    }
}
