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
        const val ACTION_PAUSE = "com.prismx.app.ACTION_PAUSE"
        const val ACTION_RESUME = "com.prismx.app.ACTION_RESUME"
        const val ACTION_CANCEL = "com.prismx.app.ACTION_CANCEL"
        const val ACTION_ATTACH = "com.prismx.app.ACTION_ATTACH"
        const val EXTRA_RAW_TEXT = "extra_raw_text"
        const val EXTRA_TASK_ID = "extra_task_id"

        private const val CHANNEL_LIVE_PROGRESS = "prismx_live_progress"
        private const val CHANNEL_PROGRESS = "prismx_downloads_progress"
        private const val CHANNEL_RESULT = "prismx_downloads_result"
        private const val SUMMARY_ID = 1001
        private const val COMPLETION_HOLD_MS = 3000L
        private const val SUMMARY_PROGRESS_MIN_INTERVAL_MS = 1000L
    }

    private data class ActiveTaskState(
        val taskId: String,
        val status: String,
        val progress: Double,
        val bytesDownloaded: Long,
        val bytesTotal: Long,
        val title: String,
        val message: String
    )

    private lateinit var nm: NotificationManager
    private val activeTasks = ConcurrentHashMap<String, ActiveTaskState>()
    private val pausedTasks = ConcurrentHashMap<String, ActiveTaskState>()
    private val userPausedIds = ConcurrentHashMap.newKeySet<String>()
    private val taskNotifIds = ConcurrentHashMap<String, Int>()
    private val subTaskNotifyTimes = ConcurrentHashMap<String, Long>()
    private val nextNotifId = AtomicInteger(2000)
    private val commitExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    @Volatile
    private var inForeground = false
    @Volatile
    private var loggedLiveDiag = false
    @Volatile
    private var holdingCompletion = false
    @Volatile
    private var lastSummaryNotifyAtMs = 0L
    @Volatile
    private var lastSummarySignature = ""
    private val deferredIdleStop = Runnable { stopSelfIfIdle() }
    private val completionHoldStop = Runnable {
        holdingCompletion = false
        stopSelfIfIdle()
    }

    override fun onCreate() {
        super.onCreate()
        nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        createChannels()
        NativeBridge.ensureInit(this)
        NativeBridge.registerCallback(this)
        startForegroundSafely(buildSummaryNotification("PrismX 正在准备下载...", "准备中", 0, true, emptyList()))
    }

    override fun onDestroy() {
        mainHandler.removeCallbacksAndMessages(null)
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
        mainHandler.removeCallbacks(deferredIdleStop)

        when (intent?.action) {
            ACTION_ATTACH -> {
                NativeBridge.syncActiveTasks()
                if (activeTasks.isNotEmpty() || pausedTasks.isNotEmpty()) {
                    cancelCompletionHold()
                    updateSummaryNotification()
                } else if (!holdingCompletion) {
                    mainHandler.postDelayed(deferredIdleStop, 5000L)
                }
                return START_NOT_STICKY
            }
            ACTION_ENQUEUE -> {
                cancelCompletionHold()
                val raw = intent.getStringExtra(EXTRA_RAW_TEXT) ?: ""
                if (raw.isNotBlank()) {
                    val res = NativeBridge.enqueueText(raw)
                    if (!res.startsWith("OK:")) {
                        val err = res.removePrefix("ERR:")
                        postResultNotification("err_${System.currentTimeMillis()}", "无法开始下载", err, null, null, null)
                    } else if (activeTasks.isNotEmpty() || pausedTasks.isNotEmpty()) {
                        updateSummaryNotification()
                    }
                }
            }
            ACTION_RETRY -> {
                cancelCompletionHold()
                val tid = intent.getStringExtra(EXTRA_TASK_ID) ?: ""
                if (tid.isNotBlank()) {
                    userPausedIds.remove(tid)
                    NativeBridge.retryTask(tid)
                    if (activeTasks.isNotEmpty() || pausedTasks.isNotEmpty()) {
                        updateSummaryNotification(force = true)
                    }
                }
            }
            ACTION_PAUSE -> {
                val tid = intent.getStringExtra(EXTRA_TASK_ID) ?: ""
                if (tid.isNotBlank()) {
                    userPausedIds.add(tid)
                    NativeBridge.pauseTask(tid)
                } else {
                    for (id in activeTasks.keys.toList()) {
                        userPausedIds.add(id)
                        NativeBridge.pauseTask(id)
                    }
                }
            }
            ACTION_RESUME -> {
                cancelCompletionHold()
                val tid = intent.getStringExtra(EXTRA_TASK_ID) ?: ""
                if (tid.isNotBlank()) {
                    userPausedIds.remove(tid)
                    NativeBridge.resumeTask(tid)
                } else {
                    for (id in pausedTasks.keys.toList()) {
                        userPausedIds.remove(id)
                        NativeBridge.resumeTask(id)
                    }
                }
            }
            ACTION_CANCEL -> {
                val tid = intent.getStringExtra(EXTRA_TASK_ID) ?: ""
                if (tid.isNotBlank()) {
                    userPausedIds.remove(tid)
                    NativeBridge.cancelTask(tid)
                    activeTasks.remove(tid)
                    pausedTasks.remove(tid)
                    nm.cancel(notifIdFor(tid))
                } else {
                    val allIds = (activeTasks.keys + pausedTasks.keys).distinct()
                    for (id in allIds) {
                        userPausedIds.remove(id)
                        NativeBridge.cancelTask(id)
                        activeTasks.remove(id)
                        pausedTasks.remove(id)
                        nm.cancel(notifIdFor(id))
                    }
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
                if (status == "downloading" && userPausedIds.contains(taskId)) {
                    return
                }
                if (status == "queued") {
                    userPausedIds.remove(taskId)
                }
                cancelCompletionHold()
                mainHandler.removeCallbacks(deferredIdleStop)
                val prev = activeTasks[taskId]
                val wasPaused = pausedTasks.remove(taskId) != null
                val nextState = ActiveTaskState(
                    taskId = taskId,
                    status = status,
                    progress = progress,
                    bytesDownloaded = bytesDownloaded,
                    bytesTotal = bytesTotal,
                    title = title,
                    message = message
                )
                activeTasks[taskId] = nextState
                val stateChanged = wasPaused || prev == null || prev.status != status
                updateSummaryNotification(force = stateChanged)
                if (activeTasks.size + pausedTasks.size > 1) {
                    postSubTaskNotification(nextState, force = stateChanged)
                }
            }
            "paused" -> {
                userPausedIds.add(taskId)
                cancelCompletionHold()
                mainHandler.removeCallbacks(deferredIdleStop)
                activeTasks.remove(taskId)
                val pausedState = ActiveTaskState(
                    taskId = taskId,
                    status = "paused",
                    progress = progress,
                    bytesDownloaded = bytesDownloaded,
                    bytesTotal = bytesTotal,
                    title = title,
                    message = message
                )
                pausedTasks[taskId] = pausedState
                updateSummaryNotification(force = true)
                if (activeTasks.size + pausedTasks.size > 1) {
                    postSubTaskNotification(pausedState, force = true)
                }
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
                    userPausedIds.remove(taskId)
                    activeTasks.remove(taskId)
                    pausedTasks.remove(taskId)
                    nm.cancel(notifIdFor(taskId))
                    postResultNotification(taskId, title, message, finalPath, mediaKind, null)
                    mainHandler.post {
                        if (activeTasks.isEmpty() && pausedTasks.isEmpty()) {
                            showCompletedOnIsland(taskId, title, message, finalPath, mediaKind)
                        } else {
                            updateSummaryNotification(force = true)
                        }
                    }
                }
            }
            "skipped" -> {
                userPausedIds.remove(taskId)
                activeTasks.remove(taskId)
                pausedTasks.remove(taskId)
                nm.cancel(notifIdFor(taskId))
                postResultNotification(taskId, title, message, filePath.ifBlank { null }, mediaKind.ifBlank { null }, null)
                mainHandler.post { stopSelfIfIdle() }
            }
            "failed" -> {
                userPausedIds.remove(taskId)
                activeTasks.remove(taskId)
                pausedTasks.remove(taskId)
                nm.cancel(notifIdFor(taskId))
                postResultNotification(taskId, title, message, null, null, taskId)
                mainHandler.post { stopSelfIfIdle() }
            }
            "cancelled" -> {
                userPausedIds.remove(taskId)
                activeTasks.remove(taskId)
                pausedTasks.remove(taskId)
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
                else R.drawable.ic_island_done
            )
            .setColor(
                if (retryTaskId != null) 0xFFFF3B30.toInt()
                else SuperIslandHelper.COLOR_COMPLETED
            )
            .setContentTitle(title)
            .setContentText(message)
            .setStyle(NotificationCompat.BigTextStyle().bigText(message))
            .setAutoCancel(true)

        builder.setContentIntent(viewContentPendingIntent(key, filePath, mediaKind))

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

    private fun viewContentPendingIntent(
        key: String,
        filePath: String?,
        mediaKind: String?
    ): PendingIntent {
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
        return if (contentUri != null) {
            val mime = if (mediaKind == "image") "image/*" else "video/*"
            val viewIntent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(contentUri, mime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            PendingIntent.getActivity(
                this,
                key.hashCode(),
                viewIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        } else {
            openAppPendingIntent()
        }
    }

    private fun postSubTaskNotification(task: ActiveTaskState, force: Boolean = false) {
        val now = System.currentTimeMillis()
        if (!force && task.status == "downloading") {
            val last = subTaskNotifyTimes[task.taskId] ?: 0L
            if ((now - last) < SUMMARY_PROGRESS_MIN_INTERVAL_MS) return
        }
        subTaskNotifyTimes[task.taskId] = now
        val pct = (task.progress * 100.0).toInt().coerceIn(0, 100)
        val isPaused = task.status == "paused"
        val builder = NotificationCompat.Builder(this, CHANNEL_PROGRESS)
            .setSmallIcon(
                if (isPaused) R.drawable.ic_island_pause
                else R.drawable.ic_island_download
            )
            .setColor(
                if (isPaused) SuperIslandHelper.COLOR_PAUSED
                else SuperIslandHelper.COLOR_DOWNLOADING
            )
            .setContentTitle(task.title)
            .setContentText(task.message)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setProgress(100, pct, !isPaused && (task.status != "downloading" || task.bytesTotal == 0L))
            .setContentIntent(openAppPendingIntent())

        if (isPaused) {
            builder.addAction(R.drawable.ic_island_play, "继续", resumePendingIntent(task.taskId))
        } else {
            builder.addAction(R.drawable.ic_island_pause, "暂停", pausePendingIntent(task.taskId))
        }
        builder.addAction(R.drawable.ic_island_cancel, "取消", cancelPendingIntent(task.taskId))
        nm.notify(notifIdFor(task.taskId), builder.build())
    }

    private fun cancelCompletionHold() {
        holdingCompletion = false
        mainHandler.removeCallbacks(completionHoldStop)
    }

    private fun showCompletedOnIsland(
        taskId: String,
        title: String,
        message: String,
        filePath: String?,
        mediaKind: String?
    ) {
        mainHandler.removeCallbacks(deferredIdleStop)
        mainHandler.removeCallbacks(completionHoldStop)
        holdingCompletion = true
        val completedNotif = SuperIslandHelper.buildLiveProgressNotification(
            context = this,
            channelId = CHANNEL_LIVE_PROGRESS,
            title = title.ifBlank { "PrismX 下载完成" },
            message = message.ifBlank { "已保存到相册" },
            shortText = "完成",
            progress = 100,
            indeterminate = false,
            contentIntent = viewContentPendingIntent(taskId, filePath, mediaKind),
            actions = emptyList(),
            smallIconRes = R.drawable.ic_island_done,
            accentColor = SuperIslandHelper.COLOR_COMPLETED
        )
        if (inForeground) {
            nm.notify(SUMMARY_ID, completedNotif)
        } else {
            startForegroundSafely(completedNotif)
        }
        lastSummarySignature = "completed|$taskId"
        lastSummaryNotifyAtMs = System.currentTimeMillis()
        mainHandler.postDelayed(completionHoldStop, COMPLETION_HOLD_MS)
    }

    private fun pausePendingIntent(taskId: String): PendingIntent {
        val intent = Intent(this, DownloadForegroundService::class.java).apply {
            action = ACTION_PAUSE
            putExtra(EXTRA_TASK_ID, taskId)
        }
        return PendingIntent.getService(
            this,
            (taskId + "_pause").hashCode(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun resumePendingIntent(taskId: String): PendingIntent {
        val intent = Intent(this, DownloadForegroundService::class.java).apply {
            action = ACTION_RESUME
            putExtra(EXTRA_TASK_ID, taskId)
        }
        return PendingIntent.getService(
            this,
            (taskId + "_resume").hashCode(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun cancelPendingIntent(taskId: String): PendingIntent {
        val cancelIntent = Intent(this, DownloadForegroundService::class.java).apply {
            action = ACTION_CANCEL
            putExtra(EXTRA_TASK_ID, taskId)
        }
        return PendingIntent.getService(
            this,
            (taskId + "_cancel").hashCode(),
            cancelIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun updateSummaryNotification(force: Boolean = false) {
        val running = activeTasks.values.toList()
        val paused = pausedTasks.values.toList()
        val totalCount = running.size + paused.size
        if (totalCount == 0) return

        val now = System.currentTimeMillis()
        val signature: String
        val notification = if (totalCount == 1) {
            val task = if (running.isNotEmpty()) running[0] else paused[0]
            val isPaused = task.status == "paused"
            nm.cancel(notifIdFor(task.taskId))
            val pct = (task.progress * 100.0).toInt().coerceIn(0, 100)
            val indeterminate = !isPaused && (task.status != "downloading" || task.bytesTotal <= 0L)
            val shortText = when {
                isPaused -> "已暂停"
                task.status == "parsing" -> "解析中"
                task.status == "queued" -> "准备中"
                task.bytesTotal <= 0L -> "下载中"
                else -> "$pct%"
            }
            signature = "1|${task.taskId}|${task.status}|$pct|$indeterminate|$shortText|${task.title}|${task.message}"
            if (signature == lastSummarySignature) return
            if (!force && !isPaused && task.status == "downloading" &&
                (now - lastSummaryNotifyAtMs) < SUMMARY_PROGRESS_MIN_INTERVAL_MS
            ) {
                return
            }
            val actions = if (isPaused) {
                listOf(
                    SuperIslandHelper.IslandAction(
                        R.drawable.ic_island_play,
                        "继续",
                        resumePendingIntent(task.taskId)
                    ),
                    SuperIslandHelper.IslandAction(
                        R.drawable.ic_island_cancel,
                        "取消",
                        cancelPendingIntent(task.taskId)
                    )
                )
            } else {
                listOf(
                    SuperIslandHelper.IslandAction(
                        R.drawable.ic_island_pause,
                        "暂停",
                        pausePendingIntent(task.taskId)
                    ),
                    SuperIslandHelper.IslandAction(
                        R.drawable.ic_island_cancel,
                        "取消",
                        cancelPendingIntent(task.taskId)
                    )
                )
            }
            buildSummaryNotification(
                text = task.message,
                shortText = shortText,
                progress = pct,
                indeterminate = indeterminate,
                actions = actions,
                title = task.title,
                smallIconRes = if (isPaused) R.drawable.ic_island_pause else R.drawable.ic_island_download,
                accentColor = if (isPaused) SuperIslandHelper.COLOR_PAUSED else SuperIslandHelper.COLOR_DOWNLOADING
            )
        } else {
            val all = running + paused
            val allPaused = running.isEmpty()
            val knownTotal = all.filter { it.bytesTotal > 0L || it.progress > 0.0 }
            val indeterminate = !allPaused && knownTotal.isEmpty()
            val avgPct = if (indeterminate) {
                0
            } else {
                (all.sumOf { it.progress.coerceIn(0.0, 1.0) } / all.size * 100.0)
                    .toInt()
                    .coerceIn(0, 100)
            }
            val shortText = when {
                allPaused -> "已暂停"
                indeterminate -> "${running.size}个任务"
                else -> "$avgPct%"
            }
            signature = "N|${running.size}|${paused.size}|$avgPct|$indeterminate|$shortText"
            if (signature == lastSummarySignature) return
            if (!force && !allPaused &&
                (now - lastSummaryNotifyAtMs) < SUMMARY_PROGRESS_MIN_INTERVAL_MS
            ) {
                return
            }
            val msg = when {
                allPaused -> "已暂停 ${paused.size} 个任务 ($avgPct%)"
                indeterminate -> "正在解析/下载 ${running.size} 个任务"
                paused.isNotEmpty() -> "总进度 $avgPct% · ${running.size} 进行中 / ${paused.size} 已暂停"
                else -> "总进度 $avgPct% · 共 ${running.size} 个任务"
            }
            val actions = if (allPaused) {
                listOf(
                    SuperIslandHelper.IslandAction(
                        R.drawable.ic_island_play,
                        "全部继续",
                        resumePendingIntent("")
                    ),
                    SuperIslandHelper.IslandAction(
                        R.drawable.ic_island_cancel,
                        "全部取消",
                        cancelPendingIntent("")
                    )
                )
            } else {
                listOf(
                    SuperIslandHelper.IslandAction(
                        R.drawable.ic_island_pause,
                        "暂停",
                        pausePendingIntent("")
                    ),
                    SuperIslandHelper.IslandAction(
                        R.drawable.ic_island_cancel,
                        "取消",
                        cancelPendingIntent("")
                    )
                )
            }
            buildSummaryNotification(
                text = msg,
                shortText = shortText,
                progress = avgPct,
                indeterminate = indeterminate,
                actions = actions,
                title = if (allPaused) "PrismX 已暂停 ($totalCount)" else "PrismX 正在下载 ($totalCount)",
                smallIconRes = if (allPaused) R.drawable.ic_island_pause else R.drawable.ic_island_download,
                accentColor = if (allPaused) SuperIslandHelper.COLOR_PAUSED else SuperIslandHelper.COLOR_DOWNLOADING
            )
        }

        lastSummarySignature = signature
        lastSummaryNotifyAtMs = now
        if (inForeground) {
            nm.notify(SUMMARY_ID, notification)
        } else {
            startForegroundSafely(notification)
        }
    }

    private fun buildSummaryNotification(
        text: String,
        shortText: String,
        progress: Int,
        indeterminate: Boolean,
        actions: List<SuperIslandHelper.IslandAction>,
        title: String = "PrismX",
        smallIconRes: Int = R.drawable.ic_island_download,
        accentColor: Int = SuperIslandHelper.COLOR_DOWNLOADING
    ): Notification {
        val shouldLog = !loggedLiveDiag
        if (shouldLog) loggedLiveDiag = true
        return SuperIslandHelper.buildLiveProgressNotification(
            context = this,
            channelId = CHANNEL_LIVE_PROGRESS,
            title = title,
            message = text,
            shortText = shortText,
            progress = progress,
            indeterminate = indeterminate,
            contentIntent = openAppPendingIntent(),
            actions = actions,
            smallIconRes = smallIconRes,
            accentColor = accentColor,
            logDiagnostics = shouldLog
        )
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
        inForeground = true
    }

    private fun stopSelfIfIdle() {
        if (activeTasks.isEmpty() && pausedTasks.isEmpty()) {
            if (holdingCompletion) return
            taskNotifIds.clear()
            subTaskNotifyTimes.clear()
            userPausedIds.clear()
            lastSummarySignature = ""
            lastSummaryNotifyAtMs = 0L
            inForeground = false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
            stopSelf()
        } else {
            updateSummaryNotification(force = true)
        }
    }

    private fun createChannels() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val liveProgressChannel = NotificationChannel(
                CHANNEL_LIVE_PROGRESS,
                "实时下载进度（超级岛）",
                NotificationManager.IMPORTANCE_DEFAULT
            ).apply {
                description = "在状态栏胶囊或超级岛显示实时下载进度"
                setSound(null, null)
                enableVibration(false)
                setShowBadge(false)
            }
            val progressChannel = NotificationChannel(
                CHANNEL_PROGRESS,
                "多任务下载进度",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "显示多任务后台下载明细进度"
            }
            val resultChannel = NotificationChannel(
                CHANNEL_RESULT,
                "下载结果",
                NotificationManager.IMPORTANCE_DEFAULT
            ).apply {
                description = "下载完成、跳过或失败提示"
            }
            nm.createNotificationChannel(liveProgressChannel)
            nm.createNotificationChannel(progressChannel)
            nm.createNotificationChannel(resultChannel)
        }
    }
}
