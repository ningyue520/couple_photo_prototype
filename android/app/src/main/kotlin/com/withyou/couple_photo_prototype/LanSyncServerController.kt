package com.withyou.couple_photo_prototype

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.util.Log
import java.io.BufferedInputStream
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.EOFException
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.lang.reflect.Proxy
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Arrays
import java.util.Locale
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec
import kotlin.math.abs

/**
 * V11.0 局域网毫秒级实时传输纯协议规范（零 Android 依赖，兼容 minSdk 24 与纯 JVM 单测）。
 *
 * 职责边界：
 * - RFC 6455 WebSocket 握手密钥计算（`Sec-WebSocket-Accept` SHA-1 + Base64）、握手报文构造与校验；
 * - RFC 6455 二进制/控制帧编解码（7-bit / 126 / 127 扩展长度、4 字节 client mask 掩码编解码、单帧上限防 OOM）；
 * - 断点续传分片流二进制子协议封装（`WYL1` 魔数头，支持 chunk / ack / resume）；
 * - RFC 1918 与 RFC 3927/4193 局域网私网 IP 白名单校验 `isAllowedLanAddress`（严防 SSRF 扫公网/环回/云元数据）；
 * - 配对二维码 JSON 编解码与 10 分钟过期校验；
 * - 暗室（Vault）标识符硬隔离，禁止任何含 `vault` 字样的传输 ID / 空间 ID 进入同步协议。
 */
object LanSyncProtocolSpec {
    const val SERVICE_TYPE = "_withyousync._tcp."
    const val SERVICE_NAME_PREFIX = "WithYouSync-"
    const val WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    /** V11.7 局域网默认优先监听端口与受控 UDP 互发现端口。 */
    const val DEFAULT_LAN_PORT = 48720
    const val UDP_DISCOVERY_PORT = 48721
    const val UDP_BEACON_TYPE_PROBE: Byte = 0x50 // 'P'
    const val UDP_BEACON_TYPE_PONG: Byte = 0x41 // 'A'
    const val UDP_BEACON_TYPE_AUTH_PROBE: Byte = 0x70 // 'p' (V11.7 时间轮转认证 Probe，零静态 spaceIdHash)
    const val UDP_BEACON_TYPE_AUTH_PONG: Byte = 0x61 // 'a' (V11.7 时间轮转认证 Pong，零静态 spaceIdHash)
    const val UDP_AUTH_TAG_BYTES = 16
    const val UDP_EPOCH_BUCKET_MS = 60_000L
    const val UDP_EPOCH_SKEW_BUCKETS = 5L
    const val MAX_UDP_DISCOVERY_PACKET_BYTES = 256

    const val HTTP_STATUS_SWITCHING_PROTOCOLS = 101
    const val HTTP_STATUS_FORBIDDEN = 403
    const val HTTP_STATUS_CONFLICT = 409
    const val HTTP_STATUS_GONE = 410
    const val HEADER_WITHYOU_STATUS = "X-WithYou-Status"
    const val HEADER_UNBIND_PROOF = "X-WithYou-Unbind-Proof"
    const val HEADER_PAIRING_TOKEN = "X-WithYou-Pairing-Token"
    const val HEADER_AUTH_TS = "X-WithYou-Auth-Ts"
    const val HEADER_AUTH_NONCE = "X-WithYou-Auth-Nonce"
    const val HEADER_AUTH_MAC = "X-WithYou-Auth-Mac"
    const val HEADER_SERVER_MAC = "X-WithYou-Server-Mac"
    const val HEADER_SERVER_TS = "X-WithYou-Server-Ts"
    const val HEADER_AUTH_ERROR = "X-WithYou-Auth-Error"
    const val AUTH_ERROR_CLOCK_SKEW = "CLOCK_SKEW"
    const val AUTH_REPLAY_WINDOW_MS = 300_000L
    /** 离线双设备经双向 HMAC 验签后的受控 1-RTT 时钟偏移自愈上限（±30 分钟）；超过此阈值须提示用户校时。 */
    const val MAX_AUTHENTICATED_CLOCK_OFFSET_MS = 30L * 60L * 1000L
    const val MAX_SEEN_AUTH_NONCES = 2048
    const val STATUS_SPACE_UNBOUND = "SPACE_UNBOUND"
    const val MAX_UNBOUND_TOMBSTONES = 256

    /** 单帧最大允许载荷（16 MiB），严格防御畸形长度字段引发 OOM。 */
    const val MAX_WS_FRAME_BYTES = 16 * 1024 * 1024
    const val MAX_HANDSHAKE_HEADER_BYTES = 8 * 1024
    const val DEFAULT_CHUNK_SIZE_BYTES = 64 * 1024
    const val MAX_CHUNK_SIZE_BYTES = 512 * 1024
    const val MIN_CHUNK_SIZE_BYTES = 1024

    const val PAIRING_QR_VERSION = 1
    const val PAIRING_QR_TTL_MS = 10L * 60L * 1000L
    const val PAIRING_CLOCK_SKEW_TOLERANCE_MS = 60L * 1000L

    const val OPCODE_CONTINUATION = 0x0
    const val OPCODE_TEXT = 0x1
    const val OPCODE_BINARY = 0x2
    const val OPCODE_CLOSE = 0x8
    const val OPCODE_PING = 0x9
    const val OPCODE_PONG = 0xA

    const val PACKET_TYPE_APP_DATA: Byte = 0x01
    const val PACKET_TYPE_BLOB_CHUNK: Byte = 0x02
    const val PACKET_TYPE_BLOB_ACK: Byte = 0x03
    const val PACKET_TYPE_BLOB_RESUME_REQ: Byte = 0x04

    private val PACKET_MAGIC = byteArrayOf(
        'W'.code.toByte(),
        'Y'.code.toByte(),
        'L'.code.toByte(),
        '1'.code.toByte(),
    )

    private const val BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    private val BASE64_DECODE_TABLE = IntArray(128) { -1 }.apply {
        for (i in BASE64_ALPHABET.indices) {
            this[BASE64_ALPHABET[i].code] = i
        }
    }

    private val SAFE_ID_REGEX = Regex("""^[A-Za-z0-9._-]{1,64}$""")
    private val LEGACY_DEVICE_ID_REGEX = Regex("""^dev_[A-Za-z0-9_-]{10}[AEIMQUYcgkosw048]=$""")
    private val SAFE_TRANSFER_ID_REGEX = Regex("""^[A-Za-z0-9._-]{1,96}$""")
    private val SAFE_PATH_REGEX = Regex("""^/[A-Za-z0-9/_\-.]{0,128}$""")
    private val IPV4_SEGMENT_REGEX = Regex("""^(0|[1-9][0-9]{0,2})$""")
    private val IPV6_ZONE_REGEX = Regex("""^[A-Za-z0-9_.\-]{1,32}$""")
    private val HEX_64_REGEX = Regex("""^[0-9a-f]{64}$""")
    private val HEX_CHARS = "0123456789abcdef".toCharArray()
    private val UNBIND_HKDF_SALT = "withyou:v11:unbind-salt".toByteArray(StandardCharsets.UTF_8)
    private val UNBIND_HKDF_INFO = "withyou:v11:unbind-tombstone".toByteArray(StandardCharsets.UTF_8)
    private val LAN_AUTH_HKDF_SALT = "withyou:v11.7:lan-ws-auth-salt".toByteArray(StandardCharsets.UTF_8)
    private val LAN_DISC_HKDF_SALT = "withyou:v11.7:lan-udp-disc-salt".toByteArray(StandardCharsets.UTF_8)
    private const val HMAC_SHA256_ALG = "HmacSHA256"

    private val FORBIDDEN_VAULT_KEYWORDS = listOf(
        "vault",
        ".wyv",
        ".wyvm",
        "decoy",
        "vault_staging",
    )

    private val SINGLE_VALUE_REQUEST_HEADERS = setOf(
        "host",
        "upgrade",
        "connection",
        "sec-websocket-key",
        "sec-websocket-version",
        "x-withyou-peer",
        "x-withyou-space",
        "x-withyou-pairing-token",
        "x-withyou-auth-ts",
        "x-withyou-auth-nonce",
        "x-withyou-auth-mac",
    )

    private val SINGLE_VALUE_RESPONSE_HEADERS = setOf(
        "upgrade",
        "connection",
        "sec-websocket-accept",
        "x-withyou-peer",
        "x-withyou-status",
        "x-withyou-unbind-proof",
        "x-withyou-server-mac",
        "x-withyou-server-ts",
        "x-withyou-auth-error",
    )

    data class WebSocketHandshakeRequest(
        val method: String,
        val path: String,
        val headers: Map<String, String>,
        val clientKey: String,
        val peerId: String,
        val spaceIdHash: String = "",
        val pairingToken: String = "",
        val authTsMs: Long = 0L,
        val authNonce: String = "",
        val authMac: String = "",
    )

    enum class HandshakeAuthDecision {
        AUTHORIZED,
        SPACE_UNBOUND_410,
        FORBIDDEN_403,
    }

    enum class ClientHandshakeMacCheckResult {
        VALID,
        CLOCK_SKEW,
        INVALID,
    }

    data class HandshakeResponseStatus(
        val accepted: Boolean,
        val statusCode: Int,
        val spaceUnbound: Boolean,
        val withYouStatus: String,
        val unbindProof: String? = null,
        val serverMac: String? = null,
        val serverPeerId: String = "",
        val authError: String? = null,
        val serverTsMs: Long? = null,
    )

    /** 客户端握手遇到对端返回 `HTTP/1.1 410 Gone` + `X-WithYou-Status: SPACE_UNBOUND` 时抛出的结构化异常。 */
    class SpaceUnboundException(
        val host: String,
        val port: Int,
        val spaceIdHash: String,
        val statusCode: Int = HTTP_STATUS_GONE,
    ) : IOException("Remote LAN peer reported $STATUS_SPACE_UNBOUND ($statusCode)")

    data class WebSocketFrame(
        val fin: Boolean,
        val opcode: Int,
        val masked: Boolean,
        val payload: ByteArray,
    ) {
        override fun equals(other: Any?): Boolean {
            if (this === other) return true
            if (other !is WebSocketFrame) return false
            return fin == other.fin &&
                opcode == other.opcode &&
                masked == other.masked &&
                payload.contentEquals(other.payload)
        }

        override fun hashCode(): Int {
            var result = fin.hashCode()
            result = 31 * result + opcode
            result = 31 * result + masked.hashCode()
            result = 31 * result + payload.contentHashCode()
            return result
        }
    }

    data class BlobChunkPacket(
        val transferId: String,
        val offset: Long,
        val totalBytes: Long,
        val data: ByteArray,
    ) {
        override fun equals(other: Any?): Boolean {
            if (this === other) return true
            if (other !is BlobChunkPacket) return false
            return transferId == other.transferId &&
                offset == other.offset &&
                totalBytes == other.totalBytes &&
                data.contentEquals(other.data)
        }

        override fun hashCode(): Int {
            var result = transferId.hashCode()
            result = 31 * result + offset.hashCode()
            result = 31 * result + totalBytes.hashCode()
            result = 31 * result + data.contentHashCode()
            return result
        }
    }

    data class BlobAckPacket(
        val transferId: String,
        val ackedOffset: Long,
    )

    data class PairingQrPayload(
        val version: Int = PAIRING_QR_VERSION,
        val spaceId: String,
        val host: String,
        val port: Int,
        val ephemeralPubKeyBase64: String,
        val pairingToken: String,
        val deviceName: String,
        val issuedAtMs: Long,
        val expiresAtMs: Long,
        val candidateHosts: List<String> = emptyList(),
    )

    // =========================================================================
    // 1. API 24+ 与纯 JVM 通用 RFC 4648 Base64 编解码（严禁使用 API 26 java.util.Base64）
    // =========================================================================

    fun encodeBase64(bytes: ByteArray): String {
        if (bytes.isEmpty()) return ""
        val sb = StringBuilder(((bytes.size + 2) / 3) * 4)
        var i = 0
        while (i < bytes.size) {
            val b0 = bytes[i].toInt() and 0xFF
            val hasB1 = i + 1 < bytes.size
            val hasB2 = i + 2 < bytes.size
            val b1 = if (hasB1) bytes[i + 1].toInt() and 0xFF else 0
            val b2 = if (hasB2) bytes[i + 2].toInt() and 0xFF else 0
            val triple = (b0 shl 16) or (b1 shl 8) or b2
            sb.append(BASE64_ALPHABET[(triple ushr 18) and 0x3F])
            sb.append(BASE64_ALPHABET[(triple ushr 12) and 0x3F])
            sb.append(if (hasB1) BASE64_ALPHABET[(triple ushr 6) and 0x3F] else '=')
            sb.append(if (hasB2) BASE64_ALPHABET[triple and 0x3F] else '=')
            i += 3
        }
        return sb.toString()
    }

    fun decodeBase64OrNull(raw: String): ByteArray? {
        val cleaned = raw.filterNot { it == '\r' || it == '\n' || it == ' ' || it == '\t' }
        if (cleaned.isEmpty()) return ByteArray(0)
        if (cleaned.length % 4 != 0) return null
        val padCount = when {
            cleaned.endsWith("==") -> 2
            cleaned.endsWith("=") -> 1
            else -> 0
        }
        val outLen = (cleaned.length / 4) * 3 - padCount
        val out = ByteArray(outLen)
        var outIdx = 0
        var i = 0
        while (i < cleaned.length) {
            val c0 = decodeBase64Char(cleaned[i])
            val c1 = decodeBase64Char(cleaned[i + 1])
            if (c0 < 0 || c1 < 0) return null
            val ch2 = cleaned[i + 2]
            val ch3 = cleaned[i + 3]
            val isLastQuad = i + 4 == cleaned.length
            val c2 = if (ch2 == '=' && isLastQuad && ch3 == '=') 0 else decodeBase64Char(ch2)
            val c3 = if (ch3 == '=' && isLastQuad) 0 else decodeBase64Char(ch3)
            if (c2 < 0 || c3 < 0) return null
            val triple = (c0 shl 18) or (c1 shl 12) or (c2 shl 6) or c3
            if (outIdx < outLen) out[outIdx++] = ((triple ushr 16) and 0xFF).toByte()
            if (outIdx < outLen) out[outIdx++] = ((triple ushr 8) and 0xFF).toByte()
            if (outIdx < outLen) out[outIdx++] = (triple and 0xFF).toByte()
            i += 4
        }
        return out
    }

    private fun decodeBase64Char(ch: Char): Int {
        val code = ch.code
        return if (code in 0..127) BASE64_DECODE_TABLE[code] else -1
    }

    // =========================================================================
    // 2. 标识符安全与暗室隔离守卫
    // =========================================================================

    fun containsForbiddenVaultKeyword(raw: String): Boolean {
        val lower = raw.lowercase(Locale.ROOT)
        return FORBIDDEN_VAULT_KEYWORDS.any { lower.contains(it) }
    }

    fun isSafeProtocolId(id: String): Boolean =
        !id.contains("..") && !containsForbiddenVaultKeyword(id) && SAFE_ID_REGEX.matches(id)

    fun isSafePeerId(peerId: String): Boolean {
        if (peerId.isEmpty() || peerId.contains("..")) return false
        if (containsForbiddenVaultKeyword(peerId)) return false
        // Existing device IDs must match exactly across discovery and the HMAC handshake.
        return SAFE_ID_REGEX.matches(peerId) || LEGACY_DEVICE_ID_REGEX.matches(peerId)
    }

    fun isSafeTransferId(transferId: String): Boolean {
        if (transferId.isEmpty() || transferId.contains("..")) return false
        if (containsForbiddenVaultKeyword(transferId)) return false
        return SAFE_TRANSFER_ID_REGEX.matches(transferId)
    }

    fun isSafeHeaderToken(value: String): Boolean {
        if (value.isEmpty() || value.length > 256) return false
        for (ch in value) {
            if (ch == '\r' || ch == '\n' || ch.code < 0x20 || ch.code == 0x7F) return false
        }
        return true
    }

    // =========================================================================
    // 3. RFC 6455 WebSocket 握手密钥与报文处理
    // =========================================================================

    fun generateWebSocketClientKey(random: SecureRandom = SecureRandom()): String {
        val nonce = ByteArray(16)
        random.nextBytes(nonce)
        return encodeBase64(nonce)
    }

    fun isValidWebSocketClientKey(secWebSocketKey: String): Boolean {
        val trimmed = secWebSocketKey.trim()
        if (!isSafeHeaderToken(trimmed)) return false
        val decoded = decodeBase64OrNull(trimmed) ?: return false
        return decoded.size == 16
    }

    /**
     * 按 RFC 6455 §1.3 / §4.2.2 计算 `Sec-WebSocket-Accept`：
     * `Base64(SHA-1(trim(Sec-WebSocket-Key) + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))`
     */
    fun computeWebSocketAcceptKey(secWebSocketKey: String): String {
        val trimmed = secWebSocketKey.trim()
        require(isSafeHeaderToken(trimmed)) { "Invalid Sec-WebSocket-Key" }
        val input = (trimmed + WS_GUID).toByteArray(StandardCharsets.US_ASCII)
        val digest = MessageDigest.getInstance("SHA-1").digest(input)
        return encodeBase64(digest)
    }

    fun buildClientHandshakeRequest(
        hostHeader: String,
        path: String = "/sync/v1",
        clientKey: String,
        peerId: String,
        spaceIdHash: String = "",
        pairingToken: String = "",
        authTsMs: Long = 0L,
        authNonce: String = "",
        authMac: String = "",
    ): String {
        require(isSafeHeaderToken(hostHeader)) { "Unsafe Host header" }
        require(SAFE_PATH_REGEX.matches(path) && !path.contains("..")) { "Unsafe WebSocket path" }
        require(isValidWebSocketClientKey(clientKey)) { "Invalid RFC 6455 client key" }
        require(isSafePeerId(peerId)) { "Unsafe peerId" }
        if (spaceIdHash.isNotEmpty()) {
            require(isSafeProtocolId(spaceIdHash)) { "Unsafe spaceIdHash" }
        }
        if (pairingToken.isNotEmpty()) {
            require(isSafeProtocolId(pairingToken)) { "Unsafe pairingToken" }
        }
        val cleanAuthNonce = authNonce.trim()
        val cleanAuthMac = authMac.trim().lowercase(Locale.ROOT)
        if (cleanAuthNonce.isNotEmpty() || cleanAuthMac.isNotEmpty() || authTsMs > 0L) {
            require(authTsMs > 0L) { "Invalid authTsMs" }
            require(isSafeProtocolId(cleanAuthNonce)) { "Unsafe authNonce" }
            require(HEX_64_REGEX.matches(cleanAuthMac)) { "Invalid authMac" }
        }
        val sb = StringBuilder(384)
        sb.append("GET ").append(path).append(" HTTP/1.1\r\n")
        sb.append("Host: ").append(hostHeader).append("\r\n")
        sb.append("Upgrade: websocket\r\n")
        sb.append("Connection: Upgrade\r\n")
        sb.append("Sec-WebSocket-Key: ").append(clientKey.trim()).append("\r\n")
        sb.append("Sec-WebSocket-Version: 13\r\n")
        sb.append("X-WithYou-Peer: ").append(peerId).append("\r\n")
        if (spaceIdHash.isNotEmpty()) {
            sb.append("X-WithYou-Space: ").append(spaceIdHash).append("\r\n")
        }
        if (pairingToken.isNotEmpty()) {
            sb.append(HEADER_PAIRING_TOKEN).append(": ").append(pairingToken).append("\r\n")
        }
        if (authTsMs > 0L && cleanAuthNonce.isNotEmpty() && cleanAuthMac.isNotEmpty()) {
            sb.append(HEADER_AUTH_TS).append(": ").append(authTsMs).append("\r\n")
            sb.append(HEADER_AUTH_NONCE).append(": ").append(cleanAuthNonce).append("\r\n")
            sb.append(HEADER_AUTH_MAC).append(": ").append(cleanAuthMac).append("\r\n")
        }
        sb.append("\r\n")
        return sb.toString()
    }

    fun buildServerHandshakeResponse(
        secWebSocketKey: String,
        serverPeerId: String = "",
        serverMac: String = "",
    ): String {
        val acceptKey = computeWebSocketAcceptKey(secWebSocketKey)
        if (serverPeerId.isNotEmpty()) {
            require(isSafePeerId(serverPeerId)) { "Unsafe serverPeerId" }
        }
        val cleanServerMac = serverMac.trim().lowercase(Locale.ROOT)
        if (cleanServerMac.isNotEmpty()) {
            require(HEX_64_REGEX.matches(cleanServerMac)) { "Invalid serverMac" }
        }
        val sb = StringBuilder(320)
        sb.append("HTTP/1.1 101 Switching Protocols\r\n")
        sb.append("Upgrade: websocket\r\n")
        sb.append("Connection: Upgrade\r\n")
        sb.append("Sec-WebSocket-Accept: ").append(acceptKey).append("\r\n")
        if (serverPeerId.isNotEmpty()) {
            sb.append("X-WithYou-Peer: ").append(serverPeerId).append("\r\n")
        }
        if (cleanServerMac.isNotEmpty()) {
            sb.append(HEADER_SERVER_MAC).append(": ").append(cleanServerMac).append("\r\n")
        }
        sb.append("\r\n")
        return sb.toString()
    }

    private fun containsBareCrOrLf(rawHeaders: String): Boolean {
        var i = 0
        while (i < rawHeaders.length) {
            val ch = rawHeaders[i]
            if (ch == '\r') {
                if (i + 1 >= rawHeaders.length || rawHeaders[i + 1] != '\n') return true
                i += 2
            } else if (ch == '\n') {
                return true
            } else {
                i++
            }
        }
        return false
    }

    fun parseClientHandshakeRequest(rawHeaders: String): WebSocketHandshakeRequest? {
        if (rawHeaders.isEmpty() || rawHeaders.length > MAX_HANDSHAKE_HEADER_BYTES) return null
        if (containsBareCrOrLf(rawHeaders)) return null
        val lines = rawHeaders.split("\r\n").filter { it.isNotEmpty() }
        if (lines.isEmpty()) return null
        val requestLine = lines[0].split(' ')
        if (requestLine.size != 3) return null
        val method = requestLine[0]
        val path = requestLine[1]
        val httpVersion = requestLine[2]
        if (method != "GET" || httpVersion != "HTTP/1.1") return null
        if (!SAFE_PATH_REGEX.matches(path) || path.contains("..")) return null

        val headers = LinkedHashMap<String, String>()
        for (i in 1 until lines.size) {
            val line = lines[i]
            val colon = line.indexOf(':')
            if (colon <= 0) return null
            val name = line.substring(0, colon).trim().lowercase(Locale.ROOT)
            val value = line.substring(colon + 1).trim()
            if (name.isEmpty() || !isSafeHeaderToken(value)) return null
            if (name in SINGLE_VALUE_REQUEST_HEADERS && headers.containsKey(name)) return null
            headers[name] = value
        }

        val host = headers["host"] ?: return null
        if (host.isEmpty()) return null
        val upgrade = headers["upgrade"]?.lowercase(Locale.ROOT) ?: return null
        val connection = headers["connection"]?.lowercase(Locale.ROOT) ?: return null
        val version = headers["sec-websocket-version"] ?: return null
        val clientKey = headers["sec-websocket-key"] ?: return null
        if (upgrade != "websocket") return null
        if (!connection.split(',').any { it.trim() == "upgrade" }) return null
        if (version != "13") return null
        if (!isValidWebSocketClientKey(clientKey)) return null

        val rawPeerId = headers["x-withyou-peer"]?.trim().orEmpty()
        val peerId = if (rawPeerId.isNotEmpty()) {
            if (!isSafePeerId(rawPeerId)) return null
            rawPeerId
        } else {
            "lan-peer"
        }
        val rawSpaceHash = headers["x-withyou-space"]?.trim().orEmpty()
        if (rawSpaceHash.isNotEmpty() && !isSafeProtocolId(rawSpaceHash)) return null
        val rawPairingToken = headers[HEADER_PAIRING_TOKEN.lowercase(Locale.ROOT)]?.trim().orEmpty()
        if (rawPairingToken.isNotEmpty() && !isSafeProtocolId(rawPairingToken)) return null
        val rawAuthTs = headers[HEADER_AUTH_TS.lowercase(Locale.ROOT)]?.trim().orEmpty()
        val rawAuthNonce = headers[HEADER_AUTH_NONCE.lowercase(Locale.ROOT)]?.trim().orEmpty()
        val rawAuthMac = headers[HEADER_AUTH_MAC.lowercase(Locale.ROOT)]?.trim()?.lowercase(Locale.ROOT).orEmpty()
        var parsedAuthTs = 0L
        if (rawAuthTs.isNotEmpty() || rawAuthNonce.isNotEmpty() || rawAuthMac.isNotEmpty()) {
            parsedAuthTs = rawAuthTs.toLongOrNull() ?: return null
            if (parsedAuthTs <= 0L) return null
            if (rawAuthNonce.isEmpty() || !isSafeProtocolId(rawAuthNonce)) return null
            if (rawAuthMac.length != 64 || !HEX_64_REGEX.matches(rawAuthMac)) return null
        }
        return WebSocketHandshakeRequest(
            method = method,
            path = path,
            headers = headers,
            clientKey = clientKey,
            peerId = peerId,
            spaceIdHash = rawSpaceHash,
            pairingToken = rawPairingToken,
            authTsMs = parsedAuthTs,
            authNonce = rawAuthNonce,
            authMac = rawAuthMac,
        )
    }

    /** 基于空间主密钥派生 32 字节局域网 WS 双向握手鉴权密钥（HKDF-SHA256，与 spaceIdHash 域分离）。 */
    fun deriveLanAuthKey(spaceMasterKey: ByteArray, spaceIdHash: String = ""): ByteArray {
        require(spaceMasterKey.isNotEmpty()) { "spaceMasterKey must not be empty" }
        val cleanHash = spaceIdHash.trim()
        val infoStr = if (cleanHash.isNotEmpty()) {
            "withyou:v11.7:lan-ws-auth-v1|$cleanHash"
        } else {
            "withyou:v11.7:lan-ws-auth-v1"
        }
        return hkdfSha256(
            ikm = spaceMasterKey,
            salt = LAN_AUTH_HKDF_SALT,
            info = infoStr.toByteArray(StandardCharsets.UTF_8),
            outputLen = 32,
        )
    }

    /** 基于空间主密钥派生 32 字节局域网 UDP 时间轮转发现标签密钥（HKDF-SHA256，绝不广播静态 spaceIdHash）。 */
    fun deriveLanDiscoveryKey(spaceMasterKey: ByteArray, spaceIdHash: String = ""): ByteArray {
        require(spaceMasterKey.isNotEmpty()) { "spaceMasterKey must not be empty" }
        val cleanHash = spaceIdHash.trim()
        val infoStr = if (cleanHash.isNotEmpty()) {
            "withyou:v11.7:lan-udp-disc-v1|$cleanHash"
        } else {
            "withyou:v11.7:lan-udp-disc-v1"
        }
        return hkdfSha256(
            ikm = spaceMasterKey,
            salt = LAN_DISC_HKDF_SALT,
            info = infoStr.toByteArray(StandardCharsets.UTF_8),
            outputLen = 32,
        )
    }

    fun generateAuthNonceHex(random: SecureRandom = SecureRandom()): String {
        val raw = ByteArray(16)
        random.nextBytes(raw)
        return bytesToLowerHex(raw)
    }

    /** 计算客户端 WS 握手 HMAC 证明（绑定 spaceIdHash / peerId / clientKey / authTsMs / authNonce）。 */
    fun computeClientHandshakeMacHex(
        lanAuthKey: ByteArray,
        spaceIdHash: String,
        peerId: String,
        clientKey: String,
        authTsMs: Long,
        authNonce: String,
    ): String {
        require(lanAuthKey.isNotEmpty()) { "lanAuthKey must not be empty" }
        val cleanSpace = spaceIdHash.trim()
        val cleanPeer = peerId.trim()
        val cleanKey = clientKey.trim()
        val cleanNonce = authNonce.trim()
        require(cleanSpace.isNotEmpty() && isSafeProtocolId(cleanSpace)) { "Unsafe spaceIdHash" }
        require(cleanPeer.isNotEmpty() && isSafePeerId(cleanPeer)) { "Unsafe peerId" }
        require(isValidWebSocketClientKey(cleanKey)) { "Invalid clientKey" }
        require(authTsMs > 0L) { "Invalid authTsMs" }
        require(cleanNonce.isNotEmpty() && isSafeProtocolId(cleanNonce)) { "Unsafe authNonce" }
        val mac = Mac.getInstance(HMAC_SHA256_ALG)
        mac.init(SecretKeySpec(lanAuthKey, HMAC_SHA256_ALG))
        val msg = "withyou:v11.7:ws_client_auth|$cleanSpace|$cleanPeer|$cleanKey|$authTsMs|$cleanNonce"
            .toByteArray(StandardCharsets.UTF_8)
        return bytesToLowerHex(mac.doFinal(msg))
    }

    /**
     * 细粒度常时校验客户端 WS 握手认证头与防重放时间窗（±5 分钟）：
     * - 仅当 MAC 密码学完全匹配但时间偏移超过 `maxSkewMs` 时返回 [ClientHandshakeMacCheckResult.CLOCK_SKEW]，
     *   绝不向未持密钥的第三方泄露本机时钟状态；
     * - 其余失败一律返回 [ClientHandshakeMacCheckResult.INVALID]。
     */
    fun evaluateClientHandshakeMac(
        lanAuthKey: ByteArray?,
        spaceIdHash: String,
        peerId: String,
        clientKey: String,
        authTsMs: Long,
        authNonce: String,
        actualMacHex: String?,
        nowMs: Long = System.currentTimeMillis(),
        maxSkewMs: Long = AUTH_REPLAY_WINDOW_MS,
    ): ClientHandshakeMacCheckResult {
        if (lanAuthKey == null || lanAuthKey.isEmpty()) return ClientHandshakeMacCheckResult.INVALID
        if (authTsMs <= 0L) return ClientHandshakeMacCheckResult.INVALID
        val cleanNonce = authNonce.trim()
        val cleanActual = actualMacHex?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (cleanNonce.isEmpty() || !isSafeProtocolId(cleanNonce)) return ClientHandshakeMacCheckResult.INVALID
        if (cleanActual.length != 64 || !HEX_64_REGEX.matches(cleanActual)) return ClientHandshakeMacCheckResult.INVALID
        val expected = try {
            computeClientHandshakeMacHex(lanAuthKey, spaceIdHash, peerId, clientKey, authTsMs, cleanNonce)
        } catch (_: Throwable) {
            return ClientHandshakeMacCheckResult.INVALID
        }
        val macMatched = MessageDigest.isEqual(
            expected.toByteArray(StandardCharsets.US_ASCII),
            cleanActual.toByteArray(StandardCharsets.US_ASCII),
        )
        if (!macMatched) return ClientHandshakeMacCheckResult.INVALID
        return if (abs(nowMs - authTsMs) > maxSkewMs) {
            ClientHandshakeMacCheckResult.CLOCK_SKEW
        } else {
            ClientHandshakeMacCheckResult.VALID
        }
    }

