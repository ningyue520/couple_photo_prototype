package com.withyou.couple_photo_prototype

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** Imports private photo copies and keeps completed results until acknowledged. */
class MediaImportController(private val activity: Activity) {
    companion object {
        const val PICK_REQUEST = 4101
        const val CAPTURE_REQUEST = 4102
        private const val MAX_IMPORT_PHOTOS = 30
        private const val SPACE_SAVER_TRIGGER_EDGE = 4096
        private const val SPACE_SAVER_TARGET_EDGE = 3840
        private const val SPACE_SAVER_JPEG_QUALITY = 92
        private const val AWAITING_EXPIRE_MS = 24L * 60L * 60L * 1000L
        private const val AUDIO_PART_EXPIRE_MS = 60L * 60L * 1000L
        private const val STATE_OPERATION = "media_operation_id"
        private const val EXIF_TAG_DATETIME_DIGITIZED = "DateTimeDigitized"
        private const val EXIF_TAG_OFFSET_TIME_ORIGINAL = "OffsetTimeOriginal"
        private const val EXIF_TAG_OFFSET_TIME = "OffsetTime"
        private const val EXIF_TAG_FOCAL_LENGTH_35MM = "FocalLengthIn35mmFilm"
        private const val EXIF_TAG_F_NUMBER = "FNumber"
        private val EXIF_DATE_REGEX = Regex("""^(\d{4}):(\d{2}):(\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?$""")
        private val EXIF_OFFSET_REGEX = Regex("""^(Z|[+-]\d{2}:?\d{2})$""")
        private val worker = ThreadPoolExecutor(1, 1, 0, TimeUnit.SECONDS, ArrayBlockingQueue(8))
        private val queryWorker = Executors.newSingleThreadExecutor()
        private val main = Handler(Looper.getMainLooper())
        private val callbacks = mutableMapOf<String, Triple<MethodChannel.Result, Boolean, Boolean>>()
        private val running = mutableSetOf<String>()
        private val lock = Any()
    }

    private data class TakenTimeMeta(
        val takenAtMs: Long?,
        val dateLabel: String,
        val timeLabel: String,
        val source: String,
    )

    private val filesDir = activity.filesDir
    private val photosDir = File(filesDir, "user_photos").apply { mkdirs() }
    private val audioDir = File(filesDir, "user_audio").apply { mkdirs() }
    private val journalDir = File(filesDir, "media_imports").apply { mkdirs() }
    @Volatile
    private var activeId: String? = null
    @Volatile
    private var progressSink: EventChannel.EventSink? = null
    @Volatile
    private var progressSinkToken: Any? = null
    private var pendingResumeCheck: Runnable? = null

    fun setProgressSink(sink: EventChannel.EventSink?, token: Any? = null) {
        progressSink = sink
        progressSinkToken = token
    }

    fun clearProgressSink(sink: EventChannel.EventSink?, token: Any? = null) {
        if (token != null) {
            if (progressSinkToken == token) {
                progressSink = null
                progressSinkToken = null
            }
        } else if (sink == null || progressSink === sink) {
            progressSink = null
            progressSinkToken = null
        }
    }

    private fun isFullscreenHostFocused(): Boolean {
        val inMultiWindow = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
            activity.isInMultiWindowMode
        return !inMultiWindow && activity.hasWindowFocus()
    }

    fun onHostPaused() {
        pendingResumeCheck?.let { main.removeCallbacks(it) }
        pendingResumeCheck = null
    }

    fun onHostResumed() = scheduleResumeRecoveryIfEligible()

    fun onHostWindowFocusGained() = scheduleResumeRecoveryIfEligible()

    private fun scheduleResumeRecoveryIfEligible() {
        val awaitingId = activeId ?: return
        if (!isFullscreenHostFocused()) return
        pendingResumeCheck?.let { main.removeCallbacks(it) }
        val check = Runnable {
            pendingResumeCheck = null
            if (!isFullscreenHostFocused()) return@Runnable
            val current = activeId
            if (current != null && current == awaitingId) {
                activeId = null
                File(photosDir, "$current.capture.part.jpg").delete()
                ErrorClassifier.DiagnosticRing.record("media_import", "resume_recover", ErrorClassifier.CODE_CANCELLED)
                finish(current, "cancelled", emptyList())
            }
        }
        pendingResumeCheck = check
        main.postDelayed(check, 1200L)
    }

    fun dispose() {
        onHostPaused()
        progressSink = null
        progressSinkToken = null
        val current = activeId
        activeId = null
        if (current != null) {
            File(photosDir, "$current.capture.part.jpg").delete()
            finish(current, "cancelled", emptyList())
        }
    }

    private fun emitProgress(
        operationId: String,
        processed: Int,
        total: Int,
        succeeded: Int,
        failed: Int,
    ) {
        val payload = mapOf(
            "operationId" to operationId,
            "processed" to processed,
            "total" to total,
            "succeeded" to succeeded,
            "failed" to failed,
        )
        main.post { progressSink?.success(payload) }
    }

