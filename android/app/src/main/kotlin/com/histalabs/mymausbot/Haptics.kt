package com.histalabs.mymausbot

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/// A firmer tick than the system's haptic constants, which many phones play
/// as a faint click: a short pulse at 80% of the motor's full strength.
internal object Haptics {
    private const val PULSE_MS = 45L
    private const val STRENGTH = 204 // 80% of 255

    // Motors without amplitude control only play their default strength, so
    // the pulse is 20% shorter there instead.
    private const val DEFAULT_STRENGTH_PULSE_MS = 36L

    fun register(engine: FlutterEngine, context: Context) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "mymaus/haptics")
            .setMethodCallHandler { call, result ->
                if (call.method != "strongTick") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                result.success(strongTick(context))
            }
    }

    private fun strongTick(context: Context): Boolean {
        // Someone who turned touch vibration off gets none here either.
        val enabled = Settings.System.getInt(
            context.contentResolver, Settings.System.HAPTIC_FEEDBACK_ENABLED, 1,
        ) != 0
        if (!enabled) return true
        val vibrator = if (Build.VERSION.SDK_INT >= 31) {
            context.getSystemService(VibratorManager::class.java)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
        if (vibrator == null || !vibrator.hasVibrator()) return false
        if (Build.VERSION.SDK_INT >= 26 && vibrator.hasAmplitudeControl()) {
            vibrator.vibrate(VibrationEffect.createOneShot(PULSE_MS, STRENGTH))
        } else if (Build.VERSION.SDK_INT >= 26) {
            vibrator.vibrate(
                VibrationEffect.createOneShot(DEFAULT_STRENGTH_PULSE_MS, VibrationEffect.DEFAULT_AMPLITUDE),
            )
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(DEFAULT_STRENGTH_PULSE_MS)
        }
        return true
    }
}
