package de.schritt.schritt.wake

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import org.json.JSONException

class WakeBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        try {
            if (!RingService.alive) resume(context)
        } catch (e: JSONException) {
            Log.e("schritt", "Klingelplan nach dem Start unlesbar")
        } finally {
            // unlesbarer Plan: die App stellt beim nächsten Öffnen einen neuen
            runCatching { WakePlan.armNext(context) }
                .onFailure { Log.e("schritt", "nächster Wecker nicht gestellt: ${it.javaClass.simpleName}") }
        }
    }

    private fun resume(context: Context) {
        val now = System.currentTimeMillis()
        val last = WakePlan.ring(context)
        val missed = Guard.missed(last, WakePlan.slots(context), now)
        val ring = when {
            missed != null -> WakePlan.begin(context, missed, missed.atMs, if (missed.count > 1) now else missed.atMs)
            last != null && last.own(now) != Guard.Phase.Over -> last
            else -> return WakePlan.cleanup(context)
        }
        Log.i("schritt", "Wecker ${ring.slot.alarmId} klingelt nach dem Start weiter")
        RingService.launch(context, ring)
    }
}
