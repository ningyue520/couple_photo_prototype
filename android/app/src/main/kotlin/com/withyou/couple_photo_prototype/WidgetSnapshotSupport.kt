package com.withyou.couple_photo_prototype

import org.json.JSONArray
import org.json.JSONObject

/**
 * 桌面杂志小组件纯逻辑与脱敏支撑层（零 Android UI 依赖，支持 JVM 独立单测）。
 *
 * - 严格对齐阳光桌面 6 套极净纯色主题（0 纹理 + 0.6px 细线框）
 * - 支持昼夜随光动态解析（manual / system / schedule + 覆盖优先）
 * - 严格执行小组件快照脱敏：绝不含私密暗室与回收站照片，上限 30 张
 * - 严格约束小组件 RGB_565 位图载荷 < 512KB（远低于 Binder 1MB 限制）
 * - 提供公/农历离线纪念日提醒纯函数计算引擎
 */
object WidgetSnapshotSupport {
    const val SNAPSHOT_FILE_NAME = "widget_snapshot.json"
    const val REMINDERS_FILE_NAME = "ritual_reminders.json"
    const val WIDGET_THUMBS_DIR_NAME = "widget_thumbs"
    const val MAX_SNAPSHOT_PHOTOS = 30
    const val MAX_THUMB_LONG_EDGE = 720
    const val MAX_BINDER_BITMAP_BYTES = 512 * 1024
    const val DEFAULT_DAY_THEME_ID = "warm_paper"
    const val DEFAULT_NIGHT_THEME_ID = "evening_cinema"
    const val DEFAULT_DAY_START_MINUTES = 420
    const val DEFAULT_NIGHT_START_MINUTES = 1260
    const val MINUTES_PER_DAY = 24 * 60

    data class WidgetThemePalette(
        val id: String,
        val isDark: Boolean,
        val canvasBase: Int,
        val cardSurface: Int,
        val surfaceSecondary: Int,
        val textPrimary: Int,
        val textSecondary: Int,
        val accent: Int,
        val onAccent: Int,
        val cardBorder: Int,
    )

    enum class WidgetSizeSpec(
        val key: String,
        val bitmapWidth: Int,
        val bitmapHeight: Int,
    ) {
        SIZE_2X2("2x2", 380, 380),
        SIZE_4X2("4x2", 520, 260),
        SIZE_4X4("4x4", 460, 460);

        /** RGB_565 位图占用的精确字节数（2 bytes/pixel），必须严格 < 512KB。 */
        val rgb565Bytes: Int
            get() = bitmapWidth * bitmapHeight * 2

        companion object {
            fun fromKey(raw: String?): WidgetSizeSpec = when (raw?.trim()?.lowercase()) {
                "4x2" -> SIZE_4X2
                "4x4" -> SIZE_4X4
                else -> SIZE_2X2
            }
        }
    }

    data class WidgetPhotoEntry(
        val id: String,
        val albumId: String,
        val path: String,
        val caption: String,
        val dateLabel: String,
        val focusX: Float? = null,
        val focusY: Float? = null,
        val widgetDelivery: Boolean = false,
    )

    /**
     * 基于人脸焦点 `(focusX, focusY) ∈ [-1, 1]` 计算铺满圆角画框的目标绘制矩形 `[left, top, right, bottom]`。
     * 始终保证铺满目标框无白边，`(0, 0)` 等价于经典 Center-Crop。
     */
    fun computeFocalCropRect(
        srcWidth: Float,
        srcHeight: Float,
        dstLeft: Float,
        dstTop: Float,
        dstRight: Float,
        dstBottom: Float,
        focusX: Float?,
        focusY: Float?,
    ): FloatArray {
        val bw = srcWidth.coerceAtLeast(1f)
        val bh = srcHeight.coerceAtLeast(1f)
        val dstW = (dstRight - dstLeft).coerceAtLeast(1f)
        val dstH = (dstBottom - dstTop).coerceAtLeast(1f)
        val scale = maxOf(dstW / bw, dstH / bh)
        val drawW = bw * scale
        val drawH = bh * scale
        val overflowX = (drawW - dstW).coerceAtLeast(0f)
        val overflowY = (drawH - dstH).coerceAtLeast(0f)
        val fx = if (focusX != null && focusX.isFinite()) focusX.coerceIn(-1f, 1f) else 0f
        val fy = if (focusY != null && focusY.isFinite()) focusY.coerceIn(-1f, 1f) else 0f
        val fracX = (fx + 1f) * 0.5f
        val fracY = (fy + 1f) * 0.5f
        val left = dstLeft - overflowX * fracX
        val top = dstTop - overflowY * fracY
        return floatArrayOf(left, top, left + drawW, top + drawH)
    }

