$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$kotlinDir = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype'

$lanSource = Join-Path $kotlinDir 'LanSyncServerController.kt'
$lanExtSources = @(
    (Join-Path $kotlinDir 'LanSyncProtocolSpec.kt'),
    (Join-Path $kotlinDir 'LanSyncProtocolCodec.kt'),
    (Join-Path $kotlinDir 'LanSyncProtocolDiscovery.kt'),
    (Join-Path $kotlinDir 'LanSyncServerSessionExt.kt'),
    (Join-Path $kotlinDir 'LanSyncServerInboundExt.kt'),
    (Join-Path $kotlinDir 'LanSyncServerDiscoveryExt.kt'),
    (Join-Path $kotlinDir 'LanSyncNetworkHelpers.kt')
)
$webDavSource = Join-Path $kotlinDir 'WebDavSyncController.kt'

foreach ($src in (@($lanSource, $webDavSource) + $lanExtSources)) {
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
$compiler = @(
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $kotlinVersion),
    $stdlib,
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $kotlinVersion),
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $kotlinVersion),
    (Find-Any-Version-Jar 'org.jetbrains.kotlinx' 'kotlinx-coroutines-core-jvm' @('1.9.0', '1.8.1', '1.8.0', '1.7.1')),
    (Find-Any-Version-Jar 'org.jetbrains' 'annotations' @('23.0.0', '13.0'))
) -join ';'

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v11-transport-native-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $stubFiles = @()
    $stubMap = @{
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

    override fun getString(key: String, defValue: String?): String? =
        (store[key] as? String) ?: defValue

    override fun getBoolean(key: String, defValue: Boolean): Boolean =
        (store[key] as? Boolean) ?: defValue

    override fun getAll(): Map<String, *> = HashMap(store)

    override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
        private var clearRequested = false
        private val pending = LinkedHashMap<String, Any?>()
        private val removals = HashSet<String>()

        override fun putString(key: String, value: String?): SharedPreferences.Editor {
            pending[key] = value
            return this
        }

        override fun putBoolean(key: String, value: Boolean): SharedPreferences.Editor {
            pending[key] = value
            return this
        }

        override fun remove(key: String): SharedPreferences.Editor {
            removals.add(key)
            return this
        }

        override fun clear(): SharedPreferences.Editor {
            clearRequested = true
            return this
        }

        override fun apply() {
            commit()
        }

        override fun commit(): Boolean {
            if (clearRequested) store.clear()
            for (k in removals) store.remove(k)
            for ((k, v) in pending) {
                if (v == null) store.remove(k) else store[k] = v
            }
            return true
        }
    }
}

open class Context(
    private val sandboxFilesDir: File = File(System.getProperty("java.io.tmpdir")),
) {
    companion object {
        const val NSD_SERVICE = "servicediscovery"
        const val WIFI_SERVICE = "wifi"
        const val MODE_PRIVATE = 0
    }

    private val prefsMap = LinkedHashMap<String, InMemorySharedPreferences>()

    open val applicationContext: Context get() = this
    open val filesDir: File get() = sandboxFilesDir

    @Suppress("UNUSED_PARAMETER")
    open fun getSystemService(name: String): Any? = null

    @Suppress("UNUSED_PARAMETER")
    open fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
        prefsMap.getOrPut(name) { InMemorySharedPreferences() }

    fun inspectPreferences(name: String): Map<String, *> =
        prefsMap[name]?.getAll() ?: emptyMap<String, Any>()
}
'@
        'StubAndroidNsd.kt' = @'
package android.net.nsd

import java.net.InetAddress

class NsdServiceInfo {
    var serviceName: String? = null
    var serviceType: String? = null
    var host: InetAddress? = null
    var port: Int = 0
}

class NsdManager {
    companion object {
        const val PROTOCOL_DNS_SD = 1
    }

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
    @Suppress("UNUSED_PARAMETER")
    fun d(tag: String, msg: String): Int = 0
    @Suppress("UNUSED_PARAMETER")
    fun i(tag: String, msg: String): Int = 0
    @Suppress("UNUSED_PARAMETER")
    fun w(tag: String, msg: String): Int = 0
    @Suppress("UNUSED_PARAMETER")
    fun e(tag: String, msg: String): Int = 0
}
'@
    }

    foreach ($entry in $stubMap.GetEnumerator()) {
        $p = Join-Path $temp $entry.Key
        [IO.File]::WriteAllText($p, $entry.Value, [Text.UTF8Encoding]::new($false))
        $stubFiles += $p
    }

    $testKt = Join-Path $temp 'V11TransportNativeTest.kt'
    $testSource = @'
import android.content.Context
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec
import com.withyou.couple_photo_prototype.LanSyncServerController
import com.withyou.couple_photo_prototype.WebDavSyncController
import com.withyou.couple_photo_prototype.WebDavSyncSpec
import java.io.ByteArrayInputStream
import java.io.EOFException
import java.io.File
import java.nio.charset.StandardCharsets
import java.util.concurrent.atomic.AtomicLong

object V11TransportNativeTest {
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
        // 1. LAN RFC 6455 WebSocket 握手协议与密钥计算
        // =====================================================================
        run {
            // RFC 6455 §1.3 官方测试向量
            val officialKey = "dGhlIHNhbXBsZSBub25jZQ=="
            val officialAccept = LanSyncProtocolSpec.computeWebSocketAcceptKey(officialKey)
            assertTrue(
                "RFC 6455 official Sec-WebSocket-Accept vector matches s3pPLMBiTxaQ9kYGzzhZRbK+xOo= and service type is _withyousync._tcp.",
                officialAccept == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=" &&
                    LanSyncProtocolSpec.SERVICE_TYPE == "_withyousync._tcp.",
                "actual=$officialAccept, serviceType=${LanSyncProtocolSpec.SERVICE_TYPE}",
            )

            val generatedKey = LanSyncProtocolSpec.generateWebSocketClientKey()
            assertTrue(
                "Generated WebSocket client key is valid 16-byte Base64 and malformed/CRLF keys are rejected",
                LanSyncProtocolSpec.isValidWebSocketClientKey(generatedKey) &&
                    LanSyncProtocolSpec.isValidWebSocketClientKey(officialKey) &&
                    !LanSyncProtocolSpec.isValidWebSocketClientKey("short==") &&
                    !LanSyncProtocolSpec.isValidWebSocketClientKey("not*valid*base64!!!!====") &&
                    !LanSyncProtocolSpec.isValidWebSocketClientKey("$officialKey\r\nEvil: 1"),
            )

            val legacyPeerId = "dev_AAAAAAAAAAA="
            val reqText = LanSyncProtocolSpec.buildClientHandshakeRequest(
                hostHeader = "192.168.1.25:42100",
                path = "/sync/v1",
                clientKey = officialKey,
                peerId = legacyPeerId,
                spaceIdHash = "sp_a1b2c3",
            )
            val parsedReq = LanSyncProtocolSpec.parseClientHandshakeRequest(reqText)
            assertTrue(
                "Client RFC 6455 handshake builds and parses back with exact key, peerId & spaceIdHash",
                parsedReq != null &&
                    parsedReq.method == "GET" &&
                    parsedReq.path == "/sync/v1" &&
                    parsedReq.clientKey == officialKey &&
                    parsedReq.peerId == legacyPeerId &&
                    parsedReq.spaceIdHash == "sp_a1b2c3" &&
                    LanSyncProtocolSpec.isSpaceHashAuthorized("sp_a1b2c3", parsedReq.spaceIdHash) &&
                    !LanSyncProtocolSpec.isSpaceHashAuthorized("sp_a1b2c3", "sp_other") &&
                    !LanSyncProtocolSpec.isSpaceHashAuthorized("sp_a1b2c3", ""),
                "parsedReq=$parsedReq",
            )

            val badMethodReq = reqText.replaceFirst("GET ", "POST ")
            val badVersionReq = reqText.replace("Sec-WebSocket-Version: 13", "Sec-WebSocket-Version: 8")
            val badUpgradeReq = reqText.replace("Upgrade: websocket", "Upgrade: h2c")
            val badPathReq = reqText.replace("/sync/v1", "/sync/../secret")
            val badVaultPeerReq = reqText.replace(legacyPeerId, "private_vault_peer")
            val badSpaceReq = reqText.replace("sp_a1b2c3", legacyPeerId)
            assertTrue(
                "parseClientHandshakeRequest rejects POST, wrong version/upgrade, path traversal and invalid identifiers",
                LanSyncProtocolSpec.parseClientHandshakeRequest(badMethodReq) == null &&
                    LanSyncProtocolSpec.parseClientHandshakeRequest(badVersionReq) == null &&
                    LanSyncProtocolSpec.parseClientHandshakeRequest(badUpgradeReq) == null &&
                    LanSyncProtocolSpec.parseClientHandshakeRequest(badPathReq) == null &&
                    LanSyncProtocolSpec.parseClientHandshakeRequest(badVaultPeerReq) == null &&
                    LanSyncProtocolSpec.parseClientHandshakeRequest(badSpaceReq) == null,
            )

            assertThrows("buildClientHandshakeRequest blocks CRLF header injection") {
                LanSyncProtocolSpec.buildClientHandshakeRequest(
                    hostHeader = "192.168.1.25:42100\r\nX-Injected: yes",
                    clientKey = officialKey,
                    peerId = "alice",
                )
            }

            val respText = LanSyncProtocolSpec.buildServerHandshakeResponse(
                secWebSocketKey = officialKey,
                serverPeerId = "tablet_bob_02",
            )
            val tamperedAccept = respText.replace("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", "AAAAAAAAAAAAAAAAAAAAAAAAAAA=")
            val wrongStatus = respText.replace("101 Switching Protocols", "200 OK")
            assertTrue(
                "Server 101 handshake response verifies for matching key and rejects tampered accept or non-101 status",
                LanSyncProtocolSpec.verifyServerHandshakeResponse(respText, officialKey) &&
                    !LanSyncProtocolSpec.verifyServerHandshakeResponse(respText, generatedKey) &&
                    !LanSyncProtocolSpec.verifyServerHandshakeResponse(tamperedAccept, officialKey) &&
                    !LanSyncProtocolSpec.verifyServerHandshakeResponse(wrongStatus, officialKey),
            )
        }

        // =====================================================================
        // 2. LAN RFC 6455 二进制帧编解码（7-bit / 126 / 127 + Client Mask + OOM 防御）
        // =====================================================================
        run {
            val maskKey = byteArrayOf(0x37, 0xFA.toByte(), 0x21, 0x3D)

            // 小帧（空载荷 + 32 字节）
            val smallPayload = "E2EE-Ciphertext-Hello-WithYou!".toByteArray(StandardCharsets.UTF_8)
            val encodedSmallMasked = LanSyncProtocolSpec.encodeFrame(
                payload = smallPayload,
                opcode = LanSyncProtocolSpec.OPCODE_BINARY,
                fin = true,
                maskKey = maskKey,
            )
            val decodedSmall = LanSyncProtocolSpec.decodeFrameFromBytes(encodedSmallMasked, requireMasked = true)
            val encodedEmpty = LanSyncProtocolSpec.encodeFrame(ByteArray(0), LanSyncProtocolSpec.OPCODE_BINARY, true, maskKey)
            val decodedEmpty = LanSyncProtocolSpec.decodeFrameFromBytes(encodedEmpty, requireMasked = true)
            assertTrue(
                "Small and empty masked binary frames round-trip losslessly and actually XOR wire payload",
                decodedSmall.fin &&
                    decodedSmall.masked &&
                    decodedSmall.opcode == LanSyncProtocolSpec.OPCODE_BINARY &&
                    decodedSmall.payload.contentEquals(smallPayload) &&
                    !encodedSmallMasked.copyOfRange(6, encodedSmallMasked.size).contentEquals(smallPayload) &&
                    decodedEmpty.payload.isEmpty(),
            )

            // 中帧（126 字节精确边界 + 4096 字节 -> 16-bit 126 扩展长度）
            val boundary126 = ByteArray(126) { (it * 7 + 3).toByte() }
            val medium4096 = ByteArray(4096) { (it * 13 + 5).toByte() }
            val wire126 = LanSyncProtocolSpec.encodeFrame(boundary126, maskKey = maskKey)
            val wire4096 = LanSyncProtocolSpec.encodeFrame(medium4096, maskKey = maskKey)
            assertTrue(
                "16-bit extended length (126) frames encode header marker 126 and round-trip masked payload",
                (wire126[1].toInt() and 0x7F) == 126 &&
                    (wire4096[1].toInt() and 0x7F) == 126 &&
                    LanSyncProtocolSpec.decodeFrameFromBytes(wire126, requireMasked = true).payload.contentEquals(boundary126) &&
                    LanSyncProtocolSpec.decodeFrameFromBytes(wire4096, requireMasked = true).payload.contentEquals(medium4096),
            )

            // 大帧（70,000 字节 -> 64-bit 127 扩展长度）
            val large70k = ByteArray(70_000) { ((it * 31) xor 0x5A).toByte() }
            val wire70k = LanSyncProtocolSpec.encodeFrame(large70k, maskKey = maskKey)
            val decoded70k = LanSyncProtocolSpec.decodeFrameFromBytes(wire70k, requireMasked = true)
            assertTrue(
                "64-bit extended length (127) 70KB masked binary frame encodes marker 127 and round-trips exactly",
                (wire70k[1].toInt() and 0x7F) == 127 &&
                    decoded70k.masked &&
                    decoded70k.payload.contentEquals(large70k),
            )

            // 控制帧 Ping/Pong/Close 与非法控制帧拦截
            val pingWire = LanSyncProtocolSpec.encodeFrame(
                payload = byteArrayOf(1, 2, 3, 4),
                opcode = LanSyncProtocolSpec.OPCODE_PING,
                fin = true,
                maskKey = maskKey,
            )
            val pingFrame = LanSyncProtocolSpec.decodeFrameFromBytes(pingWire, requireMasked = true)
            assertTrue(
                "Control frames (PING) round-trip cleanly",
                pingFrame.opcode == LanSyncProtocolSpec.OPCODE_PING &&
                    pingFrame.fin &&
                    pingFrame.payload.contentEquals(byteArrayOf(1, 2, 3, 4)),
            )
            assertThrows("RFC 6455 rejects control frame larger than 125 bytes") {
                LanSyncProtocolSpec.encodeFrame(ByteArray(126), opcode = LanSyncProtocolSpec.OPCODE_PING, fin = true)
            }
            assertThrows("RFC 6455 rejects fragmented control frame (fin=false)") {
                LanSyncProtocolSpec.encodeFrame(ByteArray(4), opcode = LanSyncProtocolSpec.OPCODE_CLOSE, fin = false)
            }

            // 服务端要求客户端帧必须 masked
            val unmaskedClientFrame = LanSyncProtocolSpec.encodeFrame(smallPayload, maskKey = null)
            assertThrows("requireMasked=true rejects unmasked client WebSocket frame") {
                LanSyncProtocolSpec.decodeFrameFromBytes(unmaskedClientFrame, requireMasked = true)
            }

            // 单帧 OOM 防护：伪造 1 GiB 127 长度帧头
            val oomAttackHeader = byteArrayOf(
                0x82.toByte(), // FIN=1, BINARY
                (0x80 or 127).toByte(), // MASK=1, 64-bit len
                0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00, 0x00, // 1 GiB
                0x11, 0x22, 0x33, 0x44,
            )
            var oomBlocked = false
            try {
                LanSyncProtocolSpec.decodeFrame(ByteArrayInputStream(oomAttackHeader), requireMasked = true)
            } catch (e: IllegalArgumentException) {
                oomBlocked = e.message?.contains("exceeds limit") == true
            }
            assertTrue("OOM guard rejects forged 1 GiB WebSocket frame before allocation", oomBlocked)

            // 非零 RSV、64-bit MSB=1、截断载荷全部拦截
            val rsvBad = byteArrayOf(0xC2.toByte(), 0x00)
            val msbBad = byteArrayOf(0x82.toByte(), 127, 0x80.toByte(), 0, 0, 0, 0, 0, 0, 1)
            val truncated = wire126.copyOf(wire126.size - 10)
            assertThrows("Non-zero RSV bits rejected") {
                LanSyncProtocolSpec.decodeFrameFromBytes(rsvBad)
            }
            assertThrows("64-bit length with MSB=1 rejected") {
                LanSyncProtocolSpec.decodeFrameFromBytes(msbBad)
            }
            var eofCaught = false
            try {
                LanSyncProtocolSpec.decodeFrameFromBytes(truncated, requireMasked = true)
            } catch (_: EOFException) {
                eofCaught = true
            }
            assertTrue("Truncated WebSocket frame raises EOFException", eofCaught)
        }

