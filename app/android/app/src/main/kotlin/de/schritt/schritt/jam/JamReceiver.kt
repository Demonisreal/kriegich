package de.schritt.schritt.jam

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import kotlin.concurrent.thread

class JamReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        val hold = goAsync()
        thread(name = "stau") {
            try {
                JamPlan(PhoneDesk(app)).wake(readCarry(intent))
                JamBridge.changed(app)
            } catch (e: Exception) {
                Log.e("schritt", "Stau nicht neu gestellt: ${e.javaClass.simpleName}")
            } finally {
                hold.finish()
            }
        }
    }
}