    data class WidgetSnapshotData(
        val coupleLabel: String,
        val togetherDays: Int?,
        val primaryAnniversaryTitle: String?,
        val nearestAnniversaryTitle: String?,
        val nearestAnniversaryDaysUntil: Int?,
        val nearestAnniversaryDate: String?,
        val themeId: String,
        val refreshHours: Int,
        val privacyTextOnly: Boolean,
        val showTogetherDays: Boolean,
        val updatedAtMs: Long,
        val photos: List<WidgetPhotoEntry>,
        val hasThemeOverride: Boolean = false,
        val themeScheduleMode: String = "manual",
        val dayThemeId: String = DEFAULT_DAY_THEME_ID,
        val nightThemeId: String = DEFAULT_NIGHT_THEME_ID,
        val dayStartMinutes: Int = DEFAULT_DAY_START_MINUTES,
        val nightStartMinutes: Int = DEFAULT_NIGHT_START_MINUTES,
        val overrides: Map<Int, WidgetInstanceOverride> = emptyMap(),
    )

    data class WidgetInstanceOverride(
        val albumId: String?,
        val anniversaryId: String?,
        val deliveryPriority: Boolean?,
        val snapshot: WidgetSnapshotData,
    )

    data class DueReminder(
        val anniversaryId: String,
        val title: String,
        val daysUntil: Int,
        val targetSolarDate: LunarCalendarEngine.SolarDate,
        val dedupKey: String,
        val notificationTitle: String,
        val notificationBody: String,
    )

    /** 严格对齐 `lib/theme/gallery_theme_pack.dart` 六套纯色高定主题色值。 */
    private val PALETTES: Map<String, WidgetThemePalette> = mapOf(
        "warm_paper" to WidgetThemePalette(
            id = "warm_paper",
            isDark = false,
            canvasBase = 0xFFF7F5F0.toInt(),
            cardSurface = 0xFFFFFFFF.toInt(),
            surfaceSecondary = 0xFFEFECE6.toInt(),
            textPrimary = 0xFF2F2A26.toInt(),
            textSecondary = 0xFF6B635D.toInt(),
            accent = 0xFF7B5F4E.toInt(),
            onAccent = 0xFFFFFFFF.toInt(),
            cardBorder = 0x102F2A26,
        ),
        "sea_salt" to WidgetThemePalette(
            id = "sea_salt",
            isDark = false,
            canvasBase = 0xFFF1F5F8.toInt(),
            cardSurface = 0xFFFFFFFF.toInt(),
            surfaceSecondary = 0xFFE5EDF2.toInt(),
            textPrimary = 0xFF24313B.toInt(),
            textSecondary = 0xFF586672.toInt(),
            accent = 0xFF4E677A.toInt(),
            onAccent = 0xFFFFFFFF.toInt(),
            cardBorder = 0x1224313B,
        ),
        "tea_herb" to WidgetThemePalette(
            id = "tea_herb",
            isDark = false,
            canvasBase = 0xFFF2F5F0.toInt(),
            cardSurface = 0xFFFFFFFF.toInt(),
            surfaceSecondary = 0xFFE6ECE3.toInt(),
            textPrimary = 0xFF27322A.toInt(),
            textSecondary = 0xFF59675D.toInt(),
            accent = 0xFF526958.toInt(),
            onAccent = 0xFFFFFFFF.toInt(),
            cardBorder = 0x1227322A,
        ),
        "evening_cinema" to WidgetThemePalette(
            id = "evening_cinema",
            isDark = true,
            canvasBase = 0xFF171615.toInt(),
            cardSurface = 0xFF22201E.toInt(),
            surfaceSecondary = 0xFF2D2A27.toInt(),
            textPrimary = 0xFFF2EEE8.toInt(),
            textSecondary = 0xFFA59E96.toInt(),
            accent = 0xFFC9A97E.toInt(),
            onAccent = 0xFF1A1816.toInt(),
            cardBorder = 0x18F2EEE8,
        ),
        "porcelain" to WidgetThemePalette(
            id = "porcelain",
            isDark = false,
            canvasBase = 0xFFF3F3F5.toInt(),
            cardSurface = 0xFFFFFFFF.toInt(),
            surfaceSecondary = 0xFFE8E8EC.toInt(),
            textPrimary = 0xFF25262A.toInt(),
            textSecondary = 0xFF61626A.toInt(),
            accent = 0xFF5E626E.toInt(),
            onAccent = 0xFFFFFFFF.toInt(),
            cardBorder = 0x1425262A,
        ),
        "graphite_slate" to WidgetThemePalette(
            id = "graphite_slate",
            isDark = true,
            canvasBase = 0xFF151517.toInt(),
            cardSurface = 0xFF1F1F22.toInt(),
            surfaceSecondary = 0xFF2A2A2E.toInt(),
            textPrimary = 0xFFF2F2F4.toInt(),
            textSecondary = 0xFFA6A6AE.toInt(),
            accent = 0xFFC5C6CC.toInt(),
            onAccent = 0xFF18181B.toInt(),
            cardBorder = 0x18F2F2F4,
        ),
    )

