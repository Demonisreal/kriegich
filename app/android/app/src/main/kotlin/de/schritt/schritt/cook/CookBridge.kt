package de.schritt.schritt.cook

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

object CookBridge {
    private val main = Handler(Looper.getMainLooper())
    private var app: MethodChannel? = null

    fun attach(activity: Activity, messenger: BinaryMessenger) {
        val channel = MethodChannel(messenger, "schritt/cook")
        app = channel
        val context = activity.applicationContext
        channel.setMethodCallHandler { call, reply ->
            when (call.method) {
                "ends" -> reply.success(CookPlan.ends(context))
                "start" -> reply.success(
                    CookPlan.start(
                        context, call.argument<String>("id")!!, call.argument<String>("name")!!,
                        call.argument<Int>("minutes")!!, call.argument<Boolean>("off")!!,
                    )
                )
                "longer" -> reply.success(CookPlan.longer(context, call.arguments as String))
                "stop" -> reply.success(CookPlan.stop(context, call.arguments<List<String>>()!!))
                "then" -> {
                    CookPlan.then(context, call.arguments<Map<String, String>>()!!)
                    reply.success(null)
                }
                "clear" -> {
                    CookPlan.clear(context)
                    reply.success(null)
                }
                "mute" -> reply.success(CookNotes.mute(context))
                "settings" -> {
                    try {
                        activity.startActivity(CookNotes.settings(context, call.arguments as String))
                    } catch (e: ActivityNotFoundException) {
                        activity.startActivity(Intent(Settings.ACTION_SOUND_SETTINGS))
                    }
                    reply.success(null)
                }
                else -> reply.notImplemented()
            }
        }
    }

    fun changed() {
        main.post { app?.invokeMethod("changed", null) }
    }
}
