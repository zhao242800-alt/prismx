package com.prismx.app

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.WindowManager
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val channelName = "com.prismx.app/native"
    private val uiPrefsName = "prismx_ui_prefs"
    private val legacyPrefsName = "FlutterSharedPreferences"
    private val reqPickDir = 9101
    private val reqNotifPerm = 9102
    private var pendingDirResult: MethodChannel.Result? = null
    private var pendingDirKind: String = "video"
    private var pendingNotifResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableTransparentSystemBars()
    }

    private fun enableTransparentSystemBars() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        @Suppress("DEPRECATION")
        window.clearFlags(
            WindowManager.LayoutParams.FLAG_TRANSLUCENT_STATUS or
                WindowManager.LayoutParams.FLAG_TRANSLUCENT_NAVIGATION
        )
        window.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
        if (Build.VERSION.SDK_INT < 35) {
            @Suppress("DEPRECATION")
            window.statusBarColor = Color.TRANSPARENT
            @Suppress("DEPRECATION")
            window.navigationBarColor = Color.TRANSPARENT
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isStatusBarContrastEnforced = false
            window.isNavigationBarContrastEnforced = false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes = window.attributes.apply {
                layoutInDisplayCutoutMode =
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
                    } else {
                        WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                    }
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        NativeBridge.ensureLoaded()

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getPaths" -> {
                        val dataDir = NativeBridge.getDataDir(this).absolutePath
                        val moviesDir = NativeBridge.getMoviesDir().absolutePath
                        val picturesDir = NativeBridge.getPicturesDir().absolutePath
                        result.success(
                            mapOf(
                                "dataDir" to dataDir,
                                "moviesDir" to moviesDir,
                                "picturesDir" to picturesDir
                            )
                        )
                    }
                    "scanMedia" -> {
                        val path = call.argument<String>("path")
                        val taskId = call.argument<String>("taskId") ?: ""
                        val mediaKind = call.argument<String>("mediaKind") ?: "video"
                        if (!path.isNullOrBlank()) {
                            Thread {
                                val finalPath = MediaStoreHelper.commitToGallery(this, path, mediaKind)
                                if (taskId.isNotBlank() && finalPath != path) {
                                    NativeBridge.updateTaskFilePath(taskId, finalPath)
                                }
                                runOnUiThread { result.success(finalPath) }
                            }.start()
                        } else {
                            result.success("")
                        }
                    }
                    "setStorageTarget" -> {
                        val kind = call.argument<String>("kind") ?: "video"
                        val target = call.argument<String>("target") ?: ""
                        MediaStoreHelper.setTarget(this, kind, target)
                        result.success(MediaStoreHelper.formatLabel(MediaStoreHelper.getTarget(this, kind)))
                    }
                    "pickDirectory" -> {
                        val kind = call.argument<String>("kind") ?: "video"
                        if (pendingDirResult != null) {
                            result.error("BUSY", "Directory picker already open", null)
                            return@setMethodCallHandler
                        }
                        pendingDirResult = result
                        pendingDirKind = kind
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                            addFlags(
                                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                            )
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, reqPickDir)
                        } catch (t: Throwable) {
                            pendingDirResult = null
                            result.error("UNAVAILABLE", t.message, null)
                        }
                    }
                    "deleteMedia" -> {
                        val path = call.argument<String>("path") ?: ""
                        result.success(MediaStoreHelper.deleteMedia(this, path))
                    }
                    "openMedia" -> {
                        val path = call.argument<String>("path") ?: ""
                        val mediaKind = call.argument<String>("mediaKind") ?: "video"
                        val uri = resolveMediaUri(path)
                        if (uri != null) {
                            val mime = if (mediaKind == "image") "image/*" else "video/*"
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, mime)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            try {
                                startActivity(intent)
                                result.success(true)
                            } catch (t: Throwable) {
                                result.error("OPEN_FAILED", t.message, null)
                            }
                        } else {
                            result.error("NOT_FOUND", "File not found", null)
                        }
                    }
                    "ensureDownloadService" -> {
                        try {
                            val svcIntent = Intent(this, DownloadForegroundService::class.java).apply {
                                action = DownloadForegroundService.ACTION_ATTACH
                            }
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(svcIntent)
                            } else {
                                startService(svcIntent)
                            }
                            result.success(true)
                        } catch (t: Throwable) {
                            result.success(false)
                        }
                    }
                    "pauseTask" -> {
                        val taskId = call.argument<String>("taskId") ?: ""
                        if (taskId.isNotBlank()) {
                            NativeBridge.pauseTask(taskId)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    }
                    "resumeTask" -> {
                        val taskId = call.argument<String>("taskId") ?: ""
                        if (taskId.isNotBlank()) {
                            try {
                                val svcIntent = Intent(this, DownloadForegroundService::class.java).apply {
                                    action = DownloadForegroundService.ACTION_RESUME
                                    putExtra(DownloadForegroundService.EXTRA_TASK_ID, taskId)
                                }
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                    startForegroundService(svcIntent)
                                } else {
                                    startService(svcIntent)
                                }
                                result.success(true)
                            } catch (_: Throwable) {
                                NativeBridge.resumeTask(taskId)
                                result.success(true)
                            }
                        } else {
                            result.success(false)
                        }
                    }
                    "getLiveUpdateStatus" -> {
                        result.success(SuperIslandHelper.getStatusMap(this))
                    }
                    "openLiveUpdateSettings" -> {
                        result.success(SuperIslandHelper.openLiveUpdateSettings(this))
                    }
                    "getUiPrefs" -> {
                        result.success(readUiPrefs())
                    }
                    "setUiPref" -> {
                        val key = call.argument<String>("key") ?: ""
                        if (key.isNotBlank()) {
                            writeUiPref(key, call.argument<Any>("value"))
                        }
                        result.success(true)
                    }
                    "checkNotificationPermission" -> {
                        result.success(isNotificationPermissionGranted())
                    }
                    "requestNotificationPermission" -> {
                        requestNotificationPermissionNative(result)
                    }
                    "openNotificationSettings" -> {
                        result.success(openAppNotificationSettings())
                    }
                    "getAppInfo" -> {
                        try {
                            val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                packageManager.getPackageInfo(
                                    packageName,
                                    android.content.pm.PackageManager.PackageInfoFlags.of(0)
                                )
                            } else {
                                @Suppress("DEPRECATION")
                                packageManager.getPackageInfo(packageName, 0)
                            }
                            val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                pkgInfo.longVersionCode
                            } else {
                                @Suppress("DEPRECATION")
                                pkgInfo.versionCode.toLong()
                            }
                            result.success(
                                mapOf(
                                    "versionName" to (pkgInfo.versionName ?: ""),
                                    "versionCode" to versionCode,
                                    "cacheDir" to cacheDir.absolutePath
                                )
                            )
                        } catch (t: Throwable) {
                            result.error("APP_INFO_FAILED", t.message, null)
                        }
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        if (url.isBlank()) {
                            result.error("INVALID_URL", "URL is empty", null)
                        } else {
                            try {
                                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(intent)
                                result.success(true)
                            } catch (t: Throwable) {
                                result.error("OPEN_URL_FAILED", t.message, null)
                            }
                        }
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path") ?: ""
                        val file = File(path)
                        if (path.isBlank() || !file.exists()) {
                            result.error("NOT_FOUND", "APK file not found", null)
                        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            !packageManager.canRequestPackageInstalls()
                        ) {
                            try {
                                val settingsIntent = Intent(
                                    android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                    Uri.parse("package:$packageName")
                                ).apply {
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                                startActivity(settingsIntent)
                            } catch (_: Throwable) {
                            }
                            result.success("NEED_PERMISSION")
                        } else {
                            try {
                                val uri = FileProvider.getUriForFile(
                                    this,
                                    "$packageName.fileprovider",
                                    file
                                )
                                val intent = Intent(Intent.ACTION_VIEW).apply {
                                    setDataAndType(uri, "application/vnd.android.package-archive")
                                    addFlags(
                                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                            Intent.FLAG_ACTIVITY_NEW_TASK
                                    )
                                }
                                startActivity(intent)
                                result.success("OK")
                            } catch (t: Throwable) {
                                result.error("INSTALL_FAILED", t.message, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun readUiPrefs(): Map<String, Any> {
        val prefs = getSharedPreferences(uiPrefsName, Context.MODE_PRIVATE)
        val legacy = getSharedPreferences(legacyPrefsName, Context.MODE_PRIVATE)
        val out = HashMap<String, Any>()

        fun copyString(key: String) {
            val v = prefs.getString(key, null) ?: legacy.getString("flutter.$key", null)
            if (v != null) out[key] = v
        }

        fun copyInt(key: String) {
            if (prefs.contains(key)) {
                out[key] = prefs.getInt(key, 0)
            } else if (legacy.contains("flutter.$key")) {
                val raw = legacy.all["flutter.$key"]
                if (raw is Number) out[key] = raw.toInt()
            }
        }

        fun copyBool(key: String) {
            if (prefs.contains(key)) {
                out[key] = prefs.getBoolean(key, false)
            } else if (legacy.contains("flutter.$key")) {
                val raw = legacy.all["flutter.$key"]
                if (raw is Boolean) out[key] = raw
            }
        }

        copyString("theme_mode")
        copyInt("seed_color")
        copyInt("effect_level")
        copyString("history_sort_by")
        copyBool("history_sort_asc")
        return out
    }

    private fun writeUiPref(key: String, value: Any?) {
        val editor = getSharedPreferences(uiPrefsName, Context.MODE_PRIVATE).edit()
        when (value) {
            is String -> editor.putString(key, value)
            is Boolean -> editor.putBoolean(key, value)
            is Number -> editor.putInt(key, value.toInt())
            null -> editor.remove(key)
        }
        editor.apply()
    }

    private fun isNotificationPermissionGranted(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            NotificationManagerCompat.from(this).areNotificationsEnabled()
        }
    }

    private fun requestNotificationPermissionNative(result: MethodChannel.Result) {
        if (isNotificationPermissionGranted()) {
            result.success("granted")
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success("permanentlyDenied")
            return
        }
        if (pendingNotifResult != null) {
            result.success("denied")
            return
        }
        pendingNotifResult = result
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), reqNotifPerm)
    }

    private fun openAppNotificationSettings(): Boolean {
        val intents = buildList {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                add(
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                        putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                    }
                )
            }
            add(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.fromParts("package", packageName, null)
                }
            )
        }
        for (intent in intents) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            try {
                startActivity(intent)
                return true
            } catch (_: Throwable) {
            }
        }
        return false
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == reqNotifPerm) {
            val res = pendingNotifResult
            pendingNotifResult = null
            if (res == null) return
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            if (granted) {
                res.success("granted")
            } else {
                val canAskAgain = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                    shouldShowRequestPermissionRationale(Manifest.permission.POST_NOTIFICATIONS)
                res.success(if (canAskAgain) "denied" else "permanentlyDenied")
            }
        }
    }

    private fun resolveMediaUri(path: String): Uri? {
        if (path.isBlank()) return null
        if (path.startsWith("content://")) return Uri.parse(path)
        val file = File(path)
        if (!file.exists()) return null
        return FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == reqPickDir) {
            val res = pendingDirResult
            val kind = pendingDirKind
            pendingDirResult = null
            if (res == null) return
            val treeUri = data?.data
            if (resultCode == Activity.RESULT_OK && treeUri != null) {
                val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                try {
                    contentResolver.takePersistableUriPermission(treeUri, flags)
                } catch (_: Throwable) {
                }
                val uriStr = treeUri.toString()
                MediaStoreHelper.setTarget(this, kind, uriStr)
                res.success(
                    mapOf(
                        "uri" to uriStr,
                        "label" to MediaStoreHelper.formatLabel(uriStr)
                    )
                )
            } else {
                res.success(null)
            }
        }
    }
}
