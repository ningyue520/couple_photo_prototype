package com.withyou.couple_photo_prototype

import java.io.IOException
import java.io.InputStream
import java.nio.charset.StandardCharsets
import java.security.SecureRandom
import javax.crypto.Mac
import java.io.ByteArrayInputStream
import java.io.EOFException
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.Arrays
import java.util.Locale
import javax.crypto.spec.SecretKeySpec
import kotlin.math.abs
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.WS_GUID
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HTTP_STATUS_SWITCHING_PROTOCOLS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HTTP_STATUS_FORBIDDEN
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HTTP_STATUS_CONFLICT
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HTTP_STATUS_GONE
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HEADER_WITHYOU_STATUS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HEADER_UNBIND_PROOF
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HEADER_PAIRING_TOKEN
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HEADER_AUTH_TS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HEADER_AUTH_NONCE
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HEADER_AUTH_MAC
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HEADER_SERVER_MAC
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HEADER_SERVER_TS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HEADER_AUTH_ERROR
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.AUTH_REPLAY_WINDOW_MS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.STATUS_SPACE_UNBOUND
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.MAX_WS_FRAME_BYTES
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.MAX_HANDSHAKE_HEADER_BYTES
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.MAX_CHUNK_SIZE_BYTES
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.OPCODE_BINARY
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.PACKET_TYPE_APP_DATA
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.PACKET_TYPE_BLOB_CHUNK
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.PACKET_TYPE_BLOB_ACK
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.PACKET_MAGIC
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.BASE64_ALPHABET
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.BASE64_DECODE_TABLE
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.SAFE_ID_REGEX
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.LEGACY_DEVICE_ID_REGEX
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.SAFE_TRANSFER_ID_REGEX
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.SAFE_PATH_REGEX
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HEX_64_REGEX
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HEX_CHARS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.UNBIND_HKDF_SALT
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.UNBIND_HKDF_INFO
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.LAN_AUTH_HKDF_SALT
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.LAN_DISC_HKDF_SALT
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HMAC_SHA256_ALG
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.FORBIDDEN_VAULT_KEYWORDS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.SINGLE_VALUE_REQUEST_HEADERS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.SINGLE_VALUE_RESPONSE_HEADERS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.WebSocketHandshakeRequest
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HandshakeAuthDecision
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.ClientHandshakeMacCheckResult
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HandshakeResponseStatus
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.WebSocketFrame
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.BlobChunkPacket
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.BlobAckPacket

