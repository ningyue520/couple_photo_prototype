$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$kotlinDir = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype'

$errorClassifierSource = Join-Path $kotlinDir 'ErrorClassifier.kt'
$storageGateSource = Join-Path $kotlinDir 'StorageMaintenanceGate.kt'
$vaultDataSource = Join-Path $kotlinDir 'VaultMediaDataSource.kt'
$vaultPrimitivesSource = Join-Path $kotlinDir 'VaultCryptoPrimitives.kt'
$vaultCryptoEngineSource = Join-Path $kotlinDir 'VaultCryptoEngine.kt'
$vaultJournalEngineSource = Join-Path $kotlinDir 'VaultTransferJournalEngine.kt'
$vaultControllerSource = Join-Path $kotlinDir 'VaultSecurityController.kt'
$motionParserSource = Join-Path $kotlinDir 'MotionPhotoParser.kt'
$backupPolicySource = Join-Path $kotlinDir 'BackupArchivePolicy.kt'
$wye1CryptoSource = Join-Path $kotlinDir 'Wye1CryptoStream.kt'
$backupEngineSource = Join-Path $kotlinDir 'BackupArchiveEngine.kt'
$backupSource = Join-Path $kotlinDir 'BackupArchiveController.kt'
$fingerprintSource = Join-Path $kotlinDir 'MediaFingerprintAndThumbEngine.kt'
$mainActivitySource = Join-Path $kotlinDir 'MainActivity.kt'

foreach ($src in @(
    $errorClassifierSource,
    $storageGateSource,
    $vaultDataSource,
    $vaultControllerSource,
    $motionParserSource,
    $backupSource,
    $fingerprintSource,
    $mainActivitySource
)) {
    if (!(Test-Path $src)) { throw "Required Kotlin source not found at $src" }
}

