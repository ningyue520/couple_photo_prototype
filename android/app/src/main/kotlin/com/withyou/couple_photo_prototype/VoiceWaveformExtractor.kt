package com.withyou.couple_photo_prototype

import android.media.MediaExtractor
import android.media.MediaFormat
import androidx.annotation.Keep
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * V12.1 C-08「声纹拍立得」纯离线语音振幅包络提取器。
 *
 * - 支持 `.m4a` / `.aac` / `.ogg` / `.wav` 离线采样为 36 段（可配 8..64 段）`[0.12..1.0]` 归一化振幅包络；
 * - 内置默认 2,000 ms 硬超时保护与确定性降级包络（超时、损坏、静音或未知容器绝不卡死线程）；
 * - 严格限制应用私有公开目录 `filesDir/user_voice` 与 `filesDir/user_audio` 单层可读文件，硬拦截暗室与路径穿越。
 */
@Keep
object VoiceWaveformExtractor {
    const val DEFAULT_BAR_COUNT = 36
    const val MIN_BAR_COUNT = 8
    const val MAX_BAR_COUNT = 64
    const val MIN_BAR_LEVEL = 0.12f
    const val MAX_BAR_LEVEL = 1.0f
    const val DEFAULT_TIMEOUT_MS = 2_000L
    const val MAX_AUDIO_FILE_BYTES = 8L * 1024L * 1024L

    private val ALLOWED_EXTENSIONS = setOf("m4a", "aac", "ogg", "wav")
    private val SAFE_LEAF_NAME_REGEX = Regex("""^[A-Za-z0-9._-]{3,96}\.(?:m4a|aac|ogg|wav)$""", RegexOption.IGNORE_CASE)
    private val FORBIDDEN_PATH_TOKENS = listOf(
        "/private_vault",
        "/vault_media",
        "/vault_thumbs",
        "/vault_staging",
        "/vault_voice_tmp",
        "vault_header",
        "vault_state",
        "vault_transfer_journal",
        ".vault_hmac_fallback",
        ".wyv",
        ".wyvm",
        ".enc",
    )

    data class ExtractionResult(
        val bars: List<Float>,
        val usedFallback: Boolean,
        val timedOut: Boolean,
        val sourceFormat: String,
    )

    /**
     * 解析并校验位于 `filesDir/user_voice` 或 `filesDir/user_audio` 下的单层合法公开语音文件；
     * 严拒路径穿越、暗室路径、符号链接逃逸与非允许后缀。
     */
    fun resolveAuthorizedVoiceFile(filesDir: File, rawNameOrPath: String?): File? {
        val trimmed = rawNameOrPath?.trim()
        if (trimmed.isNullOrEmpty()) return null
        if (trimmed.contains("..") || trimmed.indexOf('\u0000') >= 0) return null
        val normalizedLower = trimmed.replace('\\', '/').lowercase(Locale.ROOT)
        if (FORBIDDEN_PATH_TOKENS.any { normalizedLower.contains(it) }) return null

        val allowedDirs = listOf(
            File(filesDir, VoiceNoteSupport.USER_VOICE_DIR_NAME),
            File(filesDir, "user_audio"),
        ).mapNotNull { dir ->
            runCatching { dir.canonicalFile }.getOrNull()
        }
        if (allowedDirs.isEmpty()) return null

        val candidateFiles = ArrayList<File>(2)
        if (!trimmed.contains('/') && !trimmed.contains('\\')) {
            if (!SAFE_LEAF_NAME_REGEX.matches(trimmed)) return null
            for (dir in allowedDirs) {
                candidateFiles.add(File(dir, trimmed))
            }
        } else {
            candidateFiles.add(File(trimmed))
        }

        for (rawCandidate in candidateFiles) {
            val canonical = runCatching { rawCandidate.canonicalFile }.getOrNull() ?: continue
            val canonicalLower = canonical.path.replace('\\', '/').lowercase(Locale.ROOT)
            if (FORBIDDEN_PATH_TOKENS.any { canonicalLower.contains(it) }) continue
            val parent = canonical.parentFile ?: continue
            if (allowedDirs.none { it == parent }) continue
            if (!SAFE_LEAF_NAME_REGEX.matches(canonical.name)) continue
            val ext = canonical.extension.lowercase(Locale.ROOT)
            if (ext !in ALLOWED_EXTENSIONS) continue
            if (!canonical.isFile || !canonical.canRead()) continue
            val len = canonical.length()
            if (len <= 0L || len > MAX_AUDIO_FILE_BYTES) continue
            return canonical
        }
        return null
    }

