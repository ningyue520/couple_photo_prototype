$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$kotlinDir = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype'

$lanSource = Join-Path $kotlinDir 'LanSyncServerController.kt'
$webDavSource = Join-Path $kotlinDir 'WebDavSyncController.kt'

foreach ($src in @($lanSource, $webDavSource)) {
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

            val reqText = LanSyncProtocolSpec.buildClientHandshakeRequest(
                hostHeader = "192.168.1.25:42100",
                path = "/sync/v1",
                clientKey = officialKey,
                peerId = "phone_alice_01",
                spaceIdHash = "sp_a1b2c3",
            )
            val parsedReq = LanSyncProtocolSpec.parseClientHandshakeRequest(reqText)
            assertTrue(
                "Client RFC 6455 handshake builds and parses back with exact key, peerId & spaceIdHash",
                parsedReq != null &&
                    parsedReq.method == "GET" &&
                    parsedReq.path == "/sync/v1" &&
                    parsedReq.clientKey == officialKey &&
                    parsedReq.peerId == "phone_alice_01" &&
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
            val badVaultPeerReq = reqText.replace("phone_alice_01", "private_vault_peer")
            assertTrue(
                "parseClientHandshakeRequest rejects POST, wrong version/upgrade, path traversal & vault peerId",
                LanSyncProtocolSpec.parseClientHandshakeRequest(badMethodReq) == null &&
                    LanSyncProtocolSpec.parseClientHandshakeRequest(badVersionReq) == null &&
                    LanSyncProtocolSpec.parseClientHandshakeRequest(badUpgradeReq) == null &&
                    LanSyncProtocolSpec.parseClientHandshakeRequest(badPathReq) == null &&
                    LanSyncProtocolSpec.parseClientHandshakeRequest(badVaultPeerReq) == null,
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

            // 若宿主机存在私网 LAN IP，进一步验证真实 Socket 410 Gone 握手回告闭环（含防伪造证明校验）
            val localLanIp = tombstoneLan.findLocalLanIpAddress()
            if (localLanIp != null && LanSyncProtocolSpec.isAllowedLanAddress(localLanIp)) {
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
                        host = localLanIp,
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
                        host = localLanIp,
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
            } else {
                tombstoneLan.close()
                val ex = LanSyncProtocolSpec.SpaceUnboundException("192.168.1.20", 45678, unboundHash)
                assertTrue(
                    "SpaceUnboundException carries host, port, spaceIdHash and HTTP 410 statusCode",
                    ex.host == "192.168.1.20" && ex.port == 45678 && ex.spaceIdHash == unboundHash && ex.statusCode == 410,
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

            // 真实 LAN 双向复用入站连接回发帧 + 双端互连防死锁实测
            if (staticLanIp != null && LanSyncProtocolSpec.isAllowedLanAddress(staticLanIp)) {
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
                        host = staticLanIp,
                        port = srvPort,
                        localPeerId = "peer_client_b",
                        spaceIdHash = spaceHash,
                    )
                    val peerEventArrived = serverPeerConnectedLatch.await(5, java.util.concurrent.TimeUnit.SECONDS)

                    // Client -> Server 正常发送
                    val c2sSent = clientLan.sendFrame(connectedSrvPeerId, "hello-from-client".toByteArray(StandardCharsets.UTF_8))
                    val c2sArrived = serverInboundLatch.await(5, java.util.concurrent.TimeUnit.SECONDS)

                    // Server 从未主动出连，直接通过入站连接向精确 peerId 与别名 peerId 回发两帧
                    val s2cDirect = serverLan.sendFrame("peer_client_b", "reply-direct".toByteArray(StandardCharsets.UTF_8))
                    val s2cFallback = serverLan.sendFrame("unmatched_alias_id", "reply-fallback-inbound".toByteArray(StandardCharsets.UTF_8))
                    val repliesArrived = clientReplyLatch.await(5, java.util.concurrent.TimeUnit.SECONDS)

                    // 双端互连防死锁：Client 也开启 ServerSocket，Server 反向出连 Client 后互发且 broadcast 不重复
                    val cliPort = clientLan.startServer(
                        localPeerId = "peer_client_b",
                        preferredPort = 0,
                        advertiseNsd = false,
                        expectedSpaceIdHash = spaceHash,
                    )
                    val reversePeerId = serverLan.connectToPeer(
                        host = staticLanIp,
                        port = cliPort,
                        localPeerId = "peer_server_a",
                        spaceIdHash = spaceHash,
                    )
                    val broadcastDelivered = serverLan.broadcastFrame("dual-connected-ping".toByteArray(StandardCharsets.UTF_8))
                    val connPeersAfterDual = serverLan.getStatus().connectedPeers

                    assertTrue(
                        "LAN server dispatches inbound peer_connected & frames, reuses inbound socket for sendFrame replies, and avoids dual-connect deadlock",
                        connectedSrvPeerId == "peer_server_a" &&
                            peerEventArrived &&
                            serverConnectedMeta.get()?.first == "peer_client_b" &&
                            serverConnectedMeta.get()?.third == true &&
                            c2sSent &&
                            c2sArrived &&
                            serverInboundFrames.any { it.first == "peer_client_b" && it.second == "hello-from-client" } &&
                            s2cDirect &&
                            s2cFallback &&
                            repliesArrived &&
                            clientInboundFrames.any { it.second == "reply-direct" } &&
                            clientInboundFrames.any { it.second == "reply-fallback-inbound" } &&
                            reversePeerId == "peer_client_b" &&
                            broadcastDelivered == 1 &&
                            connPeersAfterDual == listOf("peer_client_b"),
                        "meta=${serverConnectedMeta.get()}, srvIn=$serverInboundFrames, cliIn=$clientInboundFrames, broadcast=$broadcastDelivered, peers=$connPeersAfterDual",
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

        println("ALL $passed V11.7 NATIVE TRANSPORT TESTS PASSED")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    $sandboxDir = Join-Path $temp 'sandbox'
    New-Item -ItemType Directory $sandboxDir | Out-Null

    $sources = @(
        $lanSource,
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
