$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$lunarSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LunarCalendarEngine.kt'
$widgetSupportSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/WidgetSnapshotSupport.kt'
$widgetRendererSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/WithYouWidgetRenderer.kt'

foreach ($src in @($lunarSource, $widgetSupportSource, $widgetRendererSource)) {
    if (!(Test-Path $src)) { throw "Required source file not found: $src" }
}

$cache = Join-Path $env:USERPROFILE '.gradle/caches/modules-2/files-2.1'
function Find-Jar($group, $name, $version) {
    $dir = Join-Path $cache "$group/$name/$version"
    if (!(Test-Path $dir)) { return $null }
    $jar = Get-ChildItem $dir -Filter "$name-$version.jar" -Recurse | Select-Object -First 1
    if (!$jar) { return $null }
    return $jar.FullName
}

function Find-Any-Version-Jar($group, $name, $preferredVersions) {
    foreach ($v in $preferredVersions) {
        $found = Find-Jar $group $name $v
        if ($found) { return $found }
    }
    $groupDir = Join-Path $cache "$group/$name"
    if (!(Test-Path $groupDir)) { throw "Missing cached ${group}:${name}" }
    $jar = Get-ChildItem $groupDir -Filter "$name-*.jar" -Recurse |
        Where-Object { $_.Name -notmatch '(-sources|-javadoc)\.jar$' } |
        Sort-Object FullName -Descending |
        Select-Object -First 1
    if (!$jar) { throw "Missing cached jar for ${group}:${name}" }
    return $jar.FullName
}

$kotlinVersion = $null
foreach ($candidateVersion in @('2.4.20', '2.3.20')) {
    $c = Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $candidateVersion
    $s = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $candidateVersion
    $r = Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $candidateVersion
    $ref = Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $candidateVersion
    if ($c -and $s -and $r -and $ref) {
        $kotlinVersion = $candidateVersion
        break
    }
}
if (!$kotlinVersion) { throw 'Could not find a complete cached Kotlin compiler toolchain in Gradle caches' }