    /**
     * 对已校验或待校验音频文件提取 [barCount] 段 `[0.12..1.0]` 归一化振幅包络。
     */
    fun extractFromAuthorizedDir(
        filesDir: File,
        rawNameOrPath: String?,
        barCount: Int = DEFAULT_BAR_COUNT,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
        nanoClock: () -> Long = System::nanoTime,
    ): ExtractionResult? {
        val safeFile = resolveAuthorizedVoiceFile(filesDir, rawNameOrPath) ?: return null
        return extractFromFile(
            file = safeFile,
            barCount = barCount,
            timeoutMs = timeoutMs,
            nanoClock = nanoClock,
        )
    }

    /**
     * 从本地可读音频文件采样提取 [barCount] 段 `[0.12..1.0]` 振幅包络，内置 [timeoutMs] 超时守卫。
     */
    fun extractFromFile(
        file: File,
        barCount: Int = DEFAULT_BAR_COUNT,
        timeoutMs: Long = DEFAULT_TIMEOUT_MS,
        nanoClock: () -> Long = System::nanoTime,
    ): ExtractionResult {
        val clampedCount = barCount.coerceIn(MIN_BAR_COUNT, MAX_BAR_COUNT)
        val safeTimeoutMs = timeoutMs.coerceIn(1L, 10_000L)
        val deadlineNanos = nanoClock() + TimeUnit.MILLISECONDS.toNanos(safeTimeoutMs)
        val ext = file.extension.lowercase(Locale.ROOT)
        val seedKey = "${file.name}:${runCatching { file.length() }.getOrDefault(0L)}"

        val pathLower = runCatching { file.canonicalPath }.getOrElse { file.path }
            .replace('\\', '/')
            .lowercase(Locale.ROOT)
        if (!file.isFile ||
            !file.canRead() ||
            file.length() <= 0L ||
            file.length() > MAX_AUDIO_FILE_BYTES ||
            ext !in ALLOWED_EXTENSIONS ||
            FORBIDDEN_PATH_TOKENS.any { pathLower.contains(it) }
        ) {
            return ExtractionResult(
                bars = deterministicFallbackEnvelope(seedKey, clampedCount),
                usedFallback = true,
                timedOut = false,
                sourceFormat = ext.ifEmpty { "unknown" },
            )
        }

        if (nanoClock() >= deadlineNanos) {
            return ExtractionResult(
                bars = deterministicFallbackEnvelope(seedKey, clampedCount),
                usedFallback = true,
                timedOut = true,
                sourceFormat = ext,
            )
        }

        try {
            val rawEnergies: FloatArray? = when (ext) {
                "wav" -> extractWavPcmEnergies(file, clampedCount, deadlineNanos, nanoClock)
                "m4a", "aac", "ogg" -> {
                    extractViaMediaExtractorOrNull(file, clampedCount, deadlineNanos, nanoClock)
                        ?: extractContainerFrameEnergies(file, ext, clampedCount, deadlineNanos, nanoClock)
                }
                else -> null
            }

            if (nanoClock() >= deadlineNanos) {
                return ExtractionResult(
                    bars = deterministicFallbackEnvelope(seedKey, clampedCount),
                    usedFallback = true,
                    timedOut = true,
                    sourceFormat = ext,
                )
            }

            val normalized = normalizeEnergyBuckets(rawEnergies, clampedCount)
            if (normalized != null) {
                return ExtractionResult(
                    bars = normalized,
                    usedFallback = false,
                    timedOut = false,
                    sourceFormat = ext,
                )
            }
        } catch (_: TimeoutAbortException) {
            return ExtractionResult(
                bars = deterministicFallbackEnvelope(seedKey, clampedCount),
                usedFallback = true,
                timedOut = true,
                sourceFormat = ext,
            )
        } catch (_: Throwable) {
            // Fall through to deterministic fallback envelope.
        }

        return ExtractionResult(
            bars = deterministicFallbackEnvelope(seedKey, clampedCount),
            usedFallback = true,
            timedOut = nanoClock() >= deadlineNanos,
            sourceFormat = ext,
        )
    }

