package com.withyou.couple_photo_prototype

import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import java.util.UUID
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.sqrt

/**
 * V9.0 离线留声同框纯逻辑底座（严格零 Android Framework / UI 依赖，支持 JVM 单测直接调用）。
 *
 * 覆盖：
 * - 白名单语音文件名强校验（`^vn_[a-zA-Z0-9_-]{8,64}\.m4a$`，杜绝路径穿越）；
 * - ISO-BMFF `ftyp` 魔数校验（覆盖 M4A/MP4A/ISOM/MP42 等合法 AAC-in-MP4 容器）；
 * - `MediaRecorder.maxAmplitude` 对数+平方根平滑归一化与 28 柱声波峰值重采样；
 * - 活跃库 / 回收站 / 互动 / 时光胶囊引用的合法公开语音文件名汇总（防打包孤儿与误删）。
 */
object VoiceNoteSupport {
    const val USER_VOICE_DIR_NAME = "user_voice"
    const val VAULT_VOICE_TEMP_DIR_NAME = "vault_voice_tmp"
    const val MAX_DURATION_MS = 60_000
    const val MIN_DURATION_MS = 1_000
    const val DEFAULT_WAVEFORM_BARS = 28
    const val MAX_VOICE_FILE_BYTES = 2 * 1024 * 1024

    private const val FALLBACK_BAR_LEVEL = 0.12f
    private const val MIN_BAR_LEVEL = 0.05f
    private const val MAX_BAR_LEVEL = 1.0f
    private const val MAX_MEDIA_RECORDER_AMPLITUDE = 32_767.0
    private const val IO_BUFFER_SIZE = 16 * 1024

    private val VOICE_FILE_NAME_REGEX = Regex("""^vn_[a-zA-Z0-9_-]{8,64}\.m4a$""")

    private val ALLOWED_M4A_BRANDS = setOf(
        "m4a ",
        "m4b ",
        "m4p ",
        "m4v ",
        "mp4a",
        "mp41",
        "mp42",
        "isom",
        "iso2",
        "iso5",
        "iso6",
        "dash",
        "3gp4",
        "3gp5",
        "3gp6",
        "3g2a",
        "qt  ",
    )

    /** 严格白名单校验公开语音文件名，彻底拒绝路径分隔符、`..`、空字符及任意非法命名。 */
    fun isValidVoiceFileName(raw: String?): Boolean {
        if (raw.isNullOrEmpty()) return false
        if (raw.contains('/') || raw.contains('\\') || raw.contains("..") || raw.indexOf('\u0000') >= 0) {
            return false
        }
        return VOICE_FILE_NAME_REGEX.matches(raw)
    }

    /**
     * 校验字节头是否符合 ISO-BMFF `ftyp` 盒子魔数与常见 M4A/MP4A/ISOM 品牌。
     *
     * 布局：`[0..3]` big-endian box size (`0` 或 `12..4096`)，`[4..7]` `"ftyp"`，
     * `[8..11]` major brand，`[16..boxEnd]` 可选 compatible brands。
     */
    fun isValidM4aHeader(bytes: ByteArray): Boolean {
        if (bytes.size < 12) return false
        if (bytes[4] != 'f'.code.toByte() ||
            bytes[5] != 't'.code.toByte() ||
            bytes[6] != 'y'.code.toByte() ||
            bytes[7] != 'p'.code.toByte()
        ) {
            return false
        }
        val boxSize = ((bytes[0].toInt() and 0xFF) shl 24) or
            ((bytes[1].toInt() and 0xFF) shl 16) or
            ((bytes[2].toInt() and 0xFF) shl 8) or
            (bytes[3].toInt() and 0xFF)
        if (boxSize != 0 && (boxSize < 12 || boxSize > 4096)) {
            return false
        }
        val majorBrand = readFourCcLower(bytes, 8) ?: return false
        if (majorBrand in ALLOWED_M4A_BRANDS) {
            return true
        }
        val scanEnd = minOf(bytes.size, if (boxSize > 0) boxSize else bytes.size)
        var offset = 16
        while (offset + 4 <= scanEnd) {
            val compat = readFourCcLower(bytes, offset)
            if (compat != null && compat in ALLOWED_M4A_BRANDS) {
                return true
            }
            offset += 4
        }
        return false
    }

