package de.schritt.schritt.jam

import android.app.Activity
import android.content.Context
import android.util.Log
import de.schritt.schritt.MainActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

object JamBridge {
    private var channel: MethodChannel? = null

    fun attach(activity: Activity, messenger: BinaryMessenger) {
        val context = activity.applicationContext
        channel = MethodChannel(messenger, "schritt/jam").apply {
            setMethodCallHandler { call, reply ->
                when (call.method) {
                    "give" -> {
                        val ways = (call.arguments as List<*>).map { readWay(it as Map<*, *>) }
                        work(context, reply) { JamPlan(PhoneDesk(context)).give(ways) }
                    }
                    "state" -> work(context, reply) { state(JamPlan(PhoneDesk(context)).trips(), System.currentTimeMillis()) }
                    "look" -> {
                        val ids = (call.arguments as List<*>).map { it as String }
                        work(context, reply) { JamPlan(PhoneDesk(context)).look(ids) { MainActivity.front } }
                    }
                    else -> reply.notImplemented()
                }
            }
        }
    }

    fun changed(context: Context) = context.mainExecutor.execute { channel?.invokeMethod("changed", null) }

    private fun work(context: Context, reply: MethodChannel.Result, job: () -> Any?) {
        thread(name = "stau") {
            try {
                val done = job().takeUnless { it == Unit }
                context.mainExecutor.execute { reply.success(done) }
            } catch (e: Exception) {
                Log.w("schritt", "Stau: ${e.javaClass.simpleName}")
                context.mainExecutor.execute { reply.error("failed", null, null) }
            }
        }
    }
}

internal fun readWay(way: Map<*, *>) = Way(
    way["id"] as String,
    (way["leaveMs"] as Number).toLong(),
    (way["atMs"] as Number).toLong(),
    (way["roads"] as List<*>).map { it as String }.take(Jam.MOST_ROADS),
    readSpot(way["from"]),
    readSpot(way["to"]),
)

private fun readSpot(spot: Any?) = (spot as List<*>?)?.let { (lat, lon) -> Spot((lat as Number).toDouble(), (lon as Number).toDouble()) }

internal fun state(trips: List<Trip>, now: Long) = trips.map { trip ->
    mapOf(
        "id" to trip.way.id,
        "shift" to Jam.shift(trip, now),
        "untilMs" to Jam.until(trip),
        "minutes" to (trip.look?.minutes ?: 0),
        "roads" to trip.look?.roads.orEmpty(),
        "shut" to trip.look?.shut.orEmpty(),
        "vague" to trip.look?.vague.orEmpty(),
        "unsure" to trip.look?.unsure.orEmpty(),
        "seenMs" to trip.seenMs,
        "triedMs" to trip.triedMs,
    )
}
