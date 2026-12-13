package com.withyou.couple_photo_prototype

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.util.Size
import android.view.OrientationEventListener
import android.view.Surface
import androidx.camera.core.Camera
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.TorchState
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.LuminanceSource
import com.google.zxing.NotFoundException
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.GlobalHistogramBinarizer
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.io.FileOutputStream
import java.util.EnumMap
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadFactory
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.roundToInt

/**
 * V11.1 纯离线二维码扫码规格与纯函数解码层（零 Android 依赖，供运行期与 JVM 单测共享）。
 *
 * 职责边界：
 * - YUV 居中裁切区边界校验、紧凑行拷贝与 90° 顺时针亮度旋转兜底；
 * - 扫码结果防抖去重窗口（默认 1200ms 同码去重）、~120ms 低负载帧节流判断；
 * - 安全文本校验（非空、无 NUL 字节、`<= 8192` 字符）与暗室（`private_vault`/`.wyv`）路径硬拒；
 * - 纯离线 ZXing Core `QRCodeReader`（`HybridBinarizer` + `GlobalHistogramBinarizer` + 反色兜底）解码。
 */
object QrScannerSpec {
    const val MAX_QR_TEXT_LENGTH = 8192
    const val DEFAULT_DEBOUNCE_WINDOW_MS = 1200L
    const val MIN_FRAME_INTERVAL_MS = 120L
    const val MAX_IMAGE_DECODE_EDGE = 1600
    const val MAX_IMAGE_FILE_BYTES = 32L * 1024L * 1024L
    const val MAX_IMAGE_DECODE_PIXELS = 100_000_000L
    const val DEFAULT_CENTER_CROP_RATIO = 0.78

    private val elapsedRealtimeMethod: java.lang.reflect.Method? by lazy {
        try {
            java.lang.Class.forName("android.os.SystemClock").getMethod("elapsedRealtime")
        } catch (_: Throwable) {
            null
        }
    }

    /** 单调时钟毫秒（Android 端走 `SystemClock.elapsedRealtime()`，纯 JVM 单测安全回退 `nanoTime`）。 */
    fun monotonicNowMs(): Long {
        val m = elapsedRealtimeMethod
        if (m != null) {
            try {
                val res = m.invoke(null)
                if (res is Long) return res
            } catch (_: Throwable) {
            }
        }
        return java.lang.System.nanoTime() / 1_000_000L
    }

    private val FORBIDDEN_IMAGE_PATH_FRAGMENTS = listOf(
        "private_vault",
        "vault_media",
        "vault_state",
        "vault_header",
        "vault_voice_tmp",
        "vault_staging",
        "vault_transfer_journal",
        ".vault_hmac_fallback",
        "/vault/",
        "vault/",
        "decoy",
        ".wyvm",
        "backup_",
        ".restore_rb_tmp",
        "restore_tx",
        "envelope_",
        "shared_envelopes",
        "thumb_pyramid_v11",
        "media_import_tmp",
        ".withyou_space_key_seed.bin",
        ".withyou_webdav_seed.bin",
        "_state.json",
        "widget_snapshot.json",
        "/shared_prefs/",
        "/databases/",
    )

    data class CropRect(
        val left: Int,
        val top: Int,
        val width: Int,
        val height: Int,
    )

    /** 线程安全的同码防抖去重门控（默认 1200ms 内相同扫码文本不重复推送，默认使用单调时钟）。 */
    class ScanDebounceGate(
        private val windowMs: Long = DEFAULT_DEBOUNCE_WINDOW_MS,
    ) {
        private val effectiveWindowMs = windowMs.coerceAtLeast(0L)
        private var lastText: String? = null
        private var lastEmittedAtMs: Long = Long.MIN_VALUE

        @Synchronized
        fun shouldEmit(rawText: String?, nowMs: Long = monotonicNowMs()): Boolean {
            val clean = sanitizeDecodedTextOrNull(rawText) ?: return false
            val prevText = lastText
            val prevMs = lastEmittedAtMs
            if (prevText != null &&
                prevText == clean &&
                prevMs != Long.MIN_VALUE &&
                nowMs >= prevMs &&
                (nowMs - prevMs) < effectiveWindowMs
            ) {
                return false
            }
            lastText = clean
            lastEmittedAtMs = nowMs
            return true
        }

        @Synchronized
        fun reset() {
            lastText = null
            lastEmittedAtMs = Long.MIN_VALUE
        }
    }

    /** 校验并清洗解码文本：拒绝空白、NUL 字节与超过 8192 字符的超长异常载荷。 */
    fun sanitizeDecodedTextOrNull(rawText: String?): String? {
        if (rawText == null) return null
        val trimmed = rawText.trim()
        if (trimmed.isEmpty() || trimmed.length > MAX_QR_TEXT_LENGTH) return null
        for (ch in trimmed) {
            if (ch == '\u0000') return null
        }
        return trimmed
    }

