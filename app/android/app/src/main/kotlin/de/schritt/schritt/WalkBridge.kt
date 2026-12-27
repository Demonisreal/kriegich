package de.schritt.schritt

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.Uri
import android.provider.Settings
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.concurrent.Executors

class WalkBridge(activity: ComponentActivity) {
    companion object {
        // einer für alle, sonst liest und löscht einer dieselbe Datei
        private val worker = Executors.newSingleThreadExecutor()
        private const val MOST_BYTES = 5_000_001
    }

    private class AnyFile : ActivityResultContracts.OpenDocument() {
        override fun createIntent(context: Context, input: Array<String>) =
            super.createIntent(context, input).addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_LOCAL_ONLY, true)
    }

    private val app by lazy { activity.applicationContext }
    private val folder by lazy { WalkService.folder(app) }
    private var asking: MethodChannel.Result? = null
    private var picking: MethodChannel.Result? = null
    private val asker = activity.registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        asking?.success(state())
        asking = null
    }
    private val picker = activity.registerForActivityResult(AnyFile()) { uri ->
        val reply = picking ?: return@registerForActivityResult
        picking = null
        if (uri == null) reply.success(null) else work(reply) { fetch(uri) }
    }
    private val open: (Intent) -> Unit = activity::startActivity
    private var channel: MethodChannel? = null
    private val tell: () -> Unit = { channel?.invokeMethod("changed", null) }
    private val spots by lazy {
        Spots(app) { channel?.invokeMethod("spot", doubleArrayOf(it.latitude, it.longitude, it.accuracy.toDouble())) }
    }

    fun attach(messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, "schritt/walk").apply { setMethodCallHandler(::answer) }
        WalkService.listener = tell
    }

    fun detach() {
        channel = null
        spots.stop()
        // eine neue Activity kann sich schon angemeldet haben
        if (WalkService.listener === tell) WalkService.listener = null
    }

    private fun answer(call: MethodCall, reply: MethodChannel.Result) {
        when (call.method) {
            "state" -> reply.success(state())
            "ask" -> {
                asking?.success(state())
                asking = reply
                try {
                    asker.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
                } catch (e: RuntimeException) {
                    // Flutter antwortet dann selbst, ein zweites Mal darf es keine Antwort geben
                    asking = null
                    throw e
                }
            }
            "openLocation" -> {
                open(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
                reply.success(null)
            }
            "start" -> WalkService.launch(app, call.arguments as String) { reply.success(it) }
            "stop" -> WalkService.current?.finish { reply.success(null) } ?: reply.success(null)
            "running" -> reply.success(running().orEmpty())
            "found" -> reply.success(WalkService.current?.found ?: false)
            "spots" -> {
                spots.start(fine = allowed(Manifest.permission.ACCESS_FINE_LOCATION))
                reply.success(null)
            }
            "spotsEnd" -> {
                spots.stop()
                reply.success(null)
            }
            "failing" -> reply.success(WalkService.current?.failing ?: false)
            "pending" -> work(reply) { folder.pending(::running) }
            "read" -> work(reply) {
                // ohne den alten Schlüssel ist nichts mehr zu holen, ein neuer hülfe nicht
                WalkFile(folder.raw(call.arguments as String), storedWalkKey() ?: throw Unreadable()).rows()
            }
            "drop" -> work(reply) { folder.drop(call.arguments as String) }
            "streets" -> work(reply) { folder.streets() }
            "pickStreets" -> {
                picking?.success(null)
                picking = reply
                try {
                    picker.launch(arrayOf("*/*"))
                } catch (e: RuntimeException) {
                    picking = null
                    throw e
                }
            }
            "saveStreets" -> work(reply) { folder.saveStreets(call.arguments as ByteArray) }
            "dropStreets" -> work(reply) { folder.dropStreets() }
            else -> reply.notImplemented()
        }
    }

    private fun running() = WalkService.current?.id

    private fun allowed(right: String) = app.checkSelfPermission(right) == PackageManager.PERMISSION_GRANTED

    private fun state() = walkRight(
        fine = allowed(Manifest.permission.ACCESS_FINE_LOCATION),
        coarse = allowed(Manifest.permission.ACCESS_COARSE_LOCATION),
        on = app.getSystemService(LocationManager::class.java).isLocationEnabled,
    )

    private fun fetch(uri: Uri): ByteArray =
        (app.contentResolver.openInputStream(uri) ?: throw IOException()).use { atMost(it, MOST_BYTES) }

    private fun work(reply: MethodChannel.Result, job: () -> Any?) = worker.execute {
        try {
            val done = job().takeUnless { it == Unit }
            app.mainExecutor.execute { reply.success(done) }
        } catch (e: Unreadable) {
            app.mainExecutor.execute { reply.error("unreadable", null, null) }
        } catch (e: Exception) {
            // die Meldung nennt Datei und Adresse
            Log.w("schritt", "Wege: ${e.javaClass.simpleName}")
            app.mainExecutor.execute { reply.error("failed", null, null) }
        }
    }
}

internal fun walkRight(fine: Boolean, coarse: Boolean, on: Boolean) = when {
    !fine && !coarse -> "denied"
    !on -> "off"
    !fine -> "coarse"
    else -> "ready"
}
