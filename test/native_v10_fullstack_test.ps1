$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$kotlinDir = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype'

$errorClassifierSource = Join-Path $kotlinDir 'ErrorClassifier.kt'
$libraryStateSource = Join-Path $kotlinDir 'LibraryStateDb.kt'
$hapticSource = Join-Path $kotlinDir 'HapticCompositionEngine.kt'
$visionMapperSource = Join-Path $kotlinDir 'VisionLabelMapper.kt'
$tokenizerSource = Join-Path $kotlinDir 'SearchIndexTokenizer.kt'
$lunarSource = Join-Path $kotlinDir 'LunarCalendarEngine.kt'
$widgetSupportSource = Join-Path $kotlinDir 'WidgetSnapshotSupport.kt'
$launchIntentSource = Join-Path $kotlinDir 'LaunchIntentParser.kt'
$cameraSource = Join-Path $kotlinDir 'OverlayCameraController.kt'
$backupPolicySource = Join-Path $kotlinDir 'BackupArchivePolicy.kt'
$vaultPrimitivesSource = Join-Path $kotlinDir 'VaultCryptoPrimitives.kt'

foreach ($src in @(
    $errorClassifierSource,
    $libraryStateSource,
    $hapticSource,
    $visionMapperSource,
    $tokenizerSource,
    $lunarSource,
    $widgetSupportSource,
    $launchIntentSource,
    $cameraSource,
    $backupPolicySource,
    $vaultPrimitivesSource
)) {
    if (!(Test-Path $src)) { throw "Required Kotlin source not found at $src" }
}

# 从真实 OverlayCameraController.kt 提取纯逻辑 OverlayCameraMath，避免编入整套 CameraX 依赖
$cameraRaw = Get-Content -Raw -Encoding UTF8 $cameraSource
$mathStart = $cameraRaw.IndexOf('object OverlayCameraMath {')
$mathEnd = $cameraRaw.IndexOf('/**', $mathStart)
if ($mathStart -lt 0 -or $mathEnd -lt 0) {
    throw 'Could not extract OverlayCameraMath from OverlayCameraController.kt'
}
$extractedCameraMath = $cameraRaw.Substring($mathStart, $mathEnd - $mathStart).Trim()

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

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v10-fullstack-native-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $extractedMathKt = Join-Path $temp 'ExtractedCameraMath.kt'
    $extractedMathSource = @"
package com.withyou.couple_photo_prototype

import kotlin.math.roundToInt

$extractedCameraMath
"@
    [IO.File]::WriteAllText($extractedMathKt, $extractedMathSource, [Text.UTF8Encoding]::new($false))

    $stubFiles = @()
    $stubMap = @{
        'StubOrgJson.kt' = @'
package org.json

class JSONException(message: String) : Exception(message)

class JSONObject {
    companion object { val NULL: Any = Any() }
    private val map = LinkedHashMap<String, Any?>()
    fun put(key: String, value: Any?): JSONObject { if (value == null) map.remove(key) else map[key] = value; return this }
    fun has(key: String): Boolean = map.containsKey(key)
    fun keys(): MutableIterator<String> = map.keys.iterator()
    fun optBoolean(key: String, fallback: Boolean = false): Boolean = when (val v = map[key]) {
        is Boolean -> v
        is String -> when {
            v.equals("true", ignoreCase = true) -> true
            v.equals("false", ignoreCase = true) -> false
            else -> fallback
        }
        else -> fallback
    }
    fun isNull(key: String): Boolean = !map.containsKey(key) || map[key] == null || map[key] === NULL
    fun optString(key: String, fallback: String = ""): String = map[key]?.takeIf { it !== NULL }?.toString() ?: fallback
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
    fun optJSONObject(key: String): JSONObject? = map[key] as? JSONObject
    fun optJSONArray(key: String): JSONArray? = map[key] as? JSONArray
}

class JSONArray {
    private val list = ArrayList<Any?>()
    fun length(): Int = list.size
    fun put(value: Any?): JSONArray { list.add(value); return this }
    fun optJSONObject(index: Int): JSONObject? = list.getOrNull(index) as? JSONObject
    fun optInt(index: Int, fallback: Int = 0): Int = (list.getOrNull(index) as? Number)?.toInt() ?: fallback
}
'@
        'StubAndroidCore.kt' = @'
package android

object Manifest {
    object permission {
        const val VIBRATE = "android.permission.VIBRATE"
    }
}
'@
        'StubAndroidSystem.kt' = @'
package android.system

object OsConstants {
    const val ENOSPC = 28
    const val EACCES = 13
    const val EPERM = 1
}

class ErrnoException(functionName: String, val errno: Int, cause: Throwable? = null) :
    Exception("$functionName failed: errno=$errno", cause)
'@
        'StubAndroidSqlite.kt' = @'
package android.database

import java.io.Closeable

interface Cursor : Closeable {
    fun moveToFirst(): Boolean
    fun moveToNext(): Boolean
    fun getString(columnIndex: Int): String?
    fun getInt(columnIndex: Int): Int
    fun getLong(columnIndex: Int): Long
}
'@
        'StubAndroidSqliteDb.kt' = @'
package android.database.sqlite

import android.content.ContentValues
import android.content.Context
import android.database.Cursor

class SQLiteFullException(message: String = "disk full") : RuntimeException(message)

class SQLiteDatabase {
    companion object {
        const val CONFLICT_REPLACE = 5
    }
    fun enableWriteAheadLogging(): Boolean = true
    @Suppress("UNUSED_PARAMETER") fun execSQL(sql: String) {}
    @Suppress("UNUSED_PARAMETER") fun rawQuery(sql: String, selectionArgs: Array<String>?): Cursor = object : Cursor {
        override fun moveToFirst() = false
        override fun moveToNext() = false
        override fun getString(columnIndex: Int): String? = null
        override fun getInt(columnIndex: Int) = 0
        override fun getLong(columnIndex: Int) = 0L
        override fun close() {}
    }
    @Suppress("UNUSED_PARAMETER") fun insertWithOnConflict(table: String, nullColumnHack: String?, values: ContentValues, conflictAlgorithm: Int): Long = 1L
    @Suppress("UNUSED_PARAMETER") fun delete(table: String, whereClause: String?, whereArgs: Array<String>?): Int = 0
    fun beginTransactionNonExclusive() {}
    fun setTransactionSuccessful() {}
    fun endTransaction() {}
}

abstract class SQLiteOpenHelper(
    @Suppress("UNUSED_PARAMETER") context: Context?,
    @Suppress("UNUSED_PARAMETER") name: String?,
    @Suppress("UNUSED_PARAMETER") factory: Any?,
    @Suppress("UNUSED_PARAMETER") version: Int,
) {
    val writableDatabase: SQLiteDatabase = SQLiteDatabase()
    val readableDatabase: SQLiteDatabase = SQLiteDatabase()
    open fun onConfigure(db: SQLiteDatabase) {}
    abstract fun onCreate(db: SQLiteDatabase)
    abstract fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int)
    open fun close() {}
}
'@
        'StubAndroidContent.kt' = @'
