package com.withyou.couple_photo_prototype

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.exifinterface.media.ExifInterface
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import java.io.File
import java.util.concurrent.TimeUnit

internal data class OcrEntry(val complete: Boolean, val cachedText: String? = null)

internal object OcrGuard {
    private val hash = Regex("[a-fA-F0-9]{64}")
    private val words = Regex("[a-zA-Z0-9\\p{IsHan}]{2,}")

    fun clean(text: String): String = words.findAll(text.take(16000))
        .joinToString(" ") { it.value }.take(4000)

    // Alpha PNGs can ignore RGB_565. Budget four bytes per pixel before decoding.
    fun sampleSize(width: Int, height: Int): Int {
        var sample = 1
        while (maxOf(width, height) > 1280L * sample ||
            ((width + sample.toLong() - 1) / sample) * ((height + sample.toLong() - 1) / sample) >= 1000000L) {
            sample *= 2
        }
        return sample
    }

    fun publicFile(files: File, path: String): File? {
        val source = File(path)
        if (!source.isAbsolute || !VisionLabelMapper.isAllowedVisionPath(source.toURI().path)) return null
        val file = source.canonicalFile
        if (!VisionLabelMapper.isAllowedVisionPath(file.toURI().path)) return null
        val root = files.canonicalFile
        if (file.parentFile != File(root, "user_photos") &&
            file.parentFile != File(root, "sync_blobs/original")) return null
        return file.takeIf { it.isFile && it.canRead() && it.length() > 0 }
    }

    fun scan(
        path: String,
        sha: String,
        paused: () -> Boolean,
        lookup: () -> OcrEntry?,
        recognize: () -> String?,
        commit: (String) -> Boolean,
    ): Boolean {
        if (!VisionLabelMapper.isAllowedVisionPath(path) || !hash.matches(sha) || paused()) return false
        return try {
            val entry = lookup() ?: return false
            if (entry.complete) return true
            if (paused()) return false
            val text = entry.cachedText ?: clean(recognize() ?: return false)
            !paused() && commit(text)
        } catch (_: StorageFrozenException) {
            false
        } catch (_: java.io.IOException) {
            false
        }
    }
}

// Only the vision worker borrows the recognizer. A stale timer cannot close a new lease
// or an in-flight late-completing recognition task.
internal class IdleOcrClient<T : AutoCloseable>(
    private val create: () -> T,
    private val schedule: (Long, () -> Unit) -> Unit,
) {
    private var client: T? = null
    @Volatile private var generation = 0L
    private val inFlightTasks = java.util.concurrent.atomic.AtomicInteger(0)

    fun beginInFlightTask() {
        inFlightTasks.incrementAndGet()
    }

    fun endInFlightTask() {
        val remaining = inFlightTasks.decrementAndGet().coerceAtLeast(0)
        if (remaining == 0) {
            val ticket = generation
            schedule(5000L) {
                if (ticket == generation && inFlightTasks.get() == 0) {
                    synchronized(this) {
                        if (ticket == generation && inFlightTasks.get() == 0) close()
                    }
                }
            }
        }
    }

    @Synchronized
    fun <R> run(block: (T) -> R): R {
        val ticket = ++generation
        val instance = client ?: create().also { client = it }
        try {
            return block(instance)
        } finally {
            for (delay in listOf(5000L, 10000L)) {
                schedule(delay) {
                    if (ticket == generation && inFlightTasks.get() == 0) {
                        synchronized(this) {
                            if (ticket == generation && inFlightTasks.get() == 0) close()
                        }
                    }
                }
            }
        }
    }

    @Synchronized
    fun close(force: Boolean = false) {
        if (!force && inFlightTasks.get() > 0) return
        val instance = client ?: return
        // Keep the handle for the 10 s retry if the native close failed.
        if (runCatching { instance.close() }.isSuccess) client = null
    }
}