    fun paletteFor(themeId: String?): WidgetThemePalette =
        PALETTES[normalizeThemeId(themeId)] ?: PALETTES.getValue(DEFAULT_DAY_THEME_ID)

    fun normalizeThemeId(raw: String?): String {
        val key = raw?.trim()?.lowercase() ?: DEFAULT_DAY_THEME_ID
        return if (PALETTES.containsKey(key)) key else DEFAULT_DAY_THEME_ID
    }

    fun normalizeScheduleMode(raw: String?): String = when (raw?.trim()?.lowercase()) {
        "system" -> "system"
        "schedule" -> "schedule"
        else -> "manual"
    }

    fun normalizeDayThemeId(raw: String?): String {
        val key = raw?.trim()?.lowercase() ?: return DEFAULT_DAY_THEME_ID
        val palette = PALETTES[key] ?: return DEFAULT_DAY_THEME_ID
        return if (!palette.isDark) palette.id else DEFAULT_DAY_THEME_ID
    }

    fun normalizeNightThemeId(raw: String?): String {
        val key = raw?.trim()?.lowercase() ?: return DEFAULT_NIGHT_THEME_ID
        val palette = PALETTES[key] ?: return DEFAULT_NIGHT_THEME_ID
        return if (palette.isDark) palette.id else DEFAULT_NIGHT_THEME_ID
    }

    /**
     * 判断指定一天内分钟数 [currentMinutes] 是否处于夜间时段：
     * - [dayStartMinutes] 与 [nightStartMinutes] 相等时视作日间（返回 false）；
     * - 常规昼夜（day < night，如 07:00–21:00）：[day, night) 为日间，其余为夜间；
     * - 跨午夜反转（day > night，如 20:00 入昼、06:00 入夜）：[night, day) 为夜间，其余为日间。
     */
    fun isNightAtMinutes(
        currentMinutes: Int,
        dayStartMinutes: Int,
        nightStartMinutes: Int,
    ): Boolean {
        val now = Math.floorMod(currentMinutes, MINUTES_PER_DAY)
        val day = dayStartMinutes.coerceIn(0, MINUTES_PER_DAY - 1)
        val night = nightStartMinutes.coerceIn(0, MINUTES_PER_DAY - 1)
        if (day == night) return false
        return if (day < night) {
            now < day || now >= night
        } else {
            now >= night && now < day
        }
    }