package android.content

import android.net.Uri
import java.io.File

class ContentValues {
    private val map = LinkedHashMap<String, Any?>()
    fun put(key: String, value: String?) { map[key] = value }
    fun put(key: String, value: Int) { map[key] = value }
    fun put(key: String, value: Long) { map[key] = value }
}

class ContentResolver

class ClipData(private val uris: List<Uri>) {
    class Item(val uri: Uri?)
    val itemCount: Int get() = uris.size
    fun getItemAt(index: Int): Item? = uris.getOrNull(index)?.let { Item(it) }
}

class Intent(var action: String? = null) {
    companion object {
        const val ACTION_SEND = "android.intent.action.SEND"
        const val ACTION_SEND_MULTIPLE = "android.intent.action.SEND_MULTIPLE"
        const val EXTRA_STREAM = "android.intent.extra.STREAM"
    }
    var type: String? = null
    var clipData: ClipData? = null
    private val extras = HashMap<String, Any?>()

    fun putExtra(name: String, value: Any?): Intent { extras[name] = value; return this }
    fun getStringExtra(name: String): String? = extras[name] as? String
    fun getBooleanExtra(name: String, defaultValue: Boolean): Boolean = (extras[name] as? Boolean) ?: defaultValue
    @Suppress("UNCHECKED_CAST", "UNUSED_PARAMETER")
    fun <T> getParcelableExtra(name: String, clazz: Class<T>): T? = extras[name] as? T
    @Suppress("UNCHECKED_CAST")
    fun <T> getParcelableExtra(name: String): T? = extras[name] as? T
    @Suppress("UNCHECKED_CAST", "UNUSED_PARAMETER")
    fun <T> getParcelableArrayListExtra(name: String, clazz: Class<T>): ArrayList<T>? = extras[name] as? ArrayList<T>
    @Suppress("UNCHECKED_CAST")
    fun <T> getParcelableArrayListExtra(name: String): ArrayList<T>? = extras[name] as? ArrayList<T>
    fun removeExtra(name: String) { extras.remove(name) }
}

open class Context {
    companion object {
        const val VIBRATOR_SERVICE = "vibrator"
        const val VIBRATOR_MANAGER_SERVICE = "vibrator_manager"
    }
    open val applicationContext: Context get() = this
    open val contentResolver: ContentResolver = ContentResolver()
    @Suppress("UNUSED_PARAMETER") open fun getSystemService(name: String): Any? = null
    @Suppress("UNUSED_PARAMETER") open fun checkSelfPermission(permission: String): Int = 0
    @Suppress("UNUSED_PARAMETER") open fun getDatabasePath(name: String): File = File(name)
    @Suppress("UNUSED_PARAMETER") open fun deleteDatabase(name: String): Boolean = true
}
'@
        'StubAndroidPmUriProviderViewOs.kt' = @'
package android.content.pm
object PackageManager { const val PERMISSION_GRANTED = 0 }
'@
        'StubAndroidUri.kt' = @'
package android.net
class Uri(private val raw: String) {
    override fun toString(): String = raw
}
'@
        'StubAndroidProvider.kt' = @'
package android.provider
import android.content.ContentResolver
object Settings {
    object System {
        const val HAPTIC_FEEDBACK_ENABLED = "haptic_feedback_enabled"
        @Suppress("UNUSED_PARAMETER")
        fun getInt(cr: ContentResolver, name: String, def: Int): Int = def
    }
}
'@
        'StubAndroidView.kt' = @'
package android.view
object HapticFeedbackConstants {
    const val LONG_PRESS = 0
    const val KEYBOARD_TAP = 3
    const val CLOCK_TICK = 4
}
open class View {
    @Suppress("UNUSED_PARAMETER") open fun performHapticFeedback(feedbackConstant: Int): Boolean = true
}
'@
        'StubAndroidOs.kt' = @'
package android.os

object Build {
    object VERSION { const val SDK_INT = 34 }
    object VERSION_CODES {
        const val O = 26
        const val R = 30
        const val S = 31
        const val TIRAMISU = 33
    }
}

object SystemClock {
    fun elapsedRealtime(): Long = System.nanoTime() / 1_000_000L
}

