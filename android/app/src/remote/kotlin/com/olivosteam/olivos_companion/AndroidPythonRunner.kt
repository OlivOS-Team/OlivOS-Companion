package com.olivosteam.olivos_companion

import android.content.Context

/** Remote-build stub: local OlivOS instances are not available without Chaquopy. */
object AndroidPythonRunner {
    fun runInstance(
        context: Context,
        sourceDir: String,
        instanceDir: String,
        port: Int,
        password: String,
        language: String,
    ) {
        throw IllegalStateException(
            "Local OlivOS runtime is not available in the Remote build",
        )
    }

    fun resetPassword(
        context: Context,
        sourceDir: String,
        instanceDir: String,
        password: String,
    ) {
        throw IllegalStateException(
            "Local OlivOS runtime is not available in the Remote build",
        )
    }
}
