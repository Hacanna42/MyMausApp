package com.histalabs.mymausbot

import android.app.Activity
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/// Installs MyMausApp's own updates. Dart downloads and checks the APK; this
/// side writes it into an Android install session (quietly where Android 12+
/// allows) and reports back how it went.
///
/// A quiet install waits on an alarm rather than a Dart timer, so it still
/// runs when Android has frozen or closed the app in the background.
internal object AppUpdates {
    const val INSTALL = "com.histalabs.mymausbot.UPDATE_INSTALL"
    const val STATUS = "com.histalabs.mymausbot.UPDATE_STATUS"
    private const val NOTICE_CHANNEL = "mymaus.updates"
    private const val UPDATED = 933
    private const val CONFIRM = 934
    private const val PREFS = "mymaus.updates"
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null

    /// The activity the person is looking at; nothing installs quietly then.
    private var front: Activity? = null

    fun register(engine: FlutterEngine, context: Context) {
        settle(context)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "mymaus/updates").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "info" -> result.success(mapOf(
                        "version" to versionName(context),
                        "abis" to Build.SUPPORTED_ABIS.toList(),
                    ))
                    "install" -> {
                        val path = call.argument<String>("path")
                        if (path == null || !File(path).isFile) {
                            result.error("bad_args", null, null)
                            return@setMethodCallHandler
                        }
                        cancelLater(context)
                        val version = call.argument<String>("version")
                        val quiet = call.argument<Boolean>("quiet") == true
                        worker.execute {
                            try {
                                commit(context, File(path), version, quiet)
                                main.post { result.success(null) }
                            } catch (_: Exception) {
                                main.post { result.error("uninstallable", null, null) }
                            }
                        }
                    }
                    "installLater" -> {
                        val path = call.argument<String>("path")
                        if (path != null && front == null) installLater(context, path,
                            call.argument<String>("version"), call.argument<Number>("delay")?.toLong() ?: 60_000L)
                        result.success(null)
                    }
                    "cancelLater" -> {
                        cancelLater(context)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    fun resumed(activity: Activity) {
        front = activity
        cancelLater(activity.applicationContext)
        activity.getSystemService(NotificationManager::class.java).cancel(UPDATED)
    }

    fun paused(activity: Activity) {
        if (front === activity) front = null
    }

    /// The alarm went off: install, unless the person came back meanwhile.
    fun installNow(context: Context, intent: Intent, done: () -> Unit) {
        val path = intent.getStringExtra("path")
        if (front != null || path == null || !File(path).isFile) return done()
        tell("installing")
        worker.execute {
            try {
                commit(context, File(path), intent.getStringExtra("version"), quiet = true)
            } catch (_: Exception) {
                main.post { tell("failed") }
            } finally {
                done()
            }
        }
    }

    /// Android's answer for a committed session.
    fun status(context: Context, intent: Intent) {
        val version = intent.getStringExtra("version")
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                @Suppress("DEPRECATION")
                val confirm = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                if (confirm == null) {
                    forget(context)
                    return tell("failed")
                }
                val activity = front
                if (activity != null) {
                    try {
                        activity.startActivity(confirm)
                        return tell("asking")
                    } catch (_: RuntimeException) {
                        // Offered from the notification instead.
                    }
                }
                notify(context, CONFIRM, context.getString(R.string.update_confirm_title),
                    context.getString(R.string.update_confirm_text, version ?: ""),
                    PendingIntent.getActivity(context, CONFIRM, confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
                tell("waiting")
            }
            PackageInstaller.STATUS_SUCCESS -> tell("installed")
            PackageInstaller.STATUS_FAILURE_ABORTED -> {
                forget(context)
                tell("declined")
            }
            else -> {
                forget(context)
                tell("failed")
            }
        }
    }

    /// The app came back as a new version; if this updater put it there,
    /// say so, since the old one closed on the way. Android skips this
    /// broadcast now and then, so [settle] also tidies up when the app opens.
    fun replaced(context: Context) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val expected = prefs.getString("version", null) ?: return
        prefs.edit().remove("version").apply()
        val now = versionName(context) ?: return
        context.getSystemService(NotificationManager::class.java).cancel(CONFIRM)
        if (plain(now) != plain(expected)) return
        val open = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        notify(context, UPDATED, context.getString(R.string.update_done_title),
            context.getString(R.string.update_done_text, now),
            PendingIntent.getActivity(context, UPDATED, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
    }

    /// The app runs the version this updater installed: nothing is pending.
    private fun settle(context: Context) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val expected = prefs.getString("version", null) ?: return
        val now = versionName(context) ?: return
        if (plain(now) != plain(expected)) return
        prefs.edit().remove("version").apply()
        context.getSystemService(NotificationManager::class.java).cancel(CONFIRM)
    }

    private fun plain(version: String) = version.removePrefix("v").removePrefix("V").substringBefore('+')

    private fun commit(context: Context, apk: File, version: String?, quiet: Boolean) {
        val installer = context.packageManager.packageInstaller
        for (old in installer.mySessions) runCatching { installer.abandonSession(old.sessionId) }
        context.getSystemService(NotificationManager::class.java).cancel(CONFIRM)
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(context.packageName)
            setSize(apk.length())
            if (Build.VERSION.SDK_INT >= 31) setRequireUserAction(
                if (quiet) PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED
                else PackageInstaller.SessionParams.USER_ACTION_UNSPECIFIED
            )
        }
        val id = installer.createSession(params)
        try {
            installer.openSession(id).use { session ->
                session.openWrite("base.apk", 0, apk.length()).use { out ->
                    apk.inputStream().use { it.copyTo(out, 64 * 1024) }
                    session.fsync(out)
                }
                context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                    .putString("version", version).apply()
                val status = Intent(context, AppUpdateReceiver::class.java).setAction(STATUS)
                    .setPackage(context.packageName).putExtra("version", version)
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
                session.commit(PendingIntent.getBroadcast(context, id, status, flags).intentSender)
            }
        } catch (failure: Exception) {
            runCatching { installer.abandonSession(id) }
            throw failure
        }
    }

