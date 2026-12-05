package com.withyou.couple_photo_prototype

import android.app.Activity
import android.content.Intent
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.nio.charset.StandardCharsets
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 原生本地音频选入、流式体积熔断与解码校验引擎（纯逻辑层，支持 JVM 独立单测）。
 */
internal object AudioImportEngine {
    const val MAX_AUDIO_BYTES = 25L * 1024L * 1024L
    const val MIN_DURATION_MS = 3_000L
    const val MAX_DURATION_MS = 900_000L
    const val MAX_TITLE_LENGTH = 40
    const val DEFAULT_TITLE = "自定义配乐"

    private const val COPY_BUFFER_SIZE = 32 * 1024
    private const val SPACE_MARGIN_BYTES = 4L * 1024L * 1024L
    private val NCM_MAGIC = "CTENFDAM".toByteArray(StandardCharsets.US_ASCII)

    private val ENCRYPTED_EXTENSIONS = setOf(
        "ncm", "qmc", "qmc0", "qmc3", "mgg", "mflac", "kgm",
    )

    private val ALLOWED_EXTENSIONS = setOf(
        "mp3", "m4a", "ogg", "aac", "flac", "wav", "opus",
    )

    private val MIME_TO_EXT = mapOf(
        "audio/mpeg" to "mp3",
        "audio/mp3" to "mp3",
        "audio/mp4" to "m4a",
        "audio/x-m4a" to "m4a",
        "audio/m4a" to "m4a",
        "audio/ogg" to "ogg",
        "application/ogg" to "ogg",
        "audio/aac" to "aac",
        "audio/aacp" to "aac",
        "audio/flac" to "flac",
        "audio/x-flac" to "flac",
        "audio/wav" to "wav",
        "audio/x-wav" to "wav",
        "audio/opus" to "opus",
    )

    class AudioImportException(
        override val errorCode: String,
        message: String,
    ) : Exception(message), CodedError

    data class AudioProbeResult(
        val hasAudioTrack: Boolean,
        val durationMs: Long,
    )

    data class ImportedAudioResult(
        val path: String,
        val title: String,
        val durationMs: Int,
    )

    fun isEncryptedExtension(displayName: String?): Boolean {
        val ext = rawExtension(displayName) ?: return false
        return ext in ENCRYPTED_EXTENSIONS
    }

    fun resolveSafeExtension(displayName: String?, mimeType: String?): String {
        val ext = rawExtension(displayName)
        if (ext != null && ext in ALLOWED_EXTENSIONS) {
            return ext
        }
        val normalizedMime = mimeType?.substringBefore(';')?.trim()?.lowercase()
        if (normalizedMime != null) {
            MIME_TO_EXT[normalizedMime]?.let { return it }
        }
        return "audio"
    }

    fun extractDisplayTitle(rawDisplayName: String?): String {
        val nameOnly = rawDisplayName
            ?.trim()
            ?.substringAfterLast('/')
            ?.substringAfterLast('\\')
            ?.trim()
            .orEmpty()
        if (nameOnly.isEmpty()) return DEFAULT_TITLE

        val dotIndex = nameOnly.lastIndexOf('.')
        val withoutExt = if (dotIndex >= 0) nameOnly.substring(0, dotIndex) else nameOnly
        val collapsed = withoutExt.replace(Regex("""\s+"""), " ").trim()
        if (collapsed.isEmpty()) return DEFAULT_TITLE
        return if (collapsed.length > MAX_TITLE_LENGTH) {
            collapsed.substring(0, MAX_TITLE_LENGTH).trim().ifEmpty { DEFAULT_TITLE }
        } else {
            collapsed
        }
    }

