package de.schritt.schritt

import android.content.Context
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.location.LocationRequest
import android.os.Build
import android.os.Bundle
import android.os.Looper
import android.os.SystemClock

// Standorte, solange das Orts-Sheet sucht; gespeichert wird keiner, und ins Log gehört auch keiner
class Spots(private val app: Context, private val tell: (Location) -> Unit) {
    private val places by lazy { app.getSystemService(LocationManager::class.java) }

    private val ears = object : LocationListener {
        override fun onLocationChanged(location: Location) {
            val age = SystemClock.elapsedRealtime() - location.elapsedRealtimeNanos / 1_000_000
            if (usable(location.hasAccuracy(), age)) tell(location)
        }

        override fun onProviderEnabled(provider: String) = Unit

        override fun onProviderDisabled(provider: String) = Unit

        // bis Android 10 hat sie keinen eigenen Rumpf
        @Deprecated("nur für alte Geräte")
        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
    }

    fun start(fine: Boolean) {
        stop()
        val fused = Build.VERSION.SDK_INT >= 31 && places.hasProvider(LocationManager.FUSED_PROVIDER)
        val provider = spotProvider(fused, fine)
        if (Build.VERSION.SDK_INT >= 31) {
            val wanted = LocationRequest.Builder(EVERY_MS).setQuality(LocationRequest.QUALITY_HIGH_ACCURACY).build()
            places.requestLocationUpdates(provider, wanted, app.mainExecutor, ears)
        } else {
            places.requestLocationUpdates(provider, EVERY_MS, 0f, ears, Looper.getMainLooper())
        }
    }

    fun stop() = places.removeUpdates(ears)
}

private const val EVERY_MS = 1_000L
private const val OLDEST_MS = 30_000L

// GPS gibt es nur mit genauem Recht
internal fun spotProvider(fused: Boolean, fine: Boolean) = when {
    fused -> LocationManager.FUSED_PROVIDER
    fine -> LocationManager.GPS_PROVIDER
    else -> LocationManager.NETWORK_PROVIDER
}

internal fun usable(accurate: Boolean, ageMs: Long) = accurate && ageMs <= OLDEST_MS
