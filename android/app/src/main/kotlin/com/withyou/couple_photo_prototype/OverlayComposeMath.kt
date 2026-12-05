package com.withyou.couple_photo_prototype

import java.util.Locale
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.roundToInt

/**
 * 纯 JVM 可独立单测的叠影轮廓提取与异地同框像素融合数学内核（零 Android 依赖）。
 */
internal object OverlayComposeMath {
    const val MODE_SPLIT = "split"
    const val MODE_FEATHER_BLEND = "feather_blend"
    const val DEFAULT_OUTLINE_MAX_EDGE = 640
    const val DEFAULT_FEATHER_WIDTH_RATIO = 0.18
    const val EXIF_ORIENTATION_NORMAL = 1
    private const val SOBEL_THRESHOLD = 82
    private const val SOBEL_RANGE = 250

    /**
     * 决定 EXIF 补写时的最终方向标签：
     * - 若像素已在内存中按 EXIF 旋转归正（`pixelsNormalized = true`），必须重置为 `ORIENTATION_NORMAL (1)`；
     * - 若为原图零损拷贝（`pixelsNormalized = false`），严禁覆写方向，必须保留原始 `originalOrientation`。
     */
    fun resolveFinalExifOrientation(originalOrientation: Int, pixelsNormalized: Boolean): Int {
        if (pixelsNormalized) return EXIF_ORIENTATION_NORMAL
        return if (originalOrientation in 1..8) originalOrientation else EXIF_ORIENTATION_NORMAL
    }

    /** 若 EXIF 补写实际改写了落盘文件字节，必须以落盘后的最终字节计算 SHA-256 保证 100% 一致。 */
    fun needsSha256RecomputeAfterExif(exifModified: Boolean): Boolean = exifModified

    /**
     * 严守隐私边界：严禁任何暗室密文/回收站/路径穿越文件进入轮廓提取或同框合成。
     */
    fun isAllowedSourcePath(rawPath: String?): Boolean {
        val trimmed = rawPath?.trim() ?: return false
        if (trimmed.isEmpty()) return false
        val normalized = trimmed.replace('\\', '/').lowercase(Locale.US)
        if (normalized.contains("..")) return false
        if (normalized.contains("/private_vault/") ||
            normalized.contains("/vault_media/") ||
            normalized.contains("/vault_thumbs/") ||
            normalized.contains("/vault_state") ||
            normalized.contains("/vault_header") ||
            normalized.endsWith(".wyv") ||
            normalized.endsWith(".wyvm") ||
            normalized.endsWith(".enc")
        ) {
            return false
        }
        return true
    }

    fun normalizeComposeMode(raw: String?): String =
        if (raw?.trim()?.lowercase(Locale.US) == MODE_FEATHER_BLEND) MODE_FEATHER_BLEND else MODE_SPLIT

    fun clampFeatherRatio(raw: Double?): Double =
        (raw ?: DEFAULT_FEATHER_WIDTH_RATIO).takeIf { it.isFinite() }?.coerceIn(0.04, 0.45)
            ?: DEFAULT_FEATHER_WIDTH_RATIO

    /**
     * 将 ARGB_8888 像素数组转为 0..255 灰度亮度数组（纯整数移位，零浮点开销）。
     */
    fun argbToGrayscale(argb: IntArray): IntArray {
        val gray = IntArray(argb.size)
        for (i in argb.indices) {
            val px = argb[i]
            val r = (px ushr 16) and 0xFF
            val g = (px ushr 8) and 0xFF
            val b = px and 0xFF
            gray[i] = (77 * r + 150 * g + 29 * b) ushr 8
        }
        return gray
    }

