package com.withyou.couple_photo_prototype

import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.RandomAccessFile
import java.util.concurrent.atomic.AtomicBoolean

/**
 * V12.1 C-08 `VoiceNoteController` 声纹采样与公开语音文件 I/O 扩展（保持主控制器 `<= 1,300` 行）。
 */
internal fun VoiceNoteController.handleExtractWaveform(
    call: MethodCall,
    result: MethodChannel.Result,
) {
    val rawName = call.argument<String>("voiceFileName")
        ?: call.argument<String>("path")
    val barCount = (call.argument<Number>("barCount")?.toInt()
        ?: VoiceWaveformExtractor.DEFAULT_BAR_COUNT)
        .coerceIn(VoiceWaveformExtractor.MIN_BAR_COUNT, VoiceWaveformExtractor.MAX_BAR_COUNT)
    val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong()
        ?: VoiceWaveformExtractor.DEFAULT_TIMEOUT_MS)
        .coerceIn(100L, 5_000L)

    if (rawName.isNullOrBlank()) {
        result.success(
            mapOf(
                "ok" to false,
                "errorCode" to ErrorClassifier.CODE_INVALID_FILE_NAME,
            ),
        )
        return
    }

    try {
        ioExecutor.execute {
            val payload: Map<String, Any> = try {
                storageGate.withSharedAccess {
                    val extracted = VoiceWaveformExtractor.extractFromAuthorizedDir(
                        filesDir = appContext.filesDir,
                        rawNameOrPath = rawName,
                        barCount = barCount,
                        timeoutMs = timeoutMs,
                    )
                    if (extracted == null) {
                        mapOf(
                            "ok" to false,
                            "errorCode" to ErrorClassifier.CODE_MISSING_MEDIA_FILE,
                        )
                    } else {
                        mapOf(
                            "ok" to true,
                            "bars" to extracted.bars.map { it.toDouble() },
                            "usedFallback" to extracted.usedFallback,
                            "timedOut" to extracted.timedOut,
                            "sourceFormat" to extracted.sourceFormat,
                        )
                    }
                }
            } catch (error: Throwable) {
                mapOf(
                    "ok" to false,
                    "errorCode" to ErrorClassifier.classify(error, ErrorClassifier.CODE_DECODE_FAILED),
                )
            }
            runOnMainThread { result.success(payload) }
        }
    } catch (_: Throwable) {
        result.success(
            mapOf(
                "ok" to false,
                "errorCode" to ErrorClassifier.CODE_CANCELLED,
            ),
        )
    }
}

internal fun VoiceNoteController.handleReadVoiceFileBytes(
    voiceFileName: String?,
    result: MethodChannel.Result,
) {
    val replied = AtomicBoolean(false)
    fun finishOnce(payload: ByteArray?) {
        if (!replied.compareAndSet(false, true)) return
        runOnMainThread { result.success(payload) }
    }

    val clean = voiceFileName?.trim()
    if (!VoiceNoteSupport.isValidVoiceFileName(clean)) {
        finishOnce(null)
        return
    }
    val safeName = clean!!
    try {
        ioExecutor.execute {
            val bytes = try {
                storageGate.withSharedAccess {
                    VoiceNoteSupport.readPublicVoiceFileBytes(voiceDir, safeName)
                }
            } catch (_: Throwable) {
                null
            }
            finishOnce(bytes)
        }
    } catch (_: Throwable) {
        finishOnce(null)
    }
}

