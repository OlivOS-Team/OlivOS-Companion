package com.olivosteam.olivos_companion

import android.Manifest
import android.app.ActivityManager
import android.app.AlarmManager
import android.app.AppOpsManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.Log
import android.widget.Toast
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.io.File

/** Background keep-alive helpers shared by the UI and :olivos processes. */
object KeepAlive {
    private const val TAG = "KeepAlive"
    private const val RUNNING_FILE_NAME = "olivos_running_instance.json"
    private const val ACTION_WATCHDOG =
        "com.olivosteam.olivos_companion.KEEP_ALIVE_WATCHDOG"
    private const val WATCHDOG_REQUEST_CODE = 10921
    private const val WATCHDOG_INTERVAL_MS = 12 * 60 * 1000L
    private const val RETRY_INTERVAL_MS = 15 * 1000L

    const val EXTRA_OPEN_KEEP_ALIVE = "open_keep_alive"

    data class Flag(val on: Boolean, val detectable: Boolean)

    data class Snapshot(
        val battery: Flag,
        val autostart: Flag,
        val background: Flag,
    ) {
        fun needsPrompt(): Boolean =
            !battery.on ||
                (autostart.detectable && !autostart.on) ||
                (background.detectable && !background.on)
    }

    data class RunningConfig(
        val instanceId: String?,
        val sourceDir: String,
        val instanceDir: String,
        val port: Int,
        val password: String,
        val language: String,
        val pid: Int? = null,
        val startFailureCount: Int = 0,
    ) {
        fun toJson(): JSONObject {
            val json = JSONObject()
            if (!instanceId.isNullOrEmpty()) json.put("instanceId", instanceId)
            json.put("sourceDir", sourceDir)
            json.put("instanceDir", instanceDir)
            json.put("port", port)
            json.put("password", password)
            json.put("language", language)
            if (pid != null && pid > 0) json.put("pid", pid)
            json.put("startFailureCount", startFailureCount)
            return json
        }

        companion object {
            fun fromJson(json: JSONObject): RunningConfig? {
                val sourceDir = json.optString("sourceDir", "")
                val instanceDir = json.optString("instanceDir", "")
                if (sourceDir.isEmpty() || instanceDir.isEmpty()) return null
                val port = json.optInt("port", 20480)
                val pid = json.optInt("pid", 0).takeIf { it > 0 }
                return RunningConfig(
                    instanceId = json.optString("instanceId", "")
                        .takeIf { it.isNotEmpty() },
                    sourceDir = sourceDir,
                    instanceDir = instanceDir,
                    port = port,
                    password = json.optString("password", ""),
                    language = json.optString("language", ""),
                    pid = pid,
                    startFailureCount = json.optInt("startFailureCount", 0)
                        .coerceAtLeast(0),
                )
            }
        }
    }

    private fun runningFile(context: Context): File =
        File(context.applicationContext.noBackupFilesDir, RUNNING_FILE_NAME)

    fun saveRunningConfig(context: Context, config: RunningConfig) {
        try {
            val file = runningFile(context)
            file.parentFile?.mkdirs()
            val temp = File(file.parentFile, "$RUNNING_FILE_NAME.tmp")
            temp.writeText(config.toJson().toString(), Charsets.UTF_8)
            if (!temp.renameTo(file)) {
                file.writeText(config.toJson().toString(), Charsets.UTF_8)
                temp.delete()
            }
        } catch (error: Throwable) {
            Log.w(TAG, "Failed to persist running config", error)
        }
    }

    fun loadRunningConfig(context: Context): RunningConfig? {
        try {
            val file = runningFile(context)
            if (!file.exists()) return null
            return RunningConfig.fromJson(JSONObject(file.readText(Charsets.UTF_8)))
        } catch (error: Throwable) {
            Log.w(TAG, "Failed to read running config", error)
            return null
        }
    }

    fun hasRunningConfig(context: Context): Boolean = loadRunningConfig(context) != null

    fun isProcessAlive(pid: Int): Boolean {
        if (pid <= 0) return false
        return try {
            Os.kill(pid, 0)
            true
        } catch (error: ErrnoException) {
            error.errno == OsConstants.EPERM
        } catch (_: Throwable) {
            false
        }
    }

    fun clearRunningConfig(context: Context) {
        try {
            val file = runningFile(context)
            if (file.exists()) file.delete()
            val temp = File(file.parentFile, "$RUNNING_FILE_NAME.tmp")
            if (temp.exists()) temp.delete()
        } catch (error: Throwable) {
            Log.w(TAG, "Failed to clear running config", error)
        }
    }

