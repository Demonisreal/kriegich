package de.schritt.schritt.wake

import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// eigene Engine mit ringMain, ohne DB und ohne Weg in die übrige App
class RingActivity : FlutterActivity() {
    companion object {
        private var front: RingActivity? = null

        // beim Übergang zur nächsten Reihe schließt sich der alte Bildschirm gerade, dann braucht es ein neues Vollbild
        val shown get() = front?.isFinishing == false

        // erst das erste Bild zählt, hängt Flutter vorher, muss das Banner her
        val drawn get() = shown && front?.painted == true
    }

    private val volumeKeys = setOf(KeyEvent.KEYCODE_VOLUME_UP, KeyEvent.KEYCODE_VOLUME_DOWN, KeyEvent.KEYCODE_VOLUME_MUTE)
    private var stopping = false
    private var painted = false
    private var listener: ((String) -> Unit)? = null

    // antwortet CameraX erst nach dem Abbau der Engine, stürzt der Prozess ab und mit ihm der Wecker
    override fun shouldDestroyEngineWithHost() = false

    override fun getDartEntrypointFunctionName() = "ringMain"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val wake = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "schritt/wake")
        wake.setMethodCallHandler { call, result ->
            when (call.method) {
                "ringing" -> {
                    runCatching { RingService.current?.step() }
                        .onFailure { Log.e("schritt", "Phase nicht gewechselt: ${it.javaClass.simpleName}") }
                    val ring = WakePlan.running(this)
                    val svc = RingService.current
                    result.success(
                        if (ring == null) null
                        else ring.toMap() + mapOf(
                            "escapeOpen" to (svc?.escapeOpen == true),
                            "emergencyLeft" to WakePlan.emergencyLeft(this),
                            "quietUntil" to svc?.quietUntil,
                        )
                    )
                    // schon vorbei, bevor der Bildschirm da war: „ended“ hat hier niemand gehört
                    if (ring == null) finish()
                }
                "stop" -> {
                    val svc = RingService.current
                    if (svc == null) finish()
                    if (svc?.rings(call.argument<Number>("atMs")?.toLong()) == false) {
                        // längst klingelt die nächste Reihe, die hat ihren eigenen Bildschirm
                        finish()
                        return@setMethodCallHandler result.success(true)
                    }
                    stopping = true
                    val stopped = svc?.stop(call.argument<String>("how")!!) == true
                    stopping = false
                    result.success(stopped)
                }
                else -> result.notImplemented()
            }
        }
        val svc = RingService.current
        if (svc == null) {
            finish()
            return
        }
        val own: (String) -> Unit = { event ->
            wake.invokeMethod(event, if (event == "phase") RingService.current?.quietUntil else null)
            if (event == "ended") {
                if (stopping) Handler(Looper.getMainLooper()).postDelayed({ finish() }, 1500) else finish()
            }
        }
        svc.listener = own
        listener = own
    }

    override fun dispatchKeyEvent(event: KeyEvent) =
        event.keyCode in volumeKeys || super.dispatchKeyEvent(event)

    override fun onStart() {
        super.onStart()
        front = this
        if (painted) RingService.current?.screenShown()
    }

    override fun onFlutterUiDisplayed() {
        super.onFlutterUiDisplayed()
        painted = true
        if (front === this) RingService.current?.screenShown()
    }

    override fun onStop() {
        if (front === this) {
            front = null
            if (!isFinishing) RingService.current?.screenLeft()
        }
        super.onStop()
    }

    override fun onDestroy() {
        RingService.current?.takeIf { it.listener === listener }?.listener = null
        val engine = flutterEngine
        super.onDestroy()
        engine?.let { Handler(Looper.getMainLooper()).postDelayed({ it.destroy() }, 10_000) }
    }
}
