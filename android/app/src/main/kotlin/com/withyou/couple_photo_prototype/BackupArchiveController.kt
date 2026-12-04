package com.withyou.couple_photo_prototype

import android.app.Activity
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ExecutorService
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.Deflater
import java.util.zip.ZipEntry
import java.util.zip.ZipException
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

/**
 * 离线整库 `.withyou` 备份与预览原子恢复引擎（纯 JVM 逻辑层，便于独立单测验证）。
 */
internal object BackupArchiveEngine {
    const val SCHEMA_VERSION = 2
    const val SPACE_SAFETY_MARGIN_BYTES = 16L * 1024L * 1024L
    const val ENTRY_MANIFEST = "manifest.json"
    const val ENTRY_LIBRARY = "library_state.json"
    const val ENTRY_MEMORIES = "memories_state.json"
    const val USER_PHOTOS_PREFIX = "user_photos/"
    const val USER_AUDIO_PREFIX = "user_audio/"

    private const val IO_BUFFER_SIZE = 32 * 1024
    private const val MAX_ARCHIVE_ENTRIES = 50_000
    private val SAFE_MEDIA_NAME_REGEX = Regex("""^[A-Za-z0-9._-]+$""")
    private val ALLOWED_AUDIO_EXTENSIONS = setOf(
        "mp3", "m4a", "ogg", "aac", "flac", "wav", "opus", "audio",
    )

    class BackupException(override val errorCode: String, message: String) : Exception(message), CodedError

    data class ExportSummary(
        val albumCount: Int,
        val photoCount: Int,
        val motionPhotoCount: Int,
        val whisperCount: Int,
        val customAudioCount: Int = 0,
        val customAudioBytes: Long = 0L,
    )

    data class InspectSummary(
        val albumCount: Int,
        val photoCount: Int,
        val motionPhotoCount: Int,
        val whisperCount: Int,
        val exportedAtMs: Long,
        val estimatedBytes: Long,
        val customAudioCount: Int = 0,
        val customAudioBytes: Long = 0L,
    )

    private data class RecordedFile(
        val path: String,
        val size: Long,
        val sha256: String,
    )

    private data class ExpectedFile(
        val path: String,
        val size: Long?,
        val sha256: String?,
    )

    private data class StateStats(
        val albumCount: Int,
        val photoCount: Int,
        val motionPhotoCount: Int,
        val whisperCount: Int,
    )

    fun isAllowedMediaFileName(name: String): Boolean {
        if (name.isEmpty() || name == "." || name == "..") return false
        if (name.contains('/') || name.contains('\\') || name.contains("..")) return false
        if (!SAFE_MEDIA_NAME_REGEX.matches(name)) return false
        return name.endsWith(".photo") || name.endsWith(".motion.mp4")
    }

    fun isAllowedAudioFileName(name: String): Boolean {
        if (name.isEmpty() || name == "." || name == "..") return false
        if (name.contains('/') || name.contains('\\') || name.contains("..")) return false
        if (!SAFE_MEDIA_NAME_REGEX.matches(name)) return false
        val lower = name.lowercase()
        if (lower.endsWith(".part") || lower.endsWith(".tmp")) return false
        val dot = lower.lastIndexOf('.')
        if (dot <= 0 || dot >= lower.length - 1) return false
        return lower.substring(dot + 1) in ALLOWED_AUDIO_EXTENSIONS
    }

    /**
     * 严防 Zip Slip 路径穿越与非法条目：仅放行白名单文件与 `user_photos/`、`user_audio/` 单层正式媒体。
     */
    fun isSafeArchiveEntryPath(entryName: String): Boolean {
        if (entryName.isEmpty()) return false
        if (entryName.startsWith("/") || entryName.startsWith("\\")) return false
        if (entryName.contains('\\') || entryName.contains("..") || entryName.contains(':')) return false
        for (ch in entryName) {
            if (ch.code < 0x20) return false
        }
        if (entryName == ENTRY_MANIFEST || entryName == ENTRY_LIBRARY || entryName == ENTRY_MEMORIES) {
            return true
        }
        if (entryName.startsWith(USER_PHOTOS_PREFIX)) {
            val fileName = entryName.removePrefix(USER_PHOTOS_PREFIX)
            return isAllowedMediaFileName(fileName)
        }
        if (entryName.startsWith(USER_AUDIO_PREFIX)) {
            val fileName = entryName.removePrefix(USER_AUDIO_PREFIX)
            return isAllowedAudioFileName(fileName)
        }
        return false
    }

    fun isSafeArchiveDirectoryPath(entryName: String): Boolean =
        entryName == USER_PHOTOS_PREFIX || entryName == USER_AUDIO_PREFIX

    fun exportArchive(
        libraryBytes: ByteArray?,
        memoriesBytes: ByteArray?,
        photoFiles: List<File>,
        outputStream: OutputStream,
        exportedAtMs: Long = System.currentTimeMillis(),
        audioFiles: List<File> = emptyList(),
        onProgress: (processed: Int, total: Int) -> Unit = { _, _ -> },
    ): ExportSummary {
        val validMedia = photoFiles
            .filter { it.isFile && isAllowedMediaFileName(it.name) }
            .sortedBy { it.name }
        val validAudio = audioFiles
            .filter { it.isFile && isAllowedAudioFileName(it.name) }
            .distinctBy { it.name }
            .sortedBy { it.name }

        val stats = computeStats(libraryBytes, memoriesBytes, validMedia)
        val totalUnits = (if (libraryBytes != null) 1 else 0) +
            (if (memoriesBytes != null) 1 else 0) +
            validMedia.size + validAudio.size + 1 // +1 for manifest.json
        var processed = 0
        var customAudioBytes = 0L
        val recordedFiles = mutableListOf<RecordedFile>()

        onProgress(0, totalUnits)

        val zos = ZipOutputStream(BufferedOutputStream(outputStream, IO_BUFFER_SIZE))
        zos.setLevel(Deflater.BEST_SPEED)
        try {
            if (libraryBytes != null) {
                val rec = writeBytesEntry(zos, ENTRY_LIBRARY, libraryBytes)
                recordedFiles.add(rec)
                processed++
                onProgress(processed, totalUnits)
            }
            if (memoriesBytes != null) {
                val rec = writeBytesEntry(zos, ENTRY_MEMORIES, memoriesBytes)
                recordedFiles.add(rec)
                processed++
                onProgress(processed, totalUnits)
            }
            for (mediaFile in validMedia) {
                val entryPath = USER_PHOTOS_PREFIX + mediaFile.name
                val rec = writeFileEntryStreaming(zos, entryPath, mediaFile)
                recordedFiles.add(rec)
                processed++
                onProgress(processed, totalUnits)
            }
            for (audioFile in validAudio) {
                val entryPath = USER_AUDIO_PREFIX + audioFile.name
                val rec = writeFileEntryStreaming(zos, entryPath, audioFile)
                recordedFiles.add(rec)
                customAudioBytes += rec.size
                processed++
                onProgress(processed, totalUnits)
            }

            val manifest = JSONObject().apply {
                put("schemaVersion", SCHEMA_VERSION)
                put("exportedAtMs", exportedAtMs)
                put("albumCount", stats.albumCount)
                put("photoCount", stats.photoCount)
                put("motionPhotoCount", stats.motionPhotoCount)
                put("whisperCount", stats.whisperCount)
                put("customAudioCount", validAudio.size)
                put("customAudioBytes", customAudioBytes)
                val filesArray = JSONArray()
                for (rec in recordedFiles) {
                    filesArray.put(
                        JSONObject().apply {
                            put("path", rec.path)
                            put("size", rec.size)
                            put("sha256", rec.sha256)
                        },
                    )
                }
                put("files", filesArray)
            }
            val manifestBytes = manifest.toString().toByteArray(StandardCharsets.UTF_8)
            writeBytesEntry(zos, ENTRY_MANIFEST, manifestBytes)
            processed++
            onProgress(processed, totalUnits)
            zos.finish()
            zos.flush()
        } catch (error: BackupException) {
            throw error
        } catch (error: Exception) {
            throw BackupException("io_error", error.message ?: "Failed to write backup archive")
        }

        return ExportSummary(
            albumCount = stats.albumCount,
            photoCount = stats.photoCount,
            motionPhotoCount = stats.motionPhotoCount,
            whisperCount = stats.whisperCount,
            customAudioCount = validAudio.size,
            customAudioBytes = customAudioBytes,
        )
    }

