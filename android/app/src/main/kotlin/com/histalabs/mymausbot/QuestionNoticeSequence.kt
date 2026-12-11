package com.histalabs.mymausbot

import android.content.Context
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.util.UUID

internal class QuestionNoticeSequence private constructor(
    private val context: Context,
    val encoded: String,
    val tag: String,
    private val questions: JSONArray,
) {
    private val drafts get() = context.getSharedPreferences("question_notice_drafts", Context.MODE_PRIVATE)

    fun stepTag(index: Int) = "$tag/${index + 1}"

    fun start() = current() ?: emptyList<Map<String, Any>>().also(::save)

    fun current(): List<Map<String, Any>>? {
        val raw = drafts.getString(tag, null) ?: return null
        return try {
            val answers = JSONArray(raw)
            List(answers.length()) { index ->
                val answer = answers.getJSONObject(index)
                answer.keys().asSequence().associateWith { answer.get(it) }
            }
        } catch (_: JSONException) {
            null
        }
    }

    fun save(answers: List<Map<String, Any>>) {
        drafts.edit().putString(tag, encodeAnswers(answers).toString()).apply()
    }

    fun encodeAnswers(answers: List<Map<String, Any>>) = JSONArray(answers.map { JSONObject(it) })

    fun clear() = drafts.edit().remove(tag).apply()

    fun isLast(index: Int) = index == questions.length() - 1

    fun choices(index: Int): List<String> {
        val choices = questions.getJSONObject(index).getJSONArray("choices")
        return List(choices.length()) { choices.getString(it) }
    }

    fun notice(data: Map<*, *>, index: Int, error: String? = null): Map<*, *> {
        val question = questions.getJSONObject(index)
        val title = data["title"] as? String ?: return data
        val prompt = question.getString("question")
        val header = question.optString("header").takeUnless { it.isBlank() || it == prompt }
        return data + mapOf(
            "title" to "$title (${index + 1}/${questions.length()})",
            "body" to listOfNotNull(prompt, header, error).joinToString("\n"),
            "reply" to mapOf(
                "request" to data["request"],
                "messageId" to data["messageId"],
                "preview" to data["preview"],
                "choices" to choices(index),
                "freeText" to question.getBoolean("freeText"),
                "sequence" to encoded,
                "sequenceStep" to index,
                "sequenceTitle" to title,
            ),
        )
    }

    companion object {
        private const val TAG_PREFIX = "mymaus.question/"

        fun dismissStep(context: Context, stepTag: String?) {
            if (stepTag?.startsWith(TAG_PREFIX) != true) return
            context.getSharedPreferences("question_notice_drafts", Context.MODE_PRIVATE)
                .edit().remove(stepTag.substringBeforeLast('/')).apply()
        }

        fun from(context: Context, target: Map<*, *>): QuestionNoticeSequence? {
            val encoded = target["sequence"] as? String ?: return null
            val identity = listOf("origin", "thread", "request", "messageId")
                .map { target[it] as? String ?: return null }
            return try {
                val questions = JSONArray(encoded)
                if (questions.length() < 2) return null
                val key = UUID.nameUUIDFromBytes(JSONArray(identity + encoded).toString().toByteArray())
                QuestionNoticeSequence(context, encoded, "$TAG_PREFIX$key", questions)
            } catch (_: JSONException) {
                null
            }
        }
    }
}
