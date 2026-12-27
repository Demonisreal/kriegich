package de.schritt.schritt.cook

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import kotlin.concurrent.thread

class CookReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        val hold = goAsync()
        thread(name = "kochen") {
            try {
                val id = intent.getStringExtra("id")
                when (intent.action) {
                    CookPlan.DONE -> id?.let { CookPlan.done(app, it) }
                    CookPlan.LONGER -> id?.let { CookPlan.longer(app, it) }
                    else -> CookPlan.ring(app)
                }
            } catch (e: Exception) {
                Log.e("schritt", "Kochtimer hängt: ${e.javaClass.simpleName}")
            } finally {
                CookBridge.changed()
                hold.finish()
            }
        }
    }
}
