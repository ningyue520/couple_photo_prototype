$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$lunarSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LunarCalendarEngine.kt'
$widgetSupportSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/WidgetSnapshotSupport.kt'
$backupPolicySource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchivePolicy.kt'
$wye1CryptoSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/Wye1CryptoStream.kt'
$backupEngineSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveEngine.kt'
$backupSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveController.kt'
$parserSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MotionPhotoParser.kt'
$errorClassifierSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/ErrorClassifier.kt'

foreach ($src in @($lunarSource, $widgetSupportSource, $backupSource, $parserSource, $errorClassifierSource)) {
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

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v80-lunar-widget-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $stubsKt = Join-Path $temp 'Stubs.kt'
    $stubsSource = @'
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
    [IO.File]::WriteAllText($stubsKt, $stubsSource, [Text.UTF8Encoding]::new($false))

    $stubFiles = @($stubsKt)
    $stubMap = @{
        'StubSystem.kt' = @'
package android.system

object OsConstants {
    const val ENOSPC = 28
    const val EACCES = 13
    const val EPERM = 1
}

class ErrnoException(functionName: String, val errno: Int, cause: Throwable? = null) :
    Exception("$functionName failed: errno=$errno", cause)
'@
        'StubSqlite.kt' = @'
package android.database.sqlite

class SQLiteFullException(message: String = "database or disk is full") : RuntimeException(message)
'@
        'StubActivity.kt' = @'
package android.app

import android.content.ContentResolver
import android.content.Intent
import java.io.File

open class Activity {
    companion object {
        const val RESULT_OK = -1
    }
    val filesDir: File = File(".")
    val cacheDir: File = File(".")
    val contentResolver: ContentResolver = ContentResolver()
    @Suppress("UNUSED_PARAMETER")
    fun startActivityForResult(intent: Intent, requestCode: Int) {}
    open val isInMultiWindowMode: Boolean
        get() = false
    open fun hasWindowFocus(): Boolean = true
}
'@
        'StubContent.kt' = @'
package android.content

import android.content.res.AssetFileDescriptor
import android.net.Uri
import java.io.InputStream
import java.io.OutputStream

class ContentResolver {
    @Suppress("UNUSED_PARAMETER")
    fun openInputStream(uri: Uri): InputStream? = null
    @Suppress("UNUSED_PARAMETER")
    fun openOutputStream(uri: Uri): OutputStream? = null
    @Suppress("UNUSED_PARAMETER")
    fun openOutputStream(uri: Uri, mode: String): OutputStream? = null
    @Suppress("UNUSED_PARAMETER")
    fun openAssetFileDescriptor(uri: Uri, mode: String): AssetFileDescriptor? = null
}

class Intent(val action: String = "") {
    companion object {
        const val ACTION_CREATE_DOCUMENT = "android.intent.action.CREATE_DOCUMENT"
        const val ACTION_OPEN_DOCUMENT = "android.intent.action.OPEN_DOCUMENT"
        const val CATEGORY_OPENABLE = "android.intent.category.OPENABLE"
        const val EXTRA_TITLE = "android.intent.extra.TITLE"
    }
    var type: String? = null
    var data: Uri? = null
    @Suppress("UNUSED_PARAMETER")
    fun addCategory(category: String): Intent = this
    @Suppress("UNUSED_PARAMETER")
    fun putExtra(name: String, value: String): Intent = this
}
'@
        'StubAssetFd.kt' = @'
package android.content.res

import java.io.Closeable

class AssetFileDescriptor : Closeable {
    val length: Long = -1L
    override fun close() {}
}
'@
        'StubBitmapFactory.kt' = @'
package android.graphics

object BitmapFactory {
    class Options {
        var inJustDecodeBounds: Boolean = false
        var outWidth: Int = 100
        var outHeight: Int = 100
    }
    @Suppress("UNUSED_PARAMETER")
    fun decodeFile(pathName: String, opts: Options): Any? = null
}
'@
        'StubMediaRetriever.kt' = @'
package android.media

class MediaMetadataRetriever {
    companion object {
        const val METADATA_KEY_DURATION = 9
        const val METADATA_KEY_HAS_AUDIO = 16
        const val METADATA_KEY_HAS_VIDEO = 17
        const val METADATA_KEY_VIDEO_WIDTH = 18
        const val METADATA_KEY_VIDEO_HEIGHT = 19
    }
    @Suppress("UNUSED_PARAMETER")
    fun setDataSource(path: String) {}
    @Suppress("UNUSED_PARAMETER")
    fun extractMetadata(keyCode: Int): String? = null
    fun release() {}
}
'@
        'StubUri.kt' = @'
package android.net

class Uri
'@
        'StubOs.kt' = @'
package android.os

object Build {
    object VERSION {
        const val SDK_INT = 34
    }
    object VERSION_CODES {
        const val N = 24
    }
}

class Looper {
    companion object {
        fun getMainLooper(): Looper = Looper()
    }
}

class Handler(@Suppress("UNUSED_PARAMETER") looper: Looper) {
    fun post(r: Runnable): Boolean {
        r.run()
        return true
    }
    @Suppress("UNUSED_PARAMETER")
    fun postDelayed(r: Runnable, delayMillis: Long): Boolean = true
    @Suppress("UNUSED_PARAMETER")
    fun removeCallbacks(r: Runnable) {}
}
'@
        'StubFlutter.kt' = @'
package io.flutter.plugin.common

class MethodCall(val method: String) {
    @Suppress("UNUSED_PARAMETER")
    fun <T> argument(key: String): T? = null
}

interface MethodChannel {
    interface Result {
        fun success(result: Any?)
        fun error(errorCode: String, errorMessage: String?, errorDetails: Any?)
        fun notImplemented()
    }
}

interface EventChannel {
    interface EventSink {
        fun success(event: Any?)
    }
}
'@
    }
    foreach ($entry in $stubMap.GetEnumerator()) {
        $stubPath = Join-Path $temp $entry.Key
        [IO.File]::WriteAllText($stubPath, $entry.Value, [Text.UTF8Encoding]::new($false))
        $stubFiles += $stubPath
    }

    $testKt = Join-Path $temp 'V80LunarAndWidgetTest.kt'
    $testSource = @'
import com.withyou.couple_photo_prototype.BackupArchiveEngine
import com.withyou.couple_photo_prototype.LunarCalendarEngine
import com.withyou.couple_photo_prototype.WidgetSnapshotSupport
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets

object V80LunarAndWidgetTest {
    @JvmStatic
    fun main(args: Array<String>) {
        val dir = File(args[0])
        var passed = 0
        fun assertTrue(name: String, condition: Boolean, detail: String = "") {
            if (!condition) throw AssertionError("FAILED [$name]: $detail")
            passed++
            println("[PASS] $name")
        }

        // 1. 1900-2100 农历位图长度与已知历史节点精准对拍
        assertTrue("LUNAR_INFO has 201 entries (1900..2100)", LunarCalendarEngine.LUNAR_INFO.size == 201)

        val baseLunar = LunarCalendarEngine.solarToLunar(1900, 1, 31)
        assertTrue(
            "1900-01-31 maps to lunar 1900-01-01",
            baseLunar == LunarCalendarEngine.LunarDate(1900, 1, 1, false),
            "got=$baseLunar",
        )
        assertTrue(
            "1900-01-30 before supported range returns null",
            LunarCalendarEngine.solarToLunar(1900, 1, 30) == null,
        )

        val y2000 = LunarCalendarEngine.solarToLunar(2000, 2, 5)
        assertTrue(
            "2000-02-05 maps to lunar 2000 Spring Festival",
            y2000 == LunarCalendarEngine.LunarDate(2000, 1, 1, false),
            "got=$y2000",
        )

        // 2023 闰二月初一 = 2023-03-22
        assertTrue("2023 has leap month 2", LunarCalendarEngine.leapMonthOfYear(2023) == 2)
        val leap2023 = LunarCalendarEngine.solarToLunar(2023, 3, 22)
        assertTrue(
            "2023-03-22 maps to lunar 2023 leap month 2 day 1",
            leap2023 == LunarCalendarEngine.LunarDate(2023, 2, 1, true),
            "got=$leap2023",
        )
        assertTrue(
            "Lunar 2023 leap 2-1 converts back to 2023-03-22",
            LunarCalendarEngine.lunarToSolar(2023, 2, 1, true) == LunarCalendarEngine.SolarDate(2023, 3, 22),
        )

        // 2025 闰六月初一 = 2025-07-25，闰六月初十 = 2025-08-03
        assertTrue("2025 has leap month 6", LunarCalendarEngine.leapMonthOfYear(2025) == 6)
        assertTrue(
            "2025-08-03 maps to lunar 2025 leap 6-10",
            LunarCalendarEngine.solarToLunar(2025, 8, 3) == LunarCalendarEngine.LunarDate(2025, 6, 10, true),
        )
        assertTrue(
            "Format Chinese lunar leap month",
            LunarCalendarEngine.formatMonthDay(6, 10, isLeapMonth = true) == "闰六月初十" &&
                LunarCalendarEngine.formatMonthDay(8, 15, isLeapMonth = false) == "农历八月十五",
        )

        // 2. 平年无闰月回落正同月规则
        val fallback2026 = LunarCalendarEngine.resolveOccurrenceInLunarYear(
            lunarYear = 2026,
            targetMonth = 6,
            targetDay = 10,
            targetIsLeapMonth = true,
        )
        val normal2026 = LunarCalendarEngine.lunarToSolar(2026, 6, 10, false)
        assertTrue(
            "Leap month 6 falls back to regular month 6 in non-leap 2026",
            fallback2026 != null &&
                fallback2026.isLeapMonthFallback &&
                !fallback2026.actualLunarDate.isLeapMonth &&
                fallback2026.solarDate == normal2026,
            "got=$fallback2026, normal=$normal2026",
        )

        // 有闰月年不触发回落
        val exact2025 = LunarCalendarEngine.resolveOccurrenceInLunarYear(
            lunarYear = 2025,
            targetMonth = 6,
            targetDay = 10,
            targetIsLeapMonth = true,
        )
        assertTrue(
            "Leap month 6 resolves exactly in 2025 without fallback",
            exact2025 != null &&
                !exact2025.isLeapMonthFallback &&
                exact2025.actualLunarDate.isLeapMonth &&
                exact2025.solarDate == LunarCalendarEngine.SolarDate(2025, 8, 3),
            "got=$exact2025",
        )

        // 小月三十钳制廿九
        val smallMonthYear = (1900..2100).first { LunarCalendarEngine.monthDays(it, 1) == 29 }
        val clamped = LunarCalendarEngine.resolveOccurrenceInLunarYear(smallMonthYear, 1, 30, false)
        assertTrue(
            "Day 30 clamps to day 29 in 29-day lunar month",
            clamped != null && clamped.isDayClamped && clamped.actualLunarDate.day == 29,
            "got=$clamped",
        )

        // 3. 1900-2100 全世纪往返一致性（覆盖每年初一、十五、腊月及全部闰月）
        var roundTripCount = 0
        for (y in 1900..2100) {
            for (m in listOf(1, 6, 12)) {
                for (d in listOf(1, 15, LunarCalendarEngine.monthDays(y, m))) {
                    val solar = LunarCalendarEngine.lunarToSolar(y, m, d, false)
                        ?: throw AssertionError("lunarToSolar null for $y-$m-$d")
                    val back = LunarCalendarEngine.solarToLunar(solar.year, solar.month, solar.day)
                    if (back != LunarCalendarEngine.LunarDate(y, m, d, false)) {
                        throw AssertionError("Roundtrip mismatch for $y-$m-$d -> $solar -> $back")
                    }
                    roundTripCount++
                }
            }
            val lm = LunarCalendarEngine.leapMonthOfYear(y)
            if (lm > 0) {
                val ld = LunarCalendarEngine.leapMonthDays(y)
                val solar = LunarCalendarEngine.lunarToSolar(y, lm, ld, true)
                    ?: throw AssertionError("leap lunarToSolar null for $y-L$lm-$ld")
                val back = LunarCalendarEngine.solarToLunar(solar.year, solar.month, solar.day)
                if (back != LunarCalendarEngine.LunarDate(y, lm, ld, true)) {
                    throw AssertionError("Leap roundtrip mismatch for $y-L$lm-$ld -> $solar -> $back")
                }
                roundTripCount++
            }
        }
        assertTrue("1900-2100 full century lunar<->solar roundtrip ($roundTripCount dates)", roundTripCount > 1800)

        // 4. 小组件 5 套纯色主题与 RGB_565 < 512KB 红线校验
        val expectedThemes = listOf("warm_paper", "sea_salt", "tea_herb", "evening_cinema", "porcelain")
        assertTrue(
            "All 5 pure solid themes map distinctly & evening_cinema is dark",
            expectedThemes.all { WidgetSnapshotSupport.paletteFor(it).id == it } &&
                WidgetSnapshotSupport.paletteFor("evening_cinema").isDark &&
                !WidgetSnapshotSupport.paletteFor("warm_paper").isDark,
        )
        assertTrue(
            "All 3 widget sizes stay strictly below 512KB in RGB_565",
            WidgetSnapshotSupport.WidgetSizeSpec.values().all {
                it.rgb565Bytes < WidgetSnapshotSupport.MAX_BINDER_BITMAP_BYTES
            },
            WidgetSnapshotSupport.WidgetSizeSpec.values().joinToString { "${it.key}=${it.rgb565Bytes}B" },
        )

        // 5. 脱敏小组件 JSON 过滤（严格排除暗室、回收站、非法路径，限制 <= 30 张，纯文字模式清空照片）
        val rawPhotos = JSONArray()
        // 放入暗室与回收站干扰项
        rawPhotos.put(JSONObject().put("id", "vault1").put("albumId", "a1").put("path", "/data/files/vault_media/primary/abc.wyvm"))
        rawPhotos.put(JSONObject().put("id", "vault2").put("albumId", "a1").put("path", "/data/files/user_photos/1.photo").put("isVault", true))
        rawPhotos.put(JSONObject().put("id", "trash1").put("albumId", "a1").put("path", "/data/files/user_photos/2.photo").put("inTrash", true))
        rawPhotos.put(JSONObject().put("id", "trash2").put("albumId", "a1").put("path", "/data/files/user_photos/3.photo").put("deletedAtMs", 1700000000L))
        rawPhotos.put(JSONObject().put("id", "trav").put("albumId", "a1").put("path", "/data/files/../vault_header.json"))
        // 放入 35 张公开活跃照（含重复 id）
        rawPhotos.put(JSONObject().put("id", "pub_0").put("albumId", "a1").put("path", "/data/files/user_photos/pub_0.photo"))
        for (i in 0 until 35) {
            rawPhotos.put(
                JSONObject()
                    .put("id", "pub_$i")
                    .put("albumId", "a1")
                    .put("path", "/data/files/user_photos/pub_$i.photo")
                    .put("caption", "第 $i 张公开照片")
                    .put("dateLabel", "2026.05.20"),
            )
        }
        val rawSnapshot = JSONObject()
            .put("coupleLabel", "林栀 & 陆屿")
            .put("togetherDays", 520)
            .put("themeId", "sea_salt")
            .put("privacyTextOnly", false)
            .put("photos", rawPhotos)
        val sanitized = WidgetSnapshotSupport.sanitizeSnapshotJson(rawSnapshot)
        val parsed = WidgetSnapshotSupport.parseSnapshot(sanitized)
        assertTrue(
            "Sanitized widget snapshot excludes all vault/trash items and caps at 30 unique public photos",
            parsed.photos.size == 30 &&
                parsed.photos.none { it.id.startsWith("vault") || it.id.startsWith("trash") || it.id == "trav" } &&
                parsed.photos.map { it.id }.distinct().size == 30,
            "count=${parsed.photos.size}",
        )

        val textOnlySanitized = WidgetSnapshotSupport.sanitizeSnapshotJson(
            JSONObject(rawSnapshot.toString()).put("privacyTextOnly", true),
        )
        assertTrue(
            "privacyTextOnly=true strips all photos from widget snapshot",
            WidgetSnapshotSupport.parseSnapshot(textOnlySanitized).photos.isEmpty(),
        )

        val instanceOverrides = JSONObject()
        for ((id, album) in listOf(101 to "cat", 102 to "travel", 103 to "anniversary")) {
            val photo = JSONObject().put("id", "p$id").put("albumId", album)
                .put("path", "/data/files/user_photos/p$id.photo")
            val invalid = JSONObject().put("id", "secret$id").put("isVault", true)
                .put("path", "/data/files/user_photos/secret.photo")
            val delivery = JSONObject().put("id", "delivery$id").put("albumId", "partner")
                .put("path", "/data/files/user_photos/delivery$id.photo").put("widgetDelivery", true)
            val child = JSONObject().put("photos", JSONArray().put(photo).put(invalid).put(delivery))
                .put("nearestAnniversaryTitle", "event$id")
                .put("perWidgetOverrides", JSONObject().put("999", JSONObject()))
            instanceOverrides.put(id.toString(), JSONObject().put("albumId", album)
                .put("anniversaryId", "a$id").put("deliveryPriority", id == 102).put("snapshot", child))
        }
        instanceOverrides.put("../99", JSONObject().put("snapshot", JSONObject()))
        val instanceRoot = JSONObject().put("photos", JSONArray())
            .put("perWidgetOverrides", instanceOverrides)
        val instanceSnapshot = WidgetSnapshotSupport.parseSnapshot(WidgetSnapshotSupport.sanitizeSnapshotJson(instanceRoot))
        assertTrue("Three widget instances have separate sanitized photo pools and anniversaries",
            instanceSnapshot.overrides.keys == setOf(101, 102, 103) &&
                instanceSnapshot.overrides[101]?.snapshot?.photos?.singleOrNull()?.id == "p101" &&
                instanceSnapshot.overrides[102]?.snapshot?.nearestAnniversaryTitle == "event102" &&
                instanceSnapshot.overrides[102]?.deliveryPriority == true &&
                instanceSnapshot.overrides[102]?.snapshot?.photos?.any { it.id == "delivery102" && it.albumId == "partner" } == true &&
                instanceSnapshot.overrides.values.all { it.snapshot.overrides.isEmpty() })
        val protectedRoot = WidgetSnapshotSupport.parseSnapshot(
            WidgetSnapshotSupport.sanitizeSnapshotJson(JSONObject(instanceRoot.toString()).put("privacyTextOnly", true)))
        assertTrue("Global privacy mode removes every instance photo", protectedRoot.overrides.values.all { it.snapshot.photos.isEmpty() })
        val remaining = WidgetSnapshotSupport.retainWidgetOverrides(
            WidgetSnapshotSupport.sanitizeSnapshotJson(instanceRoot).optJSONObject("perWidgetOverrides")!!,
            setOf(102, 103))
        val afterDelete = WidgetSnapshotSupport.parseSnapshot(WidgetSnapshotSupport.sanitizeSnapshotJson(
            JSONObject().put("perWidgetOverrides", remaining)))
        assertTrue("Removing one widget deletes only its own binding", afterDelete.overrides.keys == setOf(102, 103))
        val defaultRoot = WidgetSnapshotSupport.parseSnapshot(WidgetSnapshotSupport.sanitizeSnapshotJson(rawSnapshot))
        assertTrue("Unconfigured instances retain the global snapshot", defaultRoot.overrides.isEmpty() && defaultRoot.photos.size == 30)

        // 6. 离线纪念日提醒计算（公历 7/3/1/0 天 + 农历闰月平年回落）
        val remindersJson = JSONObject()
            .put("coupleLabel", "林栀 & 陆屿")
            .put(
                "anniversaries",
                JSONArray()
                    .put(
                        JSONObject()
                            .put("id", "solar_520")
                            .put("title", "在一起")
                            .put("date", "2022.05.20")
                            .put("repeatYearly", true)
                            .put("calendarType", "solar")
                            .put("isLeapMonth", false)
                            .put("leadDays", JSONArray().put(7).put(3).put(1).put(0))
                            .put("reminderEnabled", true),
                    )
                    .put(
                        JSONObject()
                            .put("id", "lunar_leap")
                            .put("title", "农历闰六月纪念")
                            .put("date", "2025.06.10")
                            .put("repeatYearly", true)
                            .put("calendarType", "lunar")
                            .put("isLeapMonth", true)
                            .put("leadDays", JSONArray().put(7).put(1).put(0))
                            .put("reminderEnabled", true),
                    )
                    .put(
                        JSONObject()
                            .put("id", "disabled_one")
                            .put("title", "关闭提醒")
                            .put("date", "2022.05.20")
                            .put("repeatYearly", true)
                            .put("calendarType", "solar")
                            .put("reminderEnabled", false),
                    ),
            )
        val due3DaysBefore = WidgetSnapshotSupport.evaluateDueReminders(
            remindersJson,
            LunarCalendarEngine.SolarDate(2026, 5, 17),
        )
        assertTrue(
            "Solar anniversary triggers at 3 days before and skips disabled items",
            due3DaysBefore.size == 1 &&
                due3DaysBefore.first().anniversaryId == "solar_520" &&
                due3DaysBefore.first().daysUntil == 3,
            "got=$due3DaysBefore",
        )

        // 2026 农历六月初十 = normal2026（闰六月平年回落），在当天触发 daysUntil == 0
        val dueLunarDay = WidgetSnapshotSupport.evaluateDueReminders(remindersJson, normal2026!!)
        assertTrue(
            "Lunar leap-month anniversary triggers on fallback regular month day 0",
            dueLunarDay.any { it.anniversaryId == "lunar_leap" && it.daysUntil == 0 && it.notificationBody.contains("按正同月计算") },
            "got=$dueLunarDay",
        )

        // 7. 整库备份与两阶段恢复对 rituals_state.json 的全兼容 + 旧包兼容 + 拒绝派生文件入包
        assertTrue(
            "Backup whitelist accepts rituals_state.json and rejects derived widget_snapshot.json",
            BackupArchiveEngine.isSafeArchiveEntryPath("rituals_state.json") &&
                !BackupArchiveEngine.isSafeArchiveEntryPath("widget_snapshot.json"),
        )

        val libJson = """{"schemaVersion":3,"albums":[],"anniversaries":[]}"""
        val ritualsJson = """{"schemaVersion":1,"widgetPreference":{"themeOverride":"tea_herb","privacyTextOnly":true}}"""

        // 7a. 含 rituals_state.json 备份与恢复
        val archiveWithRituals = File(dir, "with_rituals.withyou")
        FileOutputStream(archiveWithRituals).use { out ->
            BackupArchiveEngine.exportArchive(
                libraryBytes = libJson.toByteArray(StandardCharsets.UTF_8),
                memoriesBytes = null,
                ritualsBytes = ritualsJson.toByteArray(StandardCharsets.UTF_8),
                photoFiles = emptyList(),
                outputStream = out,
            )
        }
        val filesDir1 = File(dir, "live1").apply { mkdirs() }
        BackupArchiveEngine.commitRestoreArchive(
            archiveFile = archiveWithRituals,
            filesDir = filesDir1,
            sandboxDir = File(dir, "sandbox1"),
            rollbackDir = File(dir, "rollback1"),
            availableSpaceBytes = 128L * 1024L * 1024L,
            imageValidator = { true },
        )
        val restoredRituals = File(filesDir1, BackupArchiveEngine.ENTRY_RITUALS)
        assertTrue(
            "Backup with rituals_state.json restores exact rituals_state.json",
            restoredRituals.isFile && restoredRituals.readText(StandardCharsets.UTF_8) == ritualsJson,
        )

        // 7b. 旧版无 rituals_state.json 备份包向下兼容恢复
        val legacyArchive = File(dir, "legacy_no_rituals.withyou")
        FileOutputStream(legacyArchive).use { out ->
            BackupArchiveEngine.exportArchive(
                libraryBytes = libJson.toByteArray(StandardCharsets.UTF_8),
                memoriesBytes = null,
                ritualsBytes = null,
                photoFiles = emptyList(),
                outputStream = out,
            )
        }
        BackupArchiveEngine.commitRestoreArchive(
            archiveFile = legacyArchive,
            filesDir = filesDir1,
            sandboxDir = File(dir, "sandbox2"),
            rollbackDir = File(dir, "rollback2"),
            availableSpaceBytes = 128L * 1024L * 1024L,
            imageValidator = { true },
        )
        assertTrue(
            "Legacy backup without rituals_state.json restores cleanly without error",
            File(filesDir1, BackupArchiveEngine.ENTRY_LIBRARY).isFile && !restoredRituals.exists(),
        )

        println("V8.0 lunar & widget & backup compatibility matrix passed ($passed assertions)")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    $compileArgs = @(
        '-no-stdlib', '-no-reflect', '-classpath', $stdlib, '-d', $classesDir
    ) + $stubFiles + @($lunarSource, $widgetSupportSource, $errorClassifierSource, $parserSource, $backupPolicySource, $wye1CryptoSource, $backupEngineSource, (Join-Path (Split-Path $backupEngineSource) 'LanMigrationProgress.kt'), $backupSource, $testKt)
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler @compileArgs
    if ($LASTEXITCODE -ne 0) { throw 'Kotlin compilation failed' }

    & java -cp ($classesDir + ';' + $stdlib) V80LunarAndWidgetTest $temp
    if ($LASTEXITCODE -ne 0) { throw 'V8.0 lunar & widget test matrix failed' }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
