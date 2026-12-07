package com.histalabs.mymausbot

import android.app.Activity
import android.app.AlertDialog
import android.app.KeyguardManager
import android.content.DialogInterface
import android.content.Intent
import android.os.Bundle

class NotificationChoicesActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val choices = intent.getStringArrayListExtra(OPTIONS)
        if (choices.isNullOrEmpty() || getSystemService(KeyguardManager::class.java).isDeviceLocked) {
            finish()
            return
        }
        val options = choices.toTypedArray()
        val builder = AlertDialog.Builder(this)
            .setTitle(intent.getStringExtra(PROMPT) ?: getString(R.string.notice_choose))
            .setNegativeButton(android.R.string.cancel, null)
            .setOnDismissListener { finish() }

        if (intent.hasExtra("choiceOrder")) {
            val checked = savedInstanceState?.getBooleanArray(CHECKED)
                ?.takeIf { it.size == options.size } ?: BooleanArray(options.size)
            selected = checked
            val dialog = builder
                .setMultiChoiceItems(options, checked) { dialog, which, picked ->
                    checked[which] = picked
                    (dialog as AlertDialog).getButton(DialogInterface.BUTTON_POSITIVE).isEnabled =
                        checked.any { it }
                }
                .setPositiveButton(R.string.notice_submit_choices) { _, _ ->
                    val answer = checked.indices.filter { checked[it] }.joinToString(",") { "${it + 1}" }
                    send(answer, isChoice = false)
                }
                .show()
            dialog.getButton(DialogInterface.BUTTON_POSITIVE).isEnabled = checked.any { it }
        } else {
            builder.setItems(options) { _, which -> send(options[which], isChoice = true) }.show()
        }
    }

    private var selected: BooleanArray? = null

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putBooleanArray(CHECKED, selected)
    }

    private fun send(answer: String, isChoice: Boolean) {
        val target = Intent(intent)
        if (isChoice) target.putExtra(NotificationAnswerReceiver.CHOICE, answer)
        MainActivity.answerNotification(applicationContext, target, answer) {}
    }

    companion object {
        const val OPTIONS = "choices"
        const val PROMPT = "prompt"
        private const val CHECKED = "checked"
    }
}
