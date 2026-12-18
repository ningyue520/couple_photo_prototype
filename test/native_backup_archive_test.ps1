$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$backupPolicySource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchivePolicy.kt'
$wye1CryptoSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/Wye1CryptoStream.kt'
$backupEngineSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveEngine.kt'
$backupSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveController.kt'
$parserSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MotionPhotoParser.kt'
$errorClassifierSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/ErrorClassifier.kt'
if (!(Test-Path $backupPolicySource)) { throw "BackupArchivePolicy.kt not found at $backupPolicySource" }
if (!(Test-Path $wye1CryptoSource)) { throw "Wye1CryptoStream.kt not found at $wye1CryptoSource" }
if (!(Test-Path $backupEngineSource)) { throw "BackupArchiveEngine.kt not found at $backupEngineSource" }
if (!(Test-Path $backupSource)) { throw "BackupArchiveController.kt not found at $backupSource" }
if (!(Test-Path $parserSource)) { throw "MotionPhotoParser.kt not found at $parserSource" }
if (!(Test-Path $errorClassifierSource)) { throw "ErrorClassifier.kt not found at $errorClassifierSource" }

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

$temp = Join-Path ([IO.Path]::GetTempPath()) ('backup-archive-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $jsonStubKt = Join-Path $temp 'OrgJsonStub.kt'
    $jsonStubSource = @'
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
                        '"', '\\', '/' -> sb.append(esc)
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> {
                            if (idx + 4 > src.length) throw JSONException("Short unicode escape")
                            val code = src.substring(idx, idx + 4).toInt(16)
                            sb.append(code.toChar())
                            idx += 4
                        }
                        else -> throw JSONException("Invalid escape \\$esc")
                    }
                }
                else -> {
                    if (ch.code < 0x20) throw JSONException("Unescaped control char")
                    sb.append(ch)
                }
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
        val token = src.substring(start, idx)
        return if (isFloat) {
            token.toDoubleOrNull() ?: throw JSONException("Bad number: $token")
        } else {
            val l = token.toLongOrNull() ?: throw JSONException("Bad integer: $token")
            if (l in Int.MIN_VALUE..Int.MAX_VALUE) l.toInt() else l
        }
    }

    private fun expectChar(c: Char) {
        if (idx >= src.length || src[idx] != c) throw JSONException("Expected '$c' at $idx")
        idx++
    }

    private fun expectLiteral(lit: String) {
        if (!src.startsWith(lit, idx)) throw JSONException("Expected '$lit' at $idx")
        idx += lit.length
    }
}

internal fun quoteJson(value: String): String {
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

internal fun formatJsonValue(v: Any?): String = when (v) {
    null, JSONObject.NULL -> "null"
    is String -> quoteJson(v)
    is Number, is Boolean -> v.toString()
    is JSONObject -> v.toString()
    is JSONArray -> v.toString()
    else -> quoteJson(v.toString())
}

class JSONObject internal constructor(private val map: LinkedHashMap<String, Any?>) {
    companion object {
        val NULL: Any = Any()
    }

    constructor() : this(LinkedHashMap())
    constructor(raw: String) : this(MiniJsonParser(raw).parseRootObject())

    fun put(key: String, value: Any?): JSONObject {
        map[key] = value
        return this
    }

    fun has(key: String): Boolean = map.containsKey(key)
    fun isNull(key: String): Boolean = !map.containsKey(key) || map[key] == null || map[key] === NULL
    fun keys(): Iterator<String> = map.keys.iterator()

    fun optString(key: String, fallback: String = ""): String {
        val v = map[key]
        return if (v == null || v === NULL) fallback else v.toString()
    }

    fun optInt(key: String, fallback: Int = 0): Int {
        val v = map[key]
        return when (v) {
            is Number -> v.toInt()
            is String -> v.toIntOrNull() ?: fallback
            else -> fallback
        }
    }

    fun optLong(key: String, fallback: Long = 0L): Long {
        val v = map[key]
        return when (v) {
            is Number -> v.toLong()
            is String -> v.toLongOrNull() ?: fallback
            else -> fallback
        }
    }

    fun optJSONObject(key: String): JSONObject? = map[key] as? JSONObject
    fun optJSONArray(key: String): JSONArray? = map[key] as? JSONArray

    override fun toString(): String =
        map.entries.joinToString(prefix = "{", postfix = "}", separator = ",") { (k, v) ->
            "${quoteJson(k)}:${formatJsonValue(v)}"
        }
}

class JSONArray internal constructor(private val list: ArrayList<Any?>) {
    constructor() : this(ArrayList())

    fun length(): Int = list.size
    fun put(value: Any?): JSONArray {
        list.add(value)
        return this
    }

    fun optJSONObject(index: Int): JSONObject? = list.getOrNull(index) as? JSONObject
    fun optString(index: Int, fallback: String = ""): String {
        val v = list.getOrNull(index)
        return if (v == null || v === JSONObject.NULL) fallback else v.toString()
    }

    override fun toString(): String =
        list.joinToString(prefix = "[", postfix = "]", separator = ",") { formatJsonValue(it) }
}
'@
    [IO.File]::WriteAllText($jsonStubKt, $jsonStubSource, [Text.UTF8Encoding]::new($false))

    $stubFiles = @()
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
        var outWidth: Int = 0
        var outHeight: Int = 0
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
        const val SDK_INT = 31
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

class Handler(val looper: Looper) {
    fun post(r: Runnable): Boolean {
        r.run()
        return true
    }
    fun postDelayed(r: Runnable, delayMillis: Long): Boolean {
        r.run()
        return true
    }
    fun removeCallbacks(r: Runnable) {}
}
'@
        'StubFlutterPlugin.kt' = @'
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
        fun error(errorCode: String, errorMessage: String?, errorDetails: Any?)
        fun endOfStream()
    }
}
'@
    }
    foreach ($entry in $stubMap.GetEnumerator()) {
        $p = Join-Path $temp $entry.Key
        [IO.File]::WriteAllText($p, $entry.Value, [Text.UTF8Encoding]::new($false))
        $stubFiles += $p
    }

    $testKt = Join-Path $temp 'BackupArchiveTest.kt'
    $testSource = @'