    private fun watchdogPendingIntent(context: Context): PendingIntent {
        val intent = Intent(context, KeepAliveReceiver::class.java).apply {
            action = ACTION_WATCHDOG
        }
        return PendingIntent.getBroadcast(
            context,
            WATCHDOG_REQUEST_CODE,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    fun scheduleWatchdog(context: Context, delayMs: Long = WATCHDOG_INTERVAL_MS) {
        if (!hasRunningConfig(context)) return
        try {
            val manager = context.getSystemService(AlarmManager::class.java)
            val triggerAt = android.os.SystemClock.elapsedRealtime() + delayMs
            val pending = watchdogPendingIntent(context)
            try {
                manager.setAndAllowWhileIdle(
                    AlarmManager.ELAPSED_REALTIME_WAKEUP,
                    triggerAt,
                    pending,
                )
            } catch (_: SecurityException) {
                manager.set(
                    AlarmManager.ELAPSED_REALTIME_WAKEUP,
                    triggerAt,
                    pending,
                )
            }
        } catch (error: Throwable) {
            Log.w(TAG, "Failed to schedule keep-alive watchdog", error)
        }
    }

    fun cancelWatchdog(context: Context) {
        try {
            val manager = context.getSystemService(AlarmManager::class.java)
            manager.cancel(watchdogPendingIntent(context))
        } catch (error: Throwable) {
            Log.w(TAG, "Failed to cancel keep-alive watchdog", error)
        }
    }

    fun ensureService(context: Context) {
        if (!hasRunningConfig(context)) return
        try {
            val intent = Intent(context, OlivOSService::class.java)
            ContextCompat.startForegroundService(context.applicationContext, intent)
        } catch (error: Throwable) {
            Log.w(TAG, "Failed to ensure keep-alive service", error)
            try {
                context.applicationContext.startService(
                    Intent(context.applicationContext, OlivOSService::class.java),
                )
            } catch (fallbackError: Throwable) {
                Log.w(TAG, "Failed to start keep-alive service", fallbackError)
            }
        }
        scheduleWatchdog(context)
    }

    fun snapshot(context: Context): Snapshot {
        val app = context.applicationContext
        val battery = Flag(
            on = try {
                val power = app.getSystemService(PowerManager::class.java)
                power.isIgnoringBatteryOptimizations(app.packageName)
            } catch (_: Throwable) {
                false
            },
            detectable = true,
        )
        val autostart = autoStartFlag(app)
        val background = backgroundFlag(app, autostart)
        return Snapshot(battery = battery, autostart = autostart, background = background)
    }

    fun stateMap(context: Context): Map<String, Any> {
        val app = context.applicationContext
        val snapshot = snapshot(app)
        val notificationsEnabled = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                app,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
        return mapOf(
            "battery" to snapshot.battery.on,
            "autostart" to snapshot.autostart.on,
            "background" to snapshot.background.on,
            "autostartDetectable" to snapshot.autostart.detectable,
            "backgroundDetectable" to snapshot.background.detectable,
            "notificationsEnabled" to notificationsEnabled,
        )
    }

    private fun isXiaomi(): Boolean {
        val maker = "${Build.MANUFACTURER} ${Build.BRAND}".lowercase()
        return maker.contains("xiaomi") ||
            maker.contains("redmi") ||
            maker.contains("poco") ||
            maker.contains("blackshark")
    }

    private fun isVivo(): Boolean {
        val maker = "${Build.MANUFACTURER} ${Build.BRAND}".lowercase()
        return maker.contains("vivo") || maker.contains("iqoo")
    }

    private fun autoStartFlag(context: Context): Flag {
        if (isXiaomi()) {
            xiaomiAutoStart(context)?.let { return Flag(on = it, detectable = true) }
            return Flag(on = false, detectable = false)
        }
        if (isVivo()) {
            return vivoProviderFlag(context)
        }
        return Flag(on = false, detectable = false)
    }

    private fun xiaomiAutoStart(context: Context): Boolean? {
        val packageName = context.packageName
        try {
            val cls = Class.forName("android.miui.AppOpsUtils")
            val method = cls.getMethod(
                "getApplicationAutoStart",
                Context::class.java,
                String::class.java,
            )
            val result = method.invoke(null, context, packageName) as? Int
            if (result != null) return result == 0
        } catch (_: Throwable) {
            // Fall through to AppOps.
        }
        try {
            val appOps = context.getSystemService(AppOpsManager::class.java)
            val uid = context.applicationInfo.uid
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                appOps.unsafeCheckOpNoThrow(
                    "10008",
                    uid,
                    packageName,
                )
            } else {
                @Suppress("DEPRECATION")
                appOps.checkOpNoThrow("10008", uid, packageName)
            }
            if (mode != AppOpsManager.MODE_ERRORED) return mode == AppOpsManager.MODE_ALLOWED
        } catch (_: Throwable) {
            // Undetectable on this ROM.
        }
        return null
    }

    private fun vivoProviderFlag(context: Context): Flag {
        try {
            val uri = Uri.parse(
                "content://com.vivo.permissionmanager.provider.permission/start_bg_activity",
            )
            context.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                val packageIndex = cursor.getColumnIndex("packageName")
                    .takeIf { it >= 0 }
                    ?: cursor.getColumnIndex("pkgName")
                val stateIndex = cursor.getColumnIndex("currentstate")
                if (!cursor.moveToFirst()) return Flag(on = false, detectable = true)
                if (stateIndex < 0) return Flag(on = false, detectable = false)
                if (packageIndex < 0) {
                    return Flag(on = cursor.getInt(stateIndex) == 0, detectable = true)
                }
                do {
                    val pkg = cursor.getString(packageIndex)
                    if (pkg == context.packageName) {
                        return Flag(on = cursor.getInt(stateIndex) == 0, detectable = true)
                    }
                } while (cursor.moveToNext())
                return Flag(on = false, detectable = true)
            }
        } catch (_: Throwable) {
            // Fall through.
        }
        return Flag(on = false, detectable = false)
    }

