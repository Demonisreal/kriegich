package de.schritt.schritt

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.graphics.Paint
import android.graphics.Rect
import android.util.Log
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.dynamite.DynamiteModule
import com.google.android.gms.tasks.RuntimeExecutionException
import com.google.android.gms.tasks.Task
import com.google.mlkit.common.MlKitException
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.segmentation.subject.SubjectSegmentation
import com.google.mlkit.vision.segmentation.subject.SubjectSegmentationResult
import com.google.mlkit.vision.segmentation.subject.SubjectSegmenter
import com.google.mlkit.vision.segmentation.subject.SubjectSegmenterOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

// stellt Kleidung auf dem Handy frei, das Foto verlässt es dabei nicht
object CutOut {
    // nacheinander, jedes Foto liegt mehrmals ausgepackt im Speicher
    private val worker = Executors.newSingleThreadExecutor()
    private var segmenter: SubjectSegmenter? = null

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        MethodChannel(messenger, "schritt/cutout").setMethodCallHandler { call, reply ->
            when (call.method) {
                "cut" -> {
                    val (jpeg, png) = (call.arguments as List<*>).map { it as String }
                    worker.execute {
                        try {
                            val outcome = cut(app, clothFile(app.filesDir, jpeg), clothFile(app.filesDir, png))
                            app.mainExecutor.execute { reply.success(outcome) }
                        } catch (e: Throwable) {
                            if (e !is Exception && e !is OutOfMemoryError) throw e
                            // die Meldung kann den Pfad nennen
                            Log.w("schritt", "Kleidung nicht freigestellt: ${e.javaClass.simpleName}")
                            app.mainExecutor.execute { reply.error("notCut", null, null) }
                        }
                    }
                }
                else -> reply.notImplemented()
            }
        }
    }

    // auf demselben Faden, sonst ginge er mitten im Bild zu
    fun detach() = worker.execute {
        segmenter?.close()
        segmenter = null
    }

    private fun cut(app: Context, photo: File, target: File): String {
        if (GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(app) != ConnectionResult.SUCCESS) return "later"
        val seen = try {
            segment(decode(photo)) ?: return "later"
        } catch (e: RuntimeExecutionException) {
            if (modelMissing(e.cause)) return "later"
            throw e
        }
        val cloth = seen.foregroundBitmap?.let(::trim)
        try {
            if (cloth == null) {
                write(null, target)
                return "nothing"
            }
            val pixels = IntArray(cloth.width * cloth.height)
            cloth.getPixels(pixels, 0, cloth.width, 0, 0, cloth.width, cloth.height)
            val hem = needsHem(pixels)
            // gefragt wird nur nach der großen, darum kommt sie zuletzt
            write(sized(sized(cloth, 640, 0), 320, if (hem) 3 else 0), smallCut(target))
            write(sized(cloth, 768, if (hem) 4 else 0), target)
        } finally {
            cloth?.recycle()
        }
        return "done"
    }

    // ImageDecoder dreht nach EXIF
    private fun decode(photo: File) = ImageDecoder.decodeBitmap(ImageDecoder.createSource(photo)) { decoder, info, _ ->
        val (width, height) = fitted(info.size.width, info.size.height, 1536)
        decoder.setTargetSize(width, height)
        decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
    }

    private fun segment(shot: Bitmap): SubjectSegmentationResult? {
        val open = segmenter ?: SubjectSegmentation.getClient(
            SubjectSegmenterOptions.Builder().enableForegroundBitmap().build()
        ).also { segmenter = it }
        val cutting = open.process(InputImage.fromBitmap(shot, 0))
        try {
            return awaited(cutting)
        } finally {
            // nach dem Zeitlimit kann ML Kit noch am Foto rechnen
            cutting.addOnCompleteListener(Runnable::run) { shot.recycle() }
        }
    }

    // UNAVAILABLE heißt, die Play-Dienste laden das Modell gerade erst
    private fun modelMissing(e: Throwable?) = e is MlKitException &&
        (e.errorCode == MlKitException.UNAVAILABLE || e.cause is DynamiteModule.LoadingException)

    private fun trim(cloth: Bitmap): Bitmap? {
        try {
            val pixels = IntArray(cloth.width * cloth.height)
            cloth.getPixels(pixels, 0, cloth.width, 0, 0, cloth.width, cloth.height)
            dropScraps(pixels, cloth.width)
            val edge = outline(pixels, cloth.width) ?: return null
            return Bitmap.createBitmap(
                pixels,
                edge.top * cloth.width + edge.left,
                cloth.width,
                edge.right - edge.left,
                edge.bottom - edge.top,
                Bitmap.Config.ARGB_8888,
            )
        } finally {
            cloth.recycle()
        }
    }

    private fun sized(cloth: Bitmap, longest: Int, hem: Int): Bitmap {
        val (width, height) = fitted(cloth.width, cloth.height, longest - 2 * hem)
        val laid = Bitmap.createBitmap(width + 2 * hem, height + 2 * hem, Bitmap.Config.ARGB_8888)
        Canvas(laid).drawBitmap(cloth, null, Rect(hem, hem, hem + width, hem + height), Paint(Paint.FILTER_BITMAP_FLAG))
        if (hem == 0) return laid
        val pixels = IntArray(laid.width * laid.height)
        laid.getPixels(pixels, 0, laid.width, 0, 0, laid.width, laid.height)
        laid.setPixels(hemmed(pixels, laid.width, hem), 0, laid.width, 0, 0, laid.width, laid.height)
        return laid
    }

    // ohne Bild bleibt die Datei leer, dann fragt die App nicht noch mal
    private fun write(laid: Bitmap?, target: File) {
        val part = File("${target.path}.part")
        try {
            FileOutputStream(part).use {
                if (laid != null && !laid.compress(Bitmap.CompressFormat.PNG, 100, it)) throw IOException()
                it.fd.sync()
            }
            if (!part.renameTo(target)) throw IOException()
        } finally {
            part.delete()
        }
    }
}

