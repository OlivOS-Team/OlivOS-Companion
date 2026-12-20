package com.olivosteam.olivos_companion

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Process
import android.util.Log

/**
 * Hosts Chaquopy/OlivOS in an isolated `:olivos` process so Python exits
 * (including os._exit paths) cannot terminate the Flutter UI process.
 *
 * The Chaquopy runner class only exists in the full build. It is resolved
 * reflectively so the Lite build can compile this class without Chaquopy.
 */
class OlivOSService : Service() {
    private var started = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        val sourceDir = intent?.getStringExtra(EXTRA_SOURCE_DIR)
        val instanceDir = intent?.getStringExtra(EXTRA_INSTANCE_DIR)
        if (sourceDir == null || instanceDir == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        val port = intent.getIntExtra(EXTRA_PORT, 20480)
        val password = intent.getStringExtra(EXTRA_PASSWORD) ?: ""
        val language = intent.getStringExtra(EXTRA_LANGUAGE) ?: ""

        ensureNotificationChannel()
        startForeground(NOTIFICATION_ID, buildNotification())

        if (!started) {
            started = true
            Thread({
                try {
                    val runner = Class.forName(
                        "com.olivosteam.olivos_companion.AndroidPythonRunner",
                    )
                    val instance = runner.getField("INSTANCE").get(null)
                    val method = runner.getMethod(
                        "runInstance",
                        Context::class.java,
                        String::class.java,
                        String::class.java,
                        Integer.TYPE,
                        String::class.java,
                        String::class.java,
                    )
                    method.invoke(
                        instance,
                        applicationContext,
                        sourceDir,
                        instanceDir,
                        port,
                        password,
                        language,
                    )
                } catch (error: Throwable) {
                    Log.e(TAG, "Local OlivOS runtime failed", error)
                }
            }, "olivos-android-python").start()
        }
        return START_STICKY
    }

    override fun onDestroy() {
        super.onDestroy()
        // Python runs inside this isolated process; terminate it so no orphan
        // OlivOS threads continue after the service is stopped.
        Handler(Looper.getMainLooper()).postDelayed({
            Process.killProcess(Process.myPid())
        }, 150)
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Local OlivOS",
            NotificationManager.IMPORTANCE_LOW,
        )
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle("OlivOS")
            .setContentText("Local OlivOS instance is running")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .build()
    }

    companion object {
        private const val TAG = "OlivOSService"
        private const val CHANNEL_ID = "olivos_local_runtime"
        private const val NOTIFICATION_ID = 1001
        private const val ACTION_START = "com.olivosteam.olivos_companion.START_LOCAL"
        private const val ACTION_STOP = "com.olivosteam.olivos_companion.STOP_LOCAL"
        private const val EXTRA_SOURCE_DIR = "sourceDir"
        private const val EXTRA_INSTANCE_DIR = "instanceDir"
        private const val EXTRA_PORT = "port"
        private const val EXTRA_PASSWORD = "password"
        private const val EXTRA_LANGUAGE = "language"

        fun start(
            context: Context,
            sourceDir: String,
            instanceDir: String,
            port: Int,
            password: String,
            language: String,
        ) {
            val intent = Intent(context, OlivOSService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_SOURCE_DIR, sourceDir)
                putExtra(EXTRA_INSTANCE_DIR, instanceDir)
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
            val intent = Intent(context, OlivOSService::class.java).apply {
                action = ACTION_STOP
            }
            context.startService(intent)
        }
    }
}