        // =====================================================================
        // 3. LAN 断点续传分片子协议与 Base64 边界
        // =====================================================================
        run {
            val appRaw = byteArrayOf(0x01, 0x02, 0x03, 0x7F, 0xFF.toByte())
            val appPacket = LanSyncProtocolSpec.encodeAppDataPacket(appRaw)
            val chunkData = ByteArray(2048) { (it and 0xFF).toByte() }
            val chunkPacket = LanSyncProtocolSpec.encodeBlobChunk(
                transferId = "blob_sha256_abc123",
                offset = 4096L,
                totalBytes = 10_240L,
                data = chunkData,
            )
            val decodedChunk = LanSyncProtocolSpec.decodeBlobChunk(chunkPacket)
            val ackPacket = LanSyncProtocolSpec.encodeBlobAck("blob_sha256_abc123", 6144L)
            val decodedAck = LanSyncProtocolSpec.decodeBlobAck(ackPacket)
            assertTrue(
                "WYL1 app data, resumable blob chunk, and blob ack packets round-trip accurately",
                LanSyncProtocolSpec.decodeAppDataPacket(appPacket)?.contentEquals(appRaw) == true &&
                    decodedChunk != null &&
                    decodedChunk.transferId == "blob_sha256_abc123" &&
                    decodedChunk.offset == 4096L &&
                    decodedChunk.totalBytes == 10_240L &&
                    decodedChunk.data.contentEquals(chunkData) &&
                    decodedAck != null &&
                    decodedAck.transferId == "blob_sha256_abc123" &&
                    decodedAck.ackedOffset == 6144L,
            )

            assertThrows("Resumable chunk rejects out-of-range offset + len > totalBytes") {
                LanSyncProtocolSpec.encodeBlobChunk("tx_1", offset = 9000L, totalBytes = 10_000L, data = ByteArray(2000))
            }
            assertThrows("Resumable chunk blocks vault transferId and path traversal") {
                LanSyncProtocolSpec.encodeBlobChunk("private_vault_01", offset = 0L, totalBytes = 10L, data = ByteArray(10))
            }
            assertThrows("Resumable ack blocks '..' traversal in transferId") {
                LanSyncProtocolSpec.encodeBlobAck("../escape", 0L)
            }

            val b64RoundTripOk = listOf(0, 1, 2, 3, 4, 15, 16, 257).all { len ->
                val raw = ByteArray(len) { ((it * 19 + 7) and 0xFF).toByte() }
                val enc = LanSyncProtocolSpec.encodeBase64(raw)
                val dec = LanSyncProtocolSpec.decodeBase64OrNull(enc)
                dec != null && dec.contentEquals(raw)
            }
            assertTrue(
                "API-24 safe pure Kotlin Base64 handles all padding alignments and rejects malformed inputs",
                b64RoundTripOk &&
                    LanSyncProtocolSpec.decodeBase64OrNull("abc") == null &&
                    LanSyncProtocolSpec.decodeBase64OrNull("ab==cd==") == null &&
                    LanSyncProtocolSpec.decodeBase64OrNull("ab$=") == null,
            )
        }

        // =====================================================================
        // 4. LAN RFC 1918 / Link-Local 私网 IP 白名单与 SSRF 防御
        // =====================================================================
        run {
            val allowedLanIps = listOf(
                "10.0.0.1",
                "10.255.255.254",
                "172.16.0.1",
                "172.24.10.8",
                "172.31.255.254",
                "192.168.0.1",
                "192.168.31.188",
                "169.254.12.34",
                "169.254.254.10",
                "fe80::1a2b:3c4d",
                "fe80::1%wlan0",
                "[fe80::2]",
                "fd12:3456:789a::1",
                "[fc00::1]",
            )
            assertTrue(
                "isAllowedLanAddress accepts valid RFC1918, Link-Local IPv4, and IPv6 Link-Local/ULA",
                allowedLanIps.all { LanSyncProtocolSpec.isAllowedLanAddress(it) },
                "rejected=${allowedLanIps.filter { !LanSyncProtocolSpec.isAllowedLanAddress(it) }}",
            )

            val blockedPublicAndSpecialIps = listOf(
                // 公网 IP
                "8.8.8.8",
                "1.1.1.1",
                "114.114.114.114",
                "172.15.255.255",
                "172.32.0.1",
                "192.167.1.1",
                "192.169.0.1",
                "100.64.0.1",
                "203.0.113.5",
                "2400:3200::1",
                "2606:4700:4700::1111",
                // 环回 / 未指定 / 广播 / 多播 / 云元数据 SSRF
                "127.0.0.1",
                "127.0.0.2",
                "0.0.0.0",
                "0.1.2.3",
                "169.254.169.254",
                "169.254.170.2",
                "169.254.0.1",
                "169.254.255.254",
                "224.0.0.251",
                "255.255.255.255",
                "::1",
                "::",
                "ff02::1",
                "fe80::",
                // 域名 / 混淆八进制 / IPv4-mapped IPv6 / 注入字符
                "localhost",
                "evil.example.com",
                "010.0.0.1",
                "0177.0.0.1",
                "0x7f000001",
                "::ffff:127.0.0.1",
                "::ffff:192.168.1.1",
                "::ffff:7f00:1",
                "192.168.1.1:8080",
                "192.168.1.1/sync",
                "192.168.1.1@evil",
                "",
                "   ",
            )
            assertTrue(
                "isAllowedLanAddress blocks all public IPs, loopback, cloud metadata, multicast, octal, IPv4-mapped & hostnames",
                blockedPublicAndSpecialIps.all { !LanSyncProtocolSpec.isAllowedLanAddress(it) },
                "leaked=${blockedPublicAndSpecialIps.filter { LanSyncProtocolSpec.isAllowedLanAddress(it) }}",
            )
        }

        // =====================================================================
        // 5. LAN 配对二维码 JSON 编解码与 10 分钟过期校验
        // =====================================================================
        run {
            val baseTime = 1_770_000_000_000L
            val pubKeyB64 = LanSyncProtocolSpec.encodeBase64(ByteArray(32) { (it + 1).toByte() })
            val payload = LanSyncProtocolSpec.PairingQrPayload(
                version = 1,
                spaceId = "space_couple_2026",
                host = "192.168.31.66",
                port = 45678,
                ephemeralPubKeyBase64 = pubKeyB64,
                pairingToken = "tok_9f8e7d6c5b4a",
                deviceName = "小禾的 \"星光\" 平板\\Pro",
                issuedAtMs = baseTime,
                expiresAtMs = baseTime + LanSyncProtocolSpec.PAIRING_QR_TTL_MS,
            )
            val encodedJson = LanSyncProtocolSpec.encodePairingQrJson(payload)
            val decoded = LanSyncProtocolSpec.decodePairingQrJson(encodedJson)
            assertTrue(
                "Pairing QR JSON round-trips cleanly including escaped Chinese/quote/backslash deviceName",
                decoded == payload,
                "decoded=$decoded",
            )

            assertTrue(
                "Pairing QR expiry check accepts within 10min and rejects at/after expiry or future-skew",
                !LanSyncProtocolSpec.isPairingQrExpired(payload, nowMs = baseTime + 5L * 60L * 1000L) &&
                    LanSyncProtocolSpec.decodeAndValidatePairingQr(encodedJson, nowMs = baseTime + 9L * 60L * 1000L) != null &&
                    LanSyncProtocolSpec.isPairingQrExpired(payload, nowMs = baseTime + LanSyncProtocolSpec.PAIRING_QR_TTL_MS) &&
                    LanSyncProtocolSpec.decodeAndValidatePairingQr(encodedJson, nowMs = baseTime + LanSyncProtocolSpec.PAIRING_QR_TTL_MS + 1L) == null &&
                    LanSyncProtocolSpec.isPairingQrExpired(payload, nowMs = baseTime - 120_000L),
            )

            val forgedLongTtlJson = encodedJson.replace(
                (baseTime + LanSyncProtocolSpec.PAIRING_QR_TTL_MS).toString(),
                (baseTime + 60L * 60L * 1000L).toString(),
            )
            val publicHostQrJson = encodedJson.replace("192.168.31.66", "8.8.8.8")
            val loopbackHostQrJson = encodedJson.replace("192.168.31.66", "127.0.0.1")
            val vaultSpaceQrJson = encodedJson.replace("space_couple_2026", "private_vault_space")
            val badPortQrJson = encodedJson.replace("45678", "80")
            assertTrue(
                "decodePairingQrJson rejects >10min forged TTL, public/loopback IP, vault spaceId & privileged port",
                LanSyncProtocolSpec.decodePairingQrJson(forgedLongTtlJson) == null &&
                    LanSyncProtocolSpec.decodePairingQrJson(publicHostQrJson) == null &&
                    LanSyncProtocolSpec.decodePairingQrJson(loopbackHostQrJson) == null &&
                    LanSyncProtocolSpec.decodePairingQrJson(vaultSpaceQrJson) == null &&
                    LanSyncProtocolSpec.decodePairingQrJson(badPortQrJson) == null,
            )
        }

        // =====================================================================
        // 6. WebDAV 严格 HTTPS 强制校验与防 SSRF
        // =====================================================================
        run {
            val jgy = WebDavSyncSpec.validateHttpsEndpoint("https://dav.jianguoyun.com/dav")
            val nc = WebDavSyncSpec.validateHttpsEndpoint("https://cloud.withyou.app:8443/remote.php/dav/files/alice/")
            assertTrue(
                "validateHttpsEndpoint accepts valid public HTTPS WebDAV URLs and normalizes trailing slash",
                jgy.normalizedBaseUrl == "https://dav.jianguoyun.com/dav/" &&
                    jgy.port == 443 &&
                    nc.normalizedBaseUrl == "https://cloud.withyou.app:8443/remote.php/dav/files/alice/" &&
                    nc.port == 8443,
                "jgy=$jgy, nc=$nc",
            )

            val blockedUrls = listOf(
                // 明文与非法协议
                "http://dav.jianguoyun.com/dav/",
                "HTTP://cloud.example.com/dav/",
                "file:///etc/passwd",
                "ftp://dav.example.com/",
                "ws://dav.example.com/",
                // 空主机、内嵌凭据、query/fragment、路径穿越
                "",
                "https://",
                "https:///dav/",
                "https://alice:supersecret@dav.jianguoyun.com/dav/",
                "https://dav.jianguoyun.com/dav/?foo=bar",
                "https://dav.jianguoyun.com/dav/#frag",
                "https://dav.jianguoyun.com/dav/../admin/",
                "https://dav.jianguoyun.com/dav/%2e%2e/admin/",
                "https://dav.jianguoyun.com/dav/private_vault/",
                // SSRF 环回、云元数据、混淆 IP、默认拦截私网 IP
                "https://127.0.0.1/dav/",
                "https://localhost/dav/",
                "https://sub.localhost/dav/",
                "https://[::1]/dav/",
                "https://0.0.0.0/dav/",
                "https://169.254.169.254/latest/meta-data/",
                "https://metadata.google.internal/computeMetadata/v1/",
                "https://2130706433/dav/",
                "https://0x7f000001/dav/",
                "https://0177.0.0.1/dav/",
                "https://192.168.1.10/dav/",
                "https://10.0.0.8/dav/",
                "https://172.16.0.9/dav/",
                "https://[fd00::1]/dav/",
                "https://[fe80::1]/dav/",
            )
            assertTrue(
                "WebDAV strict HTTPS validator rejects cleartext HTTP, embedded creds, traversal, vault & SSRF targets",
                blockedUrls.all { !WebDavSyncSpec.isValidHttpsEndpoint(it, allowPrivateLanHttps = false) },
                "leaked=${blockedUrls.filter { WebDavSyncSpec.isValidHttpsEndpoint(it, allowPrivateLanHttps = false) }}",
            )

            val nasAllowed = WebDavSyncSpec.isValidHttpsEndpoint("https://192.168.1.10:5006/dav/", allowPrivateLanHttps = true) &&
                WebDavSyncSpec.isValidHttpsEndpoint("https://10.0.0.5/dav/", allowPrivateLanHttps = true) &&
                WebDavSyncSpec.isValidHttpsEndpoint("https://[fd12:3456::1]:5006/dav/", allowPrivateLanHttps = true)
            val nasStillBlocksLoopbackAndMetadata =
                !WebDavSyncSpec.isValidHttpsEndpoint("https://127.0.0.1:5006/dav/", allowPrivateLanHttps = true) &&
                    !WebDavSyncSpec.isValidHttpsEndpoint("https://localhost:5006/dav/", allowPrivateLanHttps = true) &&
                    !WebDavSyncSpec.isValidHttpsEndpoint("https://[::1]:5006/dav/", allowPrivateLanHttps = true) &&
                    !WebDavSyncSpec.isValidHttpsEndpoint("https://169.254.169.254/dav/", allowPrivateLanHttps = true) &&
                    !WebDavSyncSpec.isValidHttpsEndpoint("http://192.168.1.10:5006/dav/", allowPrivateLanHttps = true)
            assertTrue(
                "allowPrivateLanHttps=true permits HTTPS home NAS while permanently blocking loopback, metadata & HTTP",
                nasAllowed && nasStillBlocksLoopbackAndMetadata,
            )
        }

        // =====================================================================
        // 7. WebDAV 无锁目录路径、路径穿越防线、暗室硬隔离与预设配置
        // =====================================================================
        run {
            val shaUpper = "A1B2C3D4".repeat(8)
            val opPath = WebDavSyncSpec.buildOpLogRelativePath("member_alice", "000042_hlc_1770000001")
            val blobPath = WebDavSyncSpec.buildBlobRelativePath(shaUpper)
            val endpoint = WebDavSyncSpec.validateHttpsEndpoint("https://dav.jianguoyun.com/dav/")
            val fullOpUrl = WebDavSyncSpec.resolveRemoteUrl(endpoint, "WithYouSync", opPath)
            val fullBlobUrl = WebDavSyncSpec.resolveRemoteUrl(endpoint, "Apps/WithYouSync", blobPath)
            assertTrue(
                "Lock-free paths ops/<memberId>/<cursor>.enc & blobs/<sha256>.enc build and resolve cleanly",
                opPath == "ops/member_alice/000042_hlc_1770000001.enc" &&
                    blobPath == "blobs/${shaUpper.lowercase()}.enc" &&
                    fullOpUrl == "https://dav.jianguoyun.com/dav/WithYouSync/ops/member_alice/000042_hlc_1770000001.enc" &&
                    fullBlobUrl == "https://dav.jianguoyun.com/dav/Apps/WithYouSync/blobs/${shaUpper.lowercase()}.enc",
                "fullOpUrl=$fullOpUrl, fullBlobUrl=$fullBlobUrl",
            )

            val traversalVectors = listOf(
                "../evil.enc",
                "ops/../blobs/a.enc",
                "ops/alice/../../etc/passwd",
                "ops/alice/%2e%2e/evil.enc",
                "ops/alice/%252e%252e/evil.enc",
                "ops/alice/a%5cb.enc",
                "ops/alice/a\\b.enc",
                "ops/alice/a\u0000b.enc",
                "ops/alice/a.enc?x=1",
                "ops/alice/a.enc#h",
                "/ops/alice/1.enc",
                "other/dir/1.enc",
                "blobs/not_a_sha256.enc",
                "ops/alice/not_encrypted.json",
            )
            assertTrue(
                "isSafeRelativeSyncPath blocks all 14 path traversal, encoding, null-byte & out-of-namespace vectors",
                traversalVectors.all { !WebDavSyncSpec.isSafeRelativeSyncPath(it) },
                "leaked=${traversalVectors.filter { WebDavSyncSpec.isSafeRelativeSyncPath(it) }}",
            )

            assertThrows("buildOpLogRelativePath blocks '..' in memberId") {
                WebDavSyncSpec.buildOpLogRelativePath("../alice", "c1")
            }
            assertThrows("buildOpLogRelativePath blocks vault memberId (Vault isolation)") {
                WebDavSyncSpec.buildOpLogRelativePath("vault_secret", "c1")
            }
            assertThrows("buildOpLogRelativePath blocks vault cursor (Vault isolation)") {
                WebDavSyncSpec.buildOpLogRelativePath("member_a", "private_vault_001")
            }
            assertThrows("sanitizeRootFolder blocks vault root folder (Vault isolation)") {
                WebDavSyncSpec.sanitizeRootFolder("WithYou/PrivateVault")
            }
            assertThrows("buildBlobRelativePath rejects non-64-hex sha256") {
                WebDavSyncSpec.buildBlobRelativePath("abc123")
            }

            val presetIds = WebDavSyncSpec.PRESETS.map { it.id }.toSet()
            assertTrue(
                "WebDAV presets cover Jianguoyun, Nextcloud & Custom with valid HTTPS templates",
                presetIds == setOf(
                    WebDavSyncSpec.WebDavPresetId.JIANGUOYUN,
                    WebDavSyncSpec.WebDavPresetId.NEXTCLOUD,
                    WebDavSyncSpec.WebDavPresetId.CUSTOM,
                ) &&
                    WebDavSyncSpec.presetById("jianguoyun").defaultEndpointUrl == "https://dav.jianguoyun.com/dav/" &&
                    WebDavSyncSpec.presetById("nextcloud").defaultEndpointUrl.startsWith("https://") &&
                    WebDavSyncSpec.presetById("unknown").id == WebDavSyncSpec.WebDavPresetId.CUSTOM,
            )
        }

