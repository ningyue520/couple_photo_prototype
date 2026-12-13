$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$kotlinDir = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype'

$cryptoSource = Join-Path $kotlinDir 'CoupleCryptoEngine.kt'
$relationalDbSource = Join-Path $kotlinDir 'LibraryRelationalDb.kt'
$thumbCacheSource = Join-Path $kotlinDir 'ThumbPyramidCache.kt'
$hapticSource = Join-Path $kotlinDir 'HapticCompositionEngine.kt'
$channelSource = Join-Path $kotlinDir 'CoupleSyncChannelController.kt'
$lanSource = Join-Path $kotlinDir 'LanSyncServerController.kt'
$splitSyncSources = @(
    (Join-Path $kotlinDir 'CoupleSyncChannelSpec.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelCryptoExt.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelSecurityExt.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelDbAndMediaExt.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelLanExt.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelWebDavAndEventsExt.kt'),
    (Join-Path $kotlinDir 'LanSyncProtocolSpec.kt'),
    (Join-Path $kotlinDir 'LanSyncProtocolCodec.kt'),
    (Join-Path $kotlinDir 'LanSyncProtocolDiscovery.kt'),
    (Join-Path $kotlinDir 'LanSyncServerSessionExt.kt'),
    (Join-Path $kotlinDir 'LanSyncServerInboundExt.kt'),
    (Join-Path $kotlinDir 'LanSyncServerDiscoveryExt.kt'),
    (Join-Path $kotlinDir 'LanSyncNetworkHelpers.kt')
)
$webDavSource = Join-Path $kotlinDir 'WebDavSyncController.kt'
$errorClassifierSource = Join-Path $kotlinDir 'ErrorClassifier.kt'
$storageGateSource = Join-Path $kotlinDir 'StorageMaintenanceGate.kt'
$qrScannerSource = Join-Path $kotlinDir 'QrScannerController.kt'
$backupCtrlSource = Join-Path $kotlinDir 'BackupArchiveController.kt'
$waxCtrlSource = Join-Path $kotlinDir 'WaxEnvelopeController.kt'

foreach ($src in (@(
    $cryptoSource,
    $relationalDbSource,
    $thumbCacheSource,
    $hapticSource,
    $channelSource,
    $lanSource,
    $webDavSource,
    $errorClassifierSource,
    $storageGateSource,
    $qrScannerSource,
    $backupCtrlSource,
    $waxCtrlSource
) + $splitSyncSources)) {
    if (!(Test-Path $src)) {
        throw "Required Kotlin source not found at $src"
    }
}

$qrScannerRaw = Get-Content -Raw -Encoding UTF8 $qrScannerSource
$qrSpecMatch = [regex]::Match($qrScannerRaw, '(?ms)object QrScannerSpec \{.*?\r?\n\}')
if (-not $qrSpecMatch.Success) {
    throw 'Could not extract QrScannerSpec from QrScannerController.kt'
}
$extractedQrScannerSpec = $qrSpecMatch.Value.Trim()

$backupCtrlRaw = Get-Content -Raw -Encoding UTF8 $backupCtrlSource
$backupThrottleMatch = [regex]::Match($backupCtrlRaw, '(?ms)internal object BackupPassphraseThrottleStore \{.*?\r?\n\}')
if (-not $backupThrottleMatch.Success) {
    throw 'Could not extract BackupPassphraseThrottleStore from BackupArchiveController.kt'
}
$extractedBackupThrottle = $backupThrottleMatch.Value.Trim()

$waxCtrlRaw = Get-Content -Raw -Encoding UTF8 $waxCtrlSource
$waxThrottleMatch = [regex]::Match($waxCtrlRaw, '(?ms)internal object WaxPassphraseThrottleStore \{.*?\r?\n\}')
if (-not $waxThrottleMatch.Success) {
    throw 'Could not extract WaxPassphraseThrottleStore from WaxEnvelopeController.kt'
}
$extractedWaxThrottle = $waxThrottleMatch.Value.Trim()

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
$candidateVersions = @('2.4.20', '2.3.20', '2.2.20', '2.1.20', '2.1.0', '2.0.21')
$compilerDir = Join-Path $cache 'org.jetbrains.kotlin/kotlin-compiler-embeddable'
if (Test-Path $compilerDir) {
    $discoveredVersions = Get-ChildItem $compilerDir -Directory | Sort-Object Name -Descending | ForEach-Object { $_.Name }
    $candidateVersions = @($candidateVersions + $discoveredVersions) | Select-Object -Unique
}
foreach ($candidateVersion in $candidateVersions) {
    $c = Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $candidateVersion
    $s = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $candidateVersion
    $r = Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $candidateVersion
    $ref = Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $candidateVersion
    if ($c -and $s -and $r -and $ref) {
        $kotlinVersion = $candidateVersion
        break
    }
}
if (!$kotlinVersion) {
    throw 'Could not find a complete cached Kotlin compiler toolchain in Gradle caches'
}

$stdlib = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $kotlinVersion
$zxingJar = Find-Any-Version-Jar 'com.google.zxing' 'core' @('3.5.3')
$compiler = @(
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $kotlinVersion),
    $stdlib,
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $kotlinVersion),
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $kotlinVersion),
    (Find-Any-Version-Jar 'org.jetbrains.kotlinx' 'kotlinx-coroutines-core-jvm' @('1.9.0', '1.8.1', '1.8.0', '1.7.1')),
    (Find-Any-Version-Jar 'org.jetbrains' 'annotations' @('23.0.0', '13.0'))
) -join ';'

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v11-core-native-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $extractedQrSpecKt = Join-Path $temp 'ExtractedQrScannerSpec.kt'
    $extractedQrSpecSource = @"
package com.withyou.couple_photo_prototype

import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.LuminanceSource
import com.google.zxing.NotFoundException
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.GlobalHistogramBinarizer
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import java.util.EnumMap
import java.util.Locale
import kotlin.math.roundToInt

$extractedQrScannerSpec
"@
    [IO.File]::WriteAllText($extractedQrSpecKt, $extractedQrSpecSource, [Text.UTF8Encoding]::new($false))
    $extractedThrottleStoresKt = Join-Path $temp 'ExtractedPassphraseThrottleStores.kt'
    $extractedThrottleStoresSource = @"
package com.withyou.couple_photo_prototype

import android.app.Activity
import java.io.File
import java.io.FileOutputStream
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Arrays
import java.util.Locale
import java.util.UUID
import javax.crypto.KeyGenerator
import javax.crypto.Mac
import javax.crypto.SecretKey
import javax.crypto.spec.SecretKeySpec

internal object Wye1CryptoStream {
    class Wye1HeaderInfo(
        val salt: ByteArray,
        val baseNonce: ByteArray,
        val keyCheckCiphertext: ByteArray,
    )
    fun isWye1File(@Suppress("UNUSED_PARAMETER") file: File): Boolean = false
    fun readHeader(@Suppress("UNUSED_PARAMETER") file: File): Wye1HeaderInfo {
        throw UnsupportedOperationException("Stub header reader")
    }
}

object WaxEnvelopeCrypto {
    class EnvelopeHeaderInfo(
        val salt: ByteArray,
        val baseNonce: ByteArray,
        val keyCheckCiphertext: ByteArray,
    )
}

$extractedBackupThrottle

$extractedWaxThrottle
"@
    [IO.File]::WriteAllText($extractedThrottleStoresKt, $extractedThrottleStoresSource, [Text.UTF8Encoding]::new($false))
    $stubFiles = @()
    $stubMap = @{
        'StubAndroidApp.kt' = @'
package android.app
import android.content.ContentResolver
open class Activity {
    open val contentResolver: ContentResolver = ContentResolver()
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
import java.io.File
object Os {
    fun rename(oldPath: String, newPath: String) {
        val src = File(oldPath)
        val dst = File(newPath)
        if (dst.exists()) dst.delete()
        if (!src.renameTo(dst)) {
            throw ErrnoException("rename", OsConstants.EPERM)
        }
    }
}
object OsConstants {
    const val ENOSPC = 28
    const val EACCES = 13
    const val EPERM = 1
}
class ErrnoException(functionName: String, val errno: Int, cause: Throwable? = null) :
    Exception("$functionName failed: errno=$errno", cause)
'@
        'StubAndroidPm.kt' = @'
package android.content.pm
object PackageManager { const val PERMISSION_GRANTED = 0 }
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
    @Suppress("UNUSED_PARAMETER")
    open fun performHapticFeedback(feedbackConstant: Int): Boolean = true
}
'@
        'StubAndroidGraphics.kt' = @'
package android.graphics
import java.io.OutputStream

class Matrix {
    var isIdentity: Boolean = true
    @Suppress("UNUSED_PARAMETER") fun postRotate(degrees: Float): Boolean { isIdentity = false; return true }
    @Suppress("UNUSED_PARAMETER") fun postScale(sx: Float, sy: Float): Boolean { isIdentity = false; return true }
}

class Bitmap private constructor(val width: Int, val height: Int) {
    enum class Config { ARGB_8888 }
    enum class CompressFormat { WEBP, WEBP_LOSSY }
    @Suppress("UNUSED_PARAMETER") fun compress(format: CompressFormat, quality: Int, stream: OutputStream): Boolean = true
    fun recycle() {}
    companion object {
        @Suppress("UNUSED_PARAMETER")
        fun createBitmap(src: Bitmap, x: Int, y: Int, w: Int, h: Int, m: Matrix, filter: Boolean): Bitmap =
            Bitmap(w, h)
    }
}

object BitmapFactory {
    class Options {
        var inJustDecodeBounds: Boolean = false
        var outWidth: Int = 0
        var outHeight: Int = 0
        var inSampleSize: Int = 1
        var inPreferredConfig: Bitmap.Config = Bitmap.Config.ARGB_8888
    }
    @Suppress("UNUSED_PARAMETER")
    fun decodeFile(path: String, opts: Options): Bitmap? = null
}
'@
        'StubExif.kt' = @'
package androidx.exifinterface.media

@Suppress("UNUSED_PARAMETER")
class ExifInterface(path: String) {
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
    @Suppress("UNUSED_PARAMETER")
    fun getAttributeInt(tag: String, defaultValue: Int): Int = defaultValue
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

class Looper {
    companion object {
        private val main = Looper()
        fun getMainLooper(): Looper = main
    }
}

@Suppress("UNUSED_PARAMETER")
class Handler(looper: Looper) {
    fun post(runnable: Runnable): Boolean {
        runnable.run()
        return true
    }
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
            const val PRIMITIVE_THUD = 2
            const val PRIMITIVE_QUICK_RISE = 4
            const val PRIMITIVE_SLOW_RISE = 5
            const val PRIMITIVE_QUICK_FALL = 6
            const val PRIMITIVE_TICK = 7
            const val PRIMITIVE_LOW_TICK = 8
        }
        @Suppress("UNUSED_PARAMETER") fun addPrimitive(id: Int, scale: Float, delay: Int): Composition = this
        fun compose(): VibrationEffect = VibrationEffect()
    }
}

open class Vibrator {
    fun hasVibrator(): Boolean = true
    fun hasAmplitudeControl(): Boolean = true
    @Suppress("UNUSED_PARAMETER") fun areAllPrimitivesSupported(vararg ids: Int): Boolean = true
    @Suppress("UNUSED_PARAMETER") fun arePrimitivesSupported(vararg ids: Int): BooleanArray = BooleanArray(ids.size) { true }
    @Suppress("UNUSED_PARAMETER") fun vibrate(effect: VibrationEffect) {}
    @Suppress("UNUSED_PARAMETER") fun vibrate(effect: VibrationEffect, attrs: VibrationAttributes) {}
}

class VibratorManager {
    val defaultVibrator: Vibrator = Vibrator()
}
'@
        'StubAndroidDatabase.kt' = @'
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
        'StubAndroidSqlite.kt' = @'
package android.database.sqlite

import android.content.ContentValues
import android.content.Context
import android.database.Cursor

class SQLiteFullException(message: String = "disk full") : RuntimeException(message)

class SQLiteDatabase {
    companion object {
        const val CONFLICT_IGNORE = 4
        const val CONFLICT_REPLACE = 5
    }
    var insertCalls: Int = 0
    fun enableWriteAheadLogging(): Boolean = true
    @Suppress("UNUSED_PARAMETER") fun setForeignKeyConstraintsEnabled(enable: Boolean) {}
    @Suppress("UNUSED_PARAMETER") fun execSQL(sql: String) {}
    @Suppress("UNUSED_PARAMETER") fun rawQuery(sql: String, selectionArgs: Array<String>?): Cursor = object : Cursor {
        override fun moveToFirst() = false
        override fun moveToNext() = false
        override fun getString(columnIndex: Int): String? = null
        override fun getInt(columnIndex: Int) = 0
        override fun getLong(columnIndex: Int) = 0L
        override fun close() {}
    }
    @Suppress("UNUSED_PARAMETER") fun insert(table: String, nullColumnHack: String?, values: ContentValues): Long {
        insertCalls++
        return insertCalls.toLong()
    }
    @Suppress("UNUSED_PARAMETER") fun insertWithOnConflict(table: String, nullColumnHack: String?, values: ContentValues, conflictAlgorithm: Int): Long {
        insertCalls++
        return insertCalls.toLong()
    }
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
    val readableDatabase: SQLiteDatabase = writableDatabase
    open fun onConfigure(db: SQLiteDatabase) {}
    abstract fun onCreate(db: SQLiteDatabase)
    abstract fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int)
    open fun close() {}
}
'@
        'StubAndroidContent.kt' = @'
package android.content
import java.io.File

class ContentValues {
    private val map = LinkedHashMap<String, Any?>()
    fun putNull(key: String) { map[key] = null }
    fun put(key: String, value: String?) { map[key] = value }
    fun put(key: String, value: Int) { map[key] = value }
    fun put(key: String, value: Long) { map[key] = value }
    fun put(key: String, value: Double) { map[key] = value }
    fun put(key: String, value: Float) { map[key] = value }
    fun put(key: String, value: ByteArray) { map[key] = value }
    fun size(): Int = map.size
}

class ContentResolver

interface SharedPreferences {
    interface Editor {
        fun putString(key: String, value: String?): Editor
        fun putBoolean(key: String, value: Boolean): Editor
        fun remove(key: String): Editor
        fun clear(): Editor
        fun apply()
        fun commit(): Boolean
    }
    fun getString(key: String, defValue: String?): String?
    fun getBoolean(key: String, defValue: Boolean): Boolean
    fun getAll(): Map<String, *>
    fun edit(): Editor
}

class InMemorySharedPreferences : SharedPreferences {
    private val store = LinkedHashMap<String, Any?>()
    override fun getString(key: String, defValue: String?): String? = (store[key] as? String) ?: defValue
    override fun getBoolean(key: String, defValue: Boolean): Boolean = (store[key] as? Boolean) ?: defValue
    override fun getAll(): Map<String, *> = HashMap(store)
    override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
        private var clearRequested = false
        private val pending = LinkedHashMap<String, Any?>()
        private val removals = HashSet<String>()
        override fun putString(key: String, value: String?): SharedPreferences.Editor { pending[key] = value; return this }
        override fun putBoolean(key: String, value: Boolean): SharedPreferences.Editor { pending[key] = value; return this }
        override fun remove(key: String): SharedPreferences.Editor { removals.add(key); return this }
        override fun clear(): SharedPreferences.Editor { clearRequested = true; return this }
        override fun apply() { commit() }
        override fun commit(): Boolean {
            if (clearRequested) store.clear()
            for (k in removals) store.remove(k)
            for ((k, v) in pending) { if (v == null) store.remove(k) else store[k] = v }
            return true
        }
    }
}

open class Context(
    private val sandboxRoot: File = File(System.getProperty("java.io.tmpdir")),
) {
    companion object {
        const val NSD_SERVICE = "servicediscovery"
        const val WIFI_SERVICE = "wifi"
        const val VIBRATOR_SERVICE = "vibrator"
        const val VIBRATOR_MANAGER_SERVICE = "vibrator_manager"
        const val MODE_PRIVATE = 0
    }
    private val prefsMap = LinkedHashMap<String, InMemorySharedPreferences>()
    open val applicationContext: Context get() = this
    open val contentResolver: ContentResolver = ContentResolver()
    open val filesDir: File get() = File(sandboxRoot, "files").apply { mkdirs() }
    open val cacheDir: File get() = File(sandboxRoot, "cache").apply { mkdirs() }
    @Suppress("UNUSED_PARAMETER") open fun getSystemService(name: String): Any? = null
    @Suppress("UNUSED_PARAMETER") open fun checkSelfPermission(permission: String): Int = 0
    @Suppress("UNUSED_PARAMETER") open fun getDatabasePath(name: String): File = File(sandboxRoot, name)
    @Suppress("UNUSED_PARAMETER") open fun deleteDatabase(name: String): Boolean {
        val f = getDatabasePath(name)
        return !f.exists() || f.delete()
    }
    @Suppress("UNUSED_PARAMETER") open fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
        prefsMap.getOrPut(name) { InMemorySharedPreferences() }
}
'@
        'StubAndroidNsdWifiKeystoreLog.kt' = @'
