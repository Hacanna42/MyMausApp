package com.histalabs.mymausbot

import android.app.KeyguardManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.SizeF
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import org.json.JSONException
import org.json.JSONObject

internal val widgetChatTextSizes = 11..22
internal val widgetChatMessageLimits = setOf(2, 4, 6)

// Retain the three base components so the launcher can update existing instances.
private enum class WidgetKind(
    val key: String,
    val defaultHeight: Int,
    val receiver: Class<out HomeStatusWidget>,
) {
    ROSTER("roster", 216, HomeStatusWidget::class.java),
    CHAT("messages", 216, HomeMessagesWidget::class.java),
    REQUEST("request", 120, HomeRequestWidget::class.java),
    BOT("bot", 160, HomeBotWidget::class.java);

    fun component(context: Context) = ComponentName(context, receiver)
}

class HomeMessagesWidget : HomeStatusWidget()
class HomeRequestWidget : HomeStatusWidget()

/** A widget a bot made. The app draws it; the launcher keeps the last picture. */
class HomeBotWidget : HomeStatusWidget()

open class HomeStatusWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        ids.forEach { draw(context, manager, it) }
        bridge?.invokeMethod("subscriptionsChanged", null)
    }

    override fun onAppWidgetOptionsChanged(context: Context, manager: AppWidgetManager, id: Int, options: Bundle) {
        draw(context, manager, id, options)
        // The app draws the picture for the size the launcher gives it.
        if (kind(manager, id) == WidgetKind.BOT) bridge?.invokeMethod("subscriptionsChanged", null)
    }

    override fun onDeleted(context: Context, ids: IntArray) {
        val editor = prefs(context).edit()
        ids.forEach { id ->
            editor.remove("config/$id").remove("bot/$id")
            pictureFile(context, id).delete()
            drafts.remove(id)
        }
        editor.apply()
        bridge?.invokeMethod("subscriptionsChanged", null)
    }

    override fun onRestored(context: Context, oldIds: IntArray, newIds: IntArray) {
        val values = prefs(context)
        val editor = values.edit()
        for ((old, new) in oldIds.zip(newIds)) {
            if (old == new) continue
            editor.remove("config/$old")
            editor.putString("config/$new", values.getString("config/$old", null))
        }
        editor.apply()
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == REQUEST_ACTION && this is HomeRequestWidget) {
            handleRequest(context, intent)
            return
        }
        if (intent.action != PINNED) {
            super.onReceive(context, intent)
            return
        }
        val manager = AppWidgetManager.getInstance(context)
        val id = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        val variant = kind(manager, id) ?: return
        if (variant.receiver != javaClass) return
        val config = parse(intent.getStringExtra("configuration")) ?: return
        prefs(context).edit().putString("config/$id", config.toString()).apply()
        draw(context, manager, id)
        bridge?.invokeMethod("subscriptionsChanged", null)
    }

    private fun handleRequest(context: Context, intent: Intent) {
        if (context.getSystemService(KeyguardManager::class.java).isDeviceLocked) return
        val manager = AppWidgetManager.getInstance(context)
        val id = intent.getIntExtra(WIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
        if (kind(manager, id) != WidgetKind.REQUEST) return
        val snapshot = parse(prefs(context).getString("snapshot", null)) ?: return
        val draft = draftFor(id, snapshot) ?: return
        val request = draft.request
        if (intent.getStringExtra("requestKey") != request.key || draft.pending ||
            request.key in sendingRequests
        ) return

        val question = intent.getIntExtra("question", -1)
        val value = intent.getIntExtra("value", -1)
        if (question !in 0 until request.questions.length()) return
        draft.failed = false
        val send = when (intent.getStringExtra("operation")) {
            "page" -> {
                if (value !in 0 until request.choices(question).length()) return
                draft.question = question
                draft.offset = value
                false
            }
            "choose" -> {
                if (draft.question != question || value !in 0 until request.choices(question).length()) return
                val picks = draft.picks[question]
                if (!request.multiple(question)) picks.clear()
                if (!picks.add(value)) picks.remove(value)
                draft.direct
            }
            "send" -> draft.ready
            else -> return
        }
        if (!send || !draft.ready) {
            draw(context, manager, id)
            return
        }

        val channel = bridge
        if (channel == null) {
            draft.failed = true
            draw(context, manager, id)
            return
        }
        val receiver = goAsync()
        val handler = Handler(Looper.getMainLooper())
        draft.pending = true
        sendingRequests.add(request.key)
        draw(context, manager, id)
        var completed = false
        fun complete(outcome: Any?) {
            if (completed) return
            completed = true
            sendingRequests.remove(request.key)
            if (outcome != "sent" && outcome != "closed") {
                draft.pending = false
                draft.failed = true
            }
            try {
                draw(context, manager, id)
            } finally {
                receiver.finish()
            }
        }
        val deadline = Runnable { complete(null) }
        handler.postDelayed(deadline, 9_000)
        channel.invokeMethod("answerRequest", mapOf(
            "origin" to request.target.optString("origin"),
            "thread" to request.target.optString("thread"),
            "messageId" to request.target.optString("messageId"),
            "input" to request.raw,
            "picks" to draft.answers,
        ), object : MethodChannel.Result {
            override fun success(result: Any?) {
                handler.removeCallbacks(deadline)
                complete(result)
            }
            override fun error(code: String, message: String?, details: Any?) = success(null)
            override fun notImplemented() = success(null)
        })
    }

    companion object {
        private const val PREFS = "home_widget_status"
        private const val PINNED = "com.histalabs.mymausbot.HOME_WIDGET_PINNED"
        const val CONFIGURE = "com.histalabs.mymausbot.CONFIGURE_HOME_WIDGET"
        const val OPEN_HOME = "com.histalabs.mymausbot.OPEN_WIDGET_HOME"
        const val OPEN_UPDATES = "com.histalabs.mymausbot.OPEN_WIDGET_UPDATES"
        const val WIDGET_ID = "homeWidgetId"
        const val REQUEST_ACTION = "com.histalabs.mymausbot.HOME_WIDGET_REQUEST_ACTION"
        private val drafts = mutableMapOf<Int, HomeWidgetRequestDraft>()
        private val sendingRequests = mutableSetOf<String>()

        private fun draftFor(id: Int, snapshot: JSONObject): HomeWidgetRequestDraft? {
            val request = HomeWidgetRequest.read(snapshot)
            if (request == null) {
                drafts.remove(id)
                return null
            }
            return drafts[id]?.takeIf { it.request.key == request.key }
                ?: HomeWidgetRequestDraft(request).also { drafts[id] = it }
        }

        private var bridge: MethodChannel? = null

        private fun pictureFile(context: Context, id: Int) = File(context.filesDir, "bot-widget-$id.png")

        internal fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

        private fun kind(manager: AppWidgetManager, id: Int): WidgetKind? {
            val provider = manager.getAppWidgetInfo(id)?.provider ?: return null
            return WidgetKind.entries.firstOrNull { it.receiver.name == provider.className }
        }

        fun installed(context: Context, id: Int) =
            kind(AppWidgetManager.getInstance(context), id) != null

        fun refresh(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            for (variant in WidgetKind.entries) {
                manager.getAppWidgetIds(variant.component(context)).forEach { draw(context, manager, it) }
            }
        }

        fun connectionClosed(context: Context) {
            bridge = null
            val values = prefs(context)
            val previous = parse(values.getString("snapshot", null)) ?: return
            if (previous.optString("state") != "online") return
            val offline = JSONObject().put("state", "offline")
            previous.optJSONObject("palette")?.let { offline.put("palette", it) }
            previous.optString("language").takeIf(String::isNotEmpty)?.let { offline.put("language", it) }
            values.edit().putString("snapshot", offline.toString()).apply()
            refresh(context)
        }

        fun register(engine: FlutterEngine, context: Context) {
            val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "mymaus/homeWidget")
            bridge = channel
            channel.setMethodCallHandler { call, result ->
                val values = prefs(context)
                val manager = AppWidgetManager.getInstance(context)
                val id = call.argument<Int>("id") ?: AppWidgetManager.INVALID_APPWIDGET_ID
                when (call.method) {
                    "publish" -> {
                        values.edit().putString("snapshot", call.argument<String>("snapshot")).apply()
                        refresh(context)
                        result.success(null)
                    }
                    "subscriptions", "installed" -> {
                        val editing = call.method == "installed"
                        result.success(WidgetKind.entries.flatMap { kind ->
                            if (editing && kind == WidgetKind.REQUEST) emptyList()
                            else manager.getAppWidgetIds(kind.component(context)).map { widget ->
                                configuration(kind, parse(values.getString("config/$widget", null))) + when {
                                    kind == WidgetKind.BOT -> mapOf("id" to widget) + size(manager, widget)
                                    editing -> mapOf("id" to widget)
                                    else -> emptyMap()
                                }
                            }
                        })
                    }
                    "botWidget" -> {
                        if (kind(manager, id) == WidgetKind.BOT) {
                            val picture = call.argument<ByteArray>("picture")
                            val face = JSONObject()
                            if (picture == null) {
                                pictureFile(context, id).delete()
                                face.put("gone", true)
                            } else {
                                pictureFile(context, id).writeBytes(picture)
                                face.put("title", call.argument<String>("title"))
                                    .put("target", JSONObject(call.argument<Map<String, Any?>>("target").orEmpty()))
                            }
                            values.edit().putString("bot/$id", face.toString()).apply()
                            draw(context, manager, id)
                        }
                        result.success(null)
                    }
                    "pin" -> {
                        val kind = WidgetKind.entries.firstOrNull {
                            it.key == call.argument<String>("kind")
                        }
                        val config = validatedConfiguration(kind, call.arguments as? Map<*, *>)
                        if (kind == null || config == null) {
                            result.error("invalid", "Invalid home widget configuration", null)
                        } else {
                            result.success(pin(context, manager, kind, config))
                        }
                    }
                    "configuration", "configure" -> {
                        val kind = kind(manager, id)
                        if (kind == null) {
                            result.error("missing", "Widget is not on the launcher", null)
                            return@setMethodCallHandler
                        }
                        if (call.method == "configuration") {
                            result.success(configuration(kind, parse(values.getString("config/$id", null))))
                            return@setMethodCallHandler
                        }
                        val config = validatedConfiguration(kind, call.arguments as? Map<*, *>)
                        if (kind == WidgetKind.REQUEST || config == null) {
                            result.error("invalid", "Invalid home widget configuration", null)
                            return@setMethodCallHandler
                        }
                        values.edit().putString("config/$id", config.toString()).remove("bot/$id").apply()
                        draw(context, manager, id)
                        channel.invokeMethod("subscriptionsChanged", null)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        private fun size(manager: AppWidgetManager, id: Int): Map<String, Int> {
            val options = manager.getAppWidgetOptions(id)
            val width = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH)
            val height = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT)
            return mapOf(
                "width" to if (width > 0) width else 320,
                "height" to if (height > 0) height else WidgetKind.BOT.defaultHeight,
            )
        }

        private fun configuration(kind: WidgetKind, config: JSONObject?) = buildMap {
            put("kind", kind.key)
            if (kind == WidgetKind.BOT) {
                for (key in listOf("origin", "bot", "widget", "title")) {
                    config?.optString(key)?.takeIf(String::isNotEmpty)?.let { put(key, it) }
                }
            }
            if (kind == WidgetKind.ROSTER) put("columns", if (config?.optInt("columns") == 3) 3 else 2)
            if (kind == WidgetKind.CHAT) {
                config?.optString("origin")?.takeIf(String::isNotEmpty)?.let { put("origin", it) }
                config?.optString("bot")?.takeIf(String::isNotEmpty)?.let { put("bot", it) }
                config?.optInt("chatTextSize")?.takeIf { it in widgetChatTextSizes }?.let { put("chatTextSize", it) }
                config?.optInt("chatMessageLimit")?.takeIf { it in widgetChatMessageLimits }?.let { put("chatMessageLimit", it) }
            }
        }

        private fun validatedConfiguration(kind: WidgetKind?, input: Map<*, *>?): JSONObject? {
            if (kind == null || input == null) return null
            return when (kind) {
                WidgetKind.ROSTER -> {
                    val columns = input["columns"]
                    if (columns != 2 && columns != 3) null
                    else JSONObject().put("columns", columns)
                }
                WidgetKind.CHAT -> {
                    val origin = (input["origin"] as? String)?.takeIf(String::isNotBlank) ?: return null
                    val bot = (input["bot"] as? String)?.takeIf(String::isNotBlank) ?: return null
                    val textSize = input["chatTextSize"]
                    val messageLimit = input["chatMessageLimit"]
                    if (textSize != null && (textSize !is Int || textSize !in widgetChatTextSizes)) return null
                    if (messageLimit != null && (messageLimit !is Int || messageLimit !in widgetChatMessageLimits)) return null
                    JSONObject().put("origin", origin).put("bot", bot)
                        .put("chatTextSize", textSize).put("chatMessageLimit", messageLimit)
                }
                WidgetKind.REQUEST -> JSONObject()
                WidgetKind.BOT -> {
                    val origin = (input["origin"] as? String)?.takeIf(String::isNotBlank) ?: return null
                    val widget = (input["widget"] as? String)?.takeIf(String::isNotBlank) ?: return null
                    JSONObject().put("origin", origin).put("widget", widget)
                        .put("bot", input["bot"] as? String).put("title", input["title"] as? String)
                }
            }
        }

        private fun pin(context: Context, manager: AppWidgetManager, variant: WidgetKind, config: JSONObject): Boolean {
            if (Build.VERSION.SDK_INT < 26 || !manager.isRequestPinAppWidgetSupported) return false
            val component = variant.component(context)
            val callback = Intent(PINNED).apply {
                this.component = component
                data = Uri.parse("mymaus-notice://home-widget/pinned/${UUID.randomUUID()}")
                putExtra("configuration", config.toString())
            }
            // The explicit receiver is private. Android fills in the new app widget id.
            val flags = PendingIntent.FLAG_ONE_SHOT or
                (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val success = PendingIntent.getBroadcast(context, 0, callback, flags)
            return try {
                manager.requestPinAppWidget(component, null, success)
            } catch (_: IllegalStateException) {
                false
            }
        }

        internal fun parse(raw: String?): JSONObject? = try {
            raw?.let(::JSONObject)
        } catch (_: JSONException) {
            null
        }

        private fun draw(
            context: Context,
            manager: AppWidgetManager,
            id: Int,
            options: Bundle = manager.getAppWidgetOptions(id),
        ) {
            val kind = kind(manager, id) ?: return
            val values = prefs(context)
            val snapshot = parse(values.getString("snapshot", null)) ?: JSONObject()
            val config = parse(values.getString("config/$id", null)) ?: JSONObject()
            val draft = if (kind == WidgetKind.REQUEST) draftFor(id, snapshot) else null
            val renderer = HomeWidgetViews(context, id, snapshot, config, draft)
            if (kind == WidgetKind.BOT) {
                val file = pictureFile(context, id)
                val picture = if (file.exists()) BitmapFactory.decodeFile(file.path) else null
                manager.updateAppWidget(id, renderer.bot(parse(values.getString("bot/$id", null)), picture))
                return
            }
            fun render(width: Int, height: Int) = renderer.render(
                kind.key, width.takeIf { it > 0 } ?: 280,
                height.takeIf { it > 0 } ?: kind.defaultHeight,
            )
            fun publish(views: android.widget.RemoteViews) {
                manager.updateAppWidget(id, views)
                // Newer Android converts the adapter during the update. A second
                // refresh can read the old widget and restore its column count.
                if (Build.VERSION.SDK_INT < 35 && kind == WidgetKind.ROSTER &&
                    snapshot.optString("state") == "online" &&
                    (snapshot.optJSONArray("roster")?.length() ?: 0) > 0
                ) {
                    @Suppress("DEPRECATION")
                    manager.notifyAppWidgetViewDataChanged(id, R.id.widget_roster)
                }
            }
            val portrait = render(
                options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH),
                options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT),
            )
            if (Build.VERSION.SDK_INT >= 31) {
                @Suppress("DEPRECATION")
                val sizes = options.getParcelableArrayList<SizeF>(AppWidgetManager.OPTION_APPWIDGET_SIZES)
                if (!sizes.isNullOrEmpty()) {
                    val views = sizes.take(16).associateWith { render(it.width.toInt(), it.height.toInt()) }
                    publish(android.widget.RemoteViews(views))
                    return
                }
            }
            val landscape = render(
                options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH),
                options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT),
            )
            publish(android.widget.RemoteViews(landscape, portrait))
        }
    }
}
