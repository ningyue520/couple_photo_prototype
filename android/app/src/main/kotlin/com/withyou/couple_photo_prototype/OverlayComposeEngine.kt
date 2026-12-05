package com.withyou.couple_photo_prototype

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.system.Os
import androidx.exifinterface.media.ExifInterface
import io.flutter.FlutterInjector
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import kotlin.math.roundToInt

/**
 * 「跨时空同框」Sobel 轮廓提取与「异地/旧照同框」高清双拼/中心柔光羽化合成引擎。
 */
object OverlayComposeEngine {
    private const val JPEG_EXPORT_QUALITY = 93
    private const val TILE_PORTRAIT_W = 1080
    private const val TILE_PORTRAIT_H = 1440
    private const val TILE_LANDSCAPE_W = 1280
    private const val TILE_LANDSCAPE_H = 960
    private const val LABEL_FOOTER_HEIGHT = 86
    private const val SPACE_SAFETY_MARGIN_BYTES = 24L * 1024L * 1024L

    data class ComposeOutcome(
        val ok: Boolean,
        val record: Map<String, Any>? = null,
        val filePath: String? = null,
        val errorCode: String? = null,
    ) {
        fun toMap(): Map<String, Any?> {
            val map = mutableMapOf<String, Any?>("ok" to ok)
            if (record != null) map["record"] = record
            if (filePath != null) map["filePath"] = filePath
            if (errorCode != null) map["errorCode"] = errorCode
            return map
        }
    }

    fun cameraCacheDir(context: Context): File =
        File(context.cacheDir, "camera_cache").apply { mkdirs() }

    fun sharedPostcardsDir(context: Context): File =
        File(context.cacheDir, "shared_postcards").apply { mkdirs() }

    fun userPhotosDir(context: Context): File =
        File(context.filesDir, "user_photos").apply { mkdirs() }

    /** 清理 `cacheDir/camera_cache/` 临时轮廓与拍照中间文件。 */
    fun clearCameraCache(context: Context) {
        try {
            val dir = File(context.cacheDir, "camera_cache")
            if (dir.isDirectory) {
                dir.listFiles()?.forEach { file ->
                    if (file.isFile && (file.name.startsWith("outline_") || file.name.endsWith(".part.jpg"))) {
                        file.delete()
                    }
                }
            }
        } catch (_: Exception) {
        }
    }

    /**
     * 640px 灰度图 Sobel 边缘提取透明白轮廓 PNG（输出到 `cacheDir/camera_cache/`）。
     */
    fun buildEdgeOutline(
        context: Context,
        sourcePath: String,
        maxEdge: Int = OverlayComposeMath.DEFAULT_OUTLINE_MAX_EDGE,
    ): String? {
        if (!OverlayComposeMath.isAllowedSourcePath(sourcePath)) return null
        val targetMaxEdge = maxEdge.coerceIn(128, 1024)
        var sourceBitmap: Bitmap? = null
        var outlineBitmap: Bitmap? = null
        val outFile = File(cameraCacheDir(context), "outline_${UUID.randomUUID()}.png")
        val tmpFile = File(outFile.parentFile, "${outFile.name}.tmp")
        return try {
            sourceBitmap = decodeOrientedBitmap(context, sourcePath, targetMaxEdge) ?: return null
            val w = sourceBitmap.width
            val h = sourceBitmap.height
            if (w < 3 || h < 3) return null

            val argb = IntArray(w * h)
            sourceBitmap.getPixels(argb, 0, w, 0, 0, w, h)
            val gray = OverlayComposeMath.argbToGrayscale(argb)
            val outlineArgb = OverlayComposeMath.computeSobelWhiteOutlineArgb(gray, w, h)

            outlineBitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            outlineBitmap.setPixels(outlineArgb, 0, w, 0, 0, w, h)

            FileOutputStream(tmpFile).use { out ->
                if (!outlineBitmap.compress(Bitmap.CompressFormat.PNG, 100, out)) {
                    tmpFile.delete()
                    return null
                }
                out.flush()
            }
            if (!tmpFile.renameTo(outFile)) {
                tmpFile.copyTo(outFile, overwrite = true)
                tmpFile.delete()
            }
            outFile.absolutePath
        } catch (_: Throwable) {
            tmpFile.delete()
            outFile.delete()
            null
        } finally {
            try { outlineBitmap?.recycle() } catch (_: Exception) {}
            try { sourceBitmap?.recycle() } catch (_: Exception) {}
        }
    }

