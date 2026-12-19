package com.withyou.couple_photo_prototype

import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.Typeface
import androidx.exifinterface.media.ExifInterface
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Calendar

/**
 * 阳光桌面极净纯色杂志小组件渲染引擎。
 *
 * - 严格对齐 6 套纯色主题（warm_paper / sea_salt / tea_herb / evening_cinema / porcelain / graphite_slate）
 * - 支持昼夜随光动态解析（manual / system / schedule + 覆盖优先）
 * - 0 纹理 + 0.6px 细线框 + 底卡内侧顶缘极微受光细线，支持防偷窥纯文字模式
 * - 公开活跃照片下采样 `<= 720px` 缓存至 `filesDir/widget_thumbs/`，并随快照同步清理失效缓存
 * - 输出严格 `Bitmap.Config.RGB_565` 位图，单张载荷 `< 512KB` 严守 Binder 红线
 */
object WithYouWidgetRenderer {
    private const val CARD_BORDER_STROKE_PX = 0.6f
    private const val TOP_SPECULAR_STROKE_PX = 0.8f
    private const val THUMB_JPEG_QUALITY = 85

    data class RenderedWidget(
        val bitmap: Bitmap,
        val tab: String,
        val albumId: String?,
        val photoId: String?,
    )

    fun widgetThumbsDir(context: Context): File =
        File(context.filesDir, WidgetSnapshotSupport.WIDGET_THUMBS_DIR_NAME).apply { mkdirs() }

    /**
     * 清除 `filesDir/widget_thumbs/` 下所有缓存缩略图（如整库恢复或切换防偷窥纯文字模式时调用）。
     */
    fun clearWidgetThumbs(context: Context) {
        try {
            val dir = File(context.filesDir, WidgetSnapshotSupport.WIDGET_THUMBS_DIR_NAME)
            if (dir.isDirectory) {
                dir.listFiles()?.forEach { it.delete() }
            }
        } catch (_: Exception) {
        }
    }

    /**
     * 精准驱逐与指定源文件路径对应的桌面小组件缩略图缓存（删图/移入暗室时经反射或直接调用）。
     */
    fun evictThumbForSourcePath(context: Context, sourcePath: String) {
        val trimmed = sourcePath.trim()
        if (trimmed.isEmpty()) return
        try {
            val dir = File(context.filesDir, WidgetSnapshotSupport.WIDGET_THUMBS_DIR_NAME)
            if (!dir.isDirectory) return
            val targetCanonical = runCatching { File(trimmed).canonicalPath }.getOrNull()
            val snapshot = readSnapshotFromDisk(context)
            val snapshots = listOf(snapshot) + snapshot.overrides.values.map { it.snapshot }
            val keepNames = HashSet<String>()
            var matchedAny = false
            for (snap in snapshots) {
                if (snap.privacyTextOnly) continue
                for (entry in snap.photos) {
                    val entryPath = entry.path.trim()
                    if (!WidgetSnapshotSupport.isPublicSafePhotoPath(entryPath)) continue
                    val entryCanonical = runCatching { File(entryPath).canonicalPath }.getOrNull()
                    val isTarget = entryPath == trimmed ||
                        (targetCanonical != null && entryCanonical != null && entryCanonical == targetCanonical)
                    if (isTarget) {
                        matchedAny = true
                        File(dir, thumbFileNameFor(entry.id, entry.path)).delete()
                    } else {
                        keepNames.add(thumbFileNameFor(entry.id, entry.path))
                    }
                }
            }
            dir.listFiles()?.forEach { file ->
                if (file.isFile && (file.name !in keepNames || (!matchedAny && keepNames.isEmpty()))) {
                    file.delete()
                }
            }
        } catch (_: Exception) {
        }
    }

