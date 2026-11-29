package com.histalabs.mymausbot

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.IBinder

/** Allows the already running Flutter engine to keep its authenticated stream in the background. */
class ConnectionService : Service() {
    companion object {
        var running = false
            private set
        private const val CHANNEL = "mymaus.connection"
        private const val NOTICE = 932
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val manager = getSystemService(NotificationManager::class.java)
        val launch = Intent(this, MainActivity::class.java)
            .setAction(Intent.ACTION_MAIN)
            .addCategory(Intent.CATEGORY_LAUNCHER)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val tap = PendingIntent.getActivity(this, NOTICE, launch, PendingIntent.FLAG_IMMUTABLE)
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, getString(R.string.channel_connection), NotificationManager.IMPORTANCE_LOW)
            )
            Notification.Builder(this, CHANNEL)
        } else {
            Notification.Builder(this)
        }
        startForeground(NOTICE, builder
            .setSmallIcon(R.drawable.mymaus_status_icon)
            .setColor(MainActivity.BRAND_COLOR)
            .setContentTitle(getString(R.string.connection_title))
            .setContentText(getString(R.string.connection_text))
            .setContentIntent(tap)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOngoing(true)
            .build())
        running = true
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        MainActivity.releaseDetachedEngine(applicationContext)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
