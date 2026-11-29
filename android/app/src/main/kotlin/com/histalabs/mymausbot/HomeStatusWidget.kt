package com.histalabs.mymausbot

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.text.format.DateFormat
import android.widget.RemoteViews
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Date
import org.json.JSONObject

class HomeStatusWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        ids.forEach { manager.updateAppWidget(it, views(context, it)) }
    }

    override fun onDeleted(context: Context, ids: IntArray) {
        val editor = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
        ids.forEach { editor.remove("target/$it") }
        editor.apply()
    }

    companion object {
        private const val PREFS = "home_widget_status"
        const val CONFIGURE = "com.histalabs.mymausbot.CONFIGURE_HOME_WIDGET"
        const val OPEN_HOME = "com.histalabs.mymausbot.OPEN_WIDGET_HOME"
        const val WIDGET_ID = "homeWidgetId"

        fun installed(context: Context, id: Int): Boolean =
            AppWidgetManager.getInstance(context).getAppWidgetInfo(id)?.provider ==
                ComponentName(context, HomeStatusWidget::class.java)

        /// Draws every widget on the launcher again from the saved status.
        fun refresh(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            manager.getAppWidgetIds(ComponentName(context, HomeStatusWidget::class.java))
                .forEach { manager.updateAppWidget(it, views(context, it)) }
        }

        fun register(engine: FlutterEngine, context: Context) {
            MethodChannel(engine.dartExecutor.binaryMessenger, "mymaus/homeWidget")
                .setMethodCallHandler { call, result ->
                    val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                    val manager = AppWidgetManager.getInstance(context)
                    when (call.method) {
                        "publish" -> {
                            prefs.edit()
                                .putString("state", call.argument<String>("state"))
                                .putInt("working", call.argument<Int>("working") ?: 0)
                                .putInt("waiting", call.argument<Int>("waiting") ?: 0)
                                .putLong("at", System.currentTimeMillis())
                                .apply()
                            refresh(context)
                            result.success(null)
                        }
                        "target", "setTarget" -> {
                            val id = call.argument<Int>("id") ?: AppWidgetManager.INVALID_APPWIDGET_ID
                            if (!installed(context, id)) {
                                result.error("missing", "Widget is not on the launcher", null)
                                return@setMethodCallHandler
                            }
                            if (call.method == "target") {
                                result.success(readTarget(context, id))
                            } else {
                                val target = call.argument<Map<String, String>>("target")
                                prefs.edit().putString("target/$id", target?.let { JSONObject(it).toString() }).apply()
                                manager.updateAppWidget(id, views(context, id))
                                result.success(null)
                            }
                        }
                        else -> result.notImplemented()
                    }
                }
        }

        private fun readTarget(context: Context, id: Int): Map<String, String>? {
            val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("target/$id", null)
                ?: return null
            return try {
                val target = JSONObject(raw)
                (MainActivity.targetFields + "title").mapNotNull { key ->
                    target.optString(key).takeIf { it.isNotEmpty() }?.let { key to it }
                }.toMap()
            } catch (_: org.json.JSONException) {
                null
            }
        }

        private fun views(context: Context, id: Int): RemoteViews {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val state = prefs.getString("state", null)
            val working = prefs.getInt("working", 0)
            val waiting = prefs.getInt("waiting", 0)
            val at = prefs.getLong("at", 0)
            val target = readTarget(context, id)
            val summary = target?.get("title") ?: when (state) {
                "unpaired" -> context.getString(R.string.home_widget_pair)
                "offline" -> context.getString(R.string.home_widget_offline)
                "online" -> when {
                    working == 0 && waiting == 0 -> context.getString(R.string.home_widget_quiet)
                    else -> context.getString(R.string.home_widget_counts, working, waiting)
                }
                else -> context.getString(R.string.home_widget_preview)
            }
            val detail = if (target != null) {
                context.getString(R.string.home_widget_open_chat)
            } else if (state == "online" && at > 0) {
                val updated = Date(at)
                val day = DateFormat.format("M/d", updated)
                val time = DateFormat.getTimeFormat(context).format(updated)
                context.getString(R.string.home_widget_updated, "$day $time")
            } else {
                context.getString(R.string.home_widget_open)
            }
            val launch = Intent(context, MainActivity::class.java).apply {
                action = if (target != null) MainActivity.OPEN_CHAT else OPEN_HOME
                data = Uri.parse("mymaus-notice://home-widget/open/$id")
                if (target != null) {
                    MainActivity.targetFields.forEach { key -> target[key]?.let { putExtra(key, it) } }
                    putExtra("widgetOpen", "1")
                }
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            val configure = Intent(context, MainActivity::class.java).apply {
                action = CONFIGURE
                data = Uri.parse("mymaus-notice://home-widget/configure/$id")
                putExtra(WIDGET_ID, id)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            val tap = PendingIntent.getActivity(context, 0, launch, flags)
            val settings = PendingIntent.getActivity(context, 0, configure, flags)
            return RemoteViews(context.packageName, R.layout.home_status_widget).apply {
                setTextViewText(R.id.home_status_summary, summary)
                setTextViewText(R.id.home_status_detail, detail)
                setOnClickPendingIntent(R.id.home_status_widget, tap)
                setOnClickPendingIntent(R.id.home_status_settings, settings)
            }
        }
    }
}