    fun inspectArchive(
        archiveFile: File,
        availableSpaceBytes: Long,
        onProgress: (processed: Int, total: Int) -> Unit = { _, _ -> },
    ): InspectSummary {
        if (!archiveFile.isFile || archiveFile.length() <= 0L) {
            throw BackupException("corrupt_archive", "Backup archive does not exist or is empty")
        }
        val zip = try {
            ZipFile(archiveFile)
        } catch (error: ZipException) {
            throw BackupException("corrupt_archive", "Backup file is not a valid ZIP archive")
        } catch (error: IOException) {
            throw BackupException("corrupt_archive", error.message ?: "Could not open backup archive")
        }

        zip.use { zf ->
            val entries = mutableMapOf<String, ZipEntry>()
            val enumeration = zf.entries()
            var count = 0
            while (enumeration.hasMoreElements()) {
                count++
                if (count > MAX_ARCHIVE_ENTRIES) {
                    throw BackupException("corrupt_archive", "Backup archive exceeds maximum allowed entries")
                }
                val entry = enumeration.nextElement()
                val name = entry.name
                if (entry.isDirectory) {
                    if (!isSafeArchiveDirectoryPath(name)) {
                        throw BackupException("corrupt_archive", "Unsafe directory entry in archive")
                    }
                    continue
                }
                if (!isSafeArchiveEntryPath(name)) {
                    throw BackupException("corrupt_archive", "Unsafe entry path in archive")
                }
                if (entries.containsKey(name)) {
                    throw BackupException("corrupt_archive", "Duplicate entry in archive")
                }
                entries[name] = entry
            }

            val totalSteps = (entries.size + 1).coerceAtLeast(1)
            onProgress(0, totalSteps)

            val manifestEntry = entries[ENTRY_MANIFEST]
                ?: throw BackupException("invalid_manifest", "Missing manifest.json")
            val manifestText = readEntryUtf8(zf, manifestEntry, "invalid_manifest")
            val manifest = try {
                JSONObject(manifestText)
            } catch (_: Exception) {
                throw BackupException("invalid_manifest", "Malformed manifest.json")
            }

            val schemaVersion = manifest.optInt("schemaVersion", -1)
            if (schemaVersion !in 1..SCHEMA_VERSION) {
                throw BackupException("invalid_manifest", "Unsupported backup schemaVersion: $schemaVersion")
            }

            if (!entries.containsKey(ENTRY_LIBRARY) && !entries.containsKey(ENTRY_MEMORIES)) {
                throw BackupException("invalid_manifest", "Backup contains neither library_state.json nor memories_state.json")
            }

            val expectedFiles = parseExpectedFiles(manifest)
            for ((expectedPath, _) in expectedFiles) {
                if (!entries.containsKey(expectedPath)) {
                    throw BackupException("corrupt_archive", "Archive is missing declared file: $expectedPath")
                }
            }

            // 验证状态 JSON 合法并计算估算解压空间（含 user_audio/ 音频体积）
            var estimatedBytes = 0L
            var actualAudioCount = 0
            var actualAudioBytes = 0L
            var processed = 1
            onProgress(processed, totalSteps)

            for ((name, entry) in entries) {
                if (name != ENTRY_MANIFEST) {
                    val zipDeclaredSize = entry.size
                    val manifestDeclaredSize = expectedFiles[name]?.size ?: -1L
                    val effectiveSize = when {
                        zipDeclaredSize >= 0L && manifestDeclaredSize >= 0L -> maxOf(zipDeclaredSize, manifestDeclaredSize)
                        zipDeclaredSize >= 0L -> zipDeclaredSize
                        manifestDeclaredSize >= 0L -> manifestDeclaredSize
                        entry.compressedSize >= 0L -> entry.compressedSize * 2L
                        else -> 0L
                    }
                    if (effectiveSize < 0L || estimatedBytes > Long.MAX_VALUE - effectiveSize) {
                        throw BackupException("corrupt_archive", "Archive size overflow")
                    }
                    estimatedBytes += effectiveSize
                    if (name.startsWith(USER_AUDIO_PREFIX)) {
                        actualAudioCount++
                        actualAudioBytes += effectiveSize
                    }
                }
                processed++
                onProgress(processed, totalSteps)
            }

            val libraryBytes = entries[ENTRY_LIBRARY]?.let { entry ->
                val text = readEntryUtf8(zf, entry, "corrupt_archive")
                try {
                    JSONObject(text)
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Invalid library_state.json")
                }
                text.toByteArray(StandardCharsets.UTF_8)
            }
            val memoriesBytes = entries[ENTRY_MEMORIES]?.let { entry ->
                val text = readEntryUtf8(zf, entry, "corrupt_archive")
                try {
                    JSONObject(text)
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Invalid memories_state.json")
                }
                text.toByteArray(StandardCharsets.UTF_8)
            }

            val requiredSpace = if (estimatedBytes > Long.MAX_VALUE - SPACE_SAFETY_MARGIN_BYTES) {
                Long.MAX_VALUE
            } else {
                estimatedBytes + SPACE_SAFETY_MARGIN_BYTES
            }
            if (availableSpaceBytes < requiredSpace) {
                throw BackupException("insufficient_space", "Insufficient storage space to restore backup")
            }

            val fallbackStats = computeStatsFromEntryNames(libraryBytes, memoriesBytes, entries.keys)
            val albumCount = manifest.optInt("albumCount", fallbackStats.albumCount).coerceAtLeast(0)
            val photoCount = manifest.optInt("photoCount", fallbackStats.photoCount).coerceAtLeast(0)
            val motionPhotoCount = manifest.optInt("motionPhotoCount", fallbackStats.motionPhotoCount).coerceAtLeast(0)
            val whisperCount = manifest.optInt("whisperCount", fallbackStats.whisperCount).coerceAtLeast(0)
            val exportedAtMs = manifest.optLong("exportedAtMs", 0L).coerceAtLeast(0L)
            val customAudioCount = if (manifest.has("customAudioCount") && !manifest.isNull("customAudioCount")) {
                manifest.optInt("customAudioCount", actualAudioCount).coerceAtLeast(0)
            } else {
                actualAudioCount
            }
            val customAudioBytes = if (manifest.has("customAudioBytes") && !manifest.isNull("customAudioBytes")) {
                manifest.optLong("customAudioBytes", actualAudioBytes).coerceAtLeast(0L)
            } else {
                actualAudioBytes
            }

            return InspectSummary(
                albumCount = albumCount,
                photoCount = photoCount,
                motionPhotoCount = motionPhotoCount,
                whisperCount = whisperCount,
                exportedAtMs = exportedAtMs,
                estimatedBytes = estimatedBytes,
                customAudioCount = customAudioCount,
                customAudioBytes = customAudioBytes,
            )
        }
    }