internal object LanSyncProtocolCodec {
    internal fun encodeBase64(bytes: ByteArray): String {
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

    internal fun decodeBase64OrNull(raw: String): ByteArray? {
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

    internal fun containsForbiddenVaultKeyword(raw: String): Boolean {
        val lower = raw.lowercase(Locale.ROOT)
        return FORBIDDEN_VAULT_KEYWORDS.any { lower.contains(it) }
    }

    internal fun isSafeProtocolId(id: String): Boolean =
        !id.contains("..") && !containsForbiddenVaultKeyword(id) && SAFE_ID_REGEX.matches(id)

    internal fun isSafePeerId(peerId: String): Boolean {
        if (peerId.isEmpty() || peerId.contains("..")) return false
        if (containsForbiddenVaultKeyword(peerId)) return false
        // Existing device IDs must match exactly across discovery and the HMAC handshake.
        return SAFE_ID_REGEX.matches(peerId) || LEGACY_DEVICE_ID_REGEX.matches(peerId)
    }

    internal fun isSafeTransferId(transferId: String): Boolean {
        if (transferId.isEmpty() || transferId.contains("..")) return false
        if (containsForbiddenVaultKeyword(transferId)) return false
        return SAFE_TRANSFER_ID_REGEX.matches(transferId)
    }

    internal fun isSafeHeaderToken(value: String): Boolean {
        if (value.isEmpty() || value.length > 256) return false
        for (ch in value) {
            if (ch == '\r' || ch == '\n' || ch.code < 0x20 || ch.code == 0x7F) return false
        }
        return true
    }

    internal fun generateWebSocketClientKey(random: SecureRandom = SecureRandom()): String {
        val nonce = ByteArray(16)
        random.nextBytes(nonce)
        return encodeBase64(nonce)
    }

    internal fun isValidWebSocketClientKey(secWebSocketKey: String): Boolean {
        val trimmed = secWebSocketKey.trim()
        if (!isSafeHeaderToken(trimmed)) return false
        val decoded = decodeBase64OrNull(trimmed) ?: return false
        return decoded.size == 16
    }

    internal fun computeWebSocketAcceptKey(secWebSocketKey: String): String {
        val trimmed = secWebSocketKey.trim()
        require(isSafeHeaderToken(trimmed)) { "Invalid Sec-WebSocket-Key" }
        val input = (trimmed + WS_GUID).toByteArray(StandardCharsets.US_ASCII)
        val digest = MessageDigest.getInstance("SHA-1").digest(input)
        return encodeBase64(digest)
    }

    internal fun buildClientHandshakeRequest(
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

    internal fun buildServerHandshakeResponse(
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

    internal fun parseClientHandshakeRequest(rawHeaders: String): WebSocketHandshakeRequest? {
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

    internal fun deriveLanAuthKey(spaceMasterKey: ByteArray, spaceIdHash: String = ""): ByteArray {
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

    internal fun deriveLanDiscoveryKey(spaceMasterKey: ByteArray, spaceIdHash: String = ""): ByteArray {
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

    internal fun generateAuthNonceHex(random: SecureRandom = SecureRandom()): String {
        val raw = ByteArray(16)
        random.nextBytes(raw)
        return bytesToLowerHex(raw)
    }

    internal fun computeClientHandshakeMacHex(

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

    internal fun evaluateClientHandshakeMac(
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

    internal fun verifyClientHandshakeMac(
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

    internal fun computeServerHandshakeMacHex(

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

    internal fun verifyServerHandshakeMac(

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

    internal fun computeClockSkewServerMacHex(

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

    internal fun verifyClockSkewServerMac(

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

    internal fun canUpgradePairingWithValidMutualAuth(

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

    internal fun deriveUnbindTombstoneKey(spaceMasterKey: ByteArray): ByteArray {
        require(spaceMasterKey.isNotEmpty()) { "spaceMasterKey must not be empty" }
        return hkdfSha256(
            ikm = spaceMasterKey,
            salt = UNBIND_HKDF_SALT,
            info = UNBIND_HKDF_INFO,
            outputLen = 32,
        )
    }

    internal fun computeUnbindProofHex(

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

    internal fun verifyUnbindProof(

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

    internal fun isSpaceHashAuthorized(expectedSpaceIdHash: String, actualSpaceIdHash: String): Boolean {
        val expected = expectedSpaceIdHash.trim()
        if (expected.isEmpty()) return false
        val actual = actualSpaceIdHash.trim()
        if (actual.isEmpty()) return false
        return MessageDigest.isEqual(
            expected.toByteArray(StandardCharsets.US_ASCII),
            actual.toByteArray(StandardCharsets.US_ASCII),
        )
    }

    internal fun evaluateInboundSpaceAuthorization(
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

    internal fun buildSpaceUnboundHandshakeResponse(unbindProofHex: String? = null): String {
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

    internal fun buildForbiddenHandshakeResponse(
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

    internal fun buildConflictHandshakeResponse(): String =
        "HTTP/1.1 $HTTP_STATUS_CONFLICT Conflict\r\n" +
            "Connection: close\r\n\r\n"

    internal fun parseServerHandshakeResponse(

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

    internal fun verifyServerHandshakeResponse(rawHeaders: String, expectedClientKey: String): Boolean {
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

    internal fun encodeFrame(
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

@Throws(IOException::class)
    internal fun decodeFrame(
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

    internal fun decodeFrameFromBytes(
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

    internal fun hasPacketMagic(bytes: ByteArray): Boolean =
        bytes.size >= 5 &&
            bytes[0] == PACKET_MAGIC[0] &&
            bytes[1] == PACKET_MAGIC[1] &&
            bytes[2] == PACKET_MAGIC[2] &&
            bytes[3] == PACKET_MAGIC[3]

    internal fun encodeAppDataPacket(payload: ByteArray): ByteArray {
        val out = ByteArray(5 + payload.size)
        System.arraycopy(PACKET_MAGIC, 0, out, 0, 4)
        out[4] = PACKET_TYPE_APP_DATA
        if (payload.isNotEmpty()) {
            System.arraycopy(payload, 0, out, 5, payload.size)
        }
        return out
    }

    internal fun decodeAppDataPacket(packet: ByteArray): ByteArray? {
        if (!hasPacketMagic(packet) || packet[4] != PACKET_TYPE_APP_DATA) return null
        return packet.copyOfRange(5, packet.size)
    }

    internal fun encodeBlobChunk(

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

    internal fun decodeBlobChunk(packet: ByteArray): BlobChunkPacket? {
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

    internal fun encodeBlobAck(transferId: String, ackedOffset: Long): ByteArray {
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

    internal fun decodeBlobAck(packet: ByteArray): BlobAckPacket? {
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
}
