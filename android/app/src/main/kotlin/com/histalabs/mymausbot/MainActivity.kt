package com.histalabs.mymausbot

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.KeyguardManager
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.SpannableString
import android.text.Spanned
import android.text.style.StyleSpan
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

class MainActivity : FlutterActivity() {
    companion object {
        const val NOTIFICATIONS = "mymaus/notifications"
        const val CHANNEL = "mymaus.chat"
        private const val REQUEST_CHANNEL = "mymaus.request"
        private const val ROUTINE_CHANNEL = "mymaus.routine"
        private const val WORK_CHANNEL = "mymaus.work"
        private const val WORK_TAG = "mymaus.work/"
        private const val SAMPLE_TAG = "mymaus.sample/"
        private const val READ_TARGET = "mymaus.readTarget"
        const val OPEN_CHAT = "com.histalabs.mymausbot.OPEN_CHAT"
        /// The app icon's star yellow, for the notification icon's tint.
        val BRAND_COLOR = 0xFFF2B01E.toInt()
        const val NOTIFICATION_PERMISSION = 931
        val targetFields = listOf("origin", "thread", "bot", "group")
        private val replyFields = targetFields + listOf("id", "request", "messageId", "preview")
        private val questionSequenceFields = listOf("sequence", "title", "channel")
        private val approvalFields = replyFields + listOf("summary", "title")
        private val answering = mutableMapOf<String, Any>()
        private var sharedEngine: FlutterEngine? = null
        private var attached = false

        fun releaseDetachedEngine(context: Context) {
            if (attached || ConnectionService.running) return
            val engine = sharedEngine ?: return
            sharedEngine = null
            publishWork(context, emptyList<Any>())
            HomeStatusWidget.connectionClosed(context)
            engine.destroy()
        }

        private fun publish(context: Context, data: Map<*, *>) {
            val id = data["id"] as? String ?: return
            val origin = data["origin"] as? String ?: return
            val manager = context.getSystemService(NotificationManager::class.java)
            if (!manager.areNotificationsEnabled()) return
            val reply = data["reply"] as? Map<*, *>
            if (reply != null) {
                val target = data + reply
                val sequence = QuestionNoticeSequence.from(context, target)
                if (sequence != null) {
                    val index = sequence.start().size
                    showNotification(context, manager, sequence.notice(target, index), sequence.stepTag(index))
                    return
                }
            }
            val tag = "$origin/$id"
            val body = data["body"] as? String
            val approval = data["approval"] != null || data["review"] == true
            // A companion can collapse two active notices with the same title and text.
            val notice = if (approval && body != null) {
                val otherBodies = manager.activeNotifications.asSequence()
                    .filter { it.tag != tag }
                    .map { it.notification.extras }
                    .filter { it.getCharSequence(Notification.EXTRA_TITLE)?.toString() == data["title"] }
                    .mapNotNull { it.getCharSequence(Notification.EXTRA_TEXT)?.toString() }
                    .toSet()
                if (body in otherBodies) {
                    val brief = "$body\n${context.getString(R.string.notice_request_ref, id.take(8))}"
                    data + ("body" to if (brief in otherBodies) {
                        "$body\n${context.getString(R.string.notice_request_ref, id)}"
                    } else brief)
                } else data
            } else {
                data
            }
            showNotification(context, manager, notice, tag)
        }

        private fun dismissRead(context: Context, data: Map<*, *>) {
            val origin = data["origin"] as? String ?: return
            val thread = data["thread"] as? String ?: return
            val through = (data["through"] as? Number)?.toLong() ?: 0L
            val questions = (data["questions"] as? List<*>)?.filterIsInstance<String>()?.toSet().orEmpty()
            val manager = context.getSystemService(NotificationManager::class.java)
            for (active in manager.activeNotifications) {
                val target = active.notification.extras.getBundle(READ_TARGET) ?: continue
                if (target.getString("origin") != origin || target.getString("thread") != thread) continue
                val read = if (target.getBoolean("question")) {
                    target.getString("messageId") in questions
                } else {
                    through > 0 && target.getLong("receivedAt", Long.MAX_VALUE) <= through
                }
                if (read) {
                    QuestionNoticeSequence.dismissStep(context, active.tag)
                    manager.cancel(active.tag, active.id)
                }
            }
        }

        private fun publishWork(context: Context, notices: List<*>) {
            val manager = context.getSystemService(NotificationManager::class.java)
            val active = manager.activeNotifications
                .filter { it.tag?.startsWith(WORK_TAG) == true }
                .associateBy { it.tag }
            val desired = mutableSetOf<String>()
            if (manager.areNotificationsEnabled()) {
                for (item in notices) {
                    val data = item as? Map<*, *> ?: continue
                    val origin = data["origin"] as? String ?: continue
                    val thread = data["thread"] as? String ?: continue
                    val title = data["title"] as? String ?: continue
                    val status = data["status"] as? String ?: continue
                    val tag = WORK_TAG + UUID.nameUUIDFromBytes("$origin\n$thread".toByteArray())
                    desired.add(tag)
                    val current = active[tag]?.notification?.extras
                    if (current?.getCharSequence(Notification.EXTRA_TITLE) == title &&
                        current.getCharSequence(Notification.EXTRA_TEXT) == status) continue
                    showNotification(context, manager, data, tag, status)
                }
            }
            for (tag in active.keys) {
                if (tag !in desired) manager.cancel(tag, 0)
            }
        }

        private fun publishWorkSamples(context: Context, statuses: List<*>): Boolean {
            if ((context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) == 0) return false
            val manager = context.getSystemService(NotificationManager::class.java)
            manager.activeNotifications.filter { it.tag?.startsWith(SAMPLE_TAG) == true }
                .forEach { manager.cancel(it.tag, it.id) }
            if (statuses.isEmpty()) return true
            if (!manager.areNotificationsEnabled()) return false
            for ((index, status) in statuses.take(5).filterIsInstance<String>().withIndex()) {
                showNotification(context, manager, mapOf("title" to context.getString(R.string.notice_sample)),
                    "$SAMPLE_TAG$index", status, opensChat = false)
            }
            return true
        }

        private fun showNotification(
            context: Context, manager: NotificationManager, data: Map<*, *>, tag: String,
            status: String? = null, opensChat: Boolean = true, timeoutMillis: Long? = null
        ) {
            val title = data["title"] as? String ?: return
            val reply = data["reply"] as? Map<*, *>
            val questionReview = data["questionReview"] == true
            val displayTitle = if (reply != null || questionReview) {
                SpannableString(title).apply {
                    setSpan(StyleSpan(Typeface.BOLD), 0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
                }
            } else title
            val kind = if (status != null) "work" else data["channel"] as? String ?: "chat"
            val (channelId, channelName, importance) = when (kind) {
                "work" -> Triple(WORK_CHANNEL, context.getString(R.string.channel_work), NotificationManager.IMPORTANCE_LOW)
                "request" -> Triple(REQUEST_CHANNEL, context.getString(R.string.channel_request), NotificationManager.IMPORTANCE_DEFAULT)
                "routine" -> Triple(ROUTINE_CHANNEL, context.getString(R.string.channel_routine), NotificationManager.IMPORTANCE_DEFAULT)
                else -> Triple(CHANNEL, context.getString(R.string.channel_chat), NotificationManager.IMPORTANCE_DEFAULT)
            }
            @Suppress("DEPRECATION")
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                if (manager.getNotificationChannel(channelId) == null) {
                    val previous = if (channelId == REQUEST_CHANNEL || channelId == ROUTINE_CHANNEL)
                        manager.getNotificationChannel(CHANNEL) else null
                    manager.createNotificationChannel(NotificationChannel(channelId, channelName, previous?.importance ?: importance).apply {
                        if (previous != null) {
                            setSound(previous.sound, previous.audioAttributes)
                            enableVibration(previous.shouldVibrate())
                        }
                    })
                }
                Notification.Builder(context, channelId)
            } else {
                Notification.Builder(context)
            }
            val sender = data["sender"] as? String
            val body = data["body"] as? String
            if (sender != null) builder.setSubText(sender)
            (data["avatar"] as? ByteArray)?.let(::roundAvatar)?.let { builder.setLargeIcon(it) }
            if (body != null) builder.setContentText(body).setStyle(Notification.BigTextStyle().bigText(body))
            if (status != null) builder.setContentText(status).setOngoing(true)
            val question = data["question"] == true || reply != null || questionReview
            if (question || kind == "chat" && data["receivedAt"] is Number) {
                builder.addExtras(Bundle().apply {
                    putBundle(READ_TARGET, Bundle().apply {
                        putString("origin", data["origin"] as? String)
                        putString("thread", data["thread"] as? String)
                        putBoolean("question", question)
                        putString("messageId", (reply?.get("messageId") ?: data["messageId"]) as? String)
                        putLong("receivedAt", (data["receivedAt"] as? Number)?.toLong() ?: Long.MAX_VALUE)
                    })
                })
            }
            if (opensChat) {
                val launch = Intent(context, MainActivity::class.java).apply {
                    action = OPEN_CHAT
                    this.data = Uri.Builder().scheme("mymaus-notice").authority("chat")
                        .appendPath(UUID.nameUUIDFromBytes(tag.toByteArray()).toString()).build()
                    addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    targetFields.forEach { key -> (data[key] as? String)?.let { putExtra(key, it) } }
                    ((reply?.get("messageId") ?: data["messageId"]) as? String)?.let { putExtra("messageId", it) }
                }
                val open = PendingIntent.getActivity(
                    context, tag.hashCode(), launch, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
                builder.setContentIntent(open)
                if (data["review"] == true) builder.addAction(Notification.Action.Builder(
                    android.R.drawable.ic_dialog_info, context.getString(R.string.notice_review), open
                ).build())
                if (reply != null) {
                    addQuestionActions(context, builder, data, reply, tag, open)
                } else if (questionReview) {
                    builder.addAction(Notification.Action.Builder(
                        android.R.drawable.ic_dialog_info, context.getString(R.string.notice_open_question), open
                    ).build())
                }
                val approval = data["approval"] as? Map<*, *>
                if (approval != null) addApprovalActions(context, builder, data, approval, tag)
            }
            if (timeoutMillis != null && Build.VERSION.SDK_INT >= 26) builder.setTimeoutAfter(timeoutMillis)
            @Suppress("DEPRECATION")
            val publicBuilder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(context, channelId)
                else Notification.Builder(context)
            manager.notify(tag, 0, builder
                .setSmallIcon(R.drawable.mymaus_status_icon)
                .setColor(BRAND_COLOR)
                .setContentTitle(displayTitle)
                .setCategory(when (kind) {
                    "request" -> Notification.CATEGORY_REMINDER
                    "routine", "work" -> Notification.CATEGORY_STATUS
                    else -> Notification.CATEGORY_MESSAGE
                })
                .setVisibility(Notification.VISIBILITY_PRIVATE)
                .setPublicVersion(publicBuilder
                    .setSmallIcon(R.drawable.mymaus_status_icon)
                    .setContentTitle("MyMausApp")
                    .setContentText(context.getString(R.string.notice_hidden))
                    .build())
                .setOnlyAlertOnce(true)
                .setAutoCancel(status == null)
                .build())
        }

        /// The bot's picture cut to a circle, small enough for a notification.
        private fun roundAvatar(bytes: ByteArray): Bitmap? {
            val source = BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return null
            val size = 192
            val side = minOf(source.width, source.height)
            val crop = Rect((source.width - side) / 2, (source.height - side) / 2,
                (source.width + side) / 2, (source.height + side) / 2)
            val out = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(out)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
            canvas.drawCircle(size / 2f, size / 2f, size / 2f, paint)
            paint.xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC_IN)
            canvas.drawBitmap(source, crop, Rect(0, 0, size, size), paint)
            source.recycle()
            return out
        }

        private fun addQuestionActions(
            context: Context, builder: Notification.Builder, data: Map<*, *>, reply: Map<*, *>, tag: String,
            open: PendingIntent
        ) {
            val noticeId = UUID.nameUUIDFromBytes(tag.toByteArray()).toString()
            val choices = (reply["choices"] as? List<*>)?.filterIsInstance<String>()
            val sequence = reply["sequence"] as? String
            val multiple = reply["choiceOrder"] is String
            val visibleChoices = if (multiple) emptyList() else choices.orEmpty().take(3)
            fun answerAction(label: String, choice: String? = null, watchReply: Boolean = false): Notification.Action {
                val intent = Intent(context, NotificationAnswerReceiver::class.java).apply {
                    action = when {
                        watchReply -> NotificationAnswerReceiver.WATCH_REPLY
                        choice != null -> NotificationAnswerReceiver.CHOOSE
                        else -> NotificationAnswerReceiver.ACTION
                    }
                    val actionId = when {
                        watchReply -> "watch-reply"
                        choice != null -> UUID.nameUUIDFromBytes(choice.toByteArray()).toString()
                        else -> "reply"
                    }
                    this.data = Uri.Builder().scheme("mymaus-notice").authority("answer")
                        .appendPath(noticeId).appendPath(actionId).build()
                    replyFields.forEach { key ->
                        ((reply[key] ?: data[key]) as? String)?.let { putExtra(key, it) }
                    }
                    if (sequence != null) {
                        putExtra("sequence", sequence)
                        putExtra("sequenceStep", reply["sequenceStep"] as Int)
                        putExtra("title", reply["sequenceTitle"] as? String)
                        putExtra("channel", data["channel"] as? String)
                    }
                    if (choice != null) putExtra(NotificationAnswerReceiver.CHOICE, choice)
                }
                val flags = when {
                    choice != null -> PendingIntent.FLAG_IMMUTABLE
                    Build.VERSION.SDK_INT >= 31 -> PendingIntent.FLAG_MUTABLE
                    else -> 0
                }
                val pending = PendingIntent.getBroadcast(context, 0, intent, flags or PendingIntent.FLAG_UPDATE_CURRENT)
                val action = Notification.Action.Builder(android.R.drawable.ic_menu_send, label, pending)
                    .setAllowGeneratedReplies(false)
                if (choice == null) {
                    action.addRemoteInput(RemoteInput.Builder(NotificationAnswerReceiver.TEXT)
                        .setLabel(context.getString(R.string.notice_answer_hint)).build())
                    if (Build.VERSION.SDK_INT >= 28) action.setSemanticAction(Notification.Action.SEMANTIC_ACTION_REPLY)
                }
                if (Build.VERSION.SDK_INT >= 31) action.setAuthenticationRequired(choice == null && !watchReply)
                return action.build()
            }
            val whitespace = Regex("\\s+")
            val labels = visibleChoices.map { it.trim().replace(whitespace, " ") }
            val showChoiceList = labels.any { it.codePointCount(0, it.length) > 12 }
            if (showChoiceList) {
                val body = listOfNotNull(data["body"] as? String) +
                    labels.mapIndexed { index, label -> "${index + 1}. $label" }
                builder.setStyle(Notification.BigTextStyle().bigText(body.joinToString("\n")))
            }
            val questionActions = visibleChoices.mapIndexed { index, choice ->
                val label = if (showChoiceList) "${index + 1}. ${labels[index]}" else labels[index]
                answerAction(label, choice)
            }.toMutableList()
            questionActions.forEach { builder.addAction(it) }
            if (choices == null) {
                builder.addAction(Notification.Action.Builder(
                    android.R.drawable.ic_dialog_info, context.getString(R.string.notice_open_question), open
                ).build())
            } else if (multiple) {
                val picker = Intent(context, NotificationChoicesActivity::class.java).apply {
                    this.data = Uri.Builder().scheme("mymaus-notice").authority("choices")
                        .appendPath(noticeId).build()
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    replyFields.forEach { key ->
                        ((reply[key] ?: data[key]) as? String)?.let { putExtra(key, it) }
                    }
                    putStringArrayListExtra(NotificationChoicesActivity.OPTIONS, ArrayList(choices))
                    putExtra(NotificationChoicesActivity.PROMPT, data["body"] as? String)
                    putExtra("choiceOrder", reply["choiceOrder"] as String)
                }
                val pending = PendingIntent.getActivity(context, 0, picker,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
                val action = Notification.Action.Builder(android.R.drawable.ic_menu_send, context.getString(R.string.notice_choose), pending)
                if (Build.VERSION.SDK_INT >= 31) action.setAuthenticationRequired(true)
                val pickerAction = action.build()
                builder.addAction(pickerAction)
                questionActions.add(pickerAction)
            } else if (visibleChoices.size < 3 && reply["freeText"] == true) {
                builder.addAction(answerAction(context.getString(R.string.notice_answer)))
            }
            if (!choices.isNullOrEmpty()) {
                // Pebble uses the wearable action list in place of the phone's actions.
                builder.extend(Notification.WearableExtender()
                    .addAction(answerAction(context.getString(R.string.notice_answer), watchReply = true))
                    .addActions(questionActions))
            }
        }

        private fun addApprovalActions(
            context: Context, builder: Notification.Builder, data: Map<*, *>, approval: Map<*, *>, tag: String
        ) {
            val noticeId = UUID.nameUUIDFromBytes(tag.toByteArray()).toString()
            for ((decision, label) in listOf(
                "allow" to R.string.notice_allow_once,
                "deny" to R.string.notice_deny,
            )) {
                val intent = Intent(context, NotificationAnswerReceiver::class.java).apply {
                    action = NotificationAnswerReceiver.DECIDE
                    this.data = Uri.Builder().scheme("mymaus-notice").authority("approval")
                        .appendPath(noticeId).appendPath(decision).build()
                    approvalFields.forEach { key ->
                        ((approval[key] ?: data[key]) as? String)?.let { putExtra(key, it) }
                    }
                    putExtra("decision", decision)
                }
                val pending = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_IMMUTABLE)
                val icon = if (decision == "allow") android.R.drawable.checkbox_on_background
                    else android.R.drawable.ic_menu_close_clear_cancel
                val action = Notification.Action.Builder(icon, context.getString(label), pending)
                    .setAllowGeneratedReplies(false)
                if (Build.VERSION.SDK_INT >= 31) action.setAuthenticationRequired(true)
                builder.addAction(action.build())
            }
        }

        fun decideNotification(context: Context, intent: Intent, done: () -> Unit) {
            val target = approvalFields.mapNotNull { key -> intent.getStringExtra(key)?.let { key to it } }.toMap()
            val decision = intent.getStringExtra("decision")
            val origin = target["origin"]
            val id = target["id"]
            val thread = target["thread"]
            val request = target["request"]
            val preview = target["preview"]
            if ((decision != "allow" && decision != "deny") || origin == null || id == null ||
                thread == null || request == null || preview == null || target["title"] == null ||
                context.getSystemService(KeyguardManager::class.java).isDeviceLocked) {
                done()
                return
            }
            val tag = "$origin/$id"
            // A notification listener can invoke the same PendingIntent as the phone shade.
            deliverNotificationAction("$origin/$thread/$request", "decide", target + ("decision" to decision), done) { result ->
                val manager = context.getSystemService(NotificationManager::class.java)
                val notice = target + ("channel" to "request")
                when (result) {
                    "closed" -> manager.cancel(tag, 0)
                    "sent" -> {
                        if (manager.areNotificationsEnabled()) {
                            val label = if (decision == "allow") R.string.notice_approved else R.string.notice_rejected
                            showNotification(context, manager, notice + ("body" to "${context.getString(label)}\n$preview"),
                                tag, timeoutMillis = 8000L)
                        } else manager.cancel(tag, 0)
                    }
                    else -> if (manager.areNotificationsEnabled()) {
                        val detail = context.getString(R.string.notice_decision_unconfirmed)
                        publish(context, notice + mapOf(
                            "body" to "$preview\n$detail", "approval" to target,
                        ))
                    }
                }
            }
        }

        fun answerNotification(context: Context, intent: Intent, answer: String, done: () -> Unit) {
            val target = replyFields.mapNotNull { key -> intent.getStringExtra(key)?.let { key to it } }.toMap()
            val id = target["id"]
            val origin = target["origin"]
            val thread = target["thread"]
            val request = target["request"]
            val watchReply = intent.action == NotificationAnswerReceiver.WATCH_REPLY
            val requiresUnlock = intent.action != NotificationAnswerReceiver.CHOOSE && !watchReply
            val deviceLocked = context.getSystemService(KeyguardManager::class.java).isDeviceLocked
            if (id == null || origin == null || request == null || thread == null ||
                (requiresUnlock && deviceLocked)) {
                done()
                return
            }
            val tag = "$origin/$id"
            val input = when {
                watchReply -> mapOf("answer" to answer, "deviceLocked" to deviceLocked)
                intent.hasExtra(NotificationAnswerReceiver.CHOICE) -> mapOf("choice" to answer)
                else -> mapOf("answer" to answer)
            }
            if (intent.hasExtra("sequence")) {
                val metadata = questionSequenceFields.mapNotNull { key ->
                    intent.getStringExtra(key)?.let { key to it }
                }.toMap()
                answerSequence(context, target + metadata, intent.getIntExtra("sequenceStep", -1), input, done)
                return
            }
            val order = intent.getStringExtra("choiceOrder")
            val payload = target + input + if (order == null) emptyMap() else mapOf("choiceOrder" to order)
            deliverNotificationAction("$origin/$thread/$request", "answer", payload, done) { result ->
                val manager = context.getSystemService(NotificationManager::class.java)
                val notice = target + mapOf("channel" to "request", "question" to true)
                when (result) {
                    "closed", "sent" -> manager.cancel(tag, 0)
                    else -> if (manager.areNotificationsEnabled() &&
                        manager.activeNotifications.any { it.tag == tag }) showNotification(context, manager,
                        notice + ("title" to context.getString(R.string.notice_answer_failed)), tag)
                }
            }
        }

        private fun answerSequence(
            context: Context, target: Map<String, String>, index: Int, input: Map<String, Any>, done: () -> Unit
        ) {
            val sequence = QuestionNoticeSequence.from(context, target)
            val previous = sequence?.current()
            val choice = input["choice"] as? String
            if (sequence == null || previous == null || previous.size != index ||
                (choice != null && choice !in sequence.choices(index))) {
                done()
                return
            }
            val manager = context.getSystemService(NotificationManager::class.java)
            val tag = sequence.stepTag(index)
            val answers = previous + listOf(input)
            if (!sequence.isLast(index)) {
                try {
                    sequence.save(answers)
                    manager.cancel(tag, 0)
                    if (manager.areNotificationsEnabled()) {
                        val next = index + 1
                        showNotification(context, manager, sequence.notice(target, next), sequence.stepTag(next))
                    }
                } finally {
                    done()
                }
                return
            }
            val payload = target + ("sequenceAnswers" to sequence.encodeAnswers(answers).toString())
            deliverNotificationAction(sequence.tag, "answer", payload, done) { result ->
                when (result) {
                    "closed", "sent" -> {
                        sequence.clear()
                        manager.cancel(tag, 0)
                    }
                    else -> if (manager.areNotificationsEnabled() && sequence.current() != null) {
                        val error = context.getString(R.string.notice_question_retry)
                        showNotification(context, manager, sequence.notice(target, index, error), tag)
                    }
                }
            }
        }

        private fun deliverNotificationAction(
            key: String, method: String, payload: Map<String, Any>, done: () -> Unit, finish: (Any?) -> Unit
        ) {
            if (answering.containsKey(key)) {
                done()
                return
            }
            val operation = Any()
            answering[key] = operation
            val handler = Handler(Looper.getMainLooper())
            fun complete(result: Any?) {
                if (answering[key] !== operation) return
                answering.remove(key)
                try { finish(result) } finally { done() }
            }
            val engine = sharedEngine
            if (engine == null) {
                complete(null)
                return
            }
            val deadline = Runnable { complete(null) }
            handler.postDelayed(deadline, 9000)
            MethodChannel(engine.dartExecutor.binaryMessenger, NOTIFICATIONS).invokeMethod(
                method, payload, object : MethodChannel.Result {
                    override fun success(result: Any?) { handler.removeCallbacks(deadline); complete(result) }
                    override fun error(code: String, message: String?, details: Any?) { handler.removeCallbacks(deadline); complete(null) }
                    override fun notImplemented() { handler.removeCallbacks(deadline); complete(null) }
                }
            )
        }
    }