# 从真实 MainActivity.kt 精确提取 VALID_STORAGE_FILE_NAME_REGEX 与 validateStorageFileName 生产代码，确保零漂移实测。
$mainActivityRaw = Get-Content -Raw -Encoding UTF8 $mainActivitySource
$regexLineMatch = [regex]::Match($mainActivityRaw, 'private val VALID_STORAGE_FILE_NAME_REGEX = Regex\([^\r\n]+\)')
$fnStart = $mainActivityRaw.IndexOf('internal fun validateStorageFileName(')
if (!$regexLineMatch.Success -or $fnStart -lt 0) {
    throw 'Could not extract validateStorageFileName from MainActivity.kt'
}
$fnEnd = $mainActivityRaw.IndexOf("`n    }", $fnStart)
if ($fnEnd -lt 0) { throw 'Could not find end of validateStorageFileName companion block in MainActivity.kt' }
$extractedValidatorFn = $mainActivityRaw.Substring($fnStart, $fnEnd - $fnStart).Trim()
$extractedValidatorRegex = $regexLineMatch.Value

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

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v70-vault-tx-test-' + [guid]::NewGuid())
$temp = [IO.Path]::GetFullPath($temp)
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if (-not $temp.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid test temporary directory' }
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

    fun opt(key: String): Any? = map[key]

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

    fun optBoolean(key: String, fallback: Boolean = false): Boolean {
        val v = map[key]
        return when (v) {
            is Boolean -> v
            is String -> v.equals("true", ignoreCase = true)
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

    $extractedValidatorKt = Join-Path $temp 'ExtractedMainActivityValidator.kt'
    $extractedValidatorSource = @"
package com.withyou.couple_photo_prototype

internal object ExtractedMainActivityValidator {
    $extractedValidatorRegex
    $extractedValidatorFn
}
"@
    [IO.File]::WriteAllText($extractedValidatorKt, $extractedValidatorSource, [Text.UTF8Encoding]::new($false))

    $stubFiles = @()
    $stubMap = @{
        'StubSystem.kt' = @'
package android.system

import java.io.File
import java.io.IOException

object OsConstants {
    const val ENOSPC = 28
    const val EACCES = 13
    const val EPERM = 1
}

class ErrnoException(functionName: String, val errno: Int, cause: Throwable? = null) :
    Exception("$functionName failed: errno=$errno", cause)

object Os {
    fun rename(oldPath: String, newPath: String) {
        val src = File(oldPath)
        val dst = File(newPath)
        if (dst.exists()) dst.delete()
        if (!src.renameTo(dst)) throw IOException("Os.rename stub failed: $oldPath -> $newPath")
    }
}
'@
        'StubSqlite.kt' = @'
package android.database.sqlite

class SQLiteFullException(message: String = "database or disk is full") : RuntimeException(message)
'@
        'StubApp.kt' = @'
package android.app

import android.content.ContentResolver
import android.content.Context
import android.content.Intent

open class Activity : Context() {
    companion object {
        const val RESULT_OK = -1
    }
    val contentResolver: ContentResolver = ContentResolver()
    @Suppress("UNUSED_PARAMETER")
    fun startActivityForResult(intent: Intent, requestCode: Int) {}
    open val isInMultiWindowMode: Boolean
        get() = false
    open fun hasWindowFocus(): Boolean = true
}

class ActivityManager {
    class MemoryInfo {
        var totalMem: Long = 8L * 1024L * 1024L * 1024L
    }
    val memoryClass: Int = 256
    val isLowRamDevice: Boolean = false
    @Suppress("UNUSED_PARAMETER")
    fun getMemoryInfo(outInfo: MemoryInfo) {}
}
'@
        'StubContent.kt' = @'
package android.content

import android.content.res.AssetFileDescriptor
import android.net.Uri
import java.io.File
import java.io.InputStream
import java.io.OutputStream

interface SharedPreferences {
    interface Editor {
        fun putBoolean(key: String, value: Boolean): Editor
        fun putString(key: String, value: String?): Editor
        fun commit(): Boolean
        fun apply()
    }
    fun getBoolean(key: String, defValue: Boolean): Boolean
    fun getString(key: String, defValue: String?): String?
    fun edit(): Editor
}

class ContentResolver {
    @Suppress("UNUSED_PARAMETER") fun openInputStream(uri: Uri): InputStream? = null
    @Suppress("UNUSED_PARAMETER") fun openOutputStream(uri: Uri): OutputStream? = null
    @Suppress("UNUSED_PARAMETER") fun openOutputStream(uri: Uri, mode: String): OutputStream? = null
    @Suppress("UNUSED_PARAMETER") fun openAssetFileDescriptor(uri: Uri, mode: String): AssetFileDescriptor? = null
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
    @Suppress("UNUSED_PARAMETER") fun addCategory(category: String): Intent = this
    @Suppress("UNUSED_PARAMETER") fun putExtra(name: String, value: String): Intent = this
}

open class Context {
    companion object {
        const val MODE_PRIVATE = 0
        const val ACTIVITY_SERVICE = "activity"
        const val NOTIFICATION_SERVICE = "notification"
    }
    open val applicationContext: Context get() = this
    open val filesDir: File = File(".")
    open val cacheDir: File = File(".")
    private val preferenceSets = HashMap<String, SharedPreferences>()
    var failNextCommit = false
    @Suppress("UNUSED_PARAMETER")
    open fun getSystemService(name: String): Any? = null
    @Suppress("UNUSED_PARAMETER")
    open fun getSharedPreferences(name: String, mode: Int): SharedPreferences = preferenceSets.getOrPut(name) { object : SharedPreferences {
        private val map = HashMap<String, Any?>()
        override fun getBoolean(key: String, defValue: Boolean) = (map[key] as? Boolean) ?: defValue
        override fun getString(key: String, defValue: String?) = (map[key] as? String) ?: defValue
        override fun edit() = object : SharedPreferences.Editor {
            override fun putBoolean(key: String, value: Boolean): SharedPreferences.Editor { map[key] = value; return this }
            override fun putString(key: String, value: String?): SharedPreferences.Editor { map[key] = value; return this }
            override fun commit(): Boolean {
                if (failNextCommit) { failNextCommit = false; return false }
                return true
            }
            override fun apply() {}
        }
    } }
}
'@
        'StubNotification.kt' = @'
package android.app
class NotificationManager { fun cancelAll() {} }
'@
        'StubAssetFd.kt' = @'
package android.content.res

import java.io.Closeable

class AssetFileDescriptor : Closeable {
    val length: Long = -1L
    override fun close() {}
}
'@
        'StubUri.kt' = @'
package android.net

class Uri {
    companion object {
        @Suppress("UNUSED_PARAMETER")
        fun parse(uriString: String): Uri = Uri()
    }
}
'@
        'StubGraphics.kt' = @'
package android.graphics

import java.io.InputStream
import java.io.OutputStream

class SurfaceTexture

class Matrix {
    val isIdentity: Boolean = true
    @Suppress("UNUSED_PARAMETER") fun postRotate(degrees: Float): Boolean = true
    @Suppress("UNUSED_PARAMETER") fun preScale(sx: Float, sy: Float): Boolean = true
    @Suppress("UNUSED_PARAMETER") fun postScale(sx: Float, sy: Float): Boolean = true
}

class Bitmap(val width: Int = 1, val height: Int = 1) {
    enum class Config { ARGB_8888, RGB_565 }
    enum class CompressFormat { JPEG, PNG, WEBP, WEBP_LOSSY }
    var isRecycled: Boolean = false
    fun recycle() { isRecycled = true }
    @Suppress("UNUSED_PARAMETER")
    fun compress(format: CompressFormat, quality: Int, stream: OutputStream): Boolean = true
    @Suppress("UNUSED_PARAMETER")
    fun getPixels(pixels: IntArray, offset: Int, stride: Int, x: Int, y: Int, width: Int, height: Int) {}
    companion object {
        @Suppress("UNUSED_PARAMETER")
        fun createBitmap(src: Bitmap, x: Int, y: Int, w: Int, h: Int, m: Matrix, filter: Boolean): Bitmap = src
        @Suppress("UNUSED_PARAMETER")
        fun createScaledBitmap(src: Bitmap, dstWidth: Int, dstHeight: Int, filter: Boolean): Bitmap = Bitmap(dstWidth, dstHeight)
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
    fun decodeStream(input: InputStream?, outPadding: Any?, opts: Options?): Bitmap? = null
    @Suppress("UNUSED_PARAMETER")
    fun decodeFile(pathName: String, opts: Options): Bitmap? = null
    @Suppress("UNUSED_PARAMETER")
    fun decodeFile(pathName: String): Bitmap? = null
}
'@
        'StubMedia.kt' = @'
package android.media

import android.view.Surface
import java.io.Closeable

abstract class MediaDataSource : Closeable {
    abstract fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int
    abstract fun getSize(): Long
}

class AudioAttributes {
    companion object {
        const val USAGE_MEDIA = 1
        const val CONTENT_TYPE_MUSIC = 2
        const val CONTENT_TYPE_MOVIE = 3
    }
    class Builder {
        @Suppress("UNUSED_PARAMETER") fun setUsage(usage: Int): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setContentType(contentType: Int): Builder = this
        fun build(): AudioAttributes = AudioAttributes()
    }
}

class MediaMetadataRetriever {
    companion object {
        const val METADATA_KEY_DURATION = 9
        const val METADATA_KEY_HAS_AUDIO = 16
        const val METADATA_KEY_HAS_VIDEO = 17
        const val METADATA_KEY_VIDEO_WIDTH = 18
        const val METADATA_KEY_VIDEO_HEIGHT = 19
        const val METADATA_KEY_VIDEO_ROTATION = 24
    }
    @Suppress("UNUSED_PARAMETER") fun setDataSource(dataSource: MediaDataSource) {}
    @Suppress("UNUSED_PARAMETER") fun setDataSource(path: String) {}
    @Suppress("UNUSED_PARAMETER") fun extractMetadata(keyCode: Int): String? = null
    fun release() {}
}

class MediaPlayer {
    var isLooping: Boolean = false
    val isPlaying: Boolean = false
    val videoWidth: Int = 0
    val videoHeight: Int = 0
    val duration: Int = 0
    @Suppress("UNUSED_PARAMETER") fun setAudioAttributes(attr: AudioAttributes) {}
    @Suppress("UNUSED_PARAMETER") fun setSurface(surface: Surface?) {}
    @Suppress("UNUSED_PARAMETER") fun setVolume(left: Float, right: Float) {}
    @Suppress("UNUSED_PARAMETER") fun setOnPreparedListener(listener: (MediaPlayer) -> Unit) {}
    @Suppress("UNUSED_PARAMETER") fun setOnErrorListener(listener: (MediaPlayer, Int, Int) -> Boolean) {}
    @Suppress("UNUSED_PARAMETER") fun setDataSource(dataSource: MediaDataSource) {}
    fun prepareAsync() {}
    fun start() {}
    fun pause() {}
    fun stop() {}
    fun reset() {}
    fun release() {}
}
'@
        'StubOs.kt' = @'
package android.os

object Build {
    object VERSION {
        const val SDK_INT = 35
    }
    object VERSION_CODES {
        const val N = 24
        const val R = 30
    }
}

class Looper {
    companion object {
        private val main = Looper()
        fun getMainLooper(): Looper = main
        fun myLooper(): Looper = main
    }
}

class Handler(val looper: Looper) {
    fun post(r: Runnable): Boolean {
        r.run()
        return true
    }
    @Suppress("UNUSED_PARAMETER")
    fun postDelayed(r: Runnable, delayMillis: Long): Boolean {
        r.run()
        return true
    }
    @Suppress("UNUSED_PARAMETER")
    fun removeCallbacks(r: Runnable) {}
}
'@
        'StubSecurityKeystore.kt' = @'
package android.security.keystore

import java.security.InvalidKeyException
import java.security.spec.AlgorithmParameterSpec

object KeyProperties {
    const val KEY_ALGORITHM_AES = "AES"
    const val KEY_ALGORITHM_HMAC_SHA256 = "HmacSHA256"
    const val PURPOSE_ENCRYPT = 1
    const val PURPOSE_DECRYPT = 2
    const val PURPOSE_SIGN = 4
    const val PURPOSE_VERIFY = 8
    const val BLOCK_MODE_GCM = "GCM"
    const val ENCRYPTION_PADDING_NONE = "NoPadding"
    const val AUTH_BIOMETRIC_STRONG = 2
}

class KeyPermanentlyInvalidatedException(msg: String = "") : InvalidKeyException(msg)

class KeyGenParameterSpec private constructor() : AlgorithmParameterSpec {
    class Builder(@Suppress("UNUSED_PARAMETER") alias: String, @Suppress("UNUSED_PARAMETER") purposes: Int) {
        @Suppress("UNUSED_PARAMETER") fun setBlockModes(vararg modes: String): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setEncryptionPaddings(vararg paddings: String): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setKeySize(keySize: Int): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setUserAuthenticationRequired(required: Boolean): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setRandomizedEncryptionRequired(required: Boolean): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setUserAuthenticationParameters(timeout: Int, type: Int): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setInvalidatedByBiometricEnrollment(invalidated: Boolean): Builder = this
        fun build(): KeyGenParameterSpec = KeyGenParameterSpec()
    }
}
'@
        'StubView.kt' = @'
package android.view

import android.graphics.SurfaceTexture

class Surface(@Suppress("UNUSED_PARAMETER") st: SurfaceTexture) {
    fun release() {}
}

class Window {
    var flags: Int = 0
        private set
    fun addFlags(flags: Int) {
        this.flags = this.flags or flags
    }
    fun clearFlags(flags: Int) {
        this.flags = this.flags and flags.inv()
    }
    fun hasFlag(flag: Int): Boolean = (flags and flag) != 0
}

object WindowManager {
    object LayoutParams {
        const val FLAG_SECURE = 0x00002000
    }
}
'@
        'StubAndroidX.kt' = @'
package androidx.fragment.app

import android.app.Activity
import android.view.Window

open class FragmentActivity : Activity() {
    val window: Window = Window()
    val isFinishing: Boolean = false
    val isDestroyed: Boolean = false
}
'@
        'StubCoreContent.kt' = @'
package androidx.core.content

import android.content.Context
import java.util.concurrent.Executor

object ContextCompat {
    @Suppress("UNUSED_PARAMETER")
    fun getMainExecutor(context: Context): Executor = Executor { it.run() }
}
'@
        'StubExif.kt' = @'
package androidx.exifinterface.media

import java.io.InputStream

class ExifInterface {
    @Suppress("UNUSED_PARAMETER") constructor(input: InputStream)
    @Suppress("UNUSED_PARAMETER") constructor(filename: String)
    companion object {
        const val TAG_ORIENTATION = "Orientation"
        const val ORIENTATION_NORMAL = 1
        const val ORIENTATION_FLIP_HORIZONTAL = 2
        const val ORIENTATION_ROTATE_180 = 3
        const val ORIENTATION_FLIP_VERTICAL = 4
        const val ORIENTATION_TRANSPOSE = 5
        const val ORIENTATION_ROTATE_90 = 6
        const val ORIENTATION_TRANSVERSE = 7
        const val ORIENTATION_ROTATE_270 = 8
    }
    @Suppress("UNUSED_PARAMETER")
    fun getAttributeInt(tag: String, defaultValue: Int): Int = defaultValue
}
'@
        'StubBiometric.kt' = @'
package androidx.biometric

import android.content.Context
import androidx.fragment.app.FragmentActivity
import java.util.concurrent.Executor
import javax.crypto.Cipher

class BiometricManager private constructor() {
    object Authenticators {
        const val BIOMETRIC_STRONG = 15
    }
    companion object {
        const val BIOMETRIC_SUCCESS = 0
        @Suppress("UNUSED_PARAMETER")
        fun from(context: Context): BiometricManager = BiometricManager()
    }
    @Suppress("UNUSED_PARAMETER")
    fun canAuthenticate(authenticators: Int): Int = 12
}

class BiometricPrompt(
    @Suppress("UNUSED_PARAMETER") activity: FragmentActivity,
    @Suppress("UNUSED_PARAMETER") executor: Executor,
    @Suppress("UNUSED_PARAMETER") callback: AuthenticationCallback,
) {
    companion object {
        const val ERROR_USER_CANCELED = 10
        const val ERROR_NEGATIVE_BUTTON = 13
        const val ERROR_CANCELED = 5
    }
    class CryptoObject(val cipher: Cipher?)
    class AuthenticationResult(val cryptoObject: CryptoObject?)
    abstract class AuthenticationCallback {
        open fun onAuthenticationSucceeded(result: AuthenticationResult) {}
        open fun onAuthenticationError(errorCode: Int, errString: CharSequence) {}
    }
    class PromptInfo private constructor() {
        class Builder {
            @Suppress("UNUSED_PARAMETER") fun setTitle(title: CharSequence): Builder = this
            @Suppress("UNUSED_PARAMETER") fun setSubtitle(subtitle: CharSequence?): Builder = this
            @Suppress("UNUSED_PARAMETER") fun setNegativeButtonText(text: CharSequence): Builder = this
            @Suppress("UNUSED_PARAMETER") fun setAllowedAuthenticators(authenticators: Int): Builder = this
            fun build(): PromptInfo = PromptInfo()
        }
    }
    @Suppress("UNUSED_PARAMETER")
    fun authenticate(info: PromptInfo, crypto: CryptoObject) {}
    @Suppress("UNUSED_PARAMETER")
    fun authenticate(info: PromptInfo) {}
    fun cancelAuthentication() {}
}
'@
        'StubFlutter.kt' = @'
package io.flutter.plugin.common

interface BinaryMessenger

class MethodCall(val method: String, private val args: Map<String, Any?> = emptyMap()) {
    @Suppress("UNCHECKED_CAST")
    fun <T> argument(key: String): T? = args[key] as? T
}

class MethodChannel(
    @Suppress("UNUSED_PARAMETER") messenger: BinaryMessenger,
    @Suppress("UNUSED_PARAMETER") name: String,
) {
    companion object {
        @Volatile
        var lastHandler: ((MethodCall, Result) -> Unit)? = null
    }
    interface Result {
        fun success(result: Any?)
        fun error(errorCode: String, errorMessage: String?, errorDetails: Any?)
        fun notImplemented()
    }
    fun setMethodCallHandler(handler: ((MethodCall, Result) -> Unit)?) {
        lastHandler = handler
    }
}

class EventChannel {
    interface EventSink {
        fun success(event: Any?)
        fun error(errorCode: String, errorMessage: String?, errorDetails: Any?)
        fun endOfStream()
    }
}
'@
        'StubFlutterTexture.kt' = @'
package io.flutter.view

import android.graphics.SurfaceTexture

interface TextureRegistry {
    interface SurfaceTextureEntry {
        fun id(): Long
        fun surfaceTexture(): SurfaceTexture
        fun release()
    }
    fun createSurfaceTexture(): SurfaceTextureEntry
}
'@
    }

    foreach ($entry in $stubMap.GetEnumerator()) {
        $stubPath = Join-Path $temp $entry.Key
        [IO.File]::WriteAllText($stubPath, $entry.Value, [Text.UTF8Encoding]::new($false))
        $stubFiles += $stubPath
    }

    $testKt = Join-Path $temp 'V70VaultAndTxTest.kt'
    $testSource = @'
import com.withyou.couple_photo_prototype.BackupArchiveEngine
import com.withyou.couple_photo_prototype.ErrorClassifier
import com.withyou.couple_photo_prototype.ExtractedMainActivityValidator
import com.withyou.couple_photo_prototype.MediaFingerprintMath
import com.withyou.couple_photo_prototype.MemoryHmacIntegritySigner
import com.withyou.couple_photo_prototype.MotionPhotoParser
import com.withyou.couple_photo_prototype.StorageFrozenException
import com.withyou.couple_photo_prototype.StorageMaintenanceGate
import com.withyou.couple_photo_prototype.VaultCryptoEngine
import com.withyou.couple_photo_prototype.VaultException
import com.withyou.couple_photo_prototype.VaultHeaderData
import com.withyou.couple_photo_prototype.VaultSecurityController
import com.withyou.couple_photo_prototype.VaultMediaDataSource
import com.withyou.couple_photo_prototype.VaultMode
import com.withyou.couple_photo_prototype.VaultTransferJournalEngine
import com.withyou.couple_photo_prototype.Wye1CryptoStream
import com.withyou.couple_photo_prototype.WyvmInputStream
import com.withyou.couple_photo_prototype.WyvmRandomAccessReader
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.StandardCharsets
import java.util.Arrays
import java.util.Random
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.ZipFile
import javax.crypto.AEADBadTagException

object V70VaultAndTxTest {
    private var passed = 0

    private fun assertTrue(name: String, condition: Boolean, detail: String = "") {
        if (!condition) {
            throw AssertionError("FAILED: $name${if (detail.isNotEmpty()) " ($detail)" else ""}")
        }
        passed++
    }

    private fun expectAeadFailure(name: String, block: () -> Unit) {
        try {
            block()
            throw AssertionError("FAILED: $name (expected AEADBadTagException or IOException(AEADBadTagException), but succeeded)")
        } catch (error: AEADBadTagException) {
            passed++
        } catch (error: IOException) {
            if (error.cause is AEADBadTagException) {
                passed++
            } else {
                throw AssertionError("FAILED: $name (unexpected IOException without AEADBadTagException cause: $error)", error)
            }
        }
    }

    private fun expectVaultError(name: String, expectedCode: String, block: () -> Unit): VaultException {
        try {
            block()
            throw AssertionError("FAILED: $name (expected VaultException($expectedCode), but succeeded)")
        } catch (error: VaultException) {
            assertTrue("$name -> code=$expectedCode", error.errorCode == expectedCode, "actual=${error.errorCode}")
            return error
        }
    }

    private fun expectBackupError(name: String, expectedCode: String, block: () -> Unit) {
        try {
            block()
            throw AssertionError("FAILED: $name (expected BackupException($expectedCode), but succeeded)")
        } catch (error: BackupArchiveEngine.BackupException) {
            assertTrue("$name -> code=$expectedCode", error.errorCode == expectedCode, "actual=${error.errorCode}")
        }
    }

    private fun generateDeterministicBytes(size: Int, seed: Long): ByteArray {
        val rng = Random(seed)
        val out = ByteArray(size)
        rng.nextBytes(out)
        return out
    }

    private fun buildFakePhotoBytes(tag: Int): ByteArray {
        val payload = ByteArray(128) { i -> ((i + tag) and 0xFF).toByte() }
        // 标准 JPEG SOI + EOI 头尾
        payload[0] = 0xFF.toByte()
        payload[1] = 0xD8.toByte()
        payload[payload.size - 2] = 0xFF.toByte()
        payload[payload.size - 1] = 0xD9.toByte()
        return payload
    }

    private fun isValidFakePhoto(file: File): Boolean = file.isFile && file.length() >= 4L

    @JvmStatic
    fun main(args: Array<String>) {
        val rootDir = File(args[0]).apply { mkdirs() }
        run {
            val healthy = File(rootDir, "published.fixture").apply { writeText("original") }
            val missing = File(rootDir, "missing.fixture")
            val failed = runCatching { VaultCryptoEngine.defaultJvmRename(missing, healthy) }
            assertTrue("Failed vault publication preserves prior data",
                failed.isFailure && healthy.isFile && healthy.readText() == "original")
        }
        val dek = VaultCryptoEngine.randomBytes(VaultCryptoEngine.DEK_SIZE_BYTES)
        val wrongDek = VaultCryptoEngine.randomBytes(VaultCryptoEngine.DEK_SIZE_BYTES)

        // =====================================================================
        // 1. WYVM 64KB 分块加解密矩阵：0B / 单块 / 精确边界 / 跨多块 250KB + 随机偏移读
        // =====================================================================
        run {
            val testSizes = listOf(0, 1, 4096, 65_535, 65_536, 65_537, 131_072, 250_000)
            for ((idx, plainSize) in testSizes.withIndex()) {
                val plain = generateDeterministicBytes(plainSize, 1000L + idx)
                val srcFile = File(rootDir, "plain_$plainSize.bin").apply { writeBytes(plain) }
                val wyvmFile = File(rootDir, "enc_$plainSize.wyvm")
                val restoredFile = File(rootDir, "dec_$plainSize.bin")

                val encPlainLen = VaultCryptoEngine.encryptFileToWyvm(srcFile, wyvmFile, dek)
                assertTrue("WYVM encrypt returns exact plainSize=$plainSize", encPlainLen == plainSize.toLong())

                val expectedEncSize = VaultCryptoEngine.expectedWyvmEncryptedSize(
                    plainSize.toLong(),
                    VaultCryptoEngine.WYVM_DEFAULT_CHUNK_SIZE,
                )
                assertTrue(
                    "WYVM encrypted size exact for plainSize=$plainSize",
                    wyvmFile.length() == expectedEncSize,
                    "actual=${wyvmFile.length()} expected=$expectedEncSize",
                )

                val decPlainLen = VaultCryptoEngine.decryptWyvmToFile(wyvmFile, restoredFile, dek)
                assertTrue(
                    "WYVM stream decrypt exact byte match for plainSize=$plainSize",
                    decPlainLen == plainSize.toLong() && restoredFile.readBytes().contentEquals(plain),
                )

                val memBytes = VaultCryptoEngine.decryptWyvmToMemory(wyvmFile, dek)
                assertTrue(
                    "WYVM memory decrypt exact byte match for plainSize=$plainSize",
                    memBytes.contentEquals(plain),
                )
            }

            // 重点验证 250KB（4 块：64K + 64K + 64K + ~53.4K）的非对齐任意 position 随机偏移读与跨块读
            val largePlain = generateDeterministicBytes(250_000, 998877L)
            val largeSrc = File(rootDir, "video_250k.mp4").apply { writeBytes(largePlain) }
            val largeWyvm = File(rootDir, "video_250k.wyvm")
            VaultCryptoEngine.encryptFileToWyvm(largeSrc, largeWyvm, dek)

            VaultMediaDataSource(largeWyvm, dek, maxCachedChunks = 2).use { ds ->
                assertTrue("VaultMediaDataSource.getSize() == 250000", ds.getSize() == 250_000L)

                val crossRanges = listOf(
                    0L to 17,
                    65_530L to 20,
                    65_535L to 2,
                    131_060L to 65_560,
                    249_990L to 50,
                    249_999L to 1,
                )
                for ((pos, reqLen) in crossRanges) {
                    val buf = ByteArray(reqLen + 8)
                    val read = ds.readAt(pos, buf, 4, reqLen)
                    val expectedLen = minOf(reqLen.toLong(), largePlain.size.toLong() - pos).toInt()
                    val expectedSlice = largePlain.copyOfRange(pos.toInt(), pos.toInt() + expectedLen)
                    val actualSlice = buf.copyOfRange(4, 4 + read)
                    assertTrue(
                        "Random cross-chunk readAt(pos=$pos, len=$reqLen) exact match",
                        read == expectedLen && actualSlice.contentEquals(expectedSlice),
                    )
                }

                val rng = Random(42L)
                for (round in 0 until 40) {
                    val pos = rng.nextInt(largePlain.size).toLong()
                    val reqLen = 1 + rng.nextInt(90_000)
                    val buf = ByteArray(reqLen)
                    val read = ds.readAt(pos, buf, 0, reqLen)
                    val expectedLen = minOf(reqLen.toLong(), largePlain.size.toLong() - pos).toInt()
                    val expectedSlice = largePlain.copyOfRange(pos.toInt(), pos.toInt() + expectedLen)
                    val actualSlice = buf.copyOfRange(0, read)
                    assertTrue(
                        "Fuzz random readAt #$round (pos=$pos, len=$reqLen)",
                        read == expectedLen && actualSlice.contentEquals(expectedSlice),
                    )
                }

                val eofBuf = ByteArray(16)
                assertTrue("readAt at EOF returns -1", ds.readAt(250_000L, eofBuf, 0, 16) == -1)
                assertTrue("readAt past EOF returns -1", ds.readAt(300_000L, eofBuf, 0, 16) == -1)
                assertTrue("readAt size=0 returns 0", ds.readAt(123L, eofBuf, 0, 0) == 0)
            }

            WyvmRandomAccessReader(largeWyvm, dek, maxCachedChunks = 2).use { reader ->
                val tmp = ByteArray(32)
                reader.readAt(0L, tmp, 0, 32)
                reader.readAt(65_536L, tmp, 0, 32)
                reader.readAt(131_072L, tmp, 0, 32)
                assertTrue(
                    "LRU cache strictly bounded to maxCachedChunks=2",
                    reader.cachedChunkCountForTest() == 2,
                    "cached=${reader.cachedChunkCountForTest()}",
                )

                val stream = WyvmInputStream(reader)
                val first32 = ByteArray(32)
                assertTrue("WyvmInputStream initial read", stream.read(first32) == 32)
                assertTrue("WyvmInputStream first 32 bytes match", first32.contentEquals(largePlain.copyOfRange(0, 32)))
                stream.mark(1024)
                val skipped = stream.skip(1000L)
                assertTrue("WyvmInputStream skip 1000", skipped == 1000L)
                stream.reset()
                stream.seekToStart()
                val baos = ByteArrayOutputStream()
                val copyBuf = ByteArray(7777)
                while (true) {
                    val n = stream.read(copyBuf)
                    if (n <= 0) break
                    baos.write(copyBuf, 0, n)
                }
                assertTrue("WyvmInputStream full unaligned read exact match", baos.toByteArray().contentEquals(largePlain))

                reader.close()
                assertTrue("Reader close clears cache and marks closed", reader.isClosed && reader.cachedChunkCountForTest() == 0)
                assertTrue("Reader readAt after close returns -1", reader.readAt(0L, tmp, 0, 16) == -1)
            }

            val zeroWyvm = File(rootDir, "enc_0.wyvm")
            VaultMediaDataSource(zeroWyvm, dek).use { ds0 ->
                assertTrue("Zero-byte WYVM getSize() == 0", ds0.getSize() == 0L)
                assertTrue("Zero-byte WYVM readAt(0) returns -1", ds0.readAt(0L, ByteArray(8), 0, 8) == -1)
            }
        }

        // =====================================================================
        // 2. WYVM 完整性防篡改测试：1B 篡改 / 截断 / 改 Header 隐藏截断 / 块交换 / 跨文件嫁接 / 错密钥
        // =====================================================================
        run {
            val basePlain = generateDeterministicBytes(150_000, 314159L)
            val baseSrc = File(rootDir, "tamper_src.bin").apply { writeBytes(basePlain) }
            val baseWyvm = File(rootDir, "tamper_base.wyvm")
            VaultCryptoEngine.encryptFileToWyvm(baseSrc, baseWyvm, dek)
            val originalEncBytes = baseWyvm.readBytes()

            val flipOffsets = listOf(
                24,
                36,
                VaultCryptoEngine.WYVM_HEADER_SIZE + 100,
                VaultCryptoEngine.wyvmChunkFileOffset(65_536, 1).toInt() + 100,
                originalEncBytes.size - 1,
            )
            for (flipPos in flipOffsets) {
                val mutated = originalEncBytes.copyOf()
                mutated[flipPos] = (mutated[flipPos].toInt() xor 0x01).toByte()
                val badFile = File(rootDir, "tamper_flip_$flipPos.wyvm").apply { writeBytes(mutated) }
                expectAeadFailure("Bit flip at offset=$flipPos rejected with AEADBadTagException") {
                    VaultCryptoEngine.decryptWyvmToMemory(badFile, dek)
                }
            }

            val zeroBytes = File(rootDir, "enc_0.wyvm").readBytes()
            zeroBytes[zeroBytes.size - 1] = (zeroBytes[zeroBytes.size - 1].toInt() xor 0x80).toByte()
            val badZero = File(rootDir, "tamper_zero.wyvm").apply { writeBytes(zeroBytes) }
            expectAeadFailure("Zero-byte WYVM tag flip rejected on open") {
                WyvmRandomAccessReader(badZero, dek).use { }
            }

            val trunc1 = File(rootDir, "tamper_trunc1.wyvm").apply {
                writeBytes(originalEncBytes.copyOf(originalEncBytes.size - 1))
            }
            expectAeadFailure("Truncated 1 byte rejected") {
                VaultCryptoEngine.decryptWyvmToMemory(trunc1, dek)
            }

            val append1 = File(rootDir, "tamper_append1.wyvm").apply {
                writeBytes(originalEncBytes + byteArrayOf(0x00))
            }
            expectAeadFailure("Trailing garbage byte rejected") {
                VaultCryptoEngine.decryptWyvmToMemory(append1, dek)
            }

            val twoChunkSize = VaultCryptoEngine.expectedWyvmEncryptedSize(131_072L, 65_536).toInt()
            val forgedTrunc = originalEncBytes.copyOf(twoChunkSize)
            ByteBuffer.wrap(forgedTrunc, 12, 8).order(ByteOrder.BIG_ENDIAN).putLong(131_072L)
            val forgedFile = File(rootDir, "tamper_forged_trunc.wyvm").apply { writeBytes(forgedTrunc) }
            expectAeadFailure("Forged header plainSize + dropped final chunk rejected by AAD") {
                VaultCryptoEngine.decryptWyvmToMemory(forgedFile, dek)
            }

            val chunkEncLen = 65_536 + VaultCryptoEngine.GCM_TAG_BYTES
            val swapped = originalEncBytes.copyOf()
            val c0Start = VaultCryptoEngine.wyvmChunkFileOffset(65_536, 0).toInt()
            val c1Start = VaultCryptoEngine.wyvmChunkFileOffset(65_536, 1).toInt()
            val c0Copy = swapped.copyOfRange(c0Start, c0Start + chunkEncLen)
            System.arraycopy(swapped, c1Start, swapped, c0Start, chunkEncLen)
            System.arraycopy(c0Copy, 0, swapped, c1Start, chunkEncLen)
            val swappedFile = File(rootDir, "tamper_swapped.wyvm").apply { writeBytes(swapped) }
            expectAeadFailure("Swapping chunk 0 and chunk 1 rejected by AAD + chunkIndex nonce") {
                VaultCryptoEngine.decryptWyvmToMemory(swappedFile, dek)
            }

            val otherSrc = File(rootDir, "tamper_other.bin").apply { writeBytes(generateDeterministicBytes(150_000, 777777L)) }
            val otherWyvm = File(rootDir, "tamper_other.wyvm")
            VaultCryptoEngine.encryptFileToWyvm(otherSrc, otherWyvm, dek)
            val otherEncBytes = otherWyvm.readBytes()
            val grafted = originalEncBytes.copyOf()
            System.arraycopy(otherEncBytes, c0Start, grafted, c0Start, chunkEncLen)
            val graftedFile = File(rootDir, "tamper_grafted.wyvm").apply { writeBytes(grafted) }
            expectAeadFailure("Cross-file chunk graft rejected by fileId AAD + baseNonce") {
                VaultCryptoEngine.decryptWyvmToMemory(graftedFile, dek)
            }

            expectAeadFailure("Wrong DEK rejected with AEADBadTagException") {
                VaultCryptoEngine.decryptWyvmToMemory(baseWyvm, wrongDek)
            }
        }

        // =====================================================================
        // 3. 双密码（主/伪装）、防篡改 Header、30s/60s/300s 退避冷却、改密重封、WYVS 跨模式隔离
        // =====================================================================
        run {
            val signerKey = VaultCryptoEngine.randomBytes(32)
            val signer = MemoryHmacIntegritySigner("device-key-1", signerKey)
            var fakeNowMs = 1_700_000_000_000L

            expectVaultError("Short PIN rejected", VaultCryptoEngine.ERR_INVALID_PIN) {
                VaultCryptoEngine.validatePinPair("123", null)
            }
            expectVaultError("Alpha PIN rejected", VaultCryptoEngine.ERR_INVALID_PIN) {
                VaultCryptoEngine.validatePinPair("12ab", null)
            }
            expectVaultError("Long 9-digit PIN rejected", VaultCryptoEngine.ERR_INVALID_PIN) {
                VaultCryptoEngine.validatePinPair("123456789", null)
            }
            expectVaultError("Identical primary and decoy PIN rejected", VaultCryptoEngine.ERR_SAME_PIN_NOT_ALLOWED) {
                VaultCryptoEngine.validatePinPair("246810", "246810")
            }

            val (defaultIterHeader, defaultDek) = VaultCryptoEngine.createInitialHeader(
                primaryPin = "135790",
                decoyPin = "246801",
                signer = signer,
                nowMs = fakeNowMs,
            )
            assertTrue(
                "Default PBKDF2 iterations == 120,000",
                defaultIterHeader.iterations == 120_000 && defaultDek.size == 32,
            )
            Arrays.fill(defaultDek, 0.toByte())

            val (initHeader, initialPrimaryDek) = VaultCryptoEngine.createInitialHeader(
                primaryPin = "135790",
                decoyPin = "246801",
                signer = signer,
                nowMs = fakeNowMs,
                iterations = 10_000,
            )
            val serialized = VaultCryptoEngine.serializeHeader(initHeader)
            var currentHeader: VaultHeaderData = VaultCryptoEngine.parseHeader(serialized)
            assertTrue("Header JSON roundtrip preserves integrity MAC", VaultCryptoEngine.verifyHeaderIntegrity(currentHeader, signer))

            val primaryUnlock = VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "135790", signer, fakeNowMs) {
                currentHeader = it
            }
            val decoyUnlock = VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "246801", signer, fakeNowMs) {
                currentHeader = it
            }
            assertTrue("Primary PIN unlocks PRIMARY with initial DEK", primaryUnlock.mode == VaultMode.PRIMARY && primaryUnlock.dek.contentEquals(initialPrimaryDek))
            assertTrue("Decoy PIN unlocks DECOY with distinct DEK", decoyUnlock.mode == VaultMode.DECOY && !decoyUnlock.dek.contentEquals(primaryUnlock.dek))
            try {
                VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "246801", signer, fakeNowMs, allowDecoy = false) {
                    currentHeader = it
                }
                throw AssertionError("Guest owner verification accepted a decoy PIN")
            } catch (error: VaultException) {
                assertTrue("Guest verification rejects decoy as an incorrect PIN", error.errorCode == VaultCryptoEngine.ERR_WRONG_PIN)
                assertTrue("Guest decoy attempt increments the existing failure counter", currentHeader.failedAttempts == 1)
            }
            VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "135790", signer, fakeNowMs, allowDecoy = false) {
                currentHeader = it
            }.dek.fill(0)
            assertTrue("Guest owner verification resets the failure counter", currentHeader.failedAttempts == 0)

            val primaryStateJson = """{"schemaVersion":1,"items":[{"id":"secret-1","caption":"只有我们知道"}]}"""
            val encryptedPrimaryState = VaultCryptoEngine.encryptVaultState(primaryStateJson, primaryUnlock.dek, VaultMode.PRIMARY)
            val decryptedPrimaryState = VaultCryptoEngine.decryptVaultState(encryptedPrimaryState, primaryUnlock.dek, VaultMode.PRIMARY)
            assertTrue("WYVS primary state roundtrip exact match", decryptedPrimaryState == primaryStateJson)
            expectAeadFailure("WYVS decoy DEK cannot decrypt primary state") {
                VaultCryptoEngine.decryptVaultState(encryptedPrimaryState, decoyUnlock.dek, VaultMode.DECOY)
            }
            expectAeadFailure("WYVS cross-mode swap (same DEK, wrong mode AAD) rejected") {
                VaultCryptoEngine.decryptVaultState(encryptedPrimaryState, primaryUnlock.dek, VaultMode.DECOY)
            }

            for (attempt in 1..4) {
                fakeNowMs += 1_000L
                val err = expectVaultError("Wrong PIN attempt #$attempt", VaultCryptoEngine.ERR_WRONG_PIN) {
                    VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "000000", signer, fakeNowMs) {
                        currentHeader = it
                    }
                }
                val d = err.details!!
                assertTrue(
                    "Attempt #$attempt has no cooldown and remainingAttempts=${5 - attempt}",
                    d["failedAttempts"] == attempt &&
                        d["lockoutRemainingMs"] == 0L &&
                        d["remainingAttempts"] == (5 - attempt),
                    "details=$d",
                )
            }

            fakeNowMs += 1_000L
            val err5 = expectVaultError("Wrong PIN attempt #5 triggers 30s cooldown", VaultCryptoEngine.ERR_WRONG_PIN) {
                VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "000000", signer, fakeNowMs) {
                    currentHeader = it
                }
            }
            val d5 = err5.details!!
            assertTrue(
                "Attempt #5 details report 30,000ms cooldown",
                d5["failedAttempts"] == 5 &&
                    d5["lockoutRemainingMs"] == 30_000L &&
                    d5["lockoutRemainingSeconds"] == 30L &&
                    d5["remainingAttempts"] == 0,
                "details=$d5",
            )

            fakeNowMs += 10_000L
            val cooldownErr = expectVaultError("Correct PIN blocked during 30s cooldown", VaultCryptoEngine.ERR_VAULT_LOCKED_COOLDOWN) {
                VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "135790", signer, fakeNowMs) {
                    currentHeader = it
                }
            }
            val dc = cooldownErr.details!!
            assertTrue(
                "Cooldown remaining == 20,000ms",
                dc["lockoutRemainingMs"] == 20_000L &&
                    dc["lockoutRemainingSeconds"] == 20L,
                "details=$dc",
            )

            val rollbackErr = expectVaultError("Clock rollback cannot bypass cooldown", VaultCryptoEngine.ERR_VAULT_LOCKED_COOLDOWN) {
                VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "135790", signer, fakeNowMs - 3_600_000L) {
                    currentHeader = it
                }
            }
            assertTrue("Clock rollback preserves 30s lockout", (rollbackErr.details!!["lockoutRemainingMs"] as Long) == 30_000L)

            fakeNowMs += 20_001L
            val err6 = expectVaultError("Wrong PIN attempt #6 triggers 60s cooldown", VaultCryptoEngine.ERR_WRONG_PIN) {
                VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "000000", signer, fakeNowMs) {
                    currentHeader = it
                }
            }
            assertTrue("Attempt #6 cooldown == 60,000ms", err6.details!!["lockoutRemainingMs"] == 60_000L)

            fakeNowMs += 60_001L
            val err7 = expectVaultError("Wrong PIN attempt #7 triggers 300s cooldown", VaultCryptoEngine.ERR_WRONG_PIN) {
                VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "000000", signer, fakeNowMs) {
                    currentHeader = it
                }
            }
            assertTrue("Attempt #7 cooldown == 300,000ms", err7.details!!["lockoutRemainingMs"] == 300_000L)

            fakeNowMs += 300_001L
            val err8 = expectVaultError("Wrong PIN attempt #8 stays 300s cooldown", VaultCryptoEngine.ERR_WRONG_PIN) {
                VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "000000", signer, fakeNowMs) {
                    currentHeader = it
                }
            }
            assertTrue("Attempt #8 cooldown == 300,000ms", err8.details!!["lockoutRemainingMs"] == 300_000L)

            val tamperedJson = JSONObject(VaultCryptoEngine.serializeHeader(currentHeader)).apply {
                optJSONObject("security")!!.put("failedAttempts", 0).put("lockoutUntilMs", 0L)
            }.toString()
            val tamperedHeader = VaultCryptoEngine.parseHeader(tamperedJson)
            assertTrue("Tampered security block fails MAC check", !VaultCryptoEngine.verifyHeaderIntegrity(tamperedHeader, signer))
            val tamperErr = expectVaultError("Tampered header enforces 300s cooldown", VaultCryptoEngine.ERR_VAULT_LOCKED_COOLDOWN) {
                VaultCryptoEngine.verifyPinAndUnlock(tamperedHeader, "135790", signer, fakeNowMs) {
                    currentHeader = it
                }
            }
            assertTrue("Tamper penalty == 300,000ms", tamperErr.details!!["lockoutRemainingMs"] == 300_000L)

            // P1-2: 离线篡改 macKeyId + 清零失败次数企图单行绕过 HMAC -> 本机已绑定态(allowCrossDeviceMigration=false)必须立刻拦截并罚锁 300s
            val forgedKeyIdJson = JSONObject(VaultCryptoEngine.serializeHeader(currentHeader)).apply {
                optJSONObject("security")!!
                    .put("macKeyId", "attacker-forged-key-id")
                    .put("failedAttempts", 0)
                    .put("lockoutUntilMs", 0L)
            }.toString()
            val forgedKeyIdHeader = VaultCryptoEngine.parseHeader(forgedKeyIdJson)
            assertTrue(
                "Forged macKeyId fails MAC check when device is already bound",
                !VaultCryptoEngine.verifyHeaderIntegrity(forgedKeyIdHeader, signer, allowCrossDeviceMigration = false),
            )
            expectVaultError("Forged macKeyId blocked with 300s cooldown on PIN unlock", VaultCryptoEngine.ERR_VAULT_LOCKED_COOLDOWN) {
                VaultCryptoEngine.verifyPinAndUnlock(forgedKeyIdHeader, "135790", signer, fakeNowMs, allowCrossDeviceMigration = false) {
                    currentHeader = it
                }
            }

            // P1-3: 生物识别解锁前置校验：冷却期与被篡改 Header 均直接拦截，绝不绕过冷却
            expectVaultError("Biometric unlock blocked during active cooldown", VaultCryptoEngine.ERR_VAULT_LOCKED_COOLDOWN) {
                VaultCryptoEngine.checkBiometricUnlockPreconditions(
                    header = currentHeader,
                    signer = signer,
                    nowMs = fakeNowMs,
                    allowCrossDeviceMigration = false,
                ) { currentHeader = it }
            }
            expectVaultError("Biometric unlock blocks forged macKeyId tamper", VaultCryptoEngine.ERR_VAULT_LOCKED_COOLDOWN) {
                VaultCryptoEngine.checkBiometricUnlockPreconditions(
                    header = forgedKeyIdHeader,
                    signer = signer,
                    nowMs = fakeNowMs,
                    allowCrossDeviceMigration = false,
                ) { currentHeader = it }
            }

            fakeNowMs += 300_001L
            val recovered = VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "135790", signer, fakeNowMs) {
                currentHeader = it
            }
            assertTrue(
                "Unlock after cooldown clears failedAttempts & lockoutUntilMs",
                recovered.mode == VaultMode.PRIMARY &&
                    currentHeader.failedAttempts == 0 &&
                    currentHeader.lockoutUntilMs == 0L,
            )

            // P1-6: 在伪装空间预先加密一份 WYVS 伪装状态，随后在 PRIMARY 模式调用 changePins(existingDecoyDek = null) 重设伪装密码，
            // 验证通过 decoyWrappedByPrimary 自动保住原伪装 DEK，旧伪装密文 100% 可正常解密绝不变砖！
            val decoyStateJson = """{"schemaVersion":1,"items":[{"id":"decoy-1","caption":"风景照"}]}"""
            val encryptedDecoyState = VaultCryptoEngine.encryptVaultState(decoyStateJson, decoyUnlock.dek, VaultMode.DECOY)

            expectVaultError("Decoy PIN rejected by primary changePins", VaultCryptoEngine.ERR_WRONG_PIN) {
                VaultCryptoEngine.changePins(
                    header = currentHeader,
                    currentPrimaryPin = "246801",
                    newPrimaryPin = "998877",
                    newDecoyPin = "112233",
                    existingDecoyDek = null,
                    signer = signer,
                    nowMs = fakeNowMs,
                ) { currentHeader = it }
            }
            val (_, rewrappedDek) = VaultCryptoEngine.changePins(
                header = currentHeader,
                currentPrimaryPin = "135790",
                newPrimaryPin = "998877",
                newDecoyPin = "112233",
                existingDecoyDek = null, // 真实 PRIMARY 解锁态下不持内存 decoyDek，依靠 decoyWrappedByPrimary 恢复
                signer = signer,
                nowMs = fakeNowMs,
            ) { currentHeader = it }
            assertTrue("changePins preserves exact primary DEK bytes", rewrappedDek.contentEquals(initialPrimaryDek))
            expectVaultError("Old primary PIN fails after changePins", VaultCryptoEngine.ERR_WRONG_PIN) {
                VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "135790", signer, fakeNowMs) { currentHeader = it }
            }
            val newPrimaryUnlock = VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "998877", signer, fakeNowMs) {
                currentHeader = it
            }
            assertTrue(
                "New primary PIN unlocks original DEK and reads previously encrypted WYVS state",
                VaultCryptoEngine.decryptVaultState(encryptedPrimaryState, newPrimaryUnlock.dek, VaultMode.PRIMARY) == primaryStateJson,
            )
            val newDecoyUnlock = VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "112233", signer, fakeNowMs) {
                currentHeader = it
            }
            assertTrue(
                "P1-6: New decoy PIN after primary changePins preserves original decoy DEK & decrypts existing decoy state",
                newDecoyUnlock.mode == VaultMode.DECOY &&
                    newDecoyUnlock.dek.contentEquals(decoyUnlock.dek) &&
                    VaultCryptoEngine.decryptVaultState(encryptedDecoyState, newDecoyUnlock.dek, VaultMode.DECOY) == decoyStateJson,
            )

            // P1-1 + P0-N15: 伪装模式下调用 changeDecoyPinInDecoyMode 修改当前密码：
            // 1) 严禁在伪装路径探测 header.primary（防无冷却主密码碰撞预言机），即使输入值恰等于主密码也仅静默重封 decoy DEK 且 verifyPinAndUnlock 仍优先进入 PRIMARY；
            // 2) 正常修改仅重封 decoy DEK，不动主密码，旧伪装密文继续可读
            val (_, oracleFreeDecoyDek) = VaultCryptoEngine.changeDecoyPinInDecoyMode(
                header = currentHeader,
                currentDecoyPin = "112233",
                newDecoyPin = "998877",
                signer = signer,
                nowMs = fakeNowMs,
            ) { currentHeader = it }
            val primaryPrecedenceUnlock = VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "998877", signer, fakeNowMs) {
                currentHeader = it
            }
            assertTrue(
                "P0-N15: Decoy pin change does not probe primary PIN (oracle-free) while primary unlock keeps strict precedence",
                oracleFreeDecoyDek.contentEquals(decoyUnlock.dek) &&
                    primaryPrecedenceUnlock.mode == VaultMode.PRIMARY &&
                    primaryPrecedenceUnlock.dek.contentEquals(initialPrimaryDek),
            )
            val (_, updatedDecoyDek) = VaultCryptoEngine.changeDecoyPinInDecoyMode(
                header = currentHeader,
                currentDecoyPin = "998877",
                newDecoyPin = "556677",
                signer = signer,
                nowMs = fakeNowMs,
            ) { currentHeader = it }
            assertTrue("P1-1: Decoy mode pin change preserves exact decoy DEK", updatedDecoyDek.contentEquals(decoyUnlock.dek))
            val decoyAfterSelfChange = VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "556677", signer, fakeNowMs) {
                currentHeader = it
            }
            val primaryAfterDecoyChange = VaultCryptoEngine.verifyPinAndUnlock(currentHeader, "998877", signer, fakeNowMs) {
                currentHeader = it
            }
            assertTrue(
                "P1-1: After decoy self pin change, new decoy PIN works and primary PIN/DEK stay untouched",
                decoyAfterSelfChange.mode == VaultMode.DECOY &&
                    VaultCryptoEngine.decryptVaultState(encryptedDecoyState, decoyAfterSelfChange.dek, VaultMode.DECOY) == decoyStateJson &&
                    primaryAfterDecoyChange.mode == VaultMode.PRIMARY &&
                    primaryAfterDecoyChange.dek.contentEquals(initialPrimaryDek),
            )

            // 跨设备备份恢复一次性迁移（allowCrossDeviceMigration = true）正常放行重签；未授权迁移（默认 false）严格拒签
            val newDeviceSigner = MemoryHmacIntegritySigner("device-key-2", VaultCryptoEngine.randomBytes(32))
            assertTrue(
                "New device signer rejected by default without explicit migration flag",
                !VaultCryptoEngine.verifyHeaderIntegrity(currentHeader, newDeviceSigner, allowCrossDeviceMigration = false),
            )
            val migratedUnlock = VaultCryptoEngine.verifyPinAndUnlock(
                header = currentHeader,
                pin = "998877",
                signer = newDeviceSigner,
                nowMs = fakeNowMs,
                allowCrossDeviceMigration = true,
            ) { currentHeader = it }
            assertTrue(
                "Cross-device restored vault unlocks with explicit migration flag and re-signs with new device MAC",
                migratedUnlock.mode == VaultMode.PRIMARY &&
                    currentHeader.macKeyId == "device-key-2" &&
                    VaultCryptoEngine.verifyHeaderIntegrity(currentHeader, newDeviceSigner, allowCrossDeviceMigration = false),
            )
        }

        // =====================================================================
        // 4. Base64 API24 兼容编解码、路径安全校验、动图魔数识别、StorageMaintenanceGate 与 ErrorClassifier 脱敏
        // =====================================================================
        run {
            for (len in listOf(0, 1, 2, 3, 4, 15, 16, 32, 65, 255)) {
                val sample = generateDeterministicBytes(len, 555L + len)
                val b64 = VaultCryptoEngine.encodeBase64(sample)
                val decoded = VaultCryptoEngine.decodeBase64(b64)
                assertTrue("Pure Kotlin Base64 roundtrip len=$len", decoded.contentEquals(sample))
            }
            expectVaultError("Base64 rejects invalid length", VaultCryptoEngine.ERR_CORRUPT_VAULT) {
                VaultCryptoEngine.decodeBase64("abc")
            }
            expectVaultError("Base64 rejects illegal char", VaultCryptoEngine.ERR_CORRUPT_VAULT) {
                VaultCryptoEngine.decodeBase64("ab$=")
            }

            assertTrue("Safe vault file name accepted", VaultCryptoEngine.isSafeVaultFileName("550e8400-e29b-41d4-a716-446655440000.wyvm"))
            for (badName in listOf("", " ", "../secret.wyvm", "a/b.wyvm", "a\\b.wyvm", ".hidden.wyvm", "foo..bar.wyvm")) {
                assertTrue("Unsafe vault file name rejected: '$badName'", !VaultCryptoEngine.isSafeVaultFileName(badName))
            }
            assertTrue("Restore targetDir allows user_photos & user_audio", VaultCryptoEngine.isAllowedRestoreTargetDir("user_photos") && VaultCryptoEngine.isAllowedRestoreTargetDir("user_audio"))
            assertTrue("Restore targetDir rejects vault_media & traversal", !VaultCryptoEngine.isAllowedRestoreTargetDir("vault_media") && !VaultCryptoEngine.isAllowedRestoreTargetDir("../files"))

            // P0-5: 实况伴生视频还原扩展名 motion.mp4 显式放行，其余非法/多点路径严格拦截回退
            assertTrue(
                "sanitizeRestoreExtension allows motion.mp4 in user_photos",
                VaultCryptoEngine.sanitizeRestoreExtension("motion.mp4", "user_photos") == "motion.mp4" &&
                    VaultCryptoEngine.sanitizeRestoreExtension(".MOTION.MP4", "user_photos") == "motion.mp4",
            )
            assertTrue(
                "sanitizeRestoreExtension rejects motion.mp4 in user_audio and blocks traversal/multi-dot",
                VaultCryptoEngine.sanitizeRestoreExtension("motion.mp4", "user_audio") == "audio" &&
                    VaultCryptoEngine.sanitizeRestoreExtension("photo", "user_photos") == "photo" &&
                    VaultCryptoEngine.sanitizeRestoreExtension("m4a", "user_audio") == "m4a" &&
                    VaultCryptoEngine.sanitizeRestoreExtension("../evil.mp4", "user_photos") == "photo" &&
                    VaultCryptoEngine.sanitizeRestoreExtension("a.b.mp4", "user_photos") == "photo" &&
                    VaultCryptoEngine.sanitizeRestoreExtension(null, "user_photos") == "photo" &&
                    VaultCryptoEngine.sanitizeRestoreExtension("", "user_audio") == "audio",
            )

            // P0-3: encryptFileIntoVault 源文件严格限定在 user_photos/ 与 user_audio/ 单层合法文件，拦截跨分舱与敏感状态文件
            val sandboxFilesDir = File(rootDir, "p03_files_dir").apply { mkdirs() }
            val sandboxCacheDir = File(rootDir, "p03_cache_dir").apply { mkdirs() }
            val safePhoto = File(sandboxFilesDir, "user_photos/ok_1.photo").apply { parentFile!!.mkdirs(); writeBytes(buildFakePhotoBytes(3)) }
            val safeAudio = File(sandboxFilesDir, "user_audio/ok_1.m4a").apply { parentFile!!.mkdirs(); writeBytes(byteArrayOf(1, 2, 3, 4)) }
            val nestedPhoto = File(sandboxFilesDir, "user_photos/sub/nested.photo").apply { parentFile!!.mkdirs(); writeBytes(buildFakePhotoBytes(4)) }
            val primaryWyvm = File(sandboxFilesDir, "vault_media/primary/secret.wyvm").apply { parentFile!!.mkdirs(); writeBytes(byteArrayOf(5, 6, 7)) }
            val vaultHeader = File(sandboxFilesDir, "vault_header.json").apply { writeText("{}") }
            val libraryJson = File(sandboxFilesDir, "library_state.json").apply { writeText("{}") }
            val cachedThumb = File(sandboxCacheDir, "thumb_cache/abc_480.webp").apply { parentFile!!.mkdirs(); writeBytes(byteArrayOf(9, 9)) }
            assertTrue(
                "P0-3: isAllowedEncryptSourceFile allows direct files in user_photos & user_audio",
                VaultCryptoEngine.isAllowedEncryptSourceFile(safePhoto, sandboxFilesDir) &&
                    VaultCryptoEngine.isAllowedEncryptSourceFile(safeAudio, sandboxFilesDir),
            )
            assertTrue(
                "P0-3: isAllowedEncryptSourceFile blocks vault_media/primary, vault_header, library_state, nested dir & cacheDir",
                !VaultCryptoEngine.isAllowedEncryptSourceFile(primaryWyvm, sandboxFilesDir) &&
                    !VaultCryptoEngine.isAllowedEncryptSourceFile(vaultHeader, sandboxFilesDir) &&
                    !VaultCryptoEngine.isAllowedEncryptSourceFile(libraryJson, sandboxFilesDir) &&
                    !VaultCryptoEngine.isAllowedEncryptSourceFile(nestedPhoto, sandboxFilesDir) &&
                    !VaultCryptoEngine.isAllowedEncryptSourceFile(cachedThumb, sandboxFilesDir),
            )

            // P0-1: 单趟加密回调 SHA-256 并立即清除 cacheDir/thumb_cache/${sha16}_*.webp 明文缩略图
            val thumbDir = File(sandboxCacheDir, "thumb_cache").apply { mkdirs() }
            val expectedSha = MediaFingerprintMath.computeSha256(safePhoto)
            val victimThumb = File(thumbDir, "${expectedSha.substring(0, 16)}_480.webp").apply { writeBytes(byteArrayOf(1, 2, 3)) }
            val unrelatedThumb = File(thumbDir, "ffffffffffffffff_480.webp").apply { writeBytes(byteArrayOf(4, 5, 6)) }
            var streamedSha: String? = null
            VaultCryptoEngine.encryptFileToWyvm(
                sourceFile = safePhoto,
                destFile = File(rootDir, "p01_out.wyvm"),
                dek = dek,
                onSourceSha256 = { streamedSha = it },
            )
            val evictedCount = VaultCryptoEngine.evictThumbnailsForSha256(sandboxCacheDir, streamedSha!!)
            assertTrue(
                "P0-1: Single-pass encrypt SHA-256 matches and evicts matching plaintext thumbnail without touching unrelated thumbs",
                streamedSha == expectedSha &&
                    evictedCount == 1 &&
                    !victimThumb.exists() &&
                    unrelatedThumb.isFile,
            )

            // P2-2: WYVM AAD 覆盖 version 与 chunkSize 字段校验
            val aadV1C64 = VaultCryptoEngine.buildWyvmChunkAad(1, 65_536, ByteArray(16) { 1 }, 0, 100, 100L)
            val aadV2C64 = VaultCryptoEngine.buildWyvmChunkAad(2, 65_536, ByteArray(16) { 1 }, 0, 100, 100L)
            val aadV1C32 = VaultCryptoEngine.buildWyvmChunkAad(1, 32_768, ByteArray(16) { 1 }, 0, 100, 100L)
            assertTrue(
                "P2-2: WYVM AAD binds version and chunkSize distinctly",
                !aadV1C64.contentEquals(aadV2C64) && !aadV1C64.contentEquals(aadV1C32),
            )

            assertTrue("GIF89a detected as animated", VaultCryptoEngine.isAnimatedImageHeader("GIF89a......".toByteArray()))
            val animWebp = byteArrayOf(
                'R'.code.toByte(), 'I'.code.toByte(), 'F'.code.toByte(), 'F'.code.toByte(),
                0, 0, 0, 0,
                'W'.code.toByte(), 'E'.code.toByte(), 'B'.code.toByte(), 'P'.code.toByte(),
                'V'.code.toByte(), 'P'.code.toByte(), '8'.code.toByte(), 'X'.code.toByte(),
                10, 0, 0, 0,
                0x02, 0, 0, 0,
            )
            val stillWebp = animWebp.copyOf().apply { this[20] = 0x00 }
            val jpegHeader = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE1.toByte(), 0, 16)
            assertTrue("Animated WebP (VP8X flag) detected", VaultCryptoEngine.isAnimatedImageHeader(animWebp))
            assertTrue("Static WebP not misclassified as animated", !VaultCryptoEngine.isAnimatedImageHeader(stillWebp))
            assertTrue("JPEG not misclassified as animated", !VaultCryptoEngine.isAnimatedImageHeader(jpegHeader))

            val gate = StorageMaintenanceGate()
            assertTrue("Gate shared access works when unfrozen", gate.withSharedAccess { 42 } == 42)
            assertTrue("Gate enterExclusiveFreeze succeeds", gate.enterExclusiveFreeze() && gate.isExclusiveActive)
            var frozenCaught = false
            try {
                gate.withSharedAccess { "should_fail" }
            } catch (e: StorageFrozenException) {
                frozenCaught = (e.errorCode == ErrorClassifier.CODE_RESTORE_IN_PROGRESS)
            }
            assertTrue("Gate blocks shared access during freeze with restore_in_progress", frozenCaught)
            gate.exitExclusiveFreeze()
            assertTrue("Gate resumes shared access after exitExclusiveFreeze", !gate.isExclusiveActive && gate.withSharedAccess { "ok" } == "ok")

            for (forbidden in listOf("vault_media_01", "vault_state_primary", "vault_header", "rituals_state", "widget_snapshot", "restore_tx")) {
                assertTrue(
                    "ErrorClassifier redacts forbidden storage substring '$forbidden'",
                    ErrorClassifier.sanitizeToken(forbidden, "safe_fallback") == "safe_fallback",
                )
            }
        }

        // =====================================================================
        // 5. 协同验证 WYE1 256KB 分块加密流：往返、错口令 <50ms 拒判、篡改/截断/拖尾防御
        // =====================================================================
        run {
            val wyePlain = generateDeterministicBytes(600_000, 20261204L) // 3 块: 256KB + 256KB + ~88KB
            val wyeEncFile = File(rootDir, "backup_v70.withyou")
            val wyeDecFile = File(rootDir, "backup_v70_dec.zip")
            FileOutputStream(wyeEncFile).use { fos ->
                Wye1CryptoStream.encryptStream(
                    plainInput = ByteArrayInputStream(wyePlain),
                    encryptedOutput = fos,
                    passphrase = "Love@2026!",
                    hasVault = true,
                    vaultItemCount = 7,
                    vaultAlbumCount = 2,
                    trashCount = 3,
                    schemaVersion = 3,
                )
            }
            assertTrue("Wye1CryptoStream.isWye1File detects WYE1 magic", Wye1CryptoStream.isWye1File(wyeEncFile))
            val wyeHeader = Wye1CryptoStream.readHeader(wyeEncFile)
            val wyeHeaderJsonStr = String(wyeHeader.headerBytes, StandardCharsets.UTF_8)
            assertTrue(
                "WYE1 header metadata parsed accurately and P1-6 omits plaintext vault/trash counts",
                wyeHeader.chunkSize == Wye1CryptoStream.CHUNK_SIZE &&
                    wyeHeader.iterations == Wye1CryptoStream.KDF_ITERATIONS &&
                    wyeHeader.schemaVersion == 3 &&
                    !wyeHeaderJsonStr.contains("hasVault") &&
                    !wyeHeaderJsonStr.contains("vaultItemCount") &&
                    !wyeHeaderJsonStr.contains("vaultAlbumCount") &&
                    !wyeHeaderJsonStr.contains("trashCount"),
                "headerJson=$wyeHeaderJsonStr",
            )

            // 预热一次 PBKDF2 JIT 后精确测量错口令 <50ms 秒判（且全程仅验首块 32B Key-Check，不读数据区）
            expectBackupError("WYE1 warmup wrong passphrase rejected", ErrorClassifier.CODE_WRONG_PASSPHRASE) {
                Wye1CryptoStream.verifyPassphraseFast(wyeHeader, "wrong-warmup")
            }
            val startNs = System.nanoTime()
            expectBackupError("WYE1 wrong passphrase rejected with wrong_passphrase", ErrorClassifier.CODE_WRONG_PASSPHRASE) {
                Wye1CryptoStream.verifyPassphraseFast(wyeHeader, "WrongPass#999")
            }
            val elapsedMs = (System.nanoTime() - startNs) / 1_000_000L
            assertTrue(
                "WYE1 wrong passphrase fast rejection < 50ms (actual=${elapsedMs}ms)",
                elapsedMs < 50L,
                "elapsedMs=$elapsedMs",
            )

            // 正确口令全量解密逐字节还原
            Wye1CryptoStream.decryptFileToFile(wyeEncFile, wyeDecFile, "Love@2026!")
            assertTrue("WYE1 600KB multi-chunk decrypt exact byte match", wyeDecFile.readBytes().contentEquals(wyePlain))

            val wyeRaw = wyeEncFile.readBytes()

            // 篡改数据块 1 字节 -> corrupt_archive
            val wyeMutated = wyeRaw.copyOf()
            wyeMutated[wyeRaw.size - 100] = (wyeMutated[wyeRaw.size - 100].toInt() xor 0xFF).toByte()
            val wyeMutatedFile = File(rootDir, "wye_mutated.withyou").apply { writeBytes(wyeMutated) }
            expectBackupError("WYE1 1-byte payload tamper rejected", "corrupt_archive") {
                Wye1CryptoStream.decryptFileToFile(wyeMutatedFile, File(rootDir, "wye_bad1.zip"), "Love@2026!")
            }

            // 截断末块 -> corrupt_archive
            val wyeTruncFile = File(rootDir, "wye_trunc.withyou").apply {
                writeBytes(wyeRaw.copyOf(wyeRaw.size - 1024))
            }
            expectBackupError("WYE1 truncated archive rejected", "corrupt_archive") {
                Wye1CryptoStream.decryptFileToFile(wyeTruncFile, File(rootDir, "wye_bad2.zip"), "Love@2026!")
            }

            // 尾部追加垃圾字节 -> corrupt_archive
            val wyeAppendFile = File(rootDir, "wye_append.withyou").apply {
                writeBytes(wyeRaw + byteArrayOf(0x42))
            }
            expectBackupError("WYE1 trailing garbage rejected", "corrupt_archive") {
                Wye1CryptoStream.decryptFileToFile(wyeAppendFile, File(rootDir, "wye_bad3.zip"), "Love@2026!")
            }

            // 篡改明文 Header JSON（作为全局 AAD 绑定）-> 首块校验立刻拒判
            val headerLen = ByteBuffer.wrap(wyeRaw, 4, 4).order(ByteOrder.BIG_ENDIAN).int
            val wyeHeaderTampered = wyeRaw.copyOf()
            val headerStr = String(wyeRaw, 8, headerLen, StandardCharsets.UTF_8)
            val schemaIdx = headerStr.indexOf("\"schemaVersion\":3")
            assertTrue("WYE1 header contains schemaVersion field for AAD tamper test", schemaIdx >= 0)
            wyeHeaderTampered[8 + schemaIdx + "\"schemaVersion\":".length] = '9'.code.toByte()
            val wyeHeaderBadFile = File(rootDir, "wye_hdr_bad.withyou").apply { writeBytes(wyeHeaderTampered) }
            expectBackupError("WYE1 header JSON tamper rejected by global AAD", ErrorClassifier.CODE_WRONG_PASSPHRASE) {
                Wye1CryptoStream.decryptFileToFile(wyeHeaderBadFile, File(rootDir, "wye_bad4.zip"), "Love@2026!")
            }
        }

        // =====================================================================
        // 6. 协同验证 restore_tx.json 三阶段断点回滚自愈、老包暗室保护、主备双毁拒导与回收站引用收集
        // =====================================================================
        run {
            // 6a. 构建一份全新 V7.0 备份包（不含暗室，用于测试老包/无暗室包保护本机暗室 + 崩溃自愈）
            val exportSrcDir = File(rootDir, "tx_export_src").apply { mkdirs() }
            val expPhotos = File(exportSrcDir, "user_photos").apply { mkdirs() }
            val expAudio = File(exportSrcDir, "user_audio").apply { mkdirs() }
            val newPhotoBytes = buildFakePhotoBytes(77)
            val trashPhotoBytes = buildFakePhotoBytes(88)
            val orphanPhotoBytes = buildFakePhotoBytes(99)
            File(expPhotos, "new_active.photo").writeBytes(newPhotoBytes)
            File(expPhotos, "in_trash.photo").writeBytes(trashPhotoBytes)
            File(expPhotos, "orphan_unused.photo").writeBytes(orphanPhotoBytes)
            File(expAudio, "album_bgm.m4a").writeBytes(ByteArray(64) { 0x33 })
            File(expAudio, "orphan_audio.mp3").writeBytes(ByteArray(64) { 0x44 })

            val exportLibJson = """
                {
                  "schemaVersion": 3,
                  "albums": [
                    {
                      "albumId": "alb-new",
                      "title": "新海边",
                      "bgmPath": "${File(expAudio, "album_bgm.m4a").absolutePath.replace("\\", "\\\\")}",
                      "photos": [
                        {"id": "p-new-1", "assetPath": "${File(expPhotos, "new_active.photo").absolutePath.replace("\\", "\\\\")}"}
                      ]
                    }
                  ],
                  "trashItems": [
                    {
                      "id": "tr-1",
                      "kind": "photo",
                      "photo": {"id": "p-trash-1", "assetPath": "${File(expPhotos, "in_trash.photo").absolutePath.replace("\\", "\\\\")}"}
                    }
                  ]
                }
            """.trimIndent()
            File(exportSrcDir, "library_state.json").writeText(exportLibJson, StandardCharsets.UTF_8)
            File(exportSrcDir, "memories_state.json").writeText("""{"schemaVersion":3,"hearts":{"p-new-1":2},"whispers":{}}""", StandardCharsets.UTF_8)

            // 验证引用过滤：保留 albums + trashItems，精准剔除孤儿图与孤儿音频
            val refs = BackupArchiveEngine.collectReferencedMediaAndAudioNames(exportLibJson.toByteArray(StandardCharsets.UTF_8))!!
            assertTrue(
                "collectReferencedMediaAndAudioNames includes albums + trashItems and excludes orphans",
                "new_active.photo" in refs.first &&
                    "in_trash.photo" in refs.first &&
                    "orphan_unused.photo" !in refs.first &&
                    "album_bgm.m4a" in refs.second &&
                    "orphan_audio.mp3" !in refs.second,
                "refs=$refs",
            )

            // 验证 readHealthyStateBytesStrict：缺省返回 null、主毁备健恢复备、双毁抛 corrupt_state
            val strictDir = File(rootDir, "strict_state_test").apply { mkdirs() }
            assertTrue("readHealthyStateBytesStrict returns null when absent", BackupArchiveEngine.readHealthyStateBytesStrict(strictDir, "library_state.json") == null)
            File(strictDir, "library_state.json").writeText("{broken")
            File(strictDir, "library_state.json.bak").writeText("""{"schemaVersion":3,"albums":[]}""")
            val fallbackBytes = BackupArchiveEngine.readHealthyStateBytesStrict(strictDir, "library_state.json")
            assertTrue("readHealthyStateBytesStrict falls back to healthy .bak", fallbackBytes != null)
            File(strictDir, "library_state.json.bak").writeText("{also_broken")
            expectBackupError("readHealthyStateBytesStrict throws corrupt_state when both corrupted", ErrorClassifier.CODE_CORRUPT_STATE) {
                BackupArchiveEngine.readHealthyStateBytesStrict(strictDir, "library_state.json")
            }

            // 导出干净测试包供三阶段恢复事务使用（按引用集合严格过滤，排除孤儿文件）
            val newArchive = File(rootDir, "v70_clean_pkg.withyou")
            val referencedPhotos = expPhotos.listFiles()?.filter { it.isFile && it.name in refs.first } ?: emptyList()
            val referencedAudio = expAudio.listFiles()?.filter { it.isFile && it.name in refs.second } ?: emptyList()
            FileOutputStream(newArchive).use { fos ->
                BackupArchiveEngine.exportArchive(
                    libraryBytes = File(exportSrcDir, "library_state.json").readBytes(),
                    memoriesBytes = File(exportSrcDir, "memories_state.json").readBytes(),
                    photoFiles = referencedPhotos,
                    outputStream = fos,
                    audioFiles = referencedAudio,
                )
            }

            // 准备目标设备目录（含既有主库 + 本机暗室分舱）
            fun seedDeviceDir(name: String): File {
                val dev = File(rootDir, name).apply { deleteRecursively(); mkdirs() }
                File(dev, "user_photos").apply { mkdirs() }
                    .let { File(it, "old_keep.photo").writeBytes(buildFakePhotoBytes(11)) }
                File(dev, "user_audio").apply { mkdirs() }
                    .let { File(it, "old_bgm.mp3").writeBytes(ByteArray(32) { 0x11 }) }
                File(dev, "library_state.json").writeText("""{"schemaVersion":3,"albums":[{"albumId":"old-alb","photos":[]}]}""")
                File(dev, "memories_state.json").writeText("""{"schemaVersion":3,"hearts":{"old":9},"whispers":{}}""")
                File(dev, "vault_header.json").writeText("""{"version":1,"marker":"local_vault_intact"}""")
                File(dev, "vault_state_primary.enc").writeBytes(byteArrayOf(1, 2, 3, 4))
                File(dev, "vault_media/primary").apply { mkdirs() }
                    .let { File(it, "secret.wyvm").writeBytes(byteArrayOf(9, 8, 7, 6)) }
                return dev
            }

            // 6b. 阶段 1（PREPARE）强杀冷启自愈
            run {
                val dev = seedDeviceDir("tx_phase1_prepare")
                val rbDir = File(dev, "backup_rollback_tmp/s1").apply { mkdirs() }
                val oldLib = File(dev, "library_state.json").readText()
                File(rbDir, "library_state.json").writeText(oldLib)
                // 模拟 PREPARE 期间半截落盘
                File(dev, "library_state.json").writeText("{half_written")
                val txJson = JSONObject()
                    .put("sessionId", "s1")
                    .put("phase", "PREPARE")
                    .put("rollbackDir", rbDir.absolutePath)
                    .put("touchedItems", JSONArray().put("library_state.json"))
                    .put("backedUpItems", JSONArray().put("library_state.json"))
                File(dev, "restore_tx.json").writeText(txJson.toString())

                val recovered = BackupArchiveEngine.recoverIncompleteRestoreIfNeeded(dev)
                assertTrue(
                    "Phase 1 (PREPARE) crash recovers original library_state.json & removes restore_tx.json",
                    recovered &&
                        !File(dev, "restore_tx.json").exists() &&
                        !rbDir.exists() &&
                        File(dev, "library_state.json").readText() == oldLib &&
                        File(dev, "vault_header.json").readText().contains("local_vault_intact"),
                )
            }

            // 6c. 阶段 2（SWAP_FILES）强杀冷启自愈（通过真实 commitRestoreArchive + simulateCrashBeforeCommit = true 注入）
            run {
                val dev = seedDeviceDir("tx_phase2_swap")
                val oldLib = File(dev, "library_state.json").readText()
                val oldMem = File(dev, "memories_state.json").readText()
                val rbDir = File(dev, "backup_rollback_tmp/s2")
                val sbDir = File(dev, "backup_restore_tmp/s2")

                // 模拟 SWAP_FILES 阶段进程硬杀：提前 return 跳过 catch 即时回滚，留下 phase=SWAP_FILES 与 rollbackDir
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = newArchive,
                    filesDir = dev,
                    sandboxDir = sbDir,
                    rollbackDir = rbDir,
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    imageValidator = ::isValidFakePhoto,
                    replaceLocalVault = false,
                    sessionId = "s2",
                    simulateCrashBeforeCommit = true,
                )
                val txFile = File(dev, "restore_tx.json")
                assertTrue(
                    "SWAP_FILES crash leaves restore_tx.json with phase=SWAP_FILES",
                    txFile.isFile && JSONObject(txFile.readText()).optString("phase") == "SWAP_FILES",
                )

                val recovered = BackupArchiveEngine.recoverIncompleteRestoreIfNeeded(dev)
                assertTrue(
                    "Phase 2 (SWAP_FILES) cold-start self-heal rolls back ALL files & keeps local vault intact",
                    recovered &&
                        !txFile.exists() &&
                        !rbDir.exists() &&
                        File(dev, "library_state.json").readText() == oldLib &&
                        File(dev, "memories_state.json").readText() == oldMem &&
                        File(dev, "user_photos/old_keep.photo").isFile &&
                        !File(dev, "user_photos/new_active.photo").exists() &&
                        File(dev, "vault_header.json").readText().contains("local_vault_intact") &&
                        File(dev, "vault_media/primary/secret.wyvm").isFile,
                )
            }

            // 6d. 阶段 3（COMMITTED）后残留强杀冷启自愈 + 正常提交保留本机暗室验证
            run {
                val dev = seedDeviceDir("tx_phase3_committed")
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = newArchive,
                    filesDir = dev,
                    sandboxDir = File(dev, "backup_restore_tmp/s3"),
                    rollbackDir = File(dev, "backup_rollback_tmp/s3"),
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    imageValidator = ::isValidFakePhoto,
                    replaceLocalVault = false,
                    sessionId = "s3",
                )
                assertTrue(
                    "Normal restore without vault preserves local vault while updating library & trash photos",
                    File(dev, "user_photos/new_active.photo").isFile &&
                        File(dev, "user_photos/in_trash.photo").isFile &&
                        !File(dev, "user_photos/orphan_unused.photo").exists() &&
                        File(dev, "vault_header.json").readText().contains("local_vault_intact") &&
                        File(dev, "vault_media/primary/secret.wyvm").isFile,
                )

                // 模拟 COMMITTED 落盘后但清理 rollbackDir 前强杀
                val leftoverRb = File(dev, "backup_rollback_tmp/s3_leftover").apply {
                    mkdirs()
                    File(this, "library_state.json").writeText("""{"stale":true}""")
                }
                File(dev, "restore_tx.json").writeText(
                    JSONObject()
                        .put("sessionId", "s3_leftover")
                        .put("phase", "COMMITTED")
                        .put("rollbackDir", leftoverRb.absolutePath)
                        .toString(),
                )
                val cleaned = BackupArchiveEngine.recoverIncompleteRestoreIfNeeded(dev)
                assertTrue(
                    "Phase 3 (COMMITTED) recovery keeps new data and deletes leftover rollbackDir + restore_tx.json",
                    cleaned &&
                        !leftoverRb.exists() &&
                        !File(dev, "restore_tx.json").exists() &&
                        File(dev, "user_photos/new_active.photo").isFile,
                )
            }
        }

        // =====================================================================
        // 7. 协同验证 sanitizeStorageFileName / MotionPhotoParser EOI 短路与跨分片 UTF-8 XMP / MediaFingerprintMath
        // =====================================================================
        run {
            // 7a. MainActivity.validateStorageFileName uses a strict file allowlist.
            assertTrue("validateStorageFileName(null) keeps legacy default", ExtractedMainActivityValidator.validateStorageFileName(null) == "memories_state.json")
            for (allowed in listOf("library_state.json", "memories_state.json", "rituals_state.json", "widget_snapshot.json", "motion_playback_preferences.json", "import_triage_state.json", "import_report_history.json")) {
                assertTrue("validateStorageFileName accepts allowed '$allowed'", ExtractedMainActivityValidator.validateStorageFileName(allowed) == allowed)
            }
            for (evil in listOf(
                "",
                "   ",
                ".",
                "..",
                "../memories_state.json",
                "../../etc/passwd",
                "dir/file.json",
                "dir\\file.json",
                "bad..name.json",
                "space name.json",
                "中文.json",
                "a".repeat(65) + ".json",
                "vault_header.json",
                "vault_state_primary.enc",
                "vault_state_decoy.enc",
                "restore_tx.json",
                ".vault_hmac_fallback",
                "arbitrary.json",
            )) {
                assertTrue(
                    "validateStorageFileName rejects unsafe/non-whitelisted name '$evil'",
                    ExtractedMainActivityValidator.validateStorageFileName(evil) == null,
                )
            }

            // 7b. MotionPhotoParser JPEG EOI O(1) 短路（即使内部含伪造 ftypmp42 也直接短路不扫全文件）
            val fakeFtypInsideJpeg = ByteArrayOutputStream().apply {
                write(byteArrayOf(0xFF.toByte(), 0xD8.toByte())) // SOI
                write(byteArrayOf(0xFF.toByte(), 0xE0.toByte(), 0x00, 0x10))
                write(ByteArray(14) { 0x01 })
                // 故意在图像主体内部写入类似 MP4 ftyp 的字节，验证 EOI 短路完全跳过扫描
                write(byteArrayOf(0x00, 0x00, 0x00, 0x18))
                write("ftypmp42".toByteArray(StandardCharsets.US_ASCII))
                write(ByteArray(256) { 0x22 })
                write(byteArrayOf(0xFF.toByte(), 0xD9.toByte())) // EOI
            }.toByteArray()
            val staticJpeg = File(rootDir, "static_eoi.jpg").apply { writeBytes(fakeFtypInsideJpeg) }
            RandomAccessFile(staticJpeg, "r").use { raf ->
                assertTrue("Static JPEG ending with 0xFFD9 detected by isJpegEndingAtEoi", MotionPhotoParser.isJpegEndingAtEoi(raf, staticJpeg.length()))
            }
            assertTrue(
                "Static JPEG short-circuits findEmbeddedVideoCandidates to empty",
                MotionPhotoParser.findEmbeddedVideoCandidates(staticJpeg).isEmpty(),
            )

            // 带末尾 2 字节 0x00 填充的静态 JPEG 也应命中 EOI 短路
            val paddedJpeg = File(rootDir, "static_eoi_padded.jpg").apply {
                writeBytes(fakeFtypInsideJpeg + byteArrayOf(0x00, 0x00))
            }
            RandomAccessFile(paddedJpeg, "r").use { raf ->
                assertTrue("Static JPEG with trailing zero padding detected by isJpegEndingAtEoi", MotionPhotoParser.isJpegEndingAtEoi(raf, paddedJpeg.length()))
            }

            // 末尾附带真实载荷的 Motion JPEG 不应被 EOI 误短路
            val motionJpeg = File(rootDir, "motion_trailing.jpg").apply {
                writeBytes(fakeFtypInsideJpeg + byteArrayOf(0x00, 0x00, 0x00, 0x18) + "ftypisom".toByteArray(StandardCharsets.US_ASCII) + ByteArray(64))
            }
            RandomAccessFile(motionJpeg, "r").use { raf ->
                assertTrue("Motion JPEG with trailing payload NOT short-circuited by EOI", !MotionPhotoParser.isJpegEndingAtEoi(raf, motionJpeg.length()))
            }

            // 7c. MotionPhotoParser Extended XMP 跨分片 UTF-8 中文零乱码合并（在 3 字节中文字符正中间切断 + 乱序传入）
            val chineseXmp = """<x:xmpmeta><rdf:Description note="与你同框·青岛海边日落橘子海🌅" Item:Mime="video/mp4" Item:Length="12345"/></x:xmpmeta>"""
            val utf8Bytes = chineseXmp.toByteArray(StandardCharsets.UTF_8)
            val cut1 = utf8Bytes.indexOfFirst { (it.toInt() and 0xE0) == 0xE0 } + 1 // 故意切在第一个中文 3B 字符的第 1 与第 2 字节之间！
            val cut2 = cut1 + 7 // 故意再切在另一个多字节字符中间！
            val p0 = utf8Bytes.copyOfRange(0, cut1)
            val p1 = utf8Bytes.copyOfRange(cut1, cut2)
            val p2 = utf8Bytes.copyOfRange(cut2, utf8Bytes.size)
            val merged = MotionPhotoParser.mergeExtendedXmpChunks(
                listOf(cut2 to p2, 0 to p0, cut1 to p1), // 故意乱序验证按 offset 排序
            )
            assertTrue(
                "Extended XMP cross-chunk split mid-UTF8 Chinese+emoji decoded with zero mojibake",
                merged == chineseXmp,
                "merged=$merged",
            )

            // 7d. MediaFingerprintMath SHA-256 + 64-bit dHash + 内存分档
            val shaFile = File(rootDir, "sha_sample.bin").apply { writeBytes("withyou-v7".toByteArray(StandardCharsets.UTF_8)) }
            val sha = MediaFingerprintMath.computeSha256(shaFile)
            assertTrue("SHA-256 outputs 64-char lowercase hex", sha.length == 64 && sha.all { it in '0'..'9' || it in 'a'..'f' })
            val lumaA = IntArray(72) { i -> 255 - (i % 9) * 20 }
            val lumaB = lumaA.copyOf().apply { this[0] = 0; this[1] = 255 } // 仅翻转 1 位
            val hashA = MediaFingerprintMath.computeDHashFromLuma9x8(lumaA)
            val hashB = MediaFingerprintMath.computeDHashFromLuma9x8(lumaB)
            assertTrue(
                "64-bit dHash identical distance=0 and 1-bit flip distance=1",
                MediaFingerprintMath.hammingDistance(hashA, hashA) == 0 &&
                    MediaFingerprintMath.hammingDistance(hashA, hashB) == 1,
                "hashA=$hashA hashB=$hashB dist=${MediaFingerprintMath.hammingDistance(hashA, hashB)}",
            )
            assertTrue(
                "Memory tier classification covers low/mid/high",
                MediaFingerprintMath.classifyMemoryTier(4_096L, false) == "low" &&
                    MediaFingerprintMath.classifyMemoryTier(8_192L, false) == "mid" &&
                    MediaFingerprintMath.classifyMemoryTier(12_288L, false) == "high" &&
                    MediaFingerprintMath.classifyMemoryTier(16_384L, true) == "low",
            )
        }

        // =====================================================================
        // 8. 阶段 1 整改项 1：可重复幂等回滚（注入第 2 回滚项失败 -> 即时回滚 -> 连续两次冷启动 + ROLLED_BACK 断点 + 缺失回滚源保护）
        // =====================================================================
        run {
            // 构造一份完整新版本备份包（含公开照片 + 回收站照片 + 自定义 BGM）供故障注入恢复使用
            val remSrc = File(rootDir, "rem1_export_src").apply { mkdirs() }
            val remPhotos = File(remSrc, "user_photos").apply { mkdirs() }
            val remAudio = File(remSrc, "user_audio").apply { mkdirs() }
            File(remPhotos, "incoming_1.photo").writeBytes(buildFakePhotoBytes(121))
            File(remAudio, "incoming_bgm.m4a").writeBytes(ByteArray(96) { 0x5A })
            val incomingLibJson = """
                {
                  "schemaVersion": 3,
                  "albums": [
                    {
                      "albumId": "alb-incoming",
                      "title": "待切换新相册",
                      "bgmPath": "${File(remAudio, "incoming_bgm.m4a").absolutePath.replace("\\", "\\\\")}",
                      "photos": [
                        {"id": "p-in-1", "assetPath": "${File(remPhotos, "incoming_1.photo").absolutePath.replace("\\", "\\\\")}"}
                      ]
                    }
                  ]
                }
            """.trimIndent()
            File(remSrc, "library_state.json").writeText(incomingLibJson, StandardCharsets.UTF_8)
            File(remSrc, "memories_state.json").writeText("""{"schemaVersion":3,"hearts":{"p-in-1":7},"whispers":{}}""", StandardCharsets.UTF_8)
            val incomingArchive = File(rootDir, "rem1_incoming.withyou")
            BackupArchiveEngine.exportLibrarySnapshotToTempFile(
                filesDir = remSrc,
                tempArchiveFile = incomingArchive,
                availableSpaceBytes = 512L * 1024L * 1024L,
            )

            val origPhotoBytes = buildFakePhotoBytes(42)
            val origAudioBytes = ByteArray(144) { idx -> ((idx * 7 + 3) and 0xFF).toByte() }
            val origLibJson = """{"schemaVersion":3,"albums":[{"albumId":"orig-alb","title":"珍贵原图库","photos":[{"id":"orig-p1"}]}]}"""
            val origMemJson = """{"schemaVersion":3,"hearts":{"orig-p1":99},"whispers":{"orig-p1":[{"text":"原悄悄话"}]}}"""

            fun seedOriginDevice(dirName: String): File {
                val dev = File(rootDir, dirName).apply { deleteRecursively(); mkdirs() }
                File(dev, "user_photos").apply { mkdirs() }
                    .let { File(it, "orig_keep.photo").writeBytes(origPhotoBytes) }
                File(dev, "user_audio").apply { mkdirs() }
                    .let { File(it, "orig_bgm.mp3").writeBytes(origAudioBytes) }
                File(dev, "library_state.json").writeText(origLibJson, StandardCharsets.UTF_8)
                File(dev, "memories_state.json").writeText(origMemJson, StandardCharsets.UTF_8)
                File(dev, "vault_header.json").writeText("""{"version":1,"marker":"orig_vault_preserved"}""", StandardCharsets.UTF_8)
                File(dev, "vault_media/primary").apply { mkdirs() }
                    .let { File(it, "keep_secret.wyvm").writeBytes(byteArrayOf(7, 7, 7, 7)) }
                return dev
            }

            // 8a. 注入第 2 个回滚项失败 -> 即时回滚 -> 第 1 次冷启动仍失败 -> 第 2 次冷启动成功恢复（验证回滚源绝不消耗，第 1 项 JSON 及原图/音频始终完好）
            run {
                val dev = seedOriginDevice("rem1_repeatable_rb")
                val rbDir = File(dev, "backup_rollback_tmp/rem1_s1")
                val sbDir = File(dev, "backup_restore_tmp/rem1_s1")

                val immediateAttempted = mutableListOf<String>()
                expectBackupError(
                    "Rem1-8a: Immediate rollback throws rollback_incomplete when 2nd rollback item fails",
                    ErrorClassifier.CODE_ROLLBACK_INCOMPLETE,
                ) {
                    BackupArchiveEngine.commitRestoreArchive(
                        archiveFile = incomingArchive,
                        filesDir = dev,
                        sandboxDir = sbDir,
                        rollbackDir = rbDir,
                        availableSpaceBytes = 512L * 1024L * 1024L,
                        imageValidator = ::isValidFakePhoto,
                        replaceLocalVault = false,
                        sessionId = "rem1_s1",
                        onBeforeFinalizeSwap = { throw IOException("Injected mid-swap crash to trigger immediate rollback") },
                        rollbackItemFailureHook = { itemName ->
                            immediateAttempted.add(itemName)
                            immediateAttempted.size == 2 // 精确注入第 2 个回滚项失败
                        },
                    )
                }

                val firstRestoredItem = immediateAttempted.first()
                assertTrue(
                    "Rem1-8a: Immediate rollback restored 1st item ($firstRestoredItem) while keeping intact rollbackDir & SWAP_FILES tx",
                    immediateAttempted.size == 2 &&
                        File(dev, "restore_tx.json").isFile &&
                        JSONObject(File(dev, "restore_tx.json").readText()).optString("phase") == BackupArchiveEngine.TX_PHASE_SWAP_FILES &&
                        File(rbDir, firstRestoredItem).exists() &&
                        File(rbDir, "library_state.json").isFile &&
                        File(rbDir, "memories_state.json").isFile &&
                        File(rbDir, "user_photos/orig_keep.photo").readBytes().contentEquals(origPhotoBytes) &&
                        File(rbDir, "user_audio/orig_bgm.mp3").readBytes().contentEquals(origAudioBytes) &&
                        File(dev, "library_state.json").readText(StandardCharsets.UTF_8) == origLibJson,
                )

                // 第 1 次冷启动恢复：再次注入第 2 项失败，断言第 1 次已恢复的 JSON 与回滚仓内的原图/音频目录均完好无损
                val boot1Attempted = mutableListOf<String>()
                val boot1Result = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = dev,
                    rollbackItemFailureHook = { itemName ->
                        boot1Attempted.add(itemName)
                        boot1Attempted.size == 2
                    },
                )
                assertTrue(
                    "Rem1-8a: Cold-boot #1 partial failure keeps ROLLBACK_INCOMPLETE, preserves 1st restored JSON & full rollbackDir",
                    boot1Result.status == BackupArchiveEngine.TxRecoveryStatus.ROLLBACK_INCOMPLETE &&
                        boot1Result.errorCode == ErrorClassifier.CODE_ROLLBACK_INCOMPLETE &&
                        boot1Result.failedItems.size == 1 &&
                        File(dev, "library_state.json").readText(StandardCharsets.UTF_8) == origLibJson &&
                        File(rbDir, "library_state.json").isFile &&
                        File(rbDir, "user_photos/orig_keep.photo").readBytes().contentEquals(origPhotoBytes) &&
                        File(rbDir, "user_audio/orig_bgm.mp3").readBytes().contentEquals(origAudioBytes) &&
                        File(dev, "restore_tx.json").isFile,
                )

                // 第 2 次冷启动恢复：解除故障注入，断言全部原 JSON、原图目录、音频目录和暗室 100% 一致恢复并清理回滚仓与事务日志
                val boot2Result = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = dev)
                assertTrue(
                    "Rem1-8a: Cold-boot #2 succeeds with ROLLED_BACK, exact byte-for-byte original JSON/photos/audio/vault and clean tx",
                    boot2Result.status == BackupArchiveEngine.TxRecoveryStatus.ROLLED_BACK &&
                        boot2Result.errorCode == null &&
                        boot2Result.completedCleanly &&
                        !File(dev, "restore_tx.json").exists() &&
                        !rbDir.exists() &&
                        File(dev, "library_state.json").readText(StandardCharsets.UTF_8) == origLibJson &&
                        File(dev, "memories_state.json").readText(StandardCharsets.UTF_8) == origMemJson &&
                        File(dev, "user_photos/orig_keep.photo").readBytes().contentEquals(origPhotoBytes) &&
                        !File(dev, "user_photos/incoming_1.photo").exists() &&
                        File(dev, "user_audio/orig_bgm.mp3").readBytes().contentEquals(origAudioBytes) &&
                        !File(dev, "user_audio/incoming_bgm.m4a").exists() &&
                        File(dev, "vault_header.json").readText(StandardCharsets.UTF_8).contains("orig_vault_preserved") &&
                        File(dev, "vault_media/primary/keep_secret.wyvm").isFile,
                )

                // 第 3 次冷启动幂等检查：无事务残留，返回 NO_TX
                val boot3Result = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = dev)
                assertTrue("Rem1-8a: Subsequent cold-boot returns NO_TX", boot3Result.status == BackupArchiveEngine.TxRecoveryStatus.NO_TX)
            }

            // 8b. 覆盖 ROLLED_BACK 标记已落盘但清理完成前进程退出的断点
            run {
                val dev = seedOriginDevice("rem1_rolled_back_marker_crash")
                val rbDir = File(dev, "backup_rollback_tmp/rem1_s2")
                val sbDir = File(dev, "backup_restore_tmp/rem1_s2")

                // 先模拟 SWAP_FILES 中途强杀，留给冷启回滚并在 ROLLED_BACK 落盘后、清理前退出
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = incomingArchive,
                    filesDir = dev,
                    sandboxDir = sbDir,
                    rollbackDir = rbDir,
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    imageValidator = ::isValidFakePhoto,
                    replaceLocalVault = false,
                    sessionId = "rem1_s2",
                    simulateCrashBeforeCommit = true,
                )
                val crashedAfterMarker = BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                    filesDir = dev,
                    simulateCrashAfterRolledBackMarker = true,
                )
                val txAfterMarker = File(dev, "restore_tx.json")
                assertTrue(
                    "Rem1-8b: Crash after ROLLED_BACK marker leaves phase=ROLLED_BACK, uncleaned rollbackDir, and fully restored live data",
                    crashedAfterMarker.status == BackupArchiveEngine.TxRecoveryStatus.ROLLED_BACK &&
                        txAfterMarker.isFile &&
                        JSONObject(txAfterMarker.readText(StandardCharsets.UTF_8)).optString("phase") == BackupArchiveEngine.TX_PHASE_ROLLED_BACK &&
                        rbDir.isDirectory &&
                        File(dev, "library_state.json").readText(StandardCharsets.UTF_8) == origLibJson &&
                        File(dev, "user_photos/orig_keep.photo").readBytes().contentEquals(origPhotoBytes) &&
                        File(dev, "user_audio/orig_bgm.mp3").readBytes().contentEquals(origAudioBytes),
                )

                // 模拟用户在清理前已正常写入新数据，下次重启遇到 ROLLED_BACK 必须只清理绝不再覆写线上数据！
                val postRollbackUserEdit = """{"schemaVersion":3,"albums":[{"albumId":"user-new-edit"}]}"""
                File(dev, "library_state.json").writeText(postRollbackUserEdit, StandardCharsets.UTF_8)

                val cleanupOnly = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = dev)
                assertTrue(
                    "Rem1-8b: Restart on ROLLED_BACK only cleans rollbackDir & tx without touching live data",
                    cleanupOnly.status == BackupArchiveEngine.TxRecoveryStatus.ROLLED_BACK &&
                        !txAfterMarker.exists() &&
                        !rbDir.exists() &&
                        File(dev, "library_state.json").readText(StandardCharsets.UTF_8) == postRollbackUserEdit &&
                        File(dev, "user_photos/orig_keep.photo").readBytes().contentEquals(origPhotoBytes),
                )
            }

            // 8c. 旧版 SWAP_FILES 日志缺失预期回滚源保护：保留现有线上目标与剩余回滚仓，返回 ROLLBACK_INCOMPLETE
            run {
                val dev = seedOriginDevice("rem1_legacy_missing_source")
                val rbDir = File(dev, "backup_rollback_tmp/rem1_legacy").apply { mkdirs() }
                File(rbDir, "library_state.json").writeText(origLibJson, StandardCharsets.UTF_8)
                // 刻意不放入 user_photos（模拟旧版回滚中途已移动消耗），同时线上存在原图
                val liveMarkerPhoto = File(dev, "user_photos/already_live.photo").apply { writeBytes(buildFakePhotoBytes(66)) }
                val legacyTx = JSONObject()
                    .put("sessionId", "rem1_legacy")
                    .put("phase", BackupArchiveEngine.TX_PHASE_SWAP_FILES)
                    .put("rollbackDir", rbDir.absolutePath)
                    .put("touchedItems", JSONArray().put("library_state.json").put("user_photos").put("user_audio"))
                    .put("backedUpItems", JSONArray().put("library_state.json").put("user_photos"))
                File(dev, "restore_tx.json").writeText(legacyTx.toString(), StandardCharsets.UTF_8)

                val missingRes = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = dev)
                assertTrue(
                    "Rem1-8c: Missing expected rollback source returns ROLLBACK_INCOMPLETE and preserves live files + remaining rollbackDir",
                    missingRes.status == BackupArchiveEngine.TxRecoveryStatus.ROLLBACK_INCOMPLETE &&
                        missingRes.errorCode == ErrorClassifier.CODE_ROLLBACK_INCOMPLETE &&
                        "user_photos" in missingRes.missingRollbackItems &&
                        liveMarkerPhoto.isFile &&
                        File(dev, "user_photos/orig_keep.photo").isFile &&
                        File(rbDir, "library_state.json").isFile &&
                        File(dev, "restore_tx.json").isFile,
                )
            }

            // 8d. PREPARE 阶段中断：仅还原已搬入回滚仓的项，严禁删除尚未搬走的线上原图与音频
            run {
                val dev = seedOriginDevice("rem1_prepare_partial")
                val rbDir = File(dev, "backup_rollback_tmp/rem1_prep").apply { mkdirs() }
                File(rbDir, "library_state.json").writeText(origLibJson, StandardCharsets.UTF_8)
                File(dev, "library_state.json").writeText("{corrupted_mid_prepare", StandardCharsets.UTF_8)
                val prepTx = JSONObject()
                    .put("sessionId", "rem1_prep")
                    .put("phase", BackupArchiveEngine.TX_PHASE_PREPARE)
                    .put("rollbackDir", rbDir.absolutePath)
                    .put("touchedItems", JSONArray().put("library_state.json").put("user_photos").put("user_audio"))
                    .put("backedUpItems", JSONArray().put("library_state.json"))
                File(dev, "restore_tx.json").writeText(prepTx.toString(), StandardCharsets.UTF_8)

                val prepRes = BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir = dev)
                assertTrue(
                    "Rem1-8d: PREPARE crash restores moved item while never deleting unmoved live user_photos & user_audio",
                    prepRes.status == BackupArchiveEngine.TxRecoveryStatus.ROLLED_BACK &&
                        !File(dev, "restore_tx.json").exists() &&
                        !rbDir.exists() &&
                        File(dev, "library_state.json").readText(StandardCharsets.UTF_8) == origLibJson &&
                        File(dev, "user_photos/orig_keep.photo").readBytes().contentEquals(origPhotoBytes) &&
                        File(dev, "user_audio/orig_bgm.mp3").readBytes().contentEquals(origAudioBytes),
                )
            }
        }

        // =====================================================================
        // 9. 阶段 1 整改项 3：排他快照一致导出（同步点并发删图互斥 + 闸门释放后可删 + 缺失媒体必败 + 回收站实况/BGM + ZIP/WYE1 双模式）
        // =====================================================================
        run {
            val pubPhotoBytes = buildFakePhotoBytes(201)
            val pubMotionBytes = generateDeterministicBytes(2048, 202L)
            val pubBgmBytes = generateDeterministicBytes(1024, 203L)
            val trashPhotoBytes = buildFakePhotoBytes(204)
            val trashMotionBytes = generateDeterministicBytes(1536, 205L)
            val trashBgmBytes = generateDeterministicBytes(768, 206L)

            fun seedSnapshotLibrary(dirName: String): File {
                val libDir = File(rootDir, dirName).apply { deleteRecursively(); mkdirs() }
                val photos = File(libDir, "user_photos").apply { mkdirs() }
                val audio = File(libDir, "user_audio").apply { mkdirs() }

                val pubPhoto = File(photos, "pub_main.photo").apply { writeBytes(pubPhotoBytes) }
                val pubMotion = File(photos, "pub_main.motion.mp4").apply { writeBytes(pubMotionBytes) }
                val pubBgm = File(audio, "pub_bgm.m4a").apply { writeBytes(pubBgmBytes) }
                val trashPhoto = File(photos, "trash_live.photo").apply { writeBytes(trashPhotoBytes) }
                val trashMotion = File(photos, "trash_live.motion.mp4").apply { writeBytes(trashMotionBytes) }
                val trashBgm = File(audio, "trash_bgm.mp3").apply { writeBytes(trashBgmBytes) }
                // 孤儿文件：不在索引引用中，导出时必须排除
                File(photos, "orphan_unreferenced.photo").writeBytes(buildFakePhotoBytes(250))
                File(audio, "orphan_unreferenced.mp3").writeBytes(ByteArray(64) { 0x1E })

                val libJson = """
                    {
                      "schemaVersion": 3,
                      "albums": [
                        {
                          "albumId": "alb-snap-1",
                          "title": "海风实况相册",
                          "bgmPath": "${pubBgm.absolutePath.replace("\\", "\\\\")}",
                          "photos": [
                            {
                              "id": "p-pub-1",
                              "assetPath": "${pubPhoto.absolutePath.replace("\\", "\\\\")}",
                              "motionVideoPath": "${pubMotion.absolutePath.replace("\\", "\\\\")}"
                            }
                          ]
                        }
                      ],
                      "trashItems": [
                        {
                          "id": "tr-snap-1",
                          "kind": "photo",
                          "originalBgmPath": "${trashBgm.absolutePath.replace("\\", "\\\\")}",
                          "photo": {
                            "id": "p-trash-live",
                            "assetPath": "${trashPhoto.absolutePath.replace("\\", "\\\\")}",
                            "motionVideoPath": "${trashMotion.absolutePath.replace("\\", "\\\\")}"
                          }
                        }
                      ]
                    }
                """.trimIndent()
                File(libDir, "library_state.json").writeText(libJson, StandardCharsets.UTF_8)
                File(libDir, "memories_state.json").writeText("""{"schemaVersion":3,"hearts":{"p-pub-1":3,"p-trash-live":1},"whispers":{}}""", StandardCharsets.UTF_8)
                return libDir
            }

            val expectedEntries = mapOf(
                "user_photos/pub_main.photo" to pubPhotoBytes,
                "user_photos/pub_main.motion.mp4" to pubMotionBytes,
                "user_audio/pub_bgm.m4a" to pubBgmBytes,
                "user_photos/trash_live.photo" to trashPhotoBytes,
                "user_photos/trash_live.motion.mp4" to trashMotionBytes,
                "user_audio/trash_bgm.mp3" to trashBgmBytes,
            )

            // 9a. 同步点并发删图互斥测试（普通 ZIP 与 WYE1 加密双模式全覆盖）
            for (modePair in listOf("zip" to null, "wye1" to "SnapExport#2026")) {
                val (label, passphrase) = modePair
                val libDir = seedSnapshotLibrary("rem3_conc_$label")
                val targetPhoto = File(libDir, "user_photos/pub_main.photo")
                val gate = StorageMaintenanceGate()
                val outArchive = File(rootDir, "rem3_export_$label.withyou")

                val hookEntered = AtomicBoolean(false)
                val deleteBlockedByGate = AtomicBoolean(false)
                val deleteErrorCode = AtomicReference<String?>(null)

                val summary = BackupArchiveEngine.exportLibrarySnapshotToTempFile(
                    filesDir = libDir,
                    tempArchiveFile = outArchive,
                    passphrase = passphrase,
                    includeVault = false,
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    runExclusiveSnapshot = { block -> gate.withExclusiveAccess(block) },
                    afterIndexCollectedHook = {
                        hookEntered.set(true)
                        // 在采集索引后、打开媒体前，并发线程模拟 MediaImportController.delete() 经 storageGate 删同一张照片
                        val deleter = Thread {
                            try {
                                gate.withSharedAccess {
                                    targetPhoto.delete()
                                }
                            } catch (frozen: StorageFrozenException) {
                                deleteBlockedByGate.set(true)
                                deleteErrorCode.set(frozen.errorCode)
                            }
                        }
                        deleter.start()
                        deleter.join(5_000L)
                        assertTrue("Rem3-9a ($label): Concurrent delete thread completed within gate hook", !deleter.isAlive)
                    },
                )

                assertTrue(
                    "Rem3-9a ($label): Exclusive gate blocked concurrent delete (restore_in_progress) while photo stayed intact",
                    hookEntered.get() &&
                        deleteBlockedByGate.get() &&
                        deleteErrorCode.get() == ErrorClassifier.CODE_RESTORE_IN_PROGRESS &&
                        targetPhoto.isFile &&
                        summary.photoCount == 1 &&
                        outArchive.isFile,
                )

                // 校验归档内容（WYE1 先认证解密为标准 ZIP 再校验），确认包含全部主图/实况/BGM/回收站实况与 BGM，且排除孤儿
                val zipToInspect = if (passphrase != null) {
                    assertTrue("Rem3-9a (wye1): Output archive starts with WYE1 magic", Wye1CryptoStream.isWye1File(outArchive))
                    File(rootDir, "rem3_export_${label}_dec.zip").also { dec ->
                        Wye1CryptoStream.decryptFileToFile(outArchive, dec, passphrase)
                    }
                } else {
                    outArchive
                }

                ZipFile(zipToInspect).use { zf ->
                    for ((entryName, expectedBytes) in expectedEntries) {
                        val entry = zf.getEntry(entryName)
                        assertTrue("Rem3-9a ($label): Archive contains required entry '$entryName'", entry != null)
                        val actualBytes = zf.getInputStream(entry!!).use { it.readBytes() }
                        assertTrue("Rem3-9a ($label): Entry '$entryName' matches source bytes", actualBytes.contentEquals(expectedBytes))
                    }
                    assertTrue(
                        "Rem3-9a ($label): Archive excludes unreferenced orphan media",
                        zf.getEntry("user_photos/orphan_unreferenced.photo") == null &&
                            zf.getEntry("user_audio/orphan_unreferenced.mp3") == null,
                    )
                }

                // 闸门释放后，删除重试必须成功！
                val deletedAfterRelease = gate.withSharedAccess { targetPhoto.delete() }
                assertTrue(
                    "Rem3-9a ($label): Retry delete succeeds once exclusive export gate is released",
                    deletedAfterRelease && !targetPhoto.exists(),
                )
            }

            // 9b. 物理文件预先缺失必败（missing_media_file），覆盖主图/实况/BGM/回收站实况/回收站 BGM 及 ZIP & WYE1 双模式
            val missingCases = listOf(
                "pub_photo" to "user_photos/pub_main.photo",
                "pub_motion" to "user_photos/pub_main.motion.mp4",
                "pub_bgm" to "user_audio/pub_bgm.m4a",
                "trash_motion" to "user_photos/trash_live.motion.mp4",
                "trash_bgm" to "user_audio/trash_bgm.mp3",
            )
            for ((caseName, relPath) in missingCases) {
                for (modePair in listOf("zip" to null, "wye1" to "SnapExport#2026")) {
                    val (label, passphrase) = modePair
                    val libDir = seedSnapshotLibrary("rem3_miss_${caseName}_$label")
                    assertTrue("Rem3-9b: Remove fixture $relPath", File(libDir, relPath).delete())
                    val tempOut = File(rootDir, "rem3_fail_${caseName}_$label.export.tmp")
                    val gate = StorageMaintenanceGate()
                    expectBackupError(
                        "Rem3-9b ($caseName / $label): Pre-missing referenced media fails with missing_media_file",
                        ErrorClassifier.CODE_MISSING_MEDIA_FILE,
                    ) {
                        BackupArchiveEngine.exportLibrarySnapshotToTempFile(
                            filesDir = libDir,
                            tempArchiveFile = tempOut,
                            passphrase = passphrase,
                            availableSpaceBytes = 512L * 1024L * 1024L,
                            runExclusiveSnapshot = { block -> gate.withExclusiveAccess(block) },
                        )
                    }
                    assertTrue(
                        "Rem3-9b ($caseName / $label): Failed export cleans up partial temp file & releases gate",
                        !tempOut.exists() && !gate.isExclusiveActive,
                    )
                }
            }
        }

        // =====================================================================
        // 10. 阶段 2 项 4：暗室可恢复迁移日志与确定性私有暂存单测矩阵
        // =====================================================================
        run {
            val transferRoot = File(rootDir, "rem4_vault_transfer").apply { mkdirs() }
            val userPhotosDir = File(transferRoot, "user_photos").apply { mkdirs() }
            val userAudioDir = File(transferRoot, "user_audio").apply { mkdirs() }
            val cacheDir = File(transferRoot, "cache").apply { mkdirs() }
            val thumbCacheDir = File(cacheDir, "thumb_cache").apply { mkdirs() }
            val primaryDek = VaultCryptoEngine.randomBytes(VaultCryptoEngine.DEK_SIZE_BYTES)

            // 10a. 先写意图日志再建暂存目录 + 完整日志生命周期
            run {
                val failOpId = "op_fail_before_mkdir"
                var renameThrew = false
                try {
                    VaultTransferJournalEngine.beginJournal(
                        filesDir = transferRoot,
                        opId = failOpId,
                        direction = VaultTransferJournalEngine.DIRECTION_TO_VAULT,
                        activeMode = VaultMode.PRIMARY,
                        itemIds = listOf("p-1"),
                        nowMs = 1000L,
                        atomicRename = { _, _ -> throw IOException("Simulated journal disk failure") },
                    )
                } catch (_: IOException) {
                    renameThrew = true
                }
                assertTrue("Rem4-10a: beginJournal throws when journal write fails", renameThrew)
                assertTrue(
                    "Rem4-10a: Staging directory is NOT created when journal write fails",
                    !File(File(transferRoot, "vault_staging"), failOpId).exists(),
                )

                val op1 = "op_to_vault_2026_01"
                val op2 = "op_from_vault_2026_02"
                assertTrue(
                    "Rem4-10a: beginJournal creates journal and staging dir for op1",
                    VaultTransferJournalEngine.beginJournal(
                        filesDir = transferRoot,
                        opId = op1,
                        direction = VaultTransferJournalEngine.DIRECTION_TO_VAULT,
                        activeMode = VaultMode.PRIMARY,
                        requestedMode = VaultMode.PRIMARY.wireValue,
                        itemIds = listOf("p-a", "p-b"),
                        nowMs = 2000L,
                    ),
                )
                assertTrue(
                    "Rem4-10a: op1 staging dir exists after beginJournal",
                    File(File(transferRoot, "vault_staging"), op1).isDirectory,
                )
                assertTrue(
                    "Rem4-10a: beginJournal succeeds for op2 with earlier createdAtMs",
                    VaultTransferJournalEngine.beginJournal(
                        filesDir = transferRoot,
                        opId = op2,
                        direction = VaultTransferJournalEngine.DIRECTION_FROM_VAULT,
                        activeMode = VaultMode.DECOY,
                        requestedMode = VaultMode.DECOY.wireValue,
                        itemIds = listOf("p-decoy-1"),
                        nowMs = 1500L,
                    ),
                )

                // 更新 op1 暂存路径与待清理路径（严格传入归属 op1 暂存目录与 user_photos 的合法路径）
                val op1StagedSample = File(File(File(transferRoot, "vault_staging"), op1), "vt_aaaaaaaaaaaaaaaaaaaaaaaa.wyvm").canonicalFile.absolutePath
                val op1CleanupSample = File(userPhotosDir, "a.jpg").canonicalFile.absolutePath
                assertTrue(
                    "Rem4-10a: updateJournal updates op1 phase and path lists",
                    VaultTransferJournalEngine.updateJournal(
                        filesDir = transferRoot,
                        opId = op1,
                        activeMode = VaultMode.PRIMARY,
                        phase = VaultTransferJournalEngine.PHASE_COMMITTED,
                        stagingPaths = listOf(op1StagedSample),
                        cleanupPaths = listOf(op1CleanupSample),
                        nowMs = 2500L,
                    ),
                )
                // 仅更新 phase（传 null 保留原 stagingPaths/cleanupPaths）
                assertTrue(
                    "Rem4-10a: updateJournal preserves existing paths when optional args are null",
                    VaultTransferJournalEngine.updateJournal(
                        filesDir = transferRoot,
                        opId = op1,
                        activeMode = VaultMode.PRIMARY,
                        phase = VaultTransferJournalEngine.PHASE_COMPLETED,
                        stagingPaths = null,
                        cleanupPaths = null,
                        nowMs = 2600L,
                    ),
                )
                assertTrue(
                    "Rem4-10a: updateJournal returns false for unknown opId",
                    !VaultTransferJournalEngine.updateJournal(
                        filesDir = transferRoot,
                        opId = "op_missing_999",
                        activeMode = VaultMode.PRIMARY,
                        phase = VaultTransferJournalEngine.PHASE_COMMITTED,
                    ),
                )

                // 重复 beginJournal 同 opId 幂等保留 createdAtMs/stagingPaths/cleanupPaths
                assertTrue(
                    "Rem4-10a: Repeated beginJournal is idempotent for same opId/direction/mode",
                    VaultTransferJournalEngine.beginJournal(
                        filesDir = transferRoot,
                        opId = op1,
                        direction = VaultTransferJournalEngine.DIRECTION_TO_VAULT,
                        activeMode = VaultMode.PRIMARY,
                        itemIds = listOf("p-a", "p-b"),
                        phase = VaultTransferJournalEngine.PHASE_COMMITTED,
                        nowMs = 2700L,
                    ),
                )
                expectVaultError("Rem4-10a: Conflicting direction for same opId rejected", VaultCryptoEngine.ERR_INVALID_ARGUMENT) {
                    VaultTransferJournalEngine.beginJournal(
                        filesDir = transferRoot,
                        opId = op1,
                        direction = VaultTransferJournalEngine.DIRECTION_FROM_VAULT,
                        activeMode = VaultMode.PRIMARY,
                        itemIds = listOf("p-a"),
                    )
                }

                // readJournals 按 createdAtMs 升序排列且仅含公开元数据
                val journals = VaultTransferJournalEngine.readJournals(transferRoot)
                assertTrue(
                    "Rem4-10a: readJournals returns entries sorted by createdAtMs ascending",
                    journals.size == 2 && journals[0].opId == op2 && journals[1].opId == op1,
                    "journals=$journals",
                )
                val loadedOp1 = journals[1]
                assertTrue(
                    "Rem4-10a: op1 retained original createdAtMs and path lists across idempotent updates",
                    loadedOp1.createdAtMs == 2000L &&
                        loadedOp1.updatedAtMs == 2700L &&
                        loadedOp1.stagingPaths == listOf(op1StagedSample) &&
                        loadedOp1.cleanupPaths == listOf(op1CleanupSample) &&
                        loadedOp1.itemIds == listOf("p-a", "p-b"),
                )
                val journalRaw = VaultTransferJournalEngine.journalFile(transferRoot).readText(StandardCharsets.UTF_8)
                assertTrue(
                    "Rem4-10a: Journal JSON contains only public metadata schema keys",
                    journalRaw.contains("\"schemaVersion\":1") &&
                        !journalRaw.contains("whisper") &&
                        !journalRaw.contains("albumTitle"),
                )

                // completeJournal 先清理暂存目录再移除日志记录
                val op2StagedDummy = File(File(File(transferRoot, "vault_staging"), op2), "leftover.tmp").apply {
                    writeText("temp")
                }
                assertTrue("Rem4-10a: op2 dummy staged file created", op2StagedDummy.isFile)
                assertTrue(
                    "Rem4-10a: completeJournal removes op2 staging dir and journal entry",
                    VaultTransferJournalEngine.completeJournal(transferRoot, op2, VaultMode.DECOY),
                )
                assertTrue(
                    "Rem4-10a: op2 staging dir completely deleted by completeJournal",
                    !File(File(transferRoot, "vault_staging"), op2).exists(),
                )
                assertTrue(
                    "Rem4-10a: Repeated completeJournal returns false when already removed",
                    !VaultTransferJournalEngine.completeJournal(transferRoot, op2, VaultMode.DECOY),
                )
                assertTrue(
                    "Rem4-10a: completeJournal cleans op1 as well",
                    VaultTransferJournalEngine.completeJournal(transferRoot, op1, VaultMode.PRIMARY) &&
                        VaultTransferJournalEngine.readJournals(transferRoot).isEmpty(),
                )
            }

            // 10b. opId 白名单与路径穿越/越权防御矩阵
            run {
                val badOpIds = listOf(
                    "",
                    "..",
                    "../evil",
                    "op/sub",
                    "op\\sub",
                    "op with space",
                    "op.dot",
                    "a".repeat(65),
                )
                for (bad in badOpIds) {
                    assertTrue("Rem4-10b: isSafeOpId rejects '$bad'", !VaultTransferJournalEngine.isSafeOpId(bad))
                    expectVaultError("Rem4-10b: beginJournal rejects bad opId '$bad'", VaultCryptoEngine.ERR_INVALID_ARGUMENT) {
                        VaultTransferJournalEngine.beginJournal(
                            filesDir = transferRoot,
                            opId = bad,
                            direction = VaultTransferJournalEngine.DIRECTION_TO_VAULT,
                            activeMode = VaultMode.PRIMARY,
                            itemIds = emptyList(),
                        )
                    }
                    expectVaultError("Rem4-10b: cleanupStagingForOp rejects bad opId '$bad'", VaultCryptoEngine.ERR_INVALID_ARGUMENT) {
                        VaultTransferJournalEngine.cleanupStagingForOp(transferRoot, bad)
                    }
                    expectVaultError("Rem4-10b: completeJournal rejects bad opId '$bad'", VaultCryptoEngine.ERR_INVALID_ARGUMENT) {
                        VaultTransferJournalEngine.completeJournal(transferRoot, bad)
                    }
                }

                // 严格拒绝 vault_staging/* 与 vault_transfer_journal.json 作为加密源
                val stagingProbeDir = File(File(transferRoot, "vault_staging"), "op_probe").apply { mkdirs() }
                val stagingProbeFile = File(stagingProbeDir, "staged.jpg").apply { writeBytes(buildFakePhotoBytes(11)) }
                val journalProbeFile = VaultTransferJournalEngine.journalFile(transferRoot).apply {
                    if (!exists()) writeText("""{"schemaVersion":1,"entries":[]}""")
                }
                val vaultMediaProbe = File(File(File(transferRoot, "vault_media"), "primary"), "secret.wyvm").apply {
                    parentFile?.mkdirs()
                    writeBytes(ByteArray(32))
                }
                assertTrue(
                    "Rem4-10b: isAllowedEncryptSourceFile rejects vault_staging file",
                    !VaultCryptoEngine.isAllowedEncryptSourceFile(stagingProbeFile, transferRoot) &&
                        !VaultTransferJournalEngine.isAllowedEncryptSourcePath(stagingProbeFile, transferRoot),
                )
                assertTrue(
                    "Rem4-10b: isAllowedEncryptSourceFile rejects vault_transfer_journal.json",
                    !VaultCryptoEngine.isAllowedEncryptSourceFile(journalProbeFile, transferRoot) &&
                        !VaultTransferJournalEngine.isAllowedEncryptSourcePath(journalProbeFile, transferRoot),
                )
                assertTrue(
                    "Rem4-10b: isAllowedEncryptSourceFile rejects vault_media file",
                    !VaultCryptoEngine.isAllowedEncryptSourceFile(vaultMediaProbe, transferRoot) &&
                        !VaultTransferJournalEngine.isAllowedEncryptSourcePath(vaultMediaProbe, transferRoot),
                )
                expectVaultError("Rem4-10b: stageEncryptFile rejects vault_staging source", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.stageEncryptFile(
                        filesDir = transferRoot,
                        opId = "op_sec_check",
                        photoId = "p-1",
                        role = VaultTransferJournalEngine.ROLE_PHOTO,
                        sourceFile = stagingProbeFile,
                        dek = primaryDek,
                        mode = VaultMode.PRIMARY,
                    )
                }

                // commitStagedRestoredFiles 拦截跨 opId、越权 targetPath 与改名攻击
                val opGood = "op_commit_sec_good"
                val opOther = "op_commit_sec_other"
                VaultTransferJournalEngine.beginJournal(
                    filesDir = transferRoot,
                    opId = opGood,
                    direction = VaultTransferJournalEngine.DIRECTION_FROM_VAULT,
                    activeMode = VaultMode.PRIMARY,
                    itemIds = listOf("p-good"),
                )
                val goodStagedDir = File(File(transferRoot, "vault_staging"), opGood).apply { mkdirs() }
                val otherStagedDir = File(File(transferRoot, "vault_staging"), opOther).apply { mkdirs() }
                val goodStagedFile = File(goodStagedDir, "vr_abcdef0123456789abcdef01.jpg").apply { writeBytes(buildFakePhotoBytes(21)) }
                val otherStagedFile = File(otherStagedDir, "vr_111111111111111111111111.jpg").apply { writeBytes(buildFakePhotoBytes(22)) }

                expectVaultError("Rem4-10b: commitStagedRestoredFiles rejects stagedPath from another opId", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.commitStagedRestoredFiles(
                        filesDir = transferRoot,
                        opId = opGood,
                        activeMode = VaultMode.PRIMARY,
                        filePairs = listOf(otherStagedFile.absolutePath to File(userPhotosDir, otherStagedFile.name).absolutePath),
                    )
                }
                expectVaultError("Rem4-10b: commitStagedRestoredFiles rejects targetPath outside user_photos/user_audio", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.commitStagedRestoredFiles(
                        filesDir = transferRoot,
                        opId = opGood,
                        activeMode = VaultMode.PRIMARY,
                        filePairs = listOf(goodStagedFile.absolutePath to File(transferRoot, goodStagedFile.name).absolutePath),
                    )
                }
                expectVaultError("Rem4-10b: commitStagedRestoredFiles rejects filename rename attack", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.commitStagedRestoredFiles(
                        filesDir = transferRoot,
                        opId = opGood,
                        activeMode = VaultMode.PRIMARY,
                        filePairs = listOf(goodStagedFile.absolutePath to File(userPhotosDir, "hijacked.jpg").absolutePath),
                    )
                }
                assertTrue(
                    "Rem4-10b: Rejected commit leaves original staged file untouched",
                    goodStagedFile.isFile && otherStagedFile.isFile,
                )
                VaultTransferJournalEngine.completeJournal(transferRoot, opGood, VaultMode.PRIMARY)
                VaultTransferJournalEngine.cleanupStagingForOp(transferRoot, opOther)
                VaultTransferJournalEngine.cleanupStagingForOp(transferRoot, "op_probe")
            }

            // 10c. 确定性加密暂存（移入暗室）、重放幂等、损坏残骸自愈与原子发布
            val opMoveIn = "op_move_in_batch_01"
            VaultTransferJournalEngine.beginJournal(
                filesDir = transferRoot,
                opId = opMoveIn,
                direction = VaultTransferJournalEngine.DIRECTION_TO_VAULT,
                activeMode = VaultMode.PRIMARY,
                itemIds = listOf("photo-100"),
                nowMs = 3000L,
            )
            val photoPlain = generateDeterministicBytes(145_000, 7701L) // 跨 3 块 WYVM
            val motionPlain = generateDeterministicBytes(80_000, 7702L) // 跨 2 块 WYVM
            val bgmPlain = generateDeterministicBytes(22_000, 7703L) // 单块 WYVM
            val srcPhotoFile = File(userPhotosDir, "orig_photo.jpg").apply { writeBytes(photoPlain) }
            val srcMotionFile = File(userPhotosDir, "orig_photo.motion.mp4").apply { writeBytes(motionPlain) }
            val srcBgmFile = File(userAudioDir, "orig_bgm.m4a").apply { writeBytes(bgmPlain) }
            val srcThumbFile = File(thumbCacheDir, "deadbeef12345678_480.webp").apply { writeBytes(ByteArray(128) { 0x5A }) }

            val stagedPhoto1 = VaultTransferJournalEngine.stageEncryptFile(
                filesDir = transferRoot,
                opId = opMoveIn,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_PHOTO,
                sourceFile = srcPhotoFile,
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )
            val stagedMotion1 = VaultTransferJournalEngine.stageEncryptFile(
                filesDir = transferRoot,
                opId = opMoveIn,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_MOTION,
                sourceFile = srcMotionFile,
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )
            val stagedBgm1 = VaultTransferJournalEngine.stageEncryptFile(
                filesDir = transferRoot,
                opId = opMoveIn,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_BGM,
                sourceFile = srcBgmFile,
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )

            assertTrue(
                "Rem4-10c: Deterministic vaultFileName matches vt_<24hex>.wyvm and differs per role",
                stagedPhoto1.vaultFileName.startsWith("vt_") &&
                    stagedPhoto1.vaultFileName.endsWith(".wyvm") &&
                    stagedPhoto1.vaultFileName.length == 32 &&
                    setOf(stagedPhoto1.vaultFileName, stagedMotion1.vaultFileName, stagedBgm1.vaultFileName).size == 3 &&
                    stagedPhoto1.fileSizeBytes == photoPlain.size.toLong() &&
                    stagedMotion1.fileSizeBytes == motionPlain.size.toLong() &&
                    stagedBgm1.fileSizeBytes == bgmPlain.size.toLong(),
            )
            assertTrue(
                "Rem4-10c: stageEncryptFile preserves source files and thumb_cache untouched",
                srcPhotoFile.isFile && srcMotionFile.isFile && srcBgmFile.isFile && srcThumbFile.isFile,
            )

            // 重放 stageEncryptFile 幂等，不产生孤儿文件
            val opMoveInStagingDir = File(File(transferRoot, "vault_staging"), opMoveIn)
            val stagingCountBeforeReplay = opMoveInStagingDir.listFiles()?.size ?: -1
            val stagedPhotoReplay = VaultTransferJournalEngine.stageEncryptFile(
                filesDir = transferRoot,
                opId = opMoveIn,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_PHOTO,
                sourceFile = srcPhotoFile,
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )
            val wyvmCountAfterReplay = opMoveInStagingDir.listFiles()?.count { it.name.endsWith(".wyvm") } ?: -1
            assertTrue(
                "Rem4-10c: Replay stageEncryptFile is idempotent and produces zero orphan files",
                stagedPhotoReplay == stagedPhoto1 &&
                    wyvmCountAfterReplay == 3 &&
                    opMoveInStagingDir.listFiles()?.size == stagingCountBeforeReplay,
            )

            // 模拟暂存密文损坏（半截残骸）：重放自动清理并重新加密成功
            val stagedPhotoFile = File(stagedPhoto1.stagedPath)
            val truncatedStaged = stagedPhotoFile.readBytes().copyOf(stagedPhotoFile.length().toInt() - 10)
            stagedPhotoFile.writeBytes(truncatedStaged)
            val stagedPhotoHealed = VaultTransferJournalEngine.stageEncryptFile(
                filesDir = transferRoot,
                opId = opMoveIn,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_PHOTO,
                sourceFile = srcPhotoFile,
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )
            assertTrue(
                "Rem4-10c: Corrupt partial staged .wyvm is healed cleanly on replay",
                stagedPhotoHealed == stagedPhoto1 &&
                    VaultTransferJournalEngine.verifyWyvmFileIntegrity(stagedPhotoFile, primaryDek) == photoPlain.size.toLong(),
            )

            // 发布前若包含缺失文件名，全批次预检拦截且不移动前序文件
            expectVaultError("Rem4-10c: publishStagedVaultFiles fails atomically if any file missing", VaultCryptoEngine.ERR_FILE_NOT_FOUND) {
                VaultTransferJournalEngine.publishStagedVaultFiles(
                    filesDir = transferRoot,
                    opId = opMoveIn,
                    mode = VaultMode.PRIMARY,
                    vaultFileNames = listOf(stagedPhoto1.vaultFileName, "vt_000000000000000000000000.wyvm"),
                )
            }
            assertTrue("Rem4-10c: Pre-flight check prevented partial move on missing staged file", stagedPhotoFile.isFile)

            // 正常原子发布到 vault_media/primary/
            val publishNames = listOf(stagedPhoto1.vaultFileName, stagedMotion1.vaultFileName, stagedBgm1.vaultFileName)
            assertTrue(
                "Rem4-10c: publishStagedVaultFiles moves all staged files to vault_media/primary",
                VaultTransferJournalEngine.publishStagedVaultFiles(
                    filesDir = transferRoot,
                    opId = opMoveIn,
                    mode = VaultMode.PRIMARY,
                    vaultFileNames = publishNames,
                ),
            )
            val primaryMediaDir = File(File(transferRoot, "vault_media"), "primary")
            assertTrue(
                "Rem4-10c: Staged files moved out of staging and present in vault_media/primary",
                !stagedPhotoFile.exists() &&
                    publishNames.all { File(primaryMediaDir, it).isFile },
            )
            assertTrue(
                "Rem4-10c: Published WYVM files decrypt byte-for-byte identical to source",
                VaultCryptoEngine.decryptWyvmToMemory(File(primaryMediaDir, stagedPhoto1.vaultFileName), primaryDek).contentEquals(photoPlain) &&
                    VaultCryptoEngine.decryptWyvmToMemory(File(primaryMediaDir, stagedMotion1.vaultFileName), primaryDek).contentEquals(motionPlain) &&
                    VaultCryptoEngine.decryptWyvmToMemory(File(primaryMediaDir, stagedBgm1.vaultFileName), primaryDek).contentEquals(bgmPlain),
            )
            // 发布后重复 publishStagedVaultFiles 幂等；删除源文件后重放 stageEncryptFile 仍幂等复用已发布密文
            assertTrue(
                "Rem4-10c: Replay publishStagedVaultFiles is idempotent after commit",
                VaultTransferJournalEngine.publishStagedVaultFiles(
                    filesDir = transferRoot,
                    opId = opMoveIn,
                    mode = VaultMode.PRIMARY,
                    vaultFileNames = publishNames,
                ),
            )
            assertTrue("Rem4-10c: Delete original photo after publish to simulate late replay", srcPhotoFile.delete())
            val postPublishReplay = VaultTransferJournalEngine.stageEncryptFile(
                filesDir = transferRoot,
                opId = opMoveIn,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_PHOTO,
                sourceFile = srcPhotoFile,
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )
            assertTrue(
                "Rem4-10c: Replay stageEncryptFile after publish reuses verified published WYVM without re-creating staged file",
                postPublishReplay == stagedPhoto1 && !stagedPhotoFile.exists(),
            )
            VaultTransferJournalEngine.completeJournal(transferRoot, opMoveIn, VaultMode.PRIMARY)

            // 10d. 确定性解密暂存（移出暗室）、保留原密文、重放幂等与原子发布
            val opMoveOut = "op_move_out_batch_02"
            VaultTransferJournalEngine.beginJournal(
                filesDir = transferRoot,
                opId = opMoveOut,
                direction = VaultTransferJournalEngine.DIRECTION_FROM_VAULT,
                activeMode = VaultMode.PRIMARY,
                itemIds = listOf("photo-100"),
                nowMs = 4000L,
            )
            val decPhoto1 = VaultTransferJournalEngine.stageDecryptFile(
                filesDir = transferRoot,
                opId = opMoveOut,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_PHOTO,
                vaultFileName = stagedPhoto1.vaultFileName,
                targetDir = "user_photos",
                targetExtension = "jpg",
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )
            val decMotion1 = VaultTransferJournalEngine.stageDecryptFile(
                filesDir = transferRoot,
                opId = opMoveOut,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_MOTION,
                vaultFileName = stagedMotion1.vaultFileName,
                targetDir = "user_photos",
                targetExtension = "motion.mp4",
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )
            val decBgm1 = VaultTransferJournalEngine.stageDecryptFile(
                filesDir = transferRoot,
                opId = opMoveOut,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_BGM,
                vaultFileName = stagedBgm1.vaultFileName,
                targetDir = "user_audio",
                targetExtension = "m4a",
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )
            assertTrue(
                "Rem4-10d: Deterministic restore filenames match vr_<24hex>.<ext> (including motion.mp4)",
                File(decPhoto1.targetPath).name.let { it.startsWith("vr_") && it.endsWith(".jpg") } &&
                    File(decMotion1.targetPath).name.let { it.startsWith("vr_") && it.endsWith(".motion.mp4") } &&
                    File(decBgm1.targetPath).name.let { it.startsWith("vr_") && it.endsWith(".m4a") } &&
                    File(decPhoto1.stagedPath).isFile &&
                    File(decMotion1.stagedPath).isFile &&
                    File(decBgm1.stagedPath).isFile,
            )
            assertTrue(
                "Rem4-10d: stageDecryptFile keeps original vault .wyvm files completely intact",
                publishNames.all { File(primaryMediaDir, it).isFile },
            )
            val decPhotoReplay = VaultTransferJournalEngine.stageDecryptFile(
                filesDir = transferRoot,
                opId = opMoveOut,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_PHOTO,
                vaultFileName = stagedPhoto1.vaultFileName,
                targetDir = "user_photos",
                targetExtension = "jpg",
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )
            assertTrue(
                "Rem4-10d: Replay stageDecryptFile is idempotent with zero orphan files",
                decPhotoReplay == decPhoto1 &&
                    File(File(transferRoot, "vault_staging"), opMoveOut).listFiles()?.size == 3,
            )

            // 损坏暂存解密文件后重放自动重解
            File(decPhoto1.stagedPath).writeBytes(ByteArray(12))
            val decPhotoHealed = VaultTransferJournalEngine.stageDecryptFile(
                filesDir = transferRoot,
                opId = opMoveOut,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_PHOTO,
                vaultFileName = stagedPhoto1.vaultFileName,
                targetDir = "user_photos",
                targetExtension = "jpg",
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )
            assertTrue(
                "Rem4-10d: Truncated staged plaintext is healed cleanly on replay",
                decPhotoHealed == decPhoto1 && File(decPhoto1.stagedPath).readBytes().contentEquals(photoPlain),
            )

            // 原子提交还原文件到 user_photos/ 与 user_audio/
            val commitPairs = listOf(
                decPhoto1.stagedPath to decPhoto1.targetPath,
                decMotion1.stagedPath to decMotion1.targetPath,
                decBgm1.stagedPath to decBgm1.targetPath,
            )
            val committed1 = VaultTransferJournalEngine.commitStagedRestoredFiles(
                filesDir = transferRoot,
                opId = opMoveOut,
                activeMode = VaultMode.PRIMARY,
                filePairs = commitPairs,
            )
            assertTrue(
                "Rem4-10d: commitStagedRestoredFiles atomically moves restored files with exact byte fidelity",
                committed1 == listOf(decPhoto1.targetPath, decMotion1.targetPath, decBgm1.targetPath) &&
                    !File(decPhoto1.stagedPath).exists() &&
                    !File(decMotion1.stagedPath).exists() &&
                    !File(decBgm1.stagedPath).exists() &&
                    File(decPhoto1.targetPath).readBytes().contentEquals(photoPlain) &&
                    File(decMotion1.targetPath).readBytes().contentEquals(motionPlain) &&
                    File(decBgm1.targetPath).readBytes().contentEquals(bgmPlain),
            )
            val committedReplay = VaultTransferJournalEngine.commitStagedRestoredFiles(
                filesDir = transferRoot,
                opId = opMoveOut,
                activeMode = VaultMode.PRIMARY,
                filePairs = commitPairs,
            )
            assertTrue(
                "Rem4-10d: Replay commitStagedRestoredFiles is idempotent after commit",
                committedReplay == committed1,
            )
            val postCommitDecReplay = VaultTransferJournalEngine.stageDecryptFile(
                filesDir = transferRoot,
                opId = opMoveOut,
                photoId = "photo-100",
                role = VaultTransferJournalEngine.ROLE_PHOTO,
                vaultFileName = stagedPhoto1.vaultFileName,
                targetDir = "user_photos",
                targetExtension = "jpg",
                dek = primaryDek,
                mode = VaultMode.PRIMARY,
            )
            assertTrue(
                "Rem4-10d: Replay stageDecryptFile after commit reuses targetPath without recreating staged file",
                postCommitDecReplay == decPhoto1 && !File(decPhoto1.stagedPath).exists(),
            )
            VaultTransferJournalEngine.completeJournal(transferRoot, opMoveOut, VaultMode.PRIMARY)

            // 10e. 锁定态（无密钥）彻底清除未提交明文暂存，且保护原暗室密文零损
            run {
                val opAbortOut = "op_abort_locked_cleanup"
                VaultTransferJournalEngine.beginJournal(
                    filesDir = transferRoot,
                    opId = opAbortOut,
                    direction = VaultTransferJournalEngine.DIRECTION_FROM_VAULT,
                    activeMode = VaultMode.PRIMARY,
                    itemIds = listOf("photo-100"),
                    nowMs = 9000L,
                )
                val abortedStaged = VaultTransferJournalEngine.stageDecryptFile(
                    filesDir = transferRoot,
                    opId = opAbortOut,
                    photoId = "photo-100",
                    role = VaultTransferJournalEngine.ROLE_PHOTO,
                    vaultFileName = stagedPhoto1.vaultFileName,
                    targetDir = "user_photos",
                    targetExtension = "jpg",
                    dek = primaryDek,
                    mode = VaultMode.PRIMARY,
                )
                assertTrue("Rem4-10e: Uncommitted plaintext staged file created before simulated crash", File(abortedStaged.stagedPath).isFile)

                // 模拟崩溃重启后处于暗室锁定态（不持有任何 DEK）：仅通过公开日志即可识别并彻底清除未提交明文暂存
                val pending = VaultTransferJournalEngine.readJournals(transferRoot)
                assertTrue(
                    "Rem4-10e: Locked cold start reads pending staging journal without DEK",
                    pending.size == 1 &&
                        pending[0].opId == opAbortOut &&
                        pending[0].phase == VaultTransferJournalEngine.PHASE_STAGING,
                )
                assertTrue(
                    "Rem4-10e: Locked cleanupStagingForOp removes uncommitted plaintext staging dir",
                    VaultTransferJournalEngine.cleanupStagingForOp(transferRoot, opAbortOut, VaultMode.NONE) &&
                        !File(abortedStaged.stagedPath).exists() &&
                        !File(File(transferRoot, "vault_staging"), opAbortOut).exists(),
                )
                assertTrue(
                    "Rem4-10e: Locked completeJournal removes cleaned journal entry",
                    VaultTransferJournalEngine.completeJournal(transferRoot, opAbortOut, VaultMode.NONE) &&
                        VaultTransferJournalEngine.readJournals(transferRoot).isEmpty(),
                )
                assertTrue(
                    "Rem4-10e: Original vault .wyvm ciphertext remains 100% intact after locked staging cleanup",
                    publishNames.all { File(primaryMediaDir, it).isFile } &&
                        VaultTransferJournalEngine.verifyWyvmFileIntegrity(
                            File(primaryMediaDir, stagedPhoto1.vaultFileName),
                            primaryDek,
                        ) == photoPlain.size.toLong(),
                )
            }

            // 10f. 红队 P1 安全权限边界与跨模式隔离防御矩阵（锁定态/伪装态/方向与前缀越权全拦截）
            run {
                val p1PrimaryToOp = "op_redteam_p1_primary_to"
                val p1PrimaryFromOp = "op_redteam_p1_primary_from"

                // 1) 锁定态禁止 beginJournal（即便显式传 requestedMode="primary"）
                expectVaultError("Rem4-10f: Locked beginJournal rejected even with explicit requestedMode", VaultCryptoEngine.ERR_VAULT_LOCKED) {
                    VaultTransferJournalEngine.beginJournal(
                        filesDir = transferRoot,
                        opId = "op_locked_forged",
                        direction = VaultTransferJournalEngine.DIRECTION_TO_VAULT,
                        activeMode = VaultMode.NONE,
                        requestedMode = VaultMode.PRIMARY.wireValue,
                        itemIds = listOf("p-1"),
                    )
                }
                assertTrue(
                    "Rem4-10f: Locked beginJournal created no staging dir or journal entry",
                    !File(File(transferRoot, "vault_staging"), "op_locked_forged").exists() &&
                        VaultTransferJournalEngine.readJournals(transferRoot).none { it.opId == "op_locked_forged" },
                )

                // 2) decoy 态禁止显式传 requestedMode="primary" 建日志
                expectVaultError("Rem4-10f: Decoy mode cannot begin primary transfer journal", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.beginJournal(
                        filesDir = transferRoot,
                        opId = "op_decoy_forged_primary",
                        direction = VaultTransferJournalEngine.DIRECTION_TO_VAULT,
                        activeMode = VaultMode.DECOY,
                        requestedMode = VaultMode.PRIMARY.wireValue,
                        itemIds = listOf("p-1"),
                    )
                }

                // 准备一条 primary to_vault 与一条 primary from_vault 在途日志及对应暂存文件
                VaultTransferJournalEngine.beginJournal(
                    filesDir = transferRoot,
                    opId = p1PrimaryToOp,
                    direction = VaultTransferJournalEngine.DIRECTION_TO_VAULT,
                    activeMode = VaultMode.PRIMARY,
                    itemIds = listOf("photo-100"),
                    nowMs = 10_000L,
                )
                val p1Src = File(userPhotosDir, "p1_guard.jpg").apply { writeBytes(buildFakePhotoBytes(31)) }
                val p1StagedEnc = VaultTransferJournalEngine.stageEncryptFile(
                    filesDir = transferRoot,
                    opId = p1PrimaryToOp,
                    photoId = "photo-p1",
                    role = VaultTransferJournalEngine.ROLE_PHOTO,
                    sourceFile = p1Src,
                    dek = primaryDek,
                    mode = VaultMode.PRIMARY,
                )
                VaultTransferJournalEngine.beginJournal(
                    filesDir = transferRoot,
                    opId = p1PrimaryFromOp,
                    direction = VaultTransferJournalEngine.DIRECTION_FROM_VAULT,
                    activeMode = VaultMode.PRIMARY,
                    itemIds = listOf("photo-100"),
                    nowMs = 10_001L,
                )
                val p1StagedDec = VaultTransferJournalEngine.stageDecryptFile(
                    filesDir = transferRoot,
                    opId = p1PrimaryFromOp,
                    photoId = "photo-100",
                    role = VaultTransferJournalEngine.ROLE_PHOTO,
                    vaultFileName = stagedPhoto1.vaultFileName,
                    targetDir = "user_photos",
                    targetExtension = "jpg",
                    dek = primaryDek,
                    mode = VaultMode.PRIMARY,
                )

                // 3) updateJournal: 锁定态拒判、decoy 态篡改 primary 日志拒判、越权 stagingPaths/cleanupPaths 拒判
                expectVaultError("Rem4-10f: Locked updateJournal rejected with vault_locked", VaultCryptoEngine.ERR_VAULT_LOCKED) {
                    VaultTransferJournalEngine.updateJournal(
                        filesDir = transferRoot,
                        opId = p1PrimaryToOp,
                        activeMode = VaultMode.NONE,
                        phase = VaultTransferJournalEngine.PHASE_COMPLETED,
                    )
                }
                expectVaultError("Rem4-10f: Decoy mode cannot tamper primary journal to completed", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.updateJournal(
                        filesDir = transferRoot,
                        opId = p1PrimaryToOp,
                        activeMode = VaultMode.DECOY,
                        phase = VaultTransferJournalEngine.PHASE_COMPLETED,
                    )
                }
                assertTrue(
                    "Rem4-10f: Primary journal phase remains 'staging' after blocked decoy tamper",
                    VaultTransferJournalEngine.readJournals(transferRoot).first { it.opId == p1PrimaryToOp }.phase ==
                        VaultTransferJournalEngine.PHASE_STAGING,
                )
                expectVaultError("Rem4-10f: updateJournal rejects stagingPaths outside current opId", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.updateJournal(
                        filesDir = transferRoot,
                        opId = p1PrimaryToOp,
                        activeMode = VaultMode.PRIMARY,
                        phase = VaultTransferJournalEngine.PHASE_COMMITTED,
                        stagingPaths = listOf(p1StagedDec.stagedPath),
                    )
                }
                expectVaultError("Rem4-10f: updateJournal rejects cleanupPaths pointing to vault_header/library_state", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.updateJournal(
                        filesDir = transferRoot,
                        opId = p1PrimaryToOp,
                        activeMode = VaultMode.PRIMARY,
                        phase = VaultTransferJournalEngine.PHASE_COMMITTED,
                        cleanupPaths = listOf(File(transferRoot, "vault_header.json").absolutePath),
                    )
                }

                // 4) commitStagedRestoredFiles: 锁定态拒判、decoy 跨模式拒判、无日志拒判、to_vault 方向拒判、非 vr_ 前缀拒判
                expectVaultError("Rem4-10f: Locked commitStagedRestoredFiles rejected with vault_locked", VaultCryptoEngine.ERR_VAULT_LOCKED) {
                    VaultTransferJournalEngine.commitStagedRestoredFiles(
                        filesDir = transferRoot,
                        opId = p1PrimaryFromOp,
                        activeMode = VaultMode.NONE,
                        filePairs = listOf(p1StagedDec.stagedPath to p1StagedDec.targetPath),
                    )
                }
                expectVaultError("Rem4-10f: Decoy mode cannot commit primary staged restored files", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.commitStagedRestoredFiles(
                        filesDir = transferRoot,
                        opId = p1PrimaryFromOp,
                        activeMode = VaultMode.DECOY,
                        filePairs = listOf(p1StagedDec.stagedPath to p1StagedDec.targetPath),
                    )
                }
                expectVaultError("Rem4-10f: commitStagedRestoredFiles rejects opId without matching journal", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.commitStagedRestoredFiles(
                        filesDir = transferRoot,
                        opId = "op_no_journal_exists",
                        activeMode = VaultMode.PRIMARY,
                        filePairs = emptyList(),
                    )
                }
                expectVaultError("Rem4-10f: commitStagedRestoredFiles rejects to_vault opId direction", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.commitStagedRestoredFiles(
                        filesDir = transferRoot,
                        opId = p1PrimaryToOp,
                        activeMode = VaultMode.PRIMARY,
                        filePairs = listOf(p1StagedEnc.stagedPath to File(userPhotosDir, p1StagedEnc.vaultFileName).absolutePath),
                    )
                }
                val sneakyVtInFromDir = File(File(File(transferRoot, "vault_staging"), p1PrimaryFromOp), "vt_1234567890abcdef12345678.wyvm").apply {
                    writeBytes(ByteArray(32))
                }
                expectVaultError("Rem4-10f: commitStagedRestoredFiles rejects non-vr_ filename inside from_vault staging", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.commitStagedRestoredFiles(
                        filesDir = transferRoot,
                        opId = p1PrimaryFromOp,
                        activeMode = VaultMode.PRIMARY,
                        filePairs = listOf(sneakyVtInFromDir.absolutePath to File(userPhotosDir, sneakyVtInFromDir.name).absolutePath),
                    )
                }
                assertTrue(
                    "Rem4-10f: Blocked commit attacks leave staged plaintext unmoved and target absent",
                    File(p1StagedDec.stagedPath).isFile && !File(p1StagedDec.targetPath).exists(),
                )

                // 5) publishStagedVaultFiles: 锁定态、decoy 跨模式、from_vault 方向、非 vt_*.wyvm 均拒判
                expectVaultError("Rem4-10f: Decoy mode cannot publish primary staged vault files", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.publishStagedVaultFiles(
                        filesDir = transferRoot,
                        opId = p1PrimaryToOp,
                        mode = VaultMode.DECOY,
                        vaultFileNames = listOf(p1StagedEnc.vaultFileName),
                    )
                }
                expectVaultError("Rem4-10f: publishStagedVaultFiles rejects from_vault journal direction", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.publishStagedVaultFiles(
                        filesDir = transferRoot,
                        opId = p1PrimaryFromOp,
                        mode = VaultMode.PRIMARY,
                        vaultFileNames = listOf(File(p1StagedDec.stagedPath).name),
                    )
                }
                expectVaultError("Rem4-10f: publishStagedVaultFiles rejects non-vt_*.wyvm filename", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.publishStagedVaultFiles(
                        filesDir = transferRoot,
                        opId = p1PrimaryToOp,
                        mode = VaultMode.PRIMARY,
                        vaultFileNames = listOf("vr_abcdef0123456789abcdef01.jpg"),
                    )
                }

                // 6) decoy 态禁止跨模式 cleanup/complete primary 日志，且无法复用 primary opId 暂存加解密
                expectVaultError("Rem4-10f: Decoy mode cannot cleanup primary staging dir", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.cleanupStagingForOp(transferRoot, p1PrimaryToOp, VaultMode.DECOY)
                }
                expectVaultError("Rem4-10f: Decoy mode cannot complete primary transfer journal", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.completeJournal(transferRoot, p1PrimaryToOp, VaultMode.DECOY)
                }
                expectVaultError("Rem4-10f: Decoy mode cannot stageEncrypt under primary opId", ErrorClassifier.CODE_PERMISSION_DENIED) {
                    VaultTransferJournalEngine.stageEncryptFile(
                        filesDir = transferRoot,
                        opId = p1PrimaryToOp,
                        photoId = "photo-p1",
                        role = VaultTransferJournalEngine.ROLE_PHOTO,
                        sourceFile = p1Src,
                        dek = primaryDek,
                        mode = VaultMode.DECOY,
                    )
                }

                // 合法模式清理收尾
                VaultTransferJournalEngine.completeJournal(transferRoot, p1PrimaryToOp, VaultMode.PRIMARY)
                VaultTransferJournalEngine.completeJournal(transferRoot, p1PrimaryFromOp, VaultMode.PRIMARY)
                assertTrue("Rem4-10f: All P1 test journals cleaned cleanly", VaultTransferJournalEngine.readJournals(transferRoot).isEmpty())
            }

            // 校验新增诊断 action 短码全部合法且不含敏感黑名单子串
            val transferActions = listOf(
                "journal_begin",
                "journal_update",
                "journal_read",
                "journal_complete",
                "stage_encrypt",
                "publish_staged",
                "cleanup_staged",
                "stage_decrypt",
                "commit_restored",
            )
            for (action in transferActions) {
                assertTrue(
                    "Rem4-10e: Diagnostic action token '$action' passes ErrorClassifier.sanitizeToken cleanly",
                    ErrorClassifier.sanitizeToken(action, "fallback") == action,
                )
            }
            Arrays.fill(primaryDek, 0.toByte())
        }

        // =========================================================================
        // 组 11: VaultSecurityController 暗室解锁态自动联动 FLAG_SECURE 全链路校验
        // =========================================================================
        run {
            val secureTestRoot = File(rootDir, "vault_flag_secure_e2e").apply { mkdirs() }
            val secureCacheRoot = File(rootDir, "vault_flag_secure_cache").apply { mkdirs() }
            val testActivity = object : androidx.fragment.app.FragmentActivity() {
                override val filesDir: File = secureTestRoot
                override val cacheDir: File = secureCacheRoot
            }
            val controller = VaultSecurityController(testActivity, StorageMaintenanceGate())
            val dummyMessenger = object : io.flutter.plugin.common.BinaryMessenger {}
            val dummyTextures = object : io.flutter.view.TextureRegistry {
                override fun createSurfaceTexture(): io.flutter.view.TextureRegistry.SurfaceTextureEntry {
                    throw UnsupportedOperationException("not used")
                }
            }
            controller.register(dummyMessenger, dummyTextures)
            var handler = io.flutter.plugin.common.MethodChannel.lastHandler
                ?: throw AssertionError("VaultSecurityController did not register method handler")

            fun invokeVault(method: String, args: Map<String, Any?> = emptyMap()): Map<*, *> {
                val latch = java.util.concurrent.CountDownLatch(1)
                var okValue: Any? = null
                var errInfo: String? = null
                handler(
                    io.flutter.plugin.common.MethodCall(method, args),
                    object : io.flutter.plugin.common.MethodChannel.Result {
                        override fun success(result: Any?) {
                            okValue = result
                            latch.countDown()
                        }
                        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                            errInfo = "$errorCode:$errorMessage"
                            latch.countDown()
                        }
                        override fun notImplemented() {
                            errInfo = "not_implemented"
                            latch.countDown()
                        }
                    },
                )
                assertTrue("Vault call '$method' completes within 10s", latch.await(10, java.util.concurrent.TimeUnit.SECONDS))
                if (errInfo != null) throw AssertionError("Vault call '$method' failed: $errInfo")
                return okValue as Map<*, *>
            }

            fun invokeGuest(method: String, args: Map<String, Any?> = emptyMap()): Any? {
                val latch = java.util.concurrent.CountDownLatch(1)
                var value: Any? = null
                handler(io.flutter.plugin.common.MethodCall(method, args),
                    object : io.flutter.plugin.common.MethodChannel.Result {
                        override fun success(result: Any?) { value = result; latch.countDown() }
                        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                            value = errorCode
                            latch.countDown()
                        }
                        override fun notImplemented() { latch.countDown() }
                    })
                assertTrue("Guest call completes", latch.await(10, java.util.concurrent.TimeUnit.SECONDS))
                return value
            }

            try {
                // 1) 初始默认关闭全局开关且未解锁：无 FLAG_SECURE
                val initStatus = invokeVault("getVaultStatus")
                assertTrue("FlagSecure-1: Default screenSecureEnabled pref is false", initStatus["screenSecureEnabled"] == false)
                assertTrue("Guest lock requires owner authentication", invokeGuest("guestBegin") == false)
                assertTrue(
                    "FlagSecure-1: Locked vault with pref=false has no FLAG_SECURE",
                    !testActivity.window.hasFlag(android.view.WindowManager.LayoutParams.FLAG_SECURE),
                )

                // 2) setupVault 设密并自动进入解锁态：立即启用 FLAG_SECURE，但 screenSecureEnabled 偏好保持 false
                val setupStatus = invokeVault("setupVault", mapOf("primaryPin" to "246810", "decoyPin" to "135791", "enableBiometric" to false))
                assertTrue("FlagSecure-2: setupVault unlocks vault", setupStatus["unlocked"] == true && controller.isVaultUnlocked())
                assertTrue(
                    "FlagSecure-2: setupVault auto-enables window FLAG_SECURE even when global pref=false",
                    testActivity.window.hasFlag(android.view.WindowManager.LayoutParams.FLAG_SECURE),
                )
                assertTrue(
                    "FlagSecure-2: buildStatusMap still reports user pref screenSecureEnabled=false",
                    setupStatus["screenSecureEnabled"] == false,
                )

                // 3) 切后台 onAppBackgrounded：立即清零 DEK 锁定，但不提前清除 FLAG_SECURE（防最近任务截图泄露）
                controller.onAppBackgrounded()
                assertTrue("FlagSecure-3: onAppBackgrounded locks vault immediately", !controller.isVaultUnlocked())
                assertTrue(
                    "FlagSecure-3: onAppBackgrounded keeps FLAG_SECURE active for recents snapshot protection",
                    testActivity.window.hasFlag(android.view.WindowManager.LayoutParams.FLAG_SECURE),
                )

                // 4) 回到前台 onAppResumed：锁态且用户偏好为 false -> 清除 FLAG_SECURE
                controller.onAppResumed()
                assertTrue(
                    "FlagSecure-4: onAppResumed clears FLAG_SECURE when locked and global pref=false",
                    !testActivity.window.hasFlag(android.view.WindowManager.LayoutParams.FLAG_SECURE),
                )

                // 5) unlockWithPin 再次解锁 -> 自动启用 FLAG_SECURE；期间关闭全局开关不误清暗室 FLAG_SECURE
                val unlockStatus = invokeVault("unlockWithPin", mapOf("pin" to "246810"))
                assertTrue("FlagSecure-5: unlockWithPin unlocks vault", unlockStatus["unlocked"] == true)
                assertTrue(
                    "FlagSecure-5: unlockWithPin auto-enables FLAG_SECURE",
                    testActivity.window.hasFlag(android.view.WindowManager.LayoutParams.FLAG_SECURE),
                )
                val disablePrefWhileUnlocked = invokeVault("setScreenSecure", mapOf("enabled" to false))
                assertTrue("FlagSecure-5: pref stays false", disablePrefWhileUnlocked["screenSecureEnabled"] == false)
                assertTrue(
                    "FlagSecure-5: Turning off global pref while unlocked keeps FLAG_SECURE active",
                    testActivity.window.hasFlag(android.view.WindowManager.LayoutParams.FLAG_SECURE),
                )

                // 6) 主动 lockVault -> 按用户偏好 false 立即清除 FLAG_SECURE
                val lockedStatus = invokeVault("lockVault")
                assertTrue("FlagSecure-6: lockVault locks vault", lockedStatus["unlocked"] == false)
                assertTrue(
                    "FlagSecure-6: lockVault restores window FLAG_SECURE to user pref (false)",
                    !testActivity.window.hasFlag(android.view.WindowManager.LayoutParams.FLAG_SECURE),
                )

                invokeVault("unlockWithPin", mapOf("pin" to "135791"))
                assertTrue("Decoy mode hides primary verification", (invokeGuest("guestStatus") as Map<*, *>)["primary"] == false)
                assertTrue("Guest mode cannot start inside decoy vault", invokeGuest("guestBegin") == false)
                invokeVault("lockVault")
                testActivity.failNextCommit = true
                assertTrue("Failed initial guest write reports failure", invokeGuest("guestBegin") == false)
                assertTrue("Failed initial guest write rolls back", (invokeGuest("guestStatus") as Map<*, *>)["locked"] == false)
                assertTrue("Guest lock can start with owner PIN configured", invokeGuest("guestBegin") == true)
                assertTrue("Guest marker is active", (invokeGuest("guestStatus") as Map<*, *>)["locked"] == true)
                var delivered = false
                VaultSecurityController.runIfGuestUnlocked(testActivity) { delivered = true }
                assertTrue("Guest lock suppresses notifications", !delivered)
                val restarted = VaultSecurityController(testActivity, StorageMaintenanceGate())
                restarted.register(dummyMessenger, dummyTextures)
                handler = io.flutter.plugin.common.MethodChannel.lastHandler!!
                assertTrue("Guest marker survives controller restart", (invokeGuest("guestStatus") as Map<*, *>)["locked"] == true)
                restarted.dispose()
                controller.register(dummyMessenger, dummyTextures)
                handler = io.flutter.plugin.common.MethodChannel.lastHandler!!
                val epochField = VaultSecurityController::class.java.getDeclaredField("backgroundEpoch").apply { isAccessible = true }
                val epoch = (epochField.get(controller) as java.util.concurrent.atomic.AtomicLong).get()
                val clearMethod = VaultSecurityController::class.java.getDeclaredMethod("clearGuestLock", java.lang.Long.TYPE).apply { isAccessible = true }
                testActivity.failNextCommit = true
                assertTrue("Failed unlock persistence does not end guest mode", clearMethod.invoke(controller, epoch) == false)
                assertTrue("Guest mode remains locked after failed persistence", (invokeGuest("guestStatus") as Map<*, *>)["locked"] == true)
                assertTrue("Incorrect PIN fails guest exit", invokeGuest("guestExit", mapOf("pin" to "000000")) == "wrong_pin")
                assertTrue("Decoy PIN fails guest exit", invokeGuest("guestExit", mapOf("pin" to "135791")) == "wrong_pin")
                assertTrue("Wrong PIN keeps guest lock", (invokeGuest("guestStatus") as Map<*, *>)["locked"] == true)
                assertTrue("Primary PIN ends guest lock", invokeGuest("guestExit", mapOf("pin" to "246810")) == true)
                assertTrue("Guest verification does not unlock vault", !controller.isVaultUnlocked())
                assertTrue("Guest marker is cleared", (invokeGuest("guestStatus") as Map<*, *>)["locked"] == false)
                VaultSecurityController.runIfGuestUnlocked(testActivity) { delivered = true }
                assertTrue("Notifications resume after owner verification", delivered)

                // 7) 全局偏好设为 true -> 即使主动锁定或退后台回前台，窗口始终保持 FLAG_SECURE
                val enabledPref = invokeVault("setScreenSecure", mapOf("enabled" to true))
                assertTrue("FlagSecure-7: screenSecureEnabled pref becomes true", enabledPref["screenSecureEnabled"] == true)
                assertTrue(
                    "FlagSecure-7: Enabling global pref applies FLAG_SECURE",
                    testActivity.window.hasFlag(android.view.WindowManager.LayoutParams.FLAG_SECURE),
                )
                invokeVault("unlockWithPin", mapOf("pin" to "246810"))
                invokeVault("lockVault")
                controller.onAppBackgrounded()
                controller.onAppResumed()
                assertTrue(
                    "FlagSecure-7: Global pref=true preserves FLAG_SECURE across lock/background/resume",
                    testActivity.window.hasFlag(android.view.WindowManager.LayoutParams.FLAG_SECURE),
                )
            } finally {
                controller.dispose()
            }
        }

        println("V7.0 Vault, WYE1, Restore-Tx & Parser native matrix passed ($passed assertions)")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    $compileArgs = @(
        '-cp', $compiler,
        'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
        '-no-stdlib', '-no-reflect',
        '-classpath', $stdlib,
        '-d', $classesDir,
        $jsonStubKt,
        $extractedValidatorKt
    ) + $stubFiles + @(
        $errorClassifierSource,
        $storageGateSource,
        $vaultDataSource,
        $vaultPrimitivesSource,
        $vaultCryptoEngineSource,
        $vaultJournalEngineSource,
        $vaultControllerSource,
        $motionParserSource,
        $backupPolicySource,
        $wye1CryptoSource,
        $backupEngineSource, (Join-Path (Split-Path $backupEngineSource) 'LanMigrationProgress.kt'),
        $backupSource,
        $fingerprintSource,
        $testKt
    )
    & java @compileArgs
    if ($LASTEXITCODE -ne 0) { throw 'Kotlin compilation failed' }

    & java -cp ($classesDir + ';' + $stdlib) V70VaultAndTxTest $temp
    if ($LASTEXITCODE -ne 0) { throw 'V7.0 Vault, WYE1, Restore-Tx & Parser native matrix failed' }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