    /** 校验磁盘文件存在、大小在 `[12, MAX_VOICE_FILE_BYTES]` 内且文件头满足 M4A ISO-BMFF 魔数。 */
    fun isValidM4aFile(file: File): Boolean {
        if (!file.isFile || !file.canRead()) return false
        val len = file.length()
        if (len < 12L || len > MAX_VOICE_FILE_BYTES.toLong()) return false
        return try {
            val probeLen = minOf(len, 64L).toInt()
            val header = ByteArray(probeLen)
            FileInputStream(file).use { input ->
                var read = 0
                while (read < probeLen) {
                    val n = input.read(header, read, probeLen - read)
                    if (n <= 0) return false
                    read += n
                }
            }
            isValidM4aHeader(header)
        } catch (_: Exception) {
            false
        }
    }

    /**
     * 对 `MediaRecorder.maxAmplitude` (`0..32767`) 做对数 + 平方根平滑映射至 `0f..1f`，
     * 让低语轻声可感知起伏、高音量不硬削顶。
     */
    fun normalizeAmplitude(rawMaxAmplitude: Int): Float {
        if (rawMaxAmplitude <= 0) return 0f
        val clamped = rawMaxAmplitude.coerceAtMost(MAX_MEDIA_RECORDER_AMPLITUDE.toInt())
        val ratio = clamped.toDouble() / MAX_MEDIA_RECORDER_AMPLITUDE
        val logPart = ln(1.0 + ratio * 15.0) / ln(16.0)
        val sqrtPart = sqrt(ratio)
        val blended = 0.55 * logPart + 0.45 * sqrtPart
        return blended.toFloat().coerceIn(0f, 1f)
    }

    /**
     * 将任意长度原始振幅重采样为 [targetBars]（默认 28）根 `0.05f..1.0f` 归一化峰值；
     * 空输入或全部非法数值返回 [targetBars] 根 `0.12f` 兜底。
     */
    fun resampleWaveform(
        samples: List<Float>,
        targetBars: Int = DEFAULT_WAVEFORM_BARS,
    ): List<Float> {
        if (targetBars <= 0) return emptyList()
        if (samples.isEmpty()) {
            return List(targetBars) { FALLBACK_BAR_LEVEL }
        }

        val finiteValues = ArrayList<Float>(samples.size)
        var maxVal = 0f
        for (raw in samples) {
            if (!raw.isFinite()) continue
            val nonNeg = if (raw < 0f) 0f else raw
            finiteValues.add(nonNeg)
            if (nonNeg > maxVal) maxVal = nonNeg
        }
        if (finiteValues.isEmpty()) {
            return List(targetBars) { FALLBACK_BAR_LEVEL }
        }

        val scale = if (maxVal > 1f) (1f / maxVal) else 1f
        val normalized = FloatArray(finiteValues.size) { i ->
            (finiteValues[i] * scale).coerceIn(MIN_BAR_LEVEL, MAX_BAR_LEVEL)
        }

        val count = normalized.size
        if (count == targetBars) {
            return normalized.toList()
        }
        if (targetBars == 1) {
            var peak = MIN_BAR_LEVEL
            for (v in normalized) {
                if (v > peak) peak = v
            }
            return listOf(peak.coerceIn(MIN_BAR_LEVEL, MAX_BAR_LEVEL))
        }

        val result = ArrayList<Float>(targetBars)
        if (count > targetBars) {
            for (i in 0 until targetBars) {
                val start = (i * count) / targetBars
                var end = ((i + 1) * count) / targetBars
                if (end <= start) end = start + 1
                if (end > count) end = count
                var peak = MIN_BAR_LEVEL
                for (j in start until end) {
                    if (normalized[j] > peak) peak = normalized[j]
                }
                result.add(peak.coerceIn(MIN_BAR_LEVEL, MAX_BAR_LEVEL))
            }
        } else {
            for (i in 0 until targetBars) {
                val pos = (i.toDouble() * (count - 1)) / (targetBars - 1)
                val low = floor(pos).toInt().coerceIn(0, count - 1)
                val high = ceil(pos).toInt().coerceIn(0, count - 1)
                val t = (pos - low).toFloat()
                val interpolated = normalized[low] * (1f - t) + normalized[high] * t
                result.add(interpolated.coerceIn(MIN_BAR_LEVEL, MAX_BAR_LEVEL))
            }
        }
        return result
    }