    private fun installLater(context: Context, path: String, version: String?, delay: Long) {
        val alarm = later(context, PendingIntent.FLAG_UPDATE_CURRENT) {
            putExtra("path", path).putExtra("version", version)
        } ?: return
        context.getSystemService(AlarmManager::class.java)
            .set(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + delay, alarm)
    }

    private fun cancelLater(context: Context) {
        val alarm = later(context, PendingIntent.FLAG_NO_CREATE) {} ?: return
        context.getSystemService(AlarmManager::class.java).cancel(alarm)
        alarm.cancel()
    }

    private fun later(context: Context, flags: Int, extras: Intent.() -> Unit): PendingIntent? =
        PendingIntent.getBroadcast(context, 0,
            Intent(context, AppUpdateReceiver::class.java).setAction(INSTALL).apply(extras),
            PendingIntent.FLAG_IMMUTABLE or flags)

    private fun forget(context: Context) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove("version").apply()
    }

    private fun tell(state: String) {
        channel?.invokeMethod("status", mapOf("state" to state))
    }

    private fun notify(context: Context, id: Int, title: String, text: String, open: PendingIntent) {
        val manager = context.getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            if (manager.getNotificationChannel(NOTICE_CHANNEL) == null) {
                manager.createNotificationChannel(NotificationChannel(NOTICE_CHANNEL,
                    context.getString(R.string.channel_updates), NotificationManager.IMPORTANCE_LOW))
            }
            Notification.Builder(context, NOTICE_CHANNEL)
        } else {
            Notification.Builder(context)
        }
        manager.notify(id, builder
            .setSmallIcon(R.drawable.mymaus_status_icon)
            .setColor(MainActivity.BRAND_COLOR)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_STATUS)
            .setContentIntent(open)
            .setAutoCancel(true)
            .build())
    }

    private fun versionName(context: Context): String? =
        context.packageManager.getPackageInfo(context.packageName, 0).versionName
}

/// Receives the install alarm, Android's install results and the
/// app-replaced broadcast for [AppUpdates].
class AppUpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        when (intent.action) {
            AppUpdates.INSTALL -> {
                val pending = goAsync()
                AppUpdates.installNow(app, intent) { pending.finish() }
            }
            AppUpdates.STATUS -> AppUpdates.status(app, intent)
            Intent.ACTION_MY_PACKAGE_REPLACED -> AppUpdates.replaced(app)
        }
    }
}