package android.net.nsd
import java.net.InetAddress
class NsdServiceInfo {
    var serviceName: String? = null
    var serviceType: String? = null
    var host: InetAddress? = null
    var port: Int = 0
}
class NsdManager {
    companion object { const val PROTOCOL_DNS_SD = 1 }
    interface RegistrationListener {
        fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int)
        fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int)
        fun onServiceRegistered(serviceInfo: NsdServiceInfo)
        fun onServiceUnregistered(serviceInfo: NsdServiceInfo)
    }
    interface DiscoveryListener {
        fun onStartDiscoveryFailed(serviceType: String, errorCode: Int)
        fun onStopDiscoveryFailed(serviceType: String, errorCode: Int)
        fun onDiscoveryStarted(regType: String)
        fun onDiscoveryStopped(serviceType: String)
        fun onServiceFound(serviceInfo: NsdServiceInfo)
        fun onServiceLost(serviceInfo: NsdServiceInfo)
    }
    interface ResolveListener {
        fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int)
        fun onServiceResolved(serviceInfo: NsdServiceInfo)
    }
    @Suppress("UNUSED_PARAMETER") fun registerService(serviceInfo: NsdServiceInfo, protocolType: Int, listener: RegistrationListener) {}
    @Suppress("UNUSED_PARAMETER") fun unregisterService(listener: RegistrationListener) {}
    @Suppress("UNUSED_PARAMETER") fun discoverServices(serviceType: String, protocolType: Int, listener: DiscoveryListener) {}
    @Suppress("UNUSED_PARAMETER") fun stopServiceDiscovery(listener: DiscoveryListener) {}
    @Suppress("UNUSED_PARAMETER") fun resolveService(serviceInfo: NsdServiceInfo, listener: ResolveListener) {}
}
'@
        'StubAndroidWifi.kt' = @'
package android.net.wifi
class WifiManager {
    inner class MulticastLock {
        var isHeld: Boolean = false
            private set
        @Suppress("UNUSED_PARAMETER") fun setReferenceCounted(refCounted: Boolean) {}
        fun acquire() { isHeld = true }
        fun release() { isHeld = false }
    }
    @Suppress("UNUSED_PARAMETER") fun createMulticastLock(tag: String): MulticastLock = MulticastLock()
}
'@
        'StubAndroidKeystore.kt' = @'
package android.security.keystore
import java.security.spec.AlgorithmParameterSpec
object KeyProperties {
    const val KEY_ALGORITHM_AES = "AES"
    const val PURPOSE_ENCRYPT = 1
    const val PURPOSE_DECRYPT = 2
    const val BLOCK_MODE_GCM = "GCM"
    const val ENCRYPTION_PADDING_NONE = "NoPadding"
}
class KeyGenParameterSpec private constructor() : AlgorithmParameterSpec {
    @Suppress("UNUSED_PARAMETER")
    class Builder(alias: String, purposes: Int) {
        fun setKeySize(keySize: Int): Builder = this
        fun setBlockModes(vararg blockModes: String): Builder = this
        fun setEncryptionPaddings(vararg paddings: String): Builder = this
        fun setRandomizedEncryptionRequired(required: Boolean): Builder = this
        fun build(): KeyGenParameterSpec = KeyGenParameterSpec()
    }
}
'@
        'StubAndroidUtil.kt' = @'
package android.util
object Log {
    @Suppress("UNUSED_PARAMETER") fun d(tag: String, msg: String): Int = 0
    @Suppress("UNUSED_PARAMETER") fun i(tag: String, msg: String): Int = 0
    @Suppress("UNUSED_PARAMETER") fun w(tag: String, msg: String): Int = 0
    @Suppress("UNUSED_PARAMETER") fun e(tag: String, msg: String): Int = 0
}
'@
        'StubFlutterPlugin.kt' = @'
package io.flutter.plugin.common

class MethodCall(val method: String, val arguments: Any? = null) {
    @Suppress("UNCHECKED_CAST")
    fun <T> argument(key: String): T? {
        val map = arguments as? Map<*, *> ?: return null
        return map[key] as? T
    }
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