        // =====================================================================
        // 8. WebDAV Basic Auth 编码、脱敏日志与 XML PROPFIND 解析（含 XXE 防御）
        // =====================================================================
        run {
            // RFC 7617 §2 官方测试向量: Aladdin:open sesame -> QWxhZGRpbjpvcGVuIHNlc2FtZQ==
            val rfcHeader = WebDavSyncSpec.buildBasicAuthHeader("Aladdin", "open sesame")
            val utf8Header = WebDavSyncSpec.buildBasicAuthHeader("alice@example.com", "密码#2026!")
            val decodedUtf8 = WebDavSyncSpec.decodeBase64OrNull(utf8Header.removePrefix("Basic "))
                ?.let { String(it, StandardCharsets.UTF_8) }
            assertTrue(
                "Basic Auth matches RFC 7617 official vector and encodes UTF-8 credentials losslessly",
                rfcHeader == "Basic QWxhZGRpbjpvcGVuIHNlc2FtZQ==" &&
                    decodedUtf8 == "alice@example.com:密码#2026!",
                "rfcHeader=$rfcHeader, decodedUtf8=$decodedUtf8",
            )

            assertThrows("buildBasicAuthHeader blocks ':' in username") {
                WebDavSyncSpec.buildBasicAuthHeader("alice:bob", "pass123")
            }
            assertThrows("buildBasicAuthHeader blocks CRLF injection in password") {
                WebDavSyncSpec.buildBasicAuthHeader("alice", "pass\r\nX-Evil: 1")
            }

            val secretPwd = "AppPwd_987654321"
            val auth = WebDavSyncSpec.buildBasicAuthHeader("alice@jianguoyun.com", secretPwd)
            val rawLog = "Failed req Authorization: $auth url=https://alice:$secretPwd@dav.jianguoyun.com/dav/ password=$secretPwd raw=$auth"
            val redacted = WebDavSyncSpec.redactForLog(rawLog, secretPassword = secretPwd, authHeader = auth)
            val maskedUser = WebDavSyncSpec.maskUsernameForLog("alice@jianguoyun.com")
            assertTrue(
                "redactForLog strips raw password, Basic/Bearer headers & URL creds; maskUsernameForLog obscures local part",
                !redacted.contains(secretPwd) &&
                    !redacted.contains(auth.removePrefix("Basic ")) &&
                    redacted.contains("[REDACTED]") &&
                    maskedUser == "al***@jianguoyun.com",
                "redacted=$redacted, maskedUser=$maskedUser",
            )

            val jianguoyunXml = """<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>/dav/WithYouSync/ops/member_a/</d:href>
    <d:propstat>
      <d:prop>
        <d:resourcetype><d:collection/></d:resourcetype>
      </d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/WithYouSync/ops/member_a/0001_hlc.enc</d:href>
    <d:propstat>
      <d:prop>
        <d:resourcetype/>
        <d:getcontentlength>4096</d:getcontentlength>
        <d:getetag>"etag-001"</d:getetag>
        <d:getlastmodified>Sun, 06 Dec 2026 10:00:00 GMT</d:getlastmodified>
      </d:prop>
      <d:status>HTTP/1.1 200 OK</d:status>
    </d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/WithYouSync/ops/member_a/0002_%E5%90%8C%E6%A1%86.enc</d:href>
    <d:propstat>
      <d:prop>
        <d:resourcetype/>
        <d:getcontentlength>8192</d:getcontentlength>
      </d:prop>
    </d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/WithYouSync/ops/member_a/../vault/leak.enc</d:href>
    <d:propstat><d:prop><d:getcontentlength>99</d:getcontentlength></d:prop></d:propstat>
  </d:response>
  <d:response>
    <d:href>/dav/WithYouSync/ops/member_a/private_vault_01.enc</d:href>
    <d:propstat><d:prop><d:getcontentlength>99</d:getcontentlength></d:prop></d:propstat>
  </d:response>
</d:multistatus>"""
            val entries = WebDavSyncSpec.parsePropfindResponse(
                xmlText = jianguoyunXml,
                baseCollectionPath = "/dav/WithYouSync/ops/member_a/",
            )
            assertTrue(
                "parsePropfindResponse parses Jianguoyun XML, filters self collection, decodes UTF-8 href & drops traversal/vault entries",
                entries.size == 2 &&
                    entries[0].normalizedName == "0001_hlc.enc" &&
                    entries[0].contentLength == 4096L &&
                    entries[0].etag == "\"etag-001\"" &&
                    !entries[0].isCollection &&
                    entries[1].normalizedName == "0002_同框.enc" &&
                    entries[1].contentLength == 8192L,
                "entries=$entries",
            )

            // Nextcloud / Apache 大写前缀 D: + 无前缀兼容性测试
            val nextcloudXml = """<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>https://cloud.example.com/remote.php/dav/files/alice/WithYouSync/blobs/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.enc</D:href>
    <D:propstat>
      <D:prop>
        <D:resourcetype/>
        <D:getcontentlength>16384</D:getcontentlength>
      </D:prop>
    </D:propstat>
  </D:response>
</D:multistatus>"""
            val ncEntries = WebDavSyncSpec.parsePropfindResponse(nextcloudXml)
            assertTrue(
                "parsePropfindResponse handles D: namespace prefix and absolute HTTPS href URLs",
                ncEntries.size == 1 &&
                    ncEntries[0].normalizedName == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.enc" &&
                    ncEntries[0].contentLength == 16384L,
                "ncEntries=$ncEntries",
            )

            val xxeXml = """<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE foo [ <!ENTITY xxe SYSTEM "file:///etc/passwd"> ]>
<d:multistatus xmlns:d="DAV:"><d:response><d:href>&xxe;</d:href></d:response></d:multistatus>"""
            var xxeBlocked = false
            try {
                WebDavSyncSpec.parsePropfindResponse(xxeXml)
            } catch (_: SecurityException) {
                xxeBlocked = true
            }
            assertTrue("parsePropfindResponse strictly blocks XXE/DOCTYPE XML payloads", xxeBlocked)
        }

        // =====================================================================
        // 9. 运行时控制器零外联/加密存储/SSRF 门禁 + API 24 静态合规核验
        // =====================================================================
        run {
            val ctx = Context(sandboxDir)
            val lanSent = AtomicLong(0L)
            val lanRecv = AtomicLong(0L)
            val lanController = LanSyncServerController(
                context = ctx,
                onTraffic = { s, r ->
                    lanSent.addAndGet(s)
                    lanRecv.addAndGet(r)
                },
                onInboundFrame = { _, _ -> },
            )
            assertTrue(
                "LanSyncServerController stays physically silent (0 bytes) on construction",
                !lanController.getStatus().running &&
                    lanSent.get() == 0L &&
                    lanRecv.get() == 0L,
            )
            assertThrows("LanSyncServerController.connectToPeer blocks public IP 8.8.8.8") {
                lanController.connectToPeer("8.8.8.8", 45000, "alice")
            }
            assertThrows("LanSyncServerController.connectToPeer blocks loopback 127.0.0.1") {
                lanController.connectToPeer("127.0.0.1", 45000, "alice")
            }
            lanController.stop()
            lanController.close()
            assertTrue("LanSyncServerController stop/close are idempotent with zero traffic leaked", lanSent.get() == 0L && lanRecv.get() == 0L)

            val davSent = AtomicLong(0L)
            val davRecv = AtomicLong(0L)
            val davController = WebDavSyncController(
                context = ctx,
                onTraffic = { s, r ->
                    davSent.addAndGet(s)
                    davRecv.addAndGet(r)
                },
            )
            assertTrue(
                "WebDavSyncController starts unconfigured with 0 network traffic",
                !davController.isConfigured() &&
                    davController.loadConfig() == null &&
                    davSent.get() == 0L &&
                    davRecv.get() == 0L,
            )
            assertThrows("WebDavSyncController.saveConfig rejects cleartext http:// URL") {
                davController.saveConfig(
                    endpointUrl = "http://dav.jianguoyun.com/dav/",
                    username = "alice@example.com",
                    password = "MySecretAppPassword!42",
                )
            }
            davController.saveConfig(
                endpointUrl = "https://dav.jianguoyun.com/dav/",
                rootFolder = "WithYouSync",
                username = "alice@example.com",
                password = "MySecretAppPassword!42",
                presetId = "jianguoyun",
            )
            val savedCfg = davController.loadConfig()
            val rawPrefs = ctx.inspectPreferences("withyou_webdav_secure_prefs")
            val prefsDump = rawPrefs.values.joinToString("|") { it?.toString().orEmpty() }
            assertTrue(
                "WebDavSyncController encrypts password via fallback AES-256-GCM when Keystore unavailable (never plaintext in SharedPreferences)",
                davController.isConfigured() &&
                    savedCfg != null &&
                    savedCfg.hasPassword &&
                    savedCfg.endpointUrl == "https://dav.jianguoyun.com/dav/" &&
                    !prefsDump.contains("MySecretAppPassword!42") &&
                    rawPrefs["password_enc_mode"] == "pbkdf2_fallback_v1" &&
                    davSent.get() == 0L &&
                    davRecv.get() == 0L,
                "savedCfg=$savedCfg, encMode=${rawPrefs["password_enc_mode"]}",
            )
            davController.clearConfig()
            val seedAfterClear = File(sandboxDir, ".withyou_webdav_seed.bin")
            assertTrue(
                "WebDavSyncController.clearConfig wipes stored credentials and deletes fallback seed file",
                !davController.isConfigured() && !seedAfterClear.exists(),
            )

            // #12-1 回归：DelegatingHttpsURLConnection 双层代理链 method 递归穿透测试
            open class FakeBaseConn {
                @Suppress("unused")
                protected var method: String = "GET"
                fun inspectMethod(): String = method
            }
            class FakeInnerHttpConn : FakeBaseConn()
            class FakeDelegatingHttpsConn(
                @Suppress("unused") val delegate: FakeInnerHttpConn,
            ) : FakeBaseConn()

            val innerConn = FakeInnerHttpConn()
            val outerConn = FakeDelegatingHttpsConn(innerConn)
            val propfindApplied = WebDavSyncController.applyWebDavMethodReflectively(outerConn, "PROPFIND")
            val propfindBothUpdated = outerConn.inspectMethod() == "PROPFIND" && innerConn.inspectMethod() == "PROPFIND"
            val mkcolApplied = WebDavSyncController.applyWebDavMethodReflectively(outerConn, "MKCOL")
            val mkcolBothUpdated = outerConn.inspectMethod() == "MKCOL" && innerConn.inspectMethod() == "MKCOL"
            assertTrue(
                "WebDavSyncController.applyWebDavMethodReflectively updates BOTH outer wrapper and inner delegate for PROPFIND/MKCOL",
                propfindApplied && propfindBothUpdated && mkcolApplied && mkcolBothUpdated,
                "outer=${outerConn.inspectMethod()}, inner=${innerConn.inspectMethod()}",
            )

            // #12-2 回归：DNS 解析后目标 IP 二次 SSRF 复检（防御 nip.io / localtest.me / DNS Rebinding）
            val dnsBlockedAlways = listOf(
                "127.0.0.1", "127.0.0.2", "0.0.0.0", "169.254.169.254", "169.254.10.2",
                "100.64.0.1", "224.0.0.1", "::1", "::", "fe80::1", "fe80::1%wlan0",
                "ff02::1", "::ffff:127.0.0.1", "::ffff:7f00:1",
            )
            assertTrue(
                "isResolvedIpAllowedForWebDav blocks all loopback/metadata/CGNAT/link-local/mapped IPs and gates private LAN IPs",
                WebDavSyncSpec.isResolvedIpAllowedForWebDav("8.8.8.8", allowPrivateLanHttps = false) &&
                    WebDavSyncSpec.isResolvedIpAllowedForWebDav("2400:3200::1", allowPrivateLanHttps = false) &&
                    !WebDavSyncSpec.isResolvedIpAllowedForWebDav("192.168.1.10", allowPrivateLanHttps = false) &&
                    !WebDavSyncSpec.isResolvedIpAllowedForWebDav("10.0.0.5", allowPrivateLanHttps = false) &&
                    !WebDavSyncSpec.isResolvedIpAllowedForWebDav("fd00::1", allowPrivateLanHttps = false) &&
                    WebDavSyncSpec.isResolvedIpAllowedForWebDav("192.168.1.10", allowPrivateLanHttps = true) &&
                    WebDavSyncSpec.isResolvedIpAllowedForWebDav("fd00::1", allowPrivateLanHttps = true) &&
                    dnsBlockedAlways.all {
                        !WebDavSyncSpec.isResolvedIpAllowedForWebDav(it, allowPrivateLanHttps = false) &&
                            !WebDavSyncSpec.isResolvedIpAllowedForWebDav(it, allowPrivateLanHttps = true)
                    },
            )

            // 静态源码 API 24 & 合规门禁检查（剥离注释后仅校验真实代码行）
            fun stripComments(src: String): String = src.lines()
                .map { it.trim() }
                .filter { it.isNotEmpty() && !it.startsWith("//") && !it.startsWith("*") && !it.startsWith("/*") }
                .joinToString("\n")
            val lanCode = stripComments(
                File(repoRoot, "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LanSyncServerController.kt")
                    .readText(StandardCharsets.UTF_8),
            )
            val davCode = stripComments(
                File(repoRoot, "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/WebDavSyncController.kt")
                    .readText(StandardCharsets.UTF_8),
            )
            assertTrue(
                "Native transport sources strictly avoid API 26 java.util.Base64 and stay zero external Gradle deps",
                !lanCode.contains("java.util.Base64") &&
                    !davCode.contains("java.util.Base64") &&
                    !lanCode.contains("HttpURLConnection") &&
                    davCode.contains("HttpsURLConnection") &&
                    davCode.contains("instanceFollowRedirects = false"),
            )
        }

        // =====================================================================
        // 10. #61 局域网解绑墓碑 410 Gone 回告协议与运行时闭环回归
        // =====================================================================
        run {
            val unboundHash = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
            val activeHash = "00112233445566778899aabbccddeeff"
            val strangerHash = "ffeeddccbbaa99887766554433221100"
            val tombstones = setOf(unboundHash)

            assertTrue(
                "evaluateInboundSpaceAuthorization prioritizes SPACE_UNBOUND_410 for tombstoned hashes over empty or new active space",
                LanSyncProtocolSpec.evaluateInboundSpaceAuthorization("", unboundHash, tombstones) ==
                    LanSyncProtocolSpec.HandshakeAuthDecision.SPACE_UNBOUND_410 &&
                    LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(activeHash, unboundHash, tombstones) ==
                    LanSyncProtocolSpec.HandshakeAuthDecision.SPACE_UNBOUND_410 &&
                    LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(activeHash, activeHash, tombstones) ==
                    LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED &&
                    LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(activeHash, strangerHash, tombstones) ==
                    LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403 &&
                    LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(activeHash, "", tombstones) ==
                    LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403 &&
                    LanSyncProtocolSpec.evaluateInboundSpaceAuthorization("", "", tombstones) ==
                    LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED,
            )

            val clientKey = "dGhlIHNhbXBsZSBub25jZQ=="
            val resp410 = LanSyncProtocolSpec.buildSpaceUnboundHandshakeResponse()
            val parsed410 = LanSyncProtocolSpec.parseServerHandshakeResponse(resp410, clientKey)
            val parsedPlain410 = LanSyncProtocolSpec.parseServerHandshakeResponse(
                "HTTP/1.1 410 Gone\r\nConnection: close\r\n\r\n",
                clientKey,
            )
            val parsed403 = LanSyncProtocolSpec.parseServerHandshakeResponse(
                LanSyncProtocolSpec.buildForbiddenHandshakeResponse(),
                clientKey,
            )
            val parsed101 = LanSyncProtocolSpec.parseServerHandshakeResponse(
                LanSyncProtocolSpec.buildServerHandshakeResponse(clientKey, "peer_b"),
                clientKey,
            )
            assertTrue(
                "parseServerHandshakeResponse distinguishes 410+SPACE_UNBOUND, plain 410, 403 Forbidden and valid 101",
                resp410.contains("HTTP/1.1 410 Gone") &&
                    resp410.contains("X-WithYou-Status: SPACE_UNBOUND") &&
                    !parsed410.accepted &&
                    parsed410.statusCode == 410 &&
                    parsed410.spaceUnbound &&
                    parsed410.withYouStatus == "SPACE_UNBOUND" &&
                    !parsedPlain410.spaceUnbound &&
                    parsedPlain410.statusCode == 410 &&
                    !parsed403.accepted &&
                    !parsed403.spaceUnbound &&
                    parsed403.statusCode == 403 &&
                    parsed101.accepted &&
                    !parsed101.spaceUnbound &&
                    parsed101.statusCode == 101,
                "parsed410=$parsed410, parsed403=$parsed403, parsed101=$parsed101",
            )

            val tombstoneCtx = Context(sandboxDir)
            val silentSent = AtomicLong(0L)
            val silentRecv = AtomicLong(0L)
            val tombstoneLan = LanSyncServerController(
                context = tombstoneCtx,
                onTraffic = { s, r -> silentSent.addAndGet(s); silentRecv.addAndGet(r) },
                onInboundFrame = { _, _ -> },
            )
            val proofUnbindKey = "v112_lan_unbind_proof_key_32byte".toByteArray(StandardCharsets.UTF_8)
            val okReg = tombstoneLan.registerUnboundSpaceHash(unboundHash, unbindKey = proofUnbindKey)
            val rejVault = tombstoneLan.registerUnboundSpaceHash("private_vault_hash")
            val rejTraversal = tombstoneLan.registerUnboundSpaceHash("../escape")
            val rejBlank = tombstoneLan.registerUnboundSpaceHash("   ")
            for (i in 0 until (LanSyncProtocolSpec.MAX_UNBOUND_TOMBSTONES + 10)) {
                tombstoneLan.registerUnboundSpaceHash("deadbeef" + i.toString().padStart(24, '0'))
            }
            val boundedSize = tombstoneLan.getUnboundSpaceHashesSnapshot().size
            tombstoneLan.setUnboundSpaceHashes(listOf(unboundHash))
            tombstoneLan.registerUnboundSpaceHash(unboundHash, unbindKey = proofUnbindKey)
            assertTrue(
                "LanSyncServerController tombstone registry enforces vault/traversal guard, bounded cap & 0-byte silence",
                okReg &&
                    !rejVault &&
                    !rejTraversal &&
                    !rejBlank &&
                    boundedSize <= LanSyncProtocolSpec.MAX_UNBOUND_TOMBSTONES &&
                    tombstoneLan.isUnboundSpaceHash(unboundHash) &&
                    !tombstoneLan.isUnboundSpaceHash(strangerHash) &&
                    silentSent.get() == 0L &&
                    silentRecv.get() == 0L,
                "boundedSize=$boundedSize, sent=${silentSent.get()}, recv=${silentRecv.get()}",
            )

            // 强制校验宿主机存在可用私网 LAN IP，严禁无网卡环境静默跳过造成假绿
            val localLanIp = tombstoneLan.findLocalLanIpAddress()
            assertTrue(
                "Host exposes an RFC1918/Link-Local LAN IP for real 410 socket regression (no silent skip)",
                localLanIp != null && LanSyncProtocolSpec.isAllowedLanAddress(localLanIp),
                "localLanIp=$localLanIp",
            )
            val activeLanIp = localLanIp!!
            run {
                val port = tombstoneLan.startServer(
                    localPeerId = "peer_unbound_srv",
                    preferredPort = 0,
                    advertiseNsd = false,
                    expectedSpaceIdHash = activeHash,
                )
                val clientLan = LanSyncServerController(
                    context = tombstoneCtx,
                    onTraffic = { _, _ -> },
                    onInboundFrame = { _, _ -> },
                )
                val callbackStatus = java.util.concurrent.atomic.AtomicInteger(0)
                val callbackHash = java.util.concurrent.atomic.AtomicReference("")
                clientLan.setOnSpaceUnboundListener { _, _, hash, status ->
                    callbackHash.set(hash)
                    callbackStatus.set(status)
                }
                var rejectedUnverified = false
                try {
                    clientLan.connectToPeer(
                        host = activeLanIp,
                        port = port,
                        localPeerId = "peer_old_client_no_key",
                        spaceIdHash = unboundHash,
                    )
                } catch (_: LanSyncServerController.UnverifiedSpaceUnboundException) {
                    rejectedUnverified = true
                }
                var caughtUnbound: LanSyncProtocolSpec.SpaceUnboundException? = null
                try {
                    clientLan.connectToPeer(
                        host = activeLanIp,
                        port = port,
                        localPeerId = "peer_old_client",
                        spaceIdHash = unboundHash,
                        unbindKey = proofUnbindKey,
                    )
                } catch (ex: LanSyncProtocolSpec.SpaceUnboundException) {
                    caughtUnbound = ex
                } finally {
                    clientLan.close()
                    tombstoneLan.close()
                }
                assertTrue(
                    "Real LAN WebSocket handshake verifies signed 410 Gone + SPACE_UNBOUND and rejects unverified 410",
                    rejectedUnverified &&
                        caughtUnbound != null &&
                        caughtUnbound.statusCode == 410 &&
                        caughtUnbound.spaceIdHash == unboundHash &&
                        callbackStatus.get() == 410 &&
                        callbackHash.get() == unboundHash,
                    "rejectedUnverified=$rejectedUnverified, caught=$caughtUnbound, cbStatus=${callbackStatus.get()}, cbHash=${callbackHash.get()}",
                )
            }
        }