    fun importAudioStream(
        audioDir: File,
        source: InputStream,
        displayName: String?,
        mimeType: String?,
        declaredSizeBytes: Long = -1L,
        availableSpaceBytes: Long = audioDir.usableSpace,
        id: String = UUID.randomUUID().toString(),
        onTempCreated: (String) -> Unit = {},
        onTempCleared: () -> Unit = {},
        audioProbe: (File) -> AudioProbeResult? = ::probeWithAndroidMedia,
    ): ImportedAudioResult {
        if (isEncryptedExtension(displayName)) {
            throw AudioImportException(ErrorClassifier.CODE_UNSUPPORTED_AUDIO, "Encrypted audio format is not supported")
        }
        if (declaredSizeBytes > MAX_AUDIO_BYTES) {
            throw AudioImportException(ErrorClassifier.CODE_AUDIO_TOO_LARGE, "Audio file exceeds 25MB limit")
        }
        val minRequiredSpace = (if (declaredSizeBytes > 0L) declaredSizeBytes else 0L) + SPACE_MARGIN_BYTES
        if (availableSpaceBytes < minRequiredSpace) {
            throw AudioImportException(ErrorClassifier.CODE_DISK_FULL, "Insufficient space for audio import")
        }

        if (!audioDir.isDirectory && !audioDir.mkdirs()) {
            throw AudioImportException(ErrorClassifier.CODE_IO_ERROR, "Could not prepare user_audio directory")
        }

        val tempFile = File(audioDir, "$id.audio.part")
        val safeExt = resolveSafeExtension(displayName, mimeType)
        val finalFile = File(audioDir, "$id.$safeExt")
        var committed = false

        onTempCreated(tempFile.name)
        try {
            val streamBudget = minOf(
                MAX_AUDIO_BYTES,
                (availableSpaceBytes - SPACE_MARGIN_BYTES).coerceAtLeast(0L),
            )
            var copiedBytes = 0L
            FileOutputStream(tempFile).use { out ->
                val buffer = ByteArray(COPY_BUFFER_SIZE)
                while (true) {
                    val read = source.read(buffer)
                    if (read <= 0) break
                    copiedBytes += read.toLong()
                    if (copiedBytes > MAX_AUDIO_BYTES) {
                        throw AudioImportException(ErrorClassifier.CODE_AUDIO_TOO_LARGE, "Audio stream exceeded 25MB limit")
                    }
                    if (copiedBytes > streamBudget) {
                        throw AudioImportException(ErrorClassifier.CODE_DISK_FULL, "Audio stream exceeded available disk space")
                    }
                    out.write(buffer, 0, read)
                }
                out.flush()
                try {
                    out.fd.sync()
                } catch (_: Exception) {
                }
            }

            if (copiedBytes <= 0L || hasEncryptedMagicHeader(tempFile)) {
                throw AudioImportException(ErrorClassifier.CODE_UNSUPPORTED_AUDIO, "Empty or encrypted audio file")
            }

            val probed = try {
                audioProbe(tempFile)
            } catch (_: Exception) {
                null
            }
            if (probed == null || !probed.hasAudioTrack || probed.durationMs <= 0L) {
                throw AudioImportException(ErrorClassifier.CODE_UNSUPPORTED_AUDIO, "No playable audio track detected")
            }
            if (probed.durationMs < MIN_DURATION_MS) {
                throw AudioImportException(ErrorClassifier.CODE_AUDIO_TOO_SHORT, "Audio shorter than 3 seconds")
            }
            if (probed.durationMs > MAX_DURATION_MS) {
                throw AudioImportException(ErrorClassifier.CODE_AUDIO_TOO_LONG, "Audio longer than 15 minutes")
            }

            if (finalFile.exists()) {
                finalFile.delete()
            }
            if (!tempFile.renameTo(finalFile)) {
                throw AudioImportException(ErrorClassifier.CODE_IO_ERROR, "Could not commit imported audio file")
            }
            committed = true

            return ImportedAudioResult(
                path = finalFile.absolutePath,
                title = extractDisplayTitle(displayName),
                durationMs = probed.durationMs.toInt(),
            )
        } catch (error: AudioImportException) {
            throw error
        } catch (error: Exception) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            throw AudioImportException(code, error.message ?: "Audio import failed")
        } finally {
            if (!committed) {
                tempFile.delete()
            }
            onTempCleared()
        }
    }

    /**
     * 使用 Android 原生 `MediaExtractor` + `MediaMetadataRetriever` 校验真实音频轨道与时长。
     */
    fun probeWithAndroidMedia(file: File): AudioProbeResult? {
        if (!file.isFile || file.length() <= 0L) return null

        var hasAudioTrack = false
        var extractorDurationMs = 0L
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.absolutePath)
            val trackCount = extractor.trackCount
            for (i in 0 until trackCount) {
                val format = extractor.getTrackFormat(i)
                val mime = format.getString(MediaFormat.KEY_MIME)?.lowercase() ?: continue
                if (mime.startsWith("audio/")) {
                    hasAudioTrack = true
                    if (format.containsKey(MediaFormat.KEY_DURATION)) {
                        val us = try {
                            format.getLong(MediaFormat.KEY_DURATION)
                        } catch (_: Exception) {
                            0L
                        }
                        if (us > 0L) {
                            extractorDurationMs = maxOf(extractorDurationMs, us / 1000L)
                        }
                    }
                    break
                }
            }
        } catch (_: Exception) {
            // 继续尝试 MediaMetadataRetriever 兜底，但仍要求有效音频标志
        } finally {
            try {
                extractor.release()
            } catch (_: Exception) {
            }
        }

        var retrieverHasAudio = false
        var retrieverDurationMs = 0L
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(file.absolutePath)
            val hasAudioRaw = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO)
            retrieverHasAudio = hasAudioRaw.equals("yes", ignoreCase = true) ||
                hasAudioRaw == "1" ||
                hasAudioRaw.equals("true", ignoreCase = true)
            retrieverDurationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull()
                ?: 0L
        } catch (_: Exception) {
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }

        val resolvedDurationMs = when {
            retrieverDurationMs > 0L -> retrieverDurationMs
            extractorDurationMs > 0L -> extractorDurationMs
            else -> 0L
        }
        val validAudio = hasAudioTrack || (retrieverHasAudio && resolvedDurationMs > 0L)
        if (!validAudio || resolvedDurationMs <= 0L) return null
        return AudioProbeResult(hasAudioTrack = true, durationMs = resolvedDurationMs)
    }

    private fun rawExtension(displayName: String?): String? {
        val clean = displayName?.trim()?.substringAfterLast('/')?.substringAfterLast('\\') ?: return null
        val dot = clean.lastIndexOf('.')
        if (dot <= 0 || dot >= clean.length - 1) return null
        return clean.substring(dot + 1).lowercase()
    }

    private fun hasEncryptedMagicHeader(file: File): Boolean {
        if (!file.isFile || file.length() < NCM_MAGIC.size) return false
        return try {
            FileInputStream(file).use { input ->
                val head = ByteArray(NCM_MAGIC.size)
                var offset = 0
                while (offset < head.size) {
                    val read = input.read(head, offset, head.size - offset)
                    if (read <= 0) return false
                    offset += read
                }
                head.contentEquals(NCM_MAGIC)
            }
        } catch (_: Exception) {
            false
        }
    }
}

