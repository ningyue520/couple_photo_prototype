package com.withyou.couple_photo_prototype

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.helpers.DefaultHandler
import java.io.BufferedInputStream
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.InterruptedIOException
import java.io.RandomAccessFile
import java.net.ConnectException
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NoRouteToHostException
import java.net.Proxy
import java.net.Socket
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.URI
import java.net.UnknownHostException
import java.nio.charset.StandardCharsets
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.util.Arrays
import java.util.Collections
import java.util.IdentityHashMap
import java.util.Locale
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SNIHostName
import javax.net.ssl.SSLException
import javax.net.ssl.SSLPeerUnverifiedException
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import javax.xml.parsers.SAXParserFactory

/**
 * V11.0 WebDAV 异地零知识加密同步纯规范层（零 Android 依赖，兼容 minSdk 24 与纯 JVM 单测）。
 *
 * 职责边界：
 * - 严格 HTTPS 强制校验（`https://`，拒绝明文 HTTP、内嵌账密、环回、云元数据与越界 SSRF）；
 * - 无锁并发目录路径构建：`ops/<memberId>/<cursor>.enc` 与 `blobs/<sha256>.enc`，严防路径穿越与暗室（Vault）泄露；
 * - 主流免费 WebDAV 预设配置（坚果云 / Nextcloud / 自定义）；
 * - RFC 7617 Basic Auth Header 编码（API 24+ 兼容 Base64）与全维度日志敏感凭据脱敏；
 * - 轻量 WebDAV `PROPFIND` XML 响应解析（多命名空间前缀兼容 + 严格防 XXE 注入）。
 */
object WebDavSyncSpec {
    const val OPS_DIR = "ops"
    const val BLOBS_DIR = "blobs"
    const val ENC_EXTENSION = ".enc"
    const val DEFAULT_ROOT_FOLDER = "WithYouSync"

    const val ERROR_CODE_CREDENTIALS_MISSING = "WEBDAV_CREDENTIALS_MISSING"
    const val ERROR_CODE_DNS = "dns_error"
    const val ERROR_CODE_TLS = "tls_error"
    const val ERROR_CODE_TIMEOUT = "timeout"
    const val ERROR_CODE_NETWORK_UNREACHABLE = "network_unreachable"
    const val ERROR_CODE_INVALID_ENDPOINT = "invalid_https_endpoint"
    const val ERROR_CODE_INVALID_CREDENTIALS = "invalid_credentials"
    const val ERROR_CODE_INVALID_ROOT_FOLDER = "invalid_root_folder"
    const val ERROR_CODE_INVALID_REQUEST = "invalid_request"
    const val ERROR_CODE_SECURITY_BLOCKED = "security_blocked"
    const val ERROR_CODE_STALE_COMMIT = "stale_webdav_commit"

    const val MAX_PROPFIND_XML_BYTES = 4 * 1024 * 1024
    const val MAX_PROPFIND_ENTRIES = 4096
    const val MAX_PROPFIND_XML_DEPTH = 32
    const val MAX_BLOB_TRANSFER_BYTES = 32 * 1024 * 1024
    private const val MAX_PROPFIND_TEXT_CHARS = 16 * 1024

    val PROPFIND_REQUEST_XML: String = """<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:">
  <d:prop>
    <d:resourcetype/>
    <d:getcontentlength/>
    <d:getetag/>
    <d:getlastmodified/>
  </d:prop>
</d:propfind>"""

    enum class WebDavPresetId(val wireValue: String) {
        JIANGUOYUN("jianguoyun"),
        NEXTCLOUD("nextcloud"),
        CUSTOM("custom");

        companion object {
            fun fromWire(raw: String?): WebDavPresetId = when (raw?.trim()?.lowercase(Locale.ROOT)) {
                "jianguoyun" -> JIANGUOYUN
                "nextcloud" -> NEXTCLOUD
                else -> CUSTOM
            }
        }
    }

    data class WebDavPreset(
        val id: WebDavPresetId,
        val displayName: String,
        val defaultEndpointUrl: String,
        val defaultRootPath: String,
        val helpNote: String,
        val requiresAppPassword: Boolean,
    )

    val PRESETS: List<WebDavPreset> = listOf(
        WebDavPreset(
            id = WebDavPresetId.JIANGUOYUN,
            displayName = "坚果云 WebDAV",
            defaultEndpointUrl = "https://dav.jianguoyun.com/dav/",
            defaultRootPath = DEFAULT_ROOT_FOLDER,
            helpNote = "请在坚果云网页端「账户信息 -> 安全选项 -> 第三方应用管理」生成应用专用密码；客户端仅上传端到端密文。",
            requiresAppPassword = true,
        ),
        WebDavPreset(
            id = WebDavPresetId.NEXTCLOUD,
            displayName = "Nextcloud / OwnCloud",
            defaultEndpointUrl = "https://cloud.example.com/remote.php/dav/files/",
            defaultRootPath = DEFAULT_ROOT_FOLDER,
            helpNote = "请填写 Nextcloud 个人 WebDAV HTTPS 地址并在「安全 -> 设备与会话」创建应用密码。",
            requiresAppPassword = true,
        ),
        WebDavPreset(
            id = WebDavPresetId.CUSTOM,
            displayName = "自定义 HTTPS WebDAV / 家庭 NAS",
            defaultEndpointUrl = "https://",
            defaultRootPath = DEFAULT_ROOT_FOLDER,
            helpNote = "强制要求 HTTPS 加密通道；支持任意兼容 RFC 4918 WebDAV 的网盘或启用 HTTPS 的私有 NAS。",
            requiresAppPassword = false,
        ),
    )

    fun presetById(wireValue: String?): WebDavPreset {
        val id = WebDavPresetId.fromWire(wireValue)
        return PRESETS.first { it.id == id }
    }

    data class ValidatedWebDavEndpoint(
        val normalizedBaseUrl: String,
        val host: String,
        val port: Int,
        val basePath: String,
    )

    data class WebDavResourceEntry(
        val href: String,
        val decodedPath: String,
        val normalizedName: String,
        val isCollection: Boolean,
        val contentLength: Long,
        val etag: String?,
        val lastModified: String?,
    )

    private const val BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    private val BASE64_DECODE_TABLE = IntArray(128) { -1 }.apply {
        for (i in BASE64_ALPHABET.indices) {
            this[BASE64_ALPHABET[i].code] = i
        }
    }

    private val SAFE_SEGMENT_REGEX = Regex("""^[A-Za-z0-9_-]{1,64}$""")
    private val SAFE_CURSOR_REGEX = Regex("""^[A-Za-z0-9._-]{1,96}$""")
    private val SHA256_HEX_REGEX = Regex("""^[0-9a-fA-F]{64}$""")
    private val IPV4_SEGMENT_REGEX = Regex("""^(0|[1-9][0-9]{0,2})$""")
    private val DNS_LABEL_REGEX = Regex("""^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$""")
    private val NUMERIC_OR_HEX_HOST_REGEX = Regex("""^(?:0x[0-9a-f]+|[0-9]+)$""")

    private val FORBIDDEN_SSRF_HOSTS = setOf(
        "localhost",
        "localhost.localdomain",
        "ip6-localhost",
        "ip6-loopback",
        "metadata",
        "metadata.google.internal",
        "metadata.goog",
        "instance-data",
        "169.254.169.254",
    )

    private val AUTH_HEADER_REGEX = Regex("""(?i)(Authorization\s*:\s*(?:Basic|Bearer)\s+)([^\s,;]+)""")
    private val STANDALONE_BASIC_REGEX = Regex("""\bBasic\s+[A-Za-z0-9+/=]{4,}""")
    private val URL_USERINFO_REGEX = Regex("""(?i)(https?://)([^/\s@:]+):([^/\s@]+)@""")
    private val SECRET_KV_REGEX = Regex("""(?i)((?:"?(?:password|passwd|pwd|secret|token|authorization)"?\s*[:=]\s*)"?)([^"\s,&;]+)("?)""")
    private val PROPFIND_STATUS_REGEX = Regex("""(?i)^HTTP/\d+\.\d+\s+(\d{3})(?:\s.*)?$""")
    private val FORBIDDEN_VAULT_KEYWORDS = listOf(
        "vault",
        ".wyv",
        ".wyvm",
        "decoy",
        "vault_staging",
    )

    // =========================================================================
    // 1. API 24+ 与纯 JVM 通用 RFC 4648 Base64 编解码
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
    // 2. 严格 HTTPS 强制校验与防 SSRF
    // =========================================================================

    fun isValidHttpsEndpoint(
        rawUrl: String?,
        allowPrivateLanHttps: Boolean = false,
    ): Boolean = try {
        validateHttpsEndpoint(rawUrl, allowPrivateLanHttps)
        true
    } catch (_: IllegalArgumentException) {
        false
    } catch (_: SecurityException) {
        false
    }

    /**
     * 强制校验 WebDAV 端点：
     * - 仅允许 `https://`，绝不接受明文 `http://`、`file://`、`ftp://` 等；
     * - 拒绝 URL 内嵌账密（`https://user:pass@host`）、query、fragment 与路径穿越；
     * - 永久拦截环回地址（`localhost` / `127.0.0.0/8` / `::1` / `0.0.0.0`）与云元数据（`169.254.0.0/16` / `metadata.google.internal`）；
     * - 默认拦截私网 IP（防 SSRF）；当 `allowPrivateLanHttps = true` 时允许带 HTTPS 证书的家庭私网 NAS。
     */
    fun validateHttpsEndpoint(
        rawUrl: String?,
        allowPrivateLanHttps: Boolean = false,
    ): ValidatedWebDavEndpoint {
        val trimmed = rawUrl?.trim()
        require(!trimmed.isNullOrEmpty()) { "WebDAV endpoint URL must not be blank" }
        require(trimmed.length <= 1024) { "WebDAV endpoint URL too long" }
        for (ch in trimmed) {
            if (ch.code <= 0x20 || ch == '\\') {
                throw IllegalArgumentException("WebDAV endpoint contains unsafe whitespace or backslash")
            }
        }
        if (!trimmed.lowercase(Locale.ROOT).startsWith("https://")) {
            throw SecurityException("WebDAV endpoint MUST use https:// (cleartext HTTP is strictly forbidden)")
        }

        val uri = try {
            URI(trimmed)
        } catch (e: Exception) {
            throw IllegalArgumentException("Malformed WebDAV URI: ${e.message}")
        }

        if (uri.scheme?.lowercase(Locale.ROOT) != "https") {
            throw SecurityException("WebDAV endpoint MUST use https scheme")
        }
        if (uri.rawUserInfo != null) {
            throw SecurityException("Credentials embedded in WebDAV URL are forbidden")
        }
        if (uri.rawQuery != null || uri.rawFragment != null) {
            throw IllegalArgumentException("WebDAV endpoint must not contain query or fragment")
        }

        val rawHost = uri.host?.trim()?.lowercase(Locale.ROOT)
        require(!rawHost.isNullOrEmpty()) { "WebDAV endpoint host is empty" }
        val port = uri.port
        if (port != -1 && port !in 1..65535) {
            throw IllegalArgumentException("WebDAV port out of range: $port")
        }

        validateHostAntiSsrf(rawHost, allowPrivateLanHttps)

        val rawPath = uri.rawPath.orEmpty()
        if (containsPathTraversalOrEncoding(rawPath) || containsForbiddenVaultKeyword(rawPath)) {
            throw SecurityException("Unsafe WebDAV base path rejected")
        }
        val normalizedPath = normalizeBasePath(rawPath)
        val authority = if (port == -1 || port == 443) {
            rawHost
        } else {
            "$rawHost:$port"
        }
        val normalizedBaseUrl = "https://$authority$normalizedPath"
        return ValidatedWebDavEndpoint(
            normalizedBaseUrl = normalizedBaseUrl,
            host = rawHost,
            port = if (port == -1) 443 else port,
            basePath = normalizedPath,
        )
    }

    private fun validateHostAntiSsrf(hostLower: String, allowPrivateLanHttps: Boolean) {
        val unwrapped = if (hostLower.startsWith("[") && hostLower.endsWith("]")) {
            hostLower.substring(1, hostLower.length - 1)
        } else {
            hostLower
        }
        if (unwrapped.isEmpty() || unwrapped.endsWith(".")) {
            throw IllegalArgumentException("Invalid WebDAV host: $hostLower")
        }
        if (unwrapped in FORBIDDEN_SSRF_HOSTS ||
            unwrapped.endsWith(".localhost") ||
            unwrapped.endsWith(".localdomain") ||
            unwrapped.endsWith(".internal")
        ) {
            throw SecurityException("Blocked loopback/metadata WebDAV host: $hostLower")
        }

        // IPv6 字面量检查
        if (unwrapped.contains(':')) {
            val ipv6 = parseStrictIpv6Bytes(unwrapped)
                ?: throw IllegalArgumentException("Invalid IPv6 WebDAV host: $hostLower")
            if (!isAllowedIpv6Bytes(ipv6, allowPrivateLanHttps)) {
                throw SecurityException("Blocked unsafe IPv6 WebDAV target: $hostLower")
            }
            return
        }

        // 拦截纯十进制/十六进制/八进制 IP 变形绕过（例如 2130706433 / 0x7f000001 / 0177.0.0.1）
        if (NUMERIC_OR_HEX_HOST_REGEX.matches(unwrapped)) {
            throw SecurityException("Blocked obfuscated numeric host: $hostLower")
        }
        val parts = unwrapped.split('.')
        val looksLikeNumericIpv4 = parts.size in 2..4 && parts.all { p ->
            p.isNotEmpty() && p.all { it in '0'..'9' || it in 'a'..'f' || it == 'x' } &&
                (p.startsWith("0x") || p.all { it in '0'..'9' })
        }
        if (looksLikeNumericIpv4) {
            val octets = parseStrictIpv4Octets(unwrapped)
                ?: throw SecurityException("Blocked malformed/obfuscated IPv4 host: $hostLower")
            val a = octets[0]
            val b = octets[1]
            // 永久禁止 0/8、127/8、169.254/16、100.64/10、224+/4
            if (a == 0 || a == 127 || (a == 169 && b == 254) || (a == 100 && b in 64..127) || a >= 224) {
                throw SecurityException("Blocked loopback/link-local/reserved IPv4 host: $hostLower")
            }
            val isPrivate = a == 10 || (a == 172 && b in 16..31) || (a == 192 && b == 168)
            if (isPrivate && !allowPrivateLanHttps) {
                throw SecurityException("Blocked private LAN IPv4 WebDAV host: $hostLower")
            }
            return
        }

        // 常规域名：要求合法多级域名（至少含一个点且各段符合 RFC 1035）
        if (parts.size < 2 || parts.any { !DNS_LABEL_REGEX.matches(it) }) {
            throw IllegalArgumentException("Invalid WebDAV domain name: $hostLower")
        }
        // 顶级域不得为纯数字
        if (parts.last().all { it in '0'..'9' }) {
            throw IllegalArgumentException("Invalid numeric TLD in WebDAV host: $hostLower")
        }
    }