class VibrationAttributes private constructor() {
    companion object { const val USAGE_TOUCH = 18 }
    class Builder {
        @Suppress("UNUSED_PARAMETER") fun setUsage(usage: Int): Builder = this
        fun build(): VibrationAttributes = VibrationAttributes()
    }
}

class VibrationEffect {
    companion object {
        const val DEFAULT_AMPLITUDE = -1
        fun startComposition(): Composition = Composition()
        @Suppress("UNUSED_PARAMETER") fun createOneShot(ms: Long, amp: Int): VibrationEffect = VibrationEffect()
        @Suppress("UNUSED_PARAMETER") fun createWaveform(timings: LongArray, amps: IntArray, repeat: Int): VibrationEffect = VibrationEffect()
        @Suppress("UNUSED_PARAMETER") fun createWaveform(timings: LongArray, repeat: Int): VibrationEffect = VibrationEffect()
    }
    class Composition {
        companion object {
            const val PRIMITIVE_CLICK = 1
            const val PRIMITIVE_QUICK_RISE = 4
            const val PRIMITIVE_SLOW_RISE = 5
            const val PRIMITIVE_QUICK_FALL = 6
            const val PRIMITIVE_TICK = 7
            const val PRIMITIVE_LOW_TICK = 8
            const val PRIMITIVE_THUD = 2
        }
        @Suppress("UNUSED_PARAMETER") fun addPrimitive(id: Int, scale: Float, delay: Int): Composition = this
        fun compose(): VibrationEffect = VibrationEffect()
    }
}

open class Vibrator {
    fun hasVibrator(): Boolean = true
    fun hasAmplitudeControl(): Boolean = true
    @Suppress("UNUSED_PARAMETER") fun areAllPrimitivesSupported(vararg ids: Int): Boolean = true
    @Suppress("UNUSED_PARAMETER") fun vibrate(effect: VibrationEffect) {}
    @Suppress("UNUSED_PARAMETER") fun vibrate(effect: VibrationEffect, attrs: VibrationAttributes) {}
}

class VibratorManager {
    val defaultVibrator: Vibrator = Vibrator()
}
'@
        'StubWidgetProviderConstants.kt' = @'
package com.withyou.couple_photo_prototype

object BaseWithYouAppWidgetProvider {
    const val EXTRA_DEEPLINK = "withyou_deeplink"
    const val EXTRA_TAB = "withyou_tab"
    const val EXTRA_ALBUM_ID = "withyou_album_id"
    const val EXTRA_PHOTO_ID = "withyou_photo_id"
}
'@
    }
    foreach ($entry in $stubMap.GetEnumerator()) {
        $p = Join-Path $temp $entry.Key
        [IO.File]::WriteAllText($p, $entry.Value, [Text.UTF8Encoding]::new($false))
        $stubFiles += $p
    }

    $testKt = Join-Path $temp 'V10FullstackNativeTest.kt'
    $testSource = @'
import android.content.Intent
import android.net.Uri
import com.withyou.couple_photo_prototype.BackupArchivePolicy
import com.withyou.couple_photo_prototype.BaseWithYouAppWidgetProvider
import com.withyou.couple_photo_prototype.HapticCueCatalog
import com.withyou.couple_photo_prototype.HapticThrottleGate
import com.withyou.couple_photo_prototype.LaunchIntentParser
import com.withyou.couple_photo_prototype.LaunchIntentRules
import com.withyou.couple_photo_prototype.LibraryStateWalSpec
import com.withyou.couple_photo_prototype.OverlayCameraMath
import com.withyou.couple_photo_prototype.SearchIndexTokenizer
import com.withyou.couple_photo_prototype.SearchIndexTokenizer.SearchDocumentInput
import com.withyou.couple_photo_prototype.VaultCryptoPrimitives
import com.withyou.couple_photo_prototype.VisionLabelMapper
import com.withyou.couple_photo_prototype.VisionLabelMapper.FaceBox
import com.withyou.couple_photo_prototype.WidgetSnapshotSupport
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.nio.charset.StandardCharsets
import javax.crypto.AEADBadTagException
import kotlin.math.abs

