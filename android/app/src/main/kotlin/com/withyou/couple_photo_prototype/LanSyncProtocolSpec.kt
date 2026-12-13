package com.withyou.couple_photo_prototype

import java.io.IOException
import java.io.InputStream
import java.nio.charset.StandardCharsets
import java.security.SecureRandom
import javax.crypto.Mac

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


    internal val PACKET_MAGIC = byteArrayOf(
        'W'.code.toByte(),
        'Y'.code.toByte(),
        'L'.code.toByte(),
        '1'.code.toByte(),
    )


    internal const val BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

    internal val BASE64_DECODE_TABLE = IntArray(128) { -1 }.apply {
        for (i in BASE64_ALPHABET.indices) {
            this[BASE64_ALPHABET[i].code] = i
        }
    }


    internal val SAFE_ID_REGEX = Regex("""^[A-Za-z0-9._-]{1,64}$""")

    internal val LEGACY_DEVICE_ID_REGEX = Regex("""^dev_[A-Za-z0-9_-]{10}[AEIMQUYcgkosw048]=$""")

    internal val SAFE_TRANSFER_ID_REGEX = Regex("""^[A-Za-z0-9._-]{1,96}$""")

    internal val SAFE_PATH_REGEX = Regex("""^/[A-Za-z0-9/_\-.]{0,128}$""")

    internal val IPV4_SEGMENT_REGEX = Regex("""^(0|[1-9][0-9]{0,2})$""")

    internal val IPV6_ZONE_REGEX = Regex("""^[A-Za-z0-9_.\-]{1,32}$""")

    internal val HEX_64_REGEX = Regex("""^[0-9a-f]{64}$""")

    internal val HEX_CHARS = "0123456789abcdef".toCharArray()

    internal val UNBIND_HKDF_SALT = "withyou:v11:unbind-salt".toByteArray(StandardCharsets.UTF_8)

    internal val UNBIND_HKDF_INFO = "withyou:v11:unbind-tombstone".toByteArray(StandardCharsets.UTF_8)

    internal val LAN_AUTH_HKDF_SALT = "withyou:v11.7:lan-ws-auth-salt".toByteArray(StandardCharsets.UTF_8)

    internal val LAN_DISC_HKDF_SALT = "withyou:v11.7:lan-udp-disc-salt".toByteArray(StandardCharsets.UTF_8)

    internal const val HMAC_SHA256_ALG = "HmacSHA256"


    internal val FORBIDDEN_VAULT_KEYWORDS = listOf(
        "vault",
        ".wyv",
        ".wyvm",
        "decoy",
        "vault_staging",
    )


    internal val SINGLE_VALUE_REQUEST_HEADERS = setOf(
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


    internal val SINGLE_VALUE_RESPONSE_HEADERS = setOf(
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

    fun encodeBase64(bytes: ByteArray): String = LanSyncProtocolCodec.encodeBase64(bytes)

    fun decodeBase64OrNull(raw: String): ByteArray? = LanSyncProtocolCodec.decodeBase64OrNull(raw)


    // =========================================================================
    // 2. 标识符安全与暗室隔离守卫
    // =========================================================================

    fun containsForbiddenVaultKeyword(raw: String): Boolean = LanSyncProtocolCodec.containsForbiddenVaultKeyword(raw)

    fun isSafeProtocolId(id: String): Boolean = LanSyncProtocolCodec.isSafeProtocolId(id)

    fun isSafePeerId(peerId: String): Boolean = LanSyncProtocolCodec.isSafePeerId(peerId)

    fun isSafeTransferId(transferId: String): Boolean = LanSyncProtocolCodec.isSafeTransferId(transferId)

    fun isSafeHeaderToken(value: String): Boolean = LanSyncProtocolCodec.isSafeHeaderToken(value)


    // =========================================================================
    // 3. RFC 6455 WebSocket 握手密钥与报文处理
    // =========================================================================

    fun generateWebSocketClientKey(random: SecureRandom = SecureRandom()): String = LanSyncProtocolCodec.generateWebSocketClientKey(random)

    fun isValidWebSocketClientKey(secWebSocketKey: String): Boolean = LanSyncProtocolCodec.isValidWebSocketClientKey(secWebSocketKey)


    /**
     * 按 RFC 6455 §1.3 / §4.2.2 计算 `Sec-WebSocket-Accept`：
     * `Base64(SHA-1(trim(Sec-WebSocket-Key) + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))`
     */
    fun computeWebSocketAcceptKey(secWebSocketKey: String): String = LanSyncProtocolCodec.computeWebSocketAcceptKey(secWebSocketKey)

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
    ): String = LanSyncProtocolCodec.buildClientHandshakeRequest(hostHeader, path, clientKey, peerId, spaceIdHash, pairingToken, authTsMs, authNonce, authMac)

    fun buildServerHandshakeResponse(
        secWebSocketKey: String,
        serverPeerId: String = "",
        serverMac: String = "",
    ): String = LanSyncProtocolCodec.buildServerHandshakeResponse(secWebSocketKey, serverPeerId, serverMac)

    fun parseClientHandshakeRequest(rawHeaders: String): WebSocketHandshakeRequest? = LanSyncProtocolCodec.parseClientHandshakeRequest(rawHeaders)


    /** 基于空间主密钥派生 32 字节局域网 WS 双向握手鉴权密钥（HKDF-SHA256，与 spaceIdHash 域分离）。 */
    fun deriveLanAuthKey(spaceMasterKey: ByteArray, spaceIdHash: String = ""): ByteArray = LanSyncProtocolCodec.deriveLanAuthKey(spaceMasterKey, spaceIdHash)


    /** 基于空间主密钥派生 32 字节局域网 UDP 时间轮转发现标签密钥（HKDF-SHA256，绝不广播静态 spaceIdHash）。 */
    fun deriveLanDiscoveryKey(spaceMasterKey: ByteArray, spaceIdHash: String = ""): ByteArray = LanSyncProtocolCodec.deriveLanDiscoveryKey(spaceMasterKey, spaceIdHash)

    fun generateAuthNonceHex(random: SecureRandom = SecureRandom()): String = LanSyncProtocolCodec.generateAuthNonceHex(random)


    /** 计算客户端 WS 握手 HMAC 证明（绑定 spaceIdHash / peerId / clientKey / authTsMs / authNonce）。 */
    fun computeClientHandshakeMacHex(
        lanAuthKey: ByteArray,
        spaceIdHash: String,
        peerId: String,
        clientKey: String,
        authTsMs: Long,
        authNonce: String,
    ): String = LanSyncProtocolCodec.computeClientHandshakeMacHex(lanAuthKey, spaceIdHash, peerId, clientKey, authTsMs, authNonce)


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
    ): ClientHandshakeMacCheckResult = LanSyncProtocolCodec.evaluateClientHandshakeMac(lanAuthKey, spaceIdHash, peerId, clientKey, authTsMs, authNonce, actualMacHex, nowMs, maxSkewMs)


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
    ): Boolean = LanSyncProtocolCodec.verifyClientHandshakeMac(lanAuthKey, spaceIdHash, peerId, clientKey, authTsMs, authNonce, actualMacHex, nowMs, maxSkewMs)


    /** 计算服务端 101 响应双向认证 HMAC 证明（向客户端证明服务端同样持有 spaceMasterKey）。 */
    fun computeServerHandshakeMacHex(
        lanAuthKey: ByteArray,
        spaceIdHash: String,
        serverPeerId: String,
        clientPeerId: String,
        clientKey: String,
        authTsMs: Long,
        authNonce: String,
    ): String = LanSyncProtocolCodec.computeServerHandshakeMacHex(lanAuthKey, spaceIdHash, serverPeerId, clientPeerId, clientKey, authTsMs, authNonce)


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
    ): Boolean = LanSyncProtocolCodec.verifyServerHandshakeMac(lanAuthKey, spaceIdHash, serverPeerId, clientPeerId, clientKey, authTsMs, authNonce, actualServerMacHex)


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
    ): String = LanSyncProtocolCodec.computeClockSkewServerMacHex(lanAuthKey, spaceIdHash, serverPeerId, clientPeerId, clientKey, authTsMs, authNonce, serverTsMs)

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
    ): Boolean = LanSyncProtocolCodec.verifyClockSkewServerMac(lanAuthKey, spaceIdHash, serverPeerId, clientPeerId, clientKey, authTsMs, authNonce, serverTsMs, actualServerMacHex)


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
    ): Boolean = LanSyncProtocolCodec.canUpgradePairingWithValidMutualAuth(expectedSpaceIdHash, actualSpaceIdHash, expectedPairingToken, actualPairingToken, unboundSpaceHashes)


    /**
     * 基于 RFC 5869 HKDF-SHA256 从空间主密钥派生 32 字节解绑墓碑证明密钥（数学等价于
     * `CoupleCryptoEngine.hkdfDeriveKey(ikm = spaceMasterKey, salt = "withyou:v11:unbind-salt", info = "withyou:v11:unbind-tombstone", length = 32)`）。
     */
    fun deriveUnbindTombstoneKey(spaceMasterKey: ByteArray): ByteArray = LanSyncProtocolCodec.deriveUnbindTombstoneKey(spaceMasterKey)


    /** 计算 410 解绑认证证明头：`HMAC-SHA256(unbindKey, "SPACE_UNBOUND|$spaceIdHash|$clientSecWebSocketKey")`（64 位小写 hex）。 */
    fun computeUnbindProofHex(
        unbindKey: ByteArray,
        spaceIdHash: String,
        clientSecWebSocketKey: String,
    ): String = LanSyncProtocolCodec.computeUnbindProofHex(unbindKey, spaceIdHash, clientSecWebSocketKey)


    /** 常时校验对端 410 响应携带的 `X-WithYou-Unbind-Proof`（缺失密钥或证明头一律 Fail-Closed 返回 false）。 */
    fun verifyUnbindProof(
        unbindKey: ByteArray?,
        spaceIdHash: String,
        clientSecWebSocketKey: String,
        proofHeader: String?,
    ): Boolean = LanSyncProtocolCodec.verifyUnbindProof(unbindKey, spaceIdHash, clientSecWebSocketKey, proofHeader)


    /** 常时校验入站握手携带的 `X-WithYou-Space` 与本机已配对空间哈希是否一致，Fail-Closed 严禁空值放行。 */
    fun isSpaceHashAuthorized(expectedSpaceIdHash: String, actualSpaceIdHash: String): Boolean = LanSyncProtocolCodec.isSpaceHashAuthorized(expectedSpaceIdHash, actualSpaceIdHash)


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
    ): HandshakeAuthDecision = LanSyncProtocolCodec.evaluateInboundSpaceAuthorization(expectedSpaceIdHash, actualSpaceIdHash, unboundSpaceHashes, requireExpectedSpaceHash, expectedPairingToken, actualPairingToken)

    fun buildSpaceUnboundHandshakeResponse(unbindProofHex: String? = null): String = LanSyncProtocolCodec.buildSpaceUnboundHandshakeResponse(unbindProofHex)

    fun buildForbiddenHandshakeResponse(
        authError: String? = null,
        serverTsMs: Long? = null,
        serverPeerId: String? = null,
        serverMac: String? = null,
    ): String = LanSyncProtocolCodec.buildForbiddenHandshakeResponse(authError, serverTsMs, serverPeerId, serverMac)

    fun buildConflictHandshakeResponse(): String = LanSyncProtocolCodec.buildConflictHandshakeResponse()


    /**
     * 解析服务端握手响应状态：识别标准 `101 Switching Protocols`、`410 Gone + X-WithYou-Status: SPACE_UNBOUND`
     * （附带可选 `X-WithYou-Unbind-Proof`）与其他拒绝状态码（如 `403 Forbidden`）。
     */
    fun parseServerHandshakeResponse(
        rawHeaders: String,
        expectedClientKey: String,
    ): HandshakeResponseStatus = LanSyncProtocolCodec.parseServerHandshakeResponse(rawHeaders, expectedClientKey)

    fun verifyServerHandshakeResponse(rawHeaders: String, expectedClientKey: String): Boolean = LanSyncProtocolCodec.verifyServerHandshakeResponse(rawHeaders, expectedClientKey)


    // =========================================================================
    // 4. RFC 6455 WebSocket 帧编解码（支持 7-bit / 126 / 127 + 掩码 + 防 OOM）
    // =========================================================================

    fun encodeFrame(
        payload: ByteArray,
        opcode: Int = OPCODE_BINARY,
        fin: Boolean = true,
        maskKey: ByteArray? = null,
        maxPayloadBytes: Int = MAX_WS_FRAME_BYTES,
    ): ByteArray = LanSyncProtocolCodec.encodeFrame(payload, opcode, fin, maskKey, maxPayloadBytes)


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
    ): WebSocketFrame? = LanSyncProtocolCodec.decodeFrame(input, requireMasked, maxPayloadBytes, deadlineNanos, frameBodyTimeoutMs)

    fun decodeFrameFromBytes(
        raw: ByteArray,
        requireMasked: Boolean = false,
        maxPayloadBytes: Int = MAX_WS_FRAME_BYTES,
    ): WebSocketFrame = LanSyncProtocolCodec.decodeFrameFromBytes(raw, requireMasked, maxPayloadBytes)


    // =========================================================================
    // 5. 断点续传分片流二进制封装（`WYL1` 魔数头）
    // =========================================================================

    fun hasPacketMagic(bytes: ByteArray): Boolean = LanSyncProtocolCodec.hasPacketMagic(bytes)

    fun encodeAppDataPacket(payload: ByteArray): ByteArray = LanSyncProtocolCodec.encodeAppDataPacket(payload)

    fun decodeAppDataPacket(packet: ByteArray): ByteArray? = LanSyncProtocolCodec.decodeAppDataPacket(packet)

    fun encodeBlobChunk(
        transferId: String,
        offset: Long,
        totalBytes: Long,
        data: ByteArray,
    ): ByteArray = LanSyncProtocolCodec.encodeBlobChunk(transferId, offset, totalBytes, data)

    fun decodeBlobChunk(packet: ByteArray): BlobChunkPacket? = LanSyncProtocolCodec.decodeBlobChunk(packet)

    fun encodeBlobAck(transferId: String, ackedOffset: Long): ByteArray = LanSyncProtocolCodec.encodeBlobAck(transferId, ackedOffset)

    fun decodeBlobAck(packet: ByteArray): BlobAckPacket? = LanSyncProtocolCodec.decodeBlobAck(packet)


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
    fun isAllowedLanAddress(host: String?): Boolean = LanSyncProtocolDiscovery.isAllowedLanAddress(host)

    internal fun parseStrictIpv4Octets(raw: String): IntArray? = LanSyncProtocolDiscovery.parseStrictIpv4Octets(raw)

    internal fun parseStrictIpv6Bytes(rawWithOptionalZone: String): ByteArray? = LanSyncProtocolDiscovery.parseStrictIpv6Bytes(rawWithOptionalZone)


    // =========================================================================
    // 7. 配对二维码 JSON 编解码与 10 分钟过期校验（零 org.json 依赖）
    // =========================================================================

    fun encodePairingQrJson(payload: PairingQrPayload): String = LanSyncProtocolDiscovery.encodePairingQrJson(payload)

    fun decodePairingQrJson(rawJson: String): PairingQrPayload? = LanSyncProtocolDiscovery.decodePairingQrJson(rawJson)


    /**
     * 配对码 10 分钟过期校验：
     * - 有效期超过 10 分钟（防伪造长期有效码）或 `expiresAtMs <= issuedAtMs` 均视为过期；
     * - `nowMs >= expiresAtMs` 视为过期；
     * - `issuedAtMs` 超前当前时间超过 60 秒时钟容忍窗口亦视为无效/过期。
     */
    fun isPairingQrExpired(
        payload: PairingQrPayload,
        nowMs: Long = System.currentTimeMillis(),
    ): Boolean = LanSyncProtocolDiscovery.isPairingQrExpired(payload, nowMs)

    fun decodeAndValidatePairingQr(
        rawJson: String,
        nowMs: Long = System.currentTimeMillis(),
    ): PairingQrPayload? = LanSyncProtocolDiscovery.decodeAndValidatePairingQr(rawJson, nowMs)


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
    ): ByteArray = LanSyncProtocolDiscovery.encodeUdpDiscoveryPacket(isProbe, spaceIdHash, peerId, wsPort)

    fun decodeUdpDiscoveryPacket(bytes: ByteArray, length: Int = bytes.size): UdpDiscoveryPacket? = LanSyncProtocolDiscovery.decodeUdpDiscoveryPacket(bytes, length)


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
    ): ByteArray = LanSyncProtocolDiscovery.computeUdpDiscoveryTag16(discoveryKey, isProbe, epochMinute, peerId, wsPort)

    fun encodeAuthenticatedUdpDiscoveryPacket(
        isProbe: Boolean,
        discoveryKey: ByteArray,
        peerId: String,
        wsPort: Int,
        epochMinute: Long = System.currentTimeMillis() / UDP_EPOCH_BUCKET_MS,
    ): ByteArray = LanSyncProtocolDiscovery.encodeAuthenticatedUdpDiscoveryPacket(isProbe, discoveryKey, peerId, wsPort, epochMinute)

    fun decodeAuthenticatedUdpDiscoveryPacket(
        bytes: ByteArray,
        length: Int = bytes.size,
    ): AuthenticatedUdpDiscoveryPacket? = LanSyncProtocolDiscovery.decodeAuthenticatedUdpDiscoveryPacket(bytes, length)

    fun verifyAuthenticatedUdpDiscoveryPacket(
        packet: AuthenticatedUdpDiscoveryPacket,
        discoveryKey: ByteArray?,
        nowMs: Long = System.currentTimeMillis(),
    ): Boolean = LanSyncProtocolDiscovery.verifyAuthenticatedUdpDiscoveryPacket(packet, discoveryKey, nowMs)

    fun isLikelyEmulatorNat(localIps: List<String>, gateway: String?): Boolean = LanSyncProtocolDiscovery.isLikelyEmulatorNat(localIps, gateway)
}