    /**
     * 对 DNS 解析出的目标 IP 字面量做二次防 SSRF 校验（彻底防御 `127.0.0.1.nip.io` / `localtest.me` / DNS Rebinding）：
     * - 永久拦截环回（`127.0.0.0/8` / `::1`）、未指定（`0.0.0.0/8` / `::`）、链路本地与云元数据（`169.254.0.0/16` / `fe80::/10`）、
     *   CGNAT（`100.64.0.0/10`）、多播/保留段与 IPv4-mapped IPv6（`::ffff:0:0/96`）；
     * - 当 `allowPrivateLanHttps == false` 时，同时拦截 RFC 1918 私网 IPv4 与 IPv6 ULA（`fc00::/7`）。
     */
    fun isResolvedIpAllowedForWebDav(
        hostAddress: String?,
        allowPrivateLanHttps: Boolean = false,
    ): Boolean {
        if (hostAddress.isNullOrBlank()) return false
        val clean = hostAddress.trim()
            .removePrefix("[")
            .removeSuffix("]")
            .substringBefore('%')
            .lowercase(Locale.ROOT)
        if (clean.isEmpty()) return false

        if (clean.contains(':')) {
            val ipv6 = parseStrictIpv6Bytes(clean) ?: return false
            return isAllowedIpv6Bytes(ipv6, allowPrivateLanHttps)
        }

        val octets = parseStrictIpv4Octets(clean) ?: return false
        val a = octets[0]
        val b = octets[1]
        if (a == 0 || a == 127 || (a == 169 && b == 254) || (a == 100 && b in 64..127) || a >= 224) {
            return false
        }
        val isPrivate = a == 10 || (a == 172 && b in 16..31) || (a == 192 && b == 168)
        if (isPrivate && !allowPrivateLanHttps) return false
        return true
    }

    /**
     * 全量 IPv6 SSRF 过滤：
     * - 永久拦截 `::/96`（含 `::`、`::1`、IPv4-compatible）、`ff00::/8`、`fe80::/10`、`fec0::/10`（Site-Local）、
     *   `::ffff:0:0/96`（IPv4-mapped）、`::ffff:0:0:0/96`（IPv4-translated）、`64:ff9b::/96` & `64:ff9b:1::/48`（NAT64）、
     *   `2002::/16`（6to4），以及 AWS IPv6 IMDS `fd00:ec2::254`（即使 `allowPrivateLanHttps = true` 亦永久拦截）；
     * - ULA `fc00::/7` 仅在 `allowPrivateLanHttps == true` 时放行。
     */
    private fun isAllowedIpv6Bytes(ipv6: ByteArray, allowPrivateLanHttps: Boolean): Boolean {
        if (ipv6.size != 16) return false
        val b0 = ipv6[0].toInt() and 0xFF
        val b1 = ipv6[1].toInt() and 0xFF
        val b2 = ipv6[2].toInt() and 0xFF
        val b3 = ipv6[3].toInt() and 0xFF
        val b4 = ipv6[4].toInt() and 0xFF
        val b5 = ipv6[5].toInt() and 0xFF

        // IPv4-compatible ::/96（覆盖 :: 与 ::1）
        val isIpv4CompatibleOrZeroOrLoopback = (0 until 12).all { ipv6[it] == 0.toByte() }
        val isMulticast = b0 == 0xFF
        val isLinkLocal = b0 == 0xFE && (b1 and 0xC0) == 0x80
        val isSiteLocal = b0 == 0xFE && (b1 and 0xC0) == 0xC0
        val isIpv4Mapped = (0 until 10).all { ipv6[it] == 0.toByte() } &&
            (ipv6[10].toInt() and 0xFF) == 0xFF &&
            (ipv6[11].toInt() and 0xFF) == 0xFF
        val isIpv4Translated = (0 until 8).all { ipv6[it] == 0.toByte() } &&
            (ipv6[8].toInt() and 0xFF) == 0xFF &&
            (ipv6[9].toInt() and 0xFF) == 0xFF &&
            ipv6[10] == 0.toByte() &&
            ipv6[11] == 0.toByte()
        val isNat64WellKnown = b0 == 0x00 && b1 == 0x64 && b2 == 0xFF && b3 == 0x9B &&
            (4 until 12).all { ipv6[it] == 0.toByte() }
        val isNat64Local = b0 == 0x00 && b1 == 0x64 && b2 == 0xFF && b3 == 0x9B &&
            b4 == 0x00 && b5 == 0x01
        val is6to4 = b0 == 0x20 && b1 == 0x02
        val isAwsIpv6Imds = b0 == 0xFD && b1 == 0x00 && b2 == 0x0E && b3 == 0xC2 &&
            (4 until 14).all { ipv6[it] == 0.toByte() } &&
            (ipv6[14].toInt() and 0xFF) == 0x02 &&
            (ipv6[15].toInt() and 0xFF) == 0x54

        if (isIpv4CompatibleOrZeroOrLoopback ||
            isMulticast ||
            isLinkLocal ||
            isSiteLocal ||
            isIpv4Mapped ||
            isIpv4Translated ||
            isNat64WellKnown ||
            isNat64Local ||
            is6to4 ||
            isAwsIpv6Imds
        ) {
            return false
        }
        val isUla = (b0 and 0xFE) == 0xFC
        if (isUla && !allowPrivateLanHttps) return false
        return true
    }

    private fun parseStrictIpv4Octets(raw: String): IntArray? {
        val parts = raw.split('.')
        if (parts.size != 4) return null
        val out = IntArray(4)
        for (i in 0 until 4) {
            if (!IPV4_SEGMENT_REGEX.matches(parts[i])) return null
            val v = parts[i].toIntOrNull() ?: return null
            if (v !in 0..255) return null
            out[i] = v
        }
        return out
    }

    private fun parseStrictIpv6Bytes(raw: String): ByteArray? {
        if (raw.isEmpty() || raw.contains('.') || raw.contains('%')) return null
        val doubleColon = raw.indexOf("::")
        if (doubleColon >= 0 && raw.indexOf("::", doubleColon + 2) >= 0) return null
        val head: List<String>
        val tail: List<String>
        if (doubleColon >= 0) {
            val hStr = raw.substring(0, doubleColon)
            val tStr = raw.substring(doubleColon + 2)
            if (hStr.startsWith(":") || tStr.endsWith(":")) return null
            head = if (hStr.isEmpty()) emptyList() else hStr.split(':')
            tail = if (tStr.isEmpty()) emptyList() else tStr.split(':')
            if (head.size + tail.size >= 8) return null
        } else {
            if (raw.startsWith(":") || raw.endsWith(":")) return null
            head = raw.split(':')
            tail = emptyList()
            if (head.size != 8) return null
        }
        val groups = IntArray(8)
        for (i in head.indices) {
            groups[i] = parseHex16(head[i]) ?: return null
        }
        val tailStart = 8 - tail.size
        for (i in tail.indices) {
            groups[tailStart + i] = parseHex16(tail[i]) ?: return null
        }
        val bytes = ByteArray(16)
        for (i in 0 until 8) {
            bytes[i * 2] = ((groups[i] ushr 8) and 0xFF).toByte()
            bytes[i * 2 + 1] = (groups[i] and 0xFF).toByte()
        }
        return bytes
    }

    private fun parseHex16(seg: String): Int? {
        if (seg.isEmpty() || seg.length > 4) return null
        var value = 0
        for (ch in seg) {
            val d = when (ch) {
                in '0'..'9' -> ch.code - '0'.code
                in 'a'..'f' -> ch.code - 'a'.code + 10
                in 'A'..'F' -> ch.code - 'A'.code + 10
                else -> return null
            }
            value = (value shl 4) or d
        }
        return value
    }

    private fun normalizeBasePath(rawPath: String): String {
        if (rawPath.isEmpty() || rawPath == "/") return "/"
        val segments = rawPath.split('/').filter { it.isNotEmpty() }
        if (segments.isEmpty()) return "/"
        return "/" + segments.joinToString("/") + "/"
    }

    // =========================================================================
    // 3. 无锁并发路径构建与路径穿越 / 暗室隔离硬防御
    // =========================================================================

    fun containsForbiddenVaultKeyword(raw: String): Boolean {
        val lower = raw.lowercase(Locale.ROOT)
        return FORBIDDEN_VAULT_KEYWORDS.any { lower.contains(it) }
    }

    fun containsPathTraversalOrEncoding(raw: String): Boolean {
        if (raw.indexOf('\u0000') >= 0) return true
        val lower = raw.lowercase(Locale.ROOT)
        if (lower.contains("..") || lower.contains('\\')) return true
        if (lower.contains("%2e") || lower.contains("%2f") || lower.contains("%5c") || lower.contains("%00")) {
            return true
        }
        if (lower.contains("%252e") || lower.contains("%252f") || lower.contains("%255c")) {
            return true
        }
        if (raw.contains('?') || raw.contains('#')) return true
        for (ch in raw) {
            if (ch.code < 0x20 || ch.code == 0x7F) return true
        }
        return false
    }

    fun isValidMemberId(memberId: String): Boolean {
        if (memberId.isEmpty() || containsPathTraversalOrEncoding(memberId) || containsForbiddenVaultKeyword(memberId)) {
            return false
        }
        return SAFE_SEGMENT_REGEX.matches(memberId)
    }

    fun isValidCursor(cursor: String): Boolean {
        if (cursor.isEmpty() || cursor == "." || cursor == "..") return false
        if (cursor.startsWith(".") || cursor.endsWith(".")) return false
        if (containsPathTraversalOrEncoding(cursor) || containsForbiddenVaultKeyword(cursor)) return false
        return SAFE_CURSOR_REGEX.matches(cursor)
    }

    fun isValidSha256Hex(sha256: String): Boolean = SHA256_HEX_REGEX.matches(sha256)

    /**
     * 规范化并校验用户在 WebDAV 下配置的根目录（支持空串或 1~4 级安全目录名，如 `WithYouSync` 或 `Apps/WithYouSync`）。
     * 返回不带首尾斜杠的安全路径（根目录时返回空串）。
     */
    fun sanitizeRootFolder(rawRootFolder: String?): String {
        val raw = rawRootFolder?.trim().orEmpty()
        if (raw.isEmpty() || raw == "/") return ""
        if (containsPathTraversalOrEncoding(raw) || containsForbiddenVaultKeyword(raw)) {
            throw SecurityException("Unsafe WebDAV root folder rejected: $raw")
        }
        val segments = raw.trim('/').split('/').filter { it.isNotEmpty() }
        require(segments.size <= 4) { "WebDAV root folder nesting exceeds 4 levels" }
        for (seg in segments) {
            if (!SAFE_SEGMENT_REGEX.matches(seg) || containsForbiddenVaultKeyword(seg)) {
                throw SecurityException("Invalid WebDAV root folder segment: $seg")
            }
        }
        return segments.joinToString("/")
    }

    /** 构建无锁 OpLog 密文相对路径：`ops/<memberId>/<cursor>.enc` */
    fun buildOpLogRelativePath(memberId: String, cursor: String): String {
        if (!isValidMemberId(memberId)) {
            throw SecurityException("Unsafe WebDAV memberId rejected")
        }
        if (!isValidCursor(cursor)) {
            throw SecurityException("Unsafe WebDAV cursor rejected")
        }
        return "$OPS_DIR/$memberId/$cursor$ENC_EXTENSION"
    }

    /** 构建成员专属 OpLog 目录路径：`ops/<memberId>/` */
    fun buildMemberOpsDirPath(memberId: String): String {
        if (!isValidMemberId(memberId)) {
            throw SecurityException("Unsafe WebDAV memberId rejected")
        }
        return "$OPS_DIR/$memberId/"
    }

    /** 构建内容寻址密文块相对路径：`blobs/<sha256>.enc` */
    fun buildBlobRelativePath(sha256: String): String {
        if (!isValidSha256Hex(sha256)) {
            throw SecurityException("Unsafe WebDAV blob sha256 rejected")
        }
        return "$BLOBS_DIR/${sha256.lowercase(Locale.ROOT)}$ENC_EXTENSION"
    }

    /** 仅放行允许的目录相对路径：`""`、`ops/`、`ops/<memberId>/`、`blobs/`。 */
    fun isSafeRelativeDirPath(relativePath: String): Boolean {
        if (relativePath.isEmpty()) return true
        if (relativePath.startsWith("/") || !relativePath.endsWith("/")) return false
        if (containsPathTraversalOrEncoding(relativePath) || containsForbiddenVaultKeyword(relativePath)) return false
        val trimmed = relativePath.removeSuffix("/")
        val parts = trimmed.split('/')
        if (parts.any { it.isEmpty() || it == "." || it == ".." }) return false
        return when (parts[0]) {
            OPS_DIR -> when (parts.size) {
                1 -> true
                2 -> isValidMemberId(parts[1])
                else -> false
            }
            BLOBS_DIR -> parts.size == 1
            else -> false
        }
    }

    /** 仅放行单文件密文相对路径：`ops/<memberId>/<cursor>.enc` 或 `blobs/<sha256>.enc`（严禁目录）。 */
    fun isSafeRelativeFilePath(relativePath: String): Boolean {
        if (relativePath.isEmpty() || relativePath.startsWith("/") || relativePath.endsWith("/")) return false
        if (containsPathTraversalOrEncoding(relativePath) || containsForbiddenVaultKeyword(relativePath)) return false
        val parts = relativePath.split('/')
        if (parts.any { it.isEmpty() || it == "." || it == ".." }) return false
        return when (parts[0]) {
            OPS_DIR -> parts.size == 3 &&
                isValidMemberId(parts[1]) &&
                parts[2].endsWith(ENC_EXTENSION) &&
                isValidCursor(parts[2].removeSuffix(ENC_EXTENSION))
            BLOBS_DIR -> parts.size == 2 &&
                parts[1].endsWith(ENC_EXTENSION) &&
                isValidSha256Hex(parts[1].removeSuffix(ENC_EXTENSION))
            else -> false
        }
    }

    /**
     * 校验同步相对路径是否严格落在允许的无锁目录树（`""`、`ops/`、`ops/<member>/`、`ops/<member>/<cursor>.enc`、
     * `blobs/`、`blobs/<sha256>.enc`）之内，严禁穿越与 `vault` 关键字。
     */
    fun isSafeRelativeSyncPath(relativePath: String): Boolean =
        isSafeRelativeDirPath(relativePath) || isSafeRelativeFilePath(relativePath)

    /** 将校验后的 HTTPS 端点、根目录与相对同步路径拼接为完整 HTTPS URL，二次确认前缀无逃逸。 */
    fun resolveRemoteUrl(
        endpoint: ValidatedWebDavEndpoint,
        rootFolder: String,
        relativePath: String,
    ): String {
        val cleanRoot = sanitizeRootFolder(rootFolder)
        if (!isSafeRelativeSyncPath(relativePath)) {
            throw SecurityException("Blocked unsafe WebDAV relative sync path")
        }
        val sb = StringBuilder(endpoint.normalizedBaseUrl)
        if (cleanRoot.isNotEmpty()) {
            sb.append(cleanRoot).append('/')
        }
        sb.append(relativePath)
        val finalUrl = sb.toString()
        if (!finalUrl.startsWith(endpoint.normalizedBaseUrl)) {
            throw SecurityException("Resolved WebDAV URL escaped base endpoint")
        }
        return finalUrl
    }

    // =========================================================================
    // 4. Basic Auth Header 编码与安全脱敏日志
    // =========================================================================

    fun buildBasicAuthHeader(username: String, password: String): String {
        require(username.isNotEmpty() && username.length <= 256) { "WebDAV username must not be empty" }
        require(password.isNotEmpty() && password.length <= 512) { "WebDAV password must not be empty" }
        require(!username.contains(':') && !containsHeaderControlChars(username)) {
            "WebDAV username contains illegal ':' or control characters"
        }
        require(!containsHeaderControlChars(password)) {
            "WebDAV password contains illegal control characters"
        }
        val raw = "$username:$password".toByteArray(StandardCharsets.UTF_8)
        return try {
            "Basic ${encodeBase64(raw)}"
        } finally {
            Arrays.fill(raw, 0.toByte())
        }
    }

    private fun containsHeaderControlChars(value: String): Boolean {
        for (ch in value) {
            if (ch == '\r' || ch == '\n' || ch == '\u0000' || ch.code < 0x20 || ch.code == 0x7F) {
                return true
            }
        }
        return false
    }