internal class OfflineOcrTextController(
    private val files: File,
    private val db: LibrarySearchIndexDb,
    private val gate: StorageMaintenanceGate?,
    private val paused: () -> Boolean,
    schedule: (Long, () -> Unit) -> Unit,
) {
    @Volatile
    private var supported = true
    private var lastFinish = 0L
    private val recognizer = IdleOcrClient<TextRecognizer>({
        try {
            TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
        } catch (error: Throwable) {
            supported = false
            throw error
        }
    }, schedule)

    private fun <T> read(block: () -> T): T = if (gate == null) block() else gate.withSharedAccess(block)

    private fun isFatalOcrUnavailable(error: Throwable): Boolean {
        var cur: Throwable? = error
        while (cur != null) {
            if (cur is LinkageError || cur is ClassNotFoundException) return true
            if (cur is com.google.mlkit.common.MlKitException) {
                val code = cur.errorCode
                if (code == com.google.mlkit.common.MlKitException.UNAVAILABLE ||
                    code == com.google.mlkit.common.MlKitException.UNIMPLEMENTED ||
                    code == com.google.mlkit.common.MlKitException.NOT_FOUND
                ) {
                    return true
                }
            }
            cur = cur.cause
        }
        return false
    }

    fun analyze(id: String, path: String, sha: String): Map<String, Any> {
        val completed = try {
            OcrGuard.scan(
                path, sha, paused,
                lookup = {
                    read {
                        if (OcrGuard.publicFile(files, path) == null) null else db.lookupOcr(id, sha)
                    }
                },
                recognize = { recognize(path) },
                commit = { text ->
                    read { !paused() && OcrGuard.publicFile(files, path) != null && db.completeOcr(id, sha, text) }
                },
            )
        } catch (error: Throwable) {
            if (isFatalOcrUnavailable(error)) supported = false
            false
        }
        return mapOf("photoId" to id, "skipped" to !completed, "ocrSupported" to supported)
    }

    private fun recognize(path: String): String? {
        if (!supported) return null
        while (lastFinish != 0L && System.nanoTime() - lastFinish < TimeUnit.MILLISECONDS.toNanos(120)) {
            if (paused()) return null
            Thread.sleep(20)
        }
        if (paused()) return null
        val (bitmap, rotation) = read {
            val file = OcrGuard.publicFile(files, path) ?: return@read null
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.path, options)
            if (options.outWidth <= 0 || options.outHeight <= 0) return@read null
            options.inSampleSize = OcrGuard.sampleSize(options.outWidth, options.outHeight)
            options.inJustDecodeBounds = false
            options.inPreferredConfig = Bitmap.Config.RGB_565
            val degrees = runCatching { ExifInterface(file).rotationDegrees }.getOrDefault(0)
            val decoded = BitmapFactory.decodeFile(file.path, options) ?: return@read null
            decoded to degrees
        } ?: return null
        var taskOwnsBitmap = false
        try {
            if (paused() || maxOf(bitmap.width, bitmap.height) > 1280 || bitmap.allocationByteCount >= 4000000) {
                return null
            }
            val input = InputImage.fromBitmap(bitmap, rotation)
            return recognizer.run { client ->
                recognizer.beginInFlightTask()
                val task = try {
                    client.process(input)
                } catch (error: Throwable) {
                    recognizer.endInFlightTask()
                    throw error
                }
                taskOwnsBitmap = true
                try {
                    Tasks.await(task, 5_000L, TimeUnit.MILLISECONDS).text
                } catch (_: java.util.concurrent.TimeoutException) {
                    null
                } finally {
                    // Recognition may still own the bitmap after a timeout or interruption.
                    task.addOnCompleteListener(java.util.concurrent.Executor { it.run() }) {
                        try {
                            runCatching { if (!bitmap.isRecycled) bitmap.recycle() }
                        } finally {
                            recognizer.endInFlightTask()
                        }
                    }
                }
            }
        } finally {
            if (!taskOwnsBitmap && !bitmap.isRecycled) {
                bitmap.recycle()
            }
            lastFinish = System.nanoTime()
        }
    }

    fun close() = recognizer.close(force = true)
}