        // =====================================================================
        // 11. V11.1 LAN 入站鉴权回发复用、双端互连防死锁、只读 LAN IP 与 WebDAV 多设备目录解析
        // =====================================================================
        run {
            val staticLanIp = LanSyncServerController.findLocalLanIpAddress()
            assertTrue(
                "LanSyncServerController.findLocalLanIpAddress static read returns null or valid RFC1918/Link-Local IP without socket",
                staticLanIp == null || LanSyncProtocolSpec.isAllowedLanAddress(staticLanIp),
                "staticLanIp=$staticLanIp",
            )

            // WebDAV 同账号多设备目录（手机 + 平板 ops/<selfMemberId>/ 与伴侣 ops/<partnerMemberId>/）解析
            val selfDirPath = WebDavSyncSpec.buildMemberOpsDirPath("member_alice")
            val partnerDirPath = WebDavSyncSpec.buildMemberOpsDirPath("member_bob")
            val selfOpsXml = """<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response><d:href>/dav/WithYouSync/ops/member_alice/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
  <d:response><d:href>/dav/WithYouSync/ops/member_alice/0001_phone_a.enc</d:href><d:propstat><d:prop><d:getcontentlength>1024</d:getcontentlength></d:prop></d:propstat></d:response>
  <d:response><d:href>/dav/WithYouSync/ops/member_alice/0002_tablet_a.enc</d:href><d:propstat><d:prop><d:getcontentlength>2048</d:getcontentlength></d:prop></d:propstat></d:response>
</d:multistatus>"""
            val partnerOpsXml = """<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response><d:href>/dav/WithYouSync/ops/member_bob/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
  <d:response><d:href>/dav/WithYouSync/ops/member_bob/0001_phone_b.enc</d:href><d:propstat><d:prop><d:getcontentlength>1536</d:getcontentlength></d:prop></d:propstat></d:response>
</d:multistatus>"""
            val selfEntries = WebDavSyncSpec.parsePropfindResponse(selfOpsXml, "/dav/WithYouSync/ops/member_alice/")
            val partnerEntries = WebDavSyncSpec.parsePropfindResponse(partnerOpsXml, "/dav/WithYouSync/ops/member_bob/")
            assertTrue(
                "WebDAV multi-device directory listing parses both partner and self member ops cleanly",
                selfDirPath == "ops/member_alice/" &&
                    partnerDirPath == "ops/member_bob/" &&
                    selfEntries.map { it.normalizedName } == listOf("0001_phone_a.enc", "0002_tablet_a.enc") &&
                    partnerEntries.map { it.normalizedName } == listOf("0001_phone_b.enc"),
            )

            // 真实 LAN 双向复用入站连接回发帧 + V112-P0-01 严禁非空 peerId 跨设备回退 + 双端互连防死锁实测（禁止无网卡静默跳过）
            assertTrue(
                "Host exposes an RFC1918/Link-Local LAN IP for real duplex LAN regression (no silent skip)",
                staticLanIp != null && LanSyncProtocolSpec.isAllowedLanAddress(staticLanIp),
                "staticLanIp=$staticLanIp",
            )
            val realLanIp = staticLanIp!!
            run {
                val lanCtx = Context(sandboxDir)
                val spaceHash = "11223344556677889900aabbccddeeff"
                val serverInboundFrames = java.util.Collections.synchronizedList(ArrayList<Pair<String, String>>())
                val clientInboundFrames = java.util.Collections.synchronizedList(ArrayList<Pair<String, String>>())
                val serverInboundLatch = java.util.concurrent.CountDownLatch(1)
                val serverPeerConnectedLatch = java.util.concurrent.CountDownLatch(1)
                val clientReplyLatch = java.util.concurrent.CountDownLatch(2)
                val serverConnectedMeta = java.util.concurrent.atomic.AtomicReference<Triple<String, String, Boolean>?>(null)

                val serverLan = LanSyncServerController(
                    context = lanCtx,
                    onTraffic = { _, _ -> },
                    onInboundFrame = { peerId, bytes ->
                        serverInboundFrames.add(peerId to String(bytes, StandardCharsets.UTF_8))
                        serverInboundLatch.countDown()
                    },
                )
                serverLan.setOnPeerConnectedListener { peerId, remoteHost, isInbound ->
                    if (isInbound) {
                        serverConnectedMeta.set(Triple(peerId, remoteHost, true))
                        serverPeerConnectedLatch.countDown()
                    }
                }
                val clientLan = LanSyncServerController(
                    context = lanCtx,
                    onTraffic = { _, _ -> },
                    onInboundFrame = { peerId, bytes ->
                        clientInboundFrames.add(peerId to String(bytes, StandardCharsets.UTF_8))
                        clientReplyLatch.countDown()
                    },
                )

                try {
                    val srvPort = serverLan.startServer(
                        localPeerId = "peer_server_a",
                        preferredPort = 0,
                        advertiseNsd = false,
                        expectedSpaceIdHash = spaceHash,
                    )
                    val connectedSrvPeerId = clientLan.connectToPeer(
                        host = realLanIp,
                        port = srvPort,
                        localPeerId = "peer_client_b",
                        spaceIdHash = spaceHash,
                    )
                    val peerEventArrived = serverPeerConnectedLatch.await(5, java.util.concurrent.TimeUnit.SECONDS)

                    // Client -> Server 正常发送
                    val c2sSent = clientLan.sendFrame(connectedSrvPeerId, "hello-from-client".toByteArray(StandardCharsets.UTF_8))
                    val c2sArrived = serverInboundLatch.await(5, java.util.concurrent.TimeUnit.SECONDS)

                    // V112-P0-01 强约束：精确 peerId 经入站复用送达，未知别名 peerId 必须直接拒绝返回 false 绝不跨设备回退
                    val s2cDirect = serverLan.sendFrame("peer_client_b", "reply-direct".toByteArray(StandardCharsets.UTF_8))
                    val s2cRejectedUnknown = serverLan.sendFrame("unmatched_alias_id", "reply-must-not-fallback".toByteArray(StandardCharsets.UTF_8))
                    val s2cBarrier = serverLan.sendFrame("peer_client_b", "reply-barrier".toByteArray(StandardCharsets.UTF_8))
                    val repliesArrived = clientReplyLatch.await(5, java.util.concurrent.TimeUnit.SECONDS)

                    // 双端互连防死锁：Client 也开启 ServerSocket，Server 反向出连 Client 后互发且 broadcast 不重复
                    val cliPort = clientLan.startServer(
                        localPeerId = "peer_client_b",
                        preferredPort = 0,
                        advertiseNsd = false,
                        expectedSpaceIdHash = spaceHash,
                    )
                    val reversePeerId = serverLan.connectToPeer(
                        host = realLanIp,
                        port = cliPort,
                        localPeerId = "peer_server_a",
                        spaceIdHash = spaceHash,
                    )
                    val broadcastDelivered = serverLan.broadcastFrame("dual-connected-ping".toByteArray(StandardCharsets.UTF_8))
                    val connPeersAfterDual = serverLan.getStatus().connectedPeers

                    assertTrue(
                        "LAN server routes exact peerId over inbound socket, strictly rejects unmatched peerId without cross-device fallback, and avoids dual-connect deadlock",
                        connectedSrvPeerId == "peer_server_a" &&
                            peerEventArrived &&
                            serverConnectedMeta.get()?.first == "peer_client_b" &&
                            serverConnectedMeta.get()?.third == true &&
                            c2sSent &&
                            c2sArrived &&
                            serverInboundFrames.any { it.first == "peer_client_b" && it.second == "hello-from-client" } &&
                            s2cDirect &&
                            !s2cRejectedUnknown &&
                            s2cBarrier &&
                            repliesArrived &&
                            clientInboundFrames.any { it.second == "reply-direct" } &&
                            clientInboundFrames.any { it.second == "reply-barrier" } &&
                            clientInboundFrames.none { it.second == "reply-must-not-fallback" } &&
                            reversePeerId == "peer_client_b" &&
                            broadcastDelivered == 1 &&
                            connPeersAfterDual == listOf("peer_client_b"),
                        "meta=${serverConnectedMeta.get()}, s2cDirect=$s2cDirect, s2cRejectedUnknown=$s2cRejectedUnknown, srvIn=$serverInboundFrames, cliIn=$clientInboundFrames, broadcast=$broadcastDelivered, peers=$connPeersAfterDual",
                    )
                } finally {
                    clientLan.close()
                    serverLan.close()
                }
            }
        }

        // =====================================================================
        // 12. V11.7 热点/局域网 UDP 48721 零明文发现、固定端口 48720 优先绑定、模拟器 NAT 诊断与同 peerId 热替换
        // =====================================================================
        run {
            val probeHash = "0123456789abcdef0123456789abcdef"
            val probeWire = LanSyncProtocolSpec.encodeUdpDiscoveryPacket(
                isProbe = true,
                spaceIdHash = probeHash,
                peerId = "dev_hotspot_phone",
                wsPort = LanSyncProtocolSpec.DEFAULT_LAN_PORT,
            )
            val decodedProbe = LanSyncProtocolSpec.decodeUdpDiscoveryPacket(probeWire)
            val pongWire = LanSyncProtocolSpec.encodeUdpDiscoveryPacket(
                isProbe = false,
                spaceIdHash = probeHash,
                peerId = "dev_hotspot_pad",
                wsPort = 48729,
            )
            val decodedPong = LanSyncProtocolSpec.decodeUdpDiscoveryPacket(pongWire)
            val badMagic = probeWire.copyOf().also { it[0] = 'X'.code.toByte() }
            val truncatedUdp = probeWire.copyOf(probeWire.size - 3)
            assertTrue(
                "UDP 48721 discovery PROBE/PONG packets round-trip cleanly and reject corrupted/truncated bytes",
                decodedProbe != null &&
                    decodedProbe.isProbe &&
                    decodedProbe.spaceIdHash == probeHash &&
                    decodedProbe.peerId == "dev_hotspot_phone" &&
                    decodedProbe.wsPort == LanSyncProtocolSpec.DEFAULT_LAN_PORT &&
                    decodedPong != null &&
                    !decodedPong.isProbe &&
                    decodedPong.wsPort == 48729 &&
                    LanSyncProtocolSpec.decodeUdpDiscoveryPacket(badMagic) == null &&
                    LanSyncProtocolSpec.decodeUdpDiscoveryPacket(truncatedUdp) == null,
                "probe=$decodedProbe, pong=$decodedPong",
            )
            assertThrows("UDP discovery encoder rejects vault identifier") {
                LanSyncProtocolSpec.encodeUdpDiscoveryPacket(
                    isProbe = true,
                    spaceIdHash = "private_vault_hash",
                    peerId = "dev_a",
                    wsPort = 48720,
                )
            }
            assertThrows("UDP discovery encoder rejects privileged port < 1024") {
                LanSyncProtocolSpec.encodeUdpDiscoveryPacket(
                    isProbe = true,
                    spaceIdHash = probeHash,
                    peerId = "dev_a",
                    wsPort = 80,
                )
            }

            assertTrue(
                "isLikelyEmulatorNat detects Android emulator NAT (10.0.2.15/10.0.2.2) without false positives on real LAN/hotspot IPs",
                LanSyncProtocolSpec.isLikelyEmulatorNat(listOf("10.0.2.15"), "10.0.2.2") &&
                    LanSyncProtocolSpec.isLikelyEmulatorNat(listOf("10.0.2.16"), null) &&
                    !LanSyncProtocolSpec.isLikelyEmulatorNat(listOf("192.168.43.1"), "192.168.43.1") &&
                    !LanSyncProtocolSpec.isLikelyEmulatorNat(listOf("192.168.31.88"), "192.168.31.1") &&
                    !LanSyncProtocolSpec.isLikelyEmulatorNat(listOf("172.20.10.2"), "172.20.10.1"),
            )

            val lanIps = LanSyncServerController.findLocalLanIpAddresses()
            assertTrue(
                "findLocalLanIpAddresses returns only RFC1918/Link-Local addresses without emitting network traffic",
                lanIps.all { LanSyncProtocolSpec.isAllowedLanAddress(it) },
                "lanIps=$lanIps",
            )

            // 48720 优先绑定 + 第二实例冲突平滑回退 + 同 peerId 新入站热替换不触发 409 Conflict 误杀
            val v117Ctx = Context(sandboxDir)
            val srv1 = LanSyncServerController(
                context = v117Ctx,
                onTraffic = { _, _ -> },
                onInboundFrame = { _, _ -> },
            )
            val srv2 = LanSyncServerController(
                context = v117Ctx,
                onTraffic = { _, _ -> },
                onInboundFrame = { _, _ -> },
            )
            val cli1 = LanSyncServerController(
                context = v117Ctx,
                onTraffic = { _, _ -> },
                onInboundFrame = { _, _ -> },
            )
            val cli2 = LanSyncServerController(
                context = v117Ctx,
                onTraffic = { _, _ -> },
                onInboundFrame = { _, _ -> },
            )
            try {
                val p1 = srv1.startServer(
                    localPeerId = "peer_v117_s1",
                    preferredPort = 0,
                    advertiseNsd = false,
                    expectedSpaceIdHash = probeHash,
                )
                val p2 = srv2.startServer(
                    localPeerId = "peer_v117_s2",
                    preferredPort = 0,
                    advertiseNsd = false,
                    expectedSpaceIdHash = probeHash,
                )
                assertTrue(
                    "startServer(preferredPort=0) binds valid port (preferring 48720) and second instance falls back cleanly",
                    p1 in 1024..65535 && p2 in 1024..65535 && p1 != p2,
                    "p1=$p1, p2=$p2",
                )

                val diag = srv1.getLocalLanDiagnostics()
                assertTrue(
                    "getLocalLanDiagnostics returns consistent host/port/allLanIps",
                    diag.port == p1 && diag.serverRunning && diag.allLanIps.all { LanSyncProtocolSpec.isAllowedLanAddress(it) },
                    "diag=$diag",
                )

                val localLanIp = lanIps.firstOrNull()
                if (localLanIp != null && LanSyncProtocolSpec.isAllowedLanAddress(localLanIp)) {
                    // 第一个连接以 peer_same_id 入站，紧接着第二个连接以同一已鉴权 peer_same_id 入站，必须热替换放行而不报 409 Conflict
                    val r1 = cli1.connectToPeer(
                        host = localLanIp,
                        port = p1,
                        localPeerId = "peer_same_id",
                        spaceIdHash = probeHash,
                    )
                    val r2 = cli2.connectToPeer(
                        host = localLanIp,
                        port = p1,
                        localPeerId = "peer_same_id",
                        spaceIdHash = probeHash,
                    )
                    val sentAfterHotSwap = cli2.sendFrame(r2, "after-hotswap".toByteArray(StandardCharsets.UTF_8))
                    assertTrue(
                        "Authenticated reconnect with same peerId hot-replaces stale inbound socket without 409 Conflict",
                        r1 == "peer_v117_s1" && r2 == "peer_v117_s1" && sentAfterHotSwap,
                        "r1=$r1, r2=$r2, sent=$sentAfterHotSwap",
                    )
                }
            } finally {
                cli2.close()
                cli1.close()
                srv2.close()
                srv1.close()
            }
        }