    /**
     * 基于种子生成可复现、温润自然的 `[0.12..1.0]` 确定性声波降级包络。
     */
    fun deterministicFallbackEnvelope(seedKey: String, barCount: Int = DEFAULT_BAR_COUNT): List<Float> {
        val count = barCount.coerceIn(MIN_BAR_COUNT, MAX_BAR_COUNT)
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(seedKey.ifBlank { "withyou_voice_stamp" }.toByteArray(Charsets.UTF_8))
        val raw = FloatArray(count)
        for (i in 0 until count) {
            val b0 = digest[i % digest.size].toInt() and 0xFF
            val b1 = digest[(i * 7 + 3) % digest.size].toInt() and 0xFF
            val arch = sin(Math.PI * (i + 0.5) / count).toFloat().coerceIn(0.15f, 1.0f)
            val detail = (0.62f * (b0 / 255f) + 0.38f * (b1 / 255f))
            val combined = (0.24f + 0.72f * arch * (0.35f + 0.65f * detail))
            raw[i] = combined.coerceIn(MIN_BAR_LEVEL, 0.92f)
        }
        return raw.map { it.coerceIn(MIN_BAR_LEVEL, MAX_BAR_LEVEL) }
    }

    private class TimeoutAbortException : RuntimeException()

    private inline fun checkDeadline(deadlineNanos: Long, nanoClock: () -> Long) {
        if (nanoClock() >= deadlineNanos) throw TimeoutAbortException()
    }

    /**
     * 将任意非负分段能量平滑归一化至 `[0.12..1.0]`；若全零或无有效能量差异则返回 `null` 交由确定性包络兜底。
     */
    internal fun normalizeEnergyBuckets(energies: FloatArray?, targetCount: Int): List<Float>? {
        if (energies == null || energies.isEmpty() || targetCount <= 0) return null
        var minPositive = Float.POSITIVE_INFINITY
        var maxVal = 0f
        val cleaned = FloatArray(energies.size)
        for (i in energies.indices) {
            val v = energies[i]
            if (!v.isFinite() || v <= 0f) {
                cleaned[i] = 0f
                continue
            }
            cleaned[i] = v
            if (v > maxVal) maxVal = v
            if (v < minPositive) minPositive = v
        }
        if (maxVal <= 1e-6f) return null

        val dynamicSpan = maxVal - (if (minPositive.isFinite()) minPositive else 0f)
        val result = ArrayList<Float>(targetCount)
        for (i in 0 until targetCount) {
            val srcIdx = ((i.toLong() * cleaned.size) / targetCount).toInt().coerceIn(0, cleaned.lastIndex)
            val v = cleaned[srcIdx]
            val ratio = if (dynamicSpan > maxVal * 0.08f && minPositive.isFinite()) {
                ((v - minPositive) / dynamicSpan).coerceIn(0f, 1f)
            } else {
                (v / maxVal).coerceIn(0f, 1f)
            }
            val shaped = (0.52 * (ln(1.0 + ratio * 15.0) / ln(16.0)) + 0.48 * sqrt(ratio.toDouble())).toFloat()
            val mapped = MIN_BAR_LEVEL + (MAX_BAR_LEVEL - MIN_BAR_LEVEL) * shaped
            result.add(mapped.coerceIn(MIN_BAR_LEVEL, MAX_BAR_LEVEL))
        }
        return result
    }

