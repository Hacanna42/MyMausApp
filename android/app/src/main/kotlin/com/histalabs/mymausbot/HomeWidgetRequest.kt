package com.histalabs.mymausbot

import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

internal class HomeWidgetRequest(val raw: String, val input: JSONObject, val target: JSONObject) {
    val questions = input.getJSONArray("questions")
    val approval = input.optBoolean("approval")
    val key = UUID.nameUUIDFromBytes(
        listOf(target.optString("origin"), target.optString("thread"), target.optString("messageId"), raw)
            .joinToString("\n").toByteArray(),
    ).toString()

    companion object {
        fun read(snapshot: JSONObject): HomeWidgetRequest? {
            if (snapshot.optString("state") != "online") return null
            val request = snapshot.optJSONObject("request") ?: return null
            val raw = request.optString("input")
            val input = HomeStatusWidget.parse(raw) ?: return null
            val target = request.optJSONObject("target") ?: return null
            if ((input.optJSONArray("questions")?.length() ?: 0) == 0) return null
            return HomeWidgetRequest(raw, input, target)
        }
    }

    fun choices(index: Int) = questions.getJSONObject(index).getJSONArray("choices")
    fun multiple(index: Int) = questions.getJSONObject(index).optBoolean("multiple")
}

internal class HomeWidgetRequestDraft(val request: HomeWidgetRequest) {
    var question = 0
    var offset = 0
    val picks = List(request.questions.length()) { sortedSetOf<Int>() }
    var pending = false
    var failed = false

    val ready get() = picks.all { it.isNotEmpty() }
    val answers get() = JSONArray(picks.map { JSONArray(it.toList()) }).toString()
    val direct get() = request.questions.length() == 1 && !request.multiple(0)
}
