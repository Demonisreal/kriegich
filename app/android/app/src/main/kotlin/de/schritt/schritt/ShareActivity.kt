package de.schritt.schritt

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// Teilen läuft im Task der anderen App, MainActivity bekäme dort eine zweite Engine auf dieselbe Datenbank
class ShareActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (intent.action == Intent.ACTION_SEND) {
            // leer heißt: geteilt wurde etwas ohne Text, etwa eine Datei
            waiting = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.take(MAX_TEXT)?.toString().orEmpty()
            startActivity(
                packageManager.getLaunchIntentForPackage(packageName)!!.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
            )
        }
        finish()
    }

    companion object {
        private const val MAX_TEXT = 10_000
        private var waiting: String? = null

        fun attach(messenger: BinaryMessenger) {
            MethodChannel(messenger, "schritt/share").setMethodCallHandler { call, result ->
                if (call.method != "take") return@setMethodCallHandler result.notImplemented()
                result.success(waiting)
                waiting = null
            }
        }
    }
}
