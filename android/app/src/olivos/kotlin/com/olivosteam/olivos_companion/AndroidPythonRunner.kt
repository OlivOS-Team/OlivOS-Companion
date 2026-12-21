package com.olivosteam.olivos_companion

import android.content.Context
import com.chaquo.python.Python
import com.chaquo.python.android.AndroidPlatform

/** Full-build only: starts OlivOS inside the Chaquopy-enabled :olivos process. */
object AndroidPythonRunner {
    fun runInstance(
        context: Context,
        sourceDir: String,
        instanceDir: String,
        port: Int,
        password: String,
        language: String,
    ) {
        if (!Python.isStarted()) {
            Python.start(AndroidPlatform(context.applicationContext))
        }
        val module = Python.getInstance().getModule("olivos_android_boot")
        module.callAttr(
            "start_instance",
            sourceDir,
            instanceDir,
            port,
            password,
            language,
        )
    }

    fun resetPassword(
        context: Context,
        sourceDir: String,
        instanceDir: String,
        password: String,
    ) {
        if (!Python.isStarted()) {
            Python.start(AndroidPlatform(context.applicationContext))
        }
        val module = Python.getInstance().getModule("olivos_android_boot")
        module.callAttr(
            "reset_webui_password",
            sourceDir,
            instanceDir,
            password,
        )
    }
}