    $testKt = Join-Path $temp 'V11CoreNativeTest.kt'
    $testSource = @'
import android.content.Context
import com.withyou.couple_photo_prototype.BackupPassphraseThrottleStore
import com.withyou.couple_photo_prototype.CoupleCryptoEngine
import com.withyou.couple_photo_prototype.CoupleSyncChannelController
import com.withyou.couple_photo_prototype.CoupleSyncChannelSpec
import com.withyou.couple_photo_prototype.HapticCueCatalog
import com.withyou.couple_photo_prototype.HapticCueCatalog.PrimitiveKind
import com.withyou.couple_photo_prototype.LibraryRelationalDb
import com.withyou.couple_photo_prototype.LibraryRelationalSpec
import com.withyou.couple_photo_prototype.QrScannerSpec
import com.withyou.couple_photo_prototype.SyncSecurityGuard
import com.withyou.couple_photo_prototype.ThumbPyramidCache
import com.withyou.couple_photo_prototype.ThumbPyramidSpec
import com.withyou.couple_photo_prototype.WaxEnvelopeCrypto
import com.withyou.couple_photo_prototype.WaxPassphraseThrottleStore
import com.withyou.couple_photo_prototype.Wye1CryptoStream
import com.withyou.couple_photo_prototype.X25519Pure
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.charset.StandardCharsets
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.AEADBadTagException

object V11CoreNativeTest {
    @JvmStatic
    fun main(args: Array<String>) {
        val repoRoot = File(args[0])
        val sandboxDir = File(args[1])
        var passed = 0

        fun assertTrue(name: String, condition: Boolean, detail: String = "") {
            if (!condition) throw AssertionError("FAILED [$name]: $detail")
            passed++
            println("[PASS] #$passed $name")
        }

        fun assertThrows(name: String, block: () -> Unit) {
            var threw = false
            try {
                block()
            } catch (_: Throwable) {
                threw = true
            }
            assertTrue(name, threw, "Expected exception but succeeded")
        }

        // =====================================================================
        // 1. CoupleCryptoEngine: RFC 7748 X25519 + RFC 5869 HKDF + AES-256-GCM + 安全纹章
        // =====================================================================
        run {
            // RFC 7748 Section 5.2 Test Vector 1
            val v1Scalar = CoupleCryptoEngine.fromHex("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4")
            val v1U = CoupleCryptoEngine.fromHex("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c")
            val v1Out = CoupleCryptoEngine.toHex(X25519Pure.scalarmult(v1Scalar, v1U))
            assertTrue(
                "X25519Pure matches RFC 7748 Section 5.2 test vector 1",
                v1Out == "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552",
                "actual=$v1Out",
            )

            // RFC 7748 Section 6.1 Alice/Bob official Diffie-Hellman test vector
            val alicePriv = CoupleCryptoEngine.fromHex("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
            val alicePub = CoupleCryptoEngine.toHex(X25519Pure.publicFromPrivate(alicePriv))
            val bobPriv = CoupleCryptoEngine.fromHex("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
            val bobPub = CoupleCryptoEngine.toHex(X25519Pure.publicFromPrivate(bobPriv))
            val sharedAB = CoupleCryptoEngine.toHex(X25519Pure.sharedSecret(alicePriv, CoupleCryptoEngine.fromHex(bobPub)))
            val sharedBA = CoupleCryptoEngine.toHex(X25519Pure.sharedSecret(bobPriv, CoupleCryptoEngine.fromHex(alicePub)))
            assertTrue(
                "X25519Pure matches RFC 7748 Section 6.1 Alice/Bob official public keys and shared secret",
                alicePub == "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a" &&
                    bobPub == "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f" &&
                    sharedAB == "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742" &&
                    sharedAB == sharedBA,
                "alicePub=$alicePub, bobPub=$bobPub, sharedAB=$sharedAB",
            )

            // 随机密钥对对称性 + 低阶点全零公钥硬拒
            val kpA = X25519Pure.generateKeyPair()
            val kpB = X25519Pure.generateKeyPair()
            val symA = X25519Pure.sharedSecret(kpA.privateKey, kpB.publicKey)
            val symB = X25519Pure.sharedSecret(kpB.privateKey, kpA.publicKey)
            assertTrue(
                "Random X25519 key pairs derive identical non-zero shared secret",
                symA.contentEquals(symB) && symA.any { it != 0.toByte() },
            )
            assertThrows("X25519Pure rejects all-zero low-order peer public key") {
                X25519Pure.sharedSecret(kpA.privateKey, ByteArray(32))
            }

            // RFC 5869 HKDF-SHA256 Test Case 1
            val ikm = CoupleCryptoEngine.fromHex("0b".repeat(22))
            val salt = CoupleCryptoEngine.fromHex("000102030405060708090a0b0c")
            val info = CoupleCryptoEngine.fromHex("f0f1f2f3f4f5f6f7f8f9")
            val prkHex = CoupleCryptoEngine.toHex(CoupleCryptoEngine.hkdfExtract(salt, ikm))
            val okmHex = CoupleCryptoEngine.toHex(CoupleCryptoEngine.hkdfDeriveKey(ikm, salt, info, 42))
            assertTrue(
                "HKDF-SHA256 matches RFC 5869 Test Case 1 PRK and 42-byte OKM",
                prkHex == "077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5" &&
                    okmHex == "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865",
                "prk=$prkHex, okm=$okmHex",
            )

            // AES-256-GCM 零知识信封加密/解密/防篡改/错AAD拦截
            val key32 = CoupleCryptoEngine.derivePurposeSubkey(symA, "oplog", keyEpoch = 1)
            val plain = "双人实时共管密文载荷-WithYou-V11".toByteArray(StandardCharsets.UTF_8)
            val aad = "space_01|epoch_1".toByteArray(StandardCharsets.UTF_8)
            val blob = CoupleCryptoEngine.encryptEnvelope(key32, plain, aad)
            val decrypted = CoupleCryptoEngine.decryptEnvelope(key32, blob, aad)
            val tampered = blob.copyOf().also { it[it.size - 1] = (it[it.size - 1].toInt() xor 0x01).toByte() }
            var tamperedRejected = false
            try {
                CoupleCryptoEngine.decryptEnvelope(key32, tampered, aad)
            } catch (_: AEADBadTagException) {
                tamperedRejected = true
            }
            var badAadRejected = false
            try {
                CoupleCryptoEngine.decryptEnvelope(key32, blob, "wrong-aad".toByteArray(StandardCharsets.UTF_8))
            } catch (_: AEADBadTagException) {
                badAadRejected = true
            }
            assertTrue(
                "AES-256-GCM envelope round-trips with version=1 header and rejects 1-bit tamper or wrong AAD",
                blob[0] == CoupleCryptoEngine.ENVELOPE_VERSION_1 &&
                    decrypted.contentEquals(plain) &&
                    tamperedRejected &&
                    badAadRejected,
            )

            // 媒体流式分块加密：防跨分块调序与跨文件替换
            val shaA = "a".repeat(64)
            val shaB = "b".repeat(64)
            val chunk0 = CoupleCryptoEngine.encryptChunk(key32, shaA, 0, plain)
            val chunk0Plain = CoupleCryptoEngine.decryptChunk(key32, shaA, 0, chunk0)
            assertTrue("Streaming media chunk decrypts cleanly for matching sha256 + chunkIndex", chunk0Plain.contentEquals(plain))
            assertThrows("Streaming media chunk rejects swapped chunkIndex") {
                CoupleCryptoEngine.decryptChunk(key32, shaA, 1, chunk0)
            }
            assertThrows("Streaming media chunk rejects swapped blobSha256") {
                CoupleCryptoEngine.decryptChunk(key32, shaB, 0, chunk0)
            }

            // 4 枚默契安全纹章确定性派生
            val fp1 = CoupleCryptoEngine.deriveSafetyEmblems(key32)
            val fp2 = CoupleCryptoEngine.deriveSafetyEmblems(key32)
            val otherKey = key32.copyOf().also { it[0] = (it[0].toInt() xor 0xFF).toByte() }
            val fp3 = CoupleCryptoEngine.deriveSafetyEmblems(otherKey)
            assertTrue(
                "deriveSafetyEmblems yields deterministic 4 distinct emblems and XXXX-XXXX check code",
                fp1 == fp2 &&
                    fp1.emblemIds.size == 4 &&
                    fp1.emblemIds.toSet().size == 4 &&
                    fp1.formattedCheckCode.length == 9 &&
                    fp1.formattedCheckCode[4] == '-' &&
                    fp1 != fp3,
            )
        }

        // =====================================================================
        // 2. SyncSecurityGuard 红队 PoC 回归（覆盖 #13 全部绕过向量）
        // =====================================================================
        run {
            assertTrue(
                "SyncSecurityGuard accepts safe relative paths and rejects vault/traversal/system paths",
                !SyncSecurityGuard.isVaultOrUnsafePath("user_photos/op1.0.photo") &&
                    !SyncSecurityGuard.isVaultOrUnsafePath("user_voice/vn_12345678.m4a") &&
                    SyncSecurityGuard.isVaultOrUnsafePath("vault_media/primary/a.wyvm") &&
                    SyncSecurityGuard.isVaultOrUnsafePath("vault/secret.jpg") &&
                    SyncSecurityGuard.isVaultOrUnsafePath("../escape.photo") &&
                    SyncSecurityGuard.isVaultOrUnsafePath("user_photos/%2e%2e/secret.jpg") &&
                    SyncSecurityGuard.isVaultOrUnsafePath("/data/user/0/com.withyou.couple_photo_prototype/files/a.jpg") &&
                    SyncSecurityGuard.isVaultOrUnsafePath("C:\\Users\\leak.jpg"),
            )

            // #13-2 红队实锤 PoC：JSON unicode \u0076ault、\/ 转义路径、vault/、decoy 必须全部拦截
            val redTeamPayloads = listOf(
                """{"syncScope":"\u0076ault"}""",
                """{"syncScope":"\\u0076ault"}""",
                """{"relativePath":"vault/secret.jpg"}""",
                """{"relativePath":"vault\/secret.jpg"}""",
                """{"path":"/data\/user\/0\/com.withyou.couple_photo_prototype\/files\/a.jpg"}""",
                """{"sync_scope":"decoy"}""",
                """{"isVault": true}""",
                """{"file":"test.wyvm"}""",
                """{"path":"..\/secret"}""",
                """{"bad":"\u0000null"}""",
            )
            val allBlocked = redTeamPayloads.all { json ->
                try {
                    SyncSecurityGuard.assertSyncPayloadSafe(entityType = "photo", entityId = "p1", payloadJson = json)
                    false
                } catch (_: SecurityException) {
                    true
                }
            }
            assertTrue(
                "SyncSecurityGuard blocks all 10 red-team JSON escape/unicode/vault/decoy PoC payloads",
                allBlocked,
            )
        }

        // =====================================================================
        // 3. LibraryRelationalSpec & LibraryRelationalDb 安全与迁移校验（覆盖 #13-1）
        // =====================================================================
        run {
            val tables = LibraryRelationalSpec.allCreateTableSqls()
            val indexes = LibraryRelationalSpec.allCreateIndexSqls()
            assertTrue(
                "LibraryRelationalSpec defines all 18 normalized WAL tables and 16 covering indexes",
                LibraryRelationalSpec.ALL_TABLE_NAMES.size == 18 &&
                    tables.size == 18 &&
                    indexes.size == 16 &&
                    LibraryRelationalSpec.ALL_TABLE_NAMES.all { name -> tables.any { it.contains("CREATE TABLE IF NOT EXISTS $name") } },
            )

            assertTrue(
                "Table & column whitelists allow valid entities and block SQL injection / vault tables",
                LibraryRelationalSpec.isAllowedEntityTable("photos") &&
                    LibraryRelationalSpec.isAllowedColumn("photos", "sha256") &&
                    !LibraryRelationalSpec.isAllowedEntityTable("vault_state") &&
                    !LibraryRelationalSpec.isAllowedEntityTable("photos; DROP TABLE albums") &&
                    !LibraryRelationalSpec.isAllowedColumn("photos", "evil_col"),
            )

            // 流量审计纯函数汇总
            val emptyAudit = LibraryRelationalSpec.summarizeTrafficAudit(emptyList())
            val sampleAudit = LibraryRelationalSpec.summarizeTrafficAudit(
                listOf(
                    LibraryRelationalSpec.TrafficAuditEntry("lan", 1000L, 500L, 100L),
                    LibraryRelationalSpec.TrafficAuditEntry("LAN", 200L, 300L, 200L),
                    LibraryRelationalSpec.TrafficAuditEntry("webdav", 400L, -50L, 250L),
                    LibraryRelationalSpec.TrafficAuditEntry("cloud", 999L, 999L, 50L), // 早于 sinceMs=100 应过滤
                ),
                sinceMs = 100L,
            )
            assertTrue(
                "summarizeTrafficAudit reports 0 bytes when solo and aggregates per-transport buckets with window filter",
                emptyAudit.totalBytes == 0L &&
                    sampleAudit.totalBytesSent == 1600L &&
                    sampleAudit.totalBytesReceived == 800L &&
                    sampleAudit.totalBytes == 2400L &&
                    sampleAudit.byTransport["lan"]?.totalBytes == 2000L &&
                    sampleAudit.byTransport["webdav"]?.bytesReceived == 0L &&
                    !sampleAudit.byTransport.containsKey("cloud"),
                "sampleAudit=$sampleAudit",
            )

            // 老库 JSON 无损迁移解析 + 暗室自动剔除 + 损坏 JSON 容错
            val legacyJson = """
            {
              "schemaVersion": 3,
              "albums": [
                {
                  "albumId": "alb_summer",
                  "updatedAtMs": 1700000100,
                  "photos": [
                    {"id": "p1", "sha256": "${"a".repeat(64)}", "takenAtMs": 1700000001, "assetPath": "user_photos/op1.photo"},
                    {"id": "p_vault", "sha256": "${"b".repeat(64)}", "assetPath": "vault_media/primary/x.wyvm"}
                  ]
                },
                {
                  "albumId": "private_vault_album",
                  "syncScope": "vault",
                  "photos": []
                }
              ]
            }
            """.trimIndent()
            val parsedLegacy = LibraryRelationalSpec.parseLegacyLibraryJson(legacyJson)
            val corruptLegacy = LibraryRelationalSpec.parseLegacyLibraryJson("{broken json")
            assertTrue(
                "parseLegacyLibraryJson migrates valid albums/photos, strips vault entries & tolerates corrupt JSON",
                parsedLegacy.ok &&
                    parsedLegacy.albumCount == 1 &&
                    parsedLegacy.photoCount == 1 &&
                    parsedLegacy.skippedCount == 2 &&
                    !corruptLegacy.ok &&
                    corruptLegacy.errorCode == "corrupt_json",
                "parsed=$parsedLegacy, corrupt=$corruptLegacy",
            )

            // #13-1 回归：LibraryRelationalDb 运行时硬拦截暗室 OpLog、非法 blobSha256 与暗室 EntityRow
            val dbCtx = Context(sandboxDir)
            val db = LibraryRelationalDb(dbCtx)
            val beforeInserts = db.writableDatabase.insertCalls
            val vaultRowOk = db.upsertEntityRow(
                "albums",
                mapOf("album_id" to "a1", "sync_scope" to "vault", "payload_json" to "{}"),
            )
            val unicodeVaultOpSeq = db.appendSyncOp(
                LibraryRelationalSpec.SyncOpRecord(
                    opId = "op_1",
                    spaceId = "space_1",
                    actorMemberId = "m1",
                    actorDeviceId = "d1",
                    hlc = "1000:0:d1",
                    entityType = "photo",
                    entityId = "p1",
                    opKind = "upsert",
                    payloadJson = """{"syncScope":"\u0076ault"}""",
                    createdAtMs = 1000L,
                ),
            )
            val badShaBlobOk = db.upsertBlobManifest(
                LibraryRelationalSpec.MediaBlobManifestRecord(
                    blobSha256 = "not-64-hex",
                    blobKind = "photo",
                    byteLength = 100L,
                    localPath = "user_photos/a.photo",
                ),
            )
            val vaultBlobOk = db.upsertBlobManifest(
                LibraryRelationalSpec.MediaBlobManifestRecord(
                    blobSha256 = "c".repeat(64),
                    blobKind = "photo",
                    byteLength = 100L,
                    localPath = "/data/user/0/app/files/vault_media/primary/x.wyvm",
                ),
            )
            val validBlobOk = db.upsertBlobManifest(
                LibraryRelationalSpec.MediaBlobManifestRecord(
                    blobSha256 = "c".repeat(64),
                    blobKind = "photo",
                    byteLength = 1024L,
                    localPath = "user_photos/ok.photo",
                    thumbPath = "thumb_pyramid_v11/${"c".repeat(64)}_256.webp",
                ),
            )
            assertTrue(
                "LibraryRelationalDb enforces SyncSecurityGuard & 64-hex sha256 on upsertEntityRow, appendSyncOp & upsertBlobManifest",
                !vaultRowOk &&
                    unicodeVaultOpSeq == -1L &&
                    !badShaBlobOk &&
                    !vaultBlobOk &&
                    validBlobOk &&
                    db.writableDatabase.insertCalls == beforeInserts + 1,
                "inserts=${db.writableDatabase.insertCalls - beforeInserts}",
            )
            db.close()
        }

        // =====================================================================
        // 4. ThumbPyramidSpec & ThumbPyramidCache 校验（覆盖 #13-3）
        // =====================================================================
        run {
            val validSha = "0123456789abcdef".repeat(4)
            val microName = ThumbPyramidSpec.thumbFileName(validSha.uppercase(), ThumbPyramidSpec.ThumbTier.MICRO)
            val previewName = ThumbPyramidSpec.thumbFileName(validSha, ThumbPyramidSpec.ThumbTier.PREVIEW)
            assertTrue(
                "ThumbPyramidSpec builds deterministic 256/720 WebP filenames and rejects traversal sha256",
                microName == "${validSha}_256.webp" &&
                    previewName == "${validSha}_720.webp" &&
                    ThumbPyramidSpec.extractSha256FromFileName(microName) == validSha &&
                    ThumbPyramidSpec.extractSha256FromFileName("../${validSha}_256.webp") == null &&
                    ThumbPyramidSpec.normalizeSha256OrNull("short") == null,
            )

            // LRU 淘汰至 <= 85% 水位
            val lruEntries = listOf(
                ThumbPyramidSpec.CacheEntry("a".repeat(64) + "_256.webp", 40L, 100L),
                ThumbPyramidSpec.CacheEntry("b".repeat(64) + "_256.webp", 40L, 200L),
                ThumbPyramidSpec.CacheEntry("c".repeat(64) + "_256.webp", 40L, 300L),
            )
            val evictUnderBudget = ThumbPyramidSpec.planLruEviction(lruEntries, maxBytes = 200L)
            val evictOverBudget = ThumbPyramidSpec.planLruEviction(lruEntries, maxBytes = 100L) // target=85 -> 需删最旧1条剩80
            assertTrue(
                "planLruEviction skips within budget and evicts oldest entries down to <= 85% watermark",
                evictUnderBudget.isEmpty() &&
                    evictOverBudget == listOf("a".repeat(64) + "_256.webp"),
                "evictOverBudget=$evictOverBudget",
            )

            // 孤儿识别与缩放计算
            val orphans = ThumbPyramidSpec.findOrphanFiles(
                existingFiles = setOf(microName, "d".repeat(64) + "_720.webp", "readme.txt", "../bad_256.webp"),
                referencedSha256s = setOf(validSha),
            )
            assertTrue(
                "findOrphanFiles targets only unreferenced valid thumb files and computeScaledDimensions preserves aspect without upscaling",
                orphans == listOf("d".repeat(64) + "_720.webp") &&
                    ThumbPyramidSpec.computeInSampleSize(4000, 3000, 256) == 8 &&
                    ThumbPyramidSpec.computeScaledDimensions(2000, 1000, 256) == (256 to 128) &&
                    ThumbPyramidSpec.computeScaledDimensions(120, 80, 256) == (120 to 80),
            )

            // #13-3 回归：防 /vault/、Windows 反斜杠与软链 canonicalPath 绕过
            assertTrue(
                "ThumbPyramidSpec.isForbiddenVaultSourcePath blocks /vault/, vault_media, .wyvm, decoy & backslash paths",
                ThumbPyramidSpec.isForbiddenVaultSourcePath("/data/files/vault/a.jpg") &&
                    ThumbPyramidSpec.isForbiddenVaultSourcePath("C:\\app\\vault\\a.jpg") &&
                    ThumbPyramidSpec.isForbiddenVaultSourcePath("/data/files/vault_media/primary/a.wyvm") &&
                    ThumbPyramidSpec.isForbiddenVaultSourcePath("/data/files/decoy/a.jpg") &&
                    !ThumbPyramidSpec.isForbiddenVaultSourcePath("/data/files/user_photos/op1.photo"),
            )
            val thumbDir = File(sandboxDir, "thumbs_test").apply { mkdirs() }
            val vaultDir = File(sandboxDir, "vault").apply { mkdirs() }
            val vaultImg = File(vaultDir, "secret.jpg").apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
            val thumbCache = ThumbPyramidCache(thumbDir)
            assertTrue(
                "ThumbPyramidCache.getOrBuildThumb refuses source file under /vault/ directory",
                thumbCache.getOrBuildThumb(vaultImg, validSha, ThumbPyramidSpec.ThumbTier.MICRO) == null,
            )
        }

        // =====================================================================
        // 5. V11 叠牌触感重塑：polaroid_drop 双脉冲 + 逐原语防哑火降级
        // =====================================================================
        run {
            val polaroid = HapticCueCatalog.specFor("polaroid_drop")!!
            assertTrue(
                "V11 polaroid_drop uses crisp dual-pulse TICK(0.60@0ms) + CLICK(0.92@14ms) with strong fallback waveform",
                polaroid.primitives.size == 2 &&
                    polaroid.primitives[0].kind == PrimitiveKind.TICK &&
                    polaroid.primitives[0].delayMs == 0 &&
                    polaroid.primitives[1].kind == PrimitiveKind.CLICK &&
                    polaroid.primitives[1].delayMs == 14 &&
                    polaroid.fallback.timings.size == 4 &&
                    polaroid.fallback.amplitudes[3] >= 200,
                "polaroid=$polaroid",
            )

            // 模拟中端机型仅支持 CLICK + TICK（缺 THUD / QUICK_FALL / LOW_TICK）
            val wax = HapticCueCatalog.specFor("wax_crack")!!
            val resolvedWax = HapticCueCatalog.resolveSupportedPrimitives(wax.primitives) { kind ->
                kind == PrimitiveKind.CLICK || kind == PrimitiveKind.TICK
            }
            val resolvedClickOnly = HapticCueCatalog.resolveSupportedPrimitives(
                HapticCueCatalog.specFor("paper_flip")!!.primitives,
            ) { kind -> kind == PrimitiveKind.CLICK }
            val resolvedNone = HapticCueCatalog.resolveSupportedPrimitives(wax.primitives) { false }
            assertTrue(
                "resolveSupportedPrimitives degrades per-primitive cleanly without silencing multi-step cues",
                resolvedWax.size == 4 &&
                    resolvedWax[0].kind == PrimitiveKind.TICK &&
                    resolvedWax[1].kind == PrimitiveKind.CLICK &&
                    resolvedWax[2].kind == PrimitiveKind.CLICK && // THUD -> CLICK
                    resolvedWax[3].kind == PrimitiveKind.CLICK && // QUICK_FALL -> CLICK
                    resolvedClickOnly.size == 2 &&
                    resolvedClickOnly.all { it.kind == PrimitiveKind.CLICK } &&
                    resolvedNone.isEmpty(),
                "resolvedWax=$resolvedWax, resolvedClickOnly=$resolvedClickOnly",
            )
        }

        // =====================================================================
        // 6. CoupleSyncChannelSpec + MainActivity 懒加载与 ProGuard 静态门禁
        // =====================================================================
        run {
            assertTrue(
                "CoupleSyncChannelSpec validates spaceId and blocks vault/traversal/out-of-sandbox thumb paths",
                CoupleSyncChannelSpec.isSafeSpaceId("space_couple_2026") &&
                    !CoupleSyncChannelSpec.isSafeSpaceId("private_vault") &&
                    !CoupleSyncChannelSpec.isSafeSpaceId("../escape") &&
                    CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(
                        "/app/files/user_photos/a.photo",
                        listOf("/app/files", "/app/cache"),
                    ) &&
                    !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(
                        "/app/files/vault/a.photo",
                        listOf("/app/files", "/app/cache"),
                    ) &&
                    !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(
                        "/etc/passwd",
                        listOf("/app/files", "/app/cache"),
                    ),
            )

            assertThrows("CoupleSyncChannelSpec.assertEntityColumnsSafeForSync blocks unicode vault JSON") {
                CoupleSyncChannelSpec.assertEntityColumnsSafeForSync(
                    "photos",
                    mapOf("photo_id" to "p1", "payload_json" to """{"syncScope":"\u0076ault"}"""),
                )
            }

            // #28-1 高危红队回归：保留原 aadB64 但篡改外层 senderMemberId/spaceId 必须被 AEAD AAD 重建拦截！
            run {
                val spaceId = "space_redteam_01"
                val key32 = CoupleCryptoEngine.randomBytes(32)
                val aadBytes = CoupleSyncChannelSpec.buildEnvelopeAadBytes(spaceId, 1, "member_alice", "dev_a")
                val opsJson = """[{"opId":"op1","entityType":"album","entityId":"a1"}]"""
                val blob = CoupleCryptoEngine.encryptEnvelope(key32, opsJson.toByteArray(StandardCharsets.UTF_8), aadBytes)
                val iv = blob.copyOfRange(1, CoupleCryptoEngine.ENVELOPE_HEADER_BYTES)
                val ctAndTag = blob.copyOfRange(CoupleCryptoEngine.ENVELOPE_HEADER_BYTES, blob.size)
                val ctOnly = ctAndTag.copyOfRange(0, ctAndTag.size - CoupleCryptoEngine.GCM_TAG_BYTES)
                val tag = ctAndTag.copyOfRange(ctAndTag.size - CoupleCryptoEngine.GCM_TAG_BYTES, ctAndTag.size)

                val validEnvelope = mapOf(
                    "spaceId" to spaceId,
                    "keyVersion" to 1,
                    "senderMemberId" to "member_alice",
                    "senderDeviceId" to "dev_a",
                    "nonceB64" to CoupleCryptoEngine.encodeBase64(iv),
                    "ciphertextB64" to CoupleCryptoEngine.encodeBase64(ctOnly),
                    "aadB64" to CoupleCryptoEngine.encodeBase64(aadBytes),
                    "authTagB64" to CoupleCryptoEngine.encodeBase64(tag),
                )
                val opened = CoupleSyncChannelSpec.verifyAndDecryptStructuredEnvelope(spaceId, validEnvelope, key32)
                assertTrue("Structured envelope verifies rebuilt AAD and decrypts cleanly", opened == opsJson)

                // 攻击场景 A：保留原 aadB64 + 密文/tag，仅篡改外层 senderMemberId
                val spoofedSenderWithOrigAad = validEnvelope + ("senderMemberId" to "member_mallory")
                assertThrows("Tampered senderMemberId with original aadB64 is rejected") {
                    CoupleSyncChannelSpec.verifyAndDecryptStructuredEnvelope(spaceId, spoofedSenderWithOrigAad, key32)
                }
                // 攻击场景 B：去掉 aadB64 + 篡改外层 senderDeviceId（重建 AAD 后 GCM 验签必须失败）
                val spoofedDeviceWithoutAad = validEnvelope + mapOf("aadB64" to "", "senderDeviceId" to "dev_evil")
                assertThrows("Tampered senderDeviceId with omitted aadB64 fails GCM authentication") {
                    CoupleSyncChannelSpec.verifyAndDecryptStructuredEnvelope(spaceId, spoofedDeviceWithoutAad, key32)
                }
                // 攻击场景 C：跨空间重放（外层 spaceId 与预期不符）
                val spoofedSpace = validEnvelope + ("spaceId" to "space_other")
                assertThrows("Mismatched envelope spaceId is rejected") {
                    CoupleSyncChannelSpec.verifyAndDecryptStructuredEnvelope(spaceId, spoofedSpace, key32)
                }
            }

            // #28-2 回归：主密钥不跨越 MethodChannel 返回明文，全量清空与冷启动清 WebDAV 同步删除 seed 文件
            run {
                val ctrlSandbox = File(sandboxDir, "ctrl_test").apply { mkdirs() }
                val ctrlCtx = Context(ctrlSandbox)
                val ctrl = CoupleSyncChannelController(ctrlCtx)

                fun callSync(method: String, args: Map<String, Any?>? = null): Pair<Any?, String?> {
                    val latch = CountDownLatch(1)
                    val outVal = AtomicReference<Any?>(null)
                    val outErr = AtomicReference<String?>(null)
                    ctrl.onMethodCall(
                        MethodCall(method, args),
                        object : MethodChannel.Result {
                            override fun success(result: Any?) { outVal.set(result); latch.countDown() }
                            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                                outErr.set("$errorCode:$errorMessage"); latch.countDown()
                            }
                            override fun notImplemented() { outErr.set("NOT_IMPLEMENTED"); latch.countDown() }
                        },
                    )
                    if (!latch.await(10, TimeUnit.SECONDS)) throw AssertionError("Timeout calling $method")
                    return outVal.get() to outErr.get()
                }

                val fakeWebDavSeed = File(ctrlCtx.filesDir, ".withyou_webdav_seed.bin").apply { writeBytes(ByteArray(32) { 7 }) }
                val (_, clearDavErr) = callSync("clearWebDavConfig")
                assertTrue(
                    "Cold clearWebDavConfig wipes .withyou_webdav_seed.bin even when WebDavSyncController is uninitialized",
                    clearDavErr == null && !fakeWebDavSeed.exists(),
                )

                val keyB64 = CoupleCryptoEngine.encodeBase64(CoupleCryptoEngine.randomBytes(32))
                val (storeRes, storeErr) = callSync(
                    "storeSpaceMasterKey",
                    mapOf("spaceId" to "sp_boundary", "spaceKeyB64" to keyB64),
                )
                val (loadRes, loadErr) = callSync(
                    "loadSpaceMasterKey",
                    mapOf("spaceId" to "sp_boundary"),
                )
                val loadMap = loadRes as? Map<*, *>
                assertTrue(
                    "loadSpaceMasterKey reports found/hasKey only and NEVER leaks plaintext masterKey across channel",
                    storeErr == null &&
                        (storeRes as? Map<*, *>)?.get("ok") == true &&
                        loadErr == null &&
                        loadMap?.get("found") == true &&
                        loadMap["hasKey"] == true &&
                        !loadMap.containsKey("masterKey") &&
                        !loadMap.containsKey("masterKeyBase64") &&
                        !loadMap.containsKey("spaceKeyB64"),
                    "loadMap=$loadMap",
                )

                val spaceSeedFile = File(ctrlCtx.filesDir, ".withyou_space_key_seed.bin")
                val (_, clearAllErr) = callSync("clearSpaceMasterKey", mapOf("spaceId" to "*"))
                val (loadAfterClear, _) = callSync("loadSpaceMasterKey", mapOf("spaceId" to "sp_boundary"))
                assertTrue(
                    "Wildcard clearSpaceMasterKey clears stored keys and deletes .withyou_space_key_seed.bin",
                    clearAllErr == null &&
                        !spaceSeedFile.exists() &&
                        (loadAfterClear as? Map<*, *>)?.get("found") == false,
                )

                // #61 回归：解绑墓碑通道（单人态零网络唤醒 + 零明文落盘 + 清主密钥不误删 + 暗室拦截 + 真实 410 结构化返回）
                val (capsRes, capsErr) = callSync("getCapabilities")
                val capsMap = capsRes as? Map<*, *>
                assertTrue(
                    "getCapabilities advertises lanUnbindTombstone=true without waking LAN",
                    capsErr == null && capsMap?.get("lanUnbindTombstone") == true,
                )

                val secretSpaceId = "space_secret_couple_2026"
                val expectedHash = CoupleCryptoEngine.sha256Hex(secretSpaceId.toByteArray(StandardCharsets.UTF_8)).take(32)
                val explicitHash64 = "0123456789abcdef".repeat(4)
                val (markRes, markErr) = callSync(
                    "markSpaceUnboundTombstone",
                    mapOf("spaceId" to secretSpaceId, "recordedAtMs" to 1770000123456L),
                )
                val (mark64Res, mark64Err) = callSync(
                    "markSpaceUnboundTombstone",
                    mapOf("spaceIdHash" to explicitHash64, "recordedAtMs" to 1770000123999L),
                )
                val markMap = markRes as? Map<*, *>
                val (checkBySpaceRes, checkBySpaceErr) = callSync(
                    "isSpaceUnboundTombstone",
                    mapOf("spaceId" to secretSpaceId),
                )
                val (checkByHashRes, checkByHashErr) = callSync(
                    "lanIsSpaceUnboundTombstone",
                    mapOf("spaceIdHash" to expectedHash),
                )
                val (check64Res, check64Err) = callSync(
                    "isSpaceUnboundTombstone",
                    mapOf("spaceIdHash" to explicitHash64),
                )
                val (checkOtherRes, checkOtherErr) = callSync(
                    "isSpaceUnboundTombstone",
                    mapOf("spaceId" to "space_never_unbound"),
                )
                val (lanStatusWhileSolo, lanStatusErr) = callSync("listDiscoveredPeers")
                val checkBySpaceMap = checkBySpaceRes as? Map<*, *>
                assertTrue(
                    "markSpaceUnboundTombstone / isSpaceUnboundTombstone support both spaceId & 64-hex spaceIdHash in solo mode with 0 LAN wakeups",
                    markErr == null &&
                        markMap?.get("ok") == true &&
                        markMap["spaceIdHash"] == expectedHash &&
                        markMap["lanSynced"] == false &&
                        mark64Err == null &&
                        (mark64Res as? Map<*, *>)?.get("spaceIdHash") == explicitHash64 &&
                        checkBySpaceErr == null &&
                        checkBySpaceMap?.get("isUnbound") == true &&
                        checkBySpaceMap["recordedAtMs"] == 1770000123456L &&
                        checkByHashErr == null &&
                        (checkByHashRes as? Map<*, *>)?.get("isUnbound") == true &&
                        check64Err == null &&
                        (check64Res as? Map<*, *>)?.get("isUnbound") == true &&
                        checkOtherErr == null &&
                        (checkOtherRes as? Map<*, *>)?.get("isUnbound") == false &&
                        lanStatusErr == null &&
                        (lanStatusWhileSolo as? Map<*, *>)?.get("running") == false,
                    "mark=$markMap, mark64=$mark64Res, bySpace=$checkBySpaceRes, lanStatus=$lanStatusWhileSolo",
                )

                // 验证 SharedPreferences 仅存哈希不含明文 spaceId，且 clearSpaceMasterKey("*") 绝不误删墓碑
                val tombstoneStore = ctrlCtx.getSharedPreferences("withyou_unbound_tombstones_v1", 0).getAll()
                val tombstoneDump = tombstoneStore.entries.joinToString("|") { "${it.key}=${it.value}" }
                val (_, clearKeysAgainErr) = callSync("clearSpaceMasterKey", mapOf("spaceId" to "*"))
                val (checkAfterClearKeys, _) = callSync("isSpaceUnboundTombstone", mapOf("spaceIdHash" to expectedHash))
                assertTrue(
                    "Tombstone prefs persist hash-only without plaintext spaceId and survive wildcard clearSpaceMasterKey",
                    clearKeysAgainErr == null &&
                        tombstoneDump.contains(expectedHash) &&
                        !tombstoneDump.contains(secretSpaceId) &&
                        (checkAfterClearKeys as? Map<*, *>)?.get("isUnbound") == true,
                    "tombstoneDump=$tombstoneDump",
                )

                val (_, vaultHashErr) = callSync("markSpaceUnboundTombstone", mapOf("spaceIdHash" to "vault_hash_01"))
                val (_, traversalHashErr) = callSync("markSpaceUnboundTombstone", mapOf("spaceIdHash" to "../evil"))
                val (_, vaultSpaceErr) = callSync("isSpaceUnboundTombstone", mapOf("spaceId" to "my_vault_space"))
                val (_, missingArgErr) = callSync("markSpaceUnboundTombstone", emptyMap())
                assertTrue(
                    "Tombstone channel methods reject vault keywords, path traversal & missing arguments",
                    vaultHashErr?.startsWith("SECURITY_BLOCKED:") == true &&
                        traversalHashErr?.startsWith("SECURITY_BLOCKED:") == true &&
                        vaultSpaceErr?.startsWith("SECURITY_BLOCKED:") == true &&
                        missingArgErr?.startsWith("INVALID_ARGUMENT:") == true,
                    "vaultHash=$vaultHashErr, traversal=$traversalHashErr, vaultSpace=$vaultSpaceErr, missing=$missingArgErr",
                )

                // 若当前主机存在可用局域网私网 IP，验证 connectLanPeer 捕获 410：
                // 1) 无共享主密钥时拒绝未验签 410（防 LAN MITM 伪造 410 强踢解绑）返回 UNVERIFIED_SPACE_UNBOUND；
                // 2) 双方持有同一空间主密钥时，服务端签发 HMAC 证明，客户端验签通过返回 spaceUnbound=true/410 并广播 lan_space_unbound 事件
                val verifiedSpaceId = "space_verified_unbind_410"
                val verifiedSpaceHash = CoupleCryptoEngine.sha256Hex(verifiedSpaceId.toByteArray(StandardCharsets.UTF_8)).take(32)
                val sharedMasterKeyB64 = java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(ByteArray(32) { (it + 7).toByte() })
                callSync("storeSpaceMasterKey", mapOf("spaceId" to verifiedSpaceId, "spaceKeyB64" to sharedMasterKeyB64))
                callSync("markSpaceUnboundTombstone", mapOf("spaceId" to verifiedSpaceId, "recordedAtMs" to 1770000123555L))
                val (startSrvRes, startSrvErr) = callSync(
                    "startLanDiscoveryAndServer",
                    mapOf(
                        "localPeerId" to "peer_tomb_srv",
                        "preferredPort" to 0,
                        "advertiseNsd" to false,
                        "startDiscovery" to false,
                        "spaceId" to "space_new_active",
                    ),
                )
                val srvMap = startSrvRes as? Map<*, *>
                val srvHost = srvMap?.get("host") as? String
                val srvPort = (srvMap?.get("port") as? Number)?.toInt() ?: 0
                assertTrue(
                    "Host LAN server starts cleanly with RFC1918 IP for connectLanPeer 410 regression (no silent skip)",
                    startSrvErr == null && !srvHost.isNullOrBlank() && srvPort in 1024..65535,
                    "startSrvErr=$startSrvErr, srvHost=$srvHost, srvPort=$srvPort",
                )
                run {
                    val safeSrvHost = srvHost!!
                    val clientSandbox = File(sandboxDir, "ctrl_client_410").apply { mkdirs() }
                    val clientCtrl = CoupleSyncChannelController(Context(clientSandbox))
                    val events = java.util.Collections.synchronizedList(ArrayList<Map<*, *>>())
                    clientCtrl.setEventSink(
                        object : io.flutter.plugin.common.EventChannel.EventSink {
                            override fun success(event: Any?) {
                                (event as? Map<*, *>)?.let { events.add(it) }
                            }
                            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {}
                            override fun endOfStream() {}
                        },
                    )
                    // 客户端预存同一空间主密钥以便对合法伴侣签发的 410 证明验签
                    val storeLatch = CountDownLatch(1)
                    clientCtrl.onMethodCall(
                        MethodCall("storeSpaceMasterKey", mapOf("spaceId" to verifiedSpaceId, "spaceKeyB64" to sharedMasterKeyB64)),
                        object : MethodChannel.Result {
                            override fun success(result: Any?) { storeLatch.countDown() }
                            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) { storeLatch.countDown() }
                            override fun notImplemented() { storeLatch.countDown() }
                        },
                    )
                    storeLatch.await(5, TimeUnit.SECONDS)

                    val latch = CountDownLatch(1)
                    val connectOut = AtomicReference<Any?>(null)
                    val connectErr = AtomicReference<String?>(null)
                    clientCtrl.onMethodCall(
                        MethodCall(
                            "connectLanPeer",
                            mapOf(
                                "host" to safeSrvHost,
                                "port" to srvPort,
                                "localPeerId" to "peer_tomb_cli",
                                "spaceId" to verifiedSpaceId,
                            ),
                        ),
                        object : MethodChannel.Result {
                            override fun success(result: Any?) { connectOut.set(result); latch.countDown() }
                            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                                connectErr.set("$errorCode:$errorMessage"); latch.countDown()
                            }
                            override fun notImplemented() { connectErr.set("NOT_IMPLEMENTED"); latch.countDown() }
                        },
                    )
                    if (!latch.await(10, TimeUnit.SECONDS)) throw AssertionError("Timeout calling connectLanPeer")
                    val connMap = connectOut.get() as? Map<*, *>
                    val latch64 = CountDownLatch(1)
                    val connect64Out = AtomicReference<Any?>(null)
                    val connect64Err = AtomicReference<String?>(null)
                    clientCtrl.onMethodCall(
                        MethodCall(
                            "connectLanPeer",
                            mapOf(
                                "host" to safeSrvHost,
                                "port" to srvPort,
                                "localPeerId" to "peer_tomb_cli64",
                                "spaceIdHash" to explicitHash64,
                            ),
                        ),
                        object : MethodChannel.Result {
                            override fun success(result: Any?) { connect64Out.set(result); latch64.countDown() }
                            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                                connect64Err.set("$errorCode:$errorMessage"); latch64.countDown()
                            }
                            override fun notImplemented() { connect64Err.set("NOT_IMPLEMENTED"); latch64.countDown() }
                        },
                    )
                    if (!latch64.await(10, TimeUnit.SECONDS)) throw AssertionError("Timeout calling connectLanPeer(64-hex)")
                    val conn64Map = connect64Out.get() as? Map<*, *>
                    val unboundEvent = events.firstOrNull { it["type"] == "lan_space_unbound" }
                    clientCtrl.dispose()
                    assertTrue(
                        "connectLanPeer verifies signed 410 spaceUnbound=true & rejects unsigned 64-hex 410 with UNVERIFIED_SPACE_UNBOUND",
                        connectErr.get() == null &&
                            connMap?.get("ok") == false &&
                            connMap["spaceUnbound"] == true &&
                            connMap["statusCode"] == 410 &&
                            connMap["errorCode"] == "SPACE_UNBOUND" &&
                            connMap["spaceIdHash"] == verifiedSpaceHash &&
                            connect64Err.get() == null &&
                            conn64Map?.get("ok") == false &&
                            conn64Map["spaceUnbound"] == false &&
                            conn64Map["statusCode"] == 410 &&
                            conn64Map["errorCode"] == "UNVERIFIED_SPACE_UNBOUND" &&
                            conn64Map["spaceIdHash"] == explicitHash64 &&
                            unboundEvent != null &&
                            unboundEvent["spaceUnbound"] == true &&
                            unboundEvent["statusCode"] == 410 &&
                            unboundEvent["errorCode"] == "SPACE_UNBOUND" &&
                            unboundEvent["spaceIdHash"] == verifiedSpaceHash,
                        "err=${connectErr.get()}, connMap=$connMap, conn64Map=$conn64Map, events=$events",
                    )
                }
                callSync("stopLanService")
                ctrl.dispose()
            }

