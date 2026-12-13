package com.withyou.couple_photo_prototype

import android.media.MediaMetadataRetriever
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.io.RandomAccessFile
import java.lang.reflect.Method
import java.nio.charset.StandardCharsets

/**
 * 动态媒体探测与伴生视频提取器。
 *
 * 支持：
 * 1. Android Motion Photo V2 (XMP Container:Directory / GCamera:MotionPhoto)
 * 2. Android Motion Photo V1 (XMP GCamera:MicroVideo + MicroVideoOffset 及常见 OEM 变体)
 * 3. MP4 `ftyp` 签名尾部扫描二级兜底（兼容三星/华为/小米/OPPO/vivo 非标准封装）
 * 4. 多帧 GIF (`animated_gif`) 与多帧 WebP (`animated_webp`) 精确识别
 */
object MotionPhotoParser {
    const val MEDIA_TYPE_STILL = "still"
    const val MEDIA_TYPE_MOTION_PHOTO = "motion_photo"
    const val MEDIA_TYPE_ANIMATED_GIF = "animated_gif"
    const val MEDIA_TYPE_ANIMATED_WEBP = "animated_webp"
    const val MEDIA_TYPE_ANIMATED_PNG = "animated_png"

    const val SOURCE_XMP_V2 = "xmp_v2"
    const val SOURCE_XMP_V1 = "xmp_v1"
    const val SOURCE_MP4_FTYP_SCAN = "mp4_ftyp_scan"

    private const val MAX_MOTION_SCAN_FILE_BYTES = 100L * 1024L * 1024L
    private const val MAX_XMP_PREFIX_SCAN_BYTES = 512 * 1024
    private const val MAX_XMP_TAIL_SCAN_BYTES = 256 * 1024
    private const val MAX_QUICK_EOI_TAIL_SCAN_BYTES = 64 * 1024
    private const val MAX_JPEG_SEGMENTS = 256
    private const val MAX_WEBP_CHUNKS = 10_000
    private const val MAX_PNG_CHUNKS = 4_096
    private const val MAX_MP4_TOP_LEVEL_BOXES = 256
    private const val OFFSET_TOLERANCE_BACKWARD = 128L
    private const val OFFSET_TOLERANCE_FORWARD = 4096L
    private const val MIN_EMBEDDED_MP4_OFFSET = 16L
    private const val MIN_EMBEDDED_MP4_LENGTH = 32L
    private const val COPY_BUFFER_SIZE = 32 * 1024
    private const val SCAN_BUFFER_SIZE = 64 * 1024
    private const val EXTRACT_SPACE_SAFETY_MARGIN_BYTES = 32L * 1024L * 1024L
    private const val METADATA_KEY_VIDEO_ROTATION_CODE = 24

    private val osRenameMethod: Method? by lazy {
        try {
            Class.forName("android.system.Os")
                .getMethod("rename", String::class.java, String::class.java)
        } catch (_: Throwable) {
            null
        }
    }

    private val XMP_STD_HEADER = "http://ns.adobe.com/xap/1.0/\u0000".toByteArray(StandardCharsets.ISO_8859_1)
    private val XMP_EXT_HEADER = "http://ns.adobe.com/xmp/extension/\u0000".toByteArray(StandardCharsets.ISO_8859_1)
    private val SAMSUNG_MARKER = "MotionPhoto_Data".toByteArray(StandardCharsets.US_ASCII)
    private val PNG_SIGNATURE = byteArrayOf(
        0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    )
    private val QUICK_OEM_MARKERS = listOf(
        "MotionPhoto_Data",
        "MotionPhoto",
        "MotionPhotoVideo",
        "MotionPhotoPresentationTimestampUs",
        "MicroVideo",
        "LivePhoto",
        "LivePhotoVideo",
        "Live_Photo",
        "MiCamera",
        "MiLivePhoto",
        "HyperOS",
        "OpCamera",
        "Oplus",
        "OplusLivePhoto",
        "ColorOS",
        "HwCamera",
        "Honor",
        "MagicOS",
        "Meizu",
        "Flyme",
        "vivo",
        "OriginOS",
        "SEFT",
        "LIVE_",
    )

    /**
     * R-04 (B-13)：仅匹配明确的“实况照片专用”结构化厂商标记，绝不包含普通静态照 EXIF 中常见的
     * 品牌名/系统名/相机名（如 Honor/vivo/Xiaomi/OPPO/Oplus/Huawei/Meizu/HyperOS/ColorOS/OriginOS/MagicOS/Flyme/MiCamera/OpCamera/HwCamera）。
     */
    private val STRICT_LIVE_OEM_MARKERS = listOf(
        "MotionPhoto_Data",
        "MotionPhotoVideo",
        "MotionPhotoPresentationTimestampUs",
        "LivePhotoVideo",
        "OplusLivePhoto",
        "OplusMotionPhotoOffset",
        "MiLivePhoto",
        "MiMotionPhotoOffset",
        "HwLivePhoto",
        "HwLivePhotoOffset",
        "HonorLivePhoto",
        "HonorMotionPhotoOffset",
        "VivoLivePhoto",
        "Live_Photo",
    )

    private val STRUCTURED_LIVE_TRAILER_REGEX = Regex(
        """(?i)\bLIVE_(?:PHOTO|\d{4,})\b""",
    )

    private val VIDEO_MIME_OR_SEMANTIC_REGEX = Regex(
        """(?i)(?:MotionPhoto(?:Video)?|LivePhotoVideo|video/(?:mp4|hevc|x-m4v|quicktime))""",
    )

    private val KNOWN_VIDEO_BRANDS = setOf(
        "isom", "iso2", "iso3", "iso4", "iso5", "iso6",
        "mp41", "mp42", "mp71", "mp4v", "avc1", "hvc1", "hev1", "av01",
        "m4v ", "M4V ", "qt  ", "3gp4", "3gp5", "3gp6", "3gp7", "3gp8", "3gp9",
        "3g2a", "f4v ", "mmp4", "dash", "msnv", "nvr1", "ndmp",
    )

    private val PURE_STILL_IMAGE_BRANDS = setOf(
        "heic", "heix", "hevc", "hevx", "heim", "heis",
        "mif1", "msf1", "avif", "avis", "miaf",
    )

    private val KNOWN_MP4_TOP_BOXES = setOf(
        "ftyp", "moov", "mdat", "free", "skip", "wide",
        "meta", "udta", "uuid", "moof", "mfra", "pdin",
        "styp", "sidx", "emsg", "prft", "edts",
    )

