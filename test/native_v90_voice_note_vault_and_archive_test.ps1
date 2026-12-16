$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$kotlinDir = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype'
$manifestPath = Join-Path $root 'android/app/src/main/AndroidManifest.xml'

$voiceSupportSource = Join-Path $kotlinDir 'VoiceNoteSupport.kt'
$voiceControllerSource = Join-Path $kotlinDir 'VoiceNoteController.kt'
$motionControllerSource = Join-Path $kotlinDir 'MotionVideoPlayerController.kt'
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
$waxCryptoSource = Join-Path $kotlinDir 'WaxEnvelopeCrypto.kt'
$waxControllerSource = Join-Path $kotlinDir 'WaxEnvelopeController.kt'

foreach ($src in @(
    $manifestPath,
    $voiceSupportSource,
    $voiceControllerSource,
    $motionControllerSource,
    $errorClassifierSource,
    $storageGateSource,
    $vaultDataSource,
    $vaultControllerSource,
    $motionParserSource,
    $backupSource,
    $waxCryptoSource,
    $waxControllerSource
)) {
    if (!(Test-Path $src)) { throw "Required file not found: $src" }
}

# 从真实 WaxEnvelopeController.kt 提取 WaxEnvelopeVoiceCodec 生产代码，确保零漂移 JVM 实测
$waxControllerRaw = Get-Content -Raw -Encoding UTF8 $waxControllerSource
$codecStart = $waxControllerRaw.IndexOf('internal object WaxEnvelopeVoiceCodec {')
$codecEnd = $waxControllerRaw.IndexOf("class WaxEnvelopeController(", $codecStart)
if ($codecStart -lt 0 -or $codecEnd -le $codecStart) {
    throw 'Could not extract WaxEnvelopeVoiceCodec from WaxEnvelopeController.kt'
}
$extractedWaxVoiceCodec = $waxControllerRaw.Substring($codecStart, $codecEnd - $codecStart)
$commentIdx = $extractedWaxVoiceCodec.LastIndexOf('/**')
if ($commentIdx -gt 0) {
    $extractedWaxVoiceCodec = $extractedWaxVoiceCodec.Substring(0, $commentIdx).TrimEnd()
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

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v90-voice-vault-archive-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $waxVoiceCodecKt = Join-Path $temp 'ExtractedWaxEnvelopeVoiceCodec.kt'
    $waxVoiceCodecContent = @"
package com.withyou.couple_photo_prototype

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.security.MessageDigest
import java.util.UUID
import java.util.zip.ZipFile

$extractedWaxVoiceCodec
"@
    [IO.File]::WriteAllText($waxVoiceCodecKt, $waxVoiceCodecContent, [Text.UTF8Encoding]::new($false))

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
        if (idx < src.length && src[idx] == '}') { idx++; return map }
        while (true) {
            skipWs()
            val key = parseString()
            skipWs()
            expectChar(':')
            map[key] = parseValue()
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
        if (idx < src.length && src[idx] == ']') { idx++; return list }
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
                            val code = src.substring(idx, idx + 4).toInt(16)
                            sb.append(code.toChar())
                            idx += 4
                        }
                        else -> throw JSONException("Invalid escape \\$esc")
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
            isFloat = true; idx++
            while (idx < src.length && src[idx] in '0'..'9') idx++
        }
        if (idx < src.length && (src[idx] == 'e' || src[idx] == 'E')) {
            isFloat = true; idx++
            if (idx < src.length && (src[idx] == '+' || src[idx] == '-')) idx++
            while (idx < src.length && src[idx] in '0'..'9') idx++
        }
        val token = src.substring(start, idx)
        return if (isFloat) {
            token.toDoubleOrNull() ?: throw JSONException("Bad number: $token")
        } else {
            val l = token.toLongOrNull() ?: throw JSONException("Bad int: $token")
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

    fun put(key: String, value: Any?): JSONObject { map[key] = value; return this }
    fun has(key: String): Boolean = map.containsKey(key)
    fun isNull(key: String): Boolean = !map.containsKey(key) || map[key] == null || map[key] === NULL
    fun keys(): Iterator<String> = map.keys.iterator()
    fun opt(key: String): Any? = map[key]

    fun optString(key: String, fallback: String = ""): String {
        val v = map[key]
        return if (v == null || v === NULL) fallback else v.toString()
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
        is String -> when (v.trim().lowercase()) {
            "true", "1" -> true
            "false", "0" -> false
            else -> fallback
        }
        else -> fallback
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
    fun put(value: Any?): JSONArray { list.add(value); return this }
    fun opt(index: Int): Any? = list.getOrNull(index)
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

object Os {
    fun rename(oldPath: String, newPath: String) {
        val src = java.io.File(oldPath)
        val dst = java.io.File(newPath)
        if (dst.exists()) dst.delete()
        if (!src.renameTo(dst)) throw java.io.IOException("rename failed")
    }
}
'@
        'StubSqlite.kt' = @'
package android.database.sqlite
class SQLiteFullException(message: String = "database or disk is full") : RuntimeException(message)
'@
        'StubAndroidCore.kt' = @'
package android.content

import android.content.res.AssetFileDescriptor
import android.net.Uri
import java.io.File
import java.io.InputStream
import java.io.OutputStream

interface SharedPreferences {
    fun getString(key: String, defValue: String?): String?
    fun getBoolean(key: String, defValue: Boolean): Boolean
    fun edit(): Editor
    interface Editor {
        fun putString(key: String, value: String?): Editor
        fun putBoolean(key: String, value: Boolean): Editor
        fun commit(): Boolean
        fun apply()
    }
}

class MemoryPrefs : SharedPreferences {
    private val map = LinkedHashMap<String, Any?>()
    override fun getString(key: String, defValue: String?): String? = map[key] as? String ?: defValue
    override fun getBoolean(key: String, defValue: Boolean): Boolean = map[key] as? Boolean ?: defValue
    override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
        override fun putString(key: String, value: String?): SharedPreferences.Editor { map[key] = value; return this }
        override fun putBoolean(key: String, value: Boolean): SharedPreferences.Editor { map[key] = value; return this }
        override fun commit(): Boolean = true
        override fun apply() {}
    }
}

open class Context {
    companion object { const val MODE_PRIVATE = 0; const val NOTIFICATION_SERVICE = "notification" }
    open val applicationContext: Context get() = this
    open val filesDir: File = File(".")
    open val cacheDir: File = File(".")
    open val contentResolver: ContentResolver = ContentResolver()
    private val prefs = MemoryPrefs()
    @Suppress("UNUSED_PARAMETER") fun getSystemService(name: String): Any? = null
    @Suppress("UNUSED_PARAMETER")
    fun getSharedPreferences(name: String, mode: Int): SharedPreferences = prefs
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
        'StubActivity.kt' = @'
package android.app
import android.content.Context
import android.content.Intent
import android.view.Window
open class Activity : Context() {
    companion object { const val RESULT_OK = -1 }
    open val window: Window = Window()
    open val isFinishing: Boolean = false
    open val isDestroyed: Boolean = false
    open val isInMultiWindowMode: Boolean get() = false
    open fun hasWindowFocus(): Boolean = true
    @Suppress("UNUSED_PARAMETER") fun startActivityForResult(intent: Intent, requestCode: Int) {}
}
'@
        'StubView.kt' = @'
package android.view
import android.graphics.SurfaceTexture
class Window {
    @Suppress("UNUSED_PARAMETER") fun addFlags(flags: Int) {}
    @Suppress("UNUSED_PARAMETER") fun clearFlags(flags: Int) {}
}
object WindowManager { object LayoutParams { const val FLAG_SECURE = 0x00002000 } }
class Surface(@Suppress("UNUSED_PARAMETER") st: SurfaceTexture) { fun release() {} }
'@
        'StubGraphics.kt' = @'
package android.graphics
import java.io.InputStream
import java.io.OutputStream
class SurfaceTexture
class Matrix {
    @Suppress("UNUSED_PARAMETER") fun postRotate(d: Float): Boolean = true
    @Suppress("UNUSED_PARAMETER") fun preScale(sx: Float, sy: Float): Boolean = true
}
class Bitmap(val width: Int = 1, val height: Int = 1) {
    enum class Config { ARGB_8888 }
    enum class CompressFormat { JPEG }
    var isRecycled: Boolean = false
    fun recycle() { isRecycled = true }
    @Suppress("UNUSED_PARAMETER") fun compress(f: CompressFormat, q: Int, out: OutputStream): Boolean = true
    companion object {
        @Suppress("UNUSED_PARAMETER") fun createBitmap(s: Bitmap, x: Int, y: Int, w: Int, h: Int, m: Matrix, f: Boolean): Bitmap = s
        @Suppress("UNUSED_PARAMETER") fun createScaledBitmap(s: Bitmap, w: Int, h: Int, f: Boolean): Bitmap = s
    }
}
object BitmapFactory {
    class Options {
        var inJustDecodeBounds: Boolean = false
        var inSampleSize: Int = 1
        var inPreferredConfig: Bitmap.Config? = null
        var outWidth: Int = 0
        var outHeight: Int = 0
    }
    @Suppress("UNUSED_PARAMETER") fun decodeFile(path: String, opts: Options): Bitmap? = null
    @Suppress("UNUSED_PARAMETER") fun decodeStream(isStream: InputStream, pad: Any?, opts: Options): Bitmap? = null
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
        @Suppress("UNUSED_PARAMETER") fun setUsage(u: Int): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setContentType(c: Int): Builder = this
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
    @Suppress("UNUSED_PARAMETER") fun setDataSource(path: String) {}
    @Suppress("UNUSED_PARAMETER") fun setDataSource(ds: MediaDataSource) {}
    @Suppress("UNUSED_PARAMETER") fun extractMetadata(key: Int): String? = null
    fun release() {}
}
class MediaPlayer {
    var isLooping: Boolean = false
    val isPlaying: Boolean = false
    val videoWidth: Int = 0
    val videoHeight: Int = 0
    val duration: Int = 0
    @Suppress("UNUSED_PARAMETER") fun setAudioAttributes(a: AudioAttributes) {}
    @Suppress("UNUSED_PARAMETER") fun setSurface(s: Surface?) {}
    @Suppress("UNUSED_PARAMETER") fun setVolume(l: Float, r: Float) {}
    @Suppress("UNUSED_PARAMETER") fun setDataSource(ds: MediaDataSource) {}
    @Suppress("UNUSED_PARAMETER") fun setOnPreparedListener(l: ((MediaPlayer) -> Unit)?) {}
    @Suppress("UNUSED_PARAMETER") fun setOnErrorListener(l: ((MediaPlayer, Int, Int) -> Boolean)?) {}
    fun prepareAsync() {}
    fun start() {}
    fun pause() {}
    fun stop() {}
    fun reset() {}
    fun release() {}
}
'@
        'StubAndroidMisc.kt' = @'
package android.net
class Uri
'@
        'StubOs.kt' = @'
package android.os
object Build {
    object VERSION { const val SDK_INT = 33 }
    object VERSION_CODES {
        const val N = 24
        const val O = 26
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
class Handler(@Suppress("UNUSED_PARAMETER") looper: Looper) {
    fun post(r: Runnable): Boolean { r.run(); return true }
    fun postDelayed(r: Runnable, @Suppress("UNUSED_PARAMETER") delayMs: Long): Boolean { r.run(); return true }
    @Suppress("UNUSED_PARAMETER") fun removeCallbacks(r: Runnable) {}
}
'@
        'StubKeystore.kt' = @'
package android.security.keystore
import java.security.spec.AlgorithmParameterSpec
class KeyPermanentlyInvalidatedException(msg: String = "invalidated") : Exception(msg)
object KeyProperties {
    const val KEY_ALGORITHM_HMAC_SHA256 = "HmacSHA256"
    const val KEY_ALGORITHM_AES = "AES"
    const val PURPOSE_SIGN = 1
    const val PURPOSE_VERIFY = 2
    const val PURPOSE_ENCRYPT = 4
    const val PURPOSE_DECRYPT = 8
    const val BLOCK_MODE_GCM = "GCM"
    const val ENCRYPTION_PADDING_NONE = "NoPadding"
    const val AUTH_BIOMETRIC_STRONG = 2
}
class KeyGenParameterSpec : AlgorithmParameterSpec {
    class Builder(@Suppress("UNUSED_PARAMETER") alias: String, @Suppress("UNUSED_PARAMETER") purposes: Int) {
        @Suppress("UNUSED_PARAMETER") fun setKeySize(bits: Int): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setBlockModes(vararg m: String): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setEncryptionPaddings(vararg p: String): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setUserAuthenticationRequired(r: Boolean): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setRandomizedEncryptionRequired(r: Boolean): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setUserAuthenticationParameters(t: Int, tp: Int): Builder = this
        @Suppress("UNUSED_PARAMETER") fun setInvalidatedByBiometricEnrollment(r: Boolean): Builder = this
        fun build(): KeyGenParameterSpec = KeyGenParameterSpec()
    }
}
'@
        'StubAndroidX.kt' = @'
package androidx.fragment.app
import android.app.Activity
open class FragmentActivity : Activity()
'@
        'StubAndroidXCore.kt' = @'
package androidx.core.content
import android.content.Context
import java.util.concurrent.Executor
object ContextCompat {
    @Suppress("UNUSED_PARAMETER") fun getMainExecutor(ctx: Context): Executor = Executor { it.run() }
}
'@
        'StubBiometric.kt' = @'
package androidx.biometric
import android.content.Context
import androidx.fragment.app.FragmentActivity
import java.util.concurrent.Executor
import javax.crypto.Cipher
class BiometricManager {
    companion object {
        const val BIOMETRIC_SUCCESS = 0
        @Suppress("UNUSED_PARAMETER") fun from(ctx: Context): BiometricManager = BiometricManager()
    }
    object Authenticators { const val BIOMETRIC_STRONG = 15 }
    @Suppress("UNUSED_PARAMETER") fun canAuthenticate(auth: Int): Int = -1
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
        open fun onAuthenticationFailed() {}
    }
    class PromptInfo {
        class Builder {
            @Suppress("UNUSED_PARAMETER") fun setTitle(t: CharSequence): Builder = this
            @Suppress("UNUSED_PARAMETER") fun setSubtitle(s: CharSequence): Builder = this
            @Suppress("UNUSED_PARAMETER") fun setNegativeButtonText(t: CharSequence): Builder = this
            @Suppress("UNUSED_PARAMETER") fun setAllowedAuthenticators(a: Int): Builder = this
            fun build(): PromptInfo = PromptInfo()
        }
    }
    @Suppress("UNUSED_PARAMETER") fun authenticate(info: PromptInfo, crypto: CryptoObject) {}
    @Suppress("UNUSED_PARAMETER") fun authenticate(info: PromptInfo) {}
    fun cancelAuthentication() {}
}
'@
        'StubExif.kt' = @'
package androidx.exifinterface.media
import java.io.InputStream
class ExifInterface(@Suppress("UNUSED_PARAMETER") input: InputStream) {
    companion object {
        const val TAG_ORIENTATION = "Orientation"
        const val ORIENTATION_NORMAL = 1
        const val ORIENTATION_ROTATE_90 = 6
        const val ORIENTATION_ROTATE_180 = 3
        const val ORIENTATION_ROTATE_270 = 8
        const val ORIENTATION_FLIP_HORIZONTAL = 2
        const val ORIENTATION_FLIP_VERTICAL = 4
        const val ORIENTATION_TRANSPOSE = 5
        const val ORIENTATION_TRANSVERSE = 7
    }
    @Suppress("UNUSED_PARAMETER") fun getAttributeInt(tag: String, defaultValue: Int): Int = defaultValue
}
'@
        'StubFlutter.kt' = @'
package io.flutter.plugin.common
interface BinaryMessenger
class MethodCall(val method: String) {
    @Suppress("UNUSED_PARAMETER") fun <T> argument(key: String): T? = null
}
open class MethodChannel(@Suppress("UNUSED_PARAMETER") m: BinaryMessenger, @Suppress("UNUSED_PARAMETER") name: String) {
    interface Result {
        fun success(result: Any?)
        fun error(errorCode: String, errorMessage: String?, errorDetails: Any?)
        fun notImplemented()
    }
    @Suppress("UNUSED_PARAMETER") fun setMethodCallHandler(handler: ((MethodCall, Result) -> Unit)?) {}
}
interface EventChannel {
    interface EventSink {
        fun success(event: Any?)
        fun error(errorCode: String, errorMessage: String?, errorDetails: Any?)
        fun endOfStream()
    }
}
'@
        'StubTextureRegistry.kt' = @'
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
        $p = Join-Path $temp $entry.Key
        [IO.File]::WriteAllText($p, $entry.Value, [Text.UTF8Encoding]::new($false))
        $stubFiles += $p
    }

    $testKt = Join-Path $temp 'V90VoiceNoteVaultAndArchiveTest.kt'
    $testSource = @'
import com.withyou.couple_photo_prototype.BackupArchiveEngine
import com.withyou.couple_photo_prototype.ErrorClassifier
import com.withyou.couple_photo_prototype.VaultCryptoEngine
import com.withyou.couple_photo_prototype.VaultException
import com.withyou.couple_photo_prototype.VaultMode
import com.withyou.couple_photo_prototype.VaultTransferJournalEngine
import com.withyou.couple_photo_prototype.VoiceNoteSupport
import com.withyou.couple_photo_prototype.WaxEnvelopeCrypto
import com.withyou.couple_photo_prototype.WaxEnvelopeVoiceCodec
import com.withyou.couple_photo_prototype.Wye1CryptoStream
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

object V90VoiceNoteVaultAndArchiveTest {
    private val FAKE_JPEG_HEAD = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte())

    private fun buildFakePhoto(seed: Int): ByteArray =
        FAKE_JPEG_HEAD + ByteArray(128) { (it + seed).toByte() }

    private fun buildFakeM4a(brand: String = "M4A ", bodyLen: Int = 512, seed: Int = 1): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0, 0, 0, 24))
        out.write("ftyp".toByteArray(StandardCharsets.US_ASCII))
        out.write(brand.toByteArray(StandardCharsets.US_ASCII))
        out.write(byteArrayOf(0, 0, 0, 0))
        out.write("isomM4A ".toByteArray(StandardCharsets.US_ASCII))
        out.write(ByteArray(bodyLen) { ((it * 7 + seed) and 0xFF).toByte() })
        return out.toByteArray()
    }

    private fun isValidFakePhoto(file: File): Boolean =
        file.isFile && file.length() >= 4 && file.readBytes().copyOfRange(0, 4).contentEquals(FAKE_JPEG_HEAD)

    private fun writeZip(target: File, entries: List<Pair<String, ByteArray>>) {
        target.parentFile?.mkdirs()
        ZipOutputStream(FileOutputStream(target)).use { zos ->
            for ((name, bytes) in entries) {
                zos.putNextEntry(ZipEntry(name))
                zos.write(bytes)
                zos.closeEntry()
            }
        }
    }

    @JvmStatic
    fun main(args: Array<String>) {
        val workRoot = File(args[0])
        val repoRoot = File(args[1])
        var passed = 0
        fun assertTrue(name: String, cond: Boolean, detail: String = "") {
            if (!cond) throw AssertionError("FAILED [$name]: $detail")
            passed++
            println("[PASS] $name")
        }

        // =====================================================================
        // Part 1: VoiceNoteSupport 白名单、M4A 魔数、振幅/波形重采样与跨文件引用汇总
        // =====================================================================
        run {
            assertTrue(
                "VoiceNoteSupport constants aligned with V9.0 contract",
                VoiceNoteSupport.USER_VOICE_DIR_NAME == "user_voice" &&
                    VoiceNoteSupport.MAX_DURATION_MS == 60_000 &&
                    VoiceNoteSupport.MIN_DURATION_MS == 1_000 &&
                    VoiceNoteSupport.DEFAULT_WAVEFORM_BARS == 28 &&
                    VoiceNoteSupport.MAX_VOICE_FILE_BYTES == 2 * 1024 * 1024,
            )

            val validNames = listOf(
                "vn_12345678.m4a",
                "vn_AbCdEf01_23-45.m4a",
                "vn_" + "a".repeat(64) + ".m4a",
                VoiceNoteSupport.generateVoiceFileName(),
            )
            assertTrue(
                "isValidVoiceFileName accepts valid whitelist names",
                validNames.all { VoiceNoteSupport.isValidVoiceFileName(it) },
                "validNames=$validNames",
            )

            val invalidNames = listOf(
                null,
                "",
                "vn_1234567.m4a", // < 8 chars
                "vn_" + "a".repeat(65) + ".m4a", // > 64 chars
                "audio_12345678.m4a",
                "vn_12345678.mp3",
                "vn_12345678.m4a.bak",
                "../vn_12345678.m4a",
                "user_voice/vn_12345678.m4a",
                "vn_1234\\5678.m4a",
                "vn_1234..78.m4a",
                "vn_12345678\u0000.m4a",
                " vn_12345678.m4a",
            )
            assertTrue(
                "isValidVoiceFileName rejects traversal, bad prefix/ext, length violations",
                invalidNames.none { VoiceNoteSupport.isValidVoiceFileName(it) },
            )

            assertTrue(
                "isValidM4aHeader accepts M4A/mp42/isom/MP4A brands",
                VoiceNoteSupport.isValidM4aHeader(buildFakeM4a("M4A ")) &&
                    VoiceNoteSupport.isValidM4aHeader(buildFakeM4a("mp42")) &&
                    VoiceNoteSupport.isValidM4aHeader(buildFakeM4a("isom")) &&
                    VoiceNoteSupport.isValidM4aHeader(buildFakeM4a("MP4A")),
            )

            val badBrandBox = byteArrayOf(
                0, 0, 0, 16,
                'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte(),
                'E'.code.toByte(), 'V'.code.toByte(), 'I'.code.toByte(), 'L'.code.toByte(),
                0, 0, 0, 0,
            )
            val hugeBoxSize = byteArrayOf(
                0x7F, 0x00, 0x00, 0x00,
                'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte(),
                'M'.code.toByte(), '4'.code.toByte(), 'A'.code.toByte(), ' '.code.toByte(),
            )
            assertTrue(
                "isValidM4aHeader rejects truncated, non-ftyp, unknown brand & oversized box",
                !VoiceNoteSupport.isValidM4aHeader(ByteArray(8)) &&
                    !VoiceNoteSupport.isValidM4aHeader(buildFakePhoto(1)) &&
                    !VoiceNoteSupport.isValidM4aHeader("plain text audio fake".toByteArray()) &&
                    !VoiceNoteSupport.isValidM4aHeader(badBrandBox) &&
                    !VoiceNoteSupport.isValidM4aHeader(hugeBoxSize),
            )

            val amp0 = VoiceNoteSupport.normalizeAmplitude(0)
            val ampNeg = VoiceNoteSupport.normalizeAmplitude(-50)
            val ampSoft = VoiceNoteSupport.normalizeAmplitude(500)
            val ampMid = VoiceNoteSupport.normalizeAmplitude(10_000)
            val ampMax = VoiceNoteSupport.normalizeAmplitude(32_767)
            val ampOver = VoiceNoteSupport.normalizeAmplitude(99_999)
            assertTrue(
                "normalizeAmplitude monotonic smooth mapping into 0..1",
                amp0 == 0f && ampNeg == 0f && ampSoft in 0.05f..0.25f &&
                    ampMid > ampSoft && ampMax == 1f && ampOver == 1f,
                "soft=$ampSoft mid=$ampMid max=$ampMax",
            )

            val fallbackBars = VoiceNoteSupport.resampleWaveform(emptyList())
            val nanBars = VoiceNoteSupport.resampleWaveform(listOf(Float.NaN, Float.POSITIVE_INFINITY))
            val shortBars = VoiceNoteSupport.resampleWaveform(listOf(0.1f, 0.5f, 0.9f))
            val longInput = List(280) { i -> if (i % 10 == 0) 0.92f else 0.18f }
            val longBars = VoiceNoteSupport.resampleWaveform(longInput)
            assertTrue(
                "resampleWaveform produces 28 bars in 0.05..1.0 and 0.12 fallback for empty/NaN",
                fallbackBars.size == 28 && fallbackBars.all { it == 0.12f } &&
                    nanBars.size == 28 && nanBars.all { it == 0.12f } &&
                    shortBars.size == 28 && shortBars.all { it in 0.05f..1.0f } &&
                    shortBars.first() <= shortBars.last() &&
                    longBars.size == 28 && longBars.all { it in 0.85f..1.0f },
                "short=${shortBars.take(4)}, long=${longBars.take(4)}",
            )

            val libJson = JSONObject(
                """
                {
                  "albums": [{
                    "albumId": "a1",
                    "photos": [
                      {"id": "p1", "voiceNote": {"voiceFileName": "vn_album_photo01.m4a"}},
                      {"id": "p2", "voiceFileName": "../evil_traversal.m4a"}
                    ]
                  }],
                  "trashItems": [{
                    "id": "t1",
                    "photo": {"id": "p_trash", "voiceNote": {"voiceFileName": "vn_trash_voice01.m4a"}},
                    "interactions": {"voiceNotes": {"p_trash": {"voiceFileName": "vn_trash_inter01.m4a"}}}
                  }]
                }
                """.trimIndent(),
            )
            val memJson = JSONObject(
                """
                {
                  "voiceNotes": {
                    "p1": {"voiceFileName": "vn_memory_note01.m4a", "durationMs": 4200},
                    "p_bad": {"voiceFileName": "bad_name.mp3", "durationMs": 4200}
                  }
                }
                """.trimIndent(),
            )
            val ritJson = JSONObject(
                """
                {
                  "timeCapsules": [
                    {"id": "c1", "voiceNote": {"voiceFileName": "vn_capsule_note1.m4a"}},
                    {"id": "c2", "voiceNote": {"voiceFileName": "vn_capsule_bad/../../x.m4a"}}
                  ]
                }
                """.trimIndent(),
            )
            val refs = VoiceNoteSupport.collectReferencedVoiceFileNames(libJson, memJson, ritJson)
            assertTrue(
                "collectReferencedVoiceFileNames merges active/trash/memories/capsules and drops invalid names",
                refs == setOf(
                    "vn_album_photo01.m4a",
                    "vn_trash_voice01.m4a",
                    "vn_trash_inter01.m4a",
                    "vn_memory_note01.m4a",
                    "vn_capsule_note1.m4a",
                ),
                "refs=$refs",
            )
        }

        // =====================================================================
        // Part 2: 暗室语音 AES-256-GCM 同步加密迁移、受控临时解密与零明文残留
        // =====================================================================
        run {
            val vaultRoot = File(workRoot, "vault_voice_sandbox").apply { mkdirs() }
            val filesDir = File(vaultRoot, "files").apply { mkdirs() }
            val cacheDir = File(vaultRoot, "cache").apply { mkdirs() }
            val voiceDir = File(filesDir, "user_voice").apply { mkdirs() }
            val dek = VaultCryptoEngine.randomBytes(VaultCryptoEngine.DEK_SIZE_BYTES)
            val wrongDek = VaultCryptoEngine.randomBytes(VaultCryptoEngine.DEK_SIZE_BYTES)

            val plainVoiceName = "vn_vault_secret01.m4a"
            val plainBytes = buildFakeM4a("M4A ", bodyLen = 4096, seed = 42)
            val publicVoiceFile = File(voiceDir, plainVoiceName).apply { writeBytes(plainBytes) }

            assertTrue(
                "VaultCryptoEngine allows user_voice restore/source & ROLE_VOICE",
                VaultCryptoEngine.isAllowedRestoreTargetDir("user_voice") &&
                    VaultCryptoEngine.sanitizeRestoreExtension(null, "user_voice") == "m4a" &&
                    VaultCryptoEngine.isAllowedEncryptSourceFile(publicVoiceFile, filesDir) &&
                    VaultTransferJournalEngine.validateRole("voice") == "voice",
            )

            // 1. 加密移入暗室后，密文落盘在 vault_media/primary/ 且公开 user_voice/ 明文立即抹除
            val cipherName = VaultCryptoEngine.encryptVoiceToVault(
                filesDir = filesDir,
                mode = VaultMode.PRIMARY,
                dek = dek,
                voiceFileName = plainVoiceName,
                vaultId = "vphoto_001",
                deleteSource = true,
            )
            val cipherFile = File(filesDir, "vault_media/primary/$cipherName")
            assertTrue(
                "encryptVoiceToVault encrypts to WYVM and wipes user_voice plaintext",
                cipherName == "vv_vphoto_001.voice.wyvm" &&
                    cipherFile.isFile &&
                    !publicVoiceFile.exists() &&
                    !cipherFile.readBytes().contentEquals(plainBytes) &&
                    BackupArchiveEngine.isReadableVaultMediaFile(cipherFile),
            )

            // 2. 受控临时解密播放 -> 比特级一致 -> purgeVaultVoiceTemp 一键彻底清空
            val tempPlayFile = VaultCryptoEngine.decryptVoiceToTempForPlayback(
                filesDir = filesDir,
                mode = VaultMode.PRIMARY,
                dek = dek,
                vaultId = "vphoto_001",
                cacheDir = cacheDir,
            )
            assertTrue(
                "decryptVoiceToTempForPlayback places plaintext in cacheDir/vault_voice_tmp with exact bytes",
                tempPlayFile.isFile &&
                    tempPlayFile.parentFile?.name == VaultCryptoEngine.VAULT_VOICE_TEMP_DIR_NAME &&
                    tempPlayFile.readBytes().contentEquals(plainBytes),
            )

            // 错密钥解密必须失败且不留明文临时文件
            var wrongDekBlocked = false
            try {
                VaultCryptoEngine.decryptVoiceToTempForPlayback(
                    filesDir = filesDir,
                    mode = VaultMode.PRIMARY,
                    dek = wrongDek,
                    vaultId = "vphoto_001",
                    cacheDir = cacheDir,
                )
            } catch (e: VaultException) {
                wrongDekBlocked = (e.errorCode == VaultCryptoEngine.ERR_CORRUPT_VAULT)
            }
            assertTrue("Wrong DEK rejected with corrupt_vault during vault voice playback decrypt", wrongDekBlocked)

            val purged = VaultCryptoEngine.purgeVaultVoiceTemp(cacheDir)
            val tmpDirAfterPurge = File(cacheDir, VaultCryptoEngine.VAULT_VOICE_TEMP_DIR_NAME)
            assertTrue(
                "purgeVaultVoiceTemp wipes all temp plaintext voice files and dir",
                purged >= 1 && !tempPlayFile.exists() && !tmpDirAfterPurge.exists(),
                "purged=$purged exists=${tmpDirAfterPurge.exists()}",
            )

            // 3. 暗室锁定态禁止加解密
            var lockedBlocked = false
            try {
                VaultCryptoEngine.decryptVoiceToTempForPlayback(
                    filesDir = filesDir,
                    mode = VaultMode.NONE,
                    dek = dek,
                    vaultId = "vphoto_001",
                    cacheDir = cacheDir,
                )
            } catch (e: VaultException) {
                lockedBlocked = (e.errorCode == VaultCryptoEngine.ERR_VAULT_LOCKED)
            }
            assertTrue("Locked vault rejects voice decryption", lockedBlocked)

            // 4. 移出暗室还原公开目录并删除原密文
            val restoredVoice = VaultCryptoEngine.decryptVoiceFromVaultToPublic(
                filesDir = filesDir,
                mode = VaultMode.PRIMARY,
                dek = dek,
                vaultId = "vphoto_001",
                voiceFileName = plainVoiceName,
                deleteVaultFile = true,
            )
            assertTrue(
                "decryptVoiceFromVaultToPublic restores exact bytes to user_voice and deletes ciphertext",
                restoredVoice.isFile &&
                    restoredVoice.name == plainVoiceName &&
                    restoredVoice.readBytes().contentEquals(plainBytes) &&
                    !cipherFile.exists(),
            )

            // 5. 火漆直入暗室预加密接管 + deleteVaultVoice 清理
            val preEncName = VaultCryptoEngine.resolveVaultVoiceFileName("vn_env_direct01.m4a")
            val preTmpPlain = File(vaultRoot, "pre.m4a").apply { writeBytes(plainBytes) }
            val preCipherFile = File(filesDir, "vault_media/primary/$preEncName")
            VaultCryptoEngine.encryptFileToWyvm(preTmpPlain, preCipherFile, dek)
            preTmpPlain.delete()
            val adopted = VaultCryptoEngine.encryptVoiceToVault(
                filesDir = filesDir,
                mode = VaultMode.PRIMARY,
                dek = dek,
                voiceFileName = "vn_env_direct01.m4a",
                vaultId = "vphoto_env_9",
                deleteSource = true,
            )
            val adoptedFile = File(filesDir, "vault_media/primary/$adopted")
            val deletedOk = VaultCryptoEngine.deleteVaultVoice(filesDir, VaultMode.PRIMARY, "vphoto_env_9")
            assertTrue(
                "Direct-to-vault pre-encrypted voice adopted by vaultId and deleted cleanly",
                adopted == "vv_vphoto_env_9.voice.wyvm" && !preCipherFile.exists() && deletedOk && !adoptedFile.exists(),
            )
        }

        // =====================================================================
        // Part 3: 整库 .withyou 备份 user_voice/ 精准导出、孤儿排除、事务回滚与 V8 兼容
        // =====================================================================
        run {
            val bkRoot = File(workRoot, "backup_voice_test").apply { mkdirs() }
            val srcFiles = File(bkRoot, "src_device").apply { mkdirs() }
            val srcPhotos = File(srcFiles, "user_photos").apply { mkdirs() }
            val srcVoice = File(srcFiles, "user_voice").apply { mkdirs() }
            val srcVaultPrimary = File(srcFiles, "vault_media/primary").apply { mkdirs() }

            val photoFile = File(srcPhotos, "p_01.photo").apply { writeBytes(buildFakePhoto(11)) }
            val activeVoiceBytes = buildFakeM4a("M4A ", 768, 21)
            val trashVoiceBytes = buildFakeM4a("isom", 640, 22)
            val capsuleVoiceBytes = buildFakeM4a("mp42", 512, 23)
            val orphanVoiceBytes = buildFakeM4a("M4A ", 256, 24)
            File(srcVoice, "vn_active_voice01.m4a").writeBytes(activeVoiceBytes)
            File(srcVoice, "vn_trash_voice002.m4a").writeBytes(trashVoiceBytes)
            File(srcVoice, "vn_capsule_voi003.m4a").writeBytes(capsuleVoiceBytes)
            File(srcVoice, "vn_orphan_unused9.m4a").writeBytes(orphanVoiceBytes)

            val vaultDek = VaultCryptoEngine.randomBytes(VaultCryptoEngine.DEK_SIZE_BYTES)
            val tempPlainForVault = File(bkRoot, "v_tmp.photo").apply { writeBytes(buildFakePhoto(99)) }
            VaultCryptoEngine.encryptFileToWyvm(tempPlainForVault, File(srcVaultPrimary, "item1.wyvm"), vaultDek)
            val tempVoiceForVault = File(bkRoot, "v_tmp.m4a").apply { writeBytes(activeVoiceBytes) }
            VaultCryptoEngine.encryptFileToWyvm(tempVoiceForVault, File(srcVaultPrimary, "vv_item1.voice.wyvm"), vaultDek)
            File(srcFiles, "vault_header.json").writeText("""{"version":1}""")

            File(srcFiles, "library_state.json").writeText(
                """
                {
                  "schemaVersion": 3,
                  "albums": [{
                    "albumId": "alb1",
                    "title": "海风",
                    "photos": [{"id": "p1", "assetPath": "${photoFile.absolutePath.replace("\\", "\\\\")}", "mediaType": "still"}]
                  }],
                  "trashItems": [{
                    "id": "tr1",
                    "photo": {"id": "p_tr", "assetPath": "${photoFile.absolutePath.replace("\\", "\\\\")}", "voiceNote": {"voiceFileName": "vn_trash_voice002.m4a"}}
                  }]
                }
                """.trimIndent(),
            )
            File(srcFiles, "memories_state.json").writeText(
                """
                {
                  "schemaVersion": 3,
                  "hearts": {"p1": 2},
                  "whispers": {},
                  "voiceNotes": {"p1": {"voiceFileName": "vn_active_voice01.m4a", "durationMs": 5000}}
                }
                """.trimIndent(),
            )
            File(srcFiles, "rituals_state.json").writeText(
                """
                {
                  "schemaVersion": 1,
                  "timeCapsules": [{"id": "cap1", "voiceNote": {"voiceFileName": "vn_capsule_voi003.m4a", "durationMs": 8000}}]
                }
                """.trimIndent(),
            )

            // 1. 导出精确包含 3 条引用语音，不打包孤儿语音，且暗室 .voice.wyvm 不虚增 vaultItemCount
            val plainArchive = File(bkRoot, "v90_full.withyou")
            val expSummary = BackupArchiveEngine.exportLibrarySnapshotToTempFile(
                filesDir = srcFiles,
                tempArchiveFile = plainArchive,
                includeVault = true,
                availableSpaceBytes = 512L * 1024L * 1024L,
            )
            ZipFile(plainArchive).use { zf ->
                val names = zf.entries().asSequence().map { it.name }.toSet()
                assertTrue(
                    "Snapshot backup exports referenced active/trash/capsule voices, excludes orphan, preserves vault voice",
                    expSummary.voiceNoteCount == 3 &&
                        expSummary.vaultItemCount == 1 &&
                        names.contains("user_voice/vn_active_voice01.m4a") &&
                        names.contains("user_voice/vn_trash_voice002.m4a") &&
                        names.contains("user_voice/vn_capsule_voi003.m4a") &&
                        !names.contains("user_voice/vn_orphan_unused9.m4a") &&
                        names.contains("vault_media/primary/vv_item1.voice.wyvm"),
                    "summary=$expSummary names=$names",
                )
            }

            // 2. 加密 WYE1 导出 -> 解密 -> 预检 -> 原子恢复到新设备
            val encArchive = File(bkRoot, "v90_enc.withyou")
            BackupArchiveEngine.exportLibrarySnapshotToTempFile(
                filesDir = srcFiles,
                tempArchiveFile = encArchive,
                passphrase = "my-secret-passphrase",
                includeVault = true,
                availableSpaceBytes = 512L * 1024L * 1024L,
            )
            val decArchive = File(bkRoot, "v90_dec.withyou")
            Wye1CryptoStream.decryptFileToFile(encArchive, decArchive, "my-secret-passphrase")
            val inspect = BackupArchiveEngine.inspectArchive(decArchive, 512L * 1024L * 1024L)
            assertTrue(
                "Encrypted WYE1 inspectArchive reads voiceNoteCount=3 & voiceNoteBytes accurately",
                inspect.voiceNoteCount == 3 &&
                    inspect.voiceNoteBytes == (activeVoiceBytes.size + trashVoiceBytes.size + capsuleVoiceBytes.size).toLong(),
                "inspect=$inspect",
            )

            val dstDevice = File(bkRoot, "dst_device").apply { mkdirs() }
            BackupArchiveEngine.commitRestoreArchive(
                archiveFile = decArchive,
                filesDir = dstDevice,
                sandboxDir = File(bkRoot, "sb_ok"),
                rollbackDir = File(bkRoot, "rb_ok"),
                availableSpaceBytes = 512L * 1024L * 1024L,
                imageValidator = ::isValidFakePhoto,
                replaceLocalVault = true,
            )
            assertTrue(
                "commitRestoreArchive restores all 3 user_voice files & vault voice ciphertext intact",
                File(dstDevice, "user_voice/vn_active_voice01.m4a").readBytes().contentEquals(activeVoiceBytes) &&
                    File(dstDevice, "user_voice/vn_trash_voice002.m4a").readBytes().contentEquals(trashVoiceBytes) &&
                    File(dstDevice, "user_voice/vn_capsule_voi003.m4a").readBytes().contentEquals(capsuleVoiceBytes) &&
                    !File(dstDevice, "user_voice/vn_orphan_unused9.m4a").exists() &&
                    File(dstDevice, "vault_media/primary/vv_item1.voice.wyvm").isFile,
            )

            // 3. 事务中途异常回滚 & 强杀冷启自愈：原有 user_voice/ 必须 100% 恢复
            val rollbackDevice = File(bkRoot, "rb_device").apply { mkdirs() }
            File(rollbackDevice, "user_photos").mkdirs()
            val origVoiceBytes = buildFakeM4a("M4A ", 333, 77)
            File(rollbackDevice, "user_voice").apply { mkdirs() }
            File(rollbackDevice, "user_voice/vn_original_keep1.m4a").writeBytes(origVoiceBytes)
            File(rollbackDevice, "library_state.json").writeText("""{"schemaVersion":3,"albums":[]}""")

            var swapThrew = false
            try {
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = plainArchive,
                    filesDir = rollbackDevice,
                    sandboxDir = File(bkRoot, "sb_fail"),
                    rollbackDir = File(bkRoot, "rb_fail"),
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    imageValidator = ::isValidFakePhoto,
                    onBeforeFinalizeSwap = { throw RuntimeException("Injected swap crash") },
                )
            } catch (_: BackupArchiveEngine.BackupException) {
                swapThrew = true
            }
            assertTrue(
                "Immediate tx rollback restores original user_voice directory intact",
                swapThrew &&
                    File(rollbackDevice, "user_voice/vn_original_keep1.m4a").readBytes().contentEquals(origVoiceBytes) &&
                    !File(rollbackDevice, "user_voice/vn_active_voice01.m4a").exists(),
            )

            // 模拟 SWAP_FILES 后未落盘 COMMITTED 强杀，再走冷启自愈
            BackupArchiveEngine.commitRestoreArchive(
                archiveFile = plainArchive,
                filesDir = rollbackDevice,
                sandboxDir = File(bkRoot, "sb_crash"),
                rollbackDir = File(bkRoot, "rb_crash"),
                availableSpaceBytes = 512L * 1024L * 1024L,
                imageValidator = ::isValidFakePhoto,
                simulateCrashBeforeCommit = true,
            )
            val recovery = BackupArchiveEngine.recoverIncompleteRestoreDetailed(rollbackDevice)
            assertTrue(
                "Cold-start restore_tx.json recovery rolls back user_voice cleanly",
                recovery.status == BackupArchiveEngine.TxRecoveryStatus.ROLLED_BACK &&
                    File(rollbackDevice, "user_voice/vn_original_keep1.m4a").readBytes().contentEquals(origVoiceBytes) &&
                    !File(rollbackDevice, "user_voice/vn_active_voice01.m4a").exists(),
            )

            // 4. 100% 兼容 V8 历史不含 user_voice/ 的旧备份包
            val v8LegacyArchive = File(bkRoot, "v8_legacy.withyou")
            FileOutputStream(v8LegacyArchive).use { out ->
                BackupArchiveEngine.exportArchive(
                    libraryBytes = """{"schemaVersion":3,"albums":[{"albumId":"a1","title":"V8","photos":[{"id":"p1","assetPath":"/old/user_photos/p_01.photo"}]}]}""".toByteArray(),
                    memoriesBytes = """{"schemaVersion":3,"hearts":{"p1":1},"whispers":{}}""".toByteArray(),
                    photoFiles = listOf(photoFile),
                    outputStream = out,
                )
            }
            val v8Inspect = BackupArchiveEngine.inspectArchive(v8LegacyArchive, 512L * 1024L * 1024L)
            val v8Dst = File(bkRoot, "v8_dst").apply { mkdirs() }
            BackupArchiveEngine.commitRestoreArchive(
                archiveFile = v8LegacyArchive,
                filesDir = v8Dst,
                sandboxDir = File(bkRoot, "sb_v8"),
                rollbackDir = File(bkRoot, "rb_v8"),
                availableSpaceBytes = 512L * 1024L * 1024L,
                imageValidator = ::isValidFakePhoto,
            )
            assertTrue(
                "V8 backup without user_voice/ inspects and restores cleanly with voiceNoteCount=0",
                v8Inspect.voiceNoteCount == 0 &&
                    File(v8Dst, "user_photos/p_01.photo").isFile &&
                    File(v8Dst, "user_voice").isDirectory,
            )

            // 5. 恶意 user_voice 条目拦截（Zip Slip、伪造头、缺失必需引用）
            val badVoiceArchive = File(bkRoot, "bad_voice_magic.withyou")
            val badLibBytes = """{"albums":[]}""".toByteArray()
            val badVoiceBytes = "NOT_AN_M4A_FILE_DATA_PAYLOAD".toByteArray()
            val badSha256: (ByteArray) -> String = { bytes ->
                java.security.MessageDigest.getInstance("SHA-256")
                    .digest(bytes)
                    .joinToString("") { "%02x".format(it) }
            }
            val badManifestBytes = """
                {
                  "schemaVersion": 3,
                  "files": [
                    {"path": "library_state.json", "size": ${badLibBytes.size}, "sha256": "${badSha256(badLibBytes)}"},
                    {"path": "user_voice/vn_fake_magic001.m4a", "size": ${badVoiceBytes.size}, "sha256": "${badSha256(badVoiceBytes)}"}
                  ]
                }
            """.trimIndent().toByteArray()
            writeZip(
                badVoiceArchive,
                listOf(
                    "manifest.json" to badManifestBytes,
                    "library_state.json" to badLibBytes,
                    "user_voice/vn_fake_magic001.m4a" to badVoiceBytes,
                ),
            )
            var badMagicCode = ""
            try {
                BackupArchiveEngine.commitRestoreArchive(
                    archiveFile = badVoiceArchive,
                    filesDir = File(bkRoot, "bad_dst").apply { mkdirs() },
                    sandboxDir = File(bkRoot, "sb_bad"),
                    rollbackDir = File(bkRoot, "rb_bad"),
                    availableSpaceBytes = 512L * 1024L * 1024L,
                    imageValidator = ::isValidFakePhoto,
                )
            } catch (e: BackupArchiveEngine.BackupException) {
                badMagicCode = e.errorCode
            }
            assertTrue(
                "Backup restore rejects forged non-M4A voice header and Zip Slip",
                badMagicCode == "unreadable_media" &&
                    !BackupArchiveEngine.isSafeArchiveEntryPath("user_voice/../escape.m4a") &&
                    !BackupArchiveEngine.isSafeArchiveEntryPath("user_voice/bad.mp3") &&
                    BackupArchiveEngine.isSafeArchiveEntryPath("user_voice/vn_valid_123456.m4a"),
                "badMagicCode=$badMagicCode",
            )
        }

        // =====================================================================
        // Part 4: 火漆信封 voice/ 白名单打包、4 重门禁解包与 V8 旧信封兼容
        // =====================================================================
        run {
            val envRoot = File(workRoot, "wax_voice_test").apply { mkdirs() }
            val srcVoiceDir = File(envRoot, "src_voice").apply { mkdirs() }
            val dstVoiceDir = File(envRoot, "dst_voice").apply { mkdirs() }
            val validVoiceName = "vn_wax_envelope1.m4a"
            val voiceBytes = buildFakeM4a("M4A ", 1024, 55)
            val voiceFile = File(srcVoiceDir, validVoiceName).apply { writeBytes(voiceBytes) }
            val voiceSha = VoiceNoteSupport.sha256Hex(voiceFile)

            assertTrue(
                "WaxEnvelopeVoiceCodec whitelist accepts V8 entries + voice/vn_*.m4a and rejects traversal/bad names",
                WaxEnvelopeVoiceCodec.isSafeEnvelopeZipEntryName("manifest.json") &&
                    WaxEnvelopeVoiceCodec.isSafeEnvelopeZipEntryName("media/p_0001.jpg") &&
                    WaxEnvelopeVoiceCodec.isSafeEnvelopeZipEntryName("voice/$validVoiceName") &&
                    !WaxEnvelopeVoiceCodec.isSafeEnvelopeZipEntryName("voice/../evil.m4a") &&
                    !WaxEnvelopeVoiceCodec.isSafeEnvelopeZipEntryName("voice/sub/$validVoiceName") &&
                    !WaxEnvelopeVoiceCodec.isSafeEnvelopeZipEntryName("voice/evil.mp3") &&
                    !WaxEnvelopeVoiceCodec.isSafeEnvelopeZipEntryName("voice/bad_prefix_1234.m4a"),
            )

            // 1. 合法火漆信封打包 -> WYE1 加密 -> 解密 -> 提取校验 -> 原子落盘
            val plainEnvZip = File(envRoot, "album_voice.zip")
            writeZip(
                plainEnvZip,
                listOf(
                    "manifest.json" to """{"formatVersion":1,"packageType":"single_album_delta","voiceCount":1,"voices":[{"entryName":"voice/$validVoiceName","fileName":"$validVoiceName","sha256":"$voiceSha"}]}""".toByteArray(),
                    "album_payload.json" to """{"title":"留声相册"}""".toByteArray(),
                    "voice/$validVoiceName" to voiceBytes,
                ),
            )
            val encEnv = File(envRoot, "album_voice.withyou-album")
            WaxEnvelopeCrypto.encryptFile(
                plainSourceFile = plainEnvZip,
                encryptedDestFile = encEnv,
                packageType = WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM,
                coverMeta = JSONObject().put("albumTitle", "留声相册"),
                passphrase = "123456",
            )
            val header = WaxEnvelopeCrypto.readWye1Header(encEnv)
            val key = WaxEnvelopeCrypto.verifyPassphraseFast(header, "123456")
            val decEnvZip = File(envRoot, "album_voice_dec.zip")
            WaxEnvelopeCrypto.decryptToFile(encEnv, header, key, decEnvZip)

            ZipFile(decEnvZip).use { zf ->
                val tmpExtract = File(envRoot, "ext_ok.tmp")
                val (leafName, actualSha) = WaxEnvelopeVoiceCodec.extractAndValidateVoiceEntry(
                    zf = zf,
                    entryName = "voice/$validVoiceName",
                    tempDest = tmpExtract,
                    expectedSha256 = voiceSha,
                )
                val (committedName1, created1) = WaxEnvelopeVoiceCodec.commitValidatedVoiceToPublicDir(
                    validatedTempFile = tmpExtract,
                    originalFileName = leafName,
                    actualSha256 = actualSha,
                    targetVoiceDir = dstVoiceDir,
                )
                // 再次导入同一内容应幂等复用
                val (committedName2, created2) = WaxEnvelopeVoiceCodec.commitValidatedVoiceToPublicDir(
                    validatedTempFile = tmpExtract,
                    originalFileName = leafName,
                    actualSha256 = actualSha,
                    targetVoiceDir = dstVoiceDir,
                )
                // 同名不同内容应分配新合法文件名，不覆盖原文件
                val diffBytes = buildFakeM4a("M4A ", 1024, 99)
                val diffTmp = File(envRoot, "ext_diff.tmp").apply { writeBytes(diffBytes) }
                val (committedName3, created3) = WaxEnvelopeVoiceCodec.commitValidatedVoiceToPublicDir(
                    validatedTempFile = diffTmp,
                    originalFileName = leafName,
                    actualSha256 = VoiceNoteSupport.sha256Hex(diffBytes),
                    targetVoiceDir = dstVoiceDir,
                )
                assertTrue(
                    "Wax envelope voice extract & commit preserves bytes, deduplicates identical, renames conflict safely",
                    committedName1 == validVoiceName && created1 != null &&
                        File(dstVoiceDir, committedName1).readBytes().contentEquals(voiceBytes) &&
                        committedName2 == validVoiceName && created2 == null &&
                        committedName3 != validVoiceName && VoiceNoteSupport.isValidVoiceFileName(committedName3) &&
                        created3 != null && File(dstVoiceDir, committedName3).readBytes().contentEquals(diffBytes),
                )
            }

            // 2. 伪造魔数、超 2MB 体积上限、SHA 篡改全部拦截
            val badEnvZip = File(envRoot, "bad_env.zip")
            val oversizedM4a = buildFakeM4a("M4A ", bodyLen = VoiceNoteSupport.MAX_VOICE_FILE_BYTES + 128, seed = 3)
            writeZip(
                badEnvZip,
                listOf(
                    "voice/vn_forged_magic01.m4a" to "FAKE_AUDIO_HEADER_NOT_MP4".toByteArray(),
                    "voice/vn_oversized_0001.m4a" to oversizedM4a,
                    "voice/$validVoiceName" to voiceBytes,
                ),
            )
            ZipFile(badEnvZip).use { zf ->
                var forgedRejected = false
                try {
                    WaxEnvelopeVoiceCodec.extractAndValidateVoiceEntry(zf, "voice/vn_forged_magic01.m4a", File(envRoot, "t1.tmp"))
                } catch (e: WaxEnvelopeCrypto.EnvelopeException) {
                    forgedRejected = (e.errorCode == WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE)
                }

                var oversizedRejected = false
                try {
                    WaxEnvelopeVoiceCodec.extractAndValidateVoiceEntry(zf, "voice/vn_oversized_0001.m4a", File(envRoot, "t2.tmp"))
                } catch (e: WaxEnvelopeCrypto.EnvelopeException) {
                    oversizedRejected = (e.errorCode == WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE)
                }

                var shaRejected = false
                try {
                    WaxEnvelopeVoiceCodec.extractAndValidateVoiceEntry(
                        zf,
                        "voice/$validVoiceName",
                        File(envRoot, "t3.tmp"),
                        expectedSha256 = "0".repeat(64),
                    )
                } catch (e: WaxEnvelopeCrypto.EnvelopeException) {
                    shaRejected = (e.errorCode == WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE)
                }

                assertTrue(
                    "Wax envelope voice unpack blocks forged header, >2MB file & SHA mismatch with zero temp leftovers",
                    forgedRejected && oversizedRejected && shaRejected &&
                        !File(envRoot, "t1.tmp").exists() &&
                        !File(envRoot, "t2.tmp").exists() &&
                        !File(envRoot, "t3.tmp").exists(),
                )
            }
        }

        // =====================================================================
        // Part 5: 离线隐私红线 & 通道/首帧契约源码核验
        // =====================================================================
        run {
            val manifestText = File(repoRoot, "android/app/src/main/AndroidManifest.xml").readText(StandardCharsets.UTF_8)
            assertTrue(
                "AndroidManifest enforces V11 privacy redline + RECORD_AUDIO + microphone required=false",
                manifestText.contains("""android.permission.RECORD_AUDIO""") &&
                    manifestText.contains("""android:name="android.hardware.microphone" android:required="false"""") &&
                    manifestText.contains("""android:allowBackup="false"""") &&
                    manifestText.contains("""android:usesCleartextTraffic="false"""") &&
                    manifestText.contains("""android.permission.INTERNET""") &&
                    manifestText.contains("""android.permission.ACCESS_NETWORK_STATE""") &&
                    manifestText.contains("""android:name="android.permission.FOREGROUND_SERVICE" tools:node="remove""""),
            )

            val motionText = File(
                repoRoot,
                "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MotionVideoPlayerController.kt",
            ).readText(StandardCharsets.UTF_8)
            assertTrue(
                "MotionVideoPlayerController dispatches first_frame on MEDIA_INFO_VIDEO_RENDERING_START",
                motionText.contains("MEDIA_INFO_VIDEO_RENDERING_START") &&
                    motionText.contains(""""type" to "first_frame""""),
            )

            val voiceCtrlText = File(
                repoRoot,
                "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/VoiceNoteController.kt",
            ).readText(StandardCharsets.UTF_8)
            val requiredTokens = listOf(
                "@Keep",
                "couple_photo_prototype/voice_note",
                "couple_photo_prototype/voice_note_events",
                "\"checkPermission\"",
                "\"requestPermission\"",
                "\"startRecording\"",
                "\"stopRecording\"",
                "\"cancelRecording\"",
                "\"play\"",
                "\"pause\"",
                "\"seek\"",
                "\"stop\"",
                "\"deleteVoiceFile\"",
                "\"pruneOrphanVoiceFiles\"",
                "AUDIOFOCUS_GAIN_TRANSIENT",
                "AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK",
                "fun onHostPause()",
                "fun onVaultLocked()",
                "fun dispose()",
            )
            assertTrue(
                "VoiceNoteController exposes @Keep, full channel methods, audio focus & lifecycle hooks",
                requiredTokens.all { voiceCtrlText.contains(it) },
                "missing=${requiredTokens.filterNot { voiceCtrlText.contains(it) }}",
            )
        }

        println("ALL $passed V9.0 VOICE/VAULT/ARCHIVE NATIVE TESTS PASSED")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $outJar = Join-Path $temp 'v90_voice_test.jar'
    $sources = @(
        $jsonStubKt,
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
        $waxCryptoSource,
        $voiceSupportSource,
        $waxVoiceCodecKt,
        $testKt
    ) + $stubFiles

    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -classpath $stdlib -d $outJar @sources
    if ($LASTEXITCODE -ne 0) { throw "Kotlin compilation failed with exit code $LASTEXITCODE" }

    $runWorkDir = Join-Path $temp 'run_work'
    New-Item -ItemType Directory $runWorkDir | Out-Null
    & java -cp "$outJar;$stdlib" V90VoiceNoteVaultAndArchiveTest $runWorkDir $root
    if ($LASTEXITCODE -ne 0) { throw "V9.0 native voice/vault/archive test failed with exit code $LASTEXITCODE" }
} finally {
    if (Test-Path $temp) { Remove-Item -Recurse -Force $temp }
}