    /**
     * 3×3 Sobel 梯度算子提取透明底纯白线稿轮廓（ARGB_8888：边缘为纯白半透明，非边缘完全透明）。
     * 采用 `|gx| + |gy|` 整数近似，640px 级图像单核执行 < 10ms。
     */
    fun computeSobelWhiteOutlineArgb(gray: IntArray, width: Int, height: Int): IntArray {
        val out = IntArray(width * height)
        if (width < 3 || height < 3 || gray.size < width * height) return out
        for (y in 1 until height - 1) {
            val rowAbove = (y - 1) * width
            val rowCurr = y * width
            val rowBelow = (y + 1) * width
            for (x in 1 until width - 1) {
                val p00 = gray[rowAbove + x - 1]
                val p01 = gray[rowAbove + x]
                val p02 = gray[rowAbove + x + 1]
                val p10 = gray[rowCurr + x - 1]
                val p12 = gray[rowCurr + x + 1]
                val p20 = gray[rowBelow + x - 1]
                val p21 = gray[rowBelow + x]
                val p22 = gray[rowBelow + x + 1]

                val gx = -p00 + p02 - (p10 shl 1) + (p12 shl 1) - p20 + p22
                val gy = -p00 - (p01 shl 1) - p02 + p20 + (p21 shl 1) + p22
                val mag = abs(gx) + abs(gy)
                if (mag > SOBEL_THRESHOLD) {
                    val alpha = (((mag - SOBEL_THRESHOLD) * 255) / SOBEL_RANGE).coerceIn(0, 255)
                    if (alpha > 0) {
                        out[rowCurr + x] = (alpha shl 24) or 0x00FFFFFF
                    }
                }
            }
        }
        return out
    }

    /** 余弦 S 型平滑插值权重：`t=0 -> 0.0`, `t=0.5 -> 0.5`, `t=1 -> 1.0`。 */
    fun smoothstepCosine(t: Double): Double {
        val clamped = t.coerceIn(0.0, 1.0)
        return 0.5 * (1.0 - cos(PI * clamped))
    }

    /**
     * 在中心重叠带内逐行执行柔光羽化融合（纯整数像素运算，支持 JVM 独立验证）。
     * - `leftPixels` 与 `rightPixels` 均为同尺寸 `(tileWidth × tileHeight)` 的 ARGB_8888 数组；
     * - 输出尺寸为 `(2 * tileWidth - overlapWidth) × tileHeight`。
     */
    fun blendHorizontalFeatherArgb(
        leftPixels: IntArray,
        rightPixels: IntArray,
        tileWidth: Int,
        tileHeight: Int,
        overlapWidth: Int,
    ): Pair<Int, IntArray> {
        val safeOverlap = overlapWidth.coerceIn(2, tileWidth - 2)
        val outWidth = tileWidth * 2 - safeOverlap
        val out = IntArray(outWidth * tileHeight)
        val blendStart = tileWidth - safeOverlap

        val rightWeights = IntArray(safeOverlap) { col ->
            val t = (col + 0.5) / safeOverlap.toDouble()
            (smoothstepCosine(t) * 256.0).roundToInt().coerceIn(0, 256)
        }

        for (y in 0 until tileHeight) {
            val srcRow = y * tileWidth
            val dstRow = y * outWidth
            System.arraycopy(leftPixels, srcRow, out, dstRow, blendStart)
            for (c in 0 until safeOverlap) {
                val lPx = leftPixels[srcRow + blendStart + c]
                val rPx = rightPixels[srcRow + c]
                val rw = rightWeights[c]
                val lw = 256 - rw
                val r = (((lPx ushr 16) and 0xFF) * lw + ((rPx ushr 16) and 0xFF) * rw) ushr 8
                val g = (((lPx ushr 8) and 0xFF) * lw + ((rPx ushr 8) and 0xFF) * rw) ushr 8
                val b = ((lPx and 0xFF) * lw + (rPx and 0xFF) * rw) ushr 8
                out[dstRow + blendStart + c] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
            }
            val rightRemain = tileWidth - safeOverlap
            System.arraycopy(rightPixels, srcRow + safeOverlap, out, dstRow + tileWidth, rightRemain)
        }
        return outWidth to out
    }
}