    private val MOTION_PHOTO_FLAG_REGEX = Regex(
        """(?i)(?:[A-Za-z0-9_-]+:)?(?:MotionPhoto|LivePhoto|IsLivePhoto)\s*=\s*["'](?:1|true)["']|(?:[A-Za-z0-9_-]+:)?MotionPhotoPresentationTimestampUs\s*=\s*["'][1-9]\d*["']|<[A-Za-z0-9_-]*:?(?:MotionPhoto|LivePhoto|IsLivePhoto)>\s*(?:1|true)\s*</[A-Za-z0-9_-]*:?(?:MotionPhoto|LivePhoto|IsLivePhoto)>""",
    )
    private val MICRO_VIDEO_FLAG_REGEX = Regex(
        """(?i)(?:[A-Za-z0-9_-]+:)?(?:MicroVideo|LivePhoto|IsLivePhoto)\s*=\s*["'](?:1|true)["']|<[A-Za-z0-9_-]*:?(?:MicroVideo|LivePhoto|IsLivePhoto)>\s*(?:1|true)\s*</[A-Za-z0-9_-]*:?(?:MicroVideo|LivePhoto|IsLivePhoto)>""",
    )
    private val MICRO_VIDEO_OFFSET_REGEX = Regex(
        """(?i)(?:[A-Za-z0-9_-]+:)?(?:MicroVideoOffset|MotionPhotoOffset|LivePhotoOffset|VideoOffset|OplusMotionPhotoOffset|MiMotionPhotoOffset|HwLivePhotoOffset|HonorMotionPhotoOffset)\s*=\s*["'](\d+)["']|<[A-Za-z0-9_-]*:?(?:MicroVideoOffset|MotionPhotoOffset|LivePhotoOffset|VideoOffset|OplusMotionPhotoOffset|MiMotionPhotoOffset|HwLivePhotoOffset|HonorMotionPhotoOffset)>\s*(\d+)\s*</[A-Za-z0-9_-]*:?(?:MicroVideoOffset|MotionPhotoOffset|LivePhotoOffset|VideoOffset|OplusMotionPhotoOffset|MiMotionPhotoOffset|HwLivePhotoOffset|HonorMotionPhotoOffset)>""",
    )
    private val DIRECTORY_BLOCK_REGEX = Regex(
        """(?is)<(?:[A-Za-z0-9_-]+:)?Directory\b[^>]*>.*?</(?:[A-Za-z0-9_-]+:)?Directory>""",
    )
    private val RDF_LI_REGEX = Regex(
        """(?is)<rdf:li\b[^>]*/>|<rdf:li\b[^>]*>.*?</rdf:li>""",
    )
    private val CONTAINER_ITEM_REGEX = Regex(
        """(?is)<(?:[A-Za-z0-9_-]+:)?Item\b[^>]*/>|<(?:[A-Za-z0-9_-]+:)?Item\b[^>]*>.*?</(?:[A-Za-z0-9_-]+:)?Item>""",
    )

    data class MotionVideoInfo(
        val durationMs: Int,
        val hasAudio: Boolean,
        val width: Int? = null,
        val height: Int? = null,
        val rotation: Int? = null,
    )

    data class EmbeddedVideoRange(
        val offset: Long,
        val length: Long,
        val source: String,
    )

    data class MotionMediaMetadata(
        val mediaType: String,
        val motionVideoPath: String? = null,
        val motionDurationMs: Int? = null,
        val hasMotionAudio: Boolean? = null,
        val motionWidth: Int? = null,
        val motionHeight: Int? = null,
        val motionRotation: Int? = null,
    )

    private data class DirectoryItem(
        val mime: String?,
        val semantic: String?,
        val length: Long,
        val padding: Long,
    )

    private data class CandidateHint(
        val offset: Long,
        val length: Long,
        val source: String,
    )

    fun companionBaseName(photoFile: File): String = photoFile.name.removeSuffix(".photo")

    fun companionVideoFile(photoFile: File): File =
        File(photoFile.parentFile, "${companionBaseName(photoFile)}.motion.mp4")

    fun companionTempFile(photoFile: File): File =
        File(photoFile.parentFile, "${companionBaseName(photoFile)}.motion.part")

    /**
     * 对已落盘的原图执行三级动态媒体探测，并在识别为实况照片时原子提取伴生 `.motion.mp4`。
     * 任何提取或校验失败均安全清理临时/无效文件并优雅降级为 `"still"`，绝不修改原图。
     */
    fun inspectAndExtract(
        photoFile: File,
        targetVideoFile: File = companionVideoFile(photoFile),
        tempVideoFile: File = companionTempFile(photoFile),
        precomputedCandidates: List<EmbeddedVideoRange>? = null,
        videoProbe: (File) -> MotionVideoInfo? = ::probeWithAndroidMediaMetadataRetriever,
    ): MotionMediaMetadata {
        if (!photoFile.isFile || photoFile.length() < 12L) {
            return MotionMediaMetadata(MEDIA_TYPE_STILL)
        }
        return try {
            // 断点恢复幂等复用：若伴生视频已存在且可正常解码，直接复用元数据。
            if (targetVideoFile.isFile && targetVideoFile.length() > 0L) {
                val existingInfo = safeProbe(targetVideoFile, videoProbe)
                if (existingInfo != null) {
                    return MotionMediaMetadata(
                        mediaType = MEDIA_TYPE_MOTION_PHOTO,
                        motionVideoPath = targetVideoFile.absolutePath,
                        motionDurationMs = existingInfo.durationMs,
                        hasMotionAudio = existingInfo.hasAudio,
                        motionWidth = existingInfo.width,
                        motionHeight = existingInfo.height,
                        motionRotation = existingInfo.rotation,
                    )
                }
                targetVideoFile.delete()
            }

            val header = readHeaderBytes(photoFile, 12) ?: return MotionMediaMetadata(MEDIA_TYPE_STILL)

            if (isGifHeader(header)) {
                val animated = isAnimatedGif(photoFile)
                return MotionMediaMetadata(if (animated) MEDIA_TYPE_ANIMATED_GIF else MEDIA_TYPE_STILL)
            }

            if (isWebpHeader(header)) {
                val animated = isAnimatedWebp(photoFile)
                return MotionMediaMetadata(if (animated) MEDIA_TYPE_ANIMATED_WEBP else MEDIA_TYPE_STILL)
            }

            if (isPngHeader(header)) {
                val animated = isAnimatedPng(photoFile)
                return MotionMediaMetadata(if (animated) MEDIA_TYPE_ANIMATED_PNG else MEDIA_TYPE_STILL)
            }

            val candidates = precomputedCandidates ?: findEmbeddedVideoCandidates(photoFile)
            for (candidate in candidates) {
                val extracted = extractAndVerifyCandidate(
                    photoFile = photoFile,
                    range = candidate,
                    targetVideoFile = targetVideoFile,
                    tempVideoFile = tempVideoFile,
                    videoProbe = videoProbe,
                )
                if (extracted != null) {
                    return extracted
                }
            }

            MotionMediaMetadata(MEDIA_TYPE_STILL)
        } catch (_: Exception) {
            tempVideoFile.delete()
            MotionMediaMetadata(MEDIA_TYPE_STILL)
        }
    }

    /**
     * 仅执行多帧 GIF 判定（单帧 GIF 返回 false，归为 `"still"`）。
     */
    fun isAnimatedGif(file: File): Boolean {
        if (!file.isFile || file.length() < 14L) return false
        return try {
            BufferedInputStream(FileInputStream(file), 8192).use { input ->
                isAnimatedGif(input)
            }
        } catch (_: Exception) {
            false
        }
    }

    fun isAnimatedGif(input: InputStream): Boolean {
        return try {
            val header = ByteArray(6)
            if (!readFully(input, header) || !isGifHeader(header)) return false
            val lsd = ByteArray(7)
            if (!readFully(input, lsd)) return false
            val packed = lsd[4].toInt() and 0xFF
            if ((packed and 0x80) != 0) {
                val gctSize = 3L * (1L shl ((packed and 0x07) + 1))
                if (!skipFully(input, gctSize)) return false
            }

            var frameCount = 0
            while (true) {
                val blockId = input.read()
                if (blockId == -1 || blockId == 0x3B) break
                when (blockId) {
                    0x00 -> continue
                    0x2C -> {
                        frameCount++
                        if (frameCount > 1) return true
                        val descriptor = ByteArray(9)
                        if (!readFully(input, descriptor)) break
                        val imgPacked = descriptor[8].toInt() and 0xFF
                        if ((imgPacked and 0x80) != 0) {
                            val lctSize = 3L * (1L shl ((imgPacked and 0x07) + 1))
                            if (!skipFully(input, lctSize)) break
                        }
                        if (input.read() == -1) break // LZW minimum code size
                        if (!skipGifSubBlocks(input)) break
                    }
                    0x21 -> {
                        if (input.read() == -1) break // Extension label
                        if (!skipGifSubBlocks(input)) break
                    }
                    else -> break
                }
            }
            frameCount > 1
        } catch (_: Exception) {
            false
        }
    }