        // =====================================================================
        // 13. V11.2 + V11.7 传输安全加固全量回归（410 篡改证明 / pairingToken / R1-S-02 双向握手鉴权与安全热替换 / UDP 认证标签 / 自连与墓碑驱逐 / WYL1 Long 溢出 / WebDAV ops 成员目录审计）
        // =====================================================================
        run {
            val v112LanIp = LanSyncServerController.findLocalLanIpAddress()
            assertTrue(
                "Host exposes an RFC1918/Link-Local LAN IP for V11.7 transport security socket tests",
                v112LanIp != null && LanSyncProtocolSpec.isAllowedLanAddress(v112LanIp),
                "v112LanIp=$v112LanIp",
            )
            val lanHost = v112LanIp!!

            // 13.1 410 篡改证明与 Fail-Closed（协议层 + 真实伪造服务端 Socket 层）
            val unbindSpaceHash = "b1c2d3e4f5061728394a5b6c7d8e9f01"
            val unbindKey = LanSyncProtocolSpec.deriveUnbindTombstoneKey(ByteArray(32) { (it + 19).toByte() })
            val sampleClientKey = "dGhlIHNhbXBsZSBub25jZQ=="
            val validProof = LanSyncProtocolSpec.computeUnbindProofHex(unbindKey, unbindSpaceHash, sampleClientKey)
            val tamperedFirstChar = if (validProof[0] == 'a') 'b' else 'a'
            val tamperedProof = tamperedFirstChar + validProof.substring(1)
            val wrongKeyProof = LanSyncProtocolSpec.computeUnbindProofHex(ByteArray(32) { 0x55 }, unbindSpaceHash, sampleClientKey)
            assertTrue(
                "verifyUnbindProof accepts exact HMAC proof and rejects tampered, replayed, malformed or null-key proofs (Fail-Closed)",
                LanSyncProtocolSpec.verifyUnbindProof(unbindKey, unbindSpaceHash, sampleClientKey, validProof) &&
                    !LanSyncProtocolSpec.verifyUnbindProof(unbindKey, unbindSpaceHash, sampleClientKey, tamperedProof) &&
                    !LanSyncProtocolSpec.verifyUnbindProof(unbindKey, unbindSpaceHash, sampleClientKey, wrongKeyProof) &&
                    !LanSyncProtocolSpec.verifyUnbindProof(unbindKey, unbindSpaceHash, "AAAAAAAAAAAAAAAAAAAAAA==", validProof) &&
                    !LanSyncProtocolSpec.verifyUnbindProof(unbindKey, "00000000000000000000000000000000", sampleClientKey, validProof) &&
                    !LanSyncProtocolSpec.verifyUnbindProof(null, unbindSpaceHash, sampleClientKey, validProof) &&
                    !LanSyncProtocolSpec.verifyUnbindProof(ByteArray(0), unbindSpaceHash, sampleClientKey, validProof) &&
                    !LanSyncProtocolSpec.verifyUnbindProof(unbindKey, unbindSpaceHash, sampleClientKey, null) &&
                    !LanSyncProtocolSpec.verifyUnbindProof(unbindKey, unbindSpaceHash, sampleClientKey, "not-64-hex"),
                "validProofLen=${validProof.length}",
            )

            val mitmServer = java.net.ServerSocket().apply {
                reuseAddress = true
                soTimeout = 5000
                bind(java.net.InetSocketAddress(java.net.InetAddress.getByName(lanHost), 0))
            }
            val mitmPort = mitmServer.localPort
            val mitmDone = java.util.concurrent.CountDownLatch(1)
            val mitmThread = Thread({
                try {
                    mitmServer.use { srv ->
                        for (attempt in 0 until 2) {
                            srv.accept().use { sock ->
                                sock.soTimeout = 3000
                                val reqBytes = ByteArray(4096)
                                val readLen = sock.getInputStream().read(reqBytes).coerceAtLeast(0)
                                val reqStr = String(reqBytes, 0, readLen, StandardCharsets.US_ASCII)
                                val parsed = LanSyncProtocolSpec.parseClientHandshakeRequest(reqStr)
                                val responseStr = if (attempt == 0 && parsed != null) {
                                    val realProof = LanSyncProtocolSpec.computeUnbindProofHex(unbindKey, unbindSpaceHash, parsed.clientKey)
                                    val flipped = (if (realProof[0] == '0') '1' else '0') + realProof.substring(1)
                                    LanSyncProtocolSpec.buildSpaceUnboundHandshakeResponse(flipped)
                                } else {
                                    LanSyncProtocolSpec.buildSpaceUnboundHandshakeResponse(null)
                                }
                                sock.getOutputStream().write(responseStr.toByteArray(StandardCharsets.US_ASCII))
                                sock.getOutputStream().flush()
                            }
                        }
                    }
                } catch (_: Throwable) {
                } finally {
                    mitmDone.countDown()
                }
            }, "v112-mitm-410").apply { isDaemon = true; start() }

            val mitmClient = LanSyncServerController(
                context = Context(sandboxDir),
                onTraffic = { _, _ -> },
                onInboundFrame = { _, _ -> },
            )
            val mitmCallbackCount = java.util.concurrent.atomic.AtomicInteger(0)
            mitmClient.setOnSpaceUnboundListener { _, _, _, _ -> mitmCallbackCount.incrementAndGet() }
            var tamperedRejected = false
            var unsignedRejected = false
            try {
                try {
                    mitmClient.connectToPeer(
                        host = lanHost,
                        port = mitmPort,
                        localPeerId = "peer_mitm_victim_1",
                        spaceIdHash = unbindSpaceHash,
                        unbindKey = unbindKey,
                    )
                } catch (_: LanSyncServerController.UnverifiedSpaceUnboundException) {
                    tamperedRejected = true
                }
                try {
                    mitmClient.connectToPeer(
                        host = lanHost,
                        port = mitmPort,
                        localPeerId = "peer_mitm_victim_2",
                        spaceIdHash = unbindSpaceHash,
                        unbindKey = unbindKey,
                    )
                } catch (_: LanSyncServerController.UnverifiedSpaceUnboundException) {
                    unsignedRejected = true
                }
            } finally {
                mitmClient.close()
                runCatching { mitmServer.close() }
                mitmDone.await(3, java.util.concurrent.TimeUnit.SECONDS)
                mitmThread.join(1000)
            }
            assertTrue(
                "Real socket client rejects both tampered-proof 410 and unsigned 410 with UnverifiedSpaceUnboundException and 0 callbacks",
                tamperedRejected && unsignedRejected && mitmCallbackCount.get() == 0,
                "tamperedRejected=$tamperedRejected, unsignedRejected=$unsignedRejected, callbacks=${mitmCallbackCount.get()}",
            )

            // 13.2 pairingToken 协议矩阵 + 真实 Socket 鉴权 + 服务端自身 token 绝不外泄 + stop() 清零
            val pairToken = "tok_v112_secret_9876"
            val pairSpaceHash = "22334455667788990011aabbccddeeff"
            val reqWithToken = LanSyncProtocolSpec.buildClientHandshakeRequest(
                hostHeader = "$lanHost:45678",
                clientKey = sampleClientKey,
                peerId = "peer_pair_cli",
                spaceIdHash = "",
                pairingToken = pairToken,
            )
            val parsedTokenReq = LanSyncProtocolSpec.parseClientHandshakeRequest(reqWithToken)
            assertTrue(
                "pairingToken round-trips in RFC 6455 handshake and enforces strict authorization matrix",
                parsedTokenReq != null &&
                    parsedTokenReq.pairingToken == pairToken &&
                    LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(
                        expectedSpaceIdHash = "",
                        actualSpaceIdHash = "",
                        unboundSpaceHashes = emptySet(),
                        requireExpectedSpaceHash = true,
                        expectedPairingToken = pairToken,
                        actualPairingToken = pairToken,
                    ) == LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED &&
                    LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(
                        expectedSpaceIdHash = "",
                        actualSpaceIdHash = "",
                        unboundSpaceHashes = emptySet(),
                        requireExpectedSpaceHash = true,
                        expectedPairingToken = pairToken,
                        actualPairingToken = "",
                    ) == LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403 &&
                    LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(
                        expectedSpaceIdHash = "",
                        actualSpaceIdHash = "",
                        unboundSpaceHashes = emptySet(),
                        requireExpectedSpaceHash = true,
                        expectedPairingToken = pairToken,
                        actualPairingToken = "wrong_token",
                    ) == LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403 &&
                    LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(
                        expectedSpaceIdHash = pairSpaceHash,
                        actualSpaceIdHash = pairSpaceHash,
                        unboundSpaceHashes = emptySet(),
                        requireExpectedSpaceHash = true,
                        expectedPairingToken = pairToken,
                        actualPairingToken = pairToken,
                    ) == LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED &&
                    LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(
                        expectedSpaceIdHash = pairSpaceHash,
                        actualSpaceIdHash = unbindSpaceHash,
                        unboundSpaceHashes = setOf(unbindSpaceHash),
                        requireExpectedSpaceHash = true,
                        expectedPairingToken = pairToken,
                        actualPairingToken = pairToken,
                    ) == LanSyncProtocolSpec.HandshakeAuthDecision.SPACE_UNBOUND_410,
                "parsedTokenReq=$parsedTokenReq",
            )
            assertThrows("buildClientHandshakeRequest rejects vault keyword in pairingToken") {
                LanSyncProtocolSpec.buildClientHandshakeRequest(
                    hostHeader = "$lanHost:45678",
                    clientKey = sampleClientKey,
                    peerId = "peer_pair_cli",
                    pairingToken = "vault_token_evil",
                )
            }

            val pairSrv = LanSyncServerController(Context(sandboxDir), { _, _ -> }, { _, _ -> })
            val pairCli = LanSyncServerController(Context(sandboxDir), { _, _ -> }, { _, _ -> })
            val captureServer = java.net.ServerSocket().apply {
                reuseAddress = true
                soTimeout = 5000
                bind(java.net.InetSocketAddress(java.net.InetAddress.getByName(lanHost), 0))
            }
            val capturedOutboundHeaders = java.util.concurrent.atomic.AtomicReference("")
            val captureLatch = java.util.concurrent.CountDownLatch(1)
            val captureThread = Thread({
                try {
                    captureServer.use { srv ->
                        srv.accept().use { sock ->
                            sock.soTimeout = 3000
                            val buf = ByteArray(4096)
                            val n = sock.getInputStream().read(buf).coerceAtLeast(0)
                            capturedOutboundHeaders.set(String(buf, 0, n, StandardCharsets.US_ASCII))
                            sock.getOutputStream().write(LanSyncProtocolSpec.buildForbiddenHandshakeResponse().toByteArray(StandardCharsets.US_ASCII))
                            sock.getOutputStream().flush()
                        }
                    }
                } catch (_: Throwable) {
                } finally {
                    captureLatch.countDown()
                }
            }, "v112-capture-outbound").apply { isDaemon = true; start() }

            var missingTokenRejected403 = false
            var wrongTokenRejected403 = false
            var validTokenPeerId = ""
            var leakedServerToken = true
            var afterStopNoTokenPeerId = ""
            try {
                val pPort = pairSrv.startServer(
                    localPeerId = "peer_pair_srv",
                    preferredPort = 0,
                    advertiseNsd = false,
                    expectedSpaceIdHash = "",
                    expectedPairingToken = pairToken,
                )
                try {
                    pairCli.connectToPeer(host = lanHost, port = pPort, localPeerId = "peer_c1")
                } catch (ex: SecurityException) {
                    missingTokenRejected403 = ex.message?.contains("403") == true
                }
                try {
                    pairCli.connectToPeer(host = lanHost, port = pPort, localPeerId = "peer_c2", pairingToken = "wrong_tok")
                } catch (ex: SecurityException) {
                    wrongTokenRejected403 = ex.message?.contains("403") == true
                }
                validTokenPeerId = pairCli.connectToPeer(
                    host = lanHost,
                    port = pPort,
                    localPeerId = "peer_c3",
                    pairingToken = pairToken,
                )

                try {
                    pairSrv.connectToPeer(
                        host = lanHost,
                        port = captureServer.localPort,
                        localPeerId = "peer_pair_srv",
                        spaceIdHash = pairSpaceHash,
                    )
                } catch (_: Throwable) {
                }
                captureLatch.await(3, java.util.concurrent.TimeUnit.SECONDS)
                val outReq = capturedOutboundHeaders.get()
                leakedServerToken = outReq.isEmpty() ||
                    outReq.contains(pairToken) ||
                    outReq.contains(LanSyncProtocolSpec.HEADER_PAIRING_TOKEN, ignoreCase = true)

                pairCli.stop()
                pairSrv.stop()
                val pPort2 = pairSrv.startServer(
                    localPeerId = "peer_pair_srv",
                    preferredPort = 0,
                    advertiseNsd = false,
                    expectedSpaceIdHash = pairSpaceHash,
                )
                afterStopNoTokenPeerId = pairCli.connectToPeer(
                    host = lanHost,
                    port = pPort2,
                    localPeerId = "peer_c4",
                    spaceIdHash = pairSpaceHash,
                )
            } finally {
                pairCli.close()
                pairSrv.close()
                runCatching { captureServer.close() }
                captureThread.join(1000)
            }
            assertTrue(
                "Real LAN socket enforces pairingToken (403 on missing/wrong, 101 on match), never leaks server token outbound, and clears token on stop()",
                missingTokenRejected403 &&
                    wrongTokenRejected403 &&
                    validTokenPeerId == "peer_pair_srv" &&
                    !leakedServerToken &&
                    afterStopNoTokenPeerId == "peer_pair_srv",
                "missing403=$missingTokenRejected403, wrong403=$wrongTokenRejected403, valid=$validTokenPeerId, leaked=$leakedServerToken, afterStop=$afterStopNoTokenPeerId",
            )

            // 13.3 R1-S-02 + R1-D-05 + R1-S-16：WS 双向 Challenge-Response 握手鉴权、防未认证热替换劫持、防重放、伪造 101 拦截、UDP 认证标签、本机自连拒接与墓碑即刻驱逐
            val authSpaceHash = "3344556677889900aabbccddeeff1122"
            val authMasterKey = ByteArray(32) { (it * 13 + 7).toByte() }
            val lanAuthKey = LanSyncProtocolSpec.deriveLanAuthKey(authMasterKey, authSpaceHash)
            val wrongLanAuthKey = LanSyncProtocolSpec.deriveLanAuthKey(ByteArray(32) { 0x66 }, authSpaceHash)
            val lanDiscoveryKey = LanSyncProtocolSpec.deriveLanDiscoveryKey(authMasterKey, authSpaceHash)
            val wrongDiscoveryKey = LanSyncProtocolSpec.deriveLanDiscoveryKey(ByteArray(32) { 0x77 }, authSpaceHash)

            val authSrvFrames = java.util.Collections.synchronizedList(ArrayList<Pair<String, String>>())
            val frame1Latch = java.util.concurrent.CountDownLatch(1)
            val frameAfterAttackLatch = java.util.concurrent.CountDownLatch(1)
            val frameAfterSwapLatch = java.util.concurrent.CountDownLatch(1)
            val authSrv = LanSyncServerController(
                context = Context(sandboxDir),
                onTraffic = { _, _ -> },
                onInboundFrame = { pId, bytes ->
                    val msg = String(bytes, StandardCharsets.UTF_8)
                    authSrvFrames.add(pId to msg)
                    when (msg) {
                        "legit-frame-1" -> frame1Latch.countDown()
                        "legit-still-alive" -> frameAfterAttackLatch.countDown()
                        "legit-hot-replaced" -> frameAfterSwapLatch.countDown()
                    }
                },
            )
            val cliLegit1 = LanSyncServerController(Context(sandboxDir), { _, _ -> }, { _, _ -> })
            val cliAttackerNoKey = LanSyncServerController(Context(sandboxDir), { _, _ -> }, { _, _ -> })
            val cliAttackerBadKey = LanSyncServerController(Context(sandboxDir), { _, _ -> }, { _, _ -> })
            val cliLegit2 = LanSyncServerController(Context(sandboxDir), { _, _ -> }, { _, _ -> })

            var unauthHotReplaceBlocked403 = false
            var wrongKeyHotReplaceBlocked403 = false
            var within5MinSkewAccepted101 = false
            var expiredTsBlocked403WithClockSkewHeader = false
            var wrongKeyOverSkewNoClockSkewLeak = false
            var replayNonceBlocked403 = false
            var legit1StillAliveAfterAttacks = false
            var legit2HotSwapOk = false
            var selfConnectBlocked = false
            var tombstoneEvictedAll = false
            var fakeServerRejected = false
            try {
                val aPort = authSrv.startServer(
                    localPeerId = "peer_auth_srv",
                    preferredPort = 0,
                    advertiseNsd = false,
                    expectedSpaceIdHash = authSpaceHash,
                    lanAuthKey = lanAuthKey,
                    lanDiscoveryKey = lanDiscoveryKey,
                )

                // 本机自连保护：连接自身监听的 host:boundPort 必须抛 IllegalArgumentException
                try {
                    authSrv.connectToPeer(
                        host = lanHost,
                        port = aPort,
                        localPeerId = "peer_auth_srv",
                        spaceIdHash = authSpaceHash,
                        lanAuthKey = lanAuthKey,
                    )
                } catch (_: IllegalArgumentException) {
                    selfConnectBlocked = true
                }

                // 1) 合法伴侣 1 持 lanAuthKey 双向鉴权连入并通帧
                val srvId1 = cliLegit1.connectToPeer(
                    host = lanHost,
                    port = aPort,
                    localPeerId = "peer_auth_partner",
                    spaceIdHash = authSpaceHash,
                    lanAuthKey = lanAuthKey,
                )
                cliLegit1.sendFrame(srvId1, "legit-frame-1".toByteArray(StandardCharsets.UTF_8))
                val f1Ok = frame1Latch.await(5, java.util.concurrent.TimeUnit.SECONDS)

                // 2) 未持密钥攻击者伪造同一 peerId 试图热替换 -> 403 拒连
                try {
                    cliAttackerNoKey.connectToPeer(
                        host = lanHost,
                        port = aPort,
                        localPeerId = "peer_auth_partner",
                        spaceIdHash = authSpaceHash,
                    )
                } catch (ex: SecurityException) {
                    unauthHotReplaceBlocked403 = ex.message?.contains("403") == true
                }

                // 3) 错误密钥攻击者伪造同一 peerId 试图热替换 -> 403 拒连
                try {
                    cliAttackerBadKey.connectToPeer(
                        host = lanHost,
                        port = aPort,
                        localPeerId = "peer_auth_partner",
                        spaceIdHash = authSpaceHash,
                        lanAuthKey = wrongLanAuthKey,
                    )
                } catch (ex: SecurityException) {
                    wrongKeyHotReplaceBlocked403 = ex.message?.contains("403") == true
                }

                // 4a) R2-NS-04: ±5 分钟内（如 -120s 偏移、真密钥正确 MAC）离线直连时钟偏移允许 101 通过
                val skewOkTs = System.currentTimeMillis() - 120_000L
                val skewOkNonce = LanSyncProtocolSpec.generateAuthNonceHex()
                val skewOkKey = LanSyncProtocolSpec.generateWebSocketClientKey()
                val skewOkMac = LanSyncProtocolSpec.computeClientHandshakeMacHex(
                    lanAuthKey = lanAuthKey,
                    spaceIdHash = authSpaceHash,
                    peerId = "peer_skew_within_5m",
                    clientKey = skewOkKey,
                    authTsMs = skewOkTs,
                    authNonce = skewOkNonce,
                )
                val skewOkReq = LanSyncProtocolSpec.buildClientHandshakeRequest(
                    hostHeader = "$lanHost:$aPort",
                    clientKey = skewOkKey,
                    peerId = "peer_skew_within_5m",
                    spaceIdHash = authSpaceHash,
                    authTsMs = skewOkTs,
                    authNonce = skewOkNonce,
                    authMac = skewOkMac,
                )
                java.net.Socket().use { rawSock ->
                    rawSock.connect(java.net.InetSocketAddress(lanHost, aPort), 3000)
                    rawSock.soTimeout = 3000
                    rawSock.getOutputStream().write(skewOkReq.toByteArray(StandardCharsets.US_ASCII))
                    rawSock.getOutputStream().flush()
                    val respBuf = ByteArray(1024)
                    val n = rawSock.getInputStream().read(respBuf).coerceAtLeast(0)
                    val respText = String(respBuf, 0, n, StandardCharsets.US_ASCII)
                    val parsedSkewOk = LanSyncProtocolSpec.parseServerHandshakeResponse(respText, skewOkKey)
                    within5MinSkewAccepted101 = parsedSkewOk.accepted
                }

                // 4b) R2-NS-04: 超过 ±5 分钟（如 -360s）且真密钥 MAC 正确 -> 403 且携带 X-WithYou-Auth-Error: CLOCK_SKEW
                val staleTs = System.currentTimeMillis() - 360_000L
                val staleNonce = LanSyncProtocolSpec.generateAuthNonceHex()
                val staleKey = LanSyncProtocolSpec.generateWebSocketClientKey()
                val staleMac = LanSyncProtocolSpec.computeClientHandshakeMacHex(
                    lanAuthKey = lanAuthKey,
                    spaceIdHash = authSpaceHash,
                    peerId = "peer_auth_partner",
                    clientKey = staleKey,
                    authTsMs = staleTs,
                    authNonce = staleNonce,
                )
                val staleReq = LanSyncProtocolSpec.buildClientHandshakeRequest(
                    hostHeader = "$lanHost:$aPort",
                    clientKey = staleKey,
                    peerId = "peer_auth_partner",
                    spaceIdHash = authSpaceHash,
                    authTsMs = staleTs,
                    authNonce = staleNonce,
                    authMac = staleMac,
                )
                java.net.Socket().use { rawSock ->
                    rawSock.connect(java.net.InetSocketAddress(lanHost, aPort), 3000)
                    rawSock.soTimeout = 3000
                    rawSock.getOutputStream().write(staleReq.toByteArray(StandardCharsets.US_ASCII))
                    rawSock.getOutputStream().flush()
                    val respBuf = ByteArray(1024)
                    val n = rawSock.getInputStream().read(respBuf).coerceAtLeast(0)
                    val respText = String(respBuf, 0, n, StandardCharsets.US_ASCII)
                    val parsedStale = LanSyncProtocolSpec.parseServerHandshakeResponse(respText, staleKey)
                    expiredTsBlocked403WithClockSkewHeader = respText.startsWith("HTTP/1.1 403") &&
                        respText.contains("${LanSyncProtocolSpec.HEADER_AUTH_ERROR}: ${LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW}") &&
                        parsedStale.statusCode == 403 &&
                        parsedStale.authError == LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW
                }

                // 4c) 错误密钥 + 超过 ±5 分钟 -> 403 但绝不泄漏 X-WithYou-Auth-Error: CLOCK_SKEW
                val wrongSkewKey = LanSyncProtocolSpec.generateWebSocketClientKey()
                val wrongSkewNonce = LanSyncProtocolSpec.generateAuthNonceHex()
                val wrongSkewMac = LanSyncProtocolSpec.computeClientHandshakeMacHex(
                    lanAuthKey = wrongLanAuthKey,
                    spaceIdHash = authSpaceHash,
                    peerId = "peer_auth_partner",
                    clientKey = wrongSkewKey,
                    authTsMs = staleTs,
                    authNonce = wrongSkewNonce,
                )
                val wrongSkewReq = LanSyncProtocolSpec.buildClientHandshakeRequest(
                    hostHeader = "$lanHost:$aPort",
                    clientKey = wrongSkewKey,
                    peerId = "peer_auth_partner",
                    spaceIdHash = authSpaceHash,
                    authTsMs = staleTs,
                    authNonce = wrongSkewNonce,
                    authMac = wrongSkewMac,
                )
                java.net.Socket().use { rawSock ->
                    rawSock.connect(java.net.InetSocketAddress(lanHost, aPort), 3000)
                    rawSock.soTimeout = 3000
                    rawSock.getOutputStream().write(wrongSkewReq.toByteArray(StandardCharsets.US_ASCII))
                    rawSock.getOutputStream().flush()
                    val respBuf = ByteArray(1024)
                    val n = rawSock.getInputStream().read(respBuf).coerceAtLeast(0)
                    val respText = String(respBuf, 0, n, StandardCharsets.US_ASCII)
                    val parsedWrongSkew = LanSyncProtocolSpec.parseServerHandshakeResponse(respText, wrongSkewKey)
                    wrongKeyOverSkewNoClockSkewLeak = respText.startsWith("HTTP/1.1 403") &&
                        !respText.contains(LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW) &&
                        parsedWrongSkew.authError == null
                }

                // 5) 重放相同 authNonce 攻击 -> 首次 101 接受、二次重放 403 拒连
                val replayTs = System.currentTimeMillis()
                val replayNonce = LanSyncProtocolSpec.generateAuthNonceHex()
                val replayKey = LanSyncProtocolSpec.generateWebSocketClientKey()
                val replayMac = LanSyncProtocolSpec.computeClientHandshakeMacHex(
                    lanAuthKey = lanAuthKey,
                    spaceIdHash = authSpaceHash,
                    peerId = "peer_replay_probe",
                    clientKey = replayKey,
                    authTsMs = replayTs,
                    authNonce = replayNonce,
                )
                val replayReq = LanSyncProtocolSpec.buildClientHandshakeRequest(
                    hostHeader = "$lanHost:$aPort",
                    clientKey = replayKey,
                    peerId = "peer_replay_probe",
                    spaceIdHash = authSpaceHash,
                    authTsMs = replayTs,
                    authNonce = replayNonce,
                    authMac = replayMac,
                )
                var firstReplayAccepted = false
                java.net.Socket().use { s1 ->
                    s1.connect(java.net.InetSocketAddress(lanHost, aPort), 3000)
                    s1.soTimeout = 3000
                    s1.getOutputStream().write(replayReq.toByteArray(StandardCharsets.US_ASCII))
                    s1.getOutputStream().flush()
                    val buf = ByteArray(1024)
                    val n = s1.getInputStream().read(buf).coerceAtLeast(0)
                    val resp1 = String(buf, 0, n, StandardCharsets.US_ASCII)
                    val parsedResp1 = LanSyncProtocolSpec.parseServerHandshakeResponse(resp1, replayKey)
                    firstReplayAccepted = parsedResp1.accepted && LanSyncProtocolSpec.verifyServerHandshakeMac(
                        lanAuthKey = lanAuthKey,
                        spaceIdHash = authSpaceHash,
                        serverPeerId = "peer_auth_srv",
                        clientPeerId = "peer_replay_probe",
                        clientKey = replayKey,
                        authTsMs = replayTs,
                        authNonce = replayNonce,
                        actualServerMacHex = parsedResp1.serverMac,
                    )
                }
                java.net.Socket().use { s2 ->
                    s2.connect(java.net.InetSocketAddress(lanHost, aPort), 3000)
                    s2.soTimeout = 3000
                    s2.getOutputStream().write(replayReq.toByteArray(StandardCharsets.US_ASCII))
                    s2.getOutputStream().flush()
                    val buf = ByteArray(1024)
                    val n = s2.getInputStream().read(buf).coerceAtLeast(0)
                    val resp2 = String(buf, 0, n, StandardCharsets.US_ASCII)
                    replayNonceBlocked403 = firstReplayAccepted && resp2.startsWith("HTTP/1.1 403")
                }

                // 6) 上述全部未认证/重放攻击结束后，原合法伴侣 1 会话必须完好无损仍可通信
                val aliveSent = cliLegit1.sendFrame(srvId1, "legit-still-alive".toByteArray(StandardCharsets.UTF_8))
                legit1StillAliveAfterAttacks = f1Ok && aliveSent && frameAfterAttackLatch.await(5, java.util.concurrent.TimeUnit.SECONDS)

                // 7) 合法伴侣 2 持正确 lanAuthKey 以同 peerId 切网热替换 -> 双向验签通过并安全顶替旧会话
                val srvId2 = cliLegit2.connectToPeer(
                    host = lanHost,
                    port = aPort,
                    localPeerId = "peer_auth_partner",
                    spaceIdHash = authSpaceHash,
                    lanAuthKey = lanAuthKey,
                )
                val swapSent = cliLegit2.sendFrame(srvId2, "legit-hot-replaced".toByteArray(StandardCharsets.UTF_8))
                legit2HotSwapOk = srvId2 == "peer_auth_srv" && swapSent && frameAfterSwapLatch.await(5, java.util.concurrent.TimeUnit.SECONDS)

                // 8) 写入当前空间解绑墓碑必须即刻驱逐全部活跃会话（R1-D-04）
                authSrv.setUnboundSpaceTombstones(mapOf(authSpaceHash to null))
                tombstoneEvictedAll = authSrv.getStatus().connectedPeers.isEmpty()

                // 9) 伪造 101 服务端（缺/篡改 X-WithYou-Server-Mac）必须被持 lanAuthKey 的客户端拒连
                val spoofServer = java.net.ServerSocket().apply {
                    reuseAddress = true
                    soTimeout = 5000
                    bind(java.net.InetSocketAddress(java.net.InetAddress.getByName(lanHost), 0))
                }
                val spoofDone = java.util.concurrent.CountDownLatch(1)
                val spoofThread = Thread({
                    try {
                        spoofServer.use { srv ->
                            srv.accept().use { sock ->
                                sock.soTimeout = 3000
                                val buf = ByteArray(4096)
                                val n = sock.getInputStream().read(buf).coerceAtLeast(0)
                                val req = LanSyncProtocolSpec.parseClientHandshakeRequest(String(buf, 0, n, StandardCharsets.US_ASCII))
                                if (req != null) {
                                    // 仅回普通 101，缺少合法 X-WithYou-Server-Mac
                                    val spoof101 = LanSyncProtocolSpec.buildServerHandshakeResponse(
                                        secWebSocketKey = req.clientKey,
                                        serverPeerId = "peer_spoof_srv",
                                        serverMac = "f".repeat(64),
                                    )
                                    sock.getOutputStream().write(spoof101.toByteArray(StandardCharsets.US_ASCII))
                                    sock.getOutputStream().flush()
                                }
                            }
                        }
                    } catch (_: Throwable) {
                    } finally {
                        spoofDone.countDown()
                    }
                }, "v117-spoof-101").apply { isDaemon = true; start() }
                val spoofCli = LanSyncServerController(Context(sandboxDir), { _, _ -> }, { _, _ -> })
                try {
                    try {
                        spoofCli.connectToPeer(
                            host = lanHost,
                            port = spoofServer.localPort,
                            localPeerId = "peer_honest_cli",
                            spaceIdHash = authSpaceHash,
                            lanAuthKey = lanAuthKey,
                        )
                    } catch (_: SecurityException) {
                        fakeServerRejected = true
                    }
                } finally {
                    spoofCli.close()
                    runCatching { spoofServer.close() }
                    spoofDone.await(3, java.util.concurrent.TimeUnit.SECONDS)
                    spoofThread.join(1000)
                }
            } finally {
                cliLegit2.close()
                cliAttackerBadKey.close()
                cliAttackerNoKey.close()
                cliLegit1.close()
                authSrv.close()
            }

            // 10) R2-NS-04: UDP 48721 时间轮转认证标签包：零静态 spaceIdHash、±5 分钟桶通过、错密钥/篡改/±6 分钟拒收
            val nowMsUdp = 1_770_000_600_000L
            val curMinute = nowMsUdp / LanSyncProtocolSpec.UDP_EPOCH_BUCKET_MS
            val authUdpWire = LanSyncProtocolSpec.encodeAuthenticatedUdpDiscoveryPacket(
                isProbe = true,
                discoveryKey = lanDiscoveryKey,
                peerId = "dev_auth_pad",
                wsPort = 48720,
                epochMinute = curMinute,
            )
            val authUdpDecoded = LanSyncProtocolSpec.decodeAuthenticatedUdpDiscoveryPacket(authUdpWire)
            val tamperedUdpWire = authUdpWire.copyOf().also { it[18] = (it[18].toInt() xor 0xFF).toByte() }
            val tamperedUdpDecoded = LanSyncProtocolSpec.decodeAuthenticatedUdpDiscoveryPacket(tamperedUdpWire)
            val udpWireStr = String(authUdpWire, StandardCharsets.ISO_8859_1)

            assertTrue(
                "R1-S-02/R2-NS-04 mutual WS auth supports ±5m skew, emits X-WithYou-Auth-Error: CLOCK_SKEW only for valid MAC over skew, blocks unauth/wrong-key/replay hijack, allows authenticated hot-replace, blocks spoofed 101 & self-connect, evicts on tombstone, and authenticates UDP discovery within ±5m buckets",
                LanSyncProtocolSpec.AUTH_REPLAY_WINDOW_MS == 300_000L &&
                    LanSyncProtocolSpec.UDP_EPOCH_SKEW_BUCKETS == 5L &&
                    selfConnectBlocked &&
                    unauthHotReplaceBlocked403 &&
                    wrongKeyHotReplaceBlocked403 &&
                    within5MinSkewAccepted101 &&
                    expiredTsBlocked403WithClockSkewHeader &&
                    wrongKeyOverSkewNoClockSkewLeak &&
                    replayNonceBlocked403 &&
                    legit1StillAliveAfterAttacks &&
                    legit2HotSwapOk &&
                    tombstoneEvictedAll &&
                    fakeServerRejected &&
                    authUdpDecoded != null &&
                    authUdpDecoded.isProbe &&
                    authUdpDecoded.peerId == "dev_auth_pad" &&
                    !udpWireStr.contains(authSpaceHash) &&
                    LanSyncProtocolSpec.verifyAuthenticatedUdpDiscoveryPacket(authUdpDecoded, lanDiscoveryKey, nowMsUdp) &&
                    LanSyncProtocolSpec.verifyAuthenticatedUdpDiscoveryPacket(authUdpDecoded, lanDiscoveryKey, nowMsUdp + 300_000L) &&
                    LanSyncProtocolSpec.verifyAuthenticatedUdpDiscoveryPacket(authUdpDecoded, lanDiscoveryKey, nowMsUdp - 300_000L) &&
                    !LanSyncProtocolSpec.verifyAuthenticatedUdpDiscoveryPacket(authUdpDecoded, lanDiscoveryKey, nowMsUdp + 360_000L) &&
                    !LanSyncProtocolSpec.verifyAuthenticatedUdpDiscoveryPacket(authUdpDecoded, wrongDiscoveryKey, nowMsUdp) &&
                    (tamperedUdpDecoded == null || !LanSyncProtocolSpec.verifyAuthenticatedUdpDiscoveryPacket(tamperedUdpDecoded, lanDiscoveryKey, nowMsUdp)),
                "selfBlock=$selfConnectBlocked, unauth403=$unauthHotReplaceBlocked403, wrongKey403=$wrongKeyHotReplaceBlocked403, skew5mOk=$within5MinSkewAccepted101, staleClockSkew=$expiredTsBlocked403WithClockSkewHeader, noWrongLeak=$wrongKeyOverSkewNoClockSkewLeak, replay403=$replayNonceBlocked403, legitAlive=$legit1StillAliveAfterAttacks, swapOk=$legit2HotSwapOk, tombEvict=$tombstoneEvictedAll, fakeSrv=$fakeServerRejected",
            )

            // 13.3b R2-NS-11: 同 spaceHash 运行态从无 lanAuthKey 升格到非空 lanAuthKey 时踢除未认证旧会话并清空 seenAuthNonces
            val upgradeSrv = LanSyncServerController(Context(sandboxDir), { _, _ -> }, { _, _ -> })
            val upgradeUnauthCli = LanSyncServerController(Context(sandboxDir), { _, _ -> }, { _, _ -> })
            val upgradeAuthCli = LanSyncServerController(Context(sandboxDir), { _, _ -> }, { _, _ -> })
            var unauthConnectedBeforeUpgrade = false
            var unauthEvictedAfterUpgrade = false
            var authConnectedAfterUpgrade = false
            try {
                val upPort = upgradeSrv.startServer(
                    localPeerId = "peer_up_srv",
                    preferredPort = 0,
                    advertiseNsd = false,
                    expectedSpaceIdHash = authSpaceHash,
                )
                upgradeUnauthCli.connectToPeer(
                    host = lanHost,
                    port = upPort,
                    localPeerId = "peer_unauth_legacy",
                    spaceIdHash = authSpaceHash,
                )
                unauthConnectedBeforeUpgrade = upgradeSrv.getStatus().connectedPeers.contains("peer_unauth_legacy")
                // 保持相同 spaceHash 升格 lanAuthKey
                upgradeSrv.startServer(
                    localPeerId = "peer_up_srv",
                    preferredPort = upPort,
                    advertiseNsd = false,
                    expectedSpaceIdHash = authSpaceHash,
                    lanAuthKey = lanAuthKey,
                )
                unauthEvictedAfterUpgrade = !upgradeSrv.getStatus().connectedPeers.contains("peer_unauth_legacy")
                val authSrvPeer = upgradeAuthCli.connectToPeer(
                    host = lanHost,
                    port = upPort,
                    localPeerId = "peer_authed_after_upgrade",
                    spaceIdHash = authSpaceHash,
                    lanAuthKey = lanAuthKey,
                )
                authConnectedAfterUpgrade = authSrvPeer == "peer_up_srv" &&
                    upgradeSrv.getStatus().connectedPeers.contains("peer_authed_after_upgrade")
            } finally {
                upgradeAuthCli.close()
                upgradeUnauthCli.close()
                upgradeSrv.close()
            }
            val lanSrcText = File(repoRoot, "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LanSyncServerController.kt")
                .readText(StandardCharsets.UTF_8)
            assertTrue(
                "R2-NS-11 upgrading same-spaceHash server from null to non-empty lanAuthKey evicts unauthenticated sessions & removes unreachable 409 dead branch",
                unauthConnectedBeforeUpgrade &&
                    unauthEvictedAfterUpgrade &&
                    authConnectedAfterUpgrade &&
                    !lanSrcText.contains("if (!registered)"),
                "before=$unauthConnectedBeforeUpgrade, evicted=$unauthEvictedAfterUpgrade, afterAuth=$authConnectedAfterUpgrade",
            )

            // 13.4 WYL1 Long 溢出与边界防护（防止 offset + dataLen 64 位有符号回绕绕过校验）
            fun buildRawWyl1Chunk(transferId: String, offset: Long, totalBytes: Long, data: ByteArray): ByteArray {
                val idBytes = transferId.toByteArray(StandardCharsets.UTF_8)
                val buf = java.nio.ByteBuffer.allocate(4 + 1 + 2 + idBytes.size + 8 + 8 + 4 + data.size)
                    .order(java.nio.ByteOrder.BIG_ENDIAN)
                buf.put("WYL1".toByteArray(StandardCharsets.US_ASCII))
                buf.put(LanSyncProtocolSpec.PACKET_TYPE_BLOB_CHUNK)
                buf.putShort(idBytes.size.toShort())
                buf.put(idBytes)
                buf.putLong(offset)
                buf.putLong(totalBytes)
                buf.putInt(data.size)
                buf.put(data)
                return buf.array()
            }
            val overflowRaw = buildRawWyl1Chunk("tx_overflow_1", Long.MAX_VALUE - 2L, Long.MAX_VALUE, ByteArray(10) { 0x42 })
            val negativeOffsetRaw = buildRawWyl1Chunk("tx_neg_1", -1L, 100L, ByteArray(4))
            val offsetExceedsTotalRaw = buildRawWyl1Chunk("tx_gt_1", 101L, 100L, ByteArray(0))
            val boundaryOkData = byteArrayOf(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)
            val boundaryOkEncoded = LanSyncProtocolSpec.encodeBlobChunk(
                transferId = "tx_max_ok",
                offset = Long.MAX_VALUE - 10L,
                totalBytes = Long.MAX_VALUE,
                data = boundaryOkData,
            )
            val boundaryOkDecoded = LanSyncProtocolSpec.decodeBlobChunk(boundaryOkEncoded)
            assertThrows("encodeBlobChunk blocks Long overflow when offset=Long.MAX_VALUE-2 and dataLen=10") {
                LanSyncProtocolSpec.encodeBlobChunk("tx_overflow_1", Long.MAX_VALUE - 2L, Long.MAX_VALUE, ByteArray(10))
            }
            assertTrue(
                "decodeBlobChunk blocks WYL1 Long overflow, negative offset & out-of-range packets while preserving valid Long.MAX_VALUE boundary",
                LanSyncProtocolSpec.decodeBlobChunk(overflowRaw) == null &&
                    LanSyncProtocolSpec.decodeBlobChunk(negativeOffsetRaw) == null &&
                    LanSyncProtocolSpec.decodeBlobChunk(offsetExceedsTotalRaw) == null &&
                    boundaryOkDecoded != null &&
                    boundaryOkDecoded.offset == Long.MAX_VALUE - 10L &&
                    boundaryOkDecoded.totalBytes == Long.MAX_VALUE &&
                    boundaryOkDecoded.data.contentEquals(boundaryOkData),
                "boundaryOkDecoded=$boundaryOkDecoded",
            )

            // 13.5 WebDavSyncController.listOpsMemberDirectories 运行时静默与 ops/ 1v1 成员名册审计 + UA WithYouSync/11.7
            val auditDavSent = AtomicLong(0L)
            val auditDavRecv = AtomicLong(0L)
            val auditDavCtrl = WebDavSyncController(
                context = Context(File(sandboxDir, "dav_audit_members").apply { mkdirs() }),
                onTraffic = { s, r -> auditDavSent.addAndGet(s); auditDavRecv.addAndGet(r) },
            )
            val unconfiguredMembersRes = auditDavCtrl.listOpsMemberDirectories()
            val opsRootAuditXml = """<?xml version="1.0" encoding="utf-8"?>
<d:multistatus xmlns:d="DAV:">
  <d:response><d:href>/dav/WithYouSync/ops/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
  <d:response><d:href>/dav/WithYouSync/ops/member_alice/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
  <d:response><d:href>/dav/WithYouSync/ops/member_bob/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
  <d:response><d:href>/dav/WithYouSync/ops/member_intruder_3/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
  <d:response><d:href>/dav/WithYouSync/ops/private_vault/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
  <d:response><d:href>/dav/WithYouSync/ops/stray_note.enc</d:href><d:propstat><d:prop><d:resourcetype/></d:prop></d:propstat></d:response>
  <d:response><d:href>/dav/WithYouSync/ops/../escape/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
</d:multistatus>"""
            val opsRootEntries = WebDavSyncSpec.parsePropfindResponse(
                xmlText = opsRootAuditXml,
                baseCollectionPath = "/dav/WithYouSync/ops/",
                expectedHost = "dav.jianguoyun.com",
            )
            val extractedMembers = opsRootEntries
                .filter { it.isCollection }
                .map { it.normalizedName.trim().trimEnd('/') }
                .filter { WebDavSyncSpec.isValidMemberId(it) }
                .distinct()
            val davSrcText = File(repoRoot, "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/WebDavSyncController.kt")
                .readText(StandardCharsets.UTF_8)
            assertTrue(
                "WebDavSyncController.listOpsMemberDirectories stays Fail-Closed when unconfigured, extracts valid ops/ member dirs for 3rd-party audit, and uses UA WithYouSync/11.7",
                !unconfiguredMembersRes.ok &&
                    unconfiguredMembersRes.statusCode == 0 &&
                    unconfiguredMembersRes.data == null &&
                    auditDavSent.get() == 0L &&
                    auditDavRecv.get() == 0L &&
                    extractedMembers == listOf("member_alice", "member_bob", "member_intruder_3") &&
                    davSrcText.contains("WithYouSync/11.7") &&
                    davSrcText.contains("fun listOpsMemberDirectories()"),
                "unconf=$unconfiguredMembersRes, extractedMembers=$extractedMembers",
            )

            // 14.1 V11.8-5185 P1-1: networkWatchLoop 捕获 Wi-Fi 断开(非空->全空)、恢复 Wi-Fi 与切个人热点，
            // 立即清空 boundHost 防幽灵地址、派发 onLocalNetworkChangedListener 并触发 UDP 刷新
            val netWatchCtx = Context(File(sandboxDir, "p1_1_lan_watch").apply { mkdirs() })
            val netWatchSrv = LanSyncServerController(netWatchCtx, { _, _ -> }, { _, _ -> })
            try {
                val simulatedIps = java.util.concurrent.atomic.AtomicReference<List<String>>(listOf("192.168.1.20"))
                val simulatedGw = java.util.concurrent.atomic.AtomicReference<String?>("192.168.1.1")
                netWatchSrv.localLanIpsProvider = { simulatedIps.get() }
                netWatchSrv.defaultGatewayProvider = { simulatedGw.get() }
                netWatchSrv.networkWatchIntervalMs = 40L

                val events = java.util.concurrent.CopyOnWriteArrayList<LanSyncServerController.LocalLanDiagnostics>()
                val disconnectLatch = java.util.concurrent.CountDownLatch(1)
                val reconnectLatch = java.util.concurrent.CountDownLatch(1)
                val hotspotLatch = java.util.concurrent.CountDownLatch(1)
                netWatchSrv.setOnLocalNetworkChangedListener { diag ->
                    events.add(diag)
                    when {
                        !diag.hasReachableLanIp && diag.host == null && diag.allLanIps.isEmpty() -> disconnectLatch.countDown()
                        diag.hasReachableLanIp && diag.host == "192.168.1.20" && disconnectLatch.count == 0L -> reconnectLatch.countDown()
                        diag.hasReachableLanIp && diag.host == "192.168.43.1" -> hotspotLatch.countDown()
                    }
                }
                val watchPort = netWatchSrv.startServer(
                    localPeerId = "peer_p1_watch",
                    preferredPort = 0,
                    advertiseNsd = false,
                    expectedSpaceIdHash = "sp_hash_p1_watch_001",
                )
                netWatchSrv.startDiscovery()
                val initDiag = netWatchSrv.getLocalLanDiagnostics()

                // 模拟关闭 Wi-Fi：所有非蜂窝 LAN IPv4 消失
                simulatedIps.set(emptyList())
                simulatedGw.set(null)
                val gotDisconnect = disconnectLatch.await(3, java.util.concurrent.TimeUnit.SECONDS)
                val offlineDiag = netWatchSrv.getLocalLanDiagnostics()
                val offlineStatus = netWatchSrv.getStatus()

                // 模拟恢复同一 Wi-Fi：重新获得可达 IPv4 + 触发 UDP 刷新
                val udpBeforeReconnect = netWatchSrv.udpRefreshTriggerCount.get()
                simulatedIps.set(listOf("192.168.1.20"))
                simulatedGw.set("192.168.1.1")
                val gotReconnect = reconnectLatch.await(3, java.util.concurrent.TimeUnit.SECONDS)
                val udpAfterReconnect = netWatchSrv.udpRefreshTriggerCount.get()

                // 模拟从 Wi-Fi 切换至个人热点
                simulatedIps.set(listOf("192.168.43.1"))
                simulatedGw.set(null)
                val gotHotspot = hotspotLatch.await(3, java.util.concurrent.TimeUnit.SECONDS)
                val hotspotDiag = netWatchSrv.getLocalLanDiagnostics()
                val udpAfterHotspot = netWatchSrv.udpRefreshTriggerCount.get()

                assertTrue(
                    "V11.8-P1-1 networkWatchLoop captures Wi-Fi off (empty IPs without ghost boundHost), Wi-Fi restore, and hotspot switch with UDP refresh",
                    watchPort in 1024..65535 &&
                        initDiag.host == "192.168.1.20" &&
                        initDiag.hasReachableLanIp &&
                        gotDisconnect &&
                        offlineDiag.host == null &&
                        offlineDiag.allLanIps.isEmpty() &&
                        !offlineDiag.hasReachableLanIp &&
                        offlineDiag.gateway == null &&
                        offlineStatus.boundHost == null &&
                        gotReconnect &&
                        udpAfterReconnect > udpBeforeReconnect &&
                        gotHotspot &&
                        hotspotDiag.host == "192.168.43.1" &&
                        hotspotDiag.allLanIps == listOf("192.168.43.1") &&
                        hotspotDiag.hasReachableLanIp &&
                        udpAfterHotspot > udpAfterReconnect,
                    "init=$initDiag, gotOff=$gotDisconnect, offDiag=$offlineDiag, offStatus=$offlineStatus, gotRec=$gotReconnect, udp=$udpBeforeReconnect->$udpAfterReconnect->$udpAfterHotspot, gotHotspot=$gotHotspot, hotspot=$hotspotDiag, events=$events",
                )
            } finally {
                netWatchSrv.close()
            }

            // 14.2 V11.8-5185 P1-3(a): WebDAV 缺失本地凭据返回 WEBDAV_CREDENTIALS_MISSING，DNS/TLS/Timeout/5xx/401/403 精准区分绝不误标
            val missingCredDav = WebDavSyncController(
                context = Context(File(sandboxDir, "p1_3_missing_cred").apply { mkdirs() }),
                onTraffic = { _, _ -> },
            )
            val missingResults = listOf(
                missingCredDav.testConnection(),
                missingCredDav.ensureRemoteDirectories("member_a"),
                missingCredDav.mkcol("ops/"),
                missingCredDav.propfind("ops/"),
                missingCredDav.listOpsMemberDirectories(),
                missingCredDav.putOpLog("member_a", "000000000000001_a", byteArrayOf(1, 2, 3)),
                missingCredDav.getOpLog("member_a", "000000000000001_a"),
                missingCredDav.deleteResource("ops/member_a/000000000000001_a.enc"),
            )
            val allMissingTagged = missingResults.all { r ->
                !r.ok &&
                    r.statusCode == 0 &&
                    r.errorMessage == "WebDAV not configured" &&
                    r.errorCode == WebDavSyncSpec.ERROR_CODE_CREDENTIALS_MISSING
            }
            val dnsCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(java.net.UnknownHostException("dav.missing.invalid"))
            val wrappedDnsCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(
                java.io.IOException("connect wrap", java.net.UnknownHostException("dav.missing.invalid")),
            )
            val tlsCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(javax.net.ssl.SSLHandshakeException("cert expired"))
            val wrappedTlsCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(
                java.io.IOException("Pinned TLS connect failed", javax.net.ssl.SSLPeerUnverifiedException("hostname mismatch")),
            )
            val certCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(java.security.cert.CertificateException("bad cert"))
            val timeoutCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(java.net.SocketTimeoutException("read timed out"))
            val netCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(java.net.ConnectException("connection refused"))
            val http401 = WebDavSyncSpec.classifyHttpStatusErrorCode(401)
            val http403 = WebDavSyncSpec.classifyHttpStatusErrorCode(403)
            val http503 = WebDavSyncSpec.classifyHttpStatusErrorCode(503)
            val http207 = WebDavSyncSpec.classifyHttpStatusErrorCode(207)
            assertTrue(
                "V11.8-P1-3(a) unconfigured WebDAV returns WEBDAV_CREDENTIALS_MISSING while DNS/TLS/timeout/network/HTTP errors are distinctly classified",
                allMissingTagged &&
                    dnsCode == WebDavSyncSpec.ERROR_CODE_DNS &&
                    wrappedDnsCode == WebDavSyncSpec.ERROR_CODE_DNS &&
                    tlsCode == WebDavSyncSpec.ERROR_CODE_TLS &&
                    wrappedTlsCode == WebDavSyncSpec.ERROR_CODE_TLS &&
                    certCode == WebDavSyncSpec.ERROR_CODE_TLS &&
                    timeoutCode == WebDavSyncSpec.ERROR_CODE_TIMEOUT &&
                    netCode == WebDavSyncSpec.ERROR_CODE_NETWORK_UNREACHABLE &&
                    http401 == "http_401" &&
                    http403 == "http_403" &&
                    http503 == "http_503" &&
                    http207 == null &&
                    listOf(dnsCode, tlsCode, timeoutCode, netCode, http401, http403, http503).none {
                        it == WebDavSyncSpec.ERROR_CODE_CREDENTIALS_MISSING
                    },
                "allMissing=$allMissingTagged, dns=$dnsCode/$wrappedDnsCode, tls=$tlsCode/$wrappedTlsCode/$certCode, timeout=$timeoutCode, net=$netCode, http=$http401/$http403/$http503/$http207",
            )

            // 14.3 V11.8-5185 P1-3(b): WebDavSyncController.probeConnection 仅在内存验证临时凭据，绝不覆盖/污染既有持久化凭据
            val probeCtx = Context(File(sandboxDir, "p1_3_probe_only").apply { mkdirs() })
            val probeDav = WebDavSyncController(context = probeCtx, onTraffic = { _, _ -> })
            probeDav.saveConfig(
                endpointUrl = "https://old.example.com/dav/",
                rootFolder = "OldRoot",
                username = "old_alice",
                password = "OldPassword#111",
                presetId = "custom",
            )
            val prefsBefore = HashMap(probeCtx.inspectPreferences("withyou_webdav_secure_prefs"))
            val observedSnapshots = ArrayList<WebDavSyncController.RequestExecutionSnapshot>()
            var nextProbeAction: ((WebDavSyncController.RequestExecutionSnapshot) -> WebDavSyncController.WebDavOperationResult<ByteArray>)? = null
            probeDav.requestExecutorForTest = { snap ->
                observedSnapshots.add(snap)
                nextProbeAction?.invoke(snap) ?: WebDavSyncController.WebDavOperationResult(
                    ok = true,
                    statusCode = 207,
                    data = ByteArray(0),
                    sentBytes = 128L,
                    receivedBytes = 64L,
                )
            }
            // 1) 临时凭据探针成功 (207)
            val probeOkRes = probeDav.probeConnection(
                endpointUrl = "https://new.example.com/dav/",
                username = "new_bob",
                password = "NewPassword#222",
                rootFolder = "NewRoot",
            )
            // 2) 临时凭据探针 401
            nextProbeAction = {
                WebDavSyncController.WebDavOperationResult(ok = false, statusCode = 401, errorMessage = "HTTP 401")
            }
            val probe401Res = probeDav.probeConnection(
                endpointUrl = "https://new.example.com/dav/",
                username = "new_bob",
                password = "WrongPassword#333",
                rootFolder = "NewRoot",
            )
            // 3) 临时凭据探针 DNS / TLS / Timeout
            nextProbeAction = { throw java.net.UnknownHostException("dns.fail.invalid") }
            val probeDnsRes = probeDav.probeConnection("https://new.example.com/dav/", "new_bob", "NewPassword#222")
            nextProbeAction = { throw javax.net.ssl.SSLHandshakeException("tls untrusted") }
            val probeTlsRes = probeDav.probeConnection("https://new.example.com/dav/", "new_bob", "NewPassword#222")
            nextProbeAction = { throw java.net.SocketTimeoutException("probe timeout") }
            val probeTimeoutRes = probeDav.probeConnection("https://new.example.com/dav/", "new_bob", "NewPassword#222")
            // 4) 明文 HTTP 仍严格拦截，0 网络调用
            val countBeforeHttpReject = observedSnapshots.size
            val probeHttpReject = probeDav.probeConnection("http://insecure.example.com/dav/", "new_bob", "NewPassword#222")
            val countAfterHttpReject = observedSnapshots.size

            // 校验持久化旧凭据 100% 零改动
            val prefsAfter = HashMap(probeCtx.inspectPreferences("withyou_webdav_secure_prefs"))
            val loadedAfterProbe = probeDav.loadConfig()
            // 随后调用无参 testConnection() 必须依然使用旧持久化凭据
            nextProbeAction = null
            val persistedTestRes = probeDav.testConnection()
            val lastSnap = observedSnapshots.lastOrNull()
            assertTrue(
                "V11.8-P1-3(b) probeConnection verifies temporary credentials in memory without touching persisted SharedPreferences credentials",
                probeOkRes.ok &&
                    probeOkRes.statusCode == 207 &&
                    probeOkRes.errorCode == null &&
                    observedSnapshots.firstOrNull()?.username == "new_bob" &&
                    observedSnapshots.firstOrNull()?.password == "NewPassword#222" &&
                    observedSnapshots.firstOrNull()?.targetUrl == "https://new.example.com/dav/" &&
                    !probe401Res.ok &&
                    probe401Res.statusCode == 401 &&
                    probe401Res.errorCode == "http_401" &&
                    probeDnsRes.errorCode == WebDavSyncSpec.ERROR_CODE_DNS &&
                    probeTlsRes.errorCode == WebDavSyncSpec.ERROR_CODE_TLS &&
                    probeTimeoutRes.errorCode == WebDavSyncSpec.ERROR_CODE_TIMEOUT &&
                    !probeHttpReject.ok &&
                    probeHttpReject.errorCode == WebDavSyncSpec.ERROR_CODE_INVALID_ENDPOINT &&
                    countBeforeHttpReject == countAfterHttpReject &&
                    prefsBefore == prefsAfter &&
                    loadedAfterProbe?.username == "old_alice" &&
                    loadedAfterProbe.endpointUrl == "https://old.example.com/dav/" &&
                    loadedAfterProbe.rootFolder == "OldRoot" &&
                    persistedTestRes.ok &&
                    lastSnap?.username == "old_alice" &&
                    lastSnap.password == "OldPassword#111" &&
                    lastSnap.targetUrl == "https://old.example.com/dav/",
                "probeOk=$probeOkRes, 401=$probe401Res, dns=$probeDnsRes, tls=$probeTlsRes, timeout=$probeTimeoutRes, httpReject=$probeHttpReject, prefsSame=${prefsBefore == prefsAfter}, loaded=$loadedAfterProbe, lastSnap=$lastSnap",
            )
        }