    fun commitRestoreArchive(
        archiveFile: File,
        filesDir: File,
        sandboxDir: File,
        rollbackDir: File,
        availableSpaceBytes: Long,
        imageValidator: (File) -> Boolean,
        videoValidator: (File) -> Boolean = ::isReadableMotionVideoFile,
        audioValidator: (File) -> Boolean = ::isReadableAudioFile,
        runExclusiveSwap: (() -> Unit) -> Unit = { it() },
        onProgress: (processed: Int, total: Int) -> Unit = { _, _ -> },
        onBeforeFinalizeSwap: (() -> Unit)? = null,
    ) {
        // 先复用全量包体、白名单路径、manifest 与空间校验。
        inspectArchive(
            archiveFile = archiveFile,
            availableSpaceBytes = availableSpaceBytes,
            onProgress = { p, t ->
                if (t > 0) {
                    onProgress((p * 10 / t).coerceIn(0, 10), 100)
                }
            },
        )

        if (sandboxDir.exists()) sandboxDir.deleteRecursively()
        val sandboxPhotosDir = File(sandboxDir, "user_photos")
        val sandboxAudioDir = File(sandboxDir, "user_audio")
        if ((!sandboxPhotosDir.mkdirs() && !sandboxPhotosDir.isDirectory) ||
            (!sandboxAudioDir.mkdirs() && !sandboxAudioDir.isDirectory)
        ) {
            throw BackupException("io_error", "Could not create restore sandbox directory")
        }

        try {
            val sandboxCanonicalPrefix = sandboxDir.canonicalPath + File.separator
            val zip = try {
                ZipFile(archiveFile)
            } catch (_: Exception) {
                throw BackupException("corrupt_archive", "Could not reopen staged backup archive")
            }

            zip.use { zf ->
                val manifestEntry = zf.getEntry(ENTRY_MANIFEST)
                    ?: throw BackupException("invalid_manifest", "Missing manifest.json")
                val manifest = try {
                    JSONObject(readEntryUtf8(zf, manifestEntry, "invalid_manifest"))
                } catch (_: Exception) {
                    throw BackupException("invalid_manifest", "Malformed manifest.json")
                }
                val expectedFiles = parseExpectedFiles(manifest)

                val dataEntries = mutableListOf<ZipEntry>()
                val enumeration = zf.entries()
                while (enumeration.hasMoreElements()) {
                    val entry = enumeration.nextElement()
                    if (entry.isDirectory) {
                        if (!isSafeArchiveDirectoryPath(entry.name)) {
                            throw BackupException("corrupt_archive", "Unsafe directory entry")
                        }
                        continue
                    }
                    if (!isSafeArchiveEntryPath(entry.name)) {
                        throw BackupException("corrupt_archive", "Unsafe archive entry path")
                    }
                    if (entry.name != ENTRY_MANIFEST) {
                        dataEntries.add(entry)
                    }
                }

                val totalSteps = (dataEntries.size + 2).coerceAtLeast(1)
                var processed = 0
                var totalExtractedBytes = 0L
                val maxExtractableBytes = (availableSpaceBytes - SPACE_SAFETY_MARGIN_BYTES).coerceAtLeast(0L)
                val emitRestoreStep = { step: Int ->
                    onProgress((10 + (step * 90 / totalSteps)).coerceIn(10, 100), 100)
                }
                emitRestoreStep(0)

                for (entry in dataEntries) {
                    val outFile = File(sandboxDir, entry.name)
                    if (!outFile.canonicalPath.startsWith(sandboxCanonicalPrefix)) {
                        throw BackupException("corrupt_archive", "Zip Slip blocked during extraction")
                    }
                    outFile.parentFile?.mkdirs()

                    val (written, actualSha256) = extractEntryAndHash(
                        zf = zf,
                        entry = entry,
                        destFile = outFile,
                        remainingBudget = maxExtractableBytes - totalExtractedBytes,
                    )
                    totalExtractedBytes += written

                    val expected = expectedFiles[entry.name]
                    if (expected != null) {
                        if (expected.size != null && expected.size >= 0L && written != expected.size) {
                            throw BackupException("checksum_mismatch", "File size mismatch for ${entry.name}")
                        }
                        if (!expected.sha256.isNullOrBlank() &&
                            !actualSha256.equals(expected.sha256, ignoreCase = true)
                        ) {
                            throw BackupException("checksum_mismatch", "SHA-256 mismatch for ${entry.name}")
                        }
                    }

                    processed++
                    emitRestoreStep(processed)
                }

                // 校验所有解压后的 JSON 与媒体文件可读性
                val sandboxLibrary = File(sandboxDir, ENTRY_LIBRARY)
                val sandboxMemories = File(sandboxDir, ENTRY_MEMORIES)
                if (sandboxLibrary.isFile) {
                    val rawLib = sandboxLibrary.readText(StandardCharsets.UTF_8)
                    val remapped = try {
                        remapLibraryStateJson(
                            rawJson = rawLib,
                            targetPhotosDir = File(filesDir, "user_photos"),
                            sandboxPhotosDir = sandboxPhotosDir,
                            targetAudioDir = File(filesDir, "user_audio"),
                            sandboxAudioDir = sandboxAudioDir,
                        )
                    } catch (_: Exception) {
                        throw BackupException("corrupt_archive", "Invalid library_state.json")
                    }
                    writeTextSynced(sandboxLibrary, remapped)
                    try {
                        JSONObject(sandboxLibrary.readText(StandardCharsets.UTF_8))
                    } catch (_: Exception) {
                        throw BackupException("corrupt_archive", "Remapped library_state.json failed validation")
                    }
                }
                if (sandboxMemories.isFile) {
                    try {
                        JSONObject(sandboxMemories.readText(StandardCharsets.UTF_8))
                    } catch (_: Exception) {
                        throw BackupException("corrupt_archive", "Invalid memories_state.json")
                    }
                }

                val extractedMedia = sandboxPhotosDir.listFiles()?.filter { it.isFile } ?: emptyList()
                for (media in extractedMedia) {
                    when {
                        media.name.endsWith(".photo") -> {
                            if (!imageValidator(media)) {
                                throw BackupException("unreadable_media", "Unreadable photo in archive: ${media.name}")
                            }
                        }
                        media.name.endsWith(".motion.mp4") -> {
                            if (!videoValidator(media)) {
                                throw BackupException("unreadable_media", "Unreadable motion video in archive: ${media.name}")
                            }
                        }
                        else -> throw BackupException("corrupt_archive", "Unexpected media file: ${media.name}")
                    }
                }
                val extractedAudio = sandboxAudioDir.listFiles()?.filter { it.isFile } ?: emptyList()
                for (audio in extractedAudio) {
                    if (!isAllowedAudioFileName(audio.name)) {
                        throw BackupException("corrupt_archive", "Unexpected audio file: ${audio.name}")
                    }
                    if (!audioValidator(audio)) {
                        throw BackupException("unreadable_media", "Unreadable audio in archive: ${audio.name}")
                    }
                }
                processed++
                emitRestoreStep(processed)

                // 最终原子切换阶段：串行在 storageExecutor 上执行，任何失败立即完整回滚旧数据
                runExclusiveSwap {
                    performAtomicSwapWithRollback(
                        filesDir = filesDir,
                        sandboxDir = sandboxDir,
                        rollbackDir = rollbackDir,
                        onBeforeFinalizeSwap = onBeforeFinalizeSwap,
                    )
                }

                processed++
                emitRestoreStep(processed)
            }
        } finally {
            sandboxDir.deleteRecursively()
        }
    }