    /**
     * 解析标准 RIFF/WAVE PCM（8/16/24/32-bit）真实音频采样振幅包络。
     */
    private fun extractWavPcmEnergies(
        file: File,
        barCount: Int,
        deadlineNanos: Long,
        nanoClock: () -> Long,
    ): FloatArray? {
        RandomAccessFile(file, "r").use { raf ->
            val totalLen = raf.length()
            if (totalLen < 44L) return null
            val header = ByteArray(12)
            raf.readFully(header)
            if (String(header, 0, 4, Charsets.US_ASCII) != "RIFF" ||
                String(header, 8, 4, Charsets.US_ASCII) != "WAVE"
            ) {
                return null
            }
            var bitsPerSample = 16
            var channels = 1
            var audioFormat = 1
            var dataOffset = -1L
            var dataSize = 0L

            val chunkHead = ByteArray(8)
            while (raf.filePointer + 8L <= totalLen) {
                checkDeadline(deadlineNanos, nanoClock)
                raf.readFully(chunkHead)
                val chunkId = String(chunkHead, 0, 4, Charsets.US_ASCII)
                val chunkSize = readLeUInt32(chunkHead, 4)
                val payloadStart = raf.filePointer
                if (chunkId == "fmt " && chunkSize >= 16L && payloadStart + 16L <= totalLen) {
                    val fmt = ByteArray(16)
                    raf.readFully(fmt)
                    audioFormat = readLeUInt16(fmt, 0)
                    channels = readLeUInt16(fmt, 2).coerceIn(1, 8)
                    bitsPerSample = readLeUInt16(fmt, 14)
                } else if (chunkId == "data") {
                    dataOffset = payloadStart
                    dataSize = min(chunkSize, totalLen - payloadStart)
                    break
                }
                val paddedAdvance = chunkSize + (chunkSize and 1L)
                val nextPos = payloadStart + paddedAdvance
                if (nextPos <= payloadStart || nextPos > totalLen) break
                raf.seek(nextPos)
            }

            if (dataOffset < 0L || dataSize <= 0L) return null
            if (audioFormat != 1 && audioFormat != 3) return null
            val bytesPerSample = (bitsPerSample / 8).coerceIn(1, 4)
            val frameSize = (bytesPerSample * channels).coerceAtLeast(1)
            val energies = FloatArray(barCount)
            val sampleBuf = ByteArray(4096)

            for (bucket in 0 until barCount) {
                checkDeadline(deadlineNanos, nanoClock)
                val bucketStart = dataOffset + ((dataSize * bucket) / barCount / frameSize) * frameSize
                val bucketEnd = dataOffset + ((dataSize * (bucket + 1)) / barCount / frameSize) * frameSize
                val span = (bucketEnd - bucketStart).coerceAtLeast(frameSize.toLong())
                val readLen = min(span, sampleBuf.size.toLong()).toInt()
                if (bucketStart >= dataOffset + dataSize) break
                raf.seek(bucketStart)
                val actual = raf.read(sampleBuf, 0, min(readLen, (dataOffset + dataSize - bucketStart).toInt()))
                if (actual < frameSize) continue

                var sumSq = 0.0
                var peak = 0.0
                var frames = 0
                var offset = 0
                while (offset + bytesPerSample <= actual) {
                    val amp = when {
                        audioFormat == 3 && bytesPerSample == 4 -> {
                            val bits = readLeUInt32(sampleBuf, offset).toInt()
                            val f = Float.fromBits(bits)
                            if (f.isFinite()) abs(f.toDouble()).coerceIn(0.0, 1.0) else 0.0
                        }
                        bytesPerSample == 1 -> abs((sampleBuf[offset].toInt() and 0xFF) - 128) / 128.0
                        else -> {
                            val hiOffset = offset + bytesPerSample - 2
                            val lo = sampleBuf[hiOffset].toInt() and 0xFF
                            val hi = sampleBuf[hiOffset + 1].toInt() // signed
                            val sample16 = (hi shl 8) or lo
                            abs(sample16.toDouble()) / 32768.0
                        }
                    }
                    sumSq += amp * amp
                    if (amp > peak) peak = amp
                    frames++
                    offset += frameSize
                }
                if (frames > 0) {
                    val rms = sqrt(sumSq / frames)
                    energies[bucket] = (0.65 * rms + 0.35 * peak).toFloat()
                }
            }
            return energies
        }
    }

