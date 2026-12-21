package com.olivosteam.olivos_companion

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Display
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    private var keepAliveChannel: MethodChannel? = null
    private var pendingOpenKeepAlive = false
    private var pendingNotificationPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "olivos_companion/window",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getRefreshRate" -> {
                    val display = currentDisplay()
                    if (display == null) {
                        result.error("unavailable", "Could not read display", null)
                        return@setMethodCallHandler
                    }
                    val hz =
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            display.mode.refreshRate
                        } else {
                            @Suppress("DEPRECATION")
                            display.refreshRate
                        }
                    if (hz.isNaN() || hz <= 1f || hz > 1000f) {
                        result.error(
                            "unavailable",
                            "Display refresh rate is unknown",
                            null,
                        )
                    } else {
                        result.success(hz.roundToInt())
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "olivos_companion/local_runtime",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startInstance" -> {
                    val sourceDir = call.argument<String>("sourceDir")
                    val instanceDir = call.argument<String>("instanceDir")
                    val instanceId = call.argument<String>("instanceId")
                    val port = call.argument<Int>("port")
                    val password = call.argument<String>("password") ?: ""
                    val language = call.argument<String>("language") ?: ""
                    if (sourceDir == null || instanceDir == null || port == null) {
                        result.error("invalid_arguments", "Missing instance arguments", null)
                        return@setMethodCallHandler
                    }
                    val existing = KeepAlive.loadRunningConfig(applicationContext)
                    val existingPid = existing?.pid
                    if (existing != null &&
                        existingPid != null &&
                        KeepAlive.isProcessAlive(existingPid)
                    ) {
                        if (existing.instanceId != null && existing.instanceId == instanceId) {
                            result.success(true)
                        } else {
                            result.error(
                                "already_running",
                                "Another local instance is already running",
                                null,
                            )
                        }
                        return@setMethodCallHandler
                    }
                    try {
                        OlivOSService.start(
                            applicationContext,
                            sourceDir,
                            instanceDir,
                            port,
                            password,
                            language,
                            instanceId,
                        )
                        result.success(true)
                    } catch (error: Exception) {
                        result.error("start_failed", error.message, null)
                    }
                }
                "stopInstance" -> {
                    handleStopInstance(result)
                }
                "getRunningInstance" -> {
                    val config = KeepAlive.loadRunningConfig(applicationContext)
                    val pid = config?.pid
                    val instanceId = config?.instanceId
                    if (config == null ||
                        instanceId.isNullOrEmpty() ||
                        pid == null ||
                        !KeepAlive.isProcessAlive(pid)
                    ) {
                        result.success(null)
                    } else {
                        result.success(
                            mapOf(
                                "instanceId" to instanceId,
                                "port" to config.port,
                            ),
                        )
                    }
                }
                "resetWebUiPassword" -> {
                    val sourceDir = call.argument<String>("sourceDir")
                    val instanceDir = call.argument<String>("instanceDir")
                    val instanceId = call.argument<String>("instanceId")
                    val password = call.argument<String>("password") ?: ""
                    if (sourceDir == null || instanceDir == null || password.isEmpty()) {
                        result.error("invalid_arguments", "Missing reset arguments", null)
                        return@setMethodCallHandler
                    }
                    Thread({
                        try {
                            val running = KeepAlive.loadRunningConfig(applicationContext)
                            if (running != null &&
                                ((instanceId != null && running.instanceId == instanceId) ||
                                    (running.sourceDir == sourceDir &&
                                        running.instanceDir == instanceDir))
                            ) {
                                KeepAlive.clearRunningConfig(applicationContext)
                                KeepAlive.cancelWatchdog(applicationContext)
                            }
                            AndroidPythonRunner.resetPassword(
                                applicationContext,
                                sourceDir,
                                instanceDir,
                                password,
                            )
                            Handler(Looper.getMainLooper()).post { result.success(true) }
                        } catch (error: Throwable) {
                            Handler(Looper.getMainLooper()).post {
                                result.error("reset_failed", error.message, null)
                            }
                        }
                    }, "olivos-reset-password").start()
                }
                else -> result.notImplemented()
            }
        }
        val keepAlive = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "olivos_companion/keep_alive",
        )
        keepAliveChannel = keepAlive
        keepAlive.setMethodCallHandler { call, result ->
            when (call.method) {
                "getState" -> {
                    try {
                        result.success(KeepAlive.stateMap(applicationContext))
                    } catch (_: Throwable) {
                        result.success(
                            mapOf(
                                "battery" to false,
                                "autostart" to false,
                                "background" to false,
                                "autostartDetectable" to false,
                                "backgroundDetectable" to false,
                                "notificationsEnabled" to true,
                            ),
                        )
                    }
                }
                "openItem" -> {
                    val id = call.argument<String>("id")
                    if (id == null || id.isEmpty()) {
                        result.success(false)
                    } else {
                        try {
                            result.success(KeepAlive.openItem(applicationContext, id))
                        } catch (_: Throwable) {
                            result.success(false)
                        }
                    }
                }
                "requestNotificationPermission" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                        result.success(true)
                    } else if (
                        ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.POST_NOTIFICATIONS,
                        ) == PackageManager.PERMISSION_GRANTED
                    ) {
                        result.success(true)
                    } else {
                        pendingNotificationPermissionResult?.success(false)
                        pendingNotificationPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                            REQUEST_NOTIFICATIONS,
                        )
                    }
                }
                "takePendingOpenKeepAlive" -> {
                    val pending = pendingOpenKeepAlive ||
                        intent?.getBooleanExtra(KeepAlive.EXTRA_OPEN_KEEP_ALIVE, false) == true
                    pendingOpenKeepAlive = false
                    intent?.removeExtra(KeepAlive.EXTRA_OPEN_KEEP_ALIVE)
                    result.success(pending)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "olivos_companion/system_files",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path == null || path.isEmpty()) {
                        result.error("invalid_arguments", "Missing file path", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val file = java.io.File(path)
                        if (!file.exists()) {
                            result.error("file_missing", "File does not exist", null)
                            return@setMethodCallHandler
                        }
                        val uri = FileProvider.getUriForFile(
                            applicationContext,
                            "$packageName.fileprovider",
                            file,
                        )
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(uri, "application/vnd.android.package-archive")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (error: Exception) {
                        result.error("install_failed", error.message, null)
                    }
                }
                "openFile", "shareFile" -> {
                    val path = call.argument<String>("path")
                    val mimeType = call.argument<String>("mimeType") ?: "*/*"
                    val title = call.argument<String>("title") ?: ""
                    if (path == null || path.isEmpty()) {
                        result.error("invalid_arguments", "Missing file path", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val file = java.io.File(path)
                        if (!file.exists()) {
                            result.error("file_missing", "File does not exist", null)
                            return@setMethodCallHandler
                        }
                        val uri = FileProvider.getUriForFile(
                            applicationContext,
                            "$packageName.fileprovider",
                            file,
                        )
                        val intent =
                            if (call.method == "openFile") {
                                Intent(Intent.ACTION_VIEW).apply {
                                    setDataAndType(uri, mimeType)
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                }
                            } else {
                                Intent(Intent.ACTION_SEND).apply {
                                    type = mimeType
                                    putExtra(Intent.EXTRA_STREAM, uri)
                                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                }
                            }
                        if (call.method == "shareFile") {
                            val chooser = Intent.createChooser(intent, title)
                            chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(chooser)
                        } else {
                            startActivity(intent)
                        }
                        result.success(true)
                    } catch (error: Exception) {
                        result.error("file_intent_failed", error.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleKeepAliveIntent(intent)
    }

    private fun handleKeepAliveIntent(intent: Intent?) {
        if (intent?.getBooleanExtra(KeepAlive.EXTRA_OPEN_KEEP_ALIVE, false) != true) return
        intent.removeExtra(KeepAlive.EXTRA_OPEN_KEEP_ALIVE)
        val channel = keepAliveChannel
        if (channel != null) {
            channel.invokeMethod("openKeepAliveSettings", null)
        } else {
            pendingOpenKeepAlive = true
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_NOTIFICATIONS) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingNotificationPermissionResult?.success(granted)
            pendingNotificationPermissionResult = null
        }
    }

    private fun handleStopInstance(result: MethodChannel.Result) {
        val config = KeepAlive.loadRunningConfig(applicationContext)
        val pid = config?.pid
        if (pid == null || !KeepAlive.isProcessAlive(pid)) {
            KeepAlive.clearRunningConfig(applicationContext)
            KeepAlive.cancelWatchdog(applicationContext)
            result.success(true)
            return
        }
        try {
            OlivOSService.requestStop(applicationContext)
        } catch (error: Exception) {
            result.error("stop_failed", error.message, null)
            return
        }
        pollProcessExit(pid, result, 0L)
    }

    private fun pollProcessExit(
        pid: Int,
        result: MethodChannel.Result,
        elapsedMs: Long,
    ) {
        if (!KeepAlive.isProcessAlive(pid)) {
            KeepAlive.clearRunningConfig(applicationContext)
            KeepAlive.cancelWatchdog(applicationContext)
            result.success(true)
            return
        }
        if (elapsedMs >= STOP_TIMEOUT_MS) {
            result.error(
                "stop_timeout",
                "Timed out waiting for local instance to stop",
                null,
            )
            return
        }
        Handler(Looper.getMainLooper()).postDelayed({
            pollProcessExit(pid, result, elapsedMs + STOP_POLL_MS)
        }, STOP_POLL_MS)
    }

    private fun currentDisplay(): Display? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display
        } else {
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay
        }
    }

    companion object {
        private const val REQUEST_NOTIFICATIONS = 4217
        private const val STOP_POLL_MS = 50L
        private const val STOP_TIMEOUT_MS = 3000L
    }
}
