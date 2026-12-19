package com.withyou.couple_photo_prototype

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.os.Build
import androidx.exifinterface.media.ExifInterface
import java.io.File
import java.io.FileOutputStream
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Semaphore
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.roundToInt

/**
 * 《与你同框》V11.0 多级磁盘 WebP 缩略图金字塔纯逻辑规范（零 Android 依赖，支持独立 JVM 单测）。
 *
 * 设计红线：
 * - 两档标准尺寸：`MICRO_EDGE_PX = 256`（极速省流秒传/网格微缩图）、`PREVIEW_EDGE_PX = 720`（全屏预览快开图）；
 * - 严格 64 位小写 hex SHA-256 校验与确定性文件名映射，彻底杜绝路径穿越；
 * - 纯函数 LRU 预算淘汰（超 `maxBytes` 时按 `lastAccessedMs` 升序清理至 `<= 85%` 水位）与孤儿文件扫描。
 */
object ThumbPyramidSpec {
    const val CACHE_DIR_NAME = "thumb_pyramid_v11"
    const val SCRUB_EDGE_PX = 120
    const val MICRO_EDGE_PX = 256
    const val PREVIEW_EDGE_PX = 720
    const val DEFAULT_MAX_BYTES = 96L * 1024L * 1024L
    const val LRU_TARGET_PERCENT = 85L
    const val SCRUB_WEBP_QUALITY = 72
    const val MICRO_WEBP_QUALITY = 78
    const val PREVIEW_WEBP_QUALITY = 84
    const val MAX_SOURCE_PIXELS = 100_000_000L

    private val SHA256_REGEX = Regex("^[0-9a-f]{64}$")
    private val THUMB_FILE_REGEX = Regex("^([0-9a-f]{64})_(120|256|720)\\.webp$")

    private val FORBIDDEN_SOURCE_FRAGMENTS = listOf(
        "vault_media",
        "vault_state",
        "vault_header",
        "vault_voice_tmp",
        "vault_staging",
        "vault_transfer_journal",
        ".vault_hmac_fallback",
        "private_vault",
        "/vault/",
        "decoy",
        ".wyvm",
        "backup_staging",
        "backup_restore_tmp",
        "backup_rollback_tmp",
        ".restore_rb_tmp",
        "restore_tx",
        "envelope_work",
        "envelope_sessions",
        "shared_envelopes",
        "media_import_tmp",
        ".withyou_space_key_seed.bin",
        ".withyou_webdav_seed.bin",
    )

    enum class ThumbTier(
        val wireName: String,
        val edgePx: Int,
        val webpQuality: Int,
    ) {
        SCRUB("scrub", SCRUB_EDGE_PX, SCRUB_WEBP_QUALITY),
        MICRO("micro", MICRO_EDGE_PX, MICRO_WEBP_QUALITY),
        PREVIEW("preview", PREVIEW_EDGE_PX, PREVIEW_WEBP_QUALITY);

        companion object {
            fun fromWireName(raw: String?): ThumbTier? = when (raw?.trim()?.lowercase(Locale.US)) {
                "scrub", "120" -> SCRUB
                "micro", "256" -> MICRO
                "preview", "720" -> PREVIEW
                else -> null
            }
        }
    }

    data class CacheEntry(
        val fileName: String,
        val byteLength: Long,
        val lastAccessedMs: Long,
    )

    data class CacheStats(
        val fileCount: Int,
        val microCount: Int,
        val previewCount: Int,
        val totalBytes: Long,
        val maxBytes: Long,
        val scrubCount: Int = 0,
    ) {
        val utilizationRatio: Double
            get() = if (maxBytes <= 0L) 0.0 else totalBytes.toDouble() / maxBytes.toDouble()

        fun toMap(): Map<String, Any> = mapOf(
            "fileCount" to fileCount,
            "scrubCount" to scrubCount,
            "microCount" to microCount,
            "previewCount" to previewCount,
            "totalBytes" to totalBytes,
            "maxBytes" to maxBytes,
            "utilizationRatio" to utilizationRatio,
        )
    }

    data class EvictionResult(
        val evictedCount: Int,
        val reclaimedBytes: Long,
        val remainingBytes: Long,
        val evictedFileNames: List<String>,
    ) {
        fun toMap(): Map<String, Any> = mapOf(
            "evictedCount" to evictedCount,
            "reclaimedBytes" to reclaimedBytes,
            "remainingBytes" to remainingBytes,
            "evictedFileNames" to evictedFileNames,
        )
    }