// null, wenn die Play-Dienste nicht antworten, sonst hinge jedes weitere Foto dahinter
internal fun <T : Any> awaited(task: Task<T>, seconds: Long = 30): T? {
    val done = CountDownLatch(1)
    task.addOnCompleteListener(Runnable::run) { done.countDown() }
    return if (done.await(seconds, TimeUnit.SECONDS)) task.result else null
}

internal fun clothFile(files: File, path: String) = inside(File(files, "photos/clothes"), path) ?: throw IOException()

// rechts und unten zählen nicht mehr dazu, wie bei Rect
internal data class Outline(val left: Int, val top: Int, val right: Int, val bottom: Int)

// null, wenn unter 5 oder über 95 Prozent der Fläche zum Teil gehören
internal fun outline(pixels: IntArray, width: Int): Outline? {
    var covered = 0
    var left = width
    var right = 0
    var top = 0
    var bottom = 0
    for (i in pixels.indices) {
        // halb durchsichtiger Saum zählt nicht
        if (pixels[i] ushr 24 < 128) continue
        val x = i % width
        val y = i / width
        if (covered++ == 0) top = y
        bottom = y + 1
        left = minOf(left, x)
        right = maxOf(right, x + 1)
    }
    if (covered * 100 !in pixels.size * 5..pixels.size * 95) return null
    return Outline(left, top, right, bottom)
}

internal fun smallCut(target: File) = File("${target.path.removeSuffix(".png")}-s.png")

private inline fun beside(i: Int, width: Int, count: Int, visit: (Int) -> Unit) {
    if (i % width > 0) visit(i - 1)
    if (i % width < width - 1) visit(i + 1)
    if (i >= width) visit(i - width)
    if (i + width < count) visit(i + width)
}

// Flächen unter einem Zehntel der größten sind Krümel, zwei Schuhe bleiben zwei
internal fun dropScraps(pixels: IntArray, width: Int) {
    val area = IntArray(pixels.size)
    val queue = IntArray(pixels.size)
    val sizes = ArrayList<Int>()
    var end = 0
    for (first in pixels.indices) {
        if (area[first] != 0 || pixels[first] ushr 24 < 128) continue
        val from = end
        area[first] = sizes.size + 1
        queue[end++] = first
        var at = from
        while (at < end) {
            beside(queue[at++], width, pixels.size) {
                if (area[it] == 0 && pixels[it] ushr 24 >= 128) {
                    area[it] = sizes.size + 1
                    queue[end++] = it
                }
            }
        }
        sizes += end - from
    }
    // der weiche Rand gehört zu der Fläche, die ihn zuerst erreicht
    var at = 0
    while (at < end) {
        val i = queue[at++]
        beside(i, width, pixels.size) {
            if (area[it] == 0 && pixels[it] ushr 24 > 0) {
                area[it] = area[i]
                queue[end++] = it
            }
        }
    }
    val largest = sizes.maxOrNull() ?: 0
    val stays = BooleanArray(sizes.size + 1) { it > 0 && sizes[it - 1] * 10 >= largest }
    for (i in pixels.indices) if (!stays[area[i]]) pixels[i] = 0
}

// Weiß verschwände auf der hellen Kachel, Schwarz auf der dunklen
internal fun needsHem(pixels: IntArray): Boolean {
    var light = 0L
    var covered = 0L
    for (c in pixels) {
        if (c ushr 24 < 128) continue
        covered++
        light += 30 * (c shr 16 and 255) + 59 * (c shr 8 and 255) + 11 * (c and 255)
    }
    return covered > 0 && light / covered !in 5100..20400
}

private const val HEM = 0x7B7B84

// rundherum müssen reach Pixel frei sein
internal fun hemmed(pixels: IntArray, width: Int, reach: Int): IntArray {
    val height = pixels.size / width
    val round = buildList {
        for (y in -reach..reach) for (x in -reach..reach) if (x * x + y * y <= reach * reach) add(x to y)
    }
    val dx = IntArray(round.size) { round[it].first }
    val dy = IntArray(round.size) { round[it].second }
    return IntArray(pixels.size) { i ->
        val own = pixels[i] ushr 24
        if (own == 255) return@IntArray pixels[i]
        var under = 0
        for (k in dx.indices) {
            val x = i % width + dx[k]
            val y = i / width + dy[k]
            if (x in 0 until width && y in 0 until height) under = maxOf(under, pixels[y * width + x] ushr 24)
        }
        val seam = under * (255 - own) / 255
        val alpha = own + seam
        if (alpha == 0) return@IntArray 0
        fun mix(shift: Int) = ((pixels[i] shr shift and 255) * own + (HEM shr shift and 255) * seam) / alpha shl shift
        alpha shl 24 or mix(16) or mix(8) or mix(0)
    }
}