    /**
     * 解析小组件当前实际渲染主题 ID：
     * - 若用户为小组件单独设定覆盖主题（`hasThemeOverride == true`），覆盖优先；
     * - 否则按 `themeScheduleMode`（`manual` / `system` / `schedule`）动态选择日/夜或固定主题。
     */
    fun resolveEffectiveThemeId(
        snapshot: WidgetSnapshotData,
        isSystemDark: Boolean,
        currentMinutesOfDay: Int,
    ): String {
        if (snapshot.hasThemeOverride) {
            return normalizeThemeId(snapshot.themeId)
        }
        return when (normalizeScheduleMode(snapshot.themeScheduleMode)) {
            "system" -> if (isSystemDark) {
                normalizeNightThemeId(snapshot.nightThemeId)
            } else {
                normalizeDayThemeId(snapshot.dayThemeId)
            }
            "schedule" -> if (isNightAtMinutes(
                    currentMinutes = currentMinutesOfDay,
                    dayStartMinutes = snapshot.dayStartMinutes,
                    nightStartMinutes = snapshot.nightStartMinutes,
                )
            ) {
                normalizeNightThemeId(snapshot.nightThemeId)
            } else {
                normalizeDayThemeId(snapshot.dayThemeId)
            }
            else -> normalizeThemeId(snapshot.themeId)
        }
    }

    /**
     * 判断路径是否属于可安全展示于桌面小组件的公开活跃照片路径。
     * 严禁任何私密暗室、加密媒体、临时文件或路径穿越进入小组件。
     */
    fun isPublicSafePhotoPath(rawPath: String?): Boolean {
        val trimmed = rawPath?.trim() ?: return false
        if (trimmed.isEmpty()) return false
        val normalized = trimmed.replace('\\', '/').lowercase()
        if (normalized.contains("..")) return false
        if (normalized.contains("/private_vault/") ||
            normalized.contains("/vault_media/") ||
            normalized.contains("/vault_thumbs/") ||
            normalized.contains("/vault_state") ||
            normalized.contains("/vault_header") ||
            normalized.contains("/trash/") ||
            normalized.contains("/recycle_bin/") ||
            normalized.endsWith(".wyv") ||
            normalized.endsWith(".wyvm") ||
            normalized.endsWith(".enc") ||
            normalized.endsWith(".part") ||
            normalized.endsWith(".tmp")
        ) {
            return false
        }
        return true
    }

    /**
     * 对桌面小组件快照 JSON 执行纵深脱敏过滤：
     * - 剔除所有标记为暗室/回收站或路径涉密的条目；
     * - 当 `privacyTextOnly == true` 时清空 `photos`；
     * - 去重并截断至最多 30 张公开活跃照片。
     */
    fun sanitizeSnapshotJson(raw: JSONObject): JSONObject = sanitizeSnapshotJson(raw, true, false)

