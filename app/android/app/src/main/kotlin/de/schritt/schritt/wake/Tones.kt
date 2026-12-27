package de.schritt.schritt.wake

import android.content.Context
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.util.UUID

// Kopien der Lieder, die Liste und der Stand liegen zusammen im geräteverschlüsselten Speicher
class Tones(private val dir: File, private val free: () -> Long = { dir.usableSpace }) {
    companion object {
        const val STANDARD = "standard"
        private const val OWN_STAND = "stand-"
        private const val KEEP_FREE = 500_000_000L
        private const val UNDO_MS = 10 * 60_000L

        fun of(context: Context) = Tones(File(context.createDeviceProtectedStorageContext().filesDir, "wake/tones"))
    }

    // nr ist neu immer höher als der gemeinsame Stand; der eines Weckers kann darüber liegen, das kostet nur eine Runde
    data class Tone(val id: String, val name: String, val bytes: Long, val nr: Int, val removedAt: Long? = null)

    // ohne Lieder im Wechsel; locked: was gesperrte Termine noch spielen
    private data class Choice(val tones: List<String>, val locked: Map<Long, List<String>>, val goneAt: Long? = null) {
        fun at(atMs: Long) = locked[atMs] ?: tones
    }

    @Suppress("EnumEntryName")
    enum class Why { unplayable, tooShort, noSpace, unreadable }

    class Refused(val why: Why, cause: Throwable? = null) : Exception(cause)

    private val list = File(dir, "tones.json")
    private val stand = File(dir, "stand")
    private val choices = File(dir, "choices.json")

    fun file(tone: Tone) = File(dir, tone.id)

    fun all() = read().filter { it.removedAt == null }

    // alarmId: Stand der Auswahl dieses Weckers, null: der gemeinsame
    fun stand(alarmId: String? = null) = runCatching { standFile(alarmId).readText().toInt() }.getOrDefault(0)

    fun keepStand(nr: Int, alarmId: String? = null) = write(standFile(alarmId), "$nr")

    private fun standFile(alarmId: String?) = if (alarmId == null) stand else File(dir, OWN_STAND + alarmId)

    // nur was es noch gibt; auf ein entferntes Lied zeigt die Wahl weiter, bis „Rückgängig“ vorbei ist
    fun choices(): Map<String, List<String>> {
        val known = all().map { it.id } + STANDARD
        return readChoices().filterValues { it.goneAt == null }
            .mapValues { (_, choice) -> choice.tones.filter { it in known } }.filterValues { it.isNotEmpty() }
    }

    // locked: Termine, an denen sich nichts mehr ändert; ein laufender und ein gesperrter gehen zugleich
    fun choose(alarmId: String, picked: List<String>, locked: List<Long>) {
        dir.mkdirs()
        val before = readChoices()
        saveChoices(before + (alarmId to Choice(picked, locked.associateWith { before[alarmId]?.at(it).orEmpty() })))
    }

    fun drop(alarmId: String, now: Long) = markGone(alarmId, now)

    fun bringBack(alarmId: String) = markGone(alarmId, null)

    private fun markGone(alarmId: String, at: Long?) {
        val before = readChoices()
        before[alarmId]?.let { saveChoices(before + (alarmId to it.copy(goneAt = at))) }
    }

    // busy: Wecker, die gleich oder gerade klingeln, auch wenn sie schon gelöscht sind
    fun tidyChoices(now: Long, busy: Set<String>) {
        val known = read().map { it.id } + STANDARD
        val before = readChoices()
        val kept = before.filter { (alarmId, choice) ->
            alarmId in busy ||
                choice.tones.any { it in known } && (choice.goneAt == null || now - choice.goneAt in 0 until UNDO_MS)
        }
        if (kept.size < before.size) saveChoices(kept)
        dir.listFiles().orEmpty()
            .filter { it.name.startsWith(OWN_STAND) && !it.name.endsWith(".tmp") && it.name.removePrefix(OWN_STAND) !in kept }
            .forEach { it.delete() }
    }

    // was nicht lesbar ist, zählt wie „Im Wechsel“
    fun playlist(alarmId: String, atMs: Long): Playlist {
        val chosen = runCatching { readChoices()[alarmId]?.at(atMs) }.getOrNull().orEmpty()
        if (chosen == listOf(STANDARD)) return Playlist(emptyList(), 0)
        val tones = all()
        val own = tones.filter { it.id in chosen }
        return if (own.isEmpty()) Playlist(tones, stand()) else Playlist(own, stand(alarmId), alarmId)
    }

    private fun readChoices(): Map<String, Choice> {
        if (!choices.exists()) return emptyMap()
        val json = choices.readText()
        return try {
            val all = JSONObject(json)
            all.keys().asSequence().associateWith {
                val c = all.getJSONObject(it)
                val locked = c.optJSONObject("locked") ?: JSONObject()
                Choice(
                    ids(c.opt("tones") ?: c.opt("tone")),
                    locked.keys().asSequence().associate { at -> at.toLong() to ids(locked.get(at)) },
                    if (c.has("goneAt")) c.getLong("goneAt") else null,
                )
            }
        } catch (e: JSONException) {
            emptyMap()
        }
    }

