package de.schritt.schritt

import de.schritt.schritt.wake.Playlist
import de.schritt.schritt.wake.Tones.Tone

// Reihenfolge im Bad, der Stand des Weckers bleibt außen vor
class BathSongs(private val all: () -> List<Tone>, private var last: Int) {
    private var playlist = Playlist(emptyList(), last)
    var lack = "noSongs"
        private set

    // bei jedem Tipp: neue Lieder sind dabei, ein kaputtes bekommt noch eine Chance
    fun reload() {
        val tones = all()
        lack = if (tones.isEmpty()) "noSongs" else "failed"
        playlist = Playlist(tones, last)
    }

    fun next() = playlist.next()?.also { last = it.nr }

    fun failed(tone: Tone) = playlist.failed(tone)

    fun ended(tone: Tone, playedMs: Long) = playlist.ended(tone, playedMs)
}
