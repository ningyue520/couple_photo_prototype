package com.withyou.couple_photo_prototype

import android.app.ActivityManager
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.os.Build
import androidx.exifinterface.media.ExifInterface
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.roundToInt

/**
 * 纯 JVM 媒体内容指纹与感知哈希核心算法（无 Android Framework 依赖，便于独立 JVM 单测）。
 */
internal object MediaFingerprintMath {
    private const val STREAM_BUFFER_SIZE = 32 * 1024

    /** 单趟流式计算文件 SHA-256（64 位小写十六进制）。 */
    fun computeSha256(file: File): String {
        BufferedInputStream(FileInputStream(file), STREAM_BUFFER_SIZE).use { input ->
            return computeSha256(input)
        }
    }

    /** 单趟流式计算输入流 SHA-256。 */
    fun computeSha256(input: InputStream): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(STREAM_BUFFER_SIZE)
        while (true) {
            val read = input.read(buffer)
            if (read <= 0) break
            digest.update(buffer, 0, read)
        }
        return toHex(digest.digest())
    }

    /**
     * 基于 9×8 灰度亮度矩阵（行主序 72 个 0..255 值）计算 64-bit 差分感知哈希 `dHash`（16 位小写 hex）。
     * 每行比较相邻列 `luma[y, x] > luma[y, x + 1]`，共 8 行 × 8 位 = 64 bit。
     */
    fun computeDHashFromLuma9x8(luma9x8: IntArray): String {
        require(luma9x8.size == 72) { "Expected 9x8 (72) luma samples, got ${luma9x8.size}" }
        var bits = 0L
        var bitIndex = 0
        for (y in 0 until 8) {
            val rowOffset = y * 9
            for (x in 0 until 8) {
                val left = luma9x8[rowOffset + x]
                val right = luma9x8[rowOffset + x + 1]
                if (left > right) {
                    bits = bits or (1L shl (63 - bitIndex))
                }
                bitIndex++
            }
        }
        return String.format(java.util.Locale.US, "%016x", bits)
    }

    /** 计算两个 16 位十六进制 dHash 的汉明距离（0..64），非法返回 -1。 */
    fun hammingDistance(hexA: String?, hexB: String?): Int {
        if (hexA.isNullOrBlank() || hexB.isNullOrBlank()) return -1
        val a = hexA.trim()
        val b = hexB.trim()
        if (a.length != 16 || b.length != 16) return -1
        return try {
            val va = java.lang.Long.parseUnsignedLong(a, 16)
            val vb = java.lang.Long.parseUnsignedLong(b, 16)
            java.lang.Long.bitCount(va xor vb)
        } catch (_: NumberFormatException) {
            -1
        }
    }

    /** 根据总内存（MB）与是否低内存设备判定内存分档。 */
    fun classifyMemoryTier(totalMemMb: Long, isLowRam: Boolean): String = when {
        isLowRam || totalMemMb <= 4_608L -> "low"
        totalMemMb <= 9_216L -> "mid"
        else -> "high"
    }

    fun toHex(bytes: ByteArray): String {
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
 * 媒体指纹、64-bit dHash、480px WebP 二级磁盘缩略图缓存（120MB LRU）与设备内存分档引擎。
 */
internal object MediaFingerprintAndThumbEngine {
    const val THUMB_CACHE_DIR_NAME = "thumb_cache"
    const val DEFAULT_THUMB_SHORT_EDGE = 480
    const val THUMB_WEBP_QUALITY = 82
    const val MAX_THUMB_CACHE_BYTES = 120L * 1024L * 1024L
    private const val MAX_THUMB_DECODE_PIXELS = 16_000_000L
    private const val LRU_WRITE_THRESHOLD = 20
    private const val LRU_MIN_INTERVAL_MS = 30_000L
    private const val RECENT_FILE_PROTECT_MS = 5_000L
    private const val ORPHAN_TMP_EXPIRE_MS = 60_000L

    private val lruWriteCounter = AtomicInteger(0)
    private val lastLruRunAtNs = AtomicLong(0L)
    private val lruScheduled = AtomicBoolean(false)
    private val lruExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "withyou-thumb-lru").apply {
            isDaemon = true
            priority = Thread.MIN_PRIORITY
        }
    }

    private fun normalizeValidSha256(raw: String?): String? {
        val normalized = raw?.trim()?.lowercase(Locale.US) ?: return null
        if (normalized.length != 64) return null
        return if (normalized.all { it in '0'..'9' || it in 'a'..'f' }) normalized else null
    }

    private fun isDirectChildOfCanonicalDir(file: File, canonicalDir: File): Boolean = try {
        file.canonicalFile.parentFile == canonicalDir
    } catch (_: Exception) {
        false
    }

    private fun atomicReplaceFile(source: File, target: File): Boolean {
        try {
            val osClass = Class.forName("android.system.Os")
            val renameMethod = osClass.getMethod("rename", String::class.java, String::class.java)
            renameMethod.invoke(null, source.absolutePath, target.absolutePath)
            return true
        } catch (_: Throwable) {
        }
        return source.renameTo(target)
    }

    private fun scheduleThrottledLru(cacheDir: File, maxBytes: Long = MAX_THUMB_CACHE_BYTES) {
        val count = lruWriteCounter.incrementAndGet()
        val nowNs = System.nanoTime()
        val lastNs = lastLruRunAtNs.get()
        val elapsedMs = if (lastNs == 0L) Long.MAX_VALUE else (nowNs - lastNs) / 1_000_000L
        val shouldRun = count >= LRU_WRITE_THRESHOLD || elapsedMs >= LRU_MIN_INTERVAL_MS
        if (!shouldRun) return
        if (!lruScheduled.compareAndSet(false, true)) return
        lruWriteCounter.set(0)
        lastLruRunAtNs.set(nowNs)
        try {
            lruExecutor.execute {
                try {
                    enforceThumbCacheLru(cacheDir, maxBytes)
                } catch (_: Throwable) {
                } finally {
                    lruScheduled.set(false)
                }
            }
        } catch (_: Throwable) {
            lruScheduled.set(false)
        }
    }

    data class ThumbAndHashResult(
        val thumbPath: String?,
        val dHash: String?,
        val sha256: String?,
    )

    data class DeviceMemoryTierInfo(
        val tier: String,
        val memoryClassMb: Int,
        val totalMemMb: Long,
        val isLowRam: Boolean,
    ) {
        fun toMap(): Map<String, Any> = mapOf(
            "tier" to tier,
            "memoryClassMb" to memoryClassMb,
            "totalMemMb" to totalMemMb,
            "isLowRam" to isLowRam,
        )
    }

    fun thumbCacheDir(context: Context): File =
        File(context.cacheDir, THUMB_CACHE_DIR_NAME).apply { mkdirs() }

    /**
     * 获取或构建指定原图的 480px WebP 磁盘缩略图并顺手计算 64-bit `dHash`。
     * 严禁对暗室文件调用本方法（零明文落盘底线）。
     */
    fun getOrBuildThumbnail(
        context: Context,
        sourceFile: File,
        knownSha256: String? = null,
        targetEdge: Int = DEFAULT_THUMB_SHORT_EDGE,
    ): ThumbAndHashResult {
        if (!sourceFile.isFile || sourceFile.length() <= 0L) {
            return ThumbAndHashResult(null, null, normalizeValidSha256(knownSha256))
        }
        val sha256 = normalizeValidSha256(knownSha256)
            ?: try {
                MediaFingerprintMath.computeSha256(sourceFile)
            } catch (_: Exception) {
                return ThumbAndHashResult(null, null, null)
            }

        val edge = targetEdge.coerceIn(160, 720)
        val cacheDir = thumbCacheDir(context)
        val canonicalCacheDir = try {
            cacheDir.canonicalFile
        } catch (_: Exception) {
            return ThumbAndHashResult(null, null, sha256)
        }
        val prefix = sha256.substring(0, 16)
        val thumbFile = File(canonicalCacheDir, "${prefix}_${edge}.webp")
        if (!isDirectChildOfCanonicalDir(thumbFile, canonicalCacheDir)) {
            return ThumbAndHashResult(null, null, sha256)
        }

        // 若磁盘缩略图已命中，触摸 mtime 维护 LRU 并顺手补算 dHash（轻量解码小缩略图 < 2ms）
        if (thumbFile.isFile && thumbFile.length() > 0L) {
            thumbFile.setLastModified(System.currentTimeMillis())
            val dHash = computeDHashFromSmallFile(thumbFile)
            return ThumbAndHashResult(thumbFile.absolutePath, dHash, sha256)
        }

        var decoded: Bitmap? = null
        var oriented: Bitmap? = null
        val tempFile = File(canonicalCacheDir, "${prefix}_${edge}.${UUID.randomUUID()}.tmp")
        if (!isDirectChildOfCanonicalDir(tempFile, canonicalCacheDir)) {
            return ThumbAndHashResult(null, null, sha256)
        }
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(sourceFile.absolutePath, bounds)
            val rawW = bounds.outWidth
            val rawH = bounds.outHeight
            if (rawW <= 0 || rawH <= 0) {
                return ThumbAndHashResult(null, null, sha256)
            }

            val shortRaw = minOf(rawW, rawH)
            val longRaw = maxOf(rawW, rawH)
            val maxLongAllowed = edge * 3
            var sampleSize = 1
            while (shortRaw / (sampleSize * 2) >= edge || longRaw / (sampleSize * 2) >= maxLongAllowed) {
                sampleSize *= 2
            }
            while ((rawW.toLong() / sampleSize) * (rawH.toLong() / sampleSize) > MAX_THUMB_DECODE_PIXELS &&
                sampleSize < 64
            ) {
                sampleSize *= 2
            }
            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            decoded = BitmapFactory.decodeFile(sourceFile.absolutePath, decodeOpts)
                ?: return ThumbAndHashResult(null, null, sha256)

            val orientation = try {
                ExifInterface(sourceFile.absolutePath).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
            } catch (_: Exception) {
                ExifInterface.ORIENTATION_NORMAL
            }

            oriented = applyExifAndScale(decoded, orientation, edge)
            if (oriented !== decoded) {
                decoded.recycle()
                decoded = null
            }

            val dHash = computeDHashFromBitmap(oriented)
            val format = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Bitmap.CompressFormat.WEBP_LOSSY
            } else {
                @Suppress("DEPRECATION")
                Bitmap.CompressFormat.WEBP
            }
            FileOutputStream(tempFile).use { out ->
                val ok = oriented.compress(format, THUMB_WEBP_QUALITY, out)
                if (!ok) {
                    tempFile.delete()
                    return ThumbAndHashResult(null, dHash, sha256)
                }
                out.flush()
                try {
                    out.fd.sync()
                } catch (_: Exception) {
                }
            }
            val committedPath = if (atomicReplaceFile(tempFile, thumbFile)) {
                scheduleThrottledLru(canonicalCacheDir, MAX_THUMB_CACHE_BYTES)
                thumbFile.absolutePath
            } else {
                tempFile.delete()
                if (thumbFile.isFile && thumbFile.length() > 0L) thumbFile.absolutePath else null
            }
            ThumbAndHashResult(committedPath, dHash, sha256)
        } catch (_: Throwable) {
            tempFile.delete()
            ThumbAndHashResult(null, null, sha256)
        } finally {
            try { oriented?.recycle() } catch (_: Exception) {}
            try { decoded?.recycle() } catch (_: Exception) {}
        }
    }

    /** 仅计算 dHash（不落盘缩略图，供无磁盘写入需求场景使用）。 */
    fun computeDHashFromBitmap(bitmap: Bitmap): String? {
        var tiny: Bitmap? = null
        return try {
            tiny = Bitmap.createScaledBitmap(bitmap, 9, 8, true)
            val pixels = IntArray(72)
            tiny.getPixels(pixels, 0, 9, 0, 0, 9, 8)
            val luma = IntArray(72)
            for (i in 0 until 72) {
                val px = pixels[i]
                val r = (px ushr 16) and 0xFF
                val g = (px ushr 8) and 0xFF
                val b = px and 0xFF
                luma[i] = (r * 77 + g * 150 + b * 29) ushr 8
            }
            MediaFingerprintMath.computeDHashFromLuma9x8(luma)
        } catch (_: Throwable) {
            null
        } finally {
            if (tiny != null && tiny !== bitmap) {
                try { tiny.recycle() } catch (_: Exception) {}
            }
        }
    }

    /** 离线备份恢复成功后必须调用，同步清空旧 `thumb_cache/` 与新 `thumb_pyramid_v11/`，防止脏缓存。 */
    fun clearThumbCache(context: Context): Long {
        var reclaimed = 0L
        val dir = File(context.cacheDir, THUMB_CACHE_DIR_NAME)
        if (dir.isDirectory) {
            dir.listFiles()?.forEach { file ->
                if (file.isFile) {
                    val len = file.length()
                    if (file.delete()) reclaimed += len
                }
            }
        }
        val pyramidDir = File(context.cacheDir, "thumb_pyramid_v11")
        if (pyramidDir.isDirectory) {
            pyramidDir.listFiles()?.forEach { file ->
                if (file.isFile) {
                    val len = file.length()
                    if (file.delete()) reclaimed += len
                }
            }
        }
        return reclaimed
    }

    /** 按 SHA-256 精确清除对应照片的全部明文缩略图缓存（含旧 `thumb_cache/` 与新 `thumb_pyramid_v11/`）。 */
    fun evictThumbnailForSha256(context: Context, sha256: String?): Int {
        val normalized = sha256?.trim()?.lowercase(Locale.US) ?: return 0
        if (normalized.length < 16) return 0
        val prefix = normalized.substring(0, 16)
        if (!prefix.all { it in '0'..'9' || it in 'a'..'f' }) return 0
        var removed = 0
        val dir = File(context.cacheDir, THUMB_CACHE_DIR_NAME)
        if (dir.isDirectory) {
            val filePrefix = "${prefix}_"
            dir.listFiles()?.forEach { file ->
                if (file.isFile &&
                    file.name.startsWith(filePrefix) &&
                    (file.name.endsWith(".webp") || file.name.endsWith(".tmp"))
                ) {
                    if (file.delete()) removed++
                }
            }
        }
        val fullSha = normalizeValidSha256(normalized)
        if (fullSha != null) {
            val pyramidDir = File(context.cacheDir, "thumb_pyramid_v11")
            if (pyramidDir.isDirectory) {
                val fullPrefix = "${fullSha}_"
                pyramidDir.listFiles()?.forEach { file ->
                    if (file.isFile &&
                        file.name.startsWith(fullPrefix) &&
                        (file.name.endsWith(".webp") || file.name.endsWith(".tmp"))
                    ) {
                        if (file.delete()) removed++
                    }
                }
            }
        }
        return removed
    }

    /** 计算源图 SHA-256 并同步清除旧 `thumb_cache/` 与新 `thumb_pyramid_v11/` 明文缩略图。 */
    fun evictThumbnailForFile(context: Context, sourceFile: File?): Int {
        if (sourceFile == null || !sourceFile.isFile || !sourceFile.canRead()) return 0
        val sha256 = try {
            MediaFingerprintMath.computeSha256(sourceFile)
        } catch (_: Exception) {
            return 0
        }
        return evictThumbnailForSha256(context, sha256)
    }

    fun currentThumbPyramidBytes(context: Context): Long {
        val dir = File(context.cacheDir, "thumb_pyramid_v11")
        if (!dir.isDirectory) return 0L
        return dir.listFiles()?.filter { it.isFile }?.sumOf { it.length() } ?: 0L
    }

    fun currentThumbCacheBytes(context: Context): Long {
        val legacyDir = File(context.cacheDir, THUMB_CACHE_DIR_NAME)
        val legacyBytes = if (legacyDir.isDirectory) {
            legacyDir.listFiles()?.filter { it.isFile }?.sumOf { it.length() } ?: 0L
        } else {
            0L
        }
        return legacyBytes + currentThumbPyramidBytes(context)
    }

    fun getDeviceMemoryTier(context: Context): DeviceMemoryTierInfo {
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val memoryClassMb = am?.memoryClass ?: 256
        val isLowRam = am?.isLowRamDevice ?: false
        val info = ActivityManager.MemoryInfo()
        val totalMemMb = if (am != null) {
            am.getMemoryInfo(info)
            info.totalMem / (1024L * 1024L)
        } else {
            6_144L
        }
        val tier = MediaFingerprintMath.classifyMemoryTier(totalMemMb, isLowRam)
        return DeviceMemoryTierInfo(
            tier = tier,
            memoryClassMb = memoryClassMb,
            totalMemMb = totalMemMb,
            isLowRam = isLowRam,
        )
    }

    /** LRU 磁盘淘汰：总大小超过 [maxBytes] 时按 lastModified 最旧优先淘汰至 85% 水位，保护最近 5s 写入文件并顺带回收陈旧 .tmp。 */
    internal fun enforceThumbCacheLru(cacheDir: File, maxBytes: Long = MAX_THUMB_CACHE_BYTES): Long {
        val nowMs = System.currentTimeMillis()
        val allEntries = cacheDir.listFiles()?.filter { it.isFile } ?: return 0L
        var reclaimed = 0L
        val webpFiles = ArrayList<File>(allEntries.size)
        for (entry in allEntries) {
            if (entry.name.endsWith(".tmp")) {
                val ageMs = nowMs - entry.lastModified()
                if (ageMs >= ORPHAN_TMP_EXPIRE_MS) {
                    val len = entry.length()
                    if (entry.delete()) reclaimed += len
                }
            } else {
                webpFiles.add(entry)
            }
        }
        var total = webpFiles.sumOf { it.length() }
        if (total <= maxBytes) return reclaimed
        val targetBytes = (maxBytes * 85L) / 100L
        val sortedOldestFirst = webpFiles.sortedBy { it.lastModified() }
        for (file in sortedOldestFirst) {
            if (total <= targetBytes) break
            if (nowMs - file.lastModified() < RECENT_FILE_PROTECT_MS) continue
            val len = file.length()
            if (file.delete()) {
                total -= len
                reclaimed += len
            }
        }
        return reclaimed
    }

    private fun computeDHashFromSmallFile(file: File): String? {
        var bmp: Bitmap? = null
        return try {
            bmp = BitmapFactory.decodeFile(file.absolutePath)
            bmp?.let(::computeDHashFromBitmap)
        } catch (_: Throwable) {
            null
        } finally {
            try { bmp?.recycle() } catch (_: Exception) {}
        }
    }

    private fun applyExifAndScale(source: Bitmap, orientation: Int, targetShortEdge: Int): Bitmap {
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
        val shortEdge = minOf(source.width, source.height)
        val longEdge = maxOf(source.width, source.height)
        // 限制短边 480px 且超长全景图长边不超过 1440px，避免全景图缩略图暴涨
        val scaleByShort = if (shortEdge > targetShortEdge) targetShortEdge.toFloat() / shortEdge.toFloat() else 1f
        val maxLongAllowed = targetShortEdge * 3
        val scaleByLong = if ((longEdge * scaleByShort).roundToInt() > maxLongAllowed) {
            maxLongAllowed.toFloat() / longEdge.toFloat()
        } else {
            scaleByShort
        }
        val finalScale = minOf(scaleByShort, scaleByLong)
        if (finalScale < 0.99f) {
            matrix.postScale(finalScale, finalScale)
        }
        return if (matrix.isIdentity) {
            source
        } else {
            Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
        }
    }
}