            val mainActivitySrc = File(
                repoRoot,
                "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MainActivity.kt",
            ).readText(StandardCharsets.UTF_8)
            val proguardSrc = File(repoRoot, "android/app/proguard-rules.pro").readText(StandardCharsets.UTF_8)
            assertTrue(
                "MainActivity uses lazy CoupleSyncChannelController & QrScannerController with guarded dispose and ProGuard keeps all V11/V11.1 native classes",
                mainActivitySrc.contains("private val coupleSync by lazy") &&
                    mainActivitySrc.contains("if (coupleSyncInitialized)") &&
                    mainActivitySrc.contains("CoupleSyncChannelController.METHOD_CHANNEL") &&
                    mainActivitySrc.contains("CoupleSyncChannelController.EVENT_CHANNEL") &&
                    mainActivitySrc.contains("private val qrScanner by lazy") &&
                    mainActivitySrc.contains("if (qrScannerInitialized)") &&
                    mainActivitySrc.contains("QrScannerController.METHOD_CHANNEL") &&
                    mainActivitySrc.contains("QrScannerController.EVENT_CHANNEL") &&
                    proguardSrc.contains("CoupleCryptoEngine") &&
                    proguardSrc.contains("LibraryRelationalDb") &&
                    proguardSrc.contains("ThumbPyramidCache") &&
                    proguardSrc.contains("LanSyncServerController") &&
                    proguardSrc.contains("WebDavSyncController") &&
                    proguardSrc.contains("CoupleSyncChannelController") &&
                    proguardSrc.contains("QrScannerController") &&
                    proguardSrc.contains("QrScannerSpec") &&
                    proguardSrc.contains("com.google.zxing.qrcode.**"),
            )
        }

        // =====================================================================
        // 7. V11.1 QrScannerSpec 安全边界、防抖去重与 ZXing QR 编解码端到端闭环
        // =====================================================================
        run {
            val crop = QrScannerSpec.computeCenteredYuvCropOrNull(1280, 720, 0.75)
            val clampedCrop = QrScannerSpec.computeCenteredYuvCropOrNull(640, 480, 5.0)
            assertTrue(
                "QrScannerSpec validates centered YUV crop bounds and rejects non-positive frames",
                crop != null &&
                    crop.width == 540 &&
                    crop.height == 540 &&
                    crop.left == 370 &&
                    crop.top == 90 &&
                    clampedCrop != null &&
                    clampedCrop.width == 480 &&
                    clampedCrop.left == 80 &&
                    clampedCrop.top == 0 &&
                    QrScannerSpec.computeCenteredYuvCropOrNull(0, 720) == null &&
                    QrScannerSpec.computeCenteredYuvCropOrNull(1280, -1) == null,
                "crop=$crop, clamped=$clampedCrop",
            )

            // Y 平面 stride 紧缩 + 90° 顺时针旋转坐标校验
            val paddedY = byteArrayOf(
                1, 2, 3, 99, 99,
                4, 5, 6, 99, 99,
            )
            val packedY = QrScannerSpec.packYPlane(paddedY, width = 3, height = 2, rowStride = 5, pixelStride = 1)
            val rotatedY = QrScannerSpec.rotateLuminance90Cw(packedY!!, width = 3, height = 2)
            assertTrue(
                "packYPlane strips rowStride padding and rotateLuminance90Cw rotates 3x2 -> 2x3 accurately",
                QrScannerSpec.isValidYuvBuffer(paddedY.size, rowStride = 5, width = 3, height = 2) &&
                    !QrScannerSpec.isValidYuvBuffer(5, rowStride = 5, width = 3, height = 2) &&
                    packedY.contentEquals(byteArrayOf(1, 2, 3, 4, 5, 6)) &&
                    rotatedY.contentEquals(byteArrayOf(4, 1, 5, 2, 6, 3)),
                "packed=${packedY.toList()}, rotated=${rotatedY.toList()}",
            )

            // 防抖去重窗口（1200ms 同码去重）、文本长度上限（<= 8192）与暗室路径硬拒
            val gate = QrScannerSpec.ScanDebounceGate(1200L)
            val maxLenStr = "A".repeat(QrScannerSpec.MAX_QR_TEXT_LENGTH)
            val tooLongStr = "A".repeat(QrScannerSpec.MAX_QR_TEXT_LENGTH + 1)
            assertTrue(
                "ScanDebounceGate deduplicates same QR within 1200ms, passes distinct QR & enforces 8192-char / NUL / vault limits",
                gate.shouldEmit("withyou:pair:001", nowMs = 1000L) &&
                    !gate.shouldEmit("withyou:pair:001", nowMs = 1500L) &&
                    !gate.shouldEmit("withyou:pair:001", nowMs = 2199L) &&
                    gate.shouldEmit("withyou:pair:001", nowMs = 2200L) &&
                    gate.shouldEmit("withyou:pair:002", nowMs = 2205L) &&
                    !gate.shouldEmit("   ", nowMs = 5000L) &&
                    !gate.shouldEmit(tooLongStr, nowMs = 5000L) &&
                    !gate.shouldEmit("bad\u0000qr", nowMs = 5000L) &&
                    QrScannerSpec.sanitizeDecodedTextOrNull(maxLenStr) == maxLenStr &&
                    QrScannerSpec.sanitizeDecodedTextOrNull(tooLongStr) == null &&
                    QrScannerSpec.shouldAnalyzeFrame(0L, 100L) &&
                    !QrScannerSpec.shouldAnalyzeFrame(1000L, 1119L) &&
                    QrScannerSpec.shouldAnalyzeFrame(1000L, 1120L) &&
                    QrScannerSpec.computeDecodeInSampleSize(4000, 3000, 1600) == 2 &&
                    QrScannerSpec.isForbiddenImagePath("/data/files/private_vault/qr.png") &&
                    QrScannerSpec.isForbiddenImagePath("/data/files/user_photos/secret.wyv") &&
                    QrScannerSpec.isForbiddenImagePath("/data/files/vault_media/a.wyvm") &&
                    QrScannerSpec.isForbiddenImagePath("../escape/qr.png") &&
                    !QrScannerSpec.isForbiddenImagePath("/data/files/user_photos/invite_qr.png") &&
                    !QrScannerSpec.isForbiddenPickedContentUri("content://com.android.externalstorage.documents/document/primary%3APictures%2Finvite_qr_pixel_A.png") &&
                    !QrScannerSpec.isForbiddenPickedContentUri("content://com.android.externalstorage.documents/document/primary%3APictures%2Finvite..png") &&
                    !QrScannerSpec.isForbiddenPickedContentUri("content://com.android.externalstorage.documents/document/primary%3APictures%2Finvite%2e%2epng") &&
                    !QrScannerSpec.isForbiddenPickedContentUri("content://com.android.providers.media.documents/document/image%3A98765") &&
                    QrScannerSpec.isForbiddenPickedContentUri("content://com.android.externalstorage.documents/document/primary%3A..%2Fsecret.png") &&
                    QrScannerSpec.isForbiddenPickedContentUri("content://com.android.externalstorage.documents/document/primary%3APictures%2F..%2Fsecret.png") &&
                    QrScannerSpec.isForbiddenPickedContentUri("content://com.android.externalstorage.documents/document/primary%3APictures%2F%25252e%25252e%2Fsecret.png") &&
                    QrScannerSpec.isForbiddenPickedContentUri("content://com.android.externalstorage.documents/document/primary%3A..%2Fprivate_vault%2Fqr.png") &&
                    QrScannerSpec.isForbiddenPickedContentUri("content://com.android.externalstorage.documents/document/primary%3APictures%2F%25252e%25252e%2Fsecret.png") &&
                    QrScannerSpec.isForbiddenPickedContentUri("content://com.withyou.couple_photo_prototype.fileprovider/root/files/vault.png"),
            )
            gate.reset()
            assertTrue("ScanDebounceGate.reset allows immediate re-emission", gate.shouldEmit("withyou:pair:002", nowMs = 2206L))

            // 真实 ZXing Core 3.5.3 QR 编码 + YUV/RGB/反色端到端解码闭环
            val samplePairingText = """{"v":1,"spaceId":"space_v11_1","host":"192.168.31.88","port":45123,"deviceName":"小禾的平板"}"""
            val encodeHints = java.util.EnumMap<EncodeHintType, Any>(EncodeHintType::class.java).apply {
                this[EncodeHintType.CHARACTER_SET] = "UTF-8"
                this[EncodeHintType.MARGIN] = 4
            }
            val qrSize = 320
            val matrix = QRCodeWriter().encode(samplePairingText, BarcodeFormat.QR_CODE, qrSize, qrSize, encodeHints)
            val frameW = 400
            val frameH = 320
            val rowStride = 416
            val yWithStride = ByteArray(rowStride * frameH) { 0xEE.toByte() }
            val argbPixels = IntArray(qrSize * qrSize)
            val invertedArgbPixels = IntArray(qrSize * qrSize)
            val offsetX = (frameW - qrSize) / 2
            for (y in 0 until qrSize) {
                for (x in 0 until qrSize) {
                    val dark = matrix.get(x, y)
                    yWithStride[y * rowStride + offsetX + x] = if (dark) 0x10.toByte() else 0xF0.toByte()
                    argbPixels[y * qrSize + x] = if (dark) 0xFF000000.toInt() else 0xFFFFFFFF.toInt()
                    invertedArgbPixels[y * qrSize + x] = if (dark) 0xFFFFFFFF.toInt() else 0xFF000000.toInt()
                }
            }
            val packedQrY = QrScannerSpec.packYPlane(yWithStride, frameW, frameH, rowStride, 1)!!
            val decodedFromYuv = QrScannerSpec.decodeQrFromLuminance(packedQrY, frameW, frameH, allowRotateFallback = true)
            val rotatedQrY = QrScannerSpec.rotateLuminance90Cw(packedQrY, frameW, frameH)
            val decodedFromRotatedYuv = QrScannerSpec.decodeQrFromLuminance(rotatedQrY, frameH, frameW, allowRotateFallback = true)
            val decodedFromRgb = QrScannerSpec.decodeQrFromArgbPixels(argbPixels, qrSize, qrSize)
            val decodedFromInvertedRgb = QrScannerSpec.decodeQrFromArgbPixels(invertedArgbPixels, qrSize, qrSize)
            assertTrue(
                "ZXing Core 3.5.3 end-to-end encodes & decodes UTF-8 pairing QR across YUV(with stride), 90°-rotated YUV, RGB & inverted RGB",
                decodedFromYuv == samplePairingText &&
                    decodedFromRotatedYuv == samplePairingText &&
                    decodedFromRgb == samplePairingText &&
                    decodedFromInvertedRgb == samplePairingText,
                "yuv=$decodedFromYuv, rot=$decodedFromRotatedYuv, rgb=$decodedFromRgb, inv=$decodedFromInvertedRgb",
            )
        }