    private fun xiaomiBackgroundFlag(context: Context): Flag {
        val packageName = context.packageName
        val keys = listOf("MILLET_NO_RESTRICT_APP", "millet_no_restrict_app")
        var found = false
        for (key in keys) {
            val values = listOfNotNull(
                try {
                    Settings.System.getString(context.contentResolver, key)
                } catch (_: Throwable) {
                    null
                },
                try {
                    Settings.Global.getString(context.contentResolver, key)
                } catch (_: Throwable) {
                    null
                },
            )
            for (value in values) {
                found = true
                val entries = value.split(',', ';', ' ').map { it.trim() }
                if (entries.contains(packageName)) return Flag(on = true, detectable = true)
            }
        }
        return Flag(on = false, detectable = found)
    }

    private fun backgroundFlag(context: Context, autostart: Flag): Flag {
        if (isXiaomi()) {
            val xiaomi = xiaomiBackgroundFlag(context)
            if (xiaomi.detectable) return xiaomi
            return Flag(on = false, detectable = false)
        }
        if (isVivo()) {
            return if (autostart.detectable) autostart else Flag(on = false, detectable = false)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            return try {
                val manager = context.getSystemService(ActivityManager::class.java)
                Flag(on = !manager.isBackgroundRestricted, detectable = true)
            } catch (_: Throwable) {
                Flag(on = false, detectable = false)
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            return try {
                val manager = context.getSystemService(ConnectivityManager::class.java)
                val status = manager.restrictBackgroundStatus
                when (status) {
                    ConnectivityManager.RESTRICT_BACKGROUND_STATUS_DISABLED,
                    ConnectivityManager.RESTRICT_BACKGROUND_STATUS_WHITELISTED,
                    -> Flag(on = true, detectable = true)
                    ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED ->
                        Flag(on = false, detectable = true)
                    else -> Flag(on = false, detectable = false)
                }
            } catch (_: Throwable) {
                Flag(on = false, detectable = false)
            }
        }
        return Flag(on = false, detectable = false)
    }

    fun openItem(context: Context, id: String): Boolean {
        val app = context.applicationContext
        val snapshot = snapshot(app)
        val flag = when (id) {
            "battery" -> snapshot.battery
            "autostart" -> snapshot.autostart
            "background" -> snapshot.background
            else -> return false
        }
        if (flag.on) return false
        val opened = when (id) {
            "battery" -> openBattery(app)
            "autostart" -> openAutoStart(app)
            "background" -> openBackground(app)
            else -> false
        }
        if (opened) return true
        return openAppDetailsWithHint(app)
    }

    private fun openBattery(context: Context): Boolean {
        val request = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
            data = Uri.parse("package:${context.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (launch(context, request)) return true
        val settings = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return launch(context, settings)
    }

    private fun vendorExtras(intent: Intent, context: Context) {
        val label = try {
            context.applicationInfo.loadLabel(context.packageManager).toString()
        } catch (_: Throwable) {
            context.packageName
        }
        intent.putExtra("package_name", context.packageName)
        intent.putExtra("packageName", context.packageName)
        intent.putExtra("package_label", label)
        intent.putExtra("extra_pkg_name", context.packageName)
    }

    private fun launchComponent(
        context: Context,
        packageName: String,
        className: String,
    ): Boolean {
        val intent = Intent().apply {
            component = ComponentName(packageName, className)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            vendorExtras(this, context)
        }
        return launch(context, intent)
    }

    private fun openAutoStart(context: Context): Boolean {
        val maker = "${Build.MANUFACTURER} ${Build.BRAND}".lowercase()
        val components = mutableListOf<Pair<String, String>>()
        if (isXiaomi()) {
            components += "com.miui.securitycenter" to
                "com.miui.permcenter.autostart.AutoStartManagementActivity"
        }
        if (maker.contains("huawei") || maker.contains("honor")) {
            components += "com.huawei.systemmanager" to
                "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"
            components += "com.huawei.systemmanager" to
                "com.huawei.systemmanager.optimize.process.ProtectActivity"
            components += "com.huawei.systemmanager" to
                "com.huawei.systemmanager.appcontrol.activity.StartupAppControlActivity"
        }
        if (maker.contains("oppo") || maker.contains("realme") ||
            maker.contains("oneplus") || maker.contains("nothing")
        ) {
            components += "com.coloros.safecenter" to
                "com.coloros.safecenter.permission.startup.StartupAppListActivity"
            components += "com.coloros.safecenter" to
                "com.coloros.safecenter.startupapp.StartupAppListActivity"
            components += "com.oplus.safecenter" to
                "com.oplus.safecenter.permission.startup.StartupAppListActivity"
            components += "com.oneplus.security" to
                "com.oneplus.security.chainlaunch.view.ChainLaunchAppListActivity"
        }
        if (isVivo()) {
            components += "com.vivo.permissionmanager" to
                "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"
            components += "com.iqoo.secure" to
                "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager"
        }
        for ((pkg, cls) in components) {
            if (launchComponent(context, pkg, cls)) return true
        }
        return false
    }

    private fun openBackground(context: Context): Boolean {
        val maker = "${Build.MANUFACTURER} ${Build.BRAND}".lowercase()
        val components = mutableListOf<Pair<String, String>>()
        if (isXiaomi()) {
            components += "com.miui.powerkeeper" to
                "com.miui.powerkeeper.ui.HiddenAppsConfigActivity"
        }
        if (maker.contains("huawei") || maker.contains("honor")) {
            components += "com.huawei.systemmanager" to
                "com.huawei.systemmanager.optimize.process.ProtectActivity"
        }
        if (maker.contains("oppo") || maker.contains("realme") ||
            maker.contains("oneplus") || maker.contains("nothing")
        ) {
            components += "com.coloros.oppoguardelf" to
                "com.coloros.powermanager.fuelgaue.PowerUsageModelActivity"
        }
        if (isVivo()) {
            components += "com.iqoo.secure" to
                "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"
        }
        if (maker.contains("samsung")) {
            components += "com.samsung.android.lool" to
                "com.samsung.android.sm.battery.ui.BatteryActivity"
            components += "com.samsung.android.sm" to
                "com.samsung.android.sm.ui.battery.BatteryActivity"
        }
        for ((pkg, cls) in components) {
            if (launchComponent(context, pkg, cls)) return true
        }
        val fallback = Intent(
            "android.settings.IGNORE_BACKGROUND_DATA_RESTRICTIONS_SETTINGS",
        ).apply {
            data = Uri.parse("package:${context.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return launch(context, fallback)
    }

    private fun openAppDetailsWithHint(context: Context): Boolean {
        try {
            Toast.makeText(
                context,
                context.getString(R.string.keep_alive_manual_toast),
                Toast.LENGTH_LONG,
            ).show()
        } catch (_: Throwable) {
            // Best effort.
        }
        val details = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.parse("package:${context.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return launch(context, details)
    }

    private fun launch(context: Context, intent: Intent): Boolean {
        return try {
            if (intent.resolveActivity(context.packageManager) == null) return false
            context.startActivity(intent)
            true
        } catch (error: Throwable) {
            Log.w(TAG, "Failed to open system settings intent", error)
            false
        }
    }
}