    /**
     * 仅执行多帧 APNG 判定（解析 PNG `acTL` 块且 `num_frames > 1`，单帧或普通 PNG 返回 false）。
     */
    fun isAnimatedPng(file: File): Boolean {
        if (!file.isFile || file.length() < 33L) return false
        return try {
            BufferedInputStream(FileInputStream(file), 8192).use { input ->
                isAnimatedPng(input)
            }
        } catch (_: Exception) {
            false
        }
    }

    fun isAnimatedPng(input: InputStream): Boolean {
        return try {
            val sig = ByteArray(8)
            if (!readFully(input, sig) || !isPngHeader(sig)) return false
            val chunkHeader = ByteArray(8)
            var chunksRead = 0
            while (chunksRead < MAX_PNG_CHUNKS) {
                chunksRead++
                if (!readFully(input, chunkHeader)) break
                val chunkLength = readUInt32BE(chunkHeader, 0)
                if (chunkLength < 0L || chunkLength > 64L * 1024L * 1024L) break
                val type = String(chunkHeader, 4, 4, StandardCharsets.US_ASCII)
                when (type) {
                    "acTL" -> {
                        if (chunkLength >= 8L) {
                            val actlData = ByteArray(8)
                            if (!readFully(input, actlData)) return false
                            val numFrames = readUInt32BE(actlData, 0)
                            return numFrames > 1L
                        }
                        return false
                    }
                    "IDAT", "IEND" -> return false
                    else -> {
                        // 跳过当前块数据 + 4 字节 CRC
                        if (!skipFully(input, chunkLength + 4L)) break
                    }
                }
            }
            false
        } catch (_: Exception) {
            false
        }
    }

    /**
     * R-04 (B-13)：严格判断文件是否包含“结构化实况照片元数据”证据（供省空间模式跳过重编码防裁断伴生视频轨）：
     * - 绝不把 EXIF 普通厂商名（Honor/vivo/Xiaomi/OPPO/Huawei/Meizu）或普通内嵌缩略图（FF D8 FF）或 UltraHDR GainMap Directory 误判为实况；
     * - 仅在检测到明确的结构化 XMP 实况标记（`MotionPhoto="1"` / `MicroVideo="1"` / 正值视频偏移 / 含视频项的 `Container:Directory`）
     *   或明确的实况专用厂商标记（`MotionPhoto_Data` / `OplusLivePhoto` / `MiLivePhoto` / `LIVE_<digits>` 等）时返回 `true`。
     */
    fun hasMotionPhotoHint(photoFile: File): Boolean {
        if (!photoFile.isFile || photoFile.length() < 16L || photoFile.length() > MAX_MOTION_SCAN_FILE_BYTES) {
            return false
        }
        return try {
            RandomAccessFile(photoFile, "r").use { raf ->
                hasStructuredMotionPhotoEvidence(raf, raf.length())
            }
        } catch (_: Exception) {
            false
        }
    }

    /**
     * B-13：省空间模式重编码保护守卫——动图（GIF/WebP/APNG）及实况照片（含国产 Android 14-16 OEM 实况标记）
     * 一律跳过有损重压，严防静默截断内嵌伴生视频轨。
     */
    fun shouldSkipSpaceSaverTranscode(
        photoFile: File,
        precomputedCandidates: List<EmbeddedVideoRange>? = null,
    ): Boolean {
        if (!photoFile.isFile || photoFile.length() < 12L) return false
        if (isAnimatedGif(photoFile) || isAnimatedWebp(photoFile) || isAnimatedPng(photoFile)) {
            return true
        }
        val candidates = precomputedCandidates ?: findEmbeddedVideoCandidates(photoFile)
        if (candidates.isNotEmpty()) return true
        return hasMotionPhotoHint(photoFile)
    }

    /**
     * B-13：统一 EXIF 8 种方向标签的显示宽高归一化（纯函数，覆盖导入与导出管线）：
     * EXIF 5(TRANSPOSE) / 6(ROTATE_90) / 7(TRANSVERSE) / 8(ROTATE_270) 交换宽高，其余保持原顺序。
     */
    fun normalizeExifDimensions(rawWidth: Int, rawHeight: Int, exifOrientation: Int): Pair<Int, Int> {
        return when (exifOrientation) {
            5, 6, 7, 8 -> rawHeight to rawWidth
            else -> rawWidth to rawHeight
        }
    }

    /**
     * 只读极速探测本地图片动态类型（不提取伴生视频，供内置选图器批量识别角标复用）。
     */
    fun probeMediaKind(file: File): String {
        if (!file.isFile || file.length() < 12L) return MEDIA_TYPE_STILL
        return try {
            val header = readHeaderBytes(file, 12) ?: return MEDIA_TYPE_STILL
            when {
                isGifHeader(header) -> if (isAnimatedGif(file)) MEDIA_TYPE_ANIMATED_GIF else MEDIA_TYPE_STILL
                isWebpHeader(header) -> if (isAnimatedWebp(file)) MEDIA_TYPE_ANIMATED_WEBP else MEDIA_TYPE_STILL
                isPngHeader(header) -> if (isAnimatedPng(file)) MEDIA_TYPE_ANIMATED_PNG else MEDIA_TYPE_STILL
                else -> if (findEmbeddedVideoCandidates(file).isNotEmpty()) MEDIA_TYPE_MOTION_PHOTO else MEDIA_TYPE_STILL
            }
        } catch (_: Exception) {
            MEDIA_TYPE_STILL
        }
    }

    /**
     * 仅执行多帧 WebP 判定（需满足 VP8X Animation flag (0x02) 或 ANIM 块，且至少 2 个 ANMF 块）。
     */
    fun isAnimatedWebp(file: File): Boolean {
        if (!file.isFile || file.length() < 20L) return false
        return try {
            RandomAccessFile(file, "r").use { raf ->
                val fileSize = raf.length()
                val header = ByteArray(12)
                raf.readFully(header)
                if (!isWebpHeader(header)) return false

                val riffSize = readUInt32LE(header, 4)
                val endPos = if (riffSize > 0L) minOf(fileSize, 8L + riffSize) else fileSize
                var pos = 12L
                var hasVp8xAnimationFlag = false
                var hasAnimChunk = false
                var anmfCount = 0
                var chunksRead = 0
                val chunkHeader = ByteArray(8)

                while (pos + 8L <= endPos && chunksRead < MAX_WEBP_CHUNKS) {
                    chunksRead++
                    raf.seek(pos)
                    raf.readFully(chunkHeader)
                    val fourCC = String(chunkHeader, 0, 4, StandardCharsets.US_ASCII)
                    val chunkSize = readUInt32LE(chunkHeader, 4)
                    val dataStart = pos + 8L
                    if (chunkSize < 0L || dataStart + chunkSize > fileSize) break

                    when (fourCC) {
                        "VP8X" -> {
                            if (chunkSize >= 10L) {
                                val flags = raf.read()
                                if (flags >= 0 && (flags and 0x02) != 0) {
                                    hasVp8xAnimationFlag = true
                                }
                            }
                        }
                        "ANIM" -> {
                            hasAnimChunk = true
                        }
                        "ANMF" -> {
                            anmfCount++
                            if ((hasVp8xAnimationFlag || hasAnimChunk) && anmfCount >= 2) {
                                return true
                            }
                        }
                    }

                    val paddedSize = chunkSize + (chunkSize and 1L)
                    val nextPos = dataStart + paddedSize
                    if (nextPos <= pos) break
                    pos = nextPos
                }
                (hasVp8xAnimationFlag || hasAnimChunk) && anmfCount >= 2
            }
        } catch (_: Exception) {
            false
        }
    }

