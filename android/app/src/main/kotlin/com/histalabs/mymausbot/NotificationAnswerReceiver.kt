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
        if (intent.action != ACTION) return
        val answer = intent.getStringExtra(CHOICE)
            ?: RemoteInput.getResultsFromIntent(intent)?.getCharSequence(TEXT)?.toString()?.trim()
        if (answer.isNullOrEmpty() || answer.length > 2000) return
        val pending = goAsync()
        MainActivity.answerNotification(context.applicationContext, intent, answer, pending::finish)
    }

    companion object {
        const val ACTION = "com.histalabs.mymausbot.ANSWER_NOTIFICATION"
        const val DECIDE = "com.histalabs.mymausbot.DECIDE_NOTIFICATION"
        const val TEXT = "mymaus.notification.answer"
        const val CHOICE = "choice"
    }
}