        // 14.4 V11.8-5187 P1-2 & P2: WebDavSyncController.saveConfigGuarded 代际/修订号保护、并发防覆写与全链路结构化 errorCode
        run {
            val guardCtx = Context(File(sandboxDir, "p1_2_commit_guard").apply { mkdirs() })
            val guardDav = WebDavSyncController(context = guardCtx, onTraffic = { _, _ -> })
            // 旧 saveConfig 兼容
            guardDav.saveConfig(
                endpointUrl = "https://init.example.com/dav/",
                rootFolder = "InitRoot",
                username = "init_user",
                password = "InitPassword#1",
            )
            val (genAfterInit, revAfterInit) = guardDav.getCommitState()
            // gen=5 + expectedRevision 校验
            val badRev = guardDav.saveConfigGuarded(
                endpointUrl = "https://badrev.example.com/dav/",
                username = "bad_rev_user",
                password = "BadRevPassword#2",
                commitGeneration = 5L,
                expectedRevision = revAfterInit + 99L,
            )
            val goodGen5 = guardDav.saveConfigGuarded(
                endpointUrl = "https://gen5.example.com/dav/",
                username = "gen5_user",
                password = "Gen5Password#5",
                commitGeneration = 5L,
                expectedRevision = revAfterInit,
            )
            val staleGen4 = guardDav.saveConfigGuarded(
                endpointUrl = "https://gen4.example.com/dav/",
                username = "stale_gen4",
                password = "StalePassword#4",
                commitGeneration = 4L,
            )
            val (advGen, _) = guardDav.advanceCommitGeneration(8L)
            val staleGen8 = guardDav.saveConfigGuarded(
                endpointUrl = "https://gen8.example.com/dav/",
                username = "stale_gen8",
                password = "StalePassword#8",
                commitGeneration = 8L,
            )
            val loadedAfterGuards = guardDav.loadConfig()

            // P2 补齐核查：路径非法与 InterruptedIOException 超时均带结构化 errorCode，绝不误标 WEBDAV_CREDENTIALS_MISSING
            val badListOps = guardDav.listOpLogs("../vault")
            val badPutOp = guardDav.putOpLog("member_a", "../bad", byteArrayOf(1))
            val badGetOp = guardDav.getOpLog("../bad", "cursor_1")
            val badPutBlob = guardDav.putBlob("not-a-sha256", byteArrayOf(1))
            val badGetBlob = guardDav.getBlob("vault_secret")
            val ioTimeoutCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(
                java.io.InterruptedIOException("read timeout"),
            )

            // 清空带 minCommitGeneration=10 后，gen=10 绝不能复活凭据
            guardDav.clearConfig(minCommitGeneration = 10L)
            val reviveGen10 = guardDav.saveConfigGuarded(
                endpointUrl = "https://revive10.example.com/dav/",
                username = "revive_gen10",
                password = "RevivePassword#10",
                commitGeneration = 10L,
            )
            val afterClearLoaded = guardDav.loadConfig()

            assertTrue(
                "V11.8-P1-2 & P2 saveConfigGuarded enforces monotonic commitGeneration/expectedRevision, prevents clear revival, and classifies path/timeout errorCodes",
                genAfterInit == 0L &&
                    revAfterInit == 1L &&
                    !badRev.ok &&
                    badRev.staleCommit &&
                    badRev.errorCode == WebDavSyncSpec.ERROR_CODE_STALE_COMMIT &&
                    goodGen5.ok &&
                    !goodGen5.staleCommit &&
                    goodGen5.committedGeneration == 5L &&
                    goodGen5.configRevision == 2L &&
                    !staleGen4.ok &&
                    staleGen4.staleCommit &&
                    staleGen4.committedGeneration == 5L &&
                    advGen == 8L &&
                    !staleGen8.ok &&
                    staleGen8.staleCommit &&
                    loadedAfterGuards?.username == "gen5_user" &&
                    !badListOps.ok &&
                    !badListOps.errorCode.isNullOrBlank() &&
                    badListOps.errorCode != WebDavSyncSpec.ERROR_CODE_CREDENTIALS_MISSING &&
                    !badPutOp.ok &&
                    !badPutOp.errorCode.isNullOrBlank() &&
                    !badGetOp.ok &&
                    !badGetOp.errorCode.isNullOrBlank() &&
                    !badPutBlob.ok &&
                    !badPutBlob.errorCode.isNullOrBlank() &&
                    !badGetBlob.ok &&
                    !badGetBlob.errorCode.isNullOrBlank() &&
                    ioTimeoutCode == WebDavSyncSpec.ERROR_CODE_TIMEOUT &&
                    !reviveGen10.ok &&
                    reviveGen10.staleCommit &&
                    afterClearLoaded == null,
                "badRev=$badRev, goodGen5=$goodGen5, staleGen4=$staleGen4, staleGen8=$staleGen8, loaded=$loadedAfterGuards, pathCodes=[${badListOps.errorCode},${badPutOp.errorCode},${badGetOp.errorCode},${badPutBlob.errorCode},${badGetBlob.errorCode}], ioTimeout=$ioTimeoutCode, revive10=$reviveGen10",
            )
        }