internal fun VoiceNoteController.handleWriteVoiceFileBytes(
    voiceFileName: String?,
    rawBytes: Any?,
    result: MethodChannel.Result,
) {
    val replied = AtomicBoolean(false)
    fun finishOnce(ok: Boolean) {
        if (!replied.compareAndSet(false, true)) return
        runOnMainThread { result.success(ok) }
    }

    val clean = voiceFileName?.trim()
    if (!VoiceNoteSupport.isValidVoiceFileName(clean)) {
        finishOnce(false)
        return
    }
    val bytes = decodeVoiceByteArgument(rawBytes)
    if (bytes == null || bytes.size < 12 || bytes.size > VoiceNoteSupport.MAX_VOICE_FILE_BYTES) {
        finishOnce(false)
        return
    }
    val safeName = clean!!
    try {
        ioExecutor.execute {
            val ok = try {
                storageGate.withSharedAccess {
                    val activeTmp = activeRecordingTempName
                    if (activeTmp == ".$safeName.tmp" || activeTmp == safeName) {
                        false
                    } else {
                        VoiceNoteSupport.writePublicVoiceFileBytes(
                            voiceDir = voiceDir,
                            voiceFileName = safeName,
                            bytes = bytes,
                        )
                    }
                }
            } catch (_: Throwable) {
                false
            }
            finishOnce(ok)
        }
    } catch (_: Throwable) {
        finishOnce(false)
    }
}

private fun decodeVoiceByteArgument(raw: Any?): ByteArray? {
    if (raw is ByteArray) return raw
    if (raw is List<*>) {
        if (raw.isEmpty() || raw.size > VoiceNoteSupport.MAX_VOICE_FILE_BYTES) return null
        val out = ByteArray(raw.size)
        for (i in raw.indices) {
            val v = (raw[i] as? Number)?.toInt() ?: return null
            if (v < 0 || v > 255) return null
            out[i] = v.toByte()
        }
        return out
    }
    return null
}

internal fun VoiceNoteController.handleDeleteVoiceFile(
    voiceFileName: String?,
    result: MethodChannel.Result,
) {
    val clean = voiceFileName?.trim()
    if (!VoiceNoteSupport.isValidVoiceFileName(clean)) {
        result.success(false)
        return
    }
    val safeName = clean!!
    stopPublicPlaybackIfMatching(safeName, reason = "deleted")
    try {
        ioExecutor.execute {
            val deleted = try {
                storageGate.withSharedAccess {
                    val target = resolvePublicVoiceFile(safeName)
                    target != null && target.delete()
                }
            } catch (_: Throwable) {
                false
            }
            runOnMainThread { result.success(deleted) }
        }
    } catch (_: Throwable) {
        result.success(false)
    }
}

internal fun VoiceNoteController.handlePruneOrphanVoiceFiles(
    referencedFileNames: List<String>,
    result: MethodChannel.Result,
) {
    val allowedRefs = referencedFileNames
        .mapNotNull { VoiceNoteSupport.extractValidVoiceFileName(it) }
        .toSet()
    try {
        ioExecutor.execute {
            val removedCount = try {
                storageGate.withSharedAccess {
                    val dirCanon = VoiceNoteSupport.publicVoiceDirectory(voiceDir)
                    if (dirCanon == null || !dirCanon.isDirectory) {
                        0
                    } else {
                        val now = System.currentTimeMillis()
                        val activeTmp = activeRecordingTempName
                        val playingPublic = activePublicPlaybackLogicalName()
                        var count = 0
                        dirCanon.listFiles()?.forEach { file ->
                            if (!file.isFile) return@forEach
                            val canonical = runCatching { file.canonicalFile }.getOrNull() ?: return@forEach
                            if (canonical != file || canonical.parentFile != dirCanon) return@forEach
                            val name = file.name
                            if (name == activeTmp || name == playingPublic) return@forEach
                            if (name.endsWith(".tmp")) {
                                if (now - file.lastModified() > VoiceNoteController.STALE_TMP_AGE_MS && file.delete()) {
                                    count++
                                }
                                return@forEach
                            }
                            if (VoiceNoteSupport.isValidVoiceFileName(name) && name !in allowedRefs) {
                                if (file.delete()) {
                                    count++
                                }
                            }
                        }
                        count
                    }
                }
            } catch (_: Throwable) {
                0
            }
            runOnMainThread { result.success(removedCount) }
        }
    } catch (_: Throwable) {
        result.success(0)
    }
}