object V10FullstackNativeTest {
    @JvmStatic
    fun main(args: Array<String>) {
        val repoRoot = File(args[0])
        var passed = 0
        fun assertTrue(name: String, condition: Boolean, detail: String = "") {
            if (!condition) throw AssertionError("FAILED [$name]: $detail")
            passed++
            println("[PASS] $name")
        }

        // =====================================================================
        // 1. SQLite WAL 增量状态底座规格与完整性仲裁
        // =====================================================================
        run {
            val tableSql = LibraryStateWalSpec.createDocumentsTableSql()
            assertTrue(
                "WAL schema defines state_documents with content_sha256, byte_length, revision, updated_at_ms",
                tableSql.contains("CREATE TABLE IF NOT EXISTS state_documents") &&
                    tableSql.contains("content_sha256 TEXT NOT NULL") &&
                    tableSql.contains("revision INTEGER NOT NULL"),
            )

            val docJson = """{"schemaVersion":3,"albums":[{"albumId":"a1","title":"夏日海边"}]}"""
            val sha = LibraryStateWalSpec.computeSha256Hex(docJson)
            assertTrue(
                "WAL integrity check passes valid SHA-256 and rejects tampered JSON/hash",
                sha.length == 64 &&
                    LibraryStateWalSpec.verifyDocumentIntegrity(docJson, sha) &&
                    !LibraryStateWalSpec.verifyDocumentIntegrity(docJson + " ", sha) &&
                    !LibraryStateWalSpec.verifyDocumentIntegrity("not-json", LibraryStateWalSpec.computeSha256Hex("not-json")),
            )

            // 正常命中 WAL
            val walHit = LibraryStateWalSpec.selectPreferredContent(
                walContent = docJson,
                walSha256 = sha,
                walUpdatedAtMs = 10_000L,
                jsonContent = docJson,
                jsonValid = true,
                jsonLastModifiedMs = 10_200L,
            )
            assertTrue(
                "WAL read hits SQLITE_WAL when valid and up-to-date",
                walHit.source == LibraryStateWalSpec.ReadSource.SQLITE_WAL &&
                    walHit.content == docJson &&
                    !walHit.needsWalBackfill &&
                    !walHit.walCorrupted,
            )

            // 磁盘 JSON 明显更新（如外部/整库恢复替换）-> 回退 JSON 并标记回灌
            val newerJson = """{"schemaVersion":3,"albums":[{"albumId":"a2","title":"恢复后"}]}"""
            val restoredDecision = LibraryStateWalSpec.selectPreferredContent(
                walContent = docJson,
                walSha256 = sha,
                walUpdatedAtMs = 10_000L,
                jsonContent = newerJson,
                jsonValid = true,
                jsonLastModifiedMs = 15_000L,
            )
            assertTrue(
                "Newer disk JSON overrides stale WAL and triggers WAL backfill",
                restoredDecision.source == LibraryStateWalSpec.ReadSource.JSON_PRIMARY &&
                    restoredDecision.content == newerJson &&
                    restoredDecision.needsWalBackfill,
            )

            // WAL 受损自动无感降级回退 JSON
            val corruptWalDecision = LibraryStateWalSpec.selectPreferredContent(
                walContent = docJson,
                walSha256 = "0000deadbeef",
                walUpdatedAtMs = 20_000L,
                jsonContent = docJson,
                jsonValid = true,
                jsonLastModifiedMs = 10_000L,
            )
            assertTrue(
                "Corrupted WAL falls back gracefully to healthy JSON and schedules repair",
                corruptWalDecision.source == LibraryStateWalSpec.ReadSource.JSON_PRIMARY &&
                    corruptWalDecision.walCorrupted &&
                    corruptWalDecision.needsWalBackfill,
            )

            // 磁盘 JSON 损坏或缺失时由健康 WAL 挽救
            val rescueDecision = LibraryStateWalSpec.selectPreferredContent(
                walContent = docJson,
                walSha256 = sha,
                walUpdatedAtMs = 20_000L,
                jsonContent = "{broken",
                jsonValid = false,
                jsonLastModifiedMs = 25_000L,
            )
            assertTrue(
                "Healthy WAL rescues corrupted/missing disk JSON",
                rescueDecision.source == LibraryStateWalSpec.ReadSource.SQLITE_WAL &&
                    rescueDecision.content == docJson,
            )
        }

        // =====================================================================
        // 2. 旗舰 X 轴线性马达词典（12 个 cue）与 42ms 防黏连棘轮节流
        // =====================================================================
        run {
            val expectedCues = setOf(
                "light_tap", "glass_switch", "magnetic_snap", "sparkle_charge", "polaroid_drop",
                "pre_detent_tension", "detent_snap", "boundary_thud", "paper_flip",
                "wax_crack", "brass_stamp", "crown_tick",
            )
            assertTrue(
                "HapticCueCatalog exposes all 12 cues with valid primitives and fallback waveforms",
                HapticCueCatalog.ALL_CUE_NAMES == expectedCues &&
                    expectedCues.all { name ->
                        val spec = HapticCueCatalog.specFor(name)
                        spec != null && spec.primitives.isNotEmpty() &&
                            spec.fallback.timings.size == spec.fallback.amplitudes.size &&
                            spec.fallback.timings.isNotEmpty()
                    } &&
                    HapticCueCatalog.specFor("unknown_cue") == null,
            )

            val detent = HapticCueCatalog.specFor("detent_snap")!!
            assertTrue(
                "detent_snap uses dual-pulse TICK + 12ms + CLICK with 42ms ratchet throttle",
                detent.primitives.size == 2 &&
                    detent.primitives[0].kind == HapticCueCatalog.PrimitiveKind.TICK &&
                    detent.primitives[0].delayMs == 0 &&
                    detent.primitives[1].kind == HapticCueCatalog.PrimitiveKind.CLICK &&
                    detent.primitives[1].delayMs == 12 &&
                    detent.minIntervalMs == 42L,
                "detent=$detent",
            )

            val wax = HapticCueCatalog.specFor("wax_crack")!!
            val brass = HapticCueCatalog.specFor("brass_stamp")!!
            assertTrue(
                "wax_crack has 4-stage composition and brass_stamp has THUD + CLICK",
                wax.primitives.size == 4 &&
                    brass.primitives.size == 2 &&
                    brass.primitives[0].kind == HapticCueCatalog.PrimitiveKind.THUD &&
                    brass.primitives[1].kind == HapticCueCatalog.PrimitiveKind.CLICK,
            )

            val gate = HapticThrottleGate()
            val lightTap = HapticCueCatalog.specFor("light_tap")!!
            assertTrue(
                "HapticThrottleGate blocks detent_snap within 41ms and allows at 42ms",
                gate.shouldAllow(detent, 1000L) &&
                    !gate.shouldAllow(detent, 1020L) &&
                    !gate.shouldAllow(detent, 1041L) &&
                    gate.shouldAllow(detent, 1042L) &&
                    !gate.shouldAllow(detent, 1083L) &&
                    gate.shouldAllow(detent, 1084L) &&
                    gate.shouldAllow(lightTap, 1000L) &&
                    gate.shouldAllow(lightTap, 1000L),
            )
        }

        // =====================================================================
        // 3. 端侧 AI 人脸构图焦点归一化算法
        // =====================================================================
        run {
            assertTrue(
                "computeFaceFocusAnchor returns null on empty faces or invalid dimensions",
                VisionLabelMapper.computeFaceFocusAnchor(emptyList(), 1000, 1000) == null &&
                    VisionLabelMapper.computeFaceFocusAnchor(listOf(FaceBox(0, 0, 100, 100)), 0, 1000) == null &&
                    VisionLabelMapper.computeFaceFocusAnchor(listOf(FaceBox(100, 100, 100, 200)), 1000, 1000) == null,
            )

            val centered = VisionLabelMapper.computeFaceFocusAnchor(
                listOf(FaceBox(300, 300, 700, 700)),
                imageWidth = 1000,
                imageHeight = 1000,
            )!!
            assertTrue(
                "Centered face yields focusX=0.0 and slightly upward focusY for headroom",
                abs(centered.focusX - 0.0) < 0.001 &&
                    centered.focusY < 0.0 &&
                    abs(centered.focusY - (-0.096)) < 0.001,
                "centered=$centered",
            )

            // 双人合照：左脸 [100..300, 200..500] + 右脸 [500..700, 220..520] -> 联合 [100..700, 200..520]
            val couple = VisionLabelMapper.computeFaceFocusAnchor(
                listOf(FaceBox(100, 200, 300, 500), FaceBox(500, 220, 700, 520)),
                imageWidth = 1000,
                imageHeight = 1000,
            )!!
            assertTrue(
                "Couple union bounding box centers horizontally between both faces and stays within [-1, 1]",
                abs(couple.focusX - (-0.2)) < 0.001 &&
                    couple.focusY in -1.0..1.0 &&
                    couple.focusY < -0.25,
                "couple=$couple",
            )

            // 极端越界坐标钳制
            val extreme = VisionLabelMapper.computeFaceFocusAnchor(
                listOf(FaceBox(-50, -30, 20, 40)),
                imageWidth = 100,
                imageHeight = 100,
            )!!
            assertTrue(
                "Out-of-bounds face box clamps safely within [-1.0, 1.0]",
                extreme.focusX in -1.0..1.0 && extreme.focusY in -1.0..1.0,
                "extreme=$extreme",
            )
        }

        // =====================================================================
        // 4. 全离线拼音与首字母搜索分词
        // =====================================================================
        run {
            val daliFts = SearchIndexTokenizer.tokenizeForIndexWithPinyin("大理洱海")
            assertTrue(
                "Pinyin FTS tokens cover 2-gram, full pinyin, and initials for 大理洱海",
                daliFts.contains("大理") &&
                    daliFts.contains("洱海") &&
                    daliFts.contains("dali") &&
                    daliFts.contains("erhai") &&
                    daliFts.contains("dalierhai") &&
                    daliFts.contains("dl") &&
                    daliFts.contains("eh") &&
                    daliFts.contains("dleh"),
                "daliFts=$daliFts",
            )

            val polyphoneFts = SearchIndexTokenizer.tokenizeForIndexWithPinyin("重庆 厦门")
            assertTrue(
                "Polyphone cities support chongqing/cq and xiamen/xm",
                polyphoneFts.contains("chongqing") &&
                    polyphoneFts.contains("cq") &&
                    polyphoneFts.contains("xiamen") &&
                    polyphoneFts.contains("xm"),
                "polyphoneFts=$polyphoneFts",
            )

            val doc = SearchDocumentInput(
                photoId = "p1",
                albumId = "a1",
                dateLabel = "2026.05.20",
                takenAtMs = 1779206400000L,
                caption = "一起看海边日落",
                location = "青岛栈桥",
                weatherTag = "晴朗微风",
                whispersText = "那天风很温柔",
                autoTagsText = "山海风景 海边 日落",
                faceCount = 2,
                sha256 = "abc",
                dHash = "def",
            )
            val blob = SearchIndexTokenizer.buildSearchBlob(doc)
            assertTrue(
                "Search blob preserves raw Chinese fields and appends pinyin/initials for PLAIN/LIKE fallback",
                blob.contains("一起看海边日落") &&
                    blob.contains("青岛栈桥") &&
                    blob.contains("haibian") &&
                    blob.contains("riluo") &&
                    blob.contains("qingdao") &&
                    blob.contains("qd") &&
                    blob.contains("hb"),
            )

            assertTrue(
                "resolveMatchedField attributes pinyin and initial matches to exact fields",
                SearchIndexTokenizer.resolveMatchedField("qingdao", doc.caption, doc.location, doc.weatherTag, doc.whispersText, doc.autoTagsText, doc.dateLabel) == SearchIndexTokenizer.FIELD_LOCATION &&
                    SearchIndexTokenizer.resolveMatchedField("qd", doc.caption, doc.location, doc.weatherTag, doc.whispersText, doc.autoTagsText, doc.dateLabel) == SearchIndexTokenizer.FIELD_LOCATION &&
                    SearchIndexTokenizer.resolveMatchedField("riluo", doc.caption, doc.location, doc.weatherTag, doc.whispersText, doc.autoTagsText, doc.dateLabel) == SearchIndexTokenizer.FIELD_CAPTION &&
                    SearchIndexTokenizer.resolveMatchedField("wenrou", doc.caption, doc.location, doc.weatherTag, doc.whispersText, doc.autoTagsText, doc.dateLabel) == SearchIndexTokenizer.FIELD_WHISPERS,
            )
        }

        // =====================================================================
        // 5. 桌面小组件人脸焦点裁切与快照保留
        // =====================================================================
        run {
            // 竖图 1000x2000 铺满 400x400 框 -> drawW=400, drawH=800, overflowY=400
            val centerCrop = WidgetSnapshotSupport.computeFocalCropRect(1000f, 2000f, 10f, 20f, 410f, 420f, 0f, 0f)
            val topFocusCrop = WidgetSnapshotSupport.computeFocalCropRect(1000f, 2000f, 10f, 20f, 410f, 420f, 0f, -1f)
            val bottomFocusCrop = WidgetSnapshotSupport.computeFocalCropRect(1000f, 2000f, 10f, 20f, 410f, 420f, 0f, 1f)
            assertTrue(
                "Widget focal crop shifts draw rect without exposing gaps and preserves center-crop for (0,0)",
                abs(centerCrop[1] - (-180f)) < 0.01f &&
                    abs(topFocusCrop[1] - 20f) < 0.01f &&
                    abs(bottomFocusCrop[3] - 420f) < 0.01f &&
                    topFocusCrop[0] <= 10f && topFocusCrop[2] >= 410f &&
                    topFocusCrop[1] <= 20f && topFocusCrop[3] >= 420f,
                "center=${centerCrop.toList()}, top=${topFocusCrop.toList()}, bottom=${bottomFocusCrop.toList()}",
            )

            val snapJson = JSONObject().apply {
                put("coupleLabel", "我 & 你")
                put(
                    "photos",
                    JSONArray().apply {
                        put(
                            JSONObject().apply {
                                put("id", "p1")
                                put("albumId", "a1")
                                put("path", "/data/files/user_photos/a.photo")
                                put("focusX", 0.35)
                                put("focusY", -1.8) // 应钳制到 -1.0
                                put("widgetDelivery", true)
                            },
                        )
                    },
                )
            }
            val parsed = WidgetSnapshotSupport.parseSnapshot(WidgetSnapshotSupport.sanitizeSnapshotJson(snapJson))
            assertTrue(
                "Widget snapshot sanitizer preserves and clamps focusX/focusY into [-1, 1]",
                parsed.photos.size == 1 &&
                    abs((parsed.photos[0].focusX ?: 99f) - 0.35f) < 0.001f &&
                    abs((parsed.photos[0].focusY ?: 99f) - (-1.0f)) < 0.001f,
            )
            assertTrue(
                "Widget snapshot sanitizer preserves delivery flag",
                parsed.photos.single().widgetDelivery,
            )
        }

        // =====================================================================
        // 6. 相机变焦与曝光补偿安全范围钳制
        // =====================================================================
        run {
            assertTrue(
                "OverlayCameraMath clamps zoom ratio safely across bounds and invalid floats",
                abs(OverlayCameraMath.clampZoomRatio(2.0f, 0.5f, 8.0f) - 2.0f) < 0.0001f &&
                    abs(OverlayCameraMath.clampZoomRatio(99.0f, 0.5f, 8.0f) - 8.0f) < 0.0001f &&
                    abs(OverlayCameraMath.clampZoomRatio(0.1f, 0.5f, 8.0f) - 0.5f) < 0.0001f &&
                    abs(OverlayCameraMath.clampZoomRatio(Float.NaN, 0.5f, 8.0f) - 0.5f) < 0.0001f &&
                    abs(OverlayCameraMath.clampZoomRatio(-3.0f, 1.0f, 4.0f) - 1.0f) < 0.0001f,
            )

            assertTrue(
                "OverlayCameraMath converts and clamps EV compensation safely",
                OverlayCameraMath.evToExposureIndex(1.0, 0.25, -12, 12) == 4 &&
                    OverlayCameraMath.evToExposureIndex(-5.0, 0.25, -12, 12) == -12 &&
                    OverlayCameraMath.evToExposureIndex(10.0, 0.25, -12, 12) == 12 &&
                    OverlayCameraMath.evToExposureIndex(Double.NaN, 0.25, -12, 12) == 0 &&
                    OverlayCameraMath.evToExposureIndex(1.0, 0.0, -12, 12) == 0 &&
                    abs(OverlayCameraMath.exposureIndexToEv(-6, 0.25) - (-1.5)) < 0.001,
            )
        }

        // =====================================================================
        // 7. 系统分享收图 / App Shortcuts / 小组件 Deep-link 解析与广色域模式
        // =====================================================================
        run {
            val shortcutIntent = Intent(LaunchIntentRules.ACTION_SHORTCUT_PRIVATE_VAULT)
            val shortcutPayload = LaunchIntentParser.extract(shortcutIntent)
            assertTrue(
                "Parses App Shortcut action to standardized shortcut payload",
                shortcutPayload != null &&
                    shortcutPayload["type"] == "shortcut" &&
                    shortcutPayload["shortcut"] == "private_vault",
            )

            val multiShare = Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                type = "image/*"
                putExtra(
                    Intent.EXTRA_STREAM,
                    arrayListOf(
                        Uri("content://media/external/images/media/101"),
                        Uri("content://media/external/images/media/102"),
                        Uri("file:///storage/emulated/0/DCIM/Camera/IMG_20261206.jpg"),
                        Uri("https://evil.example.com/tracker.jpg"), // 网络 URI 必须拦截
                        Uri("file:///data/user/0/com.withyou.couple_photo_prototype/files/user_photos/op1.0.photo"), // 本应用沙盒必须拦截
                        Uri("file:///data/data/com.withyou.couple_photo_prototype/databases/withyou_state_wal.db"), // /data/data 沙盒必须拦截
                        Uri("file:///data/user_de/0/com.withyou.couple_photo_prototype/shared_prefs/p.xml"), // /data/user_de 必须拦截
                        Uri("content://com.withyou.couple_photo_prototype.fileprovider/shared/export.jpg"), // 自引用 FileProvider 必须拦截
                        Uri("file:///storage/emulated/0/DCIM/%2fprivate_vault%2fsecret.jpg"), // 单重 URL 编码暗室路径必须拦截
                        Uri("file:///storage/emulated/0/DCIM/%252e%252e/%252e%252e/data/user/0/app/a.jpg"), // 双重 URL 编码穿越必须拦截
                        Uri("content://media/external/images/media/103%00.jpg"), // %00 空字节必须拦截
                        Uri("file:///storage/emulated/0/DCIM/a\u0000b.jpg"), // \u0000 空字节必须拦截
                        Uri("file:///storage/emulated/0/DCIM/a%5cb.jpg"), // %5c 反斜杠必须拦截
                        Uri("file:///storage/emulated/0/DCIM/a\\b.jpg"), // 字面反斜杠必须拦截
                        Uri("file:///storage/emulated/0/Download/leaked.wyvm?ver=1"), // 带 query 暗室密文后缀必须拦截
                        Uri("content://media/external/images/media/../escape.jpg"), // 路径穿越必须拦截
                    ),
                )
            }
            val sharePayload = LaunchIntentParser.extract(multiShare)
            val uris = sharePayload?.get("uris") as? List<*>
            assertTrue(
                "ACTION_SEND_MULTIPLE accepts safe media URIs and blocks all sandbox/FileProvider/encoded/null-byte/vault vectors",
                sharePayload != null &&
                    sharePayload["type"] == "share_images" &&
                    uris == listOf(
                        "content://media/external/images/media/101",
                        "content://media/external/images/media/102",
                        "file:///storage/emulated/0/DCIM/Camera/IMG_20261206.jpg",
                    ),
                "sharePayload=$sharePayload",
            )

            // 显式逐项校验 P1-3 红队对抗向量
            val blockedVectors = listOf(
                "file:///data/user/0/com.withyou.couple_photo_prototype/files/library_state.json",
                "file:///data/data/com.withyou.couple_photo_prototype/files/vault_header.json",
                "file:///data/user_de/0/com.withyou.couple_photo_prototype/files/a.jpg",
                "file:///data/local/tmp/leak.jpg",
                "file://localhost/data/user/0/com.withyou.couple_photo_prototype/a.jpg",
                "file://evilhost/share/a.jpg",
                "content://com.withyou.couple_photo_prototype.fileprovider/cache/temp.jpg",
                "content://COM.WITHYOU.COUPLE_PHOTO_PROTOTYPE.fileprovider/files/a.jpg",
                "content://media/external/images/%2fprivate_vault%2fa.jpg",
                "content://media/external/images/%252fprivate_vault%252fa.jpg",
                "file:///sdcard/%252e%252e/data/user/0/x.jpg",
                "content://media/external/images/1%255c2.jpg",
                "content://media/external/images/1%2500.jpg",
                "file:///sdcard/DCIM/backup.withyou#frag",
            )
            assertTrue(
                "isSafeSharedImageUri rejects all 14 red-team Confused Deputy & double-encoding vectors",
                blockedVectors.all { !LaunchIntentRules.isSafeSharedImageUri(it) },
                "leaked=${blockedVectors.filter { LaunchIntentRules.isSafeSharedImageUri(it) }}",
            )

            val widgetIntent = Intent("com.withyou.couple_photo_prototype.WIDGET_OPEN_4x2_7").apply {
                putExtra(BaseWithYouAppWidgetProvider.EXTRA_DEEPLINK, true)
                putExtra(BaseWithYouAppWidgetProvider.EXTRA_TAB, "albums")
                putExtra(BaseWithYouAppWidgetProvider.EXTRA_ALBUM_ID, "alb_summer")
                putExtra(BaseWithYouAppWidgetProvider.EXTRA_PHOTO_ID, "photo_42")
            }
            val widgetPayload = LaunchIntentParser.extract(widgetIntent)
            assertTrue(
                "Parses widget photo deep-link with albumId and photoId",
                widgetPayload != null &&
                    widgetPayload["type"] == "widget_deeplink" &&
                    widgetPayload["tab"] == "albums" &&
                    widgetPayload["albumId"] == "alb_summer" &&
                    widgetPayload["photoId"] == "photo_42",
            )

            assertTrue(
                "Color mode normalization handles hdr/wide/p3/default cleanly",
                LaunchIntentRules.normalizeColorMode("hdr") == "hdr" &&
                    LaunchIntentRules.normalizeColorMode("Display_P3") == "wide" &&
                    LaunchIntentRules.normalizeColorMode("unknown") == "default",
            )
        }

