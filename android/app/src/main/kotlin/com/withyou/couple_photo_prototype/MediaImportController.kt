package com.withyou.couple_photo_prototype

import android.app.Activity
import android.content.Context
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
        private const val MAX_SINGLE_PHOTO_BYTES = 128L * 1024L * 1024L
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
            ExifInterface.TAG_OFFSET_TIME_DIGITIZED,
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
        // Global lock order (strict partial order, never invert):
        // storageGate (1) -> mediaDeletionLock (2) -> stagingBoundaryLock (3) -> journalLock (4) -> stateLock (5)
        private val stateLock = Any()
        private val journalLock = Any()
        private val stagingBoundaryLock = Any()
        private val mediaDeletionLock = Any()
        private var stagingActivityEpoch: Long = 0L

        // Picker callbacks and workers can span multiple shared storage sections.
        internal fun hasPendingNativeImport(): Boolean = synchronized(stateLock) {
            running.isNotEmpty() || callbacks.isNotEmpty()
        }

        private val widgetThumbEvictMethod: java.lang.reflect.Method? by lazy {
            try {
                Class.forName("com.withyou.couple_photo_prototype.WithYouWidgetRenderer")
                    .getMethod("evictThumbForSourcePath", Context::class.java, String::class.java)
            } catch (_: Throwable) {
                null
            }
        }

        private val widgetRendererInstance: Any? by lazy {
            try {
                Class.forName("com.withyou.couple_photo_prototype.WithYouWidgetRenderer")
                    .getField("INSTANCE")
                    .get(null)
            } catch (_: Throwable) {
                null
            }
        }

        private fun evictWidgetThumbBestEffort(context: Context, sourcePath: String?) {
            val trimmed = sourcePath?.trim()?.takeIf { it.isNotEmpty() } ?: return
            try {
                val method = widgetThumbEvictMethod ?: return
                val instance = widgetRendererInstance ?: return
                method.invoke(instance, context, trimmed)
            } catch (_: Throwable) {
            }
        }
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
    private val journalDir = File(filesDir, "media_imports")
    private val cameraCacheDir = File(activity.cacheDir, "camera_cache").apply { mkdirs() }
    private val importTmpDir = File(activity.cacheDir, "media_import_tmp").apply { mkdirs() }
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
        synchronized(stateLock) {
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
        operationId: String? = null,
        batchId: String? = null,
        chunkIndex: Int? = null,
        attemptId: Int? = null,
        sourceIndices: List<Int>? = null,
        exactSkipCandidates: List<*> = emptyList<Any>(),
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
        val id = operationId ?: UUID.randomUUID().toString()
        if (!validId(id) || (sourceIndices != null &&
                (sourceIndices.size != parsedUris.size || sourceIndices.any { it < 0 } || sourceIndices.toSet().size != sourceIndices.size)) ||
            (batchId != null && (batchId.isBlank() || batchId.length > 128)) ||
            (chunkIndex != null && chunkIndex < 0) || (attemptId != null && attemptId < 0)
        ) {
            result.success(envelope(id, "failure", listOf(itemError(0, "invalid_arguments"))))
            return
        }
        val reserved = synchronized(journalLock) {
            !journalFile(id).exists() && !File(journalDir, "$id.tmp").exists() && instanceOperationIds.add(id)
        }
        if (!reserved) {
            result.success(envelope(id, "failure", listOf(itemError(0, "operation_exists"))))
            return
        }
        val initialJournal = JSONObject()
            .put("operationId", id)
            .put("state", "awaiting")
            .put("capture", false)
            .put("spaceSaver", spaceSaver)
            .put("maxCount", effectiveMaxCount)
            .put("total", parsedUris.size)
            .put("createdAtMs", System.currentTimeMillis())
            .put("items", JSONArray())
        if (batchId != null) initialJournal.put("batchId", batchId)
        if (chunkIndex != null) initialJournal.put("chunkIndex", chunkIndex)
        if (attemptId != null) initialJournal.put("attemptId", attemptId)
        if (sourceIndices != null) initialJournal.put("sourceIndices", JSONArray(sourceIndices))
        try {
            synchronized(stateLock) {
                stagingActivityEpoch++
                callbacks[id] = Triple(result, detailed, false)
            }
            // 将 journal 初始写盘移至后台工作线程执行，彻底消除主线程同步持锁阻塞
            enqueueImportWorker(
                id = id,
                capture = false,
                captureFile = null,
                uris = parsedUris,
                spaceSaver = spaceSaver,
                maxImportCount = effectiveMaxCount,
                initialJournalToPersist = initialJournal,
                exactSkipCandidates = exactSkipCandidates,
            )
        } catch (error: Exception) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("media_import", "import_uris_init", code)
            try { withImportSharedAccess { journalFile(id).delete() } } catch (_: Exception) {}
            instanceOperationIds.remove(id)
            synchronized(stateLock) { callbacks.remove(id) }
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
            val hasRunning = synchronized(stateLock) { running.isNotEmpty() }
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
        val captureTempFile = File(cameraCacheDir, "$id.capture.part.jpg")
        val journal = JSONObject().put("operationId", id).put("state", "awaiting")
            .put("capture", capture).put("spaceSaver", !capture && spaceSaver)
            .put("maxCount", effectiveMaxCount)
            .put("createdAtMs", System.currentTimeMillis())
            .put("items", JSONArray())
        val launchCompleted = java.util.concurrent.atomic.AtomicBoolean(false)
        fun failLaunch(error: Exception) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record(
                "media_import",
                if (capture) "launch_capture" else "launch_pick",
                code,
            )
            try {
                queryWorker.execute {
                    try { captureTempFile.delete() } catch (_: Exception) {}
                    try {
                        withImportSharedAccess { synchronized(journalLock) { journalFile(id).delete() } }
                    } catch (_: Exception) {}
                }
            } catch (_: Exception) {
                try { captureTempFile.delete() } catch (_: Exception) {}
                try { withImportSharedAccess { journalFile(id).delete() } } catch (_: Exception) {}
            }
            main.post {
                if (activeId == id) activeId = null
                instanceOperationIds.remove(id)
                synchronized(stateLock) { callbacks.remove(id) }
                if (!launchCompleted.compareAndSet(false, true)) return@post
                if (detailed) {
                    val reported = if (code == ErrorClassifier.CODE_RESTORE_IN_PROGRESS ||
                        code == RestoreImportWriteGuard.ERROR_CODE) code else "unavailable"
                    result.success(envelope(null, "failure", listOf(itemError(0, reported))))
                } else {
                    result.error(if (code == RestoreImportWriteGuard.ERROR_CODE) code else if (capture) "camera_unavailable" else "picker_unavailable", "Media unavailable", null)
                }
            }
        }

        activeId = id
        instanceOperationIds.add(id)
        synchronized(stateLock) {
            stagingActivityEpoch++
            callbacks[id] = Triple(result, detailed, capture)
        }
        try {
            // Persist the initial journal on the serial import worker before launching the picker/camera.
            worker.execute {
                try {
                    cameraCacheDir.mkdirs()
                    withImportSharedAccess {
                        synchronized(stagingBoundaryLock) {
                            synchronized(journalLock) {
                                writeJournal(id, journal)
                            }
                        }
                    }
                } catch (error: Exception) {
                    failLaunch(error)
                    return@execute
                }
                main.post {
                    if (activeId != id || activity.isFinishing || activity.isDestroyed) {
                        if (activeId == id) activeId = null
                        finish(id, "cancelled", emptyList())
                        return@post
                    }
                    try {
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
                                // Android 13-15 Photo Picker 规定 EXTRA_PICK_IMAGES_MAX 仅在多选 (>1) 时传入，传 1 会直接取消
                                if (pickLimit > 1) {
                                    putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, pickLimit)
                                }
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
                        failLaunch(error)
                    }
                }
            }
        } catch (error: java.util.concurrent.RejectedExecutionException) {
            failLaunch(error)
        } catch (error: Exception) {
            failLaunch(error)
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
        initialJournalToPersist: JSONObject? = null,
        exactSkipCandidates: List<*> = emptyList<Any>(),
    ) {
        val total = if (capture) 1 else uris.size
        try {
            synchronized(stateLock) {
                stagingActivityEpoch++
                running.add(id)
            }
            worker.execute {
                val items = mutableListOf<Map<String, Any>>()
                var processed = 0
                var succeeded = 0
                var failed = 0
                try {
                    withImportSharedAccess {
                        synchronized(stagingBoundaryLock) {
                            if (initialJournalToPersist != null) {
                                synchronized(journalLock) {
                                    writeJournal(id, initialJournalToPersist)
                                }
                            }
                            checkpoint(id, emptyList(), total)
                        }
                    }
                    if (total > 0) {
                        emitProgress(id, 0, total, 0, 0)
                    }
                    if (capture) {
                        val item = try {
                            importFile(id, 0, captureFile, null, spaceSaver = false)
                        } catch (error: Throwable) {
                            if (error is InterruptedException) Thread.currentThread().interrupt()
                            itemError(0, ErrorClassifier.classify(error, "copy_failed"))
                        }
                        items.add(item)
                        processed = 1
                        if (item.containsKey("record")) succeeded++ else failed++
                        try {
                            withImportSharedAccess { checkpoint(id, items) }
                        } catch (_: StorageFrozenException) {
                        }
                        emitProgress(id, processed, total, succeeded, failed)
                    } else if (uris.isEmpty()) {
                        items.add(itemError(0, "missing_data"))
                    } else {
                        uris.forEachIndexed { index, uri ->
                            val item = if (index < maxImportCount) {
                                try {
                                    importFile(id, index, null, uri, spaceSaver = spaceSaver, exactSkipCandidates = exactSkipCandidates)
                                } catch (error: Throwable) {
                                    if (error is InterruptedException) Thread.currentThread().interrupt()
                                    itemError(index, ErrorClassifier.classify(error, "copy_failed"))
                                }
                            } else {
                                itemError(index, "selection_limit")
                            }
                            items.add(item)
                            processed++
                            if (item.containsKey("record") || item["skipped"] == true) succeeded++ else failed++
                            val shouldCheckpoint = (index + 1) % CHECKPOINT_BATCH_STRIDE == 0 || index == uris.lastIndex
                            if (shouldCheckpoint) {
                                try {
                                    withImportSharedAccess { checkpoint(id, items) }
                                } catch (_: StorageFrozenException) {
                                }
                            }
                            emitProgress(id, processed, total, succeeded, failed)
                        }
                    }
                    val successes = items.count { it.containsKey("record") || it["skipped"] == true }
                    val status = when {
                        successes == items.size -> "success"
                        successes > 0 -> "partial"
                        else -> "failure"
                    }
                    finish(id, status, items)
                } catch (t: Throwable) {
                    if (t is InterruptedException) Thread.currentThread().interrupt()
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("media_import", "worker", code)
                    captureFile?.delete()
                    try { withImportSharedAccess { deleteTempFilesForOperation(id) } } catch (_: Exception) {}
                    // 顶层异常时保留已成功的导入项，避免作废前序已落盘照片
                    if (items.any { it.containsKey("record") }) {
                        items.add(itemError(items.size, code))
                        finish(id, "partial", items)
                    } else {
                        main.post {
                            instanceOperationIds.remove(id)
                            val callback = synchronized(stateLock) { callbacks.remove(id) } ?: return@post
                            if (callback.second) {
                                callback.first.success(envelope(id, "failure", listOf(itemError(0, code))))
                            } else {
                                callback.first.error(if (code == RestoreImportWriteGuard.ERROR_CODE) code else "journal_failed", "Could not save import result", null)
                            }
                        }
                    }
                } finally {
                    synchronized(stateLock) { running.remove(id) }
                }
            }
        } catch (_: RejectedExecutionException) {
            synchronized(stateLock) { running.remove(id) }
            captureFile?.delete()
            finish(id, "failure", listOf(itemError(0, ErrorClassifier.CODE_BUSY)))
        } catch (error: StorageFrozenException) {
            synchronized(stateLock) { running.remove(id) }
            captureFile?.delete()
            finish(id, "failure", listOf(itemError(0, error.errorCode)))
        } catch (t: Throwable) {
            synchronized(stateLock) { running.remove(id) }
            captureFile?.delete()
            instanceOperationIds.remove(id)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("media_import", "worker_submit", code)
            val callback = synchronized(stateLock) { callbacks.remove(id) }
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
        val parentDir = destFile.parentFile ?: importTmpDir
        parentDir.mkdirs()
        val usable = parentDir.usableSpace
        if (usable < SPACE_SAFETY_MARGIN_BYTES) {
            throw CodedMediaException(ErrorClassifier.CODE_DISK_FULL, "Insufficient storage space before photo import")
        }
        val spaceBudget = (usable - SPACE_SAFETY_MARGIN_BYTES).coerceAtLeast(0L)
        val hardBudget = minOf(MAX_SINGLE_PHOTO_BYTES, spaceBudget)
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(COPY_BUFFER_SIZE)
        var written = 0L
        FileOutputStream(destFile).use { out ->
            while (true) {
                val read = source.read(buffer)
                if (read <= 0) break
                written += read.toLong()
                if (written > MAX_SINGLE_PHOTO_BYTES) {
                    throw CodedMediaException(ErrorClassifier.CODE_IO_ERROR, "Single photo stream exceeded 128MB limit")
                }
                if (written > hardBudget) {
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

    private fun isSafeLocalSharedUri(uri: Uri): Boolean {
        if (!LaunchIntentRules.isSafeSharedImageUri(uri.toString())) return false
        val ownAuthority = "${activity.packageName}.fileprovider"
        if (uri.authority.equals(ownAuthority, ignoreCase = true)) {
            return false
        }
        if (uri.scheme.equals("file", ignoreCase = true)) {
            val rawPath = uri.path ?: return false
            val targetFile = try {
                File(rawPath).canonicalFile
            } catch (_: Exception) {
                return false
            }
            // 严禁非普通文件（如字符设备 /dev/zero、命名管道、目录），彻底阻止无限流写爆磁盘
            if (!targetFile.isFile || !targetFile.canRead()) {
                return false
            }
            val canonicalTarget = targetFile.path.replace('\\', '/')
            if (canonicalTarget == "/dev" || canonicalTarget.startsWith("/dev/") ||
                canonicalTarget == "/proc" || canonicalTarget.startsWith("/proc/") ||
                canonicalTarget == "/sys" || canonicalTarget.startsWith("/sys/")
            ) {
                return false
            }
            // Fail-Closed：内部私有沙箱根无法解析时必须直接拒绝
            val internalSandboxRoot = try {
                activity.filesDir.parentFile?.canonicalPath?.replace('\\', '/')
            } catch (_: Exception) {
                null
            } ?: return false
            if (canonicalTarget == internalSandboxRoot || canonicalTarget.startsWith("$internalSandboxRoot/")) {
                return false
            }
            val externalRoots = buildList {
                try {
                    activity.getExternalFilesDir(null)?.canonicalFile?.let { extFiles ->
                        add(extFiles.path.replace('\\', '/'))
                        extFiles.parentFile?.canonicalPath?.replace('\\', '/')?.let(::add)
                    }
                } catch (_: Exception) {
                }
                try {
                    activity.externalCacheDir?.canonicalFile?.let { extCache ->
                        add(extCache.path.replace('\\', '/'))
                        extCache.parentFile?.canonicalPath?.replace('\\', '/')?.let(::add)
                    }
                } catch (_: Exception) {
                }
            }
            for (root in externalRoots) {
                if (root.isNotEmpty() && (canonicalTarget == root || canonicalTarget.startsWith("$root/"))) {
                    return false
                }
            }
        }
        return true
    }

    private fun commitStagedFileIntoPhotosDir(staged: File, target: File) {
        commitStagedFileAtomically(
            staged = staged,
            target = target,
            photosDir = photosDir,
            spaceSafetyMarginBytes = SPACE_SAFETY_MARGIN_BYTES,
            renameOp = { src, dst -> Os.rename(src, dst) },
        )
    }

    private fun importFile(
        id: String,
        index: Int,
        capture: File?,
        uri: Uri?,
        spaceSaver: Boolean = false,
        exactSkipCandidates: List<*> = emptyList<Any>(),
    ): Map<String, Any> {
        val isCapture = capture != null
        importTmpDir.mkdirs()
        val temporary = File(importTmpDir, "$id.$index.part")
        var candidateToCommit = temporary
        val stagingMotionVideo = File(importTmpDir, "$id.$index.motion.mp4")
        val stagingMotionTemp = File(importTmpDir, "$id.$index.motion.part")
        val finalFile = File(photosDir, "$id.$index.photo")
        val finalMotionVideo = MotionPhotoParser.companionVideoFile(finalFile)
        var committedPhoto = false
        var committedMotion = false
        var error = "copy_failed"
        var mediaStoreTakenMs: Long? = null
        var computedSha256: String? = null
        var precomputedCandidates: List<MotionPhotoParser.EmbeddedVideoRange>? = null
        var transcodedStill = false
        try {
            // 阶段 1（锁外执行）：SAF 流拷入、48MP 重编码、动图提取与缩略图构建全部在 cacheDir/media_import_tmp/ 完成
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
                if (!isSafeLocalSharedUri(uri)) {
                    return itemError(index, error)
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
                    if (!MotionPhotoParser.shouldSkipSpaceSaverTranscode(temporary, embedded)) {
                        val reencoded = transcodeHighResStillIfNeeded(
                            id = id,
                            index = index,
                            sourceFile = temporary,
                            rawWidth = options.outWidth,
                            rawHeight = options.outHeight,
                            stagingDir = importTmpDir,
                        )
                        if (reencoded != null) {
                            candidateToCommit = reencoded
                            transcodedStill = true
                            computedSha256 = MediaFingerprintMath.computeSha256(reencoded)
                        }
                    }
                }
            }

            // 在锁外完成实况探测/伴生视频提取与 WebP 缩略图构建（严格模式：有效实况提取写入/空间/重命名失败绝不静默降级为静图或跳过）
            error = "copy_failed"
            val stagedMotionMeta = if (!isCapture && !transcodedStill) {
                MotionPhotoParser.inspectAndExtractStrict(
                    photoFile = candidateToCommit,
                    targetVideoFile = stagingMotionVideo,
                    tempVideoFile = stagingMotionTemp,
                    precomputedCandidates = precomputedCandidates,
                )
            } else {
                MotionPhotoParser.MotionMediaMetadata(MotionPhotoParser.MEDIA_TYPE_STILL)
            }
            if (canExactSkipImport(isCapture, transcodedStill, stagedMotionMeta.mediaType,
                    MotionPhotoParser.isAnimatedGif(temporary) || MotionPhotoParser.isAnimatedWebp(temporary) ||
                        MotionPhotoParser.isAnimatedPng(temporary))) {
                val digest: String = computedSha256
                val skipped = withImportSharedAccess {
                    synchronized(mediaDeletionLock) {
                        val match = findExactImportMatch(photosDir, digest, exactSkipCandidates)
                            ?: return@synchronized null
                        val matchedCandidate = exactSkipCandidates.filterIsInstance<Map<*, *>>().firstOrNull {
                            it["photoId"] == match && it["sha256"] == digest && it["path"] is String
                        } ?: return@synchronized itemError(index, "skip_identity_unavailable")
                        // Keep deletion of the private staged copy inside the original's verification lock.
                        for (file in listOf(temporary, stagingMotionVideo, stagingMotionTemp)) {
                            if (file.exists() && !file.delete()) return@synchronized itemError(index, "skip_cleanup_failed")
                        }
                        mapOf("index" to index, "skipped" to true, "matchedPhotoId" to match,
                            "skipCleanupState" to "staged_cleaned",
                            "matchedOriginalPath" to (matchedCandidate["path"] as String),
                            "matchedOriginalSha256" to digest)
                    }
                }
                if (skipped != null) return skipped
            }
            val stagedThumb = try {
                MediaFingerprintAndThumbEngine.getOrBuildThumbnail(
                    context = activity,
                    sourceFile = candidateToCommit,
                    knownSha256 = computedSha256.takeIf { it.isNotEmpty() },
                )
            } catch (_: Throwable) {
                null
            }
            if (computedSha256.isEmpty() && stagedThumb != null && !stagedThumb.sha256.isNullOrEmpty()) {
                computedSha256 = stagedThumb.sha256
            }

            // 阶段 2（毫秒级短持 storageGate 共享锁）：原子提交主图与伴生视频到 user_photos/
            error = "commit_failed"
            withImportSharedAccess {
                synchronized(mediaDeletionLock) {
                    if (finalFile.exists() || finalMotionVideo.exists()) {
                        throw java.io.IOException("Import destination already exists")
                    }
                    if (MotionPhotoParser.companionTempFile(finalFile).exists() ||
                        File(photosDir, "${finalFile.name}.commit.part").exists() ||
                        File(photosDir, "${finalMotionVideo.name}.commit.part").exists()) {
                        throw java.io.IOException("Import destination already exists")
                    }
                    if (stagedMotionMeta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                        (!stagingMotionVideo.isFile || stagingMotionVideo.length() <= 0L)) {
                        throw java.io.IOException("Motion companion is unavailable")
                    }
                    commitStagedFileIntoPhotosDir(candidateToCommit, finalFile)
                    committedPhoto = true
                    if (stagedMotionMeta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO) {
                        val expectedMotionBytes = stagingMotionVideo.length()
                        commitStagedFileIntoPhotosDir(stagingMotionVideo, finalMotionVideo)
                        if (!finalMotionVideo.isFile ||
                            finalMotionVideo.length() <= 0L ||
                            finalMotionVideo.length() != expectedMotionBytes
                        ) {
                            throw java.io.IOException("Motion companion is unavailable")
                        }
                        committedMotion = true
                    }
                }
            }
            if (candidateToCommit !== temporary) {
                temporary.delete()
            }
            if (capture != null) {
                capture.delete()
            }

            val resolvedMotionMeta = if (stagedMotionMeta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO) {
                if (!committedMotion || !finalMotionVideo.isFile || finalMotionVideo.length() <= 0L) {
                    throw java.io.IOException("Motion companion is unavailable")
                }
                stagedMotionMeta.copy(motionVideoPath = finalMotionVideo.absolutePath)
            } else {
                stagedMotionMeta
            }

            val record = try {
                recordForFile(
                    file = finalFile,
                    mediaStoreTakenMs = mediaStoreTakenMs,
                    allowMotionDetection = false,
                    precomputedSha256 = computedSha256,
                    precomputedCandidates = null,
                    precomputedMotionMeta = resolvedMotionMeta,
                    precomputedThumbResult = stagedThumb,
                )
            } catch (t: Throwable) {
                if (t is InterruptedException) Thread.currentThread().interrupt()
                cleanupCommittedImportOnRecordFailure(finalFile, finalMotionVideo)
                throw t
            } ?: run {
                cleanupCommittedImportOnRecordFailure(finalFile, finalMotionVideo)
                return itemError(index, "invalid_image")
            }
            return mapOf("index" to index, "record" to record)
        } catch (exception: Throwable) {
            if (exception is InterruptedException) Thread.currentThread().interrupt()
            if (committedPhoto) {
                cleanupCommittedImportOnRecordFailure(finalFile, finalMotionVideo)
            }
            val classified = if (exception is MotionPhotoParser.MotionExtractionException) {
                ErrorClassifier.classify(exception.cause, exception.code)
            } else {
                ErrorClassifier.classify(exception, error)
            }
            ErrorClassifier.DiagnosticRing.record("media_import", "import_file", classified)
            return itemError(index, classified)
        } finally {
            if (!committedPhoto) {
                if (candidateToCommit !== temporary && candidateToCommit.isFile) candidateToCommit.delete()
                if (temporary.isFile) temporary.delete()
            }
            if (!committedMotion && stagingMotionVideo.isFile) {
                stagingMotionVideo.delete()
            }
            if (stagingMotionTemp.isFile) {
                stagingMotionTemp.delete()
            }
            if (capture != null && capture.exists()) {
                capture.delete()
            }
        }
    }

    private fun cleanupCommittedImportOnRecordFailure(
        finalFile: File,
        finalMotionVideo: File,
    ) {
        synchronized(mediaDeletionLock) {
            evictUnsharedThumbnail(finalFile)
            evictWidgetThumbBestEffort(activity, finalFile.absolutePath)
            finalFile.delete()
            MotionPhotoParser.companionTempFile(finalFile).delete()
            finalMotionVideo.delete()
        }
    }

    private fun evictUnsharedThumbnail(file: File, siblings: Array<File>? = photosDir.listFiles()) {
        if (canEvictContentThumbnail(file, siblings, MediaFingerprintMath::computeSha256)) {
            MediaFingerprintAndThumbEngine.evictThumbnailForFile(activity, file)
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
        stagingDir: File = importTmpDir,
    ): File? {
        stagingDir.mkdirs()
        val reencoded = File(stagingDir, "$id.$index.reencode.part")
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

            // 按设备内存分档动态限制总像素解码峰值，防止 48MP/108MP 原图以 inSampleSize=1 解码触发 OOM
            val memTier = try {
                MediaFingerprintAndThumbEngine.getDeviceMemoryTier(activity).tier
            } catch (_: Exception) {
                "mid"
            }
            val maxDecodePixels = when (memTier) {
                "low" -> 12_000_000L
                "high" -> 24_000_000L
                else -> 16_000_000L
            }
            var sampleSize = 1
            val rawLongEdge = maxOf(rawWidth, rawHeight)
            while (rawLongEdge / (sampleSize * 2) >= SPACE_SAVER_TARGET_EDGE) {
                sampleSize *= 2
            }
            while ((rawWidth.toLong() / sampleSize) * (rawHeight.toLong() / sampleSize) > maxDecodePixels &&
                sampleSize < 16
            ) {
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
        precomputedMotionMeta: MotionPhotoParser.MotionMediaMetadata? = null,
        precomputedThumbResult: MediaFingerprintAndThumbEngine.ThumbAndHashResult? = null,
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
            val (normalizedW, normalizedH) = MotionPhotoParser.normalizeExifDimensions(
                width,
                height,
                orientation,
            )
            width = normalizedW
            height = normalizedH
        }
        val createdAtMs = file.lastModified().takeIf { it > 0 } ?: System.currentTimeMillis()
        val taken = resolveTakenTime(exif, mediaStoreTakenMs, createdAtMs)
        val exifSummary = buildExifSummary(exif)
        val motionMeta = precomputedMotionMeta ?: if (allowMotionDetection) {
            MotionPhotoParser.inspectAndExtractStrict(
                photoFile = file,
                precomputedCandidates = precomputedCandidates,
            )
        } else {
            MotionPhotoParser.MotionMediaMetadata(MotionPhotoParser.MEDIA_TYPE_STILL)
        }
        val validMotionVideoPath = motionMeta.motionVideoPath?.takeIf { path ->
            motionMeta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                isAvailableCompanionVideoFile(
                    primaryPhotoFile = file,
                    companionFile = File(path),
                )
        }
        if (motionMeta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO && validMotionVideoPath == null) {
            return null
        }
        val resolvedMediaType = motionMeta.mediaType
        val sha256 = precomputedSha256 ?: try {
            MediaFingerprintMath.computeSha256(file)
        } catch (_: Exception) {
            ""
        }
        val thumbResult = precomputedThumbResult ?: try {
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
                            ?: exif.getAttribute(ExifInterface.TAG_OFFSET_TIME_DIGITIZED)?.trim()?.takeIf { it.isNotEmpty() }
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
        if (trimmed == "Z") return TimeZone.getTimeZone("GMT")
        val sign = trimmed[0]
        val digits = trimmed.substring(1).replace(":", "")
        if (digits.length != 4) return null
        val hours = digits.substring(0, 2).toIntOrNull() ?: return null
        val minutes = digits.substring(2, 4).toIntOrNull() ?: return null
        if (hours !in 0..14 || minutes !in 0..59 || (hours == 14 && minutes > 0)) return null
        val tzId = String.format(Locale.US, "GMT%c%02d:%02d", sign, hours, minutes)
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
                val coords = try {
                    storageGate.withSharedAccess {
                        val file = try {
                            File(rawPath).canonicalFile
                        } catch (_: Exception) {
                            return@withSharedAccess null
                        }
                        val canon = file.absolutePath.replace('\\', '/')
                        if (allowedPhotosCanon.isEmpty() || !canon.startsWith("$allowedPhotosCanon/")) {
                            return@withSharedAccess null
                        }
                        if (!file.isFile || !file.canRead() || file.length() <= 0L) return@withSharedAccess null
                        try {
                            extractValidGpsLatLong(ExifInterface(file.absolutePath))
                        } catch (_: Exception) {
                            null
                        }
                    }
                } catch (_: StorageFrozenException) {
                    break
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
        synchronized(journalLock) {
            val journal = readJournal(id) ?: throw IllegalStateException("Import journal is unavailable")
            journal.put("state", "working").put("items", JSONArray(items))
            if (total != null) journal.put("total", total)
            writeJournal(id, journal)
        }
    }

    private fun finish(id: String, status: String, items: List<Map<String, Any>>) {
        var metadata = emptyMap<String, Any?>()
        fun persistFinishJournal(): Boolean {
            // 统一全局锁序：先拿 storageGate.withSharedAccess，再拿 synchronized(journalLock)
            return try {
                withImportSharedAccess {
                    synchronized(journalLock) {
                        val existing = readJournal(id)
                        if (existing == null && journalFile(id).exists()) {
                            throw java.io.IOException("Import journal is unreadable")
                        }
                        if (existing != null) {
                            val fields = jsonObjectToMap(existing)
                            metadata = listOf("batchId", "chunkIndex", "attemptId", "sourceIndices")
                                .mapNotNull { key -> fields[key]?.let { key to it } }.toMap()
                        }
                        if (status == "success" || status == "partial" || existing?.has("batchId") == true) {
                            val finished = existing ?: JSONObject()
                            finished.put("operationId", id).put("status", status)
                                .put("items", JSONArray(items)).put("state", "ready")
                            writeJournal(id, finished)
                        } else {
                            journalFile(id).delete()
                        }
                    }
                }
                true
            } catch (error: Exception) {
                val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                ErrorClassifier.DiagnosticRing.record("media_import", "finish_journal", code)
                false
            }
        }
        fun deliverResultOnMain(journalPersisted: Boolean) {
            main.post {
                instanceOperationIds.remove(id)
                val callback = synchronized(stateLock) { callbacks.remove(id) } ?: return@post
                val effectiveValue = buildFinishImportPayload(
                    id = id,
                    status = status,
                    items = items,
                    journalPersisted = journalPersisted,
                ) + metadata
                val effectiveStatus = effectiveValue["status"] as? String ?: "failure"
                if (callback.second) callback.first.success(effectiveValue)
                else {
                    val records = items.mapNotNull { it["record"] }
                    if (effectiveStatus == "failure") callback.first.error("import_failed", "Media import failed", null)
                    else if (callback.third) callback.first.success(records.firstOrNull())
                    else callback.first.success(records)
                }
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            try {
                worker.execute {
                    val persisted = persistFinishJournal()
                    deliverResultOnMain(persisted)
                }
            } catch (_: java.util.concurrent.RejectedExecutionException) {
                try {
                    queryWorker.execute {
                        val persisted = persistFinishJournal()
                        deliverResultOnMain(persisted)
                    }
                } catch (error: Exception) {
                    ErrorClassifier.DiagnosticRing.record(
                        "media_import",
                        "finish_journal",
                        ErrorClassifier.classify(error, ErrorClassifier.CODE_BUSY),
                    )
                    deliverResultOnMain(!(status == "success" || status == "partial"))
                }
            }
            return
        }
        val persisted = persistFinishJournal()
        deliverResultOnMain(persisted)
    }

    private fun itemError(index: Int, code: String): Map<String, Any> = mapOf("index" to index, "errorCode" to code)
    private fun envelope(id: String?, status: String, items: List<Map<String, Any>>): Map<String, Any?> =
        mapOf("operationId" to id, "status" to status, "items" to items)

    fun pending(result: MethodChannel.Result) {
        submit(result) {
            // Keep heavy I/O outside locks and never perform speculative irreversible cleanup during scan.
            val nowMs = System.currentTimeMillis()
            val currentActiveId = activeId
            val liveIds = synchronized(stateLock) {
                mutableSetOf<String>().apply {
                    currentActiveId?.let(::add)
                    addAll(running)
                }
            }
            val (journalFilesSnapshot, pendingTmpIds) = withImportSharedAccess {
                synchronized(journalLock) {
                    val entries = if (journalDir.exists()) {
                        journalDir.listFiles()
                            ?: throw java.io.IOException("Import journal directory is unreadable")
                    } else {
                        emptyArray()
                    }
                    partitionImportJournals(entries)
                }
            }

            var unreadableCount = 0
            var inProgressCount = 0
            for (tmpId in pendingTmpIds) {
                liveIds.add(tmpId)
                val isRunning = synchronized(stateLock) { tmpId == activeId || running.contains(tmpId) }
                if (isRunning) {
                    inProgressCount++
                } else {
                    unreadableCount++
                }
            }

            val recoveredList = journalFilesSnapshot.mapNotNull { file ->
                val id = file.nameWithoutExtension
                val isCurrentlyRunning = synchronized(stateLock) { id == activeId || running.contains(id) }
                val json = readPendingImportJournal(id, liveIds) {
                    withImportSharedAccess {
                        synchronized(journalLock) { readJournal(id) }
                    }
                }
                if (json == null) {
                    if (isCurrentlyRunning) {
                        inProgressCount++
                    } else {
                        unreadableCount++
                    }
                    return@mapNotNull null
                }
                if (json.optString("operationId") != id) {
                    unreadableCount++
                    return@mapNotNull null
                }
                var state = json.optString("state")
                if (state == "awaiting" && json.has("batchId") && id != currentActiveId && !isCurrentlyRunning) {
                    // A batch can be interrupted between its first journal write and checkpoint.
                    // Recover its source indices as interrupted instead of waiting for expiry.
                    json.put("state", "working")
                    state = "working"
                }
                if (state == "awaiting" && id != currentActiveId && !isCurrentlyRunning) {
                    val createdAt = json.optLong("createdAtMs", 0L).takeIf { it > 0L } ?: file.lastModified()
                    if (createdAt > 0L && nowMs - createdAt >= AWAITING_EXPIRE_MS) {
                        // Do not speculatively delete journals or temp files during scan; keep as unverified.
                        liveIds.add(id)
                        unreadableCount++
                        return@mapNotNull null
                    }
                    liveIds.add(id)
                    inProgressCount++
                    return@mapNotNull null
                }
                if (state == "working" && !isCurrentlyRunning) {
                    val saved = json.optJSONArray("items") ?: JSONArray()
                    val known = (0 until saved.length()).mapNotNull { saved.optJSONObject(it)?.optInt("index") }.toMutableSet()
                    val isCapture = json.optBoolean("capture")
                    val prefix = "$id."
                    val listedPhotos = withImportSharedAccess {
                        if (photosDir.exists()) photosDir.listFiles() else emptyArray()
                    }
                    if (listedPhotos == null) {
                        liveIds.add(id)
                        unreadableCount++
                        return@mapNotNull null
                    }
                    val candidatePhotos = listedPhotos.filter {
                        it.isFile && it.name.startsWith(prefix) && it.name.endsWith(".photo")
                    }
                    var hadUnreadableCandidate = false
                    // Run heavy I/O outside stateLock and journalLock.
                    for (photo in candidatePhotos) {
                        val index = photo.name.removePrefix(prefix).removeSuffix(".photo").toIntOrNull()
                        if (index != null && index !in known) {
                            val record = try {
                                recordForFile(photo, allowMotionDetection = !isCapture)
                            } catch (_: Throwable) {
                                null
                            }
                            if (record != null) {
                                saved.put(JSONObject(mapOf("index" to index, "record" to record)))
                                known.add(index)
                            } else {
                                hadUnreadableCandidate = true
                            }
                        }
                    }
                    val capture = File(cameraCacheDir, "$id.capture.part.jpg").takeIf { it.isFile }
                        ?: File(photosDir, "$id.capture.part.jpg")
                    if (isCapture && 0 !in known && capture.isFile) {
                        val item = importFile(id, 0, capture, null)
                        if (item.containsKey("record")) {
                            saved.put(JSONObject(item))
                            known.add(0)
                        } else {
                            hadUnreadableCandidate = true
                        }
                    }
                    val hasAnyRecord = (0 until saved.length()).any {
                        val entry = saved.optJSONObject(it)
                        entry?.has("record") == true || entry?.optBoolean("skipped") == true
                    }
                    if (hadUnreadableCandidate || (!hasAnyRecord && !json.has("batchId"))) {
                        // Preserve uncertain working journals and staging files instead of treating scan failures as zero-success.
                        liveIds.add(id)
                        unreadableCount++
                        return@mapNotNull null
                    }
                    withImportSharedAccess {
                        val total = json.optInt("total", -1).takeIf { it >= 0 }
                        for (index in interruptedImportIndices(total, known, isCapture)) {
                            saved.put(JSONObject().put("index", index).put("errorCode", "interrupted"))
                        }
                        val successes = (0 until saved.length()).count {
                            val entry = saved.optJSONObject(it)
                            entry?.has("record") == true || entry?.optBoolean("skipped") == true
                        }
                        val status = when {
                            successes == saved.length() -> "success"
                            successes > 0 -> "partial"
                            else -> "failure"
                        }
                        json.put("status", status)
                            .put("state", "ready").put("items", saved)
                        synchronized(journalLock) {
                            writeJournal(id, json)
                        }
                    }
                }
                if (json.optString("state") != "ready") {
                    if (file.exists()) {
                        liveIds.add(id)
                        inProgressCount++
                    }
                    return@mapNotNull null
                }
                val evaluation = evaluateReadyImportJournal(json)
                if (evaluation.envelope == null) {
                    // Retain the entire journal and temp files whenever any committed original or companion video is temporarily unavailable.
                    liveIds.add(id)
                    unreadableCount++
                    return@mapNotNull null
                }
                liveIds.add(id)
                evaluation.envelope
            }

            buildPendingImportScanPayload(
                batches = recoveredList,
                unreadableCount = unreadableCount,
                inProgressCount = inProgressCount,
            )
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
        importTmpDir.listFiles()?.filter {
            it.name.startsWith(prefix) && (isTempMediaFile(it.name) || it.name.endsWith(".motion.mp4"))
        }?.forEach { it.delete() }
    }

    private fun recoverableEnvelope(journal: JSONObject): Map<String, Any?>? =
        evaluateReadyImportJournal(journal).envelope

    fun acknowledge(id: String?, result: MethodChannel.Result) {
        submit(result) {
            withImportSharedAccess {
                if (id == null || !validId(id)) {
                    false
                } else {
                    synchronized(stagingBoundaryLock) {
                        val outcome = synchronized(journalLock) {
                            val isActive = synchronized(stateLock) {
                                id == activeId || running.contains(id)
                            }
                            if (isActive) {
                                JournalAckOutcome.FAILED
                            } else {
                                acknowledgeImportJournalFile(
                                    journalDir = journalDir,
                                    operationId = id,
                                    readJournalState = {
                                        readJournal(id)?.takeIf { it.optString("operationId") == id }
                                            ?.optString("state")
                                    },
                                )
                            }
                        }
                        when (outcome) {
                            JournalAckOutcome.DELETED_READY -> {
                                // Only delete staging files when a verified ready journal for this opId was actually deleted.
                                deleteTempFilesForOperation(id)
                                true
                            }
                            JournalAckOutcome.ALREADY_ABSENT -> {
                                // Journal already absent: keep idempotent true without deleting unowned temp files.
                                true
                            }
                            JournalAckOutcome.FAILED -> false
                        }
                    }
                }
            }
        }
    }

    fun delete(path: String?, result: MethodChannel.Result) {
        submit(result) {
            withImportSharedAccess {
                synchronized(mediaDeletionLock) {
                    try {
                        val trimmed = path?.trim()
                        if (trimmed.isNullOrEmpty() || !isDeletablePrivateMediaPath(trimmed, photosDir, audioDir)) {
                            ErrorClassifier.DiagnosticRing.record("media_import", "delete", ErrorClassifier.CODE_PERMISSION_DENIED)
                            return@synchronized mapOf<String, Any>(
                                "deleted" to false,
                                "alreadyAbsent" to false,
                                "deletedBytes" to 0L,
                                "reason" to "permission_denied",
                            )
                        }
                        val file = File(trimmed).canonicalFile
                        if (!file.exists()) {
                            return@synchronized mapOf<String, Any>(
                                "deleted" to false,
                                "alreadyAbsent" to true,
                                "deletedBytes" to 0L,
                                "reason" to "already_absent",
                            )
                        }
                        if (!file.isFile) {
                            return@synchronized mapOf<String, Any>(
                                "deleted" to false,
                                "alreadyAbsent" to false,
                                "deletedBytes" to 0L,
                                "reason" to "not_regular_file",
                            )
                        }
                        val fileBytes = file.length().coerceAtLeast(0L)
                        val isPhotoDirFile = file.parentFile == photosDir.canonicalFile
                        if (isPhotoDirFile && !file.name.endsWith(".motion.mp4")) {
                            evictUnsharedThumbnail(file)
                            evictWidgetThumbBestEffort(activity, file.absolutePath)
                        }
                        val removed = file.delete()
                        mapOf<String, Any>(
                            "deleted" to removed,
                            "alreadyAbsent" to false,
                            "deletedBytes" to if (removed) fileBytes else 0L,
                            "reason" to if (removed) "deleted" else "delete_failed",
                        )
                    } catch (error: Exception) {
                        ErrorClassifier.DiagnosticRing.record("media_import", "delete", ErrorClassifier.classify(error))
                        mapOf<String, Any>(
                            "deleted" to false,
                            "alreadyAbsent" to false,
                            "deletedBytes" to 0L,
                            "reason" to ErrorClassifier.classify(error),
                        )
                    }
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

    /** Lists residual temporary staging files (never includes committed originals). Fails closed on unreadable directories. */
    fun getPendingImportFiles(result: MethodChannel.Result) {
        submit(result) {
            withImportSharedAccess {
                val pending = mutableListOf<String>()
                fun listDirChecked(dir: File): Array<File> {
                    if (!dir.exists()) return emptyArray()
                    return dir.listFiles()
                        ?: throw java.io.IOException("Pending staging directory is unreadable")
                }
                listDirChecked(photosDir).filter { it.isFile && isTempMediaFile(it.name) }.forEach {
                    pending.add(it.absolutePath)
                }
                listDirChecked(cameraCacheDir).filter { it.isFile && isTempMediaFile(it.name) }.forEach {
                    pending.add(it.absolutePath)
                }
                listDirChecked(importTmpDir).filter {
                    it.isFile && (isTempMediaFile(it.name) || it.name.endsWith(".motion.mp4"))
                }.forEach {
                    pending.add(it.absolutePath)
                }
                listDirChecked(audioDir).filter { it.isFile && it.name.endsWith(".audio.part") }.forEach {
                    pending.add(it.absolutePath)
                }
                pending.sorted()
            }
        }
    }

    /**
     * Cleans up unprotected temporary staging files under the exclusive stagingBoundaryLock
     * and rechecks active-operation epoch + on-disk journals before every deletion.
     * Lock order: storageGate (1) -> stagingBoundaryLock (3) -> journalLock (4) -> stateLock (5).
     */
    fun clearPendingImportFiles(result: MethodChannel.Result) {
        submit(result) {
            withImportSharedAccess {
                synchronized(stagingBoundaryLock) {
                    val initial = synchronized(journalLock) {
                        val (hasActive, startEpoch) = synchronized(stateLock) {
                            val active = activeId != null || running.isNotEmpty() || callbacks.isNotEmpty()
                            active to stagingActivityEpoch
                        }
                        if (hasActive) {
                            null
                        } else {
                            val ids = collectProtectedOperationIdsFromJournalDir(
                                journalDir = journalDir,
                                activeOperationIds = emptySet(),
                            )
                            ids?.let { it to startEpoch }
                        }
                    } ?: return@withImportSharedAccess false

                    val (protectedIds, startEpoch) = initial
                    clearUnprotectedPendingImportFiles(
                        photosDir = photosDir,
                        cameraCacheDir = cameraCacheDir,
                        importTmpDir = importTmpDir,
                        audioDir = audioDir,
                        protectedOperationIds = protectedIds,
                        isActiveAudioTemp = AudioImportController::isActiveTempFile,
                        canDeleteOperationTemp = { prefixId ->
                            synchronized(journalLock) {
                                val concurrentImportStarted = synchronized(stateLock) {
                                    stagingActivityEpoch != startEpoch ||
                                        activeId != null ||
                                        running.isNotEmpty() ||
                                        callbacks.isNotEmpty()
                                }
                                if (concurrentImportStarted) {
                                    PendingTempDeleteDecision.ABORT_SWEEP
                                } else if (prefixId != null &&
                                    (File(journalDir, "$prefixId.json").exists() ||
                                        File(journalDir, "$prefixId.tmp").exists())
                                ) {
                                    PendingTempDeleteDecision.SKIP_FILE
                                } else {
                                    PendingTempDeleteDecision.ALLOW_DELETE
                                }
                            }
                        },
                    )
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
            withImportSharedAccess {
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
            withImportSharedAccess {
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

    private fun buildStorageAuditReport(orphanSummary: OrphanScanSummary): Map<String, Any?> {
        var photoCount = 0
        var photoBytes = 0L
        var motionBytes = 0L
        var audioCount = 0
        var audioBytes = 0L
        var voiceNoteCount = 0
        var voiceNoteBytes = 0L

        photosDir.listFiles()?.forEach { file ->
            if (!file.isFile) return@forEach
            val name = file.name
            if (isTempMediaFile(name) || name.endsWith(".tmp") || name.startsWith(".")) return@forEach
            when {
                name.endsWith(".motion.mp4") -> {
                    motionBytes += file.length().coerceAtLeast(0L)
                }
                else -> {
                    photoCount++
                    photoBytes += file.length().coerceAtLeast(0L)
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
        val thumbPyramidBytes = MediaFingerprintAndThumbEngine.currentThumbPyramidBytes(activity)
        val syncBlobsDir = File(filesDir, "sync_blobs")
        val categorySharedMediaBytes = StorageCategoryScanner.measure(listOf(syncBlobsDir))
        val syncBlobsBytes = categorySharedMediaBytes ?: computeDirectoryBytes(syncBlobsDir)
        val vaultBytes = computeVaultStorageBytes()

        return mapOf(
            "lowSpace" to (filesDir.usableSpace < 500_000_000L),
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
            "thumbPyramidBytes" to thumbPyramidBytes,
            "syncBlobsBytes" to syncBlobsBytes,
            "vaultBytes" to vaultBytes,
            "categoryProtectedMediaBytes" to StorageCategoryScanner.measure(listOf(photosDir, audioDir, voiceDir)),
            "categoryThumbnailBytes" to StorageCategoryScanner.measure(listOf(
                File(activity.cacheDir, "thumb_cache"),
                File(activity.cacheDir, "thumb_pyramid_v11"),
            )),
            "categorySharedMediaBytes" to categorySharedMediaBytes,
            "categorySyncStagingBytes" to StorageCategoryScanner.measure(listOf(File(activity.cacheDir, "sync_staging"))),
        )
    }

    private fun computeDirectoryBytes(dir: File): Long {
        if (!dir.isDirectory) return 0L
        var total = 0L
        dir.walkTopDown().forEach { f ->
            if (f.isFile) total += f.length().coerceAtLeast(0L)
        }
        return total
    }

    private fun scanOrPurgeOrphanMedia(
        referencedPhotoNames: Set<String>?,
        referencedAudioNames: Set<String>?,
        activePaths: Set<String>?,
        dryRun: Boolean,
        nowMs: Long,
    ): OrphanScanSummary = synchronized(mediaDeletionLock) {
        val protectedPhotoNames = mutableSetOf<String>()
        val protectedAudioNames = mutableSetOf<String>()
        referencedPhotoNames?.forEach { protectedPhotoNames.add(it.substringAfterLast('/').substringAfterLast('\\')) }
        referencedAudioNames?.forEach { protectedAudioNames.add(it.substringAfterLast('/').substringAfterLast('\\')) }
        activePaths?.forEach { raw ->
            val normalized = raw.trim().replace('\\', '/')
            val name = normalized.substringAfterLast('/')
            if (name.isEmpty()) return@forEach
            if (normalized.contains("/user_audio/")) {
                protectedAudioNames.add(name)
            } else if (normalized.contains("/user_photos/") || name.endsWith(".photo") || name.endsWith(".motion.mp4")) {
                protectedPhotoNames.add(name)
            } else {
                protectedAudioNames.add(name)
                protectedPhotoNames.add(name)
            }
        }

        // 保护所有尚未被确认的导入 journal 引用的媒体及当前活跃操作前缀
        val protectedOpPrefixes = synchronized(stateLock) {
            mutableSetOf<String>().apply {
                activeId?.let(::add)
                addAll(running)
            }
        }
        synchronized(journalLock) {
            val entries = journalDir.listFiles()
                ?: throw java.io.IOException("Cannot verify pending imports before orphan cleanup")
            if (entries.any { it.extension == "tmp" }) {
                throw java.io.IOException("Cannot verify temporary import journal before orphan cleanup")
            }
            entries.filter { it.extension == "json" }.forEach { jFile ->
                val opId = jFile.nameWithoutExtension
                protectedOpPrefixes.add(opId)
                val journal = readJournal(opId)?.let(::jsonToMap)
                protectedPhotoNames.addAll(importJournalProtectedNames(opId, journal))
            }
        }

        val scanPhotos = referencedPhotoNames != null || activePaths != null
        val scanAudio = referencedAudioNames != null || activePaths != null

        var orphanCount = 0
        var orphanBytes = 0L
        var deletedCount = 0
        var reclaimedBytes = 0L

        if (scanPhotos) {
            val files = photosDir.listFiles() ?: throw java.io.IOException("Cannot enumerate media")
            // The deletion lock keeps this snapshot stable. Avoid rescanning the directory per orphan.
            val bySize by lazy { files.groupBy { it.length() } }
            files.forEach { file ->
                if (!file.isFile) return@forEach
                val name = file.name
                if (isTempMediaFile(name) || name.endsWith(".tmp") || name.startsWith(".")) return@forEach
                if (name in protectedPhotoNames) return@forEach
                val opPrefix = name.substringBefore('.', "")
                if (opPrefix in protectedOpPrefixes) return@forEach
                val modified = file.lastModified()
                if (modified <= 0L || nowMs - modified < ORPHAN_MEDIA_GRACE_MS) return@forEach
                val size = file.length().coerceAtLeast(0L)
                orphanCount++
                orphanBytes += size
                if (!dryRun) {
                    if (!name.endsWith(".motion.mp4")) {
                        evictUnsharedThumbnail(file, bySize[size]?.toTypedArray())
                        evictWidgetThumbBestEffort(activity, file.absolutePath)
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
        OrphanScanSummary(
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

    private fun <T> withImportSharedAccess(block: () -> T): T =
        storageGate.withSharedAccess {
            RestoreImportWriteGuard.prepareJournalDirectory(filesDir, journalDir)
            block()
        }

    private fun validId(id: String) = try { UUID.fromString(id).toString() == id } catch (_: Exception) { false }
    private fun journalFile(id: String) = File(journalDir, "$id.json")
    private fun readJournal(id: String): JSONObject? = try {
        if (!validId(id)) null else JSONObject(journalFile(id).readText())
    } catch (_: Exception) { null }
    private fun writeJournal(id: String, json: JSONObject) {
        val temp = File(journalDir, "$id.tmp")
        var renamed = false
        try {
            temp.outputStream().use {
                it.write(json.toString().toByteArray(Charsets.UTF_8))
                it.fd.sync()
            }
            Os.rename(temp.absolutePath, journalFile(id).absolutePath)
            renamed = true
        } finally {
            if (!renamed) {
                try {
                    temp.delete()
                } catch (_: Exception) {
                }
            }
        }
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

internal fun <T> readPendingImportJournal(id: String, liveIds: MutableSet<String>, read: () -> T?): T? {
    val journal = read()
    if (journal == null) liveIds.add(id)
    return journal
}

internal fun buildPendingImportScanPayload(
    batches: List<Map<String, Any?>>,
    unreadableCount: Int,
    inProgressCount: Int,
): Map<String, Any> = mapOf(
    "batches" to batches,
    "unreadableCount" to unreadableCount.coerceAtLeast(0),
    "inProgressCount" to inProgressCount.coerceAtLeast(0),
)

/**
 * Builds the finish payload for Dart while preserving committed photo records
 * whenever `ready` journal persistence fails (C-02b), instead of masking committed
 * records as an empty failure.
 */
internal fun buildFinishImportPayload(
    id: String,
    status: String,
    items: List<Map<String, Any>>,
    journalPersisted: Boolean,
): Map<String, Any?> {
    val hasCommittedRecords = items.any { it.containsKey("record") || it["skipped"] == true }
    if (journalPersisted) {
        return mapOf(
            "operationId" to id,
            "status" to status,
            "journalPersisted" to true,
            "items" to items,
        )
    }
    val effectiveStatus = if (hasCommittedRecords) {
        if (items.all { it.containsKey("record") || it["skipped"] == true }) "success" else "partial"
    } else {
        "failure"
    }
    return mapOf(
        "operationId" to id,
        "status" to effectiveStatus,
        "journalPersisted" to false,
        "errorCode" to "journal_write_failed",
        "items" to items,
    )
}

internal fun isPendingImportTempFileName(name: String): Boolean =
    name.endsWith(".part") || name.endsWith(".part.jpg") || name.endsWith(".motion.part")

/**
 * Collects all operation IDs that must be protected from temporary-file cleanup:
 * active operations plus every `.json` / `.tmp` journal file on disk (including
 * unreadable journals). Returns null when the journal directory exists but cannot
 * be listed so callers fail closed and delete nothing.
 */
internal fun collectProtectedOperationIdsFromJournalDir(
    journalDir: File,
    activeOperationIds: Set<String>,
    listFiles: (File) -> Array<File>? = { dir -> dir.listFiles() },
): Set<String>? {
    val protectedIds = activeOperationIds.toMutableSet()
    if (!journalDir.exists()) return protectedIds
    val entries = listFiles(journalDir) ?: return null
    for (entry in entries) {
        if (!entry.isFile) continue
        if (entry.extension == "json" || entry.extension == "tmp") {
            val opId = entry.nameWithoutExtension.trim()
            if (opId.isNotEmpty()) {
                protectedIds.add(opId)
            }
        }
    }
    return protectedIds
}

// A temporary journal may be newer than the JSON if atomic rename was interrupted.
internal fun partitionImportJournals(entries: Array<File>): Pair<List<File>, Set<String>> {
    val pending = entries.filter { it.extension == "tmp" }
        .mapTo(mutableSetOf()) { it.nameWithoutExtension }
    return entries.filter {
        it.isFile && it.extension == "json" && it.nameWithoutExtension !in pending
    } to pending
}

internal enum class JournalAckOutcome {
    DELETED_READY,
    ALREADY_ABSENT,
    FAILED,
}

internal enum class PendingTempDeleteDecision {
    ALLOW_DELETE,
    SKIP_FILE,
    ABORT_SWEEP,
}

internal data class ReadyJournalEvaluation(
    val envelope: Map<String, Any?>?,
    val hasUnavailableMedia: Boolean,
    val isMalformed: Boolean,
)

internal fun canExactSkipImport(isCapture: Boolean, transcoded: Boolean, mediaType: String, animated: Boolean): Boolean =
    !isCapture && !transcoded && mediaType == MotionPhotoParser.MEDIA_TYPE_STILL && !animated

internal fun findExactImportMatch(photosDir: File, hash: String?, candidates: List<*>): String? {
    if (hash == null || !hash.matches(Regex("^[0-9a-f]{64}$"))) return null
    val canonicalDir = try { photosDir.canonicalFile } catch (_: Exception) { return null }
    for (candidate in candidates) {
        val map = candidate as? Map<*, *> ?: continue
        val photoId = (map["photoId"] as? String)?.takeIf { it.isNotBlank() } ?: continue
        if (map["sha256"] != hash) continue
        val path = map["path"] as? String ?: continue
        val file = try { File(path).canonicalFile } catch (_: Exception) { continue }
        if (file.parentFile != canonicalDir || !file.isFile || !file.canRead() || file.length() <= 0L) continue
        val actual = try { MediaFingerprintMath.computeSha256(file) } catch (_: Exception) { continue }
        if (actual == hash) return photoId
    }
    return null
}

private fun jsonObjectToMap(json: JSONObject): Map<String, Any?> =
    json.keys().asSequence().associateWith { key -> jsonAnyToValue(json.get(key)) }

private fun jsonAnyToValue(value: Any?): Any? = when (value) {
    JSONObject.NULL -> null
    is JSONObject -> jsonObjectToMap(value)
    is JSONArray -> (0 until value.length()).map { jsonAnyToValue(value.get(it)) }
    else -> value
}

internal fun commitStagedFileAtomically(
    staged: File,
    target: File,
    photosDir: File,
    spaceSafetyMarginBytes: Long = 32L * 1024L * 1024L,
    usableSpaceProvider: (File) -> Long = { it.usableSpace },
    renameOp: (String, String) -> Unit = { src, dst -> Os.rename(src, dst) },
) {
    if (!staged.isFile || staged.length() <= 0L) {
        throw java.io.IOException("Staged import file is unavailable")
    }
    val expectedSize = staged.length()
    photosDir.mkdirs()
    if (target.exists()) {
        throw java.io.IOException("Import destination already exists")
    }
    try {
        renameOp(staged.absolutePath, target.absolutePath)
        if (!target.isFile || target.length() != expectedSize) {
            if (target.isFile) target.delete()
            throw java.io.IOException("Atomic photo commit size mismatch")
        }
        return
    } catch (directErr: Throwable) {
        if (target.exists()) {
            throw directErr
        }
    }
    // 跨分区 EXDEV 回退：在目标目录同级写入 .commit.part + fd.sync 后原子 rename
    val commitPart = File(photosDir, "${target.name}.commit.part")
    if (commitPart.exists()) {
        throw java.io.IOException("Import destination already exists")
    }
    var moved = false
    try {
        val usable = usableSpaceProvider(photosDir)
        if (usable < expectedSize + spaceSafetyMarginBytes) {
            throw MotionPhotoParser.MotionExtractionException(
                ErrorClassifier.CODE_DISK_FULL,
                "Insufficient space for atomic photo commit",
            )
        }
        var copiedBytes = 0L
        BufferedInputStream(FileInputStream(staged), 32 * 1024).use { input ->
            FileOutputStream(commitPart).use { out ->
                val buf = ByteArray(32 * 1024)
                while (true) {
                    val read = input.read(buf)
                    if (read <= 0) break
                    out.write(buf, 0, read)
                    copiedBytes += read.toLong()
                }
                out.flush()
                try {
                    out.fd.sync()
                } catch (_: Exception) {
                }
            }
        }
        if (copiedBytes != expectedSize || !commitPart.isFile || commitPart.length() != expectedSize) {
            throw java.io.IOException("Fallback copy produced truncated commit file")
        }
        renameOp(commitPart.absolutePath, target.absolutePath)
        if (!target.isFile || target.length() != expectedSize) {
            if (target.isFile) target.delete()
            throw java.io.IOException("Fallback atomic commit size mismatch")
        }
        moved = true
        staged.delete()
    } finally {
        if (!moved && commitPart.isFile) {
            commitPart.delete()
        }
    }
}

internal fun isAvailablePrimaryPhotoFile(
    file: File,
    expectedSizeBytes: Long? = null,
): Boolean {
    if (!file.isFile) return false
    val actualSize = file.length()
    if (actualSize <= 0L) return false
    if (expectedSizeBytes != null && expectedSizeBytes > 0L && actualSize != expectedSizeBytes) {
        return false
    }
    return true
}

internal fun isAvailableCompanionVideoFile(
    primaryPhotoFile: File?,
    companionFile: File,
    expectedSizeBytes: Long? = null,
): Boolean {
    if (!companionFile.isFile) return false
    val actualSize = companionFile.length()
    if (actualSize <= 0L) return false
    if (expectedSizeBytes != null && expectedSizeBytes > 0L && actualSize != expectedSizeBytes) {
        return false
    }
    if (primaryPhotoFile != null && primaryPhotoFile.isFile) {
        val embeddedCandidates = MotionPhotoParser.findEmbeddedVideoCandidates(primaryPhotoFile)
        if (embeddedCandidates.isNotEmpty() && embeddedCandidates.none { it.length == actualSize }) {
            return false
        }
    }
    if (MotionPhotoParser.startsWithMp4FtypBox(companionFile) &&
        !MotionPhotoParser.isStructurallyValidMp4File(companionFile)
    ) {
        return false
    }
    return true
}

/**
 * Evaluates a `ready` import journal without silently downgrading motion photos
 * or converting newly unavailable originals into confirmable `missing_file` partial batches.
 * Existing explicit item errors (`record == null` with `errorCode`) are preserved, while
 * any committed record whose primary file or declared motion companion is missing, a directory,
 * zero-length, or deterministically truncated causes the entire operation batch to be retained
 * as unverified (`envelope == null`).
 */
internal fun evaluateReadyImportJournal(
    journal: JSONObject,
    fileExists: ((String) -> Boolean)? = null,
): ReadyJournalEvaluation = evaluateReadyImportJournalMap(
    journalMap = jsonObjectToMap(journal),
    fileExists = fileExists,
)

internal fun evaluateReadyImportJournalMap(
    journalMap: Map<String, Any?>,
    fileExists: ((String) -> Boolean)? = null,
): ReadyJournalEvaluation {
    val operationId = (journalMap["operationId"] as? String)?.trim().orEmpty()
    val rawItems = journalMap["items"] as? List<*>
        ?: return ReadyJournalEvaluation(envelope = null, hasUnavailableMedia = false, isMalformed = true)
    if (operationId.isEmpty() || rawItems.isEmpty()) {
        return ReadyJournalEvaluation(envelope = null, hasUnavailableMedia = false, isMalformed = true)
    }

    val available = mutableListOf<Map<String, Any?>>()
    var hasUnavailableMedia = false
    for (rawItem in rawItems) {
        val rawMap = rawItem as? Map<*, *>
            ?: return ReadyJournalEvaluation(envelope = null, hasUnavailableMedia = false, isMalformed = true)
        val mappedItem = rawMap.entries.associate { (k, v) -> k.toString() to v }.toMutableMap()
        val rawRecord = mappedItem["record"]
        if (rawRecord == null) {
            if (mappedItem["skipped"] == true && !(mappedItem["matchedPhotoId"] as? String).isNullOrBlank()) {
                available.add(mappedItem)
                continue
            }
            val errorCode = (mappedItem["errorCode"] as? String)?.trim().orEmpty()
            if (errorCode.isEmpty()) {
                return ReadyJournalEvaluation(envelope = null, hasUnavailableMedia = false, isMalformed = true)
            }
            available.add(mappedItem)
            continue
        }
        val recordMap = (rawRecord as? Map<*, *>)
            ?.entries
            ?.associate { (k, v) -> k.toString() to v }
            ?.toMutableMap()
            ?: return ReadyJournalEvaluation(envelope = null, hasUnavailableMedia = false, isMalformed = true)

        val primaryPath = (recordMap["path"] as? String)?.trim().orEmpty()
        val expectedPrimaryBytes = (recordMap["fileSizeBytes"] as? Number)?.toLong()?.takeIf { it > 0L }
        val primaryFile = if (primaryPath.isNotEmpty()) File(primaryPath) else null
        val primaryValid = primaryPath.isNotEmpty() && if (fileExists != null) {
            fileExists(primaryPath)
        } else {
            primaryFile != null && isAvailablePrimaryPhotoFile(primaryFile, expectedPrimaryBytes)
        }
        if (!primaryValid) {
            hasUnavailableMedia = true
            continue
        }
        val mediaType = (recordMap["mediaType"] as? String)?.trim()
        val motionVideoPath = (recordMap["motionVideoPath"] as? String)?.trim()
        val expectedMotionBytes = (
            (recordMap["motionVideoSizeBytes"] as? Number)
                ?: (recordMap["motionFileSizeBytes"] as? Number)
            )?.toLong()?.takeIf { it > 0L }
        val declaresMotionCompanion =
            mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO || !motionVideoPath.isNullOrEmpty()
        if (declaresMotionCompanion) {
            val companionValid = !motionVideoPath.isNullOrEmpty() && if (fileExists != null) {
                fileExists(motionVideoPath)
            } else {
                isAvailableCompanionVideoFile(
                    primaryPhotoFile = primaryFile,
                    companionFile = File(motionVideoPath),
                    expectedSizeBytes = expectedMotionBytes,
                )
            }
            if (!companionValid) {
                // Do not silently downgrade live photos to still or mark incomplete pairs complete.
                hasUnavailableMedia = true
                continue
            }
        } else if (mediaType.isNullOrEmpty()) {
            recordMap["mediaType"] = MotionPhotoParser.MEDIA_TYPE_STILL
        }
        mappedItem["record"] = recordMap
        available.add(mappedItem)
    }

    if (hasUnavailableMedia) {
        return ReadyJournalEvaluation(envelope = null, hasUnavailableMedia = true, isMalformed = false)
    }
    val recordCount = available.count { it.containsKey("record") }
    if (recordCount == 0 && journalMap["batchId"] !is String) {
        return ReadyJournalEvaluation(envelope = null, hasUnavailableMedia = false, isMalformed = true)
    }
    return ReadyJournalEvaluation(
        envelope = mapOf(
            "operationId" to operationId,
            "status" to when {
                available.all { it.containsKey("record") || it["skipped"] == true } -> "success"
                recordCount > 0 || available.any { it["skipped"] == true } -> "partial"
                else -> "failure"
            },
            "items" to available,
        ) + listOf("batchId", "chunkIndex", "attemptId", "sourceIndices")
            .mapNotNull { key -> journalMap[key]?.let { key to it } }.toMap(),
        hasUnavailableMedia = false,
        isMalformed = false,
    )
}

/**
 * Verifies and deletes a `ready` journal file. If the journal is already absent and no
 * residual `.tmp` file exists, returns ALREADY_ABSENT so callers keep idempotency
 * without deleting unowned temporary files.
 */
internal fun acknowledgeImportJournalFile(
    journalDir: File,
    operationId: String,
    readJournalState: () -> String?,
): JournalAckOutcome {
    val file = File(journalDir, "$operationId.json")
    val tmpFile = File(journalDir, "$operationId.tmp")
    if (tmpFile.exists()) return JournalAckOutcome.FAILED
    if (!file.exists()) return JournalAckOutcome.ALREADY_ABSENT
    val state = readJournalState()
    if (state != "ready") return JournalAckOutcome.FAILED
    if (!file.delete()) return JournalAckOutcome.FAILED
    return JournalAckOutcome.DELETED_READY
}

/**
 * Deletes only orphan temporary staging files whose operation ID is not protected.
 * Re-checks [canDeleteOperationTemp] immediately before every file deletion so a
 * concurrent import starting after the initial snapshot aborts the sweep safely.
 * Committed `.photo` / committed `.motion.mp4` originals under `user_photos` and
 * active audio temps are never touched.
 */
internal fun clearUnprotectedPendingImportFiles(
    photosDir: File,
    cameraCacheDir: File,
    importTmpDir: File,
    audioDir: File,
    protectedOperationIds: Set<String>,
    isActiveAudioTemp: (String) -> Boolean,
    canDeleteOperationTemp: (prefixId: String?) -> PendingTempDeleteDecision = {
        PendingTempDeleteDecision.ALLOW_DELETE
    },
): Boolean {
    fun purgeTempDir(dir: File, includeStagedMotionMp4: Boolean): Boolean {
        if (!dir.isDirectory) return true
        val files = dir.listFiles() ?: return false
        for (file in files) {
            if (!file.isFile) continue
            val name = file.name
            val isStagingTemp = isPendingImportTempFileName(name) ||
                (includeStagedMotionMp4 && name.endsWith(".motion.mp4"))
            if (!isStagingTemp) continue
            val prefixId = name.substringBefore('.', "").trim()
            if (prefixId.isEmpty() || prefixId in protectedOperationIds) continue
            when (canDeleteOperationTemp(prefixId)) {
                PendingTempDeleteDecision.ABORT_SWEEP -> return false
                PendingTempDeleteDecision.SKIP_FILE -> continue
                PendingTempDeleteDecision.ALLOW_DELETE -> file.delete()
            }
        }
        return true
    }

    if (!purgeTempDir(photosDir, includeStagedMotionMp4 = false)) return false
    if (!purgeTempDir(cameraCacheDir, includeStagedMotionMp4 = false)) return false
    if (!purgeTempDir(importTmpDir, includeStagedMotionMp4 = true)) return false
    if (audioDir.isDirectory) {
        val audioFiles = audioDir.listFiles() ?: return false
        for (file in audioFiles) {
            if (file.isFile &&
                file.name.endsWith(".audio.part") &&
                !isActiveAudioTemp(file.name)
            ) {
                when (canDeleteOperationTemp(null)) {
                    PendingTempDeleteDecision.ABORT_SWEEP -> return false
                    PendingTempDeleteDecision.SKIP_FILE -> continue
                    PendingTempDeleteDecision.ALLOW_DELETE -> file.delete()
                }
            }
        }
    }
    return true
}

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
