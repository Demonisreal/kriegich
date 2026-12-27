package de.schritt.schritt.jam

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import de.schritt.schritt.MainActivity
import de.schritt.schritt.R
import java.time.ZoneId

object JamNotes {
    // groß, denn _past in notifier.dart räumt im Kanal „trips“ kleine Nummern weg
    private const val JAM = 1_000_007_301

    private fun notes(context: Context) = context.getSystemService(NotificationManager::class.java)

    fun post(context: Context, note: Note, now: Long) {
        // derselbe Kanal wie in trip_pings.dart, wer zuerst kommt, legt ihn an
        notes(context).createNotificationChannel(
            NotificationChannel("trips", "Losgehen", NotificationManager.IMPORTANCE_DEFAULT).apply { enableVibration(true) }
        )
        val (title, text) = Jam.text(note, ZoneId.systemDefault())
        notes(context).notify(
            note.tripId, JAM,
            Notification.Builder(context, "trips")
                .setSmallIcon(R.drawable.ic_stat_schritt)
                .setContentTitle(title)
                .setContentText(text)
                .setStyle(Notification.BigTextStyle().bigText(text))
                .setAutoCancel(true)
                .setTimeoutAfter(note.atMs - now)
                .setContentIntent(open(context, note.tripId))
                .build(),
        )
    }

    fun cancel(context: Context, tripId: String) = notes(context).cancel(tripId, JAM)

    // Aktion und Schlüssel wie bei flutter_local_notifications, dann kommt der Tipp in Dart als tripPayload an
    private fun open(context: Context, tripId: String) = PendingIntent.getActivity(
        context, tripId.hashCode(),
        Intent(context, MainActivity::class.java)
            .setAction("SELECT_NOTIFICATION")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .putExtra("payload", "trip:$tripId"),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}