    /** 对任何将要记录、回报或展示的日志文本进行全维度敏感凭据脱敏。 */
    fun redactForLog(
        rawText: String,
        secretPassword: String? = null,
        authHeader: String? = null,
    ): String {
        var result = rawText
        if (!authHeader.isNullOrEmpty()) {
            result = result.replace(authHeader, "Basic [REDACTED]")
        }
        if (!secretPassword.isNullOrEmpty() && secretPassword.length >= 2) {
            result = result.replace(secretPassword, "[REDACTED]")
        }
        result = AUTH_HEADER_REGEX.replace(result) { m -> "${m.groupValues[1]}[REDACTED]" }
        result = STANDALONE_BASIC_REGEX.replace(result, "Basic [REDACTED]")
        result = URL_USERINFO_REGEX.replace(result) { m -> "${m.groupValues[1]}[REDACTED]@" }
        result = SECRET_KV_REGEX.replace(result) { m -> "${m.groupValues[1]}[REDACTED]${m.groupValues[3]}" }
        return result
    }

    fun maskUsernameForLog(username: String): String {
        val trimmed = username.trim()
        if (trimmed.isEmpty()) return "***"
        val at = trimmed.indexOf('@')
        return if (at > 0) {
            val local = trimmed.substring(0, at)
            val domain = trimmed.substring(at)
            val prefix = if (local.length <= 2) local.take(1) else local.take(2)
            "$prefix***$domain"
        } else {
            val prefix = if (trimmed.length <= 2) trimmed.take(1) else trimmed.take(2)
            "$prefix***"
        }
    }

    // =========================================================================
    // 5. WebDAV PROPFIND 流式 XML 解析（零 DOM 树 + 深度/条目硬限 + 200 状态校验 + 防 XXE）
    // =========================================================================

    private class PropfindEntryLimitException : RuntimeException()

    fun parsePropfindResponse(
        xmlText: String,
        baseCollectionPath: String? = null,
        expectedHost: String? = null,
    ): List<WebDavResourceEntry> {
        if (xmlText.isBlank()) return emptyList()
        val xmlBytes = xmlText.toByteArray(StandardCharsets.UTF_8)
        if (xmlBytes.size > MAX_PROPFIND_XML_BYTES) {
            throw IllegalArgumentException("PROPFIND XML exceeds limit of $MAX_PROPFIND_XML_BYTES bytes")
        }

        // 静态硬拦截 DTD / ENTITY，彻底杜绝 XXE 与 Billion Laughs（兼容所有 Android/JVM XML 解析器）
        val upperPreview = xmlText.uppercase(Locale.ROOT)
        if (upperPreview.contains("<!DOCTYPE") || upperPreview.contains("<!ENTITY")) {
            throw SecurityException("XXE/DTD declarations are strictly forbidden in WebDAV XML response")
        }

        val normalizedSelfPath = baseCollectionPath?.let { normalizeDecodedPath(it) }
        val normalizedExpectedHost = expectedHost?.trim()?.removePrefix("[")?.removeSuffix("]")?.lowercase(Locale.ROOT)
        val results = ArrayList<WebDavResourceEntry>()

        val factory = SAXParserFactory.newInstance().apply {
            isNamespaceAware = true
            isValidating = false
            runCatching { isXIncludeAware = false }
            runCatching { setFeature("http://apache.org/xml/features/disallow-doctype-decl", true) }
            runCatching { setFeature("http://xml.org/sax/features/external-general-entities", false) }
            runCatching { setFeature("http://xml.org/sax/features/external-parameter-entities", false) }
            runCatching { setFeature("http://apache.org/xml/features/nonvalidating/load-external-dtd", false) }
        }

        val handler = object : DefaultHandler() {
            private var depth = 0
            private var responseCount = 0

            private var inResponse = false
            private var inPropstat = false
            private var inProp = false
            private var inResourceType = false

            private var currentTextTag: String? = null
            private val textBuf = StringBuilder(128)

            private var currentHref: String? = null
            private var has200Propstat = false
            private var hasNon200Propstat = false
            private var hasImplicitPropstat = false

            private var okIsCollection = false
            private var okContentLength: Long? = null
            private var okEtag: String? = null
            private var okLastModified: String? = null

            private var implicitIsCollection = false
            private var implicitContentLength: Long? = null
            private var implicitEtag: String? = null
            private var implicitLastModified: String? = null

            private var psStatusText: String? = null
            private var psIsCollection = false
            private var psContentLength: Long? = null
            private var psEtag: String? = null
            private var psLastModified: String? = null

            private fun resetResponseState() {
                currentHref = null
                has200Propstat = false
                hasNon200Propstat = false
                hasImplicitPropstat = false
                okIsCollection = false
                okContentLength = null
                okEtag = null
                okLastModified = null
                implicitIsCollection = false
                implicitContentLength = null
                implicitEtag = null
                implicitLastModified = null
                resetPropstatState()
            }

            private fun resetPropstatState() {
                inPropstat = false
                inProp = false
                inResourceType = false
                psStatusText = null
                psIsCollection = false
                psContentLength = null
                psEtag = null
                psLastModified = null
            }

            override fun resolveEntity(publicId: String?, systemId: String?): InputSource {
                throw SecurityException("External XML entities are strictly forbidden in PROPFIND response")
            }

            override fun unparsedEntityDecl(
                name: String?,
                publicId: String?,
                systemId: String?,
                notationName: String?,
            ) {
                throw SecurityException("Unparsed XML entities are strictly forbidden in PROPFIND response")
            }

            override fun notationDecl(name: String?, publicId: String?, systemId: String?) {
                throw SecurityException("XML notation declarations are strictly forbidden in PROPFIND response")
            }

            override fun startElement(
                uri: String?,
                localName: String?,
                qName: String?,
                attributes: Attributes?,
            ) {
                depth++
                if (depth > MAX_PROPFIND_XML_DEPTH) {
                    throw SecurityException("PROPFIND XML nesting depth exceeds limit ($MAX_PROPFIND_XML_DEPTH)")
                }
                val tag = resolveLocalTagName(localName, qName)
                when {
                    tag == "response" && !inResponse -> {
                        responseCount++
                        if (responseCount > MAX_PROPFIND_ENTRIES) {
                            throw PropfindEntryLimitException()
                        }
                        inResponse = true
                        resetResponseState()
                    }
                    inResponse && !inPropstat && tag == "href" -> {
                        currentTextTag = "href"
                        textBuf.setLength(0)
                    }
                    inResponse && !inPropstat && tag == "propstat" -> {
                        resetPropstatState()
                        inPropstat = true
                    }
                    inPropstat && !inProp && tag == "status" -> {
                        currentTextTag = "status"
                        textBuf.setLength(0)
                    }
                    inPropstat && !inProp && tag == "prop" -> {
                        inProp = true
                    }
                    inProp && tag == "resourcetype" -> {
                        inResourceType = true
                    }
                    inResourceType && tag == "collection" -> {
                        psIsCollection = true
                    }
                    inProp && (tag == "getcontentlength" || tag == "getetag" || tag == "getlastmodified") -> {
                        currentTextTag = tag
                        textBuf.setLength(0)
                    }
                }
            }

            override fun characters(ch: CharArray, start: Int, length: Int) {
                if (currentTextTag == null || length <= 0) return
                val remaining = MAX_PROPFIND_TEXT_CHARS - textBuf.length
                if (remaining > 0) {
                    textBuf.append(ch, start, minOf(length, remaining))
                }
            }

            override fun endElement(uri: String?, localName: String?, qName: String?) {
                val tag = resolveLocalTagName(localName, qName)
                if (currentTextTag == tag) {
                    val value = textBuf.toString().trim()
                    when (tag) {
                        "href" -> if (currentHref == null && value.isNotEmpty()) currentHref = value
                        "status" -> psStatusText = value
                        "getcontentlength" -> {
                            val parsedLen = value.toLongOrNull()?.takeIf { it >= 0L }
                            if (parsedLen != null) psContentLength = parsedLen
                        }
                        "getetag" -> if (value.isNotEmpty()) psEtag = value
                        "getlastmodified" -> if (value.isNotEmpty()) psLastModified = value
                    }
                    currentTextTag = null
                    textBuf.setLength(0)
                }

                when {
                    inResourceType && tag == "resourcetype" -> inResourceType = false
                    inProp && tag == "prop" -> {
                        inProp = false
                        inResourceType = false
                    }
                    inPropstat && tag == "propstat" -> {
                        val statusText = psStatusText
                        if (statusText != null) {
                            val code = parsePropstatStatusCode(statusText)
                            if (code == 200) {
                                has200Propstat = true
                                okIsCollection = okIsCollection || psIsCollection
                                if (psContentLength != null) okContentLength = psContentLength
                                if (psEtag != null) okEtag = psEtag
                                if (psLastModified != null) okLastModified = psLastModified
                            } else {
                                hasNon200Propstat = true
                            }
                        } else {
                            hasImplicitPropstat = true
                            implicitIsCollection = implicitIsCollection || psIsCollection
                            if (psContentLength != null) implicitContentLength = psContentLength
                            if (psEtag != null) implicitEtag = psEtag
                            if (psLastModified != null) implicitLastModified = psLastModified
                        }
                        resetPropstatState()
                    }
                    inResponse && tag == "response" -> {
                        finalizeResponse(
                            rawHref = currentHref,
                            has200Propstat = has200Propstat,
                            hasNon200Propstat = hasNon200Propstat,
                            hasImplicitPropstat = hasImplicitPropstat,
                            isCollectionProp = if (has200Propstat) okIsCollection else implicitIsCollection,
                            contentLengthProp = if (has200Propstat) okContentLength else implicitContentLength,
                            etagProp = if (has200Propstat) okEtag else implicitEtag,
                            lastModifiedProp = if (has200Propstat) okLastModified else implicitLastModified,
                            normalizedSelfPath = normalizedSelfPath,
                            normalizedExpectedHost = normalizedExpectedHost,
                            out = results,
                        )
                        inResponse = false
                        resetResponseState()
                    }
                }
                depth = (depth - 1).coerceAtLeast(0)
            }
        }

        try {
            val parser = factory.newSAXParser()
            parser.parse(ByteArrayInputStream(xmlBytes), handler)
        } catch (_: PropfindEntryLimitException) {
            // 已触达 MAX_PROPFIND_ENTRIES 上限，流式早停返回已收集结果
        }
        return results
    }

    private fun resolveLocalTagName(localName: String?, qName: String?): String {
        if (!localName.isNullOrEmpty()) return localName.lowercase(Locale.ROOT)
        val raw = qName ?: return ""
        return raw.substringAfter(':', raw).lowercase(Locale.ROOT)
    }

    private fun parsePropstatStatusCode(statusLine: String): Int {
        val m = PROPFIND_STATUS_REGEX.matchEntire(statusLine.trim()) ?: return 0
        return m.groupValues[1].toIntOrNull() ?: 0
    }

    private fun finalizeResponse(
        rawHref: String?,
        has200Propstat: Boolean,
        hasNon200Propstat: Boolean,
        hasImplicitPropstat: Boolean,
        isCollectionProp: Boolean,
        contentLengthProp: Long?,
        etagProp: String?,
        lastModifiedProp: String?,
        normalizedSelfPath: String?,
        normalizedExpectedHost: String?,
        out: MutableList<WebDavResourceEntry>,
    ) {
        if (out.size >= MAX_PROPFIND_ENTRIES) return
        if (rawHref.isNullOrBlank()) return
        if (!has200Propstat && hasNon200Propstat) return
        if (!has200Propstat && !hasImplicitPropstat) return

        val pathOnly = extractSafePathFromHref(rawHref, normalizedExpectedHost) ?: return
        if (containsPathTraversalOrEncoding(pathOnly)) return

        val decodedPath = percentDecodeUtf8OrNull(pathOnly) ?: return
        if (decodedPath.contains("..") ||
            decodedPath.contains('\\') ||
            decodedPath.indexOf('\u0000') >= 0 ||
            containsForbiddenVaultKeyword(decodedPath)
        ) {
            return
        }

        val normalizedDecoded = normalizeDecodedPath(decodedPath)
        if (normalizedSelfPath != null) {
            if (normalizedDecoded == normalizedSelfPath) return
            val expectedPrefix = if (normalizedSelfPath == "/") "/" else "$normalizedSelfPath/"
            if (!normalizedDecoded.startsWith(expectedPrefix)) return
            val childRemainder = normalizedDecoded.removePrefix(expectedPrefix)
            if (childRemainder.isEmpty() || childRemainder.contains('/')) return
        }

        val isCollection = isCollectionProp || decodedPath.endsWith("/")
        val name = normalizedDecoded.trimEnd('/').substringAfterLast('/', missingDelimiterValue = "")
        if (name.isEmpty() || containsForbiddenVaultKeyword(name)) return

        out.add(
            WebDavResourceEntry(
                href = rawHref,
                decodedPath = decodedPath,
                normalizedName = name,
                isCollection = isCollection,
                contentLength = contentLengthProp?.coerceAtLeast(0L) ?: 0L,
                etag = etagProp,
                lastModified = lastModifiedProp,
            ),
        )
    }

    private fun extractSafePathFromHref(rawHref: String, normalizedExpectedHost: String?): String? {
        val trimmed = rawHref.trim()
        if (trimmed.isEmpty() || trimmed.startsWith("//")) return null
        if (trimmed.contains("://")) {
            return try {
                val uri = URI(trimmed)
                val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return null
                if (scheme != "https") return null
                if (uri.rawUserInfo != null || uri.rawQuery != null || uri.rawFragment != null) return null
                val hrefHost = uri.host?.trim()?.removePrefix("[")?.removeSuffix("]")?.lowercase(Locale.ROOT)
                    ?: return null
                if (hrefHost.isEmpty()) return null
                if (!normalizedExpectedHost.isNullOrEmpty() && hrefHost != normalizedExpectedHost) {
                    return null
                }
                uri.rawPath?.takeIf { it.isNotEmpty() }
            } catch (_: Exception) {
                null
            }
        }
        val firstSlash = trimmed.indexOf('/')
        val firstColon = trimmed.indexOf(':')
        if (firstColon >= 0 && (firstSlash < 0 || firstColon < firstSlash)) {
            return null
        }
        return trimmed
    }

    private fun normalizeDecodedPath(path: String): String {
        val trimmed = path.trim()
        if (trimmed.isEmpty() || trimmed == "/") return "/"
        return "/" + trimmed.trim('/')
    }

    private fun percentDecodeUtf8OrNull(raw: String): String? {
        val out = ByteArrayOutputStream(raw.length)
        var i = 0
        while (i < raw.length) {
            val ch = raw[i]
            if (ch == '%') {
                if (i + 2 >= raw.length) return null
                val hi = hexDigit(raw[i + 1])
                val lo = hexDigit(raw[i + 2])
                if (hi < 0 || lo < 0) return null
                out.write((hi shl 4) or lo)
                i += 3
            } else {
                val utf8 = ch.toString().toByteArray(StandardCharsets.UTF_8)
                out.write(utf8)
                i++
            }
        }
        return String(out.toByteArray(), StandardCharsets.UTF_8)
    }

    /**
     * 将 HTTP 响应状态码映射为结构化错误码：
     * - 2xx 返回 `null`；
     * - 401/403/404/409/410/429/5xx 等映射为 `http_<statusCode>`；
     * - 绝不映射为 [ERROR_CODE_CREDENTIALS_MISSING]。
     */
    fun classifyHttpStatusErrorCode(statusCode: Int): String? = when {
        statusCode in 200..299 -> null
        statusCode >= 300 -> "http_$statusCode"
        else -> null
    }

