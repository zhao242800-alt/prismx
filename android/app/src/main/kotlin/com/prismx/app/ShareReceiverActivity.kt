package com.prismx.app

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.widget.Toast

class ShareReceiverActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val sharedText = if (intent?.action == Intent.ACTION_SEND && intent.type?.startsWith("text/plain") == true) {
            intent.getStringExtra(Intent.EXTRA_TEXT)
        } else {
            null
        }

        if (!sharedText.isNullOrBlank()) {
            val svcIntent = Intent(this, DownloadForegroundService::class.java).apply {
                action = DownloadForegroundService.ACTION_ENQUEUE
                putExtra(DownloadForegroundService.EXTRA_RAW_TEXT, sharedText)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(svcIntent)
            } else {
                startService(svcIntent)
            }
            Toast.makeText(this, "PrismX 已在后台开始解析下载", Toast.LENGTH_SHORT).show()
        } else {
            Toast.makeText(this, "未接收到有效链接文本", Toast.LENGTH_SHORT).show()
        }

        finishAndRemoveTask()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            overrideActivityTransition(OVERRIDE_TRANSITION_CLOSE, 0, 0)
        } else {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        }
    }
}
