package de.schritt.schritt.wake

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Log
import de.schritt.schritt.MainActivity
import de.schritt.schritt.R
import java.time.ZoneId

class WakePreReceiver : BroadcastReceiver() {
    companion object {
        private const val HEAD = 10
        private var lastTap = 0L

        // rest: klingelt noch, wenn Mika slot ausmacht
        fun post(context: Context, slot: WakePlan.Slot, rest: WakePlan.Slot?) {
            val zone = ZoneId.systemDefault()
            val label = Guard.offLabel(slot, System.currentTimeMillis(), zone)
            val note = note(context, slot).addAction(action(context, WakePlan.OFF, label, slot))
            if (rest != null) note.setContentText("Machst du ihn aus, klingelt noch ${Guard.name(rest, zone)}.")
            show(context, null, 7002, note)
        }

        private fun tag(slot: WakePlan.Slot) = "${slot.alarmId}/${slot.atMs}"

        // bleibt bis zu seiner Uhrzeit, sonst fiele ein Tipp im Halbschlaf niemandem auf
        private fun done(context: Context, slot: WakePlan.Slot, now: Long) {
            val zone = ZoneId.systemDefault()
            val note = note(context, slot)
                .setContentTitle("${Guard.title(slot, zone)} ist aus")
                .setContentText(Guard.rest(slot, WakePlan.slots(context), now, zone))
                .setTimeoutAfter(slot.atMs - now)
            // solange derselbe Wecker klingelt, nähme Guard.replan ihn gleich wieder heraus
            if (WakePlan.held(context, now).none { it.alarmId == slot.alarmId }) {
                note.addAction(action(context, WakePlan.ON, "Doch klingeln", slot))
            }
            show(context, tag(slot), 7005, note)
        }

        // nur was noch dasteht, Weggewischtes kommt nicht wieder
        fun refresh(context: Context, now: Long) {
            val notes = context.getSystemService(NotificationManager::class.java)
            val off = WakePlan.off(context, now)
            val (kids, others) = notes.activeNotifications.partition { it.id == 7005 }
            // weggewischt kann der Kopf allein stehen bleiben und sagte weiter „ist aus“
            for (head in others.filter { it.id == 7005 + HEAD && kids.none { kid -> kid.tag == it.tag } }) {
                notes.cancel(head.tag, head.id)
            }
            for (shown in kids) {
                val slot = off.find { tag(it) == shown.tag }
                if (slot == null) hide(context, shown.tag, 7005) else done(context, slot, now)
            }
        }

        // ohne eigene Gruppe mit Kopf legt Android sie mit den Erinnerungen zusammen, und der Knopf ist verdeckt
        private fun show(context: Context, tag: String?, id: Int, note: Notification.Builder) {
            val notes = context.getSystemService(NotificationManager::class.java)
            note.setGroup("wecker/$id/$tag")
            // zeigt jeder auf den anderen, kommt trotz hoher Wichtigkeit kein Banner
            notes.notify(tag, id, note.setGroupAlertBehavior(Notification.GROUP_ALERT_SUMMARY).build())
            val head = note.setGroupSummary(true).setGroupAlertBehavior(Notification.GROUP_ALERT_CHILDREN)
            notes.notify(tag, id + HEAD, head.build())
        }

        private fun hide(context: Context, tag: String?, id: Int) {
            val notes = context.getSystemService(NotificationManager::class.java)
            notes.cancel(tag, id)
            notes.cancel(tag, id + HEAD)
        }

        // wer den alten Kanal leiser oder aus gestellt hat, behält das
        internal fun importance(old: Int?) =
            if (old == null || old == NotificationManager.IMPORTANCE_DEFAULT) NotificationManager.IMPORTANCE_HIGH else old

        // hoch wie die Medikamente, sonst steht sie unter ihnen; anheben lässt sich ein vorhandener Kanal nicht
        private fun channel(context: Context) {
            val notes = context.getSystemService(NotificationManager::class.java)
            val old = notes.getNotificationChannel("wake_pre")
            notes.createNotificationChannel(
                NotificationChannel("wake_ahead", "Wecker vorab", importance(old?.importance)).apply {
                    setSound(null, null)
                    enableVibration(false)
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
            )
            if (old != null) notes.deleteNotificationChannel("wake_pre")
        }

        private fun note(context: Context, slot: WakePlan.Slot): Notification.Builder {
            channel(context)
            return Notification.Builder(context, "wake_ahead")
                .setSmallIcon(R.drawable.ic_stat_schritt)
                .setContentTitle(Guard.title(slot, ZoneId.systemDefault()))
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setOnlyAlertOnce(true)
                // vor den Medikamenten bei gleicher Wichtigkeit, ab Android 16 QPR2 zählt nur noch die Uhrzeit
                .setPriority(Notification.PRIORITY_MAX)
                .setContentIntent(open(context))
        }

        // Aktion und Schlüssel wie bei flutter_local_notifications, dann kommt der Tipp in Dart als wakePayload an
        private fun open(context: Context) = PendingIntent.getActivity(
            context, 7112,
            Intent(context, MainActivity::class.java)
                .setAction("SELECT_NOTIFICATION")
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra("payload", "wecker"),
            PendingIntent.FLAG_IMMUTABLE,
        )

        private fun action(context: Context, what: String, label: String, slot: WakePlan.Slot): Notification.Action {
            val tap = PendingIntent.getBroadcast(
                context, 7107,
                Intent(context, WakePreReceiver::class.java)
                    .setAction(what)
                    // mehrere ausgemachte stehen nebeneinander, jeder braucht seinen eigenen Knopf
                    .setData(Uri.fromParts("wecker", tag(slot), null))
                    .putExtra("atMs", slot.atMs)
                    .putExtra("alarmId", slot.alarmId),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            return Notification.Action.Builder(null, label, tap).build()
        }

        fun cancel(context: Context) {
            hide(context, null, 7002)
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        val atMs = intent.getLongExtra("atMs", 0)
        val alarmId = intent.getStringExtra("alarmId").orEmpty()
        runCatching {
            when (intent.action) {
                WakePlan.PRE -> WakePlan.armNext(context)
                WakePlan.OFF, WakePlan.ON -> {
                    val now = System.currentTimeMillis()
                    if (Guard.tapped(lastTap, now)) return
                    if (intent.action == WakePlan.OFF) {
                        done(context, WakePlan.turnOff(context, atMs, alarmId) ?: return, now)
                    } else if (!WakePlan.turnOn(context, atMs, alarmId)) return
                    lastTap = now
                }
            }
        }.onFailure { Log.e("schritt", "${intent.action} gescheitert: ${it.javaClass.simpleName}") }
    }
}