    // früher stand dort genau ein Lied, leer hieß im Wechsel
    private fun ids(kept: Any?) = when (kept) {
        is JSONArray -> List(kept.length()) { kept.getString(it) }
        is String -> listOf(kept).filter { it.isNotEmpty() }
        else -> emptyList()
    }

    private fun saveChoices(all: Map<String, Choice>) = write(
        choices,
        JSONObject(
            all.mapValues { (_, c) ->
                val locked = JSONObject(c.locked.entries.associate { (at, tones) -> "$at" to JSONArray(tones) })
                JSONObject().put("tones", JSONArray(c.tones)).put("locked", locked).putOpt("goneAt", c.goneAt)
            }
        ).toString(),
    )

    fun add(name: String, open: () -> InputStream, flaw: (File) -> Why?): Tone {
        dir.mkdirs()
        val id = UUID.randomUUID().toString()
        val part = File(dir, "$id.part")
        try {
            copy(open, part)
            flaw(part)?.let { throw Refused(it) }
            val before = read()
            val tone = Tone(id, name, part.length(), maxOf(stand(), before.maxOfOrNull { it.nr } ?: 0) + 1)
            try {
                if (!part.renameTo(file(tone))) throw IOException("nicht umbenannt")
                save(before + tone)
            } catch (e: IOException) {
                file(tone).delete()
                throw Refused(Why.noSpace, e)
            }
            return tone
        } finally {
            part.delete()
        }
    }

    private fun copy(open: () -> InputStream, part: File) {
        val source = try {
            open()
        } catch (e: Exception) {
            throw Refused(Why.unreadable, e)
        }
        source.use { from ->
            try {
                FileOutputStream(part).use { to ->
                    val chunk = ByteArray(1 shl 16)
                    while (true) {
                        val n = try {
                            from.read(chunk)
                        } catch (e: Exception) {
                            throw Refused(Why.unreadable, e)
                        }
                        if (n < 0) break
                        // sonst ließe sich der Klingelplan nicht mehr schreiben
                        if (free() < KEEP_FREE) throw Refused(Why.noSpace)
                        to.write(chunk, 0, n)
                    }
                    to.fd.sync()
                }
            } catch (e: IOException) {
                throw Refused(Why.noSpace, e)
            }
        }
    }

    // die Datei bleibt für „Rückgängig“ liegen, bis tidy sie holt
    fun remove(id: String, now: Long) {
        val before = read()
        if (before.any { it.id == id }) save(before.map { if (it.id == id) it.copy(removedAt = now) else it })
    }

    fun restore(id: String): Boolean {
        val before = read()
        if (before.none { it.id == id }) return false
        save(before.map { if (it.id == id) it.copy(removedAt = null) else it })
        return true
    }

    fun tidy(now: Long) {
        val before = read()
        val kept = before.filter { it.removedAt == null || now - it.removedAt in 0 until UNDO_MS }
        if (kept.size < before.size) save(kept)
        val known = kept.map { it.id } + list.name + stand.name + choices.name
        dir.listFiles().orEmpty()
            .filter { it.name !in known && !it.name.startsWith(OWN_STAND) && !it.name.endsWith(".tmp") }
            .forEach { it.delete() }
    }

    // zerstört zählt als leer; lässt sie sich nur gerade nicht lesen, darf tidy die Lieder nicht löschen
    private fun read(): List<Tone> {
        if (!list.exists()) return emptyList()
        val json = list.readText()
        return try {
            val arr = JSONArray(json)
            List(arr.length()) {
                val t = arr.getJSONObject(it)
                Tone(
                    t.getString("id"), t.getString("name"), t.getLong("bytes"), t.getInt("nr"),
                    if (t.has("removedAt")) t.getLong("removedAt") else null,
                )
            }
        } catch (e: JSONException) {
            emptyList()
        }
    }

    private fun save(tones: List<Tone>) = write(
        list,
        JSONArray(
            tones.map {
                JSONObject().put("id", it.id).put("name", it.name).put("bytes", it.bytes).put("nr", it.nr)
                    .putOpt("removedAt", it.removedAt)
            }
        ).toString(),
    )

    private fun write(file: File, text: String) {
        val tmp = File(dir, "${file.name}.tmp")
        FileOutputStream(tmp).use {
            it.write(text.toByteArray())
            it.fd.sync()
        }
        if (!tmp.renameTo(file)) throw IOException("${file.name} nicht ersetzt")
    }
}

// Reihenfolge einer Klingelphase: ab dem Stand der Reihe nach, durchgefallene nicht noch einmal
class Playlist(private val tones: List<Tones.Tone>, stand: Int, val alarmId: String? = null) {
    private val out = mutableSetOf<Int>()

    var stand = stand
        private set

    fun next(): Tones.Tone? {
        val open = tones.filter { it.nr !in out }
        return (open.firstOrNull { it.nr > stand } ?: open.firstOrNull())?.also { stand = it.nr }
    }

    fun failed(tone: Tones.Tone) {
        out += tone.nr
    }

    // ein Lied, das gleich wieder aufhört, ist kaputt
    fun ended(tone: Tones.Tone, playedMs: Long) {
        if (playedMs < 5_000) failed(tone)
    }
}
