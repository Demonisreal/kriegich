package de.schritt.schritt.work

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import de.schritt.schritt.work.WorkPlan.Chosen
import de.schritt.schritt.work.WorkPlan.Work

// stellt eine Runde auf die Sekunde genau, damit sie sich ohne Dart und ohne Kamera prüfen lässt
class DebugWorkReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val now = System.currentTimeMillis()
        val id = "debug"
        when (val what = intent.getStringExtra("do")) {
            "start" -> {
                val lead = intent.getIntExtra("lead", 15)
                val chosen = Chosen(lead, intent.getIntExtra("minutes", 30), intent.getIntExtra("gap", 5))
                Log.i("schritt", "Debug-Runde start: ${WorkPlan.start(context, id, chosen)}")
            }
            "set" -> {
                val dueAt = intent.getLongExtra("due", now)
                val boot = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, 0)
                val work = Work(
                    id, dueAt, 30, intent.getIntExtra("gap", 5), dueAt, intent.getLongExtra("end", 0).takeIf { it > 0 },
                    shots = 2, first = "work/a.jpg", latest = "work/b.jpg",
                    clock = now - SystemClock.elapsedRealtime(), boot = boot,
                )
                WorkPlan.keep(context, work, now)
                WorkNotes.wait(context, work, now)
                Log.i("schritt", "Debug-Runde set")
            }
            "shot" -> Log.i("schritt", "Debug-Runde shot: ${WorkPlan.shot(context, id, "work/c.jpg", ByteArray(0), told = false)}")
            "skip" -> Log.i("schritt", "Debug-Runde skip: ${WorkPlan.skip(context, id, told = false)}")
            "over" -> Log.i("schritt", "Debug-Runde over: ${WorkPlan.over(context, id, told = false)}")
            "stop" -> Log.i("schritt", "Debug-Runde stop: ${WorkPlan.stop(context, id, told = false)}")
            "open" -> Log.i("schritt", "Debug-Runde open: ${WorkPlan.open(context, id)}")
            "state" -> Log.i("schritt", "Debug-Runde state: ${WorkPlan.state(context)}")
            else -> Log.w("schritt", "Debug-Runde kennt $what nicht")
        }
    }
}