    /** 常时校验客户端 WS 握手认证头与防重放时间窗（±5 分钟）。 */
    fun verifyClientHandshakeMac(
        lanAuthKey: ByteArray?,
        spaceIdHash: String,
        peerId: String,
        clientKey: String,
        authTsMs: Long,
        authNonce: String,
        actualMacHex: String?,
        nowMs: Long = System.currentTimeMillis(),
        maxSkewMs: Long = AUTH_REPLAY_WINDOW_MS,
    ): Boolean = evaluateClientHandshakeMac(
        lanAuthKey = lanAuthKey,
        spaceIdHash = spaceIdHash,
        peerId = peerId,
        clientKey = clientKey,
        authTsMs = authTsMs,
        authNonce = authNonce,
        actualMacHex = actualMacHex,
        nowMs = nowMs,
        maxSkewMs = maxSkewMs,
    ) == ClientHandshakeMacCheckResult.VALID

    /** 计算服务端 101 响应双向认证 HMAC 证明（向客户端证明服务端同样持有 spaceMasterKey）。 */
    fun computeServerHandshakeMacHex(
        lanAuthKey: ByteArray,
        spaceIdHash: String,
        serverPeerId: String,
        clientPeerId: String,
        clientKey: String,
        authTsMs: Long,
        authNonce: String,
    ): String {
        require(lanAuthKey.isNotEmpty()) { "lanAuthKey must not be empty" }
        val cleanSpace = spaceIdHash.trim()
        val cleanSrvPeer = serverPeerId.trim()
        val cleanCliPeer = clientPeerId.trim()
        val cleanKey = clientKey.trim()
        val cleanNonce = authNonce.trim()
        require(cleanSpace.isNotEmpty() && isSafeProtocolId(cleanSpace)) { "Unsafe spaceIdHash" }
        require(cleanSrvPeer.isEmpty() || isSafePeerId(cleanSrvPeer)) { "Unsafe serverPeerId" }
        require(cleanCliPeer.isNotEmpty() && isSafePeerId(cleanCliPeer)) { "Unsafe clientPeerId" }
        require(isValidWebSocketClientKey(cleanKey)) { "Invalid clientKey" }
        require(authTsMs > 0L) { "Invalid authTsMs" }
        require(cleanNonce.isNotEmpty() && isSafeProtocolId(cleanNonce)) { "Unsafe authNonce" }
        val mac = Mac.getInstance(HMAC_SHA256_ALG)
        mac.init(SecretKeySpec(lanAuthKey, HMAC_SHA256_ALG))
        val msg = "withyou:v11.7:ws_server_auth|$cleanSpace|$cleanSrvPeer|$cleanCliPeer|$cleanKey|$authTsMs|$cleanNonce"
            .toByteArray(StandardCharsets.UTF_8)
        return bytesToLowerHex(mac.doFinal(msg))
    }

    /** 常时校验服务端 101 响应携带的 `X-WithYou-Server-Mac`。 */
    fun verifyServerHandshakeMac(
        lanAuthKey: ByteArray?,
        spaceIdHash: String,
        serverPeerId: String,
        clientPeerId: String,
        clientKey: String,
        authTsMs: Long,
        authNonce: String,
        actualServerMacHex: String?,
    ): Boolean {
        if (lanAuthKey == null || lanAuthKey.isEmpty()) return false
        val cleanActual = actualServerMacHex?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (cleanActual.length != 64 || !HEX_64_REGEX.matches(cleanActual)) return false
        val expected = try {
            computeServerHandshakeMacHex(
                lanAuthKey = lanAuthKey,
                spaceIdHash = spaceIdHash,
                serverPeerId = serverPeerId,
                clientPeerId = clientPeerId,
                clientKey = clientKey,
                authTsMs = authTsMs,
                authNonce = authNonce,
            )
        } catch (_: Throwable) {
            return false
        }
        return MessageDigest.isEqual(
            expected.toByteArray(StandardCharsets.US_ASCII),
            cleanActual.toByteArray(StandardCharsets.US_ASCII),
        )
    }

    /**
     * 计算 403 `CLOCK_SKEW` 响应中对服务端时间戳的 HMAC 证明（仅在已验证客户端持有相同 `lanAuthKey` 时签发），
     * 防止中间人伪造 `X-WithYou-Server-Ts` 诱导客户端偏移签名时钟。
     */
    fun computeClockSkewServerMacHex(
        lanAuthKey: ByteArray,
        spaceIdHash: String,
        serverPeerId: String,
        clientPeerId: String,
        clientKey: String,
        authTsMs: Long,
        authNonce: String,
        serverTsMs: Long,
    ): String {
        require(lanAuthKey.isNotEmpty()) { "lanAuthKey must not be empty" }
        val cleanSpace = spaceIdHash.trim()
        val cleanSrvPeer = serverPeerId.trim()
        val cleanCliPeer = clientPeerId.trim()
        val cleanKey = clientKey.trim()
        val cleanNonce = authNonce.trim()
        require(cleanSpace.isNotEmpty() && isSafeProtocolId(cleanSpace)) { "Unsafe spaceIdHash" }
        require(cleanSrvPeer.isNotEmpty() && isSafePeerId(cleanSrvPeer)) { "Unsafe serverPeerId" }
        require(cleanCliPeer.isNotEmpty() && isSafePeerId(cleanCliPeer)) { "Unsafe clientPeerId" }
        require(isValidWebSocketClientKey(cleanKey)) { "Invalid clientKey" }
        require(authTsMs > 0L && serverTsMs > 0L) { "Invalid timestamps" }
        require(cleanNonce.isNotEmpty() && isSafeProtocolId(cleanNonce)) { "Unsafe authNonce" }
        val mac = Mac.getInstance(HMAC_SHA256_ALG)
        mac.init(SecretKeySpec(lanAuthKey, HMAC_SHA256_ALG))
        val msg = "withyou:v11.7:ws_clock_skew|$cleanSpace|$cleanSrvPeer|$cleanCliPeer|$cleanKey|$authTsMs|$cleanNonce|$serverTsMs"
            .toByteArray(StandardCharsets.UTF_8)
        return bytesToLowerHex(mac.doFinal(msg))
    }

    fun verifyClockSkewServerMac(
        lanAuthKey: ByteArray?,
        spaceIdHash: String,
        serverPeerId: String,
        clientPeerId: String,
        clientKey: String,
        authTsMs: Long,
        authNonce: String,
        serverTsMs: Long,
        actualServerMacHex: String?,
    ): Boolean {
        if (lanAuthKey == null || lanAuthKey.isEmpty()) return false
        if (serverTsMs <= 0L) return false
        val cleanActual = actualServerMacHex?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (cleanActual.length != 64 || !HEX_64_REGEX.matches(cleanActual)) return false
        val expected = try {
            computeClockSkewServerMacHex(
                lanAuthKey = lanAuthKey,
                spaceIdHash = spaceIdHash,
                serverPeerId = serverPeerId,
                clientPeerId = clientPeerId,
                clientKey = clientKey,
                authTsMs = authTsMs,
                authNonce = authNonce,
                serverTsMs = serverTsMs,
            )
        } catch (_: Throwable) {
            return false
        }
        return MessageDigest.isEqual(
            expected.toByteArray(StandardCharsets.US_ASCII),
            cleanActual.toByteArray(StandardCharsets.US_ASCII),
        )
    }

    /**
     * P0-07 竞态放行前置判定：当发起方仍处于待配对状态（`expectedPairingToken` 非空）且加入方已完成配对、
     * 携正式 `spaceIdHash` + `lanAuthKey` 双向 HMAC 鉴权回连（不再携带临时 `pairingToken`）时，
     * 只要 `spaceIdHash` 常时匹配且未命中解绑墓碑，允许进入强密码学 HMAC 验签升级放行。
     */
    fun canUpgradePairingWithValidMutualAuth(
        expectedSpaceIdHash: String,
        actualSpaceIdHash: String,
        expectedPairingToken: String,
        actualPairingToken: String,
        unboundSpaceHashes: Set<String>,
    ): Boolean {
        val expToken = expectedPairingToken.trim()
        val actToken = actualPairingToken.trim()
        if (expToken.isEmpty() || actToken.isNotEmpty()) return false
        val expected = expectedSpaceIdHash.trim()
        val actual = actualSpaceIdHash.trim()
        if (expected.isEmpty() || actual.isEmpty()) return false
        if (unboundSpaceHashes.isNotEmpty()) {
            val actualBytes = actual.toByteArray(StandardCharsets.US_ASCII)
            for (tombstone in unboundSpaceHashes) {
                val t = tombstone.trim()
                if (t.isNotEmpty() && MessageDigest.isEqual(t.toByteArray(StandardCharsets.US_ASCII), actualBytes)) {
                    return false
                }
            }
        }
        return isSpaceHashAuthorized(expected, actual)
    }

    /**
     * 基于 RFC 5869 HKDF-SHA256 从空间主密钥派生 32 字节解绑墓碑证明密钥（数学等价于
     * `CoupleCryptoEngine.hkdfDeriveKey(ikm = spaceMasterKey, salt = "withyou:v11:unbind-salt", info = "withyou:v11:unbind-tombstone", length = 32)`）。
     */
    fun deriveUnbindTombstoneKey(spaceMasterKey: ByteArray): ByteArray {
        require(spaceMasterKey.isNotEmpty()) { "spaceMasterKey must not be empty" }
        return hkdfSha256(
            ikm = spaceMasterKey,
            salt = UNBIND_HKDF_SALT,
            info = UNBIND_HKDF_INFO,
            outputLen = 32,
        )
    }

    /** 计算 410 解绑认证证明头：`HMAC-SHA256(unbindKey, "SPACE_UNBOUND|$spaceIdHash|$clientSecWebSocketKey")`（64 位小写 hex）。 */
    fun computeUnbindProofHex(
        unbindKey: ByteArray,
        spaceIdHash: String,
        clientSecWebSocketKey: String,
    ): String {
        require(unbindKey.isNotEmpty()) { "unbindKey must not be empty" }
        val cleanSpace = spaceIdHash.trim()
        val cleanKey = clientSecWebSocketKey.trim()
        require(cleanSpace.isNotEmpty() && isSafeHeaderToken(cleanSpace)) { "Unsafe spaceIdHash for unbind proof" }
        require(cleanKey.isNotEmpty() && isSafeHeaderToken(cleanKey)) { "Unsafe clientSecWebSocketKey for unbind proof" }
        val mac = Mac.getInstance(HMAC_SHA256_ALG)
        mac.init(SecretKeySpec(unbindKey, HMAC_SHA256_ALG))
        val msg = "SPACE_UNBOUND|$cleanSpace|$cleanKey".toByteArray(StandardCharsets.UTF_8)
        return bytesToLowerHex(mac.doFinal(msg))
    }

    /** 常时校验对端 410 响应携带的 `X-WithYou-Unbind-Proof`（缺失密钥或证明头一律 Fail-Closed 返回 false）。 */
    fun verifyUnbindProof(
        unbindKey: ByteArray?,
        spaceIdHash: String,
        clientSecWebSocketKey: String,
        proofHeader: String?,
    ): Boolean {
        if (unbindKey == null || unbindKey.isEmpty()) return false
        if (proofHeader.isNullOrBlank()) return false
        val cleanProof = proofHeader.trim().lowercase(Locale.ROOT)
        if (cleanProof.length != 64 || !HEX_64_REGEX.matches(cleanProof)) return false
        val cleanSpace = spaceIdHash.trim()
        val cleanKey = clientSecWebSocketKey.trim()
        if (cleanSpace.isEmpty() || !isSafeHeaderToken(cleanSpace)) return false
        if (cleanKey.isEmpty() || !isSafeHeaderToken(cleanKey)) return false
        val expectedHex = try {
            computeUnbindProofHex(unbindKey, cleanSpace, cleanKey)
        } catch (_: Throwable) {
            return false
        }
        return MessageDigest.isEqual(
            expectedHex.toByteArray(StandardCharsets.US_ASCII),
            cleanProof.toByteArray(StandardCharsets.US_ASCII),
        )
    }

    private fun hkdfSha256(
        ikm: ByteArray,
        salt: ByteArray,
        info: ByteArray,
        outputLen: Int,
    ): ByteArray {
        require(outputLen in 1..(255 * 32)) { "Invalid HKDF outputLen: $outputLen" }
        val effectiveSalt = if (salt.isEmpty()) ByteArray(32) else salt
        val extractMac = Mac.getInstance(HMAC_SHA256_ALG)
        extractMac.init(SecretKeySpec(effectiveSalt, HMAC_SHA256_ALG))
        val prk = extractMac.doFinal(ikm)
        return try {
            val blocks = (outputLen + 31) / 32
            val okm = ByteArray(outputLen)
            val expandMac = Mac.getInstance(HMAC_SHA256_ALG)
            val prkSpec = SecretKeySpec(prk, HMAC_SHA256_ALG)
            var prev = ByteArray(0)
            var offset = 0
            for (counter in 1..blocks) {
                expandMac.init(prkSpec)
                if (prev.isNotEmpty()) expandMac.update(prev)
                if (info.isNotEmpty()) expandMac.update(info)
                expandMac.update(counter.toByte())
                val next = expandMac.doFinal()
                Arrays.fill(prev, 0.toByte())
                prev = next
                val copyLen = minOf(32, outputLen - offset)
                System.arraycopy(prev, 0, okm, offset, copyLen)
                offset += copyLen
            }
            Arrays.fill(prev, 0.toByte())
            okm
        } finally {
            Arrays.fill(prk, 0.toByte())
        }
    }