/**
 * Android 原生本地音频选入控制器：
 * - 通过 SAF `ACTION_OPEN_DOCUMENT` 选曲（零额外存储危险权限）；
 * - 独立后台单线程执行流式拷贝、25MB 熔断、真实音轨与 3s–15min 时长校验；
 * - 校验通过后原子提交至 `filesDir/user_audio/<uuid>.<ext>`。
 */
internal class AudioImportController(
    private val activity: Activity,
    private val sharedStorageGuard: (() -> Unit) -> Unit = { it() },
) {
    companion object {
        const val PICK_AUDIO_REQUEST = 4301
        private val audioExecutor = ThreadPoolExecutor(1, 1, 0L, TimeUnit.SECONDS, ArrayBlockingQueue(4))
        private val mainHandler = Handler(Looper.getMainLooper())

        internal val activeTempFileNames: MutableSet<String> = ConcurrentHashMap.newKeySet()

        internal fun isActiveTempFile(name: String): Boolean = name in activeTempFileNames
    }

    private val audioDir: File by lazy { File(activity.filesDir, "user_audio").apply { mkdirs() } }
    private val busy = AtomicBoolean(false)
    @Volatile
    private var taskRunning = false
    @Volatile
    private var pendingResult: MethodChannel.Result? = null
    @Volatile
    private var pendingToken: String? = null
    private var pendingResumeCheck: Runnable? = null

    private fun isFullscreenHostFocused(): Boolean {
        val inMultiWindow = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
            activity.isInMultiWindowMode
        return !inMultiWindow && activity.hasWindowFocus()
    }

    fun onHostPaused() {
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        pendingResumeCheck = null
    }

    fun onHostResumed() = scheduleResumeRecoveryIfEligible()

    fun onHostWindowFocusGained() = scheduleResumeRecoveryIfEligible()

    private fun scheduleResumeRecoveryIfEligible() {
        val token = pendingToken ?: return
        if (pendingResult == null || !isFullscreenHostFocused()) return
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        val check = Runnable {
            pendingResumeCheck = null
            if (!isFullscreenHostFocused()) return@Runnable
            if (pendingToken == token) {
                val callback = pendingResult
                pendingResult = null
                pendingToken = null
                busy.set(false)
                if (callback != null) {
                    ErrorClassifier.DiagnosticRing.record("audio_import", "resume_recover", ErrorClassifier.CODE_CANCELLED)
                    callback.success(mapOf("status" to "cancelled"))
                }
            }
        }
        pendingResumeCheck = check
        mainHandler.postDelayed(check, 1200L)
    }

    private fun reclaimStaleAwaitingIfPossible() {
        if (!busy.get() || taskRunning || pendingToken == null) return
        if (!activity.hasWindowFocus()) return
        onHostPaused()
        val callback = pendingResult
        pendingResult = null
        pendingToken = null
        busy.set(false)
        if (callback != null) {
            ErrorClassifier.DiagnosticRing.record("audio_import", "stale_reclaim", ErrorClassifier.CODE_CANCELLED)
            callback.success(mapOf("status" to "cancelled"))
        }
    }

    fun pick(result: MethodChannel.Result) {
        reclaimStaleAwaitingIfPossible()
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("audio_import", "pick", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_BUSY))
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "audio/*"
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf(
                    "audio/mpeg",
                    "audio/mp3",
                    "audio/mp4",
                    "audio/m4a",
                    "audio/x-m4a",
                    "audio/aac",
                    "audio/aacp",
                    "audio/ogg",
                    "application/ogg",
                    "audio/opus",
                    "audio/flac",
                    "audio/x-flac",
                    "audio/wav",
                    "audio/x-wav",
                ),
            )
        }
        val token = UUID.randomUUID().toString()
        pendingToken = token
        pendingResult = result
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, PICK_AUDIO_REQUEST)
        } catch (error: Exception) {
            pendingToken = null
            pendingResult = null
            busy.set(false)
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("audio_import", "launch", code)
            result.success(mapOf("status" to "failure", "errorCode" to code))
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_AUDIO_REQUEST) return false
        onHostPaused()
        pendingToken = null
        val callback = pendingResult ?: return true
        pendingResult = null

        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            busy.set(false)
            callback.success(mapOf("status" to "cancelled"))
            return true
        }

        try {
            taskRunning = true
            audioExecutor.execute {
                var currentTempName: String? = null
                try {
                    sharedStorageGuard {
                        val (displayName, declaredSize) = queryOpenableMeta(uri)
                        if (AudioImportEngine.isEncryptedExtension(displayName)) {
                            throw AudioImportEngine.AudioImportException(
                                ErrorClassifier.CODE_UNSUPPORTED_AUDIO,
                                "Encrypted audio format is not supported",
                            )
                        }
                        if (declaredSize > AudioImportEngine.MAX_AUDIO_BYTES) {
                            throw AudioImportEngine.AudioImportException(
                                ErrorClassifier.CODE_AUDIO_TOO_LARGE,
                                "Audio file exceeds 25MB limit",
                            )
                        }
                        val mimeType = try {
                            activity.contentResolver.getType(uri)
                        } catch (_: Exception) {
                            null
                        }
                        val input = activity.contentResolver.openInputStream(uri)
                            ?: throw AudioImportEngine.AudioImportException(
                                ErrorClassifier.CODE_IO_ERROR,
                                "Could not open selected audio stream",
                            )
                        val imported = input.use { stream ->
                            AudioImportEngine.importAudioStream(
                                audioDir = audioDir,
                                source = stream,
                                displayName = displayName,
                                mimeType = mimeType,
                                declaredSizeBytes = declaredSize,
                                availableSpaceBytes = audioDir.usableSpace,
                                onTempCreated = { name ->
                                    currentTempName = name
                                    activeTempFileNames.add(name)
                                },
                                onTempCleared = {
                                    currentTempName?.let { activeTempFileNames.remove(it) }
                                    currentTempName = null
                                },
                            )
                        }
                        postResult(
                            callback,
                            mapOf(
                                "status" to "success",
                                "path" to imported.path,
                                "title" to imported.title,
                                "durationMs" to imported.durationMs,
                            ),
                        )
                    }
                } catch (error: AudioImportEngine.AudioImportException) {
                    ErrorClassifier.DiagnosticRing.record("audio_import", "pick", error.errorCode)
                    postResult(callback, mapOf("status" to "failure", "errorCode" to error.errorCode))
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("audio_import", "pick", code)
                    postResult(callback, mapOf("status" to "failure", "errorCode" to code))
                } finally {
                    currentTempName?.let { activeTempFileNames.remove(it) }
                    taskRunning = false
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            taskRunning = false
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("audio_import", "pick", ErrorClassifier.CODE_BUSY)
            callback.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_BUSY))
        } catch (t: Throwable) {
            taskRunning = false
            busy.set(false)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("audio_import", "pick_submit", code)
            callback.success(mapOf("status" to "failure", "errorCode" to code))
        }
        return true
    }

    fun dispose() {
        onHostPaused()
        pendingToken = null
        val callback = pendingResult
        pendingResult = null
        // 仅当尚未进入后台任务时在主线程取消并释放 busy；已运行中的任务由后台 finally 严格释放。
        if (callback != null && !taskRunning) {
            busy.set(false)
            mainHandler.post {
                callback.success(mapOf("status" to "cancelled"))
            }
        }
    }

    private fun queryOpenableMeta(uri: Uri): Pair<String?, Long> {
        return try {
            val projection = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
            activity.contentResolver.query(uri, projection, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) return null to -1L
                val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                val name = if (nameIdx >= 0 && !cursor.isNull(nameIdx)) cursor.getString(nameIdx) else null
                val size = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) cursor.getLong(sizeIdx) else -1L
                name to size
            } ?: (null to -1L)
        } catch (_: Exception) {
            null to -1L
        }
    }

    private fun postResult(result: MethodChannel.Result, payload: Map<String, Any>) {
        mainHandler.post {
            result.success(payload)
        }
    }
}
