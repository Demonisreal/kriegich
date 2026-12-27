package de.schritt.schritt

import android.app.Activity
import android.os.Bundle

// Android öffnet sie aus den Rechten von Health Connect, darum ohne Flutter und ohne Datenbank
class HealthInfoActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.health_info)
    }
}
