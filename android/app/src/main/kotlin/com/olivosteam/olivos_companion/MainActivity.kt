package com.olivosteam.olivos_companion

import android.os.Build
import android.view.Display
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
