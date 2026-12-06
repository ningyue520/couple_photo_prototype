package com.withyou.couple_photo_prototype

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.system.Os
import androidx.core.content.FileProvider
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Collections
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
class MediaImportController(
    private val activity: Activity,
    private val storageGate: StorageMaintenanceGate = StorageMaintenanceGate(),
) {
    companion object {
        const val PICK_REQUEST = 4101
        const val CAPTURE_REQUEST = 4102
        const val MAX_IMPORT_PHOTOS = 100
        private const val CHECKPOINT_BATCH_STRIDE = 5
        private const val COPY_BUFFER_SIZE = 32 * 1024
        private const val SPACE_SAFETY_MARGIN_BYTES = 32L * 1024L * 1024L
        private const val SPACE_SAVER_TRIGGER_EDGE = 4096
        private const val SPACE_SAVER_TARGET_EDGE = 3840
        private const val SPACE_SAVER_JPEG_QUALITY = 92
        private const val AWAITING_EXPIRE_MS = 24L * 60L * 60L * 1000L
        private const val AUDIO_PART_EXPIRE_MS = 60L * 60L * 1000L
        private const val ORPHAN_MEDIA_GRACE_MS = 7L * 24L * 60L * 60L * 1000L
        private const val STATE_OPERATION = "media_operation_id"
        private val EXIF_DATE_REGEX = Regex("""^(\d{4}):(\d{2}):(\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?$""")
        private val EXIF_OFFSET_REGEX = Regex("""^(Z|[+-]\d{2}:?\d{2})$""")
        private val PRESERVED_EXIF_TAGS = listOf(
            ExifInterface.TAG_DATETIME_ORIGINAL,
            ExifInterface.TAG_DATETIME_DIGITIZED,
            ExifInterface.TAG_DATETIME,
            ExifInterface.TAG_OFFSET_TIME_ORIGINAL,
            ExifInterface.TAG_OFFSET_TIME,
            ExifInterface.TAG_SUBSEC_TIME_ORIGINAL,
            ExifInterface.TAG_SUBSEC_TIME,
            ExifInterface.TAG_MAKE,
            ExifInterface.TAG_MODEL,
            ExifInterface.TAG_LENS_MAKE,
            ExifInterface.TAG_LENS_MODEL,
            ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM,
            ExifInterface.TAG_FOCAL_LENGTH,
            ExifInterface.TAG_F_NUMBER,
            ExifInterface.TAG_EXPOSURE_TIME,
            ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY,
            ExifInterface.TAG_EXPOSURE_BIAS_VALUE,
            ExifInterface.TAG_WHITE_BALANCE,
            ExifInterface.TAG_GPS_LATITUDE,
            ExifInterface.TAG_GPS_LATITUDE_REF,
            ExifInterface.TAG_GPS_LONGITUDE,
            ExifInterface.TAG_GPS_LONGITUDE_REF,
            ExifInterface.TAG_GPS_ALTITUDE,
            ExifInterface.TAG_GPS_ALTITUDE_REF,
            ExifInterface.TAG_GPS_TIMESTAMP,
            ExifInterface.TAG_GPS_DATESTAMP,
            ExifInterface.TAG_GPS_PROCESSING_METHOD,
        )
        private val worker = ThreadPoolExecutor(1, 1, 0, TimeUnit.SECONDS, ArrayBlockingQueue(12))
        private val queryWorker = Executors.newSingleThreadExecutor()
        private val main = Handler(Looper.getMainLooper())
        private val callbacks = mutableMapOf<String, Triple<MethodChannel.Result, Boolean, Boolean>>()
        private val running = mutableSetOf<String>()
        private val lock = Any()
    }

    private class CodedMediaException(
        override val errorCode: String,
        message: String,
    ) : Exception(message), CodedError

    private data class TakenTimeMeta(
        val takenAtMs: Long?,
        val dateLabel: String,
        val timeLabel: String,
        val source: String,
    )

    private data class OrphanScanSummary(
        val orphanCount: Int,
        val orphanBytes: Long,
        val reclaimedBytes: Long,
    )

    private val filesDir = activity.filesDir
    private val photosDir = File(filesDir, "user_photos").apply { mkdirs() }
    private val audioDir = File(filesDir, "user_audio").apply { mkdirs() }
    private val voiceDir = File(filesDir, VoiceNoteSupport.USER_VOICE_DIR_NAME)
    private val journalDir = File(filesDir, "media_imports").apply { mkdirs() }
    private val cameraCacheDir = File(activity.cacheDir, "camera_cache").apply { mkdirs() }
    private val instanceOperationIds = Collections.synchronizedSet(mutableSetOf<String>())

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
                File(cameraCacheDir, "$current.capture.part.jpg").delete()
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
            File(cameraCacheDir, "$current.capture.part.jpg").delete()
            File(photosDir, "$current.capture.part.jpg").delete()
            finish(current, "cancelled", emptyList())
        }
        val ownedIds = synchronized(instanceOperationIds) {
            val copy = instanceOperationIds.toList()
            instanceOperationIds.clear()
            copy
        }
        synchronized(lock) {
            for (opId in ownedIds) {
                if (opId != current) {
                    callbacks.remove(opId)
                }
            }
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

    fun pick(
        result: MethodChannel.Result,
        detailed: Boolean,
        spaceSaver: Boolean = false,
        maxCount: Int = MAX_IMPORT_PHOTOS,
    ) = launch(result, detailed, capture = false, spaceSaver = spaceSaver, maxCount = maxCount)

    fun capture(result: MethodChannel.Result, detailed: Boolean) =
        launch(result, detailed, capture = true, spaceSaver = false, maxCount = 1)

    /**
     * 供内置全分类选图器直接按 MediaStore Content URI 批量原图导入：
     * 复用完整防转码拷入、单趟 SHA-256/dHash、实况伴生提取、断点日志与进度事件管线。
     */
    fun importUris(
        uris: List<String>,
        result: MethodChannel.Result,
        detailed: Boolean,
        spaceSaver: Boolean = false,
        maxCount: Int = MAX_IMPORT_PHOTOS,
    ) {
        if (storageGate.isExclusiveActive) {
            if (detailed) {
                result.success(envelope(null, "failure", listOf(itemError(0, ErrorClassifier.CODE_RESTORE_IN_PROGRESS))))
            } else {
                result.error(ErrorClassifier.CODE_RESTORE_IN_PROGRESS, "Storage maintenance is in progress.", null)
            }
            return
        }
        val parsedUris = uris.mapNotNull { raw ->
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) null else try {
                Uri.parse(trimmed)
            } catch (_: Exception) {
                null
            }
        }
        if (parsedUris.isEmpty()) {
            if (detailed) {
                result.success(envelope(null, "failure", listOf(itemError(0, "missing_data"))))
            } else {
                result.success(emptyList<Any>())
            }
            return
        }
        val effectiveMaxCount = maxCount.coerceIn(1, MAX_IMPORT_PHOTOS)
        val id = UUID.randomUUID().toString()
        val journal = JSONObject()
            .put("operationId", id)
            .put("state", "awaiting")
            .put("capture", false)
            .put("spaceSaver", spaceSaver)
            .put("maxCount", effectiveMaxCount)
            .put("createdAtMs", System.currentTimeMillis())
            .put("items", JSONArray())
        try {
            storageGate.withSharedAccess {
                writeJournal(id, journal)
            }
            instanceOperationIds.add(id)
            synchronized(lock) { callbacks[id] = Triple(result, detailed, false) }
            enqueueImportWorker(
                id = id,
                capture = false,
                captureFile = null,
                uris = parsedUris,
                spaceSaver = spaceSaver,
                maxImportCount = effectiveMaxCount,
            )
        } catch (error: Exception) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("media_import", "import_uris_init", code)
            journalFile(id).delete()
            instanceOperationIds.remove(id)
            synchronized(lock) { callbacks.remove(id) }
            if (detailed) {
                result.success(envelope(null, "failure", listOf(itemError(0, code))))
            } else {
                result.error(code, "Could not start URI import.", null)
            }
        }
    }

    private fun launch(
        result: MethodChannel.Result,
        detailed: Boolean,
        capture: Boolean,
        spaceSaver: Boolean,
        maxCount: Int,
    ) {
        if (storageGate.isExclusiveActive) {
            if (detailed) {
                result.success(envelope(null, "failure", listOf(itemError(0, ErrorClassifier.CODE_RESTORE_IN_PROGRESS))))
            } else {
                result.error(ErrorClassifier.CODE_RESTORE_IN_PROGRESS, "Storage maintenance is in progress.", null)
            }
            return
        }
        val staleId = activeId
        if (staleId != null) {
            val hasRunning = synchronized(lock) { running.isNotEmpty() }
            if (!hasRunning && activity.hasWindowFocus()) {
                onHostPaused()
                activeId = null
                File(cameraCacheDir, "$staleId.capture.part.jpg").delete()
                File(photosDir, "$staleId.capture.part.jpg").delete()
                ErrorClassifier.DiagnosticRing.record("media_import", "stale_reclaim", ErrorClassifier.CODE_CANCELLED)
                finish(staleId, "cancelled", emptyList())
            } else {
                if (detailed) result.success(envelope(null, "failure", listOf(itemError(0, ErrorClassifier.CODE_BUSY))))
                else result.error(ErrorClassifier.CODE_BUSY, "A media operation is already in progress.", null)
                return
            }
        }
        val effectiveMaxCount = maxCount.coerceIn(1, MAX_IMPORT_PHOTOS)
        val id = UUID.randomUUID().toString()
        cameraCacheDir.mkdirs()
        val captureTempFile = File(cameraCacheDir, "$id.capture.part.jpg")
        val journal = JSONObject().put("operationId", id).put("state", "awaiting")
            .put("capture", capture).put("spaceSaver", !capture && spaceSaver)
            .put("maxCount", effectiveMaxCount)
            .put("createdAtMs", System.currentTimeMillis())
            .put("items", JSONArray())
        try {
            storageGate.withSharedAccess {
                writeJournal(id, journal)
            }
            activeId = id
            instanceOperationIds.add(id)
            synchronized(lock) { callbacks[id] = Triple(result, detailed, capture) }
            val intent = if (capture) {
                val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", captureTempFile)
                Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                    putExtra(MediaStore.EXTRA_OUTPUT, uri)
                    addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val pickLimit = minOf(effectiveMaxCount, MediaStore.getPickImagesMaxLimit().coerceAtLeast(1))
                Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                    type = "image/*"
                    putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, pickLimit)
                }
            } else documentIntent()
            @Suppress("DEPRECATION")
            try {
                activity.startActivityForResult(intent, if (capture) CAPTURE_REQUEST else PICK_REQUEST)
            } catch (error: Exception) {
                if (capture || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) throw error
                @Suppress("DEPRECATION")
                activity.startActivityForResult(documentIntent(), PICK_REQUEST)
            }
        } catch (error: Exception) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record(
                "media_import",
                if (capture) "launch_capture" else "launch_pick",
                code,
            )
            captureTempFile.delete()
            journalFile(id).delete()
            activeId = null
            instanceOperationIds.remove(id)
            synchronized(lock) { callbacks.remove(id) }
            if (detailed) {
                val reported = if (code == ErrorClassifier.CODE_RESTORE_IN_PROGRESS) code else "unavailable"
                result.success(envelope(null, "failure", listOf(itemError(0, reported))))
            } else {
                result.error(if (capture) "camera_unavailable" else "picker_unavailable", "Media unavailable", null)
            }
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
        val captureFile = File(cameraCacheDir, "$id.capture.part.jpg")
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
        val initialJournal = readJournal(id)
        val spaceSaver = !capture && (initialJournal?.optBoolean("spaceSaver", false) == true)
        val maxImportCount = (initialJournal?.optInt("maxCount", MAX_IMPORT_PHOTOS) ?: MAX_IMPORT_PHOTOS)
            .coerceIn(1, MAX_IMPORT_PHOTOS)
        enqueueImportWorker(
            id = id,
            capture = capture,
            captureFile = captureFile,
            uris = uris,
            spaceSaver = spaceSaver,
            maxImportCount = maxImportCount,
        )
        return true
    }

    private fun enqueueImportWorker(
        id: String,
        capture: Boolean,
        captureFile: File?,
        uris: List<Uri>,
        spaceSaver: Boolean,
        maxImportCount: Int,
    ) {
        val total = if (capture) 1 else uris.size
        try {
            synchronized(lock) { running.add(id) }
            storageGate.withSharedAccess {
                checkpoint(id, emptyList(), total)
            }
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
                        val item = try {
                            storageGate.withSharedAccess {
                                importFile(id, 0, captureFile, null, spaceSaver = false)
                            }
                        } catch (error: Exception) {
                            itemError(0, ErrorClassifier.classify(error, "copy_failed"))
                        }
                        items.add(item)
                        processed = 1
                        if (item.containsKey("record")) succeeded++ else failed++
                        storageGate.withSharedAccess { checkpoint(id, items) }
                        emitProgress(id, processed, total, succeeded, failed)
                    } else if (uris.isEmpty()) {
                        items.add(itemError(0, "missing_data"))
                    } else {
                        uris.forEachIndexed { index, uri ->
                            val item = if (index < maxImportCount) {
                                try {
                                    storageGate.withSharedAccess {
                                        importFile(id, index, null, uri, spaceSaver = spaceSaver)
                                    }
                                } catch (error: Exception) {
                                    itemError(index, ErrorClassifier.classify(error, "copy_failed"))
                                }
                            } else {
                                itemError(index, "selection_limit")
                            }
                            items.add(item)
                            processed++
                            if (item.containsKey("record")) succeeded++ else failed++
                            val shouldCheckpoint = (index + 1) % CHECKPOINT_BATCH_STRIDE == 0 || index == uris.lastIndex
                            if (shouldCheckpoint) {
                                try {
                                    storageGate.withSharedAccess { checkpoint(id, items) }
                                } catch (_: StorageFrozenException) {
                                }
                            }
                            emitProgress(id, processed, total, succeeded, failed)
                        }
                    }
                    val successes = items.count { it.containsKey("record") }
                    val status = when {
                        successes == items.size -> "success"
                        successes > 0 -> "partial"
                        else -> "failure"
                    }
                    finish(id, status, items)
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("media_import", "worker", code)
                    captureFile?.delete()
                    deleteTempFilesForOperation(id)
                    main.post {
                        instanceOperationIds.remove(id)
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
            captureFile?.delete()
            finish(id, "failure", listOf(itemError(0, ErrorClassifier.CODE_BUSY)))
        } catch (error: StorageFrozenException) {
            synchronized(lock) { running.remove(id) }
            captureFile?.delete()
            finish(id, "failure", listOf(itemError(0, error.errorCode)))
        } catch (t: Throwable) {
            synchronized(lock) { running.remove(id) }
            captureFile?.delete()
            instanceOperationIds.remove(id)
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
    }

    private fun copyStreamSyncedAndHash(source: InputStream, destFile: File): String {
        photosDir.mkdirs()
        val usable = photosDir.usableSpace
        if (usable > 0L && usable < SPACE_SAFETY_MARGIN_BYTES) {
            throw CodedMediaException(ErrorClassifier.CODE_DISK_FULL, "Insufficient storage space before photo import")
        }
        val budget = if (usable > 0L) (usable - SPACE_SAFETY_MARGIN_BYTES).coerceAtLeast(0L) else Long.MAX_VALUE
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(COPY_BUFFER_SIZE)
        var written = 0L
        FileOutputStream(destFile).use { out ->
            while (true) {
                val read = source.read(buffer)
                if (read <= 0) break
                written += read.toLong()
                if (written > budget) {
                    throw CodedMediaException(ErrorClassifier.CODE_DISK_FULL, "Photo import exceeded available space margin")
                }
                out.write(buffer, 0, read)
                digest.update(buffer, 0, read)
            }
            out.flush()
            try {
                out.fd.sync()
            } catch (_: Exception) {
            }
        }
        if (written <= 0L) {
            throw CodedMediaException("invalid_image", "Empty image stream")
        }
        return MediaFingerprintMath.toHex(digest.digest())
    }

    private fun importFile(
        id: String,
        index: Int,
        capture: File?,
        uri: Uri?,
        spaceSaver: Boolean = false,
    ): Map<String, Any> {
        val isCapture = capture != null
        val temporary = File(photosDir, "$id.$index.part")
        var candidateToCommit = temporary
        val finalFile = File(photosDir, "$id.$index.photo")
        var committed = false
        var error = "copy_failed"
        var mediaStoreTakenMs: Long? = null
        var computedSha256: String? = null
        var precomputedCandidates: List<MotionPhotoParser.EmbeddedVideoRange>? = null
        var transcodedStill = false
        try {
            if (capture != null) {
                if (!capture.isFile || capture.length() <= 0L) {
                    return itemError(index, "invalid_image")
                }
                error = "copy_failed"
                computedSha256 = BufferedInputStream(FileInputStream(capture), COPY_BUFFER_SIZE).use { source ->
                    copyStreamSyncedAndHash(source, temporary)
                }
            } else if (uri != null) {
                error = "open_failed"
                if (!LaunchIntentRules.isSafeSharedImageUri(uri.toString())) {
                    return itemError(index, error)
                }
                if (uri.scheme.equals("file", ignoreCase = true)) {
                    val rawPath = uri.path ?: return itemError(index, error)
                    val canonicalTarget = try {
                        File(rawPath).canonicalPath.replace('\\', '/')
                    } catch (_: Exception) {
                        return itemError(index, error)
                    }
                    val appSandboxRoot = try {
                        activity.filesDir.parentFile?.canonicalPath?.replace('\\', '/')
                    } catch (_: Exception) {
                        null
                    }
                    if (appSandboxRoot != null &&
                        (canonicalTarget == appSandboxRoot || canonicalTarget.startsWith("$appSandboxRoot/"))
                    ) {
                        return itemError(index, error)
                    }
                }
                mediaStoreTakenMs = queryMediaStoreDateTaken(uri)
                val input = activity.contentResolver.openInputStream(uri) ?: return itemError(index, error)
                error = "copy_failed"
                computedSha256 = input.use { source ->
                    copyStreamSyncedAndHash(source, temporary)
                }
            } else {
                return itemError(index, "missing_data")
            }

            error = "invalid_image"
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(temporary.absolutePath, options)
            if (options.outWidth <= 0 || options.outHeight <= 0) return itemError(index, error)

            if (spaceSaver && !isCapture &&
                maxOf(options.outWidth, options.outHeight) > SPACE_SAVER_TRIGGER_EDGE
            ) {
                val isAnimated = MotionPhotoParser.isAnimatedGif(temporary) ||
                    MotionPhotoParser.isAnimatedWebp(temporary) ||
                    MotionPhotoParser.isAnimatedPng(temporary)
                if (!isAnimated) {
                    val embedded = MotionPhotoParser.findEmbeddedVideoCandidates(temporary)
                    precomputedCandidates = embedded
                    if (embedded.isEmpty()) {
                        val reencoded = transcodeHighResStillIfNeeded(
                            id = id,
                            index = index,
                            sourceFile = temporary,
                            rawWidth = options.outWidth,
                            rawHeight = options.outHeight,
                        )
                        if (reencoded != null) {
                            candidateToCommit = reencoded
                            transcodedStill = true
                            computedSha256 = MediaFingerprintMath.computeSha256(reencoded)
                        }
                    }
                }
            }

            error = "commit_failed"
            Os.rename(candidateToCommit.absolutePath, finalFile.absolutePath)
            committed = true
            if (candidateToCommit !== temporary) {
                temporary.delete()
            }
            if (capture != null) {
                capture.delete()
            }
            val record = recordForFile(
                file = finalFile,
                mediaStoreTakenMs = mediaStoreTakenMs,
                allowMotionDetection = !isCapture && !transcodedStill,
                precomputedSha256 = computedSha256,
                precomputedCandidates = precomputedCandidates,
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
            return itemError(index, classified)
        } finally {
            if (!committed) {
                if (candidateToCommit !== temporary) candidateToCommit.delete()
                temporary.delete()
            }
            if (capture != null && capture.exists()) {
                capture.delete()
            }
        }
    }

    /**
     * 省空间高清重编码：仅对非动态、非 UltraHDR、非广色域且长边 > 4096 的静态照片生效，
     * 按 EXIF 方向归正并等比缩放到长边上限 3840px（JPEG Q92），保留完整 EXIF（含 GPS/相机/曝光/子秒）。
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
                for (key in PRESERVED_EXIF_TAGS) {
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

            // 保护 UltraHDR 增益图与广色域（如 Display-P3）照片：跳过有损重编码，原样保留。
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && decoded.hasGainmap()) {
                return null
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && decoded.colorSpace?.isWideGamut == true) {
                return null
            }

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

            val usable = photosDir.usableSpace
            if (usable > 0L && usable < SPACE_SAFETY_MARGIN_BYTES) {
                return null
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
        precomputedSha256: String? = null,
        precomputedCandidates: List<MotionPhotoParser.EmbeddedVideoRange>? = null,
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
            MotionPhotoParser.inspectAndExtract(
                photoFile = file,
                precomputedCandidates = precomputedCandidates,
            )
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
        val sha256 = precomputedSha256 ?: try {
            MediaFingerprintMath.computeSha256(file)
        } catch (_: Exception) {
            ""
        }
        val thumbResult = try {
            MediaFingerprintAndThumbEngine.getOrBuildThumbnail(
                context = activity,
                sourceFile = file,
                knownSha256 = sha256.takeIf { it.isNotEmpty() },
            )
        } catch (_: Exception) {
            null
        }
        val resolvedSha256 = sha256.ifEmpty { thumbResult?.sha256.orEmpty() }
        val fileSizeBytes = file.length().coerceAtLeast(0L)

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
            "fileSizeBytes" to fileSizeBytes,
        )
        if (resolvedSha256.isNotEmpty()) {
            record["sha256"] = resolvedSha256
        }
        val dHash = thumbResult?.dHash
        if (!dHash.isNullOrEmpty()) {
            record["dHash"] = dHash
        }
        if (taken.takenAtMs != null) {
            record["takenAtMs"] = taken.takenAtMs
        }
        if (exifSummary != null) {
            record["exifSummary"] = exifSummary
        }
        val latLong = extractValidGpsLatLong(exif)
        if (latLong != null) {
            record["latitude"] = latLong.first
            record["longitude"] = latLong.second
        }
        if (resolvedMediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO && validMotionVideoPath != null) {
            record["motionVideoPath"] = validMotionVideoPath
            val durationMs = motionMeta.motionDurationMs
            if (durationMs != null && durationMs > 0) {
                record["motionDurationMs"] = durationMs
            }
            record["hasMotionAudio"] = motionMeta.hasMotionAudio ?: false
            val mWidth = motionMeta.motionWidth
            if (mWidth != null && mWidth > 0) {
                record["motionWidth"] = mWidth
            }
            val mHeight = motionMeta.motionHeight
            if (mHeight != null && mHeight > 0) {
                record["motionHeight"] = mHeight
            }
            val mRotation = motionMeta.motionRotation
            if (mRotation != null) {
                record["motionRotation"] = mRotation
            }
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
                ?: exif.getAttribute(ExifInterface.TAG_DATETIME_DIGITIZED)?.trim()?.takeIf { it.isNotEmpty() }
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
                        val rawOffset = exif.getAttribute(ExifInterface.TAG_OFFSET_TIME_ORIGINAL)?.trim()
                            ?.takeIf { it.isNotEmpty() }
                            ?: exif.getAttribute(ExifInterface.TAG_OFFSET_TIME)?.trim()?.takeIf { it.isNotEmpty() }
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

    private fun extractValidGpsLatLong(exif: ExifInterface?): Pair<Double, Double>? {
        if (exif == null) return null
        return try {
            val coords = exif.latLong ?: return null
            if (coords.size < 2) return null
            val lat = coords[0]
            val lng = coords[1]
            if (!lat.isFinite() || !lng.isFinite()) return null
            if (lat < -90.0 || lat > 90.0 || lng < -180.0 || lng > 180.0) return null
            if (lat == 0.0 && lng == 0.0) return null
            lat to lng
        } catch (_: Exception) {
            null
        }
    }

    /**
     * 低优后台批量补读已有老照片的 EXIF GPS 经纬度（仅读 EXIF 头不解码像素，千图 < 1.5s）。
     * 严守隐私隔离：仅允许读取本应用公开 `user_photos/` 目录内的单层照片文件，绝不触碰暗室或路径穿越。
     */
    fun backfillPhotoGpsBatch(paths: List<String>, result: MethodChannel.Result) {
        val safeInputs = paths.mapNotNull { it.trim().takeIf { s -> s.isNotEmpty() } }.distinct().take(200)
        if (safeInputs.isEmpty()) {
            result.success(mapOf("results" to emptyMap<String, Any>()))
            return
        }
        queryWorker.execute {
            val out = LinkedHashMap<String, Map<String, Double>>()
            val allowedPhotosCanon = try {
                photosDir.canonicalPath.replace('\\', '/')
            } catch (_: Exception) {
                ""
            }
            for (rawPath in safeInputs) {
                if (!VisionLabelMapper.isAllowedVisionPath(rawPath) ||
                    VisionLabelMapper.isContentUri(rawPath) ||
                    VisionLabelMapper.isFlutterAssetPath(rawPath)
                ) {
                    continue
                }
                val file = try {
                    File(rawPath).canonicalFile
                } catch (_: Exception) {
                    continue
                }
                val canon = file.absolutePath.replace('\\', '/')
                if (allowedPhotosCanon.isEmpty() || !canon.startsWith("$allowedPhotosCanon/")) {
                    continue
                }
                if (!file.isFile || !file.canRead() || file.length() <= 0L) continue
                val coords = try {
                    extractValidGpsLatLong(ExifInterface(file.absolutePath))
                } catch (_: Exception) {
                    null
                }
                if (coords != null) {
                    out[rawPath] = mapOf(
                        "latitude" to coords.first,
                        "longitude" to coords.second,
                    )
                }
            }
            main.post {
                try {
                    result.success(mapOf("results" to out))
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun buildExifSummary(exif: ExifInterface?): String? {
        if (exif == null) return null
        val focal35 = exif.getAttributeInt(ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM, -1)
        val focalLabel = if (focal35 > 0) {
            "${focal35}mm"
        } else {
            parsePositiveRationalOrDouble(exif.getAttribute(ExifInterface.TAG_FOCAL_LENGTH))
                ?.let { "${formatCleanNumber(it)}mm" }
        }
        val apertureLabel = parsePositiveRationalOrDouble(exif.getAttribute(ExifInterface.TAG_F_NUMBER))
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
        // 统一全局锁序：先拿 storageGate.withSharedAccess，再拿 synchronized(lock)，与 pending()/acknowledge() 严格一致
        try {
            storageGate.withSharedAccess {
                synchronized(lock) {
                    if (status == "success" || status == "partial") {
                        writeJournal(id, JSONObject(value).put("state", "ready"))
                    } else {
                        journalFile(id).delete()
                    }
                }
            }
        } catch (error: Exception) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("media_import", "finish_journal", code)
        }
        main.post {
            instanceOperationIds.remove(id)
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
            storageGate.withSharedAccess {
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
                        val json = readJournal(id) ?: run {
                            file.delete()
                            return@mapNotNull null
                        }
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
                                    if (record != null) {
                                        saved.put(JSONObject(mapOf("index" to index, "record" to record)))
                                        known.add(index)
                                    }
                                }
                            }
                            val capture = File(cameraCacheDir, "$id.capture.part.jpg").takeIf { it.isFile }
                                ?: File(photosDir, "$id.capture.part.jpg")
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
                        val recovered = recoverableEnvelope(json)
                        if (recovered == null) {
                            deleteTempFilesForOperation(id)
                            file.delete()
                            return@mapNotNull null
                        }
                        liveIds.add(id)
                        recovered
                    } ?: emptyList()

                    // 仅清理非活跃操作遗留的 .part / .part.jpg / .motion.part 孤儿临时文件，绝不触碰已提交正式文件。
                    cleanupTempFilesInDir(photosDir, liveIds, nowMs)
                    cleanupTempFilesInDir(cameraCacheDir, liveIds, nowMs)
                    cleanupOrphanAudioParts(
                        audioDir = audioDir,
                        activeTempNames = AudioImportController.activeTempFileNames,
                        nowMs = nowMs,
                        expireMs = AUDIO_PART_EXPIRE_MS,
                    )
                    recoveredList
                }
            }
        }
    }

    private fun cleanupTempFilesInDir(dir: File, liveIds: Set<String>, nowMs: Long): Int {
        if (!dir.isDirectory) return 0
        var removed = 0
        dir.listFiles()?.filter { it.isFile && isTempMediaFile(it.name) }?.forEach { orphanTmp ->
            val prefixId = orphanTmp.name.substringBefore('.', "")
            if (prefixId !in liveIds) {
                val hasJournal = validId(prefixId) && journalFile(prefixId).exists()
                val isExpired = orphanTmp.lastModified() > 0L && nowMs - orphanTmp.lastModified() >= AWAITING_EXPIRE_MS
                if (!hasJournal || isExpired) {
                    if (orphanTmp.delete()) removed++
                }
            }
        }
        return removed
    }

    private fun isTempMediaFile(name: String): Boolean =
        name.endsWith(".part") || name.endsWith(".part.jpg") || name.endsWith(".motion.part")

    private fun deleteTempFilesForOperation(id: String) {
        val prefix = "$id."
        photosDir.listFiles()?.filter {
            it.name.startsWith(prefix) && isTempMediaFile(it.name)
        }?.forEach { it.delete() }
        cameraCacheDir.listFiles()?.filter {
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
                        mappedRecord.remove("motionWidth")
                        mappedRecord.remove("motionHeight")
                        mappedRecord.remove("motionRotation")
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
            storageGate.withSharedAccess {
                if (id == null || !validId(id)) false
                else synchronized(lock) {
                    val file = journalFile(id)
                    !file.exists() || (readJournal(id)?.optString("state") == "ready" && file.delete())
                }
            }
        }
    }

    fun delete(path: String?, result: MethodChannel.Result) {
        submit(result) {
            storageGate.withSharedAccess {
                try {
                    val trimmed = path?.trim()
                    if (trimmed.isNullOrEmpty() || !isDeletablePrivateMediaPath(trimmed, photosDir, audioDir)) {
                        ErrorClassifier.DiagnosticRing.record("media_import", "delete", ErrorClassifier.CODE_PERMISSION_DENIED)
                        return@withSharedAccess false
                    }
                    val file = File(trimmed).canonicalFile
                    if (file.isFile && file.name.endsWith(".photo")) {
                        MediaFingerprintAndThumbEngine.evictThumbnailForFile(activity, file)
                    }
                    !file.exists() || (file.isFile && file.delete())
                } catch (error: Exception) {
                    ErrorClassifier.DiagnosticRing.record("media_import", "delete", ErrorClassifier.classify(error))
                    false
                }
            }
        }
    }

    /** 按需生成或命中 480px WebP 缩略图与 dHash 视觉指纹。 */
    fun getOrBuildThumbnail(
        path: String?,
        sha256: String?,
        maxEdge: Int,
        result: MethodChannel.Result,
    ) {
        submit(result) {
            storageGate.withSharedAccess {
                val trimmed = path?.trim()
                if (trimmed.isNullOrEmpty()) {
                    return@withSharedAccess mapOf<String, Any?>("thumbPath" to null, "dHash" to null, "sha256" to sha256)
                }
                val canonical = try {
                    File(trimmed).canonicalFile
                } catch (_: Exception) {
                    return@withSharedAccess mapOf<String, Any?>("thumbPath" to null, "dHash" to null, "sha256" to sha256)
                }
                if (canonical.parentFile != photosDir.canonicalFile || !canonical.isFile || !canonical.canRead()) {
                    return@withSharedAccess mapOf<String, Any?>("thumbPath" to null, "dHash" to null, "sha256" to sha256)
                }
                val thumb = MediaFingerprintAndThumbEngine.getOrBuildThumbnail(
                    context = activity,
                    sourceFile = canonical,
                    knownSha256 = sha256,
                    targetEdge = maxEdge.coerceIn(128, 1024),
                )
                mapOf(
                    "thumbPath" to thumb.thumbPath,
                    "dHash" to thumb.dHash,
                    "sha256" to thumb.sha256,
                )
            }
        }
    }

    /** 列出待处理/残留的临时媒体文件（不含任何已提交正式媒体）。 */
    fun getPendingImportFiles(result: MethodChannel.Result) {
        submit(result) {
            storageGate.withSharedAccess {
                val pending = mutableListOf<String>()
                photosDir.listFiles()?.filter { it.isFile && isTempMediaFile(it.name) }?.forEach {
                    pending.add(it.absolutePath)
                }
                cameraCacheDir.listFiles()?.filter { it.isFile && isTempMediaFile(it.name) }?.forEach {
                    pending.add(it.absolutePath)
                }
                audioDir.listFiles()?.filter { it.isFile && it.name.endsWith(".audio.part") }?.forEach {
                    pending.add(it.absolutePath)
                }
                pending.sorted()
            }
        }
    }

    /** 清理非活跃操作遗留的临时媒体文件，绝不触碰任何 `.photo`、`.motion.mp4` 或已提交音频。 */
    fun clearPendingImportFiles(result: MethodChannel.Result) {
        submit(result) {
            storageGate.withSharedAccess {
                synchronized(lock) {
                    val liveIds = mutableSetOf<String>().apply {
                        activeId?.let(::add)
                        addAll(running)
                    }
                    photosDir.listFiles()?.filter { it.isFile && isTempMediaFile(it.name) }?.forEach { file ->
                        val prefixId = file.name.substringBefore('.', "")
                        if (prefixId !in liveIds) file.delete()
                    }
                    cameraCacheDir.listFiles()?.filter { it.isFile && isTempMediaFile(it.name) }?.forEach { file ->
                        val prefixId = file.name.substringBefore('.', "")
                        if (prefixId !in liveIds) file.delete()
                    }
                    audioDir.listFiles()?.filter { it.isFile && it.name.endsWith(".audio.part") }?.forEach { file ->
                        if (!AudioImportController.isActiveTempFile(file.name)) file.delete()
                    }
                    true
                }
            }
        }
    }

    /** 存储健康与孤儿媒体巡检（支持 dryRun，严格 7 天宽限期 + 活跃 journal 保护）。 */
    fun runStorageHealthAudit(
        referencedPhotoNames: Set<String>?,
        referencedAudioNames: Set<String>?,
        activePaths: Set<String>?,
        dryRun: Boolean,
        result: MethodChannel.Result,
    ) {
        submit(result) {
            storageGate.withSharedAccess {
                val nowMs = System.currentTimeMillis()
                val hasFilter = referencedPhotoNames != null || referencedAudioNames != null || activePaths != null
                val orphanSummary = if (hasFilter) {
                    scanOrPurgeOrphanMedia(
                        referencedPhotoNames = referencedPhotoNames,
                        referencedAudioNames = referencedAudioNames,
                        activePaths = activePaths,
                        dryRun = dryRun,
                        nowMs = nowMs,
                    )
                } else {
                    OrphanScanSummary(0, 0L, 0L)
                }
                buildStorageAuditReport(orphanSummary)
            }
        }
    }

    /** 独立孤儿媒体扫描/回收接口（严格 7 天宽限期 + 活跃 journal 保护，返回清理后剩余孤儿及完整分项统计）。 */
    fun purgeOrphanMedia(
        activePaths: List<String>?,
        dryRun: Boolean,
        result: MethodChannel.Result,
    ) {
        submit(result) {
            storageGate.withSharedAccess {
                val summary = scanOrPurgeOrphanMedia(
                    referencedPhotoNames = null,
                    referencedAudioNames = null,
                    activePaths = activePaths?.toSet() ?: emptySet(),
                    dryRun = dryRun,
                    nowMs = System.currentTimeMillis(),
                )
                buildStorageAuditReport(summary)
            }
        }
    }

    private fun buildStorageAuditReport(orphanSummary: OrphanScanSummary): Map<String, Any> {
        var photoCount = 0
        var photoBytes = 0L
        var motionBytes = 0L
        var audioCount = 0
        var audioBytes = 0L
        var voiceNoteCount = 0
        var voiceNoteBytes = 0L

        photosDir.listFiles()?.forEach { file ->
            if (!file.isFile) return@forEach
            when {
                file.name.endsWith(".photo") -> {
                    photoCount++
                    photoBytes += file.length().coerceAtLeast(0L)
                }
                file.name.endsWith(".motion.mp4") -> {
                    motionBytes += file.length().coerceAtLeast(0L)
                }
            }
        }
        audioDir.listFiles()?.forEach { file ->
            if (!file.isFile || file.name.endsWith(".part") || file.name.endsWith(".tmp")) return@forEach
            audioCount++
            audioBytes += file.length().coerceAtLeast(0L)
        }
        if (voiceDir.isDirectory) {
            voiceDir.listFiles()?.forEach { file ->
                if (!file.isFile || file.name.endsWith(".part") || file.name.endsWith(".tmp")) return@forEach
                if (!VoiceNoteSupport.isValidVoiceFileName(file.name)) return@forEach
                voiceNoteCount++
                voiceNoteBytes += file.length().coerceAtLeast(0L)
            }
        }

        val thumbCacheBytes = MediaFingerprintAndThumbEngine.currentThumbCacheBytes(activity)
        val vaultBytes = computeVaultStorageBytes()

        return mapOf(
            "orphanCount" to orphanSummary.orphanCount,
            "orphanBytes" to orphanSummary.orphanBytes,
            "reclaimedBytes" to orphanSummary.reclaimedBytes,
            "photoCount" to photoCount,
            "photoBytes" to photoBytes,
            "motionBytes" to motionBytes,
            "audioCount" to audioCount,
            "audioBytes" to audioBytes,
            "voiceNoteCount" to voiceNoteCount,
            "voiceNoteBytes" to voiceNoteBytes,
            "thumbCacheBytes" to thumbCacheBytes,
            "vaultBytes" to vaultBytes,
        )
    }

    private fun scanOrPurgeOrphanMedia(
        referencedPhotoNames: Set<String>?,
        referencedAudioNames: Set<String>?,
        activePaths: Set<String>?,
        dryRun: Boolean,
        nowMs: Long,
    ): OrphanScanSummary {
        val protectedPhotoNames = mutableSetOf<String>()
        val protectedAudioNames = mutableSetOf<String>()
        referencedPhotoNames?.forEach { protectedPhotoNames.add(it.substringAfterLast('/').substringAfterLast('\\')) }
        referencedAudioNames?.forEach { protectedAudioNames.add(it.substringAfterLast('/').substringAfterLast('\\')) }
        activePaths?.forEach { raw ->
            val normalized = raw.trim().replace('\\', '/')
            val name = normalized.substringAfterLast('/')
            if (name.isEmpty()) return@forEach
            if (name.endsWith(".photo") || name.endsWith(".motion.mp4")) {
                protectedPhotoNames.add(name)
            } else {
                protectedAudioNames.add(name)
            }
        }

        // 保护所有尚未被确认的导入 journal 引用的媒体及当前活跃操作前缀
        val protectedOpPrefixes = mutableSetOf<String>()
        synchronized(lock) {
            activeId?.let(protectedOpPrefixes::add)
            protectedOpPrefixes.addAll(running)
            journalDir.listFiles()?.filter { it.isFile && it.extension == "json" }?.forEach { jFile ->
                val opId = jFile.nameWithoutExtension
                protectedOpPrefixes.add(opId)
                val json = readJournal(opId) ?: return@forEach
                val items = json.optJSONArray("items") ?: return@forEach
                for (i in 0 until items.length()) {
                    val rec = items.optJSONObject(i)?.optJSONObject("record") ?: continue
                    rec.optString("path", "").substringAfterLast('/').substringAfterLast('\\')
                        .takeIf { it.isNotEmpty() }?.let(protectedPhotoNames::add)
                    rec.optString("motionVideoPath", "").substringAfterLast('/').substringAfterLast('\\')
                        .takeIf { it.isNotEmpty() }?.let(protectedPhotoNames::add)
                }
            }
        }

        val scanPhotos = referencedPhotoNames != null || activePaths != null
        val scanAudio = referencedAudioNames != null || activePaths != null

        var orphanCount = 0
        var orphanBytes = 0L
        var deletedCount = 0
        var reclaimedBytes = 0L

        if (scanPhotos) {
            photosDir.listFiles()?.forEach { file ->
                if (!file.isFile) return@forEach
                val name = file.name
                if (!name.endsWith(".photo") && !name.endsWith(".motion.mp4")) return@forEach
                if (name in protectedPhotoNames) return@forEach
                val opPrefix = name.substringBefore('.', "")
                if (opPrefix in protectedOpPrefixes) return@forEach
                val modified = file.lastModified()
                if (modified <= 0L || nowMs - modified < ORPHAN_MEDIA_GRACE_MS) return@forEach
                val size = file.length().coerceAtLeast(0L)
                orphanCount++
                orphanBytes += size
                if (!dryRun) {
                    if (name.endsWith(".photo")) {
                        MediaFingerprintAndThumbEngine.evictThumbnailForFile(activity, file)
                    }
                    if (file.delete()) {
                        deletedCount++
                        reclaimedBytes += size
                    }
                }
            }
        }

        if (scanAudio) {
            audioDir.listFiles()?.forEach { file ->
                if (!file.isFile) return@forEach
                val name = file.name
                if (name.endsWith(".part") || name.endsWith(".tmp")) return@forEach
                if (name in protectedAudioNames) return@forEach
                val modified = file.lastModified()
                if (modified <= 0L || nowMs - modified < ORPHAN_MEDIA_GRACE_MS) return@forEach
                val size = file.length().coerceAtLeast(0L)
                orphanCount++
                orphanBytes += size
                if (!dryRun && file.delete()) {
                    deletedCount++
                    reclaimedBytes += size
                }
            }
        }

        val remainingCount = if (dryRun) orphanCount else (orphanCount - deletedCount).coerceAtLeast(0)
        val remainingBytes = if (dryRun) orphanBytes else (orphanBytes - reclaimedBytes).coerceAtLeast(0L)
        return OrphanScanSummary(
            orphanCount = remainingCount,
            orphanBytes = remainingBytes,
            reclaimedBytes = reclaimedBytes,
        )
    }

    private fun computeVaultStorageBytes(): Long {
        var total = 0L
        for (name in listOf("vault_header.json", "vault_state_primary.enc", "vault_state_decoy.enc")) {
            val f = File(filesDir, name)
            if (f.isFile) total += f.length().coerceAtLeast(0L)
        }
        val vaultMediaDir = File(filesDir, "vault_media")
        if (vaultMediaDir.isDirectory) {
            vaultMediaDir.walkTopDown().forEach { f ->
                if (f.isFile) total += f.length().coerceAtLeast(0L)
            }
        }
        return total
    }

    private fun submit(result: MethodChannel.Result, operation: () -> Any?) {
        try {
            queryWorker.execute {
                try {
                    val value = operation()
                    main.post { result.success(value) }
                } catch (error: StorageFrozenException) {
                    ErrorClassifier.DiagnosticRing.record("media_import", "worker", error.errorCode)
                    main.post { result.error(error.errorCode, error.message, null) }
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t)
                    ErrorClassifier.DiagnosticRing.record("media_import", "worker", code)
                    main.post { result.error(code, "Media operation failed", null) }
                }
            }
        } catch (_: RejectedExecutionException) {
            ErrorClassifier.DiagnosticRing.record("media_import", "worker", ErrorClassifier.CODE_BUSY)
            result.error(ErrorClassifier.CODE_BUSY, "Media worker is busy", null)
        } catch (t: Throwable) {
            val code = ErrorClassifier.classify(t)
            ErrorClassifier.DiagnosticRing.record("media_import", "worker_submit", code)
            result.error(code, "Media operation failed", null)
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
        Os.rename(temp.absolutePath, journalFile(id).absolutePath)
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
): Int = cleanupOrphanAudioParts(
    audioDir = audioDir,
    activeTempNames = if (activeTempName != null) setOf(activeTempName) else emptySet(),
    nowMs = nowMs,
    expireMs = expireMs,
)

/**
 * 多并发集合版本：清理 `user_audio/` 下不在活跃临时文件集合中且已超过宽限期的 `*.audio.part`。
 */
internal fun cleanupOrphanAudioParts(
    audioDir: File,
    activeTempNames: Set<String>,
    nowMs: Long,
    expireMs: Long = 60L * 60L * 1000L,
): Int {
    if (!audioDir.isDirectory) return 0
    var removed = 0
    audioDir.listFiles()?.forEach { file ->
        if (!file.isFile || !file.name.endsWith(".audio.part")) return@forEach
        if (file.name in activeTempNames) return@forEach
        val modified = file.lastModified()
        val expired = modified <= 0L || (nowMs - modified >= expireMs)
        if (expired && file.delete()) {
            removed++
        }
    }
    return removed
}