    /**
     * 快速判定普通静态 JPEG 是否以 EOI (`0xFF 0xD9`，允许末尾至多 4 字节 `0x00` 填充) 结束。
     * 用于在绝大多数静态照片导入时以 O(1) 跳过全文件 `ftyp` 尾部扫描。
     */
    internal fun isJpegEndingAtEoi(raf: RandomAccessFile, fileSize: Long): Boolean {
        if (fileSize < 4L) return false
        val soi = ByteArray(2)
        raf.seek(0L)
        if (raf.read(soi) != 2) return false
        if ((soi[0].toInt() and 0xFF) != 0xFF || (soi[1].toInt() and 0xFF) != 0xD8) {
            return false
        }
        val tailLen = minOf(6L, fileSize).toInt()
        val tail = ByteArray(tailLen)
        raf.seek(fileSize - tailLen.toLong())
        raf.readFully(tail)
        var end = tail.lastIndex
        var trailingZeros = 0
        while (end >= 1 && trailingZeros < 4 && tail[end] == 0.toByte()) {
            end--
            trailingZeros++
        }
        return end >= 1 &&
            (tail[end - 1].toInt() and 0xFF) == 0xFF &&
            (tail[end].toInt() and 0xFF) == 0xD9
    }

    /**
     * 快速检查头部 XMP/APP 段及尾部小窗口是否含实况照片标识或厂商包装，
     * 防止国产机（魅族/小米/OPPO/vivo/华为等）尾部附加厂商数据或末字节为 FF D9 的实况 JPEG 被过早短路。
     */
    internal fun hasQuickMotionXmpOrOemHint(raf: RandomAccessFile, fileSize: Long): Boolean {
        val headerXmp = mutableListOf<String>()
        extractJpegApp1Xmp(raf, fileSize, headerXmp)
        if (headerXmp.any { looksLikeMotionXmp(it) }) {
            return true
        }
        // 检查头部前 32KB 是否包含非标准 APP 段内的厂商实况标签
        val headScanLen = minOf(fileSize, 32L * 1024L).toInt()
        if (headScanLen > 16) {
            val headBytes = ByteArray(headScanLen)
            raf.seek(0L)
            raf.readFully(headBytes)
            val headLatin = String(headBytes, StandardCharsets.ISO_8859_1)
            if (containsQuickOemHint(headLatin)) {
                return true
            }
        }
        // 检查尾部小窗口（最多 64KB）是否含 ftyp / OEM 实况标记 / 尾部嵌套缩略图导致末字节恰为 FF D9
        if (fileSize > 64L) {
            val tailScanLen = minOf(fileSize, MAX_QUICK_EOI_TAIL_SCAN_BYTES.toLong()).toInt()
            val tailBytes = ByteArray(tailScanLen)
            raf.seek(fileSize - tailScanLen.toLong())
            raf.readFully(tailBytes)
            val tailLatin = String(tailBytes, StandardCharsets.ISO_8859_1)
            if (tailLatin.contains("ftyp") || containsQuickOemHint(tailLatin)) {
                return true
            }
            // 若末尾 64KB 内存在次级 SOI (FF D8 FF)，说明尾部可能附加了厂商缩略图（末字节恰好为 FF D9）
            val startIdx = if (tailScanLen.toLong() == fileSize) 2 else 0
            for (i in startIdx until tailBytes.size - 2) {
                if ((tailBytes[i].toInt() and 0xFF) == 0xFF &&
                    (tailBytes[i + 1].toInt() and 0xFF) == 0xD8 &&
                    (tailBytes[i + 2].toInt() and 0xFF) == 0xFF
                ) {
                    return true
                }
            }
        }
        return false
    }

    private fun containsQuickOemHint(latin: String): Boolean {
        for (marker in QUICK_OEM_MARKERS) {
            if (latin.contains(marker, ignoreCase = true)) return true
        }
        return false
    }

    private fun hasStructuredMotionPhotoEvidence(raf: RandomAccessFile, fileSize: Long): Boolean {
        val headerXmp = mutableListOf<String>()
        extractJpegApp1Xmp(raf, fileSize, headerXmp)
        if (headerXmp.any { hasStructuredMotionXmpEvidence(it) }) {
            return true
        }
        val headScanLen = minOf(fileSize, 32L * 1024L).toInt()
        if (headScanLen > 16) {
            val headBytes = ByteArray(headScanLen)
            raf.seek(0L)
            raf.readFully(headBytes)
            val headLatin = String(headBytes, StandardCharsets.ISO_8859_1)
            if (containsStrictLiveOemMarker(headLatin)) {
                return true
            }
        }
        if (fileSize > 64L) {
            val tailScanLen = minOf(fileSize, MAX_QUICK_EOI_TAIL_SCAN_BYTES.toLong()).toInt()
            val tailBytes = ByteArray(tailScanLen)
            raf.seek(fileSize - tailScanLen.toLong())
            raf.readFully(tailBytes)
            val tailLatin = String(tailBytes, StandardCharsets.ISO_8859_1)
            if (containsStrictLiveOemMarker(tailLatin)) {
                return true
            }
        }
        return false
    }

    private fun containsStrictLiveOemMarker(latin: String): Boolean {
        for (marker in STRICT_LIVE_OEM_MARKERS) {
            if (latin.contains(marker, ignoreCase = true)) return true
        }
        return STRUCTURED_LIVE_TRAILER_REGEX.containsMatchIn(latin)
    }

    private fun hasStructuredMotionXmpEvidence(xml: String): Boolean {
        if (MOTION_PHOTO_FLAG_REGEX.containsMatchIn(xml)) return true
        if (MICRO_VIDEO_FLAG_REGEX.containsMatchIn(xml)) return true
        val offsetMatch = MICRO_VIDEO_OFFSET_REGEX.find(xml)
        if (offsetMatch != null) {
            val rawNum = offsetMatch.groupValues.drop(1).firstOrNull { it.isNotEmpty() }
            if ((rawNum?.toLongOrNull() ?: 0L) > 0L) return true
        }
        val directoryBlocks = DIRECTORY_BLOCK_REGEX.findAll(xml).map { it.value }.toList()
        for (block in directoryBlocks) {
            if (VIDEO_MIME_OR_SEMANTIC_REGEX.containsMatchIn(block)) return true
        }
        return false
    }

    /**
     * 合并 Extended XMP 多分片原始字节后再统一以 UTF-8 解码，防止多字节 UTF-8 字符跨分片截断乱码。
     */
    internal fun mergeExtendedXmpChunks(parts: List<Pair<Int, ByteArray>>): String {
        if (parts.isEmpty()) return ""
        val sorted = parts.sortedBy { it.first }
        val buffer = ByteArrayOutputStream()
        for ((_, bytes) in sorted) {
            if (bytes.isNotEmpty()) {
                buffer.write(bytes)
            }
        }
        return if (buffer.size() == 0) "" else String(buffer.toByteArray(), StandardCharsets.UTF_8)
    }

