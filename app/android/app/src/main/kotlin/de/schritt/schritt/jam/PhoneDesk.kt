package de.schritt.schritt.jam

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import de.schritt.schritt.cook.CookPlan
import de.schritt.schritt.fileKey
import de.schritt.schritt.intakeTimes
import de.schritt.schritt.wake.Guard
import de.schritt.schritt.wake.WakePlan
import de.schritt.schritt.work.WorkGuard
import de.schritt.schritt.work.WorkPlan
import de.schritt.schritt.work.WorkService
import java.io.File

class PhoneDesk(private val context: Context) : JamDesk {
    private val file = JamFile(File(context.noBackupFilesDir, "stau")) { fileKey("stau") }

    override fun now() = System.currentTimeMillis()

    override fun read() = file.read()

    override fun write(trips: List<Trip>) = file.write(trips)

    // was sich nicht lesen lässt, hält hier nichts auf
    private fun times(read: () -> List<Long>) = runCatching(read).getOrDefault(emptyList())

    private fun slots() = times { WakePlan.slots(context).map { it.atMs } }

    // nicht WorkPlan.live, das beendet eine alte Runde
    override fun bells() = slots() + times {
        val work = context.getSharedPreferences("work_plan", Context.MODE_PRIVATE).getString("work", null)
        listOfNotNull(work?.let { WorkGuard.alarmMs(WorkPlan.readWork(it), now()) })
    } + times { listOfNotNull(CookPlan.nextMs(context)) }

    override fun quota() = slots().map { it - Guard.LOCK_MS } + times { intakeTimes(context) }

    override fun ringing() = runCatching { WakePlan.running(context) != null }.getOrDefault(false) || WorkService.alive

    override fun fetch(roads: List<String>) = JamFetch().reports(roads)

    override fun post(note: Note) = JamNotes.post(context, note, now())

    override fun cancel(tripId: String) = JamNotes.cancel(context, tripId)

    override fun arm(atMs: Long?, carry: Carry) {
        set(7301, atMs, carry)
        set(7302, null, Carry())
    }

    override fun again(atMs: Long, carry: Carry) = set(7302, atMs, carry)

    private fun set(code: Int, atMs: Long?, carry: Carry) {
        val alarms = context.getSystemService(AlarmManager::class.java)
        val fire = Intent(context, JamReceiver::class.java).setAction(DUE).putExtra("tries", carry.tries).putExtra("said", carry.said)
        carry.note?.let { fire.putExtra("id", it.tripId).putExtra("leaveMs", it.leaveMs).putExtra("atMs", it.atMs) }
        val due = PendingIntent.getBroadcast(
            context, code, fire, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        when {
            atMs == null -> alarms.cancel(due)
            Build.VERSION.SDK_INT >= 31 && !alarms.canScheduleExactAlarms() ->
                alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMs, due)
            else -> alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMs, due)
        }
    }

    companion object {
        private const val DUE = "de.schritt.schritt.jam.DUE"
    }
}

// nach dem Einschalten und nach einem Update steht nichts davon da
internal fun readCarry(intent: Intent) = Carry(
    intent.getStringExtra("id")?.let {
        Note(it, Word.SOON, 0, intent.getLongExtra("leaveMs", 0), intent.getLongExtra("atMs", 0))
    },
    intent.getIntExtra("tries", 0),
    intent.getStringExtra("said"),
)