    /**
     * 汇总活跃库（含回收站）、互动记录与时光胶囊中引用的全部合法公开语音文件名，
     * 供整库备份精确导出与孤儿文件清理使用。
     */
    fun collectReferencedVoiceFileNames(
        libraryJson: JSONObject?,
        memoriesJson: JSONObject?,
        ritualsJson: JSONObject?,
    ): Set<String> {
        val result = LinkedHashSet<String>()
        if (libraryJson != null) {
            collectFromLibraryJson(libraryJson, result)
        }
        if (memoriesJson != null) {
            collectFromMemoriesJson(memoriesJson, result)
        }
        if (ritualsJson != null) {
            collectFromRitualsJson(ritualsJson, result)
        }
        return result
    }

    /** 从任意火漆/互动/胶囊 JSON 对象中安全提取声明的合法语音文件名集合。 */
    fun collectVoiceFileNamesFromJson(root: JSONObject?): Set<String> {
        if (root == null) return emptySet()
        val result = LinkedHashSet<String>()
        collectVoiceFieldsRecursive(root, result, depth = 0)
        return result
    }

    /** 尝试从纯文件名或相对 `user_voice/<name>` 路径中提取合法白名单语音文件名；拒绝任何路径穿越。 */
    fun extractValidVoiceFileName(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        val trimmed = raw.trim()
        if (trimmed.contains("..") || trimmed.contains('\\') || trimmed.indexOf('\u0000') >= 0) {
            return null
        }
        if (isValidVoiceFileName(trimmed)) {
            return trimmed
        }
        val prefix = "$USER_VOICE_DIR_NAME/"
        if (trimmed.startsWith(prefix)) {
            val leaf = trimmed.removePrefix(prefix)
            return if (isValidVoiceFileName(leaf)) leaf else null
        }
        val marker = "/$USER_VOICE_DIR_NAME/"
        if (trimmed.contains(marker)) {
            val leaf = trimmed.substringAfterLast(marker)
            return if (isValidVoiceFileName(leaf)) leaf else null
        }
        return null
    }

    /** 生成符合白名单正则的新公开语音文件名（`vn_<32位十六进制>.m4a`）。 */
    fun generateVoiceFileName(): String {
        val token = UUID.randomUUID().toString().replace("-", "")
        return "vn_${token}.m4a"
    }

