package de.schritt.schritt.cook

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.RingtoneManager
import android.net.Uri
import android.provider.Settings
import de.schritt.schritt.MainActivity
import de.schritt.schritt.R
import de.schritt.schritt.alarmsThroughDnd
import de.schritt.schritt.cook.CookGuard.Timer
import de.schritt.schritt.cook.CookPlan.Pots

object CookNotes {
    // groß, denn _past in notifier.dart räumt kleine Nummern weg
    private const val COOK = 1_000_007_401

    private fun notes(context: Context) = context.getSystemService(NotificationManager::class.java)

    private fun channels(context: Context) {
        val loud = NotificationChannel("cook", "Kochtimer", NotificationManager.IMPORTANCE_HIGH)
        loud.setSound(
            RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION),
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build(),
        )
        loud.enableVibration(true)
        val calm = NotificationChannel("cook_quiet", "Kochtimer ohne Ton", NotificationManager.IMPORTANCE_LOW)
        calm.setSound(null, null)
        calm.enableVibration(false)
        for (channel in listOf(loud, calm)) channel.lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        notes(context).createNotificationChannels(listOf(loud, calm))
    }

    // was den Timer stumm macht; die Namen kennt auch bells.dart
    fun mute(context: Context): List<String> {
        channels(context)
        val channel = notes(context).getNotificationChannel("cook")
        return mute(
            shown = notes(context).areNotificationsEnabled(),
            sounds = channel.importance >= NotificationManager.IMPORTANCE_DEFAULT && channel.sound != null,
            volume = context.getSystemService(AudioManager::class.java).getStreamVolume(AudioManager.STREAM_ALARM),
            alarms = alarmsThroughDnd(context),
        )
    }

    internal fun mute(shown: Boolean, sounds: Boolean, volume: Int, alarms: Boolean?) = listOfNotNull(
        if (!shown) "notes" else "channel".takeIf { !sounds },
        "volume".takeIf { volume == 0 },
        when (alarms) {
            true -> null
            false -> "dnd"
            null -> "dndUnsure"
        },
    )

    fun settings(context: Context, why: String): Intent = when (why) {
        "notes" -> Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
        "channel" -> Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
            .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
            .putExtra(Settings.EXTRA_CHANNEL_ID, "cook")
        "volume" -> Intent(Settings.ACTION_SOUND_SETTINGS)
        else -> Intent(Settings.ACTION_ZEN_MODE_PRIORITY_SETTINGS)
    }

    internal fun title(timer: Timer, now: Long): String = when (val late = CookGuard.lateMin(timer, now)) {
        in 0L..5L -> "Die Zeit für ${timer.name} ist um"
        in 6L..119L -> "Die Zeit für ${timer.name} war vor $late Minuten um"
        else -> "Die Zeit für ${timer.name} war vor ${late / 60} Stunden um"
    }

    internal fun text(timer: Timer, pots: Pots) = listOfNotNull(
        "Platte aus.".takeIf { timer.id in pots.off },
        pots.next[timer.id]?.let { "Als Nächstes: $it" },
    ).joinToString(" ")

    fun post(context: Context, timer: Timer, pots: Pots, now: Long, loud: Boolean) {
        val note = build(context, if (loud) "cook" else "cook_quiet", title(timer, now), text(timer, pots))
            .addAction(action(context, 7403, CookPlan.DONE, "Fertig", timer.id))
            .addAction(action(context, 7404, CookPlan.LONGER, "5 Minuten länger", timer.id))
        notes(context).notify(timer.id, COOK, note.build())
    }

    fun missed(context: Context, timer: Timer, now: Long) = notes(context).notify(
        timer.id, COOK,
        build(context, "cook_quiet", title(timer, now), "Schau bitte nach Herd und Ofen.").build(),
    )

    fun cancel(context: Context, id: String) = notes(context).cancel(id, COOK)

    private fun build(context: Context, channel: String, title: String, text: String): Notification.Builder {
        channels(context)
        return Notification.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_stat_schritt)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(Notification.BigTextStyle().bigText(text))
            .setCategory(Notification.CATEGORY_ALARM)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setAutoCancel(true)
            .setContentIntent(open(context))
    }

    // Aktion und Schlüssel wie bei flutter_local_notifications, dann kommt der Tipp in Dart als cookPayload an
    private fun open(context: Context) = PendingIntent.getActivity(
        context, 7402,
        Intent(context, MainActivity::class.java)
            .setAction("SELECT_NOTIFICATION")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra("payload", "kochen"),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    private fun action(context: Context, code: Int, what: String, label: String, id: String) =
        Notification.Action.Builder(
            null, label,
            PendingIntent.getBroadcast(
                context, code, Intent(context, CookReceiver::class.java).setAction(what).putExtra("id", id)
                    // sonst teilten sich zwei Timer denselben Knopf
                    .setData(Uri.fromParts("kochen", id, null)),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            ),
        ).build()
}