    private fun bytesToLowerHex(bytes: ByteArray): String {
        val out = CharArray(bytes.size * 2)
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            out[i * 2] = HEX_CHARS[v ushr 4]
            out[i * 2 + 1] = HEX_CHARS[v and 0x0F]
        }
        return String(out)
    }

    /** 常时校验入站握手携带的 `X-WithYou-Space` 与本机已配对空间哈希是否一致，Fail-Closed 严禁空值放行。 */
    fun isSpaceHashAuthorized(expectedSpaceIdHash: String, actualSpaceIdHash: String): Boolean {
        val expected = expectedSpaceIdHash.trim()
        if (expected.isEmpty()) return false
        val actual = actualSpaceIdHash.trim()
        if (actual.isEmpty()) return false
        return MessageDigest.isEqual(
            expected.toByteArray(StandardCharsets.US_ASCII),
            actual.toByteArray(StandardCharsets.US_ASCII),
        )
    }

    /**
     * 权威判定入站 WebSocket 握手的空间鉴权结果：
     * 1. 若携带的 `actualSpaceIdHash` 命中任意已解绑墓碑哈希（常时比对），优先返回 [HandshakeAuthDecision.SPACE_UNBOUND_410]；
     * 2. 当 `expectedPairingToken` 非空时，要求 `actualPairingToken` 常时匹配；
     * 3. 当 `requireExpectedSpaceHash = true`（所有真实业务入站连接）或客户端携带了非空空间哈希但本机未绑定时，
     *    `expectedSpaceIdHash` 为空（且未命中配对令牌）一律返回 [HandshakeAuthDecision.FORBIDDEN_403] 拒绝放行；
     * 4. 否则常时校验是否匹配当前活跃 `expectedSpaceIdHash`，不匹配一律返回 [HandshakeAuthDecision.FORBIDDEN_403]。
     */
    fun evaluateInboundSpaceAuthorization(
        expectedSpaceIdHash: String,
        actualSpaceIdHash: String,
        unboundSpaceHashes: Set<String>,
        requireExpectedSpaceHash: Boolean = false,
        expectedPairingToken: String = "",
        actualPairingToken: String = "",
    ): HandshakeAuthDecision {
        val actual = actualSpaceIdHash.trim()
        if (actual.isNotEmpty() && unboundSpaceHashes.isNotEmpty()) {
            val actualBytes = actual.toByteArray(StandardCharsets.US_ASCII)
            for (tombstone in unboundSpaceHashes) {
                val t = tombstone.trim()
                if (t.isNotEmpty() && MessageDigest.isEqual(t.toByteArray(StandardCharsets.US_ASCII), actualBytes)) {
                    return HandshakeAuthDecision.SPACE_UNBOUND_410
                }
            }
        }
        val expected = expectedSpaceIdHash.trim()
        val expToken = expectedPairingToken.trim()
        val actToken = actualPairingToken.trim()
        if (expToken.isNotEmpty()) {
            val tokenMatched = actToken.isNotEmpty() && MessageDigest.isEqual(
                expToken.toByteArray(StandardCharsets.US_ASCII),
                actToken.toByteArray(StandardCharsets.US_ASCII),
            )
            if (!tokenMatched) return HandshakeAuthDecision.FORBIDDEN_403
            if (expected.isEmpty()) {
                return if (actual.isEmpty()) HandshakeAuthDecision.AUTHORIZED else HandshakeAuthDecision.FORBIDDEN_403
            }
        }
        if (expected.isEmpty()) {
            if (!requireExpectedSpaceHash && actual.isEmpty()) {
                return HandshakeAuthDecision.AUTHORIZED
            }
            return HandshakeAuthDecision.FORBIDDEN_403
        }
        return if (isSpaceHashAuthorized(expected, actual)) {
            HandshakeAuthDecision.AUTHORIZED
        } else {
            HandshakeAuthDecision.FORBIDDEN_403
        }
    }

    fun buildSpaceUnboundHandshakeResponse(unbindProofHex: String? = null): String {
        val sb = StringBuilder(160)
        sb.append("HTTP/1.1 ").append(HTTP_STATUS_GONE).append(" Gone\r\n")
        sb.append(HEADER_WITHYOU_STATUS).append(": ").append(STATUS_SPACE_UNBOUND).append("\r\n")
        val cleanProof = unbindProofHex?.trim().orEmpty()
        if (cleanProof.isNotEmpty()) {
            require(isSafeHeaderToken(cleanProof)) { "Unsafe X-WithYou-Unbind-Proof header" }
            sb.append(HEADER_UNBIND_PROOF).append(": ").append(cleanProof).append("\r\n")
        }
        sb.append("Connection: close\r\n\r\n")
        return sb.toString()
    }

    fun buildForbiddenHandshakeResponse(
        authError: String? = null,
        serverTsMs: Long? = null,
        serverPeerId: String? = null,
        serverMac: String? = null,
    ): String {
        val sb = StringBuilder(192)
        sb.append("HTTP/1.1 ").append(HTTP_STATUS_FORBIDDEN).append(" Forbidden\r\n")
        val cleanErr = authError?.trim().orEmpty()
        if (cleanErr.isNotEmpty()) {
            require(isSafeHeaderToken(cleanErr)) { "Unsafe $HEADER_AUTH_ERROR header" }
            sb.append(HEADER_AUTH_ERROR).append(": ").append(cleanErr).append("\r\n")
        }
        if (serverTsMs != null && serverTsMs > 0L) {
            sb.append(HEADER_SERVER_TS).append(": ").append(serverTsMs).append("\r\n")
        }
        val cleanPeer = serverPeerId?.trim().orEmpty()
        if (cleanPeer.isNotEmpty()) {
            require(isSafePeerId(cleanPeer)) { "Unsafe X-WithYou-Peer header" }
            sb.append("X-WithYou-Peer: ").append(cleanPeer).append("\r\n")
        }
        val cleanMac = serverMac?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (cleanMac.isNotEmpty()) {
            require(cleanMac.length == 64 && HEX_64_REGEX.matches(cleanMac)) { "Unsafe $HEADER_SERVER_MAC header" }
            sb.append(HEADER_SERVER_MAC).append(": ").append(cleanMac).append("\r\n")
        }
        sb.append("Connection: close\r\n\r\n")
        return sb.toString()
    }

    fun buildConflictHandshakeResponse(): String =
        "HTTP/1.1 $HTTP_STATUS_CONFLICT Conflict\r\n" +
            "Connection: close\r\n\r\n"

    /**
     * 解析服务端握手响应状态：识别标准 `101 Switching Protocols`、`410 Gone + X-WithYou-Status: SPACE_UNBOUND`
     * （附带可选 `X-WithYou-Unbind-Proof`）与其他拒绝状态码（如 `403 Forbidden`）。
     */
    fun parseServerHandshakeResponse(
        rawHeaders: String,
        expectedClientKey: String,
    ): HandshakeResponseStatus {
        if (rawHeaders.isEmpty() || rawHeaders.length > MAX_HANDSHAKE_HEADER_BYTES || containsBareCrOrLf(rawHeaders)) {
            return HandshakeResponseStatus(accepted = false, statusCode = 0, spaceUnbound = false, withYouStatus = "")
        }
        val lines = rawHeaders.split("\r\n").filter { it.isNotEmpty() }
        if (lines.isEmpty()) {
            return HandshakeResponseStatus(accepted = false, statusCode = 0, spaceUnbound = false, withYouStatus = "")
        }
        val statusParts = lines[0].split(' ')
        val statusCode = if (
            statusParts.size >= 2 &&
            statusParts[0] == "HTTP/1.1" &&
            statusParts[1].length == 3 &&
            statusParts[1].all { it in '0'..'9' }
        ) {
            statusParts[1].toIntOrNull() ?: 0
        } else {
            0
        }

        val headers = LinkedHashMap<String, String>()
        for (i in 1 until lines.size) {
            val colon = lines[i].indexOf(':')
            if (colon <= 0) {
                return HandshakeResponseStatus(accepted = false, statusCode = 0, spaceUnbound = false, withYouStatus = "")
            }
            val name = lines[i].substring(0, colon).trim().lowercase(Locale.ROOT)
            val value = lines[i].substring(colon + 1).trim()
            if (name.isEmpty()) {
                return HandshakeResponseStatus(accepted = false, statusCode = 0, spaceUnbound = false, withYouStatus = "")
            }
            if (name in SINGLE_VALUE_RESPONSE_HEADERS && headers.containsKey(name)) {
                return HandshakeResponseStatus(accepted = false, statusCode = 0, spaceUnbound = false, withYouStatus = "")
            }
            headers[name] = value
        }
        val withYouStatus = headers[HEADER_WITHYOU_STATUS.lowercase(Locale.ROOT)].orEmpty()
        val unbindProof = headers[HEADER_UNBIND_PROOF.lowercase(Locale.ROOT)]?.takeIf { it.isNotEmpty() }
        val serverMac = headers[HEADER_SERVER_MAC.lowercase(Locale.ROOT)]?.trim()?.lowercase(Locale.ROOT)?.takeIf { it.isNotEmpty() }
        val serverPeerId = headers["x-withyou-peer"]?.trim().orEmpty()
        val authError = headers[HEADER_AUTH_ERROR.lowercase(Locale.ROOT)]?.trim()?.takeIf { it.isNotEmpty() }
        val serverTsMs = headers[HEADER_SERVER_TS.lowercase(Locale.ROOT)]?.trim()?.toLongOrNull()?.takeIf { it > 0L }
        val isUnbound = statusCode == HTTP_STATUS_GONE &&
            withYouStatus.equals(STATUS_SPACE_UNBOUND, ignoreCase = true)
        val accepted = statusCode == HTTP_STATUS_SWITCHING_PROTOCOLS &&
            verifyServerHandshakeResponse(rawHeaders, expectedClientKey)
        return HandshakeResponseStatus(
            accepted = accepted,
            statusCode = statusCode,
            spaceUnbound = isUnbound,
            withYouStatus = withYouStatus,
            unbindProof = unbindProof,
            serverMac = serverMac,
            serverPeerId = serverPeerId,
            authError = authError,
            serverTsMs = serverTsMs,
        )
    }

    fun verifyServerHandshakeResponse(rawHeaders: String, expectedClientKey: String): Boolean {
        if (rawHeaders.isEmpty() || rawHeaders.length > MAX_HANDSHAKE_HEADER_BYTES) return false
        if (containsBareCrOrLf(rawHeaders)) return false
        if (!isValidWebSocketClientKey(expectedClientKey)) return false
        val lines = rawHeaders.split("\r\n").filter { it.isNotEmpty() }
        if (lines.isEmpty()) return false
        val statusLine = lines[0]
        if (!statusLine.startsWith("HTTP/1.1 101 ") && statusLine != "HTTP/1.1 101") return false

        val headers = LinkedHashMap<String, String>()
        for (i in 1 until lines.size) {
            val colon = lines[i].indexOf(':')
            if (colon <= 0) return false
            val name = lines[i].substring(0, colon).trim().lowercase(Locale.ROOT)
            val value = lines[i].substring(colon + 1).trim()
            if (name.isEmpty()) return false
            if (name in SINGLE_VALUE_RESPONSE_HEADERS && headers.containsKey(name)) return false
            headers[name] = value
        }

        val upgrade = headers["upgrade"]?.lowercase(Locale.ROOT) ?: return false
        val connection = headers["connection"]?.lowercase(Locale.ROOT) ?: return false
        val actualAccept = headers["sec-websocket-accept"] ?: return false
        if (upgrade != "websocket") return false
        if (!connection.split(',').any { it.trim() == "upgrade" }) return false

        val expectedAccept = computeWebSocketAcceptKey(expectedClientKey)
        return MessageDigest.isEqual(
            actualAccept.toByteArray(StandardCharsets.US_ASCII),
            expectedAccept.toByteArray(StandardCharsets.US_ASCII),
        )
    }

    // =========================================================================
    // 4. RFC 6455 WebSocket 帧编解码（支持 7-bit / 126 / 127 + 掩码 + 防 OOM）
    // =========================================================================

    fun encodeFrame(
        payload: ByteArray,
        opcode: Int = OPCODE_BINARY,
        fin: Boolean = true,
        maskKey: ByteArray? = null,
        maxPayloadBytes: Int = MAX_WS_FRAME_BYTES,
    ): ByteArray {
        require(opcode in 0..0x0F) { "Invalid WebSocket opcode: $opcode" }
        val limit = maxPayloadBytes.coerceIn(1, MAX_WS_FRAME_BYTES)
        require(payload.size <= limit) {
            "WebSocket payload size ${payload.size} exceeds max limit $limit"
        }
        val isControlFrame = (opcode and 0x08) != 0
        if (isControlFrame) {
            require(fin) { "RFC 6455 control frames must not be fragmented" }
            require(payload.size <= 125) { "RFC 6455 control frame payload exceeds 125 bytes" }
        }
        if (maskKey != null) {
            require(maskKey.size == 4) { "RFC 6455 mask key must be exactly 4 bytes" }
        }

        val lengthBytes = when {
            payload.size <= 125 -> 0
            payload.size <= 65535 -> 2
            else -> 8
        }
        val maskBytes = if (maskKey != null) 4 else 0
        val out = ByteArray(2 + lengthBytes + maskBytes + payload.size)
        var pos = 0

        out[pos++] = ((if (fin) 0x80 else 0x00) or (opcode and 0x0F)).toByte()
        val maskBit = if (maskKey != null) 0x80 else 0x00
        when {
            payload.size <= 125 -> {
                out[pos++] = (maskBit or payload.size).toByte()
            }
            payload.size <= 65535 -> {
                out[pos++] = (maskBit or 126).toByte()
                out[pos++] = ((payload.size ushr 8) and 0xFF).toByte()
                out[pos++] = (payload.size and 0xFF).toByte()
            }
            else -> {
                out[pos++] = (maskBit or 127).toByte()
                val lenLong = payload.size.toLong()
                for (shift in 56 downTo 0 step 8) {
                    out[pos++] = ((lenLong ushr shift) and 0xFFL).toByte()
                }
            }
        }

        if (maskKey != null) {
            System.arraycopy(maskKey, 0, out, pos, 4)
            pos += 4
            for (i in payload.indices) {
                out[pos + i] = (payload[i].toInt() xor maskKey[i and 3].toInt()).toByte()
            }
        } else if (payload.isNotEmpty()) {
            System.arraycopy(payload, 0, out, pos, payload.size)
        }
        return out
    }

    /**
     * 从输入流解码单个 RFC 6455 WebSocket 帧。
     * - 流在帧边界正常结束时返回 `null`；
     * - 帧头或帧体中途截断抛出 [EOFException]；
     * - 帧长度超过 `maxPayloadBytes` 在分配内存前即抛出 [IllegalArgumentException] 严防 OOM；
     * - `requireMasked == true` 且收到未掩码帧时抛出 [SecurityException]。
     */
    @Throws(IOException::class)
    fun decodeFrame(
        input: InputStream,
        requireMasked: Boolean = false,
        maxPayloadBytes: Int = MAX_WS_FRAME_BYTES,
        deadlineNanos: Long = 0L,
        frameBodyTimeoutMs: Long = 0L,
    ): WebSocketFrame? {
        val first = input.read()
        if (first < 0) return null
        val activeDeadline = when {
            deadlineNanos > 0L -> deadlineNanos
            frameBodyTimeoutMs > 0L -> System.nanoTime() + frameBodyTimeoutMs * 1_000_000L
            else -> 0L
        }
        return try {
            decodeFrameAfterFirstByte(
                first = first,
                input = input,
                requireMasked = requireMasked,
                maxPayloadBytes = maxPayloadBytes,
                activeDeadline = activeDeadline,
            )
        } catch (ste: SocketTimeoutException) {
            throw IOException("WebSocket frame body read timed out", ste)
        }
    }

    @Throws(IOException::class)
    private fun decodeFrameAfterFirstByte(
        first: Int,
        input: InputStream,
        requireMasked: Boolean,
        maxPayloadBytes: Int,
        activeDeadline: Long,
    ): WebSocketFrame {
        checkReadDeadline(activeDeadline)
        val second = input.read()
        if (second < 0) throw EOFException("Unexpected EOF reading WebSocket frame header")
        checkReadDeadline(activeDeadline)

        val fin = (first and 0x80) != 0
        val rsv = first and 0x70
        if (rsv != 0) {
            throw IllegalArgumentException("Unsupported WebSocket RSV bits: 0x${rsv.toString(16)}")
        }
        val opcode = first and 0x0F
        val masked = (second and 0x80) != 0
        if (requireMasked && !masked) {
            throw SecurityException("RFC 6455 requires client-to-server WebSocket frames to be masked")
        }

        val lenCode = second and 0x7F
        val payloadLength: Long = when (lenCode) {
            in 0..125 -> lenCode.toLong()
            126 -> {
                val b0 = readRequiredByte(input, activeDeadline)
                val b1 = readRequiredByte(input, activeDeadline)
                ((b0 shl 8) or b1).toLong()
            }
            127 -> {
                var value = 0L
                for (i in 0 until 8) {
                    val b = readRequiredByte(input, activeDeadline).toLong()
                    if (i == 0 && (b and 0x80L) != 0L) {
                        throw IllegalArgumentException("RFC 6455 64-bit length MSB must be 0")
                    }
                    value = (value shl 8) or b
                }
                value
            }
            else -> throw IllegalArgumentException("Invalid WebSocket length code: $lenCode")
        }

        val isControlFrame = (opcode and 0x08) != 0
        if (isControlFrame) {
            if (!fin) throw IllegalArgumentException("RFC 6455 control frame cannot be fragmented")
            if (payloadLength > 125L) throw IllegalArgumentException("RFC 6455 control frame exceeds 125 bytes")
        }

        val limit = maxPayloadBytes.coerceIn(1, MAX_WS_FRAME_BYTES).toLong()
        if (payloadLength < 0L || payloadLength > limit) {
            throw IllegalArgumentException(
                "WebSocket frame payload length $payloadLength exceeds limit $limit",
            )
        }

        val maskKey = if (masked) {
            ByteArray(4).also { readFully(input, it, activeDeadline) }
        } else {
            null
        }

        val intLength = payloadLength.toInt()
        val payload = ByteArray(intLength)
        if (intLength > 0) {
            readFully(input, payload, activeDeadline)
            if (maskKey != null) {
                for (i in 0 until intLength) {
                    payload[i] = (payload[i].toInt() xor maskKey[i and 3].toInt()).toByte()
                }
            }
        }
        return WebSocketFrame(
            fin = fin,
            opcode = opcode,
            masked = masked,
            payload = payload,
        )
    }

    fun decodeFrameFromBytes(
        raw: ByteArray,
        requireMasked: Boolean = false,
        maxPayloadBytes: Int = MAX_WS_FRAME_BYTES,
    ): WebSocketFrame {
        return decodeFrame(
            input = ByteArrayInputStream(raw),
            requireMasked = requireMasked,
            maxPayloadBytes = maxPayloadBytes,
        ) ?: throw EOFException("Empty WebSocket frame buffer")
    }

    private fun checkReadDeadline(deadlineNanos: Long) {
        if (deadlineNanos > 0L && System.nanoTime() > deadlineNanos) {
            throw SocketTimeoutException("WebSocket read deadline exceeded")
        }
    }

    private fun readRequiredByte(input: InputStream, deadlineNanos: Long = 0L): Int {
        checkReadDeadline(deadlineNanos)
        val b = input.read()
        if (b < 0) throw EOFException("Unexpected EOF inside WebSocket frame")
        checkReadDeadline(deadlineNanos)
        return b and 0xFF
    }

    private fun readFully(input: InputStream, target: ByteArray, deadlineNanos: Long = 0L) {
        var offset = 0
        while (offset < target.size) {
            checkReadDeadline(deadlineNanos)
            val n = input.read(target, offset, target.size - offset)
            if (n < 0) throw EOFException("Truncated WebSocket frame payload at $offset/${target.size}")
            offset += n
            checkReadDeadline(deadlineNanos)
        }
    }

    // =========================================================================
    // 5. 断点续传分片流二进制封装（`WYL1` 魔数头）
    // =========================================================================

    fun hasPacketMagic(bytes: ByteArray): Boolean =
        bytes.size >= 5 &&
            bytes[0] == PACKET_MAGIC[0] &&
            bytes[1] == PACKET_MAGIC[1] &&
            bytes[2] == PACKET_MAGIC[2] &&
            bytes[3] == PACKET_MAGIC[3]

    fun encodeAppDataPacket(payload: ByteArray): ByteArray {
        val out = ByteArray(5 + payload.size)
        System.arraycopy(PACKET_MAGIC, 0, out, 0, 4)
        out[4] = PACKET_TYPE_APP_DATA
        if (payload.isNotEmpty()) {
            System.arraycopy(payload, 0, out, 5, payload.size)
        }
        return out
    }

    fun decodeAppDataPacket(packet: ByteArray): ByteArray? {
        if (!hasPacketMagic(packet) || packet[4] != PACKET_TYPE_APP_DATA) return null
        return packet.copyOfRange(5, packet.size)
    }

    fun encodeBlobChunk(
        transferId: String,
        offset: Long,
        totalBytes: Long,
        data: ByteArray,
    ): ByteArray {
        require(isSafeTransferId(transferId)) { "Unsafe transferId" }
        require(offset >= 0L && totalBytes >= 0L) { "Negative offset or totalBytes" }
        require(data.size <= MAX_CHUNK_SIZE_BYTES) { "Chunk data exceeds max chunk size" }
        require(offset <= totalBytes && data.size.toLong() <= totalBytes - offset) {
            "Chunk range [offset=$offset, len=${data.size}] exceeds totalBytes=$totalBytes"
        }
        val idBytes = transferId.toByteArray(StandardCharsets.UTF_8)
        val totalLen = 4 + 1 + 2 + idBytes.size + 8 + 8 + 4 + data.size
        val buf = ByteBuffer.allocate(totalLen).order(ByteOrder.BIG_ENDIAN)
        buf.put(PACKET_MAGIC)
        buf.put(PACKET_TYPE_BLOB_CHUNK)
        buf.putShort(idBytes.size.toShort())
        buf.put(idBytes)
        buf.putLong(offset)
        buf.putLong(totalBytes)
        buf.putInt(data.size)
        buf.put(data)
        return buf.array()
    }

    fun decodeBlobChunk(packet: ByteArray): BlobChunkPacket? {
        if (!hasPacketMagic(packet) || packet[4] != PACKET_TYPE_BLOB_CHUNK) return null
        if (packet.size < 5 + 2 + 8 + 8 + 4) return null
        val buf = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
        buf.position(5)
        val idLen = buf.short.toInt() and 0xFFFF
        if (idLen == 0 || idLen > 96 || buf.remaining() < idLen + 20) return null
        val idBytes = ByteArray(idLen)
        buf.get(idBytes)
        val transferId = String(idBytes, StandardCharsets.UTF_8)
        if (!isSafeTransferId(transferId)) return null
        val offset = buf.long
        val totalBytes = buf.long
        val dataLen = buf.int
        if (offset < 0L || totalBytes < 0L || dataLen < 0 || dataLen > MAX_CHUNK_SIZE_BYTES) return null
        if (buf.remaining() != dataLen) return null
        if (offset > totalBytes || dataLen.toLong() > totalBytes - offset) return null
        val data = ByteArray(dataLen)
        buf.get(data)
        return BlobChunkPacket(
            transferId = transferId,
            offset = offset,
            totalBytes = totalBytes,
            data = data,
        )
    }

    fun encodeBlobAck(transferId: String, ackedOffset: Long): ByteArray {
        require(isSafeTransferId(transferId)) { "Unsafe transferId" }
        require(ackedOffset >= 0L) { "Negative ackedOffset" }
        val idBytes = transferId.toByteArray(StandardCharsets.UTF_8)
        val buf = ByteBuffer.allocate(4 + 1 + 2 + idBytes.size + 8).order(ByteOrder.BIG_ENDIAN)
        buf.put(PACKET_MAGIC)
        buf.put(PACKET_TYPE_BLOB_ACK)
        buf.putShort(idBytes.size.toShort())
        buf.put(idBytes)
        buf.putLong(ackedOffset)
        return buf.array()
    }

    fun decodeBlobAck(packet: ByteArray): BlobAckPacket? {
        if (!hasPacketMagic(packet) || packet[4] != PACKET_TYPE_BLOB_ACK) return null
        if (packet.size < 5 + 2 + 8) return null
        val buf = ByteBuffer.wrap(packet).order(ByteOrder.BIG_ENDIAN)
        buf.position(5)
        val idLen = buf.short.toInt() and 0xFFFF
        if (idLen == 0 || idLen > 96 || buf.remaining() != idLen + 8) return null
        val idBytes = ByteArray(idLen)
        buf.get(idBytes)
        val transferId = String(idBytes, StandardCharsets.UTF_8)
        if (!isSafeTransferId(transferId)) return null
        val ackedOffset = buf.long
        if (ackedOffset < 0L) return null
        return BlobAckPacket(transferId = transferId, ackedOffset = ackedOffset)
    }

    // =========================================================================
    // 6. RFC 1918 / Link-Local 私网 IP 白名单校验（严防 SSRF 扫公网/环回/云元数据）
    // =========================================================================

    /**
     * 仅放行局域网私网 IP 字面量（不做 DNS 解析，严防 DNS Rebinding、公网扫描、环回与云元数据 SSRF）：
     * - IPv4 RFC 1918：`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`
     * - IPv4 RFC 3927 Link-Local：`169.254.1.0` ~ `169.254.254.255`（显式排除 `169.254.169.254` 云元数据与首尾保留段）
     * - IPv6 Link-Local：`fe80::/10`（允许合法 `%zoneId`）
     * - IPv6 ULA (RFC 4193)：`fc00::/7`（`fc00::/8` 与 `fd00::/8`）
     */
    fun isAllowedLanAddress(host: String?): Boolean {
        if (host.isNullOrBlank()) return false
        val trimmed = host.trim()
        if (trimmed.length > 128) return false
        for (ch in trimmed) {
            if (ch.code <= 0x20 || ch == '/' || ch == '\\' || ch == '@' || ch == '?' || ch == '#') {
                return false
            }
        }

        // 处理可选 IPv6 方括号 `[fe80::1]`
        val unwrapped = if (trimmed.startsWith("[") || trimmed.endsWith("]")) {
            if (!trimmed.startsWith("[") || !trimmed.endsWith("]") || trimmed.length <= 2) return false
            val inner = trimmed.substring(1, trimmed.length - 1)
            if (!inner.contains(':')) return false
            inner
        } else {
            trimmed
        }

        // 包含冒号按纯 IPv6 字面量严格解析（不接受 IPv4:port 形式）
        if (unwrapped.contains(':')) {
            return isAllowedLanIpv6Literal(unwrapped)
        }

        // 否则按纯十进制点分 IPv4 严格解析（严防八进制/十六进制/域名绕过）
        val octets = parseStrictIpv4Octets(unwrapped) ?: return false
        return isAllowedLanIpv4Octets(octets)
    }

    internal fun parseStrictIpv4Octets(raw: String): IntArray? {
        val parts = raw.split('.')
        if (parts.size != 4) return null
        val out = IntArray(4)
        for (i in 0 until 4) {
            val part = parts[i]
            if (!IPV4_SEGMENT_REGEX.matches(part)) return null
            val v = part.toIntOrNull() ?: return null
            if (v !in 0..255) return null
            out[i] = v
        }
        return out
    }

    private fun isAllowedLanIpv4Octets(o: IntArray): Boolean {
        val a = o[0]
        val b = o[1]
        val c = o[2]
        val d = o[3]
        // 拒绝 0.0.0.0/8、127.0.0.0/8、224.0.0.0/4、240.0.0.0/4、广播地址
        if (a == 0 || a == 127 || a >= 224) return false
        if (a == 255 && b == 255 && c == 255 && d == 255) return false

        // RFC 1918: 10.0.0.0/8
        if (a == 10) return true
        // RFC 1918: 172.16.0.0/12 (172.16.x.x - 172.31.x.x)
        if (a == 172 && b in 16..31) return true
        // RFC 1918: 192.168.0.0/16
        if (a == 192 && b == 168) return true
        // RFC 3927 Link-Local: 169.254.1.0 - 169.254.254.255，显式拦截云元数据 169.254.169.254
        if (a == 169 && b == 254) {
            if (c == 0 || c == 255) return false
            if (c == 169 && d == 254) return false
            if (c == 170 && d == 2) return false
            return true
        }
        return false
    }

    internal fun parseStrictIpv6Bytes(rawWithOptionalZone: String): ByteArray? {
        val percentIdx = rawWithOptionalZone.indexOf('%')
        val addrPart = if (percentIdx >= 0) {
            val zone = rawWithOptionalZone.substring(percentIdx + 1)
            if (!IPV6_ZONE_REGEX.matches(zone)) return null
            rawWithOptionalZone.substring(0, percentIdx)
        } else {
            rawWithOptionalZone
        }
        if (addrPart.isEmpty() || addrPart.contains('.') || addrPart.indexOf('%') >= 0) {
            // 显式拒绝 IPv4-mapped IPv6（如 ::ffff:127.0.0.1 / ::ffff:192.168.1.1），彻底消除双栈绕过面
            return null
        }
        val doubleColonIdx = addrPart.indexOf("::")
        if (doubleColonIdx >= 0 && addrPart.indexOf("::", doubleColonIdx + 2) >= 0) {
            return null
        }

        val headGroups: List<String>
        val tailGroups: List<String>
        if (doubleColonIdx >= 0) {
            val headStr = addrPart.substring(0, doubleColonIdx)
            val tailStr = addrPart.substring(doubleColonIdx + 2)
            if (headStr.startsWith(":") || tailStr.endsWith(":")) return null
            headGroups = if (headStr.isEmpty()) emptyList() else headStr.split(':')
            tailGroups = if (tailStr.isEmpty()) emptyList() else tailStr.split(':')
            if (headGroups.size + tailGroups.size >= 8) return null
        } else {
            if (addrPart.startsWith(":") || addrPart.endsWith(":")) return null
            headGroups = addrPart.split(':')
            tailGroups = emptyList()
            if (headGroups.size != 8) return null
        }

        val groups = IntArray(8)
        for (i in headGroups.indices) {
            val v = parseHex16Group(headGroups[i]) ?: return null
            groups[i] = v
        }
        val tailStart = 8 - tailGroups.size
        for (i in tailGroups.indices) {
            val v = parseHex16Group(tailGroups[i]) ?: return null
            groups[tailStart + i] = v
        }

        val out = ByteArray(16)
        for (i in 0 until 8) {
            out[i * 2] = ((groups[i] ushr 8) and 0xFF).toByte()
            out[i * 2 + 1] = (groups[i] and 0xFF).toByte()
        }
        return out
    }

    private fun parseHex16Group(group: String): Int? {
        if (group.isEmpty() || group.length > 4) return null
        var value = 0
        for (ch in group) {
            val digit = when (ch) {
                in '0'..'9' -> ch.code - '0'.code
                in 'a'..'f' -> ch.code - 'a'.code + 10
                in 'A'..'F' -> ch.code - 'A'.code + 10
                else -> return null
            }
            value = (value shl 4) or digit
        }
        return value
    }

    private fun isAllowedLanIpv6Literal(raw: String): Boolean {
        val bytes = parseStrictIpv6Bytes(raw) ?: return false
        val b0 = bytes[0].toInt() and 0xFF
        val b1 = bytes[1].toInt() and 0xFF

        // 拒绝 :: 与 ::1（未指定与环回）以及全零后缀
        val isAllZero = bytes.all { it == 0.toByte() }
        val isLoopback = (0 until 15).all { bytes[it] == 0.toByte() } && bytes[15] == 1.toByte()
        if (isAllZero || isLoopback) return false

        // 拒绝多播 ff00::/8
        if (b0 == 0xFF) return false

        // 拒绝 IPv4-mapped ::ffff:0:0/96（纯 hex 写法 ::ffff:7f00:1 也一并封堵）
        val isIpv4Mapped = (0 until 10).all { bytes[it] == 0.toByte() } &&
            (bytes[10].toInt() and 0xFF) == 0xFF &&
            (bytes[11].toInt() and 0xFF) == 0xFF
        if (isIpv4Mapped) return false

        // 允许 Link-Local fe80::/10 (首 10 bit 为 1111 1110 10 -> b0 == 0xFE && (b1 and 0xC0) == 0x80)
        val isLinkLocal = b0 == 0xFE && (b1 and 0xC0) == 0x80
        // 允许 ULA fc00::/7 (RFC 4193)
        val isUniqueLocal = (b0 and 0xFE) == 0xFC
        if (!isLinkLocal && !isUniqueLocal) return false

        // 确保接口 ID 非全零
        val hasInterfaceId = (8 until 16).any { bytes[it] != 0.toByte() }
        return hasInterfaceId
    }

    // =========================================================================
    // 7. 配对二维码 JSON 编解码与 10 分钟过期校验（零 org.json 依赖）
    // =========================================================================

    fun encodePairingQrJson(payload: PairingQrPayload): String {
        require(payload.version == PAIRING_QR_VERSION) { "Unsupported pairing QR version: ${payload.version}" }
        require(isSafeProtocolId(payload.spaceId)) { "Unsafe spaceId in pairing QR" }
        require(isAllowedLanAddress(payload.host)) { "Pairing QR host must be a valid LAN IP" }
        require(payload.port in 1024..65535) { "Pairing QR port out of range: ${payload.port}" }
        val pubKeyBytes = decodeBase64OrNull(payload.ephemeralPubKeyBase64)
        require(pubKeyBytes != null && pubKeyBytes.size in 16..64) { "Invalid ephemeralPubKeyBase64" }
        require(isSafeProtocolId(payload.pairingToken)) { "Unsafe pairingToken" }
        require(payload.deviceName.isNotBlank() && payload.deviceName.length <= 64) { "Invalid deviceName" }
        require(payload.issuedAtMs > 0L && payload.expiresAtMs > payload.issuedAtMs) { "Invalid pairing timestamps" }
        require(payload.expiresAtMs - payload.issuedAtMs <= PAIRING_QR_TTL_MS) {
            "Pairing QR TTL exceeds 10 minutes"
        }

        val sanitizedCandidates = payload.candidateHosts
            .map { it.trim() }
            .filter { it.isNotEmpty() && isAllowedLanAddress(it) }
            .distinct()
            .take(6)

        val sb = StringBuilder(256)
        sb.append('{')
        sb.append("\"v\":").append(payload.version).append(',')
        sb.append("\"spaceId\":\"").append(escapeJsonString(payload.spaceId)).append("\",")
        sb.append("\"host\":\"").append(escapeJsonString(payload.host.trim())).append("\",")
        sb.append("\"port\":").append(payload.port).append(',')
        sb.append("\"pubKey\":\"").append(escapeJsonString(payload.ephemeralPubKeyBase64.trim())).append("\",")
        sb.append("\"token\":\"").append(escapeJsonString(payload.pairingToken)).append("\",")
        sb.append("\"deviceName\":\"").append(escapeJsonString(payload.deviceName.trim())).append("\",")
        sb.append("\"issuedAtMs\":").append(payload.issuedAtMs).append(',')
        sb.append("\"expiresAtMs\":").append(payload.expiresAtMs)
        if (sanitizedCandidates.isNotEmpty()) {
            sb.append(",\"candidateHosts\":[")
            sanitizedCandidates.forEachIndexed { idx, candidate ->
                if (idx > 0) sb.append(',')
                sb.append('"').append(escapeJsonString(candidate)).append('"')
            }
            sb.append(']')
        }
        sb.append('}')
        return sb.toString()
    }

    fun decodePairingQrJson(rawJson: String): PairingQrPayload? {
        if (rawJson.isBlank() || rawJson.length > 2048) return null
        val map = parseFlatJsonObject(rawJson) ?: return null
        val version = (map["v"] as? Long)?.toInt() ?: return null
        if (version != PAIRING_QR_VERSION) return null
        val spaceId = map["spaceId"] as? String ?: return null
        val host = map["host"] as? String ?: return null
        val port = (map["port"] as? Long)?.toInt() ?: return null
        val pubKey = map["pubKey"] as? String ?: return null
        val token = map["token"] as? String ?: return null
        val deviceName = map["deviceName"] as? String ?: return null
        val issuedAtMs = map["issuedAtMs"] as? Long ?: return null
        val expiresAtMs = map["expiresAtMs"] as? Long ?: return null

        if (!isSafeProtocolId(spaceId)) return null
        if (!isAllowedLanAddress(host)) return null
        if (port !in 1024..65535) return null
        val pubKeyBytes = decodeBase64OrNull(pubKey) ?: return null
        if (pubKeyBytes.size !in 16..64) return null
        if (!isSafeProtocolId(token)) return null
        if (deviceName.isBlank() || deviceName.length > 64) return null
        if (issuedAtMs <= 0L || expiresAtMs <= issuedAtMs) return null
        if (expiresAtMs - issuedAtMs > PAIRING_QR_TTL_MS) return null

        val rawCandidates = map["candidateHosts"]
        val candidateHosts = if (rawCandidates is List<*>) {
            rawCandidates
                .mapNotNull { (it as? String)?.trim() }
                .filter { it.isNotEmpty() && isAllowedLanAddress(it) }
                .distinct()
                .take(6)
        } else {
            emptyList()
        }

        return PairingQrPayload(
            version = version,
            spaceId = spaceId,
            host = host.trim(),
            port = port,
            ephemeralPubKeyBase64 = pubKey.trim(),
            pairingToken = token,
            deviceName = deviceName.trim(),
            issuedAtMs = issuedAtMs,
            expiresAtMs = expiresAtMs,
            candidateHosts = candidateHosts,
        )
    }

    /**
     * 配对码 10 分钟过期校验：
     * - 有效期超过 10 分钟（防伪造长期有效码）或 `expiresAtMs <= issuedAtMs` 均视为过期；
     * - `nowMs >= expiresAtMs` 视为过期；
     * - `issuedAtMs` 超前当前时间超过 60 秒时钟容忍窗口亦视为无效/过期。
     */
    fun isPairingQrExpired(
        payload: PairingQrPayload,
        nowMs: Long = System.currentTimeMillis(),
    ): Boolean {
        if (payload.issuedAtMs <= 0L || payload.expiresAtMs <= payload.issuedAtMs) return true
        if (payload.expiresAtMs - payload.issuedAtMs > PAIRING_QR_TTL_MS) return true
        if (nowMs >= payload.expiresAtMs) return true
        if (nowMs + PAIRING_CLOCK_SKEW_TOLERANCE_MS < payload.issuedAtMs) return true
        return false
    }

    fun decodeAndValidatePairingQr(
        rawJson: String,
        nowMs: Long = System.currentTimeMillis(),
    ): PairingQrPayload? {
        val decoded = decodePairingQrJson(rawJson) ?: return null
        return if (isPairingQrExpired(decoded, nowMs)) null else decoded
    }

    private fun escapeJsonString(raw: String): String {
        val sb = StringBuilder(raw.length + 8)
        for (ch in raw) {
            when (ch) {
                '\\' -> sb.append("\\\\")
                '"' -> sb.append("\\\"")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> {
                    if (ch.code < 0x20) {
                        sb.append("\\u")
                        val hex = ch.code.toString(16).padStart(4, '0')
                        sb.append(hex)
                    } else {
                        sb.append(ch)
                    }
                }
            }
        }
        return sb.toString()
    }

    /** 极简严格扁平 JSON 对象解析器（仅接受 String 与非负/有符号 Long，用于零依赖配对二维码解析）。 */
    private fun parseFlatJsonObject(raw: String): Map<String, Any>? {
        val s = raw.trim()
        if (s.length < 2 || s.first() != '{' || s.last() != '}') return null
        val out = LinkedHashMap<String, Any>()
        var idx = 1
        val end = s.length - 1

        fun skipWs() {
            while (idx < end && s[idx].isWhitespace()) idx++
        }

        fun readJsonString(): String? {
            if (idx >= end || s[idx] != '"') return null
            idx++
            val sb = StringBuilder()
            while (idx < end) {
                val ch = s[idx++]
                when (ch) {
                    '"' -> return sb.toString()
                    '\\' -> {
                        if (idx >= end) return null
                        when (val esc = s[idx++]) {
                            '"' -> sb.append('"')
                            '\\' -> sb.append('\\')
                            '/' -> sb.append('/')
                            'b' -> sb.append('\b')
                            'f' -> sb.append('\u000C')
                            'n' -> sb.append('\n')
                            'r' -> sb.append('\r')
                            't' -> sb.append('\t')
                            'u' -> {
                                if (idx + 4 > end) return null
                                val code = s.substring(idx, idx + 4).toIntOrNull(16) ?: return null
                                sb.append(code.toChar())
                                idx += 4
                            }
                            else -> return null
                        }
                    }
                    else -> {
                        if (ch.code < 0x20) return null
                        sb.append(ch)
                    }
                }
            }
            return null
        }

        fun readJsonLong(): Long? {
            val start = idx
            if (idx < end && s[idx] == '-') idx++
            val digitsStart = idx
            while (idx < end && s[idx] in '0'..'9') idx++
            if (idx == digitsStart) return null
            return s.substring(start, idx).toLongOrNull()
        }

        fun readJsonStringArray(): List<String>? {
            if (idx >= end || s[idx] != '[') return null
            idx++
            val list = ArrayList<String>()
            skipWs()
            if (idx < end && s[idx] == ']') {
                idx++
                return list
            }
            while (idx < end) {
                skipWs()
                if (list.size >= 16) return null
                val item = readJsonString() ?: return null
                list.add(item)
                skipWs()
                if (idx >= end) return null
                if (s[idx] == ']') {
                    idx++
                    return list
                }
                if (s[idx] != ',') return null
                idx++
            }
            return null
        }

        skipWs()
        if (idx == end) return out
        while (idx < end) {
            skipWs()
            val key = readJsonString() ?: return null
            skipWs()
            if (idx >= end || s[idx] != ':') return null
            idx++
            skipWs()
            if (idx >= end) return null
            val value: Any = when (s[idx]) {
                '"' -> readJsonString() ?: return null
                '[' -> readJsonStringArray() ?: return null
                '-', in '0'..'9' -> readJsonLong() ?: return null
                else -> return null
            }
            out[key] = value
            skipWs()
            if (idx == end) break
            if (s[idx] != ',') return null
            idx++
        }
        return out
    }

    // =========================================================================
    // V11.7 受控 UDP 局域网广播 + 热点默认网关单播互发现协议（零明文、零暗室）
    // 报文格式：[WYL1 (4B)] [type: 'P'|'A' (1B)] [wsPort (2B BE)]
    //          [hashLen (1B)] [spaceIdHash (ASCII)] [peerLen (1B)] [peerId (ASCII)]
    // =========================================================================

    data class UdpDiscoveryPacket(
        val isProbe: Boolean,
        val spaceIdHash: String,
        val peerId: String,
        val wsPort: Int,
    )

    fun encodeUdpDiscoveryPacket(
        isProbe: Boolean,
        spaceIdHash: String,
        peerId: String,
        wsPort: Int,
    ): ByteArray {
        val cleanHash = spaceIdHash.trim()
        val cleanPeer = peerId.trim()
        require(wsPort in 1024..65535) { "UDP discovery wsPort out of range: $wsPort" }
        require(cleanHash.isNotEmpty() && isSafeProtocolId(cleanHash)) { "Unsafe spaceIdHash for UDP discovery" }
        require(cleanPeer.isNotEmpty() && isSafePeerId(cleanPeer)) { "Unsafe peerId for UDP discovery" }
        val hashBytes = cleanHash.toByteArray(StandardCharsets.US_ASCII)
        val peerBytes = cleanPeer.toByteArray(StandardCharsets.US_ASCII)
        require(hashBytes.size <= 64 && peerBytes.size <= 64) { "UDP discovery identifier too long" }
        val totalSize = 4 + 1 + 2 + 1 + hashBytes.size + 1 + peerBytes.size
        require(totalSize <= MAX_UDP_DISCOVERY_PACKET_BYTES) { "UDP discovery packet too large" }
        val buf = ByteBuffer.allocate(totalSize).order(ByteOrder.BIG_ENDIAN)
        buf.put(PACKET_MAGIC)
        buf.put(if (isProbe) UDP_BEACON_TYPE_PROBE else UDP_BEACON_TYPE_PONG)
        buf.putShort(wsPort.toShort())
        buf.put(hashBytes.size.toByte())
        buf.put(hashBytes)
        buf.put(peerBytes.size.toByte())
        buf.put(peerBytes)
        return buf.array()
    }

    fun decodeUdpDiscoveryPacket(bytes: ByteArray, length: Int = bytes.size): UdpDiscoveryPacket? {
        if (length < 11 || length > MAX_UDP_DISCOVERY_PACKET_BYTES || length > bytes.size) return null
        if (!hasPacketMagic(bytes)) return null
        val typeByte = bytes[4]
        val isProbe = when (typeByte) {
            UDP_BEACON_TYPE_PROBE -> true
            UDP_BEACON_TYPE_PONG -> false
            else -> return null
        }
        val wsPort = ((bytes[5].toInt() and 0xFF) shl 8) or (bytes[6].toInt() and 0xFF)
        if (wsPort !in 1024..65535) return null
        val hashLen = bytes[7].toInt() and 0xFF
        if (hashLen <= 0 || hashLen > 64 || 8 + hashLen + 1 > length) return null
        val hashStr = String(bytes, 8, hashLen, StandardCharsets.US_ASCII)
        val peerLenOffset = 8 + hashLen
        val peerLen = bytes[peerLenOffset].toInt() and 0xFF
        if (peerLen <= 0 || peerLen > 64 || peerLenOffset + 1 + peerLen != length) return null
        val peerStr = String(bytes, peerLenOffset + 1, peerLen, StandardCharsets.US_ASCII)
        if (!isSafeProtocolId(hashStr) || !isSafePeerId(peerStr)) return null
        return UdpDiscoveryPacket(
            isProbe = isProbe,
            spaceIdHash = hashStr,
            peerId = peerStr,
            wsPort = wsPort,
        )
    }

    /**
     * V11.7 时间轮转认证型 UDP 发现包：不携带静态 `spaceIdHash`，仅广播 16 字节截断 HMAC 标签与分钟级轮转桶。
     * 布局：`[4B "WYL1"][1B type 'p'/'a'][2B wsPort][8B epochMinute][1B tagLen=16][16B authTag][1B peerLen][peerId]`
     */
    data class AuthenticatedUdpDiscoveryPacket(
        val isProbe: Boolean,
        val epochMinute: Long,
        val authTag: ByteArray,
        val peerId: String,
        val wsPort: Int,
    ) {
        override fun equals(other: Any?): Boolean {
            if (this === other) return true
            if (other !is AuthenticatedUdpDiscoveryPacket) return false
            return isProbe == other.isProbe &&
                epochMinute == other.epochMinute &&
                wsPort == other.wsPort &&
                peerId == other.peerId &&
                authTag.contentEquals(other.authTag)
        }

        override fun hashCode(): Int {
            var result = isProbe.hashCode()
            result = 31 * result + epochMinute.hashCode()
            result = 31 * result + wsPort
            result = 31 * result + peerId.hashCode()
            result = 31 * result + authTag.contentHashCode()
            return result
        }
    }

    fun computeUdpDiscoveryTag16(
        discoveryKey: ByteArray,
        isProbe: Boolean,
        epochMinute: Long,
        peerId: String,
        wsPort: Int,
    ): ByteArray {
        require(discoveryKey.isNotEmpty()) { "discoveryKey must not be empty" }
        val cleanPeer = peerId.trim()
        require(cleanPeer.isNotEmpty() && isSafePeerId(cleanPeer)) { "Unsafe peerId for UDP auth tag" }
        require(wsPort in 1024..65535) { "UDP discovery wsPort out of range: $wsPort" }
        val kind = if (isProbe) "P" else "A"
        val mac = Mac.getInstance(HMAC_SHA256_ALG)
        mac.init(SecretKeySpec(discoveryKey, HMAC_SHA256_ALG))
        val full = mac.doFinal("withyou:v11.7:udp_disc|$kind|$epochMinute|$cleanPeer|$wsPort".toByteArray(StandardCharsets.UTF_8))
        return full.copyOf(UDP_AUTH_TAG_BYTES)
    }

    fun encodeAuthenticatedUdpDiscoveryPacket(
        isProbe: Boolean,
        discoveryKey: ByteArray,
        peerId: String,
        wsPort: Int,
        epochMinute: Long = System.currentTimeMillis() / UDP_EPOCH_BUCKET_MS,
    ): ByteArray {
        val cleanPeer = peerId.trim()
        require(wsPort in 1024..65535) { "UDP discovery wsPort out of range: $wsPort" }
        require(cleanPeer.isNotEmpty() && isSafePeerId(cleanPeer)) { "Unsafe peerId for UDP discovery" }
        val peerBytes = cleanPeer.toByteArray(StandardCharsets.US_ASCII)
        require(peerBytes.size <= 64) { "UDP discovery peerId too long" }
        val tag16 = computeUdpDiscoveryTag16(discoveryKey, isProbe, epochMinute, cleanPeer, wsPort)
        val totalSize = 4 + 1 + 2 + 8 + 1 + UDP_AUTH_TAG_BYTES + 1 + peerBytes.size
        require(totalSize <= MAX_UDP_DISCOVERY_PACKET_BYTES) { "Authenticated UDP discovery packet too large" }
        val buf = ByteBuffer.allocate(totalSize).order(ByteOrder.BIG_ENDIAN)
        buf.put(PACKET_MAGIC)
        buf.put(if (isProbe) UDP_BEACON_TYPE_AUTH_PROBE else UDP_BEACON_TYPE_AUTH_PONG)
        buf.putShort(wsPort.toShort())
        buf.putLong(epochMinute)
        buf.put(UDP_AUTH_TAG_BYTES.toByte())
        buf.put(tag16)
        buf.put(peerBytes.size.toByte())
        buf.put(peerBytes)
        return buf.array()
    }

    fun decodeAuthenticatedUdpDiscoveryPacket(
        bytes: ByteArray,
        length: Int = bytes.size,
    ): AuthenticatedUdpDiscoveryPacket? {
        val minSize = 4 + 1 + 2 + 8 + 1 + UDP_AUTH_TAG_BYTES + 1 + 1
        if (length < minSize || length > MAX_UDP_DISCOVERY_PACKET_BYTES || length > bytes.size) return null
        if (!hasPacketMagic(bytes)) return null
        val isProbe = when (bytes[4]) {
            UDP_BEACON_TYPE_AUTH_PROBE -> true
            UDP_BEACON_TYPE_AUTH_PONG -> false
            else -> return null
        }
        val buf = ByteBuffer.wrap(bytes, 5, length - 5).order(ByteOrder.BIG_ENDIAN)
        val wsPort = buf.short.toInt() and 0xFFFF
        if (wsPort !in 1024..65535) return null
        val epochMinute = buf.long
        if (epochMinute <= 0L) return null
        val tagLen = buf.get().toInt() and 0xFF
        if (tagLen != UDP_AUTH_TAG_BYTES || buf.remaining() < tagLen + 2) return null
        val authTag = ByteArray(tagLen)
        buf.get(authTag)
        val peerLen = buf.get().toInt() and 0xFF
        if (peerLen <= 0 || peerLen > 64 || buf.remaining() != peerLen) return null
        val peerBytes = ByteArray(peerLen)
        buf.get(peerBytes)
        val peerStr = String(peerBytes, StandardCharsets.US_ASCII)
        if (!isSafePeerId(peerStr)) return null
        return AuthenticatedUdpDiscoveryPacket(
            isProbe = isProbe,
            epochMinute = epochMinute,
            authTag = authTag,
            peerId = peerStr,
            wsPort = wsPort,
        )
    }

    fun verifyAuthenticatedUdpDiscoveryPacket(
        packet: AuthenticatedUdpDiscoveryPacket,
        discoveryKey: ByteArray?,
        nowMs: Long = System.currentTimeMillis(),
    ): Boolean {
        if (discoveryKey == null || discoveryKey.isEmpty()) return false
        if (packet.authTag.size != UDP_AUTH_TAG_BYTES) return false
        val currentBucket = nowMs / UDP_EPOCH_BUCKET_MS
        if (abs(packet.epochMinute - currentBucket) > UDP_EPOCH_SKEW_BUCKETS) return false
        val expected = try {
            computeUdpDiscoveryTag16(
                discoveryKey = discoveryKey,
                isProbe = packet.isProbe,
                epochMinute = packet.epochMinute,
                peerId = packet.peerId,
                wsPort = packet.wsPort,
            )
        } catch (_: Throwable) {
            return false
        }
        return MessageDigest.isEqual(expected, packet.authTag)
    }

    fun isLikelyEmulatorNat(localIps: List<String>, gateway: String?): Boolean {
        val cleanGw = gateway?.trim().orEmpty()
        val hasEmulatorIp = localIps.any { ip ->
            ip == "10.0.2.15" || ip == "10.0.2.16"
        }
        if (hasEmulatorIp && (cleanGw == "10.0.2.2" || cleanGw.isEmpty())) {
            return true
        }
        return cleanGw == "10.0.2.2" && localIps.isNotEmpty() && localIps.all { it.startsWith("10.0.2.") }
    }
}