    /**
     * 将底层网络/TLS/DNS/超时异常精确分类为结构化错误码：
     * 沿 cause 链深查最多 6 层，确保外层 IOException 不会掩盖内层 TLS/DNS/Timeout，
     * 且严格保证任何传输层异常绝不会误标为 [ERROR_CODE_CREDENTIALS_MISSING]。
     */
    fun classifyTransportThrowableErrorCode(throwable: Throwable): String {
        var cur: Throwable? = throwable
        var depth = 0
        var sawSecurity = false
        var sawInvalidArg = false
        var sawNetwork = false
        while (cur != null && depth < 6) {
            when (cur) {
                is SSLException, is CertificateException, is GeneralSecurityException -> return ERROR_CODE_TLS
                is UnknownHostException -> return ERROR_CODE_DNS
                is SocketTimeoutException, is TimeoutException -> return ERROR_CODE_TIMEOUT
                else -> {
                    if (cur.javaClass.simpleName == "GaiException") return ERROR_CODE_DNS
                    when (cur) {
                        is SecurityException -> sawSecurity = true
                        is IllegalArgumentException -> sawInvalidArg = true
                        is InterruptedIOException -> {
                            if (cur.message?.contains("timeout", ignoreCase = true) == true) {
                                return ERROR_CODE_TIMEOUT
                            }
                            sawNetwork = true
                        }
                        is ConnectException, is NoRouteToHostException, is SocketException, is EOFException, is IOException -> {
                            sawNetwork = true
                        }
                    }
                }
            }
            val next = cur.cause
            if (next === cur) break
            cur = next
            depth++
        }
        return when {
            sawSecurity -> ERROR_CODE_SECURITY_BLOCKED
            sawInvalidArg -> ERROR_CODE_INVALID_REQUEST
            sawNetwork -> ERROR_CODE_NETWORK_UNREACHABLE
            else -> ERROR_CODE_NETWORK_UNREACHABLE
        }
    }

    private fun hexDigit(ch: Char): Int = when (ch) {
        in '0'..'9' -> ch.code - '0'.code
        in 'a'..'f' -> ch.code - 'a'.code + 10
        in 'A'..'F' -> ch.code - 'A'.code + 10
        else -> -1
    }
}

/**
 * V11.0 Android 原生 WebDAV 异地零知识加密同步控制器。
 *
 * 架构与安全设计：
 * - 单人未配对态构造即静默，物理 0 字节外联；
 * - 全程基于 JDK [HttpsURLConnection]，严格拒绝明文 HTTP、禁用自动重定向防降级与 SSRF；
 * - 支持轻量 `PROPFIND`、`MKCOL`、`PUT`（原子上传密文 OpLog/Blob）、`GET`（拉取密文）、`DELETE`；
 * - WebDAV 密码通过 Android Keystore (`AES/GCM/NoPadding` 256-bit) 硬件加密后存入私有 `SharedPreferences`，
 *   当部分机型 Keystore 异常时平滑降级为应用沙盒随机种子 + PBKDF2-HMAC-SHA256 + AES-256-GCM 密文存储，绝不明文落盘、绝不崩溃；
 * - 精准回调每笔请求发送与接收字节数至 [onTraffic]，全部错误与日志自动脱敏。
 */
