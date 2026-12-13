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

foreach ($src in (@($lanSource) + $lanExtSources)) {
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


        // =====================================================================
        // 5. LAN 配对二维码 JSON 编解码与 10 分钟过期校验
        // =====================================================================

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
            for (host in blockedPublicAndSpecialIps) {
                assertTrue("Reject non-LAN host in scanned QR [$host]",
                    LanSyncProtocolSpec.decodeAndValidatePairingQr(encodedJson.replace(payload.host, host), nowMs = baseTime) == null)
            }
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

            // 静态源码 API 24 & 合规门禁检查（剥离注释后仅校验真实代码行）
            fun stripComments(src: String): String = src.lines()
                .map { it.trim() }
                .filter { it.isNotEmpty() && !it.startsWith("//") && !it.startsWith("*") && !it.startsWith("/*") }
                .joinToString("\n")
            val lanCode = stripComments(
                File(repoRoot, "android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LanSyncServerController.kt")
                    .readText(StandardCharsets.UTF_8),
            )
            assertTrue(
                "Native transport sources strictly avoid API 26 java.util.Base64 and stay zero external Gradle deps",
                !lanCode.contains("java.util.Base64") &&
                    !lanCode.contains("HttpURLConnection") &&
                !lanCode.contains("HttpsURLConnection"),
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
