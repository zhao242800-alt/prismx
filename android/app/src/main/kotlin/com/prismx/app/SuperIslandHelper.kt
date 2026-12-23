package com.prismx.app

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationCompat
import org.json.JSONObject

object SuperIslandHelper {
    data class IslandAction(
        val iconRes: Int,
        val label: String,
        val pendingIntent: PendingIntent
    )

    private const val TAG = "PrismXIsland"
    const val COLOR_DOWNLOADING = 0xFF007AFF.toInt()
    const val COLOR_PAUSED = 0xFFFF9500.toInt()
    const val COLOR_COMPLETED = 0xFF34C759.toInt()
    private const val ACCENT_HEX = "#FF007AFF"
    private const val ACCENT_UNREACH_HEX = "#33007AFF"

    fun canPostPromotedNotifications(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < 36) return false
        return try {
            val nm = context.getSystemService(NotificationManager::class.java)
            nm?.canPostPromotedNotifications() == true
        } catch (_: Throwable) {
            false
        }
    }

    fun getMiuiFocusProtocol(context: Context): Int {
        return try {
            Settings.System.getInt(context.contentResolver, "notification_focus_protocol", 0)
        } catch (_: Throwable) {
            0
        }
    }

    fun hasMiuiFocusPermission(context: Context): Boolean {
        return try {
            val uri = Uri.parse("content://miui.statusbar.notification.public")
            val extras = Bundle().apply {
                putString("package", context.packageName)
            }
            val result = context.contentResolver.call(uri, "canShowFocus", null, extras)
            result?.getBoolean("canShowFocus", false) == true
        } catch (_: Throwable) {
            false
        }
    }

    fun getStatusMap(context: Context): Map<String, Any> {
        val sdkInt = Build.VERSION.SDK_INT
        val focusProtocol = getMiuiFocusProtocol(context)
        val canPostPromoted = canPostPromotedNotifications(context)
        val canShowFocus = hasMiuiFocusPermission(context)
        val supported = sdkInt >= 36 || focusProtocol >= 2
        return mapOf(
            "supported" to supported,
            "canPostPromoted" to canPostPromoted,
            "canShowFocus" to canShowFocus,
            "focusProtocol" to focusProtocol,
            "sdkInt" to sdkInt
        )
    }

    fun openLiveUpdateSettings(context: Context): Boolean {
        val intents = buildList {
            if (Build.VERSION.SDK_INT >= 36) {
                add(
                    Intent(Settings.ACTION_APP_NOTIFICATION_PROMOTION_SETTINGS).apply {
                        putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                    }
                )
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                add(
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                        putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                    }
                )
            }
            add(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.fromParts("package", context.packageName, null)
                }
            )
        }
        for (intent in intents) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                context.startActivity(intent)
                return true
            } catch (_: Throwable) {
            }
        }
        return false
    }

    fun buildLiveProgressNotification(
        context: Context,
        channelId: String,
        title: String,
        message: String,
        shortText: String,
        progress: Int,
        indeterminate: Boolean,
        contentIntent: PendingIntent,
        actions: List<IslandAction> = emptyList(),
        smallIconRes: Int = R.drawable.ic_island_download,
        accentColor: Int = COLOR_DOWNLOADING,
        logDiagnostics: Boolean = false
    ): Notification {
        val safeTitle = title.ifBlank { "PrismX 下载中" }
        val safeMessage = message.ifBlank { shortText }
        val pct = progress.coerceIn(0, 100)

        val notification = if (Build.VERSION.SDK_INT >= 36) {
            val style = Notification.ProgressStyle().apply {
                if (indeterminate) {
                    setProgressIndeterminate(true)
                } else {
                    addProgressSegment(
                        Notification.ProgressStyle.Segment(100).setColor(accentColor)
                    )
                    setProgress(pct)
                    setStyledByProgress(true)
                }
            }

            val builder = Notification.Builder(context, channelId)
                .setSmallIcon(smallIconRes)
                .setLargeIcon(Icon.createWithResource(context, R.mipmap.ic_launcher))
                .setColor(accentColor)
                .setContentTitle(safeTitle)
                .setContentText(safeMessage)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setCategory(Notification.CATEGORY_PROGRESS)
                .setRequestPromotedOngoing(true)
                .setShortCriticalText(shortText.take(7))
                .setStyle(style)
                .setContentIntent(contentIntent)

            for (act in actions) {
                val action = Notification.Action.Builder(
                    Icon.createWithResource(context, act.iconRes),
                    act.label,
                    act.pendingIntent
                ).build()
                builder.addAction(action)
            }

            builder.build().also { built ->
                if (logDiagnostics) {
                    Log.i(
                        TAG,
                        "liveNotif sdk=${Build.VERSION.SDK_INT} canPostPromoted=${canPostPromotedNotifications(context)} " +
                            "canShowFocus=${hasMiuiFocusPermission(context)} focusProto=${getMiuiFocusProtocol(context)} " +
                            "promotable=${built.hasPromotableCharacteristics()} requested=${built.isRequestPromotedOngoing()}"
                    )
                }
            }
        } else {
            val canShowFocus = hasMiuiFocusPermission(context)
            val builder = NotificationCompat.Builder(context, channelId)
                .setSmallIcon(smallIconRes)
                .setColor(accentColor)
                .setContentTitle(safeTitle)
                .setContentText(safeMessage)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS)
                .setProgress(100, pct, indeterminate)
                .setContentIntent(contentIntent)

            for (act in actions) {
                builder.addAction(act.iconRes, act.label, act.pendingIntent)
            }

            builder.build().also { built ->
                if (canShowFocus) {
                    built.extras.putString(
                        "miui.focus.param",
                        buildMiuiFocusParam(safeTitle, safeMessage, shortText, pct)
                    )
                }
            }
        }

        return notification
    }

    private fun buildMiuiFocusParam(
        title: String,
        message: String,
        shortText: String,
        progress: Int
    ): String {
        val progressInfo = JSONObject()
            .put("progress", progress)
            .put("colorReach", ACCENT_HEX)
            .put("colorUnReach", ACCENT_UNREACH_HEX)

        val bigIslandArea = JSONObject()
            .put(
                "imageTextInfoLeft",
                JSONObject()
                    .put("type", 1)
                    .put(
                        "textInfo",
                        JSONObject()
                            .put("title", title.take(12))
                            .put("showHighlightColor", false)
                    )
            )
            .put(
                "progressTextInfo",
                JSONObject()
                    .put("progressInfo", progressInfo)
                    .put(
                        "textInfo",
                        JSONObject()
                            .put("title", shortText)
                            .put("narrowFont", true)
                            .put("showHighlightColor", true)
                    )
            )

        val smallIslandArea = JSONObject()
            .put("progressInfo", JSONObject().put("progress", progress))

        val paramIsland = JSONObject()
            .put("islandProperty", 1)
            .put("highlightColor", ACCENT_HEX)
            .put("bigIslandArea", bigIslandArea)
            .put("smallIslandArea", smallIslandArea)

        val baseInfo = JSONObject()
            .put("type", 1)
            .put("title", title)
            .put("content", message)
            .put("colorTitle", ACCENT_HEX)

        val paramV2 = JSONObject()
            .put("protocol", 1)
            .put("business", "prismx_download")
            .put("enableFloat", false)
            .put("islandFirstFloat", false)
            .put("updatable", true)
            .put("baseInfo", baseInfo)
            .put("param_island", paramIsland)

        return JSONObject().put("param_v2", paramV2).toString()
    }
}