    /**
     * 校验图片路径或 URI 是否触及暗室/备份/信封/密钥种子/金字塔/状态文件或路径穿越；
     * 内置最多 4 轮循环 URL 解码，彻底阻断 `%252e`/`%252f`/`%255c`/`%00` 等多重编码绕过。
     */
    fun isForbiddenImagePath(rawPath: String?): Boolean {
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
                normalized == "vault" ||
                normalized.endsWith(".wyv") ||
                normalized.contains(".wyv/") ||
                normalized.contains(".wyv.") ||
                FORBIDDEN_IMAGE_PATH_FRAGMENTS.any { normalized.contains(it) }
            ) {
                return true
            }
            val decoded = decodePercentOnce(candidate)
            if (decoded == candidate) break
            candidate = decoded
        }
        return false
    }

    /**
     * SAF 相册/文档选图 `content://`（及极少数 `file://`）URI 安全校验：
     * - 允许系统文件选择器（如 `ExternalStorageProvider` / `MediaDocumentsProvider`）对合法单重 URL 编码的 `/`（`%2F`）与 `:`（`%3A`）；
     * - 严禁本应用自身包名 `authority` 访问私有沙箱，严禁空 URI/控制字符/反斜杠/路径穿越 `..`、任何暗室密文关键字与 >=5 重深度嵌套编码绕过。
     */
    fun isForbiddenPickedContentUri(
        rawUri: String?,
        appPackageName: String = "com.withyou.couple_photo_prototype",
    ): Boolean {
        if (rawUri.isNullOrBlank()) return true
        for (ch in rawUri) {
            if (ch.code < 0x20 || ch.code == 0x7F) return true
        }
        val trimmed = rawUri.trim()
        val rawLower = trimmed.lowercase(Locale.US)
        if (rawLower.contains('\\') || rawLower.contains("%00") || rawLower.contains("%2500")) {
            return true
        }
        if (rawLower.startsWith("file://")) {
            val filePath = trimmed.substring("file://".length)
            return isForbiddenImagePath(filePath)
        }
        if (!rawLower.startsWith("content://")) {
            return true
        }
        val afterScheme = trimmed.substring("content://".length)
        val authEnd = afterScheme.indexOfAny(charArrayOf('/', '?', '#')).let { idx ->
            if (idx >= 0) idx else afterScheme.length
        }
        val authority = afterScheme.substring(0, authEnd).trim().lowercase(Locale.US)
        val normalizedPkg = appPackageName.trim().lowercase(Locale.US)
        if (authority.isEmpty() || (normalizedPkg.isNotEmpty() && authority.contains(normalizedPkg))) {
            return true
        }

        var candidate = trimmed
        for (round in 0..4) {
            for (ch in candidate) {
                if (ch.code < 0x20 || ch.code == 0x7F) return true
            }
            val normalized = candidate.trim().replace('\\', '/').lowercase(Locale.US)
            if (normalized.isEmpty()) return true
            if (normalized.split('/', ':', '?', '#').any { it == ".." } ||
                normalized.contains("/data/data/") ||
                normalized.contains("/data/user/") ||
                normalized.contains("/android/data/") ||
                normalized.contains("/android/obb/") ||
                normalized.endsWith("/vault") ||
                normalized == "vault" ||
                normalized.endsWith(".wyv") ||
                normalized.contains(".wyv/") ||
                normalized.contains(".wyv.") ||
                FORBIDDEN_IMAGE_PATH_FRAGMENTS.any { normalized.contains(it) }
            ) {
                return true
            }
            if (round == 4) {
                if (normalized.contains("%2e") ||
                    normalized.contains("%2f") ||
                    normalized.contains("%5c") ||
                    normalized.contains("%00") ||
                    normalized.contains("%25")
                ) {
                    return true
                }
                break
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

    /** 计算 YUV 居中裁切框，保证所有坐标严格落在 `[0, frameWidth] × [0, frameHeight]` 范围内。 */
    fun computeCenteredYuvCropOrNull(
        frameWidth: Int,
        frameHeight: Int,
        cropRatio: Double = DEFAULT_CENTER_CROP_RATIO,
    ): CropRect? {
        if (frameWidth <= 0 || frameHeight <= 0) return null
        val safeRatio = if (cropRatio.isFinite()) cropRatio.coerceIn(0.25, 1.0) else DEFAULT_CENTER_CROP_RATIO
        val shortEdge = minOf(frameWidth, frameHeight)
        val boxSide = (shortEdge * safeRatio).roundToInt().coerceIn(1, shortEdge)
        val left = ((frameWidth - boxSide) / 2).coerceIn(0, frameWidth - boxSide)
        val top = ((frameHeight - boxSide) / 2).coerceIn(0, frameHeight - boxSide)
        if (left < 0 || top < 0 || left + boxSide > frameWidth || top + boxSide > frameHeight) {
            return null
        }
        return CropRect(left = left, top = top, width = boxSide, height = boxSide)
    }

    /** 校验 Y 平面字节缓冲尺寸与步长是否足够安全读取 `width × height` 亮度数据。 */
    fun isValidYuvBuffer(
        yPlaneSize: Int,
        rowStride: Int,
        width: Int,
        height: Int,
        pixelStride: Int = 1,
    ): Boolean {
        if (width <= 0 || height <= 0 || rowStride <= 0 || pixelStride <= 0) return false
        val minRowBytes = (width - 1).toLong() * pixelStride.toLong() + 1L
        if (rowStride.toLong() < minRowBytes) return false
        val requiredBytes = (height - 1).toLong() * rowStride.toLong() + minRowBytes
        return yPlaneSize.toLong() >= requiredBytes
    }

    /** 将含硬件 stride padding 的 Y 平面提取紧缩为连续 `width × height` 单通道亮度数组（支持复用目标缓冲避免高频 GC）。 */
    fun packYPlaneInto(
        source: ByteArray,
        width: Int,
        height: Int,
        rowStride: Int,
        pixelStride: Int = 1,
        sourceLength: Int = source.size,
        destination: ByteArray? = null,
    ): ByteArray? {
        val effectiveLen = sourceLength.coerceIn(0, source.size)
        if (!isValidYuvBuffer(effectiveLen, rowStride, width, height, pixelStride)) return null
        val requiredOut = width * height
        val out = if (destination != null && destination.size >= requiredOut) {
            destination
        } else {
            ByteArray(requiredOut)
        }
        if (pixelStride == 1 && rowStride == width) {
            java.lang.System.arraycopy(source, 0, out, 0, requiredOut)
            return out
        }
        var dstRowOffset = 0
        for (y in 0 until height) {
            val srcRowOffset = y * rowStride
            if (pixelStride == 1) {
                java.lang.System.arraycopy(source, srcRowOffset, out, dstRowOffset, width)
            } else {
                var srcIdx = srcRowOffset
                for (x in 0 until width) {
                    out[dstRowOffset + x] = source[srcIdx]
                    srcIdx += pixelStride
                }
            }
            dstRowOffset += width
        }
        return out
    }

    /** 将含硬件 stride padding 的 Y 平面提取紧缩为连续 `width × height` 单通道亮度数组。 */
    fun packYPlane(
        source: ByteArray,
        width: Int,
        height: Int,
        rowStride: Int,
        pixelStride: Int = 1,
    ): ByteArray? = packYPlaneInto(
        source = source,
        width = width,
        height = height,
        rowStride = rowStride,
        pixelStride = pixelStride,
        sourceLength = source.size,
        destination = null,
    )

    /** 将紧凑的 `width × height` 单通道亮度帧顺时针旋转 90°，输出尺寸为 `height × width`。 */
    fun rotateLuminance90Cw(data: ByteArray, width: Int, height: Int): ByteArray {
        require(width > 0 && height > 0) { "Invalid frame dimensions: ${width}x${height}" }
        require(data.size >= width * height) { "Luminance buffer too small: ${data.size} < ${width * height}" }
        val rotated = ByteArray(width * height)
        for (y in 0 until height) {
            val srcRow = y * width
            val dstX = height - 1 - y
            for (x in 0 until width) {
                rotated[x * height + dstX] = data[srcRow + x]
            }
        }
        return rotated
    }

    /** 低负载分析节流判断（约 120ms/帧）。 */
    fun shouldAnalyzeFrame(
        lastAnalyzedAtMs: Long,
        nowMs: Long,
        minIntervalMs: Long = MIN_FRAME_INTERVAL_MS,
    ): Boolean {
        val interval = minIntervalMs.coerceAtLeast(0L)
        if (lastAnalyzedAtMs <= 0L || nowMs < lastAnalyzedAtMs) return true
        return (nowMs - lastAnalyzedAtMs) >= interval
    }

    /**
     * 计算 2 的幂次 `BitmapFactory.Options.inSampleSize`，将解码长边控制在紧贴 `maxEdge`（`<= 1.5 * maxEdge`）范围，
     * 规避 3199×3199 等边界大图 40MB+ 瞬时 OOM 与位移溢出。
     */
    fun computeDecodeInSampleSize(
        rawWidth: Int,
        rawHeight: Int,
        maxEdge: Int = MAX_IMAGE_DECODE_EDGE,
    ): Int {
        if (rawWidth <= 0 || rawHeight <= 0 || maxEdge <= 0) return 1
        val longEdge = maxOf(rawWidth, rawHeight).toLong()
        val threshold = (maxEdge.toLong() * 3L) / 2L
        var sample = 1
        while (longEdge > threshold * sample.toLong() && sample < (1 shl 20)) {
            sample *= 2
        }
        return sample.coerceAtLeast(1)
    }

    /**
     * 实时相机低发热解码策略：
     * - 首遍仅在居中裁切区跑 `HybridBinarizer`（不设 `TRY_HARDER`）；
     * - 每隔 4 帧交替启用全帧 `Hybrid` 或 `GlobalHistogram` 兜底；
     * - 每步执行前检查 [isCancelled] 提前中止，去除无意义的每帧 90° 全帧拷贝。
     */
    fun decodeQrFromLuminanceRealtime(
        yData: ByteArray,
        width: Int,
        height: Int,
        frameIndex: Long,
        reader: QRCodeReader = QRCodeReader(),
        isCancelled: () -> Boolean = { false },
    ): String? {
        if (width <= 0 || height <= 0 || yData.size < width * height) return null
        if (isCancelled()) return null
        val fastHints = buildRealtimeFastHints()

        // 1. 首遍仅跑居中裁切 Hybrid（不设 TRY_HARDER）
        val crop = if (width >= 120 && height >= 120) {
            computeCenteredYuvCropOrNull(width, height, DEFAULT_CENTER_CROP_RATIO)
        } else {
            null
        }
        if (crop != null && (crop.width < width || crop.height < height)) {
            val croppedSource = PlanarYUVLuminanceSource(
                yData,
                width,
                height,
                crop.left,
                crop.top,
                crop.width,
                crop.height,
                false,
            )
            decodeSingleHybrid(reader, croppedSource, fastHints)?.let { return it }
        } else {
            val fullSource = PlanarYUVLuminanceSource(yData, width, height, 0, 0, width, height, false)
            decodeSingleHybrid(reader, fullSource, fastHints)?.let { return it }
        }

        if (isCancelled()) return null
        // 2. 每隔 4 帧交替启用全帧 / GlobalHistogram 兜底
        if (frameIndex % 4L != 0L) return null

        val fullSource = PlanarYUVLuminanceSource(yData, width, height, 0, 0, width, height, false)
        val useGlobalPass = ((frameIndex / 4L) % 2L) != 0L
        if (!useGlobalPass) {
            if (crop != null && (crop.width < width || crop.height < height)) {
                decodeSingleHybrid(reader, fullSource, fastHints)?.let { return it }
            }
            if (isCancelled()) return null
            if (crop != null && (crop.width < width || crop.height < height)) {
                val croppedSource = PlanarYUVLuminanceSource(
                    yData,
                    width,
                    height,
                    crop.left,
                    crop.top,
                    crop.width,
                    crop.height,
                    false,
                )
                decodeSingleGlobal(reader, croppedSource, fastHints)?.let { return it }
            }
        } else {
            decodeSingleGlobal(reader, fullSource, fastHints)?.let { return it }
        }
        return null
    }

    /**
     * 使用纯离线 ZXing Core `QRCodeReader` 解码紧凑单通道 Y 亮度帧：
     * 1. 优先尝试居中裁切区（提速并聚焦取景框）；
     * 2. 未命中时扫描全帧；
     * 3. 若启用 `allowRotateFallback`，执行 90° 顺时针旋转兜底。
     */
    fun decodeQrFromLuminance(
        yData: ByteArray,
        width: Int,
        height: Int,
        allowRotateFallback: Boolean = true,
    ): String? {
        if (width <= 0 || height <= 0 || yData.size < width * height) return null
        val hints = buildDecodeHints()
        val reader = QRCodeReader()

        // 1. 居中裁切区快速识别
        if (width >= 120 && height >= 120) {
            val crop = computeCenteredYuvCropOrNull(width, height, DEFAULT_CENTER_CROP_RATIO)
            if (crop != null && (crop.width < width || crop.height < height)) {
                val croppedSource = PlanarYUVLuminanceSource(
                    yData,
                    width,
                    height,
                    crop.left,
                    crop.top,
                    crop.width,
                    crop.height,
                    false,
                )
                decodeWithBinarizers(reader, croppedSource, hints, tryGlobalFallback = false)?.let { return it }
            }
        }

        // 2. 全帧识别（HybridBinarizer + GlobalHistogramBinarizer）
        val fullSource = PlanarYUVLuminanceSource(
            yData,
            width,
            height,
            0,
            0,
            width,
            height,
            false,
        )
        decodeWithBinarizers(reader, fullSource, hints, tryGlobalFallback = true)?.let { return it }

        // 3. 90° 旋转兜底（兼容竖屏/横屏传感器方向差异与边界码）
        if (allowRotateFallback) {
            val rotatedY = rotateLuminance90Cw(yData, width, height)
            val rotatedSource = PlanarYUVLuminanceSource(
                rotatedY,
                height,
                width,
                0,
                0,
                height,
                width,
                false,
            )
            decodeWithBinarizers(reader, rotatedSource, hints, tryGlobalFallback = true)?.let { return it }
        }
        return null
    }

    /** 使用纯离线 ZXing Core `QRCodeReader` 解码 ARGB 像素数组（同时尝试 Hybrid、GlobalHistogram 与反色兜底）。 */
    fun decodeQrFromArgbPixels(
        pixels: IntArray,
        width: Int,
        height: Int,
    ): String? {
        if (width <= 0 || height <= 0 || pixels.size < width * height) return null
        val hints = buildDecodeHints()
        val reader = QRCodeReader()
        val rgbSource = RGBLuminanceSource(width, height, pixels)
        decodeWithBinarizers(reader, rgbSource, hints, tryGlobalFallback = true)?.let { return it }

        // 深色背景反色二维码兜底
        val invertedSource = runCatching { rgbSource.invert() }.getOrNull()
        if (invertedSource != null) {
            decodeWithBinarizers(reader, invertedSource, hints, tryGlobalFallback = true)?.let { return it }
        }
        return null
    }

    private fun buildRealtimeFastHints(): Map<DecodeHintType, Any> {
        val hints = EnumMap<DecodeHintType, Any>(DecodeHintType::class.java)
        hints[DecodeHintType.CHARACTER_SET] = "UTF-8"
        return hints
    }

    private fun buildDecodeHints(): Map<DecodeHintType, Any> {
        val hints = EnumMap<DecodeHintType, Any>(DecodeHintType::class.java)
        hints[DecodeHintType.CHARACTER_SET] = "UTF-8"
        hints[DecodeHintType.TRY_HARDER] = java.lang.Boolean.TRUE
        return hints
    }

    private fun decodeSingleHybrid(
        reader: QRCodeReader,
        source: LuminanceSource,
        hints: Map<DecodeHintType, Any>,
    ): String? {
        return try {
            val res = reader.decode(BinaryBitmap(HybridBinarizer(source)), hints)
            sanitizeDecodedTextOrNull(res.text)
        } catch (_: NotFoundException) {
            null
        } catch (_: Throwable) {
            null
        } finally {
            reader.reset()
        }
    }

    private fun decodeSingleGlobal(
        reader: QRCodeReader,
        source: LuminanceSource,
        hints: Map<DecodeHintType, Any>,
    ): String? {
        return try {
            val res = reader.decode(BinaryBitmap(GlobalHistogramBinarizer(source)), hints)
            sanitizeDecodedTextOrNull(res.text)
        } catch (_: NotFoundException) {
            null
        } catch (_: Throwable) {
            null
        } finally {
            reader.reset()
        }
    }

    private fun decodeWithBinarizers(
        reader: QRCodeReader,
        source: LuminanceSource,
        hints: Map<DecodeHintType, Any>,
        tryGlobalFallback: Boolean,
    ): String? {
        decodeSingleHybrid(reader, source, hints)?.let { return it }
        if (tryGlobalFallback) {
            decodeSingleGlobal(reader, source, hints)?.let { return it }
        }
        return null
    }
}

/**
 * 《与你同框》V11.1 纯离线原生二维码扫码通道控制器（CameraX 1.4.2 + TextureRegistry + ZXing Core 3.5.3）。
 *
 * 工程红线与隔离设计：
 * - 零外联、零 MLKit Barcode 遥测，100% 本地纯离线解码；
 * - 复用 CameraX 1.4.2 + Flutter `TextureRegistry.SurfaceTextureEntry` 零拷贝预览与 `ImageAnalysis`；
 * - 兼容仅前置相机的模拟器自动回退 `DEFAULT_FRONT_CAMERA`；
 * - 切后台 `onHostPaused()` 立即 `unbindAll()` 释放相机硬件防发热耗电；
 * - 本地文件与相册选图解码均下采样至 `<= 1600px` 防 OOM，且硬拒 `private_vault`/`.wyv` 暗室路径。
 */
class QrScannerController(
    private val activity: FragmentActivity,
    private val storageGate: StorageMaintenanceGate? = null,
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/qr_scanner"
        const val EVENT_CHANNEL = "couple_photo_prototype/qr_scanner_events"
        const val REQUEST_CAMERA_PERMISSION = 7619
        const val REQUEST_PICK_QR_IMAGE = 7620

        private const val PREFS_NAME = "withyou_camera_prefs"
        private const val KEY_PERMISSION_REQUESTED = "camera_permission_requested"
        private const val DEFAULT_PREVIEW_WIDTH = 1280
        private const val DEFAULT_PREVIEW_HEIGHT = 720
        private const val PICK_TMP_DIR_NAME = "qr_pick_tmp"
        private const val STALE_PICK_TMP_MS = 10L * 60L * 1000L
        private const val COPY_BUFFER_SIZE = 16 * 1024

        private val TEMP_PICK_SEQ = AtomicLong(0L)
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val eventLock = Any()
    private val debounceGate = QrScannerSpec.ScanDebounceGate(QrScannerSpec.DEFAULT_DEBOUNCE_WINDOW_MS)
    private val scannerGeneration = AtomicLong(0L)
    private val lastAnalyzedAtMs = AtomicLong(0L)
    private val analyzedFrameCounter = AtomicLong(0L)
    private val disposed = AtomicBoolean(false)

    private val analysisExecutor = Executors.newSingleThreadExecutor(
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-qr-analysis").apply { isDaemon = true }
        },
    )
    private val ioExecutor = Executors.newSingleThreadExecutor(
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-qr-io").apply { isDaemon = true }
        },
    )

    // 仅由单线程 analysisExecutor 独占访问的复用缓冲与解码器，避免实时扫描高频 GC 与发热
    private var reusableRawYBuffer: ByteArray = ByteArray(0)
    private var reusablePackedYBuffer: ByteArray = ByteArray(0)
    private val realtimeQrReader = QRCodeReader()

    private var textureRegistry: TextureRegistry? = null

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var activeEventToken: Long = 0L

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingPickResult: MethodChannel.Result? = null

    private var cameraProvider: ProcessCameraProvider? = null
    private var activeCamera: Camera? = null
    private var activePreview: Preview? = null
    private var activeAnalysis: ImageAnalysis? = null
    private var activeTextureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var activeSurface: Surface? = null
    private val liveSurfaces = LinkedHashSet<Surface>()
    private var orientationEventListener: OrientationEventListener? = null
    private var torchEnabled: Boolean = false
    private var lastPreviewWidth: Int = DEFAULT_PREVIEW_WIDTH
    private var lastPreviewHeight: Int = DEFAULT_PREVIEW_HEIGHT

    fun attachTextureRegistry(registry: TextureRegistry) {
        textureRegistry = registry
    }

    fun setEventSink(sink: EventChannel.EventSink?, token: Long = 0L) {
        synchronized(eventLock) {
            if (disposed.get() || sink == null) {
                eventSink = null
                activeEventToken = 0L
                return
            }
            eventSink = sink
            activeEventToken = if (token > 0L) token else 0L
        }
    }

    fun clearEventSink(sink: EventChannel.EventSink? = null, token: Long = 0L) {
        synchronized(eventLock) {
            val shouldClear = (token > 0L && token == activeEventToken) ||
                (token == 0L && (sink == null || sink === eventSink))
            if (shouldClear) {
                eventSink = null
                activeEventToken = 0L
            }
        }
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed.get()) {
            safeReply(result, mapOf("ok" to false, "error" to "disposed", "message" to "扫码服务已关闭"))
            return
        }
        when (call.method) {
            "checkPermission" -> safeReply(result, checkPermissionPayload())
            "requestPermission" -> handleRequestPermission(result)
            "startScanner" -> handleStartScanner(result)
            "setTorch" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                handleSetTorch(enabled, result)
            }
            "stopScanner" -> {
                stopAndReleaseScanner()
                safeReply(result, mapOf("ok" to true))
            }
            "decodeQrFromImagePath" -> {
                val path = call.argument<String>("path")?.trim().orEmpty()
                handleDecodeQrFromImagePath(path, result)
            }
            "pickAndDecodeQrImage" -> handlePickAndDecodeQrImage(result)
            else -> runCatching { result.notImplemented() }
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        @Suppress("UNUSED_PARAMETER") permissions: Array<out String>,
        @Suppress("UNUSED_PARAMETER") grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CAMERA_PERMISSION) return false
        val pending = pendingPermissionResult ?: return true
        pendingPermissionResult = null
        safeReply(pending, checkPermissionPayload())
        return true
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PICK_QR_IMAGE) return false
        if (disposed.get()) {
            val stalePending = pendingPickResult
            pendingPickResult = null
            if (stalePending != null) {
                safeReply(
                    stalePending,
                    mapOf(
                        "ok" to false,
                        "cancelled" to true,
                        "text" to null,
                        "error" to "disposed",
                    ),
                )
            }
            return true
        }
        val pending = pendingPickResult ?: return true
        pendingPickResult = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            safeReply(
                pending,
                mapOf(
                    "ok" to false,
                    "cancelled" to true,
                    "text" to null,
                    "error" to null,
                ),
            )
            return true
        }
        val uri = data.data!!
        val rawUriStr = uri.toString()
        if (QrScannerSpec.isForbiddenPickedContentUri(rawUriStr, activity.packageName)) {
            safeReply(
                pending,
                mapOf(
                    "ok" to false,
                    "cancelled" to false,
                    "text" to null,
                    "error" to "forbidden_path",
                ),
            )
            return true
        }
        if (uri.scheme.equals("file", ignoreCase = true)) {
            val pickedFile = uri.path?.let { File(it) }?.let { runCatching { it.canonicalFile }.getOrNull() }
            if (pickedFile == null ||
                QrScannerSpec.isForbiddenImagePath(pickedFile.path) ||
                !isAllowedPublicImageFile(activity.applicationContext, pickedFile)
            ) {
                safeReply(
                    pending,
                    mapOf(
                        "ok" to false,
                        "cancelled" to false,
                        "text" to null,
                        "error" to "forbidden_path",
                    ),
                )
                return true
            }
        }
        val appContext = activity.applicationContext
        executeIoSafely(
            onRejected = {
                postResult(
                    pending,
                    mapOf(
                        "ok" to false,
                        "cancelled" to false,
                        "text" to null,
                        "error" to if (disposed.get()) "disposed" else ErrorClassifier.CODE_BUSY,
                    ),
                )
            },
        ) {
            val payload = decodeQrFromContentUri(appContext, uri)
            postResult(pending, payload)
        }
        return true
    }

    /** 切后台或锁屏瞬间先关闭手电筒，再解绑 CameraX 释放硬件，杜绝后台发热耗电。 */
    fun onHostPaused() {
        scannerGeneration.incrementAndGet()
        runCatching { activeCamera?.cameraControl?.enableTorch(false) }
        torchEnabled = false
        disableOrientationListener()
        runCatching { activeAnalysis?.clearAnalyzer() }
        activeAnalysis = null
        activePreview = null
        runCatching { cameraProvider?.unbindAll() }
        activeCamera = null
        debounceGate.reset()
        lastAnalyzedAtMs.set(0L)
    }

    fun dispose() {
        if (!disposed.compareAndSet(false, true)) return
        synchronized(eventLock) {
            eventSink = null
            activeEventToken = 0L
        }
        pendingPermissionResult?.let { pending ->
            safeReply(
                pending,
                mapOf(
                    "granted" to false,
                    "canRequest" to false,
                    "permanentlyDenied" to false,
                ),
            )
        }
        pendingPermissionResult = null
        pendingPickResult?.let { pending ->
            safeReply(
                pending,
                mapOf(
                    "ok" to false,
                    "cancelled" to true,
                    "text" to null,
                    "error" to "disposed",
                ),
            )
        }
        pendingPickResult = null
        stopAndReleaseScanner()
        runCatching { analysisExecutor.shutdownNow() }
        runCatching { ioExecutor.shutdownNow() }
    }

    // =========================================================================
    // 权限检查与申请（与 OverlayCameraController 统一偏好键与三字段契约）
    // =========================================================================

    private fun prefs() = activity.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    private fun hasCameraPermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    private fun checkPermissionPayload(): Map<String, Boolean> {
        val granted = hasCameraPermission()
        if (granted) {
            return mapOf(
                "granted" to true,
                "canRequest" to true,
                "permanentlyDenied" to false,
            )
        }
        val askedBefore = prefs().getBoolean(KEY_PERMISSION_REQUESTED, false)
        val shouldShowRationale = ActivityCompat.shouldShowRequestPermissionRationale(
            activity,
            Manifest.permission.CAMERA,
        )
        val canRequest = !askedBefore || shouldShowRationale
        return mapOf(
            "granted" to false,
            "canRequest" to canRequest,
            "permanentlyDenied" to !canRequest,
        )
    }

    private fun handleRequestPermission(result: MethodChannel.Result) {
        if (hasCameraPermission()) {
            safeReply(result, checkPermissionPayload())
            return
        }
        if (pendingPermissionResult != null) {
            safeReply(result, checkPermissionPayload())
            return
        }
        prefs().edit().putBoolean(KEY_PERMISSION_REQUESTED, true).apply()
        pendingPermissionResult = result
        try {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.CAMERA),
                REQUEST_CAMERA_PERMISSION,
            )
        } catch (_: Throwable) {
            pendingPermissionResult = null
            safeReply(result, checkPermissionPayload())
        }
    }

    // =========================================================================
    // CameraX 实时预览与离线 ZXing 分析
    // =========================================================================

    private fun handleStartScanner(result: MethodChannel.Result) {
        if (!hasCameraPermission()) {
            safeReply(result, startFailurePayload(ErrorClassifier.CODE_PERMISSION_DENIED))
            return
        }
        val registry = textureRegistry
        if (registry == null) {
            safeReply(result, startFailurePayload("texture_registry_unavailable"))
            return
        }

        val gen = scannerGeneration.incrementAndGet()
        debounceGate.reset()
        lastAnalyzedAtMs.set(0L)
        analyzedFrameCounter.set(0L)
        torchEnabled = false

        val mainExecutor = ContextCompat.getMainExecutor(activity)
        val providerFuture = try {
            ProcessCameraProvider.getInstance(activity)
        } catch (error: Throwable) {
            val code = ErrorClassifier.classify(error, "camera_unavailable")
            safeReply(result, startFailurePayload(code))
            return
        }

        providerFuture.addListener(
            {
                if (disposed.get() || gen != scannerGeneration.get() || activity.isFinishing || activity.isDestroyed) {
                    safeReply(result, startFailurePayload(ErrorClassifier.CODE_CANCELLED))
                    return@addListener
                }
                try {
                    val provider = providerFuture.get()
                    cameraProvider = provider

                    val hasBack = runCatching { provider.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA) }.getOrDefault(false)
                    val hasFront = runCatching { provider.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA) }.getOrDefault(false)
                    if (!hasBack && !hasFront) {
                        safeReply(result, startFailurePayload("camera_unavailable"))
                        return@addListener
                    }
                    val selector = if (hasBack) {
                        CameraSelector.DEFAULT_BACK_CAMERA
                    } else {
                        CameraSelector.DEFAULT_FRONT_CAMERA
                    }

                    val targetRotation = currentDisplaySurfaceRotation()
                    val previewResolutionSelector = ResolutionSelector.Builder()
                        .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
                        .build()
                    val analysisResolutionSelector = ResolutionSelector.Builder()
                        .setResolutionStrategy(
                            ResolutionStrategy(
                                Size(DEFAULT_PREVIEW_WIDTH, DEFAULT_PREVIEW_HEIGHT),
                                ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                            ),
                        )
                        .build()

                    val textureEntry = activeTextureEntry ?: registry.createSurfaceTexture().also {
                        activeTextureEntry = it
                    }
                    val textureId = textureEntry.id()

                    val preview = Preview.Builder()
                        .setResolutionSelector(previewResolutionSelector)
                        .setTargetRotation(targetRotation)
                        .build()
                    preview.setSurfaceProvider(mainExecutor) { request ->
                        try {
                            if (disposed.get() || gen != scannerGeneration.get() || activeTextureEntry !== textureEntry) {
                                runCatching { request.willNotProvideSurface() }
                                return@setSurfaceProvider
                            }
                            val res = request.resolution
                            lastPreviewWidth = res.width
                            lastPreviewHeight = res.height
                            val st = textureEntry.surfaceTexture()
                            st.setDefaultBufferSize(res.width, res.height)
                            val surface = Surface(st)
                            liveSurfaces.add(surface)
                            activeSurface = surface
                            request.provideSurface(surface, mainExecutor) {
                                runCatching { surface.release() }
                                liveSurfaces.remove(surface)
                                if (activeSurface === surface) {
                                    activeSurface = null
                                }
                            }
                        } catch (_: Throwable) {
                            runCatching { request.willNotProvideSurface() }
                        }
                    }

                    val imageAnalysis = ImageAnalysis.Builder()
                        .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                        .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_YUV_420_888)
                        .setResolutionSelector(analysisResolutionSelector)
                        .setTargetRotation(targetRotation)
                        .build()
                    imageAnalysis.setAnalyzer(analysisExecutor) { imageProxy ->
                        analyzeFrame(imageProxy, gen)
                    }

                    provider.unbindAll()
                    val boundCamera = provider.bindToLifecycle(activity, selector, preview, imageAnalysis)
                    activeCamera = boundCamera
                    activePreview = preview
                    activeAnalysis = imageAnalysis
                    enableOrientationListener()

                    val resInfo = preview.resolutionInfo
                    val sensorWidth = resInfo?.resolution?.width ?: lastPreviewWidth
                    val sensorHeight = resInfo?.resolution?.height ?: lastPreviewHeight
                    val rotationDegrees = resInfo?.rotationDegrees ?: boundCamera.cameraInfo.sensorRotationDegrees
                    val hasTorch = boundCamera.cameraInfo.hasFlashUnit()

                    lastPreviewWidth = sensorWidth
                    lastPreviewHeight = sensorHeight

                    val rotatedQuarterTurn = ((rotationDegrees % 180) + 180) % 180 != 0
                    val displayWidth = if (rotatedQuarterTurn) sensorHeight else sensorWidth
                    val displayHeight = if (rotatedQuarterTurn) sensorWidth else sensorHeight

                    safeReply(
                        result,
                        mapOf(
                            "ok" to true,
                            "textureId" to textureId,
                            "width" to displayWidth,
                            "height" to displayHeight,
                            "previewWidth" to displayWidth,
                            "previewHeight" to displayHeight,
                            "displayWidth" to displayWidth,
                            "displayHeight" to displayHeight,
                            "sensorWidth" to sensorWidth,
                            "sensorHeight" to sensorHeight,
                            "rotationDegrees" to rotationDegrees,
                            "hasTorch" to hasTorch,
                        ),
                    )
                } catch (error: Throwable) {
                    val code = ErrorClassifier.classify(error, "camera_unavailable")
                    ErrorClassifier.DiagnosticRing.record("qr_scanner", "start", code)
                    safeReply(result, startFailurePayload(code))
                }
            },
            mainExecutor,
        )
    }

    private fun startFailurePayload(errorCode: String): Map<String, Any> {
        val message = when (errorCode) {
            ErrorClassifier.CODE_PERMISSION_DENIED -> "需要相机权限才能扫码，也可以从相册识别或手动粘贴"
            "texture_registry_unavailable" -> "相机预览通道暂未就绪，请重试或改用相册识别"
            ErrorClassifier.CODE_CANCELLED -> "相机扫码启动已取消"
            ErrorClassifier.CODE_BUSY -> "相机正在准备中，请稍候重试"
            "camera_unavailable" -> "当前设备相机暂不可用，可使用相册识别或手动粘贴"
            else -> "相机启动未成功，可改用相册识别二维码或手动粘贴"
        }
        return mapOf(
            "ok" to false,
            "error" to errorCode,
            "message" to message,
        )
    }

    private fun analyzeFrame(imageProxy: ImageProxy, expectedGeneration: Long) {
        try {
            if (disposed.get() || expectedGeneration != scannerGeneration.get()) return
            val nowMonoMs = QrScannerSpec.monotonicNowMs()
            val prevMs = lastAnalyzedAtMs.get()
            if (!QrScannerSpec.shouldAnalyzeFrame(prevMs, nowMonoMs, QrScannerSpec.MIN_FRAME_INTERVAL_MS)) {
                return
            }
            if (!lastAnalyzedAtMs.compareAndSet(prevMs, nowMonoMs)) {
                return
            }

            val width = imageProxy.width
            val height = imageProxy.height
            if (width <= 0 || height <= 0 || imageProxy.planes.isEmpty()) return

            val yPlane = imageProxy.planes[0]
            val yBuffer = yPlane.buffer
            val remaining = yBuffer.remaining()
            if (remaining <= 0) return

            if (reusableRawYBuffer.size < remaining) {
                reusableRawYBuffer = ByteArray(remaining)
            }
            yBuffer.get(reusableRawYBuffer, 0, remaining)
            if (disposed.get() || expectedGeneration != scannerGeneration.get()) return

            val packedNeeded = width * height
            if (reusablePackedYBuffer.size < packedNeeded) {
                reusablePackedYBuffer = ByteArray(packedNeeded)
            }
            val packedY = QrScannerSpec.packYPlaneInto(
                source = reusableRawYBuffer,
                width = width,
                height = height,
                rowStride = yPlane.rowStride,
                pixelStride = yPlane.pixelStride,
                sourceLength = remaining,
                destination = reusablePackedYBuffer,
            ) ?: return

            if (disposed.get() || expectedGeneration != scannerGeneration.get()) return
            val frameIndex = analyzedFrameCounter.incrementAndGet()
            val decoded = QrScannerSpec.decodeQrFromLuminanceRealtime(
                yData = packedY,
                width = width,
                height = height,
                frameIndex = frameIndex,
                reader = realtimeQrReader,
                isCancelled = { disposed.get() || expectedGeneration != scannerGeneration.get() },
            ) ?: return

            val detectMonoMs = QrScannerSpec.monotonicNowMs()
            if (!debounceGate.shouldEmit(decoded, detectMonoMs)) return
            if (disposed.get() || expectedGeneration != scannerGeneration.get()) return

            emitEvent(
                mapOf(
                    "type" to "qr_detected",
                    "text" to decoded,
                    "detectedAtMs" to System.currentTimeMillis(),
                ),
            )
        } catch (_: Throwable) {
            // 严防异常中断 CameraX 分析线程
        } finally {
            runCatching { imageProxy.close() }
        }
    }

    private fun handleSetTorch(enabled: Boolean, result: MethodChannel.Result) {
        val camera = activeCamera
        if (camera == null || !camera.cameraInfo.hasFlashUnit()) {
            torchEnabled = false
            safeReply(result, mapOf("ok" to false, "enabled" to false))
            return
        }
        val mainExecutor = ContextCompat.getMainExecutor(activity)
        try {
            val future = camera.cameraControl.enableTorch(enabled)
            future.addListener(
                {
                    if (disposed.get()) {
                        safeReply(result, mapOf("ok" to false, "enabled" to false))
                        return@addListener
                    }
                    try {
                        future.get()
                        torchEnabled = enabled
                        safeReply(result, mapOf("ok" to true, "enabled" to torchEnabled))
                    } catch (_: Throwable) {
                        val actualOn = runCatching {
                            activeCamera?.cameraInfo?.torchState?.value == TorchState.ON
                        }.getOrDefault(false)
                        torchEnabled = actualOn
                        safeReply(result, mapOf("ok" to false, "enabled" to torchEnabled))
                    }
                },
                mainExecutor,
            )
        } catch (_: Throwable) {
            val actualOn = runCatching {
                camera.cameraInfo.torchState.value == TorchState.ON
            }.getOrDefault(false)
            torchEnabled = actualOn
            safeReply(result, mapOf("ok" to false, "enabled" to torchEnabled))
        }
    }

    private fun stopAndReleaseScanner() {
        scannerGeneration.incrementAndGet()
        debounceGate.reset()
        lastAnalyzedAtMs.set(0L)
        analyzedFrameCounter.set(0L)
        disableOrientationListener()
        if (torchEnabled) {
            runCatching { activeCamera?.cameraControl?.enableTorch(false) }
            torchEnabled = false
        }
        runCatching { activeAnalysis?.clearAnalyzer() }
        activeAnalysis = null
        activePreview = null
        runCatching { cameraProvider?.unbindAll() }
        activeCamera = null
        val surfacesToRelease = liveSurfaces.toList()
        liveSurfaces.clear()
        for (surface in surfacesToRelease) {
            runCatching { surface.release() }
        }
        activeSurface?.let { s ->
            if (s !in surfacesToRelease) {
                runCatching { s.release() }
            }
        }
        activeSurface = null
        runCatching { activeTextureEntry?.release() }
        activeTextureEntry = null
    }

    private fun enableOrientationListener() {
        disableOrientationListener()
        val listener = object : OrientationEventListener(activity) {
            override fun onOrientationChanged(orientation: Int) {
                if (orientation == ORIENTATION_UNKNOWN || disposed.get()) return
                val targetRotation = when {
                    orientation >= 45 && orientation < 135 -> Surface.ROTATION_270
                    orientation >= 135 && orientation < 225 -> Surface.ROTATION_180
                    orientation >= 225 && orientation < 315 -> Surface.ROTATION_90
                    else -> Surface.ROTATION_0
                }
                runCatching { activePreview?.targetRotation = targetRotation }
                runCatching { activeAnalysis?.targetRotation = targetRotation }
            }
        }
        if (listener.canDetectOrientation()) {
            listener.enable()
            orientationEventListener = listener
        }
    }

    private fun disableOrientationListener() {
        runCatching { orientationEventListener?.disable() }
        orientationEventListener = null
    }

    // =========================================================================
    // 本地图片与相册选图离线解码（显式白名单 + storageGate + 单次流拷贝）
    // =========================================================================

    private fun handleDecodeQrFromImagePath(rawPath: String, result: MethodChannel.Result) {
        if (rawPath.isEmpty() || QrScannerSpec.isForbiddenImagePath(rawPath)) {
            safeReply(
                result,
                mapOf(
                    "ok" to false,
                    "text" to null,
                    "error" to "forbidden_path",
                ),
            )
            return
        }
        val appContext = activity.applicationContext
        executeIoSafely(
            onRejected = {
                postResult(
                    result,
                    mapOf(
                        "ok" to false,
                        "text" to null,
                        "error" to if (disposed.get()) "disposed" else ErrorClassifier.CODE_BUSY,
                    ),
                )
            },
        ) {
            val payload = decodeQrFromFilePath(appContext, rawPath)
            postResult(result, payload)
        }
    }

    private fun decodeQrFromFilePath(context: Context, rawPath: String): Map<String, Any?> {
        return try {
            withStorageReadAccess {
                val file = File(rawPath)
                val canonicalFile = runCatching { file.canonicalFile }.getOrNull()
                val canonical = canonicalFile?.path
                if (canonicalFile == null ||
                    canonical == null ||
                    QrScannerSpec.isForbiddenImagePath(canonical) ||
                    !isAllowedPublicImageFile(context, canonicalFile)
                ) {
                    return@withStorageReadAccess mapOf("ok" to false, "text" to null, "error" to "forbidden_path")
                }
                if (!canonicalFile.isFile || !canonicalFile.canRead() || canonicalFile.length() <= 0L) {
                    return@withStorageReadAccess mapOf("ok" to false, "text" to null, "error" to "file_not_found")
                }
                if (canonicalFile.length() > QrScannerSpec.MAX_IMAGE_FILE_BYTES) {
                    return@withStorageReadAccess mapOf("ok" to false, "text" to null, "error" to "file_too_large")
                }
                decodeQrFromLocalFile(canonicalFile, includeCancelledField = false)
            }
        } catch (error: Throwable) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_DECODE_FAILED)
            ErrorClassifier.DiagnosticRing.record("qr_scanner", "decode_path", code)
            mapOf("ok" to false, "text" to null, "error" to code)
        }
    }

    @Suppress("DEPRECATION")
    private fun handlePickAndDecodeQrImage(result: MethodChannel.Result) {
        if (pendingPickResult != null) {
            safeReply(
                result,
                mapOf(
                    "ok" to false,
                    "cancelled" to false,
                    "text" to null,
                    "error" to ErrorClassifier.CODE_BUSY,
                ),
            )
            return
        }
        val openDocIntent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "image/*"
        }
        val getContentIntent = Intent(Intent.ACTION_GET_CONTENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "image/*"
        }
        val chosenIntent = if (openDocIntent.resolveActivity(activity.packageManager) != null) {
            openDocIntent
        } else {
            getContentIntent
        }
        pendingPickResult = result
        try {
            activity.startActivityForResult(chosenIntent, REQUEST_PICK_QR_IMAGE)
        } catch (error: Throwable) {
            pendingPickResult = null
            val code = ErrorClassifier.classify(error, "picker_unavailable")
            safeReply(
                result,
                mapOf(
                    "ok" to false,
                    "cancelled" to false,
                    "text" to null,
                    "error" to code,
                ),
            )
        }
    }

    private fun decodeQrFromContentUri(context: Context, uri: Uri): Map<String, Any?> {
        var tempFile: File? = null
        return try {
            withStorageReadAccess {
                val tmpDir = File(context.cacheDir, PICK_TMP_DIR_NAME)
                if (!tmpDir.exists()) {
                    tmpDir.mkdirs()
                }
                cleanupStalePickTempFiles(tmpDir)
                val staged = File(
                    tmpDir,
                    "qr_pick_${System.nanoTime()}_${TEMP_PICK_SEQ.incrementAndGet()}.tmp",
                )
                tempFile = staged

                val resolver = context.contentResolver
                var totalCopied = 0L
                val opened = resolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(staged).use { output ->
                        val buffer = ByteArray(COPY_BUFFER_SIZE)
                        while (true) {
                            if (disposed.get()) {
                                return@withStorageReadAccess mapOf(
                                    "ok" to false,
                                    "cancelled" to true,
                                    "text" to null,
                                    "error" to "disposed",
                                )
                            }
                            val read = input.read(buffer)
                            if (read <= 0) break
                            totalCopied += read.toLong()
                            if (totalCopied > QrScannerSpec.MAX_IMAGE_FILE_BYTES) {
                                return@withStorageReadAccess mapOf(
                                    "ok" to false,
                                    "cancelled" to false,
                                    "text" to null,
                                    "error" to "file_too_large",
                                )
                            }
                            output.write(buffer, 0, read)
                        }
                        output.flush()
                    }
                    true
                } ?: false

                if (!opened) {
                    return@withStorageReadAccess mapOf(
                        "ok" to false,
                        "cancelled" to false,
                        "text" to null,
                        "error" to ErrorClassifier.CODE_IO_ERROR,
                    )
                }
                if (totalCopied <= 0L) {
                    return@withStorageReadAccess mapOf(
                        "ok" to false,
                        "cancelled" to false,
                        "text" to null,
                        "error" to ErrorClassifier.CODE_DECODE_FAILED,
                    )
                }
                decodeQrFromLocalFile(staged, includeCancelledField = true)
            }
        } catch (error: Throwable) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_DECODE_FAILED)
            ErrorClassifier.DiagnosticRing.record("qr_scanner", "pick_decode", code)
            mapOf(
                "ok" to false,
                "cancelled" to false,
                "text" to null,
                "error" to code,
            )
        } finally {
            runCatching { tempFile?.delete() }
        }
    }

    private fun decodeQrFromLocalFile(
        file: File,
        includeCancelledField: Boolean,
    ): Map<String, Any?> {
        var bitmap: Bitmap? = null
        var scaled: Bitmap? = null
        fun resultMap(ok: Boolean, text: String?, error: String?): Map<String, Any?> = if (includeCancelledField) {
            mapOf("ok" to ok, "cancelled" to false, "text" to text, "error" to error)
        } else {
            mapOf("ok" to ok, "text" to text, "error" to error)
        }
        return try {
            val canonical = file.canonicalPath
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(canonical, bounds)
            val rawW = bounds.outWidth
            val rawH = bounds.outHeight
            if (rawW <= 0 || rawH <= 0) {
                return resultMap(false, null, ErrorClassifier.CODE_DECODE_FAILED)
            }
            val totalPixels = rawW.toLong() * rawH.toLong()
            if (totalPixels <= 0L || totalPixels > QrScannerSpec.MAX_IMAGE_DECODE_PIXELS) {
                return resultMap(false, null, "image_too_large")
            }

            val sampleSize = QrScannerSpec.computeDecodeInSampleSize(
                rawWidth = rawW,
                rawHeight = rawH,
                maxEdge = QrScannerSpec.MAX_IMAGE_DECODE_EDGE,
            )
            bitmap = BitmapFactory.decodeFile(
                canonical,
                BitmapFactory.Options().apply {
                    inSampleSize = sampleSize
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                },
            ) ?: return resultMap(false, null, ErrorClassifier.CODE_DECODE_FAILED)

            scaled = ensureMaxEdge(bitmap, QrScannerSpec.MAX_IMAGE_DECODE_EDGE)
            val decoded = decodeBitmapWithZxing(scaled)
            if (decoded != null) {
                resultMap(true, decoded, null)
            } else {
                resultMap(false, null, "qr_not_found")
            }
        } finally {
            if (scaled != null && scaled !== bitmap) {
                runCatching { scaled.recycle() }
            }
            runCatching { bitmap?.recycle() }
        }
    }

    /**
     * 显式公开图片目录白名单校验：
     * 1. 仅放行本应用 5 个显式公开图片子目录：`filesDir/user_photos/`、`filesDir/sync_blobs/original/`、
     *    `filesDir/sync_blobs/thumb/`、`cacheDir/share_cache/`、`cacheDir/export_cache/`；
     * 2. 严禁访问本应用私有根的其他任何目录（含暗室、备份、状态、密钥、缓存暂存、数据库、shared_prefs）；
     * 3. 允许外部公共相册目录（如 DCIM/Pictures/Download），严禁访问系统目录及 `Android/data/` 私有目录。
     */
    private fun isAllowedPublicImageFile(context: Context, canonicalFile: File): Boolean {
        val targetPath = canonicalFile.path.replace('\\', '/')
        val filesRoot = runCatching { context.filesDir.canonicalFile }.getOrNull()
        val cacheRoot = runCatching { context.cacheDir.canonicalFile }.getOrNull()

        val allowedAppDirs = buildList {
            if (filesRoot != null) {
                add(File(filesRoot, "user_photos"))
                add(File(filesRoot, "sync_blobs/original"))
                add(File(filesRoot, "sync_blobs/thumb"))
            }
            if (cacheRoot != null) {
                add(File(cacheRoot, "share_cache"))
                add(File(cacheRoot, "export_cache"))
            }
        }
        if (allowedAppDirs.any { dir -> isStrictlyInsideDir(canonicalFile, dir) }) {
            return true
        }

        // 严禁落入应用私有根目录或任何系统私有目录
        val privateRoots = buildList {
            filesRoot?.let { add(it) }
            filesRoot?.parentFile?.let { add(it) }
            cacheRoot?.let { add(it) }
            runCatching { context.getExternalFilesDir(null)?.canonicalFile }.getOrNull()?.let { add(it) }
            runCatching { context.externalCacheDir?.canonicalFile }.getOrNull()?.let { add(it) }
        }
        if (privateRoots.any { root -> isStrictlyInsideDir(canonicalFile, root) }) {
            return false
        }
        val lowerPath = targetPath.lowercase(Locale.US)
        if (lowerPath.startsWith("/data/") ||
            lowerPath.startsWith("/proc/") ||
            lowerPath.startsWith("/sys/") ||
            lowerPath.startsWith("/system/") ||
            lowerPath.startsWith("/etc/") ||
            lowerPath.contains("/android/data/") ||
            lowerPath.contains("/android/obb/")
        ) {
            return false
        }

        // 仅放行外部公共相册目录
        val publicGalleryDirs = buildList {
            @Suppress("DEPRECATION")
            runCatching { Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DCIM) }.getOrNull()?.let { add(it) }
            @Suppress("DEPRECATION")
            runCatching { Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES) }.getOrNull()?.let { add(it) }
            @Suppress("DEPRECATION")
            runCatching { Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS) }.getOrNull()?.let { add(it) }
            add(File("/storage/emulated/0/DCIM"))
            add(File("/storage/emulated/0/Pictures"))
            add(File("/storage/emulated/0/Download"))
            add(File("/storage/emulated/0/Downloads"))
            add(File("/sdcard/DCIM"))
            add(File("/sdcard/Pictures"))
            add(File("/sdcard/Download"))
            add(File("/sdcard/Downloads"))
        }
        return publicGalleryDirs.any { dir -> isStrictlyInsideDir(canonicalFile, dir) }
    }

    private fun isStrictlyInsideDir(canonicalTarget: File, dir: File): Boolean {
        val rootPath = runCatching { dir.canonicalPath }.getOrNull() ?: return false
        val normalizedRoot = rootPath.replace('\\', '/').trimEnd('/')
        val normalizedTarget = canonicalTarget.path.replace('\\', '/')
        return normalizedRoot.isNotEmpty() && normalizedTarget.startsWith("$normalizedRoot/")
    }

    private fun cleanupStalePickTempFiles(tmpDir: File) {
        if (!tmpDir.isDirectory) return
        val cutoff = System.currentTimeMillis() - STALE_PICK_TMP_MS
        val files = tmpDir.listFiles() ?: return
        for (file in files) {
            if (file.isFile && file.name.endsWith(".tmp") && file.lastModified() < cutoff) {
                runCatching { file.delete() }
            }
        }
    }

    private fun <T> withStorageReadAccess(block: () -> T): T {
        val gate = storageGate
        return if (gate != null) gate.withSharedAccess(block) else block()
    }

    private fun executeIoSafely(onRejected: () -> Unit, task: () -> Unit) {
        if (disposed.get() || ioExecutor.isShutdown) {
            onRejected()
            return
        }
        try {
            ioExecutor.execute {
                if (disposed.get()) {
                    onRejected()
                    return@execute
                }
                task()
            }
        } catch (_: RejectedExecutionException) {
            onRejected()
        } catch (_: Throwable) {
            onRejected()
        }
    }

    private fun ensureMaxEdge(bitmap: Bitmap, maxEdge: Int): Bitmap {
        val w = bitmap.width
        val h = bitmap.height
        val longEdge = maxOf(w, h)
        if (longEdge <= maxEdge || w <= 0 || h <= 0) return bitmap
        val ratio = maxEdge.toDouble() / longEdge.toDouble()
        val dstW = (w * ratio).roundToInt().coerceAtLeast(1)
        val dstH = (h * ratio).roundToInt().coerceAtLeast(1)
        return Bitmap.createScaledBitmap(bitmap, dstW, dstH, true)
    }

    private fun decodeBitmapWithZxing(bitmap: Bitmap): String? {
        val w = bitmap.width
        val h = bitmap.height
        if (w <= 0 || h <= 0) return null
        val pixels = IntArray(w * h)
        bitmap.getPixels(pixels, 0, w, 0, 0, w, h)
        return QrScannerSpec.decodeQrFromArgbPixels(pixels, w, h)
    }

    private fun currentDisplaySurfaceRotation(): Int {
        return try {
            val rotation = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                activity.display?.rotation
            } else {
                @Suppress("DEPRECATION")
                activity.windowManager.defaultDisplay?.rotation
            }
            rotation ?: Surface.ROTATION_0
        } catch (_: Throwable) {
            Surface.ROTATION_0
        }
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        val snapshot = synchronized(eventLock) {
            val sink = eventSink ?: return
            if (disposed.get()) return
            sink to activeEventToken
        }
        val sink = snapshot.first
        val token = snapshot.second
        mainHandler.post {
            val stillActive = synchronized(eventLock) {
                !disposed.get() && eventSink === sink && activeEventToken == token
            }
            if (stillActive) {
                runCatching { sink.success(payload) }
            }
        }
    }

    private fun safeReply(result: MethodChannel.Result, payload: Any?) {
        runCatching { result.success(payload) }
    }

    private fun postResult(result: MethodChannel.Result, payload: Any?) {
        mainHandler.post {
            if (!disposed.get()) {
                safeReply(result, payload)
            }
        }
    }
}