    /** Keep only live widget IDs without mutating the original bindings. */
    fun retainWidgetOverrides(source: JSONObject, activeIds: Set<Int>): JSONObject {
        val clean = JSONObject()
        val keys = source.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            if (key.toIntOrNull() in activeIds) source.optJSONObject(key)?.let { clean.put(key, it) }
        }
        return clean
    }

    private fun sanitizeSnapshotJson(raw: JSONObject, allowOverrides: Boolean, forceTextOnly: Boolean): JSONObject {
        val coupleLabel = raw.optString("coupleLabel", "").trim().ifEmpty { "与你同框" }
        val themeId = normalizeThemeId(raw.optString("themeId", DEFAULT_DAY_THEME_ID))
        val refreshHours = raw.optInt("refreshHours", 6).coerceIn(1, 24)
        val privacyTextOnly = forceTextOnly || optBooleanSafe(raw, "privacyTextOnly", false)
        val showTogetherDays = optBooleanSafe(raw, "showTogetherDays", true)
        val updatedAtMs = raw.optLong("updatedAtMs", System.currentTimeMillis())
        val hasThemeOverride = optBooleanSafe(raw, "hasThemeOverride", false)
        val themeScheduleMode = normalizeScheduleMode(raw.optString("themeScheduleMode", "manual"))
        val dayThemeId = normalizeDayThemeId(raw.optString("dayThemeId", DEFAULT_DAY_THEME_ID))
        val nightThemeId = normalizeNightThemeId(raw.optString("nightThemeId", DEFAULT_NIGHT_THEME_ID))
        val dayStartMinutes = optClampedMinutesOfDay(raw, "dayStartMinutes", DEFAULT_DAY_START_MINUTES)
        val nightStartMinutes = optClampedMinutesOfDay(raw, "nightStartMinutes", DEFAULT_NIGHT_START_MINUTES)

        val cleanPhotos = JSONArray()
        if (!privacyTextOnly) {
            val sourcePhotos = raw.optJSONArray("photos")
            val seenIds = HashSet<String>()
            if (sourcePhotos != null) {
                for (i in 0 until sourcePhotos.length()) {
                    if (cleanPhotos.length() >= MAX_SNAPSHOT_PHOTOS) break
                    val item = sourcePhotos.optJSONObject(i) ?: continue
                    if (isRestrictedPhotoItem(item)) continue
                    val id = item.optString("id", "").trim()
                    val albumId = item.optString("albumId", "").trim()
                    val path = item.optString("path", "").trim()
                    if (id.isEmpty() || !seenIds.add(id)) continue
                    if (!isPublicSafePhotoPath(path)) continue
                    val cleanItem = JSONObject().apply {
                        put("id", id)
                        put("albumId", albumId)
                        put("path", path)
                        put("caption", item.optString("caption", "").trim().take(80))
                        put("dateLabel", item.optString("dateLabel", "").trim().take(24))
                        if (item.optBoolean("widgetDelivery")) put("widgetDelivery", true)
                    }
                    optClampedFocus(item, "focusX")?.let { cleanItem.put("focusX", it.toDouble()) }
                    optClampedFocus(item, "focusY")?.let { cleanItem.put("focusY", it.toDouble()) }
                    cleanPhotos.put(cleanItem)
                }
            }
        }

        return JSONObject().apply {
            put("coupleLabel", coupleLabel)
            if (raw.has("togetherDays") && !raw.isNull("togetherDays")) {
                put("togetherDays", raw.optInt("togetherDays"))
            }
            val primaryTitle = raw.optString("primaryAnniversaryTitle", "").trim()
            if (primaryTitle.isNotEmpty()) put("primaryAnniversaryTitle", primaryTitle)
            val nearestTitle = raw.optString("nearestAnniversaryTitle", "").trim()
            if (nearestTitle.isNotEmpty()) put("nearestAnniversaryTitle", nearestTitle)
            if (raw.has("nearestAnniversaryDaysUntil") && !raw.isNull("nearestAnniversaryDaysUntil")) {
                put("nearestAnniversaryDaysUntil", raw.optInt("nearestAnniversaryDaysUntil"))
            }
            val nearestDate = raw.optString("nearestAnniversaryDate", "").trim()
            if (nearestDate.isNotEmpty()) put("nearestAnniversaryDate", nearestDate)
            put("themeId", themeId)
            put("refreshHours", refreshHours)
            put("privacyTextOnly", privacyTextOnly)
            put("showTogetherDays", showTogetherDays)
            put("updatedAtMs", updatedAtMs)
            put("photos", cleanPhotos)
            put("hasThemeOverride", hasThemeOverride)
            put("themeScheduleMode", themeScheduleMode)
            put("dayThemeId", dayThemeId)
            put("nightThemeId", nightThemeId)
            put("dayStartMinutes", dayStartMinutes)
            put("nightStartMinutes", nightStartMinutes)
            if (allowOverrides) {
                val source = raw.optJSONObject("perWidgetOverrides")
                if (source != null) {
                    val clean = JSONObject()
                    val keys = source.keys()
                    var count = 0
                    while (keys.hasNext() && count < 128) {
                        val key = keys.next()
                        val id = key.toIntOrNull() ?: continue
                        if (id <= 0 || id.toString() != key) continue
                        val entry = source.optJSONObject(key) ?: continue
                        val child = entry.optJSONObject("snapshot") ?: continue
                        val cleanEntry = JSONObject()
                        listOf("albumId", "anniversaryId").forEach { field ->
                            val value = entry.optString(field, "").trim()
                            if (value.isNotEmpty() && value.length <= 128 && !value.contains("..") &&
                                !value.contains('/') && !value.contains('\\')) cleanEntry.put(field, value)
                        }
                        if (entry.has("deliveryPriority") && !entry.isNull("deliveryPriority")) {
                            cleanEntry.put("deliveryPriority", optBooleanSafe(entry, "deliveryPriority", true))
                        }
                        val safeChild = sanitizeSnapshotJson(child, false, privacyTextOnly)
                        if (entry.has("deliveryPriority") && !entry.isNull("deliveryPriority") &&
                            !optBooleanSafe(entry, "deliveryPriority", true)) {
                            val sourcePhotos = safeChild.optJSONArray("photos")
                            val withoutDelivery = JSONArray()
                            if (sourcePhotos != null) {
                                for (i in 0 until sourcePhotos.length()) {
                                    val photo = sourcePhotos.optJSONObject(i) ?: continue
                                    if (!photo.optBoolean("widgetDelivery")) withoutDelivery.put(photo)
                                }
                            }
                            safeChild.put("photos", withoutDelivery)
                        }
                        cleanEntry.put("snapshot", safeChild)
                        clean.put(key, cleanEntry)
                        count++
                    }
                    put("perWidgetOverrides", clean)
                }
            }
        }
    }

    private fun isRestrictedPhotoItem(item: JSONObject): Boolean {
        if (optBooleanSafe(item, "isVault", false) ||
            optBooleanSafe(item, "inVault", false) ||
            optBooleanSafe(item, "isDeleted", false) ||
            optBooleanSafe(item, "inTrash", false) ||
            optBooleanSafe(item, "trashed", false) ||
            optBooleanSafe(item, "isPrivate", false)
        ) {
            return true
        }
        if (item.has("deletedAtMs") && !item.isNull("deletedAtMs") && item.optLong("deletedAtMs", 0L) > 0L) {
            return true
        }
        if (item.has("vaultId") && !item.isNull("vaultId") && item.optString("vaultId", "").trim().isNotEmpty()) {
            return true
        }
        val status = item.optString("status", "").trim().lowercase()
        if (status == "trashed" || status == "deleted" || status == "vault") {
            return true
        }
        return false
    }

    fun parseSnapshot(sanitized: JSONObject): WidgetSnapshotData {
        val photos = mutableListOf<WidgetPhotoEntry>()
        val arr = sanitized.optJSONArray("photos")
        if (arr != null) {
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val id = obj.optString("id", "").trim()
                val path = obj.optString("path", "").trim()
                if (id.isEmpty() || !isPublicSafePhotoPath(path)) continue
                photos.add(
                    WidgetPhotoEntry(
                        id = id,
                        albumId = obj.optString("albumId", "").trim(),
                        path = path,
                        caption = obj.optString("caption", "").trim(),
                        dateLabel = obj.optString("dateLabel", "").trim(),
                        focusX = optClampedFocus(obj, "focusX"),
                        focusY = optClampedFocus(obj, "focusY"),
                        widgetDelivery = obj.optBoolean("widgetDelivery"),
                    ),
                )
            }
        }
        val overrides = mutableMapOf<Int, WidgetInstanceOverride>()
        val rawOverrides = sanitized.optJSONObject("perWidgetOverrides")
        if (rawOverrides != null) {
            val keys = rawOverrides.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                val id = key.toIntOrNull() ?: continue
                val item = rawOverrides.optJSONObject(key) ?: continue
                val child = item.optJSONObject("snapshot") ?: continue
                overrides[id] = WidgetInstanceOverride(
                    item.optString("albumId", "").takeIf { it.isNotEmpty() },
                    item.optString("anniversaryId", "").takeIf { it.isNotEmpty() },
                    if (item.has("deliveryPriority") && !item.isNull("deliveryPriority")) item.optBoolean("deliveryPriority") else null,
                    parseSnapshot(child),
                )
            }
        }
        return WidgetSnapshotData(
            coupleLabel = sanitized.optString("coupleLabel", "与你同框").trim().ifEmpty { "与你同框" },
            togetherDays = if (sanitized.has("togetherDays") && !sanitized.isNull("togetherDays")) {
                sanitized.optInt("togetherDays")
            } else {
                null
            },
            primaryAnniversaryTitle = sanitized.optString("primaryAnniversaryTitle", "").trim().takeIf { it.isNotEmpty() },
            nearestAnniversaryTitle = sanitized.optString("nearestAnniversaryTitle", "").trim().takeIf { it.isNotEmpty() },
            nearestAnniversaryDaysUntil = if (sanitized.has("nearestAnniversaryDaysUntil") && !sanitized.isNull("nearestAnniversaryDaysUntil")) {
                sanitized.optInt("nearestAnniversaryDaysUntil")
            } else {
                null
            },
            nearestAnniversaryDate = sanitized.optString("nearestAnniversaryDate", "").trim().takeIf { it.isNotEmpty() },
            themeId = normalizeThemeId(sanitized.optString("themeId", DEFAULT_DAY_THEME_ID)),
            refreshHours = sanitized.optInt("refreshHours", 6).coerceIn(1, 24),
            privacyTextOnly = optBooleanSafe(sanitized, "privacyTextOnly", false),
            showTogetherDays = optBooleanSafe(sanitized, "showTogetherDays", true),
            updatedAtMs = sanitized.optLong("updatedAtMs", 0L),
            photos = photos,
            hasThemeOverride = optBooleanSafe(sanitized, "hasThemeOverride", false),
            themeScheduleMode = normalizeScheduleMode(sanitized.optString("themeScheduleMode", "manual")),
            dayThemeId = normalizeDayThemeId(sanitized.optString("dayThemeId", DEFAULT_DAY_THEME_ID)),
            nightThemeId = normalizeNightThemeId(sanitized.optString("nightThemeId", DEFAULT_NIGHT_THEME_ID)),
            dayStartMinutes = optClampedMinutesOfDay(sanitized, "dayStartMinutes", DEFAULT_DAY_START_MINUTES),
            nightStartMinutes = optClampedMinutesOfDay(sanitized, "nightStartMinutes", DEFAULT_NIGHT_START_MINUTES),
            overrides = overrides,
        )
    }

    /**
     * 计算指定公历日期 [today] 需要触发的离线纪念日提醒（支持公历、农历、平年闰月回落及 7/3/1/0 天提前提醒）。
     */
    fun evaluateDueReminders(
        remindersJson: JSONObject,
        today: LunarCalendarEngine.SolarDate,
    ): List<DueReminder> {
        val coupleLabel = remindersJson.optString("coupleLabel", "与你同框").trim().ifEmpty { "与你同框" }
        val list = remindersJson.optJSONArray("anniversaries")
        val due = mutableListOf<DueReminder>()
        if (list != null) {
            for (i in 0 until list.length()) {
            val item = list.optJSONObject(i) ?: continue
            if (!optBooleanSafe(item, "reminderEnabled", false)) continue
            val id = item.optString("id", "").trim()
            val title = item.optString("title", "").trim()
            val date = item.optString("date", "").trim()
            if (id.isEmpty() || title.isEmpty() || date.isEmpty()) continue

            val repeatYearly = optBooleanSafe(item, "repeatYearly", true)
            val calendarType = item.optString("calendarType", "solar").trim().lowercase()
            val isLeapMonth = calendarType == "lunar" && optBooleanSafe(item, "isLeapMonth", false)

            val leadDays = mutableSetOf<Int>()
            val rawLeads = item.optJSONArray("leadDays")
            if (rawLeads != null && rawLeads.length() > 0) {
                for (j in 0 until rawLeads.length()) {
                    val v = rawLeads.optInt(j, -1)
                    if (v in 0..30) leadDays.add(v)
                }
            } else {
                leadDays.addAll(listOf(7, 1, 0))
            }
            if (leadDays.isEmpty()) continue

            val next = LunarCalendarEngine.resolveNextAnniversary(
                rawDate = date,
                calendarType = calendarType,
                isLeapMonth = isLeapMonth,
                repeatYearly = repeatYearly,
                today = today,
            ) ?: continue

            if (next.daysUntil >= 0 && next.daysUntil in leadDays) {
                val dedupKey = "$id:${next.targetSolar.toStorageString()}:${next.daysUntil}"
                val notifTitle = when (next.daysUntil) {
                    0 -> "今天是「$title」"
                    1 -> "明天就是「$title」"
                    else -> "距离「$title」还有 ${next.daysUntil} 天"
                }
                val fallbackSuffix = if (next.isLeapMonthFallback) "（今年无闰月，按正同月计算）" else ""
                val notifBody = when (next.daysUntil) {
                    0 -> "$coupleLabel · 记得留下一张今天的同框照片$fallbackSuffix"
                    else -> "$coupleLabel · ${next.targetSolar.toStorageString()}，提前准备一份温柔惊喜$fallbackSuffix"
                }
                due.add(
                    DueReminder(
                        anniversaryId = id,
                        title = title,
                        daysUntil = next.daysUntil,
                        targetSolarDate = next.targetSolar,
                        dedupKey = dedupKey,
                        notificationTitle = notifTitle,
                        notificationBody = notifBody,
                    ),
                )
            }
        }
        }

        // V8.0-M4: 离线时光胶囊信到期日提醒（当日到期即触发本地离线通知）
        val capsules = remindersJson.optJSONArray("capsules")
        if (capsules != null) {
            val cal = java.util.Calendar.getInstance()
            for (i in 0 until capsules.length()) {
                val cap = capsules.optJSONObject(i) ?: continue
                val id = cap.optString("id", "").trim()
                val title = cap.optString("title", "").trim().ifEmpty { "一封时光胶囊信" }
                val unlockAtMs = cap.optLong("unlockAtMs", 0L)
                if (id.isEmpty() || unlockAtMs <= 0L) continue
                cal.timeInMillis = unlockAtMs
                val unlockDate = LunarCalendarEngine.SolarDate(
                    year = cal.get(java.util.Calendar.YEAR),
                    month = cal.get(java.util.Calendar.MONTH) + 1,
                    day = cal.get(java.util.Calendar.DAY_OF_MONTH),
                )
                val daysUntil = (unlockDate.toEpochDay() - today.toEpochDay()).toInt()
                if (daysUntil <= 0 && daysUntil >= -7) {
                    val dedupKey = "capsule:$id:${unlockDate.toStorageString()}"
                    due.add(
                        DueReminder(
                            anniversaryId = "capsule_$id",
                            title = title,
                            daysUntil = 0,
                            targetSolarDate = unlockDate,
                            dedupKey = dedupKey,
                            notificationTitle = "有一封时光胶囊信今日可启封",
                            notificationBody = "$coupleLabel · 《$title》已到约定启封日，点击打开火漆信封",
                        ),
                    )
                }
            }
        }
        return due.sortedBy { it.daysUntil }
    }

    private fun optClampedFocus(obj: JSONObject, key: String): Float? {
        if (!obj.has(key) || obj.isNull(key)) return null
        val raw = obj.optString(key, "").trim()
        val parsed = raw.toDoubleOrNull() ?: return null
        if (!parsed.isFinite()) return null
        return parsed.toFloat().coerceIn(-1f, 1f)
    }

    private fun optClampedMinutesOfDay(obj: JSONObject, key: String, fallback: Int): Int {
        if (!obj.has(key) || obj.isNull(key)) return fallback.coerceIn(0, MINUTES_PER_DAY - 1)
        val sentinel = Int.MIN_VALUE
        val parsed = obj.optInt(key, sentinel)
        return if (parsed == sentinel) {
            fallback.coerceIn(0, MINUTES_PER_DAY - 1)
        } else {
            parsed.coerceIn(0, MINUTES_PER_DAY - 1)
        }
    }

    private fun optBooleanSafe(obj: JSONObject, key: String, fallback: Boolean): Boolean {
        if (!obj.has(key) || obj.isNull(key)) return fallback
        return when (obj.optString(key, "").trim().lowercase()) {
            "true", "1" -> true
            "false", "0" -> false
            else -> fallback
        }
    }
}
