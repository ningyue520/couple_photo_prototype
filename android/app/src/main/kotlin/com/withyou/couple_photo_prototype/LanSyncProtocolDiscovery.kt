package com.withyou.couple_photo_prototype

import java.nio.charset.StandardCharsets
import javax.crypto.Mac
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.math.abs
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.UDP_BEACON_TYPE_PROBE
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.UDP_BEACON_TYPE_PONG
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.UDP_BEACON_TYPE_AUTH_PROBE
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.UDP_BEACON_TYPE_AUTH_PONG
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.UDP_AUTH_TAG_BYTES
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.UDP_EPOCH_BUCKET_MS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.UDP_EPOCH_SKEW_BUCKETS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.MAX_UDP_DISCOVERY_PACKET_BYTES
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.PAIRING_QR_VERSION
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.PAIRING_QR_TTL_MS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.PAIRING_CLOCK_SKEW_TOLERANCE_MS
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.PACKET_MAGIC
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.IPV4_SEGMENT_REGEX
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.IPV6_ZONE_REGEX
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.HMAC_SHA256_ALG
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.PairingQrPayload
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.UdpDiscoveryPacket
import com.withyou.couple_photo_prototype.LanSyncProtocolSpec.AuthenticatedUdpDiscoveryPacket

internal object LanSyncProtocolDiscovery {
    private val encryptedBeaconHeader = PACKET_MAGIC + byteArrayOf(0x71)
    private val beaconRandom = SecureRandom()
    private const val ENCRYPTED_BEACON_PAYLOAD_BYTES = 100
    private const val BEACON_NONCE_BYTES = 12
    private const val BEACON_TAG_BYTES = 16

    private fun beaconKey(discoveryKey: ByteArray): SecretKeySpec {
        val mac = Mac.getInstance(HMAC_SHA256_ALG)
        mac.init(SecretKeySpec(discoveryKey, HMAC_SHA256_ALG))
        return SecretKeySpec(mac.doFinal("withyou:lan:anonymous-beacon:v1".toByteArray(StandardCharsets.US_ASCII)), "AES")
    }

