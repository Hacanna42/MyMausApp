package com.histalabs.mymausbot

import android.content.Intent
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import org.json.JSONObject

class HomeRosterRows : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent) = object : RemoteViewsFactory {
        private val rowHeight = intent.getIntExtra("rowHeight", 96).coerceIn(49, 160)
        private val cellWidth = intent.getIntExtra("cellWidth", 90)
        private var count = 0
        private var renderer: HomeWidgetViews? = null
        private var lastSnapshot: String? = null

        override fun onCreate() = onDataSetChanged()

        override fun onDataSetChanged() {
            val prefs = HomeStatusWidget.prefs(this@HomeRosterRows)
            val raw = prefs.getString("snapshot", null)
            if (raw == lastSnapshot && renderer != null) return
            lastSnapshot = raw
            val snapshot = HomeStatusWidget.parse(raw) ?: JSONObject()
            val agents = if (snapshot.optString("state") == "online") snapshot.optJSONArray("roster") else null
            count = agents?.length() ?: 0
            renderer = HomeWidgetViews(this@HomeRosterRows, 0, snapshot, JSONObject())
        }

        override fun onDestroy() {
            renderer = null
        }

        override fun getCount(): Int {
            // The system may fetch collection items from a reused factory.
            onDataSetChanged()
            return count
        }
        override fun getViewAt(position: Int): RemoteViews? = renderer?.rosterCell(position, rowHeight, cellWidth)
        override fun getLoadingView() = RemoteViews(packageName, R.layout.home_widget_roster_row).apply {
            setInt(R.id.widget_roster_row, "setMinimumHeight",
                (rowHeight * resources.displayMetrics.density).toInt())
        }
        override fun getViewTypeCount() = 1
        override fun getItemId(position: Int) = position.toLong()
        override fun hasStableIds() = false
    }
}