        // =====================================================================
        // 8. V11.1 CoupleSpaceSnapshot 原子持久化、SyncBlob 缓存与暗室拒访、LAN 本地地址、WebDAV 多设备列举
        // =====================================================================
        run {
            val v111Sandbox = File(sandboxDir, "v111_channel_test").apply { mkdirs() }
            val v111Ctx = Context(v111Sandbox)
            val ctrl = CoupleSyncChannelController(v111Ctx)

            fun callV111(method: String, args: Map<String, Any?>? = null): Pair<Any?, String?> {
                val latch = CountDownLatch(1)
                val outVal = AtomicReference<Any?>(null)
                val outErr = AtomicReference<String?>(null)
                ctrl.onMethodCall(
                    MethodCall(method, args),
                    object : MethodChannel.Result {
                        override fun success(result: Any?) { outVal.set(result); latch.countDown() }
                        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                            outErr.set("$errorCode:$errorMessage"); latch.countDown()
                        }
                        override fun notImplemented() { outErr.set("NOT_IMPLEMENTED"); latch.countDown() }
                    },
                )
                if (!latch.await(10, TimeUnit.SECONDS)) throw AssertionError("Timeout calling $method")
                return outVal.get() to outErr.get()
            }

            // 8.1 单人冷态查询本机 LAN IP 不唤醒 ServerSocket / NSD
            val (lanAddrRes, lanAddrErr) = callV111("getLocalLanAddress")
            val (lanAddrAliasRes, lanAddrAliasErr) = callV111("lanGetLocalAddress")
            val (peersColdRes, peersColdErr) = callV111("listDiscoveredPeers")
            val lanAddrMap = lanAddrRes as? Map<*, *>
            val peersColdMap = peersColdRes as? Map<*, *>
            assertTrue(
                "getLocalLanAddress & listDiscoveredPeers expose localHost/localPort without waking LAN server in solo mode",
                lanAddrErr == null &&
                    lanAddrAliasErr == null &&
                    lanAddrMap?.get("ok") == true &&
                    lanAddrMap["serverRunning"] == false &&
                    lanAddrMap["port"] == 0 &&
                    (lanAddrAliasRes as? Map<*, *>)?.get("ok") == true &&
                    peersColdErr == null &&
                    peersColdMap?.get("running") == false &&
                    peersColdMap.containsKey("localHost") &&
                    peersColdMap["localPort"] == 0,
                "lanAddr=$lanAddrMap, peersCold=$peersColdMap",
            )

            // 8.2 CoupleSpaceStore 原子持久化（初始空 -> 写入 -> 读回 -> 原子覆写 -> 超 8MB 拦截 -> 清空）
            val (loadInit, loadInitErr) = callV111("loadCoupleSpaceSnapshot")
            val snapJson1 = """{"spaceId":"sp_01","spaceName":"夏日相册","pairingState":"paired","members":2}"""
            val (save1, save1Err) = callV111("saveCoupleSpaceSnapshot", mapOf("json" to snapJson1))
            val (load1, load1Err) = callV111("loadCoupleSpaceSnapshot")
            val snapJson2 = """{"spaceId":"sp_01","spaceName":"秋日私藏","pairingState":"paired","rev":2}"""
            val (save2, save2Err) = callV111("saveCoupleSpaceSnapshot", mapOf("json" to snapJson2))
            val (load2, load2Err) = callV111("loadCoupleSpaceSnapshot")
            val oversizedJson = "x".repeat(CoupleSyncChannelSpec.MAX_COUPLE_SPACE_SNAPSHOT_BYTES + 1)
            val (_, oversizeErr) = callV111("saveCoupleSpaceSnapshot", mapOf("json" to oversizedJson))
            val (_, nulSnapErr) = callV111("saveCoupleSpaceSnapshot", mapOf("json" to "{\"a\":\"\u0000\"}"))
            val snapFile = File(v111Ctx.filesDir, CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME)
            val hasLeftoverTmp = v111Ctx.filesDir.listFiles()?.any { it.name.endsWith(".tmp") } == true
            val (clearSnap, clearSnapErr) = callV111("clearCoupleSpaceSnapshot")
            val (loadAfterClear, _) = callV111("loadCoupleSpaceSnapshot")
            assertTrue(
                "CoupleSpaceSnapshot performs atomic save/overwrite/load/clear with 8MB cap and NUL guard",
                loadInitErr == null &&
                    (loadInit as? Map<*, *>)?.get("exists") == false &&
                    save1Err == null &&
                    (save1 as? Map<*, *>)?.get("ok") == true &&
                    load1Err == null &&
                    (load1 as? Map<*, *>)?.get("json") == snapJson1 &&
                    save2Err == null &&
                    load2Err == null &&
                    (load2 as? Map<*, *>)?.get("json") == snapJson2 &&
                    !hasLeftoverTmp &&
                    oversizeErr?.startsWith("INVALID_ARGUMENT:") == true &&
                    nulSnapErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    clearSnapErr == null &&
                    (clearSnap as? Map<*, *>)?.get("ok") == true &&
                    !snapFile.exists() &&
                    (loadAfterClear as? Map<*, *>)?.get("exists") == false,
                "save1=$save1Err, load2=$load2, oversize=$oversizeErr, nul=$nulSnapErr",
            )

            // 8.3 SyncBlob 写/读/路径解析 + 路径穿越/暗室拦截 + 原图 CAS 内容哈希防投毒 + 缩略图魔数校验 + buildSyncMediaBytes
            val blobPayload = byteArrayOf(
                0x52, 0x49, 0x46, 0x46,
                0x10, 0x00, 0x00, 0x00,
                0x57, 0x45, 0x42, 0x50,
                0x56, 0x50, 0x38, 0x20,
            )
            val blobHash = CoupleCryptoEngine.sha256Hex(blobPayload)
            val originalPhotoSha = "a".repeat(64)
            val (wThumb, wThumbErr) = callV111(
                "writeSyncBlob",
                mapOf("blobHash" to blobHash, "tier" to "thumb", "bytes" to blobPayload),
            )
            // V11.5 核心回归：tier=thumb 以原图 64-hex 作键写 256px WebP 缩略图必须成功（不再误比原图哈希）
            val (wThumbByOrigKey, wThumbByOrigKeyErr) = callV111(
                "writeSyncBlob",
                mapOf("blobHash" to originalPhotoSha, "tier" to "thumb", "bytes" to blobPayload),
            )
            // V11.5 安全守卫：tier=thumb 写非法非图片脏字节必须被拦截；tier=original 哈希不匹配必须被拦截
            val (_, badThumbMagicErr) = callV111(
                "writeSyncBlob",
                mapOf("blobHash" to originalPhotoSha, "tier" to "thumb", "bytes" to "not-an-image-script".toByteArray()),
            )
            val (_, badOriginalHashErr) = callV111(
                "writeSyncBlob",
                mapOf("blobHash" to originalPhotoSha, "tier" to "original", "bytes" to blobPayload),
            )
            val (wOrigValid, wOrigValidErr) = callV111(
                "writeSyncBlob",
                mapOf("blobHash" to blobHash, "tier" to "original", "bytes" to blobPayload),
            )
            val (resThumb, resThumbErr) = callV111(
                "resolveSyncBlobPath",
                mapOf("blobHash" to blobHash, "tier" to "thumb"),
            )
            val (rThumb, rThumbErr) = callV111(
                "readSyncBlob",
                mapOf("blobHash" to blobHash, "tier" to "thumb"),
            )
            val (rMissing, rMissingErr) = callV111(
                "readSyncBlob",
                mapOf("blobHash" to "f".repeat(64), "tier" to "voice"),
            )
            val (_, badTierErr) = callV111("writeSyncBlob", mapOf("blobHash" to blobHash, "tier" to "vault", "bytes" to blobPayload))
            val (_, travTierErr) = callV111("resolveSyncBlobPath", mapOf("blobHash" to blobHash, "tier" to "../escape"))
            val (_, travHashErr) = callV111("writeSyncBlob", mapOf("blobHash" to "../evil_blob", "tier" to "original", "bytes" to blobPayload))
            val (_, vaultHashBlobErr) = callV111("writeSyncBlob", mapOf("blobHash" to "private_vault_001", "tier" to "original", "bytes" to blobPayload))
            val (_, wyvHashErr) = callV111("readSyncBlob", mapOf("blobHash" to "abc12345.wyv", "tier" to "original"))

            val thumbMap = rThumb as? Map<*, *>
            val readBytes = thumbMap?.get("bytes") as? ByteArray
            val resolvedPath = (resThumb as? Map<*, *>)?.get("path") as? String
            assertTrue(
                "SyncBlob write/resolve/read round-trips under sync_blobs/<tier>/<hash>.bin, allows thumb keyed by original SHA, and blocks bad magic/CAS mismatch/traversal/vault",
                wThumbErr == null &&
                    (wThumb as? Map<*, *>)?.get("bytes") == blobPayload.size &&
                    wThumbByOrigKeyErr == null &&
                    (wThumbByOrigKey as? Map<*, *>)?.get("ok") == true &&
                    badThumbMagicErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    badOriginalHashErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    wOrigValidErr == null &&
                    (wOrigValid as? Map<*, *>)?.get("ok") == true &&
                    resThumbErr == null &&
                    (resThumb as? Map<*, *>)?.get("exists") == true &&
                    resolvedPath?.replace('\\', '/')?.endsWith("/sync_blobs/thumb/$blobHash.bin") == true &&
                    rThumbErr == null &&
                    thumbMap?.get("exists") == true &&
                    readBytes != null &&
                    readBytes.contentEquals(blobPayload) &&
                    rMissingErr == null &&
                    (rMissing as? Map<*, *>)?.get("exists") == false &&
                    badTierErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    travTierErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    travHashErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    vaultHashBlobErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    wyvHashErr?.startsWith("SECURITY_BLOCKED:") == true,
                "path=$resolvedPath, thumbByOrigErr=$wThumbByOrigKeyErr, badThumbMagic=$badThumbMagicErr, badOrigHash=$badOriginalHashErr, badTier=$badTierErr",
            )

            // V11.5: 语音/胶囊逻辑键规范 64-hex 派生 + WebDAV 分层槽位互不覆盖
            val derivedPhotoKey = CoupleCryptoEngine.deriveLogicalBlobSha256(originalPhotoSha)
            val derivedVoiceKey = CoupleCryptoEngine.deriveLogicalBlobSha256("voice_20261207_01.m4a")
            val derivedCapsuleKey = CoupleCryptoEngine.deriveLogicalBlobSha256("capsule:cap_1001")
            val chunkKey32 = ByteArray(32) { (it + 7).toByte() }
            val voicePlain = "voice-bytes-test".toByteArray()
            val voiceEnc = CoupleCryptoEngine.encryptChunk(chunkKey32, derivedVoiceKey, 0, voicePlain)
            val voiceDec = CoupleCryptoEngine.decryptChunk(chunkKey32, derivedVoiceKey, 0, voiceEnc)
            val thumbSlot = CoupleSyncChannelSpec.resolveWebDavBlobStorageSlotSha(originalPhotoSha, "thumbnail")
            val origSlot = CoupleSyncChannelSpec.resolveWebDavBlobStorageSlotSha(originalPhotoSha, "original")
            val voiceSlot = CoupleSyncChannelSpec.resolveWebDavBlobStorageSlotSha("voice_20261207_01.m4a", "voice_note")
            val parsedThumbRel = CoupleSyncChannelSpec.parseWebDavBlobRelativePath("blobs/thumb/$originalPhotoSha.enc")
            val parsedOrigRel = CoupleSyncChannelSpec.parseWebDavBlobRelativePath("blobs/original/$originalPhotoSha.enc")
            assertTrue(
                "V11.5 logical blob keys derive deterministic 64-hex and WebDAV thumb/original/voice slots are isolated",
                derivedPhotoKey == originalPhotoSha &&
                    derivedVoiceKey.length == 64 &&
                    derivedCapsuleKey.length == 64 &&
                    derivedVoiceKey != derivedCapsuleKey &&
                    voiceDec.contentEquals(voicePlain) &&
                    thumbSlot.length == 64 &&
                    origSlot == originalPhotoSha &&
                    thumbSlot != origSlot &&
                    voiceSlot.length == 64 &&
                    voiceSlot != thumbSlot &&
                    parsedThumbRel == (originalPhotoSha to "thumb") &&
                    parsedOrigRel == (originalPhotoSha to "original"),
                "thumbSlot=$thumbSlot, origSlot=$origSlot, parsedThumb=$parsedThumbRel",
            )
            assertThrows("deriveLogicalBlobSha256 blocks vault logical key") {
                CoupleCryptoEngine.deriveLogicalBlobSha256("vault/secret.m4a")
            }