    private val manager: NotificationManager
        get() = getSystemService(NotificationManager::class.java)
    private var channel: MethodChannel? = null
    private var permissionRequest: MethodChannel.Result? = null
    private var dartReady = false

    override fun provideFlutterEngine(context: Context): FlutterEngine {
        val existing = sharedEngine
        attached = true
        if (existing != null) {
            dartReady = true
            return existing
        }
        return FlutterEngine(context.applicationContext).also { sharedEngine = it }
    }

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        DocumentPages.register(flutterEngine, applicationContext)
        ClipboardImages.register(flutterEngine, applicationContext)
        SavedFiles.register(flutterEngine, applicationContext)
        HomeStatusWidget.register(flutterEngine, applicationContext)
        Haptics.register(flutterEngine, applicationContext)
        AppLocale.register(flutterEngine, applicationContext)
        AppUpdates.register(flutterEngine, applicationContext)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NOTIFICATIONS)
        channel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "enabled" -> result.success(manager.areNotificationsEnabled())
                "request" -> {
                    if (Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
                        permissionRequest == null
                    ) {
                        permissionRequest = result
                        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATION_PERMISSION)
                    } else {
                        result.success(manager.areNotificationsEnabled())
                    }
                }
                "openSettings" -> {
                    val destination = if (Build.VERSION.SDK_INT >= 26) {
                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                    } else {
                        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))
                    }
                    try {
                        startActivity(destination)
                        result.success(true)
                    } catch (_: RuntimeException) {
                        result.success(false)
                    }
                }
                "show" -> {
                    val arguments = call.arguments as? Map<*, *>
                    if (arguments != null) publish(applicationContext, arguments)
                    result.success(null)
                }
                "dismissRead" -> {
                    (call.arguments as? Map<*, *>)?.let { dismissRead(applicationContext, it) }
                    result.success(null)
                }
                "syncWork" -> {
                    (call.arguments as? List<*>)?.let { publishWork(applicationContext, it) }
                    result.success(null)
                }
                "workSamples" -> result.success(publishWorkSamples(applicationContext, call.arguments as? List<*> ?: emptyList<Any>()))
                "keepConnected" -> {
                    val service = Intent(this, ConnectionService::class.java)
                    val enable = call.arguments == true
                    try {
                        if (!enable) stopService(service)
                        else if (Build.VERSION.SDK_INT >= 26) startForegroundService(service)
                        else startService(service)
                        result.success(true)
                    } catch (_: RuntimeException) {
                        result.success(false)
                    }
                }
                "takeInitial" -> {
                    dartReady = true
                    result.success(takeTarget(intent))
                }
                else -> result.notImplemented()
            }
        }
        if (!flutterEngine.dartExecutor.isExecutingDart) {
            flutterEngine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        val app = applicationContext
        channel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "show" -> {
                    (call.arguments as? Map<*, *>)?.let { publish(app, it) }
                    result.success(null)
                }
                "syncWork" -> {
                    (call.arguments as? List<*>)?.let { publishWork(app, it) }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        publishWorkSamples(applicationContext, emptyList<Any>())
        super.onDestroy()
        attached = false
        releaseDetachedEngine(applicationContext)
    }

    override fun onResume() {
        super.onResume()
        AppUpdates.resumed(this)
    }

    override fun onPause() {
        AppUpdates.paused(this)
        super.onPause()
    }

    override fun onPostResume() {
        super.onPostResume()
        if (dartReady) takeTarget(intent)?.let { channel?.invokeMethod("open", it) }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // The widget keeps the words it was drawn with until it is drawn again.
        HomeStatusWidget.refresh(applicationContext)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (dartReady) takeTarget(intent)?.let { channel?.invokeMethod("open", it) }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == NOTIFICATION_PERMISSION) {
            permissionRequest?.success(manager.areNotificationsEnabled())
            permissionRequest = null
        }
    }

    private fun takeTarget(intent: Intent): Map<String, String>? {
        val target = when (intent.action) {
            OPEN_CHAT -> (targetFields + listOf("widgetOpen", "messageId")).mapNotNull { key ->
                intent.getStringExtra(key)?.let { key to it }
            }.toMap()
            HomeStatusWidget.CONFIGURE -> {
                val id = intent.getIntExtra(HomeStatusWidget.WIDGET_ID, -1)
                if (HomeStatusWidget.installed(applicationContext, id)) mapOf(HomeStatusWidget.WIDGET_ID to id.toString())
                else emptyMap()
            }
            HomeStatusWidget.OPEN_HOME -> mapOf("widgetHome" to "1")
            HomeStatusWidget.OPEN_UPDATES -> mapOf("widgetUpdates" to "1")
            else -> return null
        }
        intent.action = Intent.ACTION_MAIN
        if (intent.data?.scheme == "mymaus-notice") intent.data = null
        (targetFields + listOf("widgetOpen", "messageId", HomeStatusWidget.WIDGET_ID)).forEach(intent::removeExtra)
        return target.takeIf { it.isNotEmpty() }
    }

}