    /**
     * 查找图片中所有通过 MP4 容器结构校验的候选伴生视频区间，按置信优先级排序：
     * 1. 先检查头部 XMP/OEM 实况标识，仅在确认无实况特征且正常 JPEG EOI 结尾时才 O(1) 短路
     * 2. XMP V2 (`Container:Directory` / `GCamera:MotionPhoto` / OEM 变体)
     * 3. XMP V1 (`GCamera:MicroVideo` / `MotionPhotoOffset` / `LivePhotoOffset` + 偏移边界容错对齐)
     * 4. 尾部 MP4 `ftyp` 签名扫描二级兜底（兼容国产机与 HEIC/HEIF 实况）
     */
    fun findEmbeddedVideoCandidates(photoFile: File): List<EmbeddedVideoRange> {
        if (!photoFile.isFile) return emptyList()
        val fileSize = photoFile.length()
        if (fileSize < MIN_EMBEDDED_MP4_OFFSET + MIN_EMBEDDED_MP4_LENGTH || fileSize > MAX_MOTION_SCAN_FILE_BYTES) {
            return emptyList()
        }
        return try {
            RandomAccessFile(photoFile, "r").use { raf ->
                if (isJpegEndingAtEoi(raf, fileSize) && !hasQuickMotionXmpOrOemHint(raf, fileSize)) {
                    return emptyList()
                }
                val validated = mutableListOf<EmbeddedVideoRange>()
                val seenOffsets = mutableSetOf<Long>()

                fun tryAddHint(hint: CandidateHint) {
                    if (hint.offset < MIN_EMBEDDED_MP4_OFFSET || hint.offset >= fileSize) return
                    val direct = validateAndRefineMp4Range(
                        raf = raf,
                        fileSize = fileSize,
                        startOffset = hint.offset,
                        hintLength = hint.length,
                        source = hint.source,
                    )
                    if (direct != null) {
                        if (seenOffsets.add(direct.offset)) {
                            validated.add(direct)
                        }
                        return
                    }
                    // 偏移边界容错扫描：部分国产机型 XMP 偏移存在若干字节误差或前置 OEM 标记
                    val nearbyOffsets = findNearbyFtypOffsets(raf, fileSize, hint.offset)
                    for (candidateOffset in nearbyOffsets) {
                        val refined = validateAndRefineMp4Range(
                            raf = raf,
                            fileSize = fileSize,
                            startOffset = candidateOffset,
                            hintLength = fileSize - candidateOffset,
                            source = hint.source,
                        )
                        if (refined != null && seenOffsets.add(refined.offset)) {
                            validated.add(refined)
                            return
                        }
                    }
                }

                // 第一级：解析 XMP V2 与 V1
                val xmpBlocks = extractXmpBlocks(raf, fileSize)
                for (xmp in xmpBlocks) {
                    parseMotionPhotoV2Hints(xmp, fileSize).forEach(::tryAddHint)
                }
                for (xmp in xmpBlocks) {
                    parseMotionPhotoV1Hints(xmp, fileSize).forEach(::tryAddHint)
                }

                // 第二级兜底：当 XMP 无结果或偏移失效时，尾部扫描 MP4 `ftyp` 签名
                if (validated.isEmpty()) {
                    val scanned = scanMp4FtypCandidates(raf, fileSize)
                    for (range in scanned) {
                        if (seenOffsets.add(range.offset)) {
                            validated.add(range)
                        }
                    }
                }

                validated
            }
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun findNearbyFtypOffsets(raf: RandomAccessFile, fileSize: Long, baseOffset: Long): List<Long> {
        val windowStart = (baseOffset - OFFSET_TOLERANCE_BACKWARD).coerceAtLeast(MIN_EMBEDDED_MP4_OFFSET)
        val windowEnd = (baseOffset + OFFSET_TOLERANCE_FORWARD).coerceAtMost(fileSize)
        val windowLen = (windowEnd - windowStart).toInt()
        if (windowLen < 16) return emptyList()
        val buf = ByteArray(windowLen)
        raf.seek(windowStart)
        raf.readFully(buf)
        val hits = mutableListOf<Long>()
        var idx = 4
        while (idx <= buf.size - 4) {
            if (buf[idx] == 'f'.code.toByte() &&
                buf[idx + 1] == 't'.code.toByte() &&
                buf[idx + 2] == 'y'.code.toByte() &&
                buf[idx + 3] == 'p'.code.toByte()
            ) {
                val boxStart = windowStart + idx - 4L
                if (boxStart >= MIN_EMBEDDED_MP4_OFFSET && boxStart != baseOffset) {
                    val boxSize = readUInt32BE(buf, idx - 4)
                    if (boxSize in 16L..256L && boxStart + boxSize <= fileSize) {
                        hits.add(boxStart)
                    }
                }
            }
            idx++
        }
        hits.sortBy { kotlin.math.abs(it - baseOffset) }
        return hits
    }

    private fun extractAndVerifyCandidate(
        photoFile: File,
        range: EmbeddedVideoRange,
        targetVideoFile: File,
        tempVideoFile: File,
        videoProbe: (File) -> MotionVideoInfo?,
    ): MotionMediaMetadata? {
        tempVideoFile.delete()
        var committed = false
        try {
            val copied = copyRangeToTempFile(photoFile, range.offset, range.length, tempVideoFile)
            if (!copied) {
                tempVideoFile.delete()
                return null
            }
            if (!atomicRenameFile(tempVideoFile, targetVideoFile)) {
                tempVideoFile.delete()
                return null
            }
            committed = true

            val info = safeProbe(targetVideoFile, videoProbe)
            if (info == null || info.durationMs <= 0) {
                targetVideoFile.delete()
                return null
            }
            return MotionMediaMetadata(
                mediaType = MEDIA_TYPE_MOTION_PHOTO,
                motionVideoPath = targetVideoFile.absolutePath,
                motionDurationMs = info.durationMs,
                hasMotionAudio = info.hasAudio,
                motionWidth = info.width,
                motionHeight = info.height,
                motionRotation = info.rotation,
            )
        } catch (_: Exception) {
            if (committed) {
                targetVideoFile.delete()
            }
            tempVideoFile.delete()
            return null
        } finally {
            if (!committed) {
                tempVideoFile.delete()
            }
        }
    }

    private fun atomicRenameFile(source: File, target: File): Boolean {
        val renameMethod = osRenameMethod
        if (renameMethod != null) {
            try {
                renameMethod.invoke(null, source.absolutePath, target.absolutePath)
                return true
            } catch (_: Throwable) {
            }
        }
        if (target.exists()) {
            target.delete()
        }
        return source.renameTo(target)
    }

    private fun copyRangeToTempFile(
        sourceFile: File,
        offset: Long,
        length: Long,
        tempFile: File,
    ): Boolean {
        if (offset < MIN_EMBEDDED_MP4_OFFSET || length < MIN_EMBEDDED_MP4_LENGTH) return false
        if (offset + length > sourceFile.length()) return false
        val parentDir = tempFile.parentFile
        parentDir?.mkdirs()
        val usableSpace = parentDir?.usableSpace ?: 0L
        if (usableSpace > 0L && usableSpace < length + EXTRACT_SPACE_SAFETY_MARGIN_BYTES) {
            return false
        }
        var totalWritten = 0L
        RandomAccessFile(sourceFile, "r").use { raf ->
            raf.seek(offset)
            FileOutputStream(tempFile).use { out ->
                val buffer = ByteArray(COPY_BUFFER_SIZE)
                var remaining = length
                while (remaining > 0L) {
                    val toRead = minOf(remaining, buffer.size.toLong()).toInt()
                    val read = raf.read(buffer, 0, toRead)
                    if (read <= 0) return false
                    out.write(buffer, 0, read)
                    remaining -= read.toLong()
                    totalWritten += read.toLong()
                }
                out.flush()
                try {
                    out.fd.sync()
                } catch (_: Exception) {
                }
            }
        }
        return totalWritten == length && tempFile.length() == length
    }

    private fun extractXmpBlocks(raf: RandomAccessFile, fileSize: Long): List<String> {
        val blocks = mutableListOf<String>()
        val firstTwo = ByteArray(2)
        raf.seek(0L)
        if (raf.read(firstTwo) == 2 &&
            (firstTwo[0].toInt() and 0xFF) == 0xFF &&
            (firstTwo[1].toInt() and 0xFF) == 0xD8
        ) {
            extractJpegApp1Xmp(raf, fileSize, blocks)
        }
        if (blocks.isEmpty() || blocks.none { looksLikeMotionXmp(it) }) {
            extractGenericRangeXmp(raf, 0L, minOf(fileSize, MAX_XMP_PREFIX_SCAN_BYTES.toLong()).toInt(), blocks)
        }
        // 部分 HEIC/HEIF 实况图或厂商封装将 XMP/meta 置于文件尾部，若头部未找到则补扫尾部 256KB
        if (fileSize > MAX_XMP_PREFIX_SCAN_BYTES.toLong() && blocks.none { looksLikeMotionXmp(it) }) {
            val tailLen = minOf(fileSize, MAX_XMP_TAIL_SCAN_BYTES.toLong()).toInt()
            extractGenericRangeXmp(raf, fileSize - tailLen.toLong(), tailLen, blocks)
        }
        return blocks
    }

    private fun extractJpegApp1Xmp(raf: RandomAccessFile, fileSize: Long, out: MutableList<String>) {
        var pos = 2L
        var segments = 0
        val extParts = LinkedHashMap<String, MutableList<Pair<Int, ByteArray>>>()
        while (pos + 4L <= fileSize && segments < MAX_JPEG_SEGMENTS) {
            segments++
            raf.seek(pos)
            var b = raf.read()
            if (b != 0xFF) break
            while (b == 0xFF) {
                b = raf.read()
            }
            if (b == -1 || b == 0xD9 || b == 0xDA) break // EOI or SOS
            if (b == 0x01 || b in 0xD0..0xD7) {
                pos = raf.filePointer
                continue
            }
            val lenHi = raf.read()
            val lenLo = raf.read()
            if (lenHi < 0 || lenLo < 0) break
            val segLen = (lenHi shl 8) or lenLo
            if (segLen < 2) break
            val payloadStart = raf.filePointer
            val payloadLen = segLen - 2
            val nextPos = payloadStart + payloadLen
            if (nextPos > fileSize) break

            if (b == 0xE1 && payloadLen > XMP_STD_HEADER.size) {
                val payload = ByteArray(payloadLen)
                raf.readFully(payload)
                if (startsWithBytes(payload, XMP_STD_HEADER)) {
                    val xml = String(
                        payload,
                        XMP_STD_HEADER.size,
                        payload.size - XMP_STD_HEADER.size,
                        StandardCharsets.UTF_8,
                    )
                    out.add(xml)
                } else if (payload.size > XMP_EXT_HEADER.size + 40 && startsWithBytes(payload, XMP_EXT_HEADER)) {
                    val guidStart = XMP_EXT_HEADER.size
                    val guid = String(payload, guidStart, 32, StandardCharsets.US_ASCII)
                    val chunkOffset = readUInt32BE(payload, guidStart + 36).toInt()
                    val chunkData = payload.copyOfRange(guidStart + 40, payload.size)
                    extParts.getOrPut(guid) { mutableListOf() }.add(chunkOffset to chunkData)
                }
            }
            pos = nextPos
        }

        for ((_, parts) in extParts) {
            val joined = mergeExtendedXmpChunks(parts)
            if (joined.isNotEmpty()) {
                out.add(joined)
            }
        }
    }

    private fun extractGenericRangeXmp(
        raf: RandomAccessFile,
        startOffset: Long,
        readLen: Int,
        out: MutableList<String>,
    ) {
        if (readLen <= 0 || startOffset < 0L) return
        val bytes = ByteArray(readLen)
        raf.seek(startOffset)
        raf.readFully(bytes)
        val latin = String(bytes, StandardCharsets.ISO_8859_1)

        var foundAny = false
        var searchIndex = 0
        while (searchIndex < latin.length) {
            val start = latin.indexOf("<x:xmpmeta", searchIndex)
            if (start < 0) break
            val endTag = latin.indexOf("</x:xmpmeta>", start)
            if (endTag < 0) break
            val end = endTag + "</x:xmpmeta>".length
            val snippet = String(bytes, start, end - start, StandardCharsets.UTF_8)
            if (out.none { it == snippet }) {
                out.add(snippet)
            }
            foundAny = true
            searchIndex = end
        }

        if (!foundAny) {
            searchIndex = 0
            while (searchIndex < latin.length) {
                val start = latin.indexOf("<rdf:RDF", searchIndex)
                if (start < 0) break
                val endTag = latin.indexOf("</rdf:RDF>", start)
                if (endTag < 0) break
                val end = endTag + "</rdf:RDF>".length
                val snippet = String(bytes, start, end - start, StandardCharsets.UTF_8)
                if (out.none { it == snippet }) {
                    out.add(snippet)
                }
                searchIndex = end
            }
        }
    }

    private fun looksLikeMotionXmp(xml: String): Boolean =
        xml.contains("MotionPhoto", ignoreCase = true) ||
            xml.contains("MicroVideo", ignoreCase = true) ||
            xml.contains("LivePhoto", ignoreCase = true) ||
            xml.contains("Live_Photo", ignoreCase = true) ||
            xml.contains("Directory", ignoreCase = true) ||
            xml.contains("video/mp4", ignoreCase = true) ||
            xml.contains("video/hevc", ignoreCase = true) ||
            xml.contains("video/x-m4v", ignoreCase = true) ||
            xml.contains("video/quicktime", ignoreCase = true)

    private fun parseMotionPhotoV2Hints(xmp: String, fileSize: Long): List<CandidateHint> {
        val hasMotionFlag = MOTION_PHOTO_FLAG_REGEX.containsMatchIn(xmp)
        val directoryBlocks = DIRECTORY_BLOCK_REGEX.findAll(xmp).map { it.value }.toList()
        val containers = if (directoryBlocks.isNotEmpty()) directoryBlocks else listOf(xmp)
        val hints = mutableListOf<CandidateHint>()

        for (block in containers) {
            val rawItems = RDF_LI_REGEX.findAll(block).map { it.value }.toList().ifEmpty {
                CONTAINER_ITEM_REGEX.findAll(block).map { it.value }.toList()
            }
            if (rawItems.isEmpty()) continue

            val items = rawItems.map { itemXml ->
                DirectoryItem(
                    mime = extractXmlField(itemXml, "Mime"),
                    semantic = extractXmlField(itemXml, "Semantic"),
                    length = extractXmlField(itemXml, "Length")?.toLongOrNull() ?: 0L,
                    padding = extractXmlField(itemXml, "Padding")?.toLongOrNull() ?: 0L,
                )
            }

            for (i in items.indices) {
                val item = items[i]
                if (item.length <= 0L) continue
                val isVideoSemantic = item.semantic.equals("MotionPhoto", ignoreCase = true) ||
                    item.semantic.equals("MotionPhotoVideo", ignoreCase = true) ||
                    item.semantic.equals("MicroVideo", ignoreCase = true) ||
                    item.semantic.equals("LivePhoto", ignoreCase = true) ||
                    item.semantic.equals("LivePhotoVideo", ignoreCase = true) ||
                    item.semantic.equals("OplusMotionPhoto", ignoreCase = true) ||
                    item.semantic.equals("MiMotionPhoto", ignoreCase = true) ||
                    item.semantic.equals("Video", ignoreCase = true) ||
                    item.semantic.equals("EmbeddedVideo", ignoreCase = true)
                val isVideoMime = item.mime?.startsWith("video/", ignoreCase = true) == true
                if (!isVideoSemantic && !(hasMotionFlag && isVideoMime)) continue

                var trailing = item.padding.coerceAtLeast(0L)
                for (j in (i + 1) until items.size) {
                    trailing += items[j].length.coerceAtLeast(0L) + items[j].padding.coerceAtLeast(0L)
                }

                val exactOffset = fileSize - item.length - trailing
                if (exactOffset >= MIN_EMBEDDED_MP4_OFFSET && exactOffset + item.length <= fileSize) {
                    hints.add(CandidateHint(exactOffset, item.length, SOURCE_XMP_V2))
                }
                if (trailing > 0L) {
                    val tailOffset = fileSize - item.length
                    if (tailOffset >= MIN_EMBEDDED_MP4_OFFSET && tailOffset + item.length <= fileSize) {
                        hints.add(CandidateHint(tailOffset, item.length, SOURCE_XMP_V2))
                    }
                }
            }
        }
        return hints
    }

    private fun parseMotionPhotoV1Hints(xmp: String, fileSize: Long): List<CandidateHint> {
        val hasMicroVideo = MICRO_VIDEO_FLAG_REGEX.containsMatchIn(xmp) || MOTION_PHOTO_FLAG_REGEX.containsMatchIn(xmp)
        val matches = MICRO_VIDEO_OFFSET_REGEX.findAll(xmp).toList()
        if (matches.isEmpty()) return emptyList()
        if (!hasMicroVideo &&
            !xmp.contains("MicroVideo", ignoreCase = true) &&
            !xmp.contains("MotionPhoto", ignoreCase = true) &&
            !xmp.contains("LivePhoto", ignoreCase = true)
        ) {
            return emptyList()
        }

        val hints = mutableListOf<CandidateHint>()
        for (match in matches) {
            val rawOffset = match.groupValues[1].ifEmpty { match.groupValues[2] }
            val offsetFromEnd = rawOffset.toLongOrNull() ?: continue
            if (offsetFromEnd < MIN_EMBEDDED_MP4_LENGTH || offsetFromEnd >= fileSize) continue
            val startOffset = fileSize - offsetFromEnd
            if (startOffset >= MIN_EMBEDDED_MP4_OFFSET) {
                hints.add(CandidateHint(startOffset, offsetFromEnd, SOURCE_XMP_V1))
            }
        }
        return hints
    }

    private fun extractXmlField(snippet: String, fieldName: String): String? {
        val attrRegex = Regex("""(?i)(?:[A-Za-z0-9_-]+:)?$fieldName\s*=\s*["']([^"']+)["']""")
        attrRegex.find(snippet)?.groupValues?.getOrNull(1)?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }

        val elemRegex = Regex(
            """(?is)<(?:[A-Za-z0-9_-]+:)?$fieldName\b[^>]*>\s*([^<]+?)\s*</(?:[A-Za-z0-9_-]+:)?$fieldName>""",
        )
        return elemRegex.find(snippet)?.groupValues?.getOrNull(1)?.trim()?.takeIf { it.isNotEmpty() }
    }

    private fun scanMp4FtypCandidates(raf: RandomAccessFile, fileSize: Long): List<EmbeddedVideoRange> {
        val candidateOffsets = LinkedHashSet<Long>()
        val overlap = 20
        val buffer = ByteArray(SCAN_BUFFER_SIZE + overlap)
        var filePos = 0L
        var carry = 0

        while (filePos < fileSize) {
            val toRead = minOf(SCAN_BUFFER_SIZE.toLong(), fileSize - filePos).toInt()
            raf.seek(filePos)
            val read = raf.read(buffer, carry, toRead)
            if (read <= 0) break
            val total = carry + read
            val baseOffset = filePos - carry

            // 搜索三星经典标记 "MotionPhoto_Data"
            var idx = 0
            while (idx <= total - SAMSUNG_MARKER.size) {
                if (matchesBytesAt(buffer, idx, SAMSUNG_MARKER)) {
                    val afterMarker = baseOffset + idx + SAMSUNG_MARKER.size
                    if (afterMarker >= MIN_EMBEDDED_MP4_OFFSET && afterMarker < fileSize) {
                        candidateOffsets.add(afterMarker)
                    }
                    idx += SAMSUNG_MARKER.size
                } else {
                    idx++
                }
            }

            // 搜索所有 ISO BMFF "ftyp" box 签名
            idx = 4
            while (idx <= total - 4) {
                if (buffer[idx] == 'f'.code.toByte() &&
                    buffer[idx + 1] == 't'.code.toByte() &&
                    buffer[idx + 2] == 'y'.code.toByte() &&
                    buffer[idx + 3] == 'p'.code.toByte()
                ) {
                    val boxStart = baseOffset + idx - 4L
                    if (boxStart >= MIN_EMBEDDED_MP4_OFFSET) {
                        val boxSize = readUInt32BE(buffer, idx - 4)
                        if (boxSize in 16L..256L && boxStart + boxSize <= fileSize) {
                            candidateOffsets.add(boxStart)
                        }
                    }
                }
                idx++
            }

            filePos += read.toLong()
            carry = minOf(overlap, total)
            if (carry > 0) {
                System.arraycopy(buffer, total - carry, buffer, 0, carry)
            }
        }

        val validRanges = mutableListOf<EmbeddedVideoRange>()
        for (offset in candidateOffsets) {
            val refined = validateAndRefineMp4Range(
                raf = raf,
                fileSize = fileSize,
                startOffset = offset,
                hintLength = fileSize - offset,
                source = SOURCE_MP4_FTYP_SCAN,
            )
            if (refined != null) {
                validRanges.add(refined)
            }
        }

        // 优先选择尾部余量最小且数据完整的 MP4 区间
        validRanges.sortWith(
            compareBy<EmbeddedVideoRange> { fileSize - (it.offset + it.length) }
                .thenByDescending { it.length },
        )
        return validRanges
    }

    private fun validateAndRefineMp4Range(
        raf: RandomAccessFile,
        fileSize: Long,
        startOffset: Long,
        hintLength: Long,
        source: String,
    ): EmbeddedVideoRange? {
        if (startOffset < MIN_EMBEDDED_MP4_OFFSET || startOffset + 24L > fileSize) return null
        val ftypHeader = ByteArray(16)
        raf.seek(startOffset)
        raf.readFully(ftypHeader)
        val ftypSize = readUInt32BE(ftypHeader, 0)
        if (ftypSize !in 16L..256L || startOffset + ftypSize > fileSize) return null
        if (ftypHeader[4] != 'f'.code.toByte() ||
            ftypHeader[5] != 't'.code.toByte() ||
            ftypHeader[6] != 'y'.code.toByte() ||
            ftypHeader[7] != 'p'.code.toByte()
        ) {
            return null
        }

        val ftypBytes = ByteArray(ftypSize.toInt())
        raf.seek(startOffset)
        raf.readFully(ftypBytes)
        if (!hasValidVideoBrand(ftypBytes)) return null

        val limitEnd = if (hintLength > 0L && startOffset + hintLength <= fileSize) {
            startOffset + hintLength
        } else {
            fileSize
        }

        var pos = startOffset
        var hasMoov = false
        var hasMdat = false
        var lastValidEnd = startOffset
        var corruptBox = false
        var boxCount = 0
        val boxHeader = ByteArray(8)
        val extSizeBytes = ByteArray(8)

        while (pos + 8L <= fileSize && boxCount < MAX_MP4_TOP_LEVEL_BOXES) {
            boxCount++
            raf.seek(pos)
            raf.readFully(boxHeader)
            val rawSize = readUInt32BE(boxHeader, 0)
            if (!isPrintableAscii(boxHeader, 4, 4)) {
                break
            }
            val boxType = String(boxHeader, 4, 4, StandardCharsets.US_ASCII)
            if (boxType !in KNOWN_MP4_TOP_BOXES) {
                break
            }

            val boxSize: Long = when (rawSize) {
                0L -> {
                    val targetEnd = if (pos < limitEnd) limitEnd else fileSize
                    targetEnd - pos
                }
                1L -> {
                    if (pos + 16L > fileSize) {
                        if (!hasMoov || !hasMdat) corruptBox = true
                        break
                    }
                    raf.readFully(extSizeBytes)
                    val ext = readUInt64BE(extSizeBytes, 0)
                    if (ext < 16L) {
                        if (!hasMoov || !hasMdat) corruptBox = true
                        break
                    }
                    ext
                }
                else -> rawSize
            }

            if (boxSize < 8L || pos + boxSize > fileSize) {
                if (!hasMoov || !hasMdat) corruptBox = true
                break
            }

            if (boxType == "moov") hasMoov = true
            if (boxType == "mdat") hasMdat = true
            pos += boxSize
            lastValidEnd = pos

            if (pos == limitEnd && hasMoov && hasMdat) {
                break
            }
        }

        val totalLength = lastValidEnd - startOffset
        if (corruptBox || !hasMoov || !hasMdat || totalLength < MIN_EMBEDDED_MP4_LENGTH) {
            return null
        }

        return EmbeddedVideoRange(
            offset = startOffset,
            length = totalLength,
            source = source,
        )
    }

    private fun hasValidVideoBrand(ftypBytes: ByteArray): Boolean {
        if (ftypBytes.size < 16) return false
        if (!isPrintableAscii(ftypBytes, 8, 4)) return false
        val majorBrand = String(ftypBytes, 8, 4, StandardCharsets.US_ASCII)
        var hasVideoBrand = isVideoBrand(majorBrand)
        var offset = 16
        while (offset + 4 <= ftypBytes.size) {
            if (isPrintableAscii(ftypBytes, offset, 4)) {
                val brand = String(ftypBytes, offset, 4, StandardCharsets.US_ASCII)
                if (isVideoBrand(brand)) {
                    hasVideoBrand = true
                }
            }
            offset += 4
        }
        if (majorBrand.lowercase() in PURE_STILL_IMAGE_BRANDS && !hasVideoBrand) {
            return false
        }
        return hasVideoBrand
    }

    private fun isVideoBrand(brand: String): Boolean {
        if (brand in KNOWN_VIDEO_BRANDS) return true
        val lower = brand.lowercase()
        return lower.startsWith("mp4") ||
            lower.startsWith("iso") ||
            lower.startsWith("3gp") ||
            lower.startsWith("m4v") ||
            lower == "hvc1" ||
            lower == "hev1" ||
            lower == "av01" ||
            lower == "qt  "
    }

    private fun safeProbe(file: File, videoProbe: (File) -> MotionVideoInfo?): MotionVideoInfo? = try {
        videoProbe(file)?.takeIf { it.durationMs > 0 }
    } catch (_: Exception) {
        null
    }

    /**
     * 使用 Android 原生 `MediaMetadataRetriever` 校验伴生 MP4 可解码性并读取时长与音轨状态。
     */
    fun probeWithAndroidMediaMetadataRetriever(videoFile: File): MotionVideoInfo? {
        if (!videoFile.isFile || videoFile.length() < MIN_EMBEDDED_MP4_LENGTH) return null
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(videoFile.absolutePath)
            val hasVideo = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO)
            val width = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            val height = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            val durationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toIntOrNull() ?: 0
            val isVideo = hasVideo.equals("yes", ignoreCase = true) || (width > 0 && height > 0)
            if (!isVideo || width <= 0 || height <= 0 || durationMs <= 0) {
                return null
            }
            val hasAudioRaw = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO)
            val hasAudio = hasAudioRaw.equals("yes", ignoreCase = true) ||
                hasAudioRaw == "1" ||
                hasAudioRaw.equals("true", ignoreCase = true)
            val rawRotation = retriever.extractMetadata(METADATA_KEY_VIDEO_ROTATION_CODE)?.toIntOrNull() ?: 0
            val normalizedRotation = ((rawRotation % 360) + 360) % 360
            MotionVideoInfo(
                durationMs = durationMs,
                hasAudio = hasAudio,
                width = width,
                height = height,
                rotation = normalizedRotation,
            )
        } catch (_: Exception) {
            null
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun readHeaderBytes(file: File, count: Int): ByteArray? = try {
        FileInputStream(file).use { input ->
            val buf = ByteArray(count)
            if (readFully(input, buf)) buf else null
        }
    } catch (_: Exception) {
        null
    }

    private fun isGifHeader(bytes: ByteArray): Boolean {
        if (bytes.size < 6) return false
        return bytes[0] == 'G'.code.toByte() &&
            bytes[1] == 'I'.code.toByte() &&
            bytes[2] == 'F'.code.toByte() &&
            bytes[3] == '8'.code.toByte() &&
            (bytes[4] == '7'.code.toByte() || bytes[4] == '9'.code.toByte()) &&
            bytes[5] == 'a'.code.toByte()
    }

    private fun isWebpHeader(bytes: ByteArray): Boolean {
        if (bytes.size < 12) return false
        return bytes[0] == 'R'.code.toByte() &&
            bytes[1] == 'I'.code.toByte() &&
            bytes[2] == 'F'.code.toByte() &&
            bytes[3] == 'F'.code.toByte() &&
            bytes[8] == 'W'.code.toByte() &&
            bytes[9] == 'E'.code.toByte() &&
            bytes[10] == 'B'.code.toByte() &&
            bytes[11] == 'P'.code.toByte()
    }

    private fun isPngHeader(bytes: ByteArray): Boolean {
        if (bytes.size < PNG_SIGNATURE.size) return false
        for (i in PNG_SIGNATURE.indices) {
            if (bytes[i] != PNG_SIGNATURE[i]) return false
        }
        return true
    }

    private fun skipGifSubBlocks(input: InputStream): Boolean {
        while (true) {
            val blockSize = input.read()
            if (blockSize == -1) return false
            if (blockSize == 0) return true
            if (!skipFully(input, blockSize.toLong())) return false
        }
    }

    private fun readFully(input: InputStream, buffer: ByteArray): Boolean {
        var offset = 0
        while (offset < buffer.size) {
            val read = input.read(buffer, offset, buffer.size - offset)
            if (read <= 0) return false
            offset += read
        }
        return true
    }

    private fun skipFully(input: InputStream, count: Long): Boolean {
        var remaining = count
        while (remaining > 0L) {
            val skipped = input.skip(remaining)
            if (skipped > 0L) {
                remaining -= skipped
            } else {
                if (input.read() == -1) return false
                remaining -= 1L
            }
        }
        return true
    }

    private fun startsWithBytes(data: ByteArray, prefix: ByteArray): Boolean {
        if (data.size < prefix.size) return false
        for (i in prefix.indices) {
            if (data[i] != prefix[i]) return false
        }
        return true
    }

    private fun matchesBytesAt(data: ByteArray, start: Int, needle: ByteArray): Boolean {
        if (start < 0 || start + needle.size > data.size) return false
        for (i in needle.indices) {
            if (data[start + i] != needle[i]) return false
        }
        return true
    }

    private fun isPrintableAscii(data: ByteArray, offset: Int, length: Int): Boolean {
        for (i in offset until (offset + length)) {
            val v = data[i].toInt() and 0xFF
            if (v < 0x20 || v > 0x7E) return false
        }
        return true
    }

    private fun readUInt32LE(data: ByteArray, offset: Int): Long =
        ((data[offset].toLong() and 0xFFL)) or
            ((data[offset + 1].toLong() and 0xFFL) shl 8) or
            ((data[offset + 2].toLong() and 0xFFL) shl 16) or
            ((data[offset + 3].toLong() and 0xFFL) shl 24)

    private fun readUInt32BE(data: ByteArray, offset: Int): Long =
        ((data[offset].toLong() and 0xFFL) shl 24) or
            ((data[offset + 1].toLong() and 0xFFL) shl 16) or
            ((data[offset + 2].toLong() and 0xFFL) shl 8) or
            ((data[offset + 3].toLong() and 0xFFL))

    private fun readUInt64BE(data: ByteArray, offset: Int): Long {
        var value = 0L
        for (i in 0 until 8) {
            value = (value shl 8) or (data[offset + i].toLong() and 0xFFL)
        }
        return value
    }
}