    /**
     * 纯函数判定路径字符串是否命中暗室目录/密文后缀/备份信封暂存/密钥种子（支持正反斜杠归一化与循环 URL 解码防 `%252e`/`%252f`）。
     */
    fun isForbiddenVaultSourcePath(rawPath: String?): Boolean {
        if (rawPath.isNullOrBlank()) return true
        var candidate: String = rawPath
        for (round in 0..4) {
            for (ch in candidate) {
                if (ch.code < 0x20 || ch.code == 0x7F) return true
            }
            val normalized = candidate.trim().replace('\\', '/').lowercase(Locale.US)
            if (normalized.isEmpty()) return true
            if (normalized.contains("..") ||
                normalized.contains("%2e") ||
                normalized.contains("%2f") ||
                normalized.contains("%5c") ||
                normalized.contains("%00")
            ) {
                return true
            }
            if (normalized.endsWith("/vault") ||
                normalized.startsWith("vault/") ||
                normalized == "vault" ||
                normalized.endsWith(".wyv") ||
                normalized.contains(".wyv/") ||
                normalized.contains(".wyv.") ||
                FORBIDDEN_SOURCE_FRAGMENTS.any { normalized.contains(it) }
            ) {
                return true
            }
            val decoded = decodePercentOnce(candidate)
            if (decoded == candidate) break
            candidate = decoded
        }
        return false
    }

    private fun decodePercentOnce(raw: String): String {
        if (!raw.contains('%')) return raw
        val sb = StringBuilder(raw.length)
        var i = 0
        while (i < raw.length) {
            val ch = raw[i]
            if (ch == '%' && i + 2 < raw.length) {
                val hi = hexDigit(raw[i + 1])
                val lo = hexDigit(raw[i + 2])
                if (hi >= 0 && lo >= 0) {
                    sb.append(((hi shl 4) or lo).toChar())
                    i += 3
                    continue
                }
            }
            sb.append(ch)
            i++
        }
        return sb.toString()
    }

    private fun hexDigit(ch: Char): Int = when (ch) {
        in '0'..'9' -> ch - '0'
        in 'a'..'f' -> ch - 'a' + 10
        in 'A'..'F' -> ch - 'A' + 10
        else -> -1
    }

    /** 校验并规范化 64 位小写 hex SHA-256；非法（含路径穿越/控制字符/长度不符）返回 `null`。 */
    fun normalizeSha256OrNull(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        val trimmed = raw.trim().lowercase(Locale.US)
        if (trimmed.length != 64) return null
        return if (SHA256_REGEX.matches(trimmed)) trimmed else null
    }

    fun isValidSha256(raw: String?): Boolean = normalizeSha256OrNull(raw) != null

    /**
     * 安全生成缩略图文件名：`<64位小写sha256>_<edgePx>.webp`。
     * 任何非法 SHA-256（含 `..`、`/`、`\` 等）均抛出 [IllegalArgumentException]。
     */
    fun thumbFileName(sha256: String, tier: ThumbTier): String {
        val normalized = normalizeSha256OrNull(sha256)
            ?: throw IllegalArgumentException("Invalid SHA-256 digest for thumbnail file name")
        return "${normalized}_${tier.edgePx}.webp"
    }

    /** 从合法缩略图文件名提取 64 位小写 SHA-256；非合法缩略图文件名或含越界字符返回 `null`。 */
    fun extractSha256FromFileName(fileName: String?): String? {
        if (fileName.isNullOrEmpty()) return null
        if (fileName.contains('/') || fileName.contains('\\') || fileName.contains("..")) return null
        val match = THUMB_FILE_REGEX.matchEntire(fileName) ?: return null
        return match.groupValues[1]
    }

    /**
     * 纯函数规划 LRU 淘汰清单：
     * - 当总字节数 `<= maxBytes` 时返回空列表；
     * - 当超预算时按 `lastAccessedMs` 升序（同时间戳按 `fileName` 稳定升序）依次淘汰，
     *   直至剩余字节数 `<= floor(maxBytes * 0.85)`；
     * - 若指定 [excludeFileName]，绝不将其纳入本次淘汰清单（保护刚提交的新文件不被同秒 mtime 反手误删）。
     */
    fun planLruEviction(
        entries: List<CacheEntry>,
        maxBytes: Long,
        excludeFileName: String? = null,
    ): List<String> {
        if (entries.isEmpty()) return emptyList()
        if (maxBytes <= 0L) {
            return entries
                .asSequence()
                .filter { excludeFileName == null || it.fileName != excludeFileName }
                .sortedWith(compareBy<CacheEntry>({ it.lastAccessedMs }, { it.fileName }))
                .map { it.fileName }
                .toList()
        }
        var totalBytes = 0L
        for (entry in entries) {
            totalBytes += entry.byteLength.coerceAtLeast(0L)
        }
        if (totalBytes <= maxBytes) return emptyList()

        // 防止大数 maxBytes * LRU_TARGET_PERCENT 溢出
        val targetBytes = (maxBytes / 100L) * LRU_TARGET_PERCENT +
            ((maxBytes % 100L) * LRU_TARGET_PERCENT) / 100L
        val sortedOldestFirst = entries
            .asSequence()
            .filter { excludeFileName == null || it.fileName != excludeFileName }
            .sortedWith(compareBy<CacheEntry>({ it.lastAccessedMs }, { it.fileName }))
            .toList()
        val toEvict = ArrayList<String>()
        for (entry in sortedOldestFirst) {
            if (totalBytes <= targetBytes) break
            toEvict.add(entry.fileName)
            totalBytes -= entry.byteLength.coerceAtLeast(0L)
        }
        return toEvict
    }

