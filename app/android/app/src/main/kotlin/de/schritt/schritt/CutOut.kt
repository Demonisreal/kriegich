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
        val laid = seen.foregroundBitmap?.let(::trim)
        try {
            write(laid, target)
        } finally {
            laid?.recycle()
        }
        return if (laid == null) "nothing" else "done"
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
            val edge = outline(pixels, cloth.width) ?: return null
            val (width, height) = fitted(edge.right - edge.left, edge.bottom - edge.top, 768)
            val laid = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
            Canvas(laid).drawBitmap(
                cloth,
                Rect(edge.left, edge.top, edge.right, edge.bottom),
                Rect(0, 0, width, height),
                Paint(Paint.FILTER_BITMAP_FLAG),
            )
            return laid
        } finally {
            cloth.recycle()
        }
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
