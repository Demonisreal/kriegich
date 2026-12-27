package de.schritt.schritt

import android.app.Application
import android.os.Looper
import android.util.Log

class SchrittApp : Application() {
    override fun onCreate() {
        super.onCreate()
        val before = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, e ->
            if (lostCamera(e, onMain = thread === Looper.getMainLooper().thread)) {
                Log.w("schritt", "Kamera beim Abbau schon weg", e)
            } else {
                before?.uncaughtException(thread, e)
            }
        }
    }
}

internal fun lostCamera(e: Throwable, onMain: Boolean) =
    !onMain && e is SecurityException && listOfNotNull(e.message, e.cause?.message).any { "checkPidStatus" in it }