    /**
     * 纯函数识别孤儿缩略图文件：
     * 仅匹配合法缩略图命名格式（`<sha256>_<256|720>.webp`）且其 SHA-256 不在 [referencedSha256s] 中的文件；
     * 非缩略图文件与含路径穿越字符的条目一律忽略不误删。
     */
    fun findOrphanFiles(
        existingFiles: Set<String>,
        referencedSha256s: Set<String>,
    ): List<String> {
        if (existingFiles.isEmpty()) return emptyList()
        val normalizedRefs = HashSet<String>(referencedSha256s.size)
        for (ref in referencedSha256s) {
            val normalized = normalizeSha256OrNull(ref)
            if (normalized != null) normalizedRefs.add(normalized)
        }
        val orphans = ArrayList<String>()
        for (name in existingFiles.sorted()) {
            val sha = extractSha256FromFileName(name) ?: continue
            if (sha !in normalizedRefs) {
                orphans.add(name)
            }
        }
        return orphans
    }

    /** 计算 2 的幂次 `BitmapFactory.Options.inSampleSize`，避免大图解码 OOM。 */
    fun computeInSampleSize(rawWidth: Int, rawHeight: Int, targetEdgePx: Int): Int {
        if (rawWidth <= 0 || rawHeight <= 0 || targetEdgePx <= 0) return 1
        val longEdge = maxOf(rawWidth, rawHeight)
        var sampleSize = 1
        while (longEdge / (sampleSize * 2) >= targetEdgePx) {
            sampleSize *= 2
        }
        return sampleSize.coerceAtLeast(1)
    }

    /** 计算等比缩放后目标宽高（长边不超过 [targetMaxEdgePx]，不放大原图，最小 1×1）。 */
    fun computeScaledDimensions(width: Int, height: Int, targetMaxEdgePx: Int): Pair<Int, Int> {
        if (width <= 0 || height <= 0) return 1 to 1
        val safeTarget = targetMaxEdgePx.coerceAtLeast(1)
        val longEdge = maxOf(width, height)
        if (longEdge <= safeTarget) return width to height
        val scale = safeTarget.toDouble() / longEdge.toDouble()
        val outW = (width * scale).roundToInt().coerceAtLeast(1)
        val outH = (height * scale).roundToInt().coerceAtLeast(1)
        return outW to outH
    }
}

/**
 * 《与你同框》V11.0 多级磁盘 WebP 缩略图金字塔缓存引擎（兼容 minSdk = 24）。
 *
 * - 支持 256px（微缩图/极速省流）与 720px（高清预览图）两档 WebP 缩略图按需构建；
 * - API 30+ 使用 `Bitmap.CompressFormat.WEBP_LOSSY`，API 24–29 自动兼容 `Bitmap.CompressFormat.WEBP`；
 * - 全程带 EXIF 旋转/镜像校正、原子 `.tmp` 写盘重命名、暗室路径硬拒绝与 96MB LRU 预算淘汰。
 */
