package com.histalabs.mymausbot

import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class NotificationAnswerReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == DECIDE) {
            val pending = goAsync()
            MainActivity.decideNotification(context.applicationContext, intent, pending::finish)
            return
        }
        val answer = when (intent.action) {
            CHOOSE -> intent.getStringExtra(CHOICE)
            ACTION -> intent.getStringExtra(CHOICE)
                ?: RemoteInput.getResultsFromIntent(intent)?.getCharSequence(TEXT)?.toString()?.trim()
            WATCH_REPLY -> RemoteInput.getResultsFromIntent(intent)?.getCharSequence(TEXT)?.toString()
            else -> return
        }
        if (answer.isNullOrEmpty() || answer.length > 2000) return
        val pending = goAsync()
        if (intent.action == WATCH_REPLY) {
            MainActivity.sendWatchInstruction(context.applicationContext, intent, answer, pending::finish)
        } else {
            MainActivity.answerNotification(context.applicationContext, intent, answer, pending::finish)
        }
    }

    companion object {
        const val ACTION = "com.histalabs.mymausbot.ANSWER_NOTIFICATION"
        const val CHOOSE = "com.histalabs.mymausbot.CHOOSE_NOTIFICATION_ANSWER"
        const val WATCH_REPLY = "com.histalabs.mymausbot.WATCH_NOTIFICATION_REPLY"
        const val DECIDE = "com.histalabs.mymausbot.DECIDE_NOTIFICATION"
        const val TEXT = "mymaus.notification.answer"
        const val CHOICE = "choice"
    }
}
