package com.apex.vaulty.vaulty

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver
import java.util.TimeZone
import org.json.JSONArray

/**
 * Moves the waiting reminders when the phone changes time zone, so one set for
 * 9 in the morning comes at 9 wherever the phone is, even if nobody opens
 * Vaulty after a flight. When it is opened, `NotificationService` does the same.
 *
 * Android holds an alarm as a moment, but flutter_local_notifications also
 * keeps the date, the time and the zone it was set for, to bring reminders back
 * after a restart. So this changes the zone, and has the plugin do what it does
 * after a restart. A reminder whose time has just gone by comes right away.
 *
 * The names below are the plugin's own; test/time_zone_test.dart fails if a new
 * version changes them.
 */
class TimeZoneReceiver : BroadcastReceiver() {
    companion object {
        private const val TAG = "VaultyTimeZone"
        private const val STORE = "scheduled_notifications"
        private const val ZONE = "timeZoneName"
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_TIMEZONE_CHANGED) return
        try {
            // Intent.EXTRA_TIMEZONE, which only has a name since Android 11.
            val zone = intent.getStringExtra("time-zone") ?: TimeZone.getDefault().id
            val store = context.getSharedPreferences(STORE, Context.MODE_PRIVATE)
            val waiting = JSONArray(store.getString(STORE, null) ?: return)
            for (i in 0 until waiting.length()) {
                val reminder = waiting.getJSONObject(i)
                if (reminder.has(ZONE)) reminder.put(ZONE, zone)
            }
            store.edit().putString(STORE, waiting.toString()).apply()
            ScheduledNotificationBootReceiver().onReceive(context, Intent(Intent.ACTION_MY_PACKAGE_REPLACED))
        } catch (e: Exception) {
            // They still come, at the old zone's hour, until Vaulty is opened.
            Log.w(TAG, "Reminders not moved to the new time zone", e)
        }
    }
}
