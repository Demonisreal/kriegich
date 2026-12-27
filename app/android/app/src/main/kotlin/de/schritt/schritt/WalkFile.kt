package de.schritt.schritt

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.io.InputStream
import java.security.KeyStore
import java.util.Base64
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.math.cos
import kotlin.math.hypot

// Zeilen sind da, aber der Schlüssel passt zu keiner
internal class Unreadable : Exception()

// je Punkt eine Zeile: Base64 aus IV und verschlüsseltem „unixMs,lat,lon,genauigkeit“, am Schluss „ende“, „luecke“ oder „abbruch“
class WalkFile(private val file: File, private val key: SecretKey) {
    fun add(atMs: Long, lat: Double, lon: Double, accuracy: Float) = write("$atMs,$lat,$lon,$accuracy")

    fun end(how: String, settledMs: Long?) = write(listOfNotNull(how, settledMs).joinToString(","))

    private fun write(row: String) {
        // den IV wählt der Keystore selbst, einen eigenen nimmt er nicht
        val cipher = Cipher.getInstance(CIPHER).apply { init(Cipher.ENCRYPT_MODE, key) }
        val sealed = cipher.iv + cipher.doFinal(row.toByteArray())
        // der Umbruch steht vorn, sonst risse eine halbe Zeile die nächste mit
        file.appendText("\n" + Base64.getEncoder().encodeToString(sealed))
    }

    fun rows(): List<String> {
        val sealed = file.readLines().filter { it.isNotEmpty() }
        return sealed.mapNotNull(::open).also { if (it.isEmpty() && sealed.isNotEmpty()) throw Unreadable() }
    }

    // andere Fehler gehen durch: klemmt nur der Keystore, soll der Weg liegen bleiben
    private fun open(row: String): String? = try {
        val sealed = Base64.getDecoder().decode(row)
        if (sealed.size <= IV_BYTES + TAG_BYTES) null
        else {
            val cipher = Cipher.getInstance(CIPHER)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BYTES * 8, sealed, 0, IV_BYTES))
            String(cipher.doFinal(sealed, IV_BYTES, sealed.size - IV_BYTES))
        }
    } catch (e: IllegalArgumentException) {
        null
    } catch (e: AEADBadTagException) {
        null
    }
}

// was von den Punkten in der Datei ankommt; läuft ganz auf dem Schreib-Thread
internal class WalkTrack(open: () -> WalkFile) {
    private val file by lazy(open)
    private var last: Pair<Double, Double>? = null
    private var gap = false
    @Volatile
    var failing = false
        private set

    fun spot(atMs: Long, lat: Double, lon: Double, accuracy: Float) {
        last?.let { if (meters(it, lat, lon) < STEP_M) return }
        try {
            file.add(atMs, lat, lon, accuracy)
        } catch (e: Exception) {
            failing = true
            gap = true
            throw e
        }
        failing = false
        // einen ungenauen wirft Rust weg, er darf den nächsten scharfen nicht verdrängen
        if (accuracy <= BLUR_M) last = lat to lon
    }

    fun end(blind: Boolean = false, settledMs: Long? = null) = file.end(
        when {
            blind -> "abbruch"
            gap -> "luecke"
            else -> "ende"
        },
        settledMs,
    )
}

// Rohdateien und Straßendatei, beides nur in noBackupFilesDir/walk
class WalkFolder(private val dir: File) {
    private val net = File(dir, "strassen.kwg")
    private val part = File(dir, "strassen.neu")

    fun raw(id: String): File {
        require(id.matches(ID))
        dir.mkdirs()
        return File(dir, "$id.csv")
    }

    // die älteste zuerst; erst auflisten, dann fragen, sonst gälte eine eben begonnene als fertig
    fun pending(running: () -> String?): List<String> {
        val there = dir.listFiles { file -> file.extension == "csv" }.orEmpty().sortedBy { it.lastModified() }
        return there.map { it.nameWithoutExtension } - setOfNotNull(running())
    }

    fun drop(id: String) = raw(id).let { check(it.delete() || !it.exists()) }

    fun streets(): ByteArray? = if (net.exists()) net.readBytes() else null

    fun saveStreets(content: ByteArray) {
        dir.mkdirs()
        try {
            part.writeBytes(content)
            check(part.renameTo(net))
        } finally {
            part.delete()
        }
    }

    fun dropStreets() {
        part.delete()
        check(net.delete() || !net.exists())
    }
}

private const val CIPHER = "AES/GCM/NoPadding"
private const val IV_BYTES = 12
private const val TAG_BYTES = 16
private const val STEP_M = 5
private val ID = Regex("[A-Za-z0-9-]{1,64}")

internal fun storedWalkKey(): SecretKey? = storedKey("walk")

internal fun walkKey(): SecretKey = fileKey("walk")

internal fun fileKey(name: String): SecretKey = storedKey(name) ?: newKey(name)

internal fun storedKey(name: String): SecretKey? =
    KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.getKey(name, null) as SecretKey?

private fun newKey(name: String): SecretKey =
    KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
        init(
            KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
    }.generateKey()

internal fun meters(from: Pair<Double, Double>, lat: Double, lon: Double) =
    hypot((lon - from.second) * cos(Math.toRadians(lat)), lat - from.first) * 111_195

// ein Byte über der Grenze reicht, damit Rust die Datei ablehnt
internal fun atMost(from: InputStream, max: Int): ByteArray {
    val got = ByteArray(max)
    var filled = 0
    while (filled < max) {
        val n = from.read(got, filled, max - filled)
        if (n < 0) break
        filled += n
    }
    return got.copyOf(filled)
}