    /**
     * Android 原生 `MediaExtractor` 逐压缩音频帧轻量能量采样（在纯 JVM 单测环境返回 `null` 自动切入容器采样）。
     */
    private fun extractViaMediaExtractorOrNull(
        file: File,
        barCount: Int,
        deadlineNanos: Long,
        nanoClock: () -> Long,
    ): FloatArray? {
        var extractor: MediaExtractor? = null
        return try {
            val me = MediaExtractor()
            extractor = me
            me.setDataSource(file.absolutePath)
            var audioTrack = -1
            var durationUs = 0L
            for (i in 0 until me.trackCount) {
                checkDeadline(deadlineNanos, nanoClock)
                val format = me.getTrackFormat(i)
                val mime = format.getString(MediaFormat.KEY_MIME).orEmpty()
                if (mime.startsWith("audio/")) {
                    audioTrack = i
                    if (format.containsKey(MediaFormat.KEY_DURATION)) {
                        durationUs = runCatching { format.getLong(MediaFormat.KEY_DURATION) }.getOrDefault(0L)
                    }
                    break
                }
            }
            if (audioTrack < 0) return null
            me.selectTrack(audioTrack)

            val buf = ByteBuffer.allocate(32 * 1024)
            val bucketEnergySum = DoubleArray(barCount)
            val bucketCounts = IntArray(barCount)
            val frameEnergies = ArrayList<Float>(256)
            var frameIndex = 0

            while (frameIndex < 8_192) {
                if ((frameIndex and 15) == 0) checkDeadline(deadlineNanos, nanoClock)
                buf.clear()
                val sampleSize = me.readSampleData(buf, 0)
                if (sampleSize < 0) break
                val timeUs = me.sampleTime
                val frameEnergy = computeCompressedPacketEnergy(buf, sampleSize)
                if (durationUs > 0L && timeUs >= 0L) {
                    val idx = ((timeUs.toDouble() / durationUs.toDouble()) * barCount)
                        .toInt()
                        .coerceIn(0, barCount - 1)
                    bucketEnergySum[idx] += frameEnergy.toDouble()
                    bucketCounts[idx]++
                } else {
                    frameEnergies.add(frameEnergy)
                }
                frameIndex++
                if (!me.advance()) break
            }

            if (frameIndex == 0) return null
            if (durationUs > 0L && bucketCounts.any { it > 0 }) {
                val filled = FloatArray(barCount) { idx ->
                    val c = bucketCounts[idx]
                    if (c > 0) (bucketEnergySum[idx] / c).toFloat() else -1f
                }
                interpolateMissingBuckets(filled)
                filled
            } else if (frameEnergies.isNotEmpty()) {
                FloatArray(barCount) { idx ->
                    val start = (idx * frameEnergies.size) / barCount
                    val end = max(start + 1, ((idx + 1) * frameEnergies.size) / barCount)
                        .coerceAtMost(frameEnergies.size)
                    var sum = 0f
                    for (j in start until end) sum += frameEnergies[j]
                    sum / (end - start)
                }
            } else {
                null
            }
        } catch (t: TimeoutAbortException) {
            throw t
        } catch (_: Throwable) {
            null
        } finally {
            runCatching { extractor?.release() }
        }
    }

    /**
     * 纯 JVM 容器级音频流分段能量采样（覆盖 ISO-BMFF `.m4a` `mdat`、ADTS `.aac` 与 `OggS` `.ogg`）。
     */
    private fun extractContainerFrameEnergies(
        file: File,
        ext: String,
        barCount: Int,
        deadlineNanos: Long,
        nanoClock: () -> Long,
    ): FloatArray? {
        RandomAccessFile(file, "r").use { raf ->
            val totalLen = raf.length()
            if (totalLen < 16L) return null
            val (payloadOffset, payloadLength) = when (ext) {
                "m4a" -> locateMp4MdatRegion(raf, totalLen, deadlineNanos, nanoClock) ?: return null
                "ogg" -> {
                    val head = ByteArray(4)
                    raf.readFully(head)
                    if (String(head, 0, 4, Charsets.US_ASCII) != "OggS") return null
                    val skipHeader = min(totalLen, 128L)
                    skipHeader to (totalLen - skipHeader)
                }
                "aac" -> {
                    val head = ByteArray(2)
                    raf.readFully(head)
                    val sync = ((head[0].toInt() and 0xFF) shl 4) or ((head[1].toInt() and 0xF0) ushr 4)
                    if (sync != 0xFFF) return null
                    0L to totalLen
                }
                else -> return null
            }
            if (payloadLength < barCount.toLong()) return null

            val energies = FloatArray(barCount)
            val probeBuf = ByteArray(2048)
            for (bucket in 0 until barCount) {
                checkDeadline(deadlineNanos, nanoClock)
                val segStart = payloadOffset + (payloadLength * bucket) / barCount
                val segEnd = payloadOffset + (payloadLength * (bucket + 1)) / barCount
                val segLen = (segEnd - segStart).coerceAtLeast(1L)
                val toRead = min(segLen, probeBuf.size.toLong()).toInt()
                raf.seek(segStart)
                val actual = raf.read(probeBuf, 0, toRead)
                if (actual > 0) {
                    energies[bucket] = computeByteSliceActivity(probeBuf, actual)
                }
            }
            return energies
        }
    }

    private fun locateMp4MdatRegion(
        raf: RandomAccessFile,
        totalLen: Long,
        deadlineNanos: Long,
        nanoClock: () -> Long,
    ): Pair<Long, Long>? {
        val header64 = ByteArray(min(64L, totalLen).toInt())
        raf.seek(0L)
        raf.readFully(header64)
        if (!VoiceNoteSupport.isValidM4aHeader(header64)) return null

        raf.seek(0L)
        val boxHead = ByteArray(16)
        while (raf.filePointer + 8L <= totalLen) {
            checkDeadline(deadlineNanos, nanoClock)
            val pos = raf.filePointer
            raf.readFully(boxHead, 0, 8)
            var size = readBeUInt32(boxHead, 0)
            val type = String(boxHead, 4, 4, Charsets.US_ASCII)
            var headerBytes = 8L
            if (size == 1L) {
                if (pos + 16L > totalLen) return null
                raf.readFully(boxHead, 8, 8)
                size = readBeInt64(boxHead, 8)
                headerBytes = 16L
            } else if (size == 0L) {
                size = totalLen - pos
            }
            if (size < headerBytes) return null
            if (type == "mdat") {
                val dataStart = pos + headerBytes
                val dataLen = min(size - headerBytes, totalLen - dataStart)
                return if (dataLen > 0L) (dataStart to dataLen) else null
            }
            val next = pos + size
            if (next <= pos || next > totalLen) break
            raf.seek(next)
        }
        return null
    }