    /**
     * 将 `library_state.json` 中指向私有 `user_photos/` 与 `user_audio/` 的路径前缀
     * 重映射为当前设备的 `targetPhotosDir` 与 `targetAudioDir`（兼容 V6.1 无音频旧档）。
     */
    fun remapLibraryStateJson(
        rawJson: String,
        targetPhotosDir: File,
        sandboxPhotosDir: File? = null,
        targetAudioDir: File = File(targetPhotosDir.parentFile ?: targetPhotosDir, "user_audio"),
        sandboxAudioDir: File? = null,
    ): String {
        val root = JSONObject(rawJson)
        val albums = root.optJSONArray("albums")
        if (albums != null) {
            for (i in 0 until albums.length()) {
                val album = albums.optJSONObject(i) ?: continue
                if (album.has("bgmPath") && !album.isNull("bgmPath")) {
                    val bgmPath = album.optString("bgmPath", "")
                    if (bgmPath.isNotEmpty()) {
                        val remappedBgm = remapPrivateAudioPath(bgmPath, targetAudioDir, sandboxAudioDir)
                        if (remappedBgm != bgmPath) {
                            album.put("bgmPath", remappedBgm)
                        }
                    }
                }
                val photos = album.optJSONArray("photos") ?: continue
                for (j in 0 until photos.length()) {
                    val photo = photos.optJSONObject(j) ?: continue
                    val assetPath = photo.optString("assetPath", "")
                    if (assetPath.isNotEmpty()) {
                        val remappedAsset = remapPrivateMediaPath(assetPath, targetPhotosDir, sandboxPhotosDir)
                        if (remappedAsset != assetPath) {
                            photo.put("assetPath", remappedAsset)
                        }
                    }
                    if (photo.has("motionVideoPath") && !photo.isNull("motionVideoPath")) {
                        val motionPath = photo.optString("motionVideoPath", "")
                        if (motionPath.isNotEmpty()) {
                            val remappedVideo = remapPrivateMediaPath(motionPath, targetPhotosDir, sandboxPhotosDir)
                            if (remappedVideo != motionPath) {
                                photo.put("motionVideoPath", remappedVideo)
                            }
                        }
                    }
                }
            }
        }

        val pendingDeletions = root.optJSONArray("pendingFileDeletions")
        if (pendingDeletions != null) {
            val remapped = JSONArray()
            for (i in 0 until pendingDeletions.length()) {
                val item = pendingDeletions.optString(i, "")
                if (item.isNotEmpty()) {
                    val remappedPath = remapAnyPrivatePath(
                        rawPath = item,
                        targetPhotosDir = targetPhotosDir,
                        sandboxPhotosDir = sandboxPhotosDir,
                        targetAudioDir = targetAudioDir,
                        sandboxAudioDir = sandboxAudioDir,
                    )
                    remapped.put(remappedPath)
                }
            }
            root.put("pendingFileDeletions", remapped)
        }

        val pendingCleanups = root.optJSONArray("pendingInteractionCleanups")
        if (pendingCleanups != null) {
            for (i in 0 until pendingCleanups.length()) {
                val entry = pendingCleanups.optJSONObject(i) ?: continue
                val path = entry.optString("path", "")
                if (path.isNotEmpty()) {
                    entry.put(
                        "path",
                        remapAnyPrivatePath(
                            rawPath = path,
                            targetPhotosDir = targetPhotosDir,
                            sandboxPhotosDir = sandboxPhotosDir,
                            targetAudioDir = targetAudioDir,
                            sandboxAudioDir = sandboxAudioDir,
                        ),
                    )
                }
            }
        }

        return root.toString()
    }

    private fun remapAnyPrivatePath(
        rawPath: String,
        targetPhotosDir: File,
        sandboxPhotosDir: File?,
        targetAudioDir: File,
        sandboxAudioDir: File?,
    ): String {
        val audioMapped = remapPrivateAudioPath(rawPath, targetAudioDir, sandboxAudioDir)
        if (audioMapped != rawPath) return audioMapped
        return remapPrivateMediaPath(rawPath, targetPhotosDir, sandboxPhotosDir)
    }