        // 14.5 V11.8-5187 P1-3: LanSyncServerController 固定“变化 -> 热更新 -> 轮询”顺序覆盖断网、恢复与直切热点
        run {
            val lanCtx = Context(File(sandboxDir, "p1_3_lan_hot_start").apply { mkdirs() })
            val lan = LanSyncServerController(
                context = lanCtx,
                onTraffic = { _, _ -> },
                onInboundFrame = { _, _ -> },
            )
            try {
                val ips = java.util.concurrent.atomic.AtomicReference<List<String>>(listOf("192.168.50.10"))
                val gw = java.util.concurrent.atomic.AtomicReference<String?>("192.168.50.1")
                lan.localLanIpsProvider = { ips.get() }
                lan.defaultGatewayProvider = { gw.get() }
                lan.networkWatchIntervalMs = 60000L

                val diags = java.util.Collections.synchronizedList(ArrayList<LanSyncServerController.LocalLanDiagnostics>())
                lan.setOnLocalNetworkChangedListener { diags.add(it) }

                lan.startServer(localPeerId = "peer_hot_order", preferredPort = 0, advertiseNsd = false)
                val initialCount = diags.size

                // 断网 -> 热更新 -> 轮询
                ips.set(emptyList())
                gw.set(null)
                lan.startServer(localPeerId = "peer_hot_order", preferredPort = 0, advertiseNsd = false)
                val poll1 = lan.pollLocalNetworkChangeNow()
                val afterOfflineCount = diags.size
                val offlineDiag = diags.lastOrNull()

                // 恢复 -> 热更新 -> 轮询
                ips.set(listOf("192.168.50.22"))
                gw.set("192.168.50.1")
                lan.startServer(localPeerId = "peer_hot_order", preferredPort = 0, advertiseNsd = false)
                val poll2 = lan.pollLocalNetworkChangeNow()
                val afterRestoreCount = diags.size
                val restoreDiag = diags.lastOrNull()

                // 直切热点 -> 热更新 -> 轮询
                ips.set(listOf("192.168.43.1"))
                gw.set(null)
                lan.startServer(localPeerId = "peer_hot_order", preferredPort = 0, advertiseNsd = false)
                val poll3 = lan.pollLocalNetworkChangeNow()
                val afterHotspotCount = diags.size
                val hotspotDiag = diags.lastOrNull()

                assertTrue(
                    "V11.8-P1-3 LanSyncServerController hot startServer preserves and dispatches network changes across offline, restore, and direct hotspot transitions",
                    initialCount == 0 &&
                        (poll1 || afterOfflineCount == 1) &&
                        afterOfflineCount == 1 &&
                        offlineDiag != null &&
                        !offlineDiag.hasReachableLanIp &&
                        offlineDiag.host == null &&
                        (poll2 || afterRestoreCount == 2) &&
                        afterRestoreCount == 2 &&
                        restoreDiag != null &&
                        restoreDiag.hasReachableLanIp &&
                        restoreDiag.host == "192.168.50.22" &&
                        (poll3 || afterHotspotCount == 3) &&
                        afterHotspotCount == 3 &&
                        hotspotDiag != null &&
                        hotspotDiag.hasReachableLanIp &&
                        hotspotDiag.host == "192.168.43.1",
                    "counts=[$initialCount,$afterOfflineCount,$afterRestoreCount,$afterHotspotCount], polls=[$poll1,$poll2,$poll3], diags=$diags",
                )
            } finally {
                lan.close()
            }
        }

        println("ALL $passed V11.7 NATIVE TRANSPORT TESTS PASSED")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    $sandboxDir = Join-Path $temp 'sandbox'
    New-Item -ItemType Directory $sandboxDir | Out-Null

    $sources = @(
        $lanSource
    ) + $lanExtSources + @(
        $webDavSource,
        $testKt
    ) + $stubFiles

    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler `
        -Werror -jvm-target 17 -no-stdlib -no-reflect -classpath $stdlib -d $classesDir @sources
    if ($LASTEXITCODE -ne 0) {
        throw "Kotlin compilation failed with exit code $LASTEXITCODE"
    }

    & java -cp ($classesDir + ';' + $stdlib) V11TransportNativeTest $root $sandboxDir
    if ($LASTEXITCODE -ne 0) {
        throw "V11TransportNativeTest failed with exit code $LASTEXITCODE"
    }
} finally {
    if (Test-Path $temp) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
