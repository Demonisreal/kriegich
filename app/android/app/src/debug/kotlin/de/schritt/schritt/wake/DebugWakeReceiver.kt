package de.schritt.schritt.wake

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

// hängt einen Termin an den Klingelplan, damit sich der Wecker ohne Dart prüfen lässt
class DebugWakeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val slot = WakePlan.Slot(
            "debug",
            intent.getStringExtra("target").orEmpty(),
            intent.getLongExtra("at", 0),
            intent.getIntExtra("escape", 5),
            intent.getIntExtra("count", 1),
            intent.getIntExtra("gap", 5),
        )
        WakePlan.save(context, (WakePlan.slots(context) + slot).sortedBy { it.atMs })
        WakePlan.armNext(context)
    }
}