    /** Remove revoked thumbnails before rendering; live thumbnails are decoded on demand. */
    fun syncThumbCacheForSnapshot(context: Context, snapshot: WidgetSnapshotSupport.WidgetSnapshotData) {
        val dir = widgetThumbsDir(context)
        val snapshots = listOf(snapshot) + snapshot.overrides.values.map { it.snapshot }
        val photos = snapshots.flatMap { if (it.privacyTextOnly) emptyList() else it.photos }
        if (photos.isEmpty()) {
            clearWidgetThumbs(context)
            return
        }
        val expectedNames = HashSet<String>(photos.size)
        for (entry in photos) {
            if (!WidgetSnapshotSupport.isPublicSafePhotoPath(entry.path)) continue
            expectedNames.add(thumbFileNameFor(entry.id, entry.path))
        }
        dir.listFiles()?.forEach { file ->
            if (file.isFile && file.name !in expectedNames) {
                file.delete()
            }
        }
    }

    fun readSnapshotFromDisk(context: Context): WidgetSnapshotSupport.WidgetSnapshotData {
        val file = File(context.filesDir, WidgetSnapshotSupport.SNAPSHOT_FILE_NAME)
        val rawJson = try {
            if (file.isFile && file.length() > 0L) {
                JSONObject(file.readText(StandardCharsets.UTF_8))
            } else {
                JSONObject()
            }
        } catch (_: Exception) {
            JSONObject()
        }
        val sanitized = WidgetSnapshotSupport.sanitizeSnapshotJson(rawJson)
        return WidgetSnapshotSupport.parseSnapshot(sanitized)
    }

    fun render(
        context: Context,
        sizeSpec: WidgetSnapshotSupport.WidgetSizeSpec,
        widgetId: Int,
        snapshot: WidgetSnapshotSupport.WidgetSnapshotData = readSnapshotFromDisk(context),
    ): RenderedWidget {
        val isSystemDark =
            (context.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
                Configuration.UI_MODE_NIGHT_YES
        val cal = Calendar.getInstance()
        val currentMinutesOfDay = cal.get(Calendar.HOUR_OF_DAY) * 60 + cal.get(Calendar.MINUTE)
        val effectiveThemeId = WidgetSnapshotSupport.resolveEffectiveThemeId(
            snapshot = snapshot,
            isSystemDark = isSystemDark,
            currentMinutesOfDay = currentMinutesOfDay,
        )
        val palette = WidgetSnapshotSupport.paletteFor(effectiveThemeId)
        val selectedPhoto = selectCurrentPhoto(snapshot, widgetId)
        val photoBitmap = if (!snapshot.privacyTextOnly && selectedPhoto != null) {
            loadWidgetPhotoBitmap(context, selectedPhoto)
        } else {
            null
        }

        val width = sizeSpec.bitmapWidth
        val height = sizeSpec.bitmapHeight
        require(sizeSpec.rgb565Bytes < WidgetSnapshotSupport.MAX_BINDER_BITMAP_BYTES) {
            "Widget bitmap budget exceeded: ${sizeSpec.rgb565Bytes}"
        }

        val working = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val output = Bitmap.createBitmap(width, height, Bitmap.Config.RGB_565)
        try {
            val canvas = Canvas(working)
            canvas.drawColor(palette.canvasBase)

            val outerMargin = when (sizeSpec) {
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_2X2 -> 10f
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X2 -> 10f
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X4 -> 12f
            }
            val cardRadius = when (sizeSpec) {
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_2X2 -> 26f
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X2 -> 26f
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X4 -> 28f
            }
            val cardRect = RectF(
                outerMargin,
                outerMargin,
                width - outerMargin,
                height - outerMargin,
            )

            // 极净纯色底卡（0 纹理）
            val cardPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.FILL
                color = palette.cardSurface
            }
            canvas.drawRoundRect(cardRect, cardRadius, cardRadius, cardPaint)

            // 0.6px 极克制发丝描边
            val borderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                style = Paint.Style.STROKE
                strokeWidth = CARD_BORDER_STROKE_PX
                color = palette.cardBorder
            }
            canvas.drawRoundRect(cardRect, cardRadius, cardRadius, borderPaint)

            when (sizeSpec) {
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_2X2 ->
                    draw2x2(canvas, cardRect, palette, snapshot, selectedPhoto, photoBitmap)
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X2 ->
                    draw4x2(canvas, cardRect, palette, snapshot, selectedPhoto, photoBitmap)
                WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X4 ->
                    draw4x4(canvas, cardRect, palette, snapshot, selectedPhoto, photoBitmap)
            }

            // 纯色底卡内侧顶缘极微受光细线（浅色纯白 70% 柔光 / 深色纯白 10% 哑光微光，左右渐隐）
            drawTopSpecularRim(canvas, cardRect, cardRadius, palette)

            // 再次补描最外层 0.6px 细线，确保边缘利落
            canvas.drawRoundRect(cardRect, cardRadius, cardRadius, borderPaint)

            // 转拷至严格 RGB_565 位图以严守 Binder <512KB 红线
            val outCanvas = Canvas(output)
            outCanvas.drawColor(palette.canvasBase)
            outCanvas.drawBitmap(working, 0f, 0f, null)
        } finally {
            try {
                photoBitmap?.recycle()
            } catch (_: Exception) {
            }
            try {
                working.recycle()
            } catch (_: Exception) {
            }
        }