import com.withyou.couple_photo_prototype.BackupArchiveEngine
import com.withyou.couple_photo_prototype.LanMigrationProgress
import com.withyou.couple_photo_prototype.preflightLanMigration
import com.withyou.couple_photo_prototype.Wye1CryptoStream
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

object BackupArchiveTest {
    private val FAKE_PHOTO_HEADER = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte())

    private fun buildFakePhotoBytes(seed: Byte): ByteArray =
        FAKE_PHOTO_HEADER + ByteArray(128) { (it + seed.toInt()).toByte() }

    private fun buildFakeMp4Bytes(seed: Byte): ByteArray {
        val out = ByteArrayOutputStream()
        // 24-byte ftyp box
        out.write(byteArrayOf(0, 0, 0, 24))
        out.write("ftypmp42".toByteArray(StandardCharsets.US_ASCII))
        out.write(byteArrayOf(0, 0, 0, 0))
        out.write("isommp42".toByteArray(StandardCharsets.US_ASCII))
        out.write(ByteArray(64) { (it + seed.toInt()).toByte() })
        return out.toByteArray()
    }

    private fun isValidFakePhoto(file: File): Boolean {
        if (!file.isFile || file.length() < 4) return false
        val head = file.readBytes().copyOfRange(0, 4)
        return head.contentEquals(FAKE_PHOTO_HEADER)
    }

    private fun expectBackupError(label: String, expectedCode: String, block: () -> Unit) {
        try {
            block()
            throw AssertionError("FAILED [$label]: expected BackupException($expectedCode) but succeeded")
        } catch (error: BackupArchiveEngine.BackupException) {
            if (error.errorCode != expectedCode) {
                throw AssertionError("FAILED [$label]: expected errorCode=$expectedCode, got=${error.errorCode} (${error.message})")
            }
        }
    }

    private fun writeCustomZip(target: File, entries: List<Pair<String, ByteArray>>) {
        ZipOutputStream(FileOutputStream(target)).use { zos ->
            for ((name, data) in entries) {
                zos.putNextEntry(ZipEntry(name))
                zos.write(data)
                zos.closeEntry()
            }
        }
    }

    @JvmStatic
    fun main(args: Array<String>) {
        val rootDir = File(args[0])
        var passed = 0
        fun assertTrue(name: String, condition: Boolean, detail: String = "") {
            if (!condition) throw AssertionError("FAILED [$name]: $detail")
            passed++
            println("[PASS] $name")
        }

        // 构造源设备图库与媒体文件（包含静态照片、实况伴生视频、GIF、自定义 BGM、内置资产以及应排除的临时文件）
        val srcPhotosDir = File(rootDir, "src_device/user_photos").apply { mkdirs() }
        val srcAudioDir = File(rootDir, "src_device/user_audio").apply { mkdirs() }
        val photo1 = File(srcPhotosDir, "op1.0.photo").apply { writeBytes(buildFakePhotoBytes(1)) }
        val photo2 = File(srcPhotosDir, "op1.1.photo").apply { writeBytes(buildFakePhotoBytes(2)) }
        val motionMp4 = File(srcPhotosDir, "op1.1.motion.mp4").apply { writeBytes(buildFakeMp4Bytes(7)) }
        val photo3Gif = File(srcPhotosDir, "op1.2.photo").apply { writeBytes(buildFakePhotoBytes(3)) }
        val tempPart = File(srcPhotosDir, "op9.0.part").apply { writeBytes(ByteArray(32)) }
        val tempMotionPart = File(srcPhotosDir, "op9.0.motion.part").apply { writeBytes(ByteArray(32)) }
        val bgmTrack = File(srcAudioDir, "bgm-001.m4a").apply { writeBytes(ByteArray(256) { (it + 13).toByte() }) }
        val tempAudioPart = File(srcAudioDir, "bgm-tmp.audio.part").apply { writeBytes(ByteArray(64)) }

        val oldDeviceLibraryJson = """
            {
              "schemaVersion": 2,
              "coupleLabel": "我 & 你",
              "motionSoundEnabled": true,
              "spaceSaverEnabled": true,
              "pendingFileDeletions": [
                "/data/user/0/com.old.device/files/user_photos/orphan.photo",
                "/data/user/0/com.old.device/files/user_audio/old_bgm.mp3"
              ],
              "pendingInteractionCleanups": [
                {"id": "p_old", "path": "/data/user/0/com.old.device/files/user_photos/orphan.photo", "isLocal": true}
              ],
              "albums": [
                {
                  "albumId": "alb-1",
                  "title": "夏日海边",
                  "bgmPath": "/data/user/0/com.old.device/files/user_audio/bgm-001.m4a",
                  "bgmTitle": "海风轻语",
                  "photos": [
                    {
                      "id": "p1",
                      "assetPath": "/data/user/0/com.old.device/files/user_photos/op1.0.photo",
                      "mediaType": "still"
                    },
                    {
                      "id": "p2",
                      "assetPath": "C:\\old_device\\files\\user_photos\\op1.1.photo",
                      "mediaType": "motion_photo",
                      "motionVideoPath": "/data/user/0/com.old.device/files/user_photos/op1.1.motion.mp4",
                      "motionDurationMs": 1950,
                      "hasMotionAudio": true
                    },
                    {
                      "id": "p3",
                      "assetPath": "user_photos/op1.2.photo",
                      "mediaType": "animated_gif"
                    },
                    {
                      "id": "p4",
                      "assetPath": "assets/photos/sample_sea.jpg",
                      "mediaType": "still"
                    }
                  ]
                },
                {
                  "albumId": "alb-2",
                  "title": "日常拾光",
                  "photos": []
                }
              ]
            }
        """.trimIndent()

        val oldDeviceMemoriesJson = """
            {
              "schemaVersion": 2,
              "hearts": {"p1": 5, "p2": 3},
              "whispers": {
                "p1": [
                  {"author": "我", "text": "海风很轻", "timeLabel": "18:20", "isUserCreated": true},
                  {"author": "你", "text": "下次再来", "timeLabel": "18:21", "isUserCreated": true}
                ],
                "p2": [
                  {"author": "我", "text": "这一秒会动", "timeLabel": "19:00", "isUserCreated": true}
                ]
              },
              "hasDiscoveredFlip": true
            }
        """.trimIndent()

        // 1. 测试流式打包导出（含 user_audio/ 自定义 BGM）与临时文件排除
        val archiveFile = File(rootDir, "valid_backup.withyou")
        val exportProgress = mutableListOf<Pair<Int, Int>>()
        val exportSummary = FileOutputStream(archiveFile).use { out ->
            BackupArchiveEngine.exportArchive(
                libraryBytes = oldDeviceLibraryJson.toByteArray(StandardCharsets.UTF_8),
                memoriesBytes = oldDeviceMemoriesJson.toByteArray(StandardCharsets.UTF_8),
                photoFiles = listOf(photo1, photo2, motionMp4, photo3Gif, tempPart, tempMotionPart),
                audioFiles = listOf(bgmTrack, tempAudioPart),
                outputStream = out,
                exportedAtMs = 1765000000000L,
                onProgress = { p, t -> exportProgress.add(p to t) },
            )
        }
        assertTrue(
            "Export counts & summary match (including customAudioCount & customAudioBytes)",
            exportSummary.albumCount == 2 &&
                exportSummary.photoCount == 4 &&
                exportSummary.motionPhotoCount == 2 &&
                exportSummary.whisperCount == 3 &&
                exportSummary.customAudioCount == 1 &&
                exportSummary.customAudioBytes == bgmTrack.length() &&
                exportProgress.last().first == exportProgress.last().second,
            "summary=$exportSummary, progress=$exportProgress",
        )

        ZipFile(archiveFile).use { zf ->
            val names = zf.entries().asSequence().map { it.name }.toSet()
            assertTrue(
                "Export contains manifest/states/media/audio and excludes temp .part files",
                names.contains("manifest.json") &&
                    names.contains("library_state.json") &&
                    names.contains("memories_state.json") &&
                    names.contains("user_photos/op1.0.photo") &&
                    names.contains("user_photos/op1.1.photo") &&
                    names.contains("user_photos/op1.1.motion.mp4") &&
                    names.contains("user_photos/op1.2.photo") &&
                    names.contains("user_audio/bgm-001.m4a") &&
                    !names.any { it.endsWith(".part") },
                "names=$names",
            )
        }

        // 2. 测试正常预览检验（含 customAudioCount / customAudioBytes）
        val inspectSummary = BackupArchiveEngine.inspectArchive(
            archiveFile = archiveFile,
            availableSpaceBytes = 512L * 1024L * 1024L,
        )
        assertTrue(
            "Inspect valid archive returns exact metadata, customAudio stats & positive estimatedBytes",
            inspectSummary.albumCount == 2 &&
                inspectSummary.photoCount == 4 &&
                inspectSummary.motionPhotoCount == 2 &&
                inspectSummary.whisperCount == 3 &&
                inspectSummary.customAudioCount == 1 &&
                inspectSummary.customAudioBytes == bgmTrack.length() &&
                inspectSummary.exportedAtMs == 1765000000000L &&
                inspectSummary.estimatedBytes > 0L,
            "inspect=$inspectSummary",
        )

        // 3. 测试 Zip Slip 路径穿越（../、绝对路径、反斜杠、嵌套子目录）全部被拦截
        val maliciousPaths = listOf(
            "../evil.json",
            "/etc/passwd",
            "user_photos/../../escape.photo",
            "user_photos/sub/nested.photo",
            "user_photos\\op1.0.photo",
        )
        for ((idx, badPath) in maliciousPaths.withIndex()) {
            val zipSlipFile = File(rootDir, "zipslip_$idx.withyou")
            writeCustomZip(
                zipSlipFile,
                listOf(
                    "manifest.json" to """{"schemaVersion":2,"files":[]}""".toByteArray(),
                    "library_state.json" to """{"albums":[]}""".toByteArray(),
                    badPath to "pwned".toByteArray(),
                ),
            )
            expectBackupError("Zip Slip blocked ($badPath)", "corrupt_archive") {
                BackupArchiveEngine.inspectArchive(zipSlipFile, 256L * 1024L * 1024L)
            }
        }
        assertTrue("All 5 Zip Slip traversal vectors rejected with corrupt_archive", true)

        // 4. 测试非 ZIP 损坏包、缺失 manifest、不支持 schemaVersion、manifest 缺文件
        run {
            val garbage = File(rootDir, "garbage.withyou").apply { writeText("not a zip archive at all") }
            expectBackupError("Non-ZIP corrupt archive", "corrupt_archive") {
                BackupArchiveEngine.inspectArchive(garbage, 256L * 1024L * 1024L)
            }

            val noManifest = File(rootDir, "no_manifest.withyou")
            writeCustomZip(noManifest, listOf("library_state.json" to """{"albums":[]}""".toByteArray()))
            expectBackupError("Missing manifest.json", "invalid_manifest") {
                BackupArchiveEngine.inspectArchive(noManifest, 256L * 1024L * 1024L)
            }

            val futureSchema = File(rootDir, "future_schema.withyou")
            writeCustomZip(
                futureSchema,
                listOf(
                    "manifest.json" to """{"schemaVersion":99,"files":[]}""".toByteArray(),
                    "library_state.json" to """{"albums":[]}""".toByteArray(),
                ),
            )
            expectBackupError("Unsupported future schemaVersion", "invalid_manifest") {
                BackupArchiveEngine.inspectArchive(futureSchema, 256L * 1024L * 1024L)
            }

            val missingDeclared = File(rootDir, "missing_declared.withyou")
            writeCustomZip(
                missingDeclared,
                listOf(
                    "manifest.json" to """{"schemaVersion":2,"files":[{"path":"user_photos/ghost.photo","size":10,"sha256":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}]}""".toByteArray(),
                    "library_state.json" to """{"albums":[]}""".toByteArray(),
                ),
            )
            expectBackupError("Missing manifest-declared file", "corrupt_archive") {
                BackupArchiveEngine.inspectArchive(missingDeclared, 256L * 1024L * 1024L)
            }
            assertTrue("Corrupt archive & invalid manifest matrix rejected", true)
        }

        // 5. 测试可用空间不足（未满足 estimatedBytes + 16MB 安全余量）
        run {
            val tightSpace = inspectSummary.estimatedBytes + 1024L * 1024L // only +1MB (< 16MB margin)
            expectBackupError("Insufficient space rejected on inspect", "insufficient_space") {
                BackupArchiveEngine.inspectArchive(archiveFile, tightSpace)
            }
            val tmpFilesDir = File(rootDir, "space_fail_device").apply { mkdirs() }
            expectBackupError("Insufficient space rejected on commit", "insufficient_space") {
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = archiveFile,
                    filesDir = tmpFilesDir,
                    sandboxDir = File(tmpFilesDir, "sandbox"),
                    rollbackDir = File(tmpFilesDir, "rollback"),
                    availableSpaceBytes = tightSpace,
                    imageValidator = ::isValidFakePhoto,
                )
            }
            assertTrue("Insufficient space guard blocks inspect & commitRestore", true)

            // 测试未知长度流在暂存拷贝期超过 maxStagingBytes 预算时立即中止并抛出 insufficient_space
            val unknownLenStream = java.io.ByteArrayInputStream(ByteArray(4096) { 0x5A })
            val stagedOverflowFile = File(rootDir, "overflow_stage.withyou")
            expectBackupError("Unknown-length staging copy exceeding budget rejected", "insufficient_space") {
                BackupArchiveEngine.copyStreamWithBudget(
                    source = unknownLenStream,
                    destFile = stagedOverflowFile,
                    maxBytes = 1024L,
                )
            }
            assertTrue("Unknown-length staging stream enforces maxStagingBytes cap", true)
        }

        // 6. 测试 SHA-256 摘要篡改拒绝
        run {
            val tamperedFile = File(rootDir, "tampered_sha.withyou")
            val entries = mutableListOf<Pair<String, ByteArray>>()
            ZipFile(archiveFile).use { zf ->
                for (entry in zf.entries().asSequence()) {
                    val bytes = zf.getInputStream(entry).use { it.readBytes() }
                    if (entry.name == "user_photos/op1.0.photo") {
                        bytes[bytes.lastIndex] = (bytes[bytes.lastIndex].toInt() xor 0xFF).toByte()
                    }
                    entries.add(entry.name to bytes)
                }
            }
            writeCustomZip(tamperedFile, entries)
            val targetDir = File(rootDir, "tamper_device").apply { mkdirs() }
            val existingLib = File(targetDir, "library_state.json").apply { writeText("""{"marker":"intact"}""") }
            expectBackupError("SHA-256 tamper rejected", "checksum_mismatch") {
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = tamperedFile,
                    filesDir = targetDir,
                    sandboxDir = File(targetDir, "sandbox"),
                    rollbackDir = File(targetDir, "rollback"),
                    availableSpaceBytes = 256L * 1024L * 1024L,
                    imageValidator = ::isValidFakePhoto,
                )
            }
            assertTrue(
                "Tampered archive does not modify live files",
                existingLib.readText() == """{"marker":"intact"}""" &&
                    !File(targetDir, "sandbox").exists(),
            )
        }

        // 7. 测试不可读图片 / 损坏伴生视频拒绝
        run {
            val badPhotoArchive = File(rootDir, "bad_photo.withyou")
            val badPhoto = File(rootDir, "bad_src.photo").apply { writeBytes(ByteArray(40) { 0x11 }) }
            FileOutputStream(badPhotoArchive).use { out ->
                BackupArchiveEngine.exportArchive(
                    libraryBytes = """{"schemaVersion":2,"albums":[]}""".toByteArray(),
                    memoriesBytes = null,
                    photoFiles = listOf(badPhoto),
                    outputStream = out,
                )
            }
            val targetDir = File(rootDir, "unreadable_device").apply { mkdirs() }
            expectBackupError("Unreadable image rejected", "unreadable_media") {
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = badPhotoArchive,
                    filesDir = targetDir,
                    sandboxDir = File(targetDir, "sandbox"),
                    rollbackDir = File(targetDir, "rollback"),
                    availableSpaceBytes = 256L * 1024L * 1024L,
                    imageValidator = ::isValidFakePhoto,
                )
            }

            val badVideoArchive = File(rootDir, "bad_video.withyou")
            val badVideo = File(rootDir, "bad_src.motion.mp4").apply { writeBytes(ByteArray(64) { 0x22 }) }
            FileOutputStream(badVideoArchive).use { out ->
                BackupArchiveEngine.exportArchive(
                    libraryBytes = """{"schemaVersion":2,"albums":[]}""".toByteArray(),
                    memoriesBytes = null,
                    photoFiles = listOf(badVideo),
                    outputStream = out,
                )
            }
            expectBackupError("Unreadable motion video rejected", "unreadable_media") {
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = badVideoArchive,
                    filesDir = targetDir,
                    sandboxDir = File(targetDir, "sandbox"),
                    rollbackDir = File(targetDir, "rollback"),
                    availableSpaceBytes = 256L * 1024L * 1024L,
                    imageValidator = ::isValidFakePhoto,
                )
            }
            assertTrue("Unreadable photo & motion video blocked cleanly", true)
        }

        // 8. 测试完整跨设备恢复、路径前缀重映射与临时目录清理
        val newDeviceDir = File(rootDir, "new_device_files").apply { mkdirs() }
        val restoreProgress = mutableListOf<Pair<Int, Int>>()
        BackupArchiveEngine.commitRestoreArchive(
            archiveFile = archiveFile,
            filesDir = newDeviceDir,
            sandboxDir = File(newDeviceDir, "backup_restore_tmp/sess1"),
            rollbackDir = File(newDeviceDir, "backup_rollback_tmp/sess1"),
            availableSpaceBytes = 512L * 1024L * 1024L,
            imageValidator = ::isValidFakePhoto,
            onProgress = { p, t -> restoreProgress.add(p to t) },
        )
        val newPhotosDir = File(newDeviceDir, "user_photos")
        val newAudioDir = File(newDeviceDir, "user_audio")
        val restoredLib = JSONObject(File(newDeviceDir, "library_state.json").readText(StandardCharsets.UTF_8))
        val restoredAlbum0 = restoredLib.optJSONArray("albums")!!.optJSONObject(0)!!
        val restoredBgmPath = restoredAlbum0.optString("bgmPath")
        val restoredPhotos = restoredAlbum0.optJSONArray("photos")!!
        val p1Asset = restoredPhotos.optJSONObject(0)!!.optString("assetPath")
        val p2Asset = restoredPhotos.optJSONObject(1)!!.optString("assetPath")
        val p2Video = restoredPhotos.optJSONObject(1)!!.optString("motionVideoPath")
        val p3Asset = restoredPhotos.optJSONObject(2)!!.optString("assetPath")
        val p4Asset = restoredPhotos.optJSONObject(3)!!.optString("assetPath")
        val remappedPending = restoredLib.optJSONArray("pendingFileDeletions")!!.optString(0)
        val remappedPendingAudio = restoredLib.optJSONArray("pendingFileDeletions")!!.optString(1)

        assertTrue(
            "Cross-device path remapping rewrites assetPath, motionVideoPath & bgmPath while preserving assets/",
            p1Asset == File(newPhotosDir, "op1.0.photo").absolutePath &&
                p2Asset == File(newPhotosDir, "op1.1.photo").absolutePath &&
                p2Video == File(newPhotosDir, "op1.1.motion.mp4").absolutePath &&
                p3Asset == File(newPhotosDir, "op1.2.photo").absolutePath &&
                p4Asset == "assets/photos/sample_sea.jpg" &&
                restoredBgmPath == File(newAudioDir, "bgm-001.m4a").absolutePath &&
                remappedPending == File(newPhotosDir, "orphan.photo").absolutePath &&
                remappedPendingAudio == File(newAudioDir, "old_bgm.mp3").absolutePath,
            "p1=$p1Asset, p2=$p2Asset, p2v=$p2Video, p3=$p3Asset, p4=$p4Asset, bgm=$restoredBgmPath",
        )
        assertTrue(
            "Restored media, audio & memories files match byte-for-byte and temp dirs cleaned",
            File(newPhotosDir, "op1.0.photo").readBytes().contentEquals(photo1.readBytes()) &&
                File(newPhotosDir, "op1.1.motion.mp4").readBytes().contentEquals(motionMp4.readBytes()) &&
                File(newAudioDir, "bgm-001.m4a").readBytes().contentEquals(bgmTrack.readBytes()) &&
                File(newDeviceDir, "memories_state.json").readText() == oldDeviceMemoriesJson &&
                !File(newDeviceDir, "backup_restore_tmp/sess1").exists() &&
                !File(newDeviceDir, "backup_rollback_tmp/sess1").exists() &&
                restoreProgress.last().first == restoreProgress.last().second,
        )

        // 9. 测试切换中途失败时的完整原子回滚（包含 user_photos 与 user_audio）
        val rollbackTestDir = File(rootDir, "rollback_device_files").apply { mkdirs() }
        val existingPhotosDir = File(rollbackTestDir, "user_photos").apply { mkdirs() }
        val existingAudioDir = File(rollbackTestDir, "user_audio").apply { mkdirs() }
        val oldPhotoFile = File(existingPhotosDir, "existing_precious.photo").apply {
            writeBytes(buildFakePhotoBytes(99))
        }
        val oldAudioFile = File(existingAudioDir, "existing_song.mp3").apply {
            writeBytes(ByteArray(128) { 0x66 })
        }
        val oldLibContent = """{"schemaVersion":2,"coupleLabel":"原有珍贵记忆","albums":[]}"""
        val oldLibBakContent = """{"schemaVersion":2,"coupleLabel":"原有备份","albums":[]}"""
        val oldMemContent = """{"schemaVersion":2,"hearts":{"old":88},"whispers":{}}"""
        File(rollbackTestDir, "library_state.json").writeText(oldLibContent)
        File(rollbackTestDir, "library_state.json.bak").writeText(oldLibBakContent)
        File(rollbackTestDir, "memories_state.json").writeText(oldMemContent)

        expectBackupError("Simulated mid-swap failure throws io_error", "io_error") {
            BackupArchiveEngine.commitRestoreArchive(
                archiveFile = archiveFile,
                filesDir = rollbackTestDir,
                sandboxDir = File(rollbackTestDir, "backup_restore_tmp/sess_fail"),
                rollbackDir = File(rollbackTestDir, "backup_rollback_tmp/sess_fail"),
                availableSpaceBytes = 512L * 1024L * 1024L,
                imageValidator = ::isValidFakePhoto,
                onBeforeFinalizeSwap = {
                    throw IOException("Simulated power loss during atomic swap")
                },
            )
        }

        assertTrue(
            "Mid-swap failure rolls back ALL original JSON, .bak, user_photos and user_audio intact",
            File(rollbackTestDir, "library_state.json").readText() == oldLibContent &&
                File(rollbackTestDir, "library_state.json.bak").readText() == oldLibBakContent &&
                File(rollbackTestDir, "memories_state.json").readText() == oldMemContent &&
                oldPhotoFile.readBytes().contentEquals(buildFakePhotoBytes(99)) &&
                oldAudioFile.readBytes().contentEquals(ByteArray(128) { 0x66 }) &&
                !File(existingPhotosDir, "op1.0.photo").exists() &&
                !File(existingAudioDir, "bgm-001.m4a").exists() &&
                !File(rollbackTestDir, "backup_restore_tmp/sess_fail").exists() &&
                !File(rollbackTestDir, "backup_rollback_tmp/sess_fail").exists(),
        )

        // 10. 测试 100% 向后兼容 V6.1 旧版无音频、无 customAudioCount 字段的 .withyou 归档包
        run {
            val v61Archive = File(rootDir, "v61_legacy_no_audio.withyou")
            val v61PhotoBytes = buildFakePhotoBytes(55)
            val v61LibBytes = """
                {
                  "schemaVersion": 2,
                  "albums": [
                    {
                      "albumId": "legacy-alb",
                      "title": "V6.1 旧相册",
                      "photos": [
                        {"id": "lp1", "assetPath": "/data/user/0/old/files/user_photos/legacy.0.photo", "mediaType": "still"}
                      ]
                    }
                  ]
                }
            """.trimIndent().toByteArray(StandardCharsets.UTF_8)
            val sha256Of: (ByteArray) -> String = { bytes ->
                java.security.MessageDigest.getInstance("SHA-256")
                    .digest(bytes)
                    .joinToString("") { "%02x".format(it) }
            }
            val v61ManifestBytes = """
                {
                  "schemaVersion": 2,
                  "exportedAtMs": 1764000000000,
                  "albumCount": 1,
                  "photoCount": 1,
                  "motionPhotoCount": 0,
                  "whisperCount": 0,
                  "files": [
                    {"path": "library_state.json", "size": ${v61LibBytes.size}, "sha256": "${sha256Of(v61LibBytes)}"},
                    {"path": "user_photos/legacy.0.photo", "size": ${v61PhotoBytes.size}, "sha256": "${sha256Of(v61PhotoBytes)}"}
                  ]
                }
            """.trimIndent().toByteArray(StandardCharsets.UTF_8)
            writeCustomZip(
                v61Archive,
                listOf(
                    "library_state.json" to v61LibBytes,
                    "user_photos/legacy.0.photo" to v61PhotoBytes,
                    "manifest.json" to v61ManifestBytes,
                ),
            )

            val v61Inspect = BackupArchiveEngine.inspectArchive(v61Archive, 512L * 1024L * 1024L)
            assertTrue(
                "Legacy V6.1 archive without user_audio/customAudioCount inspects cleanly with 0 audio",
                v61Inspect.albumCount == 1 &&
                    v61Inspect.photoCount == 1 &&
                    v61Inspect.customAudioCount == 0 &&
                    v61Inspect.customAudioBytes == 0L,
                "v61Inspect=$v61Inspect",
            )

            val legacyTargetDir = File(rootDir, "v61_restore_device").apply { mkdirs() }
            BackupArchiveEngine.commitRestoreArchive(
                archiveFile = v61Archive,
                filesDir = legacyTargetDir,
                sandboxDir = File(legacyTargetDir, "sandbox"),
                rollbackDir = File(legacyTargetDir, "rollback"),
                availableSpaceBytes = 512L * 1024L * 1024L,
                imageValidator = ::isValidFakePhoto,
            )
            val legacyRestoredLib = JSONObject(File(legacyTargetDir, "library_state.json").readText(StandardCharsets.UTF_8))
            val legacyPhotoPath = legacyRestoredLib.optJSONArray("albums")!!
                .optJSONObject(0)!!
                .optJSONArray("photos")!!
                .optJSONObject(0)!!
                .optString("assetPath")
            assertTrue(
                "Legacy V6.1 archive restores cleanly and remaps photo paths",
                legacyPhotoPath == File(legacyTargetDir, "user_photos/legacy.0.photo").absolutePath &&
                    File(legacyTargetDir, "user_photos/legacy.0.photo").readBytes().contentEquals(v61PhotoBytes) &&
                    File(legacyTargetDir, "user_audio").isDirectory,
            )
        }

        val migrationBytes = java.io.ByteArrayOutputStream()
        val migrationPassphrase = "local-migration-test-key"
        Wye1CryptoStream.encryptStream(archiveFile.inputStream(), migrationBytes, migrationPassphrase)
        val sealedBytes = migrationBytes.toByteArray()
        val migrationTarget = File(rootDir, "stream_migration_target").apply { mkdirs() }
        val targetState = File(migrationTarget, "library_state.json")
        targetState.writeText("{}")

        var receivedMeter = emptyMap<String, Long>()
        fun restoreFromNetworkStream(bytes: ByteArray) {
            val (_, archive) = Wye1CryptoStream.openDecryptingInputStream(
                bytes.inputStream(), migrationPassphrase, 512L * 1024 * 1024,
            )
            archive.use {
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = null,
                    archiveInput = archive,
                migrationProgress = LanMigrationProgress({ 0L }) { receivedMeter = it },
                    filesDir = migrationTarget,
                    sandboxDir = File(migrationTarget, "incoming"),
                    rollbackDir = File(migrationTarget, "rollback"),
                    availableSpaceBytes = 512L * 1024 * 1024,
                    imageValidator = ::isValidFakePhoto,
                    audioValidator = { it.length() > 0L },
                    voiceValidator = { it.length() > 0L },
                )
            }
        }

        val truncated = runCatching { restoreFromNetworkStream(sealedBytes.copyOf(sealedBytes.size - 1)) }
        assertTrue("M4 migration rejects a truncated final chunk and keeps the old library",
            truncated.isFailure && targetState.readText() == "{}" && !File(migrationTarget, "incoming").exists())

        val rewrittenArchive = File(rootDir, "migration_bad_hash.zip")
        val alteredEntries = ZipFile(archiveFile).use { zip ->
            zip.entries().asSequence().map { entry ->
                val bytes = zip.getInputStream(entry).use { it.readBytes() }
                if (entry.name == "user_photos/op1.0.photo") bytes[bytes.lastIndex] = (bytes.last().toInt() xor 1).toByte()
                entry.name to bytes
            }.toList()
        }
        writeCustomZip(rewrittenArchive, alteredEntries)
        BackupArchiveEngine.verifyExportedCopy(archiveFile, archiveFile.inputStream(), null)
        assertTrue("V12.3 verifies each plain export entry and the saved bytes", true)
        val encryptedExport = File(rootDir, "v123_encrypted.withyou").apply { writeBytes(sealedBytes) }
        BackupArchiveEngine.verifyExportedCopy(encryptedExport, encryptedExport.inputStream(), migrationPassphrase)
        assertTrue("V12.3 verifies the encrypted export and final authentication chunk", true)
        val corrupted = runCatching {
            BackupArchiveEngine.verifyExportedCopy(rewrittenArchive, rewrittenArchive.inputStream(), null)
        }.exceptionOrNull()
        assertTrue("V12.3 rejects an entry with a wrong manifest digest",
            (corrupted as? BackupArchiveEngine.BackupException)?.errorCode == "checksum_mismatch")
        val differentCopy = sealedBytes.copyOf().apply { this[lastIndex] = (last().toInt() xor 1).toByte() }
        assertTrue("V12.3 rejects a damaged encrypted destination",
            runCatching { BackupArchiveEngine.verifyExportedCopy(encryptedExport, differentCopy.inputStream(), migrationPassphrase) }.isFailure)
        assertTrue("V12.3 rejects an incomplete encrypted destination",
            runCatching { BackupArchiveEngine.verifyExportedCopy(encryptedExport, sealedBytes.copyOf(sealedBytes.size - 1).inputStream(), migrationPassphrase) }.isFailure)
        assertTrue("V12.3 rejects an incorrect export passphrase",
            runCatching { BackupArchiveEngine.verifyExportedCopy(encryptedExport, encryptedExport.inputStream(), "incorrect") }.isFailure)
        val appendedCopy = archiveFile.readBytes() + byteArrayOf(42)
        assertTrue("V12.3 rejects saved bytes differing after the ZIP end",
            runCatching { BackupArchiveEngine.verifyExportedCopy(archiveFile, appendedCopy.inputStream(), null) }.isFailure)
        var observedBytes = 0
        val longDestination = object : java.io.InputStream() {
            private val data = archiveFile.readBytes()
            override fun read(): Int {
                val value = if (observedBytes < data.size) data[observedBytes].toInt() and 0xff else 42
                observedBytes++
                return value
            }
        }
        assertTrue("V12.3 bounds untrusted provider reads at staged size plus one",
            runCatching { BackupArchiveEngine.verifyExportedCopy(archiveFile, longDestination, null) }.isFailure &&
                observedBytes == archiveFile.length().toInt() + 1)
        val brokenReader = object : java.io.InputStream() {
            override fun read(): Int = throw java.io.IOException("injected read failure")
        }
        assertTrue("V12.3 rejects a reader that fails during verification",
            runCatching { BackupArchiveEngine.verifyExportedCopy(archiveFile, brokenReader, null) }.isFailure)
        val sealedBadHash = java.io.ByteArrayOutputStream()
        Wye1CryptoStream.encryptStream(rewrittenArchive.inputStream(), sealedBadHash, migrationPassphrase)
        val badHash = runCatching { restoreFromNetworkStream(sealedBadHash.toByteArray()) }.exceptionOrNull()
        assertTrue("M4 migration rejects an authenticated entry with a wrong SHA-256",
            (badHash as? BackupArchiveEngine.BackupException)?.errorCode == "checksum_mismatch" &&
                targetState.readText() == "{}")

        restoreFromNetworkStream(sealedBytes)
        assertTrue("M4 encrypted migration installs original media with no intermediate archive in the receiver",
            File(migrationTarget, "user_photos/op1.0.photo").readBytes().contentEquals(photo1.readBytes()) &&
                File(migrationTarget, "user_photos/op1.1.motion.mp4").readBytes().contentEquals(motionMp4.readBytes()) &&
                File(migrationTarget, "user_audio/bgm-001.m4a").readBytes().contentEquals(bgmTrack.readBytes()) &&
                !File(migrationTarget, "incoming").exists())

        val syncOriginalDir = File(rootDir, "sync_blobs/original").apply { mkdirs() }
        val syncHash = "ab".repeat(32)
        val cachedOriginal = File(syncOriginalDir, "$syncHash.bin").apply { writeBytes(photo1.readBytes()) }
        val sourceState = """{"albums":[{"photos":[{"assetPath":"sync://blob/$syncHash"}]}]}"""
        val originals = linkedMapOf<String, File>()
        val rewritten = BackupArchiveEngine.materializeMigrationPaths(sourceState.toByteArray(), rootDir, originals)
        assertTrue("M4 migration converts a cached shared original to a portable local photo path",
            originals["m4_$syncHash.photo"] == cachedOriginal.canonicalFile &&
                rewritten?.toString(StandardCharsets.UTF_8)?.contains("user_photos/m4_$syncHash.photo") == true)
        val motionDir = File(rootDir,"sync_blobs/${"cd".repeat(32)}/motion").apply { mkdirs() }
        val sharedTrack = File(motionDir, "$syncHash.motion.mp4").apply { writeBytes(motionMp4.readBytes()) }
        val liveState = JSONObject(sourceState)
        liveState.optJSONArray("albums")!!.optJSONObject(0)!!.optJSONArray("photos")!!.optJSONObject(0)!!
            .put("motionVideoPath", sharedTrack.canonicalPath)
        val liveBytes = BackupArchiveEngine.materializeMigrationPaths(liveState.toString().toByteArray(), rootDir, originals)
        assertTrue("Shared motion track migrates with its original",
            originals["m4_$syncHash.motion.mp4"] == sharedTrack.canonicalFile &&
                liveBytes!!.toString(StandardCharsets.UTF_8).contains("m4_$syncHash.motion.mp4"))
        cachedOriginal.delete()
        val missingOriginal = runCatching {
            BackupArchiveEngine.materializeMigrationPaths(sourceState.toByteArray(), rootDir, linkedMapOf())
        }.exceptionOrNull()
        assertTrue("M4 migration blocks a shared photo whose lossless original is unavailable",
            (missingOriginal as? BackupArchiveEngine.BackupException)?.errorCode == "migration_missing_originals")

        val probeRoot = File(rootDir, "preflight").apply { mkdirs() }
        fun probe() = BackupArchiveEngine.preflightLanMigration(probeRoot, {
            if (it == BackupArchiveEngine.ENTRY_LIBRARY) sourceState.toByteArray() else null
        }, null)
        assertTrue("C04 preflight blocks absent original before code", probe()["missing"] == listOf(syncHash))
        File(probeRoot, "sync_blobs/original").mkdirs()
        File(probeRoot, "sync_blobs/original/$syncHash.bin").writeBytes(photo1.readBytes())
        assertTrue("C04 recheck sees fetched original", probe()["missing"] == emptyList<String>() && probe()["albums"] == 1)

        val originalHistory = """{"entries":[
            {"entryId":"text1","photoId":"op1","text":"Old text"},
            {"entryId":"voice1","photoId":"op1","voiceBlobHash":"vn_history_1.m4a","voiceDurationMs":1000}
        ]}"""
        val laterHistory = """{"entries":[
            {"entryId":"voice1","photoId":"op1","voiceBlobHash":"vn_history_1.m4a","voiceDurationMs":1000},
            {"entryId":"voice2","photoId":"op1","voiceBlobHash":"vn_history_2.m4a","voiceDurationMs":2000}
        ]}"""
        val historySnapshot = BackupArchiveEngine.mergeMigrationExchangeHistory(
            BackupArchiveEngine.mergeMigrationExchangeHistory("{}".toByteArray(), originalHistory), laterHistory,
        )!!
        val userVoice = File(rootDir, "migration_voice").apply { mkdirs() }
        val voiceOne = File(userVoice, "vn_history_1.m4a").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        val voiceTwo = File(userVoice, "vn_history_2.m4a")
        val missingVoice = runCatching { BackupArchiveEngine.requireArchivedVoiceFiles(historySnapshot, userVoice) }.exceptionOrNull()
        assertTrue("M4 refuses migration readiness with a missing historical clip",
            (missingVoice as? BackupArchiveEngine.BackupException)?.errorCode == "migration_missing_voice")
        voiceTwo.writeBytes(byteArrayOf(4, 5, 6, 7))
        BackupArchiveEngine.requireArchivedVoiceFiles(historySnapshot, userVoice)
        var sentMeter = emptyMap<String, Long>()
        val historyZip = ByteArrayOutputStream()
        BackupArchiveEngine.exportArchive(
            libraryBytes = "{}".toByteArray(), memoriesBytes = historySnapshot,
            photoFiles = emptyList(), voiceFiles = listOf(voiceOne, voiceTwo), outputStream = historyZip,
            migrationProgress = LanMigrationProgress({ 0L }) { sentMeter = it },
        )
        val historyCipher = ByteArrayOutputStream()
        Wye1CryptoStream.encryptStream(historyZip.toByteArray().inputStream(), historyCipher, migrationPassphrase)
        restoreFromNetworkStream(historyCipher.toByteArray())
        assertTrue("C04 sender and receiver agree on all payload bytes and file counts",
            sentMeter == receivedMeter && sentMeter["transferredFiles"] == 4L &&
            sentMeter["totalBytes"] == sentMeter["transferredBytes"] && sentMeter["totalBytes"]!! > 7L)
        val restoredHistory = JSONObject(File(migrationTarget, "memories_state.json").readText())
            .optJSONArray("archivedExchangeDiary")!!
        assertTrue("M4 migrates historical text and two independently stored voice clips without duplicating earlier entries",
            restoredHistory.length() == 3 &&
            restoredHistory.optJSONObject(0)?.optString("text") == "Old text" &&
            File(migrationTarget, "user_voice/vn_history_1.m4a").readBytes().contentEquals(voiceOne.readBytes()) &&
            File(migrationTarget, "user_voice/vn_history_2.m4a").readBytes().contentEquals(voiceTwo.readBytes()))

        val largeArchive = File(rootDir, "over_fifty_thousand_entries.zip")
        val emptySha = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        ZipOutputStream(FileOutputStream(largeArchive)).use { zip ->
            val json = StringBuilder("""{"schemaVersion":3,"files":[""")
            val state = "{}".toByteArray()
            zip.putNextEntry(ZipEntry("library_state.json"))
            zip.write(state)
            zip.closeEntry()
            val stateSha = java.security.MessageDigest.getInstance("SHA-256").digest(state)
                .joinToString("") { "%02x".format(it) }
            json.append("""{"path":"library_state.json","size":2,"sha256":"$stateSha"}""")
            repeat(50_001) { i ->
                val name = "user_photos/$i.photo"
                zip.putNextEntry(ZipEntry(name))
                zip.closeEntry()
                json.append(""",{"path":"$name","size":0,"sha256":"$emptySha"}""")
            }
            json.append("]}")
            zip.putNextEntry(ZipEntry("manifest.json"))
            zip.write(json.toString().toByteArray())
            zip.closeEntry()
        }
        BackupArchiveEngine.inspectArchive(largeArchive, 512L * 1024 * 1024)
        assertTrue("M4 validates a real archive whose entry count exceeds 50,000", BackupArchiveEngine.MAX_ARCHIVE_ENTRIES > 50_003)

        println("Backup archive matrix passed ($passed assertions)")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    $compileArgs = @('-cp', $compiler, 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler', '-no-stdlib', '-no-reflect', '-classpath', $stdlib, '-d', $classesDir, $jsonStubKt) + $stubFiles + @($errorClassifierSource, $parserSource, $backupPolicySource, $wye1CryptoSource, $backupEngineSource, (Join-Path (Split-Path $backupEngineSource) 'LanMigrationProgress.kt'), $backupSource, $testKt)
    & java @compileArgs
    if ($LASTEXITCODE -ne 0) { throw 'Kotlin compilation failed' }

    & java -cp ($classesDir + ';' + $stdlib) BackupArchiveTest $temp
    if ($LASTEXITCODE -ne 0) { throw 'Backup archive matrix failed' }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