    fun restore(savedState: Bundle?) {
        val id = savedState?.getString(STATE_OPERATION)
        activeId = id?.takeIf { readJournal(it)?.optString("state") == "awaiting" }
    }

    fun save(outState: Bundle) {
        activeId?.let { outState.putString(STATE_OPERATION, it) }
    }

    fun pick(result: MethodChannel.Result, detailed: Boolean, spaceSaver: Boolean = false) =
        launch(result, detailed, capture = false, spaceSaver = spaceSaver)
    fun capture(result: MethodChannel.Result, detailed: Boolean) =
        launch(result, detailed, capture = true, spaceSaver = false)

    private fun launch(
        result: MethodChannel.Result,
        detailed: Boolean,
        capture: Boolean,
        spaceSaver: Boolean,
    ) {
        val staleId = activeId
        if (staleId != null) {
            val hasRunning = synchronized(lock) { running.isNotEmpty() }
            if (!hasRunning && activity.hasWindowFocus()) {
                onHostPaused()
                activeId = null
                File(photosDir, "$staleId.capture.part.jpg").delete()
                ErrorClassifier.DiagnosticRing.record("media_import", "stale_reclaim", ErrorClassifier.CODE_CANCELLED)
                finish(staleId, "cancelled", emptyList())
            } else {
                if (detailed) result.success(envelope(null, "failure", listOf(itemError(0, "busy"))))
                else result.error("busy", "A media operation is already in progress.", null)
                return
            }
        }
        val id = UUID.randomUUID().toString()
        val file = File(photosDir, "$id.capture.part.jpg")
        val journal = JSONObject().put("operationId", id).put("state", "awaiting")
            .put("capture", capture).put("spaceSaver", !capture && spaceSaver)
            .put("createdAtMs", System.currentTimeMillis())
            .put("items", JSONArray())
        try {
            writeJournal(id, journal)
            activeId = id
            synchronized(lock) { callbacks[id] = Triple(result, detailed, capture) }
            val intent = if (capture) {
                val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", file)
                Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                    putExtra(MediaStore.EXTRA_OUTPUT, uri)
                    addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                    putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, MAX_IMPORT_PHOTOS)
                }
            } else documentIntent()
            @Suppress("DEPRECATION")
            try { activity.startActivityForResult(intent, if (capture) CAPTURE_REQUEST else PICK_REQUEST) }
            catch (error: Exception) {
                if (capture || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) throw error
                @Suppress("DEPRECATION")
                activity.startActivityForResult(documentIntent(), PICK_REQUEST)
            }
        } catch (error: Exception) {
            ErrorClassifier.DiagnosticRing.record(
                "media_import",
                if (capture) "launch_capture" else "launch_pick",
                ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
            )
            file.delete()
            journalFile(id).delete()
            activeId = null
            synchronized(lock) { callbacks.remove(id) }
            if (detailed) result.success(envelope(null, "failure", listOf(itemError(0, "unavailable"))))
            else result.error(if (capture) "camera_unavailable" else "picker_unavailable", "Media unavailable", null)
        }
    }

    private fun documentIntent() = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
        addCategory(Intent.CATEGORY_OPENABLE)
        type = "image/*"
        putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_REQUEST && requestCode != CAPTURE_REQUEST) return false
        onHostPaused()
        val id = activeId ?: return true
        activeId = null
        val capture = requestCode == CAPTURE_REQUEST
        val captureFile = File(photosDir, "$id.capture.part.jpg")
        if (resultCode != Activity.RESULT_OK) {
            captureFile.delete()
            finish(id, "cancelled", emptyList())
            return true
        }
        val uris = mutableListOf<Uri>()
        if (!capture && data != null) {
            val clip = data.clipData
            if (clip != null) for (i in 0 until clip.itemCount) clip.getItemAt(i).uri?.let(uris::add)
            else data.data?.let(uris::add)
        }
        val total = if (capture) 1 else uris.size
        val spaceSaver = !capture && (readJournal(id)?.optBoolean("spaceSaver", false) == true)
        try {
            synchronized(lock) { running.add(id) }
            checkpoint(id, emptyList(), total)
            worker.execute {
                val items = mutableListOf<Map<String, Any>>()
                var processed = 0
                var succeeded = 0
                var failed = 0
                if (total > 0) {
                    emitProgress(id, 0, total, 0, 0)
                }
                try {
                    if (capture) {
                        val item = importFile(id, 0, captureFile, null, spaceSaver = false)
                        items.add(item)
                        processed = 1
                        if (item.containsKey("record")) succeeded++ else failed++
                        checkpoint(id, items)
                        emitProgress(id, processed, total, succeeded, failed)
                    } else if (uris.isEmpty()) {
                        items.add(itemError(0, "missing_data"))
                    } else {
                        uris.forEachIndexed { index, uri ->
                            val item = if (index < MAX_IMPORT_PHOTOS) {
                                importFile(id, index, null, uri, spaceSaver = spaceSaver).also {
                                    items.add(it)
                                    checkpoint(id, items)
                                }
                            } else {
                                itemError(index, "selection_limit").also {
                                    items.add(it)
                                }
                            }
                            processed++
                            if (item.containsKey("record")) succeeded++ else failed++
                            emitProgress(id, processed, total, succeeded, failed)
                        }
                    }
                    val successes = items.count { it.containsKey("record") }
                    finish(id, when { successes == items.size -> "success"; successes > 0 -> "partial"; else -> "failure" }, items)
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("media_import", "worker", code)
                    captureFile.delete()
                    deleteTempFilesForOperation(id)
                    main.post {
                        val callback = synchronized(lock) { callbacks.remove(id) } ?: return@post
                        if (callback.second) {
                            callback.first.success(envelope(id, "failure", listOf(itemError(0, code))))
                        } else {
                            callback.first.error("journal_failed", "Could not save import result", null)
                        }
                    }
                } finally {
                    synchronized(lock) { running.remove(id) }
                }
            }
        } catch (_: RejectedExecutionException) {
            synchronized(lock) { running.remove(id) }
            captureFile.delete()
            finish(id, "failure", listOf(itemError(0, "busy")))
        } catch (t: Throwable) {
            synchronized(lock) { running.remove(id) }
            captureFile.delete()
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("media_import", "worker_submit", code)
            val callback = synchronized(lock) { callbacks.remove(id) }
            if (callback != null) {
                if (callback.second) {
                    callback.first.success(envelope(id, "failure", listOf(itemError(0, code))))
                } else {
                    callback.first.error("journal_failed", "Could not save import result", null)
                }
            }
        }
        return true
    }

    private fun importFile(
        id: String,
        index: Int,
        capture: File?,
        uri: Uri?,
        spaceSaver: Boolean = false,
    ): Map<String, Any> {
        val isCapture = capture != null
        val temporary = capture ?: File(photosDir, "$id.$index.part")
        var candidateToCommit = temporary
        val finalFile = File(photosDir, "$id.$index.photo")
        var committed = false
        var error = "copy_failed"
        var mediaStoreTakenMs: Long? = null
        try {
            if (uri != null) {
                mediaStoreTakenMs = queryMediaStoreDateTaken(uri)
                error = "open_failed"
                val input = activity.contentResolver.openInputStream(uri) ?: return itemError(index, error)
                error = "copy_failed"
                input.use { source -> temporary.outputStream().use { source.copyTo(it) } }
            }
            error = "invalid_image"
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(temporary.absolutePath, options)
            if (options.outWidth <= 0 || options.outHeight <= 0) return itemError(index, error)

            if (spaceSaver && !isCapture &&
                maxOf(options.outWidth, options.outHeight) > SPACE_SAVER_TRIGGER_EDGE &&
                !isDynamicMediaCandidate(temporary)
            ) {
                candidateToCommit = transcodeHighResStillIfNeeded(
                    id = id,
                    index = index,
                    sourceFile = temporary,
                    rawWidth = options.outWidth,
                    rawHeight = options.outHeight,
                ) ?: temporary
            }

            error = "commit_failed"
            if (!candidateToCommit.renameTo(finalFile)) return itemError(index, error)
            committed = true
            if (candidateToCommit !== temporary) {
                temporary.delete()
            }
            val record = recordForFile(
                file = finalFile,
                mediaStoreTakenMs = mediaStoreTakenMs,
                allowMotionDetection = !isCapture,
            ) ?: run {
                finalFile.delete()
                MotionPhotoParser.companionTempFile(finalFile).delete()
                MotionPhotoParser.companionVideoFile(finalFile).delete()
                return itemError(index, "invalid_image")
            }
            return mapOf("index" to index, "record" to record)
        } catch (exception: Exception) {
            val classified = ErrorClassifier.classify(exception, error)
            ErrorClassifier.DiagnosticRing.record("media_import", "import_file", classified)
            return itemError(index, error)
        } finally {
            if (!committed) {
                if (candidateToCommit !== temporary) candidateToCommit.delete()
                temporary.delete()
            }
        }
    }

    private fun isDynamicMediaCandidate(file: File): Boolean =
        MotionPhotoParser.isAnimatedGif(file) ||
            MotionPhotoParser.isAnimatedWebp(file) ||
            MotionPhotoParser.findEmbeddedVideoCandidates(file).isNotEmpty()

    /**
     * 省空间高清重编码：仅对非动态且长边 > 4096 的静态照片生效，
     * 按 EXIF 方向归正并等比缩放到长边上限 3840px（JPEG Q92），保留关键 EXIF。
     * 任意异常/OOM 时安全清理临时文件并返回 null，优雅回落原图。
     */
    private fun transcodeHighResStillIfNeeded(
        id: String,
        index: Int,
        sourceFile: File,
        rawWidth: Int,
        rawHeight: Int,
    ): File? {
        val reencoded = File(photosDir, "$id.$index.reencode.part")
        var decoded: Bitmap? = null
        var outputBitmap: Bitmap? = null
        return try {
            val srcExif = try {
                ExifInterface(sourceFile.absolutePath)
            } catch (_: Exception) {
                null
            }
            val orientation = srcExif?.getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            ) ?: ExifInterface.ORIENTATION_NORMAL

            val preservedExif = linkedMapOf<String, String>()
            if (srcExif != null) {
                val keys = listOf(
                    ExifInterface.TAG_DATETIME_ORIGINAL,
                    EXIF_TAG_DATETIME_DIGITIZED,
                    EXIF_TAG_OFFSET_TIME_ORIGINAL,
                    EXIF_TAG_OFFSET_TIME,
                    EXIF_TAG_FOCAL_LENGTH_35MM,
                    ExifInterface.TAG_FOCAL_LENGTH,
                    EXIF_TAG_F_NUMBER,
                    ExifInterface.TAG_MODEL,
                )
                for (key in keys) {
                    val value = srcExif.getAttribute(key)?.trim()
                    if (!value.isNullOrEmpty()) {
                        preservedExif[key] = value
                    }
                }
            }

            var sampleSize = 1
            val rawLongEdge = maxOf(rawWidth, rawHeight)
            while (rawLongEdge / (sampleSize * 2) >= SPACE_SAVER_TARGET_EDGE) {
                sampleSize *= 2
            }
            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            decoded = BitmapFactory.decodeFile(sourceFile.absolutePath, decodeOpts) ?: return null

            val matrix = Matrix()
            when (orientation) {
                ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
                ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
                ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
                ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
                ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
                ExifInterface.ORIENTATION_TRANSPOSE -> {
                    matrix.postRotate(90f)
                    matrix.postScale(-1f, 1f)
                }
                ExifInterface.ORIENTATION_TRANSVERSE -> {
                    matrix.postRotate(270f)
                    matrix.postScale(-1f, 1f)
                }
            }
            val longEdge = maxOf(decoded.width, decoded.height)
            if (longEdge > SPACE_SAVER_TARGET_EDGE) {
                val scale = SPACE_SAVER_TARGET_EDGE.toFloat() / longEdge.toFloat()
                matrix.postScale(scale, scale)
            }

            outputBitmap = if (matrix.isIdentity) {
                decoded
            } else {
                Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
            }
            if (outputBitmap !== decoded) {
                decoded.recycle()
                decoded = null
            }

            reencoded.outputStream().use { out ->
                val ok = outputBitmap.compress(Bitmap.CompressFormat.JPEG, SPACE_SAVER_JPEG_QUALITY, out)
                if (!ok) {
                    reencoded.delete()
                    return null
                }
                out.flush()
                try {
                    out.fd.sync()
                } catch (_: Exception) {
                }
            }

            try {
                val dstExif = ExifInterface(reencoded.absolutePath)
                for ((k, v) in preservedExif) {
                    dstExif.setAttribute(k, v)
                }
                dstExif.setAttribute(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL.toString(),
                )
                dstExif.saveAttributes()
            } catch (_: Exception) {
            }

            val verifyOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(reencoded.absolutePath, verifyOpts)
            if (verifyOpts.outWidth <= 0 || verifyOpts.outHeight <= 0 || reencoded.length() <= 0L) {
                reencoded.delete()
                return null
            }
            reencoded
        } catch (_: Throwable) {
            reencoded.delete()
            null
        } finally {
            try { outputBitmap?.recycle() } catch (_: Exception) {}
            try { decoded?.recycle() } catch (_: Exception) {}
        }
    }

    private fun queryMediaStoreDateTaken(uri: Uri): Long? {
        return try {
            @Suppress("DEPRECATION")
            val projection = arrayOf(MediaStore.Images.Media.DATE_TAKEN)
            activity.contentResolver.query(uri, projection, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return null
                val colIndex = cursor.getColumnIndex(MediaStore.Images.Media.DATE_TAKEN)
                if (colIndex < 0 || cursor.isNull(colIndex)) return null
                val raw = cursor.getLong(colIndex)
                when {
                    raw in 1_000_000_000L..9_999_999_999L -> raw * 1000L
                    raw >= 100_000_000_000L -> raw
                    else -> null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun recordForFile(
        file: File,
        mediaStoreTakenMs: Long? = null,
        allowMotionDetection: Boolean = true,
    ): Map<String, Any>? {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, options)
        if (options.outWidth <= 0 || options.outHeight <= 0) return null
        var width = options.outWidth
        var height = options.outHeight
        val exif = try {
            ExifInterface(file.absolutePath)
        } catch (_: Exception) {
            null
        }
        if (exif != null) {
            val orientation = exif.getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
            if (orientation in listOf(
                    ExifInterface.ORIENTATION_ROTATE_90,
                    ExifInterface.ORIENTATION_ROTATE_270,
                    ExifInterface.ORIENTATION_TRANSPOSE,
                    ExifInterface.ORIENTATION_TRANSVERSE,
                )
            ) {
                val previous = width
                width = height
                height = previous
            }
        }
        val createdAtMs = file.lastModified().takeIf { it > 0 } ?: System.currentTimeMillis()
        val taken = resolveTakenTime(exif, mediaStoreTakenMs, createdAtMs)
        val exifSummary = buildExifSummary(exif)
        val motionMeta = if (allowMotionDetection) {
            MotionPhotoParser.inspectAndExtract(file)
        } else {
            MotionPhotoParser.MotionMediaMetadata(MotionPhotoParser.MEDIA_TYPE_STILL)
        }
        val validMotionVideoPath = motionMeta.motionVideoPath
            ?.takeIf { motionMeta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO && File(it).isFile }
        val resolvedMediaType = if (
            motionMeta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO && validMotionVideoPath == null
        ) {
            MotionPhotoParser.MEDIA_TYPE_STILL
        } else {
            motionMeta.mediaType
        }
        val record = mutableMapOf<String, Any>(
            "path" to file.absolutePath,
            "width" to width,
            "height" to height,
            "aspectHint" to if (width >= height) "landscape" else "portrait",
            "dateLabel" to taken.dateLabel,
            "timeLabel" to taken.timeLabel,
            "createdAtMs" to createdAtMs,
            "takenTimeSource" to taken.source,
            "mediaType" to resolvedMediaType,
        )
        if (taken.takenAtMs != null) {
            record["takenAtMs"] = taken.takenAtMs
        }
        if (exifSummary != null) {
            record["exifSummary"] = exifSummary
        }
        if (resolvedMediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO && validMotionVideoPath != null) {
            record["motionVideoPath"] = validMotionVideoPath
            val durationMs = motionMeta.motionDurationMs
            if (durationMs != null && durationMs > 0) {
                record["motionDurationMs"] = durationMs
            }
            record["hasMotionAudio"] = motionMeta.hasMotionAudio ?: false
        }
        return record
    }

    private fun resolveTakenTime(
        exif: ExifInterface?,
        mediaStoreTakenMs: Long?,
        fallbackCreatedAtMs: Long,
    ): TakenTimeMeta {
        if (exif != null) {
            val rawDateTime = exif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL)?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?: exif.getAttribute(EXIF_TAG_DATETIME_DIGITIZED)?.trim()?.takeIf { it.isNotEmpty() }
            if (rawDateTime != null) {
                val match = EXIF_DATE_REGEX.matchEntire(rawDateTime)
                if (match != null) {
                    val year = match.groupValues[1].toIntOrNull()
                    val month = match.groupValues[2].toIntOrNull()
                    val day = match.groupValues[3].toIntOrNull()
                    val hour = match.groupValues[4].toIntOrNull()
                    val minute = match.groupValues[5].toIntOrNull()
                    val second = match.groupValues[6].ifEmpty { "00" }.toIntOrNull()
                    if (year != null && year in 1970..2100 &&
                        month != null && month in 1..12 &&
                        day != null && day in 1..31 &&
                        hour != null && hour in 0..23 &&
                        minute != null && minute in 0..59 &&
                        second != null && second in 0..59
                    ) {
                        val rawOffset = exif.getAttribute(EXIF_TAG_OFFSET_TIME_ORIGINAL)?.trim()
                            ?.takeIf { it.isNotEmpty() }
                            ?: exif.getAttribute(EXIF_TAG_OFFSET_TIME)?.trim()?.takeIf { it.isNotEmpty() }
                        val zone = parseExifTimeZone(rawOffset) ?: TimeZone.getDefault()
                        val parser = SimpleDateFormat("yyyy:MM:dd HH:mm:ss", Locale.US).apply {
                            isLenient = false
                            timeZone = zone
                        }
                        val normalizedInput = "${match.groupValues[1]}:${match.groupValues[2]}:${match.groupValues[3]} ${match.groupValues[4]}:${match.groupValues[5]}:${second.toString().padStart(2, '0')}"
                        val parsedMs = try {
                            parser.parse(normalizedInput)?.time
                        } catch (_: Exception) {
                            null
                        }
                        if (parsedMs != null && parsedMs > 0L) {
                            return TakenTimeMeta(
                                takenAtMs = parsedMs,
                                dateLabel = "${match.groupValues[1]}.${match.groupValues[2]}.${match.groupValues[3]}",
                                timeLabel = "${match.groupValues[4]}:${match.groupValues[5]}",
                                source = "exif",
                            )
                        }
                    }
                }
            }
        }
        if (mediaStoreTakenMs != null && mediaStoreTakenMs > 0L) {
            val date = Date(mediaStoreTakenMs)
            return TakenTimeMeta(
                takenAtMs = mediaStoreTakenMs,
                dateLabel = SimpleDateFormat("yyyy.MM.dd", Locale.US).format(date),
                timeLabel = SimpleDateFormat("HH:mm", Locale.US).format(date),
                source = "media_store",
            )
        }
        val fallbackDate = Date(fallbackCreatedAtMs)
        return TakenTimeMeta(
            takenAtMs = null,
            dateLabel = SimpleDateFormat("yyyy.MM.dd", Locale.US).format(fallbackDate),
            timeLabel = SimpleDateFormat("HH:mm", Locale.US).format(fallbackDate),
            source = "unknown",
        )
    }

    private fun parseExifTimeZone(rawOffset: String?): TimeZone? {
        val trimmed = rawOffset?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        if (!EXIF_OFFSET_REGEX.matches(trimmed)) return null
        val tzId = when {
            trimmed == "Z" -> "GMT"
            trimmed.length == 5 -> "GMT${trimmed.substring(0, 3)}:${trimmed.substring(3, 5)}"
            else -> "GMT$trimmed"
        }
        return TimeZone.getTimeZone(tzId)
    }

    private fun buildExifSummary(exif: ExifInterface?): String? {
        if (exif == null) return null
        val focal35 = exif.getAttributeInt(EXIF_TAG_FOCAL_LENGTH_35MM, -1)
        val focalLabel = if (focal35 > 0) {
            "${focal35}mm"
        } else {
            parsePositiveRationalOrDouble(exif.getAttribute(ExifInterface.TAG_FOCAL_LENGTH))
                ?.let { "${formatCleanNumber(it)}mm" }
        }
        val apertureLabel = parsePositiveRationalOrDouble(exif.getAttribute(EXIF_TAG_F_NUMBER))
            ?.let { "f/${formatCleanNumber(it)}" }
        val modelLabel = exif.getAttribute(ExifInterface.TAG_MODEL)?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?.let { if (it.length > 24) it.substring(0, 24).trim() else it }

        return when {
            focalLabel != null && apertureLabel != null -> "$focalLabel · $apertureLabel"
            modelLabel != null && focalLabel != null -> "$modelLabel · $focalLabel"
            modelLabel != null && apertureLabel != null -> "$modelLabel · $apertureLabel"
            focalLabel != null -> focalLabel
            apertureLabel != null -> apertureLabel
            modelLabel != null -> modelLabel
            else -> null
        }
    }

    private fun parsePositiveRationalOrDouble(raw: String?): Double? {
        val trimmed = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val value = if ('/' in trimmed) {
            val parts = trimmed.split('/', limit = 2)
            val num = parts[0].trim().toDoubleOrNull()
            val den = parts.getOrNull(1)?.trim()?.toDoubleOrNull()
            if (num == null || den == null || den == 0.0) null else num / den
        } else {
            trimmed.toDoubleOrNull()
        }
        return value?.takeIf { it.isFinite() && it > 0.0 }
    }

    private fun formatCleanNumber(value: Double): String {
        val rounded = Math.round(value * 10.0) / 10.0
        return if (rounded % 1.0 == 0.0) {
            rounded.toInt().toString()
        } else {
            String.format(Locale.US, "%.1f", rounded)
        }
    }

    private fun checkpoint(id: String, items: List<Map<String, Any>>, total: Int? = null) {
        synchronized(lock) {
            val journal = readJournal(id) ?: throw IllegalStateException("Import journal is unavailable")
            journal.put("state", "working").put("items", JSONArray(items))
            if (total != null) journal.put("total", total)
            writeJournal(id, journal)
        }
    }

    private fun finish(id: String, status: String, items: List<Map<String, Any>>) {
        val value = envelope(id, status, items)
        synchronized(lock) {
            if (status == "success" || status == "partial") {
                writeJournal(id, JSONObject(value).put("state", "ready"))
            } else journalFile(id).delete()
        }
        main.post {
            val callback = synchronized(lock) { callbacks.remove(id) } ?: return@post
            if (callback.second) callback.first.success(value)
            else {
                val records = items.mapNotNull { it["record"] }
                if (status == "failure") callback.first.error("import_failed", "Media import failed", null)
                else if (callback.third) callback.first.success(records.firstOrNull())
                else callback.first.success(records)
            }
        }
    }

    private fun itemError(index: Int, code: String): Map<String, Any> = mapOf("index" to index, "errorCode" to code)
    private fun envelope(id: String?, status: String, items: List<Map<String, Any>>): Map<String, Any?> =
        mapOf("operationId" to id, "status" to status, "items" to items)

    fun pending(result: MethodChannel.Result) {
        submit(result) {
            synchronized(lock) {
                val nowMs = System.currentTimeMillis()
                val currentActiveId = activeId
                val liveIds = mutableSetOf<String>().apply {
                    currentActiveId?.let(::add)
                    addAll(running)
                }
                journalDir.listFiles()?.filter { it.extension == "tmp" }?.forEach { tmpFile ->
                    val prefix = tmpFile.nameWithoutExtension
                    if (prefix !in liveIds) {
                        tmpFile.delete()
                    }
                }
                val recoveredList = journalDir.listFiles()?.filter { it.extension == "json" }?.mapNotNull { file ->
                    val id = file.nameWithoutExtension
                    val json = readJournal(id) ?: return@mapNotNull null
                    val state = json.optString("state")
                    if (state == "awaiting" && id != currentActiveId && !running.contains(id)) {
                        val createdAt = json.optLong("createdAtMs", 0L).takeIf { it > 0L } ?: file.lastModified()
                        if (createdAt > 0L && nowMs - createdAt >= AWAITING_EXPIRE_MS) {
                            deleteTempFilesForOperation(id)
                            file.delete()
                            return@mapNotNull null
                        }
                        liveIds.add(id)
                        return@mapNotNull null
                    }
                    if (state == "working" && !running.contains(id)) {
                        val saved = json.optJSONArray("items") ?: JSONArray()
                        val known = (0 until saved.length()).mapNotNull { saved.optJSONObject(it)?.optInt("index") }.toMutableSet()
                        val isCapture = json.optBoolean("capture")
                        val prefix = "$id."
                        photosDir.listFiles()?.filter { it.name.startsWith(prefix) && it.name.endsWith(".photo") }?.forEach { photo ->
                            val index = photo.name.removePrefix(prefix).removeSuffix(".photo").toIntOrNull()
                            if (index != null && index !in known) {
                                val record = recordForFile(photo, allowMotionDetection = !isCapture)
                                if (record != null) { saved.put(JSONObject(mapOf("index" to index, "record" to record))); known.add(index) }
                            }
                        }
                        val capture = File(photosDir, "$id.capture.part.jpg")
                        if (isCapture && 0 !in known && capture.isFile) {
                            val item = importFile(id, 0, capture, null)
                            saved.put(JSONObject(item))
                            known.add(0)
                        }
                        deleteTempFilesForOperation(id)
                        val total = json.optInt("total", -1).takeIf { it >= 0 }
                        if ((0 until saved.length()).any { saved.optJSONObject(it)?.has("record") == true }) {
                            for (index in interruptedImportIndices(total, known, isCapture)) {
                                saved.put(JSONObject().put("index", index).put("errorCode", "interrupted"))
                            }
                            val successes = (0 until saved.length()).count { saved.optJSONObject(it)?.has("record") == true }
                            val status = if (successes == saved.length()) "success" else "partial"
                            json.put("status", status)
                                .put("state", "ready").put("items", saved)
                            writeJournal(id, json)
                        } else {
                            file.delete()
                            return@mapNotNull null
                        }
                    }
                    if (json.optString("state") != "ready") {
                        if (file.exists()) liveIds.add(id)
                        return@mapNotNull null
                    }
                    liveIds.add(id)
                    recoverableEnvelope(json)
                } ?: emptyList()

                // 仅清理非活跃操作遗留的 .part / .part.jpg / .motion.part 孤儿临时文件，绝不触碰已提交 .photo 与 .motion.mp4 文件。
                photosDir.listFiles()?.filter {
                    it.isFile && isTempMediaFile(it.name)
                }?.forEach { orphanTmp ->
                    val prefixId = orphanTmp.name.substringBefore('.', "")
                    if (prefixId !in liveIds) {
                        val hasJournal = validId(prefixId) && journalFile(prefixId).exists()
                        val isExpired = orphanTmp.lastModified() > 0L && nowMs - orphanTmp.lastModified() >= AWAITING_EXPIRE_MS
                        if (!hasJournal || isExpired) {
                            orphanTmp.delete()
                        }
                    }
                }
                // 同步清理 user_audio/ 下超过宽限期且非活跃的 *.audio.part 临时文件，绝不触碰已提交音频。
                cleanupOrphanAudioParts(
                    audioDir = audioDir,
                    activeTempName = AudioImportController.activeTempFileName,
                    nowMs = nowMs,
                    expireMs = AUDIO_PART_EXPIRE_MS,
                )
                recoveredList
            }
        }
    }

    private fun isTempMediaFile(name: String): Boolean =
        name.endsWith(".part") || name.endsWith(".part.jpg") || name.endsWith(".motion.part")

    private fun deleteTempFilesForOperation(id: String) {
        val prefix = "$id."
        photosDir.listFiles()?.filter {
            it.name.startsWith(prefix) && isTempMediaFile(it.name)
        }?.forEach { it.delete() }
    }

    private fun recoverableEnvelope(journal: JSONObject): Map<String, Any?>? {
        val items = journal.optJSONArray("items") ?: return null
        val available = (0 until items.length()).mapNotNull { index ->
            val item = items.optJSONObject(index) ?: return@mapNotNull null
            val record = item.optJSONObject("record")
            if (record == null) {
                jsonToMap(item)
            } else if (File(record.optString("path")).isFile) {
                val mappedItem = jsonToMap(item).toMutableMap()
                val mappedRecord = (mappedItem["record"] as? Map<*, *>)
                    ?.entries
                    ?.associate { (k, v) -> k.toString() to v }
                    ?.toMutableMap()
                if (mappedRecord != null) {
                    val mediaType = mappedRecord["mediaType"] as? String
                    val motionVideoPath = mappedRecord["motionVideoPath"] as? String
                    if (mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                        (motionVideoPath.isNullOrBlank() || !File(motionVideoPath).isFile)
                    ) {
                        mappedRecord["mediaType"] = MotionPhotoParser.MEDIA_TYPE_STILL
                        mappedRecord.remove("motionVideoPath")
                        mappedRecord.remove("motionDurationMs")
                        mappedRecord.remove("hasMotionAudio")
                    } else if (mediaType.isNullOrBlank()) {
                        mappedRecord["mediaType"] = MotionPhotoParser.MEDIA_TYPE_STILL
                    }
                    mappedItem["record"] = mappedRecord
                }
                mappedItem
            } else {
                itemError(item.optInt("index"), "missing_file")
            }
        }
        val count = available.count { it.containsKey("record") }
        if (count == 0) return null
        return mapOf(
            "operationId" to journal.optString("operationId"),
            "status" to if (count == available.size) "success" else "partial",
            "items" to available,
        )
    }

    fun acknowledge(id: String?, result: MethodChannel.Result) {
        submit(result) {
            if (id == null || !validId(id)) false
            else synchronized(lock) {
                val file = journalFile(id)
                !file.exists() || (readJournal(id)?.optString("state") == "ready" && file.delete())
            }
        }
    }

    fun delete(path: String?, result: MethodChannel.Result) {
        submit(result) {
            try {
                if (!isDeletablePrivateMediaPath(path, photosDir, audioDir)) {
                    ErrorClassifier.DiagnosticRing.record("media_import", "delete", ErrorClassifier.CODE_PERMISSION_DENIED)
                    return@submit false
                }
                val file = File(path!!.trim()).canonicalFile
                !file.exists() || (file.isFile && file.delete())
            } catch (error: Exception) {
                ErrorClassifier.DiagnosticRing.record("media_import", "delete", ErrorClassifier.classify(error))
                false
            }
        }
    }

    private fun submit(result: MethodChannel.Result, operation: () -> Any?) {
        try {
            queryWorker.execute {
                try { val value = operation(); main.post { result.success(value) } }
                catch (t: Throwable) {
                    ErrorClassifier.DiagnosticRing.record("media_import", "worker", ErrorClassifier.classify(t))
                    main.post { result.error("media_error", "Media operation failed", null) }
                }
            }
        } catch (_: RejectedExecutionException) {
            ErrorClassifier.DiagnosticRing.record("media_import", "worker", ErrorClassifier.CODE_BUSY)
            result.error("busy", "Media worker is busy", null)
        }
    }

    private fun validId(id: String) = try { UUID.fromString(id).toString() == id } catch (_: Exception) { false }
    private fun journalFile(id: String) = File(journalDir, "$id.json")
    private fun readJournal(id: String): JSONObject? = try {
        if (!validId(id)) null else JSONObject(journalFile(id).readText())
    } catch (_: Exception) { null }
    private fun writeJournal(id: String, json: JSONObject) {
        val temp = File(journalDir, "$id.tmp")
        temp.outputStream().use { it.write(json.toString().toByteArray(Charsets.UTF_8)); it.fd.sync() }
        android.system.Os.rename(temp.absolutePath, journalFile(id).absolutePath)
    }
    private fun jsonToMap(json: JSONObject): Map<String, Any?> = json.keys().asSequence().associateWith { key -> jsonValue(json.get(key)) }
    private fun jsonValue(value: Any?): Any? = when (value) {
        JSONObject.NULL -> null
        is JSONObject -> jsonToMap(value)
        is JSONArray -> (0 until value.length()).map { jsonValue(value.get(it)) }
        else -> value
    }
}

internal fun interruptedImportIndices(total: Int?, known: Set<Int>, capture: Boolean): List<Int> =
    if (total != null) (0 until total).filter { it !in known }
    else if (capture) emptyList()
    else listOf((known.maxOrNull() ?: -1) + 1)

/**
 * 校验路径是否严格位于应用私有 `user_photos` 或 `user_audio` 单层目录内（防路径穿越）。
 */
internal fun isDeletablePrivateMediaPath(path: String?, photosDir: File, audioDir: File): Boolean {
    val trimmed = path?.trim()
    if (trimmed.isNullOrEmpty()) return false
    return try {
        val canonical = File(trimmed).canonicalFile
        val parent = canonical.parentFile ?: return false
        parent == photosDir.canonicalFile || parent == audioDir.canonicalFile
    } catch (_: Exception) {
        false
    }
}

/**
 * 清理 `user_audio/` 下非活跃且已超过宽限期的 `*.audio.part` 孤儿临时文件，绝不触碰已提交音频。
 */
internal fun cleanupOrphanAudioParts(
    audioDir: File,
    activeTempName: String?,
    nowMs: Long,
    expireMs: Long = 60L * 60L * 1000L,
): Int {
    if (!audioDir.isDirectory) return 0
    var removed = 0
    audioDir.listFiles()?.forEach { file ->
        if (!file.isFile || !file.name.endsWith(".audio.part")) return@forEach
        if (activeTempName != null && file.name == activeTempName) return@forEach
        val modified = file.lastModified()
        val expired = modified <= 0L || (nowMs - modified >= expireMs)
        if (expired && file.delete()) {
            removed++
        }
    }
    return removed
}
