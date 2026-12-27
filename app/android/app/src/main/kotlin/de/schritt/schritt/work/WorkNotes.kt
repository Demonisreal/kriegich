package de.schritt.schritt.work

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import de.schritt.schritt.R
import de.schritt.schritt.wake.Guard.clock
import de.schritt.schritt.work.WorkGuard.Stand
import de.schritt.schritt.work.WorkPlan.Work
import java.time.ZoneId

object WorkNotes {
    const val CALM = 7020
    const val RING = 7021

    private fun notes(context: Context) = context.getSystemService(NotificationManager::class.java)

    fun screen(context: Context): Intent =
        Intent(context, WorkActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

    fun shown(context: Context): Boolean {
        channels(context)
        return notes(context).areNotificationsEnabled() &&
            notes(context).getNotificationChannel("work")?.importance != NotificationManager.IMPORTANCE_NONE
    }

    fun heard(context: Context) = shown(context) || Settings.canDrawOverlays(context)

    private fun channels(context: Context) {
        val loud = NotificationChannel("work", "Aufräum-Runde", NotificationManager.IMPORTANCE_HIGH)
        val calm = NotificationChannel("work_quiet", "Laufende Runde", NotificationManager.IMPORTANCE_LOW)
        for (channel in listOf(loud, calm)) {
            channel.setSound(null, null)
            channel.enableVibration(false)
            channel.lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        }
        notes(context).createNotificationChannels(listOf(loud, calm))
    }

    internal fun words(work: Work, now: Long, zone: ZoneId): Pair<String, String> = when (WorkGuard.stand(work, now)) {
        Stand.WAITS -> "Aufräumen ab ${clock(work.dueAt, zone)}" to "Du kannst auch früher anfangen."
        Stand.CALM -> "Aufräumen bis ${clock(work.endAt ?: work.dueAt, zone)}" to
            if (work.dueAt == work.endAt) "Dann ist Schluss." else "Nächstes Foto um ${clock(work.dueAt, zone)}."
        Stand.START -> "Zeit zum Aufräumen" to "Mach ein Foto, wie es jetzt aussieht."
        Stand.PHOTO -> "Zeit für ein Foto" to "Eine Kleinigkeit reicht."
        Stand.END -> "Die Zeit ist um" to "Du kannst aufhören."
    }

    fun wait(context: Context, work: Work, now: Long) {
        channels(context)
        notes(context).notify(CALM, build(context, "work_quiet", work, now).setGroup("runde").build())
    }

    fun clear(context: Context) {
        notes(context).cancel(CALM)
        notes(context).cancel(RING)
    }

    fun ring(context: Context, work: Work, now: Long, quiet: Boolean, open: Boolean): Notification {
        channels(context)
        val note = build(context, "work", work, now)
            .setCategory(Notification.CATEGORY_ALARM)
            .setGroup("runde")
            .setOnlyAlertOnce(quiet)
            .setDeleteIntent(tap(context, 7122, WorkPlan.REPOST, work.id))
        if (Build.VERSION.SDK_INT >= 31) note.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        if (open) note.setGroupAlertBehavior(Notification.GROUP_ALERT_SUMMARY)
        else note.setFullScreenIntent(photo(context), true)
        return note.build()
    }

    fun empty(context: Context): Notification {
        channels(context)
        return Notification.Builder(context, "work_quiet")
            .setSmallIcon(R.drawable.ic_stat_schritt)
            .setContentTitle("Runde vorbei")
            .build()
    }

    private fun build(context: Context, channel: String, work: Work, now: Long): Notification.Builder {
        val (title, text) = words(work, now, ZoneId.systemDefault())
        val photo = Notification.Action.Builder(null, "Foto machen", photo(context)).build()
        val note = Notification.Builder(context, channel)
            .setSmallIcon(R.drawable.ic_stat_schritt)
            .setContentTitle(title)
            .setContentText(text)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setContentIntent(photo(context))
        return if (WorkGuard.stand(work, now) == Stand.END) {
            note.addAction(action(context, 7123, WorkPlan.OVER, "Ausmachen", work.id)).addAction(photo)
        } else {
            note.addAction(photo).addAction(action(context, 7121, WorkPlan.STOP, "Aufhören", work.id))
        }
    }

    private fun photo(context: Context) =
        PendingIntent.getActivity(context, 7120, screen(context), PendingIntent.FLAG_IMMUTABLE)

    private fun action(context: Context, code: Int, what: String, label: String, id: String) =
        Notification.Action.Builder(null, label, tap(context, code, what, id)).build()

    private fun tap(context: Context, code: Int, what: String, id: String) = PendingIntent.getBroadcast(
        context, code, Intent(context, WorkReceiver::class.java).setAction(what).putExtra("id", id),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}
