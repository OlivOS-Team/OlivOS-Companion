package com.olivosteam.olivos_companion

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.Process
import android.util.Log
import androidx.core.app.ServiceCompat

/**
 * Hosts Chaquopy/OlivOS in an isolated `:olivos` process so Python exits
 * (including os._exit paths) cannot terminate the Flutter UI process.
 *
 * The Chaquopy runner class only exists in the full build; the Remote build
 * provides a stub implementation so this class compiles without Chaquopy.
 */
class OlivOSService : Service() {
    private var started = false
    private var wakeLock: PowerManager.WakeLock? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var connectivityManager: ConnectivityManager? = null

    override fun onCreate() {
        super.onCreate()
        acquireWakeLock()
        holdNetwork()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            KeepAlive.clearRunningConfig(this)
            KeepAlive.cancelWatchdog(this)
            stopSelf()
            return START_NOT_STICKY
        }

        val sourceDir = intent?.getStringExtra(EXTRA_SOURCE_DIR)
        val instanceDir = intent?.getStringExtra(EXTRA_INSTANCE_DIR)
        val isExplicitStart = intent?.action == ACTION_START &&
            sourceDir != null && instanceDir != null
        val config: KeepAlive.RunningConfig
        if (isExplicitStart) {
            config = KeepAlive.RunningConfig(
                instanceId = intent?.getStringExtra(EXTRA_INSTANCE_ID),
                sourceDir = sourceDir!!,
                instanceDir = instanceDir!!,
                port = intent?.getIntExtra(EXTRA_PORT, 20480) ?: 20480,
                password = intent?.getStringExtra(EXTRA_PASSWORD) ?: "",
                language = intent?.getStringExtra(EXTRA_LANGUAGE) ?: "",
                pid = Process.myPid(),
                startFailureCount = 0,
            )
            if (!started) {
                KeepAlive.saveRunningConfig(this, config)
            } else {
                val existing = KeepAlive.loadRunningConfig(this)
                if (existing != null &&
                    existing.instanceId != null &&
                    existing.instanceId != config.instanceId
                ) {
                    Log.w(
                        TAG,
                        "Service already started for another instance; ignoring start",
                    )
                }
            }
        } else {
            val saved = KeepAlive.loadRunningConfig(this)
            if (saved == null) {
                stopSelf()
                return START_NOT_STICKY
            }
            config = saved.copy(pid = Process.myPid())
            KeepAlive.saveRunningConfig(this, config)
        }

        ensureNotificationChannel()
        startForegroundNotification()