$stdlib = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $kotlinVersion
$compiler = @(
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $kotlinVersion),
    $stdlib,
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $kotlinVersion),
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $kotlinVersion),
    (Find-Any-Version-Jar 'org.jetbrains.kotlinx' 'kotlinx-coroutines-core-jvm' @('1.9.0', '1.8.1', '1.8.0', '1.7.1')),
    (Find-Any-Version-Jar 'org.jetbrains' 'annotations' @('23.0.0', '13.0'))
) -join ';'

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v90-theme-widget-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $stubFiles = @()
    $stubMap = @{
        'StubJson.kt' = @'
package org.json

class JSONException(message: String) : Exception(message)

private class MiniJsonParser(private val src: String) {
    private var idx = 0

    fun parseRootObject(): LinkedHashMap<String, Any?> {
        skipWs()
        val obj = parseObject()
        skipWs()
        if (idx != src.length) throw JSONException("Unexpected trailing content at $idx")
        return obj
    }

    private fun skipWs() {
        while (idx < src.length && src[idx] in " \t\r\n") idx++
    }

    private fun parseValue(): Any? {
        skipWs()
        if (idx >= src.length) throw JSONException("Unexpected EOF")
        return when (val ch = src[idx]) {
            '{' -> JSONObject(parseObject())
            '[' -> JSONArray(parseArray())
            '"' -> parseString()
            't' -> { expectLiteral("true"); true }
            'f' -> { expectLiteral("false"); false }
            'n' -> { expectLiteral("null"); null }
            '-', in '0'..'9' -> parseNumber()
            else -> throw JSONException("Unexpected char '$ch' at $idx")
        }
    }

    private fun parseObject(): LinkedHashMap<String, Any?> {
        expectChar('{')
        val map = LinkedHashMap<String, Any?>()
        skipWs()
        if (idx < src.length && src[idx] == '}') {
            idx++
            return map
        }
        while (true) {
            skipWs()
            val key = parseString()
            skipWs()
            expectChar(':')
            val value = parseValue()
            map[key] = value
            skipWs()
            if (idx >= src.length) throw JSONException("Unterminated object")
            when (src[idx]) {
                ',' -> idx++
                '}' -> { idx++; return map }
                else -> throw JSONException("Expected ',' or '}' at $idx")
            }
        }
    }

    private fun parseArray(): ArrayList<Any?> {
        expectChar('[')
        val list = ArrayList<Any?>()
        skipWs()
        if (idx < src.length && src[idx] == ']') {
            idx++
            return list
        }
        while (true) {
            list.add(parseValue())
            skipWs()
            if (idx >= src.length) throw JSONException("Unterminated array")
            when (src[idx]) {
                ',' -> idx++
                ']' -> { idx++; return list }
                else -> throw JSONException("Expected ',' or ']' at $idx")
            }
        }
    }

    private fun parseString(): String {
        expectChar('"')
        val sb = StringBuilder()
        while (idx < src.length) {
            val ch = src[idx++]
            when (ch) {
                '"' -> return sb.toString()
                '\\' -> {
                    if (idx >= src.length) throw JSONException("Unterminated escape")
                    when (val esc = src[idx++]) {
                        '"' -> sb.append('"')
                        '\\' -> sb.append('\\')
                        '/' -> sb.append('/')
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> {
                            if (idx + 4 > src.length) throw JSONException("Invalid unicode escape")
                            val hex = src.substring(idx, idx + 4)
                            sb.append(hex.toInt(16).toChar())
                            idx += 4
                        }
                        else -> throw JSONException("Unknown escape \\$esc")
                    }
                }
                else -> sb.append(ch)
            }
        }
        throw JSONException("Unterminated string")
    }

    private fun parseNumber(): Number {
        val start = idx
        if (src[idx] == '-') idx++
        while (idx < src.length && src[idx] in '0'..'9') idx++
        var isFloat = false
        if (idx < src.length && src[idx] == '.') {
            isFloat = true
            idx++
            while (idx < src.length && src[idx] in '0'..'9') idx++
        }
        if (idx < src.length && (src[idx] == 'e' || src[idx] == 'E')) {
            isFloat = true
            idx++
            if (idx < src.length && (src[idx] == '+' || src[idx] == '-')) idx++
            while (idx < src.length && src[idx] in '0'..'9') idx++
        }
        val raw = src.substring(start, idx)
        return if (isFloat) raw.toDouble() else {
            val v = raw.toLong()
            if (v in Int.MIN_VALUE..Int.MAX_VALUE) v.toInt() else v
        }
    }

    private fun expectChar(expected: Char) {
        if (idx >= src.length || src[idx] != expected) throw JSONException("Expected '$expected' at $idx")
        idx++
    }

    private fun expectLiteral(literal: String) {
        if (!src.startsWith(literal, idx)) throw JSONException("Expected '$literal' at $idx")
        idx += literal.length
    }
}

private fun escapeJsonString(value: String): String {
    val sb = StringBuilder(value.length + 2)
    sb.append('"')
    for (ch in value) {
        when (ch) {
            '"' -> sb.append("\\\"")
            '\\' -> sb.append("\\\\")
            '\b' -> sb.append("\\b")
            '\u000C' -> sb.append("\\f")
            '\n' -> sb.append("\\n")
            '\r' -> sb.append("\\r")
            '\t' -> sb.append("\\t")
            else -> if (ch.code < 0x20) sb.append(String.format("\\u%04x", ch.code)) else sb.append(ch)
        }
    }
    sb.append('"')
    return sb.toString()
}

private fun formatJsonValue(v: Any?): String = when (v) {
    null, JSONObject.NULL -> "null"
    is JSONObject -> v.toString()
    is JSONArray -> v.toString()
    is String -> escapeJsonString(v)
    is Number, is Boolean -> v.toString()
    else -> escapeJsonString(v.toString())
}

class JSONObject {
    companion object {
        val NULL: Any = object : Any() {
            override fun toString(): String = "null"
        }
    }

    private val map: LinkedHashMap<String, Any?>

    constructor() { map = LinkedHashMap() }
    constructor(raw: String) { map = MiniJsonParser(raw).parseRootObject() }
    internal constructor(backing: LinkedHashMap<String, Any?>) { map = backing }

    fun put(key: String, value: Any?): JSONObject {
        if (value == null) map.remove(key) else map[key] = value
        return this
    }

    fun has(key: String): Boolean = map.containsKey(key)
    fun isNull(key: String): Boolean = !map.containsKey(key) || map[key] == null || map[key] === NULL
    fun keys(): Iterator<String> = map.keys.iterator()

    fun optString(key: String, fallback: String = ""): String {
        val v = map[key] ?: return fallback
        if (v === NULL) return fallback
        return v.toString()
    }

    fun optInt(key: String, fallback: Int = 0): Int = when (val v = map[key]) {
        is Number -> v.toInt()
        is String -> v.toIntOrNull() ?: fallback
        else -> fallback
    }

    fun optLong(key: String, fallback: Long = 0L): Long = when (val v = map[key]) {
        is Number -> v.toLong()
        is String -> v.toLongOrNull() ?: fallback
        else -> fallback
    }

    fun optBoolean(key: String, fallback: Boolean = false): Boolean = when (val v = map[key]) {
        is Boolean -> v
        is String -> when (v.lowercase()) {
            "true" -> true
            "false" -> false
            else -> fallback
        }
        else -> fallback
    }

    fun optJSONObject(key: String): JSONObject? = map[key] as? JSONObject
    fun optJSONArray(key: String): JSONArray? = map[key] as? JSONArray

    override fun toString(): String = map.entries.joinToString(",", "{", "}") { (k, v) ->
        "${escapeJsonString(k)}:${formatJsonValue(v)}"
    }
}

class JSONArray {
    private val list: ArrayList<Any?>

    constructor() { list = ArrayList() }
    internal constructor(backing: ArrayList<Any?>) { list = backing }

    fun length(): Int = list.size
    fun put(value: Any?): JSONArray { list.add(value); return this }
    fun optJSONObject(index: Int): JSONObject? = list.getOrNull(index) as? JSONObject
    fun optString(index: Int, fallback: String = ""): String = list.getOrNull(index)?.toString() ?: fallback
    fun optInt(index: Int, fallback: Int = 0): Int = when (val v = list.getOrNull(index)) {
        is Number -> v.toInt()
        is String -> v.toIntOrNull() ?: fallback
        else -> fallback
    }

    override fun toString(): String = list.joinToString(",", "[", "]") { formatJsonValue(it) }
}
'@
        'StubAndroidContext.kt' = @'
package android.content.res

class Configuration(var uiMode: Int = UI_MODE_NIGHT_NO) {
    companion object {
        const val UI_MODE_NIGHT_MASK = 0x30
        const val UI_MODE_NIGHT_NO = 0x10
        const val UI_MODE_NIGHT_YES = 0x20
    }
}

class Resources(val configuration: Configuration = Configuration())
'@
        'StubContext.kt' = @'
package android.content

import android.content.res.Resources
import java.io.File

open class Context(
    val filesDir: File = File("."),
    val resources: Resources = Resources(),
)
'@
        'StubGraphics.kt' = @'
package android.graphics

import java.io.OutputStream

object RenderRecorder {
    val fillColors = mutableListOf<Int>()
    val roundRectPaints = mutableListOf<Paint>()

    fun reset() {
        fillColors.clear()
        roundRectPaints.clear()
    }
}

class Bitmap private constructor(
    val width: Int,
    val height: Int,
    val config: Config,
) {
    var recycled: Boolean = false
        private set

    enum class Config { ARGB_8888, RGB_565 }
    enum class CompressFormat { JPEG, PNG }

    @Suppress("UNUSED_PARAMETER")
    fun compress(format: CompressFormat, quality: Int, stream: OutputStream): Boolean = true

    fun recycle() {
        recycled = true
    }

    companion object {
        fun createBitmap(width: Int, height: Int, config: Config): Bitmap = Bitmap(width, height, config)

        @Suppress("UNUSED_PARAMETER")
        fun createBitmap(
            source: Bitmap,
            x: Int,
            y: Int,
            width: Int,
            height: Int,
            m: Matrix?,
            filter: Boolean,
        ): Bitmap = Bitmap(width, height, source.config)
    }
}

object BitmapFactory {
    class Options {
        var inJustDecodeBounds: Boolean = false
        var inSampleSize: Int = 1
        var inPreferredConfig: Bitmap.Config = Bitmap.Config.ARGB_8888
        var outWidth: Int = 0
        var outHeight: Int = 0
    }

    @Suppress("UNUSED_PARAMETER")
    fun decodeFile(pathName: String, opts: Options): Bitmap? = null
}

open class Shader {
    enum class TileMode { CLAMP, REPEAT, MIRROR }
}

class LinearGradient(
    val x0: Float,
    val y0: Float,
    val x1: Float,
    val y1: Float,
    val colors: IntArray,
    val positions: FloatArray?,
    val tile: TileMode,
) : Shader()

class Typeface {
    companion object {
        val DEFAULT = Typeface()
        val SANS_SERIF = Typeface()
        const val NORMAL = 0
        const val BOLD = 1

        @Suppress("UNUSED_PARAMETER")
        fun create(family: Typeface?, style: Int): Typeface = Typeface()
    }
}

class Paint(@Suppress("UNUSED_PARAMETER") flags: Int = 0) {
    companion object {
        const val ANTI_ALIAS_FLAG = 1
        const val FILTER_BITMAP_FLAG = 2
    }

    enum class Style { FILL, STROKE, FILL_AND_STROKE }
    enum class Cap { BUTT, ROUND, SQUARE }

    var style: Style = Style.FILL
    var color: Int = 0
    var strokeWidth: Float = 0f
    var strokeCap: Cap = Cap.BUTT
    var shader: Shader? = null
    var textSize: Float = 12f
    var typeface: Typeface? = null
    var fontFeatureSettings: String? = null

    fun measureText(text: String): Float = text.length * textSize * 0.5f
    fun measureText(text: String, start: Int, end: Int): Float = (end - start).coerceAtLeast(0) * textSize * 0.5f
}

class Rect(val left: Int, val top: Int, val right: Int, val bottom: Int)

class RectF(val left: Float, val top: Float, val right: Float, val bottom: Float) {
    fun width(): Float = right - left
    fun height(): Float = bottom - top
    fun centerX(): Float = (left + right) * 0.5f
    fun centerY(): Float = (top + bottom) * 0.5f
}

class Path {
    enum class Direction { CW, CCW }

    @Suppress("UNUSED_PARAMETER")
    fun addRoundRect(rect: RectF, rx: Float, ry: Float, dir: Direction) {}
}

class Matrix {
    var isIdentity: Boolean = true
        private set

    @Suppress("UNUSED_PARAMETER")
    fun postRotate(degrees: Float): Boolean {
        isIdentity = false
        return true
    }

    @Suppress("UNUSED_PARAMETER")
    fun postScale(sx: Float, sy: Float): Boolean {
        isIdentity = false
        return true
    }
}

class Canvas(@Suppress("UNUSED_PARAMETER") val bitmap: Bitmap) {
    private var saves = 0

    fun drawColor(color: Int) {
        RenderRecorder.fillColors.add(color)
    }

    @Suppress("UNUSED_PARAMETER")
    fun drawRoundRect(rect: RectF, rx: Float, ry: Float, paint: Paint) {
        RenderRecorder.roundRectPaints.add(paint)
    }

    @Suppress("UNUSED_PARAMETER")
    fun drawText(text: String, x: Float, y: Float, paint: Paint) {}

    @Suppress("UNUSED_PARAMETER")
    fun drawLine(startX: Float, startY: Float, stopX: Float, stopY: Float, paint: Paint) {}

    @Suppress("UNUSED_PARAMETER")
    fun drawBitmap(bitmap: Bitmap, left: Float, top: Float, paint: Paint?) {}

    @Suppress("UNUSED_PARAMETER")
    fun drawBitmap(bitmap: Bitmap, src: Rect?, dst: RectF, paint: Paint?) {}

    fun save(): Int = ++saves

    @Suppress("UNUSED_PARAMETER")
    fun clipPath(path: Path): Boolean = true

    @Suppress("UNUSED_PARAMETER")
    fun clipRect(left: Float, top: Float, right: Float, bottom: Float): Boolean = true

    fun restoreToCount(saveCount: Int) {
        saves = (saveCount - 1).coerceAtLeast(0)
    }
}
'@
        'StubExif.kt' = @'
package androidx.exifinterface.media

class ExifInterface(@Suppress("UNUSED_PARAMETER") path: String) {
    companion object {
        const val TAG_ORIENTATION = "Orientation"
        const val ORIENTATION_NORMAL = 1
        const val ORIENTATION_ROTATE_90 = 6
        const val ORIENTATION_ROTATE_180 = 3
        const val ORIENTATION_ROTATE_270 = 8
        const val ORIENTATION_FLIP_HORIZONTAL = 2
        const val ORIENTATION_FLIP_VERTICAL = 4
    }

    @Suppress("UNUSED_PARAMETER")
    fun getAttributeInt(tag: String, defaultValue: Int): Int = defaultValue
}
'@
    }
    foreach ($entry in $stubMap.GetEnumerator()) {
        $stubPath = Join-Path $temp $entry.Key
        [IO.File]::WriteAllText($stubPath, $entry.Value, [Text.UTF8Encoding]::new($false))
        $stubFiles += $stubPath
    }

    $testKt = Join-Path $temp 'V90ThemeScheduleAndWidgetTest.kt'
    $testSource = @'