class WebDavSyncController(
    context: Context,
    private val onTraffic: (sent: Long, received: Long) -> Unit,
) {
    data class WebDavConfig(
        val presetId: String,
        val endpointUrl: String,
        val rootFolder: String,
        val username: String,
        val hasPassword: Boolean,
        val allowPrivateLanHttps: Boolean,
    )

    data class SaveConfigResult(
        val ok: Boolean,
        val staleCommit: Boolean = false,
        val errorCode: String? = null,
        val errorMessage: String? = null,
        val commitGeneration: Long? = null,
        val committedGeneration: Long = 0L,
        val configRevision: Long = 0L,
    )

    data class WebDavOperationResult<T>(
        val ok: Boolean,
        val statusCode: Int,
        val data: T? = null,
        val errorMessage: String? = null,
        val sentBytes: Long = 0L,
        val receivedBytes: Long = 0L,
        val errorCode: String? = null,
    )

    internal data class RequestExecutionSnapshot(
        val method: String,
        val targetUrl: String,
        val endpointHost: String,
        val rootFolder: String,
        val username: String,
        val password: String,
        val allowPrivateLanHttps: Boolean,
        val extraHeaders: Map<String, String>,
        val requestBody: ByteArray?,
        val maxResponseBytes: Int,
    )

    private data class ResolvedCredentials(
        val endpoint: WebDavSyncSpec.ValidatedWebDavEndpoint,
        val rootFolder: String,
        val username: String,
        val password: String,
        val allowPrivateLanHttps: Boolean,
    )

    private data class ParsedHttpResponseHeaders(
        val statusCode: Int,
        val headers: Map<String, String>,
        val rawHeaderByteCount: Int,
    )

    /**
     * 固定已校验目标 IP 的 TLS [SSLSocketFactory]（彻底根除 DNS Rebinding TOCTOU）：
     * - 底层直连 `pinnedAddress` 且强制 `Proxy.NO_PROXY`；
     * - 使用原始 `expectedHost` 设定 TLS SNI（域名场景）与 HTTPS 主机名身份标识校验；
     * - 当底层（如 Android OkHttp/Conscrypt）传入外部已建 TCP Socket 时，复检其远端 IP 必须命中允许集合。
     */
    private class PinnedAddressSSLSocketFactory(
        private val expectedHost: String,
        private val pinnedAddress: InetAddress,
        private val allowedAddresses: List<InetAddress>,
        private val connectTimeoutMs: Int,
        private val delegate: SSLSocketFactory = SSLSocketFactory.getDefault() as SSLSocketFactory,
    ) : SSLSocketFactory() {

        override fun getDefaultCipherSuites(): Array<String> = delegate.defaultCipherSuites

        override fun getSupportedCipherSuites(): Array<String> = delegate.supportedCipherSuites

        @Throws(IOException::class)
        override fun createSocket(s: Socket, host: String, port: Int, autoClose: Boolean): Socket {
            val remoteAddr = s.inetAddress
            val matchesAllowed = remoteAddr != null && allowedAddresses.any {
                Arrays.equals(it.address, remoteAddr.address)
            }
            if (!matchesAllowed) {
                runCatching { s.close() }
                throw SecurityException("Blocked DNS rebinding mismatch on TLS socket")
            }
            val ssl = delegate.createSocket(s, expectedHost, port, autoClose) as SSLSocket
            configureTlsSocket(ssl, expectedHost)
            return ssl
        }

        @Throws(IOException::class)
        override fun createSocket(host: String, port: Int): Socket =
            connectPinnedSslSocket(port, localAddress = null, localPort = 0)

        @Throws(IOException::class)
        override fun createSocket(host: String, port: Int, localHost: InetAddress, localPort: Int): Socket =
            connectPinnedSslSocket(port, localAddress = localHost, localPort = localPort)

        @Throws(IOException::class)
        override fun createSocket(host: InetAddress, port: Int): Socket =
            connectPinnedSslSocket(port, localAddress = null, localPort = 0)

        @Throws(IOException::class)
        override fun createSocket(
            address: InetAddress,
            port: Int,
            localAddress: InetAddress,
            localPort: Int,
        ): Socket = connectPinnedSslSocket(port, localAddress = localAddress, localPort = localPort)

        @Throws(IOException::class)
        override fun createSocket(): Socket {
            throw IOException("Unconnected SSLSocket creation is disabled for pinned-IP WebDAV transport")
        }

        @Throws(IOException::class)
        private fun connectPinnedSslSocket(
            port: Int,
            localAddress: InetAddress?,
            localPort: Int,
        ): SSLSocket {
            val rawSocket = Socket(Proxy.NO_PROXY)
            try {
                if (localAddress != null) {
                    rawSocket.bind(InetSocketAddress(localAddress, localPort))
                }
                rawSocket.connect(InetSocketAddress(pinnedAddress, port), connectTimeoutMs)
                val ssl = delegate.createSocket(rawSocket, expectedHost, port, true) as SSLSocket
                configureTlsSocket(ssl, expectedHost)
                return ssl
            } catch (t: Throwable) {
                runCatching { rawSocket.close() }
                if (t is IOException) throw t
                throw IOException("Pinned TLS connect failed: ${t.message}", t)
            }
        }
    }

    private val appContext: Context = context.applicationContext
    private val prefs: SharedPreferences =
        appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val secureRandom = SecureRandom()
    private val credLock = Any()
    private val seedTmpSeq = AtomicLong(0L)

    private val totalSentBytes = AtomicLong(0L)
    private val totalReceivedBytes = AtomicLong(0L)

    // 均受 credLock 严密保护：单调提交代际水位线与本地凭据修订号，
    // 防止已派发但延迟到达的旧 saveWebDavConfig 在并发交错或取消后覆写更新的凭据。
    private var lastCommittedGeneration: Long = 0L
    private var configRevision: Long = 0L

    @Volatile
    private var inMemoryFallbackSeed: ByteArray? = null

    internal var requestExecutorForTest: ((RequestExecutionSnapshot) -> WebDavOperationResult<ByteArray>)? = null

    // =========================================================================
    // 1. 凭据安全存储（后端模式强绑定 + 全量锁内加解密 + 原子落盘 + 单调代际门控）
    // =========================================================================

    fun saveConfig(
        endpointUrl: String,
        rootFolder: String = WebDavSyncSpec.DEFAULT_ROOT_FOLDER,
        username: String,
        password: String,
        presetId: String = WebDavSyncSpec.WebDavPresetId.CUSTOM.wireValue,
        allowPrivateLanHttps: Boolean = false,
    ) {
        saveConfigGuarded(
            endpointUrl = endpointUrl,
            rootFolder = rootFolder,
            username = username,
            password = password,
            presetId = presetId,
            allowPrivateLanHttps = allowPrivateLanHttps,
            commitGeneration = null,
            expectedRevision = null,
        )
    }

    /**
     * 带可选单调代际（[commitGeneration]）与乐观锁修订号（[expectedRevision]）保护的串行凭据保存：
     * - 依然强制 HTTPS 端点与账密合法性校验；
     * - 全程在 [credLock] 内序列化校验、加密、同步落盘并推进水位线；
     * - 收到小于等于已提交代际（或 <= 0）的滞后提交时安全拒绝，绝不覆盖现有凭据，返回 `ok=false, staleCommit=true`；
     * - 不传 [commitGeneration] 与 [expectedRevision] 的旧调用保持 100% 向后兼容且不回退既有水位线。
     */
    fun saveConfigGuarded(
        endpointUrl: String,
        rootFolder: String = WebDavSyncSpec.DEFAULT_ROOT_FOLDER,
        username: String,
        password: String,
        presetId: String = WebDavSyncSpec.WebDavPresetId.CUSTOM.wireValue,
        allowPrivateLanHttps: Boolean = false,
        commitGeneration: Long? = null,
        expectedRevision: Long? = null,
    ): SaveConfigResult {
        val validatedEndpoint = WebDavSyncSpec.validateHttpsEndpoint(endpointUrl, allowPrivateLanHttps)
        val cleanRoot = WebDavSyncSpec.sanitizeRootFolder(rootFolder)
        val cleanUser = username.trim()
        // 验证用户名/密码格式合法性
        WebDavSyncSpec.buildBasicAuthHeader(cleanUser, password)

        synchronized(credLock) {
            if (commitGeneration != null &&
                (commitGeneration <= 0L || commitGeneration <= lastCommittedGeneration)
            ) {
                return SaveConfigResult(
                    ok = false,
                    staleCommit = true,
                    errorCode = WebDavSyncSpec.ERROR_CODE_STALE_COMMIT,
                    errorMessage = "Ignored stale WebDAV config commit (generation $commitGeneration <= committed $lastCommittedGeneration)",
                    commitGeneration = commitGeneration,
                    committedGeneration = lastCommittedGeneration,
                    configRevision = configRevision,
                )
            }
            if (expectedRevision != null && expectedRevision != configRevision) {
                return SaveConfigResult(
                    ok = false,
                    staleCommit = true,
                    errorCode = WebDavSyncSpec.ERROR_CODE_STALE_COMMIT,
                    errorMessage = "Ignored stale WebDAV config commit (expectedRevision $expectedRevision != current $configRevision)",
                    commitGeneration = commitGeneration,
                    committedGeneration = lastCommittedGeneration,
                    configRevision = configRevision,
                )
            }
            val encrypted = encryptPasswordSafeLocked(password)
            val committed = prefs.edit()
                .putString(KEY_PRESET_ID, WebDavSyncSpec.WebDavPresetId.fromWire(presetId).wireValue)
                .putString(KEY_ENDPOINT_URL, validatedEndpoint.normalizedBaseUrl)
                .putString(KEY_ROOT_FOLDER, cleanRoot)
                .putString(KEY_USERNAME, cleanUser)
                .putBoolean(KEY_ALLOW_PRIVATE_LAN, allowPrivateLanHttps)
                .putString(KEY_ENC_BACKEND, encrypted.backendTag)
                .putString(KEY_ENC_MODE, encrypted.mode)
                .putString(KEY_ENC_SALT, encrypted.saltBase64)
                .putString(KEY_ENC_IV, encrypted.ivBase64)
                .putString(KEY_ENC_CIPHERTEXT, encrypted.ciphertextBase64)
                .commit()
            if (!committed) {
                throw IOException("Failed to synchronously commit WebDAV credentials")
            }
            if (commitGeneration != null && commitGeneration > lastCommittedGeneration) {
                lastCommittedGeneration = commitGeneration
            }
            configRevision += 1L
            return SaveConfigResult(
                ok = true,
                staleCommit = false,
                commitGeneration = commitGeneration,
                committedGeneration = lastCommittedGeneration,
                configRevision = configRevision,
            )
        }
    }

    fun getCommitState(): Pair<Long, Long> = synchronized(credLock) {
        lastCommittedGeneration to configRevision
    }

    /**
     * 仅在 [credLock] 内单调推进代际水位线而不修改已保存凭据，
     * 供调用方显式作废滞后或已取消的旧提交代际。
     */
    fun advanceCommitGeneration(minCommitGeneration: Long): Pair<Long, Long> {
        require(minCommitGeneration > 0L) { "commitGeneration must be positive" }
        return synchronized(credLock) {
            if (minCommitGeneration > lastCommittedGeneration) {
                lastCommittedGeneration = minCommitGeneration
            }
            lastCommittedGeneration to configRevision
        }
    }

    fun loadConfig(): WebDavConfig? {
        synchronized(credLock) {
            val endpointUrl = prefs.getString(KEY_ENDPOINT_URL, null) ?: return null
            val username = prefs.getString(KEY_USERNAME, null) ?: return null
            val ct = prefs.getString(KEY_ENC_CIPHERTEXT, null)
            return WebDavConfig(
                presetId = prefs.getString(KEY_PRESET_ID, WebDavSyncSpec.WebDavPresetId.CUSTOM.wireValue)
                    ?: WebDavSyncSpec.WebDavPresetId.CUSTOM.wireValue,
                endpointUrl = endpointUrl,
                rootFolder = prefs.getString(KEY_ROOT_FOLDER, WebDavSyncSpec.DEFAULT_ROOT_FOLDER)
                    ?: WebDavSyncSpec.DEFAULT_ROOT_FOLDER,
                username = username,
                hasPassword = !ct.isNullOrEmpty(),
                allowPrivateLanHttps = prefs.getBoolean(KEY_ALLOW_PRIVATE_LAN, false),
            )
        }
    }

    fun isConfigured(): Boolean = loadConfig()?.hasPassword == true

    fun clearConfig(minCommitGeneration: Long? = null) {
        synchronized(credLock) {
            if (minCommitGeneration != null && minCommitGeneration > lastCommittedGeneration) {
                lastCommittedGeneration = minCommitGeneration
            }
            configRevision += 1L
            runCatching { prefs.edit().clear().commit() }
            runCatching {
                val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
                ks.load(null)
                if (ks.containsAlias(KEYSTORE_ALIAS)) {
                    ks.deleteEntry(KEYSTORE_ALIAS)
                }
            }
            inMemoryFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
            inMemoryFallbackSeed = null
            runCatching {
                val dir = appContext.filesDir
                val seedFile = File(dir, FALLBACK_SEED_FILE_NAME)
                wipeAndDeleteFileInPlace(seedFile)
                dir.listFiles()?.forEach { candidate ->
                    if (candidate.isFile &&
                        candidate.name.startsWith("$FALLBACK_SEED_FILE_NAME.") &&
                        (candidate.name.endsWith(".tmp") || candidate.name.endsWith(".bak"))
                    ) {
                        wipeAndDeleteFileInPlace(candidate)
                    }
                }
            }
        }
    }

    fun getTotalTraffic(): Pair<Long, Long> = totalSentBytes.get() to totalReceivedBytes.get()

    // =========================================================================
    // 2. WebDAV 核心同步操作（PROPFIND / MKCOL / PUT / GET / DELETE + 纯内存探针）
    // =========================================================================

    private fun <T> credentialsMissingResult(): WebDavOperationResult<T> = WebDavOperationResult(
        ok = false,
        statusCode = 0,
        errorMessage = "WebDAV not configured",
        errorCode = WebDavSyncSpec.ERROR_CODE_CREDENTIALS_MISSING,
    )

    /**
     * 纯内存探针验证临时 WebDAV 凭据（先验证后落盘）：
     * - 严格校验 HTTPS 端点、目录路径与 Basic Auth 凭据合法性；
     * - 仅在内存构造临时凭据执行远端 PROPFIND（或显式请求时执行目录校验）；
     * - 绝不写入、覆写或触碰 `SharedPreferences` / AndroidKeyStore 中的原持久化凭据！
     */
    fun probeConnection(
        endpointUrl: String,
        username: String,
        password: String,
        rootFolder: String = WebDavSyncSpec.DEFAULT_ROOT_FOLDER,
        allowPrivateLanHttps: Boolean = false,
        ensureDirs: Boolean = false,
        memberId: String = "",
    ): WebDavOperationResult<Boolean> {
        val validatedEndpoint = try {
            WebDavSyncSpec.validateHttpsEndpoint(endpointUrl, allowPrivateLanHttps)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                data = false,
                errorMessage = WebDavSyncSpec.redactForLog(
                    t.message.orEmpty().ifBlank { "Invalid HTTPS WebDAV endpoint" },
                    secretPassword = password,
                ),
                errorCode = WebDavSyncSpec.ERROR_CODE_INVALID_ENDPOINT,
            )
        }
        val cleanRoot = try {
            WebDavSyncSpec.sanitizeRootFolder(rootFolder)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                data = false,
                errorMessage = WebDavSyncSpec.redactForLog(
                    t.message.orEmpty().ifBlank { "Invalid WebDAV rootFolder" },
                    secretPassword = password,
                ),
                errorCode = WebDavSyncSpec.ERROR_CODE_INVALID_ROOT_FOLDER,
            )
        }
        val cleanUser = username.trim()
        try {
            WebDavSyncSpec.buildBasicAuthHeader(cleanUser, password)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                data = false,
                errorMessage = WebDavSyncSpec.redactForLog(
                    t.message.orEmpty().ifBlank { "Invalid WebDAV credentials" },
                    secretPassword = password,
                ),
                errorCode = WebDavSyncSpec.ERROR_CODE_INVALID_CREDENTIALS,
            )
        }
        val tempCreds = ResolvedCredentials(
            endpoint = validatedEndpoint,
            rootFolder = cleanRoot,
            username = cleanUser,
            password = password,
            allowPrivateLanHttps = allowPrivateLanHttps,
        )
        val cleanMemberId = memberId.trim()
        return if (ensureDirs && cleanMemberId.isNotEmpty()) {
            ensureRemoteDirectoriesWithCredentials(cleanMemberId, tempCreds)
        } else {
            testConnectionWithCredentials(tempCreds)
        }
    }

    fun testConnection(): WebDavOperationResult<Boolean> {
        val creds = loadResolvedCredentialsOrNull() ?: return credentialsMissingResult()
        return testConnectionWithCredentials(creds)
    }

    private fun testConnectionWithCredentials(creds: ResolvedCredentials): WebDavOperationResult<Boolean> {
        val targetUrl = WebDavSyncSpec.resolveRemoteUrl(creds.endpoint, "", "")
        val res = executeHttpsRequest(
            method = "PROPFIND",
            targetUrl = targetUrl,
            creds = creds,
            extraHeaders = mapOf(
                "Depth" to "0",
                "Content-Type" to "application/xml; charset=utf-8",
            ),
            requestBody = WebDavSyncSpec.PROPFIND_REQUEST_XML.toByteArray(StandardCharsets.UTF_8),
            maxResponseBytes = WebDavSyncSpec.MAX_PROPFIND_XML_BYTES,
        )
        val ok = res.statusCode in 200..299
        return WebDavOperationResult(
            ok = ok,
            statusCode = res.statusCode,
            data = ok,
            errorMessage = if (ok) null else (res.errorMessage ?: "HTTP ${res.statusCode}"),
            sentBytes = res.sentBytes,
            receivedBytes = res.receivedBytes,
            errorCode = if (ok) null else (res.errorCode ?: WebDavSyncSpec.classifyHttpStatusErrorCode(res.statusCode)),
        )
    }

    /** 幂等创建远端无锁目录结构：`<root>/` -> `ops/` -> `ops/<memberId>/` -> `blobs/`。 */
    fun ensureRemoteDirectories(memberId: String): WebDavOperationResult<Boolean> {
        if (!WebDavSyncSpec.isValidMemberId(memberId)) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = "Invalid memberId",
                errorCode = WebDavSyncSpec.ERROR_CODE_INVALID_REQUEST,
            )
        }
        val creds = loadResolvedCredentialsOrNull() ?: return credentialsMissingResult()
        return ensureRemoteDirectoriesWithCredentials(memberId, creds)
    }

    private fun ensureRemoteDirectoriesWithCredentials(
        memberId: String,
        creds: ResolvedCredentials,
    ): WebDavOperationResult<Boolean> {
        if (!WebDavSyncSpec.isValidMemberId(memberId)) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = "Invalid memberId",
                errorCode = WebDavSyncSpec.ERROR_CODE_INVALID_REQUEST,
            )
        }

        var totalSent = 0L
        var totalRecv = 0L

        // 若配置了多级 rootFolder，逐级通过 PROPFIND 验证存在性后再按需 MKCOL
        if (creds.rootFolder.isNotEmpty()) {
            val segments = creds.rootFolder.split('/')
            val acc = StringBuilder()
            for (seg in segments) {
                if (acc.isNotEmpty()) acc.append('/')
                acc.append(seg)
                val url = creds.endpoint.normalizedBaseUrl + acc.toString() + "/"
                val r = ensureCollectionUrl(url, creds)
                totalSent += r.sentBytes
                totalRecv += r.receivedBytes
                if (!r.ok) {
                    return r.copy(sentBytes = totalSent, receivedBytes = totalRecv)
                }
            }
        }

        val dirs = listOf(
            "${WebDavSyncSpec.OPS_DIR}/",
            WebDavSyncSpec.buildMemberOpsDirPath(memberId),
            "${WebDavSyncSpec.BLOBS_DIR}/",
        )
        for (dir in dirs) {
            val targetUrl = try {
                WebDavSyncSpec.resolveRemoteUrl(creds.endpoint, creds.rootFolder, dir)
            } catch (t: Throwable) {
                return WebDavOperationResult(
                    ok = false,
                    statusCode = 0,
                    errorMessage = redactCredentialsError(t, creds),
                    sentBytes = totalSent,
                    receivedBytes = totalRecv,
                    errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
                )
            }
            val r = ensureCollectionUrl(targetUrl, creds)
            totalSent += r.sentBytes
            totalRecv += r.receivedBytes
            if (!r.ok) {
                return r.copy(sentBytes = totalSent, receivedBytes = totalRecv)
            }
        }
        return WebDavOperationResult(
            ok = true,
            statusCode = 201,
            data = true,
            sentBytes = totalSent,
            receivedBytes = totalRecv,
        )
    }

    fun mkcol(relativeDirPath: String): WebDavOperationResult<Boolean> {
        val creds = loadResolvedCredentialsOrNull() ?: return credentialsMissingResult()
        val normalized = if (relativeDirPath.isEmpty() || relativeDirPath.endsWith("/")) {
            relativeDirPath
        } else {
            "$relativeDirPath/"
        }
        if (!WebDavSyncSpec.isSafeRelativeDirPath(normalized)) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = "Blocked unsafe MKCOL directory path",
                errorCode = WebDavSyncSpec.ERROR_CODE_SECURITY_BLOCKED,
            )
        }
        val targetUrl = try {
            WebDavSyncSpec.resolveRemoteUrl(creds.endpoint, creds.rootFolder, normalized)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = redactCredentialsError(t, creds),
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        }
        return ensureCollectionUrl(targetUrl, creds)
    }

    fun propfind(
        relativeDirPath: String,
        depth: Int = 1,
    ): WebDavOperationResult<List<WebDavSyncSpec.WebDavResourceEntry>> {
        val creds = loadResolvedCredentialsOrNull() ?: return credentialsMissingResult()
        val targetUrl = try {
            WebDavSyncSpec.resolveRemoteUrl(creds.endpoint, creds.rootFolder, relativeDirPath)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = redactCredentialsError(t, creds),
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        }
        val safeDepth = if (depth <= 0) "0" else "1"
        val res = executeHttpsRequest(
            method = "PROPFIND",
            targetUrl = targetUrl,
            creds = creds,
            extraHeaders = mapOf(
                "Depth" to safeDepth,
                "Content-Type" to "application/xml; charset=utf-8",
            ),
            requestBody = WebDavSyncSpec.PROPFIND_REQUEST_XML.toByteArray(StandardCharsets.UTF_8),
            maxResponseBytes = WebDavSyncSpec.MAX_PROPFIND_XML_BYTES,
        )
        if (res.statusCode == 404) {
            return WebDavOperationResult(
                ok = true,
                statusCode = 404,
                data = emptyList(),
                sentBytes = res.sentBytes,
                receivedBytes = res.receivedBytes,
            )
        }
        if (res.statusCode !in 200..299 || res.data == null) {
            return WebDavOperationResult(
                ok = false,
                statusCode = res.statusCode,
                errorMessage = res.errorMessage ?: "PROPFIND failed with HTTP ${res.statusCode}",
                sentBytes = res.sentBytes,
                receivedBytes = res.receivedBytes,
                errorCode = res.errorCode ?: WebDavSyncSpec.classifyHttpStatusErrorCode(res.statusCode),
            )
        }
        return try {
            val xml = String(res.data, StandardCharsets.UTF_8)
            val selfPath = runCatching { URI(targetUrl).path }.getOrNull()
            val entries = WebDavSyncSpec.parsePropfindResponse(
                xmlText = xml,
                baseCollectionPath = selfPath,
                expectedHost = creds.endpoint.host,
            )
            WebDavOperationResult(
                ok = true,
                statusCode = res.statusCode,
                data = entries,
                sentBytes = res.sentBytes,
                receivedBytes = res.receivedBytes,
            )
        } catch (t: Throwable) {
            val safeError = redactCredentialsError(t, creds, prefix = "Failed to parse PROPFIND XML")
            Log.w(TAG, "WebDAV PROPFIND XML parse failed for ${WebDavSyncSpec.maskUsernameForLog(creds.username)}: $safeError")
            WebDavOperationResult(
                ok = false,
                statusCode = res.statusCode,
                errorMessage = safeError,
                sentBytes = res.sentBytes,
                receivedBytes = res.receivedBytes,
                errorCode = "propfind_parse_error",
            )
        }
    }

    /** 列举远端 `ops/` 根目录下的全部合法成员子目录名（用于 V11.2 1v1 成员名册审计，防范异常第 3 位成员）。 */
    fun listOpsMemberDirectories(): WebDavOperationResult<List<String>> {
        val res = propfind("${WebDavSyncSpec.OPS_DIR}/", depth = 1)
        if (res.statusCode == 404) {
            return WebDavOperationResult(
                ok = true,
                statusCode = 404,
                data = emptyList(),
                sentBytes = res.sentBytes,
                receivedBytes = res.receivedBytes,
            )
        }
        if (!res.ok || res.data == null) {
            return WebDavOperationResult(
                ok = false,
                statusCode = res.statusCode,
                data = null,
                errorMessage = res.errorMessage,
                sentBytes = res.sentBytes,
                receivedBytes = res.receivedBytes,
                errorCode = res.errorCode ?: WebDavSyncSpec.classifyHttpStatusErrorCode(res.statusCode),
            )
        }
        val members = LinkedHashSet<String>()
        for (entry in res.data) {
            if (!entry.isCollection) continue
            val cleanName = entry.normalizedName.trim().trimEnd('/')
            if (WebDavSyncSpec.isValidMemberId(cleanName)) {
                members.add(cleanName)
            }
        }
        return WebDavOperationResult(
            ok = true,
            statusCode = res.statusCode,
            data = members.toList(),
            sentBytes = res.sentBytes,
            receivedBytes = res.receivedBytes,
        )
    }

    fun listOpLogs(memberId: String): WebDavOperationResult<List<WebDavSyncSpec.WebDavResourceEntry>> {
        val dirPath = try {
            WebDavSyncSpec.buildMemberOpsDirPath(memberId)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = WebDavSyncSpec.redactForLog(t.message.orEmpty()),
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        }
        val res = propfind(dirPath, depth = 1)
        if (!res.ok || res.data == null) return res
        val filtered = res.data.filter { entry ->
            !entry.isCollection &&
                entry.normalizedName.endsWith(WebDavSyncSpec.ENC_EXTENSION) &&
                WebDavSyncSpec.isValidCursor(entry.normalizedName.removeSuffix(WebDavSyncSpec.ENC_EXTENSION))
        }
        return res.copy(data = filtered)
    }

    fun listBlobs(): WebDavOperationResult<List<WebDavSyncSpec.WebDavResourceEntry>> {
        val res = propfind("${WebDavSyncSpec.BLOBS_DIR}/", depth = 1)
        if (!res.ok || res.data == null) return res
        val filtered = res.data.filter { entry ->
            !entry.isCollection &&
                entry.normalizedName.endsWith(WebDavSyncSpec.ENC_EXTENSION) &&
                WebDavSyncSpec.isValidSha256Hex(entry.normalizedName.removeSuffix(WebDavSyncSpec.ENC_EXTENSION))
        }
        return res.copy(data = filtered)
    }

    /** 原子上传加密 OpLog 文件到 `ops/<memberId>/<cursor>.enc`。 */
    fun putOpLog(
        memberId: String,
        cursor: String,
        encryptedBytes: ByteArray,
    ): WebDavOperationResult<Boolean> {
        val relPath = try {
            WebDavSyncSpec.buildOpLogRelativePath(memberId, cursor)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = WebDavSyncSpec.redactForLog(t.message.orEmpty()),
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        }
        return putEncryptedObject(relPath, encryptedBytes)
    }

    /** 拉取加密 OpLog 文件 `ops/<memberId>/<cursor>.enc`。 */
    fun getOpLog(memberId: String, cursor: String): WebDavOperationResult<ByteArray> {
        val relPath = try {
            WebDavSyncSpec.buildOpLogRelativePath(memberId, cursor)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = WebDavSyncSpec.redactForLog(t.message.orEmpty()),
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        }
        return getEncryptedObject(relPath)
    }

    /** 原子上传内容寻址密文块到 `blobs/<sha256>.enc`。 */
    fun putBlob(sha256: String, encryptedBytes: ByteArray): WebDavOperationResult<Boolean> {
        val relPath = try {
            WebDavSyncSpec.buildBlobRelativePath(sha256)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = WebDavSyncSpec.redactForLog(t.message.orEmpty()),
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        }
        return putEncryptedObject(relPath, encryptedBytes)
    }

    /** 拉取内容寻址密文块 `blobs/<sha256>.enc`。 */
    fun getBlob(sha256: String): WebDavOperationResult<ByteArray> {
        val relPath = try {
            WebDavSyncSpec.buildBlobRelativePath(sha256)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = WebDavSyncSpec.redactForLog(t.message.orEmpty()),
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        }
        return getEncryptedObject(relPath)
    }

    /** 删除单个远端 `.enc` 密文对象（严格禁止删除目录 `ops/` / `ops/<member>/` / `blobs/` / `""`）。 */
    fun deleteResource(relativePath: String): WebDavOperationResult<Boolean> {
        val creds = loadResolvedCredentialsOrNull() ?: return credentialsMissingResult()
        if (!WebDavSyncSpec.isSafeRelativeFilePath(relativePath)) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = "Blocked unsafe or directory delete path (only single .enc files allowed)",
                errorCode = WebDavSyncSpec.ERROR_CODE_SECURITY_BLOCKED,
            )
        }
        val targetUrl = try {
            WebDavSyncSpec.resolveRemoteUrl(creds.endpoint, creds.rootFolder, relativePath)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = redactCredentialsError(t, creds),
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        }
        val res = executeHttpsRequest(
            method = "DELETE",
            targetUrl = targetUrl,
            creds = creds,
            extraHeaders = emptyMap(),
            requestBody = null,
            maxResponseBytes = 64 * 1024,
        )
        val ok = res.statusCode in 200..299 || res.statusCode == 404
        return WebDavOperationResult(
            ok = ok,
            statusCode = res.statusCode,
            data = ok,
            errorMessage = if (ok) null else (res.errorMessage ?: "DELETE failed with HTTP ${res.statusCode}"),
            sentBytes = res.sentBytes,
            receivedBytes = res.receivedBytes,
            errorCode = if (ok) null else (res.errorCode ?: WebDavSyncSpec.classifyHttpStatusErrorCode(res.statusCode)),
        )
    }

    // =========================================================================
    // 内部 HTTPS 执行器（标准动词 Pinned HttpsURLConnection + WebDAV 扩展动词纯 TLS HTTP/1.1）
    // =========================================================================

    private fun putEncryptedObject(
        relativePath: String,
        encryptedBytes: ByteArray,
    ): WebDavOperationResult<Boolean> {
        if (encryptedBytes.size > WebDavSyncSpec.MAX_BLOB_TRANSFER_BYTES) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = "Encrypted payload exceeds ${WebDavSyncSpec.MAX_BLOB_TRANSFER_BYTES} bytes limit",
                errorCode = WebDavSyncSpec.ERROR_CODE_INVALID_REQUEST,
            )
        }
        val creds = loadResolvedCredentialsOrNull() ?: return credentialsMissingResult()
        val targetUrl = try {
            WebDavSyncSpec.resolveRemoteUrl(creds.endpoint, creds.rootFolder, relativePath)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = redactCredentialsError(t, creds),
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        }
        val res = executeHttpsRequest(
            method = "PUT",
            targetUrl = targetUrl,
            creds = creds,
            extraHeaders = mapOf("Content-Type" to "application/octet-stream"),
            requestBody = encryptedBytes,
            maxResponseBytes = 64 * 1024,
        )
        val ok = res.statusCode in 200..299
        return WebDavOperationResult(
            ok = ok,
            statusCode = res.statusCode,
            data = ok,
            errorMessage = if (ok) null else (res.errorMessage ?: "PUT failed with HTTP ${res.statusCode}"),
            sentBytes = res.sentBytes,
            receivedBytes = res.receivedBytes,
            errorCode = if (ok) null else (res.errorCode ?: WebDavSyncSpec.classifyHttpStatusErrorCode(res.statusCode)),
        )
    }

    private fun getEncryptedObject(relativePath: String): WebDavOperationResult<ByteArray> {
        val creds = loadResolvedCredentialsOrNull() ?: return credentialsMissingResult()
        val targetUrl = try {
            WebDavSyncSpec.resolveRemoteUrl(creds.endpoint, creds.rootFolder, relativePath)
        } catch (t: Throwable) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = redactCredentialsError(t, creds),
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        }
        val res = executeHttpsRequest(
            method = "GET",
            targetUrl = targetUrl,
            creds = creds,
            extraHeaders = emptyMap(),
            requestBody = null,
            maxResponseBytes = WebDavSyncSpec.MAX_BLOB_TRANSFER_BYTES,
        )
        val ok = res.statusCode in 200..299 && res.data != null
        return WebDavOperationResult(
            ok = ok,
            statusCode = res.statusCode,
            data = if (ok) res.data else null,
            errorMessage = if (ok) null else (res.errorMessage ?: "GET failed with HTTP ${res.statusCode}"),
            sentBytes = res.sentBytes,
            receivedBytes = res.receivedBytes,
            errorCode = if (ok) null else (res.errorCode ?: WebDavSyncSpec.classifyHttpStatusErrorCode(res.statusCode)),
        )
    }

    /** 先用 `PROPFIND Depth: 0` 验证目标集合是否真实存在；仅当返回 404 时才发 `MKCOL`（且仅认 `201 Created`）。 */
    private fun ensureCollectionUrl(
        targetUrl: String,
        creds: ResolvedCredentials,
    ): WebDavOperationResult<Boolean> {
        val probe = executeHttpsRequest(
            method = "PROPFIND",
            targetUrl = targetUrl,
            creds = creds,
            extraHeaders = mapOf(
                "Depth" to "0",
                "Content-Type" to "application/xml; charset=utf-8",
            ),
            requestBody = WebDavSyncSpec.PROPFIND_REQUEST_XML.toByteArray(StandardCharsets.UTF_8),
            maxResponseBytes = WebDavSyncSpec.MAX_PROPFIND_XML_BYTES,
        )
        if (probe.statusCode in 200..299) {
            val isVerifiedCollection = verifyCollectionProbeResponse(probe.data, targetUrl, creds.endpoint.host)
            if (isVerifiedCollection) {
                return WebDavOperationResult(
                    ok = true,
                    statusCode = probe.statusCode,
                    data = true,
                    sentBytes = probe.sentBytes,
                    receivedBytes = probe.receivedBytes,
                )
            }
            return WebDavOperationResult(
                ok = false,
                statusCode = 409,
                data = false,
                errorMessage = "Remote path exists but is not a WebDAV collection",
                sentBytes = probe.sentBytes,
                receivedBytes = probe.receivedBytes,
                errorCode = WebDavSyncSpec.classifyHttpStatusErrorCode(409),
            )
        }
        if (probe.statusCode != 404) {
            return WebDavOperationResult(
                ok = false,
                statusCode = probe.statusCode,
                data = false,
                errorMessage = probe.errorMessage ?: "PROPFIND collection probe failed with HTTP ${probe.statusCode}",
                sentBytes = probe.sentBytes,
                receivedBytes = probe.receivedBytes,
                errorCode = probe.errorCode ?: WebDavSyncSpec.classifyHttpStatusErrorCode(probe.statusCode),
            )
        }

        val mk = executeMkcolUrl(targetUrl, creds)
        return mk.copy(
            sentBytes = probe.sentBytes + mk.sentBytes,
            receivedBytes = probe.receivedBytes + mk.receivedBytes,
        )
    }

    private fun verifyCollectionProbeResponse(
        bodyBytes: ByteArray?,
        targetUrl: String,
        expectedHost: String,
    ): Boolean {
        if (bodyBytes == null || bodyBytes.isEmpty()) return true
        return try {
            val xml = String(bodyBytes, StandardCharsets.UTF_8)
            val entries = WebDavSyncSpec.parsePropfindResponse(
                xmlText = xml,
                baseCollectionPath = null,
                expectedHost = expectedHost,
            )
            if (entries.isEmpty()) return false
            val targetPath = runCatching { URI(targetUrl).path }.getOrNull()?.trim('/')
            val matched = if (targetPath != null) {
                entries.firstOrNull { it.decodedPath.trim('/') == targetPath } ?: entries.first()
            } else {
                entries.first()
            }
            matched.isCollection
        } catch (_: Throwable) {
            false
        }
    }

    /** 严格仅认 RFC 4918 `201 Created` 为 `MKCOL` 成功，杜绝 `301`/`405` 假阳性。 */
    private fun executeMkcolUrl(
        targetUrl: String,
        creds: ResolvedCredentials,
    ): WebDavOperationResult<Boolean> {
        val res = executeHttpsRequest(
            method = "MKCOL",
            targetUrl = targetUrl,
            creds = creds,
            extraHeaders = emptyMap(),
            requestBody = null,
            maxResponseBytes = 64 * 1024,
        )
        val ok = res.statusCode == 201
        return WebDavOperationResult(
            ok = ok,
            statusCode = res.statusCode,
            data = ok,
            errorMessage = if (ok) null else (res.errorMessage ?: "MKCOL failed with HTTP ${res.statusCode}"),
            sentBytes = res.sentBytes,
            receivedBytes = res.receivedBytes,
            errorCode = if (ok) null else (res.errorCode ?: WebDavSyncSpec.classifyHttpStatusErrorCode(res.statusCode)),
        )
    }

    private fun executeHttpsRequest(
        method: String,
        targetUrl: String,
        creds: ResolvedCredentials,
        extraHeaders: Map<String, String>,
        requestBody: ByteArray?,
        maxResponseBytes: Int,
    ): WebDavOperationResult<ByteArray> {
        if (!targetUrl.startsWith("https://")) {
            return WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = "Refused non-HTTPS WebDAV request",
                errorCode = WebDavSyncSpec.ERROR_CODE_INVALID_ENDPOINT,
            )
        }
        val testExecutor = requestExecutorForTest
        if (testExecutor != null) {
            val authHeader = WebDavSyncSpec.buildBasicAuthHeader(creds.username, creds.password)
            val snapshot = RequestExecutionSnapshot(
                method = method,
                targetUrl = targetUrl,
                endpointHost = creds.endpoint.host,
                rootFolder = creds.rootFolder,
                username = creds.username,
                password = creds.password,
                allowPrivateLanHttps = creds.allowPrivateLanHttps,
                extraHeaders = extraHeaders,
                requestBody = requestBody,
                maxResponseBytes = maxResponseBytes,
            )
            val rawResult = try {
                testExecutor(snapshot)
            } catch (t: Throwable) {
                val safeError = WebDavSyncSpec.redactForLog(
                    "${t.javaClass.simpleName}: ${t.message.orEmpty()}",
                    secretPassword = creds.password,
                    authHeader = authHeader,
                )
                WebDavOperationResult(
                    ok = false,
                    statusCode = 0,
                    errorMessage = safeError,
                    errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
                )
            }
            recordTraffic(rawResult.sentBytes, rawResult.receivedBytes)
            val normalizedCode = if (rawResult.ok) {
                null
            } else {
                rawResult.errorCode ?: WebDavSyncSpec.classifyHttpStatusErrorCode(rawResult.statusCode)
            }
            return if (normalizedCode == rawResult.errorCode) {
                rawResult
            } else {
                rawResult.copy(errorCode = normalizedCode)
            }
        }
        // 非标准 WebDAV 动词（PROPFIND / MKCOL）直走纯 TLS SSLSocket HTTP/1.1 通道，
        // 彻底根除 Android 9+ 隐藏 API 反射静默失败并被篡改为 GET/POST 的问题。
        if (method == "PROPFIND" || method == "MKCOL") {
            return executeRawTlsHttp11Request(
                method = method,
                targetUrl = targetUrl,
                creds = creds,
                extraHeaders = extraHeaders,
                requestBody = requestBody,
                maxResponseBytes = maxResponseBytes,
            )
        }

        val authHeader = WebDavSyncSpec.buildBasicAuthHeader(creds.username, creds.password)
        var conn: HttpsURLConnection? = null
        var sentBytes = 0L
        var receivedBytes = 0L
        return try {
            // 建连前先解析 DNS 并全量二次 SSRF 复检，随后通过 PinnedAddressSSLSocketFactory 绑定校验后的 IP 消除 DNS Rebinding TOCTOU
            val safeAddresses = assertDnsResolvedIpsSafe(creds.endpoint.host, creds.allowPrivateLanHttps)
            val pinnedFactory = PinnedAddressSSLSocketFactory(
                expectedHost = creds.endpoint.host,
                pinnedAddress = safeAddresses.first(),
                allowedAddresses = safeAddresses,
                connectTimeoutMs = CONNECT_TIMEOUT_MS,
            )

            val rawConn = URI(targetUrl).toURL().openConnection(Proxy.NO_PROXY)
            if (rawConn !is HttpsURLConnection) {
                (rawConn as? HttpURLConnection)?.disconnect()
                throw SecurityException("Connection is not HttpsURLConnection")
            }
            conn = rawConn
            conn.sslSocketFactory = pinnedFactory
            conn.hostnameVerifier = HttpsURLConnection.getDefaultHostnameVerifier()
            conn.connectTimeout = CONNECT_TIMEOUT_MS
            conn.readTimeout = READ_TIMEOUT_MS
            conn.useCaches = false
            // 严禁自动重定向，防止 HTTPS -> HTTP 降级或 SSRF 跳转
            conn.instanceFollowRedirects = false
            conn.requestMethod = method
            conn.setRequestProperty("Authorization", authHeader)
            conn.setRequestProperty("User-Agent", USER_AGENT)
            conn.setRequestProperty("Accept", "*/*")
            for ((k, v) in extraHeaders) {
                conn.setRequestProperty(k, v)
            }

            if (requestBody != null) {
                conn.doOutput = true
                conn.setFixedLengthStreamingMode(requestBody.size)
                conn.outputStream.use { os ->
                    os.write(requestBody)
                    os.flush()
                }
                sentBytes += requestBody.size.toLong()
            } else {
                // 计入基础请求头估算，确保流量审计非零可见
                sentBytes += MIN_CONTROL_REQUEST_OVERHEAD_BYTES
            }

            val statusCode = conn.responseCode
            // 大块响应下载前预检 Content-Length，超限立即拒绝不读流
            val declaredContentLength = conn.contentLengthLong
            if (declaredContentLength > maxResponseBytes.toLong()) {
                throw IOException(
                    "WebDAV response Content-Length $declaredContentLength exceeds max limit of $maxResponseBytes bytes",
                )
            }
            val stream = if (statusCode in 200..299) {
                runCatching { conn.inputStream }.getOrNull()
            } else {
                runCatching { conn.errorStream }.getOrNull()
            }
            val responseBytes = if (stream != null) {
                stream.use { readBoundedBytes(it, maxResponseBytes) }
            } else {
                ByteArray(0)
            }
            receivedBytes += responseBytes.size.toLong()

            val ok = statusCode in 200..299
            WebDavOperationResult(
                ok = ok,
                statusCode = statusCode,
                data = responseBytes,
                errorMessage = if (ok) null else "HTTP $statusCode",
                sentBytes = sentBytes,
                receivedBytes = receivedBytes,
                errorCode = if (ok) null else WebDavSyncSpec.classifyHttpStatusErrorCode(statusCode),
            )
        } catch (t: Throwable) {
            val safeError = WebDavSyncSpec.redactForLog(
                "${t.javaClass.simpleName}: ${t.message.orEmpty()}",
                secretPassword = creds.password,
                authHeader = authHeader,
            )
            Log.w(TAG, "WebDAV $method failed for ${WebDavSyncSpec.maskUsernameForLog(creds.username)}: $safeError")
            WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = safeError,
                sentBytes = sentBytes,
                receivedBytes = receivedBytes,
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        } finally {
            runCatching { conn?.disconnect() }
            recordTraffic(sentBytes, receivedBytes)
        }
    }

    /**
     * 纯 TLS [SSLSocket] HTTP/1.1 执行通道（专供 `PROPFIND` / `MKCOL` 等 RFC 4918 扩展动词）：
     * - 绑定 `assertDnsResolvedIpsSafe` 已校验 IP + `Proxy.NO_PROXY`；
     * - 严格开启 SNI、HTTPS 端点标识验证与默认 `HostnameVerifier` 证书校验；
     * - 不跟随 3xx 重定向、`Content-Length` 预检、完整支持有界 `Transfer-Encoding: chunked` 流式解码。
     */
    private fun executeRawTlsHttp11Request(
        method: String,
        targetUrl: String,
        creds: ResolvedCredentials,
        extraHeaders: Map<String, String>,
        requestBody: ByteArray?,
        maxResponseBytes: Int,
    ): WebDavOperationResult<ByteArray> {
        val authHeader = WebDavSyncSpec.buildBasicAuthHeader(creds.username, creds.password)
        var rawSocket: Socket? = null
        var sslSocket: SSLSocket? = null
        var sentBytes = 0L
        var receivedBytes = 0L
        return try {
            val uri = URI(targetUrl)
            if (uri.scheme?.lowercase(Locale.ROOT) != "https") {
                throw SecurityException("Refused non-HTTPS WebDAV request")
            }
            val requestPath = uri.rawPath?.takeIf { it.isNotEmpty() } ?: "/"
            require(!containsCrLf(method) && !containsCrLf(requestPath)) { "Unsafe HTTP/1.1 request line" }

            val safeAddresses = assertDnsResolvedIpsSafe(creds.endpoint.host, creds.allowPrivateLanHttps)
            val pinnedAddr = safeAddresses.first()
            val port = creds.endpoint.port
            val host = creds.endpoint.host
            val cleanHost = host.trim().removePrefix("[").removeSuffix("]")
            val hostHeader = when {
                cleanHost.contains(':') && port == 443 -> "[$cleanHost]"
                cleanHost.contains(':') -> "[$cleanHost]:$port"
                port == 443 -> cleanHost
                else -> "$cleanHost:$port"
            }

            rawSocket = Socket(Proxy.NO_PROXY)
            rawSocket.connect(InetSocketAddress(pinnedAddr, port), CONNECT_TIMEOUT_MS)
            rawSocket.soTimeout = READ_TIMEOUT_MS

            val factory = SSLSocketFactory.getDefault() as SSLSocketFactory
            val tls = factory.createSocket(rawSocket, cleanHost, port, true) as SSLSocket
            sslSocket = tls
            tls.soTimeout = READ_TIMEOUT_MS
            configureTlsSocket(tls, cleanHost)
            tls.startHandshake()

            val verifier = HttpsURLConnection.getDefaultHostnameVerifier()
            if (!verifier.verify(cleanHost, tls.session)) {
                throw SSLPeerUnverifiedException("TLS hostname verification failed for WebDAV host")
            }

            val reqSb = StringBuilder(512)
            reqSb.append(method).append(' ').append(requestPath).append(" HTTP/1.1\r\n")
            reqSb.append("Host: ").append(hostHeader).append("\r\n")
            reqSb.append("Authorization: ").append(authHeader).append("\r\n")
            reqSb.append("User-Agent: ").append(USER_AGENT).append("\r\n")
            reqSb.append("Accept: */*\r\n")
            reqSb.append("Accept-Encoding: identity\r\n")
            reqSb.append("Connection: close\r\n")
            for ((k, v) in extraHeaders) {
                require(!containsCrLf(k) && !containsCrLf(v)) { "Unsafe WebDAV request header" }
                reqSb.append(k).append(": ").append(v).append("\r\n")
            }
            val bodyLen = requestBody?.size ?: 0
            reqSb.append("Content-Length: ").append(bodyLen).append("\r\n")
            reqSb.append("\r\n")

            val headerBytes = reqSb.toString().toByteArray(StandardCharsets.US_ASCII)
            val output = tls.outputStream
            output.write(headerBytes)
            if (requestBody != null && requestBody.isNotEmpty()) {
                output.write(requestBody)
            }
            output.flush()
            sentBytes += (headerBytes.size + bodyLen).toLong()

            val input = BufferedInputStream(tls.inputStream, 16 * 1024)
            var parsed = readHttp11ResponseHeaders(input)
            receivedBytes += parsed.rawHeaderByteCount.toLong()
            var interimCount = 0
            while (parsed.statusCode in 100..199 && interimCount < 3) {
                interimCount++
                parsed = readHttp11ResponseHeaders(input)
                receivedBytes += parsed.rawHeaderByteCount.toLong()
            }

            val statusCode = parsed.statusCode
            val contentLengthHeader = parsed.headers["content-length"]
            val declaredContentLength = if (contentLengthHeader != null) {
                val cl = contentLengthHeader.trim().toLongOrNull()
                    ?: throw IOException("Malformed Content-Length header in WebDAV response")
                if (cl < 0L) throw IOException("Negative Content-Length header in WebDAV response")
                if (cl > maxResponseBytes.toLong()) {
                    throw IOException(
                        "WebDAV response Content-Length $cl exceeds max limit of $maxResponseBytes bytes",
                    )
                }
                cl
            } else {
                -1L
            }

            val transferEncoding = parsed.headers["transfer-encoding"]?.lowercase(Locale.ROOT).orEmpty()
            val isChunked = transferEncoding.split(',').any { it.trim() == "chunked" }
            val responseBytes = when {
                statusCode == 204 || statusCode == 304 -> ByteArray(0)
                isChunked -> readChunkedBoundedBytes(input, maxResponseBytes)
                declaredContentLength >= 0L -> readExactBoundedBytes(input, declaredContentLength.toInt())
                else -> readBoundedBytes(input, maxResponseBytes)
            }
            receivedBytes += responseBytes.size.toLong()

            val ok = statusCode in 200..299
            WebDavOperationResult(
                ok = ok,
                statusCode = statusCode,
                data = responseBytes,
                errorMessage = if (ok) null else "HTTP $statusCode",
                sentBytes = sentBytes,
                receivedBytes = receivedBytes,
                errorCode = if (ok) null else WebDavSyncSpec.classifyHttpStatusErrorCode(statusCode),
            )
        } catch (t: Throwable) {
            val safeError = WebDavSyncSpec.redactForLog(
                "${t.javaClass.simpleName}: ${t.message.orEmpty()}",
                secretPassword = creds.password,
                authHeader = authHeader,
            )
            Log.w(TAG, "WebDAV TLS $method failed for ${WebDavSyncSpec.maskUsernameForLog(creds.username)}: $safeError")
            WebDavOperationResult(
                ok = false,
                statusCode = 0,
                errorMessage = safeError,
                sentBytes = sentBytes,
                receivedBytes = receivedBytes,
                errorCode = WebDavSyncSpec.classifyTransportThrowableErrorCode(t),
            )
        } finally {
            runCatching { sslSocket?.close() }
            runCatching { rawSocket?.close() }
            recordTraffic(sentBytes, receivedBytes)
        }
    }

    @Throws(IOException::class)
    private fun readHttp11ResponseHeaders(input: InputStream): ParsedHttpResponseHeaders {
        val headerBuf = ByteArrayOutputStream(512)
        var state = 0
        while (headerBuf.size() < MAX_HTTP_RESPONSE_HEADER_BYTES) {
            val b = input.read()
            if (b < 0) throw EOFException("Unexpected EOF while reading WebDAV HTTP response headers")
            headerBuf.write(b)
            state = when {
                state == 0 && b == '\r'.code -> 1
                state == 1 && b == '\n'.code -> 2
                state == 2 && b == '\r'.code -> 3
                state == 3 && b == '\n'.code -> break
                b == '\r'.code -> 1
                else -> 0
            }
        }
        if (state != 3) {
            throw IOException("WebDAV HTTP response headers exceed $MAX_HTTP_RESPONSE_HEADER_BYTES bytes")
        }
        val rawBytes = headerBuf.toByteArray()
        val headerText = String(rawBytes, StandardCharsets.US_ASCII)
        val lines = headerText.split("\r\n").filter { it.isNotEmpty() }
        if (lines.isEmpty()) throw IOException("Empty WebDAV HTTP response status line")
        val statusParts = lines[0].split(' ')
        if (statusParts.size < 2 || !statusParts[0].startsWith("HTTP/1.")) {
            throw IOException("Malformed WebDAV HTTP response status line")
        }
        val statusCode = statusParts[1].toIntOrNull()
            ?: throw IOException("Non-numeric WebDAV HTTP status code")
        val headers = LinkedHashMap<String, String>()
        for (i in 1 until lines.size) {
            val colon = lines[i].indexOf(':')
            if (colon <= 0) continue
            val name = lines[i].substring(0, colon).trim().lowercase(Locale.ROOT)
            val value = lines[i].substring(colon + 1).trim()
            if (name.isEmpty()) continue
            val existing = headers[name]
            headers[name] = if (existing == null) value else "$existing, $value"
        }
        return ParsedHttpResponseHeaders(
            statusCode = statusCode,
            headers = headers,
            rawHeaderByteCount = rawBytes.size,
        )
    }

    @Throws(IOException::class)
    private fun readCrLfLineAscii(input: InputStream, maxLineBytes: Int = 256): String {
        val out = ByteArrayOutputStream(32)
        var prevCr = false
        while (out.size() < maxLineBytes) {
            val b = input.read()
            if (b < 0) throw EOFException("Unexpected EOF reading chunked line")
            if (prevCr && b == '\n'.code) {
                val raw = out.toByteArray()
                return String(raw, 0, (raw.size - 1).coerceAtLeast(0), StandardCharsets.US_ASCII)
            }
            prevCr = (b == '\r'.code)
            out.write(b)
        }
        throw IOException("Chunked framing line exceeds $maxLineBytes bytes")
    }

    @Throws(IOException::class)
    private fun readChunkedBoundedBytes(input: InputStream, maxBytes: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        var total = 0
        while (true) {
            val sizeLine = readCrLfLineAscii(input)
            val hexPart = sizeLine.substringBefore(';').trim()
            if (hexPart.isEmpty() || hexPart.length > 8) {
                throw IOException("Invalid HTTP chunked size line")
            }
            val chunkSizeLong = hexPart.toLongOrNull(16)
                ?: throw IOException("Malformed HTTP chunked hex size")
            if (chunkSizeLong < 0L || chunkSizeLong > (maxBytes - total).toLong()) {
                throw IOException("WebDAV chunked response exceeds max limit of $maxBytes bytes")
            }
            val chunkSize = chunkSizeLong.toInt()
            if (chunkSize == 0) {
                // 读取并丢弃可选 trailer 头直到空行
                var trailerLines = 0
                while (trailerLines < 64) {
                    val trailer = readCrLfLineAscii(input, maxLineBytes = 1024)
                    if (trailer.isEmpty()) break
                    trailerLines++
                }
                break
            }
            var remaining = chunkSize
            while (remaining > 0) {
                val toRead = minOf(remaining, buf.size)
                val n = input.read(buf, 0, toRead)
                if (n < 0) throw EOFException("Truncated HTTP chunked body")
                out.write(buf, 0, n)
                remaining -= n
                total += n
            }
            val cr = input.read()
            val lf = input.read()
            if (cr != '\r'.code || lf != '\n'.code) {
                throw IOException("Malformed HTTP chunk terminator")
            }
        }
        return out.toByteArray()
    }

    @Throws(IOException::class)
    private fun readExactBoundedBytes(input: InputStream, exactBytes: Int): ByteArray {
        if (exactBytes == 0) return ByteArray(0)
        val out = ByteArray(exactBytes)
        var offset = 0
        while (offset < exactBytes) {
            val n = input.read(out, offset, exactBytes - offset)
            if (n < 0) throw EOFException("Truncated WebDAV response body at $offset/$exactBytes")
            offset += n
        }
        return out
    }

    /**
     * 建连前对目标主机的全部 DNS 解析结果做二次 SSRF 硬拦截，并返回已校验的安全 [InetAddress] 列表供套接字直连绑定。
     */
    private fun assertDnsResolvedIpsSafe(host: String, allowPrivateLanHttps: Boolean): List<InetAddress> {
        val cleanHost = host.trim().removePrefix("[").removeSuffix("]")
        val addresses = InetAddress.getAllByName(cleanHost)
        if (addresses.isEmpty()) {
            throw SecurityException("DNS resolved empty address list for WebDAV host")
        }
        val verified = ArrayList<InetAddress>(addresses.size)
        for (addr in addresses) {
            if (addr.isLoopbackAddress ||
                addr.isAnyLocalAddress ||
                addr.isLinkLocalAddress ||
                addr.isMulticastAddress ||
                !WebDavSyncSpec.isResolvedIpAllowedForWebDav(addr.hostAddress, allowPrivateLanHttps)
            ) {
                throw SecurityException("Blocked DNS-resolved SSRF target IP for WebDAV host")
            }
            verified.add(addr)
        }
        return verified
    }

    @Throws(IOException::class)
    private fun readBoundedBytes(input: InputStream, maxBytes: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        var total = 0
        while (true) {
            val n = input.read(buf)
            if (n < 0) break
            if (n > maxBytes - total) {
                throw IOException("WebDAV response exceeds max limit of $maxBytes bytes")
            }
            total += n
            out.write(buf, 0, n)
        }
        return out.toByteArray()
    }

    private fun redactCredentialsError(
        t: Throwable,
        creds: ResolvedCredentials,
        prefix: String? = null,
    ): String {
        val authHeader = runCatching {
            WebDavSyncSpec.buildBasicAuthHeader(creds.username, creds.password)
        }.getOrNull()
        val raw = if (prefix != null) "$prefix: ${t.message.orEmpty()}" else "${t.javaClass.simpleName}: ${t.message.orEmpty()}"
        return WebDavSyncSpec.redactForLog(
            rawText = raw,
            secretPassword = creds.password,
            authHeader = authHeader,
        )
    }

    private fun recordTraffic(sent: Long, received: Long) {
        val safeSent = sent.coerceAtLeast(0L)
        val safeRecv = received.coerceAtLeast(0L)
        if (safeSent == 0L && safeRecv == 0L) return
        if (safeSent > 0L) totalSentBytes.addAndGet(safeSent)
        if (safeRecv > 0L) totalReceivedBytes.addAndGet(safeRecv)
        runCatching { onTraffic(safeSent, safeRecv) }
    }

    private fun loadResolvedCredentialsOrNull(): ResolvedCredentials? {
        synchronized(credLock) {
            val endpointUrl = prefs.getString(KEY_ENDPOINT_URL, null) ?: return null
            val rootFolder = prefs.getString(KEY_ROOT_FOLDER, "") ?: ""
            val username = prefs.getString(KEY_USERNAME, null) ?: return null
            val allowLan = prefs.getBoolean(KEY_ALLOW_PRIVATE_LAN, false)
            val mode = prefs.getString(KEY_ENC_MODE, null) ?: return null
            val boundBackend = resolveBoundBackendLocked()
            val saltB64 = prefs.getString(KEY_ENC_SALT, "") ?: ""
            val ivB64 = prefs.getString(KEY_ENC_IV, null) ?: return null
            val ctB64 = prefs.getString(KEY_ENC_CIPHERTEXT, null) ?: return null

            val endpoint = try {
                WebDavSyncSpec.validateHttpsEndpoint(endpointUrl, allowLan)
            } catch (_: Throwable) {
                return null
            }
            val cleanRoot = try {
                WebDavSyncSpec.sanitizeRootFolder(rootFolder)
            } catch (_: Throwable) {
                return null
            }
            val password = decryptPasswordSafeLocked(
                EncryptedSecret(
                    backendTag = boundBackend ?: "",
                    mode = mode,
                    saltBase64 = saltB64,
                    ivBase64 = ivB64,
                    ciphertextBase64 = ctB64,
                ),
                boundBackend = boundBackend,
            ) ?: return null
            return ResolvedCredentials(
                endpoint = endpoint,
                rootFolder = cleanRoot,
                username = username,
                password = password,
                allowPrivateLanHttps = allowLan,
            )
        }
    }

    private data class EncryptedSecret(
        val backendTag: String,
        val mode: String,
        val saltBase64: String,
        val ivBase64: String,
        val ciphertextBase64: String,
    )

    private fun resolveBoundBackendLocked(): String? {
        val explicit = prefs.getString(KEY_ENC_BACKEND, null)
        if (explicit == BACKEND_TAG_KEYSTORE || explicit == BACKEND_TAG_FALLBACK) {
            return explicit
        }
        return when (prefs.getString(KEY_ENC_MODE, null)) {
            ENC_MODE_KEYSTORE_GCM -> BACKEND_TAG_KEYSTORE
            ENC_MODE_FALLBACK_PBKDF2_GCM -> BACKEND_TAG_FALLBACK
            else -> null
        }
    }

    private fun isAndroidKeyStoreAvailable(): Boolean = runCatching {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
        ks.load(null)
        true
    }.getOrDefault(false)

    private fun encryptPasswordSafeLocked(password: String): EncryptedSecret {
        val plainBytes = password.toByteArray(StandardCharsets.UTF_8)
        try {
            val boundBackend = resolveBoundBackendLocked()
            val useKeystore = when (boundBackend) {
                BACKEND_TAG_KEYSTORE -> true
                BACKEND_TAG_FALLBACK -> false
                else -> isAndroidKeyStoreAvailable()
            }
            if (useKeystore) {
                // 严禁在 Keystore 瞬态异常时静默切到 Fallback 或覆盖同名 Key
                val key = getOrCreateKeystoreSecretKeyForEncryptLocked()
                val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                cipher.init(Cipher.ENCRYPT_MODE, key)
                val iv = cipher.iv
                val ciphertext = cipher.doFinal(plainBytes)
                return EncryptedSecret(
                    backendTag = BACKEND_TAG_KEYSTORE,
                    mode = ENC_MODE_KEYSTORE_GCM,
                    saltBase64 = "",
                    ivBase64 = WebDavSyncSpec.encodeBase64(iv),
                    ciphertextBase64 = WebDavSyncSpec.encodeBase64(ciphertext),
                )
            }

            // 仅在首次初始化且当前环境不支持 AndroidKeyStore 或已绑定 Fallback 时使用 PBKDF2-GCM
            val salt = ByteArray(16).also { secureRandom.nextBytes(it) }
            val iv = ByteArray(12).also { secureRandom.nextBytes(it) }
            val fallbackKeyBytes = deriveFallbackAesKeyLocked(salt, createSeedIfMissing = true)
                ?: throw IOException("Unable to derive WebDAV fallback credential key")
            try {
                val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                cipher.init(
                    Cipher.ENCRYPT_MODE,
                    SecretKeySpec(fallbackKeyBytes, "AES"),
                    GCMParameterSpec(GCM_TAG_BITS, iv),
                )
                val ciphertext = cipher.doFinal(plainBytes)
                return EncryptedSecret(
                    backendTag = BACKEND_TAG_FALLBACK,
                    mode = ENC_MODE_FALLBACK_PBKDF2_GCM,
                    saltBase64 = WebDavSyncSpec.encodeBase64(salt),
                    ivBase64 = WebDavSyncSpec.encodeBase64(iv),
                    ciphertextBase64 = WebDavSyncSpec.encodeBase64(ciphertext),
                )
            } finally {
                Arrays.fill(fallbackKeyBytes, 0.toByte())
            }
        } finally {
            Arrays.fill(plainBytes, 0.toByte())
        }
    }

    private fun decryptPasswordSafeLocked(
        secret: EncryptedSecret,
        boundBackend: String?,
    ): String? {
        val iv = WebDavSyncSpec.decodeBase64OrNull(secret.ivBase64) ?: return null
        val ct = WebDavSyncSpec.decodeBase64OrNull(secret.ciphertextBase64) ?: return null
        return when (secret.mode) {
            ENC_MODE_KEYSTORE_GCM -> {
                if (boundBackend != null && boundBackend != BACKEND_TAG_KEYSTORE) return null
                runCatching {
                    val key = loadExistingKeystoreSecretKeyOrNullLocked() ?: return null
                    val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                    cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
                    val plain = cipher.doFinal(ct)
                    try {
                        String(plain, StandardCharsets.UTF_8)
                    } finally {
                        Arrays.fill(plain, 0.toByte())
                    }
                }.getOrNull()
            }

            ENC_MODE_FALLBACK_PBKDF2_GCM -> {
                if (boundBackend != null && boundBackend != BACKEND_TAG_FALLBACK) return null
                runCatching {
                    val salt = WebDavSyncSpec.decodeBase64OrNull(secret.saltBase64) ?: return null
                    val fallbackKeyBytes = deriveFallbackAesKeyLocked(salt, createSeedIfMissing = false)
                        ?: return null
                    try {
                        val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                        cipher.init(
                            Cipher.DECRYPT_MODE,
                            SecretKeySpec(fallbackKeyBytes, "AES"),
                            GCMParameterSpec(GCM_TAG_BITS, iv),
                        )
                        val plain = cipher.doFinal(ct)
                        try {
                            String(plain, StandardCharsets.UTF_8)
                        } finally {
                            Arrays.fill(plain, 0.toByte())
                        }
                    } finally {
                        Arrays.fill(fallbackKeyBytes, 0.toByte())
                    }
                }.getOrNull()
            }

            else -> null
        }
    }

    private fun loadExistingKeystoreSecretKeyOrNullLocked(): SecretKey? {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
        ks.load(null)
        if (!ks.containsAlias(KEYSTORE_ALIAS)) return null
        return ks.getKey(KEYSTORE_ALIAS, null) as? SecretKey
    }

    private fun getOrCreateKeystoreSecretKeyForEncryptLocked(): SecretKey {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
        ks.load(null)
        if (ks.containsAlias(KEYSTORE_ALIAS)) {
            return (ks.getKey(KEYSTORE_ALIAS, null) as? SecretKey)
                ?: throw IOException("Existing Keystore alias $KEYSTORE_ALIAS is temporarily unreadable; refusing overwrite")
        }
        val generator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            ANDROID_KEYSTORE_PROVIDER,
        )
        val spec = KeyGenParameterSpec.Builder(
            KEYSTORE_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setKeySize(256)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun deriveFallbackAesKeyLocked(salt: ByteArray, createSeedIfMissing: Boolean): ByteArray? {
        val seed = getFallbackSeedLocked(createIfMissing = createSeedIfMissing) ?: return null
        val seedBase64Chars = WebDavSyncSpec.encodeBase64(seed).toCharArray()
        return try {
            val spec = PBEKeySpec(seedBase64Chars, salt, FALLBACK_PBKDF2_ITERATIONS, 256)
            val factory = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")
            factory.generateSecret(spec).encoded
        } finally {
            Arrays.fill(seed, 0.toByte())
            Arrays.fill(seedBase64Chars, '\u0000')
        }
    }

    private fun getFallbackSeedLocked(createIfMissing: Boolean): ByteArray? {
        val dir = appContext.filesDir
        val seedFile = File(dir, FALLBACK_SEED_FILE_NAME)
        if (seedFile.isFile && seedFile.length() == 32L) {
            val existing = runCatching { seedFile.readBytes() }.getOrNull()
            if (existing != null && existing.size == 32) {
                inMemoryFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                inMemoryFallbackSeed = existing.copyOf()
                return existing
            }
        }
        val cached = inMemoryFallbackSeed
        if (cached != null && cached.size == 32) {
            return cached.copyOf()
        }
        if (!createIfMissing) return null

        val fresh = ByteArray(32).also { secureRandom.nextBytes(it) }
        writeFallbackSeedAtomically(dir, seedFile, fresh)
        inMemoryFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
        inMemoryFallbackSeed = fresh.copyOf()
        return fresh
    }

    private fun writeFallbackSeedAtomically(dir: File, targetFile: File, seedBytes: ByteArray) {
        if (!dir.exists()) dir.mkdirs()
        val tmpFile = File(dir, "$FALLBACK_SEED_FILE_NAME.${seedTmpSeq.incrementAndGet()}.${System.nanoTime()}.tmp")
        var committed = false
        try {
            FileOutputStream(tmpFile).use { fos ->
                fos.write(seedBytes)
                fos.flush()
                runCatching { fos.fd.sync() }
            }
            if (tmpFile.renameTo(targetFile)) {
                committed = true
                return
            }
            val backupFile = File(dir, "$FALLBACK_SEED_FILE_NAME.bak")
            var movedBackup = false
            try {
                if (targetFile.exists()) {
                    if (backupFile.exists()) wipeAndDeleteFileInPlace(backupFile)
                    movedBackup = targetFile.renameTo(backupFile)
                    if (!movedBackup && targetFile.exists()) {
                        wipeAndDeleteFileInPlace(targetFile)
                    }
                }
                if (!tmpFile.renameTo(targetFile)) {
                    throw IOException("Failed to atomically commit fallback seed file")
                }
                committed = true
                if (movedBackup) {
                    wipeAndDeleteFileInPlace(backupFile)
                }
            } catch (t: Throwable) {
                if (movedBackup && !targetFile.exists() && backupFile.exists()) {
                    runCatching { backupFile.renameTo(targetFile) }
                }
                throw t
            }
        } finally {
            if (!committed) {
                wipeAndDeleteFileInPlace(tmpFile)
            }
        }
    }

    private fun wipeAndDeleteFileInPlace(file: File) {
        runCatching {
            if (!file.isFile) return
            val len = file.length().coerceIn(0L, 64L * 1024L).toInt()
            if (len > 0) {
                RandomAccessFile(file, "rw").use { raf ->
                    val randomNoise = ByteArray(len).also { secureRandom.nextBytes(it) }
                    raf.seek(0L)
                    raf.write(randomNoise)
                    runCatching { raf.fd.sync() }
                    Arrays.fill(randomNoise, 0.toByte())
                    raf.seek(0L)
                    raf.write(randomNoise)
                    runCatching { raf.fd.sync() }
                }
            }
            file.delete()
        }
    }

    companion object {
        private const val TAG = "WebDavSyncController"

        private fun containsCrLf(value: String): Boolean {
            for (ch in value) {
                if (ch == '\r' || ch == '\n' || ch == '\u0000') return true
            }
            return false
        }

        private fun isIpLiteralHost(host: String): Boolean {
            val clean = host.trim().removePrefix("[").removeSuffix("]")
            if (clean.contains(':')) return true
            val parts = clean.split('.')
            return parts.size == 4 && parts.all { p -> p.isNotEmpty() && p.all { it in '0'..'9' } }
        }

        private fun configureTlsSocket(sslSocket: SSLSocket, expectedHost: String) {
            val params = sslSocket.sslParameters
            params.endpointIdentificationAlgorithm = "HTTPS"
            if (!isIpLiteralHost(expectedHost) && expectedHost.isNotEmpty()) {
                runCatching {
                    params.serverNames = listOf(SNIHostName(expectedHost))
                }
            }
            sslSocket.sslParameters = params
        }

        /**
         * 递归穿透代理链（外层 `DelegatingHttpsURLConnection` -> 底层 `delegate`），
         * 将链上所有节点的 `method` 字段统一覆写为目标 WebDAV 动词（如 `PROPFIND` / `MKCOL`）；
         * 若检测到存在 `delegate` 节点但无法成功修改最底层 `method` 字段（例如 Android 9+ 隐藏 API 拦截），返回 `false`。
         */
        internal fun applyWebDavMethodReflectively(rootTarget: Any, method: String): Boolean {
            val visited = Collections.newSetFromMap(IdentityHashMap<Any, Boolean>())
            var current: Any? = rootTarget
            var updatedAny = false
            var lastNodeUpdated = false
            var depth = 0
            while (current != null && depth < 8 && visited.add(current)) {
                val updated = forceSetMethodFieldOnObject(current, method)
                if (updated) {
                    updatedAny = true
                }
                lastNodeUpdated = updated
                val delegateLookup = findDelegateFieldResult(current)
                if (delegateLookup.hasDelegateField && !delegateLookup.accessSucceeded) {
                    return false
                }
                current = delegateLookup.delegateValue
                depth++
            }
            return updatedAny && lastNodeUpdated
        }

        private data class DelegateLookupResult(
            val hasDelegateField: Boolean,
            val accessSucceeded: Boolean,
            val delegateValue: Any?,
        )

        private fun forceSetMethodFieldOnObject(target: Any, method: String): Boolean {
            var cls: Class<*>? = target.javaClass
            while (cls != null) {
                try {
                    val field = cls.getDeclaredField("method")
                    field.isAccessible = true
                    field.set(target, method)
                    return true
                } catch (_: NoSuchFieldException) {
                    cls = cls.superclass
                } catch (_: Throwable) {
                    return false
                }
            }
            return false
        }

        private fun findDelegateFieldResult(target: Any): DelegateLookupResult {
            var cls: Class<*>? = target.javaClass
            while (cls != null) {
                try {
                    val field = cls.getDeclaredField("delegate")
                    field.isAccessible = true
                    return DelegateLookupResult(
                        hasDelegateField = true,
                        accessSucceeded = true,
                        delegateValue = field.get(target),
                    )
                } catch (_: NoSuchFieldException) {
                    cls = cls.superclass
                } catch (_: Throwable) {
                    return DelegateLookupResult(
                        hasDelegateField = true,
                        accessSucceeded = false,
                        delegateValue = null,
                    )
                }
            }
            return DelegateLookupResult(
                hasDelegateField = false,
                accessSucceeded = true,
                delegateValue = null,
            )
        }

        private const val PREFS_NAME = "withyou_webdav_secure_prefs"
        private const val ANDROID_KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val KEYSTORE_ALIAS = "withyou_webdav_cred_key_v1"
        private const val AES_GCM_TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_BITS = 128
        private const val FALLBACK_PBKDF2_ITERATIONS = 60_000
        private const val FALLBACK_SEED_FILE_NAME = ".withyou_webdav_seed.bin"

        private const val BACKEND_TAG_KEYSTORE = "ks:"
        private const val BACKEND_TAG_FALLBACK = "fb:"
        private const val ENC_MODE_KEYSTORE_GCM = "keystore_aes_gcm_v1"
        private const val ENC_MODE_FALLBACK_PBKDF2_GCM = "pbkdf2_fallback_v1"

        private const val KEY_PRESET_ID = "preset_id"
        private const val KEY_ENDPOINT_URL = "endpoint_url"
        private const val KEY_ROOT_FOLDER = "root_folder"
        private const val KEY_USERNAME = "username"
        private const val KEY_ALLOW_PRIVATE_LAN = "allow_private_lan_https"
        private const val KEY_ENC_BACKEND = "password_enc_backend"
        private const val KEY_ENC_MODE = "password_enc_mode"
        private const val KEY_ENC_SALT = "password_salt"
        private const val KEY_ENC_IV = "password_iv"
        private const val KEY_ENC_CIPHERTEXT = "password_ct"

        private const val CONNECT_TIMEOUT_MS = 10_000
        private const val READ_TIMEOUT_MS = 20_000
        private const val MAX_HTTP_RESPONSE_HEADER_BYTES = 16 * 1024
        private const val MIN_CONTROL_REQUEST_OVERHEAD_BYTES = 128L
        private const val USER_AGENT = "WithYouSync/11.7"
    }
}