            // buildSyncMediaBytes：放行真实业务语音目录 user_voice（V112-P0-12）与照片目录 user_photos，硬拒 private_vault / .wyv / 路径穿越 / 反斜杠
            val photosDir = File(v111Ctx.filesDir, "user_photos").apply { mkdirs() }
            val voiceDir = File(v111Ctx.filesDir, "user_voice").apply { mkdirs() }
            val privateVaultDir = File(v111Ctx.filesDir, "private_vault").apply { mkdirs() }
            val sampleJpgBytes = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte(), 0x11, 0x22)
            val sampleJpg = File(photosDir, "sample.photo").apply { writeBytes(sampleJpgBytes) }
            val sampleVoiceBytes = byteArrayOf(0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70)
            val sampleVoice = File(voiceDir, "vn_01.m4a").apply { writeBytes(sampleVoiceBytes) }
            val vaultImg = File(privateVaultDir, "secret.jpg").apply { writeBytes(sampleJpgBytes) }
            val wyvFile = File(photosDir, "encrypted.wyv").apply { writeBytes(sampleJpgBytes) }

            val (origRes, origErr) = callV111(
                "buildSyncMediaBytes",
                mapOf("path" to sampleJpg.absolutePath.replace('\\', '/'), "tier" to "original"),
            )
            val (voiceRes, voiceErr) = callV111(
                "buildSyncMediaBytes",
                mapOf("path" to sampleVoice.absolutePath.replace('\\', '/'), "tier" to "voice"),
            )
            val (_, vaultMediaErr) = callV111(
                "buildSyncMediaBytes",
                mapOf("path" to vaultImg.absolutePath.replace('\\', '/'), "tier" to "original"),
            )
            val (_, wyvMediaErr) = callV111(
                "buildSyncMediaBytes",
                mapOf("path" to wyvFile.absolutePath.replace('\\', '/'), "tier" to "original"),
            )
            val (_, travMediaErr) = callV111(
                "buildSyncMediaBytes",
                mapOf("path" to "${photosDir.absolutePath.replace('\\', '/')}/../private_vault/secret.jpg", "tier" to "original"),
            )
            val (_, backslashMediaErr) = callV111(
                "buildSyncMediaBytes",
                mapOf("path" to "${photosDir.absolutePath.replace('\\', '/')}\\sample.photo", "tier" to "original"),
            )
            val origMap = origRes as? Map<*, *>
            val voiceMap = voiceRes as? Map<*, *>
            assertTrue(
                "buildSyncMediaBytes reads original/voice with accurate SHA-256 & MIME and blocks private_vault/.wyv/traversal/backslash",
                origErr == null &&
                    origMap?.get("ok") == true &&
                    (origMap["bytes"] as? ByteArray)?.contentEquals(sampleJpgBytes) == true &&
                    origMap["sha256"] == CoupleCryptoEngine.sha256Hex(sampleJpgBytes) &&
                    origMap["mimeType"] == "image/jpeg" &&
                    origMap["sizeBytes"] == sampleJpgBytes.size &&
                    voiceErr == null &&
                    voiceMap?.get("ok") == true &&
                    voiceMap["mimeType"] == "audio/mp4" &&
                    vaultMediaErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    wyvMediaErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    travMediaErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    backslashMediaErr?.startsWith("SECURITY_BLOCKED:") == true,
                "origErr=$origErr, orig=$origMap, voiceErr=$voiceErr, voice=$voiceMap, vaultErr=$vaultMediaErr, wyvErr=$wyvMediaErr",
            )

            // 8.4 WebDAV 同账号多设备目录列举策略（手机+平板互相同步）
            val multiDeviceDefault = CoupleSyncChannelSpec.resolveWebDavOpListTargetMembers(
                memberId = "member_alice",
                selfMemberId = null,
                partnerMemberId = "member_bob",
                includeSelfMember = true,
            )
            val multiDeviceExplicitSelf = CoupleSyncChannelSpec.resolveWebDavOpListTargetMembers(
                memberId = "member_old",
                selfMemberId = "member_alice",
                partnerMemberId = "member_bob",
                includeSelfMember = true,
            )
            val partnerOnlyOptOut = CoupleSyncChannelSpec.resolveWebDavOpListTargetMembers(
                memberId = "member_alice",
                selfMemberId = "member_alice",
                partnerMemberId = "member_bob",
                includeSelfMember = false,
            )
            val sameIdDedup = CoupleSyncChannelSpec.resolveWebDavOpListTargetMembers(
                memberId = "member_alice",
                selfMemberId = "member_alice",
                partnerMemberId = "member_alice",
                includeSelfMember = true,
            )
            val soloFallback = CoupleSyncChannelSpec.resolveWebDavOpListTargetMembers(
                memberId = "member_alice",
                selfMemberId = null,
                partnerMemberId = "",
                includeSelfMember = false,
            )
            assertTrue(
                "resolveWebDavOpListTargetMembers includes both partner and self member dirs by default for same-account multi-device sync",
                multiDeviceDefault == listOf("member_bob", "member_alice") &&
                    multiDeviceExplicitSelf == listOf("member_bob", "member_alice") &&
                    partnerOnlyOptOut == listOf("member_bob") &&
                    sameIdDedup == listOf("member_alice") &&
                    soloFallback == listOf("member_alice"),
                "default=$multiDeviceDefault, explicit=$multiDeviceExplicitSelf, optOut=$partnerOnlyOptOut",
            )

            ctrl.dispose()
        }

        // =====================================================================
        // 9. V11.2/V11.7 分级 CAS、配对回执 MAC、云端解绑证明、硬件排他锁、加密墓碑与原生安全基座全量回归
        // =====================================================================
        run {
            val v112Sandbox = File(sandboxDir, "v112_channel_security").apply { mkdirs() }
            val v112Ctx = Context(v112Sandbox)
            val v112Ctrl = CoupleSyncChannelController(v112Ctx)

            fun callV112(ctrlInstance: CoupleSyncChannelController, method: String, args: Map<String, Any?>? = null): Pair<Any?, String?> {
                val latch = CountDownLatch(1)
                val outVal = AtomicReference<Any?>(null)
                val outErr = AtomicReference<String?>(null)
                ctrlInstance.onMethodCall(
                    MethodCall(method, args),
                    object : MethodChannel.Result {
                        override fun success(result: Any?) { outVal.set(result); latch.countDown() }
                        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                            outErr.set("$errorCode:$errorMessage"); latch.countDown()
                        }
                        override fun notImplemented() { outErr.set("NOT_IMPLEMENTED"); latch.countDown() }
                    },
                )
                if (!latch.await(10, TimeUnit.SECONDS)) throw AssertionError("Timeout calling $method")
                return outVal.get() to outErr.get()
            }

            fun independentHmacHex(keyBytes: ByteArray, message: String): String {
                val mac = javax.crypto.Mac.getInstance("HmacSHA256")
                mac.init(javax.crypto.spec.SecretKeySpec(keyBytes, "HmacSHA256"))
                val digest = mac.doFinal(message.toByteArray(StandardCharsets.UTF_8))
                val hex = "0123456789abcdef"
                val chars = CharArray(digest.size * 2)
                for (i in digest.indices) {
                    val v = digest[i].toInt() and 0xFF
                    chars[i * 2] = hex[v ushr 4]
                    chars[i * 2 + 1] = hex[v and 0x0F]
                }
                return String(chars)
            }

            // 9.1 getCapabilities 暴露 V11.2 + V11.7 双向鉴权能力位
            val (caps112Res, caps112Err) = callV112(v112Ctrl, "getCapabilities")
            val caps112Map = caps112Res as? Map<*, *>
            assertTrue(
                "getCapabilities advertises pairingReceiptMac, cloudUnbindProof, exclusiveBindingLock, verifiedLanUnbind, lanMutualAuth & lanAuthenticatedUdpDiscovery",
                caps112Err == null &&
                    caps112Map?.get("pairingReceiptMac") == true &&
                    caps112Map["cloudUnbindProof"] == true &&
                    caps112Map["exclusiveBindingLock"] == true &&
                    caps112Map["verifiedLanUnbind"] == true &&
                    caps112Map["lanMutualAuth"] == true &&
                    caps112Map["lanAuthenticatedUdpDiscovery"] == true,
                "caps112=$caps112Map",
            )

            // 9.2 writeSyncBlob 分级 CAS（V112-P0-02 / 契约 A + V11.5 缩略图魔数）
            val origJpgBytes = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte(), 0x10, 0x20, 0x30, 0x40)
            val origJpgSha = CoupleCryptoEngine.sha256Hex(origJpgBytes)
            val tamperedJpgBytes = origJpgBytes.copyOf().apply { this[lastIndex] = 0x99.toByte() }
            val thumbWebpBytes = byteArrayOf(
                0x52, 0x49, 0x46, 0x46, 0x10, 0x00, 0x00, 0x00,
                0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x20,
            )
            val thumbWebpSha = CoupleCryptoEngine.sha256Hex(thumbWebpBytes)
            val thumbPngBytes = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
            val nonImagePoisonBytes = "<html>malicious payload</html>".toByteArray(StandardCharsets.UTF_8)
            val fakeRiffNotWebp = byteArrayOf(
                0x52, 0x49, 0x46, 0x46, 0x10, 0x00, 0x00, 0x00,
                0x41, 0x56, 0x49, 0x20, 0x00, 0x00,
            )
            val voiceOggBytes = byteArrayOf(0x4F, 0x67, 0x67, 0x53, 0x00, 0x02, 0x00, 0x00)
            val voiceOggSha = CoupleCryptoEngine.sha256Hex(voiceOggBytes)
            val badVoiceBytes = "plain-text-not-audio".toByteArray(StandardCharsets.UTF_8)

            val (_, thumbLogicalKeyErr) = callV112(
                v112Ctrl,
                "writeSyncBlob",
                mapOf("blobHash" to origJpgSha, "tier" to "thumb", "bytes" to thumbWebpBytes),
            )
            val origPngLogicalSha = CoupleCryptoEngine.sha256Hex("logical-orig-png-photo".toByteArray(StandardCharsets.UTF_8))
            val (_, thumbPngWithShaErr) = callV112(
                v112Ctrl,
                "writeSyncBlob",
                mapOf(
                    "blobHash" to origPngLogicalSha,
                    "tier" to "thumb",
                    "bytes" to thumbPngBytes,
                    "contentSha256" to CoupleCryptoEngine.sha256Hex(thumbPngBytes),
                ),
            )
            val (_, thumbBadContentShaErr) = callV112(
                v112Ctrl,
                "writeSyncBlob",
                mapOf(
                    "blobHash" to origJpgSha,
                    "tier" to "thumb",
                    "bytes" to thumbWebpBytes,
                    "contentSha256" to "0".repeat(64),
                ),
            )
            val (_, thumbNonImageErr) = callV112(
                v112Ctrl,
                "writeSyncBlob",
                mapOf("blobHash" to origJpgSha, "tier" to "thumb", "bytes" to nonImagePoisonBytes),
            )
            val (_, thumbFakeRiffErr) = callV112(
                v112Ctrl,
                "writeSyncBlob",
                mapOf("blobHash" to origJpgSha, "tier" to "thumb", "bytes" to fakeRiffNotWebp),
            )
            val (_, origOkErr) = callV112(
                v112Ctrl,
                "writeSyncBlob",
                mapOf("blobHash" to origJpgSha, "tier" to "original", "bytes" to origJpgBytes),
            )
            val (_, origTamperedErr) = callV112(
                v112Ctrl,
                "writeSyncBlob",
                mapOf("blobHash" to origJpgSha, "tier" to "original", "bytes" to tamperedJpgBytes),
            )
            val (_, malformedContentShaErr) = callV112(
                v112Ctrl,
                "writeSyncBlob",
                mapOf(
                    "blobHash" to origJpgSha,
                    "tier" to "thumb",
                    "bytes" to thumbWebpBytes,
                    "contentSha256" to "not_a_sha256",
                ),
            )
            val (_, voiceOkErr) = callV112(
                v112Ctrl,
                "writeSyncBlob",
                mapOf("blobHash" to voiceOggSha, "tier" to "voice", "bytes" to voiceOggBytes, "contentSha256" to voiceOggSha),
            )
            val (_, voiceBadMagicErr) = callV112(
                v112Ctrl,
                "writeSyncBlob",
                mapOf("blobHash" to voiceOggSha, "tier" to "voice", "bytes" to badVoiceBytes),
            )
            val (_, voiceTamperedShaErr) = callV112(
                v112Ctrl,
                "writeSyncBlob",
                mapOf("blobHash" to voiceOggSha, "tier" to "voice", "bytes" to voiceOggBytes, "contentSha256" to thumbWebpSha),
            )
            assertTrue(
                "writeSyncBlob tiered CAS allows thumb under original logical key with valid image magic, blocks non-image/tampered contentSha256/tampered original/bad voice",
                thumbLogicalKeyErr == null &&
                    thumbPngWithShaErr == null &&
                    thumbBadContentShaErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    thumbNonImageErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    thumbFakeRiffErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    origOkErr == null &&
                    origTamperedErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    malformedContentShaErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    voiceOkErr == null &&
                    voiceBadMagicErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    voiceTamperedShaErr?.startsWith("SECURITY_BLOCKED:") == true,
                "thumbKey=$thumbLogicalKeyErr, thumbPng=$thumbPngWithShaErr, badSha=$thumbBadContentShaErr, nonImg=$thumbNonImageErr, fakeRiff=$thumbFakeRiffErr, origOk=$origOkErr, origTamper=$origTamperedErr, badFmt=$malformedContentShaErr, voiceOk=$voiceOkErr, voiceBad=$voiceBadMagicErr, voiceTamper=$voiceTamperedShaErr",
            )

            // 9.3 compute/verifyPairingReceiptMac + compute/verifyCloudUnbindProof + sealExclusiveBindingPartner（契约 B & C）
            val lockSpaceId = "sp_v112_exclusive_01"
            val lockSpaceHash = CoupleCryptoEngine.sha256Hex(lockSpaceId.toByteArray(StandardCharsets.UTF_8)).take(32)
            val masterBytes = ByteArray(32) { (it * 7 + 3).toByte() }
            val masterB64 = CoupleCryptoEngine.encodeBase64(masterBytes)
            val masterB64UrlPad = masterB64.replace('+', '-').replace('/', '_')
            val expectedFingerprint = CoupleCryptoEngine.sha256Hex("fp:$lockSpaceId:$masterB64UrlPad".toByteArray(StandardCharsets.UTF_8)).take(16)

            val (storeLockRes, storeLockErr) = callV112(
                v112Ctrl,
                "storeSpaceMasterKey",
                mapOf("spaceId" to lockSpaceId, "spaceKeyB64" to masterB64),
            )
            val storeLockMap = storeLockRes as? Map<*, *>

            val challengeCode = "chal_2026_v112"
            val partnerId = "member_bob_01"
            val partnerPubB64 = CoupleCryptoEngine.encodeBase64(ByteArray(32) { (it + 41).toByte() })
            val expectedAckMac = independentHmacHex(
                masterBytes,
                "withyou:v11.2:pair_ack|$lockSpaceId|$challengeCode|$partnerId|$partnerPubB64",
            )
            val legacyAckMac = independentHmacHex(
                masterB64UrlPad.toByteArray(StandardCharsets.UTF_8),
                "withyou:v11.2:pair_ack|$lockSpaceId|$challengeCode|$partnerId|$partnerPubB64",
            )
            val tamperedAckMac = (if (expectedAckMac[0] == 'a') 'b' else 'a') + expectedAckMac.substring(1)
            val (ackCompRes, ackCompErr) = callV112(
                v112Ctrl,
                "computePairingReceiptMac",
                mapOf(
                    "spaceId" to lockSpaceId,
                    "challengeCode" to challengeCode,
                    "partnerMemberId" to partnerId,
                    "partnerPublicKeyB64" to partnerPubB64,
                ),
            )
            val (ackVerOkRes, ackVerOkErr) = callV112(
                v112Ctrl,
                "verifyPairingReceiptMac",
                mapOf(
                    "spaceId" to lockSpaceId,
                    "challengeCode" to challengeCode,
                    "partnerMemberId" to partnerId,
                    "partnerPublicKeyB64" to partnerPubB64,
                    "ackMac" to expectedAckMac,
                ),
            )
            val (ackVerLegacyRes, ackVerLegacyErr) = callV112(
                v112Ctrl,
                "verifyPairingReceiptMac",
                mapOf(
                    "spaceId" to lockSpaceId,
                    "challengeCode" to challengeCode,
                    "partnerMemberId" to partnerId,
                    "partnerPublicKeyB64" to partnerPubB64,
                    "ackMac" to legacyAckMac,
                ),
            )
            val (ackVerTamperedRes, _) = callV112(
                v112Ctrl,
                "verifyPairingReceiptMac",
                mapOf(
                    "spaceId" to lockSpaceId,
                    "challengeCode" to challengeCode,
                    "partnerMemberId" to partnerId,
                    "partnerPublicKeyB64" to partnerPubB64,
                    "ackMac" to tamperedAckMac,
                ),
            )
            val (ackVerWrongChalRes, _) = callV112(
                v112Ctrl,
                "verifyPairingReceiptMac",
                mapOf(
                    "spaceId" to lockSpaceId,
                    "challengeCode" to "chal_tampered",
                    "partnerMemberId" to partnerId,
                    "partnerPublicKeyB64" to partnerPubB64,
                    "ackMac" to expectedAckMac,
                ),
            )
            val (_, ackVaultSpaceErr) = callV112(
                v112Ctrl,
                "computePairingReceiptMac",
                mapOf(
                    "spaceId" to "private_vault_sp",
                    "challengeCode" to challengeCode,
                    "partnerMemberId" to partnerId,
                    "partnerPublicKeyB64" to partnerPubB64,
                ),
            )
            assertTrue(
                "compute/verifyPairingReceiptMac matches canonical HMAC-SHA256, supports legacy b64Url key fallback, and rejects tampered/vault calls",
                storeLockErr == null &&
                    storeLockMap?.get("spaceKeyFingerprint") == expectedFingerprint &&
                    ackCompErr == null &&
                    (ackCompRes as? Map<*, *>)?.get("ackMac") == expectedAckMac &&
                    ackVerOkErr == null &&
                    (ackVerOkRes as? Map<*, *>)?.get("verified") == true &&
                    ackVerLegacyErr == null &&
                    (ackVerLegacyRes as? Map<*, *>)?.get("verified") == true &&
                    (ackVerTamperedRes as? Map<*, *>)?.get("verified") == false &&
                    (ackVerWrongChalRes as? Map<*, *>)?.get("verified") == false &&
                    ackVaultSpaceErr?.startsWith("SECURITY_BLOCKED:") == true,
                "fp=${storeLockMap?.get("spaceKeyFingerprint")}, ackComp=$ackCompRes, ok=$ackVerOkRes, legacy=$ackVerLegacyRes, tamper=$ackVerTamperedRes",
            )

            // 9.4 compute/verifyCloudUnbindProof（契约 B）
            val unbindAtMs = 1770008888000L
            val expectedCloudProof = independentHmacHex(
                masterBytes,
                "withyou:v11.2:cloud_unbind|$lockSpaceId|$partnerId|$unbindAtMs",
            )
            val tamperedCloudProof = (if (expectedCloudProof[0] == '0') '1' else '0') + expectedCloudProof.substring(1)
            val (cloudCompRes, cloudCompErr) = callV112(
                v112Ctrl,
                "computeCloudUnbindProof",
                mapOf("spaceId" to lockSpaceId, "unboundByMemberId" to partnerId, "unboundAtMs" to unbindAtMs),
            )
            val (cloudVerOkRes, cloudVerOkErr) = callV112(
                v112Ctrl,
                "verifyCloudUnbindProof",
                mapOf(
                    "spaceId" to lockSpaceId,
                    "unboundByMemberId" to partnerId,
                    "unboundAtMs" to unbindAtMs,
                    "unbindProof" to expectedCloudProof,
                ),
            )
            val (cloudVerTamperRes, _) = callV112(
                v112Ctrl,
                "verifyCloudUnbindProof",
                mapOf(
                    "spaceId" to lockSpaceId,
                    "unboundByMemberId" to partnerId,
                    "unboundAtMs" to unbindAtMs,
                    "unbindProof" to tamperedCloudProof,
                ),
            )
            val (cloudVerTimeSkewRes, _) = callV112(
                v112Ctrl,
                "verifyCloudUnbindProof",
                mapOf(
                    "spaceId" to lockSpaceId,
                    "unboundByMemberId" to partnerId,
                    "unboundAtMs" to (unbindAtMs + 1L),
                    "unbindProof" to expectedCloudProof,
                ),
            )
            val (_, cloudVaultErr) = callV112(
                v112Ctrl,
                "verifyCloudUnbindProof",
                mapOf(
                    "spaceId" to "vault_space",
                    "unboundByMemberId" to partnerId,
                    "unboundAtMs" to unbindAtMs,
                    "unbindProof" to expectedCloudProof,
                ),
            )
            assertTrue(
                "compute/verifyCloudUnbindProof matches canonical HMAC-SHA256 and blocks tampered proofs, mismatched timestamps & vault spaceId",
                cloudCompErr == null &&
                    (cloudCompRes as? Map<*, *>)?.get("unbindProof") == expectedCloudProof &&
                    cloudVerOkErr == null &&
                    (cloudVerOkRes as? Map<*, *>)?.get("verified") == true &&
                    (cloudVerTamperRes as? Map<*, *>)?.get("verified") == false &&
                    (cloudVerTimeSkewRes as? Map<*, *>)?.get("verified") == false &&
                    cloudVaultErr?.startsWith("SECURITY_BLOCKED:") == true,
                "cloudComp=$cloudCompRes, ok=$cloudVerOkRes, tamper=$cloudVerTamperRes, skew=$cloudVerTimeSkewRes",
            )

            // 9.5 sealExclusiveBindingPartner + 无明文原地补锁 + 防双绑 + 非法 partnerMemberIdHash 拒收
            val expectedPartnerHash = CoupleCryptoEngine.sha256Hex(partnerId.toByteArray(StandardCharsets.UTF_8)).take(32)
            val (sealRes, sealErr) = callV112(
                v112Ctrl,
                "sealExclusiveBindingPartner",
                mapOf("spaceId" to lockSpaceId, "partnerMemberId" to partnerId, "lockedAtMs" to 1770002222000L),
            )
            val (inPlaceRes, inPlaceErr) = callV112(
                v112Ctrl,
                "storeSpaceMasterKey",
                mapOf("spaceId" to lockSpaceId, "partnerMemberId" to partnerId),
            )
            val (lockStateRes, lockStateErr) = callV112(v112Ctrl, "getExclusiveBindingLock")
            val lockStateMap = lockStateRes as? Map<*, *>
            val (_, doubleBindStoreErr) = callV112(
                v112Ctrl,
                "storeSpaceMasterKey",
                mapOf("spaceId" to "sp_second_intruder", "spaceKeyB64" to CoupleCryptoEngine.encodeBase64(ByteArray(32) { 9 })),
            )
            val (_, doubleBindSealErr) = callV112(
                v112Ctrl,
                "sealExclusiveBindingPartner",
                mapOf("spaceId" to "sp_second_intruder", "partnerMemberId" to "member_other"),
            )
            val (_, badPartnerHashErr) = callV112(
                v112Ctrl,
                "sealExclusiveBindingPartner",
                mapOf("spaceId" to lockSpaceId, "partnerMemberIdHash" to "not-valid-hex-hash"),
            )
            val (_, vaultPartnerHashErr) = callV112(
                v112Ctrl,
                "sealExclusiveBindingPartner",
                mapOf("spaceId" to lockSpaceId, "partnerMemberIdHash" to "vault_0123456789abcdef0123456789"),
            )
            assertTrue(
                "sealExclusiveBindingPartner & in-place storeSpaceMasterKey seal partner hash + fingerprint, block 2nd space double-binding & malformed/vault hashes",
                sealErr == null &&
                    (sealRes as? Map<*, *>)?.get("partnerMemberIdHash") == expectedPartnerHash &&
                    sealRes["spaceKeyFingerprint"] == expectedFingerprint &&
                    inPlaceErr == null &&
                    (inPlaceRes as? Map<*, *>)?.get("spaceKeyFingerprint") == expectedFingerprint &&
                    lockStateErr == null &&
                    lockStateMap?.get("locked") == true &&
                    lockStateMap["spaceIdHash"] == lockSpaceHash &&
                    lockStateMap["partnerMemberIdHash"] == expectedPartnerHash &&
                    doubleBindStoreErr?.startsWith("EXCLUSIVE_BINDING_LOCKED:") == true &&
                    doubleBindSealErr?.startsWith("EXCLUSIVE_BINDING_LOCKED:") == true &&
                    badPartnerHashErr?.startsWith("SECURITY_BLOCKED:") == true &&
                    vaultPartnerHashErr?.startsWith("SECURITY_BLOCKED:") == true,
                "seal=$sealRes, lock=$lockStateMap, dblStore=$doubleBindStoreErr, dblSeal=$doubleBindSealErr, badHash=$badPartnerHashErr",
            )

            // 9.6 墓碑 Keystore 加密包装（tombstone_key_wrap_<hash> 零明文）& 仅传 spaceIdHash 反查主密钥（V112-P0-04 / P1-N2-03）
            val (tombByHashRes, tombByHashErr) = callV112(
                v112Ctrl,
                "markSpaceUnboundTombstone",
                mapOf("spaceIdHash" to lockSpaceHash, "recordedAtMs" to 1770009999000L),
            )
            val tombByHashMap = tombByHashRes as? Map<*, *>
            val tombPrefsAll = v112Ctx.getSharedPreferences("withyou_unbound_tombstones_v1", 0).getAll()
            val expectedRawUnbindKeyB64 = CoupleCryptoEngine.encodeBase64(
                com.withyou.couple_photo_prototype.LanSyncProtocolSpec.deriveUnbindTombstoneKey(masterBytes),
            )
            val tombPrefsDump = tombPrefsAll.values.joinToString("|") { it?.toString().orEmpty() }
            val (_, clearUnboundKeyErr) = callV112(
                v112Ctrl,
                "clearSpaceMasterKey",
                mapOf("spaceId" to lockSpaceId),
            )
            val (lockAfterUnbindRes, _) = callV112(v112Ctrl, "getExclusiveBindingLock")
            v112Ctrl.dispose()
            val reloadedCtrl = CoupleSyncChannelController(v112Ctx)
            val (_, rebindTombstonedErr) = callV112(
                reloadedCtrl,
                "storeSpaceMasterKey",
                mapOf("spaceId" to lockSpaceId, "spaceKeyB64" to masterB64),
            )
            val (bindFreshRes, bindFreshErr) = callV112(
                reloadedCtrl,
                "storeSpaceMasterKey",
                mapOf("spaceId" to "sp_v112_fresh_after_unbind", "spaceKeyB64" to CoupleCryptoEngine.encodeBase64(ByteArray(32) { 13 })),
            )
            reloadedCtrl.dispose()
            assertTrue(
                "markSpaceUnboundTombstone resolves master key by spaceIdHash, persists wrapped tombstone_key_wrap_<hash> with zero plaintext, releases lock after key clear & blocks old space rebind while allowing fresh space",
                tombByHashErr == null &&
                    tombByHashMap?.get("hasUnbindProofKey") == true &&
                    tombPrefsAll.containsKey("tombstone_key_wrap_$lockSpaceHash") &&
                    !tombPrefsAll.containsKey("tombstone_key_$lockSpaceHash") &&
                    !tombPrefsDump.contains(expectedRawUnbindKeyB64) &&
                    clearUnboundKeyErr == null &&
                    (lockAfterUnbindRes as? Map<*, *>)?.get("locked") == false &&
                    rebindTombstonedErr?.startsWith("EXCLUSIVE_BINDING_LOCKED:") == true &&
                    bindFreshErr == null &&
                    (bindFreshRes as? Map<*, *>)?.get("ok") == true,
                "tomb=$tombByHashMap, keys=${tombPrefsAll.keys}, clearErr=$clearUnboundKeyErr, lockAfter=$lockAfterUnbindRes, rebind=$rebindTombstonedErr, fresh=$bindFreshErr",
            )

            // 9.7 V11.0/V11.1 老升级设备硬件排他锁自动推导
            val legacySandbox = File(sandboxDir, "v112_legacy_lock_upgrade").apply { mkdirs() }
            val legacyCtx = Context(legacySandbox)
            val legacyCtrl = CoupleSyncChannelController(legacyCtx)
            val legacySpaceId = "sp_legacy_v110_couple"
            val legacySpaceHash = CoupleCryptoEngine.sha256Hex(legacySpaceId.toByteArray(StandardCharsets.UTF_8)).take(32)
            callV112(
                legacyCtrl,
                "storeSpaceMasterKey",
                mapOf("spaceId" to legacySpaceId, "spaceKeyB64" to CoupleCryptoEngine.encodeBase64(ByteArray(32) { 5 })),
            )
            legacyCtx.getSharedPreferences("withyou_couple_space_keys_v1", 0).edit()
                .remove("exclusive_binding_lock_space_id_hash")
                .remove("exclusive_binding_lock_partner_member_id_hash")
                .remove("exclusive_binding_lock_locked_at_ms")
                .commit()
            val (legacyLockRes, legacyLockErr) = callV112(legacyCtrl, "getExclusiveBindingLock")
            val legacyLockMap = legacyLockRes as? Map<*, *>
            val (_, legacySecondSpaceErr) = callV112(
                legacyCtrl,
                "storeSpaceMasterKey",
                mapOf("spaceId" to "sp_new_second_space", "spaceKeyB64" to CoupleCryptoEngine.encodeBase64(ByteArray(32) { 8 })),
            )
            legacyCtrl.dispose()
            assertTrue(
                "Legacy V11.0/V11.1 devices without explicit lock prefs auto-derive exclusive lock from sk_*_ct and block 2nd space binding",
                legacyLockErr == null &&
                    legacyLockMap?.get("locked") == true &&
                    legacyLockMap["spaceIdHash"] == legacySpaceHash &&
                    legacySecondSpaceErr?.startsWith("EXCLUSIVE_BINDING_LOCKED:") == true,
                "legacyLock=$legacyLockMap, secondSpaceErr=$legacySecondSpaceErr",
            )

            // 9.8 R1-D-01 / R1-S-11 / R1-S-12 / R1-S-19 / R1-S-04 原生安全基座源码与 ProGuard 守卫校验
            val mainSrc = File(repoRoot, "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MainActivity.kt").readText(StandardCharsets.UTF_8)
            val vaultSrc = File(repoRoot, "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/VaultSecurityController.kt").readText(StandardCharsets.UTF_8)
            val pgSrc = File(repoRoot, "android/app/proguard-rules.pro").readText(StandardCharsets.UTF_8)
            val syncCtrlSrc = File(repoRoot, "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelController.kt").readText(StandardCharsets.UTF_8)
            assertTrue(
                "Native security hardening anchors present: ProGuard Companion keeps, MainActivity waxEnvelope lifecycle, Vault transient FLAG_SECURE & EventChannel 32MiB cap",
                pgSrc.contains("VaultSecurityController\$**") &&
                    pgSrc.contains("LibraryStateDb\$**") &&
                    mainSrc.contains("waxEnvelopeInitialized") &&
                    mainSrc.contains("waxEnvelope.onHostResumed()") &&
                    mainSrc.contains("waxEnvelope.onHostPaused()") &&
                    mainSrc.contains("waxEnvelope.onHostWindowFocusGained()") &&
                    mainSrc.contains("waxEnvelope.onAppBackgrounded()") &&
                    vaultSrc.contains("\"acquireTransientScreenSecure\"") &&
                    vaultSrc.contains("\"releaseTransientScreenSecure\"") &&
                    vaultSrc.contains("ConcurrentHashMap<String, Int>()") &&
                    vaultSrc.contains("transientSecureTokens.isNotEmpty()") &&
                    syncCtrlSrc.contains("MAX_INFLIGHT_EVENT_BYTES"),
            )
            // R2-NS-06: BackupArchiveController 主线程入口不执行同步读盘/冷却预检
            val backupSrc = File(repoRoot, "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveController.kt").readText(StandardCharsets.UTF_8)
            assertTrue(
                "R2-NS-06 BackupArchiveController removes redundant main-thread header IO and throttle pre-checks from unlockInspectBackup & commitRestore",
                !backupSrc.contains("val initialFingerprint = resolveThrottleFingerprint") &&
                    !backupSrc.contains("val initialCommitFp ="),
            )
        }

        // =====================================================================
        // 10. R1-S-17 加密备份与火漆信封持久化错口令防爆破冷却（重选文件/重开会话/回拨挂钟/磁盘篡改 Fail-Closed）
        // =====================================================================
        run {
            val backupThrottleDir = File(sandboxDir, "r1_s17_backup_throttle").apply { mkdirs() }
            val headerA = Wye1CryptoStream.Wye1HeaderInfo(
                salt = ByteArray(16) { (it + 1).toByte() },
                baseNonce = ByteArray(12) { (it + 11).toByte() },
                keyCheckCiphertext = ByteArray(32) { (it + 21).toByte() },
            )
            val headerB = Wye1CryptoStream.Wye1HeaderInfo(
                salt = ByteArray(16) { (it + 51).toByte() },
                baseNonce = ByteArray(12) { (it + 61).toByte() },
                keyCheckCiphertext = ByteArray(32) { (it + 71).toByte() },
            )
            val fpA = BackupPassphraseThrottleStore.computeHeaderFingerprint(headerA)
            val fpB = BackupPassphraseThrottleStore.computeHeaderFingerprint(headerB)
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()

            val t0Wall = 1_770_000_100_000L
            val t0Mono = 500_000L
            val boot7 = 7
            val bFail1 = BackupPassphraseThrottleStore.recordFailure(backupThrottleDir, fpA, t0Wall, t0Mono, boot7)
            val bFail2 = BackupPassphraseThrottleStore.recordFailure(backupThrottleDir, fpA, t0Wall + 100L, t0Mono + 100L, boot7)
            val bFail3 = BackupPassphraseThrottleStore.recordFailure(backupThrottleDir, fpA, t0Wall + 200L, t0Mono + 200L, boot7)
            val bFail4 = BackupPassphraseThrottleStore.recordFailure(backupThrottleDir, fpA, t0Wall + 300L, t0Mono + 300L, boot7)
            // 模拟取消恢复并重选同一加密文件 / 重启 App（清空内存缓存）
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val remAfterReopen = BackupPassphraseThrottleStore.checkCooldownRemainingMs(
                backupThrottleDir,
                fpA,
                nowWallMs = t0Wall + 800L,
                nowMonoMs = t0Mono + 800L,
                currentBootCount = boot7,
            )
            // 再错 1 次（第 5 次）：按持久化失败次数递增至 4000ms，绝不归零
            val bFail5 = BackupPassphraseThrottleStore.recordFailure(backupThrottleDir, fpA, t0Wall + 3_000L, t0Mono + 3_000L, boot7)
            // 挂钟回拨攻击（同一 boot 周期内回拨 60 秒 & 跨 boot=8 重启回拨 60 秒）均不可绕过冷却
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val remSameBootRollback = BackupPassphraseThrottleStore.checkCooldownRemainingMs(
                backupThrottleDir,
                fpA,
                nowWallMs = t0Wall - 60_000L,
                nowMonoMs = t0Mono + 3_500L,
                currentBootCount = boot7,
            )
            val remRebootRollback = BackupPassphraseThrottleStore.checkCooldownRemainingMs(
                backupThrottleDir,
                fpA,
                nowWallMs = t0Wall - 60_000L,
                nowMonoMs = 1_000L,
                currentBootCount = boot7 + 1,
            )
            // 另一不同盐指纹文件 B 不受 A 冷却干扰
            val remOtherFile = BackupPassphraseThrottleStore.checkCooldownRemainingMs(
                backupThrottleDir,
                fpB,
                nowWallMs = t0Wall + 3_100L,
                nowMonoMs = t0Mono + 3_100L,
                currentBootCount = boot7,
            )
            // 篡改磁盘状态文件 1 字节 -> HMAC 验签失败立即 Fail-Closed 施加 >= 10s 惩罚冷却
            val backupStoreFile = File(backupThrottleDir, ".withyou_backup_passphrase_throttle_v1.dat")
            val rawBackupStoreBytes = backupStoreFile.readBytes()
            val tamperedBackupStoreBytes = rawBackupStoreBytes.copyOf().apply {
                this[3] = (this[3].toInt() xor 0x01).toByte()
            }
            backupStoreFile.writeBytes(tamperedBackupStoreBytes)
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val remAfterTamper = BackupPassphraseThrottleStore.checkCooldownRemainingMs(
                backupThrottleDir,
                fpA,
                nowWallMs = t0Wall + 1_000_000L,
                nowMonoMs = t0Mono + 1_000_000L,
                currentBootCount = boot7,
            )
            // 解锁成功后清除并重写合法 MAC，冷却归零
            BackupPassphraseThrottleStore.clearOnSuccess(backupThrottleDir, fpA)
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val remAfterSuccess = BackupPassphraseThrottleStore.checkCooldownRemainingMs(
                backupThrottleDir,
                fpA,
                nowWallMs = t0Wall + 1_000_100L,
                nowMonoMs = t0Mono + 1_000_100L,
                currentBootCount = boot7,
            )
            assertTrue(
                "R1-S-17 BackupPassphraseThrottleStore persists cooldown across session reopen/app restart, blocks clock rollback, fails closed on disk tamper, and clears on unlock success",
                fpA.length == 64 &&
                    fpB.length == 64 &&
                    fpA != fpB &&
                    bFail1 == 0L &&
                    bFail2 == 0L &&
                    bFail3 == 0L &&
                    bFail4 == 2_000L &&
                    remAfterReopen in 1_000L..2_000L &&
                    bFail5 == 4_000L &&
                    remSameBootRollback >= 3_500L &&
                    remRebootRollback >= 4_000L &&
                    remOtherFile == 0L &&
                    remAfterTamper >= 10_000L &&
                    remAfterSuccess == 0L,
                "fails=($bFail1,$bFail2,$bFail3,$bFail4,$bFail5), reopen=$remAfterReopen, sameBootRb=$remSameBootRollback, rebootRb=$remRebootRollback, other=$remOtherFile, tamper=$remAfterTamper, afterOk=$remAfterSuccess",
            )

            // 10.2 WaxPassphraseThrottleStore 同构全闭环红队校验
            val waxThrottleDir = File(sandboxDir, "r1_s17_wax_throttle").apply { mkdirs() }
            val waxHeaderA = WaxEnvelopeCrypto.EnvelopeHeaderInfo(
                salt = ByteArray(16) { (it + 3).toByte() },
                baseNonce = ByteArray(12) { (it + 13).toByte() },
                keyCheckCiphertext = ByteArray(32) { (it + 23).toByte() },
            )
            val waxHeaderB = WaxEnvelopeCrypto.EnvelopeHeaderInfo(
                salt = ByteArray(16) { (it + 93).toByte() },
                baseNonce = ByteArray(12) { (it + 103).toByte() },
                keyCheckCiphertext = ByteArray(32) { (it + 113).toByte() },
            )
            val waxFpA = WaxPassphraseThrottleStore.computeHeaderFingerprint(waxHeaderA)
            val waxFpB = WaxPassphraseThrottleStore.computeHeaderFingerprint(waxHeaderB)
            WaxPassphraseThrottleStore.clearInMemoryForTestsOnly()

            val wFail1 = WaxPassphraseThrottleStore.recordFailure(waxThrottleDir, waxFpA, t0Wall, t0Mono, boot7)
            val wFail2 = WaxPassphraseThrottleStore.recordFailure(waxThrottleDir, waxFpA, t0Wall + 100L, t0Mono + 100L, boot7)
            val wFail3 = WaxPassphraseThrottleStore.recordFailure(waxThrottleDir, waxFpA, t0Wall + 200L, t0Mono + 200L, boot7)
            val wFail4 = WaxPassphraseThrottleStore.recordFailure(waxThrottleDir, waxFpA, t0Wall + 300L, t0Mono + 300L, boot7)
            WaxPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val waxRemReopen = WaxPassphraseThrottleStore.checkCooldownRemainingMs(
                waxThrottleDir,
                waxFpA,
                nowWallMs = t0Wall + 600L,
                nowMonoMs = t0Mono + 600L,
                currentBootCount = boot7,
            )
            val wFail5 = WaxPassphraseThrottleStore.recordFailure(waxThrottleDir, waxFpA, t0Wall + 2_500L, t0Mono + 2_500L, boot7)
            WaxPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val waxRemRollback = WaxPassphraseThrottleStore.checkCooldownRemainingMs(
                waxThrottleDir,
                waxFpA,
                nowWallMs = t0Wall - 120_000L,
                nowMonoMs = t0Mono + 2_600L,
                currentBootCount = boot7,
            )
            val waxStoreFile = File(waxThrottleDir, ".withyou_wax_passphrase_throttle_v1.dat")
            val waxBytes = waxStoreFile.readBytes()
            waxBytes[waxBytes.lastIndex - 2] = (waxBytes[waxBytes.lastIndex - 2].toInt() xor 0x01).toByte()
            waxStoreFile.writeBytes(waxBytes)
            WaxPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val waxRemTamper = WaxPassphraseThrottleStore.checkCooldownRemainingMs(
                waxThrottleDir,
                waxFpA,
                nowWallMs = t0Wall + 1_000_000L,
                nowMonoMs = t0Mono + 1_000_000L,
                currentBootCount = boot7,
            )
            WaxPassphraseThrottleStore.clearOnSuccess(waxThrottleDir, waxFpA)
            WaxPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val waxRemAfterSuccess = WaxPassphraseThrottleStore.checkCooldownRemainingMs(
                waxThrottleDir,
                waxFpA,
                nowWallMs = t0Wall + 1_000_200L,
                nowMonoMs = t0Mono + 1_000_200L,
                currentBootCount = boot7,
            )
            assertTrue(
                "R1-S-17 WaxPassphraseThrottleStore persists cooldown by envelope header fingerprint, blocks reopen & rollback bypass, fails closed on tamper & clears on success",
                waxFpA.length == 64 &&
                    waxFpB.length == 64 &&
                    waxFpA != waxFpB &&
                    wFail1 == 0L &&
                    wFail2 == 0L &&
                    wFail3 == 0L &&
                    wFail4 == 2_000L &&
                    waxRemReopen in 1_000L..2_000L &&
                    wFail5 == 4_000L &&
                    waxRemRollback >= 3_900L &&
                    waxRemTamper >= 10_000L &&
                    waxRemAfterSuccess == 0L,
                "fails=($wFail1,$wFail2,$wFail3,$wFail4,$wFail5), reopen=$waxRemReopen, rb=$waxRemRollback, tamper=$waxRemTamper, afterOk=$waxRemAfterSuccess",
            )

            // 10.3 R2-NS-02: 显式签名后端头（V1|ks / V1|fb）、旧 V1 头兼容、Keystore 瞬态异常不误判篡改、真篡改 10s 惩罚落盘自愈消灭 Permanent DoS
            val healDir = File(sandboxDir, "r2_ns02_self_heal").apply { mkdirs() }
            val healWall0 = 1_770_005_000_000L
            val healMono0 = 900_000L
            val boot9 = 9
            // 1) Backup & Wax 均写入显式 V1|fb 头，篡改 1 字节触发 10s 惩罚并重写合法记录，4s 后倒计时推进，10s 后归零自愈
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            BackupPassphraseThrottleStore.recordFailure(healDir, fpA, healWall0, healMono0, boot9)
            val bFile = File(healDir, ".withyou_backup_passphrase_throttle_v1.dat")
            val bInitialHeader = bFile.readLines(StandardCharsets.UTF_8).firstOrNull().orEmpty()
            val bCorrupted = bFile.readBytes().also { it[it.lastIndex - 3] = (it[it.lastIndex - 3].toInt() xor 0xFF).toByte() }
            bFile.writeBytes(bCorrupted)
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val bTamperT0 = BackupPassphraseThrottleStore.checkCooldownRemainingMs(healDir, fpA, healWall0 + 1_000L, healMono0 + 1_000L, boot9)
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val bTamperT4 = BackupPassphraseThrottleStore.checkCooldownRemainingMs(healDir, fpA, healWall0 + 5_000L, healMono0 + 5_000L, boot9)
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val bTamperT11 = BackupPassphraseThrottleStore.checkCooldownRemainingMs(healDir, fpA, healWall0 + 12_000L, healMono0 + 12_000L, boot9)

            WaxPassphraseThrottleStore.clearInMemoryForTestsOnly()
            WaxPassphraseThrottleStore.recordFailure(healDir, waxFpA, healWall0, healMono0, boot9)
            val wFile = File(healDir, ".withyou_wax_passphrase_throttle_v1.dat")
            val wInitialHeader = wFile.readLines(StandardCharsets.UTF_8).firstOrNull().orEmpty()
            wFile.writeText("CORRUPT_TRUNCATED_BY_POWER_LOSS", StandardCharsets.UTF_8)
            WaxPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val wTamperT0 = WaxPassphraseThrottleStore.checkCooldownRemainingMs(healDir, waxFpA, healWall0 + 1_000L, healMono0 + 1_000L, boot9)
            WaxPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val wTamperT4 = WaxPassphraseThrottleStore.checkCooldownRemainingMs(healDir, waxFpA, healWall0 + 5_000L, healMono0 + 5_000L, boot9)
            WaxPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val wTamperT11 = WaxPassphraseThrottleStore.checkCooldownRemainingMs(healDir, waxFpA, healWall0 + 12_000L, healMono0 + 12_000L, boot9)

            // 2) 模拟 Keystore 后端 V1|ks：Keystore 瞬态不可用不切 fallback 误判篡改、不覆盖 V1|ks 原文件；恢复后验签通过；别名永久丢失才触发 10s 惩罚并自愈
            val ksDir = File(sandboxDir, "r2_ns02_ks_transient").apply { mkdirs() }
            val mockKsKey = javax.crypto.spec.SecretKeySpec(ByteArray(32) { (it * 7 + 3).toByte() }, "HmacSHA256")
            var ksHeaderWritten = ""
            var ksTransientRemNoCooldown = -1L
            var ksHeaderAfterTransient = ""
            var ksTransientRemActiveCooldown = -1L
            var ksRecoveredRem = -1L
            var ksMissingT0 = -1L
            var ksMissingT11 = -1L
            try {
                BackupPassphraseThrottleStore.keystoreLookupHookForTests = {
                    BackupPassphraseThrottleStore.KeystoreKeyLookup(
                        BackupPassphraseThrottleStore.KeystoreLookupStatus.AVAILABLE,
                        mockKsKey,
                    )
                }
                BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
                // 失败 1 次（无冷却），签发 V1|ks
                BackupPassphraseThrottleStore.recordFailure(ksDir, fpA, healWall0, healMono0, boot9)
                val ksFile = File(ksDir, ".withyou_backup_passphrase_throttle_v1.dat")
                ksHeaderWritten = ksFile.readLines(StandardCharsets.UTF_8).firstOrNull().orEmpty()
                // 模拟 AndroidKeyStore 瞬态 Binder/TEE 异常：绝不切 fallback 误判篡改导致 10s 锁死
                BackupPassphraseThrottleStore.keystoreLookupHookForTests = {
                    BackupPassphraseThrottleStore.KeystoreKeyLookup(
                        BackupPassphraseThrottleStore.KeystoreLookupStatus.TRANSIENT_UNAVAILABLE,
                        null,
                    )
                }
                BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
                ksTransientRemNoCooldown = BackupPassphraseThrottleStore.checkCooldownRemainingMs(ksDir, fpA, healWall0 + 500L, healMono0 + 500L, boot9)
                ksHeaderAfterTransient = ksFile.readLines(StandardCharsets.UTF_8).firstOrNull().orEmpty()
                // 恢复 Keystore，累计至 4 次失败触发 2000ms 冷却，再遇瞬态异常仍保留真实冷却（不放行、不放大成 10s 篡改死锁）
                BackupPassphraseThrottleStore.keystoreLookupHookForTests = {
                    BackupPassphraseThrottleStore.KeystoreKeyLookup(
                        BackupPassphraseThrottleStore.KeystoreLookupStatus.AVAILABLE,
                        mockKsKey,
                    )
                }
                BackupPassphraseThrottleStore.recordFailure(ksDir, fpA, healWall0 + 600L, healMono0 + 600L, boot9)
                BackupPassphraseThrottleStore.recordFailure(ksDir, fpA, healWall0 + 700L, healMono0 + 700L, boot9)
                BackupPassphraseThrottleStore.recordFailure(ksDir, fpA, healWall0 + 800L, healMono0 + 800L, boot9)
                BackupPassphraseThrottleStore.keystoreLookupHookForTests = {
                    BackupPassphraseThrottleStore.KeystoreKeyLookup(
                        BackupPassphraseThrottleStore.KeystoreLookupStatus.TRANSIENT_UNAVAILABLE,
                        null,
                    )
                }
                BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
                ksTransientRemActiveCooldown = BackupPassphraseThrottleStore.checkCooldownRemainingMs(ksDir, fpA, healWall0 + 1_300L, healMono0 + 1_300L, boot9)
                BackupPassphraseThrottleStore.keystoreLookupHookForTests = {
                    BackupPassphraseThrottleStore.KeystoreKeyLookup(
                        BackupPassphraseThrottleStore.KeystoreLookupStatus.AVAILABLE,
                        mockKsKey,
                    )
                }
                BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
                ksRecoveredRem = BackupPassphraseThrottleStore.checkCooldownRemainingMs(ksDir, fpA, healWall0 + 1_500L, healMono0 + 1_500L, boot9)
                // 模拟系统重置后 Keystore 别名永久丢失（KEY_MISSING）：触发 10s 惩罚并以可用后端重写自愈，10s 后归零
                BackupPassphraseThrottleStore.keystoreLookupHookForTests = {
                    BackupPassphraseThrottleStore.KeystoreKeyLookup(
                        BackupPassphraseThrottleStore.KeystoreLookupStatus.KEY_MISSING,
                        null,
                    )
                }
                BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
                ksMissingT0 = BackupPassphraseThrottleStore.checkCooldownRemainingMs(ksDir, fpA, healWall0 + 20_000L, healMono0 + 20_000L, boot9)
                BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
                ksMissingT11 = BackupPassphraseThrottleStore.checkCooldownRemainingMs(ksDir, fpA, healWall0 + 31_000L, healMono0 + 31_000L, boot9)
            } finally {
                BackupPassphraseThrottleStore.keystoreLookupHookForTests = null
            }

            // 3) 向下兼容旧 V1（无 ks/fb 标识）状态文件
            val legacyV1Dir = File(sandboxDir, "r2_ns02_legacy_v1").apply { mkdirs() }
            val legacySeed = ByteArray(32) { (it + 42).toByte() }
            File(legacyV1Dir, ".withyou_backup_throttle_seed.bin").writeBytes(legacySeed)
            val legacyBody = "V1\n$fpA|4|${healWall0 + 5_000L}|$healWall0|${healMono0 + 5_000L}|$boot9|5000\n"
            val legacyMac = javax.crypto.Mac.getInstance("HmacSHA256").run {
                init(javax.crypto.spec.SecretKeySpec(legacySeed, "HmacSHA256"))
                doFinal(legacyBody.toByteArray(StandardCharsets.UTF_8)).joinToString("") { "%02x".format(it) }
            }
            File(legacyV1Dir, ".withyou_backup_passphrase_throttle_v1.dat").writeText("${legacyBody}MAC|$legacyMac\n", StandardCharsets.UTF_8)
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val legacyV1Rem = BackupPassphraseThrottleStore.checkCooldownRemainingMs(legacyV1Dir, fpA, healWall0 + 2_000L, healMono0 + 2_000L, boot9)

            assertTrue(
                "R2-NS-02 persists V1|ks & V1|fb backend headers, stays backward-compatible with legacy V1, avoids false tamper on transient Keystore error, and self-heals tamper penalty to 0ms after 10s",
                bInitialHeader == "V1|fb" &&
                    bTamperT0 == 10_000L &&
                    bTamperT4 == 6_000L &&
                    bTamperT11 == 0L &&
                    wInitialHeader == "V1|fb" &&
                    wTamperT0 == 10_000L &&
                    wTamperT4 == 6_000L &&
                    wTamperT11 == 0L &&
                    ksHeaderWritten == "V1|ks" &&
                    ksTransientRemNoCooldown == 0L &&
                    ksHeaderAfterTransient == "V1|ks" &&
                    ksTransientRemActiveCooldown in 1_000L..2_000L &&
                    ksRecoveredRem in 1_000L..1_500L &&
                    ksMissingT0 == 10_000L &&
                    ksMissingT11 == 0L &&
                    legacyV1Rem == 3_000L,
                "b=($bInitialHeader,$bTamperT0,$bTamperT4,$bTamperT11), w=($wInitialHeader,$wTamperT0,$wTamperT4,$wTamperT11), ks=($ksHeaderWritten,$ksTransientRemNoCooldown,$ksHeaderAfterTransient,$ksTransientRemActiveCooldown,$ksRecoveredRem,$ksMissingT0,$ksMissingT11), legacy=$legacyV1Rem",
            )
        }

        println("ALL $passed V11.7 CORE NATIVE TESTS PASSED")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    $sandboxDir = Join-Path $temp 'sandbox'
    New-Item -ItemType Directory $sandboxDir | Out-Null

    $sources = @(
        $errorClassifierSource,
        $storageGateSource,
        $cryptoSource,
        $relationalDbSource,
        $thumbCacheSource,
        $hapticSource,
        $lanSource,
        $webDavSource,
        $channelSource
    ) + $splitSyncSources + @(
        $extractedQrSpecKt,
        $extractedThrottleStoresKt,
        $testKt
    ) + $stubFiles

    $compileClasspath = $stdlib + ';' + $zxingJar
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler `
        -Werror -jvm-target 17 -no-stdlib -no-reflect -classpath $compileClasspath -d $classesDir @sources
    if ($LASTEXITCODE -ne 0) {
        throw "Kotlin compilation failed with exit code $LASTEXITCODE"
    }

    & java -cp ($classesDir + ';' + $compileClasspath) V11CoreNativeTest $root $sandboxDir
    if ($LASTEXITCODE -ne 0) {
        throw "V11CoreNativeTest failed with exit code $LASTEXITCODE"
    }
} finally {
    if (Test-Path $temp) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