import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import android.graphics.Bitmap
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RenderRecorder
import com.withyou.couple_photo_prototype.WidgetSnapshotSupport
import com.withyou.couple_photo_prototype.WithYouWidgetRenderer
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

object V90ThemeScheduleAndWidgetTest {
    @JvmStatic
    fun main(args: Array<String>) {
        val dir = File(args[0])
        var passed = 0
        fun assertTrue(name: String, condition: Boolean, detail: String = "") {
            if (!condition) throw AssertionError("FAILED [$name]: $detail")
            passed++
            println("[PASS] $name")
        }

        // 1. 全部 6 套皮肤（含 graphite_slate）色值、极性及 RGB_565 < 512KB 红线
        val allSixIds = listOf(
            "warm_paper",
            "sea_salt",
            "tea_herb",
            "evening_cinema",
            "porcelain",
            "graphite_slate",
        )
        assertTrue(
            "All 6 themes resolve to distinct palettes",
            allSixIds.all { WidgetSnapshotSupport.paletteFor(it).id == it } &&
                allSixIds.map { WidgetSnapshotSupport.paletteFor(it).canvasBase }.distinct().size == 6,
        )

        val lightIds = listOf("warm_paper", "sea_salt", "tea_herb", "porcelain")
        val darkIds = listOf("evening_cinema", "graphite_slate")
        assertTrue(
            "Theme polarity: 4 light themes and 2 dark themes (evening_cinema + graphite_slate)",
            lightIds.all { !WidgetSnapshotSupport.paletteFor(it).isDark } &&
                darkIds.all { WidgetSnapshotSupport.paletteFor(it).isDark },
        )

        val graphite = WidgetSnapshotSupport.paletteFor("graphite_slate")
        assertTrue(
            "graphite_slate matches Dart GalleryThemePack.graphiteSlate byte-for-byte",
            graphite.id == "graphite_slate" &&
                graphite.isDark &&
                graphite.canvasBase == 0xFF151517.toInt() &&
                graphite.cardSurface == 0xFF1F1F22.toInt() &&
                graphite.surfaceSecondary == 0xFF2A2A2E.toInt() &&
                graphite.textPrimary == 0xFFF2F2F4.toInt() &&
                graphite.textSecondary == 0xFFA6A6AE.toInt() &&
                graphite.accent == 0xFFC5C6CC.toInt() &&
                graphite.onAccent == 0xFF18181B.toInt() &&
                graphite.cardBorder == 0x18F2F2F4,
            "got=$graphite",
        )

        assertTrue(
            "Existing 5 palettes remain unchanged (zero regression)",
            WidgetSnapshotSupport.paletteFor("warm_paper").canvasBase == 0xFFF7F5F0.toInt() &&
                WidgetSnapshotSupport.paletteFor("sea_salt").canvasBase == 0xFFF1F5F8.toInt() &&
                WidgetSnapshotSupport.paletteFor("tea_herb").canvasBase == 0xFFF2F5F0.toInt() &&
                WidgetSnapshotSupport.paletteFor("evening_cinema").canvasBase == 0xFF171615.toInt() &&
                WidgetSnapshotSupport.paletteFor("porcelain").canvasBase == 0xFFF3F3F5.toInt(),
        )

        assertTrue(
            "normalizeThemeId trims/lowercases and falls back to warm_paper for unknown ids",
            WidgetSnapshotSupport.normalizeThemeId(" GRAPHITE_SLATE ") == "graphite_slate" &&
                WidgetSnapshotSupport.normalizeThemeId("nonexistent") == "warm_paper" &&
                WidgetSnapshotSupport.normalizeThemeId(null) == "warm_paper",
        )

        assertTrue(
            "All 3 widget sizes stay strictly below 512KB in RGB_565",
            WidgetSnapshotSupport.WidgetSizeSpec.values().size == 3 &&
                WidgetSnapshotSupport.WidgetSizeSpec.values().all {
                    it.rgb565Bytes < WidgetSnapshotSupport.MAX_BINDER_BITMAP_BYTES
                },
            WidgetSnapshotSupport.WidgetSizeSpec.values().joinToString { "${it.key}=${it.rgb565Bytes}B" },
        )

        // 2. normalizeScheduleMode / normalizeDayThemeId / normalizeNightThemeId
        assertTrue(
            "normalizeScheduleMode accepts manual/system/schedule and falls back to manual",
            WidgetSnapshotSupport.normalizeScheduleMode("manual") == "manual" &&
                WidgetSnapshotSupport.normalizeScheduleMode(" SYSTEM ") == "system" &&
                WidgetSnapshotSupport.normalizeScheduleMode("Schedule") == "schedule" &&
                WidgetSnapshotSupport.normalizeScheduleMode("auto") == "manual" &&
                WidgetSnapshotSupport.normalizeScheduleMode("") == "manual" &&
                WidgetSnapshotSupport.normalizeScheduleMode(null) == "manual",
        )

        assertTrue(
            "normalizeDayThemeId accepts only light themes and falls back dark/invalid to warm_paper",
            WidgetSnapshotSupport.normalizeDayThemeId("warm_paper") == "warm_paper" &&
                WidgetSnapshotSupport.normalizeDayThemeId(" SEA_SALT ") == "sea_salt" &&
                WidgetSnapshotSupport.normalizeDayThemeId("tea_herb") == "tea_herb" &&
                WidgetSnapshotSupport.normalizeDayThemeId("porcelain") == "porcelain" &&
                WidgetSnapshotSupport.normalizeDayThemeId("evening_cinema") == "warm_paper" &&
                WidgetSnapshotSupport.normalizeDayThemeId("graphite_slate") == "warm_paper" &&
                WidgetSnapshotSupport.normalizeDayThemeId("unknown") == "warm_paper" &&
                WidgetSnapshotSupport.normalizeDayThemeId(null) == "warm_paper",
        )

        assertTrue(
            "normalizeNightThemeId accepts only dark themes and falls back light/invalid to evening_cinema",
            WidgetSnapshotSupport.normalizeNightThemeId("evening_cinema") == "evening_cinema" &&
                WidgetSnapshotSupport.normalizeNightThemeId(" GRAPHITE_SLATE ") == "graphite_slate" &&
                WidgetSnapshotSupport.normalizeNightThemeId("warm_paper") == "evening_cinema" &&
                WidgetSnapshotSupport.normalizeNightThemeId("sea_salt") == "evening_cinema" &&
                WidgetSnapshotSupport.normalizeNightThemeId("tea_herb") == "evening_cinema" &&
                WidgetSnapshotSupport.normalizeNightThemeId("porcelain") == "evening_cinema" &&
                WidgetSnapshotSupport.normalizeNightThemeId("unknown") == "evening_cinema" &&
                WidgetSnapshotSupport.normalizeNightThemeId(null) == "evening_cinema",
        )

        // 3. isNightAtMinutes 常规昼夜（07:00-21:00）全边界点 + 跨午夜反转时段 + 相等兜底
        val day0700 = 7 * 60
        val night2100 = 21 * 60
        assertTrue(
            "isNightAtMinutes standard 07:00-21:00 boundaries (00:00, 06:59, 07:00, 12:00, 20:59, 21:00, 23:59)",
            WidgetSnapshotSupport.isNightAtMinutes(0, day0700, night2100) &&
                WidgetSnapshotSupport.isNightAtMinutes(6 * 60 + 59, day0700, night2100) &&
                !WidgetSnapshotSupport.isNightAtMinutes(7 * 60, day0700, night2100) &&
                !WidgetSnapshotSupport.isNightAtMinutes(12 * 60, day0700, night2100) &&
                !WidgetSnapshotSupport.isNightAtMinutes(20 * 60 + 59, day0700, night2100) &&
                WidgetSnapshotSupport.isNightAtMinutes(21 * 60, day0700, night2100) &&
                WidgetSnapshotSupport.isNightAtMinutes(23 * 60 + 59, day0700, night2100),
        )

        // 跨午夜反转 A：20:00 (1200) 入昼，06:00 (360) 入夜 -> 夜间区间 [06:00, 20:00)
        val day2000 = 20 * 60
        val night0600 = 6 * 60
        assertTrue(
            "isNightAtMinutes inverted cross-midnight 20:00 day / 06:00 night",
            !WidgetSnapshotSupport.isNightAtMinutes(0, day2000, night0600) &&
                !WidgetSnapshotSupport.isNightAtMinutes(5 * 60 + 59, day2000, night0600) &&
                WidgetSnapshotSupport.isNightAtMinutes(6 * 60, day2000, night0600) &&
                WidgetSnapshotSupport.isNightAtMinutes(12 * 60, day2000, night0600) &&
                WidgetSnapshotSupport.isNightAtMinutes(19 * 60 + 59, day2000, night0600) &&
                !WidgetSnapshotSupport.isNightAtMinutes(20 * 60, day2000, night0600) &&
                !WidgetSnapshotSupport.isNightAtMinutes(23 * 60 + 59, day2000, night0600),
        )

        // 跨午夜反转 B：08:00 (480) 入昼，01:00 (60) 凌晨入夜 -> 夜间区间 [01:00, 08:00)
        val day0800 = 8 * 60
        val night0100 = 1 * 60
        assertTrue(
            "isNightAtMinutes late-night cross-midnight 08:00 day / 01:00 night",
            !WidgetSnapshotSupport.isNightAtMinutes(0, day0800, night0100) &&
                !WidgetSnapshotSupport.isNightAtMinutes(59, day0800, night0100) &&
                WidgetSnapshotSupport.isNightAtMinutes(60, day0800, night0100) &&
                WidgetSnapshotSupport.isNightAtMinutes(7 * 60 + 59, day0800, night0100) &&
                !WidgetSnapshotSupport.isNightAtMinutes(8 * 60, day0800, night0100) &&
                !WidgetSnapshotSupport.isNightAtMinutes(23 * 60 + 59, day0800, night0100),
        )

        // 相等返回 false
        assertTrue(
            "isNightAtMinutes returns false when dayStartMinutes == nightStartMinutes",
            !WidgetSnapshotSupport.isNightAtMinutes(0, 420, 420) &&
                !WidgetSnapshotSupport.isNightAtMinutes(420, 420, 420) &&
                !WidgetSnapshotSupport.isNightAtMinutes(1300, 420, 420) &&
                !WidgetSnapshotSupport.isNightAtMinutes(0, 0, 0),
        )

        // 4. resolveEffectiveThemeId 全矩阵（manual / system / schedule + hasThemeOverride 优先）
        fun makeSnapshot(
            themeId: String = "tea_herb",
            hasThemeOverride: Boolean = false,
            themeScheduleMode: String = "manual",
            dayThemeId: String = "porcelain",
            nightThemeId: String = "graphite_slate",
            dayStartMinutes: Int = 420,
            nightStartMinutes: Int = 1260,
        ): WidgetSnapshotSupport.WidgetSnapshotData = WidgetSnapshotSupport.WidgetSnapshotData(
            coupleLabel = "林栀 & 陆屿",
            togetherDays = 520,
            primaryAnniversaryTitle = "在一起",
            nearestAnniversaryTitle = "纪念日",
            nearestAnniversaryDaysUntil = 12,
            nearestAnniversaryDate = "2026.05.20",
            themeId = themeId,
            refreshHours = 6,
            privacyTextOnly = true,
            showTogetherDays = true,
            updatedAtMs = 1700000000000L,
            photos = emptyList(),
            hasThemeOverride = hasThemeOverride,
            themeScheduleMode = themeScheduleMode,
            dayThemeId = dayThemeId,
            nightThemeId = nightThemeId,
            dayStartMinutes = dayStartMinutes,
            nightStartMinutes = nightStartMinutes,
        )

        val manualSnap = makeSnapshot(themeId = "graphite_slate", themeScheduleMode = "manual")
        assertTrue(
            "resolveEffectiveThemeId manual mode ignores system dark and clock",
            WidgetSnapshotSupport.resolveEffectiveThemeId(manualSnap, isSystemDark = false, currentMinutesOfDay = 720) == "graphite_slate" &&
                WidgetSnapshotSupport.resolveEffectiveThemeId(manualSnap, isSystemDark = true, currentMinutesOfDay = 0) == "graphite_slate",
        )

        val systemSnap = makeSnapshot(
            themeId = "tea_herb",
            themeScheduleMode = "system",
            dayThemeId = "sea_salt",
            nightThemeId = "graphite_slate",
        )
        assertTrue(
            "resolveEffectiveThemeId system mode switches between dayThemeId and nightThemeId",
            WidgetSnapshotSupport.resolveEffectiveThemeId(systemSnap, isSystemDark = false, currentMinutesOfDay = 1380) == "sea_salt" &&
                WidgetSnapshotSupport.resolveEffectiveThemeId(systemSnap, isSystemDark = true, currentMinutesOfDay = 720) == "graphite_slate",
        )

        val scheduleSnap = makeSnapshot(
            themeId = "tea_herb",
            themeScheduleMode = "schedule",
            dayThemeId = "porcelain",
            nightThemeId = "graphite_slate",
            dayStartMinutes = 420,
            nightStartMinutes = 1260,
        )
        assertTrue(
            "resolveEffectiveThemeId schedule mode follows day/night clock regardless of system dark",
            WidgetSnapshotSupport.resolveEffectiveThemeId(scheduleSnap, isSystemDark = true, currentMinutesOfDay = 420) == "porcelain" &&
                WidgetSnapshotSupport.resolveEffectiveThemeId(scheduleSnap, isSystemDark = true, currentMinutesOfDay = 1259) == "porcelain" &&
                WidgetSnapshotSupport.resolveEffectiveThemeId(scheduleSnap, isSystemDark = false, currentMinutesOfDay = 1260) == "graphite_slate" &&
                WidgetSnapshotSupport.resolveEffectiveThemeId(scheduleSnap, isSystemDark = false, currentMinutesOfDay = 419) == "graphite_slate",
        )

        val invertedScheduleSnap = makeSnapshot(
            themeScheduleMode = "schedule",
            dayThemeId = "warm_paper",
            nightThemeId = "evening_cinema",
            dayStartMinutes = 8 * 60,
            nightStartMinutes = 1 * 60,
        )
        assertTrue(
            "resolveEffectiveThemeId schedule mode supports cross-midnight inversion",
            WidgetSnapshotSupport.resolveEffectiveThemeId(invertedScheduleSnap, isSystemDark = false, currentMinutesOfDay = 30) == "warm_paper" &&
                WidgetSnapshotSupport.resolveEffectiveThemeId(invertedScheduleSnap, isSystemDark = false, currentMinutesOfDay = 90) == "evening_cinema" &&
                WidgetSnapshotSupport.resolveEffectiveThemeId(invertedScheduleSnap, isSystemDark = false, currentMinutesOfDay = 480) == "warm_paper",
        )

        val overrideOverSystem = makeSnapshot(
            themeId = "tea_herb",
            hasThemeOverride = true,
            themeScheduleMode = "system",
            dayThemeId = "porcelain",
            nightThemeId = "graphite_slate",
        )
        val overrideOverSchedule = makeSnapshot(
            themeId = "graphite_slate",
            hasThemeOverride = true,
            themeScheduleMode = "schedule",
            dayThemeId = "sea_salt",
            nightThemeId = "evening_cinema",
        )
        assertTrue(
            "resolveEffectiveThemeId hasThemeOverride=true always takes precedence over system & schedule",
            WidgetSnapshotSupport.resolveEffectiveThemeId(overrideOverSystem, isSystemDark = true, currentMinutesOfDay = 1300) == "tea_herb" &&
                WidgetSnapshotSupport.resolveEffectiveThemeId(overrideOverSystem, isSystemDark = false, currentMinutesOfDay = 720) == "tea_herb" &&
                WidgetSnapshotSupport.resolveEffectiveThemeId(overrideOverSchedule, isSystemDark = false, currentMinutesOfDay = 720) == "graphite_slate" &&
                WidgetSnapshotSupport.resolveEffectiveThemeId(overrideOverSchedule, isSystemDark = true, currentMinutesOfDay = 1300) == "graphite_slate",
        )

        val corruptedSnap = makeSnapshot(
            themeId = "bad_id",
            hasThemeOverride = false,
            themeScheduleMode = "system",
            dayThemeId = "graphite_slate",
            nightThemeId = "sea_salt",
        )
        assertTrue(
            "resolveEffectiveThemeId auto-corrects inverted polarity / unknown fields in direct WidgetSnapshotData",
            WidgetSnapshotSupport.resolveEffectiveThemeId(corruptedSnap, isSystemDark = false, currentMinutesOfDay = 720) == "warm_paper" &&
                WidgetSnapshotSupport.resolveEffectiveThemeId(corruptedSnap, isSystemDark = true, currentMinutesOfDay = 720) == "evening_cinema",
        )

        // 5. sanitizeSnapshotJson + parseSnapshot 新字段清洗、非法值容错、旧快照兼容与脱敏零回归
        val validV90Json = JSONObject()
            .put("coupleLabel", "林栀 & 陆屿")
            .put("togetherDays", 520)
            .put("themeId", "graphite_slate")
            .put("refreshHours", 4)
            .put("privacyTextOnly", false)
            .put("showTogetherDays", true)
            .put("updatedAtMs", 1730000000000L)
            .put("hasThemeOverride", true)
            .put("themeScheduleMode", "schedule")
            .put("dayThemeId", "sea_salt")
            .put("nightThemeId", "graphite_slate")
            .put("dayStartMinutes", 390)
            .put("nightStartMinutes", 1320)
            .put(
                "photos",
                JSONArray()
                    .put(JSONObject().put("id", "v1").put("albumId", "a1").put("path", "/data/files/vault_media/x.wyvm"))
                    .put(JSONObject().put("id", "t1").put("albumId", "a1").put("path", "/data/files/user_photos/t.photo").put("inTrash", true))
                    .put(JSONObject().put("id", "p1").put("albumId", "a1").put("path", "/data/files/user_photos/p1.photo")),
            )
        val sanitizedV90 = WidgetSnapshotSupport.sanitizeSnapshotJson(validV90Json)
        val parsedV90 = WidgetSnapshotSupport.parseSnapshot(sanitizedV90)
        assertTrue(
            "sanitizeSnapshotJson + parseSnapshot roundtrips all 6 new schedule fields and preserves photo sanitization",
            parsedV90.themeId == "graphite_slate" &&
                parsedV90.hasThemeOverride &&
                parsedV90.themeScheduleMode == "schedule" &&
                parsedV90.dayThemeId == "sea_salt" &&
                parsedV90.nightThemeId == "graphite_slate" &&
                parsedV90.dayStartMinutes == 390 &&
                parsedV90.nightStartMinutes == 1320 &&
                parsedV90.photos.size == 1 &&
                parsedV90.photos.first().id == "p1",
            "parsed=$parsedV90",
        )

        val invalidV90Json = JSONObject()
            .put("coupleLabel", "测试容错")
            .put("themeId", "not_a_theme")
            .put("hasThemeOverride", "not_a_bool")
            .put("themeScheduleMode", "moonlight")
            .put("dayThemeId", "graphite_slate") // 非法：深色不能作为日间主题
            .put("nightThemeId", "porcelain") // 非法：浅色不能作为夜间主题
            .put("dayStartMinutes", -99) // 越界钳位 -> 0
            .put("nightStartMinutes", 9999) // 越界钳位 -> 1439
        val sanitizedInvalid = WidgetSnapshotSupport.sanitizeSnapshotJson(invalidV90Json)
        val parsedInvalid = WidgetSnapshotSupport.parseSnapshot(sanitizedInvalid)
        assertTrue(
            "sanitizeSnapshotJson corrects invalid theme/mode/polarity and clamps out-of-range minutes",
            parsedInvalid.themeId == "warm_paper" &&
                !parsedInvalid.hasThemeOverride &&
                parsedInvalid.themeScheduleMode == "manual" &&
                parsedInvalid.dayThemeId == "warm_paper" &&
                parsedInvalid.nightThemeId == "evening_cinema" &&
                parsedInvalid.dayStartMinutes == 0 &&
                parsedInvalid.nightStartMinutes == 1439,
            "parsed=$parsedInvalid",
        )

        val nonNumericMinutesJson = JSONObject()
            .put("dayStartMinutes", "invalid")
            .put("nightStartMinutes", JSONObject.NULL)
        val parsedNonNumeric = WidgetSnapshotSupport.parseSnapshot(
            WidgetSnapshotSupport.sanitizeSnapshotJson(nonNumericMinutesJson),
        )
        assertTrue(
            "Non-numeric or null schedule minutes fall back to defaults 420 / 1260",
            parsedNonNumeric.dayStartMinutes == 420 &&
                parsedNonNumeric.nightStartMinutes == 1260,
            "parsed=$parsedNonNumeric",
        )

        // 旧快照（完全缺失 6 个新字段）向后兼容
        val legacyJson = JSONObject()
            .put("coupleLabel", "旧版快照")
            .put("togetherDays", 100)
            .put("themeId", "porcelain")
            .put("refreshHours", 6)
            .put("privacyTextOnly", true)
            .put("showTogetherDays", true)
            .put("updatedAtMs", 1700000000000L)
            .put("photos", JSONArray())
        val legacySanitized = WidgetSnapshotSupport.sanitizeSnapshotJson(legacyJson)
        val legacyParsed = WidgetSnapshotSupport.parseSnapshot(legacySanitized)
        val legacyDirectParsed = WidgetSnapshotSupport.parseSnapshot(legacyJson)
        assertTrue(
            "Legacy snapshot without new schedule fields falls back cleanly in both sanitize and parse",
            !legacyParsed.hasThemeOverride &&
                legacyParsed.themeScheduleMode == "manual" &&
                legacyParsed.dayThemeId == "warm_paper" &&
                legacyParsed.nightThemeId == "evening_cinema" &&
                legacyParsed.dayStartMinutes == 420 &&
                legacyParsed.nightStartMinutes == 1260 &&
                legacyParsed == legacyDirectParsed,
            "sanitized=$legacyParsed, direct=$legacyDirectParsed",
        )

        // 老 12 参数构造函数向后 100% 兼容
        val legacyCtorData = WidgetSnapshotSupport.WidgetSnapshotData(
            coupleLabel = "旧构造",
            togetherDays = 10,
            primaryAnniversaryTitle = null,
            nearestAnniversaryTitle = null,
            nearestAnniversaryDaysUntil = null,
            nearestAnniversaryDate = null,
            themeId = "warm_paper",
            refreshHours = 6,
            privacyTextOnly = true,
            showTogetherDays = true,
            updatedAtMs = 0L,
            photos = emptyList(),
        )
        assertTrue(
            "Legacy 12-arg WidgetSnapshotData constructor keeps default V9.0 schedule values",
            !legacyCtorData.hasThemeOverride &&
                legacyCtorData.themeScheduleMode == "manual" &&
                legacyCtorData.dayThemeId == "warm_paper" &&
                legacyCtorData.nightThemeId == "evening_cinema" &&
                legacyCtorData.dayStartMinutes == 420 &&
                legacyCtorData.nightStartMinutes == 1260,
        )

        // 6. WithYouWidgetRenderer 动态主题解析 + 顶缘受光细线 + RGB_565 实测
        val darkContext = Context(
            filesDir = dir,
            resources = Resources(Configuration(Configuration.UI_MODE_NIGHT_YES)),
        )
        RenderRecorder.reset()
        val renderedDark = WithYouWidgetRenderer.render(
            context = darkContext,
            sizeSpec = WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X2,
            widgetId = 1,
            snapshot = systemSnap,
        )
        val darkSpecularPaint = RenderRecorder.roundRectPaints.firstOrNull {
            it.style == Paint.Style.STROKE && it.shader is LinearGradient && it.strokeWidth == 0.8f
        }
        val darkGrad = darkSpecularPaint?.shader as? LinearGradient
        assertTrue(
            "Renderer resolves graphite_slate in system-dark mode, draws 0.8f 10%-white top specular rim, and outputs RGB_565",
            renderedDark.bitmap.config == Bitmap.Config.RGB_565 &&
                RenderRecorder.fillColors.contains(graphite.canvasBase) &&
                darkGrad != null &&
                darkGrad.colors.contains(0x1AFFFFFF) &&
                darkGrad.colors.first() == 0x00FFFFFF &&
                darkGrad.colors.last() == 0x00FFFFFF,
            "fillColors=${RenderRecorder.fillColors}, grad=${darkGrad?.colors?.toList()}",
        )

        val lightContext = Context(
            filesDir = dir,
            resources = Resources(Configuration(Configuration.UI_MODE_NIGHT_NO)),
        )
        RenderRecorder.reset()
        val renderedLight = WithYouWidgetRenderer.render(
            context = lightContext,
            sizeSpec = WidgetSnapshotSupport.WidgetSizeSpec.SIZE_2X2,
            widgetId = 2,
            snapshot = systemSnap,
        )
        val lightSpecularPaint = RenderRecorder.roundRectPaints.firstOrNull {
            it.style == Paint.Style.STROKE && it.shader is LinearGradient && it.strokeWidth == 0.8f
        }
        val lightGrad = lightSpecularPaint?.shader as? LinearGradient
        assertTrue(
            "Renderer resolves sea_salt in system-light mode, draws 0.8f 70%-white top specular rim, and outputs RGB_565",
            renderedLight.bitmap.config == Bitmap.Config.RGB_565 &&
                RenderRecorder.fillColors.contains(WidgetSnapshotSupport.paletteFor("sea_salt").canvasBase) &&
                lightGrad != null &&
                lightGrad.colors.contains(0xB3FFFFFF.toInt()) &&
                lightGrad.colors.first() == 0x00FFFFFF &&
                lightGrad.colors.last() == 0x00FFFFFF,
            "fillColors=${RenderRecorder.fillColors}, grad=${lightGrad?.colors?.toList()}",
        )

        RenderRecorder.reset()
        val renderedOverride = WithYouWidgetRenderer.render(
            context = darkContext,
            sizeSpec = WidgetSnapshotSupport.WidgetSizeSpec.SIZE_4X4,
            widgetId = 3,
            snapshot = overrideOverSystem,
        )
        assertTrue(
            "Renderer respects hasThemeOverride=true even when system is in dark mode",
            renderedOverride.bitmap.config == Bitmap.Config.RGB_565 &&
                RenderRecorder.fillColors.contains(WidgetSnapshotSupport.paletteFor("tea_herb").canvasBase),
        )

        println("V9.0 theme schedule & widget renderer compatibility matrix passed ($passed assertions)")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    $compileArgs = @(
        '-no-stdlib', '-no-reflect', '-classpath', $stdlib, '-d', $classesDir
    ) + $stubFiles + @($lunarSource, $widgetSupportSource, $widgetRendererSource, $testKt)
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler @compileArgs
    if ($LASTEXITCODE -ne 0) { throw 'Kotlin compilation failed' }

    & java -cp ($classesDir + ';' + $stdlib) V90ThemeScheduleAndWidgetTest $temp
    if ($LASTEXITCODE -ne 0) { throw 'V9.0 theme schedule & widget test matrix failed' }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
