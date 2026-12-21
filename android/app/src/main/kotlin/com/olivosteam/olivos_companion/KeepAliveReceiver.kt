package com.olivosteam.olivos_companion

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Restarts the local instance service when the keep-alive watchdog fires. */
class KeepAliveReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != ACTION_WATCHDOG) return
        if (!KeepAlive.hasRunningConfig(context)) return
        KeepAlive.ensureService(context)
    }

    companion object {
        const val ACTION_WATCHDOG =
            "com.olivosteam.olivos_companion.KEEP_ALIVE_WATCHDOG"
    }
}
