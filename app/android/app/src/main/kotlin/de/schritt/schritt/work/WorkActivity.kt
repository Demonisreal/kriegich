package de.schritt.schritt.work

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Binder
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Log
import androidx.core.content.ContextCompat
import de.schritt.schritt.MainActivity
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class WorkActivity : FlutterActivity() {
    private val main = Handler(Looper.getMainLooper())
    private val line = Executors.newSingleThreadExecutor()
    private val token = Binder()
    private var channel: MethodChannel? = null
    private var id: String? = null
    private val news = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                Intent.ACTION_USER_PRESENT -> channel?.invokeMethod("unlocked", null)
                WorkBridge.CHANGED -> if (intent.getStringExtra("id") == id) channel?.invokeMethod("changed", null)
                WorkBridge.GONE -> if (id == null || intent.getStringExtra("id") == id) {
                    finish()
                    Process.killProcess(Process.myPid())
                }
            }
        }
    }

    override fun shouldDestroyEngineWithHost() = false

    override fun getDartEntrypointFunctionName() = "workMain"

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val wanted = IntentFilter(Intent.ACTION_USER_PRESENT).apply {
            addAction(WorkBridge.CHANGED)
            addAction(WorkBridge.GONE)
        }
        ContextCompat.registerReceiver(this, news, wanted, ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "schritt/work").apply {
            setMethodCallHandler(::pass)
        }
    }

    private fun pass(call: MethodCall, reply: MethodChannel.Result) {
        if (call.method == "result") {
            startActivity(
                Intent(this, MainActivity::class.java)
                    .setAction("SELECT_NOTIFICATION")
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra("payload", "runde")
            )
            finish()
            return reply.success(null)
        }
        val extras = Bundle()
        if (call.method == "shot") {
            extras.putString("photo", call.argument("photo"))
            extras.putByteArray("last", call.argument("last"))
        }
        val round = if (call.method == "shot") call.argument("id") else call.arguments as? String
        ask(call.method, round, extras) { answer ->
            if (answer == null) return@ask reply.error("work", call.method, null)
            @Suppress("DEPRECATION") val said = answer.getSerializable("answer")
            when (call.method) {
                "now" -> {
                    id = (said as? Map<*, *>)?.get("id") as? String
                    if (said == null) finish()
                }
                "stop" -> if (said == true) main.postDelayed({ finish() }, 1500)
            }
            reply.success(said)
        }
    }

    private fun ask(method: String, round: String?, extras: Bundle, then: (Bundle?) -> Unit) = line.execute {
        val answer = runCatching {
            contentResolver.call(Uri.parse("content://$packageName.work"), method, round, extras)
        }.onFailure { Log.e("schritt", "Runde antwortet nicht: ${it.javaClass.simpleName}") }.getOrNull()
        main.post { then(answer) }
    }

    private fun tell(open: Boolean) {
        val extras = Bundle().apply {
            putBoolean("open", open)
            putBinder("token", token)
        }
        ask("shown", null, extras) {}
    }

    override fun onStart() {
        super.onStart()
        tell(open = true)
        channel?.invokeMethod("changed", null)
    }

    override fun onStop() {
        tell(open = false)
        super.onStop()
    }

    override fun onDestroy() {
        unregisterReceiver(news)
        line.shutdown()
        channel = null
        val engine = flutterEngine
        super.onDestroy()
        engine?.let { main.postDelayed({ it.destroy() }, 10_000) }
    }
}