        // =====================================================================
        // 8. 拆骨协作者（BackupArchivePolicy & VaultCryptoPrimitives）+ 离线合规静态核验
        // =====================================================================
        run {
            assertTrue(
                "BackupArchivePolicy enforces whitelist, blocks Zip Slip, and checks space budget",
                BackupArchivePolicy.isSafeArchiveEntryPath("library_state.json") &&
                    BackupArchivePolicy.isSafeArchiveEntryPath("user_photos/op1.0.photo") &&
                    !BackupArchivePolicy.isSafeArchiveEntryPath("../evil.json") &&
                    !BackupArchivePolicy.isSafeArchiveEntryPath("user_photos/../../escape.photo") &&
                    BackupArchivePolicy.hasSufficientRestoreSpace(100L * 1024 * 1024, 20L * 1024 * 1024) &&
                    !BackupArchivePolicy.hasSufficientRestoreSpace(10L * 1024 * 1024, 20L * 1024 * 1024),
            )

            val rawBytes = "WithYou-V10-Policy-Test".toByteArray(StandardCharsets.UTF_8)
            val b64 = BackupArchivePolicy.base64Encode(rawBytes)
            val nonce0 = BackupArchivePolicy.deriveChunkNonce(ByteArray(12) { 0x11 }, 0)
            val nonce1 = BackupArchivePolicy.deriveChunkNonce(ByteArray(12) { 0x11 }, 1)
            assertTrue(
                "BackupArchivePolicy Base64 round-trip and distinct chunk nonces work",
                BackupArchivePolicy.base64Decode(b64).contentEquals(rawBytes) &&
                    !nonce0.contentEquals(nonce1),
            )

            val salt = VaultCryptoPrimitives.randomBytes(16)
            val kek = VaultCryptoPrimitives.derivePinKek("246810", salt, iterations = 2_000)
            val iv = VaultCryptoPrimitives.randomBytes(12)
            val aad = "v10-aad".toByteArray(StandardCharsets.UTF_8)
            val plain = "TopSecretCoupleMemory".toByteArray(StandardCharsets.UTF_8)
            val cipher = VaultCryptoPrimitives.aesGcmEncrypt(kek, iv, plain, aad)
            val decrypted = VaultCryptoPrimitives.aesGcmDecrypt(kek, iv, cipher, aad)
            var badAadRejected = false
            try {
                VaultCryptoPrimitives.aesGcmDecrypt(kek, iv, cipher, "wrong-aad".toByteArray(StandardCharsets.UTF_8))
            } catch (_: AEADBadTagException) {
                badAadRejected = true
            }
            VaultCryptoPrimitives.zeroize(kek)
            assertTrue(
                "VaultCryptoPrimitives PBKDF2 + AES-256-GCM round-trip, tamper rejection & zeroize",
                decrypted.contentEquals(plain) &&
                    badAadRejected &&
                    kek.all { it == 0.toByte() } &&
                    VaultCryptoPrimitives.computeCooldownDurationMs(4) == 0L &&
                    VaultCryptoPrimitives.computeCooldownDurationMs(5) == 30_000L &&
                    VaultCryptoPrimitives.computeCooldownDurationMs(7) == 300_000L,
            )

            // 离线合规与 V10 配置静态核验
            val manifestText = File(repoRoot, "android/app/src/main/AndroidManifest.xml").readText(StandardCharsets.UTF_8)
            val shortcutsText = File(repoRoot, "android/app/src/main/res/xml/shortcuts.xml").readText(StandardCharsets.UTF_8)
            val gradleText = File(repoRoot, "android/app/build.gradle.kts").readText(StandardCharsets.UTF_8)
            val gitignoreText = File(repoRoot, ".gitignore").readText(StandardCharsets.UTF_8)
            val exampleProps = File(repoRoot, "android/key.properties.example")
            assertTrue(
                "Manifest, shortcuts.xml, build.gradle.kts, key.properties.example & .gitignore meet V10/V11 specs",
                manifestText.contains("""android:enableOnBackInvokedCallback="true"""") &&
                    manifestText.contains("""android:allowBackup="false"""") &&
                    manifestText.contains("""android:usesCleartextTraffic="false"""") &&
                    manifestText.contains("""android.intent.action.SEND""") &&
                    manifestText.contains("""android.intent.action.SEND_MULTIPLE""") &&
                    manifestText.contains("""android.app.shortcuts""") &&
                    manifestText.contains("""android:name="android.permission.FOREGROUND_SERVICE" tools:node="remove"""") &&
                    manifestText.contains("""android:name="android.permission.INTERNET"""") &&
                    manifestText.contains("""android:name="android.permission.ACCESS_NETWORK_STATE"""") &&
                    manifestText.contains("""android:name="android.permission.ACCESS_WIFI_STATE"""") &&
                    manifestText.contains("""android:name="android.permission.CHANGE_WIFI_MULTICAST_STATE"""") &&
                    shortcutsText.contains("""android:shortcutId="quick_import"""") &&
                    shortcutsText.contains("""android:shortcutId="time_frame_camera"""") &&
                    shortcutsText.contains("""android:shortcutId="private_vault"""") &&
                    shortcutsText.contains("""android:shortcutId="time_capsule"""") &&
                    gradleText.contains("""applicationId = "com.withyou.couple_photo_prototype"""") &&
                    gradleText.contains("key.properties") &&
                    exampleProps.isFile &&
                    gitignoreText.contains("key.properties") &&
                    gitignoreText.contains("*.jks") &&
                    gitignoreText.contains("*.keystore"),
            )
        }

        println("ALL $passed V10.0 FULLSTACK NATIVE TESTS PASSED")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    $sources = @(
        $errorClassifierSource,
        $libraryStateSource,
        $hapticSource,
        $visionMapperSource,
        $tokenizerSource,
        $lunarSource,
        $widgetSupportSource,
        $launchIntentSource,
        $backupPolicySource,
        $vaultPrimitivesSource,
        $extractedMathKt,
        $testKt
    ) + $stubFiles

    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler `
        -no-stdlib -no-reflect -classpath $stdlib -d $classesDir @sources
    if ($LASTEXITCODE -ne 0) {
        throw "Kotlin compilation failed with exit code $LASTEXITCODE"
    }

    & java -cp ($classesDir + ';' + $stdlib) V10FullstackNativeTest $root
    if ($LASTEXITCODE -ne 0) {
        throw "V10FullstackNativeTest failed with exit code $LASTEXITCODE"
    }
} finally {
    if (Test-Path $temp) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
