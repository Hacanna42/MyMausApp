package com.histalabs.mymausbot

import android.app.LocaleManager
import android.content.Context
import android.os.Build
import android.os.LocaleList
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// Hands the language picked in the app's settings to Android, so the words
/// Android draws for the app (notifications, the home widget) match it.
/// Before Android 13 those keep following the phone.
internal object AppLocale {
    fun register(engine: FlutterEngine, context: Context) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "mymaus/language")
            .setMethodCallHandler { call, result ->
                if (call.method != "set") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                result.success(set(context, call.arguments as? String))
            }
    }

    /// [tag] null follows the phone again.
    private fun set(context: Context, tag: String?): Boolean {
        if (Build.VERSION.SDK_INT < 33) return false
        val manager = context.getSystemService(LocaleManager::class.java) ?: return false
        val wanted = if (tag == null) LocaleList.getEmptyLocaleList() else LocaleList.forLanguageTags(tag)
        // Setting the same list again would still send the app a configuration change.
        if (manager.applicationLocales != wanted) manager.applicationLocales = wanted
        return true
    }
}