internal fun VoiceNoteController.resolvePublicVoiceFile(voiceFileName: String): File? {
    if (!VoiceNoteSupport.isValidVoiceFileName(voiceFileName)) return null
    return try {
        val dirCanon = VoiceNoteSupport.publicVoiceDirectory(voiceDir) ?: return null
        val rawTarget = File(dirCanon, voiceFileName)
        if (rawTarget.canonicalFile != rawTarget) return null
        val target = rawTarget.canonicalFile
        if (target.parentFile == dirCanon && target.isFile && target.canRead()) {
            target
        } else {
            null
        }
    } catch (_: Exception) {
        null
    }
}

internal fun VoiceNoteController.probeDurationMs(file: File): Int {
    val retriever = MediaMetadataRetriever()
    return try {
        retriever.setDataSource(file.absolutePath)
        retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toIntOrNull() ?: 0
    } catch (_: Exception) {
        0
    } finally {
        try {
            retriever.release()
        } catch (_: Exception) {
        }
    }
}

internal fun VoiceNoteController.scheduleVaultVoiceTempPurgeAsync() {
    val cacheDir = appContext.cacheDir
    val runnable = Runnable {
        try {
            VaultCryptoEngine.purgeVaultVoiceTemp(cacheDir)
        } catch (_: Exception) {
        }
    }
    try {
        ioExecutor.execute(runnable)
    } catch (_: Throwable) {
        try {
            Thread(runnable, "withyou-voice-temp-purge").apply { isDaemon = true }.start()
        } catch (_: Throwable) {
        }
    }
}

internal fun VoiceNoteController.purgeVaultVoiceTempBestEffort() {
    scheduleVaultVoiceTempPurgeAsync()
}

internal fun VoiceNoteController.secureDeleteFile(file: File) {
    // 严禁在主线程执行大文件原地覆零写盘；若调用在主线程，切后台线程安全完成。
    if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) {
        val target = file
        val task = Runnable { secureDeleteFileOnBackground(target) }
        try {
            ioExecutor.execute(task)
        } catch (_: Throwable) {
            try {
                Thread(task, "withyou-voice-secure-del").apply { isDaemon = true }.start()
            } catch (_: Throwable) {
            }
        }
        return
    }
    secureDeleteFileOnBackground(file)
}

private fun secureDeleteFileOnBackground(file: File) {
    try {
        if (file.isFile) {
            val len = file.length().coerceAtMost(VoiceNoteSupport.MAX_VOICE_FILE_BYTES.toLong())
            if (len > 0L) {
                val zeros = ByteArray(minOf(len, 16 * 1024L).toInt())
                // 使用 RandomAccessFile("rw") 原地覆零避免截断重建产生额外明文副本。
                RandomAccessFile(file, "rw").use { raf ->
                    raf.seek(0L)
                    var remaining = len
                    while (remaining > 0L) {
                        val chunk = minOf(remaining, zeros.size.toLong()).toInt()
                        raf.write(zeros, 0, chunk)
                        remaining -= chunk.toLong()
                    }
                    try {
                        raf.fd.sync()
                    } catch (_: Exception) {
                    }
                }
            }
            file.delete()
        }
    } catch (_: Exception) {
        try {
            file.delete()
        } catch (_: Exception) {
        }
    }
}

internal fun isPlayingSafe(mp: MediaPlayer): Boolean = try {
    mp.isPlaying
} catch (_: Exception) {
    false
}

internal fun safeCurrentPosition(mp: MediaPlayer): Int = try {
    mp.currentPosition.coerceAtLeast(0)
} catch (_: Exception) {
    0
}

internal fun safeDuration(mp: MediaPlayer): Int = try {
    mp.duration.coerceAtLeast(0)
} catch (_: Exception) {
    0
}