/**
 * V11.0 Android 原生局域网毫秒级实时传输引擎。
 *
 * 架构与安全设计：
 * - 单人未配对态构造即静默，物理 0 字节外联；仅在显式调用 `startServer` / `startDiscovery` / `connectToPeer` 时启用网络；
 * - 使用 Android `NsdManager` 自动广播与发现同 Wi-Fi / 热点下的伴侣设备（`_withyousync._tcp.`）；
 * - 使用纯 JDK `ServerSocket` / `Socket` 运行 RFC 6455 WebSocket 密文帧收发与 `WYL1` 断点续传分片流，
 *   不走明文 `HttpURLConnection`，100% 满足 `android:usesCleartextTraffic="false"`；
 * - 所有目标连接地址与 NSD 解析结果均经 [LanSyncProtocolSpec.isAllowedLanAddress] 严格白名单过滤，杜绝 SSRF；
 * - 所有异常与超时均有界防护，资源优雅释放，精准统计发送/接收字节并回调 [onTraffic]。
 */
class LanSyncServerController(
    context: Context,
    private val onTraffic: (sent: Long, received: Long) -> Unit,
    private val onInboundFrame: (peerId: String, bytes: ByteArray) -> Unit,
) : Closeable {

    class UnverifiedSpaceUnboundException(
        val spaceIdHash: String,
        message: String = "Unverified 410 SPACE_UNBOUND rejected",
    ) : IOException(message)

    /** 客户端 WS 握手被对端合法认证返回 403 `CLOCK_SKEW` 且无法自动校准时抛出的结构化异常（继承 SecurityException 保持兼容）。 */
    class ClockSkewAuthException(
        val host: String,
        val port: Int,
        val authError: String = LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW,
        val serverTsMs: Long? = null,
        val localTsMs: Long = System.currentTimeMillis(),
        message: String = "Invalid RFC 6455 server handshake response (HTTP 403, $authError)",
    ) : SecurityException(message)

    data class DiscoveredPeer(
        val serviceName: String,
        val host: String,
        val port: Int,
        val peerId: String,
        val discoveredAtMs: Long,
    )

    data class LanServerStatus(
        val running: Boolean,
        val boundHost: String?,
        val port: Int,
        val serviceName: String?,
        val connectedPeers: List<String>,
        val discoveredPeers: List<DiscoveredPeer>,
        val totalSentBytes: Long,
        val totalReceivedBytes: Long,
    )

    data class LocalLanDiagnostics(
        val host: String?,
        val port: Int,
        val serverRunning: Boolean,
        val gateway: String?,
        val allLanIps: List<String>,
        val isLikelyEmulatorNat: Boolean,
    )

    private class PeerSession(
        val sessionKey: String,
        val peerId: String,
        val remoteHost: String,
        val spaceIdHash: String,
        val socket: Socket,
        val output: OutputStream,
        val isClientRole: Boolean,
        val authenticated: Boolean = false,
        val connectedAtMs: Long = System.currentTimeMillis(),
    ) {
        val writeLock = Any()
        val closing = AtomicBoolean(false)
        val closed = AtomicBoolean(false)
        val lastActiveAtMs = AtomicLong(connectedAtMs)

        fun touch() {
            lastActiveAtMs.set(System.currentTimeMillis())
        }

        fun isAlive(): Boolean = !closed.get() && !closing.get() && !socket.isClosed

        fun closeQuietly() {
            closing.set(true)
            if (closed.compareAndSet(false, true)) {
                runCatching { socket.close() }
            }
        }
    }

    private val appContext: Context = context.applicationContext
    private val secureRandom = SecureRandom()

    private val running = AtomicBoolean(false)
    private val closed = AtomicBoolean(false)
    private val discovering = AtomicBoolean(false)
    private val totalSentBytes = AtomicLong(0L)
    private val totalReceivedBytes = AtomicLong(0L)
    private val preAuthConnections = AtomicInteger(0)
    private val nsdResolveInFlight = AtomicInteger(0)
    private val sessionSeq = AtomicLong(0L)

    @Volatile
    private var serverSocket: ServerSocket? = null

    @Volatile
    private var localPeerId: String = "local"

    @Volatile
    private var expectedSpaceIdHash: String = ""

    @Volatile
    private var expectedPairingToken: String = ""

    @Volatile
    private var boundHost: String? = null

    @Volatile
    private var boundPort: Int = 0

    @Volatile
    private var registeredServiceName: String? = null

    @Volatile
    private var nsdRegistrationListener: NsdManager.RegistrationListener? = null

    @Volatile
    private var nsdDiscoveryListener: NsdManager.DiscoveryListener? = null

    @Volatile
    private var multicastLock: WifiManager.MulticastLock? = null

    @Volatile
    private var udpSocket: DatagramSocket? = null

    @Volatile
    private var networkActiveListenerProxy: Any? = null

    @Volatile
    private var gatewayFallbackUnbindKey: ByteArray? = null

    @Volatile
    private var expectedLanAuthKey: ByteArray? = null

    @Volatile
    private var expectedLanDiscoveryKey: ByteArray? = null

    private val udpDiscoveryRunning = AtomicBoolean(false)
    private val udpDiscoveryGen = AtomicLong(0L)
    private val networkWatcherRunning = AtomicBoolean(false)
    private val networkWatcherGen = AtomicLong(0L)
    private val rescanNonce = AtomicInteger(0)
    private val lastGatewayDirectProbeMs = AtomicLong(0L)
    private val discoveryStartedAtMs = AtomicLong(0L)
    @Volatile
    private var authenticatedClockOffsetMs: Long = 0L

    @Volatile
    private var onPeerDiscoveredListener: ((DiscoveredPeer) -> Unit)? = null

    @Volatile
    private var onBlobChunkReceivedListener: ((peerId: String, chunk: LanSyncProtocolSpec.BlobChunkPacket) -> Unit)? = null

    @Volatile
    private var onSpaceUnboundListener: ((host: String, port: Int, spaceIdHash: String, statusCode: Int) -> Unit)? = null

    @Volatile
    private var onPeerConnectedListener: ((peerId: String, remoteHost: String, isInbound: Boolean) -> Unit)? = null

    @Volatile
    private var onPeerDisconnectedListener: ((peerId: String) -> Unit)? = null

    @Volatile
    private var onServerStoppedListener: ((reason: String, disconnectedPeers: List<String>) -> Unit)? = null

    @Volatile
    private var onLocalNetworkChangedListener: ((LocalLanDiagnostics) -> Unit)? = null

    @Volatile
    private var onAuthDiagnosticListener: ((code: String, host: String, port: Int, details: Map<String, Any?>) -> Unit)? = null

    private val nsdResolveLock = Any()
    private val lifecycleLock = Any()
    private val unboundLock = Any()
    private val ackOffsetsLock = Any()
    private val discoveredPeersLock = Any()
    private val udpRateLimitLock = Any()

    private class UdpPeerRateBucket(
        var windowStartMs: Long,
        var packetCount: Int,
        var lastPongAtMs: Long,
    )

    // Key 为 "$peerId#in#$connId" 或 "$peerId#out#$connId"，防双端互连互踢及未验证重复 peerId 顶替真伴侣
    private val sessions = ConcurrentHashMap<String, PeerSession>()
    private val pendingNsdResolves = ConcurrentHashMap.newKeySet<String>()

    private val seenAuthNonces = object : LinkedHashMap<String, Long>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Long>?): Boolean =
            size > LanSyncProtocolSpec.MAX_SEEN_AUTH_NONCES
    }

    private val udpRateLimitByIp = object : LinkedHashMap<String, UdpPeerRateBucket>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, UdpPeerRateBucket>?): Boolean =
            size > MAX_UDP_RATE_LIMIT_IPS
    }

    private val discoveredPeers = object : LinkedHashMap<String, DiscoveredPeer>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, DiscoveredPeer>?): Boolean =
            size > MAX_DISCOVERED_PEERS
    }

    private val lastAckedOffsets = object : LinkedHashMap<String, Long>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Long>?): Boolean =
            size > MAX_ACKED_OFFSETS
    }

    private val unboundTombstones = object : LinkedHashMap<String, ByteArray?>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ByteArray?>?): Boolean {
            if (size > LanSyncProtocolSpec.MAX_UNBOUND_TOMBSTONES) {
                eldest?.value?.let { Arrays.fill(it, 0.toByte()) }
                return true
            }
            return false
        }
    }

    private val threadSeq = AtomicInteger(0)
    private val daemonLoopSeq = AtomicInteger(0)
    // 独立常驻后台循环执行器（专供 acceptLoop / udpReceiveLoop / udpBeaconLoop / networkWatchLoop），与连接读写 ioExecutor 严格物理隔离
    private val daemonLoopExecutor: ThreadPoolExecutor = ThreadPoolExecutor(
        DAEMON_LOOP_POOL_SIZE,
        DAEMON_LOOP_POOL_SIZE,
        IO_KEEP_ALIVE_SECONDS,
        TimeUnit.SECONDS,
        ArrayBlockingQueue(16),
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-lan-loop-${daemonLoopSeq.incrementAndGet()}").apply {
                isDaemon = true
            }
        },
        ThreadPoolExecutor.AbortPolicy(),
    ).apply {
        allowCoreThreadTimeOut(true)
    }

    private val ioExecutor: ThreadPoolExecutor = ThreadPoolExecutor(
        IO_CORE_POOL_SIZE,
        IO_MAX_POOL_SIZE,
        IO_KEEP_ALIVE_SECONDS,
        TimeUnit.SECONDS,
        ArrayBlockingQueue(IO_QUEUE_CAPACITY),
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-lan-${threadSeq.incrementAndGet()}").apply {
                isDaemon = true
            }
        },
        ThreadPoolExecutor.AbortPolicy(),
    ).apply {
        allowCoreThreadTimeOut(true)
    }

    fun setOnPeerDiscoveredListener(listener: ((DiscoveredPeer) -> Unit)?) {
        onPeerDiscoveredListener = listener
    }

    fun setOnBlobChunkReceivedListener(
        listener: ((peerId: String, chunk: LanSyncProtocolSpec.BlobChunkPacket) -> Unit)?,
    ) {
        onBlobChunkReceivedListener = listener
    }

    fun setOnSpaceUnboundListener(
        listener: ((host: String, port: Int, spaceIdHash: String, statusCode: Int) -> Unit)?,
    ) {
        onSpaceUnboundListener = listener
    }

    fun setOnPeerConnectedListener(
        listener: ((peerId: String, remoteHost: String, isInbound: Boolean) -> Unit)?,
    ) {
        onPeerConnectedListener = listener
    }

    fun setOnPeerDisconnectedListener(listener: ((peerId: String) -> Unit)?) {
        onPeerDisconnectedListener = listener
    }

    fun setOnServerStoppedListener(
        listener: ((reason: String, disconnectedPeers: List<String>) -> Unit)?,
    ) {
        onServerStoppedListener = listener
    }

    fun setOnLocalNetworkChangedListener(
        listener: ((LocalLanDiagnostics) -> Unit)?,
    ) {
        onLocalNetworkChangedListener = listener
    }

    fun setOnAuthDiagnosticListener(
        listener: ((code: String, host: String, port: Int, details: Map<String, Any?>) -> Unit)?,
    ) {
        onAuthDiagnosticListener = listener
    }

    /**
     * 注册已解绑旧空间的哈希墓碑及可选认证密钥（有界 LRU 上限 256）。
     * 命中入站握手时返回 `410 Gone + X-WithYou-Status: SPACE_UNBOUND`（若已登记 `unbindKey` 则附带 HMAC 证明头），
     * 并在登记时立即关闭匹配该空间的活跃会话。
     */
    fun registerUnboundSpaceHash(
        spaceIdHash: String,
        unbindKey: ByteArray? = null,
    ): Boolean {
        val clean = spaceIdHash.trim()
        if (!LanSyncProtocolSpec.isSafeProtocolId(clean)) return false
        val keyCopy = unbindKey?.takeIf { it.isNotEmpty() }?.copyOf()
        synchronized(unboundLock) {
            val previousKey = unboundTombstones[clean]
            if (keyCopy != null) {
                previousKey?.let { Arrays.fill(it, 0.toByte()) }
                unboundTombstones[clean] = keyCopy
            } else if (!unboundTombstones.containsKey(clean)) {
                unboundTombstones[clean] = null
            } else {
                // 刷新 LRU 热度并保留既有非空 unbindKey
                unboundTombstones[clean] = previousKey
            }
        }
        val evictExpected = synchronized(lifecycleLock) {
            if (constantTimeAsciiEquals(expectedSpaceIdHash, clean)) {
                expectedSpaceIdHash = ""
                expectedPairingToken = ""
                replaceGatewayFallbackUnbindKeyLocked(null)
                replaceLanAuthKeyLocked(null)
                replaceLanDiscoveryKeyLocked(null)
                seenAuthNonces.clear()
                true
            } else {
                false
            }
        }
        val toClose = ArrayList<PeerSession>()
        for (session in sessions.values) {
            if (evictExpected || constantTimeAsciiEquals(session.spaceIdHash, clean)) {
                toClose.add(session)
            }
        }
        for (session in toClose) {
            removeAndGracefullyCloseForUnbind(session)
        }
        return true
    }

    fun setUnboundSpaceHashes(hashes: Collection<String>) {
        val preservedKeys = HashMap<String, ByteArray>()
        val activeTombstones = HashSet<String>()
        synchronized(unboundLock) {
            for ((k, v) in unboundTombstones) {
                if (v != null && v.isNotEmpty()) {
                    preservedKeys[k] = v.copyOf()
                }
            }
            clearUnboundTombstonesLocked()
            for (raw in hashes) {
                val clean = raw.trim()
                if (!LanSyncProtocolSpec.isSafeProtocolId(clean)) continue
                val existingKey = preservedKeys.remove(clean)
                unboundTombstones[clean] = existingKey
                activeTombstones.add(clean)
            }
        }
        for (leftover in preservedKeys.values) {
            Arrays.fill(leftover, 0.toByte())
        }
        if (activeTombstones.isNotEmpty()) {
            evictSessionsMatchingTombstones(activeTombstones)
        }
    }

    fun setUnboundSpaceTombstones(tombstones: Map<String, ByteArray?>) {
        val activeTombstones = HashSet<String>()
        val preservedKeys = HashMap<String, ByteArray>()
        synchronized(unboundLock) {
            for ((k, v) in unboundTombstones) {
                if (v != null && v.isNotEmpty()) {
                    preservedKeys[k] = v.copyOf()
                }
            }
            clearUnboundTombstonesLocked()
            for ((rawHash, rawKey) in tombstones) {
                val clean = rawHash.trim()
                if (!LanSyncProtocolSpec.isSafeProtocolId(clean)) continue
                val existingPreserved = preservedKeys.remove(clean)
                val effectiveKey = rawKey?.takeIf { it.isNotEmpty() }?.copyOf() ?: existingPreserved
                if (effectiveKey !== existingPreserved && existingPreserved != null) {
                    Arrays.fill(existingPreserved, 0.toByte())
                }
                unboundTombstones[clean] = effectiveKey
                activeTombstones.add(clean)
            }
        }
        for (leftover in preservedKeys.values) {
            Arrays.fill(leftover, 0.toByte())
        }
        if (activeTombstones.isNotEmpty()) {
            evictSessionsMatchingTombstones(activeTombstones)
        }
    }

    private fun evictSessionsMatchingTombstones(tombstoneHashes: Set<String>) {
        if (tombstoneHashes.isEmpty()) return
        val evictExpected = synchronized(lifecycleLock) {
            val currentExpected = expectedSpaceIdHash
            if (currentExpected.isNotEmpty() &&
                tombstoneHashes.any { constantTimeAsciiEquals(currentExpected, it) }
            ) {
                expectedSpaceIdHash = ""
                expectedPairingToken = ""
                authenticatedClockOffsetMs = 0L
                replaceGatewayFallbackUnbindKeyLocked(null)
                replaceLanAuthKeyLocked(null)
                replaceLanDiscoveryKeyLocked(null)
                seenAuthNonces.clear()
                true
            } else {
                false
            }
        }
        val toClose = ArrayList<PeerSession>()
        for (session in sessions.values) {
            if (evictExpected ||
                (session.spaceIdHash.isNotEmpty() &&
                    tombstoneHashes.any { constantTimeAsciiEquals(session.spaceIdHash, it) })
            ) {
                toClose.add(session)
            }
        }
        for (session in toClose) {
            removeAndGracefullyCloseForUnbind(session)
        }
    }

    fun isUnboundSpaceHash(spaceHash: String): Boolean {
        val clean = spaceHash.trim()
        if (clean.isEmpty()) return false
        val snapshot = getUnboundSpaceHashesSnapshot()
        return LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(
            expectedSpaceIdHash = "__never_match__",
            actualSpaceIdHash = clean,
            unboundSpaceHashes = snapshot,
        ) == LanSyncProtocolSpec.HandshakeAuthDecision.SPACE_UNBOUND_410
    }

    fun getUnboundSpaceHashesSnapshot(): Set<String> = synchronized(unboundLock) {
        HashSet(unboundTombstones.keys)
    }

    /**
     * 启动本地 RFC 6455 WebSocket 服务端，并按需通过 NSD 广播 `_withyousync._tcp.` 服务。
     * 返回实际绑定的本地监听端口。
     */
    @Throws(IOException::class)
    fun startServer(
        localPeerId: String,
        preferredPort: Int = 0,
        advertiseNsd: Boolean = true,
        expectedSpaceIdHash: String = "",
        expectedPairingToken: String = "",
        gatewayUnbindKey: ByteArray? = null,
        lanAuthKey: ByteArray? = null,
        lanDiscoveryKey: ByteArray? = null,
    ): Int {
        require(LanSyncProtocolSpec.isSafePeerId(localPeerId)) { "Unsafe localPeerId: $localPeerId" }
        require(preferredPort == 0 || preferredPort in 1024..65535) {
            "preferredPort must be 0 or in 1024..65535"
        }
        val cleanSpaceHash = expectedSpaceIdHash.trim()
        if (cleanSpaceHash.isNotEmpty()) {
            require(LanSyncProtocolSpec.isSafeProtocolId(cleanSpaceHash)) { "Unsafe expectedSpaceIdHash" }
        }
        val cleanPairingToken = expectedPairingToken.trim()
        if (cleanPairingToken.isNotEmpty()) {
            require(LanSyncProtocolSpec.isSafeProtocolId(cleanPairingToken)) { "Unsafe expectedPairingToken" }
        }

        val staleSessionsToKick = ArrayList<PeerSession>()
        var shouldSendProbeBurstAfterHotUpdate = false
        val resultPort: Int = synchronized(lifecycleLock) {
            if (closed.get()) {
                throw IOException("LanSyncServerController has been closed")
            }
            val prevAuthKeyCopy = expectedLanAuthKey?.copyOf()
            val hadLanAuthKey = prevAuthKeyCopy != null && prevAuthKeyCopy.isNotEmpty()
            val hasNewLanAuthKey = lanAuthKey != null && lanAuthKey.isNotEmpty()
            val authKeyUpgraded = !hadLanAuthKey && hasNewLanAuthKey
            val authKeyRotated = hadLanAuthKey && hasNewLanAuthKey &&
                !MessageDigest.isEqual(prevAuthKeyCopy, lanAuthKey)
            prevAuthKeyCopy?.let { Arrays.fill(it, 0.toByte()) }

            replaceGatewayFallbackUnbindKeyLocked(gatewayUnbindKey)
            replaceLanAuthKeyLocked(lanAuthKey)
            replaceLanDiscoveryKeyLocked(lanDiscoveryKey)
            if (running.get()) {
                val prevSpaceHash = this.expectedSpaceIdHash
                val prevPeerId = this.localPeerId
                val prevBoundHost = this.boundHost
                this.localPeerId = localPeerId
                this.expectedSpaceIdHash = cleanSpaceHash
                this.expectedPairingToken = cleanPairingToken
                val refreshedHost = findLocalLanIpAddress()
                this.boundHost = refreshedHost
                val spaceChanged = prevSpaceHash != cleanSpaceHash
                if (spaceChanged) {
                    authenticatedClockOffsetMs = 0L
                }
                if (spaceChanged || authKeyUpgraded || authKeyRotated) {
                    seenAuthNonces.clear()
                    for (session in sessions.values) {
                        val kickForSpace = spaceChanged && !constantTimeAsciiEquals(session.spaceIdHash, cleanSpaceHash)
                        val kickForAuthUpgrade = hasNewLanAuthKey && !session.authenticated
                        val kickForAuthRotation = authKeyRotated
                        if (kickForSpace || kickForAuthUpgrade || kickForAuthRotation) {
                            staleSessionsToKick.add(session)
                        }
                    }
                }
                pruneStaleDiscoveredPeersNow()
                if (advertiseNsd &&
                    (nsdRegistrationListener == null || prevPeerId != localPeerId || prevBoundHost != refreshedHost)
                ) {
                    unregisterNsdServiceSafe()
                    registerNsdServiceSafe(localPeerId, boundPort)
                }
                if (discovering.get() && cleanSpaceHash.isNotEmpty()) {
                    if (startUdpDiscoveryLocked()) {
                        shouldSendProbeBurstAfterHotUpdate = true
                    }
                }
                startNetworkWatcherLocked()
                boundPort
            } else {
                this.localPeerId = localPeerId
                this.expectedSpaceIdHash = cleanSpaceHash
                this.expectedPairingToken = cleanPairingToken
                authenticatedClockOffsetMs = 0L
                seenAuthNonces.clear()
                var createdSocket: ServerSocket? = null
                try {
                    val detectedLanIp = findLocalLanIpAddress()
                    val socket = ServerSocket().apply {
                        reuseAddress = true
                        soTimeout = ACCEPT_POLL_TIMEOUT_MS
                    }
                    createdSocket = socket
                    // 永远绑定通配 0.0.0.0（覆盖 Wi-Fi + 手机热点 AP + 桥接网卡，入站仍有私网白名单与空间哈希强鉴权）
                    // preferredPort == 0 时优先尝试固定默认端口 48720，冲突时平滑回退随机端口 0。
                    if (preferredPort == 0) {
                        try {
                            socket.bind(InetSocketAddress(LanSyncProtocolSpec.DEFAULT_LAN_PORT))
                        } catch (_: IOException) {
                            socket.bind(InetSocketAddress(0))
                        }
                    } else {
                        socket.bind(InetSocketAddress(preferredPort))
                    }
                    serverSocket = socket
                    boundHost = detectedLanIp
                    boundPort = socket.localPort
                    running.set(true)

                    if (!executeDaemonLoopSafely { acceptLoop(socket) }) {
                        throw IOException("Failed to schedule LAN acceptLoop on bounded daemon loop executor")
                    }
                    if (advertiseNsd) {
                        registerNsdServiceSafe(localPeerId, boundPort)
                    }
                    startNetworkWatcherLocked()
                    boundPort
                } catch (t: Throwable) {
                    running.set(false)
                    networkWatcherRunning.set(false)
                    serverSocket = null
                    boundHost = null
                    boundPort = 0
                    unregisterNsdServiceSafe()
                    runCatching { createdSocket?.close() }
                    if (t is IOException) throw t
                    throw IOException("Failed to start LAN server: ${t.message}", t)
                }
            }
        }
        for (stale in staleSessionsToKick) {
            removeAndNotifyDisconnect(stale)
        }
        if (shouldSendProbeBurstAfterHotUpdate) {
            executeIoSafely { sendUdpProbeBurstOnce() }
        }
        return resultPort
    }

    /** 开启同局域网 `_withyousync._tcp.` NSD + 受控 UDP 48721 广播/默认网关单播双引擎设备发现。 */
    fun startDiscovery(onDiscovered: ((DiscoveredPeer) -> Unit)? = null): Boolean {
        if (onDiscovered != null) {
            onPeerDiscoveredListener = onDiscovered
        }
        synchronized(lifecycleLock) {
            if (closed.get()) return false
            val alreadyDiscovering = discovering.get()
            discovering.set(true)
            discoveryStartedAtMs.set(System.currentTimeMillis())
            acquireMulticastLockSafe()
            registerNetworkChangeMonitorSafe()

            val udpActive = startUdpDiscoveryLocked()
            val nsdActive = if (nsdDiscoveryListener != null) {
                true
            } else {
                startNsdDiscoveryLocked()
            }

            if (alreadyDiscovering) {
                triggerRescanLocked()
                return nsdActive || udpActive
            }
            if (!nsdActive && !udpActive) {
                discovering.set(false)
                unregisterNetworkChangeMonitorSafe()
                releaseMulticastLockSafe()
                return false
            }
            return true
        }
    }

    /** 主动触发一次切网/手动立即重扫：立刻广播 UDP Probe + 向热点默认网关发单播 Probe，并按需拉起 NSD。 */
    fun triggerRescan(): Boolean {
        synchronized(lifecycleLock) {
            if (closed.get() || !running.get()) return false
            if (!discovering.get()) {
                return startDiscovery()
            }
            return triggerRescanLocked()
        }
    }

    private fun triggerRescanLocked(): Boolean {
        discoveryStartedAtMs.set(System.currentTimeMillis())
        rescanNonce.incrementAndGet()
        boundHost = findLocalLanIpAddress()
        pruneStaleDiscoveredPeersNow()
        if (nsdDiscoveryListener == null) {
            startNsdDiscoveryLocked()
        }
        val udpOk = startUdpDiscoveryLocked()
        if (udpOk) {
            executeIoSafely { sendUdpProbeBurstOnce() }
        }
        return udpOk || nsdDiscoveryListener != null
    }

    private fun startNsdDiscoveryLocked(): Boolean {
        val nsd = getNsdManagerOrNull() ?: return false
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {
                // NSD 发现已就绪；实际发现总开关由 discovering 维护（与 UDP 双引擎解耦）
            }

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (!discovering.get() || closed.get()) return
                val type = serviceInfo.serviceType ?: return
                if (!type.contains("_withyousync._tcp")) return
                val name = serviceInfo.serviceName ?: return
                if (name == registeredServiceName) return
                resolveDiscoveredServiceAsync(nsd, serviceInfo)
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                val name = serviceInfo.serviceName ?: return
                pendingNsdResolves.remove(name)
                synchronized(discoveredPeersLock) {
                    discoveredPeers.remove(name)
                }
            }

            override fun onDiscoveryStopped(serviceType: String) {
                synchronized(lifecycleLock) {
                    if (nsdDiscoveryListener === this) {
                        nsdDiscoveryListener = null
                    }
                }
            }

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                synchronized(lifecycleLock) {
                    if (nsdDiscoveryListener === this) {
                        nsdDiscoveryListener = null
                    }
                }
                runCatching { nsd.stopServiceDiscovery(this) }
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                synchronized(lifecycleLock) {
                    if (nsdDiscoveryListener === this) {
                        nsdDiscoveryListener = null
                    }
                }
            }
        }
        return try {
            nsdDiscoveryListener = listener
            nsd.discoverServices(
                LanSyncProtocolSpec.SERVICE_TYPE,
                NsdManager.PROTOCOL_DNS_SD,
                listener,
            )
            true
        } catch (t: Throwable) {
            Log.w(TAG, "NSD startDiscovery failed (falling back to UDP discovery): ${t.javaClass.simpleName}")
            nsdDiscoveryListener = null
            false
        }
    }

    fun stopDiscovery() {
        synchronized(lifecycleLock) {
            stopDiscoveryLocked()
        }
    }

    private fun stopDiscoveryLocked() {
        discovering.set(false)
        stopUdpDiscoveryLocked()
        unregisterNetworkChangeMonitorSafe()
        val listener = nsdDiscoveryListener
        nsdDiscoveryListener = null
        if (listener != null) {
            runCatching { getNsdManagerOrNull()?.stopServiceDiscovery(listener) }
        }
        releaseMulticastLockSafe()
    }

    /**
     * 主动发起局域网 RFC 6455 WebSocket 直连。
     * - 严格拦截公网 IP、环回地址、云元数据与非 IP 域名（防 SSRF）；
     * - 收到 `410 SPACE_UNBOUND` 时必须用 `unbindKey` 对 `X-WithYou-Unbind-Proof` 执行常时 HMAC 验签，
     *   仅验签通过才触发 [onSpaceUnboundListener] 并抛出 [LanSyncProtocolSpec.SpaceUnboundException]；
     *   未认证或验签失败一律抛出 [UnverifiedSpaceUnboundException] 断连。
     */
    @Throws(IOException::class)
    fun connectToPeer(
        host: String,
        port: Int,
        localPeerId: String,
        remotePeerIdHint: String? = null,
        spaceIdHash: String = "",
        unbindKey: ByteArray? = null,
        pairingToken: String = "",
        lanAuthKey: ByteArray? = null,
    ): String {
        if (closed.get()) {
            throw IOException("LanSyncServerController has been closed")
        }
        if (!LanSyncProtocolSpec.isAllowedLanAddress(host)) {
            throw SecurityException("Blocked non-LAN target host: $host")
        }
        require(port in 1024..65535) { "LAN peer port out of range: $port" }
        require(LanSyncProtocolSpec.isSafePeerId(localPeerId)) { "Unsafe localPeerId" }
        if (remotePeerIdHint != null) {
            require(LanSyncProtocolSpec.isSafePeerId(remotePeerIdHint)) { "Unsafe remotePeerIdHint" }
        }
        val cleanPairingToken = pairingToken.trim()
        if (cleanPairingToken.isNotEmpty()) {
            require(LanSyncProtocolSpec.isSafeProtocolId(cleanPairingToken)) { "Unsafe pairingToken" }
        }

        val cleanHost = host.trim().removePrefix("[").removeSuffix("]")
        val currentBoundPort = boundPort
        if (running.get() &&
            currentBoundPort in 1024..65535 &&
            port == currentBoundPort &&
            isSelfLocalAddress(cleanHost)
        ) {
            throw IllegalArgumentException("Blocked self-connection to local LAN server ($cleanHost:$port)")
        }

        val effectiveAuthKey = lanAuthKey?.takeIf { it.isNotEmpty() }
        val cleanSpaceHash = spaceIdHash.trim()
        val initialClockOffset = if (effectiveAuthKey != null && cleanSpaceHash.isNotEmpty()) {
            authenticatedClockOffsetMs
        } else {
            0L
        }
        return connectToPeerAttempt(
            cleanHost = cleanHost,
            port = port,
            localPeerId = localPeerId,
            remotePeerIdHint = remotePeerIdHint,
            cleanSpaceHash = cleanSpaceHash,
            unbindKey = unbindKey,
            cleanPairingToken = cleanPairingToken,
            effectiveAuthKey = effectiveAuthKey,
            clockOffsetMs = initialClockOffset,
            allowClockSkewRetry = true,
        )
    }

    @Throws(IOException::class)
    private fun connectToPeerAttempt(
        cleanHost: String,
        port: Int,
        localPeerId: String,
        remotePeerIdHint: String?,
        cleanSpaceHash: String,
        unbindKey: ByteArray?,
        cleanPairingToken: String,
        effectiveAuthKey: ByteArray?,
        clockOffsetMs: Long,
        allowClockSkewRetry: Boolean,
    ): String {
        val hostHeader = if (cleanHost.contains(':')) "[$cleanHost]:$port" else "$cleanHost:$port"
        val socket = openConnectedLanSocket(cleanHost, port)
        var registeredSession: PeerSession? = null
        var retryWithClockOffsetMs: Long? = null
        try {
            val handshakeDeadlineNanos = System.nanoTime() + HANDSHAKE_TIMEOUT_MS * 1_000_000L
            socket.soTimeout = HANDSHAKE_TIMEOUT_MS

            val clientKey = LanSyncProtocolSpec.generateWebSocketClientKey(secureRandom)
            var authTsMs = 0L
            var authNonce = ""
            var authMac = ""
            if (effectiveAuthKey != null && cleanSpaceHash.isNotEmpty()) {
                authTsMs = (System.currentTimeMillis() + clockOffsetMs).coerceAtLeast(1L)
                authNonce = LanSyncProtocolSpec.generateAuthNonceHex(secureRandom)
                authMac = LanSyncProtocolSpec.computeClientHandshakeMacHex(
                    lanAuthKey = effectiveAuthKey,
                    spaceIdHash = cleanSpaceHash,
                    peerId = localPeerId,
                    clientKey = clientKey,
                    authTsMs = authTsMs,
                    authNonce = authNonce,
                )
            }
            val requestText = LanSyncProtocolSpec.buildClientHandshakeRequest(
                hostHeader = hostHeader,
                path = "/sync/v1",
                clientKey = clientKey,
                peerId = localPeerId,
                spaceIdHash = cleanSpaceHash,
                pairingToken = cleanPairingToken,
                authTsMs = authTsMs,
                authNonce = authNonce,
                authMac = authMac,
            )
            val requestBytes = requestText.toByteArray(StandardCharsets.US_ASCII)
            val output = socket.getOutputStream()
            output.write(requestBytes)
            output.flush()
            recordTraffic(sent = requestBytes.size.toLong(), received = 0L)

            val bufferedInput = BufferedInputStream(socket.getInputStream(), IO_BUFFER_BYTES)
            val responseHeaderBytes = readHttpHeaderBlock(bufferedInput, socket, handshakeDeadlineNanos)
            recordTraffic(sent = 0L, received = responseHeaderBytes.size.toLong())
            val responseHeaders = String(responseHeaderBytes, StandardCharsets.US_ASCII)
            val responseStatus = LanSyncProtocolSpec.parseServerHandshakeResponse(responseHeaders, clientKey)
            if (responseStatus.spaceUnbound) {
                val proofVerified = LanSyncProtocolSpec.verifyUnbindProof(
                    unbindKey = unbindKey,
                    spaceIdHash = cleanSpaceHash,
                    clientSecWebSocketKey = clientKey,
                    proofHeader = responseStatus.unbindProof,
                )
                if (proofVerified) {
                    runCatching {
                        onSpaceUnboundListener?.invoke(cleanHost, port, cleanSpaceHash, responseStatus.statusCode)
                    }
                    throw LanSyncProtocolSpec.SpaceUnboundException(
                        host = cleanHost,
                        port = port,
                        spaceIdHash = cleanSpaceHash,
                        statusCode = responseStatus.statusCode,
                    )
                } else {
                    Log.w(TAG, "Rejected unverified 410 SPACE_UNBOUND handshake response on port $port")
                    throw UnverifiedSpaceUnboundException(cleanSpaceHash)
                }
            }
            if (!responseStatus.accepted) {
                if (responseStatus.statusCode == LanSyncProtocolSpec.HTTP_STATUS_FORBIDDEN &&
                    responseStatus.authError == LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW
                ) {
                    val localNowMs = System.currentTimeMillis()
                    val serverTsMs = responseStatus.serverTsMs
                    if (allowClockSkewRetry &&
                        effectiveAuthKey != null &&
                        cleanSpaceHash.isNotEmpty() &&
                        serverTsMs != null &&
                        responseStatus.serverPeerId.isNotEmpty() &&
                        abs(serverTsMs - localNowMs) <= LanSyncProtocolSpec.MAX_AUTHENTICATED_CLOCK_OFFSET_MS &&
                        LanSyncProtocolSpec.verifyClockSkewServerMac(
                            lanAuthKey = effectiveAuthKey,
                            spaceIdHash = cleanSpaceHash,
                            serverPeerId = responseStatus.serverPeerId,
                            clientPeerId = localPeerId,
                            clientKey = clientKey,
                            authTsMs = authTsMs,
                            authNonce = authNonce,
                            serverTsMs = serverTsMs,
                            actualServerMacHex = responseStatus.serverMac,
                        )
                    ) {
                        val calibratedOffset = serverTsMs - localNowMs
                        authenticatedClockOffsetMs = calibratedOffset
                        retryWithClockOffsetMs = calibratedOffset
                    } else {
                        throw ClockSkewAuthException(
                            host = cleanHost,
                            port = port,
                            authError = LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW,
                            serverTsMs = serverTsMs,
                            localTsMs = localNowMs,
                        )
                    }
                } else {
                    val errSuffix = responseStatus.authError?.let { ", $it" }.orEmpty()
                    throw SecurityException(
                        "Invalid RFC 6455 server handshake response (HTTP ${responseStatus.statusCode}$errSuffix)",
                    )
                }
            }

            if (retryWithClockOffsetMs != null) {
                runCatching { socket.close() }
                return connectToPeerAttempt(
                    cleanHost = cleanHost,
                    port = port,
                    localPeerId = localPeerId,
                    remotePeerIdHint = remotePeerIdHint,
                    cleanSpaceHash = cleanSpaceHash,
                    unbindKey = unbindKey,
                    cleanPairingToken = cleanPairingToken,
                    effectiveAuthKey = effectiveAuthKey,
                    clockOffsetMs = retryWithClockOffsetMs,
                    allowClockSkewRetry = false,
                )
            }

            if (effectiveAuthKey != null && cleanSpaceHash.isNotEmpty()) {
                val serverMacValid = LanSyncProtocolSpec.verifyServerHandshakeMac(
                    lanAuthKey = effectiveAuthKey,
                    spaceIdHash = cleanSpaceHash,
                    serverPeerId = responseStatus.serverPeerId,
                    clientPeerId = localPeerId,
                    clientKey = clientKey,
                    authTsMs = authTsMs,
                    authNonce = authNonce,
                    actualServerMacHex = responseStatus.serverMac,
                )
                if (!serverMacValid) {
                    throw SecurityException("LAN server failed mutual challenge-response authentication")
                }
            }

            val peerId = responseStatus.serverPeerId.takeIf { it.isNotEmpty() }
                ?: extractPeerIdFromHeaders(responseHeaders)
                ?: remotePeerIdHint
                ?: "lan_${cleanHost.replace(':', '_').replace('.', '_')}_$port"
            val safePeerId = if (LanSyncProtocolSpec.isSafePeerId(peerId)) peerId else "lan-peer-$port"

            socket.soTimeout = IDLE_READ_TIMEOUT_MS
            val session = PeerSession(
                sessionKey = buildSessionKey(safePeerId, isClientRole = true),
                peerId = safePeerId,
                remoteHost = cleanHost,
                spaceIdHash = cleanSpaceHash,
                socket = socket,
                output = output,
                isClientRole = true,
                authenticated = effectiveAuthKey != null && cleanSpaceHash.isNotEmpty(),
            )
            if (!registerSession(session)) {
                throw IOException("LanSyncServerController stopped or closed during connectToPeer")
            }
            registeredSession = session
            if (!executeIoSafely { readFrameLoop(session, bufferedInput) }) {
                removeAndNotifyDisconnect(session)
                registeredSession = null
                throw IOException("Failed to schedule LAN readFrameLoop on bounded IO executor")
            }
            runCatching { onPeerConnectedListener?.invoke(safePeerId, cleanHost, false) }
            return safePeerId
        } catch (t: Throwable) {
            if (registeredSession != null) {
                removeAndNotifyDisconnect(registeredSession)
            } else {
                runCatching { socket.close() }
            }
            if (t is IOException || t is SecurityException || t is IllegalArgumentException) throw t
            throw IOException("Failed to connect LAN peer: ${t.message}", t)
        }
    }

    /**
     * P0-02 + P1-NET-02: 建立面向局域网/热点的 TCP 连接，突破 Android 10+ 无外网热点默认路由被蜂窝劫持，
     * 同时严防热点双并发或非白名单热点网卡场景将热点客户端目标误绑到上游 Wi-Fi 干等 5s。
     */
    @Throws(IOException::class)
    private fun openConnectedLanSocket(cleanHost: String, port: Int): Socket {
        val targetAddr = InetAddress.getByName(cleanHost)
        val endpoint = InetSocketAddress(targetAddr, port)
        val inLocalHotspotSubnet = isHostInLocalHotspotSubnet(cleanHost)
        val wifiNetInfo = if (inLocalHotspotSubnet) null else findWifiNetworkInfo(appContext, cleanHost)

        if (wifiNetInfo != null &&
            shouldBindTcpSocketToWifiNetwork(
                targetHost = cleanHost,
                wifiSubnets = wifiNetInfo.ipv4Subnets,
                wifiGatewayIpv4 = wifiNetInfo.gatewayIpv4,
                inLocalHotspotSubnet = inLocalHotspotSubnet,
            )
        ) {
            val wifiSocket = Socket()
            var boundToWifi = false
            try {
                wifiSocket.tcpNoDelay = true
                boundToWifi = bindSocketToNetworkObject(wifiNetInfo.network, wifiSocket)
                wifiSocket.connect(endpoint, CONNECT_TIMEOUT_MS)
                return wifiSocket
            } catch (wifiErr: IOException) {
                runCatching { wifiSocket.close() }
                if (!boundToWifi || wifiNetInfo.matchesTargetSubnet) {
                    throw wifiErr
                }
                // 绑定 Wi-Fi 后目标不在该 Wi-Fi 子网内且连接失败：安全降级尝试一次直连
                val fallbackSocket = Socket()
                try {
                    fallbackSocket.tcpNoDelay = true
                    fallbackSocket.connect(endpoint, FALLBACK_DIRECT_CONNECT_TIMEOUT_MS)
                    return fallbackSocket
                } catch (_: IOException) {
                    runCatching { fallbackSocket.close() }
                    throw wifiErr
                }
            } catch (t: Throwable) {
                runCatching { wifiSocket.close() }
                if (t is IOException) throw t
                throw IOException("Failed to connect LAN socket: ${t.message}", t)
            }
        }

        val directSocket = Socket()
        try {
            directSocket.tcpNoDelay = true
            directSocket.connect(endpoint, CONNECT_TIMEOUT_MS)
            return directSocket
        } catch (t: Throwable) {
            runCatching { directSocket.close() }
            if (t is IOException) throw t
            throw IOException("Failed to connect LAN socket: ${t.message}", t)
        }
    }

    /**
     * 发送单帧 E2EE 密文二进制载荷给指定伴侣设备。
     * 当指定非空 `peerId` 时，严格只路由到匹配该 `peerId` 的活跃会话，严禁跨设备回退。
     */
    fun sendFrame(peerId: String, encryptedBytes: ByteArray): Boolean {
        val wrapped = LanSyncProtocolSpec.encodeAppDataPacket(encryptedBytes)
        val candidates = resolveWritableSessionsForPeer(peerId)
        for (session in candidates) {
            if (writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_BINARY, wrapped)) {
                return true
            }
        }
        return false
    }

    /** 广播密文帧给当前所有已连接的同局域网设备（按 peerId 去重并支持同设备备用连接回退），返回成功送达设备数。 */
    fun broadcastFrame(encryptedBytes: ByteArray): Int {
        if (sessions.isEmpty()) return 0
        val wrapped = LanSyncProtocolSpec.encodeAppDataPacket(encryptedBytes)
        val groupedByPeer = LinkedHashMap<String, MutableList<PeerSession>>()
        for (session in sessions.values) {
            if (!session.isAlive()) continue
            groupedByPeer.getOrPut(session.peerId) { ArrayList(2) }.add(session)
        }
        var delivered = 0
        for (peerSessions in groupedByPeer.values) {
            peerSessions.sortByDescending { it.lastActiveAtMs.get() }
            for (session in peerSessions) {
                if (writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_BINARY, wrapped)) {
                    delivered++
                    break
                }
            }
        }
        return delivered
    }

    /**
     * 通过 WebSocket 二进制通道执行断点续传密文分片流发送。
     * - 支持从 `resumeOffset` 续传；输入流短于 `resumeOffset` 时抛出 [EOFException] 严禁返回倒退值；
     * - 每次分片精确统计实际线上传输字节数并回调 [onTraffic]；
     * - 发生连接中断时返回已发送偏移量以便上层记录断点。
     */
    @Throws(IOException::class)
    fun sendEncryptedStreamResumable(
        peerId: String,
        transferId: String,
        input: InputStream,
        totalBytes: Long,
        resumeOffset: Long = 0L,
        chunkSize: Int = LanSyncProtocolSpec.DEFAULT_CHUNK_SIZE_BYTES,
        onProgress: ((sentBytes: Long, totalBytes: Long) -> Unit)? = null,
    ): Long {
        require(LanSyncProtocolSpec.isSafeTransferId(transferId)) { "Unsafe transferId: $transferId" }
        require(totalBytes >= 0L && resumeOffset in 0L..totalBytes) {
            "Invalid stream range: resumeOffset=$resumeOffset, totalBytes=$totalBytes"
        }
        val safeChunkSize = chunkSize.coerceIn(
            LanSyncProtocolSpec.MIN_CHUNK_SIZE_BYTES,
            LanSyncProtocolSpec.MAX_CHUNK_SIZE_BYTES,
        )
        val session = resolveWritableSessionsForPeer(peerId).firstOrNull() ?: return resumeOffset

        var skipped = 0L
        while (skipped < resumeOffset) {
            val s = input.skip(resumeOffset - skipped)
            if (s <= 0L) {
                if (input.read() < 0) {
                    throw EOFException("Input stream shorter than resumeOffset ($skipped < $resumeOffset)")
                }
                skipped += 1L
            } else {
                skipped += s
            }
        }

        var currentOffset = skipped
        val buffer = ByteArray(safeChunkSize)
        while (currentOffset < totalBytes && session.isAlive()) {
            val remaining = (totalBytes - currentOffset).coerceAtMost(safeChunkSize.toLong()).toInt()
            val read = input.read(buffer, 0, remaining)
            if (read <= 0) break
            val slice = if (read == buffer.size) buffer.copyOf() else buffer.copyOf(read)
            val chunkPacket = LanSyncProtocolSpec.encodeBlobChunk(
                transferId = transferId,
                offset = currentOffset,
                totalBytes = totalBytes,
                data = slice,
            )
            if (!writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_BINARY, chunkPacket)) {
                break
            }
            currentOffset += read.toLong()
            runCatching { onProgress?.invoke(currentOffset, totalBytes) }
        }
        return currentOffset
    }

    fun getLastAckedOffset(transferId: String): Long = synchronized(ackOffsetsLock) {
        lastAckedOffsets[transferId] ?: 0L
    }

    fun disconnectPeer(peerId: String) {
        val targetPeer = peerId.trim()
        if (targetPeer.isEmpty()) return
        val toClose = ArrayList<PeerSession>(2)
        for (session in sessions.values) {
            if (session.peerId == targetPeer) {
                toClose.add(session)
            }
        }
        for (session in toClose) {
            removeAndNotifyDisconnect(session)
        }
    }

    fun getStatus(): LanServerStatus {
        val discoveredSnapshot = synchronized(discoveredPeersLock) {
            ArrayList(discoveredPeers.values)
        }
        val isRunning = running.get()
        return LanServerStatus(
            running = isRunning,
            boundHost = if (isRunning) (boundHost ?: findLocalLanIpAddress()) else findLocalLanIpAddress(),
            port = if (isRunning) boundPort else 0,
            serviceName = registeredServiceName,
            connectedPeers = sessions.values.filter { it.isAlive() }.map { it.peerId }.distinct(),
            discoveredPeers = discoveredSnapshot,
            totalSentBytes = totalSentBytes.get(),
            totalReceivedBytes = totalReceivedBytes.get(),
        )
    }

    /** 查询本机首选局域网私网 IPv4（仅返回通过 [LanSyncProtocolSpec.isAllowedLanAddress] 的非 VPN/非蜂窝活动网卡地址）。 */
    fun findLocalLanIpAddress(): String? = Companion.findLocalLanIpAddress()

    /** 查询本机全部活跃局域网私网 IPv4（热点 AP 优先，其次 Wi-Fi/桥接/有线）。 */
    fun findLocalLanIpAddresses(): List<String> = Companion.findLocalLanIpAddresses()

    /** 只读查询本机默认网关 IPv4（供热点客户端定位热点主机与模拟器识别 NAT 网关）。 */
    fun findDefaultGatewayIpv4(): String? = Companion.findDefaultGatewayIpv4(appContext)

    /** 获取完整本机局域网诊断信息（绝不建 socket 或触发外联）。 */
    fun getLocalLanDiagnostics(): LocalLanDiagnostics {
        val isRunning = running.get()
        val allIps = findLocalLanIpAddresses()
        val preferredHost = allIps.firstOrNull() ?: boundHost
        val gateway = findDefaultGatewayIpv4()
        return LocalLanDiagnostics(
            host = preferredHost,
            port = if (isRunning) boundPort else 0,
            serverRunning = isRunning,
            gateway = gateway,
            allLanIps = allIps,
            isLikelyEmulatorNat = LanSyncProtocolSpec.isLikelyEmulatorNat(allIps, gateway),
        )
    }

    /**
     * 干净停止服务端、设备发现与全部活动连接（幂等、异常不崩溃）。
     * 绝不在调用线程阻塞执行网络 `output.write/flush`，确保主线程 `onStop`/`onDestroy` 零 ANR 与零 `NetworkOnMainThreadException`。
     */
    fun stop(reason: String = "stopped") {
        stopInternal(immediateClose = false, reason = reason)
    }

    override fun close() {
        closed.set(true)
        stopInternal(immediateClose = true, reason = "closed")
        synchronized(unboundLock) {
            clearUnboundTombstonesLocked()
        }
        runCatching { daemonLoopExecutor.shutdownNow() }
        runCatching { ioExecutor.shutdownNow() }
    }

    private fun stopInternal(immediateClose: Boolean, reason: String = "stopped") {
        val srv: ServerSocket?
        val active: List<PeerSession>
        val wasRunning: Boolean
        synchronized(lifecycleLock) {
            wasRunning = running.getAndSet(false)
            networkWatcherGen.incrementAndGet()
            networkWatcherRunning.set(false)
            authenticatedClockOffsetMs = 0L
            stopDiscoveryLocked()
            unregisterNsdServiceSafe()
            replaceGatewayFallbackUnbindKeyLocked(null)
            replaceLanAuthKeyLocked(null)
            replaceLanDiscoveryKeyLocked(null)
            seenAuthNonces.clear()
            srv = serverSocket
            serverSocket = null
            boundHost = null
            boundPort = 0
            expectedPairingToken = ""
            active = ArrayList(sessions.values)
            sessions.clear()
            pendingNsdResolves.clear()
            synchronized(discoveredPeersLock) {
                discoveredPeers.clear()
            }
            synchronized(ackOffsetsLock) {
                lastAckedOffsets.clear()
            }
            synchronized(udpRateLimitLock) {
                udpRateLimitByIp.clear()
            }
        }

        if (srv != null) {
            runCatching { srv.close() }
        }

        // P0-04: 停服清空 sessions 前后对每个已断开 peer 回调断连事件，并派发 lan_server_stopped 确保 Dart 状态零假阳性
        val disconnectedPeerIds = active.map { it.peerId }.distinct()
        for (peerId in disconnectedPeerIds) {
            runCatching { onPeerDisconnectedListener?.invoke(peerId) }
        }
        if (wasRunning || disconnectedPeerIds.isNotEmpty()) {
            runCatching { onServerStoppedListener?.invoke(reason, disconnectedPeerIds) }
        }

        if (active.isEmpty()) return

        for (session in active) {
            session.closing.set(true)
        }

        if (immediateClose || closed.get()) {
            for (session in active) {
                session.closeQuietly()
            }
            return
        }

        val scheduled = executeIoSafely {
            val deadlineNanos = System.nanoTime() + CLOSE_FLUSH_TIMEOUT_MS * 1_000_000L
            for (session in active) {
                if (System.nanoTime() < deadlineNanos) {
                    sendBestEffortCloseFrame(session)
                }
                session.closeQuietly()
            }
        }
        if (!scheduled) {
            for (session in active) {
                session.closeQuietly()
            }
        }
    }

    private fun sendBestEffortCloseFrame(session: PeerSession) {
        if (session.closed.get() || session.socket.isClosed) return
        runCatching {
            session.socket.soTimeout = CLOSE_FLUSH_TIMEOUT_MS
            val maskKey = if (session.isClientRole) {
                ByteArray(4).also { secureRandom.nextBytes(it) }
            } else {
                null
            }
            val closeBytes = LanSyncProtocolSpec.encodeFrame(
                payload = ByteArray(0),
                opcode = LanSyncProtocolSpec.OPCODE_CLOSE,
                fin = true,
                maskKey = maskKey,
            )
            synchronized(session.writeLock) {
                if (!session.closed.get() && !session.socket.isClosed) {
                    session.output.write(closeBytes)
                    session.output.flush()
                }
            }
        }
    }

    // =========================================================================
    // 内部网络循环与辅助逻辑
    // =========================================================================

    private fun executeDaemonLoopSafely(task: () -> Unit): Boolean {
        if (closed.get() || daemonLoopExecutor.isShutdown) return false
        return try {
            daemonLoopExecutor.execute(task)
            true
        } catch (_: RejectedExecutionException) {
            false
        } catch (_: Throwable) {
            false
        }
    }

    private fun executeIoSafely(task: () -> Unit): Boolean {
        if (closed.get() || ioExecutor.isShutdown) return false
        return try {
            ioExecutor.execute(task)
            true
        } catch (_: RejectedExecutionException) {
            false
        } catch (_: Throwable) {
            false
        }
    }

    private fun tryAcquirePreAuthSlot(): Boolean {
        while (true) {
            val current = preAuthConnections.get()
            if (current >= MAX_PRE_AUTH_CONNECTIONS) return false
            if (preAuthConnections.compareAndSet(current, current + 1)) return true
        }
    }

    private fun acceptLoop(srv: ServerSocket) {
        while (running.get() && !closed.get() && !srv.isClosed) {
            try {
                val clientSocket = srv.accept()
                // R1-S-04: 接管 Socket 第一时间设置握手读超时，杜绝排队慢连接无超时挂死
                runCatching { clientSocket.soTimeout = HANDSHAKE_TIMEOUT_MS }
                if (!running.get() || closed.get()) {
                    runCatching { clientSocket.close() }
                    break
                }
                val remoteIp = clientSocket.inetAddress?.hostAddress
                if (!LanSyncProtocolSpec.isAllowedLanAddress(remoteIp)) {
                    runCatching { clientSocket.close() }
                    continue
                }
                if (sessions.size >= MAX_CONCURRENT_PEERS * 2 || ioExecutor.activeCount >= IO_MAX_POOL_SIZE) {
                    runCatching { clientSocket.close() }
                    continue
                }
                if (!tryAcquirePreAuthSlot()) {
                    runCatching { clientSocket.close() }
                    continue
                }
                if (!executeIoSafely { handleInboundClient(clientSocket, preAuthAcquired = true) }) {
                    preAuthConnections.decrementAndGet()
                    runCatching { clientSocket.close() }
                }
            } catch (_: SocketTimeoutException) {
                // 轮询退出检查，正常继续
            } catch (_: IOException) {
                if (!running.get() || closed.get()) break
            } catch (_: Throwable) {
                if (!running.get() || closed.get()) break
            }
        }
    }

    private fun recordAndCheckAuthNonceLocked(nonce: String, nowMs: Long): Boolean {
        val expireBefore = nowMs - LanSyncProtocolSpec.AUTH_REPLAY_WINDOW_MS * 2L
        val it = seenAuthNonces.entries.iterator()
        while (it.hasNext()) {
            val entry = it.next()
            if (entry.value < expireBefore) {
                it.remove()
            } else {
                break
            }
        }
        if (seenAuthNonces.containsKey(nonce)) {
            return false
        }
        seenAuthNonces[nonce] = nowMs
        return true
    }

    private fun handleInboundClient(socket: Socket, preAuthAcquired: Boolean) {
        var preAuthReleased = !preAuthAcquired
        fun releasePreAuthSlot() {
            if (!preAuthReleased) {
                preAuthReleased = true
                preAuthConnections.decrementAndGet()
            }
        }

        val remoteHost = socket.inetAddress?.hostAddress
        if (!LanSyncProtocolSpec.isAllowedLanAddress(remoteHost)) {
            releasePreAuthSlot()
            runCatching { socket.close() }
            return
        }
        try {
            socket.tcpNoDelay = true
            val handshakeDeadlineNanos = System.nanoTime() + HANDSHAKE_TIMEOUT_MS * 1_000_000L
            socket.soTimeout = HANDSHAKE_TIMEOUT_MS
            val bufferedInput = BufferedInputStream(socket.getInputStream(), IO_BUFFER_BYTES)
            val headerBytes = readHttpHeaderBlock(bufferedInput, socket, handshakeDeadlineNanos)
            recordTraffic(sent = 0L, received = headerBytes.size.toLong())

            val rawHeaders = String(headerBytes, StandardCharsets.US_ASCII)
            val handshake = LanSyncProtocolSpec.parseClientHandshakeRequest(rawHeaders)
            if (handshake == null) {
                val reject = "HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n"
                    .toByteArray(StandardCharsets.US_ASCII)
                runCatching {
                    socket.getOutputStream().write(reject)
                    socket.getOutputStream().flush()
                    recordTraffic(sent = reject.size.toLong(), received = 0L)
                }
                runCatching { socket.close() }
                return
            }

            // R1-D-32 & R1-S-02: 在 lifecycleLock 内原子完成空间/墓碑复检 + WS 双向 Challenge-Response 验签 +
            // 防重放 nonce 登记 + 仅认证通过后的 V11.7 切网热替换收集与新会话占位，杜绝未认证踢线与 TOCTOU 竞态。
            val output = socket.getOutputStream()
            val tombstoneHashesSnapshot = getUnboundSpaceHashesSnapshot()
            var authOutcome = LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403
            var forbiddenAuthError: String? = null
            var forbiddenServerTsMs: Long? = null
            var forbiddenServerPeerId: String? = null
            var forbiddenServerMac: String? = null
            var serverStopped = false
            var registeredSession: PeerSession? = null
            var serverMacHex = ""
            var responseLocalPeerId = ""
            val staleSessionsToKick = ArrayList<PeerSession>()

            synchronized(lifecycleLock) {
                if (!running.get() || closed.get()) {
                    serverStopped = true
                } else {
                    authOutcome = LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(
                        expectedSpaceIdHash = expectedSpaceIdHash,
                        actualSpaceIdHash = handshake.spaceIdHash,
                        unboundSpaceHashes = tombstoneHashesSnapshot,
                        requireExpectedSpaceHash = true,
                        expectedPairingToken = expectedPairingToken,
                        actualPairingToken = handshake.pairingToken,
                    )
                    val activeAuthKey = expectedLanAuthKey
                    // P0-07: 待配对期间若对端已凭正式 spaceMasterKey 派生 lanAuthKey 发起合法双向 HMAC 鉴权，
                    // 即使未携带临时 pairingToken 也允许进入强密码学验签并升级放行，根治 pair_ack 回连 403 竞态。
                    val allowMutualAuthUpgrade = authOutcome == LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403 &&
                        activeAuthKey != null &&
                        activeAuthKey.isNotEmpty() &&
                        handshake.authMac.isNotEmpty() &&
                        LanSyncProtocolSpec.canUpgradePairingWithValidMutualAuth(
                            expectedSpaceIdHash = expectedSpaceIdHash,
                            actualSpaceIdHash = handshake.spaceIdHash,
                            expectedPairingToken = expectedPairingToken,
                            actualPairingToken = handshake.pairingToken,
                            unboundSpaceHashes = tombstoneHashesSnapshot,
                        )
                    var sessionAuthenticated = false
                    if (authOutcome == LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED || allowMutualAuthUpgrade) {
                        if (activeAuthKey != null && activeAuthKey.isNotEmpty()) {
                            val nowMs = System.currentTimeMillis()
                            when (
                                LanSyncProtocolSpec.evaluateClientHandshakeMac(
                                    lanAuthKey = activeAuthKey,
                                    spaceIdHash = handshake.spaceIdHash,
                                    peerId = handshake.peerId,
                                    clientKey = handshake.clientKey,
                                    authTsMs = handshake.authTsMs,
                                    authNonce = handshake.authNonce,
                                    actualMacHex = handshake.authMac,
                                    nowMs = nowMs,
                                )
                            ) {
                                LanSyncProtocolSpec.ClientHandshakeMacCheckResult.VALID -> {
                                    val nonceFresh = recordAndCheckAuthNonceLocked(handshake.authNonce, nowMs)
                                    if (!nonceFresh) {
                                        authOutcome = LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403
                                    } else {
                                        authOutcome = LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED
                                        sessionAuthenticated = true
                                        serverMacHex = LanSyncProtocolSpec.computeServerHandshakeMacHex(
                                            lanAuthKey = activeAuthKey,
                                            spaceIdHash = handshake.spaceIdHash,
                                            serverPeerId = localPeerId,
                                            clientPeerId = handshake.peerId,
                                            clientKey = handshake.clientKey,
                                            authTsMs = handshake.authTsMs,
                                            authNonce = handshake.authNonce,
                                        )
                                    }
                                }
                                LanSyncProtocolSpec.ClientHandshakeMacCheckResult.CLOCK_SKEW -> {
                                    authOutcome = LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403
                                    forbiddenAuthError = LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW
                                    forbiddenServerTsMs = nowMs
                                    forbiddenServerPeerId = localPeerId
                                    forbiddenServerMac = runCatching {
                                        LanSyncProtocolSpec.computeClockSkewServerMacHex(
                                            lanAuthKey = activeAuthKey,
                                            spaceIdHash = handshake.spaceIdHash,
                                            serverPeerId = localPeerId,
                                            clientPeerId = handshake.peerId,
                                            clientKey = handshake.clientKey,
                                            authTsMs = handshake.authTsMs,
                                            authNonce = handshake.authNonce,
                                            serverTsMs = nowMs,
                                        )
                                    }.getOrNull()
                                }
                                LanSyncProtocolSpec.ClientHandshakeMacCheckResult.INVALID -> {
                                    authOutcome = LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403
                                }
                            }
                        }
                    }
                    if (authOutcome == LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED) {
                        responseLocalPeerId = localPeerId
                        val candidateSession = PeerSession(
                            sessionKey = buildSessionKey(handshake.peerId, isClientRole = false),
                            peerId = handshake.peerId,
                            remoteHost = remoteHost!!,
                            spaceIdHash = handshake.spaceIdHash,
                            socket = socket,
                            output = output,
                            isClientRole = false,
                            authenticated = sessionAuthenticated,
                        )
                        // 仅在密码学/令牌鉴权通过后，才允许 V11.7 切网热替换旧入站会话，绝不让未认证连接触碰现有伴侣会话
                        val existingSamePeerInbound = sessions.values.filter {
                            it.peerId == handshake.peerId && !it.isClientRole && it.isAlive()
                        }
                        for (stale in existingSamePeerInbound) {
                            if (stale.remoteHost != remoteHost) {
                                staleSessionsToKick.add(stale)
                            }
                        }
                        val remainingSameHost = existingSamePeerInbound
                            .filter { it.remoteHost == remoteHost }
                            .sortedBy { it.lastActiveAtMs.get() }
                        if (remainingSameHost.size >= MAX_INBOUND_PER_PEER) {
                            val excessCount = remainingSameHost.size - MAX_INBOUND_PER_PEER + 1
                            for (idx in 0 until excessCount) {
                                staleSessionsToKick.add(remainingSameHost[idx])
                            }
                        }
                        val previous = sessions.put(candidateSession.sessionKey, candidateSession)
                        if (previous != null && previous !== candidateSession) {
                            staleSessionsToKick.add(previous)
                        }
                        registeredSession = candidateSession
                    }
                }
            }

            if (serverStopped) {
                runCatching { socket.close() }
                return
            }

            when (authOutcome) {
                LanSyncProtocolSpec.HandshakeAuthDecision.SPACE_UNBOUND_410 -> {
                    val unbindKey = findUnboundTombstoneKeyCopy(handshake.spaceIdHash)
                    val proofHex = try {
                        if (unbindKey != null && unbindKey.isNotEmpty()) {
                            LanSyncProtocolSpec.computeUnbindProofHex(
                                unbindKey = unbindKey,
                                spaceIdHash = handshake.spaceIdHash,
                                clientSecWebSocketKey = handshake.clientKey,
                            )
                        } else {
                            null
                        }
                    } finally {
                        unbindKey?.let { Arrays.fill(it, 0.toByte()) }
                    }
                    val gone = LanSyncProtocolSpec.buildSpaceUnboundHandshakeResponse(proofHex)
                        .toByteArray(StandardCharsets.US_ASCII)
                    runCatching {
                        output.write(gone)
                        output.flush()
                        recordTraffic(sent = gone.size.toLong(), received = 0L)
                    }
                    runCatching { socket.close() }
                    return
                }
                LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403 -> {
                    val forbidden = LanSyncProtocolSpec.buildForbiddenHandshakeResponse(
                        authError = forbiddenAuthError,
                        serverTsMs = forbiddenServerTsMs,
                        serverPeerId = forbiddenServerPeerId,
                        serverMac = forbiddenServerMac,
                    ).toByteArray(StandardCharsets.US_ASCII)
                    runCatching {
                        output.write(forbidden)
                        output.flush()
                        recordTraffic(sent = forbidden.size.toLong(), received = 0L)
                    }
                    runCatching { socket.close() }
                    return
                }
                LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED -> Unit
            }

            val candidateSession = registeredSession ?: run {
                runCatching { socket.close() }
                return
            }

            try {
                val responseBytes = LanSyncProtocolSpec.buildServerHandshakeResponse(
                    secWebSocketKey = handshake.clientKey,
                    serverPeerId = responseLocalPeerId,
                    serverMac = serverMacHex,
                ).toByteArray(StandardCharsets.US_ASCII)
                output.write(responseBytes)
                output.flush()
                recordTraffic(sent = responseBytes.size.toLong(), received = 0L)
                socket.soTimeout = IDLE_READ_TIMEOUT_MS
            } catch (writeErr: Throwable) {
                sessions.remove(candidateSession.sessionKey, candidateSession)
                candidateSession.closeQuietly()
                throw writeErr
            }

            // 101 握手已成功落网后，在锁外平滑关闭被热替换的旧会话（此时 candidateSession 已在线，避免 UI 假断连闪烁）
            for (stale in staleSessionsToKick) {
                removeAndNotifyDisconnect(stale)
            }

            releasePreAuthSlot()
            runCatching { onPeerConnectedListener?.invoke(candidateSession.peerId, candidateSession.remoteHost, true) }
            readFrameLoop(candidateSession, bufferedInput)
        } catch (_: Throwable) {
            runCatching { socket.close() }
        } finally {
            releasePreAuthSlot()
        }
    }

    private fun readFrameLoop(session: PeerSession, input: InputStream) {
        var fragmentBuffer = ByteArrayOutputStream(INITIAL_FRAGMENT_BUFFER_BYTES)
        var fragmentedOpcode = -1
        var emptyContinuationCount = 0
        var missedPongs = 0
        try {
            while (!session.closed.get() && !session.closing.get()) {
                val frame = try {
                    LanSyncProtocolSpec.decodeFrame(
                        input = input,
                        requireMasked = !session.isClientRole,
                        maxPayloadBytes = LanSyncProtocolSpec.MAX_WS_FRAME_BYTES,
                        frameBodyTimeoutMs = FRAME_BODY_TIMEOUT_MS,
                    )
                } catch (_: SocketTimeoutException) {
                    if (missedPongs >= MAX_MISSED_PONGS) {
                        break
                    }
                    missedPongs++
                    // 空闲心跳保活：发 PING 写成功绝不反向 touch() 掩盖半开连接
                    if (!writeSessionFrame(
                            session = session,
                            opcode = LanSyncProtocolSpec.OPCODE_PING,
                            payload = PING_PAYLOAD,
                            updateActivityTimestamp = false,
                        )
                    ) {
                        break
                    }
                    continue
                } ?: break

                missedPongs = 0
                val approxWireReceived = estimateFrameWireBytes(frame.payload.size, frame.masked)
                session.touch()
                recordTraffic(sent = 0L, received = approxWireReceived)

                when (frame.opcode) {
                    LanSyncProtocolSpec.OPCODE_PING -> {
                        writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_PONG, frame.payload)
                    }
                    LanSyncProtocolSpec.OPCODE_PONG -> {
                        // 已重置 missedPongs = 0，完成心跳确认
                    }
                    LanSyncProtocolSpec.OPCODE_CLOSE -> {
                        writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_CLOSE, ByteArray(0))
                        break
                    }
                    LanSyncProtocolSpec.OPCODE_BINARY, LanSyncProtocolSpec.OPCODE_TEXT -> {
                        if (frame.fin && fragmentedOpcode < 0) {
                            dispatchInboundPayload(session, frame.payload)
                        } else if (!frame.fin && fragmentedOpcode < 0) {
                            fragmentBuffer.reset()
                            fragmentBuffer.write(frame.payload)
                            fragmentedOpcode = frame.opcode
                            emptyContinuationCount = 0
                        } else {
                            // 违反分片顺序，关闭异常连接
                            break
                        }
                    }
                    LanSyncProtocolSpec.OPCODE_CONTINUATION -> {
                        if (fragmentedOpcode < 0) break
                        if (frame.payload.isEmpty() && !frame.fin) {
                            emptyContinuationCount++
                            if (emptyContinuationCount > MAX_EMPTY_CONTINUATION_FRAMES) {
                                break
                            }
                        } else {
                            emptyContinuationCount = 0
                        }
                        if (fragmentBuffer.size() + frame.payload.size > LanSyncProtocolSpec.MAX_WS_FRAME_BYTES) {
                            break
                        }
                        fragmentBuffer.write(frame.payload)
                        if (frame.fin) {
                            val assembled = fragmentBuffer.toByteArray()
                            if (assembled.size > FRAGMENT_BUFFER_SHRINK_THRESHOLD_BYTES) {
                                fragmentBuffer = ByteArrayOutputStream(INITIAL_FRAGMENT_BUFFER_BYTES)
                            } else {
                                fragmentBuffer.reset()
                            }
                            fragmentedOpcode = -1
                            emptyContinuationCount = 0
                            dispatchInboundPayload(session, assembled)
                        }
                    }
                    else -> break
                }
            }
        } catch (_: Throwable) {
            // 任何解码、越界、断连异常均优雅收敛，绝不崩溃
        } finally {
            removeAndNotifyDisconnect(session)
        }
    }

    private fun dispatchInboundPayload(session: PeerSession, payload: ByteArray) {
        if (LanSyncProtocolSpec.hasPacketMagic(payload)) {
            when (payload[4]) {
                LanSyncProtocolSpec.PACKET_TYPE_APP_DATA -> {
                    val appBytes = LanSyncProtocolSpec.decodeAppDataPacket(payload) ?: return
                    runCatching { onInboundFrame(session.peerId, appBytes) }
                }
                LanSyncProtocolSpec.PACKET_TYPE_BLOB_CHUNK -> {
                    val chunk = LanSyncProtocolSpec.decodeBlobChunk(payload) ?: return
                    runCatching { onBlobChunkReceivedListener?.invoke(session.peerId, chunk) }
                    val nextOffset = chunk.offset + chunk.data.size.toLong()
                    val ackPacket = LanSyncProtocolSpec.encodeBlobAck(chunk.transferId, nextOffset)
                    writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_BINARY, ackPacket)
                }
                LanSyncProtocolSpec.PACKET_TYPE_BLOB_ACK -> {
                    val ack = LanSyncProtocolSpec.decodeBlobAck(payload) ?: return
                    synchronized(ackOffsetsLock) {
                        val cur = lastAckedOffsets[ack.transferId] ?: 0L
                        lastAckedOffsets[ack.transferId] = if (ack.ackedOffset > cur) ack.ackedOffset else cur
                    }
                }
            }
            return
        }
        runCatching { onInboundFrame(session.peerId, payload) }
    }

    private fun writeSessionFrame(
        session: PeerSession,
        opcode: Int,
        payload: ByteArray,
        updateActivityTimestamp: Boolean = true,
    ): Boolean {
        if (session.closed.get() || session.closing.get()) return false
        val encoded = try {
            val maskKey = if (session.isClientRole) {
                ByteArray(4).also { secureRandom.nextBytes(it) }
            } else {
                null
            }
            LanSyncProtocolSpec.encodeFrame(
                payload = payload,
                opcode = opcode,
                fin = true,
                maskKey = maskKey,
            )
        } catch (_: IllegalArgumentException) {
            // 单帧参数超限等非法参数错误仅拒绝本次发送，不误杀健康连接
            return false
        }

        return try {
            synchronized(session.writeLock) {
                if (session.closed.get() || session.closing.get()) return false
                session.output.write(encoded)
                session.output.flush()
            }
            if (updateActivityTimestamp) {
                session.touch()
            }
            recordTraffic(sent = encoded.size.toLong(), received = 0L)
            true
        } catch (_: Throwable) {
            removeAndNotifyDisconnect(session)
            false
        }
    }

    private fun removeAndNotifyDisconnect(session: PeerSession) {
        val removed = sessions.remove(session.sessionKey, session)
        session.closeQuietly()
        if (removed && !hasActiveSessionForPeer(session.peerId)) {
            runCatching { onPeerDisconnectedListener?.invoke(session.peerId) }
        }
    }

    /**
     * P0-05: 解绑驱逐活跃会话时，立即将其移出 sessions 并标记 closing（零延迟阻断新业务帧并通知断连），
     * 但在后台先 flush 输出流 + 发送 RFC 6455 Close 帧 + shutdownOutput 优雅发 FIN 并留出短排空窗，
     * 防止立刻 TCP RST 撕毁刚写入内核缓冲区的 `spaceUnbind` 控制帧。
     */
    private fun removeAndGracefullyCloseForUnbind(session: PeerSession) {
        val removed = sessions.remove(session.sessionKey, session)
        session.closing.set(true)
        if (removed && !hasActiveSessionForPeer(session.peerId)) {
            runCatching { onPeerDisconnectedListener?.invoke(session.peerId) }
        }
        val scheduled = executeIoSafely {
            runCatching {
                synchronized(session.writeLock) {
                    if (!session.closed.get() && !session.socket.isClosed) {
                        session.output.flush()
                    }
                }
            }
            sendBestEffortCloseFrame(session)
            runCatching {
                if (!session.socket.isClosed) {
                    session.socket.shutdownOutput()
                }
            }
            runCatching { Thread.sleep(UNBIND_GRACEFUL_FLUSH_WINDOW_MS) }
            session.closeQuietly()
        }
        if (!scheduled) {
            sendBestEffortCloseFrame(session)
            session.closeQuietly()
        }
    }

    private fun buildSessionKey(peerId: String, isClientRole: Boolean): String {
        val id = sessionSeq.incrementAndGet()
        return if (isClientRole) "$peerId#out#$id" else "$peerId#in#$id"
    }

    private fun hasActiveSessionForPeer(peerId: String): Boolean =
        sessions.values.any { it.peerId == peerId && it.isAlive() }

    /**
     * 解析可写对端会话列表（按优先级排序）：
     * - 当指定非空 `peerId` 时，严格仅返回精确匹配 `session.peerId == targetPeer` 的活跃会话（最新活跃优先），
     *   严禁回退到其他设备的连接（彻底消除跨设备路由劫持）；
     * - 仅当 `targetPeer.isEmpty()` 时，才按入站优先、出站次之的顺序返回活跃会话。
     */
    private fun resolveWritableSessionsForPeer(peerId: String?): List<PeerSession> {
        val targetPeer = peerId?.trim().orEmpty()
        val byRecent = compareByDescending<PeerSession> { it.lastActiveAtMs.get() }
            .thenByDescending { it.connectedAtMs }
        if (targetPeer.isNotEmpty()) {
            val exact = ArrayList<PeerSession>(2)
            for (session in sessions.values) {
                if (session.isAlive() && session.peerId == targetPeer) {
                    exact.add(session)
                }
            }
            exact.sortWith(byRecent)
            return exact
        }
        val inboundFallbacks = ArrayList<PeerSession>(4)
        val outboundFallbacks = ArrayList<PeerSession>(4)
        for (session in sessions.values) {
            if (!session.isAlive()) continue
            if (!session.isClientRole) {
                inboundFallbacks.add(session)
            } else {
                outboundFallbacks.add(session)
            }
        }
        inboundFallbacks.sortWith(byRecent)
        outboundFallbacks.sortWith(byRecent)
        val ordered = ArrayList<PeerSession>(inboundFallbacks.size + outboundFallbacks.size)
        ordered.addAll(inboundFallbacks)
        ordered.addAll(outboundFallbacks)
        return ordered
    }

    private fun registerSession(session: PeerSession): Boolean {
        synchronized(lifecycleLock) {
            val allowed = if (session.isClientRole) {
                !closed.get()
            } else {
                running.get() && !closed.get()
            }
            if (!allowed) {
                session.closeQuietly()
                return false
            }
            val previous = sessions.put(session.sessionKey, session)
            if (previous != null && previous !== session) {
                previous.closeQuietly()
            }
            return true
        }
    }

    private fun clearUnboundTombstonesLocked() {
        for (keyBytes in unboundTombstones.values) {
            keyBytes?.let { Arrays.fill(it, 0.toByte()) }
        }
        unboundTombstones.clear()
    }

    private fun findUnboundTombstoneKeyCopy(spaceIdHash: String): ByteArray? {
        val target = spaceIdHash.trim()
        if (target.isEmpty()) return null
        val targetBytes = target.toByteArray(StandardCharsets.US_ASCII)
        var matched: ByteArray? = null
        synchronized(unboundLock) {
            for ((k, v) in unboundTombstones) {
                val kBytes = k.toByteArray(StandardCharsets.US_ASCII)
                if (MessageDigest.isEqual(kBytes, targetBytes)) {
                    matched = v?.copyOf()
                }
            }
        }
        return matched
    }

    private fun constantTimeAsciiEquals(a: String, b: String): Boolean {
        val left = a.trim()
        val right = b.trim()
        if (left.isEmpty() || right.isEmpty()) return false
        return MessageDigest.isEqual(
            left.toByteArray(StandardCharsets.US_ASCII),
            right.toByteArray(StandardCharsets.US_ASCII),
        )
    }

    private fun recordTraffic(sent: Long, received: Long) {
        val safeSent = sent.coerceAtLeast(0L)
        val safeReceived = received.coerceAtLeast(0L)
        if (safeSent == 0L && safeReceived == 0L) return
        if (safeSent > 0L) totalSentBytes.addAndGet(safeSent)
        if (safeReceived > 0L) totalReceivedBytes.addAndGet(safeReceived)
        runCatching { onTraffic(safeSent, safeReceived) }
    }

    @Throws(IOException::class)
    private fun readHttpHeaderBlock(
        input: InputStream,
        socket: Socket,
        deadlineNanos: Long,
    ): ByteArray {
        val out = ByteArrayOutputStream(512)
        var state = 0
        while (out.size() < LanSyncProtocolSpec.MAX_HANDSHAKE_HEADER_BYTES) {
            val remainingMs = (deadlineNanos - System.nanoTime()) / 1_000_000L
            if (remainingMs <= 0L) {
                throw SocketTimeoutException("WebSocket handshake total deadline exceeded")
            }
            socket.soTimeout = remainingMs.coerceIn(1L, HANDSHAKE_TIMEOUT_MS.toLong()).toInt()
            val b = input.read()
            if (b < 0) throw EOFException("Unexpected EOF during WebSocket handshake")
            out.write(b)
            state = when {
                state == 0 && b == '\r'.code -> 1
                state == 1 && b == '\n'.code -> 2
                state == 2 && b == '\r'.code -> 3
                state == 3 && b == '\n'.code -> return out.toByteArray()
                b == '\r'.code -> 1
                else -> 0
            }
        }
        throw IOException("WebSocket handshake header exceeds ${LanSyncProtocolSpec.MAX_HANDSHAKE_HEADER_BYTES} bytes")
    }

    private fun extractPeerIdFromHeaders(rawHeaders: String): String? {
        for (line in rawHeaders.split("\r\n")) {
            val idx = line.indexOf(':')
            if (idx <= 0) continue
            val key = line.substring(0, idx).trim().lowercase(Locale.ROOT)
            if (key == "x-withyou-peer") {
                val value = line.substring(idx + 1).trim()
                if (LanSyncProtocolSpec.isSafePeerId(value)) return value
            }
        }
        return null
    }

    private fun estimateFrameWireBytes(payloadSize: Int, masked: Boolean): Long {
        val extLen = when {
            payloadSize <= 125 -> 0
            payloadSize <= 65535 -> 2
            else -> 8
        }
        val maskLen = if (masked) 4 else 0
        return (2 + extLen + maskLen + payloadSize).toLong()
    }

    // =========================================================================
    // Android NsdManager 服务广播与解析（严格私网白名单过滤 + 有界去重防风暴）
    // =========================================================================

    private fun getNsdManagerOrNull(): NsdManager? =
        runCatching { appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager }.getOrNull()

    private fun registerNsdServiceSafe(peerId: String, port: Int) {
        val nsd = getNsdManagerOrNull() ?: return
        val desiredName = "${LanSyncProtocolSpec.SERVICE_NAME_PREFIX}$peerId".take(60)
        val serviceInfo = NsdServiceInfo().apply {
            serviceName = desiredName
            serviceType = LanSyncProtocolSpec.SERVICE_TYPE
            this.port = port
        }
        val listener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {
                registeredServiceName = serviceInfo.serviceName
            }

            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                registeredServiceName = null
            }

            override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) {
                registeredServiceName = null
            }

            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                registeredServiceName = null
            }
        }
        runCatching {
            nsdRegistrationListener = listener
            nsd.registerService(serviceInfo, NsdManager.PROTOCOL_DNS_SD, listener)
        }.onFailure {
            nsdRegistrationListener = null
            Log.w(TAG, "NSD registerService failed: ${it.javaClass.simpleName}")
        }
    }

    private fun unregisterNsdServiceSafe() {
        val listener = nsdRegistrationListener
        nsdRegistrationListener = null
        registeredServiceName = null
        if (listener != null) {
            runCatching { getNsdManagerOrNull()?.unregisterService(listener) }
        }
    }

    private fun tryAcquireNsdResolveSlot(): Boolean {
        while (true) {
            val cur = nsdResolveInFlight.get()
            if (cur >= MAX_CONCURRENT_NSD_RESOLVES) return false
            if (nsdResolveInFlight.compareAndSet(cur, cur + 1)) return true
        }
    }

    private fun isSelfLocalAddress(candidateIp: String): Boolean {
        val clean = candidateIp.trim().removePrefix("[").removeSuffix("]").substringBefore('%')
        if (clean.isEmpty()) return false
        if (clean == "127.0.0.1" || clean == "::1" || clean == "0:0:0:0:0:0:0:1") {
            return true
        }
        val currentBound = boundHost?.trim()
        if (!currentBound.isNullOrEmpty() && currentBound.equals(clean, ignoreCase = true)) {
            return true
        }
        return runCatching {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return@runCatching false
            while (interfaces.hasMoreElements()) {
                val iface = interfaces.nextElement()
                if (!iface.isUp) continue
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val ip = addrs.nextElement().hostAddress?.substringBefore('%') ?: continue
                    if (ip.equals(clean, ignoreCase = true)) return@runCatching true
                }
            }
            false
        }.getOrDefault(false)
    }

    @Suppress("DEPRECATION")
    private fun resolveDiscoveredServiceAsync(nsd: NsdManager, foundInfo: NsdServiceInfo) {
        val svcKey = foundInfo.serviceName?.trim().orEmpty()
        if (svcKey.isEmpty() || svcKey == registeredServiceName) return
        if (pendingNsdResolves.size >= MAX_DISCOVERED_PEERS) return
        if (!pendingNsdResolves.add(svcKey)) return
        if (!tryAcquireNsdResolveSlot()) {
            pendingNsdResolves.remove(svcKey)
            return
        }
        val scheduled = executeIoSafely {
            try {
                synchronized(nsdResolveLock) {
                    if (!discovering.get() || closed.get()) return@executeIoSafely
                    val latch = CountDownLatch(1)
                    val dispatched = runCatching {
                        nsd.resolveService(
                            foundInfo,
                            object : NsdManager.ResolveListener {
                                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                                    latch.countDown()
                                }

                                override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                                    try {
                                        val resolvedHost = serviceInfo.host?.hostAddress ?: return
                                        val resolvedPort = serviceInfo.port
                                        if (!LanSyncProtocolSpec.isAllowedLanAddress(resolvedHost)) return
                                        if (resolvedPort !in 1024..65535) return
                                        val svcName = serviceInfo.serviceName ?: return
                                        if (svcName == registeredServiceName) return
                                        if (running.get() && resolvedPort == boundPort && isSelfLocalAddress(resolvedHost)) {
                                            return
                                        }
                                        val extractedPeer = svcName
                                            .removePrefix(LanSyncProtocolSpec.SERVICE_NAME_PREFIX)
                                            .takeIf { LanSyncProtocolSpec.isSafePeerId(it) }
                                            ?: "lan-peer-$resolvedPort"
                                        val peer = DiscoveredPeer(
                                            serviceName = svcName,
                                            host = resolvedHost,
                                            port = resolvedPort,
                                            peerId = extractedPeer,
                                            discoveredAtMs = System.currentTimeMillis(),
                                        )
                                        synchronized(discoveredPeersLock) {
                                            discoveredPeers[svcName] = peer
                                        }
                                        runCatching { onPeerDiscoveredListener?.invoke(peer) }
                                    } finally {
                                        latch.countDown()
                                    }
                                }
                            },
                        )
                        true
                    }.getOrDefault(false)
                    if (dispatched) {
                        runCatching { latch.await(NSD_RESOLVE_TIMEOUT_MS, TimeUnit.MILLISECONDS) }
                    }
                }
            } finally {
                pendingNsdResolves.remove(svcKey)
                nsdResolveInFlight.decrementAndGet()
            }
        }
        if (!scheduled) {
            pendingNsdResolves.remove(svcKey)
            nsdResolveInFlight.decrementAndGet()
        }
    }

    private fun acquireMulticastLockSafe() {
        runCatching {
            val wifi = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
            val lock = multicastLock ?: wifi.createMulticastLock("withyou-lan-nsd").apply {
                setReferenceCounted(false)
                multicastLock = this
            }
            if (!lock.isHeld) {
                lock.acquire()
            }
        }
    }

    private fun releaseMulticastLockSafe() {
        runCatching {
            val lock = multicastLock
            multicastLock = null
            if (lock != null && lock.isHeld) {
                lock.release()
            }
        }
    }

    // =========================================================================
    // V11.7 受控 UDP 48721 局域网广播 + 热点默认网关单播 Probe + 切网监听
    // 严格仅在 running && discovering && expectedSpaceIdHash 非空期间运行，单人 0 发包
    // =========================================================================

    private fun replaceGatewayFallbackUnbindKeyLocked(newKey: ByteArray?) {
        val old = gatewayFallbackUnbindKey
        gatewayFallbackUnbindKey = newKey?.takeIf { it.isNotEmpty() }?.copyOf()
        if (old != null) {
            Arrays.fill(old, 0.toByte())
        }
    }

    private fun copyGatewayFallbackUnbindKey(): ByteArray? = synchronized(lifecycleLock) {
        gatewayFallbackUnbindKey?.copyOf()
    }

    private fun replaceLanAuthKeyLocked(newKey: ByteArray?) {
        val old = expectedLanAuthKey
        expectedLanAuthKey = newKey?.takeIf { it.isNotEmpty() }?.copyOf()
        if (old != null) {
            Arrays.fill(old, 0.toByte())
        }
    }

    private fun copyLanAuthKey(): ByteArray? = synchronized(lifecycleLock) {
        expectedLanAuthKey?.copyOf()
    }

    private fun replaceLanDiscoveryKeyLocked(newKey: ByteArray?) {
        val old = expectedLanDiscoveryKey
        expectedLanDiscoveryKey = newKey?.takeIf { it.isNotEmpty() }?.copyOf()
        if (old != null) {
            Arrays.fill(old, 0.toByte())
        }
    }

    private fun copyLanDiscoveryKey(): ByteArray? = synchronized(lifecycleLock) {
        expectedLanDiscoveryKey?.copyOf()
    }

    private fun allowUdpPacketFromIp(senderIp: String, nowMs: Long): Boolean = synchronized(udpRateLimitLock) {
        val bucket = udpRateLimitByIp[senderIp]
        if (bucket == null || nowMs - bucket.windowStartMs >= UDP_RATE_LIMIT_WINDOW_MS) {
            udpRateLimitByIp[senderIp] = UdpPeerRateBucket(
                windowStartMs = nowMs,
                packetCount = 1,
                lastPongAtMs = bucket?.lastPongAtMs ?: 0L,
            )
            true
        } else if (bucket.packetCount < UDP_MAX_PACKETS_PER_IP_PER_WINDOW) {
            bucket.packetCount++
            true
        } else {
            false
        }
    }

    private fun allowUdpPongToIp(senderIp: String, nowMs: Long): Boolean = synchronized(udpRateLimitLock) {
        val bucket = udpRateLimitByIp[senderIp] ?: UdpPeerRateBucket(
            windowStartMs = nowMs,
            packetCount = 1,
            lastPongAtMs = 0L,
        ).also { udpRateLimitByIp[senderIp] = it }
        if (nowMs - bucket.lastPongAtMs < UDP_PONG_COOLDOWN_MS) {
            false
        } else {
            bucket.lastPongAtMs = nowMs
            true
        }
    }

    private fun startUdpDiscoveryLocked(): Boolean {
        if (!running.get() || closed.get()) return false
        if (expectedSpaceIdHash.isEmpty() || boundPort !in 1024..65535) return false
        if (udpDiscoveryRunning.get() && udpSocket?.isClosed == false) return true

        val sock = try {
            DatagramSocket(null).apply {
                reuseAddress = true
                broadcast = true
                soTimeout = UDP_RECV_POLL_TIMEOUT_MS
                try {
                    bind(InetSocketAddress(LanSyncProtocolSpec.UDP_DISCOVERY_PORT))
                } catch (_: IOException) {
                    bind(InetSocketAddress(0))
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "UDP discovery socket bind failed: ${t.javaClass.simpleName}")
            return false
        }

        // P0-02 + P1-NET-02: 仅当本机无独立热点/第二局域网口（不仅查 HOTSPOT_IFACE_PREFIXES，
        // 亦校验是否存在不在 wifiNetInfo.ipv4Subnets 且网卡名异于 wifiNetInfo.interfaceName 的非蜂窝活跃接口）时，
        // 才将主 udpSocket 绑定到活跃 Wi-Fi Network；存在独立热点/第二 LAN 口时主 socket 保持通配绑定防 netd 隔离。
        val wifiNetInfo = findWifiNetworkInfo(appContext)
        val localCandidates = collectLocalInterfaceIpv4Candidates()
        val hasIndependentLanIface = hasIndependentNonWifiLanInterface(
            localCandidates = localCandidates,
            wifiIfaceName = wifiNetInfo?.interfaceName,
            wifiSubnets = wifiNetInfo?.ipv4Subnets.orEmpty(),
        )
        if (!hasIndependentLanIface && wifiNetInfo != null) {
            bindDatagramSocketToNetworkObject(wifiNetInfo.network, sock)
        }

        val myGen = udpDiscoveryGen.incrementAndGet()
        udpSocket = sock
        udpDiscoveryRunning.set(true)
        val recvScheduled = executeDaemonLoopSafely { udpReceiveLoop(sock, myGen) }
        val beaconScheduled = executeDaemonLoopSafely { udpBeaconLoop(sock, myGen) }
        if (!recvScheduled || !beaconScheduled) {
            if (udpDiscoveryGen.get() == myGen) {
                udpDiscoveryRunning.set(false)
                udpSocket = null
            }
            runCatching { sock.close() }
            return false
        }
        return true
    }

    private fun stopUdpDiscoveryLocked() {
        udpDiscoveryGen.incrementAndGet()
        udpDiscoveryRunning.set(false)
        val sock = udpSocket
        udpSocket = null
        if (sock != null) {
            runCatching { sock.close() }
        }
    }

    private fun startNetworkWatcherLocked() {
        if (!running.get() || closed.get()) return
        if (!networkWatcherRunning.compareAndSet(false, true)) return
        val myGen = networkWatcherGen.incrementAndGet()
        if (!executeDaemonLoopSafely { networkWatchLoop(myGen) }) {
            if (networkWatcherGen.get() == myGen) {
                networkWatcherRunning.set(false)
            }
        }
    }

    /**
     * P0-03 + P1-NET-01: 轻量周期检测本机网卡与 Wi-Fi 网关指纹变化（带代际令牌防停启竞态泄漏与误杀）：
     * 解决开启手机个人热点（SoftAP）或连入无外网热点时 Android 不触发 DefaultNetwork 变化回调的死角。
     */
    private fun networkWatchLoop(myGen: Long) {
        var lastFingerprint = currentNetworkFingerprint()
        try {
            while (networkWatcherGen.get() == myGen && networkWatcherRunning.get() && running.get() && !closed.get()) {
                val deadlineMs = System.currentTimeMillis() + NETWORK_WATCH_INTERVAL_MS
                while (System.currentTimeMillis() < deadlineMs) {
                    if (networkWatcherGen.get() != myGen || !networkWatcherRunning.get() || !running.get() || closed.get()) {
                        return
                    }
                    try {
                        Thread.sleep(UDP_BEACON_SLEEP_SLICE_MS)
                    } catch (_: InterruptedException) {
                        return
                    }
                }
                if (networkWatcherGen.get() != myGen || !networkWatcherRunning.get() || !running.get() || closed.get()) {
                    return
                }
                val nextFingerprint = currentNetworkFingerprint()
                if (nextFingerprint != lastFingerprint) {
                    lastFingerprint = nextFingerprint
                    handleLocalNetworkChanged()
                }
            }
        } finally {
            if (networkWatcherGen.get() == myGen) {
                networkWatcherRunning.set(false)
            }
        }
    }

    private fun handleLocalNetworkChanged() {
        if (!running.get() || closed.get()) return
        discoveryStartedAtMs.set(System.currentTimeMillis())
        val refreshedHost = findLocalLanIpAddress()
        boundHost = refreshedHost
        pruneStaleDiscoveredPeersNow()

        var shouldSendProbe = false
        synchronized(lifecycleLock) {
            if (!running.get() || closed.get()) return
            unregisterNsdServiceSafe()
            registerNsdServiceSafe(localPeerId, boundPort)
            if (discovering.get()) {
                val prevNsd = nsdDiscoveryListener
                nsdDiscoveryListener = null
                if (prevNsd != null) {
                    runCatching { getNsdManagerOrNull()?.stopServiceDiscovery(prevNsd) }
                }
                startNsdDiscoveryLocked()
                // 切网或开/关热点时重建 UDP socket 以适配最新 Wi-Fi Network 绑定
                if (expectedSpaceIdHash.isNotEmpty()) {
                    stopUdpDiscoveryLocked()
                    if (startUdpDiscoveryLocked()) {
                        shouldSendProbe = true
                    }
                }
            }
        }
        if (shouldSendProbe) {
            executeIoSafely { sendUdpProbeBurstOnce() }
        }
        val diag = getLocalLanDiagnostics()
        runCatching { onLocalNetworkChangedListener?.invoke(diag) }
    }

    private fun udpReceiveLoop(sock: DatagramSocket, myGen: Long) {
        val buf = ByteArray(LanSyncProtocolSpec.MAX_UDP_DISCOVERY_PACKET_BYTES)
        while (udpDiscoveryGen.get() == myGen && udpDiscoveryRunning.get() && running.get() && discovering.get() && !closed.get() && !sock.isClosed) {
            try {
                val datagram = DatagramPacket(buf, buf.size)
                sock.receive(datagram)
                if (udpDiscoveryGen.get() != myGen || !udpDiscoveryRunning.get() || !running.get() || !discovering.get() || closed.get()) {
                    break
                }
                handleIncomingUdpDatagram(sock, datagram)
            } catch (_: SocketTimeoutException) {
                // 正常超时轮询退出条件
            } catch (_: IOException) {
                if (udpDiscoveryGen.get() != myGen || !udpDiscoveryRunning.get() || closed.get() || sock.isClosed) break
            } catch (_: Throwable) {
                if (udpDiscoveryGen.get() != myGen || !udpDiscoveryRunning.get() || closed.get() || sock.isClosed) break
            }
        }
    }

    private fun handleIncomingUdpDatagram(replySock: DatagramSocket, datagram: DatagramPacket) {
        val senderIp = datagram.address?.hostAddress?.substringBefore('%') ?: return
        if (!LanSyncProtocolSpec.isAllowedLanAddress(senderIp)) return
        val nowMs = System.currentTimeMillis()
        if (!allowUdpPacketFromIp(senderIp, nowMs)) return

        val discKey = copyLanDiscoveryKey()
        try {
            val isProbe: Boolean
            val remotePeerId: String
            val remoteWsPort: Int
            val packetAuthenticated: Boolean
            if (discKey != null && discKey.isNotEmpty()) {
                // R1-S-02: 持有 lanDiscoveryKey 时强制只接受并验签时间轮转认证包，拒收任何明文静态包
                val authPacket = LanSyncProtocolSpec.decodeAuthenticatedUdpDiscoveryPacket(
                    datagram.data,
                    datagram.length,
                ) ?: return
                val offset = authenticatedClockOffsetMs
                val validNow = LanSyncProtocolSpec.verifyAuthenticatedUdpDiscoveryPacket(authPacket, discKey, nowMs)
                val validCalibrated = !validNow && offset != 0L &&
                    LanSyncProtocolSpec.verifyAuthenticatedUdpDiscoveryPacket(authPacket, discKey, nowMs + offset)
                if (!validNow && !validCalibrated) {
                    return
                }
                isProbe = authPacket.isProbe
                remotePeerId = authPacket.peerId
                remoteWsPort = authPacket.wsPort
                packetAuthenticated = true
            } else {
                val packet = LanSyncProtocolSpec.decodeUdpDiscoveryPacket(datagram.data, datagram.length) ?: return
                val expectedHash = expectedSpaceIdHash
                if (expectedHash.isEmpty() || !constantTimeAsciiEquals(packet.spaceIdHash, expectedHash)) {
                    return
                }
                isProbe = packet.isProbe
                remotePeerId = packet.peerId
                remoteWsPort = packet.wsPort
                packetAuthenticated = false
            }

            if (remotePeerId == localPeerId) return
            if (remoteWsPort == boundPort && isSelfLocalAddress(senderIp)) return

            // R1-S-16: 严禁未认证 UDP 包覆盖已连接活跃伴侣 Peer 的端点地址，防范 udp:<peerId> 劫持
            if (!packetAuthenticated) {
                val connectedDifferentHost = sessions.values.any {
                    it.isAlive() && it.peerId == remotePeerId && it.remoteHost != senderIp
                }
                if (connectedDifferentHost) return
            }

            val svcKey = "udp:$remotePeerId"
            val peer = DiscoveredPeer(
                serviceName = "${LanSyncProtocolSpec.SERVICE_NAME_PREFIX}$remotePeerId",
                host = senderIp,
                port = remoteWsPort,
                peerId = remotePeerId,
                discoveredAtMs = nowMs,
            )
            synchronized(discoveredPeersLock) {
                discoveredPeers[svcKey] = peer
            }
            runCatching { onPeerDiscoveredListener?.invoke(peer) }

            // 收到 PROBE 且未触及单源回复限频时向来源 IP:Port 单播 PONG（防 UDP 反射放大）
            if (isProbe && boundPort in 1024..65535 && allowUdpPongToIp(senderIp, nowMs)) {
                val effectiveNowMs = nowMs + authenticatedClockOffsetMs
                val pongBytes = if (discKey != null && discKey.isNotEmpty()) {
                    runCatching {
                        LanSyncProtocolSpec.encodeAuthenticatedUdpDiscoveryPacket(
                            isProbe = false,
                            discoveryKey = discKey,
                            peerId = localPeerId,
                            wsPort = boundPort,
                            epochMinute = effectiveNowMs / LanSyncProtocolSpec.UDP_EPOCH_BUCKET_MS,
                        )
                    }.getOrNull()
                } else {
                    val expectedHash = expectedSpaceIdHash
                    if (expectedHash.isNotEmpty()) {
                        runCatching {
                            LanSyncProtocolSpec.encodeUdpDiscoveryPacket(
                                isProbe = false,
                                spaceIdHash = expectedHash,
                                peerId = localPeerId,
                                wsPort = boundPort,
                            )
                        }.getOrNull()
                    } else {
                        null
                    }
                }
                if (pongBytes != null && !replySock.isClosed) {
                    val replyPort = if (datagram.port in 1..65535) {
                        datagram.port
                    } else {
                        LanSyncProtocolSpec.UDP_DISCOVERY_PORT
                    }
                    runCatching {
                        replySock.send(DatagramPacket(pongBytes, pongBytes.size, datagram.address, replyPort))
                    }
                }
            }
        } finally {
            discKey?.let { Arrays.fill(it, 0.toByte()) }
        }
    }

    private fun udpBeaconLoop(sock: DatagramSocket, myGen: Long) {
        var lastObservedNonce = rescanNonce.get()
        while (udpDiscoveryGen.get() == myGen && udpDiscoveryRunning.get() && running.get() && discovering.get() && !closed.get() && !sock.isClosed) {
            try {
                pruneStaleDiscoveredPeersNow()
                sendUdpProbeBurstWithSocket(sock)

                // 3 秒无任何可达发现与活跃连接时，尝试向候选热点网关（真实 Wi-Fi 网关及推断 .1）:48720 直连兜底。
                maybeAttemptGatewayDirectFallback()

                val deadlineMs = System.currentTimeMillis() + UDP_BEACON_INTERVAL_MS
                while (System.currentTimeMillis() < deadlineMs) {
                    if (udpDiscoveryGen.get() != myGen || !udpDiscoveryRunning.get() || !running.get() || !discovering.get() || closed.get() || sock.isClosed) {
                        return
                    }
                    val currentNonce = rescanNonce.get()
                    if (currentNonce != lastObservedNonce) {
                        lastObservedNonce = currentNonce
                        break
                    }
                    try {
                        Thread.sleep(UDP_BEACON_SLEEP_SLICE_MS)
                    } catch (_: InterruptedException) {
                        return
                    }
                }
            } catch (_: Throwable) {
                if (udpDiscoveryGen.get() != myGen || !udpDiscoveryRunning.get() || closed.get() || sock.isClosed) break
            }
        }
    }

    private fun sendUdpProbeBurstOnce() {
        val sock = udpSocket ?: return
        if (!udpDiscoveryRunning.get() || !running.get() || !discovering.get() || closed.get() || sock.isClosed) {
            return
        }
        sendUdpProbeBurstWithSocket(sock)
    }

    private fun sendUdpProbeBurstWithSocket(sock: DatagramSocket) {
        val spaceHash = expectedSpaceIdHash
        val peerId = localPeerId
        val wsPort = boundPort
        if (spaceHash.isEmpty() || wsPort !in 1024..65535) return
        val discKey = copyLanDiscoveryKey()
        val effectiveNowMs = System.currentTimeMillis() + authenticatedClockOffsetMs
        val probeBytes = try {
            if (discKey != null && discKey.isNotEmpty()) {
                // R1-S-02: 仅发时间轮转认证标签包，严禁在广播中暴露静态 spaceIdHash
                runCatching {
                    LanSyncProtocolSpec.encodeAuthenticatedUdpDiscoveryPacket(
                        isProbe = true,
                        discoveryKey = discKey,
                        peerId = peerId,
                        wsPort = wsPort,
                        epochMinute = effectiveNowMs / LanSyncProtocolSpec.UDP_EPOCH_BUCKET_MS,
                    )
                }.getOrNull()
            } else {
                runCatching {
                    LanSyncProtocolSpec.encodeUdpDiscoveryPacket(
                        isProbe = true,
                        spaceIdHash = spaceHash,
                        peerId = peerId,
                        wsPort = wsPort,
                    )
                }.getOrNull()
            }
        } finally {
            discKey?.let { Arrays.fill(it, 0.toByte()) }
        } ?: return

        val targets = LinkedHashSet<InetAddress>()
        for (bcast in findLocalBroadcastAddresses()) {
            targets.add(bcast)
        }
        for (gw in findCandidateGatewayIpv4s(appContext)) {
            if (LanSyncProtocolSpec.isAllowedLanAddress(gw) && !isSelfLocalAddress(gw)) {
                runCatching { InetAddress.getByName(gw) }.getOrNull()?.let { targets.add(it) }
            }
        }

        for (target in targets) {
            if (!udpDiscoveryRunning.get() || closed.get() || sock.isClosed) break
            runCatching {
                sock.send(
                    DatagramPacket(
                        probeBytes,
                        probeBytes.size,
                        target,
                        LanSyncProtocolSpec.UDP_DISCOVERY_PORT,
                    ),
                )
            }
        }

        // P0-02 + P1-NET-02: 当本机存在独立热点/第二局域网口且同时连着上游 Wi-Fi 时，主 udpSocket 保持通配绑定，
        // 额外用短暂绑定到 Wi-Fi Network 的伴随 DatagramSocket 向 Wi-Fi 广播/网关探测并回收 PONG。
        val wifiNetInfo = findWifiNetworkInfo(appContext)
        val hasIndependentLanIface = hasIndependentNonWifiLanInterface(
            localCandidates = collectLocalInterfaceIpv4Candidates(),
            wifiIfaceName = wifiNetInfo?.interfaceName,
            wifiSubnets = wifiNetInfo?.ipv4Subnets.orEmpty(),
        )
        if (hasIndependentLanIface && wifiNetInfo != null) {
            val wifiNet = wifiNetInfo.network
            runCatching {
                DatagramSocket(null).use { wifiSock ->
                    wifiSock.reuseAddress = true
                    wifiSock.broadcast = true
                    wifiSock.soTimeout = 200
                    wifiSock.bind(InetSocketAddress(0))
                    if (bindDatagramSocketToNetworkObject(wifiNet, wifiSock)) {
                        for (target in targets) {
                            if (!udpDiscoveryRunning.get() || closed.get()) break
                            runCatching {
                                wifiSock.send(
                                    DatagramPacket(
                                        probeBytes,
                                        probeBytes.size,
                                        target,
                                        LanSyncProtocolSpec.UDP_DISCOVERY_PORT,
                                    ),
                                )
                            }
                        }
                        val recvBuf = ByteArray(LanSyncProtocolSpec.MAX_UDP_DISCOVERY_PACKET_BYTES)
                        val recvPkt = DatagramPacket(recvBuf, recvBuf.size)
                        runCatching {
                            wifiSock.receive(recvPkt)
                            handleIncomingUdpDatagram(wifiSock, recvPkt)
                        }
                    }
                }
            }
        }
    }

    private fun pruneStaleDiscoveredPeersNow(): Boolean {
        val nowMs = System.currentTimeMillis()
        val activeConnectedPeerIds = sessions.values
            .filter { it.isAlive() }
            .map { it.peerId }
            .toSet()
        val localCandidates = collectLocalInterfaceIpv4Candidates()
        val gatewayCandidates = findCandidateGatewayIpv4s(appContext)
        val removedKeys = synchronized(discoveredPeersLock) {
            val staleKeys = pruneStaleOrUnreachablePeers(
                peers = discoveredPeers,
                activeConnectedPeerIds = activeConnectedPeerIds,
                localCandidates = localCandidates,
                gatewayCandidates = gatewayCandidates,
                nowMs = nowMs,
                ttlMs = DISCOVERED_PEER_TTL_MS,
            )
            for (k in staleKeys) {
                discoveredPeers.remove(k)
            }
            staleKeys
        }
        return removedKeys.isNotEmpty()
    }

    private fun maybeAttemptGatewayDirectFallback() {
        if (!running.get() || !discovering.get() || closed.get()) return
        if (sessions.values.any { it.isAlive() }) return
        // P0-03: 先清理超过 TTL 或跨网段不可达的陈旧发现缓存，绝不因旧缓存永久跳过热点网关直连兜底
        pruneStaleDiscoveredPeersNow()
        val hasReachableDiscovered = synchronized(discoveredPeersLock) { discoveredPeers.isNotEmpty() }
        if (hasReachableDiscovered) return
        val now = System.currentTimeMillis()
        if (now - discoveryStartedAtMs.get() < GATEWAY_DIRECT_FALLBACK_DELAY_MS) return
        val prevAttempt = lastGatewayDirectProbeMs.get()
        if (now - prevAttempt < GATEWAY_DIRECT_RETRY_COOLDOWN_MS) return
        val gateways = findCandidateGatewayIpv4s(appContext)
            .filter { LanSyncProtocolSpec.isAllowedLanAddress(it) && !isSelfLocalAddress(it) }
        if (gateways.isEmpty()) return
        val spaceHash = expectedSpaceIdHash
        if (spaceHash.isEmpty()) return
        if (!lastGatewayDirectProbeMs.compareAndSet(prevAttempt, now)) return

        executeIoSafely {
            val unbindKey = copyGatewayFallbackUnbindKey()
            val authKey = copyLanAuthKey()
            try {
                for (gw in gateways) {
                    if (!running.get() || closed.get() || sessions.values.any { it.isAlive() }) return@executeIoSafely
                    try {
                        val connectedPeer = connectToPeer(
                            host = gw,
                            port = LanSyncProtocolSpec.DEFAULT_LAN_PORT,
                            localPeerId = localPeerId,
                            spaceIdHash = spaceHash,
                            unbindKey = unbindKey,
                            lanAuthKey = authKey,
                        )
                        val peer = DiscoveredPeer(
                            serviceName = "${LanSyncProtocolSpec.SERVICE_NAME_PREFIX}$connectedPeer",
                            host = gw,
                            port = LanSyncProtocolSpec.DEFAULT_LAN_PORT,
                            peerId = connectedPeer,
                            discoveredAtMs = System.currentTimeMillis(),
                        )
                        synchronized(discoveredPeersLock) {
                            discoveredPeers["gw:$connectedPeer"] = peer
                        }
                        runCatching { onPeerDiscoveredListener?.invoke(peer) }
                        return@executeIoSafely
                    } catch (skew: ClockSkewAuthException) {
                        // P1-NET-06 & P2-R3-03: 绝不静默吞掉网关兜底触发的 CLOCK_SKEW，立即向 Flutter 上报带 spaceIdHash 的诊断事件
                        runCatching {
                            onAuthDiagnosticListener?.invoke(
                                LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW,
                                gw,
                                LanSyncProtocolSpec.DEFAULT_LAN_PORT,
                                mapOf(
                                    "authError" to skew.authError,
                                    "serverTsMs" to skew.serverTsMs,
                                    "localTsMs" to skew.localTsMs,
                                    "spaceIdHash" to spaceHash,
                                    "source" to "gateway_fallback",
                                ),
                            )
                        }
                        return@executeIoSafely
                    } catch (unverified: UnverifiedSpaceUnboundException) {
                        // P1-NET-06: 网关兜底遇到未验签 410 时上报 lan_auth_error 核实提示（绝不静默丢弃、绝不伪装成已验签解绑）
                        runCatching {
                            onAuthDiagnosticListener?.invoke(
                                "UNVERIFIED_SPACE_UNBOUND",
                                gw,
                                LanSyncProtocolSpec.DEFAULT_LAN_PORT,
                                mapOf(
                                    "unverifiedSpaceUnbound" to true,
                                    "verified" to false,
                                    "statusCode" to LanSyncProtocolSpec.HTTP_STATUS_GONE,
                                    "spaceIdHash" to unverified.spaceIdHash,
                                    "source" to "gateway_fallback",
                                ),
                            )
                        }
                        return@executeIoSafely
                    } catch (_: LanSyncProtocolSpec.SpaceUnboundException) {
                        // 已由 connectToPeer 触发 onSpaceUnboundListener，停止继续试其他网关
                        return@executeIoSafely
                    } catch (_: Throwable) {
                        // 当前候选网关未运行服务或拒连时继续尝试下一候选，绝不影响本地监听与继续发现
                    }
                }
            } finally {
                if (unbindKey != null) {
                    Arrays.fill(unbindKey, 0.toByte())
                }
                if (authKey != null) {
                    Arrays.fill(authKey, 0.toByte())
                }
            }
        }
    }

    private fun currentNetworkFingerprint(): String {
        val ips = findLocalLanIpAddresses().joinToString(",")
        val gw = findDefaultGatewayIpv4().orEmpty()
        return "$ips|$gw"
    }

    /**
     * 通过运行时反射注册 `ConnectivityManager.OnNetworkActiveListener`（零编译期依赖，兼容纯 JVM 单测），
     * 切网/连上热点时立即触发重扫；[stopDiscoveryLocked] 与 [stopInternal] 必注销防泄漏。
     */
    private fun registerNetworkChangeMonitorSafe() {
        if (networkActiveListenerProxy != null) return
        runCatching {
            val cm = appContext.getSystemService("connectivity") ?: return
            val listenerClass = Class.forName("android.net.ConnectivityManager\$OnNetworkActiveListener")
            val addMethod = cm.javaClass.getMethod("addDefaultNetworkActiveListener", listenerClass)
            val proxy = Proxy.newProxyInstance(
                listenerClass.classLoader,
                arrayOf(listenerClass),
            ) { _, method, _ ->
                if (method.name == "onNetworkActive" && running.get() && discovering.get() && !closed.get()) {
                    executeIoSafely { triggerRescan() }
                }
                null
            }
            addMethod.invoke(cm, proxy)
            networkActiveListenerProxy = proxy
        }
    }

    private fun unregisterNetworkChangeMonitorSafe() {
        val proxy = networkActiveListenerProxy ?: return
        networkActiveListenerProxy = null
        runCatching {
            val cm = appContext.getSystemService("connectivity") ?: return
            val listenerClass = Class.forName("android.net.ConnectivityManager\$OnNetworkActiveListener")
            val removeMethod = cm.javaClass.getMethod("removeDefaultNetworkActiveListener", listenerClass)
            removeMethod.invoke(cm, proxy)
        }
    }

    enum class LanInterfaceKind {
        VPN_OR_CELLULAR,
        HOTSPOT,
        PREFERRED_LAN,
        OTHER,
    }

    data class InterfaceIpv4Candidate(
        val ifaceName: String,
        val ipv4: String,
        val prefixLength: Int = -1,
    )

    internal data class WifiNetworkInfo(
        val network: Any,
        val interfaceName: String?,
        val ipv4Subnets: List<Pair<String, Int>>,
        val gatewayIpv4: String?,
        val matchesTargetSubnet: Boolean,
    )

    companion object {
        private const val TAG = "LanSyncServerController"
        private const val ACCEPT_POLL_TIMEOUT_MS = 1_500
        private const val CONNECT_TIMEOUT_MS = 5_000
        private const val FALLBACK_DIRECT_CONNECT_TIMEOUT_MS = 2_500
        private const val HANDSHAKE_TIMEOUT_MS = 5_000
        private const val IDLE_READ_TIMEOUT_MS = 30_000
        private const val FRAME_BODY_TIMEOUT_MS = 30_000L
        private const val CLOSE_FLUSH_TIMEOUT_MS = 200
        private const val UNBIND_GRACEFUL_FLUSH_WINDOW_MS = 80L
        private const val NSD_RESOLVE_TIMEOUT_MS = 3_000L
        private const val IO_BUFFER_BYTES = 16 * 1024
        private const val INITIAL_FRAGMENT_BUFFER_BYTES = 4 * 1024
        private const val FRAGMENT_BUFFER_SHRINK_THRESHOLD_BYTES = 256 * 1024
        // P1-NET-01: 放宽常驻后台循环槽位至 8（acceptLoop/udpReceive/udpBeacon/networkWatch + 切网/重启过渡裕量），配合 allowCoreThreadTimeOut 空闲零线程
        private const val DAEMON_LOOP_POOL_SIZE = 8
        // 对齐并发连接读写与短任务上限（独立于常驻循环 daemonLoopExecutor），配合 allowCoreThreadTimeOut(true) 空闲零线程
        private const val IO_MAX_POOL_SIZE = 32
        private const val IO_CORE_POOL_SIZE = IO_MAX_POOL_SIZE
        private const val IO_KEEP_ALIVE_SECONDS = 30L
        private const val IO_QUEUE_CAPACITY = 32
        private const val UDP_RECV_POLL_TIMEOUT_MS = 1_000
        private const val UDP_BEACON_INTERVAL_MS = 2_500L
        private const val NETWORK_WATCH_INTERVAL_MS = 2_500L
        private const val UDP_BEACON_SLEEP_SLICE_MS = 250L
        private const val UDP_RATE_LIMIT_WINDOW_MS = 1_000L
        private const val UDP_MAX_PACKETS_PER_IP_PER_WINDOW = 8
        private const val UDP_PONG_COOLDOWN_MS = 400L
        private const val MAX_UDP_RATE_LIMIT_IPS = 128
        private const val GATEWAY_DIRECT_FALLBACK_DELAY_MS = 3_000L
        private const val GATEWAY_DIRECT_RETRY_COOLDOWN_MS = 12_000L
        const val DISCOVERED_PEER_TTL_MS = 20_000L
        private const val MAX_CONCURRENT_PEERS = 8
        private const val MAX_PRE_AUTH_CONNECTIONS = 8
        private const val MAX_INBOUND_PER_PEER = 2
        private const val MAX_ACKED_OFFSETS = 256
        private const val MAX_DISCOVERED_PEERS = 64
        private const val MAX_CONCURRENT_NSD_RESOLVES = 4
        private const val MAX_MISSED_PONGS = 2
        private const val MAX_EMPTY_CONTINUATION_FRAMES = 4
        private const val TRANSPORT_CELLULAR = 0
        private const val TRANSPORT_WIFI = 1
        private const val TRANSPORT_VPN = 4
        private val PING_PAYLOAD = byteArrayOf('w'.code.toByte(), 'y'.code.toByte())

        // P0-03(b): 全面补齐国内/国际 Android 蜂窝与 VPN 虚拟网卡前缀，严防蜂窝 10.x 私网污染局域网地址
        internal val VPN_OR_CELLULAR_IFACE_PREFIXES = listOf(
            "tun",
            "tap",
            "ppp",
            "rmnet",
            "v4-rmnet",
            "r_rmnet",
            "ccmni",
            "v4-ccmni",
            "clat",
            "iwlan",
            "epdg",
            "wg",
            "utun",
            "tailscale",
            "ipsec",
            "pdp",
            "v4-pdp",
            "wwan",
            "v4-wwan",
            "seth_lte",
            "balong",
            "qmi",
            "dummy",
            "lo",
        )

        // P0-03(a): 全面覆盖小米/华为/OPPO/vivo/三星/高通/联发科 SoftAP 热点网卡前缀
        internal val HOTSPOT_IFACE_PREFIXES = listOf(
            "softap",
            "ap_br",
            "ap",
            "swlan",
            "wlan1",
            "wlan2",
            "br0",
            "bridge",
            "p2p",
            "uap",
            "sap",
            "tether",
            "rndis",
        )

        internal val PREFERRED_LAN_IFACE_PREFIXES = listOf(
            "softap",
            "ap_br",
            "ap",
            "swlan",
            "wlan",
            "br",
            "bridge",
            "p2p",
            "uap",
            "sap",
            "tether",
            "rndis",
            "eth",
            "en",
        )

        /** 纯函数分类网卡类型：蜂窝/VPN 黑名单最高优先一票否决，其次热点 SoftAP，其次 Wi-Fi/桥接/有线，最后其他。 */
        fun classifyInterfaceName(ifaceName: String?): LanInterfaceKind {
            val lower = ifaceName?.trim()?.lowercase(Locale.ROOT).orEmpty()
            if (lower.isEmpty()) return LanInterfaceKind.OTHER
            if (VPN_OR_CELLULAR_IFACE_PREFIXES.any { lower.startsWith(it) }) {
                return LanInterfaceKind.VPN_OR_CELLULAR
            }
            if (HOTSPOT_IFACE_PREFIXES.any { lower.startsWith(it) }) {
                return LanInterfaceKind.HOTSPOT
            }
            if (PREFERRED_LAN_IFACE_PREFIXES.any { lower.startsWith(it) }) {
                return LanInterfaceKind.PREFERRED_LAN
            }
            return LanInterfaceKind.OTHER
        }

        /**
         * 纯函数排序与过滤候选局域网 IPv4：
         * - 严格屏蔽蜂窝/VPN 黑名单及非私网地址；
         * - 按 热点 AP > Wi-Fi/桥接/有线 > 其他私网 > 169.254.* 排序并去重，确保并发 Wi-Fi+热点时完整保留全部候选。
         */
        fun orderLocalLanIpCandidates(candidates: List<InterfaceIpv4Candidate>): List<String> {
            val hotspotPrivate = LinkedHashSet<String>()
            val wifiOrEthPrivate = LinkedHashSet<String>()
            val fallbackPrivate = LinkedHashSet<String>()
            val fallbackLinkLocal = LinkedHashSet<String>()
            for (entry in candidates) {
                val ip = entry.ipv4.trim()
                if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
                val kind = classifyInterfaceName(entry.ifaceName)
                if (kind == LanInterfaceKind.VPN_OR_CELLULAR) continue
                when {
                    ip.startsWith("169.254.") -> fallbackLinkLocal.add(ip)
                    kind == LanInterfaceKind.HOTSPOT -> hotspotPrivate.add(ip)
                    kind == LanInterfaceKind.PREFERRED_LAN -> wifiOrEthPrivate.add(ip)
                    else -> fallbackPrivate.add(ip)
                }
            }
            val ordered = ArrayList<String>(
                hotspotPrivate.size + wifiOrEthPrivate.size + fallbackPrivate.size + fallbackLinkLocal.size,
            )
            ordered.addAll(hotspotPrivate)
            for (ip in wifiOrEthPrivate) {
                if (!ordered.contains(ip)) ordered.add(ip)
            }
            for (ip in fallbackPrivate) {
                if (!ordered.contains(ip)) ordered.add(ip)
            }
            for (ip in fallbackLinkLocal) {
                if (!ordered.contains(ip)) ordered.add(ip)
            }
            return ordered
        }

        /** 解析点分十进制 IPv4 为 32 位大端 Int；非法格式返回 null。 */
        fun ipv4ToIntOrNull(ipv4: String?): Int? {
            val clean = ipv4?.trim().orEmpty()
            val parts = clean.split('.')
            if (parts.size != 4) return null
            var result = 0
            for (part in parts) {
                if (part.isEmpty() || part.length > 3) return null
                val octet = part.toIntOrNull() ?: return null
                if (octet !in 0..255) return null
                result = (result shl 8) or octet
            }
            return result
        }

        private fun intToIpv4BigEndian(value: Int): String {
            val b0 = (value ushr 24) and 0xFF
            val b1 = (value ushr 16) and 0xFF
            val b2 = (value ushr 8) and 0xFF
            val b3 = value and 0xFF
            return "$b0.$b1.$b2.$b3"
        }

        /**
         * P0-03(c): 当 `InterfaceAddress.broadcast == null` 时，按 IPv4 与 `prefixLength`（8..30）
         * 通过位运算精确计算子网定向广播地址（如 `192.168.43.1/24` -> `192.168.43.255`、`172.20.10.2/28` -> `172.20.10.15`）。
         */
        fun computeDirectedBroadcastIpv4(ipv4: String, prefixLength: Int): String? {
            if (prefixLength !in 8..30) return null
            val ipInt = ipv4ToIntOrNull(ipv4) ?: return null
            val mask = (-1) shl (32 - prefixLength)
            val bcastInt = ipInt or mask.inv()
            return intToIpv4BigEndian(bcastInt)
        }

        /** 判断目标 IPv4 与本地 IPv4 是否位于同一子网（支持精确 prefixLength，默认 /24）。 */
        fun isIpv4InSubnet(targetIpv4: String, localIpv4: String, prefixLength: Int = 24): Boolean {
            val targetInt = ipv4ToIntOrNull(targetIpv4) ?: return false
            val localInt = ipv4ToIntOrNull(localIpv4) ?: return false
            val safePrefix = if (prefixLength in 8..30) prefixLength else 24
            val mask = (-1) shl (32 - safePrefix)
            return (targetInt and mask) == (localInt and mask)
        }

        /**
         * P0-02(b): 根据本机作为客户端连入的 Wi-Fi/LAN 私网 IPv4 推断常见热点默认网关（如 `x.x.x.1`：
         * `192.168.43.1` / `192.168.137.1` / `172.20.10.1`），自动跳过热点 AP 本机自身、本机已是 `.1`、
         * `169.254.*` 链路本地地址及 Android 模拟器 `10.0.2.*`。
         */
        fun inferHotspotGatewayCandidates(candidates: List<InterfaceIpv4Candidate>): List<String> {
            val localIps = candidates.map { it.ipv4.trim() }.toSet()
            val out = LinkedHashSet<String>()
            for (entry in candidates) {
                val ip = entry.ipv4.trim()
                if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
                if (ip.startsWith("169.254.") || ip.startsWith("10.0.2.")) continue
                val kind = classifyInterfaceName(entry.ifaceName)
                if (kind == LanInterfaceKind.VPN_OR_CELLULAR || kind == LanInterfaceKind.HOTSPOT) continue
                val parts = ip.split('.')
                if (parts.size != 4) continue
                if (parts[3] == "1") continue
                val inferred = "${parts[0]}.${parts[1]}.${parts[2]}.1"
                if (inferred !in localIps && LanSyncProtocolSpec.isAllowedLanAddress(inferred)) {
                    out.add(inferred)
                }
            }
            return ArrayList(out)
        }

        /**
         * 纯函数从多来源挑选安全的 Wi-Fi 局域网默认网关：
         * 1. `ConnectivityManager.allNetworks` 中含 `TRANSPORT_WIFI` 的非蜂窝/非 VPN 网卡网关；
         * 2. `WifiManager.dhcpInfo.gateway`（过滤 0 与本机 IP）；
         * 3. `/proc/net/route` 非黑名单网卡默认路由；
         * 4. 根据当前 Wi-Fi 本机 IPv4 推断的热点 `.1` 网关兜底。
         */
        fun selectPreferredWifiGateway(
            wifiNetworkGateways: List<Pair<String?, String>>,
            dhcpGateway: String?,
            procRouteGateway: String?,
            localCandidates: List<InterfaceIpv4Candidate>,
        ): String? {
            val localIps = localCandidates.map { it.ipv4.trim() }.toSet()
            for ((ifaceName, rawGw) in wifiNetworkGateways) {
                if (classifyInterfaceName(ifaceName) == LanInterfaceKind.VPN_OR_CELLULAR) continue
                val gw = rawGw.trim()
                if (gw.isNotEmpty() && gw !in localIps && LanSyncProtocolSpec.isAllowedLanAddress(gw)) {
                    return gw
                }
            }
            val cleanDhcp = dhcpGateway?.trim().orEmpty()
            if (cleanDhcp.isNotEmpty() && cleanDhcp !in localIps && LanSyncProtocolSpec.isAllowedLanAddress(cleanDhcp)) {
                return cleanDhcp
            }
            val cleanProc = procRouteGateway?.trim().orEmpty()
            if (cleanProc.isNotEmpty() && cleanProc !in localIps && LanSyncProtocolSpec.isAllowedLanAddress(cleanProc)) {
                return cleanProc
            }
            return inferHotspotGatewayCandidates(localCandidates).firstOrNull()
        }

        /** 判断已发现 Peer 地址是否仍在本机当前任一活跃局域网子网或候选网关可达范围内。 */
        fun isPeerReachableFromLocalCandidates(
            peerHost: String,
            localCandidates: List<InterfaceIpv4Candidate>,
            gatewayCandidates: List<String> = emptyList(),
        ): Boolean {
            val cleanHost = peerHost.trim()
            if (cleanHost.isEmpty()) return false
            if (ipv4ToIntOrNull(cleanHost) == null) return true // IPv6 Link-Local/ULA 暂不做 IPv4 子网过滤
            val validLocals = localCandidates.filter {
                classifyInterfaceName(it.ifaceName) != LanInterfaceKind.VPN_OR_CELLULAR &&
                    LanSyncProtocolSpec.isAllowedLanAddress(it.ipv4)
            }
            if (validLocals.isEmpty()) return false
            if (gatewayCandidates.any { it.equals(cleanHost, ignoreCase = true) }) return true
            return validLocals.any { local ->
                isIpv4InSubnet(cleanHost, local.ipv4, local.prefixLength)
            }
        }

        /**
         * 纯函数筛出应清理的陈旧/跨网段不可达 `discoveredPeers` 键集合（P0-03(d)）：
         * - 正在活跃连通的 peer 保留；
         * - 超过 `ttlMs`（默认 20 秒）或与当前本机网卡网段不再可达的条目一律清理。
         */
        fun pruneStaleOrUnreachablePeers(
            peers: Map<String, DiscoveredPeer>,
            activeConnectedPeerIds: Set<String>,
            localCandidates: List<InterfaceIpv4Candidate>,
            gatewayCandidates: List<String>,
            nowMs: Long,
            ttlMs: Long = DISCOVERED_PEER_TTL_MS,
        ): List<String> {
            val staleKeys = ArrayList<String>()
            for ((key, peer) in peers) {
                if (peer.peerId in activeConnectedPeerIds) continue
                val expired = ttlMs > 0L && (nowMs - peer.discoveredAtMs) > ttlMs
                val unreachable = localCandidates.isNotEmpty() &&
                    !isPeerReachableFromLocalCandidates(peer.host, localCandidates, gatewayCandidates)
                if (expired || unreachable) {
                    staleKeys.add(key)
                }
            }
            return staleKeys
        }

        /** 枚举本机全部活跃非黑名单网卡的私网 IPv4 与前缀长度。 */
        fun collectLocalInterfaceIpv4Candidates(): List<InterfaceIpv4Candidate> {
            return try {
                val out = ArrayList<InterfaceIpv4Candidate>()
                val interfaces = NetworkInterface.getNetworkInterfaces() ?: return emptyList()
                while (interfaces.hasMoreElements()) {
                    val iface = interfaces.nextElement()
                    if (!iface.isUp || iface.isLoopback || iface.isVirtual) continue
                    val ifaceName = iface.name?.lowercase(Locale.ROOT).orEmpty()
                    if (classifyInterfaceName(ifaceName) == LanInterfaceKind.VPN_OR_CELLULAR) continue
                    for (ifAddr in iface.interfaceAddresses) {
                        val addr = ifAddr.address
                        if (addr !is Inet4Address || addr.isLoopbackAddress) continue
                        val ip = addr.hostAddress ?: continue
                        if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
                        out.add(
                            InterfaceIpv4Candidate(
                                ifaceName = ifaceName,
                                ipv4 = ip,
                                prefixLength = ifAddr.networkPrefixLength.toInt(),
                            ),
                        )
                    }
                }
                out
            } catch (_: Throwable) {
                emptyList()
            }
        }

        /**
         * P1-NET-02: 判断本机是否存在独立于上游 Wi-Fi 之外的热点 AP / 第二局域网口：
         * - 命中 `HOTSPOT_IFACE_PREFIXES` 直接返回 true；
         * - 若存在任意活跃非蜂窝/非 VPN 且非 `169.254.*` 的局域网接口，其接口名不同于 `wifiIfaceName`
         *   且其 IPv4 不落入 `wifiSubnets` 中（覆盖 `wlan3`/`priv_ap0`/`wifi_ap0` 等非白名单厂商热点网卡名），亦返回 true。
         */
        fun hasIndependentNonWifiLanInterface(
            localCandidates: List<InterfaceIpv4Candidate>,
            wifiIfaceName: String?,
            wifiSubnets: List<Pair<String, Int>>,
        ): Boolean {
            val cleanWifiIface = wifiIfaceName?.trim()?.lowercase(Locale.ROOT).orEmpty()
            for (entry in localCandidates) {
                val ip = entry.ipv4.trim()
                if (!LanSyncProtocolSpec.isAllowedLanAddress(ip) || ip.startsWith("169.254.")) continue
                val kind = classifyInterfaceName(entry.ifaceName)
                if (kind == LanInterfaceKind.VPN_OR_CELLULAR) continue
                val entryIface = entry.ifaceName.trim().lowercase(Locale.ROOT)
                // P2-R3-02: 先排除上游 STA Wi-Fi 自身网卡，防双天线 ROM 将上游 STA 命名为 wlan1/swlan0 时误判为独立热点
                if (cleanWifiIface.isNotEmpty() && entryIface == cleanWifiIface) continue
                if (kind == LanInterfaceKind.HOTSPOT) return true
                val differentIface = cleanWifiIface.isNotEmpty() && entryIface.isNotEmpty() && entryIface != cleanWifiIface
                val outsideWifiSubnets = wifiSubnets.isNotEmpty() &&
                    wifiSubnets.none { (subIp, subPrefix) -> isIpv4InSubnet(ip, subIp, subPrefix) }
                if (outsideWifiSubnets && (differentIface || cleanWifiIface.isEmpty())) {
                    return true
                }
            }
            return false
        }

        /**
         * P1-NET-02: 精准决策 TCP 连接是否应显式 `bindSocket` 到上游 Wi-Fi Network：
         * - 目标已处于本机热点 AP 子网 -> false（直接走本地热点直连路由）；
         * - 目标落入该 Wi-Fi 子网、或等于该 Wi-Fi 网关、或该 Wi-Fi LinkProperties 未回报子网信息 -> true；
         * - 目标已知与上游 Wi-Fi 跨网段（例如热点客户端 `192.168.43.88` vs 上游 Wi-Fi `192.168.1.50/24`）-> false（直连避免白等 5s）。
         */
        fun shouldBindTcpSocketToWifiNetwork(
            targetHost: String,
            wifiSubnets: List<Pair<String, Int>>,
            wifiGatewayIpv4: String?,
            inLocalHotspotSubnet: Boolean,
        ): Boolean {
            if (inLocalHotspotSubnet) return false
            val cleanTarget = targetHost.trim()
            if (cleanTarget.isEmpty()) return false
            if (wifiSubnets.isEmpty()) return true
            if (wifiSubnets.any { (subIp, subPrefix) -> isIpv4InSubnet(cleanTarget, subIp, subPrefix) }) {
                return true
            }
            if (!wifiGatewayIpv4.isNullOrBlank() && wifiGatewayIpv4.trim().equals(cleanTarget, ignoreCase = true)) {
                return true
            }
            return false
        }

        private fun isHostInLocalHotspotSubnet(targetHost: String): Boolean {
            if (ipv4ToIntOrNull(targetHost) == null) return false
            val hotspotEntries = collectLocalInterfaceIpv4Candidates().filter {
                classifyInterfaceName(it.ifaceName) == LanInterfaceKind.HOTSPOT
            }
            return hotspotEntries.any { isIpv4InSubnet(targetHost, it.ipv4, it.prefixLength) }
        }

        /**
         * P0-02(a): 封装 `findWifiNetwork(context)`（零编译期 Android ConnectivityManager 依赖，反射调用 API 24+）：
         * 遍历 `ConnectivityManager.allNetworks`，挑选具备 `TRANSPORT_WIFI` 且非 `TRANSPORT_CELLULAR` / 非 `TRANSPORT_VPN`
         * 且接口名不在黑名单的活跃 Wi-Fi `android.net.Network` 对象，供 `bindSocket` 突破 Android 10+ 蜂窝路由劫持。
         */
        fun findWifiNetwork(context: Context?, targetHost: String? = null): Any? =
            findWifiNetworkInfo(context, targetHost)?.network

        internal fun findWifiNetworkInfo(context: Context?, targetHost: String? = null): WifiNetworkInfo? {
            if (context == null) return null
            return runCatching {
                val cm = context.applicationContext.getSystemService("connectivity") ?: return@runCatching null
                val allNets = cm.javaClass.getMethod("getAllNetworks").invoke(cm) as? Array<*>
                    ?: return@runCatching null
                val netClass = Class.forName("android.net.Network")
                val getCapsMethod = cm.javaClass.getMethod("getNetworkCapabilities", netClass)
                val getLpMethod = cm.javaClass.getMethod("getLinkProperties", netClass)

                var fallbackCandidate: WifiNetworkInfo? = null
                for (net in allNets) {
                    if (net == null) continue
                    val caps = runCatching { getCapsMethod.invoke(cm, net) }.getOrNull() ?: continue
                    val hasTransport = caps.javaClass.getMethod("hasTransport", Int::class.javaPrimitiveType)
                    val isWifi = (hasTransport.invoke(caps, TRANSPORT_WIFI) as? Boolean) == true
                    val isCellular = (hasTransport.invoke(caps, TRANSPORT_CELLULAR) as? Boolean) == true
                    val isVpn = (hasTransport.invoke(caps, TRANSPORT_VPN) as? Boolean) == true
                    if (!isWifi || isCellular || isVpn) continue

                    val lp = runCatching { getLpMethod.invoke(cm, net) }.getOrNull()
                    val ifaceName = lp?.let {
                        runCatching { it.javaClass.getMethod("getInterfaceName").invoke(it) as? String }.getOrNull()
                    }
                    if (classifyInterfaceName(ifaceName) == LanInterfaceKind.VPN_OR_CELLULAR) continue

                    val subnets = ArrayList<Pair<String, Int>>()
                    if (lp != null) {
                        val linkAddrs = runCatching {
                            lp.javaClass.getMethod("getLinkAddresses").invoke(lp) as? Iterable<*>
                        }.getOrNull()
                        if (linkAddrs != null) {
                            for (la in linkAddrs) {
                                if (la == null) continue
                                val addr = runCatching {
                                    la.javaClass.getMethod("getAddress").invoke(la) as? Inet4Address
                                }.getOrNull() ?: continue
                                val ip = addr.hostAddress?.trim().orEmpty()
                                if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
                                val prefix = runCatching {
                                    (la.javaClass.getMethod("getPrefixLength").invoke(la) as? Int) ?: 24
                                }.getOrDefault(24)
                                subnets.add(ip to prefix)
                            }
                        }
                    }

                    val gatewayIp = lp?.let { extractGatewayFromLinkProperties(it) }
                    val matchesTarget = !targetHost.isNullOrBlank() &&
                        subnets.any { (ip, prefix) -> isIpv4InSubnet(targetHost, ip, prefix) }
                    val info = WifiNetworkInfo(
                        network = net,
                        interfaceName = ifaceName,
                        ipv4Subnets = subnets,
                        gatewayIpv4 = gatewayIp,
                        matchesTargetSubnet = matchesTarget,
                    )
                    if (matchesTarget) return@runCatching info
                    if (fallbackCandidate == null || (fallbackCandidate.ipv4Subnets.isEmpty() && subnets.isNotEmpty())) {
                        fallbackCandidate = info
                    }
                }
                fallbackCandidate
            }.getOrNull()
        }

        private fun extractGatewayFromLinkProperties(lp: Any): String? {
            return runCatching {
                val routes = lp.javaClass.getMethod("getRoutes").invoke(lp) as? Iterable<*>
                    ?: return@runCatching null
                var fallbackNonDefaultGateway: String? = null
                for (route in routes) {
                    if (route == null) continue
                    val gwAddr = runCatching {
                        route.javaClass.getMethod("getGateway").invoke(route) as? Inet4Address
                    }.getOrNull() ?: continue
                    val host = gwAddr.hostAddress?.trim().orEmpty()
                    if (host == "0.0.0.0" || !LanSyncProtocolSpec.isAllowedLanAddress(host)) continue
                    val isDefault = (runCatching {
                        route.javaClass.getMethod("isDefaultRoute").invoke(route) as? Boolean
                    }.getOrNull()) == true
                    if (isDefault) return@runCatching host
                    if (fallbackNonDefaultGateway == null) {
                        fallbackNonDefaultGateway = host
                    }
                }
                fallbackNonDefaultGateway
            }.getOrNull()
        }

        private fun collectWifiNetworkGatewaysFromConnectivityManager(context: Context): List<Pair<String?, String>> {
            val out = ArrayList<Pair<String?, String>>()
            runCatching {
                val cm = context.applicationContext.getSystemService("connectivity") ?: return@runCatching
                val allNets = cm.javaClass.getMethod("getAllNetworks").invoke(cm) as? Array<*>
                    ?: return@runCatching
                val netClass = Class.forName("android.net.Network")
                val getCapsMethod = cm.javaClass.getMethod("getNetworkCapabilities", netClass)
                val getLpMethod = cm.javaClass.getMethod("getLinkProperties", netClass)
                for (net in allNets) {
                    if (net == null) continue
                    val caps = runCatching { getCapsMethod.invoke(cm, net) }.getOrNull() ?: continue
                    val hasTransport = caps.javaClass.getMethod("hasTransport", Int::class.javaPrimitiveType)
                    val isWifi = (hasTransport.invoke(caps, TRANSPORT_WIFI) as? Boolean) == true
                    val isCellular = (hasTransport.invoke(caps, TRANSPORT_CELLULAR) as? Boolean) == true
                    val isVpn = (hasTransport.invoke(caps, TRANSPORT_VPN) as? Boolean) == true
                    if (!isWifi || isCellular || isVpn) continue
                    val lp = runCatching { getLpMethod.invoke(cm, net) }.getOrNull() ?: continue
                    val ifaceName = runCatching {
                        lp.javaClass.getMethod("getInterfaceName").invoke(lp) as? String
                    }.getOrNull()
                    if (classifyInterfaceName(ifaceName) == LanInterfaceKind.VPN_OR_CELLULAR) continue
                    val gw = extractGatewayFromLinkProperties(lp)
                    if (!gw.isNullOrEmpty()) {
                        out.add(ifaceName to gw)
                    }
                }
            }
            return out
        }

        internal fun bindSocketToNetworkObject(network: Any, socket: Socket): Boolean = runCatching {
            network.javaClass.getMethod("bindSocket", Socket::class.java).invoke(network, socket)
            true
        }.getOrDefault(false)

        internal fun bindDatagramSocketToNetworkObject(network: Any, socket: DatagramSocket): Boolean = runCatching {
            network.javaClass.getMethod("bindSocket", DatagramSocket::class.java).invoke(network, socket)
            true
        }.getOrDefault(false)

        /**
         * 纯只读查询本机首选局域网私网 IPv4（绝不建 socket、绝不发包、绝不唤醒 NSD/ServerSocket）。
         * 严格排除蜂窝与 VPN 虚拟网卡且绝不兜底返回蜂窝/VPN 地址；
         * 优先返回热点 AP 网卡 (`softap*`/`ap_br*`/`ap*`/`swlan*`/`wlan1`/`wlan2`/`br0`/`bridge*`/`p2p*`/`uap*`/`sap*`/`tether*`/`rndis*`)，
         * 其次 Wi-Fi/桥接/有线 (`wlan*`/`br*`/`eth*`/`en*`)，再其次其他非 VPN 私网 IP，最后 169.254.*。
         */
        fun findLocalLanIpAddress(): String? = findLocalLanIpAddresses().firstOrNull()

        /**
         * 纯只读返回本机全部活跃局域网私网 IPv4 列表（按热点 AP > Wi-Fi/桥接/有线 > 其他私网 > 169.254.* 排序，已去重）。
         */
        fun findLocalLanIpAddresses(): List<String> =
            orderLocalLanIpCandidates(collectLocalInterfaceIpv4Candidates())

        /**
         * P0-03(c): 收集本机全部活跃局域网/热点网卡的 IPv4 定向广播地址 + 255.255.255.255（严格排除 VPN/蜂窝/回环）。
         * 当 `ifAddr.broadcast == null` 且 `networkPrefixLength in 8..30` 时，自动用位运算精确计算子网定向广播地址。
         */
        fun findLocalBroadcastAddresses(): List<InetAddress> {
            val out = LinkedHashSet<InetAddress>()
            runCatching {
                val interfaces = NetworkInterface.getNetworkInterfaces() ?: return@runCatching
                while (interfaces.hasMoreElements()) {
                    val iface = interfaces.nextElement()
                    if (!iface.isUp || iface.isLoopback || iface.isVirtual) continue
                    val ifaceName = iface.name?.lowercase(Locale.ROOT).orEmpty()
                    if (classifyInterfaceName(ifaceName) == LanInterfaceKind.VPN_OR_CELLULAR) continue
                    for (ifAddr in iface.interfaceAddresses) {
                        val addr = ifAddr.address
                        if (addr !is Inet4Address || addr.isLoopbackAddress) continue
                        val ip = addr.hostAddress ?: continue
                        if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
                        val bcast = ifAddr.broadcast
                        if (bcast is Inet4Address && !bcast.isLoopbackAddress && bcast.hostAddress != "0.0.0.0") {
                            out.add(bcast)
                        } else {
                            val prefixLen = ifAddr.networkPrefixLength.toInt()
                            val computed = computeDirectedBroadcastIpv4(ip, prefixLen)
                                ?: if (ip.startsWith("192.168.")) computeDirectedBroadcastIpv4(ip, 24) else null
                            if (computed != null) {
                                runCatching { InetAddress.getByName(computed) }.getOrNull()?.let { out.add(it) }
                            }
                        }
                    }
                }
            }
            runCatching { InetAddress.getByName("255.255.255.255") }.getOrNull()?.let { out.add(it) }
            return ArrayList(out)
        }

        /**
         * P0-02(b): 纯只读探测安全的 Wi-Fi / 局域网默认网关 IPv4（严禁盲信蜂窝 `activeNetwork`！）：
         * 1. 遍历 `ConnectivityManager.allNetworks` 中含 `TRANSPORT_WIFI`（非蜂窝/非 VPN）的 `LinkProperties` 网关；
         * 2. 回退 `WifiManager.dhcpInfo.gateway`（过滤 0 且验证私网段）；
         * 3. 回退 `/proc/net/route` 非蜂窝/非 VPN 网卡默认路由；
         * 4. 最终根据当前 Wi-Fi 本机 IPv4 推断常见热点网关 `.1`（如 `192.168.43.1` / `192.168.137.1` / `172.20.10.1`）兜底。
         */
        fun findDefaultGatewayIpv4(context: Context?): String? {
            val localCandidates = collectLocalInterfaceIpv4Candidates()
            val wifiGateways = if (context != null) {
                collectWifiNetworkGatewaysFromConnectivityManager(context)
            } else {
                emptyList()
            }
            val dhcpGateway = if (context != null) {
                runCatching {
                    val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE)
                        ?: return@runCatching null
                    val dhcpInfo = wifi.javaClass.getMethod("getDhcpInfo").invoke(wifi) ?: return@runCatching null
                    val gwInt = (dhcpInfo.javaClass.getField("gateway").get(dhcpInfo) as? Int) ?: 0
                    if (gwInt == 0) return@runCatching null
                    val ip = intToIpv4LittleEndian(gwInt)
                    if (LanSyncProtocolSpec.isAllowedLanAddress(ip)) ip else null
                }.getOrNull()
            } else {
                null
            }
            val procGateway = readDefaultGatewayFromProcRoute()
            return selectPreferredWifiGateway(
                wifiNetworkGateways = wifiGateways,
                dhcpGateway = dhcpGateway,
                procRouteGateway = procGateway,
                localCandidates = localCandidates,
            )
        }

        /** 纯只读收集全部候选局域网/热点网关 IPv4（真实首选 Wi-Fi 网关 + 推断 `.1` 热点网关，已去重）。 */
        fun findCandidateGatewayIpv4s(context: Context?): List<String> {
            val out = LinkedHashSet<String>()
            val primary = findDefaultGatewayIpv4(context)
            if (!primary.isNullOrEmpty() && LanSyncProtocolSpec.isAllowedLanAddress(primary)) {
                out.add(primary)
            }
            val localCandidates = collectLocalInterfaceIpv4Candidates()
            for (inferred in inferHotspotGatewayCandidates(localCandidates)) {
                out.add(inferred)
            }
            return ArrayList(out)
        }

        /** 纯只读收集本机局域网诊断快照（不初始化 Controller、不建 socket、单人 0 字节外联）。 */
        fun collectLocalLanDiagnostics(context: Context?): LocalLanDiagnostics {
            val allIps = findLocalLanIpAddresses()
            val gw = findDefaultGatewayIpv4(context)
            return LocalLanDiagnostics(
                host = allIps.firstOrNull(),
                port = 0,
                serverRunning = false,
                gateway = gw,
                allLanIps = allIps,
                isLikelyEmulatorNat = LanSyncProtocolSpec.isLikelyEmulatorNat(allIps, gw),
            )
        }

        private fun intToIpv4LittleEndian(value: Int): String {
            val b0 = value and 0xFF
            val b1 = (value ushr 8) and 0xFF
            val b2 = (value ushr 16) and 0xFF
            val b3 = (value ushr 24) and 0xFF
            return "$b0.$b1.$b2.$b3"
        }

        private fun readDefaultGatewayFromProcRoute(): String? {
            return runCatching {
                val file = File("/proc/net/route")
                if (!file.isFile || !file.canRead()) return@runCatching null
                val lines = file.readLines(StandardCharsets.US_ASCII)
                var fallbackOtherGateway: String? = null
                for (i in 1 until lines.size) {
                    val cols = lines[i].trim().split(Regex("""\s+"""))
                    if (cols.size < 4) continue
                    val ifaceName = cols[0].lowercase(Locale.ROOT)
                    val kind = classifyInterfaceName(ifaceName)
                    if (kind == LanInterfaceKind.VPN_OR_CELLULAR) continue
                    val destHex = cols[1]
                    val gwHex = cols[2]
                    if (destHex != "00000000" || gwHex == "00000000" || gwHex.length != 8) continue
                    val gwLong = gwHex.toLongOrNull(16) ?: continue
                    val ip = intToIpv4LittleEndian(gwLong.toInt())
                    if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
                    if (kind == LanInterfaceKind.PREFERRED_LAN || kind == LanInterfaceKind.HOTSPOT) {
                        return@runCatching ip
                    }
                    if (fallbackOtherGateway == null) {
                        fallbackOtherGateway = ip
                    }
                }
                fallbackOtherGateway
            }.getOrNull()
        }
    }
}