    /**
     * 异地/旧照同框离线高清合成：支持左右无缝双拼（`split`）与中心柔光羽化同框（`feather_blend`）。
     * - `saveToLibrary = true`：原子落盘 `user_photos/` 并计算单趟 SHA-256 / dHash / EXIF，返回 `record`；
     * - `saveToLibrary = false`：写入 `cacheDir/shared_postcards/` 返回 `filePath` 供保存相册或分享。
     */
    fun composeRemotePair(
        context: Context,
        storageGate: StorageMaintenanceGate,
        leftPath: String,
        rightPath: String,
        mode: String = OverlayComposeMath.MODE_SPLIT,
        featherWidthRatio: Double? = null,
        leftLabel: String? = null,
        rightLabel: String? = null,
        saveToLibrary: Boolean = true,
    ): ComposeOutcome {
        if (saveToLibrary && storageGate.isExclusiveActive) {
            return ComposeOutcome(ok = false, errorCode = ErrorClassifier.CODE_RESTORE_IN_PROGRESS)
        }
        if (!OverlayComposeMath.isAllowedSourcePath(leftPath) ||
            !OverlayComposeMath.isAllowedSourcePath(rightPath)
        ) {
            return ComposeOutcome(ok = false, errorCode = ErrorClassifier.CODE_PERMISSION_DENIED)
        }

        val normalizedMode = OverlayComposeMath.normalizeComposeMode(mode)
        val featherRatio = OverlayComposeMath.clampFeatherRatio(featherWidthRatio)
        val cleanLeftLabel = leftLabel?.trim()?.take(32)?.takeIf { it.isNotEmpty() }
        val cleanRightLabel = rightLabel?.trim()?.take(32)?.takeIf { it.isNotEmpty() }
        val hasFooter = cleanLeftLabel != null || cleanRightLabel != null

        var leftDecoded: Bitmap? = null
        var rightDecoded: Bitmap? = null
        var leftTile: Bitmap? = null
        var rightTile: Bitmap? = null
        var composed: Bitmap? = null
        var finalBitmap: Bitmap? = null

        return try {
            leftDecoded = decodeOrientedBitmap(context, leftPath, 2048)
                ?: return ComposeOutcome(ok = false, errorCode = "invalid_image")
            rightDecoded = decodeOrientedBitmap(context, rightPath, 2048)
                ?: return ComposeOutcome(ok = false, errorCode = "invalid_image")

            val bothLandscape = leftDecoded.width > leftDecoded.height && rightDecoded.width > rightDecoded.height
            val tileW = if (bothLandscape) TILE_LANDSCAPE_W else TILE_PORTRAIT_W
            val tileH = if (bothLandscape) TILE_LANDSCAPE_H else TILE_PORTRAIT_H

            leftTile = centerCropToBitmap(leftDecoded, tileW, tileH)
            rightTile = centerCropToBitmap(rightDecoded, tileW, tileH)
            leftDecoded.recycle(); leftDecoded = null
            rightDecoded.recycle(); rightDecoded = null

            composed = if (normalizedMode == OverlayComposeMath.MODE_FEATHER_BLEND) {
                val overlapW = (tileW * 2.0 * featherRatio).roundToInt().coerceIn(80, tileW - 120)
                val leftPx = IntArray(tileW * tileH)
                val rightPx = IntArray(tileW * tileH)
                leftTile.getPixels(leftPx, 0, tileW, 0, 0, tileW, tileH)
                rightTile.getPixels(rightPx, 0, tileW, 0, 0, tileW, tileH)
                val (outW, blendedPx) = OverlayComposeMath.blendHorizontalFeatherArgb(
                    leftPixels = leftPx,
                    rightPixels = rightPx,
                    tileWidth = tileW,
                    tileHeight = tileH,
                    overlapWidth = overlapW,
                )
                Bitmap.createBitmap(outW, tileH, Bitmap.Config.ARGB_8888).apply {
                    setPixels(blendedPx, 0, outW, 0, 0, outW, tileH)
                }
            } else {
                val dividerPx = 2
                val outW = tileW * 2 + dividerPx
                Bitmap.createBitmap(outW, tileH, Bitmap.Config.ARGB_8888).also { bmp ->
                    val canvas = Canvas(bmp)
                    canvas.drawColor(0xFFF7F5F0.toInt())
                    canvas.drawBitmap(leftTile, 0f, 0f, null)
                    canvas.drawBitmap(rightTile, (tileW + dividerPx).toFloat(), 0f, null)
                }
            }

            leftTile.recycle(); leftTile = null
            rightTile.recycle(); rightTile = null

            finalBitmap = if (hasFooter) {
                addEditorialFooter(composed, cleanLeftLabel, cleanRightLabel)
            } else {
                composed
            }
            if (finalBitmap !== composed) {
                composed.recycle()
                composed = null
            }

            if (saveToLibrary) {
                val photosDir = userPhotosDir(context)
                val usable = photosDir.usableSpace
                if (usable > 0L && usable < SPACE_SAFETY_MARGIN_BYTES) {
                    return ComposeOutcome(ok = false, errorCode = ErrorClassifier.CODE_DISK_FULL)
                }
                val baseId = "compose_${UUID.randomUUID()}"
                val tempFile = File(photosDir, "$baseId.part")
                val destFile = File(photosDir, "$baseId.photo")
                var committed = false
                try {
                    FileOutputStream(tempFile).use { out ->
                        if (!finalBitmap.compress(Bitmap.CompressFormat.JPEG, JPEG_EXPORT_QUALITY, out)) {
                            tempFile.delete()
                            return ComposeOutcome(ok = false, errorCode = "encode_failed")
                        }
                        out.flush()
                        try { out.fd.sync() } catch (_: Exception) {}
                    }
                    stampCurrentExif(tempFile, resetOrientation = true)
                    storageGate.withSharedAccess {
                        Os.rename(tempFile.absolutePath, destFile.absolutePath)
                    }
                    committed = true
                    val record = buildPhotoRecordForFile(context, destFile)
                        ?: run {
                            destFile.delete()
                            return ComposeOutcome(ok = false, errorCode = "invalid_image")
                        }
                    ComposeOutcome(ok = true, record = record, filePath = destFile.absolutePath)
                } finally {
                    if (!committed) tempFile.delete()
                }
            } else {
                val exportDir = sharedPostcardsDir(context)
                val usable = exportDir.usableSpace
                if (usable > 0L && usable < SPACE_SAFETY_MARGIN_BYTES) {
                    return ComposeOutcome(ok = false, errorCode = ErrorClassifier.CODE_DISK_FULL)
                }
                val destFile = File(exportDir, "withyou_pair_${UUID.randomUUID()}.jpg")
                val tmpFile = File(exportDir, "${destFile.name}.tmp")
                try {
                    FileOutputStream(tmpFile).use { out ->
                        if (!finalBitmap.compress(Bitmap.CompressFormat.JPEG, JPEG_EXPORT_QUALITY, out)) {
                            tmpFile.delete()
                            return ComposeOutcome(ok = false, errorCode = "encode_failed")
                        }
                        out.flush()
                    }
                    if (!tmpFile.renameTo(destFile)) {
                        tmpFile.copyTo(destFile, overwrite = true)
                        tmpFile.delete()
                    }
                    ComposeOutcome(ok = true, filePath = destFile.absolutePath)
                } finally {
                    if (tmpFile.exists()) tmpFile.delete()
                }
            }
        } catch (error: Throwable) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("overlay_compose", "compose_pair", code)
            ComposeOutcome(ok = false, errorCode = code)
        } finally {
            try { finalBitmap?.recycle() } catch (_: Exception) {}
            try { composed?.recycle() } catch (_: Exception) {}
            try { leftTile?.recycle() } catch (_: Exception) {}
            try { rightTile?.recycle() } catch (_: Exception) {}
            try { leftDecoded?.recycle() } catch (_: Exception) {}
            try { rightDecoded?.recycle() } catch (_: Exception) {}
        }
    }

    /**
     * 为落盘到 `user_photos/` 的拍摄/合成新图构建标准 `ImportedPhotoRecord` 映射，
     * 与 `MediaImportController.recordForFile` 契约 100% 一致。
     */
    fun buildPhotoRecordForFile(
        context: Context,
        file: File,
        precomputedSha256: String? = null,
    ): Map<String, Any>? {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, options)
        if (options.outWidth <= 0 || options.outHeight <= 0) return null

        var width = options.outWidth
        var height = options.outHeight
        val exif = try {
            ExifInterface(file.absolutePath)
        } catch (_: Exception) {
            null
        }
        if (exif != null) {
            val orientation = exif.getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
            if (orientation in listOf(
                    ExifInterface.ORIENTATION_ROTATE_90,
                    ExifInterface.ORIENTATION_ROTATE_270,
                    ExifInterface.ORIENTATION_TRANSPOSE,
                    ExifInterface.ORIENTATION_TRANSVERSE,
                )
            ) {
                val prev = width
                width = height
                height = prev
            }
        }

        val nowMs = file.lastModified().takeIf { it > 0L } ?: System.currentTimeMillis()
        val nowDate = Date(nowMs)
        val dateLabel = SimpleDateFormat("yyyy.MM.dd", Locale.US).format(nowDate)
        val timeLabel = SimpleDateFormat("HH:mm", Locale.US).format(nowDate)

        val sha256 = precomputedSha256 ?: try {
            MediaFingerprintMath.computeSha256(file)
        } catch (_: Exception) {
            ""
        }
        val thumbResult = try {
            MediaFingerprintAndThumbEngine.getOrBuildThumbnail(
                context = context,
                sourceFile = file,
                knownSha256 = sha256.takeIf { it.isNotEmpty() },
            )
        } catch (_: Exception) {
            null
        }
        val resolvedSha256 = sha256.ifEmpty { thumbResult?.sha256.orEmpty() }
        val fileSizeBytes = file.length().coerceAtLeast(0L)

        val record = mutableMapOf<String, Any>(
            "path" to file.absolutePath,
            "width" to width,
            "height" to height,
            "aspectHint" to if (width >= height) "landscape" else "portrait",
            "dateLabel" to dateLabel,
            "timeLabel" to timeLabel,
            "createdAtMs" to nowMs,
            "takenAtMs" to nowMs,
            "takenTimeSource" to "exif",
            "mediaType" to MotionPhotoParser.MEDIA_TYPE_STILL,
            "fileSizeBytes" to fileSizeBytes,
        )
        if (resolvedSha256.isNotEmpty()) {
            record["sha256"] = resolvedSha256
        }
        val dHash = thumbResult?.dHash
        if (!dHash.isNullOrEmpty()) {
            record["dHash"] = dHash
        }
        buildExifSummary(exif)?.let { record["exifSummary"] = it }
        return record
    }

    /**
     * 补全缺失的拍摄时间戳；仅当 [resetOrientation] 为 `true`（像素已转正）时重置 `TAG_ORIENTATION = NORMAL`。
     * 返回 `true` 表示文件 EXIF 已被实际写回修改（调用方据此确保 SHA-256 基于最终落盘字节计算）。
     */
    fun stampCurrentExif(jpegFile: File, resetOrientation: Boolean = false): Boolean {
        return try {
            val now = SimpleDateFormat("yyyy:MM:dd HH:mm:ss", Locale.US).format(Date())
            val exif = ExifInterface(jpegFile.absolutePath)
            var modified = false
            if (exif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL).isNullOrBlank()) {
                exif.setAttribute(ExifInterface.TAG_DATETIME_ORIGINAL, now)
                modified = true
            }
            if (exif.getAttribute(ExifInterface.TAG_DATETIME).isNullOrBlank()) {
                exif.setAttribute(ExifInterface.TAG_DATETIME, now)
                modified = true
            }
            val currentOrientation = exif.getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
            val resolvedOrientation = OverlayComposeMath.resolveFinalExifOrientation(
                originalOrientation = currentOrientation,
                pixelsNormalized = resetOrientation,
            )
            if (resetOrientation && currentOrientation != resolvedOrientation) {
                exif.setAttribute(ExifInterface.TAG_ORIENTATION, resolvedOrientation.toString())
                modified = true
            }
            if (modified) {
                exif.saveAttributes()
            }
            modified
        } catch (_: Exception) {
            false
        }
    }

    private fun addEditorialFooter(source: Bitmap, leftLabel: String?, rightLabel: String?): Bitmap {
        val out = Bitmap.createBitmap(source.width, source.height + LABEL_FOOTER_HEIGHT, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        canvas.drawColor(0xFFF7F5F0.toInt())
        canvas.drawBitmap(source, 0f, 0f, null)

        val rulePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0x1A2F2A26
            strokeWidth = 1.2f
        }
        val footerTop = source.height.toFloat()
        canvas.drawLine(0f, footerTop, source.width.toFloat(), footerTop, rulePaint)

        val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFF2F2A26.toInt()
            textSize = 28f
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.NORMAL)
            letterSpacing = 0.04f
        }
        val brandPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xFF6B635D.toInt()
            textSize = 22f
            textAlign = Paint.Align.CENTER
            letterSpacing = 0.12f
        }
        val baseline = footerTop + LABEL_FOOTER_HEIGHT * 0.62f
        val pad = 42f
        leftLabel?.let {
            textPaint.textAlign = Paint.Align.LEFT
            canvas.drawText(it, pad, baseline, textPaint)
        }
        rightLabel?.let {
            textPaint.textAlign = Paint.Align.RIGHT
            canvas.drawText(it, source.width - pad, baseline, textPaint)
        }
        canvas.drawText("WITH YOU", source.width / 2f, baseline - 2f, brandPaint)
        return out
    }

    private fun centerCropToBitmap(source: Bitmap, targetW: Int, targetH: Int): Bitmap {
        val out = Bitmap.createBitmap(targetW, targetH, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        val scale = maxOf(targetW.toFloat() / source.width.toFloat(), targetH.toFloat() / source.height.toFloat())
        val drawW = source.width * scale
        val drawH = source.height * scale
        val left = (targetW - drawW) / 2f
        val top = (targetH - drawH) / 2f
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        canvas.drawBitmap(source, Rect(0, 0, source.width, source.height), RectF(left, top, left + drawW, top + drawH), paint)
        return out
    }

    private fun decodeOrientedBitmap(context: Context, rawPath: String, maxLongEdge: Int): Bitmap? {
        val trimmed = rawPath.trim()
        val isFlutterAsset = trimmed.startsWith("assets/")
        fun openSource(): InputStream? = if (isFlutterAsset) {
            try {
                val key = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(trimmed)
                context.assets.open(key)
            } catch (_: Exception) {
                null
            }
        } else {
            val file = File(trimmed)
            if (file.isFile && file.canRead()) FileInputStream(file) else null
        }

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        openSource()?.use { BitmapFactory.decodeStream(it, null, bounds) } ?: return null
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

        var inSampleSize = 1
        val rawLong = maxOf(bounds.outWidth, bounds.outHeight)
        while (rawLong / (inSampleSize * 2) >= maxLongEdge) {
            inSampleSize *= 2
        }
        val decodeOpts = BitmapFactory.Options().apply {
            this.inSampleSize = inSampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = openSource()?.use { BitmapFactory.decodeStream(it, null, decodeOpts) } ?: return null

        val orientation = try {
            openSource()?.use { stream ->
                ExifInterface(stream).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
            } ?: ExifInterface.ORIENTATION_NORMAL
        } catch (_: Exception) {
            ExifInterface.ORIENTATION_NORMAL
        }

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
        val curLong = maxOf(decoded.width, decoded.height)
        if (curLong > maxLongEdge) {
            val scale = maxLongEdge.toFloat() / curLong.toFloat()
            matrix.postScale(scale, scale)
        }
        if (matrix.isIdentity) return decoded
        return try {
            val transformed = Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
            if (transformed !== decoded) decoded.recycle()
            transformed
        } catch (_: Throwable) {
            decoded
        }
    }

    private fun buildExifSummary(exif: ExifInterface?): String? {
        if (exif == null) return null
        val model = exif.getAttribute(ExifInterface.TAG_MODEL)?.trim()?.takeIf { it.isNotEmpty() }?.take(24)
        val focal35 = exif.getAttributeInt(ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM, -1)
        val focalLabel = if (focal35 > 0) "${focal35}mm" else null
        return when {
            model != null && focalLabel != null -> "$model · $focalLabel"
            focalLabel != null -> focalLabel
            model != null -> model
            else -> null
        }
    }
}
