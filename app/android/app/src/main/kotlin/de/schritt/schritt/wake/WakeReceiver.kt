package de.schritt.schritt.wake

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

class WakeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        // der Handler kommt manchmal nach dem Alarm, sonst gälte ein abgelaufenes Klingeln noch als laufend
        runCatching { RingService.current?.step() }
            .onFailure { Log.e("schritt", "Phase nicht gewechselt: ${it.javaClass.simpleName}") }
        if (intent.action == WakePlan.NEXT) next(context, intent.getLongExtra("atMs", 0))
        else fire(context, WakePlan.readSlot(intent))
    }

    private fun next(context: Context, atMs: Long) {
        if (WakePlan.ring(context)?.slot?.atMs != atMs) return
        WakePlan.cleanup(context)
        WakePlan.armRelay(context)
    }

    private fun fire(context: Context, slot: WakePlan.Slot) {
        // eben erst ausgemacht, da war sein Alarm schon unterwegs
        if (WakePlan.isOff(context, slot)) return armNext(context)
        RingService.current?.giveWay(slot.atMs)
        val now = System.currentTimeMillis()
        val old = Guard.tooOld(slot, now)
        val running = WakePlan.running(context, now)
        if (!old && running != null && slot.outranks(running.slot) && RingService.current?.takeOver(slot) == true) {
            armNext(context, begun = true)
            return
        }
        if (old || running != null && !slot.outranks(running.slot)) {
            Log.i("schritt", "Wecker ${slot.alarmId} übersprungen, ${if (old) "Termin zu alt" else "es klingelt schon"}")
            try {
                WakePlan.cleanup(context)
            } finally {
                armNext(context)
            }
            return
        }
        // Markierung zuerst: armNext stellt daraus 7109, auch wenn der Dienst nie startet
        val ring = try {
            WakePlan.begin(context, slot, now, now)
        } finally {
            armNext(context, begun = true)
        }
        RingService.launch(context, ring)
    }

    private fun armNext(context: Context, begun: Boolean = false) {
        runCatching { WakePlan.armNext(context, begun) }
            .onFailure { Log.e("schritt", "nächster Wecker nicht gestellt: ${it.javaClass.simpleName}") }
    }
}
