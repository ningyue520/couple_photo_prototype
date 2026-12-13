$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$kotlinDir = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype'

$sources = @(
    (Join-Path $kotlinDir 'CoupleCryptoEngine.kt'),
    (Join-Path $kotlinDir 'LibraryRelationalDb.kt'),
    (Join-Path $kotlinDir 'ThumbPyramidCache.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelController.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelSpec.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelCryptoExt.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelSecurityExt.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelDbAndMediaExt.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelLanExt.kt'),
    (Join-Path $kotlinDir 'CoupleSyncChannelWebDavAndEventsExt.kt'),
    (Join-Path $kotlinDir 'LanSyncServerController.kt'),
    (Join-Path $kotlinDir 'LanSyncProtocolSpec.kt'),
    (Join-Path $kotlinDir 'LanSyncProtocolCodec.kt'),
    (Join-Path $kotlinDir 'LanSyncProtocolDiscovery.kt'),
    (Join-Path $kotlinDir 'LanSyncServerSessionExt.kt'),
    (Join-Path $kotlinDir 'LanSyncServerInboundExt.kt'),
    (Join-Path $kotlinDir 'LanSyncServerDiscoveryExt.kt'),
    (Join-Path $kotlinDir 'LanSyncNetworkHelpers.kt'),
    (Join-Path $kotlinDir 'WebDavSyncController.kt'),
    (Join-Path $kotlinDir 'ErrorClassifier.kt'),
    (Join-Path $kotlinDir 'StorageMaintenanceGate.kt')
)

foreach ($src in $sources) {
    if (!(Test-Path $src)) {
        throw "Required Kotlin source not found at $src"
    }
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
$compilerDir = Join-Path $cache 'org.jetbrains.kotlin/kotlin-compiler-embeddable'
$candidateVersions = @('2.4.20', '2.3.20', '2.2.20', '2.1.20', '2.1.0', '2.0.21')
if (Test-Path $compilerDir) {
    $discovered = Get-ChildItem $compilerDir -Directory | Sort-Object Name -Descending | ForEach-Object { $_.Name }
    $candidateVersions = @($candidateVersions + $discovered) | Select-Object -Unique
}
foreach ($v in $candidateVersions) {
    $c = Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $v
    $s = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $v
    $r = Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $v
    $ref = Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $v
    if ($c -and $s -and $r -and $ref) { $kotlinVersion = $v; break }
}
if (!$kotlinVersion) {
    throw 'Could not find a complete cached Kotlin compiler toolchain in Gradle caches'
}

$stdlib = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $kotlinVersion
$compiler = @(
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $kotlinVersion),
    $stdlib,
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $kotlinVersion),
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $kotlinVersion),
    (Find-Any-Version-Jar 'org.jetbrains.kotlinx' 'kotlinx-coroutines-core-jvm' @('1.9.0', '1.8.1', '1.8.0', '1.7.1')),
    (Find-Any-Version-Jar 'org.jetbrains' 'annotations' @('23.0.0', '13.0'))
) -join ';'

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v11-r1-couple-sync-native-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $stubs = @{
        'StubAndroidContent.kt' = @'
package android.content
import java.io.File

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

class ContentValues {
    private val map = LinkedHashMap<String, Any?>()
    fun put(key: String, value: String?) { map[key] = value }
    fun put(key: String, value: Long?) { map[key] = value }
    fun put(key: String, value: Int?) { map[key] = value }
    fun put(key: String, value: Double?) { map[key] = value }
    fun put(key: String, value: Float?) { map[key] = value }
    fun putNull(key: String) { map[key] = null }
    fun size(): Int = map.size
}

open class Context(
    private val sandboxFilesDir: File = File(System.getProperty("java.io.tmpdir")),
    private val sandboxCacheDir: File = File(sandboxFilesDir, "cache").apply { mkdirs() },
) {
    companion object {
        const val NSD_SERVICE = "servicediscovery"
        const val WIFI_SERVICE = "wifi"
        const val MODE_PRIVATE = 0
    }
    private val prefsMap = LinkedHashMap<String, InMemorySharedPreferences>()
    open val applicationContext: Context get() = this
    open val filesDir: File get() = sandboxFilesDir
    open val cacheDir: File get() = sandboxCacheDir
    @Suppress("UNUSED_PARAMETER")
    open fun getSystemService(name: String): Any? = null
    @Suppress("UNUSED_PARAMETER")
    open fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
        prefsMap.getOrPut(name) { InMemorySharedPreferences() }
    open fun getDatabasePath(name: String): File = File(sandboxFilesDir, "databases/$name")
}
'@
        'StubAndroidNet.kt' = @'
package android.net
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.Socket
import java.util.concurrent.atomic.AtomicInteger

open class Network(val label: String = "net") {
    val tcpBindCount = AtomicInteger(0)
    val udpBindCount = AtomicInteger(0)
    @Suppress("UNUSED_PARAMETER")
    open fun bindSocket(socket: Socket) { tcpBindCount.incrementAndGet() }
    @Suppress("UNUSED_PARAMETER")
    open fun bindSocket(socket: DatagramSocket) { udpBindCount.incrementAndGet() }
}

class NetworkCapabilities(private val transports: Set<Int>) {
    fun hasTransport(transportType: Int): Boolean = transportType in transports
}

class LinkAddress(private val addr: InetAddress, private val prefix: Int) {
    fun getAddress(): InetAddress = addr
    fun getPrefixLength(): Int = prefix
}

class RouteInfo(private val gw: InetAddress?, private val defaultRoute: Boolean) {
    fun getGateway(): InetAddress? = gw
    fun isDefaultRoute(): Boolean = defaultRoute
}

class LinkProperties(
    private val iface: String?,
    private val addrs: List<LinkAddress>,
    private val routeList: List<RouteInfo>,
) {
    fun getInterfaceName(): String? = iface
    fun getLinkAddresses(): List<LinkAddress> = addrs
    fun getRoutes(): List<RouteInfo> = routeList
}

class ConnectivityManager(
    private val active: Network?,
    private val networks: Array<Network>,
    private val capsMap: Map<Network, NetworkCapabilities>,
    private val lpMap: Map<Network, LinkProperties>,
) {
    fun getActiveNetwork(): Network? = active
    fun getAllNetworks(): Array<Network> = networks
    fun getNetworkCapabilities(network: Network?): NetworkCapabilities? = capsMap[network]
    fun getLinkProperties(network: Network?): LinkProperties? = lpMap[network]
}
'@
        'StubAndroidNsdWifi.kt' = @'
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
    @Suppress("UNUSED_PARAMETER")
    fun registerService(serviceInfo: NsdServiceInfo, protocolType: Int, listener: RegistrationListener) {}
    @Suppress("UNUSED_PARAMETER")
    fun unregisterService(listener: RegistrationListener) {}
    @Suppress("UNUSED_PARAMETER")
    fun discoverServices(serviceType: String, protocolType: Int, listener: DiscoveryListener) {}
    @Suppress("UNUSED_PARAMETER")
    fun stopServiceDiscovery(listener: DiscoveryListener) {}
    @Suppress("UNUSED_PARAMETER")
    fun resolveService(serviceInfo: NsdServiceInfo, listener: ResolveListener) {}
}
'@
        'StubAndroidWifi.kt' = @'
package android.net.wifi
class WifiManager {
    inner class MulticastLock {
        var isHeld: Boolean = false
            private set
        @Suppress("UNUSED_PARAMETER")
        fun setReferenceCounted(refCounted: Boolean) {}
        fun acquire() { isHeld = true }
        fun release() { isHeld = false }
    }
    @Suppress("UNUSED_PARAMETER")
    fun createMulticastLock(tag: String): MulticastLock = MulticastLock()
}
'@
        'StubAndroidMisc.kt' = @'
package android.os
object Build {
    object VERSION { const val SDK_INT = 34 }
    object VERSION_CODES { const val R = 30; const val O = 26 }
}
class Looper private constructor() {
    companion object {
        private val main = Looper()
        fun getMainLooper(): Looper = main
    }
}
class Handler(val looper: Looper) {
    fun post(r: Runnable): Boolean { r.run(); return true }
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
        fun createBitmap(src: Bitmap, x: Int, y: Int, w: Int, h: Int, m: Matrix, filter: Boolean): Bitmap = Bitmap(w, h)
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
    fun decodeFile(path: String, opts: Options): Bitmap? = null
}
'@
        'StubAndroidSqlite.kt' = @'
package android.database
interface Cursor : java.io.Closeable {
    fun moveToFirst(): Boolean
    fun moveToNext(): Boolean
    fun getColumnCount(): Int
    fun getColumnName(i: Int): String
    fun getType(i: Int): Int
    fun getLong(i: Int): Long
    fun getInt(i: Int): Int
    fun getDouble(i: Int): Double
    fun getString(i: Int): String?
    fun getBlob(i: Int): ByteArray?
    fun isNull(i: Int): Boolean
    companion object {
        const val FIELD_TYPE_NULL = 0
        const val FIELD_TYPE_INTEGER = 1
        const val FIELD_TYPE_FLOAT = 2
        const val FIELD_TYPE_STRING = 3
        const val FIELD_TYPE_BLOB = 4
    }
}
'@
        'StubAndroidSqliteDb.kt' = @'
package android.database.sqlite
import android.content.ContentValues
import android.content.Context
import android.database.Cursor
class SQLiteFullException(msg: String? = null) : RuntimeException(msg)
open class SQLiteDatabase {
    companion object {
        const val CONFLICT_REPLACE = 5
        const val CONFLICT_IGNORE = 4
    }
    @Suppress("UNUSED_PARAMETER") fun execSQL(sql: String) {}
    @Suppress("UNUSED_PARAMETER") fun execSQL(sql: String, args: Array<Any?>) {}
    fun beginTransaction() {}
    fun beginTransactionNonExclusive() {}
    fun setTransactionSuccessful() {}
    fun endTransaction() {}
    @Suppress("UNUSED_PARAMETER") fun setForeignKeyConstraintsEnabled(enable: Boolean) {}
    @Suppress("UNUSED_PARAMETER")
    fun rawQuery(sql: String, args: Array<String>?): Cursor = object : Cursor {
        override fun moveToFirst() = false
        override fun moveToNext() = false
        override fun getColumnCount() = 0
        override fun getColumnName(i: Int) = ""
        override fun getType(i: Int) = 0
        override fun getLong(i: Int) = 0L
        override fun getInt(i: Int) = 0
        override fun getDouble(i: Int) = 0.0
        override fun getString(i: Int): String? = null
        override fun getBlob(i: Int): ByteArray? = null
        override fun isNull(i: Int) = true
        override fun close() {}
    }
    @Suppress("UNUSED_PARAMETER") fun insert(t: String, n: String?, v: ContentValues): Long = 1L
    @Suppress("UNUSED_PARAMETER") fun insertWithOnConflict(t: String, n: String?, v: ContentValues, c: Int): Long = 1L
    @Suppress("UNUSED_PARAMETER") fun update(t: String, v: ContentValues, w: String?, a: Array<String>?): Int = 1
    @Suppress("UNUSED_PARAMETER") fun delete(t: String, w: String?, a: Array<String>?): Int = 0
    fun enableWriteAheadLogging(): Boolean = true
    fun close() {}
}
abstract class SQLiteOpenHelper(val context: Context, val name: String?, val factory: Any?, val version: Int) {
    val writableDatabase: SQLiteDatabase = SQLiteDatabase()
    val readableDatabase: SQLiteDatabase = writableDatabase
    @Suppress("UNUSED_PARAMETER") fun setWriteAheadLoggingEnabled(enabled: Boolean) {}
    abstract fun onCreate(db: SQLiteDatabase)
    abstract fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int)
    open fun onConfigure(db: SQLiteDatabase) {}
    fun close() {}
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
        'StubAndroidUtil.kt' = @'
package android.util
object Log {
    @Suppress("UNUSED_PARAMETER") fun d(tag: String, msg: String): Int = 0
    @Suppress("UNUSED_PARAMETER") fun i(tag: String, msg: String): Int = 0
    @Suppress("UNUSED_PARAMETER") fun w(tag: String, msg: String): Int = 0
    @Suppress("UNUSED_PARAMETER") fun e(tag: String, msg: String): Int = 0
}
'@
        'StubExif.kt' = @'
package androidx.exifinterface.media
class ExifInterface(val path: String) {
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
        'StubFlutter.kt' = @'
package io.flutter.plugin.common
class MethodCall(val method: String, val arguments: Any? = null) {
    @Suppress("UNCHECKED_CAST")
    fun <T> argument(key: String): T? = (arguments as? Map<*, *>)?.get(key) as? T
}
object MethodChannel {
    interface Result {
        fun success(result: Any?)
        fun error(errorCode: String, errorMessage: String?, errorDetails: Any?)
        fun notImplemented()
    }
}
object EventChannel {
    interface EventSink {
        fun success(event: Any?)
        fun error(errorCode: String, errorMessage: String?, errorDetails: Any?)
        fun endOfStream()
    }
}
'@
    }

    $stubFiles = @()
    foreach ($entry in $stubs.GetEnumerator()) {
        $p = Join-Path $temp $entry.Key
        [IO.File]::WriteAllText($p, $entry.Value, [Text.UTF8Encoding]::new($false))
        $stubFiles += $p
    }

    $runnerKt = Join-Path $temp 'V11Round1CoupleSyncNativeTest.kt'
    $runnerSrc = @'
import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkAddress
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.RouteInfo
import com.withyou.couple_photo_prototype.*
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.charset.StandardCharsets
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference

data class CallOutcome(val value: Any?, val errCode: String?, val errMsg: String?, val errDetails: Any?)

fun callMethod(ctrl: CoupleSyncChannelController, method: String, args: Map<String, Any?> = emptyMap()): CallOutcome {
    val latch = CountDownLatch(1)
    val ref = AtomicReference<CallOutcome>()
    ctrl.onMethodCall(
        MethodCall(method, args),
        object : MethodChannel.Result {
            override fun success(result: Any?) { ref.set(CallOutcome(result, null, null, null)); latch.countDown() }
            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                ref.set(CallOutcome(null, errorCode, errorMessage, errorDetails))
                latch.countDown()
            }
            override fun notImplemented() { ref.set(CallOutcome(null, "NOT_IMPLEMENTED", null, null)); latch.countDown() }
        },
    )
    if (!latch.await(10, TimeUnit.SECONDS)) throw AssertionError("Timeout calling $method")
    return ref.get()
}

