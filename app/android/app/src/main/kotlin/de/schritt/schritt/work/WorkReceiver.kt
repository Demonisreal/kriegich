package de.schritt.schritt.work

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

class WorkReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getStringExtra("id").orEmpty()
        runCatching {
            when (intent.action) {
                WorkPlan.STOP -> WorkPlan.stop(context, id, told = false)
                WorkPlan.OVER -> WorkPlan.over(context, id, told = false)
                WorkPlan.REPOST -> WorkService.current?.post(quiet = true)
                else -> WorkPlan.ring(context)
            }
        }.onFailure {
            Log.e("schritt", "Runde beendet, ${intent.action} gescheitert: ${it.javaClass.simpleName}")
            runCatching { WorkPlan.giveWay(context) }
        }
    }
}
