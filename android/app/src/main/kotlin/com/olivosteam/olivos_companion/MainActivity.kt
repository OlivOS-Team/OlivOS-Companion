package com.olivosteam.olivos_companion

import android.content.Intent
import android.os.Build
import android.view.Display
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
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
                    val port = call.argument<Int>("port")
                    val password = call.argument<String>("password") ?: ""
                    val language = call.argument<String>("language") ?: ""
                    if (sourceDir == null || instanceDir == null || port == null) {
                        result.error("invalid_arguments", "Missing instance arguments", null)
                    } else {
                        try {
                            OlivOSService.start(
                                applicationContext,
                                sourceDir,
                                instanceDir,
                                port,
                                password,
                                language,
                            )
                            result.success(true)
                        } catch (error: Exception) {
                            result.error("start_failed", error.message, null)
                        }
                    }
                }
                "stopInstance" -> {
                    try {
                        OlivOSService.stop(applicationContext)
                        result.success(true)
                    } catch (error: Exception) {
                        result.error("stop_failed", error.message, null)
                    }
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

    private fun currentDisplay(): Display? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            display
        } else {
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay
        }
    }
}