        val hasPhotoTarget = !snapshot.privacyTextOnly && selectedPhoto != null && selectedPhoto.albumId.isNotEmpty()
        return RenderedWidget(
            bitmap = output,
            tab = when {
                hasPhotoTarget && selectedPhoto.widgetDelivery -> "photo_back"
                hasPhotoTarget -> "albums"
                else -> "moments"
            },
            albumId = if (hasPhotoTarget) selectedPhoto.albumId else null,
            photoId = if (hasPhotoTarget) selectedPhoto.id else null,
        )
    }

    private fun drawTopSpecularRim(
        canvas: Canvas,
        cardRect: RectF,
        cardRadius: Float,
        palette: WidgetSnapshotSupport.WidgetThemePalette,
    ) {
        val inset = CARD_BORDER_STROKE_PX + TOP_SPECULAR_STROKE_PX * 0.5f
        val innerRect = RectF(
            cardRect.left + inset,
            cardRect.top + inset,
            cardRect.right - inset,
            cardRect.bottom - inset,
        )
        if (innerRect.width() <= 2f || innerRect.height() <= 2f) return
        val innerRadius = (cardRadius - inset).coerceAtLeast(1f)
        val peakColor = if (palette.isDark) 0x1AFFFFFF else 0xB3FFFFFF.toInt()
        val transparentWhite = 0x00FFFFFF
        val specularPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = TOP_SPECULAR_STROKE_PX
            strokeCap = Paint.Cap.ROUND
            shader = LinearGradient(
                innerRect.left,
                innerRect.top,
                innerRect.right,
                innerRect.top,
                intArrayOf(transparentWhite, peakColor, peakColor, transparentWhite),
                floatArrayOf(0.06f, 0.24f, 0.76f, 0.94f),
                Shader.TileMode.CLAMP,
            )
        }
        val saveCount = canvas.save()
        canvas.clipRect(
            cardRect.left,
            cardRect.top,
            cardRect.right,
            cardRect.top + (cardRadius * 0.55f).coerceAtLeast(4f),
        )
        canvas.drawRoundRect(innerRect, innerRadius, innerRadius, specularPaint)
        canvas.restoreToCount(saveCount)
    }

    private fun draw2x2(
        canvas: Canvas,
        card: RectF,
        palette: WidgetSnapshotSupport.WidgetThemePalette,
        snapshot: WidgetSnapshotSupport.WidgetSnapshotData,
        photoEntry: WidgetSnapshotSupport.WidgetPhotoEntry?,
        photoBitmap: Bitmap?,
    ) {
        val pad = 16f
        if (photoBitmap != null && !snapshot.privacyTextOnly) {
            val photoRect = RectF(card.left + pad, card.top + pad, card.right - pad, card.bottom - 76f)
            drawRoundedPhoto(
                canvas = canvas,
                rect = photoRect,
                radius = 18f,
                bitmap = photoBitmap,
                palette = palette,
                focusX = photoEntry?.focusX,
                focusY = photoEntry?.focusY,
            )

            val primaryText = buildPrimaryBadgeText(snapshot)
            val secondaryText = photoEntry?.takeIf { it.widgetDelivery }?.caption?.takeIf { it.isNotEmpty() }
                ?: photoEntry?.dateLabel?.takeIf { it.isNotEmpty() }
                ?: buildAnniversarySubtitle(snapshot)
                ?: snapshot.coupleLabel

            val titlePaint = makeTextPaint(palette.textPrimary, 21f, bold = true)
            val subPaint = makeTextPaint(palette.textSecondary, 15f, bold = false)
            canvas.drawText(ellipsize(primaryText, titlePaint, card.width() - pad * 2), card.left + pad, card.bottom - 40f, titlePaint)
            canvas.drawText(ellipsize(secondaryText, subPaint, card.width() - pad * 2), card.left + pad, card.bottom - 18f, subPaint)
        } else {
            drawPureTextCard(canvas, card, palette, snapshot, isWide = false)
        }
    }

    private fun draw4x2(
        canvas: Canvas,
        card: RectF,
        palette: WidgetSnapshotSupport.WidgetThemePalette,
        snapshot: WidgetSnapshotSupport.WidgetSnapshotData,
        photoEntry: WidgetSnapshotSupport.WidgetPhotoEntry?,
        photoBitmap: Bitmap?,
    ) {
        val pad = 16f
        if (photoBitmap != null && !snapshot.privacyTextOnly) {
            val photoWidth = (card.width() - pad * 3) * 0.44f
            val photoRect = RectF(card.left + pad, card.top + pad, card.left + pad + photoWidth, card.bottom - pad)
            drawRoundedPhoto(
                canvas = canvas,
                rect = photoRect,
                radius = 18f,
                bitmap = photoBitmap,
                palette = palette,
                focusX = photoEntry?.focusX,
                focusY = photoEntry?.focusY,
            )

            val textLeft = photoRect.right + 18f
            val textWidth = (card.right - pad) - textLeft

            val eyebrowPaint = makeTextPaint(palette.accent, 15f, bold = true)
            val bigNumberPaint = makeTextPaint(palette.textPrimary, 34f, bold = true, monospaceDigits = true)
            val subPaint = makeTextPaint(palette.textSecondary, 16f, bold = false)
            val footPaint = makeTextPaint(palette.textSecondary, 14f, bold = false)

            canvas.drawText(ellipsize(snapshot.coupleLabel, eyebrowPaint, textWidth), textLeft, card.top + 42f, eyebrowPaint)

            val heroText = buildPrimaryBadgeText(snapshot)
            canvas.drawText(ellipsize(heroText, bigNumberPaint, textWidth), textLeft, card.top + 102f, bigNumberPaint)

            val annivLine = photoEntry?.takeIf { it.widgetDelivery }?.caption?.takeIf { it.isNotEmpty() }
                ?: buildAnniversarySubtitle(snapshot) ?: photoEntry?.caption?.takeIf { it.isNotEmpty() } ?: "留住温柔的每一帧"
            canvas.drawText(ellipsize(annivLine, subPaint, textWidth), textLeft, card.top + 144f, subPaint)

            val dateText = photoEntry?.dateLabel?.takeIf { it.isNotEmpty() } ?: snapshot.nearestAnniversaryDate ?: ""
            if (dateText.isNotEmpty()) {
                canvas.drawText(ellipsize(dateText, footPaint, textWidth), textLeft, card.bottom - 22f, footPaint)
            }
        } else {
            drawPureTextCard(canvas, card, palette, snapshot, isWide = true)
        }
    }

    private fun draw4x4(
        canvas: Canvas,
        card: RectF,
        palette: WidgetSnapshotSupport.WidgetThemePalette,
        snapshot: WidgetSnapshotSupport.WidgetSnapshotData,
        photoEntry: WidgetSnapshotSupport.WidgetPhotoEntry?,
        photoBitmap: Bitmap?,
    ) {
        val pad = 18f
        if (photoBitmap != null && !snapshot.privacyTextOnly) {
            val headerPaint = makeTextPaint(palette.textPrimary, 20f, bold = true)
            val accentPaint = makeTextPaint(palette.accent, 17f, bold = true, monospaceDigits = true)
            val headerLeft = card.left + pad
            val headerY = card.top + 40f

            val daysBadge = if (snapshot.showTogetherDays && snapshot.togetherDays != null) {
                "第 ${snapshot.togetherDays} 天"
            } else {
                buildAnniversaryBadgeShort(snapshot) ?: ""
            }
            val rightWidth = if (daysBadge.isNotEmpty()) accentPaint.measureText(daysBadge) + 12f else 0f
            canvas.drawText(
                ellipsize(snapshot.coupleLabel, headerPaint, card.width() - pad * 2 - rightWidth),
                headerLeft,
                headerY,
                headerPaint,
            )
            if (daysBadge.isNotEmpty()) {
                val badgeX = card.right - pad - accentPaint.measureText(daysBadge)
                canvas.drawText(daysBadge, badgeX, headerY, accentPaint)
            }

            // 顶部极细分隔线
            val rulePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = palette.cardBorder
                strokeWidth = CARD_BORDER_STROKE_PX
            }
            canvas.drawLine(card.left + pad, card.top + 54f, card.right - pad, card.top + 54f, rulePaint)

            val photoRect = RectF(card.left + pad, card.top + 66f, card.right - pad, card.bottom - 76f)
            drawRoundedPhoto(
                canvas = canvas,
                rect = photoRect,
                radius = 18f,
                bitmap = photoBitmap,
                palette = palette,
                focusX = photoEntry?.focusX,
                focusY = photoEntry?.focusY,
            )

            val caption = photoEntry?.caption?.takeIf { it.isNotEmpty() }
                ?: buildAnniversarySubtitle(snapshot)
                ?: "把时光装订成册"
            val dateLine = photoEntry?.dateLabel?.takeIf { it.isNotEmpty() }
                ?: snapshot.nearestAnniversaryDate
                ?: ""

            val captionPaint = makeTextPaint(palette.textPrimary, 19f, bold = false)
            val datePaint = makeTextPaint(palette.textSecondary, 15f, bold = false, monospaceDigits = true)
            canvas.drawText(
                ellipsize(caption, captionPaint, card.width() - pad * 2),
                card.left + pad,
                card.bottom - 42f,
                captionPaint,
            )
            if (dateLine.isNotEmpty()) {
                canvas.drawText(
                    ellipsize(dateLine, datePaint, card.width() - pad * 2),
                    card.left + pad,
                    card.bottom - 18f,
                    datePaint,
                )
            }
        } else {
            drawPureTextCard(canvas, card, palette, snapshot, isWide = false)
        }
    }

    private fun drawPureTextCard(
        canvas: Canvas,
        card: RectF,
        palette: WidgetSnapshotSupport.WidgetThemePalette,
        snapshot: WidgetSnapshotSupport.WidgetSnapshotData,
        isWide: Boolean,
    ) {
        val pad = 22f
        val contentWidth = card.width() - pad * 2

        // 极净色块胶囊标签
        val chipPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = palette.surfaceSecondary
        }
        val eyebrowText = snapshot.coupleLabel
        val eyebrowPaint = makeTextPaint(palette.accent, 16f, bold = true)
        val chipText = ellipsize(eyebrowText, eyebrowPaint, contentWidth - 24f)
        val chipWidth = eyebrowPaint.measureText(chipText) + 24f
        val chipRect = RectF(card.left + pad, card.top + pad, card.left + pad + chipWidth, card.top + pad + 32f)
        canvas.drawRoundRect(chipRect, 16f, 16f, chipPaint)
        canvas.drawText(chipText, chipRect.left + 12f, chipRect.top + 22f, eyebrowPaint)

        val heroPaint = makeTextPaint(
            palette.textPrimary,
            if (isWide) 42f else 46f,
            bold = true,
            monospaceDigits = true,
        )
        val labelPaint = makeTextPaint(palette.textSecondary, 18f, bold = false)
        val footPaint = makeTextPaint(palette.textSecondary, 15f, bold = false)

        val heroText = when {
            snapshot.showTogetherDays && snapshot.togetherDays != null -> "${snapshot.togetherDays} 天"
            snapshot.nearestAnniversaryDaysUntil != null -> {
                if (snapshot.nearestAnniversaryDaysUntil == 0) "就是今天" else "${snapshot.nearestAnniversaryDaysUntil} 天"
            }
            else -> "与你同框"
        }
        val subText = when {
            snapshot.showTogetherDays && snapshot.togetherDays != null ->
                buildAnniversarySubtitle(snapshot) ?: (snapshot.primaryAnniversaryTitle ?: "相伴时光")
            else ->
                snapshot.nearestAnniversaryTitle ?: "私人时光手账"
        }

        val centerY = card.centerY() + 14f
        canvas.drawText(ellipsize(heroText, heroPaint, contentWidth), card.left + pad, centerY, heroPaint)
        canvas.drawText(ellipsize(subText, labelPaint, contentWidth), card.left + pad, centerY + 34f, labelPaint)

        val footText = snapshot.nearestAnniversaryDate?.takeIf { it.isNotEmpty() } ?: "纯文字守护模式"
        canvas.drawText(ellipsize(footText, footPaint, contentWidth), card.left + pad, card.bottom - pad, footPaint)
    }

    private fun drawRoundedPhoto(
        canvas: Canvas,
        rect: RectF,
        radius: Float,
        bitmap: Bitmap,
        palette: WidgetSnapshotSupport.WidgetThemePalette,
        focusX: Float? = null,
        focusY: Float? = null,
    ) {
        val placeholderPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = palette.surfaceSecondary
        }
        canvas.drawRoundRect(rect, radius, radius, placeholderPaint)

        val saveCount = canvas.save()
        val clipPath = Path().apply { addRoundRect(rect, radius, radius, Path.Direction.CW) }
        canvas.clipPath(clipPath)

        // 按 AI 人脸构图焦点 (focusX, focusY) 智能裁切铺满圆角画框，无焦点时等价 Center-Crop
        val crop = WidgetSnapshotSupport.computeFocalCropRect(
            srcWidth = bitmap.width.toFloat(),
            srcHeight = bitmap.height.toFloat(),
            dstLeft = rect.left,
            dstTop = rect.top,
            dstRight = rect.right,
            dstBottom = rect.bottom,
            focusX = focusX,
            focusY = focusY,
        )
        val dst = RectF(crop[0], crop[1], crop[2], crop[3])
        val imgPaint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        canvas.drawBitmap(bitmap, Rect(0, 0, bitmap.width, bitmap.height), dst, imgPaint)
        canvas.restoreToCount(saveCount)

        // 照片内框 0.6px 细线
        val framePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = CARD_BORDER_STROKE_PX
            color = palette.cardBorder
        }
        canvas.drawRoundRect(rect, radius, radius, framePaint)
    }

    private fun makeTextPaint(
        color: Int,
        textSize: Float,
        bold: Boolean,
        monospaceDigits: Boolean = false,
    ): Paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = color
        this.textSize = textSize
        typeface = Typeface.create(
            if (monospaceDigits) Typeface.SANS_SERIF else Typeface.DEFAULT,
            if (bold) Typeface.BOLD else Typeface.NORMAL,
        )
        fontFeatureSettings = if (monospaceDigits) "tnum" else null
    }

    private fun ellipsize(text: String, paint: Paint, maxWidth: Float): String {
        if (text.isEmpty() || maxWidth <= 8f) return ""
        if (paint.measureText(text) <= maxWidth) return text
        val ellipsis = "…"
        val ellipsisW = paint.measureText(ellipsis)
        var end = text.length
        while (end > 1 && paint.measureText(text, 0, end) + ellipsisW > maxWidth) {
            end--
        }
        return text.substring(0, end) + ellipsis
    }

    private fun buildPrimaryBadgeText(snapshot: WidgetSnapshotSupport.WidgetSnapshotData): String {
        if (snapshot.showTogetherDays && snapshot.togetherDays != null) {
            return "在一起 ${snapshot.togetherDays} 天"
        }
        val title = snapshot.nearestAnniversaryTitle
        val days = snapshot.nearestAnniversaryDaysUntil
        if (!title.isNullOrEmpty() && days != null) {
            return if (days == 0) "$title · 今天" else "$title · ${days}天"
        }
        return snapshot.coupleLabel
    }

    private fun buildAnniversarySubtitle(snapshot: WidgetSnapshotSupport.WidgetSnapshotData): String? {
        val title = snapshot.nearestAnniversaryTitle ?: return null
        val days = snapshot.nearestAnniversaryDaysUntil ?: return title
        return when {
            days == 0 -> "$title · 就是今天"
            days > 0 -> "距${title}还有 $days 天"
            else -> "$title · 已过 ${-days} 天"
        }
    }

    private fun buildAnniversaryBadgeShort(snapshot: WidgetSnapshotSupport.WidgetSnapshotData): String? {
        val days = snapshot.nearestAnniversaryDaysUntil ?: return null
        return if (days == 0) "纪念日" else "${days}天后"
    }

    private fun selectCurrentPhoto(
        snapshot: WidgetSnapshotSupport.WidgetSnapshotData,
        widgetId: Int,
    ): WidgetSnapshotSupport.WidgetPhotoEntry? {
        if (snapshot.privacyTextOnly || snapshot.photos.isEmpty()) return null
        snapshot.photos.firstOrNull { it.widgetDelivery }?.let { return it }
        val intervalMs = snapshot.refreshHours.coerceIn(1, 24) * 3_600_000L
        val slot = (System.currentTimeMillis() / intervalMs).toInt()
        val index = Math.floorMod(slot + widgetId, snapshot.photos.size)
        return snapshot.photos[index]
    }

    private fun loadWidgetPhotoBitmap(
        context: Context,
        entry: WidgetSnapshotSupport.WidgetPhotoEntry,
    ): Bitmap? {
        if (!WidgetSnapshotSupport.isPublicSafePhotoPath(entry.path)) return null
        val thumbFile = File(widgetThumbsDir(context), thumbFileNameFor(entry.id, entry.path))
        if (!thumbFile.isFile || thumbFile.length() <= 0L) {
            val source = File(entry.path)
            if (!source.isFile || !source.canRead()) return null
            buildDownsampledThumb(source, thumbFile)
        }
        if (!thumbFile.isFile) return null
        return try {
            val opts = BitmapFactory.Options().apply {
                inPreferredConfig = Bitmap.Config.RGB_565
            }
            BitmapFactory.decodeFile(thumbFile.absolutePath, opts)
        } catch (_: Throwable) {
            null
        }
    }

    private fun buildDownsampledThumb(sourceFile: File, targetFile: File): Boolean {
        if (!sourceFile.isFile || !sourceFile.canRead()) return false
        var decoded: Bitmap? = null
        var rotated: Bitmap? = null
        val tempFile = File(targetFile.parentFile, "${targetFile.name}.tmp")
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(sourceFile.absolutePath, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return false

            var inSampleSize = 1
            val rawLong = maxOf(bounds.outWidth, bounds.outHeight)
            while (rawLong / (inSampleSize * 2) >= WidgetSnapshotSupport.MAX_THUMB_LONG_EDGE) {
                inSampleSize *= 2
            }
            val decodeOpts = BitmapFactory.Options().apply {
                this.inSampleSize = inSampleSize
                inPreferredConfig = Bitmap.Config.RGB_565
            }
            decoded = BitmapFactory.decodeFile(sourceFile.absolutePath, decodeOpts) ?: return false

            val orientation = try {
                ExifInterface(sourceFile.absolutePath).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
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
            }
            val longEdge = maxOf(decoded.width, decoded.height)
            if (longEdge > WidgetSnapshotSupport.MAX_THUMB_LONG_EDGE) {
                val scale = WidgetSnapshotSupport.MAX_THUMB_LONG_EDGE.toFloat() / longEdge.toFloat()
                matrix.postScale(scale, scale)
            }

            rotated = if (matrix.isIdentity) {
                decoded
            } else {
                Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
            }

            FileOutputStream(tempFile).use { out ->
                if (!rotated.compress(Bitmap.CompressFormat.JPEG, THUMB_JPEG_QUALITY, out)) {
                    tempFile.delete()
                    return false
                }
                out.flush()
            }
            if (targetFile.exists()) targetFile.delete()
            tempFile.renameTo(targetFile)
        } catch (_: Throwable) {
            tempFile.delete()
            false
        } finally {
            try {
                if (rotated != null && rotated !== decoded) rotated.recycle()
            } catch (_: Exception) {
            }
            try {
                decoded?.recycle()
            } catch (_: Exception) {
            }
        }
    }

    private fun thumbFileNameFor(photoId: String, path: String): String {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest("$photoId|$path".toByteArray(StandardCharsets.UTF_8))
        val hex = digest.take(12).joinToString("") { "%02x".format(it) }
        return "wthumb_$hex.jpg"
    }
}
