package de.schritt.schritt.work

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Process
import android.util.Log
import de.schritt.schritt.work.WorkPlan.Chosen
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

object WorkBridge {
    const val CHANGED = "de.schritt.schritt.work.CHANGED"
    const val GONE = "de.schritt.schritt.work.GONE"
    private const val LEAVE_MS = 2000L

    private val main = Handler(Looper.getMainLooper())
    private var app: MethodChannel? = null
    private var screen: IBinder? = null

    val open get() = screen?.isBinderAlive == true

    fun attach(activity: Activity, messenger: BinaryMessenger) {
        val channel = MethodChannel(messenger, "schritt/work")
        app = channel
        val context = activity.applicationContext
        channel.setMethodCallHandler { call, reply ->
            when (call.method) {
                "start" -> {
                    val chosen = Chosen(
                        call.argument("leadMin") ?: -1, call.argument("minutes") ?: -1, call.argument("gapMin") ?: -1,
                    )
                    reply.success(WorkPlan.start(context, call.argument<String>("id").orEmpty(), chosen))
                }
                "state" -> reply.success(WorkPlan.state(context))
                "open" -> reply.success(WorkPlan.open(context, call.arguments as String))
                "stop" -> reply.success(WorkPlan.stop(context, call.arguments as String, told = false))
                "ack" -> {
                    WorkPlan.ack(context, call.arguments as String)
                    reply.success(null)
                }
                else -> reply.notImplemented()
            }
        }
    }

    fun answer(context: Context, method: String, id: String, extras: Bundle): Any? = when (method) {
        "now" -> WorkPlan.now(context)
        "shot" -> {
            val photo = extras.getString("photo")
            val last = extras.getByteArray("last")
            photo != null && last != null && WorkPlan.shot(context, id, photo, last, told = true)
        }
        "miss" -> WorkPlan.miss(context, id)
        "skip" -> WorkPlan.skip(context, id, told = true)
        "over" -> WorkPlan.over(context, id, told = true)
        "stop" -> WorkPlan.stop(context, id, told = true)
        "shown" -> {
            shown(extras.getBinder("token"), extras.getBoolean("open"))
            null
        }
        else -> throw IllegalArgumentException(method)
    }

    private fun shown(token: IBinder?, open: Boolean) {
        if (open) {
            screen = token
            runCatching { token?.linkToDeath({ main.post { left(token) } }, 0) }
            WorkService.current?.post(quiet = true)
        } else {
            left(token)
        }
    }

    private fun left(token: IBinder?) {
        if (token != screen) return
        screen = null
        WorkService.current?.post(quiet = false)
    }

    fun changed(context: Context, id: String) {
        app?.invokeMethod("changed", null)
        if (open) send(context, CHANGED, id)
    }

    fun gone(context: Context, id: String, told: Boolean) {
        app?.invokeMethod("changed", null)
        if (told) return
        send(context, GONE, id)
        val page = screen ?: return
        main.postDelayed({ if (page.isBinderAlive) kill(context) }, LEAVE_MS)
    }

    private fun kill(context: Context) {
        val pid = context.getSystemService(ActivityManager::class.java).runningAppProcesses
            ?.find { it.processName == "${context.packageName}:work" }?.pid ?: return
        Log.w("schritt", "Foto-Seite hängt, wird beendet")
        Process.killProcess(pid)
    }

    private fun send(context: Context, what: String, id: String) = context.sendBroadcast(
        Intent(what).setPackage(context.packageName).addFlags(Intent.FLAG_RECEIVER_FOREGROUND).putExtra("id", id)
    )
}
