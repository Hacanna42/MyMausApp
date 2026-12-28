package com.histalabs.mymausbot

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Typeface
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.util.Base64
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import androidx.core.graphics.ColorUtils
import java.util.Locale
import kotlin.math.ceil
import kotlin.math.roundToInt
import org.json.JSONObject

internal class HomeWidgetViews(
    private val context: Context,
    private val id: Int,
    private val snapshot: JSONObject,
    private val config: JSONObject,
    private val requestDraft: HomeWidgetRequestDraft? = null,
) {
    private val locale = when (snapshot.optString("language")) {
        "ko" -> Locale.KOREAN
        "en" -> Locale.ENGLISH
        else -> context.resources.configuration.locales[0]
    }
    private val localized = context.createConfigurationContext(
        Configuration().also { it.setLocale(locale) },
    )
    private val palette = snapshot.optJSONObject("palette")
    private val dark = palette?.optBoolean("dark")
        ?: (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK ==
            Configuration.UI_MODE_NIGHT_YES)
    private val surface = color("surface", R.color.widget_surface)
    private val panel = color("panel", R.color.widget_panel)
    private val composer = color("composer", R.color.widget_panel)
    private val bubble = color("bubble", R.color.widget_bubble)
    private val actionFill = color("action", R.color.widget_action)
    private val onAction = color("onAction", R.color.widget_on_action)
    private val ink = color("ink", R.color.widget_ink)
    private val muted = color("muted", R.color.widget_muted)
    private val accent = color("accent", R.color.widget_accent)
    private val warning = color("warning", R.color.widget_warning)
    private val myBubble = color("myBubble", R.color.widget_action)
    private val myBubbleInk = color("myBubbleInk", R.color.widget_on_action)
    private val state = snapshot.optString("state")
    private val rosterBase = if (dark) ColorUtils.blendARGB(composer, ink, .06f) else composer
    private val preferredRosterColumns = if (config.optInt("columns") == 3) 3 else 2
    private val materialIcons by lazy {
        runCatching { Typeface.createFromAsset(context.assets, "flutter_assets/fonts/MaterialIcons-Regular.otf") }
            .getOrNull()
    }

    fun render(kind: String, width: Int, height: Int): RemoteViews {
        val compact = width < 220
        val inset = when {
            kind == "roster" -> if (compact) 6 else 10
            height < 124 -> 7
            compact -> 9
            else -> 12
        }
        // Keep in sync with the in-app preview. The preference is the minimum.
        val columns = ((width - 2 * inset) / 108).coerceIn(preferredRosterColumns, 8)
        // Each column count needs its own layout ID so the launcher remeasures
        // the collection when crossing a width threshold in either direction.
        val card = when {
            kind != "roster" -> R.layout.home_widget_card
            columns == 2 -> R.layout.home_widget_two_column_card
            columns == 3 -> R.layout.home_widget_three_column_card
            columns == 4 -> R.layout.home_widget_four_column_card
            columns == 5 -> R.layout.home_widget_five_column_card
            columns == 6 -> R.layout.home_widget_six_column_card
            columns == 7 -> R.layout.home_widget_seven_column_card
            else -> R.layout.home_widget_eight_column_card
        }
        return layout(card).apply {
            removeAllViews(R.id.widget_body)
            removeAllViews(R.id.widget_choices)
            setViewVisibility(R.id.widget_header, View.VISIBLE)
            setViewVisibility(R.id.widget_mark, View.VISIBLE)
            setViewVisibility(R.id.widget_profile, View.GONE)
            setViewVisibility(R.id.widget_arrow, View.VISIBLE)
            setViewVisibility(R.id.widget_settings, View.GONE)
            setViewVisibility(R.id.widget_chat_header, View.GONE)
            setViewVisibility(R.id.widget_chat_thread, View.GONE)
            setViewVisibility(R.id.widget_roster, View.GONE)
            setViewVisibility(R.id.widget_body, View.VISIBLE)
            setViewVisibility(R.id.widget_choices, View.GONE)
            setViewVisibility(R.id.widget_footer, View.GONE)
            setViewPadding(android.R.id.background, dp(inset), dp(inset), dp(inset), dp(inset))
            setViewPadding(R.id.widget_body, 0, dp(if (height < 124) 3 else 6), 0, 0)
            val background = if (kind == "roster" && dark) {
                ColorUtils.blendARGB(surface, composer, .55f)
            } else surface
            tint(android.R.id.background, background)
            setTextColor(R.id.widget_title, ink)
            setInt(R.id.widget_arrow, "setColorFilter", muted)
            setInt(R.id.widget_settings, "setColorFilter", muted)
            when (kind) {
                "roster" -> roster(this, width, height, inset, columns)
                "messages" -> chat(this, width, height, inset)
                "request" -> request(this, width, height)
            }
        }
    }

    private fun roster(views: RemoteViews, width: Int, height: Int, inset: Int, columns: Int) {
        views.setViewVisibility(R.id.widget_header, View.GONE)
        val tap = open("roster")
        views.setOnClickPendingIntent(android.R.id.background, tap)
        val status = statusText()
        val agents = snapshot.optJSONArray("roster")
        if (status != null || agents == null || agents.length() == 0) {
            val message = status ?: text(
                if (agents == null) R.string.home_widget_loading else R.string.home_widget_no_agents,
            )
            empty(views, message)
            if (state == "offline" || state == "unpaired") {
                footer(views, R.string.home_widget_check_link, tap, primary = false)
            }
            return
        }
        val area = (height - inset * 2).coerceAtLeast(49)
        val cellWidth = (width - 2 * inset) / columns
        val textAllowance = rosterTextAllowance()
        // Older Android versions keep the avatar at its XML size.
        val minimumRowHeight = if (Build.VERSION.SDK_INT >= 31) 54 else 84
        val targetRowHeight = when {
            preferredRosterColumns == 2 -> 88
            width < 220 -> 60
            else -> 76
        }.coerceAtLeast(minimumRowHeight)
        val minTwoRows = if (area >= 2 * (minimumRowHeight + textAllowance)) 2 else 1
        val rows = (area / (targetRowHeight + textAllowance)).coerceAtLeast(minTwoRows)
        val rowHeight = (area / rows).coerceIn(49, 160)
        views.setViewVisibility(R.id.widget_body, View.GONE)
        views.setViewVisibility(R.id.widget_roster, View.VISIBLE)
        views.setInt(R.id.widget_roster, "setNumColumns", columns)
        @Suppress("DEPRECATION")
        views.setRemoteAdapter(R.id.widget_roster, Intent(context, HomeRosterRows::class.java).apply {
            data = Uri.parse("mymaus-notice://home-widget/roster/$id/$columns/$rowHeight/$cellWidth")
            putExtra("rowHeight", rowHeight)
            putExtra("cellWidth", cellWidth)
        })
        views.setPendingIntentTemplate(R.id.widget_roster, activity(
            MainActivity.OPEN_CHAT, "agent",
            flags = PendingIntent.FLAG_MUTABLE,
        ))
    }

    fun rosterCell(position: Int, height: Int, width: Int): RemoteViews? =
        snapshot.optJSONArray("roster")?.optJSONObject(position)?.let { rosterCell(it, height, width) }

    private fun rosterTextAllowance(): Int {
        val metrics = context.resources.displayMetrics
        val extra = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 26f, metrics) / metrics.density - 26f
        return ceil(extra.coerceAtLeast(0f)).toInt()
    }

    private fun rosterCell(agent: JSONObject, height: Int, width: Int) =
        layout(R.layout.home_widget_roster_cell).apply {
            val narrow = width < 68
            val small = width < 92 || height < 82
            val dense = height < 72
            val gap = if (width < 92 || dense) 2 else 3
            val waiting = agent.optString("status") == "waiting"
            val (status, statusColor) = when (agent.optString("status")) {
                "waiting" -> (if (narrow) R.string.home_widget_waiting_short else R.string.home_widget_waiting) to warning
                "working" -> R.string.home_widget_working to accent
                "unread" -> R.string.home_widget_unread to accent
                else -> R.string.home_widget_ready to muted
            }
            val accent = agent.optLong("tint", muted.toLong()).toInt() or 0xff000000.toInt()
            setViewPadding(R.id.widget_agent_cell, dp(gap), dp(gap), dp(gap), dp(gap))
            tint(R.id.widget_agent_tile, rosterBase)
            setInt(R.id.widget_agent_background, "setColorFilter", accent)
            setInt(R.id.widget_agent_background, "setImageAlpha", if (dark) 71 else 64)
            if (dense) {
                setViewPadding(R.id.widget_agent_content, dp(2), dp(1), dp(2), dp(1))
                if (Build.VERSION.SDK_INT >= 31) {
                    setViewLayoutMargin(R.id.widget_agent_name, RemoteViews.MARGIN_TOP, 1f, TypedValue.COMPLEX_UNIT_DIP)
                    setViewLayoutMargin(R.id.widget_agent_status, RemoteViews.MARGIN_TOP, 1f, TypedValue.COMPLEX_UNIT_DIP)
                }
            }
            setInt(R.id.widget_agent_content, "setMinimumHeight", dp(height - gap * 2))
            val labelSpace = when {
                dense && narrow -> 38
                dense -> 42
                small -> 46
                else -> 52
            } + rosterTextAllowance()
            val avatarSize = minOf(width - gap * 2 - 6, height - labelSpace, if (small) 48 else 58)
                .coerceAtLeast(16)
            avatar(this, agent, size = avatarSize)
            setTextViewText(R.id.widget_agent_name, agent.optString("name"))
            setTextColor(R.id.widget_agent_name, ink)
            val nameSize = if (dense && narrow) 10f else if (width < 92) 11f else 13f
            setTextViewTextSize(R.id.widget_agent_name, TypedValue.COMPLEX_UNIT_SP, nameSize)
            setTextViewText(R.id.widget_agent_status, text(status))
            setTextColor(R.id.widget_agent_status, statusColor)
            setTextViewTextSize(R.id.widget_agent_status, TypedValue.COMPLEX_UNIT_SP, if (narrow) 9f else 11f)
            if (waiting && narrow) {
                setContentDescription(R.id.widget_agent_status, text(R.string.home_widget_waiting))
            }
            agent.optJSONObject("target")?.let { target ->
                setOnClickFillInIntent(R.id.widget_agent_cell, Intent().apply { putTarget(target) })
            }
        }

    /** The picture the app drew of a bot's widget, or what to do while there is none. */
    fun bot(face: JSONObject?, picture: Bitmap?) = layout(R.layout.home_widget_picture).apply {
        tint(android.R.id.background, surface)
        val shown = picture?.takeIf { state != "unpaired" }
        setViewVisibility(R.id.widget_picture, if (shown == null) View.GONE else View.VISIBLE)
        setViewVisibility(R.id.widget_title, if (shown == null) View.VISIBLE else View.GONE)
        if (shown != null) {
            setImageViewBitmap(R.id.widget_picture, shown)
            setContentDescription(R.id.widget_picture, face?.optString("title"))
            setOnClickPendingIntent(android.R.id.background, open("bot", face?.optJSONObject("target")))
        } else {
            val chosen = config.optString("widget").isNotEmpty()
            setTextColor(R.id.widget_title, muted)
            setTextViewText(
                R.id.widget_title,
                when {
                    face?.optBoolean("gone") == true -> text(R.string.home_widget_bot_gone)
                    !chosen -> text(R.string.home_widget_choose_bot_widget)
                    else -> statusText() ?: text(R.string.home_widget_loading)
                },
            )
            setOnClickPendingIntent(
                android.R.id.background,
                if (state == "unpaired" || chosen && face == null) open("bot") else settings(),
            )
        }
    }

    private fun chat(views: RemoteViews, width: Int, height: Int, inset: Int) {
        val bot = config.optString("bot")
        val matches = config.optString("origin").isNotEmpty() &&
            config.optString("origin") == snapshot.optString("origin")
        val data = if (matches) snapshot.optJSONObject("chats")?.optJSONObject(bot) else null
        val status = statusText()
        val needsAgent = bot.isEmpty() || !matches || data?.optBoolean("unavailable") == true
        val target = data?.optJSONObject("target")
        val name = data?.optString("name")?.takeIf(String::isNotEmpty)
        val tap = if (status == null && needsAgent) settings() else open("chat", target)
        views.setOnClickPendingIntent(android.R.id.background, tap)
        views.setOnClickPendingIntent(R.id.widget_settings, settings())
        views.setViewVisibility(R.id.widget_settings, if (status == null && needsAgent) View.VISIBLE else View.GONE)
        views.setViewVisibility(R.id.widget_arrow, if (status == null && needsAgent) View.GONE else View.VISIBLE)
        views.setTextViewText(R.id.widget_title, name ?: text(R.string.home_widget_messages_title))

        val threadTitle = data?.optString("title")?.takeIf(String::isNotEmpty)
        val tall = width >= 220 && height >= 192 && name != null
        if (tall && data != null) {
            views.setViewVisibility(R.id.widget_header, View.GONE)
            views.setViewVisibility(R.id.widget_chat_header, View.VISIBLE)
            avatar(views, data, R.id.widget_chat_profile, R.id.widget_chat_initial, R.id.widget_chat_avatar)
            views.setTextViewText(R.id.widget_chat_name, name)
            views.setTextColor(R.id.widget_chat_name, ink)
            views.tint(R.id.widget_chat_name, panel)
            views.setInt(R.id.widget_chat_arrow, "setColorFilter", muted)
            if (threadTitle != null) {
                views.setViewVisibility(R.id.widget_chat_thread, View.VISIBLE)
                views.setTextViewText(R.id.widget_chat_thread, threadTitle)
                views.setTextColor(R.id.widget_chat_thread, muted)
            }
        } else if (name != null && data != null) {
            headerAvatar(views, data)
        }

        val footerLabel = when {
            status != null && state != "" -> R.string.home_widget_check_link
            target != null && height >= 127 -> R.string.home_widget_open_chat
            else -> null
        }
        val messages = data?.optJSONArray("messages")
        if (messages == null || messages.length() == 0) {
            val fallback = status ?: text(when {
                needsAgent -> R.string.home_widget_choose_agent
                data == null || data.optBoolean("loading") -> R.string.home_widget_loading
                else -> R.string.home_widget_no_replies
            })
            empty(views, fallback)
        } else {
            val compact = width < 220
            val textSize = config.optInt("chatTextSize").takeIf { it in widgetChatTextSizes }
                ?: if (compact) 14 else 17
            val limit = config.optInt("chatMessageLimit").takeIf { it in widgetChatMessageLimits } ?: 6
            val layoutCapacity = when {
                !tall -> 2
                height < 310 -> 4
                else -> 6
            }
            // A weighted row still needs enough room for one line and its padding.
            // Keep the newest messages when a larger font or a shorter widget fits fewer rows.
            fun lineHeight(size: Int): Float {
                val metrics = context.resources.displayMetrics
                val pixels = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, size.toFloat(), metrics)
                return pixels / metrics.density * 1.22f
            }
            val headerHeight = if (tall) {
                40 + lineHeight(13) + if (threadTitle == null) 0f else 4 + lineHeight(11)
            } else {
                maxOf(28f, lineHeight(13))
            }
            val footerHeight = if (footerLabel == null) 0f else 5 + maxOf(23f, lineHeight(12))
            val bodyPadding = if (height < 124) 3 else 6
            val messageSpace = height - inset * 2 - headerHeight - footerHeight - bodyPadding
            val fit = (messageSpace / (lineHeight(textSize) + 11)).toInt().coerceAtLeast(1)
            val capacity = minOf(layoutCapacity, limit, fit)
            for (index in (messages.length() - capacity).coerceAtLeast(0) until messages.length()) {
                val message = messages.optJSONObject(index) ?: continue
                val mine = message.optBoolean("mine")
                val bubbleId = if (mine) R.id.widget_bubble_mine else R.id.widget_bubble_theirs
                views.addView(R.id.widget_body, layout(R.layout.home_widget_bubble).apply {
                    setViewVisibility(bubbleId, View.VISIBLE)
                    setTextViewText(bubbleId, message.optString("text"))
                    setTextColor(bubbleId, if (mine) myBubbleInk else ink)
                    tint(bubbleId, if (mine) myBubble else bubble)
                    setInt(bubbleId, "setMaxWidth", dp(((width - inset * 2) * if (compact) .94 else .85).roundToInt()))
                    setTextViewTextSize(bubbleId, TypedValue.COMPLEX_UNIT_SP, textSize.toFloat())
                    // Let the entire bubble open the same conversation as the header.
                    setOnClickPendingIntent(bubbleId, tap)
                })
            }
        }
        if (footerLabel != null) footer(views, footerLabel, tap, primary = false)
    }

    private fun request(views: RemoteViews, width: Int, height: Int) {
        val compact = width < 220
        val status = statusText()
        val pending = if (status == null) snapshot.optJSONObject("request") else null
        val tap = open("request", pending?.optJSONObject("target"), updates = status == null)
        views.setOnClickPendingIntent(android.R.id.background, tap)
        views.setTextViewText(R.id.widget_title, pending?.optString("name") ?: text(R.string.home_widget_request_title))
        if (pending == null) {
            empty(views, status ?: text(
                if (snapshot.optBoolean("requestsLoading")) R.string.home_widget_loading
                else R.string.home_widget_no_request,
            ))
            if (state == "offline" || state == "unpaired") {
                footer(views, R.string.home_widget_check_link, tap, primary = false)
            }
            return
        }
        headerAvatar(views, pending)
        val draft = requestDraft
        val question = draft?.request?.questions?.optJSONObject(draft.question)?.optString("text")
        views.addView(R.id.widget_body, panelView {
            val label = when (pending.optString("kind")) {
                "approval" -> R.string.home_widget_approval
                "signIn" -> R.string.home_widget_sign_in
                "protectedInput" -> R.string.home_widget_protected
                else -> R.string.home_widget_question
            }
            addView(R.id.widget_panel, textRow(text(label), warning, size = 11f, bold = true, minHeight = 15))
            addView(R.id.widget_panel, textRow(
                question?.takeIf(String::isNotEmpty) ?: pending.optString("text"),
                ink, size = if (compact) 12f else 14f,
                lines = if (height < 123) 1 else 2, bold = true,
            ))
            val detail = pending.optString("detail")
            if (draft?.failed == true) {
                addView(R.id.widget_panel, textRow(text(R.string.home_widget_send_failed), warning, size = 10f))
            } else if (!compact && height >= 155 && detail.isNotEmpty() && (draft == null || draft.request.approval)) {
                addView(R.id.widget_panel, textRow(detail, muted, size = 11f, lines = 2, minHeight = 18))
            }
        })
        if (draft == null) {
            footer(views, R.string.home_widget_open_request, tap)
        } else {
            showRequestChoices(views, draft, width, height)
        }
    }

    private fun showRequestChoices(views: RemoteViews, draft: HomeWidgetRequestDraft, width: Int, height: Int) {
        views.setViewVisibility(R.id.widget_choices, View.VISIBLE)
        if (draft.pending) {
            views.addView(R.id.widget_choices, choiceRow {
                addView(R.id.widget_choices_row, choice(text(R.string.home_widget_sending), null))
            })
            return
        }

        val request = draft.request
        val question = draft.question
        val choices = request.choices(question)
        val longOptions = (0 until choices.length()).any { choices.optString(it).length > 22 }
        val columns = if (width < 145 || width < 245 && longOptions) 1 else 2
        val initialRows = ((height - 86) / 27).coerceIn(1, 4)
        val toolbar = !draft.direct || choices.length() > initialRows * columns
        val rows = if (toolbar) (initialRows - 1).coerceAtLeast(1) else initialRows
        val capacity = rows * columns
        val start = draft.offset.coerceIn(0, choices.length() - 1)
        val end = minOf(start + capacity, choices.length())
        for (rowStart in start until end step columns) {
            views.addView(R.id.widget_choices, choiceRow {
                for (index in rowStart until minOf(rowStart + columns, end)) {
                    val label = if (request.approval) {
                        text(if (index == 0) R.string.home_widget_allow else R.string.home_widget_deny)
                    } else choices.getString(index)
                    addView(R.id.widget_choices_row, choice(
                        label,
                        requestAction(request, "choose", question, index),
                        selected = index in draft.picks[question],
                        primary = request.approval && index == 0,
                    ))
                }
            })
        }

        if (!toolbar) return
        views.addView(R.id.widget_choices, choiceRow {
            if (start > 0 || question > 0) {
                val precedingQuestion = if (start > 0) question else question - 1
                addView(R.id.widget_choices_row, choice(
                    "‹", requestAction(request, "page", precedingQuestion, (start - capacity).coerceAtLeast(0)),
                    description = text(R.string.home_widget_previous_choices),
                ))
            }
            if (!draft.direct) {
                addView(R.id.widget_choices_row, choice(
                    text(R.string.home_widget_send_answer),
                    if (draft.ready) requestAction(request, "send", question, 0) else null,
                    primary = draft.ready,
                ))
            }
            if (end < choices.length() || question + 1 < request.questions.length()) {
                val nextQuestion = if (end < choices.length()) question else question + 1
                addView(R.id.widget_choices_row, choice(
                    "›", requestAction(request, "page", nextQuestion, if (nextQuestion == question) end else 0),
                    description = text(R.string.home_widget_next_choices),
                ))
            }
        })
    }

    private fun choiceRow(content: RemoteViews.() -> Unit) = layout(R.layout.home_widget_choices_row).apply(content)

    private fun choice(
        label: String,
        tap: PendingIntent?,
        selected: Boolean = false,
        primary: Boolean = false,
        description: String = label,
    ) = layout(R.layout.home_widget_choice).apply {
        val filled = selected || primary
        setTextViewText(R.id.widget_choice, if (selected) "✓ $label" else label)
        setContentDescription(R.id.widget_choice, if (selected)
            localized.getString(R.string.home_widget_selected_choice, label) else description)
        tint(R.id.widget_choice, if (filled) actionFill else panel)
        setTextColor(R.id.widget_choice, when {
            filled || Build.VERSION.SDK_INT < 31 -> onAction
            tap == null -> muted
            else -> ink
        })
        if (tap != null) setOnClickPendingIntent(R.id.widget_choice, tap)
    }

    private fun requestAction(request: HomeWidgetRequest, operation: String, question: Int, value: Int) =
        PendingIntent.getBroadcast(context, 0, Intent(context, HomeRequestWidget::class.java).apply {
            action = HomeStatusWidget.REQUEST_ACTION
            data = Uri.parse("mymaus-notice://home-widget/$id/${request.key}/$operation/$question/$value")
            putExtra(HomeStatusWidget.WIDGET_ID, id)
            putExtra("requestKey", request.key)
            putExtra("operation", operation)
            putExtra("question", question)
            putExtra("value", value)
        }, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    private fun headerAvatar(views: RemoteViews, person: JSONObject) {
        views.setViewVisibility(R.id.widget_mark, View.GONE)
        avatar(views, person)
    }

    private fun empty(views: RemoteViews, value: String) {
        views.addView(R.id.widget_body, panelView {
            addView(R.id.widget_panel, textRow(value, muted, lines = 2))
        })
    }

    private fun footer(views: RemoteViews, label: Int, tap: PendingIntent, primary: Boolean = true) {
        views.setViewVisibility(R.id.widget_footer, View.VISIBLE)
        views.setTextViewText(R.id.widget_footer, text(label))
        views.setTextColor(R.id.widget_footer, if (primary || Build.VERSION.SDK_INT < 31) onAction else muted)
        views.tint(R.id.widget_footer, if (primary) actionFill else panel)
        views.setOnClickPendingIntent(R.id.widget_footer, tap)
    }

    private fun panelView(content: RemoteViews.() -> Unit) =
        layout(R.layout.home_widget_panel).apply {
            tint(R.id.widget_panel, panel)
            content()
        }

    private fun RemoteViews.tint(id: Int, fill: Int) {
        if (Build.VERSION.SDK_INT >= 31) {
            setColorStateList(id, "setBackgroundTintList", ColorStateList.valueOf(fill))
        }
    }

    private fun statusText(): String? = when (state) {
        "online" -> null
        "unpaired" -> text(R.string.home_widget_pair)
        "offline" -> text(R.string.home_widget_offline)
        else -> text(R.string.home_widget_loading)
    }

    private fun textRow(
        value: String,
        color: Int,
        size: Float = 13f,
        lines: Int = 1,
        bold: Boolean = false,
        minHeight: Int = 0,
    ) = layout(if (bold) R.layout.home_widget_emphasis else R.layout.home_widget_text).apply {
        setTextViewText(R.id.widget_text, value)
        setTextColor(R.id.widget_text, color)
        setTextViewTextSize(R.id.widget_text, TypedValue.COMPLEX_UNIT_SP, size)
        setInt(R.id.widget_text, "setMaxLines", lines)
        setInt(R.id.widget_text, "setMinHeight", dp(minHeight))
    }

    private fun avatar(
        views: RemoteViews,
        person: JSONObject,
        profileId: Int = R.id.widget_profile,
        initialId: Int = R.id.widget_initial,
        imageId: Int = R.id.widget_avatar,
        size: Int = 28,
    ) {
        views.setViewVisibility(profileId, View.VISIBLE)
        views.setViewVisibility(initialId, View.VISIBLE)
        views.setViewVisibility(imageId, View.GONE)
        if (Build.VERSION.SDK_INT >= 31) {
            views.setViewLayoutWidth(profileId, size.toFloat(), TypedValue.COMPLEX_UNIT_DIP)
            views.setViewLayoutHeight(profileId, size.toFloat(), TypedValue.COMPLEX_UNIT_DIP)
        }
        views.setTextColor(initialId, ink)
        val initialScale = if (Build.VERSION.SDK_INT >= 31) size else minOf(size, 28)
        views.setTextViewTextSize(initialId, TypedValue.COMPLEX_UNIT_DIP, initialScale * .4f)
        val tint = person.optLong("avatarTint", accent.toLong()).toInt()
        views.tint(initialId, ColorUtils.blendARGB(composer, tint or 0xff000000.toInt(), .24f))
        views.setTextViewText(initialId, person.optString("initial", "·"))
        val picture = avatarPhoto(person) ?: avatarMonogram(person, tint) ?: return
        views.setViewVisibility(initialId, View.GONE)
        views.setViewVisibility(imageId, View.VISIBLE)
        // Each collection item carries its own avatar when the launcher reapplies the grid.
        views.setImageViewIcon(imageId, Icon.createWithBitmap(picture))
    }

    private fun avatarPhoto(person: JSONObject): Bitmap? {
        val encoded = person.optString("avatar")
        if (encoded.isEmpty()) return null
        val picture = try {
            val bytes = Base64.decode(encoded, Base64.DEFAULT)
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
        } catch (_: IllegalArgumentException) {
            null
        } ?: return null
        val crop = minOf(picture.width, picture.height)
        val side = minOf(crop, 80)
        val circle = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(circle)
        val bounds = Rect(0, 0, side, side)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        canvas.drawCircle(side / 2f, side / 2f, side / 2f, paint)
        paint.xfermode = android.graphics.PorterDuffXfermode(android.graphics.PorterDuff.Mode.SRC_IN)
        val left = (picture.width - crop) / 2
        val top = (picture.height - crop) / 2
        canvas.drawBitmap(picture, Rect(left, top, left + crop, top + crop), bounds, paint)
        return circle
    }

    private fun avatarMonogram(person: JSONObject, tint: Int): Bitmap? {
        val icon = person.optInt("avatarIcon")
        if (icon <= 0) return null
        val image = Bitmap.createBitmap(80, 80, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(image)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = tint }
        val shape = person.optString("avatarShape")
        if (shape == "squircle" || shape == "capsule") {
            val inset = if (shape == "squircle") 4f else 15f
            val radius = if (shape == "squircle") 18f else 26f
            canvas.drawRoundRect(4f, inset, 76f, 80f - inset, radius, radius, paint)
        } else {
            paint.typeface = materialIcons ?: return null
            paint.textSize = 80f
            val glyph = String(Character.toChars(icon))
            val bounds = Rect()
            paint.getTextBounds(glyph, 0, glyph.length, bounds)
            canvas.drawText(glyph, 40f - bounds.exactCenterX(), 40f - bounds.exactCenterY(), paint)
        }
        paint.color = if (ColorUtils.calculateLuminance(tint) > .18) 0xff000000.toInt() else 0xffffffff.toInt()
        paint.typeface = Typeface.DEFAULT_BOLD
        paint.textAlign = Paint.Align.CENTER
        paint.textSize = 23f
        canvas.drawText(person.optString("initial", "·"), 40f, 40f - (paint.ascent() + paint.descent()) / 2, paint)
        return image
    }

    private fun settings() = activity(HomeStatusWidget.CONFIGURE, "configure") {
        putExtra(HomeStatusWidget.WIDGET_ID, id)
    }

    private fun open(slot: String, target: JSONObject? = null, updates: Boolean = false): PendingIntent {
        val action = when {
            target != null -> MainActivity.OPEN_CHAT
            updates -> HomeStatusWidget.OPEN_UPDATES
            else -> HomeStatusWidget.OPEN_HOME
        }
        return activity(action, slot) {
            if (target != null) putTarget(target)
        }
    }

    private fun Intent.putTarget(target: JSONObject) {
        (MainActivity.targetFields + "messageId").forEach { key ->
            target.optString(key).takeIf(String::isNotEmpty)?.let { putExtra(key, it) }
        }
        putExtra("widgetOpen", "1")
    }

    private fun activity(
        action: String,
        slot: String,
        flags: Int = PendingIntent.FLAG_IMMUTABLE,
        fill: Intent.() -> Unit = {},
    ) = PendingIntent.getActivity(
        context, 0, Intent(context, MainActivity::class.java).apply {
            this.action = action
            data = Uri.parse("mymaus-notice://home-widget/$id/$slot")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            fill()
        }, flags or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    private fun color(key: String, fallback: Int) =
        palette?.optLong(key, context.getColor(fallback).toLong())?.toInt() ?: context.getColor(fallback)

    private fun dp(value: Int) = (value * context.resources.displayMetrics.density).roundToInt()
    private fun text(id: Int): String = localized.getString(id)
    private fun layout(id: Int) = RemoteViews(context.packageName, id)
}
