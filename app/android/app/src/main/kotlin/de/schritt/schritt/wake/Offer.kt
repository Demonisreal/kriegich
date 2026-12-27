package de.schritt.schritt.wake

// Kriegich öffnet den Klingel-Bildschirm einmal je Öffnen der App, danach kann Mika etwas nachsehen
class Offer {
    private var done = false

    fun take() = !done.also { done = true }

    // verdeckt ihn nur der Klingel-Bildschirm, ist Kriegich noch dasselbe Mal offen
    fun left(ringShown: Boolean) {
        if (!ringShown) done = false
    }
}