    /**
     * 安全读取普通公开语音目录（`user_voice/`）内指定白名单 M4A 文件原始字节：
     * - 严格校验文件名白名单与 canonical 目录边界（拒绝绝对路径、路径穿越、符号链接越界与暗室路径）；
     * - 实际读取阶段强制限制上限为 `MAX_VOICE_FILE_BYTES`（2 MiB）并复用 ISO-BMFF M4A 头校验。
     */
    fun readPublicVoiceFileBytes(voiceDir: File, voiceFileName: String?): ByteArray? {
        val safeName = voiceFileName?.trim()
        if (!isValidVoiceFileName(safeName)) return null
        val name = safeName!!
        if (!voiceDir.isDirectory) return null
        return try {
            val dirCanon = voiceDir.canonicalFile
            val rawTarget = File(dirCanon, name)
            if (Files.isSymbolicLink(rawTarget.toPath())) return null
            val target = rawTarget.canonicalFile
            if (target.parentFile != dirCanon || target.name != name || !target.isFile || !target.canRead()) {
                return null
            }
            val declaredLen = target.length()
            if (declaredLen < 12L || declaredLen > MAX_VOICE_FILE_BYTES.toLong()) {
                return null
            }
            val out = ByteArrayOutputStream(minOf(declaredLen.toInt(), MAX_VOICE_FILE_BYTES))
            val buf = ByteArray(IO_BUFFER_SIZE)
            var totalRead = 0
            BufferedInputStream(FileInputStream(target), IO_BUFFER_SIZE).use { input ->
                while (true) {
                    val remainingAllowed = (MAX_VOICE_FILE_BYTES + 1) - totalRead
                    if (remainingAllowed <= 0) return null
                    val n = input.read(buf, 0, minOf(buf.size, remainingAllowed))
                    if (n <= 0) break
                    totalRead += n
                    if (totalRead > MAX_VOICE_FILE_BYTES) {
                        return null
                    }
                    out.write(buf, 0, n)
                }
            }
            val bytes = out.toByteArray()
            if (bytes.size < 12 || bytes.size > MAX_VOICE_FILE_BYTES || !isValidM4aHeader(bytes)) {
                return null
            }
            bytes
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * 将已解密的伴侣语音字节安全原子写入普通公开语音目录（`user_voice/`）：
     * - 严格校验白名单文件名、`12..MAX_VOICE_FILE_BYTES` 长度与 M4A 文件头；
     * - 拒绝路径穿越、符号链接目标与暗室路径；
     * - 使用同目录临时文件 + `fd.sync()` + 原子替换；任何失败均清理临时文件并保留旧文件不受损。
     * - 若目标已存在且 `allowOverwriteDifferentContent == false`，仅在内容摘要一致时幂等成功，不同内容拒绝覆盖防冲突。
     */
    fun writePublicVoiceFileBytes(
        voiceDir: File,
        voiceFileName: String?,
        bytes: ByteArray?,
        allowOverwriteDifferentContent: Boolean = true,
        atomicReplace: ((File, File) -> Boolean)? = null,
    ): Boolean {
        val safeName = voiceFileName?.trim()
        if (!isValidVoiceFileName(safeName)) return false
        val name = safeName!!
        if (bytes == null || bytes.size < 12 || bytes.size > MAX_VOICE_FILE_BYTES) {
            return false
        }
        if (!isValidM4aHeader(bytes)) return false
        var tmpFile: File? = null
        return try {
            if (!voiceDir.exists() && !voiceDir.mkdirs() && !voiceDir.isDirectory) {
                return false
            }
            if (!voiceDir.isDirectory) return false
            val dirCanon = voiceDir.canonicalFile
            val rawTarget = File(dirCanon, name)
            if (Files.isSymbolicLink(rawTarget.toPath())) return false
            if (rawTarget.exists() && !rawTarget.isFile) return false
            val target = rawTarget.canonicalFile
            if (target.parentFile != dirCanon || target.name != name) {
                return false
            }
            if (target.isFile) {
                val existingMatches = try {
                    target.length() == bytes.size.toLong() && sha256Hex(target) == sha256Hex(bytes)
                } catch (_: Throwable) {
                    false
                }
                if (existingMatches) {
                    return true
                }
                if (!allowOverwriteDifferentContent) {
                    return false
                }
            }
            val token = UUID.randomUUID().toString().replace("-", "")
            val candidateTmp = File(dirCanon, ".$name.$token.tmp")
            tmpFile = candidateTmp
            FileOutputStream(candidateTmp).use { out ->
                out.write(bytes)
                out.flush()
                out.fd.sync()
            }
            val replaced = if (atomicReplace != null) {
                atomicReplace(candidateTmp, target)
            } else {
                replaceFileAtomically(candidateTmp, target)
            }
            if (!replaced) {
                return false
            }
            tmpFile = null
            true
        } catch (_: Throwable) {
            false
        } finally {
            tmpFile?.let { stale ->
                try {
                    if (stale.exists()) stale.delete()
                } catch (_: Throwable) {
                }
            }
        }
    }

    private fun replaceFileAtomically(source: File, target: File): Boolean {
        return try {
            Files.move(
                source.toPath(),
                target.toPath(),
                StandardCopyOption.REPLACE_EXISTING,
                StandardCopyOption.ATOMIC_MOVE,
            )
            true
        } catch (_: AtomicMoveNotSupportedException) {
            try {
                Files.move(
                    source.toPath(),
                    target.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                )
                true
            } catch (_: Throwable) {
                false
            }
        } catch (_: Throwable) {
            false
        }
    }

    /** 计算文件 64 位小写 SHA-256 十六进制摘要。 */
    fun sha256Hex(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(IO_BUFFER_SIZE)
        BufferedInputStream(FileInputStream(file), IO_BUFFER_SIZE).use { input ->
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                digest.update(buf, 0, n)
            }
        }
        return toLowerHex(digest.digest())
    }

    /** 计算字节数组 64 位小写 SHA-256 十六进制摘要。 */
    fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return toLowerHex(digest)
    }

    private fun collectFromLibraryJson(root: JSONObject, out: MutableSet<String>) {
        val albums = root.optJSONArray("albums")
        if (albums != null) {
            for (i in 0 until albums.length()) {
                val album = albums.optJSONObject(i) ?: continue
                collectAlbumVoices(album, out)
            }
        }
        val trashItems = root.optJSONArray("trashItems")
        if (trashItems != null) {
            for (i in 0 until trashItems.length()) {
                val entry = trashItems.optJSONObject(i) ?: continue
                collectVoiceFieldsRecursive(entry, out, depth = 0)
            }
        }
    }