    fun remapPrivateAudioPath(
        rawPath: String,
        targetAudioDir: File,
        sandboxAudioDir: File? = null,
    ): String {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty() || trimmed.startsWith("assets/")) return rawPath
        val normalized = trimmed.replace('\\', '/')
        val marker = "/$USER_AUDIO_PREFIX"
        val fileName = when {
            normalized.contains(marker) -> normalized.substringAfterLast(marker)
            normalized.startsWith(USER_AUDIO_PREFIX) -> normalized.removePrefix(USER_AUDIO_PREFIX)
            else -> {
                val tail = normalized.substringAfterLast('/')
                if (sandboxAudioDir != null && isAllowedAudioFileName(tail) && File(sandboxAudioDir, tail).isFile) {
                    tail
                } else {
                    return rawPath
                }
            }
        }
        if (!isAllowedAudioFileName(fileName)) return rawPath
        return File(targetAudioDir, fileName).absolutePath
    }

    fun isReadableAudioFile(file: File): Boolean =
        file.isFile && file.length() > 0L && file.canRead()

    fun remapPrivateMediaPath(
        rawPath: String,
        targetPhotosDir: File,
        sandboxPhotosDir: File? = null,
    ): String {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty() || trimmed.startsWith("assets/")) return rawPath
        val normalized = trimmed.replace('\\', '/')
        val marker = "/$USER_PHOTOS_PREFIX"
        val fileName = when {
            normalized.contains(marker) -> normalized.substringAfterLast(marker)
            normalized.startsWith(USER_PHOTOS_PREFIX) -> normalized.removePrefix(USER_PHOTOS_PREFIX)
            else -> {
                val tail = normalized.substringAfterLast('/')
                if (sandboxPhotosDir != null && isAllowedMediaFileName(tail) && File(sandboxPhotosDir, tail).isFile) {
                    tail
                } else {
                    return rawPath
                }
            }
        }
        if (!isAllowedMediaFileName(fileName)) return rawPath
        return File(targetPhotosDir, fileName).absolutePath
    }

    fun copyStreamWithBudget(
        source: InputStream,
        destFile: File,
        maxBytes: Long,
        onBytesCopied: (copiedBytes: Long) -> Unit = {},
    ): Long {
        if (maxBytes <= 0L) {
            throw BackupException("insufficient_space", "Not enough cache space to stage archive")
        }
        var copiedBytes = 0L
        var lastReportedBytes = 0L
        FileOutputStream(destFile).use { out ->
            val buffer = ByteArray(IO_BUFFER_SIZE)
            while (true) {
                val read = source.read(buffer)
                if (read <= 0) break
                copiedBytes += read.toLong()
                if (copiedBytes > maxBytes) {
                    throw BackupException("insufficient_space", "Backup archive exceeded available staging space budget")
                }
                out.write(buffer, 0, read)
                if (copiedBytes - lastReportedBytes >= 128L * 1024L) {
                    lastReportedBytes = copiedBytes
                    onBytesCopied(copiedBytes)
                }
            }
            out.flush()
        }
        if (copiedBytes != lastReportedBytes) {
            onBytesCopied(copiedBytes)
        }
        return copiedBytes
    }

    fun isReadableMotionVideoFile(file: File): Boolean {
        if (!file.isFile || file.length() < 32L || !file.canRead()) return false
        return try {
            FileInputStream(file).use { input ->
                val header = ByteArray(12)
                var read = 0
                while (read < header.size) {
                    val n = input.read(header, read, header.size - read)
                    if (n <= 0) return false
                    read += n
                }
                header[4] == 'f'.code.toByte() &&
                    header[5] == 't'.code.toByte() &&
                    header[6] == 'y'.code.toByte() &&
                    header[7] == 'p'.code.toByte()
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun performAtomicSwapWithRollback(
        filesDir: File,
        sandboxDir: File,
        rollbackDir: File,
        onBeforeFinalizeSwap: (() -> Unit)?,
    ) {
        if (rollbackDir.exists()) rollbackDir.deleteRecursively()
        if (!rollbackDir.mkdirs() && !rollbackDir.isDirectory) {
            throw BackupException("io_error", "Could not create rollback directory")
        }

        val liveLibrary = File(filesDir, ENTRY_LIBRARY)
        val liveLibraryBak = File(filesDir, "$ENTRY_LIBRARY.bak")
        val liveMemories = File(filesDir, ENTRY_MEMORIES)
        val liveMemoriesBak = File(filesDir, "$ENTRY_MEMORIES.bak")
        val livePhotos = File(filesDir, "user_photos")
        val liveAudio = File(filesDir, "user_audio")

        val rbLibrary = File(rollbackDir, ENTRY_LIBRARY)
        val rbLibraryBak = File(rollbackDir, "$ENTRY_LIBRARY.bak")
        val rbMemories = File(rollbackDir, ENTRY_MEMORIES)
        val rbMemoriesBak = File(rollbackDir, "$ENTRY_MEMORIES.bak")
        val rbPhotos = File(rollbackDir, "user_photos")
        val rbAudio = File(rollbackDir, "user_audio")

        val newLibrary = File(sandboxDir, ENTRY_LIBRARY)
        val newMemories = File(sandboxDir, ENTRY_MEMORIES)
        val newPhotos = File(sandboxDir, "user_photos")
        val newAudio = File(sandboxDir, "user_audio")

        var backedUpLibrary = false
        var backedUpLibraryBak = false
        var backedUpMemories = false
        var backedUpMemoriesBak = false
        var backedUpPhotos = false
        var backedUpAudio = false

        try {
            // 1. 先将现有线上文件与目录安全移入 rollbackDir
            if (liveLibrary.exists()) {
                moveReplace(liveLibrary, rbLibrary)
                backedUpLibrary = true
            }
            if (liveLibraryBak.exists()) {
                moveReplace(liveLibraryBak, rbLibraryBak)
                backedUpLibraryBak = true
            }
            if (liveMemories.exists()) {
                moveReplace(liveMemories, rbMemories)
                backedUpMemories = true
            }
            if (liveMemoriesBak.exists()) {
                moveReplace(liveMemoriesBak, rbMemoriesBak)
                backedUpMemoriesBak = true
            }
            if (livePhotos.exists()) {
                moveReplace(livePhotos, rbPhotos)
                backedUpPhotos = true
            }
            if (liveAudio.exists()) {
                moveReplace(liveAudio, rbAudio)
                backedUpAudio = true
            }

            // 2. 原子移入已校验的新文件
            if (newLibrary.isFile) {
                moveReplace(newLibrary, liveLibrary)
            }
            if (newMemories.isFile) {
                moveReplace(newMemories, liveMemories)
            }

            // 测试钩子：允许单测在切换中途注入异常以验证完整回滚
            onBeforeFinalizeSwap?.invoke()

            if (newPhotos.isDirectory) {
                moveReplace(newPhotos, livePhotos)
            } else {
                livePhotos.mkdirs()
            }
            if (newAudio.isDirectory) {
                moveReplace(newAudio, liveAudio)
            } else {
                liveAudio.mkdirs()
            }

            // 切换成功，清理回滚快照
            rollbackDir.deleteRecursively()
        } catch (error: Throwable) {
            // 完整回滚：清除可能已移入的新文件并原样还原 rollbackDir 中的旧数据
            try { liveLibrary.delete() } catch (_: Exception) {}
            try { liveLibraryBak.delete() } catch (_: Exception) {}
            try { liveMemories.delete() } catch (_: Exception) {}
            try { liveMemoriesBak.delete() } catch (_: Exception) {}
            try { livePhotos.deleteRecursively() } catch (_: Exception) {}
            try { liveAudio.deleteRecursively() } catch (_: Exception) {}

            if (backedUpLibrary && rbLibrary.exists()) {
                try { moveReplace(rbLibrary, liveLibrary) } catch (_: Exception) {}
            }
            if (backedUpLibraryBak && rbLibraryBak.exists()) {
                try { moveReplace(rbLibraryBak, liveLibraryBak) } catch (_: Exception) {}
            }
            if (backedUpMemories && rbMemories.exists()) {
                try { moveReplace(rbMemories, liveMemories) } catch (_: Exception) {}
            }
            if (backedUpMemoriesBak && rbMemoriesBak.exists()) {
                try { moveReplace(rbMemoriesBak, liveMemoriesBak) } catch (_: Exception) {}
            }
            if (backedUpPhotos && rbPhotos.exists()) {
                try { moveReplace(rbPhotos, livePhotos) } catch (_: Exception) {}
            } else if (!livePhotos.exists()) {
                try { livePhotos.mkdirs() } catch (_: Exception) {}
            }
            if (backedUpAudio && rbAudio.exists()) {
                try { moveReplace(rbAudio, liveAudio) } catch (_: Exception) {}
            } else if (!liveAudio.exists()) {
                try { liveAudio.mkdirs() } catch (_: Exception) {}
            }
            try { rollbackDir.deleteRecursively() } catch (_: Exception) {}

            if (error is BackupException) throw error
            throw BackupException("io_error", error.message ?: "Atomic restore swap failed and rolled back")
        }
    }

    private fun moveReplace(source: File, target: File) {
        if (target.exists()) {
            if (target.isDirectory) target.deleteRecursively() else target.delete()
        }
        target.parentFile?.mkdirs()
        if (source.renameTo(target)) return
        // 跨挂载点/特殊文件系统回退：先完整复制再删除源
        if (source.isDirectory) {
            if (!source.copyRecursively(target, overwrite = true)) {
                throw IOException("Failed to move directory ${source.name}")
            }
            source.deleteRecursively()
        } else {
            source.copyTo(target, overwrite = true)
            if (!source.delete()) {
                throw IOException("Failed to remove source after copy: ${source.name}")
            }
        }
    }

    private fun parseExpectedFiles(manifest: JSONObject): Map<String, ExpectedFile> {
        val result = LinkedHashMap<String, ExpectedFile>()
        val files = manifest.optJSONArray("files") ?: return result
        for (i in 0 until files.length()) {
            val item = files.optJSONObject(i)
                ?: throw BackupException("invalid_manifest", "Invalid manifest files entry")
            val path = item.optString("path", "").trim()
            if (!isSafeArchiveEntryPath(path) || path == ENTRY_MANIFEST) {
                throw BackupException("invalid_manifest", "Unsafe or invalid path in manifest: $path")
            }
            val size = if (item.has("size") && !item.isNull("size")) item.optLong("size", -1L) else null
            if (size != null && size < 0L) {
                throw BackupException("invalid_manifest", "Negative file size in manifest: $path")
            }
            val sha256 = item.optString("sha256", "").trim().takeIf { it.isNotEmpty() }
            result[path] = ExpectedFile(path = path, size = size, sha256 = sha256)
        }
        return result
    }

    private fun writeBytesEntry(zos: ZipOutputStream, entryName: String, bytes: ByteArray): RecordedFile {
        val entry = ZipEntry(entryName)
        zos.putNextEntry(entry)
        zos.write(bytes)
        zos.closeEntry()
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return RecordedFile(
            path = entryName,
            size = bytes.size.toLong(),
            sha256 = toHex(digest),
        )
    }

    private fun writeFileEntryStreaming(zos: ZipOutputStream, entryName: String, file: File): RecordedFile {
        val entry = ZipEntry(entryName)
        zos.putNextEntry(entry)
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(IO_BUFFER_SIZE)
        var total = 0L
        BufferedInputStream(FileInputStream(file), IO_BUFFER_SIZE).use { input ->
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                zos.write(buffer, 0, read)
                digest.update(buffer, 0, read)
                total += read.toLong()
            }
        }
        zos.closeEntry()
        return RecordedFile(
            path = entryName,
            size = total,
            sha256 = toHex(digest.digest()),
        )
    }

    private fun extractEntryAndHash(
        zf: ZipFile,
        entry: ZipEntry,
        destFile: File,
        remainingBudget: Long,
    ): Pair<Long, String> {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(IO_BUFFER_SIZE)
        var written = 0L
        zf.getInputStream(entry).use { input ->
            FileOutputStream(destFile).use { out ->
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    written += read.toLong()
                    if (written > remainingBudget) {
                        throw BackupException("insufficient_space", "Archive extraction exceeded available storage budget")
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
        }
        return written to toHex(digest.digest())
    }

    private fun readEntryUtf8(zf: ZipFile, entry: ZipEntry, errorCode: String): String {
        val maxJsonBytes = 64L * 1024L * 1024L
        if (entry.size > maxJsonBytes) {
            throw BackupException(errorCode, "JSON entry exceeds size limit")
        }
        return try {
            zf.getInputStream(entry).use { input ->
                val out = java.io.ByteArrayOutputStream()
                val buf = ByteArray(8192)
                var total = 0L
                while (true) {
                    val read = input.read(buf)
                    if (read <= 0) break
                    total += read.toLong()
                    if (total > maxJsonBytes) {
                        throw BackupException(errorCode, "JSON entry exceeds size limit")
                    }
                    out.write(buf, 0, read)
                }
                out.toString(StandardCharsets.UTF_8.name())
            }
        } catch (error: BackupException) {
            throw error
        } catch (_: Exception) {
            throw BackupException(errorCode, "Could not read ${entry.name}")
        }
    }

    private fun writeTextSynced(file: File, content: String) {
        FileOutputStream(file).use { out ->
            out.write(content.toByteArray(StandardCharsets.UTF_8))
            out.flush()
            try {
                out.fd.sync()
            } catch (_: Exception) {
            }
        }
    }

    private fun computeStats(
        libraryBytes: ByteArray?,
        memoriesBytes: ByteArray?,
        mediaFiles: List<File>,
    ): StateStats {
        val entryNames = mediaFiles.map { USER_PHOTOS_PREFIX + it.name }.toSet()
        return computeStatsFromEntryNames(libraryBytes, memoriesBytes, entryNames)
    }

    private fun computeStatsFromEntryNames(
        libraryBytes: ByteArray?,
        memoriesBytes: ByteArray?,
        entryNames: Set<String>,
    ): StateStats {
        var albumCount = 0
        var photoCount = 0
        var motionPhotoCount = 0
        var whisperCount = 0

        if (libraryBytes != null) {
            try {
                val lib = JSONObject(String(libraryBytes, StandardCharsets.UTF_8))
                val albums = lib.optJSONArray("albums")
                if (albums != null) {
                    albumCount = albums.length()
                    for (i in 0 until albums.length()) {
                        val album = albums.optJSONObject(i) ?: continue
                        val photos = album.optJSONArray("photos") ?: continue
                        photoCount += photos.length()
                        for (j in 0 until photos.length()) {
                            val photo = photos.optJSONObject(j) ?: continue
                            val mediaType = photo.optString("mediaType", "").trim()
                            if (mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO ||
                                mediaType == MotionPhotoParser.MEDIA_TYPE_ANIMATED_GIF ||
                                mediaType == MotionPhotoParser.MEDIA_TYPE_ANIMATED_WEBP
                            ) {
                                motionPhotoCount++
                            }
                        }
                    }
                }
            } catch (_: Exception) {
            }
        } else {
            photoCount = entryNames.count { it.startsWith(USER_PHOTOS_PREFIX) && it.endsWith(".photo") }
            motionPhotoCount = entryNames.count { it.startsWith(USER_PHOTOS_PREFIX) && it.endsWith(".motion.mp4") }
        }

        if (memoriesBytes != null) {
            try {
                val mem = JSONObject(String(memoriesBytes, StandardCharsets.UTF_8))
                val whispers = mem.optJSONObject("whispers")
                if (whispers != null) {
                    val keys = whispers.keys()
                    while (keys.hasNext()) {
                        val key = keys.next()
                        val list = whispers.optJSONArray(key)
                        if (list != null) {
                            whisperCount += list.length()
                        }
                    }
                }
            } catch (_: Exception) {
            }
        }

        return StateStats(
            albumCount = albumCount,
            photoCount = photoCount,
            motionPhotoCount = motionPhotoCount,
            whisperCount = whisperCount,
        )
    }

    private fun toHex(bytes: ByteArray): String {
        val hex = CharArray(bytes.size * 2)
        val digits = "0123456789abcdef"
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            hex[i * 2] = digits[v ushr 4]
            hex[i * 2 + 1] = digits[v and 0x0F]
        }
        return String(hex)
    }
}

/**
 * Android 原生整库离线备份与恢复控制器：
 * - 独立后台单线程 `backupExecutor` 处理流式打包、校验与解压，绝不阻塞主线程或 `storageExecutor`；
 * - 仅在最终快照读取与原子切换瞬间借由 `storageExecutor` 串行执行以保证并发写盘安全；
 * - 通过 SAF (`ACTION_CREATE_DOCUMENT` / `ACTION_OPEN_DOCUMENT`) 实现零额外存储权限跨设备导入导出。
 */
internal class BackupArchiveController(
    private val activity: Activity,
    private val storageExecutor: ExecutorService,
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/backup"
        const val EVENT_CHANNEL = "couple_photo_prototype/backup_progress"
        const val EXPORT_REQUEST = 4201
        const val INSPECT_REQUEST = 4202

        private const val STAGING_EXPIRE_MS = 24L * 60L * 60L * 1000L
        private val backupExecutor = ThreadPoolExecutor(1, 1, 0L, TimeUnit.SECONDS, ArrayBlockingQueue(4))
        private val mainHandler = Handler(Looper.getMainLooper())
    }

    private data class ExportSnapshot(
        val libraryBytes: ByteArray?,
        val memoriesBytes: ByteArray?,
        val mediaFiles: List<File>,
        val audioFiles: List<File>,
    )

    private val filesDir: File by lazy { activity.filesDir }
    private val photosDir: File by lazy { File(filesDir, "user_photos").apply { mkdirs() } }
    private val audioDir: File by lazy { File(filesDir, "user_audio").apply { mkdirs() } }
    private val stagingDir: File by lazy { File(activity.cacheDir, "backup_staging").apply { mkdirs() } }
    private val restoreTmpRoot: File by lazy { File(filesDir, "backup_restore_tmp").apply { mkdirs() } }
    private val rollbackTmpRoot: File by lazy { File(filesDir, "backup_rollback_tmp").apply { mkdirs() } }

    private val busy = AtomicBoolean(false)
    @Volatile
    private var runningInBackground = false
    @Volatile
    private var pendingRequestCode: Int? = null
    @Volatile
    private var pendingResult: MethodChannel.Result? = null
    @Volatile
    private var pendingToken: String? = null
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
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        pendingResumeCheck = null
    }

    fun onHostResumed() = scheduleResumeRecoveryIfEligible()

    fun onHostWindowFocusGained() = scheduleResumeRecoveryIfEligible()

    private fun scheduleResumeRecoveryIfEligible() {
        val token = pendingToken ?: return
        if (pendingRequestCode == null || pendingResult == null || !isFullscreenHostFocused()) return
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        val check = Runnable {
            pendingResumeCheck = null
            if (!isFullscreenHostFocused()) return@Runnable
            if (pendingToken == token) {
                val callback = pendingResult
                pendingResult = null
                pendingRequestCode = null
                pendingToken = null
                busy.set(false)
                if (callback != null) {
                    ErrorClassifier.DiagnosticRing.record("backup", "resume_recover", ErrorClassifier.CODE_CANCELLED)
                    callback.success(mapOf("status" to "cancelled"))
                }
            }
        }
        pendingResumeCheck = check
        mainHandler.postDelayed(check, 1200L)
    }

    private fun reclaimStaleAwaitingIfPossible() {
        if (!busy.get() || runningInBackground || pendingToken == null) return
        if (!activity.hasWindowFocus()) return
        onHostPaused()
        val callback = pendingResult
        pendingResult = null
        pendingRequestCode = null
        pendingToken = null
        busy.set(false)
        if (callback != null) {
            ErrorClassifier.DiagnosticRing.record("backup", "stale_reclaim", ErrorClassifier.CODE_CANCELLED)
            callback.success(mapOf("status" to "cancelled"))
        }
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "exportBackup" -> launchExport(result)
            "inspectBackup" -> launchInspect(result)
            "commitRestore" -> commitRestore(call.argument<String>("sessionId"), result)
            "cancelRestore" -> cancelRestore(call.argument<String>("sessionId"), result)
            else -> result.notImplemented()
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != EXPORT_REQUEST && requestCode != INSPECT_REQUEST) return false
        onHostPaused()
        val expected = pendingRequestCode
        val callback = pendingResult
        if (expected != requestCode || callback == null) return true
        pendingRequestCode = null
        pendingResult = null
        pendingToken = null

        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            busy.set(false)
            callback.success(mapOf("status" to "cancelled"))
            return true
        }

        runningInBackground = true
        try {
            backupExecutor.execute {
                try {
                    if (requestCode == EXPORT_REQUEST) {
                        runExportTask(uri, callback)
                    } else {
                        runInspectTask(uri, callback)
                    }
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("backup", "activity_task", code)
                    postResult(callback, mapOf("status" to "failure", "errorCode" to code))
                } finally {
                    runningInBackground = false
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            runningInBackground = false
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "activity_result", ErrorClassifier.CODE_BUSY)
            callback.success(mapOf("status" to "failure", "errorCode" to "busy"))
        } catch (t: Throwable) {
            runningInBackground = false
            busy.set(false)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "activity_submit", code)
            callback.success(mapOf("status" to "failure", "errorCode" to code))
        }
        return true
    }

    fun dispose() {
        onHostPaused()
        progressSink = null
        progressSinkToken = null
        val callback = pendingResult
        pendingResult = null
        pendingRequestCode = null
        pendingToken = null
        if (callback != null) {
            busy.set(false)
            mainHandler.post {
                callback.success(mapOf("status" to "cancelled"))
            }
        }
    }

    private fun launchExport(result: MethodChannel.Result) {
        reclaimStaleAwaitingIfPossible()
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "export", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        val dateStamp = SimpleDateFormat("yyyyMMdd", Locale.US).format(Date())
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "application/octet-stream"
            putExtra(Intent.EXTRA_TITLE, "withyou-backup-$dateStamp.withyou")
        }
        pendingToken = UUID.randomUUID().toString()
        pendingRequestCode = EXPORT_REQUEST
        pendingResult = result
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, EXPORT_REQUEST)
        } catch (error: Exception) {
            pendingToken = null
            pendingRequestCode = null
            pendingResult = null
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "launch_export", ErrorClassifier.classify(error))
            result.success(mapOf("status" to "failure", "errorCode" to "io_error"))
        }
    }

    private fun launchInspect(result: MethodChannel.Result) {
        reclaimStaleAwaitingIfPossible()
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        pendingToken = UUID.randomUUID().toString()
        pendingRequestCode = INSPECT_REQUEST
        pendingResult = result
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, INSPECT_REQUEST)
        } catch (error: Exception) {
            pendingToken = null
            pendingRequestCode = null
            pendingResult = null
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "launch_inspect", ErrorClassifier.classify(error))
            result.success(mapOf("status" to "failure", "errorCode" to "io_error"))
        }
    }

    private fun commitRestore(rawSessionId: String?, result: MethodChannel.Result) {
        val sessionId = rawSessionId?.trim()
        if (sessionId.isNullOrEmpty() || !isValidUuid(sessionId)) {
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", "invalid_session")
            result.success(mapOf("status" to "failure", "errorCode" to "invalid_session"))
            return
        }
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        try {
            backupExecutor.execute {
                try {
                    val staged = File(stagingDir, "$sessionId.withyou")
                    if (!staged.isFile) {
                        ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", "invalid_session")
                        postResult(result, mapOf("status" to "failure", "errorCode" to "invalid_session"))
                        return@execute
                    }
                    val sandboxDir = File(restoreTmpRoot, sessionId)
                    val rollbackDir = File(rollbackTmpRoot, sessionId)
                    BackupArchiveEngine.commitRestoreArchive(
                        archiveFile = staged,
                        filesDir = filesDir,
                        sandboxDir = sandboxDir,
                        rollbackDir = rollbackDir,
                        availableSpaceBytes = filesDir.usableSpace,
                        imageValidator = ::isDecodableImageFile,
                        videoValidator = BackupArchiveEngine::isReadableMotionVideoFile,
                        audioValidator = BackupArchiveEngine::isReadableAudioFile,
                        runExclusiveSwap = { swapBlock ->
                            storageExecutor.submit(swapBlock).get()
                        },
                        onProgress = { processed, total ->
                            emitProgress("restore", processed, total)
                        },
                    )
                    staged.delete()
                    ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", "ok")
                    postResult(result, mapOf("status" to "success"))
                } catch (error: BackupArchiveEngine.BackupException) {
                    ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", error.errorCode)
                    postResult(result, mapOf("status" to "failure", "errorCode" to error.errorCode))
                } catch (t: Throwable) {
                    val cause = t.cause
                    val code = if (cause is BackupArchiveEngine.BackupException) {
                        cause.errorCode
                    } else {
                        ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    }
                    ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", code)
                    postResult(result, mapOf("status" to "failure", "errorCode" to code))
                } finally {
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
        } catch (t: Throwable) {
            busy.set(false)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore_submit", code)
            result.success(mapOf("status" to "failure", "errorCode" to code))
        }
    }

    private fun cancelRestore(rawSessionId: String?, result: MethodChannel.Result) {
        val sessionId = rawSessionId?.trim()
        if (sessionId.isNullOrEmpty() || !isValidUuid(sessionId)) {
            result.success(false)
            return
        }
        try {
            backupExecutor.execute {
                val staged = File(stagingDir, "$sessionId.withyou")
                val sandbox = File(restoreTmpRoot, sessionId)
                val rollback = File(rollbackTmpRoot, sessionId)
                val deletedStaged = !staged.exists() || staged.delete()
                val deletedSandbox = !sandbox.exists() || sandbox.deleteRecursively()
                val deletedRollback = !rollback.exists() || rollback.deleteRecursively()
                postResult(result, deletedStaged && deletedSandbox && deletedRollback)
            }
        } catch (_: RejectedExecutionException) {
            result.success(false)
        }
    }

    private fun runExportTask(uri: Uri, result: MethodChannel.Result) {
        try {
            // 在 storageExecutor 上拍取一致的状态快照、正式照片清单与被引用的音频清单，随后立即释放写盘线程
            val snapshot = storageExecutor.submit<ExportSnapshot> {
                val libraryBytes = readHealthyStateBytes(BackupArchiveEngine.ENTRY_LIBRARY)
                val memoriesBytes = readHealthyStateBytes(BackupArchiveEngine.ENTRY_MEMORIES)
                val mediaFiles = photosDir.listFiles()
                    ?.filter { it.isFile && BackupArchiveEngine.isAllowedMediaFileName(it.name) }
                    ?.sortedBy { it.name }
                    ?: emptyList()
                val audioFiles = collectReferencedOrCommittedAudioFiles(libraryBytes)
                ExportSnapshot(
                    libraryBytes = libraryBytes,
                    memoriesBytes = memoriesBytes,
                    mediaFiles = mediaFiles,
                    audioFiles = audioFiles,
                )
            }.get()

            val outputStream = activity.contentResolver.openOutputStream(uri, "w")
                ?: activity.contentResolver.openOutputStream(uri)
                ?: throw BackupArchiveEngine.BackupException("io_error", "Could not open export destination")

            val summary = outputStream.use { out ->
                BackupArchiveEngine.exportArchive(
                    libraryBytes = snapshot.libraryBytes,
                    memoriesBytes = snapshot.memoriesBytes,
                    photoFiles = snapshot.mediaFiles,
                    audioFiles = snapshot.audioFiles,
                    outputStream = out,
                    onProgress = { processed, total ->
                        emitProgress("export", processed, total)
                    },
                )
            }
            ErrorClassifier.DiagnosticRing.record("backup", "export", "ok", summary.photoCount + summary.customAudioCount)
            postResult(
                result,
                mapOf(
                    "status" to "success",
                    "albumCount" to summary.albumCount,
                    "photoCount" to summary.photoCount,
                    "motionPhotoCount" to summary.motionPhotoCount,
                    "whisperCount" to summary.whisperCount,
                    "customAudioCount" to summary.customAudioCount,
                ),
            )
        } catch (error: BackupArchiveEngine.BackupException) {
            ErrorClassifier.DiagnosticRing.record("backup", "export", error.errorCode)
            postResult(result, mapOf("status" to "failure", "errorCode" to error.errorCode))
        } catch (t: Throwable) {
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "export", code)
            postResult(result, mapOf("status" to "failure", "errorCode" to code))
        }
    }

    private fun collectReferencedOrCommittedAudioFiles(libraryBytes: ByteArray?): List<File> {
        val allCommitted = audioDir.listFiles()
            ?.filter { it.isFile && BackupArchiveEngine.isAllowedAudioFileName(it.name) }
            ?.sortedBy { it.name }
            ?: return emptyList()
        if (allCommitted.isEmpty() || libraryBytes == null) return allCommitted

        val referencedNames = mutableSetOf<String>()
        try {
            val root = JSONObject(String(libraryBytes, StandardCharsets.UTF_8))
            val albums = root.optJSONArray("albums")
            if (albums != null) {
                for (i in 0 until albums.length()) {
                    val album = albums.optJSONObject(i) ?: continue
                    val bgmPath = album.optString("bgmPath", "").trim()
                    if (bgmPath.isNotEmpty() && !bgmPath.startsWith("assets/")) {
                        val fileName = bgmPath.replace('\\', '/').substringAfterLast('/')
                        if (BackupArchiveEngine.isAllowedAudioFileName(fileName)) {
                            referencedNames.add(fileName)
                        }
                    }
                }
            }
        } catch (_: Exception) {
            return allCommitted
        }
        return allCommitted.filter { it.name in referencedNames }
    }

    private fun runInspectTask(uri: Uri, result: MethodChannel.Result) {
        cleanupExpiredStagingFiles()
        val sessionId = UUID.randomUUID().toString()
        val stagedFile = File(stagingDir, "$sessionId.withyou")
        try {
            // 预检源文件大小并在流式拷贝期强制执行剩余空间预算（防御未知长度 SAF 流撑爆私有缓存）
            val maxStagingBytes = (stagingDir.usableSpace - BackupArchiveEngine.SPACE_SAFETY_MARGIN_BYTES)
                .coerceAtLeast(0L)
            val declaredSize = queryUriSize(uri)
            if (declaredSize > 0L && declaredSize > maxStagingBytes) {
                throw BackupArchiveEngine.BackupException("insufficient_space", "Not enough cache space to stage archive")
            }

            val input = activity.contentResolver.openInputStream(uri)
                ?: throw BackupArchiveEngine.BackupException("io_error", "Could not open selected backup file")
            emitProgress("inspect", 0, 100)
            input.use { source ->
                BackupArchiveEngine.copyStreamWithBudget(
                    source = source,
                    destFile = stagedFile,
                    maxBytes = maxStagingBytes,
                    onBytesCopied = { copied ->
                        if (declaredSize > 0L) {
                            emitProgress("inspect", ((copied * 50L) / declaredSize).toInt().coerceIn(0, 50), 100)
                        }
                    },
                )
            }

            val summary = BackupArchiveEngine.inspectArchive(
                archiveFile = stagedFile,
                availableSpaceBytes = filesDir.usableSpace,
                onProgress = { processed, total ->
                    val base = if (declaredSize > 0L) 50 else 0
                    val span = 100 - base
                    val step = if (total > 0) (processed * span / total).coerceIn(0, span) else 0
                    emitProgress("inspect", (base + step).coerceIn(0, 100), 100)
                },
            )
            postResult(
                result,
                mapOf(
                    "status" to "ready",
                    "sessionId" to sessionId,
                    "albumCount" to summary.albumCount,
                    "photoCount" to summary.photoCount,
                    "motionPhotoCount" to summary.motionPhotoCount,
                    "whisperCount" to summary.whisperCount,
                    "customAudioCount" to summary.customAudioCount,
                    "customAudioBytes" to summary.customAudioBytes,
                    "exportedAtMs" to summary.exportedAtMs,
                    "estimatedBytes" to summary.estimatedBytes,
                ),
            )
        } catch (error: BackupArchiveEngine.BackupException) {
            stagedFile.delete()
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", error.errorCode)
            postResult(result, mapOf("status" to "failure", "errorCode" to error.errorCode))
        } catch (t: Throwable) {
            stagedFile.delete()
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", code)
            postResult(result, mapOf("status" to "failure", "errorCode" to code))
        }
    }

    private fun readHealthyStateBytes(fileName: String): ByteArray? {
        val primary = File(filesDir, fileName)
        val backup = File(filesDir, "$fileName.bak")
        if (primary.isFile) {
            try {
                val text = primary.readText(StandardCharsets.UTF_8)
                JSONObject(text)
                return text.toByteArray(StandardCharsets.UTF_8)
            } catch (_: Exception) {
            }
        }
        if (backup.isFile) {
            try {
                val text = backup.readText(StandardCharsets.UTF_8)
                JSONObject(text)
                return text.toByteArray(StandardCharsets.UTF_8)
            } catch (_: Exception) {
            }
        }
        return null
    }

    private fun isDecodableImageFile(file: File): Boolean {
        if (!file.isFile || file.length() <= 0L) return false
        return try {
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, options)
            options.outWidth > 0 && options.outHeight > 0
        } catch (_: Exception) {
            false
        }
    }

    private fun queryUriSize(uri: Uri): Long = try {
        activity.contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: -1L
    } catch (_: Exception) {
        -1L
    }

    private fun cleanupExpiredStagingFiles() {
        val cutoff = System.currentTimeMillis() - STAGING_EXPIRE_MS
        stagingDir.listFiles()?.filter { it.isFile && it.lastModified() in 1L until cutoff }?.forEach { it.delete() }
        restoreTmpRoot.listFiles()?.filter { it.lastModified() in 1L until cutoff }?.forEach { it.deleteRecursively() }
        rollbackTmpRoot.listFiles()?.filter { it.lastModified() in 1L until cutoff }?.forEach { it.deleteRecursively() }
    }

    private fun isValidUuid(id: String): Boolean = try {
        UUID.fromString(id).toString() == id
    } catch (_: Exception) {
        false
    }

    private fun emitProgress(phase: String, processed: Int, total: Int) {
        val payload = mapOf(
            "phase" to phase,
            "processed" to processed,
            "total" to total,
        )
        mainHandler.post {
            progressSink?.success(payload)
        }
    }

    private fun postResult(result: MethodChannel.Result, payload: Any) {
        mainHandler.post {
            result.success(payload)
        }
    }
}