        if (!started) {
            started = true
            KeepAlive.scheduleWatchdog(this)
            startPython(config)
        }
        return START_STICKY
    }

    private fun startPython(config: KeepAlive.RunningConfig) {
        Thread({
            try {
                AndroidPythonRunner.runInstance(
                    applicationContext,
                    config.sourceDir,
                    config.instanceDir,
                    config.port,
                    config.password,
                    config.language,
                )
            } catch (error: Throwable) {
                Log.e(TAG, "Local OlivOS runtime failed", error)
                handleStartFailure(config)
                return
            }
            Log.i(TAG, "Local OlivOS runtime returned")
        }, "olivos-android-python").start()
        Thread({
            try {
                Thread.sleep(STABLE_RESET_DELAY_MS)
            } catch (_: InterruptedException) {
                return@Thread
            }
            if (!started) return@Thread
            val current = KeepAlive.loadRunningConfig(applicationContext) ?: return@Thread
            if (current.startFailureCount != 0) {
                KeepAlive.saveRunningConfig(
                    applicationContext,
                    current.copy(startFailureCount = 0),
                )
            }
        }, "olivos-start-stable").start()
    }

    private fun handleStartFailure(config: KeepAlive.RunningConfig) {
        val failures = config.startFailureCount + 1
        if (failures >= MAX_START_FAILURES) {
            Log.e(TAG, "Giving up starting local instance after $failures attempts")
            KeepAlive.clearRunningConfig(applicationContext)
            KeepAlive.cancelWatchdog(applicationContext)
            Handler(Looper.getMainLooper()).post { stopSelf() }
            return
        }
        val updated = config.copy(startFailureCount = failures)
        KeepAlive.saveRunningConfig(applicationContext, updated)
        KeepAlive.scheduleWatchdog(applicationContext, RETRY_DELAY_MS)
        Log.w(TAG, "Retrying local instance start ($failures/$MAX_START_FAILURES)")
        Handler(Looper.getMainLooper()).post { stopSelf() }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        if (KeepAlive.hasRunningConfig(this)) {
            KeepAlive.ensureService(this)
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        releaseWakeLock()
        releaseNetwork()
        super.onDestroy()
        // Python runs inside this isolated process; terminate it so no orphan
        // OlivOS threads continue after the service is stopped.
        Handler(Looper.getMainLooper()).postDelayed({
            Process.killProcess(Process.myPid())
        }, 150)
    }

    private fun acquireWakeLock() {
        try {
            val power = getSystemService(PowerManager::class.java)
            val lock = power.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "olivos_companion:local",
            )
            lock.setReferenceCounted(false)
            lock.acquire()
            wakeLock = lock
        } catch (error: Throwable) {
            Log.w(TAG, "Failed to acquire wake lock", error)
        }
    }

    private fun releaseWakeLock() {
        try {
            val lock = wakeLock
            if (lock != null && lock.isHeld) lock.release()
        } catch (_: Throwable) {
            // Best effort.
        }
        wakeLock = null
    }

    private fun holdNetwork() {
        try {
            val manager = getSystemService(ConnectivityManager::class.java)
            connectivityManager = manager
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {}
                override fun onLost(network: Network) {}
            }
            networkCallback = callback
            val request = NetworkRequest.Builder()
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
            try {
                manager.requestNetwork(request, callback)
            } catch (_: Throwable) {
                manager.registerDefaultNetworkCallback(callback)
            }
        } catch (error: Throwable) {
            Log.w(TAG, "Failed to hold background network", error)
        }
    }

    private fun releaseNetwork() {
        val callback = networkCallback ?: return
        networkCallback = null
        try {
            connectivityManager?.unregisterNetworkCallback(callback)
        } catch (_: Throwable) {
            // Best effort.
        }
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.keep_alive_channel_name),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun startForegroundNotification() {
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
        } else {
            0
        }
        ServiceCompat.startForeground(
            this,
            NOTIFICATION_ID,
            buildNotification(),
            type,
        )
    }

    private fun buildNotification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val contentIntent = PendingIntent.getActivity(
            this,
            NOTIFICATION_ID,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            flags,
        )
        val keepAliveIntent = PendingIntent.getActivity(
            this,
            NOTIFICATION_ID + 1,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(KeepAlive.EXTRA_OPEN_KEEP_ALIVE, true)
            },
            flags,
        )
        builder
            .setContentTitle(getString(R.string.keep_alive_notification_title))
            .setContentText(getString(R.string.keep_alive_notification_text))
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(contentIntent)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            builder.setSilent(true)
            builder.setPriority(Notification.PRIORITY_LOW)
        } else {
            @Suppress("DEPRECATION")
            builder.setPriority(Notification.PRIORITY_LOW)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(
                Notification.FOREGROUND_SERVICE_IMMEDIATE,
            )
        }
        builder.addAction(
            0,
            getString(R.string.keep_alive_action),
            keepAliveIntent,
        )
        return builder.build()
    }

    companion object {
        private const val TAG = "OlivOSService"
        private const val CHANNEL_ID = "olivos_local_runtime"
        private const val NOTIFICATION_ID = 1001
        private const val ACTION_START = "com.olivosteam.olivos_companion.START_LOCAL"
        private const val ACTION_STOP = "com.olivosteam.olivos_companion.STOP_LOCAL"
        private const val EXTRA_SOURCE_DIR = "sourceDir"
        private const val EXTRA_INSTANCE_DIR = "instanceDir"
        private const val EXTRA_INSTANCE_ID = "instanceId"
        private const val EXTRA_PORT = "port"
        private const val EXTRA_PASSWORD = "password"
        private const val EXTRA_LANGUAGE = "language"
        private const val MAX_START_FAILURES = 3
        private const val RETRY_DELAY_MS = 15 * 1000L
        private const val STABLE_RESET_DELAY_MS = 60 * 1000L

        fun start(
            context: Context,
            sourceDir: String,
            instanceDir: String,
            port: Int,
            password: String,
            language: String,
            instanceId: String? = null,
        ) {
            val intent = Intent(context, OlivOSService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_SOURCE_DIR, sourceDir)
                putExtra(EXTRA_INSTANCE_DIR, instanceDir)
                if (!instanceId.isNullOrEmpty()) putExtra(EXTRA_INSTANCE_ID, instanceId)
                putExtra(EXTRA_PORT, port)
                putExtra(EXTRA_PASSWORD, password)
                putExtra(EXTRA_LANGUAGE, language)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            KeepAlive.clearRunningConfig(context)
            KeepAlive.cancelWatchdog(context)
            requestStop(context)
        }

        fun requestStop(context: Context) {
            val intent = Intent(context, OlivOSService::class.java).apply {
                action = ACTION_STOP
            }
            try {
                context.startService(intent)
            } catch (error: Throwable) {
                Log.w(TAG, "Failed to send stop to service", error)
            }
        }
    }
}
