package de.schritt.schritt.jam

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

private const val CIPHER = "AES/GCM/NoPadding"
private const val IV_BYTES = 12
private const val TAG_BITS = 128

// die nächsten Wege samt Orten, ein Block aus IV und verschlüsseltem JSON
class JamFile(private val file: File, private val key: () -> SecretKey) {
    private val part = File(file.path + ".neu")

    fun read(): List<Trip> {
        if (!file.exists()) return emptyList()
        val sealed = file.readBytes()
        val cipher = Cipher.getInstance(CIPHER)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(TAG_BITS, sealed, 0, IV_BYTES))
        return readTrips(String(cipher.doFinal(sealed, IV_BYTES, sealed.size - IV_BYTES)))
    }

    fun write(trips: List<Trip>) {
        if (trips.isEmpty()) return check(file.delete() || !file.exists())
        // den IV wählt der Keystore selbst, einen eigenen nimmt er nicht
        val cipher = Cipher.getInstance(CIPHER).apply { init(Cipher.ENCRYPT_MODE, key()) }
        try {
            part.writeBytes(cipher.iv + cipher.doFinal(json(trips).toByteArray()))
            check(part.renameTo(file))
        } finally {
            part.delete()
        }
    }
}

internal fun json(trips: List<Trip>) = JSONArray(trips.map(::json)).toString()

private fun json(trip: Trip) = JSONObject()
    .put("id", trip.way.id)
    .put("leaveMs", trip.way.leaveMs)
    .put("atMs", trip.way.atMs)
    .put("roads", JSONArray(trip.way.roads))
    .putOpt("from", trip.way.from?.let(::json))
    .putOpt("to", trip.way.to?.let(::json))
    .put("sinceMs", trip.sinceMs)
    .put("triedMs", trip.triedMs)
    .put("seenMs", trip.seenMs)
    .putOpt("look", trip.look?.let(::json))
    .put("told", trip.told)
    .putOpt("kept", trip.kept)
    .put("warned", trip.warned)
    .put("left", trip.left)

private fun json(spot: Spot) = JSONArray(listOf(spot.lat, spot.lon))

private fun json(look: Look) = JSONObject()
    .put("minutes", look.minutes)
    .put("roads", JSONArray(look.roads))
    .put("shut", JSONArray(look.shut))
    .put("vague", JSONArray(look.vague))
    .put("unsure", JSONArray(look.unsure))

internal fun readTrips(json: String): List<Trip> {
    val all = JSONArray(json)
    return List(all.length()) { readTrip(all.getJSONObject(it)) }
}

private fun readTrip(t: JSONObject) = Trip(
    Way(
        t.getString("id"), t.getLong("leaveMs"), t.getLong("atMs"),
        t.getJSONArray("roads").texts(), t.spot("from"), t.spot("to"),
    ),
    t.getLong("sinceMs"), t.getLong("triedMs"), t.getLong("seenMs"),
    t.optJSONObject("look")?.let {
        Look(
            it.getInt("minutes"), it.getJSONArray("roads").texts(), it.getJSONArray("shut").texts(),
            it.getJSONArray("vague").texts(), it.getJSONArray("unsure").texts(),
        )
    },
    t.getInt("told"), if (t.isNull("kept")) null else t.getInt("kept"),
    t.getBoolean("warned"), t.getBoolean("left"),
)

private fun JSONObject.spot(key: String) = optJSONArray(key)?.let { Spot(it.getDouble(0), it.getDouble(1)) }

private fun JSONArray.texts() = List(length()) { getString(it) }