    private fun collectAlbumVoices(album: JSONObject, out: MutableSet<String>) {
        collectVoiceObjectOrString(album.opt("voiceNote"), out)
        collectVoiceMap(album.optJSONObject("voiceNotes"), out)
        val photos = album.optJSONArray("photos") ?: return
        for (i in 0 until photos.length()) {
            val photo = photos.optJSONObject(i) ?: continue
            collectVoiceObjectOrString(photo.opt("voiceNote"), out)
            addIfValid(photo.optString("voiceFileName", ""), out)
        }
    }

    private fun collectFromMemoriesJson(root: JSONObject, out: MutableSet<String>) {
        collectVoiceMap(root.optJSONObject("voiceNotes"), out)
        collectVoiceObjectOrString(root.opt("voiceNote"), out)
        val whispers = root.optJSONObject("whispers")
        if (whispers != null) {
            collectVoiceFieldsRecursive(whispers, out, depth = 0)
        }
    }

    private fun collectFromRitualsJson(root: JSONObject, out: MutableSet<String>) {
        val capsuleKeys = listOf("timeCapsules", "capsules")
        for (key in capsuleKeys) {
            val arr = root.optJSONArray(key) ?: continue
            for (i in 0 until arr.length()) {
                val cap = arr.optJSONObject(i) ?: continue
                collectVoiceObjectOrString(cap.opt("voiceNote"), out)
                addIfValid(cap.optString("voiceFileName", ""), out)
            }
        }
        collectVoiceMap(root.optJSONObject("voiceNotes"), out)
    }

    private fun collectVoiceFieldsRecursive(node: Any?, out: MutableSet<String>, depth: Int) {
        if (node == null || depth > 8) return
        when (node) {
            is JSONObject -> {
                if (node.has("voiceFileName") && !node.isNull("voiceFileName")) {
                    addIfValid(node.optString("voiceFileName", ""), out)
                }
                if (node.has("voiceNote") && !node.isNull("voiceNote")) {
                    collectVoiceObjectOrString(node.opt("voiceNote"), out)
                }
                if (node.has("voiceNotes") && !node.isNull("voiceNotes")) {
                    collectVoiceMap(node.optJSONObject("voiceNotes"), out)
                }
                val keys = node.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    if (key == "voiceFileName" || key == "voiceNote" || key == "voiceNotes") continue
                    val child = node.opt(key)
                    if (child is JSONObject || child is JSONArray) {
                        collectVoiceFieldsRecursive(child, out, depth + 1)
                    }
                }
            }
            is JSONArray -> {
                for (i in 0 until node.length()) {
                    collectVoiceFieldsRecursive(node.opt(i), out, depth + 1)
                }
            }
        }
    }

    private fun collectVoiceMap(mapObj: JSONObject?, out: MutableSet<String>) {
        if (mapObj == null) return
        val keys = mapObj.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            collectVoiceObjectOrString(mapObj.opt(key), out)
        }
    }

    private fun collectVoiceObjectOrString(raw: Any?, out: MutableSet<String>) {
        when (raw) {
            is String -> addIfValid(raw, out)
            is JSONObject -> {
                addIfValid(raw.optString("voiceFileName", ""), out)
                addIfValid(raw.optString("fileName", ""), out)
            }
            is JSONArray -> {
                for (i in 0 until raw.length()) {
                    collectVoiceObjectOrString(raw.opt(i), out)
                }
            }
        }
    }

    private fun addIfValid(raw: String?, out: MutableSet<String>) {
        val candidate = extractValidVoiceFileName(raw)
        if (candidate != null) {
            out.add(candidate)
        }
    }

    private fun readFourCcLower(bytes: ByteArray, offset: Int): String? {
        if (offset < 0 || offset + 4 > bytes.size) return null
        val chars = CharArray(4)
        for (i in 0 until 4) {
            val code = bytes[offset + i].toInt() and 0xFF
            if (code < 0x20 || code > 0x7E) return null
            chars[i] = code.toChar().lowercaseChar()
        }
        return String(chars)
    }

    private fun toLowerHex(bytes: ByteArray): String {
        val digits = "0123456789abcdef"
        val out = CharArray(bytes.size * 2)
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            out[i * 2] = digits[v ushr 4]
            out[i * 2 + 1] = digits[v and 0x0F]
        }
        return String(out)
    }
}