class ThumbPyramidCache(
    private val cacheRootDir: File,
    private val maxBytes: Long = ThumbPyramidSpec.DEFAULT_MAX_BYTES,
) {
    private class FlightLock {
        val mutex = Any()
        var refs: Int = 0
        var retired: Boolean = false
    }

    private val ioLock = Any()
    private val inflightLocks = ConcurrentHashMap<String, FlightLock>()

    @Volatile
    private var estimatedTotalBytes: Long = -1L
    private val writesSinceFullScan = AtomicLong(0L)

    /**
     * 获取已缓存或现场构建指定层级的 WebP 缩略图文件。
     * - 严禁对暗室（Vault）/暂存/密钥源图落盘明文缩略图；
     * - 具备 per-key single-flight（同 `${sha64}_${tier}` 不重复解码）、100MP 总像素硬限与 `Semaphore(3)` 并发解码限流；
     * - 任意参数非法或解码失败均优雅返回 `null`。
     */
    fun getOrBuildThumb(
        sourceFile: File,
        sha256: String,
        tier: ThumbPyramidSpec.ThumbTier,
    ): File? {
        val normalizedSha = ThumbPyramidSpec.normalizeSha256OrNull(sha256) ?: return null
        if (!sourceFile.isFile || !sourceFile.canRead() || sourceFile.length() <= 0L) return null
        if (isForbiddenVaultSource(sourceFile)) return null

        val targetFile = resolveSafeChildFile(ThumbPyramidSpec.thumbFileName(normalizedSha, tier))
            ?: return null

        synchronized(ioLock) {
            if (targetFile.isFile && targetFile.length() > 0L) {
                targetFile.setLastModified(System.currentTimeMillis())
                return targetFile
            }
        }

        val flightKey = "${normalizedSha}_${tier.edgePx}"
        val flightLock = acquireFlightLock(flightKey)
        try {
            return synchronized(flightLock.mutex) {
                synchronized(ioLock) {
                    if (targetFile.isFile && targetFile.length() > 0L) {
                        targetFile.setLastModified(System.currentTimeMillis())
                        return@synchronized targetFile
                    }
                }
                buildAndCommitThumbLocked(sourceFile, targetFile, tier)
            }
        } finally {
            releaseFlightLock(flightKey, flightLock)
        }
    }

    private fun buildAndCommitThumbLocked(
        sourceFile: File,
        targetFile: File,
        tier: ThumbPyramidSpec.ThumbTier,
    ): File? {
        if (!cacheRootDir.exists()) {
            cacheRootDir.mkdirs()
        }
        if (!cacheRootDir.isDirectory) return null

        var decoded: Bitmap? = null
        var transformed: Bitmap? = null
        var permitAcquired = false
        val tempFile = resolveSafeChildFile(
            "${targetFile.name}.${TEMP_FILE_SEQ.incrementAndGet()}.${System.nanoTime()}.tmp",
        ) ?: return null

        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(sourceFile.absolutePath, bounds)
            val rawW = bounds.outWidth
            val rawH = bounds.outHeight
            if (rawW <= 0 || rawH <= 0) return null
            val totalPixels = rawW.toLong() * rawH.toLong()
            if (totalPixels <= 0L || totalPixels > ThumbPyramidSpec.MAX_SOURCE_PIXELS) {
                return null
            }

            try {
                DECODE_SEMAPHORE.acquire()
                permitAcquired = true
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return null
            }

            val sampleSize = ThumbPyramidSpec.computeInSampleSize(rawW, rawH, tier.edgePx)
            val decodeOpts = BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            decoded = BitmapFactory.decodeFile(sourceFile.absolutePath, decodeOpts) ?: return null

            val orientation = readExifOrientation(sourceFile)
            transformed = applyExifAndScale(decoded, orientation, tier.edgePx)
            if (transformed !== decoded) {
                decoded.recycle()
                decoded = null
            }

            val compressFormat = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Bitmap.CompressFormat.WEBP_LOSSY
            } else {
                @Suppress("DEPRECATION")
                Bitmap.CompressFormat.WEBP
            }

            FileOutputStream(tempFile).use { out ->
                val ok = transformed.compress(compressFormat, tier.webpQuality, out)
                if (!ok) {
                    tempFile.delete()
                    return null
                }
                out.flush()
                try {
                    out.fd.sync()
                } catch (_: Throwable) {
                }
            }

            val writtenBytes = tempFile.length().coerceAtLeast(0L)
            var newlyCommittedBytes = 0L
            val committed = synchronized(ioLock) {
                if (targetFile.isFile && targetFile.length() > 0L) {
                    // 并发线程已先落盘，清理本线程临时文件并复用已有文件
                    tempFile.delete()
                    targetFile.setLastModified(System.currentTimeMillis())
                    true
                } else {
                    if (targetFile.exists()) {
                        targetFile.delete()
                    }
                    val renamed = tempFile.renameTo(targetFile)
                    if (!renamed) {
                        tempFile.delete()
                    } else {
                        newlyCommittedBytes = writtenBytes
                        val currentEst = estimatedTotalBytes
                        if (currentEst >= 0L) {
                            estimatedTotalBytes = currentEst + writtenBytes
                        }
                    }
                    renamed
                }
            }
            if (!committed) return null

            if (newlyCommittedBytes > 0L) {
                maybeTriggerEviction(excludeFileName = targetFile.name)
            }
            targetFile
        } catch (_: Throwable) {
            try { tempFile.delete() } catch (_: Throwable) {}
            null
        } finally {
            try { transformed?.recycle() } catch (_: Throwable) {}
            try { decoded?.recycle() } catch (_: Throwable) {}
            if (permitAcquired) {
                DECODE_SEMAPHORE.release()
            }
        }
    }

    private fun maybeTriggerEviction(excludeFileName: String?) {
        val currentEst = estimatedTotalBytes
        val writes = writesSinceFullScan.incrementAndGet()
        if (currentEst < 0L || currentEst > maxBytes || writes >= EVICT_SCAN_WRITE_INTERVAL) {
            writesSinceFullScan.set(0L)
            evictToBudget(excludeFileName = excludeFileName)
        }
    }

    /** 仅查询磁盘上已存在的缩略图（不触发解码）；命中时刷新 LRU 访问时间。 */
    fun getCachedThumb(sha256: String, tier: ThumbPyramidSpec.ThumbTier): File? {
        val normalizedSha = ThumbPyramidSpec.normalizeSha256OrNull(sha256) ?: return null
        val target = resolveSafeChildFile(ThumbPyramidSpec.thumbFileName(normalizedSha, tier)) ?: return null
        synchronized(ioLock) {
            if (target.isFile && target.length() > 0L) {
                target.setLastModified(System.currentTimeMillis())
                return target
            }
        }
        return null
    }

    /** 立即清除指定 SHA-256 对应的全部层级明文缩略图与匹配 `.tmp`（删图或移入暗室前必须调用）。 */
    fun evictBySha256(sha256: String): Int {
        val normalizedSha = ThumbPyramidSpec.normalizeSha256OrNull(sha256) ?: return 0
        var removed = 0
        var reclaimedBytes = 0L
        synchronized(ioLock) {
            for (tier in ThumbPyramidSpec.ThumbTier.values()) {
                val file = resolveSafeChildFile(ThumbPyramidSpec.thumbFileName(normalizedSha, tier)) ?: continue
                if (file.isFile) {
                    val len = file.length().coerceAtLeast(0L)
                    if (file.delete()) {
                        removed++
                        reclaimedBytes += len
                    }
                }
            }
            if (cacheRootDir.isDirectory) {
                val tmpPrefix = "${normalizedSha}_"
                val allFiles = cacheRootDir.listFiles() ?: emptyArray()
                for (file in allFiles) {
                    if (file.isFile && file.name.startsWith(tmpPrefix) && file.name.endsWith(".tmp")) {
                        if (file.delete()) {
                            removed++
                        }
                    }
                }
            }
            val currentEst = estimatedTotalBytes
            if (currentEst >= 0L && reclaimedBytes > 0L) {
                estimatedTotalBytes = (currentEst - reclaimedBytes).coerceAtLeast(0L)
            }
        }
        return removed
    }

    /** 清空本金字塔缓存目录内的全部文件（含 `.webp` 与 `.tmp` 残留），返回实际删除数量。 */
    fun clearAll(): Int {
        synchronized(ioLock) {
            val removed = clearFilesDirectly(cacheRootDir)
            estimatedTotalBytes = 0L
            writesSinceFullScan.set(0L)
            return removed
        }
    }

    /**
     * 按 LRU 预算淘汰最久未访问缩略图，直到总占用 `<= floor(maxBytes * 0.85)`；
     * 若传入 [excludeFileName]，绝不淘汰刚提交的新文件，同时顺带清理超期 `.tmp` 残留。
     */
    fun evictToBudget(excludeFileName: String? = null): ThumbPyramidSpec.EvictionResult {
        synchronized(ioLock) {
            if (!cacheRootDir.isDirectory) {
                estimatedTotalBytes = 0L
                return ThumbPyramidSpec.EvictionResult(0, 0L, 0L, emptyList())
            }
            val allFiles = cacheRootDir.listFiles()?.filter { it.isFile } ?: emptyList()
            cleanupStaleTempFilesLocked(allFiles)

            val thumbFiles = allFiles.filter { ThumbPyramidSpec.extractSha256FromFileName(it.name) != null }
            val entries = thumbFiles.map { file ->
                ThumbPyramidSpec.CacheEntry(
                    fileName = file.name,
                    byteLength = file.length(),
                    lastAccessedMs = file.lastModified(),
                )
            }
            val totalBefore = entries.sumOf { it.byteLength.coerceAtLeast(0L) }
            val plan = ThumbPyramidSpec.planLruEviction(entries, maxBytes, excludeFileName = excludeFileName)
            if (plan.isEmpty()) {
                estimatedTotalBytes = totalBefore
                return ThumbPyramidSpec.EvictionResult(0, 0L, totalBefore, emptyList())
            }
            val fileByName = thumbFiles.associateBy { it.name }
            var evictedCount = 0
            var reclaimedBytes = 0L
            val deletedNames = ArrayList<String>(plan.size)
            for (name in plan) {
                if (excludeFileName != null && name == excludeFileName) continue
                val file = fileByName[name] ?: continue
                val len = file.length().coerceAtLeast(0L)
                if (file.delete()) {
                    evictedCount++
                    reclaimedBytes += len
                    deletedNames.add(name)
                }
            }
            val remaining = (totalBefore - reclaimedBytes).coerceAtLeast(0L)
            estimatedTotalBytes = remaining
            return ThumbPyramidSpec.EvictionResult(
                evictedCount = evictedCount,
                reclaimedBytes = reclaimedBytes,
                remainingBytes = remaining,
                evictedFileNames = deletedNames,
            )
        }
    }

    /**
     * 清理所有不再被活跃图库引用的孤儿缩略图，并顺带回收超时遗留的 `.tmp` 碎片文件。
     * 同时保护当前正在并发生成中的 `inflightLocks` 缩略图，防止“扫描中新增引用”被竞态误删。
     */
    fun pruneOrphans(referencedSha256s: Set<String>): ThumbPyramidSpec.EvictionResult {
        synchronized(ioLock) {
            if (!cacheRootDir.isDirectory) {
                estimatedTotalBytes = 0L
                return ThumbPyramidSpec.EvictionResult(0, 0L, 0L, emptyList())
            }
            val allFiles = cacheRootDir.listFiles()?.filter { it.isFile } ?: emptyList()
            val managedFiles = allFiles.filter { ThumbPyramidSpec.extractSha256FromFileName(it.name) != null }
            val totalBefore = managedFiles.sumOf { it.length().coerceAtLeast(0L) }
            val fileByName = managedFiles.associateBy { it.name }

            val activeProtectedRefs = HashSet<String>(referencedSha256s.size + inflightLocks.size)
            activeProtectedRefs.addAll(referencedSha256s)
            for (flightKey in inflightLocks.keys) {
                val sepIdx = flightKey.indexOf('_')
                val sha = if (sepIdx > 0) flightKey.substring(0, sepIdx) else flightKey
                if (sha.length == 64) {
                    activeProtectedRefs.add(sha.lowercase())
                }
            }

            val orphanNames = ThumbPyramidSpec.findOrphanFiles(
                existingFiles = fileByName.keys,
                referencedSha256s = activeProtectedRefs,
            )
            var evictedCount = 0
            var reclaimedBytes = 0L
            val deletedNames = ArrayList<String>(orphanNames.size)
            for (name in orphanNames) {
                val file = fileByName[name] ?: continue
                val len = file.length().coerceAtLeast(0L)
                if (file.delete()) {
                    evictedCount++
                    reclaimedBytes += len
                    deletedNames.add(name)
                }
            }

            cleanupStaleTempFilesLocked(allFiles)

            val remaining = (totalBefore - reclaimedBytes).coerceAtLeast(0L)
            estimatedTotalBytes = remaining
            return ThumbPyramidSpec.EvictionResult(
                evictedCount = evictedCount,
                reclaimedBytes = reclaimedBytes,
                remainingBytes = remaining,
                evictedFileNames = deletedNames,
            )
        }
    }

    /** 统计当前缓存文件数、各层级计数与总字节占用。 */
    fun stats(): ThumbPyramidSpec.CacheStats {
        synchronized(ioLock) {
            if (!cacheRootDir.isDirectory) {
                estimatedTotalBytes = 0L
                return ThumbPyramidSpec.CacheStats(
                    fileCount = 0,
                    microCount = 0,
                    previewCount = 0,
                    totalBytes = 0L,
                    maxBytes = maxBytes,
                )
            }
            val managed = listManagedThumbFiles()
            var scrub = 0
            var micro = 0
            var preview = 0
            var totalBytes = 0L
            for (file in managed) {
                totalBytes += file.length().coerceAtLeast(0L)
                if (file.name.endsWith("_${ThumbPyramidSpec.SCRUB_EDGE_PX}.webp")) {
                    scrub++
                } else if (file.name.endsWith("_${ThumbPyramidSpec.MICRO_EDGE_PX}.webp")) {
                    micro++
                } else if (file.name.endsWith("_${ThumbPyramidSpec.PREVIEW_EDGE_PX}.webp")) {
                    preview++
                }
            }
            estimatedTotalBytes = totalBytes
            return ThumbPyramidSpec.CacheStats(
                fileCount = managed.size,
                microCount = micro,
                previewCount = preview,
                totalBytes = totalBytes,
                maxBytes = maxBytes,
                scrubCount = scrub,
            )
        }
    }

    private fun acquireFlightLock(key: String): FlightLock {
        while (true) {
            val lock = inflightLocks.computeIfAbsent(key) { FlightLock() }
            synchronized(lock) {
                if (!lock.retired) {
                    lock.refs++
                    return lock
                }
            }
        }
    }

    private fun releaseFlightLock(key: String, lock: FlightLock) {
        synchronized(lock) {
            lock.refs--
            if (lock.refs <= 0) {
                lock.retired = true
                inflightLocks.remove(key, lock)
            }
        }
    }

    private fun cleanupStaleTempFilesLocked(allFiles: List<File>) {
        val staleCutoffMs = System.currentTimeMillis() - STALE_TMP_THRESHOLD_MS
        for (file in allFiles) {
            if (file.name.endsWith(".tmp") && file.lastModified() < staleCutoffMs) {
                try { file.delete() } catch (_: Throwable) {}
            }
        }
    }

    private fun invalidateEstimatedBytes() {
        estimatedTotalBytes = -1L
    }

    private fun matchesDirectory(dir: File): Boolean {
        return try {
            cacheRootDir.canonicalFile == dir.canonicalFile
        } catch (_: Throwable) {
            cacheRootDir.absolutePath == dir.absolutePath
        }
    }

    private fun listManagedThumbFiles(): List<File> =
        cacheRootDir.listFiles()
            ?.filter { it.isFile && ThumbPyramidSpec.extractSha256FromFileName(it.name) != null }
            ?: emptyList()

    private fun resolveSafeChildFile(fileName: String): File? {
        if (fileName.isEmpty() || fileName.contains('/') || fileName.contains('\\') || fileName.contains("..")) {
            return null
        }
        return try {
            val rootCanonical = cacheRootDir.canonicalFile
            val child = File(rootCanonical, fileName)
            val childCanonical = child.canonicalFile
            if (childCanonical.parentFile == rootCanonical) childCanonical else null
        } catch (_: Throwable) {
            null
        }
    }

    private fun isForbiddenVaultSource(sourceFile: File): Boolean {
        if (ThumbPyramidSpec.isForbiddenVaultSourcePath(sourceFile.path)) return true
        val canonical = try {
            sourceFile.canonicalPath
        } catch (_: Throwable) {
            return true
        }
        return ThumbPyramidSpec.isForbiddenVaultSourcePath(canonical)
    }

    private fun readExifOrientation(sourceFile: File): Int = try {
        ExifInterface(sourceFile.absolutePath).getAttributeInt(
            ExifInterface.TAG_ORIENTATION,
            ExifInterface.ORIENTATION_NORMAL,
        )
    } catch (_: Throwable) {
        ExifInterface.ORIENTATION_NORMAL
    }

    private fun applyExifAndScale(
        source: Bitmap,
        orientation: Int,
        targetMaxEdgePx: Int,
    ): Bitmap {
        val matrix = Matrix()
        var rotatedQuarterTurn = false
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> {
                matrix.postRotate(90f)
                rotatedQuarterTurn = true
            }
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> {
                matrix.postRotate(270f)
                rotatedQuarterTurn = true
            }
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.postScale(-1f, 1f)
                rotatedQuarterTurn = true
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.postScale(-1f, 1f)
                rotatedQuarterTurn = true
            }
        }

        val orientedW = if (rotatedQuarterTurn) source.height else source.width
        val orientedH = if (rotatedQuarterTurn) source.width else source.height
        val (scaledW, scaledH) = ThumbPyramidSpec.computeScaledDimensions(
            width = orientedW,
            height = orientedH,
            targetMaxEdgePx = targetMaxEdgePx,
        )
        val scaleX = scaledW.toFloat() / orientedW.coerceAtLeast(1).toFloat()
        val scaleY = scaledH.toFloat() / orientedH.coerceAtLeast(1).toFloat()
        val finalScale = minOf(scaleX, scaleY)
        if (finalScale < 0.999f) {
            matrix.postScale(finalScale, finalScale)
        }
        return if (matrix.isIdentity) {
            source
        } else {
            Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
        }
    }

    companion object {
        private const val STALE_TMP_THRESHOLD_MS = 10L * 60L * 1000L
        private const val MAX_CONCURRENT_DECODES = 3
        private const val EVICT_SCAN_WRITE_INTERVAL = 64L

        private val TEMP_FILE_SEQ = AtomicLong(0L)
        private val DECODE_SEMAPHORE = Semaphore(MAX_CONCURRENT_DECODES, true)
        private val INSTANCE_LOCK = Any()
        private val STATIC_CLEANUP_LOCK = Any()

        @Volatile
        private var sharedInstance: ThumbPyramidCache? = null

        /** 进程级单例入口（默认使用 `context.applicationContext.cacheDir/thumb_pyramid_v11`，并保留原构造器兼容测试）。 */
        fun getInstance(context: Context): ThumbPyramidCache {
            sharedInstance?.let { return it }
            return synchronized(INSTANCE_LOCK) {
                sharedInstance ?: ThumbPyramidCache(
                    cacheRootDir = File(context.applicationContext.cacheDir, ThumbPyramidSpec.CACHE_DIR_NAME),
                ).also { sharedInstance = it }
            }
        }

        /**
         * 静态免实例按 SHA-256 精准清理：
         * 清理 `File(cacheDir, ThumbPyramidSpec.CACHE_DIR_NAME)` 下的 `${sha64}_256.webp`、`${sha64}_720.webp` 及匹配 `.tmp`。
         */
        fun evictBySha256InDir(cacheDir: File, sha256: String?): Int {
            val sha64 = ThumbPyramidSpec.normalizeSha256OrNull(sha256) ?: return 0
            val pyramidDir = File(cacheDir, ThumbPyramidSpec.CACHE_DIR_NAME)
            val activeSingleton = sharedInstance
            if (activeSingleton != null && activeSingleton.matchesDirectory(pyramidDir)) {
                return activeSingleton.evictBySha256(sha64)
            }
            return synchronized(STATIC_CLEANUP_LOCK) {
                if (!pyramidDir.isDirectory) return@synchronized 0
                val rootCanonical = try {
                    pyramidDir.canonicalFile
                } catch (_: Throwable) {
                    return@synchronized 0
                }
                var removed = 0
                val targetNames = listOf(
                    "${sha64}_${ThumbPyramidSpec.SCRUB_EDGE_PX}.webp",
                    "${sha64}_${ThumbPyramidSpec.MICRO_EDGE_PX}.webp",
                    "${sha64}_${ThumbPyramidSpec.PREVIEW_EDGE_PX}.webp",
                )
                for (name in targetNames) {
                    val child = try {
                        File(rootCanonical, name).canonicalFile
                    } catch (_: Throwable) {
                        continue
                    }
                    if (child.parentFile == rootCanonical && child.isFile && child.delete()) {
                        removed++
                    }
                }
                val tmpPrefix = "${sha64}_"
                val children = rootCanonical.listFiles() ?: emptyArray()
                for (child in children) {
                    if (!child.isFile) continue
                    val name = child.name
                    if (name.startsWith(tmpPrefix) && name.endsWith(".tmp")) {
                        val childCanonical = try {
                            child.canonicalFile
                        } catch (_: Throwable) {
                            continue
                        }
                        if (childCanonical.parentFile == rootCanonical && childCanonical.delete()) {
                            removed++
                        }
                    }
                }
                sharedInstance?.takeIf { it.matchesDirectory(pyramidDir) }?.invalidateEstimatedBytes()
                removed
            }
        }

        /**
         * 静态免实例全量清空 `File(cacheDir, ThumbPyramidSpec.CACHE_DIR_NAME)` 内全部文件。
         */
        fun clearAllInDir(cacheDir: File): Int {
            val pyramidDir = File(cacheDir, ThumbPyramidSpec.CACHE_DIR_NAME)
            val activeSingleton = sharedInstance
            if (activeSingleton != null && activeSingleton.matchesDirectory(pyramidDir)) {
                return activeSingleton.clearAll()
            }
            return synchronized(STATIC_CLEANUP_LOCK) {
                val removed = clearFilesDirectly(pyramidDir)
                sharedInstance?.takeIf { it.matchesDirectory(pyramidDir) }?.invalidateEstimatedBytes()
                removed
            }
        }

        private fun clearFilesDirectly(dir: File): Int {
            if (!dir.isDirectory) return 0
            val rootCanonical = try {
                dir.canonicalFile
            } catch (_: Throwable) {
                return 0
            }
            val files = rootCanonical.listFiles() ?: return 0
            var removed = 0
            for (file in files) {
                if (!file.isFile) continue
                val childCanonical = try {
                    file.canonicalFile
                } catch (_: Throwable) {
                    continue
                }
                if (childCanonical.parentFile == rootCanonical && childCanonical.delete()) {
                    removed++
                }
            }
            return removed
        }
    }
}