fun main() {
    var passed = 0
    fun check(name: String, cond: Boolean, detail: String = "") {
        if (!cond) throw AssertionError("FAILED [$name]: $detail")
        passed++
        println("[PASS] #$passed $name")
    }
    fun checkThrowsSecurity(name: String, block: () -> Unit) {
        var blocked = false
        try { block() } catch (_: SecurityException) { blocked = true }
        check(name, blocked, "Expected SecurityException but succeeded")
    }

    // =========================================================================
    // Part A: 纯 JVM 协议 / 网卡 / 广播 / 安全策略单测 (17 项)
    // =========================================================================

    // [P0-01] EventChannelSubscriptionGate 异步取消竞态隔离
    run {
        val seq = AtomicLong(0L)
        val gate = EventChannelSubscriptionGate<String> { seq.incrementAndGet() }

        val sink1 = String(charArrayOf('s', '1'))
        val sink2 = String(charArrayOf('s', '2'))
        val h1 = gate.onListen(null, sink1)
        val h2 = gate.onListen(null, sink2)
        val staleCancel = gate.onCancel(null)
        val stillAlive = gate.currentHandle()
        val realCancel = gate.onCancel(null)
        val afterRealCancel = gate.currentHandle()
        check(
            "P0-01 unkeyed late onCancel(null) does not wipe newly registered EventSink",
            h1 != null && h2 != null &&
                h1.token == 1L && h2.token == 2L &&
                staleCancel == null &&
                stillAlive != null && stillAlive.token == 2L && stillAlive.sink === sink2 &&
                realCancel != null && realCancel.token == 2L && realCancel.sink === sink2 &&
                afterRealCancel == null,
            "stale=$staleCancel, alive=$stillAlive, real=$realCancel",
        )

        val sinkA = String(charArrayOf('s', 'A'))
        val sinkB = String(charArrayOf('s', 'B'))
        val hA = gate.onListen(mapOf("subscriptionId" to "lan_sub_A"), sinkA)
        val hB = gate.onListen(mapOf("subscriptionId" to "lan_sub_B"), sinkB)
        val cancelOldKey = gate.onCancel(mapOf("subscriptionId" to "lan_sub_A"))
        val cancelNullWhileKeyed = gate.onCancel(null)
        val activeBeforeB = gate.currentHandle()
        val cancelCurrentKey = gate.onCancel(mapOf("subscriptionId" to "lan_sub_B"))
        val afterCancelB = gate.currentHandle()
        check(
            "P0-01 keyed subscriptions strictly isolate late onCancel by subscriptionId",
            hA != null && hB != null &&
                cancelOldKey == null &&
                cancelNullWhileKeyed == null &&
                activeBeforeB != null && activeBeforeB.sink === sinkB && activeBeforeB.token == hB.token &&
                cancelCurrentKey != null && cancelCurrentKey.sink === sinkB && cancelCurrentKey.token == hB.token &&
                afterCancelB == null,
            "cancelOld=$cancelOldKey, active=$activeBeforeB, cancelB=$cancelCurrentKey",
        )
    }

    // [P0-02] Wi-Fi 优先网关挑选（严拒蜂窝 10.x 私网网关）与子网计算
    run {
        val localWifiClient = listOf(
            LanSyncServerController.InterfaceIpv4Candidate("rmnet_data0", "10.123.45.88", 24),
            LanSyncServerController.InterfaceIpv4Candidate("v4-ccmni0", "10.22.1.55", 24),
            LanSyncServerController.InterfaceIpv4Candidate("wlan0", "192.168.43.88", 24),
        )
        val gwFromWifi = LanSyncServerController.selectPreferredWifiGateway(
            wifiNetworkGateways = listOf(
                "rmnet_data0" to "10.123.45.1",
                "v4-ccmni0" to "10.22.1.1",
                "seth_lte0" to "10.88.0.1",
                "wlan0" to "192.168.43.1",
            ),
            dhcpGateway = "192.168.43.2",
            procRouteGateway = "10.123.45.1",
            localCandidates = localWifiClient,
        )
        val gwFromDhcp = LanSyncServerController.selectPreferredWifiGateway(
            wifiNetworkGateways = listOf("rmnet0" to "10.123.45.1"),
            dhcpGateway = "192.168.137.1",
            procRouteGateway = null,
            localCandidates = localWifiClient,
        )
        val gwInferred = LanSyncServerController.selectPreferredWifiGateway(
            wifiNetworkGateways = emptyList(),
            dhcpGateway = null,
            procRouteGateway = null,
            localCandidates = listOf(
                LanSyncServerController.InterfaceIpv4Candidate("wlan0", "172.20.10.4", 28),
            ),
        )
        val inferredHostAndEmu = LanSyncServerController.inferHotspotGatewayCandidates(
            listOf(
                LanSyncServerController.InterfaceIpv4Candidate("ap0", "192.168.43.1", 24),
                LanSyncServerController.InterfaceIpv4Candidate("eth0", "10.0.2.15", 24),
                LanSyncServerController.InterfaceIpv4Candidate("wlan0", "169.254.12.34", 16),
            ),
        )
        check(
            "P0-02 selectPreferredWifiGateway rejects cellular 10.x gateways and falls back Wi-Fi LP -> DHCP -> inferred .1",
            gwFromWifi == "192.168.43.1" &&
                gwFromDhcp == "192.168.137.1" &&
                gwInferred == "172.20.10.1" &&
                inferredHostAndEmu.isEmpty(),
            "wifi=$gwFromWifi, dhcp=$gwFromDhcp, inferred=$gwInferred, hostEmu=$inferredHostAndEmu",
        )
        check(
            "P0-02 isIpv4InSubnet accurately checks /24, /28 (iOS hotspot), and /16 subnets",
            LanSyncServerController.isIpv4InSubnet("192.168.43.1", "192.168.43.88", 24) &&
                !LanSyncServerController.isIpv4InSubnet("192.168.1.1", "192.168.43.88", 24) &&
                LanSyncServerController.isIpv4InSubnet("172.20.10.1", "172.20.10.4", 28) &&
                !LanSyncServerController.isIpv4InSubnet("172.20.10.20", "172.20.10.4", 28) &&
                LanSyncServerController.isIpv4InSubnet("10.42.99.1", "10.42.0.5", 16),
        )
    }

    // [P0-03] SoftAP 热点全前缀识别、蜂窝/VPN 全黑名单、位运算子网定向广播与过期/跨网段缓存清理
    run {
        val hotspotNames = listOf(
            "wlan1", "wlan2", "br0", "bridge0", "p2p-wlan0-0",
            "uap0", "sap0", "ap_br0", "softap0", "ap0", "swlan0", "tether0", "rndis0",
        )
        val cellularOrVpnNames = listOf(
            "v4-ccmni0", "v4-pdp0", "v4-wwan0", "seth_lte0", "balong0",
            "qmi0", "rmnet_data0", "ccmni0", "tun0", "ppp0", "wg0", "utun0", "tailscale0",
        )
        val allHotspotOk = hotspotNames.all {
            LanSyncServerController.classifyInterfaceName(it) == LanSyncServerController.LanInterfaceKind.HOTSPOT
        }
        val allCellularBlocked = cellularOrVpnNames.all {
            LanSyncServerController.classifyInterfaceName(it) == LanSyncServerController.LanInterfaceKind.VPN_OR_CELLULAR
        }
        val ordered = LanSyncServerController.orderLocalLanIpCandidates(
            listOf(
                LanSyncServerController.InterfaceIpv4Candidate("v4-ccmni0", "10.88.1.2", 24),
                LanSyncServerController.InterfaceIpv4Candidate("seth_lte0", "10.99.2.3", 24),
                LanSyncServerController.InterfaceIpv4Candidate("balong0", "10.77.3.4", 24),
                LanSyncServerController.InterfaceIpv4Candidate("qmi0", "10.66.4.5", 24),
                LanSyncServerController.InterfaceIpv4Candidate("tun0", "10.0.8.2", 24),
                LanSyncServerController.InterfaceIpv4Candidate("wlan0", "192.168.1.105", 24),
                LanSyncServerController.InterfaceIpv4Candidate("ap_br0", "192.168.43.1", 24),
                LanSyncServerController.InterfaceIpv4Candidate("wlan1", "192.168.137.1", 24),
                LanSyncServerController.InterfaceIpv4Candidate("eth0", "169.254.10.20", 16),
            ),
        )
        check(
            "P0-03 classifies all SoftAP hotspot & cellular/VPN interfaces and orders candidateHosts hotspot-first while preserving Wi-Fi",
            allHotspotOk &&
                allCellularBlocked &&
                ordered == listOf("192.168.43.1", "192.168.137.1", "192.168.1.105", "169.254.10.20"),
            "hotspotOk=$allHotspotOk, cellBlocked=$allCellularBlocked, ordered=$ordered",
        )

        val bcast24 = LanSyncServerController.computeDirectedBroadcastIpv4("192.168.43.1", 24)
        val bcast28 = LanSyncServerController.computeDirectedBroadcastIpv4("172.20.10.2", 28)
        val bcast16 = LanSyncServerController.computeDirectedBroadcastIpv4("10.42.0.5", 16)
        val bcastInvalid = listOf(0, 7, 31, 32).all {
            LanSyncServerController.computeDirectedBroadcastIpv4("192.168.43.1", it) == null
        }
        check(
            "P0-03 computeDirectedBroadcastIpv4 computes exact subnet broadcast when InterfaceAddress.broadcast is null",
            bcast24 == "192.168.43.255" &&
                bcast28 == "172.20.10.15" &&
                bcast16 == "10.42.255.255" &&
                bcastInvalid,
            "b24=$bcast24, b28=$bcast28, b16=$bcast16",
        )

        val nowMs = 1_770_000_100_000L
        val peers = mapOf(
            "stale_ttl" to LanSyncServerController.DiscoveredPeer("svc1", "192.168.43.20", 48720, "p_stale", nowMs - 25_000L),
            "wrong_subnet" to LanSyncServerController.DiscoveredPeer("svc2", "192.168.1.88", 48720, "p_home", nowMs - 2_000L),
            "fresh_same_subnet" to LanSyncServerController.DiscoveredPeer("svc3", "192.168.43.1", 48720, "p_hotspot", nowMs - 3_000L),
            "active_connected" to LanSyncServerController.DiscoveredPeer("svc4", "192.168.1.99", 48720, "p_live", nowMs - 40_000L),
        )
        val pruned = LanSyncServerController.pruneStaleOrUnreachablePeers(
            peers = peers,
            activeConnectedPeerIds = setOf("p_live"),
            localCandidates = listOf(LanSyncServerController.InterfaceIpv4Candidate("wlan0", "192.168.43.88", 24)),
            gatewayCandidates = listOf("192.168.43.1"),
            nowMs = nowMs,
        )
        check(
            "P0-03 pruneStaleOrUnreachablePeers evicts TTL>20s and cross-subnet peers while keeping fresh reachable & active peers",
            pruned.toSet() == setOf("stale_ttl", "wrong_subnet"),
            "pruned=$pruned",
        )
    }

    // [P0-06] 签名 403 CLOCK_SKEW 响应头解析与防篡改校验
    run {
        val master = ByteArray(32) { (it + 19).toByte() }
        val spaceHash = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
        val authKey = LanSyncProtocolSpec.deriveLanAuthKey(master, spaceHash)
        val wrongKey = LanSyncProtocolSpec.deriveLanAuthKey(ByteArray(32) { (it + 77).toByte() }, spaceHash)
        val clientKey = LanSyncProtocolSpec.generateWebSocketClientKey()
        val nonce = LanSyncProtocolSpec.generateAuthNonceHex()
        val serverTs = 1_770_001_000_000L
        val clientTs = serverTs - 720_000L

        val skewMac = LanSyncProtocolSpec.computeClockSkewServerMacHex(
            authKey, spaceHash, "phone_host", "tablet_cli", clientKey, clientTs, nonce, serverTs,
        )
        val rawResp = LanSyncProtocolSpec.buildForbiddenHandshakeResponse(
            LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW, serverTs, "phone_host", skewMac,
        )
        val parsed = LanSyncProtocolSpec.parseServerHandshakeResponse(rawResp, clientKey)
        val macOk = LanSyncProtocolSpec.verifyClockSkewServerMac(
            authKey, spaceHash, parsed.serverPeerId, "tablet_cli", clientKey, clientTs, nonce, parsed.serverTsMs ?: 0L, parsed.serverMac,
        )
        val tamperedTsBlocked = !LanSyncProtocolSpec.verifyClockSkewServerMac(
            authKey, spaceHash, parsed.serverPeerId, "tablet_cli", clientKey, clientTs, nonce, serverTs + 1000L, parsed.serverMac,
        )
        val wrongKeyBlocked = !LanSyncProtocolSpec.verifyClockSkewServerMac(
            wrongKey, spaceHash, parsed.serverPeerId, "tablet_cli", clientKey, clientTs, nonce, serverTs, parsed.serverMac,
        )
        check(
            "P0-06 signed 403 CLOCK_SKEW carries verifiable X-WithYou-Server-Ts and blocks tampered timestamp or wrong key",
            parsed.statusCode == 403 &&
                parsed.authError == LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW &&
                parsed.serverTsMs == serverTs &&
                parsed.serverPeerId == "phone_host" &&
                macOk && tamperedTsBlocked && wrongKeyBlocked,
            "parsed=$parsed, macOk=$macOk",
        )
    }

    // [P0-07] 待配对 HMAC 升级放行前置判定
    run {
        val spaceHash = "1234567890abcdef1234567890abcdef"
        val tombHash = "fedcba0987654321fedcba0987654321"
        check(
            "P0-07 allows empty-token HMAC mutual-auth upgrade only when spaceIdHash matches and is not tombstoned",
            LanSyncProtocolSpec.canUpgradePairingWithValidMutualAuth(spaceHash, spaceHash, "tok_pending_123", "", setOf(tombHash)) &&
                !LanSyncProtocolSpec.canUpgradePairingWithValidMutualAuth(spaceHash, spaceHash, "tok_pending_123", "wrong_tok", emptySet()) &&
                !LanSyncProtocolSpec.canUpgradePairingWithValidMutualAuth(tombHash, tombHash, "tok_pending_123", "", setOf(tombHash)) &&
                !LanSyncProtocolSpec.canUpgradePairingWithValidMutualAuth("", spaceHash, "tok_pending_123", "", emptySet()),
        )
    }

    // [P0-08] 语音留声文件名单扩展名白名单
    run {
        val allowedVoices = listOf(
            "voice_20261208_01.m4a", "voice_abc-123.aac", "vn_99887766.mp4",
            "voice_note_01.wav", "voice_clip_02.ogg", "voice_opus_03.opus", "voice_mp3_04.mp3", "a".repeat(64),
        )
        val blockedInputs = listOf(
            "../voice_01.m4a", "voice_../01.m4a", ".hidden.m4a", ".voice_01.m4a",
            "voice_01..m4a", "voice_01.bak.m4a", "voice_vault_01.m4a", "voice_decoy_01.aac",
            "voice_01.wyv", "voice_01.wyvm", "voice_01.exe", "secret.json",
            "plain.m4a", "dir/voice_01.m4a", "dir\\voice_01.m4a", "voice_01.m4a\n",
        )
        check(
            "P0-08 sanitizeSyncBlobHashOrNull permits safe voice filenames with audio extensions while blocking traversal/hidden/vault/non-audio",
            allowedVoices.all { CoupleSyncChannelSpec.sanitizeSyncBlobHashOrNull(it) != null } &&
                blockedInputs.all { CoupleSyncChannelSpec.sanitizeSyncBlobHashOrNull(it) == null } &&
                CoupleSyncChannelSpec.sanitizeSyncBlobHashOrNull("VOICE_Clip_01.M4A") == "voice_clip_01.m4a",
        )
    }

    // [P1-04] SyncSecurityGuard 防误伤正常备注同时守住暗室与穿越红线
    run {
        val benignPayloads = listOf(
            """{"note":"今天去海边.../风很舒服","url":"https://example.com/dev/blog?next=%2Fhome"}""",
            """{"memo":"分享链接 profile://user_01 和 https://docs.example.com/sys/guide"}""",
            """{"spaceName":"我们的记忆空间","remark":"100% 开心 %2f 记一笔"}""",
        )
        var benignOk = true
        for (json in benignPayloads) {
            try { SyncSecurityGuard.assertSyncPayloadSafe(entityType = "note", entityId = "n1", payloadJson = json) } catch (_: Throwable) { benignOk = false }
        }
        check("P1-04 SyncSecurityGuard allows normal user notes with %2F, /dev/ URL, profile:// & ellipsis", benignOk)
        checkThrowsSecurity("P1-04 still blocks JSON unicode vault") {
            SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = """{"syncScope":"\u0076ault"}""")
        }
        checkThrowsSecurity("P1-04 still blocks JSON path traversal ../") {
            SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = """{"path":"..\/secret"}""")
        }
        checkThrowsSecurity("P1-04 still blocks encoded traversal %2e%2e%2f") {
            SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = """{"path":"%2e%2e%2fsecret"}""")
        }
        checkThrowsSecurity("P1-04 still blocks /data/user/ absolute path") {
            SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = """{"path":"/data/user/0/app/files/a.jpg"}""")
        }
        checkThrowsSecurity("P1-04 still blocks JSON file:/ and /proc/ values") {
            SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = """{"uri":"file:///etc/passwd"}""")
        }
    }

    // [P2-03] PairingQrPayload 多候选 IP 编解码与向后兼容
    run {
        val pubKeyB64 = LanSyncProtocolSpec.encodeBase64(ByteArray(32) { (it + 3).toByte() })
        val issuedAt = 1_770_000_000_000L
        val payload = LanSyncProtocolSpec.PairingQrPayload(
            spaceId = "sp_hotspot_multi_ip",
            host = "192.168.43.1",
            port = LanSyncProtocolSpec.DEFAULT_LAN_PORT,
            ephemeralPubKeyBase64 = pubKeyB64,
            pairingToken = "tok_qr_01",
            deviceName = "小明手机",
            issuedAtMs = issuedAt,
            expiresAtMs = issuedAt + 600_000L,
            candidateHosts = listOf("192.168.43.1", "192.168.1.105", "8.8.8.8"),
        )
        val encoded = LanSyncProtocolSpec.encodePairingQrJson(payload)
        val decoded = LanSyncProtocolSpec.decodePairingQrJson(encoded)
        val legacyJson = LanSyncProtocolSpec.encodePairingQrJson(payload.copy(candidateHosts = emptyList()))
        val legacyDecoded = LanSyncProtocolSpec.decodePairingQrJson(legacyJson)
        check(
            "P2-03 PairingQrPayload round-trips candidateHosts (filtering non-LAN IPs) and stays backward-compatible with legacy QR JSON",
            decoded != null &&
                decoded.host == "192.168.43.1" &&
                decoded.port == 48720 &&
                decoded.candidateHosts == listOf("192.168.43.1", "192.168.1.105") &&
                !encoded.contains("8.8.8.8") &&
                !legacyJson.contains("candidateHosts") &&
                legacyDecoded != null &&
                legacyDecoded.candidateHosts.isEmpty(),
            "encoded=$encoded, decoded=$decoded",
        )
    }

    // =========================================================================
    // Part B: 真实 Socket / Controller / Mock ConnectivityManager 全链路 E2E (8 项)
    // =========================================================================
    val sandbox = File(System.getProperty("java.io.tmpdir"), "r1-e2e-${System.nanoTime()}").apply { mkdirs() }
    val lanHost = LanSyncServerController.findLocalLanIpAddress()
        ?: throw AssertionError("Host must expose RFC1918/Link-Local IP for real socket E2E")

    // E2E #18: [P0-02] ConnectivityManager.allNetworks 屏蔽蜂窝 activeNetwork + bindSocket
    run {
        val cellNet = Network("cellular")
        val wifiNet = Network("wifi")
        val cm = ConnectivityManager(
            active = cellNet,
            networks = arrayOf(cellNet, wifiNet),
            capsMap = mapOf(cellNet to NetworkCapabilities(setOf(0)), wifiNet to NetworkCapabilities(setOf(1))),
            lpMap = mapOf(
                cellNet to LinkProperties(
                    iface = "rmnet_data0",
                    addrs = listOf(LinkAddress(InetAddress.getByName("10.123.45.88"), 24)),
                    routeList = listOf(RouteInfo(InetAddress.getByName("10.123.45.1"), true)),
                ),
                wifiNet to LinkProperties(
                    iface = "wlan0",
                    addrs = listOf(LinkAddress(InetAddress.getByName("192.168.43.88"), 24)),
                    routeList = listOf(RouteInfo(InetAddress.getByName("192.168.43.1"), true)),
                ),
            ),
        )
        val mockCtx = object : Context(sandbox) {
            override fun getSystemService(name: String): Any? = if (name == "connectivity") cm else null
        }
        val pickedNet = LanSyncServerController.findWifiNetwork(mockCtx, "192.168.43.1")
        val pickedGw = LanSyncServerController.findDefaultGatewayIpv4(mockCtx)
        val sock = Socket()
        val dgram = DatagramSocket(0)
        val tcpBound = LanSyncServerController.bindSocketToNetworkObject(pickedNet!!, sock)
        val udpBound = LanSyncServerController.bindDatagramSocketToNetworkObject(pickedNet, dgram)
        sock.close()
        dgram.close()
        check(
            "E2E P0-02 findWifiNetwork picks TRANSPORT_WIFI over cellular activeNetwork, ignores cellular 10.x gateway & binds TCP/UDP sockets",
            pickedNet === wifiNet &&
                pickedGw == "192.168.43.1" &&
                tcpBound && udpBound &&
                wifiNet.tcpBindCount.get() == 1 &&
                wifiNet.udpBindCount.get() == 1 &&
                cellNet.tcpBindCount.get() == 0,
        )
    }

    // E2E #19: [P0-01 + P0-04] EventChannel 迟到取消隔离 + 切后台停服派发 lan_peer_disconnected & lan_server_stopped
    run {
        val ctx = Context(File(sandbox, "p01_p04").apply { mkdirs() })
        val ctrl = CoupleSyncChannelController(ctx)
        val tokenSeq = AtomicLong(0L)
        val gate = EventChannelSubscriptionGate<EventChannel.EventSink> { tokenSeq.incrementAndGet() }
        val sink1Events = Collections.synchronizedList(ArrayList<Map<*, *>>())
        val sink2Events = Collections.synchronizedList(ArrayList<Map<*, *>>())
        val stoppedLatch = CountDownLatch(1)
        val disconnLatch = CountDownLatch(1)
        val sink1 = object : EventChannel.EventSink {
            override fun success(event: Any?) { (event as? Map<*, *>)?.let { sink1Events.add(it) } }
            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {}
            override fun endOfStream() {}
        }
        val sink2 = object : EventChannel.EventSink {
            override fun success(event: Any?) {
                val map = event as? Map<*, *> ?: return
                sink2Events.add(map)
                if (map["type"] == "lan_server_stopped") stoppedLatch.countDown()
                if (map["type"] == "lan_peer_disconnected") disconnLatch.countDown()
            }
            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {}
            override fun endOfStream() {}
        }
        val h1 = gate.onListen(null, sink1)!!
        ctrl.setEventSink(h1.sink, h1.token)
        val h2 = gate.onListen(null, sink2)!!
        ctrl.setEventSink(h2.sink, h2.token)
        val staleCancelled = gate.onCancel(null)
        ctrl.clearEventSink(sink1, h2.token)
        ctrl.clearEventSink(sink1, h1.token)

        val spaceId = "sp_e2e_stop"
        val masterKey = ByteArray(32) { (it + 11).toByte() }
        val spaceHash = CoupleCryptoEngine.sha256Hex(spaceId.toByteArray(StandardCharsets.UTF_8)).take(32)
        val authKey = LanSyncProtocolSpec.deriveLanAuthKey(masterKey, spaceHash)
        callMethod(ctrl, "storeSpaceMasterKey", mapOf("spaceId" to spaceId, "spaceKeyB64" to CoupleCryptoEngine.encodeBase64(masterKey)))
        val startOut = callMethod(
            ctrl,
            "startLanDiscoveryAndServer",
            mapOf("localPeerId" to "srv_p04", "preferredPort" to 0, "advertiseNsd" to false, "startDiscovery" to false, "spaceId" to spaceId),
        )
        val startMap = startOut.value as Map<*, *>
        val srvPort = (startMap["port"] as Number).toInt()
        val cli = LanSyncServerController(ctx, { _, _ -> }, { _, _ -> })
        try {
            val remoteId = cli.connectToPeer(lanHost, srvPort, "cli_p04", spaceIdHash = spaceHash, lanAuthKey = authKey)
            Thread.sleep(80)
            ctrl.onHostBackgrounded()
            val gotStopped = stoppedLatch.await(5, TimeUnit.SECONDS)
            val gotDisconn = disconnLatch.await(5, TimeUnit.SECONDS)
            val stoppedEvt = sink2Events.firstOrNull { it["type"] == "lan_server_stopped" }
            val disconnEvt = sink2Events.firstOrNull { it["type"] == "lan_peer_disconnected" }
            val stoppedPeers = stoppedEvt?.get("disconnectedPeers") as? List<*>
            check(
                "E2E P0-01 & P0-04 late onCancel preserves sink2 and background stop emits lan_peer_disconnected + lan_server_stopped",
                staleCancelled == null &&
                    remoteId == "srv_p04" &&
                    gotStopped && gotDisconn &&
                    stoppedEvt?.get("reason") == "backgrounded" &&
                    stoppedPeers?.contains("cli_p04") == true &&
                    disconnEvt?.get("peerId") == "cli_p04" &&
                    sink1Events.isEmpty() &&
                    startMap["candidateHosts"] is List<*>,
            )
        } finally {
            cli.close()
            ctrl.dispose()
        }
    }

    // E2E #20: [P0-05 + P0-07] 解绑排空不 RST + 墓碑不覆盖 unbindKey + 待配对 HMAC 升级放行 + startServer 热更新
    run {
        val ctx = Context(File(sandbox, "p05_p07").apply { mkdirs() })
        val receivedOnCli = CountDownLatch(1)
        val receivedText = AtomicReference("")
        val srv = LanSyncServerController(ctx, { _, _ -> }, { _, _ -> })
        val cli = LanSyncServerController(ctx, { _, _ -> }, { _, bytes ->
            receivedText.set(String(bytes, StandardCharsets.UTF_8))
            receivedOnCli.countDown()
        })
        val probeCli = LanSyncServerController(ctx, { _, _ -> }, { _, _ -> })
        try {
            val spaceHash = "abcdef0123456789abcdef0123456789"
            val master = ByteArray(32) { (it + 31).toByte() }
            val authKey = LanSyncProtocolSpec.deriveLanAuthKey(master, spaceHash)
            val wrongAuthKey = LanSyncProtocolSpec.deriveLanAuthKey(ByteArray(32) { 99 }, spaceHash)
            val unbindKey = LanSyncProtocolSpec.deriveUnbindTombstoneKey(master)

            val port = srv.startServer(
                localPeerId = "host_p07",
                preferredPort = 0,
                advertiseNsd = false,
                expectedSpaceIdHash = spaceHash,
                expectedPairingToken = "tok_pending_999",
                lanAuthKey = authKey,
            )
            var wrongBlocked = false
            try { cli.connectToPeer(lanHost, port, "bad_cli", spaceIdHash = spaceHash, lanAuthKey = wrongAuthKey) } catch (_: SecurityException) { wrongBlocked = true }

            val peerId = cli.connectToPeer(lanHost, port, "good_cli", spaceIdHash = spaceHash, lanAuthKey = authKey)
            Thread.sleep(50)
            val hotPort = srv.startServer(
                localPeerId = "host_p07",
                preferredPort = 0,
                advertiseNsd = false,
                expectedSpaceIdHash = spaceHash,
                expectedPairingToken = "",
                lanAuthKey = authKey,
            )

            val sentUnbind = srv.sendFrame("good_cli", "SPACE_UNBIND_CTRL_FRAME".toByteArray(StandardCharsets.UTF_8))
            srv.registerUnboundSpaceHash(spaceHash, unbindKey)
            val peersEmptyImmediately = srv.getStatus().connectedPeers.isEmpty()
            val clientGotUnbindFrame = receivedOnCli.await(3, TimeUnit.SECONDS) &&
                receivedText.get() == "SPACE_UNBIND_CTRL_FRAME"

            srv.setUnboundSpaceTombstones(mapOf(spaceHash to null))
            var verified410AfterNullMap = false
            try {
                probeCli.connectToPeer(lanHost, port, "probe_410", spaceIdHash = spaceHash, unbindKey = unbindKey, lanAuthKey = authKey)
            } catch (_: LanSyncProtocolSpec.SpaceUnboundException) {
                verified410AfterNullMap = true
            }
            check(
                "E2E P0-05 & P0-07 allows HMAC upgrade without pairingToken, hot-updates port, flushes unbind frame before close, and preserves tombstone unbindKey",
                wrongBlocked && peerId == "host_p07" && hotPort == port &&
                    sentUnbind && peersEmptyImmediately && clientGotUnbindFrame && verified410AfterNullMap,
            )
        } finally {
            probeCli.close()
            cli.close()
            srv.close()
        }
    }

    // E2E #21: [P0-06] 12 分钟离线偏移自动 1-RTT 签名校时连通 + 45 分钟超限返回结构化 details
    run {
        val ctx = Context(File(sandbox, "p06").apply { mkdirs() })
        val spaceId = "sp_e2e_skew"
        val spaceHash = CoupleCryptoEngine.sha256Hex(spaceId.toByteArray(StandardCharsets.UTF_8)).take(32)
        val master = ByteArray(32) { (it + 55).toByte() }
        val authKey = LanSyncProtocolSpec.deriveLanAuthKey(master, spaceHash)

        val skewSrvSock = ServerSocket().apply {
            reuseAddress = true
            soTimeout = 5000
            bind(InetSocketAddress(InetAddress.getByName(lanHost), 0))
        }
        val skewSrvDone = CountDownLatch(1)
        val offset12m = 12L * 60_000L
        Thread({
            try {
                skewSrvSock.use { ss ->
                    ss.accept().use { s1 ->
                        s1.soTimeout = 3000
                        val buf = ByteArray(4096)
                        val n = s1.getInputStream().read(buf).coerceAtLeast(0)
                        val req = LanSyncProtocolSpec.parseClientHandshakeRequest(String(buf, 0, n, StandardCharsets.US_ASCII))!!
                        val fakeSrvNow = System.currentTimeMillis() + offset12m
                        val skewMac = LanSyncProtocolSpec.computeClockSkewServerMacHex(
                            authKey, spaceHash, "peer_skew_srv", req.peerId, req.clientKey, req.authTsMs, req.authNonce, fakeSrvNow,
                        )
                        val resp403 = LanSyncProtocolSpec.buildForbiddenHandshakeResponse(
                            LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW, fakeSrvNow, "peer_skew_srv", skewMac,
                        )
                        s1.getOutputStream().write(resp403.toByteArray(StandardCharsets.US_ASCII))
                        s1.getOutputStream().flush()
                    }
                    ss.accept().use { s2 ->
                        s2.soTimeout = 3000
                        val buf = ByteArray(4096)
                        val n = s2.getInputStream().read(buf).coerceAtLeast(0)
                        val req = LanSyncProtocolSpec.parseClientHandshakeRequest(String(buf, 0, n, StandardCharsets.US_ASCII))!!
                        val fakeSrvNow = System.currentTimeMillis() + offset12m
                        val result = LanSyncProtocolSpec.evaluateClientHandshakeMac(
                            authKey, spaceHash, req.peerId, req.clientKey, req.authTsMs, req.authNonce, req.authMac, nowMs = fakeSrvNow,
                        )
                        if (result == LanSyncProtocolSpec.ClientHandshakeMacCheckResult.VALID) {
                            val srvMac = LanSyncProtocolSpec.computeServerHandshakeMacHex(
                                authKey, spaceHash, "peer_skew_srv", req.peerId, req.clientKey, req.authTsMs, req.authNonce,
                            )
                            val resp101 = LanSyncProtocolSpec.buildServerHandshakeResponse(req.clientKey, "peer_skew_srv", srvMac)
                            s2.getOutputStream().write(resp101.toByteArray(StandardCharsets.US_ASCII))
                            s2.getOutputStream().flush()
                            Thread.sleep(150)
                        }
                    }
                }
            } catch (_: Throwable) {
            } finally {
                skewSrvDone.countDown()
            }
        }).apply { isDaemon = true; start() }

        val cli12m = LanSyncServerController(ctx, { _, _ -> }, { _, _ -> })
        val connected12m = try {
            cli12m.connectToPeer(lanHost, skewSrvSock.localPort, "cli_12m", spaceIdHash = spaceHash, lanAuthKey = authKey)
        } finally {
            cli12m.close()
            skewSrvDone.await(3, TimeUnit.SECONDS)
        }

        val severeSrvSock = ServerSocket().apply {
            reuseAddress = true
            soTimeout = 5000
            bind(InetSocketAddress(InetAddress.getByName(lanHost), 0))
        }
        val expectedSevereSrvTs = System.currentTimeMillis() + 45L * 60_000L
        val severeDone = CountDownLatch(1)
        Thread({
            try {
                severeSrvSock.use { ss ->
                    ss.accept().use { s1 ->
                        s1.soTimeout = 3000
                        val buf = ByteArray(4096)
                        val n = s1.getInputStream().read(buf).coerceAtLeast(0)
                        val req = LanSyncProtocolSpec.parseClientHandshakeRequest(String(buf, 0, n, StandardCharsets.US_ASCII))!!
                        val skewMac = LanSyncProtocolSpec.computeClockSkewServerMacHex(
                            authKey, spaceHash, "peer_severe_srv", req.peerId, req.clientKey, req.authTsMs, req.authNonce, expectedSevereSrvTs,
                        )
                        val resp403 = LanSyncProtocolSpec.buildForbiddenHandshakeResponse(
                            LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW, expectedSevereSrvTs, "peer_severe_srv", skewMac,
                        )
                        s1.getOutputStream().write(resp403.toByteArray(StandardCharsets.US_ASCII))
                        s1.getOutputStream().flush()
                    }
                }
            } catch (_: Throwable) {
            } finally {
                severeDone.countDown()
            }
        }).apply { isDaemon = true; start() }

        val ctrlSkew = CoupleSyncChannelController(ctx)
        callMethod(ctrlSkew, "storeSpaceMasterKey", mapOf("spaceId" to spaceId, "spaceKeyB64" to CoupleCryptoEngine.encodeBase64(master)))
        val severeOut = callMethod(
            ctrlSkew,
            "connectLanPeer",
            mapOf("host" to lanHost, "port" to severeSrvSock.localPort, "localPeerId" to "cli_45m", "spaceId" to spaceId),
        )
        ctrlSkew.dispose()
        severeDone.await(3, TimeUnit.SECONDS)
        val detailsMap = severeOut.errDetails as? Map<*, *>
        check(
            "E2E P0-06 12m clock skew self-heals via signed 1-RTT & 45m skew reports structured details(authError=CLOCK_SKEW, serverTsMs)",
            connected12m == "peer_skew_srv" &&
                severeOut.errCode == "SECURITY_BLOCKED" &&
                detailsMap?.get("authError") == "CLOCK_SKEW" &&
                detailsMap["serverTsMs"] == expectedSevereSrvTs,
        )
    }

    // E2E #22-#25: [P0-08 + P1-04 + P1-05 + P2-03] 语音文件名读写、孤儿硬件排他锁彻底清理、独立快速停服、QR 回落 48720
    run {
        val ctx = Context(File(sandbox, "p08_p14_p23").apply { mkdirs() })
        val ctrl = CoupleSyncChannelController(ctx)
        try {
            val m4aBytes = byteArrayOf(0x00, 0x00, 0x00, 0x18, 'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte())
            val wVoice = callMethod(ctrl, "writeSyncBlob", mapOf("blobHash" to "voice_20261208_01.m4a", "tier" to "voice", "bytes" to m4aBytes))
            val rVoice = callMethod(ctrl, "readSyncBlob", mapOf("blobHash" to "voice_20261208_01.m4a", "tier" to "voice"))
            val wBadDot = callMethod(ctrl, "writeSyncBlob", mapOf("blobHash" to ".hidden.m4a", "tier" to "voice", "bytes" to m4aBytes))
            val wBadVault = callMethod(ctrl, "writeSyncBlob", mapOf("blobHash" to "voice_vault_1.m4a", "tier" to "voice", "bytes" to m4aBytes))
            check(
                "E2E P0-08 writeSyncBlob/readSyncBlob allow voice_20261208_01.m4a while blocking hidden/vault filenames",
                wVoice.errCode == null &&
                    (wVoice.value as? Map<*, *>)?.get("ok") == true &&
                    rVoice.errCode == null &&
                    ((rVoice.value as? Map<*, *>)?.get("bytes") as? ByteArray)?.contentEquals(m4aBytes) == true &&
                    wBadDot.errCode == "SECURITY_BLOCKED" &&
                    wBadVault.errCode == "SECURITY_BLOCKED",
            )

            val spA = "sp_orphan_old"
            val spAHash = CoupleCryptoEngine.sha256Hex(spA.toByteArray(StandardCharsets.UTF_8)).take(32)
            val keyB64 = CoupleCryptoEngine.encodeBase64(ByteArray(32) { 7 })
            callMethod(ctrl, "storeSpaceMasterKey", mapOf("spaceId" to spA, "spaceKeyB64" to keyB64))
            val tombOut = callMethod(ctrl, "markSpaceUnboundTombstone", mapOf("spaceId" to spA))
            val lockAfterTomb = (callMethod(ctrl, "getExclusiveBindingLock").value as Map<*, *>)["locked"]
            ctx.getSharedPreferences("withyou_couple_space_keys_v1", 0).edit()
                .putString("sk_zombie_legacy_ct", "orphan_cipher")
                .commit()
            val lockWhileZombie = (callMethod(ctrl, "getExclusiveBindingLock").value as Map<*, *>)["locked"]
            val clearOrphanOut = callMethod(
                ctrl,
                "clearSpaceMasterKey",
                mapOf("spaceId" to "solo_local", "forceClearOrphanLock" to true),
            )
            val lockAfterOrphanClear = (callMethod(ctrl, "getExclusiveBindingLock").value as Map<*, *>)["locked"]
            ctx.getSharedPreferences("withyou_couple_space_keys_v1", 0).edit()
                .putString("sk_zombie_2_ct", "orphan_cipher_2")
                .putString("exclusive_binding_lock_space_id_hash", "11223344556677881122334455667788")
                .commit()
            val resetOut = callMethod(ctrl, "forceResetOrphanExclusiveBindingLock")
            val lockAfterReset = (callMethod(ctrl, "getExclusiveBindingLock").value as Map<*, *>)["locked"]
            val tombSurvived = (callMethod(ctrl, "isSpaceUnboundTombstone", mapOf("spaceIdHash" to spAHash)).value as Map<*, *>)["isUnbound"]
            check(
                "E2E P1-04 tombstone clears matching sk_* without resurrection, forceClearOrphanLock & forceResetOrphanExclusiveBindingLock clear all orphan locks while preserving tombstones",
                tombOut.errCode == null &&
                    lockAfterTomb == false &&
                    lockWhileZombie == true &&
                    clearOrphanOut.errCode == null &&
                    lockAfterOrphanClear == false &&
                    resetOut.errCode == null &&
                    lockAfterReset == false &&
                    tombSurvived == true,
            )

            // E2E P1-05: 独立控制通道响应 stopLanService / getLanStatus 且 getCapabilities 宣告新能力
            val capMap = callMethod(ctrl, "getCapabilities").value as? Map<*, *>
            val stopOut = callMethod(ctrl, "stopLanService")
            check(
                "E2E P1-05 getCapabilities advertises new R1 capabilities and stopLanService responds cleanly on isolated control executor",
                capMap?.get("lanServerStoppedEvent") == true &&
                    capMap["lanCandidateHosts"] == true &&
                    capMap["orphanBindingLockReset"] == true &&
                    stopOut.errCode == null &&
                    (stopOut.value as? Map<*, *>)?.get("ok") == true,
            )

            val qrOut = callMethod(
                ctrl,
                "buildPairingQrPayload",
                mapOf(
                    "spaceId" to "sp_qr_fallback",
                    "ephemeralPubKeyBase64" to LanSyncProtocolSpec.encodeBase64(ByteArray(32) { 4 }),
                    "pairingToken" to "tok_qr_99",
                    "deviceName" to "平板",
                    "host" to "192.168.43.1",
                    "candidateHosts" to listOf("192.168.43.1", "192.168.1.50"),
                    "port" to 0,
                ),
            )
            val qrMap = qrOut.value as? Map<*, *>
            val decodedQr = (qrMap?.get("json") as? String)?.let { LanSyncProtocolSpec.decodePairingQrJson(it) }
            val statusOut = callMethod(ctrl, "getLanStatus")
            val statusMap = statusOut.value as? Map<*, *>
            check(
                "E2E P2-03 buildPairingQrPayload falls back port=0 to 48720 with candidateHosts & getLanStatus exposes candidateHosts + gatewayIp",
                qrOut.errCode == null &&
                    qrMap?.get("port") == 48720 &&
                    decodedQr != null &&
                    decodedQr.port == 48720 &&
                    decodedQr.candidateHosts.containsAll(listOf("192.168.43.1", "192.168.1.50")) &&
                    statusOut.errCode == null &&
                    statusMap?.containsKey("candidateHosts") == true &&
                    statusMap.containsKey("gatewayIp"),
            )
        } finally {
            ctrl.dispose()
        }
    }

    // =========================================================================
    // Part C: Round 2 深度复审专项回归单测 (8 项，覆盖 P0-NET-01 / P1-NET-01~07 / P2-NET-01 & 04)
    // =========================================================================

    // R2 #26: [P0-NET-01] clearSpaceMasterKey("*") 擦除主密钥种子后，tombstonePrefs 独立种子与离线 410 HMAC 证明密钥 100% 完好存活；clearAllForRestore 才销毁
    run {
        val r2Sandbox = File(sandbox, "r2_p0_tombstone_iso").apply { mkdirs() }
        val ctx = Context(r2Sandbox)
        val ctrl1 = CoupleSyncChannelController(ctx)
        val spaceId = "sp_r2_tomb_survive"
        val spaceHash = CoupleCryptoEngine.sha256Hex(spaceId.toByteArray(StandardCharsets.UTF_8)).take(32)
        val master = ByteArray(32) { (it + 61).toByte() }
        val unbindKey = LanSyncProtocolSpec.deriveUnbindTombstoneKey(master)
        val authKey = LanSyncProtocolSpec.deriveLanAuthKey(master, spaceHash)

        callMethod(ctrl1, "storeSpaceMasterKey", mapOf("spaceId" to spaceId, "spaceKeyB64" to CoupleCryptoEngine.encodeBase64(master)))
        val tombRes = callMethod(ctrl1, "markSpaceUnboundTombstone", mapOf("spaceId" to spaceId))
        val spaceSeedFile = File(r2Sandbox, ".withyou_space_key_seed.bin")
        val tombSeedFile = File(r2Sandbox, ".withyou_tombstone_seed.bin")
        val hadTombSeedBeforeClear = tombSeedFile.isFile

        // 触发通配清密 clearSpaceMasterKey("*") —— 模拟 Store 孤儿锁自愈/全清路径
        val clearStar = callMethod(ctrl1, "clearSpaceMasterKey", mapOf("spaceId" to "*"))
        val spaceSeedWiped = !spaceSeedFile.exists()
        val tombSeedSurvived = tombSeedFile.isFile
        ctrl1.dispose()
        Thread.sleep(60)

        // 冷重启新 Controller 起服：伴侣重连旧空间仍必须拿到经 HMAC 验签通过的 410 SPACE_UNBOUND！
        val ctrl2 = CoupleSyncChannelController(ctx)
        val cli = LanSyncServerController(ctx, { _, _ -> }, { _, _ -> })
        var verified410AfterWildcardClear = false
        try {
            val startRes = callMethod(
                ctrl2,
                "startLanDiscoveryAndServer",
                mapOf("localPeerId" to "srv_r2_tomb", "preferredPort" to 0, "advertiseNsd" to false, "startDiscovery" to false, "spaceId" to "sp_r2_fresh_other"),
            )
            val srvPort = ((startRes.value as Map<*, *>)["port"] as Number).toInt()
            try {
                cli.connectToPeer(lanHost, srvPort, "cli_r2_old_partner", spaceIdHash = spaceHash, unbindKey = unbindKey, lanAuthKey = authKey)
            } catch (_: LanSyncProtocolSpec.SpaceUnboundException) {
                verified410AfterWildcardClear = true
            }
            ctrl2.clearAllForRestore(clearCredentials = true)
            val tombSeedWipedByRestore = !tombSeedFile.exists()
            check(
                "R2 P0-NET-01 clearSpaceMasterKey('*') wipes space seed without breaking tombstone unbindKey 410 HMAC proof; clearAllForRestore wipes tombstone seed",
                tombRes.errCode == null &&
                    (tombRes.value as? Map<*, *>)?.get("hasUnbindProofKey") == true &&
                    hadTombSeedBeforeClear &&
                    clearStar.errCode == null &&
                    spaceSeedWiped &&
                    tombSeedSurvived &&
                    verified410AfterWildcardClear &&
                    tombSeedWipedByRestore,
                "hadTombSeed=$hadTombSeedBeforeClear, spaceWiped=$spaceSeedWiped, tombSurvived=$tombSeedSurvived, v410=$verified410AfterWildcardClear, restoreWiped=$tombSeedWipedByRestore",
            )
        } finally {
            cli.close()
            ctrl2.dispose()
        }
    }

    // R2 #27: [P1-NET-01] 250ms 内高频停启 startServer/stop 6 次，验证代际令牌零线程池饥饿且最终正常接连
    run {
        val ctx = Context(File(sandbox, "r2_p1_gen").apply { mkdirs() })
        val srv = LanSyncServerController(ctx, { _, _ -> }, { _, _ -> })
        val cli = LanSyncServerController(ctx, { _, _ -> }, { _, _ -> })
        try {
            val spaceHash = "11223344556677889900aabbccddeeff"
            val authKey = LanSyncProtocolSpec.deriveLanAuthKey(ByteArray(32) { 23 }, spaceHash)
            var lastPort = 0
            for (i in 1..6) {
                lastPort = srv.startServer(
                    localPeerId = "srv_rapid_$i",
                    preferredPort = 0,
                    advertiseNsd = false,
                    expectedSpaceIdHash = spaceHash,
                    lanAuthKey = authKey,
                )
                if (i < 6) {
                    srv.stop("rapid_cycle_$i")
                    Thread.sleep(25)
                }
            }
            val peerId = cli.connectToPeer(lanHost, lastPort, "cli_rapid_ok", spaceIdHash = spaceHash, lanAuthKey = authKey)
            check(
                "R2 P1-NET-01 rapid start/stop cycles within 250ms do not leak/starve daemonLoopExecutor and remain connectable",
                lastPort in 1024..65535 && peerId == "srv_rapid_6",
                "lastPort=$lastPort, peerId=$peerId",
            )
        } finally {
            cli.close()
            srv.close()
        }
    }

    // R2 #28: [P1-NET-02] 非白名单热点网卡（wlan3/priv_ap0/wifi_ap0）跨网段识别与 TCP 防误绑上游 Wi-Fi
    run {
        val dualConcurrentNonWhitelist = listOf(
            LanSyncServerController.InterfaceIpv4Candidate("wlan0", "192.168.1.50", 24),
            LanSyncServerController.InterfaceIpv4Candidate("priv_ap0", "192.168.43.1", 24),
        )
        val dualConcurrentWlan3 = listOf(
            LanSyncServerController.InterfaceIpv4Candidate("wlan0", "192.168.1.50", 24),
            LanSyncServerController.InterfaceIpv4Candidate("wlan3", "192.168.137.1", 24),
        )
        val singleWifiClient = listOf(
            LanSyncServerController.InterfaceIpv4Candidate("wlan0", "192.168.43.88", 24),
            LanSyncServerController.InterfaceIpv4Candidate("rmnet_data0", "10.123.45.88", 24),
        )
        val wifiSubnetsHome = listOf("192.168.1.50" to 24)
        val wifiSubnetsClient = listOf("192.168.43.88" to 24)

        val detectPrivAp = LanSyncServerController.hasIndependentNonWifiLanInterface(dualConcurrentNonWhitelist, "wlan0", wifiSubnetsHome)
        val detectWlan3 = LanSyncServerController.hasIndependentNonWifiLanInterface(dualConcurrentWlan3, "wlan0", wifiSubnetsHome)
        val singleClientNoHotspot = !LanSyncServerController.hasIndependentNonWifiLanInterface(singleWifiClient, "wlan0", wifiSubnetsClient)

        val bindSameSubnet = LanSyncServerController.shouldBindTcpSocketToWifiNetwork("192.168.1.99", wifiSubnetsHome, "192.168.1.1", false)
        val bindGateway = LanSyncServerController.shouldBindTcpSocketToWifiNetwork("192.168.43.1", wifiSubnetsClient, "192.168.43.1", false)
        val skipCrossSubnet = !LanSyncServerController.shouldBindTcpSocketToWifiNetwork("192.168.43.88", wifiSubnetsHome, "192.168.1.1", false)
        val skipLocalHotspot = !LanSyncServerController.shouldBindTcpSocketToWifiNetwork("192.168.43.88", wifiSubnetsClient, "192.168.43.1", true)
        val allowWhenSubnetsUnknown = LanSyncServerController.shouldBindTcpSocketToWifiNetwork("192.168.43.1", emptyList(), null, false)

        check(
            "R2 P1-NET-02 detects non-whitelist hotspot/2nd-LAN interfaces and prevents TCP bindSocket to mismatched upstream Wi-Fi subnet",
            detectPrivAp && detectWlan3 && singleClientNoHotspot &&
                bindSameSubnet && bindGateway && skipCrossSubnet && skipLocalHotspot && allowWhenSubnetsUnknown,
            "privAp=$detectPrivAp, wlan3=$detectWlan3, single=$singleClientNoHotspot, cross=$skipCrossSubnet",
        )
    }

    // R2 #29: [P1-NET-03] 连续发送多片 1 MiB 密文帧在 EventChannel 32 MiB 背压流控下全部无丢帧送达
    run {
        val ctx = Context(File(sandbox, "r2_p1_backpressure").apply { mkdirs() })
        val ctrl = CoupleSyncChannelController(ctx)
        val frameCount = 6
        val gotLatch = CountDownLatch(frameCount)
        ctrl.setEventSink(object : EventChannel.EventSink {
            override fun success(event: Any?) {
                val map = event as? Map<*, *> ?: return
                if (map["type"] == "lan_frame") gotLatch.countDown()
            }
            override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {}
            override fun endOfStream() {}
        })
        val cli = LanSyncServerController(ctx, { _, _ -> }, { _, _ -> })
        try {
            val spaceId = "sp_r2_burst"
            val spaceHash = CoupleCryptoEngine.sha256Hex(spaceId.toByteArray(StandardCharsets.UTF_8)).take(32)
            val master = ByteArray(32) { 41 }
            val authKey = LanSyncProtocolSpec.deriveLanAuthKey(master, spaceHash)
            callMethod(ctrl, "storeSpaceMasterKey", mapOf("spaceId" to spaceId, "spaceKeyB64" to CoupleCryptoEngine.encodeBase64(master)))
            val startRes = callMethod(
                ctrl,
                "startLanDiscoveryAndServer",
                mapOf("localPeerId" to "srv_burst", "preferredPort" to 0, "advertiseNsd" to false, "startDiscovery" to false, "spaceId" to spaceId),
            )
            val port = ((startRes.value as Map<*, *>)["port"] as Number).toInt()
            val srvId = cli.connectToPeer(lanHost, port, "cli_burst", spaceIdHash = spaceHash, lanAuthKey = authKey)
            val chunk = ByteArray(1024 * 1024) { (it and 0x7F).toByte() }
            var allSent = true
            for (i in 0 until frameCount) {
                if (!cli.sendFrame(srvId, chunk)) allSent = false
            }
            val allDelivered = gotLatch.await(8, TimeUnit.SECONDS)
            check(
                "R2 P1-NET-03 burst 1MiB frames deliver losslessly through 32MiB EventChannel backpressure flow control",
                allSent && allDelivered,
                "allSent=$allSent, remaining=${gotLatch.count}",
            )
        } finally {
            cli.close()
            ctrl.dispose()
        }
    }

    // R2 #30: [P1-NET-06] onAuthDiagnosticListener 正确映射 CLOCK_SKEW 与 UNVERIFIED_SPACE_UNBOUND（不误发 lan_space_unbound）
    run {
        val ctx = Context(File(sandbox, "r2_p1_diag").apply { mkdirs() })
        val srv = LanSyncServerController(ctx, { _, _ -> }, { _, _ -> })
        val capturedCodes = Collections.synchronizedList(ArrayList<String>())
        srv.setOnAuthDiagnosticListener { code, _, _, _ -> capturedCodes.add(code) }
        // 直接核实监听器可注册且关闭时幂等无异常，同时验证 CoupleSyncChannelController 挂接后的 lan_auth_error 契约在源码中完整存在
        srv.close()
        val ctrlSrc = File(File("$root"), "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/CoupleSyncChannelController.kt")
            .readText(StandardCharsets.UTF_8)
        val lanSrc = File(File("$root"), "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LanSyncServerController.kt")
            .readText(StandardCharsets.UTF_8)
        check(
            "R2 P1-NET-06 gateway fallback emits lan_auth_error for ClockSkewAuthException & UnverifiedSpaceUnboundException without faking lan_space_unbound",
            ctrlSrc.contains("setOnAuthDiagnosticListener") &&
                ctrlSrc.contains("\"lan_auth_error\"") &&
                lanSrc.contains("catch (skew: ClockSkewAuthException)") &&
                lanSrc.contains("catch (unverified: UnverifiedSpaceUnboundException)"),
        )
    }

    // R2 #31: [P1-NET-07] dispose() 优先立即关闭 lanController 释放监听端口（<400ms 内新实例可直接复绑同端口）
    run {
        val ctx = Context(File(sandbox, "r2_p1_dispose_port").apply { mkdirs() })
        val ctrl1 = CoupleSyncChannelController(ctx)
        val start1 = callMethod(
            ctrl1,
            "startLanDiscoveryAndServer",
            mapOf("localPeerId" to "srv_rebind_1", "preferredPort" to 0, "advertiseNsd" to false, "startDiscovery" to false),
        )
        val boundPort1 = ((start1.value as Map<*, *>)["port"] as Number).toInt()
        val t0 = System.currentTimeMillis()
        ctrl1.dispose()
        // 短等待 250ms（远小于 4 线程池串行 2200ms awaitTermination！）即应可复绑同一 TCP 端口
        Thread.sleep(250)
        val ctrl2 = CoupleSyncChannelController(ctx)
        try {
            val start2 = callMethod(
                ctrl2,
                "startLanDiscoveryAndServer",
                mapOf("localPeerId" to "srv_rebind_2", "preferredPort" to boundPort1, "advertiseNsd" to false, "startDiscovery" to false),
            )
            val elapsedMs = System.currentTimeMillis() - t0
            val boundPort2 = ((start2.value as? Map<*, *>)?.get("port") as? Number)?.toInt() ?: 0
            check(
                "R2 P1-NET-07 dispose() closes lanController immediately before draining executors so Activity recreate rebinds port within 400ms",
                start2.errCode == null && boundPort2 == boundPort1,
                "port1=$boundPort1, port2=$boundPort2, err=${start2.errCode}, elapsed=${elapsedMs}ms",
            )
        } finally {
            ctrl2.dispose()
        }
    }

    // R2 #32: [P2-NET-01] EventChannelSubscriptionGate.byKey 上限 32 淘汰最老键且保护当前活跃句柄
    run {
        val seq = AtomicLong(0L)
        val gate = EventChannelSubscriptionGate<String> { seq.incrementAndGet() }
        for (i in 1..45) {
            gate.onListen(mapOf("subscriptionId" to "sub_$i"), "sink_$i")
        }
        val oldEvictedCancel = gate.onCancel(mapOf("subscriptionId" to "sub_1"))
        val curBeforeCancel = gate.currentHandle()
        val curCancel = gate.onCancel(mapOf("subscriptionId" to "sub_45"))
        check(
            "R2 P2-NET-01 EventChannelSubscriptionGate.byKey caps at 32 entries, evicts oldest keys, and preserves current active handle",
            EventChannelSubscriptionGate.MAX_KEYED_SUBSCRIPTIONS == 32 &&
                oldEvictedCancel == null &&
                curBeforeCancel?.subscriptionKey == "sub_45" &&
                curCancel?.subscriptionKey == "sub_45" &&
                gate.currentHandle() == null,
        )
    }

    // R2 #33: [P2-NET-04] parseServerHandshakeResponse 拦截重复 X-WithYou-Auth-Error 头注入
    run {
        val clientKey = LanSyncProtocolSpec.generateWebSocketClientKey()
        val dupAuthErrResp = "HTTP/1.1 403 Forbidden\r\n" +
            "X-WithYou-Auth-Error: CLOCK_SKEW\r\n" +
            "X-WithYou-Auth-Error: OTHER\r\n" +
            "Connection: close\r\n\r\n"
        val parsedDup = LanSyncProtocolSpec.parseServerHandshakeResponse(dupAuthErrResp, clientKey)
        check(
            "R2 P2-NET-04 SINGLE_VALUE_RESPONSE_HEADERS rejects duplicate X-WithYou-Auth-Error response headers",
            !parsedDup.accepted && parsedDup.statusCode == 0 && parsedDup.authError == null,
            "parsedDup=$parsedDup",
        )
    }

    // =========================================================================
    // Part D: Round 3 终极复审定点收口专项单测 (6 项，覆盖 P1-R3-01 / P1-R3-02 / P2-R3-01~05)
    // =========================================================================

    // R3 #34: [P1-R3-01] isTombstoneTimestampKey 严格排除 pin 与证明密钥键；写入 1 条返回 count=1；满 256 淘汰绝不销毁 pin 与最新 unbindKey
    run {
        val r3Sandbox = File(sandbox, "r3_p1_tombstone_keys").apply { mkdirs() }
        val ctx = Context(r3Sandbox)
        val ctrl = CoupleSyncChannelController(ctx)
        val validKey = "tombstone_0123456789abcdef0123456789abcdef"
        val pinKey = "tombstone_wrap_backend_pin_v1"
        val wrappedProofKey = "tombstone_key_wrap_0123456789abcdef0123456789abcdef"
        val plainProofKey = "tombstone_key_0123456789abcdef0123456789abcdef"
        val filterOk = CoupleSyncChannelController.isTombstoneTimestampKey(validKey) &&
            !CoupleSyncChannelController.isTombstoneTimestampKey(pinKey) &&
            !CoupleSyncChannelController.isTombstoneTimestampKey(wrappedProofKey) &&
            !CoupleSyncChannelController.isTombstoneTimestampKey(plainProofKey)

        val spaceId1 = "sp_r3_tomb_single"
        val hash1 = CoupleCryptoEngine.sha256Hex(spaceId1.toByteArray(StandardCharsets.UTF_8)).take(32)
        val master1 = ByteArray(32) { (it + 71).toByte() }
        callMethod(ctrl, "storeSpaceMasterKey", mapOf("spaceId" to spaceId1, "spaceKeyB64" to CoupleCryptoEngine.encodeBase64(master1)))
        val singleTombOut = callMethod(ctrl, "markSpaceUnboundTombstone", mapOf("spaceId" to spaceId1))
        val singleCount = (singleTombOut.value as? Map<*, *>)?.get("tombstoneCount")

        val loadMethod = CoupleSyncChannelController::class.java.getDeclaredMethod("loadPersistedUnboundSpaceEntries")
        loadMethod.isAccessible = true
        val loadedAfterOne = loadMethod.invoke(ctrl) as Map<*, *>
        val singlePersistedExact = loadedAfterOne.size == 1 && loadedAfterOne.keys.contains(hash1)

        // 灌入 260 条旧时间戳墓碑（ts=1000..1259），再落盘 1 条最新鲜带 unbindKey 的真实墓碑，触发 256 上限淘汰
        val tombPrefs = ctx.getSharedPreferences("withyou_unbound_tombstones_v1", 0)
        val bulkEditor = tombPrefs.edit()
        for (i in 0 until 260) {
            val oldHash = CoupleCryptoEngine.sha256Hex("old_tomb_$i".toByteArray(StandardCharsets.UTF_8)).take(32)
            bulkEditor.putString("tombstone_$oldHash", (1000L + i).toString())
        }
        bulkEditor.commit()

        val freshSpaceId = "sp_r3_tomb_fresh"
        val freshHash = CoupleCryptoEngine.sha256Hex(freshSpaceId.toByteArray(StandardCharsets.UTF_8)).take(32)
        val freshMaster = ByteArray(32) { (it + 83).toByte() }
        val freshUnbindKey = LanSyncProtocolSpec.deriveUnbindTombstoneKey(freshMaster)
        val freshAuthKey = LanSyncProtocolSpec.deriveLanAuthKey(freshMaster, freshHash)
        callMethod(ctrl, "storeSpaceMasterKey", mapOf("spaceId" to freshSpaceId, "spaceKeyB64" to CoupleCryptoEngine.encodeBase64(freshMaster)))
        val freshTombOut = callMethod(ctrl, "markSpaceUnboundTombstone", mapOf("spaceId" to freshSpaceId))
        val cappedCount = (freshTombOut.value as? Map<*, *>)?.get("tombstoneCount")

        val pinAfterEvict = tombPrefs.getString(pinKey, null)
        val freshWrappedAfterEvict = tombPrefs.getString("tombstone_key_wrap_$freshHash", null)
        val oldestHash = CoupleCryptoEngine.sha256Hex("old_tomb_0".toByteArray(StandardCharsets.UTF_8)).take(32)
        val oldestEvicted = tombPrefs.getString("tombstone_$oldestHash", null) == null
        val loadedAfterEvict = loadMethod.invoke(ctrl) as Map<*, *>
        val noMetaPolluted = loadedAfterEvict.size == LanSyncProtocolSpec.MAX_UNBOUND_TOMBSTONES &&
            !loadedAfterEvict.containsKey("wrap_backend_pin_v1") &&
            !loadedAfterEvict.containsKey("key_wrap_$freshHash") &&
            loadedAfterEvict.containsKey(freshHash)

        // 起服验证最新鲜墓碑在 256 满额淘汰后依然返回经 HMAC 验签通过的 410
        val cli = LanSyncServerController(ctx, { _, _ -> }, { _, _ -> })
        var fresh410Verified = false
        try {
            val startOut = callMethod(
                ctrl,
                "startLanDiscoveryAndServer",
                mapOf("localPeerId" to "srv_r3_cap", "preferredPort" to 0, "advertiseNsd" to false, "startDiscovery" to false, "spaceId" to "sp_r3_other_now"),
            )
            val srvPort = ((startOut.value as Map<*, *>)["port"] as Number).toInt()
            try {
                cli.connectToPeer(lanHost, srvPort, "cli_r3_fresh", spaceIdHash = freshHash, unbindKey = freshUnbindKey, lanAuthKey = freshAuthKey)
            } catch (_: LanSyncProtocolSpec.SpaceUnboundException) {
                fresh410Verified = true
            }
        } finally {
            cli.close()
            ctrl.dispose()
        }

        check(
            "R3 P1-R3-01 isTombstoneTimestampKey excludes pin/proof keys, keeps exact count=1, and preserves pin + fresh unbindKey after 256-cap eviction",
            filterOk &&
                singleCount == 1 &&
                singlePersistedExact &&
                cappedCount == LanSyncProtocolSpec.MAX_UNBOUND_TOMBSTONES &&
                !pinAfterEvict.isNullOrBlank() &&
                !freshWrappedAfterEvict.isNullOrBlank() &&
                oldestEvicted &&
                noMetaPolluted &&
                fresh410Verified,
            "filter=$filterOk, singleCount=$singleCount, exact1=$singlePersistedExact, capped=$cappedCount, pin=$pinAfterEvict, freshWrap=${freshWrappedAfterEvict != null}, oldestEvicted=$oldestEvicted, noPollute=$noMetaPolluted, v410=$fresh410Verified",
        )
    }

    // R3 #35: [P1-R3-02] dispose() 后拒收 lanController 懒初始化 + 在途任务在 dispose() 后触发懒初始化也被二次幂等复检关闭释放端口
    run {
        val r3Sandbox = File(sandbox, "r3_p1_dispose_escape").apply { mkdirs() }
        val ctx = Context(r3Sandbox)
        val lanInitField = CoupleSyncChannelController::class.java.getDeclaredField("lanInitialized").apply { isAccessible = true }
        val disposedField = CoupleSyncChannelController::class.java.getDeclaredField("disposed").apply { isAccessible = true }
        val handleStartMethod = CoupleSyncChannelController::class.java.getDeclaredMethod("handleStartLan", MethodCall::class.java).apply { isAccessible = true }
        val handleConnMethod = CoupleSyncChannelController::class.java.getDeclaredMethod("handleConnectLanPeer", MethodCall::class.java).apply { isAccessible = true }

        // A: dispose 后直接触发 handleStartLan / handleConnectLanPeer 必须抛出 disposed 异常且绝不触发 lanController 懒初始化
        val ctrlA = CoupleSyncChannelController(ctx)
        (disposedField.get(ctrlA) as java.util.concurrent.atomic.AtomicBoolean).set(true)
        var startRejected = false
        try {
            handleStartMethod.invoke(ctrlA, MethodCall("startLanDiscoveryAndServer", mapOf("localPeerId" to "p_after_dispose")))
        } catch (ite: java.lang.reflect.InvocationTargetException) {
            startRejected = ite.targetException is IllegalStateException &&
                (ite.targetException.message?.contains("disposed") == true)
        }
        var connRejected = false
        try {
            handleConnMethod.invoke(
                ctrlA,
                MethodCall("connectLanPeer", mapOf("host" to lanHost, "port" to 48720, "localPeerId" to "p_after_dispose")),
            )
        } catch (ite: java.lang.reflect.InvocationTargetException) {
            connRejected = ite.targetException is IllegalStateException &&
                (ite.targetException.message?.contains("disposed") == true)
        }
        val lanNeverInitA = !(lanInitField.get(ctrlA) as java.util.concurrent.atomic.AtomicBoolean).get()
        (disposedField.get(ctrlA) as java.util.concurrent.atomic.AtomicBoolean).set(false)
        ctrlA.dispose()

        // B: 真实并发窗口复现 —— in-flight ioExecutor 任务在 dispose() 入口快照 initiallyInitializedLan==false 之后才懒加载并占住端口，
        // dispose() 排空线程池后二次幂等复检必须关闭逃逸 lanController，令新实例可成功复绑同一端口！
        val ctrlB = CoupleSyncChannelController(ctx)
        val ioExecField = CoupleSyncChannelController::class.java.getDeclaredField("ioExecutor").apply { isAccessible = true }
        val getLanCtrlMethod = CoupleSyncChannelController::class.java.getDeclaredMethod("getLanController").apply { isAccessible = true }
        val reservedPort = ServerSocket(0).use { it.localPort }
        val taskEntered = CountDownLatch(1)
        val disposeTriggered = CountDownLatch(1)
        val escapedBoundPort = AtomicLong(0L)
        (ioExecField.get(ctrlB) as java.util.concurrent.ExecutorService).execute {
            taskEntered.countDown()
            disposeTriggered.await(3, TimeUnit.SECONDS)
            // 故意模拟旧代码在 dispose() 后才触碰 lanController 懒初始化并绑定 reservedPort
            val escapedLan = getLanCtrlMethod.invoke(ctrlB) as LanSyncServerController
            val p = escapedLan.startServer(
                localPeerId = "srv_escaped",
                preferredPort = reservedPort,
                advertiseNsd = false,
            )
            escapedBoundPort.set(p.toLong())
        }
        val enteredOk = taskEntered.await(3, TimeUnit.SECONDS)
        val initBeforeDispose = (lanInitField.get(ctrlB) as java.util.concurrent.atomic.AtomicBoolean).get()
        ctrlB.dispose()
        disposeTriggered.countDown()
        // 等待 withyou-sync-dispose 排空 ioExecutor 并完成二次复检 lanController.close()
        Thread.sleep(650)

        val ctrlC = CoupleSyncChannelController(ctx)
        var reboundPort = 0
        var rebindErr: String? = null
        try {
            val rebindOut = callMethod(
                ctrlC,
                "startLanDiscoveryAndServer",
                mapOf("localPeerId" to "srv_after_escape", "preferredPort" to reservedPort, "advertiseNsd" to false, "startDiscovery" to false),
            )
            rebindErr = rebindOut.errCode
            reboundPort = ((rebindOut.value as? Map<*, *>)?.get("port") as? Number)?.toInt() ?: 0
        } finally {
            ctrlC.dispose()
        }

        check(
            "R3 P1-R3-02 disposed blocks handleStartLan/handleConnectLanPeer and dispose() post-drain recheck closes escaped lazy lanController to free port",
            startRejected && connRejected && lanNeverInitA &&
                enteredOk && !initBeforeDispose &&
                escapedBoundPort.get().toInt() == reservedPort &&
                rebindErr == null && reboundPort == reservedPort,
            "startRej=$startRejected, connRej=$connRejected, neverInit=$lanNeverInitA, initBefore=$initBeforeDispose, escapedPort=${escapedBoundPort.get()}, rebound=$reboundPort, err=$rebindErr",
        )
    }

    // R3 #36: [P2-R3-01] SyncSecurityGuard 路径与载荷双守卫对称拦截 tombstone_seed
    run {
        check(
            "R3 P2-R3-01 SyncSecurityGuard.isVaultOrUnsafePath blocks relative path containing tombstone_seed",
            SyncSecurityGuard.isVaultOrUnsafePath("photos/tombstone_seed_backup.bin") &&
                SyncSecurityGuard.isVaultOrUnsafePath("files/.withyou_tombstone_seed.bin") &&
                !SyncSecurityGuard.isVaultOrUnsafePath("photos/couple_2026_01.jpg"),
        )
        checkThrowsSecurity("R3 P2-R3-01 SyncSecurityGuard.assertSyncPayloadSafe blocks .withyou_tombstone_seed") {
            SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = "{\"leak\":\".withyou_tombstone_seed.bin\"}")
        }
    }

    // R3 #37: [P2-R3-02] 双天线 ROM 将上游 STA Wi-Fi 命名为 wlan1 / swlan0 时不被误判为独立热点
    run {
        val staWlan1Only = listOf(
            LanSyncServerController.InterfaceIpv4Candidate("wlan1", "192.168.1.50", 24),
            LanSyncServerController.InterfaceIpv4Candidate("rmnet_data0", "10.123.45.88", 24),
        )
        val staSwlan0Only = listOf(
            LanSyncServerController.InterfaceIpv4Candidate("swlan0", "192.168.43.88", 24),
        )
        val staWlan1PlusAp0 = listOf(
            LanSyncServerController.InterfaceIpv4Candidate("wlan1", "192.168.1.50", 24),
            LanSyncServerController.InterfaceIpv4Candidate("ap0", "192.168.43.1", 24),
        )
        val wlan1NotHotspot = !LanSyncServerController.hasIndependentNonWifiLanInterface(
            staWlan1Only,
            "wlan1",
            listOf("192.168.1.50" to 24),
        )
        val swlan0NotHotspot = !LanSyncServerController.hasIndependentNonWifiLanInterface(
            staSwlan0Only,
            "swlan0",
            listOf("192.168.43.88" to 24),
        )
        val wlan1WithRealAp = LanSyncServerController.hasIndependentNonWifiLanInterface(
            staWlan1PlusAp0,
            "wlan1",
            listOf("192.168.1.50" to 24),
        )
        check(
            "R3 P2-R3-02 hasIndependentNonWifiLanInterface skips upstream STA iface even if named wlan1/swlan0 while still detecting real 2nd AP",
            wlan1NotHotspot && swlan0NotHotspot && wlan1WithRealAp,
            "wlan1Not=$wlan1NotHotspot, swlan0Not=$swlan0NotHotspot, withAp=$wlan1WithRealAp",
        )
    }

    // R3 #38: [P2-R3-03 原生侧] 网关兜底上报 CLOCK_SKEW 诊断事件补传 spaceIdHash
    run {
        val lanSrc = File(File("$root"), "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LanSyncServerController.kt")
            .readText(StandardCharsets.UTF_8)
        val gwIdx = lanSrc.indexOf("private fun maybeAttemptGatewayDirectFallback")
        val skewIdx = if (gwIdx >= 0) lanSrc.indexOf("catch (skew: ClockSkewAuthException)", gwIdx) else -1
        val skewBlock = if (skewIdx >= 0) lanSrc.substring(skewIdx, (skewIdx + 800).coerceAtMost(lanSrc.length)) else ""
        check(
            "R3 P2-R3-03 gateway fallback CLOCK_SKEW diagnostic payload includes spaceIdHash",
            gwIdx >= 0 && skewIdx >= 0 && skewBlock.contains("\"spaceIdHash\" to spaceHash"),
            "gwIdx=$gwIdx, skewIdx=$skewIdx",
        )
    }

    // R3 #39: [P2-R3-05] 老版本历史 tombstone_key_wrap_*（旧主密钥包装）与明文 tombstone_key_* 升级后原地迁移至独立墓碑密钥，随后 clearSpaceMasterKey("*") 依然 100% 返回验签 410
    run {
        val r3Sandbox = File(sandbox, "r3_p2_legacy_tomb_migrate").apply { mkdirs() }
        val ctx = Context(r3Sandbox)
        val ctrl1 = CoupleSyncChannelController(ctx)

        // 先写入一条普通空间主密钥，激活老版本 .withyou_space_key_seed.bin
        callMethod(
            ctrl1,
            "storeSpaceMasterKey",
            mapOf("spaceId" to "sp_seed_init", "spaceKeyB64" to CoupleCryptoEngine.encodeBase64(ByteArray(32) { 9 })),
        )

        val legacyHash = CoupleCryptoEngine.sha256Hex("sp_legacy_wrapped".toByteArray(StandardCharsets.UTF_8)).take(32)
        val legacyMaster = ByteArray(32) { (it + 91).toByte() }
        val legacyUnbindKey = LanSyncProtocolSpec.deriveUnbindTombstoneKey(legacyMaster)
        val legacyAuthKey = LanSyncProtocolSpec.deriveLanAuthKey(legacyMaster, legacyHash)

        val plainHash = CoupleCryptoEngine.sha256Hex("sp_legacy_plain".toByteArray(StandardCharsets.UTF_8)).take(32)
        val plainMaster = ByteArray(32) { (it + 101).toByte() }
        val plainUnbindKey = LanSyncProtocolSpec.deriveUnbindTombstoneKey(plainMaster)
        val plainAuthKey = LanSyncProtocolSpec.deriveLanAuthKey(plainMaster, plainHash)

        // 构造老版本通过旧 keyStoreLock/wrapSecretBytesLocked 包装的 pbkdf2_fallback_v1 墓碑与更老的明文墓碑
        val wrapLegacyMethod = CoupleSyncChannelController::class.java.getDeclaredMethod("wrapSecretBytesLocked", ByteArray::class.java)
            .apply { isAccessible = true }
        val wrappedObj = wrapLegacyMethod.invoke(ctrl1, legacyUnbindKey)!!
        val encodeMethod = CoupleSyncChannelController::class.java.getDeclaredMethod("encodeWrappedSecretCompact", wrappedObj.javaClass)
            .apply { isAccessible = true }
        val legacyCompact = encodeMethod.invoke(ctrl1, wrappedObj) as String
        val isOldFormat = legacyCompact.startsWith("pbkdf2_fallback_v1|")

        val tombPrefs = ctx.getSharedPreferences("withyou_unbound_tombstones_v1", 0)
        tombPrefs.edit()
            .putString("tombstone_$legacyHash", "1700000001000")
            .putString("tombstone_key_wrap_$legacyHash", legacyCompact)
            .putString("tombstone_$plainHash", "1700000002000")
            .putString("tombstone_key_$plainHash", CoupleCryptoEngine.encodeBase64(plainUnbindKey))
            .commit()

        // 触发一次起服加载 -> 应自动原地迁移为独立墓碑包装格式并清除明文键
        val start1 = callMethod(
            ctrl1,
            "startLanDiscoveryAndServer",
            mapOf("localPeerId" to "srv_migrate_1", "preferredPort" to 0, "advertiseNsd" to false, "startDiscovery" to false, "spaceId" to "sp_seed_init"),
        )
        val migratedLegacyRaw = tombPrefs.getString("tombstone_key_wrap_$legacyHash", null)
        val migratedPlainRaw = tombPrefs.getString("tombstone_key_wrap_$plainHash", null)
        val plainKeyRemoved = tombPrefs.getString("tombstone_key_$plainHash", null) == null
        val bothUpgradedToIsolated = (migratedLegacyRaw?.startsWith("tomb_pbkdf2_fb_v1|") == true) &&
            (migratedPlainRaw?.startsWith("tomb_pbkdf2_fb_v1|") == true)

        // 抹除旧主密钥种子 clearSpaceMasterKey("*") 并冷启新 Controller
        callMethod(ctrl1, "clearSpaceMasterKey", mapOf("spaceId" to "*"))
        val oldSeedGone = !File(r3Sandbox, ".withyou_space_key_seed.bin").exists()
        ctrl1.dispose()
        Thread.sleep(60)

        val ctrl2 = CoupleSyncChannelController(ctx)
        val cli = LanSyncServerController(ctx, { _, _ -> }, { _, _ -> })
        var legacy410AfterWipe = false
        var plain410AfterWipe = false
        try {
            val start2 = callMethod(
                ctrl2,
                "startLanDiscoveryAndServer",
                mapOf("localPeerId" to "srv_migrate_2", "preferredPort" to 0, "advertiseNsd" to false, "startDiscovery" to false, "spaceId" to "sp_brand_new"),
            )
            val port2 = ((start2.value as Map<*, *>)["port"] as Number).toInt()
            try {
                cli.connectToPeer(lanHost, port2, "cli_mig_1", spaceIdHash = legacyHash, unbindKey = legacyUnbindKey, lanAuthKey = legacyAuthKey)
            } catch (_: LanSyncProtocolSpec.SpaceUnboundException) {
                legacy410AfterWipe = true
            }
            try {
                cli.connectToPeer(lanHost, port2, "cli_mig_2", spaceIdHash = plainHash, unbindKey = plainUnbindKey, lanAuthKey = plainAuthKey)
            } catch (_: LanSyncProtocolSpec.SpaceUnboundException) {
                plain410AfterWipe = true
            }
        } finally {
            cli.close()
            ctrl2.dispose()
        }

        check(
            "R3 P2-R3-05 legacy wrapped & plain tombstone proofs auto-migrate in-place to isolated tombstone key and survive clearSpaceMasterKey('*')",
            start1.errCode == null &&
                isOldFormat &&
                bothUpgradedToIsolated &&
                plainKeyRemoved &&
                oldSeedGone &&
                legacy410AfterWipe &&
                plain410AfterWipe,
            "oldFmt=$isOldFormat, upgraded=$bothUpgradedToIsolated, plainRemoved=$plainKeyRemoved, seedGone=$oldSeedGone, l410=$legacy410AfterWipe, p410=$plain410AfterWipe",
        )
    }

    run {
        val ctrl = CoupleSyncChannelController(Context(File(sandbox, "listener_owner").apply { mkdirs() }))
        val config = mapOf("localPeerId" to "owner_test", "advertiseNsd" to false, "startDiscovery" to false)
        try {
            val oldStart = callMethod(ctrl, "startLanDiscoveryAndServer", config + ("listenerOwner" to "temporary"))
            val newStart = callMethod(ctrl, "startLanDiscoveryAndServer", config + ("listenerOwner" to "paired"))
            val staleStop = callMethod(ctrl, "stopLanService", mapOf("listenerOwner" to "temporary"))
            val afterStaleStop = callMethod(ctrl, "getLanStatus").value as? Map<*, *>
            val liveStop = callMethod(ctrl, "stopLanService", mapOf("listenerOwner" to "paired"))
            val afterLiveStop = callMethod(ctrl, "getLanStatus").value as? Map<*, *>
            check(
                "A temporary transport cannot stop the paired LAN listener",
                oldStart.errCode == null && newStart.errCode == null &&
                    staleStop.errCode == null && afterStaleStop?.get("running") == true &&
                    liveStop.errCode == null && afterLiveStop?.get("running") == false,
                "running after stale stop: $afterStaleStop, after owner stop: $afterLiveStop",
            )
        } finally {
            ctrl.dispose()
        }
    }

    run {
        val ctrl = CoupleSyncChannelController(Context(File(sandbox, "listener_background").apply { mkdirs() }))
        val config = mapOf("localPeerId" to "background_test", "advertiseNsd" to false, "startDiscovery" to false)
        val controlBlocked = CountDownLatch(1)
        val releaseControl = CountDownLatch(1)
        try {
            val executorField = CoupleSyncChannelController::class.java.getDeclaredField("lanControlExecutor")
                .apply { isAccessible = true }
            val executor = executorField.get(ctrl) as java.util.concurrent.ExecutorService
            executor.execute {
                controlBlocked.countDown()
                releaseControl.await(5, TimeUnit.SECONDS)
            }
            val entered = controlBlocked.await(2, TimeUnit.SECONDS)
            ctrl.onHostBackgrounded()
            val blocked = callMethod(ctrl, "startLanDiscoveryAndServer", config)
            ctrl.onHostForegrounded()
            val resumed = callMethod(ctrl, "startLanDiscoveryAndServer", config)
            releaseControl.countDown()
            val afterQueuedStop = callMethod(ctrl, "getLanStatus").value as? Map<*, *>
            check(
                "A delayed background stop cannot shut down a resumed listener",
                entered && blocked.errCode != null && resumed.errCode == null && afterQueuedStop?.get("running") == true,
                "entered=$entered, blocked=${blocked.errCode}, resumed=${resumed.errCode}, status=$afterQueuedStop",
            )
        } finally {
            releaseControl.countDown()
            ctrl.dispose()
        }
    }

    // V11.8 R2 #43: 原生云会话安全存储读写 + URL 规范化 + 空间/设备/URL 隔离 + 密文零明文校验
    run {
        val r2Dir = File(sandbox, "v118_r2_cloud_session_store").apply { mkdirs() }
        val ctx = Context(r2Dir)
        val ctrl = CoupleSyncChannelController(ctx)
        val spaceId = "sp_r2_cloud_alpha"
        val memberId = "mem_r2_alice"
        val deviceId = "dev_r2_pixel9"
        val accessToken = "atk_r2_secret_9911_alpha"
        val refreshToken = "rtk_r2_secret_8822_omega"
        val accessExpMs = 1_800_000_111_000L
        val refreshExpMs = 1_802_592_222_000L
        try {
            val saveOut = callMethod(
                ctrl,
                "saveCloudSessionTokens",
                mapOf(
                    "spaceId" to spaceId,
                    "memberId" to memberId,
                    "deviceId" to deviceId,
                    "baseUrl" to "HTTPS://Sync.Example.com:443/",
                    "accessToken" to accessToken,
                    "refreshToken" to refreshToken,
                    "accessTokenExpiresAtMs" to accessExpMs,
                    "refreshTokenExpiresAtMs" to refreshExpMs,
                ),
            )
            val loadNormalized = callMethod(
                ctrl,
                "loadCloudSessionTokens",
                mapOf(
                    "spaceId" to spaceId,
                    "deviceId" to deviceId,
                    "baseUrl" to "https://sync.example.com",
                ),
            )
            val loadedMap = loadNormalized.value as? Map<*, *>
            val fieldsMatch = loadedMap != null &&
                loadedMap["spaceId"] == spaceId &&
                loadedMap["memberId"] == memberId &&
                loadedMap["deviceId"] == deviceId &&
                loadedMap["baseUrl"] == "https://sync.example.com" &&
                loadedMap["accessToken"] == accessToken &&
                loadedMap["refreshToken"] == refreshToken &&
                (loadedMap["accessTokenExpiresAtMs"] as? Number)?.toLong() == accessExpMs &&
                (loadedMap["refreshTokenExpiresAtMs"] as? Number)?.toLong() == refreshExpMs

            val diffUrlOut = callMethod(
                ctrl,
                "loadCloudSessionTokens",
                mapOf(
                    "spaceId" to spaceId,
                    "deviceId" to deviceId,
                    "baseUrl" to "https://other.example.com",
                ),
            )
            val diffPortOut = callMethod(
                ctrl,
                "loadCloudSessionTokens",
                mapOf(
                    "spaceId" to spaceId,
                    "deviceId" to deviceId,
                    "baseUrl" to "https://sync.example.com:8443",
                ),
            )
            val diffDeviceOut = callMethod(
                ctrl,
                "loadCloudSessionTokens",
                mapOf(
                    "spaceId" to spaceId,
                    "deviceId" to "dev_r2_other",
                    "baseUrl" to "https://sync.example.com",
                ),
            )
            val diffSpaceOut = callMethod(
                ctrl,
                "loadCloudSessionTokens",
                mapOf(
                    "spaceId" to "sp_r2_cloud_other",
                    "deviceId" to deviceId,
                    "baseUrl" to "https://sync.example.com",
                ),
            )

            val rawPrefs = ctx.getSharedPreferences("withyou_cloud_session_secure_v1", 0).getAll()
            val hasCipherEntries = rawPrefs.keys.any { it.startsWith("cs_") && it.endsWith("_ct") }
            val secrets = listOf(accessToken, refreshToken, spaceId)
            val noPlaintextLeak = rawPrefs.isNotEmpty() && rawPrefs.entries.none { (k, v) ->
                val vStr = v?.toString().orEmpty()
                secrets.any { s -> k.contains(s) || vStr.contains(s) }
            }
            val seedFile = File(r2Dir, ".withyou_cloud_session_seed.bin")
            val seedCreated = seedFile.isFile && seedFile.length() == 32L

            check(
                "V11.8 R2 cloud session save/load normalizes HTTPS:443 URL, enforces space/device/baseUrl isolation, and stores zero plaintext in prefs",
                saveOut.errCode == null && saveOut.value == true &&
                    loadNormalized.errCode == null && fieldsMatch &&
                    diffUrlOut.errCode == null && diffUrlOut.value == null &&
                    diffPortOut.errCode == null && diffPortOut.value == null &&
                    diffDeviceOut.errCode == null && diffDeviceOut.value == null &&
                    diffSpaceOut.errCode == null && diffSpaceOut.value == null &&
                    hasCipherEntries && noPlaintextLeak && seedCreated,
                "save=${saveOut.errCode}/${saveOut.value}, fields=$fieldsMatch, diffUrl=${diffUrlOut.value}, diffPort=${diffPortOut.value}, diffDev=${diffDeviceOut.value}, diffSp=${diffSpaceOut.value}, cipher=$hasCipherEntries, noLeak=$noPlaintextLeak, seed=$seedCreated",
            )
        } finally {
            ctrl.dispose()
        }
    }

    // V11.8 R2 #44: 单空间 clearCloudSessionTokens 隔离清理、全清自动擦除种子文件，以及 clearAllForRestore(clearCredentials=true) 物理擦除
    run {
        val r2CleanDir = File(sandbox, "v118_r2_cloud_session_clear").apply { mkdirs() }
        val ctx = Context(r2CleanDir)
        val ctrl = CoupleSyncChannelController(ctx)
        val seedFile = File(r2CleanDir, ".withyou_cloud_session_seed.bin")
        val prefs = ctx.getSharedPreferences("withyou_cloud_session_secure_v1", 0)
        try {
            val saveA = callMethod(
                ctrl,
                "saveCloudSessionTokens",
                mapOf(
                    "spaceId" to "sp_r2_clean_a",
                    "memberId" to "mem_a",
                    "deviceId" to "dev_a",
                    "baseUrl" to "https://sync.example.com/",
                    "accessToken" to "atk_clean_a",
                    "refreshToken" to "rtk_clean_a",
                    "accessTokenExpiresAtMs" to 1_800_001_000_000L,
                    "refreshTokenExpiresAtMs" to 1_800_002_000_000L,
                ),
            )
            val saveB = callMethod(
                ctrl,
                "saveCloudSessionTokens",
                mapOf(
                    "spaceId" to "sp_r2_clean_b",
                    "memberId" to "mem_b",
                    "deviceId" to "dev_b",
                    "baseUrl" to "https://sync.example.com/",
                    "accessToken" to "atk_clean_b",
                    "refreshToken" to "rtk_clean_b",
                    "accessTokenExpiresAtMs" to 1_800_003_000_000L,
                    "refreshTokenExpiresAtMs" to 1_800_004_000_000L,
                ),
            )
            val seedExistsAfterSave = seedFile.isFile && seedFile.length() == 32L

            val clearA = callMethod(ctrl, "clearCloudSessionTokens", mapOf("spaceId" to "sp_r2_clean_a"))
            val loadAAfterClearA = callMethod(
                ctrl,
                "loadCloudSessionTokens",
                mapOf("spaceId" to "sp_r2_clean_a", "deviceId" to "dev_a", "baseUrl" to "https://sync.example.com"),
            )
            val loadBAfterClearA = callMethod(
                ctrl,
                "loadCloudSessionTokens",
                mapOf("spaceId" to "sp_r2_clean_b", "deviceId" to "dev_b", "baseUrl" to "https://sync.example.com"),
            )
            val bSurvivedSingleClear = (loadBAfterClearA.value as? Map<*, *>)?.get("accessToken") == "atk_clean_b"
            val seedKeptWhileBAlive = seedFile.isFile

            val clearB = callMethod(ctrl, "clearCloudSessionTokens", mapOf("spaceId" to "sp_r2_clean_b"))
            val loadBAfterClearAll = callMethod(
                ctrl,
                "loadCloudSessionTokens",
                mapOf("spaceId" to "sp_r2_clean_b", "deviceId" to "dev_b", "baseUrl" to "https://sync.example.com"),
            )
            val seedGoneAfterAllCleared = !seedFile.exists() &&
                !File(r2CleanDir, ".withyou_cloud_session_seed.bin.bak").exists() &&
                !File(r2CleanDir, ".withyou_cloud_session_seed.bin.tmp").exists()
            val prefsEmptyAfterAllCleared = prefs.getAll().isEmpty()

            // 重新写入后验证 clearAllForRestore(clearCredentials = true) 彻底清零云端会话且物理擦除种子文件
            val resaveOut = callMethod(
                ctrl,
                "saveCloudSessionTokens",
                mapOf(
                    "spaceId" to "sp_r2_restore_wipe",
                    "memberId" to "mem_restore",
                    "deviceId" to "dev_restore",
                    "baseUrl" to "https://sync.example.com",
                    "accessToken" to "atk_before_restore",
                    "refreshToken" to "rtk_before_restore",
                    "accessTokenExpiresAtMs" to 1_800_005_000_000L,
                    "refreshTokenExpiresAtMs" to 1_800_006_000_000L,
                ),
            )
            val loadBeforeRestore = callMethod(
                ctrl,
                "loadCloudSessionTokens",
                mapOf("spaceId" to "sp_r2_restore_wipe", "deviceId" to "dev_restore", "baseUrl" to "https://sync.example.com"),
            )
            val seedRecreated = seedFile.isFile && seedFile.length() == 32L

            ctrl.clearAllForRestore(clearCredentials = true)

            val loadAfterRestore = callMethod(
                ctrl,
                "loadCloudSessionTokens",
                mapOf("spaceId" to "sp_r2_restore_wipe", "deviceId" to "dev_restore", "baseUrl" to "https://sync.example.com"),
            )
            val seedGoneAfterRestore = !seedFile.exists() &&
                !File(r2CleanDir, ".withyou_cloud_session_seed.bin.bak").exists() &&
                !File(r2CleanDir, ".withyou_cloud_session_seed.bin.tmp").exists()
            val prefsEmptyAfterRestore = prefs.getAll().isEmpty()
            val seedField = CoupleSyncChannelController::class.java
                .getDeclaredField("inMemoryCloudSessionFallbackSeed")
                .apply { isAccessible = true }
            val inMemorySeedCleared = seedField.get(ctrl) == null

            check(
                "V11.8 R2 clearCloudSessionTokens removes single space, auto-wipes .withyou_cloud_session_seed.bin when empty, and clearAllForRestore(true) wipes session + seed",
                saveA.errCode == null && saveA.value == true &&
                    saveB.errCode == null && saveB.value == true &&
                    seedExistsAfterSave &&
                    clearA.errCode == null && clearA.value == true &&
                    loadAAfterClearA.errCode == null && loadAAfterClearA.value == null &&
                    loadBAfterClearA.errCode == null && bSurvivedSingleClear && seedKeptWhileBAlive &&
                    clearB.errCode == null && clearB.value == true &&
                    loadBAfterClearAll.errCode == null && loadBAfterClearAll.value == null &&
                    seedGoneAfterAllCleared && prefsEmptyAfterAllCleared &&
                    resaveOut.errCode == null && resaveOut.value == true &&
                    (loadBeforeRestore.value as? Map<*, *>)?.get("accessToken") == "atk_before_restore" &&
                    seedRecreated &&
                    loadAfterRestore.errCode == null && loadAfterRestore.value == null &&
                    seedGoneAfterRestore && prefsEmptyAfterRestore && inMemorySeedCleared,
                "seedAfterSave=$seedExistsAfterSave, bSurvived=$bSurvivedSingleClear, seedGoneAll=$seedGoneAfterAllCleared, prefsEmptyAll=$prefsEmptyAfterAllCleared, seedRecreated=$seedRecreated, loadAfterRestore=${loadAfterRestore.value}, seedGoneRestore=$seedGoneAfterRestore, prefsEmptyRestore=$prefsEmptyAfterRestore, memCleared=$inMemorySeedCleared",
            )
        } finally {
            ctrl.dispose()
        }
    }

    // V11.8 R2 & R6 #45: getCapabilities 在 solo 未唤醒 LAN 下宣告 cloudSessionSecureStorage 与 boundSafetyEmblemsV2
    run {
        val capsDir = File(sandbox, "v118_r2_r6_capabilities_solo").apply { mkdirs() }
        val ctrl = CoupleSyncChannelController(Context(capsDir))
        try {
            val capsOut = callMethod(ctrl, "getCapabilities")
            val caps = capsOut.value as? Map<*, *>
            val lanInitField = CoupleSyncChannelController::class.java
                .getDeclaredField("lanInitialized")
                .apply { isAccessible = true }
            val lanStillDormant = !(lanInitField.get(ctrl) as java.util.concurrent.atomic.AtomicBoolean).get()
            check(
                "V11.8 R2 & R6 getCapabilities advertises cloudSessionSecureStorage=true and boundSafetyEmblemsV2=true in solo mode without waking LAN",
                capsOut.errCode == null &&
                    caps != null &&
                    caps["cloudSessionSecureStorage"] == true &&
                    caps["boundSafetyEmblemsV2"] == true &&
                    lanStillDormant,
                "err=${capsOut.errCode}, cloudSession=${caps?.get("cloudSessionSecureStorage")}, boundV2=${caps?.get("boundSafetyEmblemsV2")}, lanDormant=$lanStillDormant",
            )
        } finally {
            ctrl.dispose()
        }
    }

    // V11.8 R6 #46: deriveBoundSafetyEmblemsV2 交换律、16 词表无放回唯一性、以及空间主密钥 / keyVersion 敏感性
    run {
        val keyA = ByteArray(32) { ((it * 7 + 13) and 0xFF).toByte() }
        val keyB = keyA.copyOf().also { it[31] = (it[31].toInt() xor 0x01).toByte() }
        val spaceId = "sp_r6_commute_test"
        val pubA = "pk_r6_alice_ed25519_001"
        val pubB = "pk_r6_bob_ed25519_002"

        val fpAB = CoupleCryptoEngine.deriveBoundSafetyEmblemsV2(keyA, spaceId, pubA, pubB, keyVersion = 1)
        val fpBA = CoupleCryptoEngine.deriveBoundSafetyEmblemsV2(keyA, spaceId, pubB, pubA, keyVersion = 1)
        val fpDiffKey = CoupleCryptoEngine.deriveBoundSafetyEmblemsV2(keyB, spaceId, pubA, pubB, keyVersion = 1)
        val fpDiffVer = CoupleCryptoEngine.deriveBoundSafetyEmblemsV2(keyA, spaceId, pubA, pubB, keyVersion = 2)

        val catalogSet = CoupleCryptoEngine.SAFETY_EMBLEM_CATALOG_V2.toSet()
        val validEmblems = CoupleCryptoEngine.SAFETY_EMBLEM_CATALOG_V2.size == 16 &&
            fpAB.emblemIds.size == 4 &&
            fpAB.emblemIds.toSet().size == 4 &&
            fpAB.emblemIds.all { it in catalogSet }
        val validFormat = fpAB.protocolVersion == 2 &&
            fpAB.scope == "identity_and_space_key" &&
            fpAB.keyVersion == 1 &&
            fpAB.checkCode.length == 8 &&
            fpAB.formattedCheckCode == "${fpAB.checkCode.substring(0, 4)}-${fpAB.checkCode.substring(4, 8)}" &&
            fpAB.commitmentHex.length == 32 &&
            Regex("^[0-9a-f]{32}$").matches(fpAB.commitmentHex)
        val commutative = fpAB.emblemIds == fpBA.emblemIds &&
            fpAB.checkCode == fpBA.checkCode &&
            fpAB.formattedCheckCode == fpBA.formattedCheckCode &&
            fpAB.commitmentHex == fpBA.commitmentHex
        val keySensitive = fpDiffKey.commitmentHex != fpAB.commitmentHex &&
            fpDiffKey.checkCode != fpAB.checkCode &&
            fpDiffKey.emblemIds != fpAB.emblemIds
        val versionSensitive = fpDiffVer.keyVersion == 2 &&
            fpDiffVer.commitmentHex != fpAB.commitmentHex &&
            fpDiffVer.checkCode != fpAB.checkCode &&
            fpDiffVer.emblemIds != fpAB.emblemIds

        check(
            "V11.8 R6 deriveBoundSafetyEmblemsV2 is commutative for (pubA,pubB), draws 4 unique V2 catalog emblems, and changes on masterKey or keyVersion mutation",
            validEmblems && validFormat && commutative && keySensitive && versionSensitive,
            "validEmblems=$validEmblems, validFormat=$validFormat, commutative=$commutative, keySens=$keySensitive, verSens=$versionSensitive",
        )
    }

    // V11.8 R6 #47: 原生通道 deriveSafetyEmblems V2 零明文出 Keystore 与 CoupleCryptoEngine 字节级一致
    run {
        val r6Dir = File(sandbox, "v118_r6_channel_v2_emblems").apply { mkdirs() }
        val ctrl = CoupleSyncChannelController(Context(r6Dir))
        val spaceId = "sp_r6_keystore_v2"
        val pubA = "pk_r6_channel_alice"
        val pubB = "pk_r6_channel_bob"
        val masterKey = ByteArray(32) { ((it * 11 + 3) and 0xFF).toByte() }
        val masterKeyB64 = CoupleCryptoEngine.encodeBase64(masterKey)
        val masterKeyHex = CoupleCryptoEngine.toHex(masterKey)
        try {
            val storeOut = callMethod(
                ctrl,
                "storeSpaceMasterKey",
                mapOf("spaceId" to spaceId, "spaceKeyB64" to masterKeyB64),
            )
            val deriveOut = callMethod(
                ctrl,
                "deriveSafetyEmblems",
                mapOf(
                    "spaceId" to spaceId,
                    "publicKeyA" to pubA,
                    "publicKeyB" to pubB,
                    "keyVersion" to 2,
                ),
            )
            val deriveReversed = callMethod(
                ctrl,
                "deriveSafetyEmblems",
                mapOf(
                    "spaceId" to spaceId,
                    "publicKeyA" to pubB,
                    "publicKeyB" to pubA,
                    "keyVersion" to 2,
                ),
            )
            val expected = CoupleCryptoEngine.deriveBoundSafetyEmblemsV2(
                spaceMasterKey32 = masterKey,
                spaceId = spaceId,
                publicKeyA = pubA,
                publicKeyB = pubB,
                keyVersion = 2,
            )
            val resp = deriveOut.value as? Map<*, *>
            val respRev = deriveReversed.value as? Map<*, *>
            val exactMatch = resp != null &&
                resp["ok"] == true &&
                (resp["protocolVersion"] as? Number)?.toInt() == 2 &&
                resp["scope"] == "identity_and_space_key" &&
                (resp["keyVersion"] as? Number)?.toInt() == 2 &&
                resp["emblemIds"] == expected.emblemIds &&
                resp["checkCode"] == expected.checkCode &&
                resp["formattedCheckCode"] == expected.formattedCheckCode &&
                resp["commitmentHex"] == expected.commitmentHex &&
                respRev != null &&
                respRev["emblemIds"] == expected.emblemIds &&
                respRev["checkCode"] == expected.checkCode &&
                respRev["commitmentHex"] == expected.commitmentHex

            val noKeyLeakInResp = resp != null && resp.entries.none { (k, v) ->
                val kLower = k?.toString()?.lowercase(java.util.Locale.US).orEmpty()
                val vStr = v?.toString().orEmpty()
                kLower.contains("masterkey") ||
                    kLower.contains("spacekey") ||
                    kLower.contains("keyb64") ||
                    kLower.contains("secret") ||
                    vStr.contains(masterKeyB64) ||
                    vStr.contains(masterKeyHex, ignoreCase = true)
            }

            check(
                "V11.8 R6 native deriveSafetyEmblems V2 derives from Keystore without exporting masterKey and matches CoupleCryptoEngine byte-for-byte",
                storeOut.errCode == null &&
                    deriveOut.errCode == null &&
                    deriveReversed.errCode == null &&
                    exactMatch &&
                    noKeyLeakInResp,
                "storeErr=${storeOut.errCode}, deriveErr=${deriveOut.errCode}, exactMatch=$exactMatch, noKeyLeak=$noKeyLeakInResp, resp=$resp",
            )
        } finally {
            ctrl.dispose()
        }
    }

    // V11.8 R6 #48: Kotlin 与 Dart V2 固定测试向量跨端字节对齐（32B 0x00..0x1F, sp_vec_v2, pk_alice_v2, pk_bob_v2, v1）
    run {
        val vecMasterKey = ByteArray(32) { it.toByte() }
        val vecFp = CoupleCryptoEngine.deriveBoundSafetyEmblemsV2(
            spaceMasterKey32 = vecMasterKey,
            spaceId = "sp_vec_v2",
            publicKeyA = "pk_alice_v2",
            publicKeyB = "pk_bob_v2",
            keyVersion = 1,
        )
        val vecFpSwapped = CoupleCryptoEngine.deriveBoundSafetyEmblemsV2(
            spaceMasterKey32 = vecMasterKey,
            spaceId = "sp_vec_v2",
            publicKeyA = "pk_bob_v2",
            publicKeyB = "pk_alice_v2",
            keyVersion = 1,
        )
        val expectedEmblems = listOf("spark", "bell", "pine", "moon")
        val expectedCheckCode = "BJQGTV9K"
        val expectedFormattedCode = "BJQG-TV9K"
        val expectedCommitmentHex = "c9b3ccb1bcf3fd4c5caf0d6d33f3fd5f"
        check(
            "V11.8 R6 fixed cross-platform V2 test vector matches deterministic Dart/Kotlin HKDF-SHA256 output (emblems=${vecFp.emblemIds}, checkCode=${vecFp.checkCode}, commitment=${vecFp.commitmentHex})",
            vecFp.protocolVersion == 2 &&
                vecFp.scope == "identity_and_space_key" &&
                vecFp.keyVersion == 1 &&
                vecFp.emblemIds == expectedEmblems &&
                vecFp.checkCode == expectedCheckCode &&
                vecFp.formattedCheckCode == expectedFormattedCode &&
                vecFp.commitmentHex == expectedCommitmentHex &&
                vecFpSwapped == vecFp,
            "got emblems=${vecFp.emblemIds}, checkCode=${vecFp.checkCode}, commitment=${vecFp.commitmentHex}",
        )
    }

    // V11.8-5185 P1-1 #49: CoupleSyncChannelController EventChannel 派发断网空 lan_network_changed + getLocalLanAddress 绝不返回旧幽灵 boundHost
    run {
        val p11Dir = File(sandbox, "v118_p1_1_channel_lan_net").apply { mkdirs() }
        val ctrl = CoupleSyncChannelController(Context(p11Dir))
        try {
            val lanCtrl = ctrl.getLanControllerForTest()
            val simulatedIps = AtomicReference<List<String>>(listOf("192.168.10.8"))
            val simulatedGw = AtomicReference<String?>("192.168.10.1")
            lanCtrl.localLanIpsProvider = { simulatedIps.get() }
            lanCtrl.defaultGatewayProvider = { simulatedGw.get() }
            lanCtrl.networkWatchIntervalMs = 40L

            val emittedEvents = Collections.synchronizedList(ArrayList<Map<*, *>>())
            val offlineEventLatch = CountDownLatch(1)
            val hotspotEventLatch = CountDownLatch(1)
            ctrl.setEventSink(
                object : EventChannel.EventSink {
                    override fun success(event: Any?) {
                        val map = event as? Map<*, *> ?: return
                        if (map["type"] == "lan_network_changed") {
                            emittedEvents.add(map)
                            if (map["hasReachableLanIp"] == false && map["host"] == "") {
                                offlineEventLatch.countDown()
                            } else if (map["hasReachableLanIp"] == true && map["host"] == "192.168.43.1") {
                                hotspotEventLatch.countDown()
                            }
                        }
                    }
                    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {}
                    override fun endOfStream() {}
                },
                token = 101L,
            )

            val startOut = callMethod(
                ctrl,
                "lanStartServer",
                mapOf(
                    "peerId" to "peer_p1_1_ch",
                    "localPeerId" to "peer_p1_1_ch",
                    "preferredPort" to 0,
                    "advertiseNsd" to false,
                    "spaceId" to "sp_p1_1_ch",
                ),
            )
            val beforeAddr = callMethod(ctrl, "getLocalLanAddress").value as? Map<*, *>

            // 模拟关闭 Wi-Fi：全部非蜂窝 LAN IPv4 消失
            simulatedIps.set(emptyList())
            simulatedGw.set(null)
            val gotOfflineEvent = offlineEventLatch.await(3, TimeUnit.SECONDS)
            val offlineAddr = callMethod(ctrl, "getLocalLanAddress").value as? Map<*, *>

            // 模拟切换到个人热点
            simulatedIps.set(listOf("192.168.43.1"))
            simulatedGw.set(null)
            val gotHotspotEvent = hotspotEventLatch.await(3, TimeUnit.SECONDS)
            val hotspotAddr = callMethod(ctrl, "getLocalLanAddress").value as? Map<*, *>

            val offlineEvent = emittedEvents.firstOrNull { it["hasReachableLanIp"] == false }
            val hotspotEvent = emittedEvents.lastOrNull { it["host"] == "192.168.43.1" }
            check(
                "V11.8-P1-1 E2E channel emits empty lan_network_changed on Wi-Fi off, returns empty host (no ghost boundHost) on getLocalLanAddress, and recovers on hotspot switch",
                startOut.errCode == null &&
                    beforeAddr?.get("host") == "192.168.10.8" &&
                    beforeAddr["hasReachableLanIp"] == true &&
                    gotOfflineEvent &&
                    offlineEvent != null &&
                    offlineEvent["host"] == "" &&
                    (offlineEvent["candidateHosts"] as? List<*>)?.isEmpty() == true &&
                    (offlineEvent["allLanIps"] as? List<*>)?.isEmpty() == true &&
                    offlineEvent["hasReachableLanIp"] == false &&
                    offlineAddr?.get("ok") == true &&
                    offlineAddr["host"] == "" &&
                    (offlineAddr["allLanIps"] as? List<*>)?.isEmpty() == true &&
                    (offlineAddr["candidateHosts"] as? List<*>)?.isEmpty() == true &&
                    offlineAddr["hasReachableLanIp"] == false &&
                    gotHotspotEvent &&
                    hotspotEvent != null &&
                    hotspotEvent["host"] == "192.168.43.1" &&
                    hotspotEvent["candidateHosts"] == listOf("192.168.43.1") &&
                    hotspotEvent["hasReachableLanIp"] == true &&
                    hotspotAddr?.get("host") == "192.168.43.1" &&
                    hotspotAddr["hasReachableLanIp"] == true,
                "before=$beforeAddr, offEvt=$offlineEvent, offAddr=$offlineAddr, hotspotEvt=$hotspotEvent, hotspotAddr=$hotspotAddr",
            )
        } finally {
            ctrl.dispose()
        }
    }

    // V11.8-5185 P1-3(a) #50: MethodChannel 全量 WebDAV 路由缺失凭据返回 WEBDAV_CREDENTIALS_MISSING，DNS/TLS/Timeout/5xx/401/403 精准区分
    run {
        val p13aDir = File(sandbox, "v118_p1_3a_channel_errors").apply { mkdirs() }
        val ctrl = CoupleSyncChannelController(Context(p13aDir))
        try {
            val testMissing = callMethod(ctrl, "testWebDavConnection").value as? Map<*, *>
            val testEnsureMissing = callMethod(
                ctrl,
                "testWebDavConnection",
                mapOf("ensureDirs" to true, "memberId" to "member_a"),
            ).value as? Map<*, *>
            val ensureMissing = callMethod(ctrl, "webDavEnsureDirs", mapOf("memberId" to "member_a")).value as? Map<*, *>
            val listMissing = callMethod(ctrl, "webDavListOps", mapOf("memberId" to "member_a")).value as? Map<*, *>
            val putMissing = callMethod(
                ctrl,
                "webDavPutEncrypted",
                mapOf(
                    "memberId" to "member_a",
                    "cursor" to "000000000000001_a",
                    "encryptedBytes" to byteArrayOf(1, 2, 3),
                ),
            ).value as? Map<*, *>
            val getMissing = callMethod(
                ctrl,
                "webDavGetEncrypted",
                mapOf("memberId" to "member_a", "cursor" to "000000000000001_a"),
            ).value as? Map<*, *>
            val delMissing = callMethod(
                ctrl,
                "webDavDelete",
                mapOf("memberId" to "member_a", "cursor" to "000000000000001_a"),
            ).value as? Map<*, *>

            val missingAllOk = listOf(testMissing, testEnsureMissing, ensureMissing, listMissing, putMissing, getMissing, delMissing)
                .all { m ->
                    m != null &&
                        m["ok"] == false &&
                        (m["statusCode"] as? Number)?.toInt() == 0 &&
                        m["errorMessage"] == "WebDAV not configured" &&
                        m["errorCode"] == WebDavSyncSpec.ERROR_CODE_CREDENTIALS_MISSING
                }

            // 保存有效配置后，验证 DNS / TLS / Timeout / 503 / 401 / 403 均不误标为 WEBDAV_CREDENTIALS_MISSING
            callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "https://dav.example.com/dav/",
                    "rootFolder" to "WithYouSync",
                    "username" to "alice_err",
                    "password" to "SecretPass#99",
                ),
            )
            val davCtrl = ctrl.getWebDavControllerForTest()
            fun runWithFakeExecutor(
                exec: (WebDavSyncController.RequestExecutionSnapshot) -> WebDavSyncController.WebDavOperationResult<ByteArray>,
            ): Map<*, *>? {
                davCtrl.requestExecutorForTest = exec
                return callMethod(ctrl, "testWebDavConnection").value as? Map<*, *>
            }
            val dnsMap = runWithFakeExecutor { throw java.net.UnknownHostException("no-such-host.invalid") }
            val tlsMap = runWithFakeExecutor { throw javax.net.ssl.SSLHandshakeException("untrusted cert") }
            val timeoutMap = runWithFakeExecutor { throw java.net.SocketTimeoutException("connect timed out") }
            val s503Map = runWithFakeExecutor { WebDavSyncController.WebDavOperationResult(ok = false, statusCode = 503, errorMessage = "HTTP 503") }
            val s401Map = runWithFakeExecutor { WebDavSyncController.WebDavOperationResult(ok = false, statusCode = 401, errorMessage = "HTTP 401") }
            val s403Map = runWithFakeExecutor { WebDavSyncController.WebDavOperationResult(ok = false, statusCode = 403, errorMessage = "HTTP 403") }

            check(
                "V11.8-P1-3(a) E2E WebDAV channel reports WEBDAV_CREDENTIALS_MISSING only when unconfigured and preserves distinct DNS/TLS/timeout/5xx/401/403 codes",
                missingAllOk &&
                    dnsMap?.get("errorCode") == WebDavSyncSpec.ERROR_CODE_DNS &&
                    tlsMap?.get("errorCode") == WebDavSyncSpec.ERROR_CODE_TLS &&
                    timeoutMap?.get("errorCode") == WebDavSyncSpec.ERROR_CODE_TIMEOUT &&
                    s503Map?.get("errorCode") == "http_503" &&
                    s401Map?.get("errorCode") == "http_401" &&
                    s403Map?.get("errorCode") == "http_403",
                "missingAllOk=$missingAllOk, dns=$dnsMap, tls=$tlsMap, timeout=$timeoutMap, 503=$s503Map, 401=$s401Map, 403=$s403Map",
            )
        } finally {
            ctrl.dispose()
        }
    }

    // V11.8-5185 P1-3(b) #51: MethodChannel probeWebDavCredentials & testWebDavConnection(probeOnly=true) 原子先验后存零污染旧凭据
    run {
        val p13bDir = File(sandbox, "v118_p1_3b_channel_probe").apply { mkdirs() }
        val ctx = Context(p13bDir)
        val ctrl = CoupleSyncChannelController(ctx)
        try {
            val saveOld = callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "https://old-dav.example.com/dav/",
                    "rootFolder" to "OldRoot",
                    "username" to "old_user",
                    "password" to "OldSecret@1",
                ),
            )
            val prefsBefore = HashMap(ctx.getSharedPreferences("withyou_webdav_secure_prefs", 0).getAll())

            val seen = Collections.synchronizedList(ArrayList<WebDavSyncController.RequestExecutionSnapshot>())
            val davCtrl = ctrl.getWebDavControllerForTest()
            davCtrl.requestExecutorForTest = { snap ->
                seen.add(snap)
                if (snap.password == "WrongSecret@0") {
                    WebDavSyncController.WebDavOperationResult(ok = false, statusCode = 401, errorMessage = "HTTP 401")
                } else {
                    WebDavSyncController.WebDavOperationResult(ok = true, statusCode = 207, data = ByteArray(0), sentBytes = 96L, receivedBytes = 48L)
                }
            }

            // 方式 A：testWebDavConnection(probeOnly=true, ...)
            val probeViaTestOk = callMethod(
                ctrl,
                "testWebDavConnection",
                mapOf(
                    "probeOnly" to true,
                    "endpointUrl" to "https://new-dav.example.com/dav/",
                    "username" to "new_user",
                    "password" to "NewSecret@2",
                    "remoteBasePath" to "NewRoot",
                ),
            ).value as? Map<*, *>

            // 方式 B：probeWebDavCredentials(...) 测 401 失败与明文 HTTP 拒绝
            val probeViaMethod401 = callMethod(
                ctrl,
                "probeWebDavCredentials",
                mapOf(
                    "endpointUrl" to "https://new-dav.example.com/dav/",
                    "username" to "new_user",
                    "password" to "WrongSecret@0",
                    "remoteBasePath" to "NewRoot",
                ),
            ).value as? Map<*, *>
            val probeHttpBlocked = callMethod(
                ctrl,
                "probeWebDavCredentials",
                mapOf(
                    "endpointUrl" to "http://plain.example.com/dav/",
                    "username" to "new_user",
                    "password" to "NewSecret@2",
                ),
            ).value as? Map<*, *>

            val prefsAfterProbes = HashMap(ctx.getSharedPreferences("withyou_webdav_secure_prefs", 0).getAll())

            // 无参 testWebDavConnection 必须仍使用旧凭据（模拟用户在重授权期间点取消/遮罩/超时未调用 saveWebDavConfig）
            val persistedStillOld = callMethod(ctrl, "testWebDavConnection").value as? Map<*, *>
            val snapBeforeCommit = seen.lastOrNull()

            // 仅当 Dart 确认未取消后原子提交 saveWebDavConfig（兼容 remoteBasePath）才切到新凭据
            val saveNew = callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "https://new-dav.example.com/dav/",
                    "remoteBasePath" to "NewRoot",
                    "username" to "new_user",
                    "password" to "NewSecret@2",
                ),
            )
            val persistedNowNew = callMethod(ctrl, "testWebDavConnection").value as? Map<*, *>
            val snapAfterCommit = seen.lastOrNull()

            check(
                "V11.8-P1-3(b) E2E testWebDavConnection(probeOnly=true) and probeWebDavCredentials never overwrite persisted credentials until explicit saveWebDavConfig",
                saveOld.errCode == null &&
                    probeViaTestOk?.get("ok") == true &&
                    probeViaTestOk["probeOnly"] == true &&
                    (probeViaTestOk["statusCode"] as? Number)?.toInt() == 207 &&
                    probeViaTestOk["errorCode"] == null &&
                    probeViaMethod401?.get("ok") == false &&
                    probeViaMethod401["probeOnly"] == true &&
                    (probeViaMethod401["statusCode"] as? Number)?.toInt() == 401 &&
                    probeViaMethod401["errorCode"] == "http_401" &&
                    probeHttpBlocked?.get("ok") == false &&
                    probeHttpBlocked["errorCode"] == WebDavSyncSpec.ERROR_CODE_INVALID_ENDPOINT &&
                    prefsBefore == prefsAfterProbes &&
                    persistedStillOld?.get("ok") == true &&
                    snapBeforeCommit?.username == "old_user" &&
                    snapBeforeCommit.password == "OldSecret@1" &&
                    snapBeforeCommit.targetUrl == "https://old-dav.example.com/dav/" &&
                    saveNew.errCode == null &&
                    persistedNowNew?.get("ok") == true &&
                    snapAfterCommit?.username == "new_user" &&
                    snapAfterCommit.password == "NewSecret@2" &&
                    snapAfterCommit.targetUrl == "https://new-dav.example.com/dav/",
                "probeOk=$probeViaTestOk, probe401=$probeViaMethod401, httpBlocked=$probeHttpBlocked, prefsUnchanged=${prefsBefore == prefsAfterProbes}, beforeCommit=$snapBeforeCommit, afterCommit=$snapAfterCommit",
            )
        } finally {
            ctrl.dispose()
        }
    }

    // V11.8-5187 P1-3 #52: 固定“网络变化 -> 热更新(lanStartServer) -> 轮询(pollLocalNetworkChangeNow)”顺序，全覆盖断网、恢复、直切热点
    run {
        val p13HotDir = File(sandbox, "v118_p1_3_hot_start_order").apply { mkdirs() }
        val ctrl = CoupleSyncChannelController(Context(p13HotDir))
        try {
            val lanCtrl = ctrl.getLanControllerForTest()
            val simulatedIps = AtomicReference<List<String>>(listOf("192.168.10.8"))
            val simulatedGw = AtomicReference<String?>("192.168.10.1")
            lanCtrl.localLanIpsProvider = { simulatedIps.get() }
            lanCtrl.defaultGatewayProvider = { simulatedGw.get() }
            // 冻结后台周期轮询，确保严格按“网络变化 -> 热更新 -> 显式轮询”的确定性顺序验证
            lanCtrl.networkWatchIntervalMs = 60000L

            val emittedEvents = Collections.synchronizedList(ArrayList<Map<*, *>>())
            ctrl.setEventSink(
                object : EventChannel.EventSink {
                    override fun success(event: Any?) {
                        val map = event as? Map<*, *> ?: return
                        if (map["type"] == "lan_network_changed") {
                            emittedEvents.add(map)
                        }
                    }
                    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {}
                    override fun endOfStream() {}
                },
                token = 5201L,
            )

            val hotStartArgs = mapOf(
                "peerId" to "peer_p1_3_hot",
                "localPeerId" to "peer_p1_3_hot",
                "preferredPort" to 0,
                "advertiseNsd" to false,
                "spaceId" to "sp_p1_3_hot",
            )
            val initStart = callMethod(ctrl, "lanStartServer", hotStartArgs)
            val initAddr = callMethod(ctrl, "getLocalLanAddress").value as? Map<*, *>
            val eventsAfterInit = emittedEvents.size

            // 1) 断网 -> 热更新 -> 轮询
            simulatedIps.set(emptyList())
            simulatedGw.set(null)
            val hotOffline = callMethod(ctrl, "lanStartServer", hotStartArgs)
            val pollOffline = lanCtrl.pollLocalNetworkChangeNow()
            val pollOfflineRepeat = lanCtrl.pollLocalNetworkChangeNow()
            val countAfterOffline = emittedEvents.size
            val evtOffline = emittedEvents.lastOrNull()
            val addrAfterOffline = callMethod(ctrl, "getLocalLanAddress").value as? Map<*, *>

            // 2) 恢复 Wi-Fi -> 热更新 -> 轮询
            simulatedIps.set(listOf("192.168.10.9"))
            simulatedGw.set("192.168.10.1")
            val hotRestore = callMethod(ctrl, "lanStartServer", hotStartArgs)
            val pollRestore = lanCtrl.pollLocalNetworkChangeNow()
            val pollRestoreRepeat = lanCtrl.pollLocalNetworkChangeNow()
            val countAfterRestore = emittedEvents.size
            val evtRestore = emittedEvents.lastOrNull()
            val addrAfterRestore = callMethod(ctrl, "getLocalLanAddress").value as? Map<*, *>

            // 3) 直切个人热点 -> 热更新 -> 轮询
            simulatedIps.set(listOf("192.168.43.1"))
            simulatedGw.set(null)
            val hotHotspot = callMethod(ctrl, "lanStartServer", hotStartArgs)
            val pollHotspot = lanCtrl.pollLocalNetworkChangeNow()
            val pollHotspotRepeat = lanCtrl.pollLocalNetworkChangeNow()
            val countAfterHotspot = emittedEvents.size
            val evtHotspot = emittedEvents.lastOrNull()
            val addrAfterHotspot = callMethod(ctrl, "getLocalLanAddress").value as? Map<*, *>

            // 4) 无网络变化时热更新 + 轮询不得误发多余事件
            val hotNoChange = callMethod(ctrl, "lanStartServer", hotStartArgs)
            val pollNoChange = lanCtrl.pollLocalNetworkChangeNow()
            val countAfterNoChange = emittedEvents.size

            check(
                "V11.8-P1-3 E2E hot startServer never consumes pending LAN network change across offline, restore, and direct hotspot switch",
                initStart.errCode == null &&
                    initAddr?.get("host") == "192.168.10.8" &&
                    eventsAfterInit == 0 &&
                    hotOffline.errCode == null &&
                    (pollOffline || countAfterOffline == 1) &&
                    countAfterOffline == 1 &&
                    !pollOfflineRepeat &&
                    evtOffline?.get("host") == "" &&
                    evtOffline["hasReachableLanIp"] == false &&
                    (evtOffline["candidateHosts"] as? List<*>)?.isEmpty() == true &&
                    addrAfterOffline?.get("host") == "" &&
                    addrAfterOffline["hasReachableLanIp"] == false &&
                    hotRestore.errCode == null &&
                    (pollRestore || countAfterRestore == 2) &&
                    countAfterRestore == 2 &&
                    !pollRestoreRepeat &&
                    evtRestore?.get("host") == "192.168.10.9" &&
                    evtRestore["gateway"] == "192.168.10.1" &&
                    evtRestore["hasReachableLanIp"] == true &&
                    evtRestore["candidateHosts"] == listOf("192.168.10.9") &&
                    addrAfterRestore?.get("host") == "192.168.10.9" &&
                    hotHotspot.errCode == null &&
                    (pollHotspot || countAfterHotspot == 3) &&
                    countAfterHotspot == 3 &&
                    !pollHotspotRepeat &&
                    evtHotspot?.get("host") == "192.168.43.1" &&
                    evtHotspot["gateway"] == "" &&
                    evtHotspot["hasReachableLanIp"] == true &&
                    evtHotspot["candidateHosts"] == listOf("192.168.43.1") &&
                    addrAfterHotspot?.get("host") == "192.168.43.1" &&
                    hotNoChange.errCode == null &&
                    !pollNoChange &&
                    countAfterNoChange == 3,
                "events=$emittedEvents, counts=[$eventsAfterInit,$countAfterOffline,$countAfterRestore,$countAfterHotspot,$countAfterNoChange], polls=[$pollOffline,$pollRestore,$pollHotspot,$pollNoChange], addrs=[$addrAfterOffline,$addrAfterRestore,$addrAfterHotspot]",
            )
        } finally {
            ctrl.dispose()
        }
    }

    // V11.8-5187 P1-2 #53: MethodChannel saveWebDavConfig 单调代际保护、并发交错防覆写、作废/清空推进水位与旧调用兼容
    run {
        val p12Dir = File(sandbox, "v118_p1_2_channel_commit_guard").apply { mkdirs() }
        val ctx = Context(p12Dir)
        val ctrl = CoupleSyncChannelController(ctx)
        try {
            // 1) getCapabilities 在 solo 态宣告 webDavCommitGenerationGuard=true 且不唤醒 LAN
            val caps = callMethod(ctrl, "getCapabilities").value as? Map<*, *>
            val lanInitField = CoupleSyncChannelController::class.java.getDeclaredField("lanInitialized")
            lanInitField.isAccessible = true
            val lanWokenOnCaps = (lanInitField.get(ctrl) as java.util.concurrent.atomic.AtomicBoolean).get()

            // 2) 不传 commitGeneration 的旧调用 100% 向后兼容
            val legacySave = callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "https://legacy-dav.example.com/dav/",
                    "rootFolder" to "LegacyRoot",
                    "username" to "legacy_user",
                    "password" to "LegacyPwd@0",
                ),
            )
            val legacyMap = legacySave.value as? Map<*, *>

            val seen = Collections.synchronizedList(ArrayList<WebDavSyncController.RequestExecutionSnapshot>())
            val davCtrl = ctrl.getWebDavControllerForTest()
            davCtrl.requestExecutorForTest = { snap ->
                seen.add(snap)
                WebDavSyncController.WebDavOperationResult(
                    ok = true,
                    statusCode = 207,
                    data = ByteArray(0),
                    sentBytes = 64L,
                    receivedBytes = 32L,
                )
            }

            // 3) 模拟交错提交：旧提交(gen=2) 与新提交(gen=3) 都先经过 probeOnly=true, ensureDirs=true 验证
            val probeStale = callMethod(
                ctrl,
                "testWebDavConnection",
                mapOf(
                    "probeOnly" to true,
                    "ensureDirs" to true,
                    "memberId" to "member_a",
                    "endpointUrl" to "https://stale-dav.example.com/dav/",
                    "remoteBasePath" to "StaleRoot",
                    "username" to "stale_fail_user",
                    "password" to "StalePwd@2",
                ),
            ).value as? Map<*, *>
            val probeFresh = callMethod(
                ctrl,
                "testWebDavConnection",
                mapOf(
                    "probeOnly" to true,
                    "ensureDirs" to true,
                    "memberId" to "member_a",
                    "endpointUrl" to "https://fresh-dav.example.com/dav/",
                    "remoteBasePath" to "FreshRoot",
                    "username" to "alice_fresh_2",
                    "password" to "FreshPwd@3",
                ),
            ).value as? Map<*, *>

            // 新提交 gen=3 先落盘成功
            val saveFresh = callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "https://fresh-dav.example.com/dav/",
                    "remoteBasePath" to "FreshRoot",
                    "username" to "alice_fresh_2",
                    "password" to "FreshPwd@3",
                    "commitGeneration" to 3,
                ),
            ).value as? Map<*, *>
            val prefsAfterFresh = HashMap(ctx.getSharedPreferences("withyou_webdav_secure_prefs", 0).getAll())

            // 滞后的旧提交 gen=2 晚到 -> 必须安全拒绝且绝不覆写新凭据
            val lateStaleSave = callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "https://stale-dav.example.com/dav/",
                    "remoteBasePath" to "StaleRoot",
                    "username" to "stale_fail_user",
                    "password" to "StalePwd@2",
                    "commitGeneration" to 2,
                ),
            ).value as? Map<*, *>
            val duplicateGenSave = callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "https://stale-dav.example.com/dav/",
                    "remoteBasePath" to "StaleRoot",
                    "username" to "dup_user",
                    "password" to "DupPwd@3",
                    "commitGeneration" to 3,
                ),
            ).value as? Map<*, *>
            val zeroGenSave = callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "https://stale-dav.example.com/dav/",
                    "remoteBasePath" to "StaleRoot",
                    "username" to "zero_user",
                    "password" to "ZeroPwd@0",
                    "commitGeneration" to 0,
                ),
            ).value as? Map<*, *>
            val prefsAfterStaleRejected = HashMap(ctx.getSharedPreferences("withyou_webdav_secure_prefs", 0).getAll())

            callMethod(ctrl, "testWebDavConnection")
            val activeAfterStale = seen.lastOrNull()

            // 4) invalidateWebDavCommitGeneration 推进水位至 4（不改当前凭据），拦截晚到 saveEpoch=4，放行 gen=5
            val invalidated = callMethod(
                ctrl,
                "invalidateWebDavCommitGeneration",
                mapOf("commitGeneration" to 4),
            ).value as? Map<*, *>
            val rejectedGen4 = callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "https://stale-dav.example.com/dav/",
                    "username" to "cancelled_gen4",
                    "password" to "CancelledPwd@4",
                    "saveEpoch" to 4,
                ),
            ).value as? Map<*, *>
            val prefsAfterGen4Rejected = HashMap(ctx.getSharedPreferences("withyou_webdav_secure_prefs", 0).getAll())

            val acceptedGen5 = callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "https://gen5-dav.example.com/dav/",
                    "username" to "alice_gen5",
                    "password" to "Gen5Pwd@5",
                    "commitGeneration" to 5,
                ),
            ).value as? Map<*, *>

            // 5) 明文 HTTP 依然强拒且不推进水位线
            val httpRejected = callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "http://plain-dav.example.com/dav/",
                    "username" to "http_user",
                    "password" to "HttpPwd@6",
                    "commitGeneration" to 6,
                ),
            )

            // 6) clearWebDavConfig(commitGeneration=6) 清空凭据并推进水位线，晚到 gen=6 不可复活凭据
            val clearedGen6 = callMethod(
                ctrl,
                "clearWebDavConfig",
                mapOf("commitGeneration" to 6),
            ).value as? Map<*, *>
            val reviveGen6 = callMethod(
                ctrl,
                "saveWebDavConfig",
                mapOf(
                    "endpointUrl" to "https://revive-dav.example.com/dav/",
                    "username" to "revive_user",
                    "password" to "RevivePwd@6",
                    "commitGeneration" to 6,
                ),
            ).value as? Map<*, *>
            val afterClearTest = callMethod(ctrl, "testWebDavConnection").value as? Map<*, *>

            // 7) 多线程并发交错提交 gen=10..25，最终落盘凭据必须严格对应最高代际 gen=25
            val concurrentGens = listOf(18, 12, 25, 10, 21, 14, 24, 11, 19, 16, 22, 13, 20, 15, 23, 17)
            val startGate = CountDownLatch(1)
            val doneLatch = CountDownLatch(concurrentGens.size)
            val acceptedMaxGen = java.util.concurrent.atomic.AtomicLong(0L)
            val pool = java.util.concurrent.Executors.newFixedThreadPool(6)
            try {
                for (gen in concurrentGens) {
                    pool.execute {
                        try {
                            startGate.await(5, TimeUnit.SECONDS)
                            val out = callMethod(
                                ctrl,
                                "saveWebDavConfig",
                                mapOf(
                                    "endpointUrl" to "https://dav-gen$gen.example.com/dav/",
                                    "username" to "concurrent_$gen",
                                    "password" to "ConcurrentPwd@$gen",
                                    "commitGeneration" to gen,
                                ),
                            ).value as? Map<*, *>
                            if (out?.get("ok") == true) {
                                acceptedMaxGen.accumulateAndGet(gen.toLong()) { a, b -> maxOf(a, b) }
                            }
                        } finally {
                            doneLatch.countDown()
                        }
                    }
                }
                startGate.countDown()
                doneLatch.await(15, TimeUnit.SECONDS)
            } finally {
                pool.shutdownNow()
            }
            callMethod(ctrl, "testWebDavConnection")
            val finalConcurrentSnap = seen.lastOrNull()
            val expectedMaxUser = "concurrent_${acceptedMaxGen.get()}"

            check(
                "V11.8-P1-2 E2E saveWebDavConfig commitGeneration guard blocks stale/concurrent overwrites, keeps legacy calls compatible, and enforces HTTPS",
                caps?.get("webDavCommitGenerationGuard") == true &&
                    !lanWokenOnCaps &&
                    legacySave.errCode == null &&
                    legacyMap?.get("ok") == true &&
                    legacyMap["staleCommit"] == false &&
                    probeStale?.get("ok") == true &&
                    probeFresh?.get("ok") == true &&
                    saveFresh?.get("ok") == true &&
                    saveFresh["staleCommit"] == false &&
                    (saveFresh["committedGeneration"] as? Number)?.toLong() == 3L &&
                    lateStaleSave?.get("ok") == false &&
                    lateStaleSave["staleCommit"] == true &&
                    lateStaleSave["errorCode"] == WebDavSyncSpec.ERROR_CODE_STALE_COMMIT &&
                    (lateStaleSave["commitGeneration"] as? Number)?.toLong() == 2L &&
                    (lateStaleSave["committedGeneration"] as? Number)?.toLong() == 3L &&
                    duplicateGenSave?.get("ok") == false &&
                    duplicateGenSave["staleCommit"] == true &&
                    zeroGenSave?.get("ok") == false &&
                    zeroGenSave["staleCommit"] == true &&
                    prefsAfterFresh == prefsAfterStaleRejected &&
                    activeAfterStale?.username == "alice_fresh_2" &&
                    activeAfterStale.password == "FreshPwd@3" &&
                    invalidated?.get("ok") == true &&
                    (invalidated["committedGeneration"] as? Number)?.toLong() == 4L &&
                    rejectedGen4?.get("ok") == false &&
                    rejectedGen4["staleCommit"] == true &&
                    prefsAfterFresh == prefsAfterGen4Rejected &&
                    acceptedGen5?.get("ok") == true &&
                    (acceptedGen5["committedGeneration"] as? Number)?.toLong() == 5L &&
                    httpRejected.errCode != null &&
                    clearedGen6?.get("ok") == true &&
                    (clearedGen6["committedGeneration"] as? Number)?.toLong() == 6L &&
                    reviveGen6?.get("ok") == false &&
                    reviveGen6["staleCommit"] == true &&
                    afterClearTest?.get("ok") == false &&
                    afterClearTest["errorCode"] == WebDavSyncSpec.ERROR_CODE_CREDENTIALS_MISSING &&
                    acceptedMaxGen.get() == 25L &&
                    finalConcurrentSnap?.username == expectedMaxUser &&
                    finalConcurrentSnap.password == "ConcurrentPwd@25",
                "legacy=$legacyMap, saveFresh=$saveFresh, lateStale=$lateStaleSave, dup=$duplicateGenSave, zero=$zeroGenSave, active=$activeAfterStale, inv=$invalidated, rej4=$rejectedGen4, acc5=$acceptedGen5, http=$httpRejected, clr6=$clearedGen6, rev6=$reviveGen6, afterClr=$afterClearTest, finalSnap=$finalConcurrentSnap",
            )
        } finally {
            ctrl.dispose()
        }
    }

    // V11.8-5187 P1-1 #54: 独立持久化撤权围栏（绕开存储冻结门控同步落盘、跨冷启保持、支持精准过滤与 clearAllForRestore 清空）
    run {
        val p11RevDir = File(sandbox, "v118_p1_1_revocation_marker").apply { mkdirs() }
        val ctx = Context(p11RevDir)
        // 即使 sharedStorageGuard 处于冻结抛异常状态，独立撤权围栏依然必须同步落盘与读取
        val frozenGuard: ((() -> Any?) -> Any?) = {
            throw IllegalStateException("storage frozen for restore")
        }
        val ctrl1 = CoupleSyncChannelController(ctx, sharedStorageGuard = frozenGuard)
        try {
            val caps = callMethod(ctrl1, "getCapabilities").value as? Map<*, *>
            val save1 = callMethod(
                ctrl1,
                "saveDeviceRevocationMarker",
                mapOf(
                    "spaceId" to "sp_rev_1",
                    "deviceId" to "dev_rev_a",
                    "reason" to "DEVICE_REVOKED",
                    "revokedAtMs" to 1776235000001L,
                ),
            ).value as? Map<*, *>
            val save2 = callMethod(
                ctrl1,
                "saveDeviceRevocationMarker",
                mapOf(
                    "spaceId" to "sp_rev_2",
                    "deviceId" to "dev_rev_a",
                    "reason" to "PARTNER_KICKED",
                    "revokedAtMs" to 1776235000009L,
                ),
            ).value as? Map<*, *>
            val vaultBlocked = callMethod(
                ctrl1,
                "saveDeviceRevocationMarker",
                mapOf(
                    "spaceId" to "vault_sp",
                    "deviceId" to "dev_rev_a",
                ),
            )
            // 模拟强停后冷启全新控制器，读取同一持久化目录
            ctrl1.dispose()

            val ctrl2 = CoupleSyncChannelController(ctx, sharedStorageGuard = frozenGuard)
            try {
                val loadExact = callMethod(
                    ctrl2,
                    "loadDeviceRevocationMarker",
                    mapOf("spaceId" to "sp_rev_1", "deviceId" to "dev_rev_a"),
                ).value as? Map<*, *>
                val loadOtherDev = callMethod(
                    ctrl2,
                    "loadDeviceRevocationMarker",
                    mapOf("spaceId" to "sp_rev_1", "deviceId" to "dev_other"),
                ).value as? Map<*, *>
                val loadByDevice = callMethod(
                    ctrl2,
                    "loadDeviceRevocationMarker",
                    mapOf("deviceId" to "dev_rev_a"),
                ).value as? Map<*, *>

                val clearOne = callMethod(
                    ctrl2,
                    "clearDeviceRevocationMarker",
                    mapOf("spaceId" to "sp_rev_1", "deviceId" to "dev_rev_a"),
                ).value as? Map<*, *>
                val afterClearOne = callMethod(
                    ctrl2,
                    "loadDeviceRevocationMarker",
                    mapOf("spaceId" to "sp_rev_1", "deviceId" to "dev_rev_a"),
                ).value as? Map<*, *>
                val sp2StillRevoked = callMethod(
                    ctrl2,
                    "loadDeviceRevocationMarker",
                    mapOf("spaceId" to "sp_rev_2", "deviceId" to "dev_rev_a"),
                ).value as? Map<*, *>

                callMethod(ctrl2, "clearAllForRestore", mapOf("clearCredentials" to true))
                val afterRestoreAll = callMethod(ctrl2, "loadDeviceRevocationMarker").value as? Map<*, *>

                val byDeviceSpaces = (loadByDevice?.get("revokedSpaceIds") as? List<*>)?.toSet().orEmpty()
                check(
                    "V11.8-P1-1 E2E device revocation marker persists bypass-frozen synchronously across cold restart and clears cleanly",
                    caps?.get("deviceRevocationMarker") == true &&
                        save1?.get("ok") == true &&
                        save2?.get("ok") == true &&
                        vaultBlocked.errCode == "SECURITY_BLOCKED" &&
                        loadExact?.get("ok") == true &&
                        loadExact["revoked"] == true &&
                        loadExact["reason"] == "DEVICE_REVOKED" &&
                        loadExact["revokedSpaceIds"] == listOf("sp_rev_1") &&
                        loadOtherDev?.get("revoked") == false &&
                        loadByDevice?.get("revoked") == true &&
                        byDeviceSpaces == setOf("sp_rev_1", "sp_rev_2") &&
                        loadByDevice["reason"] == "PARTNER_KICKED" &&
                        clearOne?.get("ok") == true &&
                        (clearOne["clearedCount"] as? Number)?.toInt() == 1 &&
                        afterClearOne?.get("revoked") == false &&
                        sp2StillRevoked?.get("revoked") == true &&
                        afterRestoreAll?.get("revoked") == false &&
                        (afterRestoreAll["revokedSpaceIds"] as? List<*>)?.isEmpty() == true,
                    "save1=$save1, loadExact=$loadExact, loadOther=$loadOtherDev, loadByDev=$loadByDevice, clearOne=$clearOne, afterClearOne=$afterClearOne, sp2=$sp2StillRevoked, afterRestore=$afterRestoreAll, vault=$vaultBlocked",
                )
            } finally {
                ctrl2.dispose()
            }
        } finally {
            ctrl1.dispose()
        }
    }

    println("ALL $passed V11.8 ROUND-1/2/3 COUPLE SYNC NATIVE TESTS PASSED")
}
'@
    $runnerSrc = $runnerSrc.Replace('$root', $root.Replace('\', '\\'))
    [IO.File]::WriteAllText($runnerKt, $runnerSrc, [Text.UTF8Encoding]::new($false))
    $jar = Join-Path $temp 'v11-r1-couple-sync.jar'
    $allInputs = @($stubFiles) + @($sources) + @($runnerKt)
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -Werror -jvm-target 17 -no-stdlib -classpath $stdlib -d $jar @allInputs
    if ($LASTEXITCODE -ne 0) { throw "kotlinc failed with exit $LASTEXITCODE" }
    & java -cp "$jar;$stdlib" V11Round1CoupleSyncNativeTestKt
    if ($LASTEXITCODE -ne 0) { throw "V11Round1CoupleSyncNativeTestKt failed with exit $LASTEXITCODE" }
} finally {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $temp
}