    internal fun encodeEncryptedUdpDiscoveryPacket(
        isProbe: Boolean,
        discoveryKey: ByteArray,
        peerId: String,
        wsPort: Int,
        epochMinute: Long,
    ): ByteArray {
        val signed = encodeAuthenticatedUdpDiscoveryPacket(isProbe, discoveryKey, peerId, wsPort, epochMinute)
        val body = ByteArray(ENCRYPTED_BEACON_PAYLOAD_BYTES)
        body[0] = signed.size.toByte()
        signed.copyInto(body, destinationOffset = 1)
        val nonce = ByteArray(BEACON_NONCE_BYTES).apply(beaconRandom::nextBytes)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, beaconKey(discoveryKey), GCMParameterSpec(BEACON_TAG_BYTES * 8, nonce))
        cipher.updateAAD(encryptedBeaconHeader)
        return encryptedBeaconHeader + nonce + cipher.doFinal(body)
    }

    internal fun decodeEncryptedUdpDiscoveryPacket(
        packet: ByteArray,
        length: Int,
        discoveryKey: ByteArray,
    ): AuthenticatedUdpDiscoveryPacket? {
        val start = encryptedBeaconHeader.size + BEACON_NONCE_BYTES
        if (length != start + ENCRYPTED_BEACON_PAYLOAD_BYTES + BEACON_TAG_BYTES || length > packet.size ||
            encryptedBeaconHeader.indices.any { packet[it] != encryptedBeaconHeader[it] }) return null
        return runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            val nonce = packet.copyOfRange(encryptedBeaconHeader.size, start)
            cipher.init(Cipher.DECRYPT_MODE, beaconKey(discoveryKey), GCMParameterSpec(BEACON_TAG_BYTES * 8, nonce))
            cipher.updateAAD(encryptedBeaconHeader)
            val body = cipher.doFinal(packet, start, length - start)
            val signedSize = body[0].toInt() and 0xff
            if (signedSize !in 1 until body.size) return@runCatching null
            decodeAuthenticatedUdpDiscoveryPacket(body.copyOfRange(1, signedSize + 1))
        }.getOrNull()
    }
    internal fun isAllowedLanAddress(host: String?): Boolean {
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

    internal fun encodePairingQrJson(payload: PairingQrPayload): String {
        require(payload.version == PAIRING_QR_VERSION) { "Unsupported pairing QR version: ${payload.version}" }
        require(LanSyncProtocolSpec.isSafeProtocolId(payload.spaceId)) { "Unsafe spaceId in pairing QR" }
        require(isAllowedLanAddress(payload.host)) { "Pairing QR host must be a valid LAN IP" }
        require(payload.port in 1024..65535) { "Pairing QR port out of range: ${payload.port}" }
        val pubKeyBytes = LanSyncProtocolSpec.decodeBase64OrNull(payload.ephemeralPubKeyBase64)
        require(pubKeyBytes != null && pubKeyBytes.size in 16..64) { "Invalid ephemeralPubKeyBase64" }
        require(LanSyncProtocolSpec.isSafeProtocolId(payload.pairingToken)) { "Unsafe pairingToken" }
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

    internal fun decodePairingQrJson(rawJson: String): PairingQrPayload? {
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

        if (!LanSyncProtocolSpec.isSafeProtocolId(spaceId)) return null
        if (!isAllowedLanAddress(host)) return null
        if (port !in 1024..65535) return null
        val pubKeyBytes = LanSyncProtocolSpec.decodeBase64OrNull(pubKey) ?: return null
        if (pubKeyBytes.size !in 16..64) return null
        if (!LanSyncProtocolSpec.isSafeProtocolId(token)) return null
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

    internal fun isPairingQrExpired(
    payload: PairingQrPayload,
    nowMs: Long = System.currentTimeMillis(),
): Boolean {
        if (payload.issuedAtMs <= 0L || payload.expiresAtMs <= payload.issuedAtMs) return true
        if (payload.expiresAtMs - payload.issuedAtMs > PAIRING_QR_TTL_MS) return true
        if (nowMs >= payload.expiresAtMs) return true
        if (nowMs + PAIRING_CLOCK_SKEW_TOLERANCE_MS < payload.issuedAtMs) return true
        return false
    }

    internal fun decodeAndValidatePairingQr(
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

    internal fun encodeUdpDiscoveryPacket(

        isProbe: Boolean,

        spaceIdHash: String,

        peerId: String,

        wsPort: Int,
    ): ByteArray {
        val cleanHash = spaceIdHash.trim()
        val cleanPeer = peerId.trim()
        require(wsPort in 1024..65535) { "UDP discovery wsPort out of range: $wsPort" }
        require(cleanHash.isNotEmpty() && LanSyncProtocolSpec.isSafeProtocolId(cleanHash)) { "Unsafe spaceIdHash for UDP discovery" }
        require(cleanPeer.isNotEmpty() && LanSyncProtocolSpec.isSafePeerId(cleanPeer)) { "Unsafe peerId for UDP discovery" }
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

    internal fun decodeUdpDiscoveryPacket(bytes: ByteArray, length: Int = bytes.size): UdpDiscoveryPacket? {
        if (length < 11 || length > MAX_UDP_DISCOVERY_PACKET_BYTES || length > bytes.size) return null
        if (!LanSyncProtocolSpec.hasPacketMagic(bytes)) return null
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
        if (!LanSyncProtocolSpec.isSafeProtocolId(hashStr) || !LanSyncProtocolSpec.isSafePeerId(peerStr)) return null
        return UdpDiscoveryPacket(
            isProbe = isProbe,
            spaceIdHash = hashStr,
            peerId = peerStr,
            wsPort = wsPort,
        )
    }

    internal fun computeUdpDiscoveryTag16(

        discoveryKey: ByteArray,

        isProbe: Boolean,

        epochMinute: Long,

        peerId: String,

        wsPort: Int,
    ): ByteArray {
        require(discoveryKey.isNotEmpty()) { "discoveryKey must not be empty" }
        val cleanPeer = peerId.trim()
        require(cleanPeer.isNotEmpty() && LanSyncProtocolSpec.isSafePeerId(cleanPeer)) { "Unsafe peerId for UDP auth tag" }
        require(wsPort in 1024..65535) { "UDP discovery wsPort out of range: $wsPort" }
        val kind = if (isProbe) "P" else "A"
        val mac = Mac.getInstance(HMAC_SHA256_ALG)
        mac.init(SecretKeySpec(discoveryKey, HMAC_SHA256_ALG))
        val full = mac.doFinal("withyou:v11.7:udp_disc|$kind|$epochMinute|$cleanPeer|$wsPort".toByteArray(StandardCharsets.UTF_8))
        return full.copyOf(UDP_AUTH_TAG_BYTES)
    }

    internal fun encodeAuthenticatedUdpDiscoveryPacket(
    isProbe: Boolean,
    discoveryKey: ByteArray,
    peerId: String,
    wsPort: Int,
    epochMinute: Long = System.currentTimeMillis() / UDP_EPOCH_BUCKET_MS,
): ByteArray {
        val cleanPeer = peerId.trim()
        require(wsPort in 1024..65535) { "UDP discovery wsPort out of range: $wsPort" }
        require(cleanPeer.isNotEmpty() && LanSyncProtocolSpec.isSafePeerId(cleanPeer)) { "Unsafe peerId for UDP discovery" }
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

    internal fun decodeAuthenticatedUdpDiscoveryPacket(
    bytes: ByteArray,
    length: Int = bytes.size,
): AuthenticatedUdpDiscoveryPacket? {
        val minSize = 4 + 1 + 2 + 8 + 1 + UDP_AUTH_TAG_BYTES + 1 + 1
        if (length < minSize || length > MAX_UDP_DISCOVERY_PACKET_BYTES || length > bytes.size) return null
        if (!LanSyncProtocolSpec.hasPacketMagic(bytes)) return null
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
        if (!LanSyncProtocolSpec.isSafePeerId(peerStr)) return null
        return AuthenticatedUdpDiscoveryPacket(
            isProbe = isProbe,
            epochMinute = epochMinute,
            authTag = authTag,
            peerId = peerStr,
            wsPort = wsPort,
        )
    }

    internal fun verifyAuthenticatedUdpDiscoveryPacket(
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

    internal fun isLikelyEmulatorNat(localIps: List<String>, gateway: String?): Boolean {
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