    private fun computeCompressedPacketEnergy(buf: ByteBuffer, sampleSize: Int): Float {
        if (sampleSize <= 0) return 0f
        val inspect = min(sampleSize, 512)
        var diffSum = 0L
        var prev = buf.get(0).toInt() and 0xFF
        for (i in 1 until inspect) {
            val cur = buf.get(i).toInt() and 0xFF
            diffSum += abs(cur - prev)
            prev = cur
        }
        val flux = if (inspect > 1) (diffSum.toFloat() / ((inspect - 1) * 128f)) else 0.2f
        val sizeFactor = (ln(1.0 + sampleSize.toDouble()) / ln(2048.0)).toFloat().coerceIn(0.05f, 1.2f)
        return (sizeFactor * (0.45f + 0.55f * flux.coerceIn(0f, 1f)))
    }

    private fun interpolateMissingBuckets(values: FloatArray) {
        var lastValid = -1
        for (i in values.indices) {
            if (values[i] >= 0f) {
                if (lastValid == -1 && i > 0) {
                    for (j in 0 until i) values[j] = values[i]
                } else if (lastValid >= 0 && i - lastValid > 1) {
                    val span = (i - lastValid).toFloat()
                    val startVal = values[lastValid]
                    val endVal = values[i]
                    for (j in (lastValid + 1) until i) {
                        val t = (j - lastValid) / span
                        values[j] = startVal + (endVal - startVal) * t
                    }
                }
                lastValid = i
            }
        }
        if (lastValid in 0 until values.lastIndex) {
            for (j in (lastValid + 1) until values.size) {
                values[j] = values[lastValid]
            }
        }
        for (i in values.indices) {
            if (values[i] < 0f) values[i] = 0f
        }
    }

    private fun computeByteSliceActivity(bytes: ByteArray, length: Int): Float {
        if (length <= 0) return 0f
        var deviationSum = 0L
        var transitionSum = 0L
        var nonZeroCount = 0
        var prev = bytes[0].toInt() and 0xFF
        for (i in 0 until length) {
            val v = bytes[i].toInt() and 0xFF
            if (v != 0 && v != 0xFF) nonZeroCount++
            deviationSum += abs(v - 128)
            if (i > 0) transitionSum += abs(v - prev)
            prev = v
        }
        if (nonZeroCount == 0) return 0f
        val density = nonZeroCount.toFloat() / length.toFloat()
        val dev = (deviationSum.toFloat() / (length * 128f)).coerceIn(0f, 1f)
        val flux = if (length > 1) (transitionSum.toFloat() / ((length - 1) * 128f)).coerceIn(0f, 1f) else dev
        return (density * (0.45f * dev + 0.55f * flux)).coerceAtLeast(0f)
    }

    private fun readLeUInt16(b: ByteArray, off: Int): Int =
        (b[off].toInt() and 0xFF) or ((b[off + 1].toInt() and 0xFF) shl 8)

    private fun readLeUInt32(b: ByteArray, off: Int): Long =
        (b[off].toLong() and 0xFFL) or
            ((b[off + 1].toLong() and 0xFFL) shl 8) or
            ((b[off + 2].toLong() and 0xFFL) shl 16) or
            ((b[off + 3].toLong() and 0xFFL) shl 24)

    private fun readBeUInt32(b: ByteArray, off: Int): Long =
        ((b[off].toLong() and 0xFFL) shl 24) or
            ((b[off + 1].toLong() and 0xFFL) shl 16) or
            ((b[off + 2].toLong() and 0xFFL) shl 8) or
            (b[off + 3].toLong() and 0xFFL)

    private fun readBeInt64(b: ByteArray, off: Int): Long =
        (readBeUInt32(b, off) shl 32) or readBeUInt32(b, off + 4)
}
