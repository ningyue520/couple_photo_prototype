package com.withyou.couple_photo_prototype

import android.content.Context
import android.content.SharedPreferences
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.RandomAccessFile
import java.net.URI
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Arrays
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * V11.0 情侣双人共管原生通道纯安全策略与参数校验协作者（零 Android / Flutter 依赖，供 JVM 单测）。
 *
 * 职责边界：
 * - 统一通道名常量与空间 ID 白名单校验；
 * - 对接 [SyncSecurityGuard]，严防暗室（Vault）记录、路径穿越或越界沙盒文件进入关系表、缩略图金字塔或同步传输通道。
 */
object CoupleSyncChannelSpec {
    const val METHOD_CHANNEL = "couple_photo_prototype/couple_sync"
    const val EVENT_CHANNEL = "couple_photo_prototype/couple_sync_events"

    const val THUMB_CACHE_DIR_NAME = "thumb_pyramid_v11"
    const val DEFAULT_DERIVE_INFO = "withyou:v11:space-shared-key"
    const val COUPLE_SPACE_SNAPSHOT_FILE_NAME = "couple_space_state.json"
    const val MAX_COUPLE_SPACE_SNAPSHOT_BYTES = 8 * 1024 * 1024
    const val SYNC_BLOBS_DIR_NAME = "sync_blobs"
    const val MAX_SYNC_BLOB_BYTES = 32 * 1024 * 1024
    const val MAX_SYNC_BLOBS_TOTAL_BYTES = 256L * 1024L * 1024L
    const val MAX_SYNC_THUMB_SOURCE_BYTES = 48L * 1024L * 1024L
    const val MAX_SYNC_THUMB_TOTAL_PIXELS = 100_000_000L
    const val DEFAULT_SYNC_THUMB_MAX_EDGE = 256
    const val DEFAULT_SYNC_THUMB_QUALITY = 78

    val ALLOWED_SYNC_BLOB_TIERS: Set<String> = setOf("thumb", "original", "voice")

    private val SAFE_SPACE_ID_REGEX = Regex("^[A-Za-z0-9._-]{1,64}$")
    private val SAFE_SYNC_BLOB_HASH_REGEX = Regex("^[A-Za-z0-9_-]{8,128}$")
    private val SAFE_VOICE_BLOB_KEY_REGEX =
        Regex("^(voice|vn)_[A-Za-z0-9_-]{2,110}\\.(m4a|aac|mp4|wav|ogg|opus|mp3)$", RegexOption.IGNORE_CASE)
    private val FORBIDDEN_VAULT_FRAGMENTS = listOf(
        "vault_media",
        "vault_state",
        "vault_header",
        "vault_voice_tmp",
        "vault_staging",
        "vault_transfer_journal",
        ".vault_hmac_fallback",
        "private_vault",
        ".wyv",
        ".wyvm",
        "decoy",
        "backup_staging",
        "backup_restore_tmp",
        "backup_rollback_tmp",
        ".restore_rb_tmp",
        "restore_tx",
        "envelope_work",
        "envelope_sessions",
        "shared_envelopes",
        "media_import_tmp",
        "thumb_pyramid_v11",
        ".withyou_space_key_seed.bin",
        ".withyou_tombstone_seed.bin",
        ".withyou_webdav_seed.bin",
        ".withyou_cloud_session_seed.bin",
        "couple_space_state.json",
        "library_state.json",
        "memories_state.json",
        "rituals_state.json",
        "widget_snapshot.json",
        "shared_prefs/",
        "/databases/",
    )

    private val FORBIDDEN_SYNC_RAW_MEDIA_EXTENSIONS = setOf(
        "json", "db", "wal", "shm", "bin", "wyv", "wyvm", "key", "pem", "p12", "jks", "xml", "bak", "tmp",
    )

    private val RELATIONAL_NUMERIC_COLUMNS = setOf(
        "created_at_ms", "updated_at_ms", "taken_at_ms", "recorded_at_ms", "sent_at_ms",
        "unlock_at_ms", "byte_length", "width", "height", "duration_ms", "sort_order",
        "deleted", "local_hidden", "is_favorite", "is_primary", "is_motion", "protocol_version",
        "key_version", "seq", "last_pushed_seq", "synced_mask", "bytes_sent", "bytes_received",
        "focus_x", "focus_y", "x_norm", "y_norm",
    )

    fun isSafeSpaceId(spaceId: String?): Boolean {
        if (spaceId.isNullOrBlank()) return false
        val trimmed = spaceId.trim()
        if (trimmed.contains("..") || trimmed.contains('|')) return false
        val lower = trimmed.lowercase(Locale.US)
        if (lower.contains("vault") || lower.contains("decoy")) return false
        return SAFE_SPACE_ID_REGEX.matches(trimmed)
    }

    /**
     * 规范化云端会话 `baseUrl`：去除首尾空白与尾随斜杠，scheme 与 host 小写化，并移除默认端口（https:443 / http:80），
     * 用于会话存取与匹配比对。
     */
    fun normalizeCloudSessionBaseUrl(rawBaseUrl: String?): String {
        val trimmed = rawBaseUrl?.trim().orEmpty()
        if (trimmed.isEmpty()) return ""
        val parsed = runCatching { URI(trimmed) }.getOrNull()
        val scheme = parsed?.scheme?.lowercase(Locale.US)
        val host = parsed?.host?.lowercase(Locale.US)
        if (!scheme.isNullOrEmpty() && !host.isNullOrEmpty()) {
            val normalizedHost = if (host.contains(':') && !host.startsWith('[')) "[$host]" else host
            val port = parsed.port
            val portPart = when {
                port <= 0 -> ""
                scheme == "https" && port == 443 -> ""
                scheme == "http" && port == 80 -> ""
                else -> ":$port"
            }
            val pathPart = (parsed.rawPath ?: "").trimEnd('/')
            val queryPart = parsed.rawQuery?.takeIf { it.isNotEmpty() }?.let { "?$it" }.orEmpty()
            return "$scheme://$normalizedHost$portPart$pathPart$queryPart"
        }
        val stripped = trimmed.trimEnd('/')
        val schemeIdx = stripped.indexOf("://")
        if (schemeIdx > 0) {
            val rawScheme = stripped.substring(0, schemeIdx).lowercase(Locale.US)
            val rest = stripped.substring(schemeIdx + 3)
            val slashIdx = rest.indexOf('/')
            return if (slashIdx >= 0) {
                val authority = rest.substring(0, slashIdx).lowercase(Locale.US)
                val path = rest.substring(slashIdx).trimEnd('/')
                "$rawScheme://$authority$path"
            } else {
                "$rawScheme://${rest.lowercase(Locale.US)}"
            }
        }
        return stripped
    }

    /** 校验并归一化同步媒体 Blob 层级白名单：双向兼容 Dart `SyncBlobTier`（`thumbnail`/`voice_note`）与原生短名（`thumb`/`voice`）。 */
    fun normalizeSyncBlobTierOrNull(rawTier: String?): String? {
        if (rawTier.isNullOrBlank()) return null
        return when (rawTier.trim().lowercase(Locale.US)) {
            "thumb", "thumbnail", "thumb256", "thumb720" -> "thumb"
            "original" -> "original"
            "voice", "voice_note", "voicenote" -> "voice"
            else -> null
        }
    }

    /**
     * 校验同步媒体 Blob 哈希/语音文件名片段（拒绝路径穿越、隐藏文件前导 `.`、控制字符与暗室关键字，统一小写）：
     * - 标准 64-hex / 字母数字下划线连字符哈希（8..128 字符）直接放行；
     * - P0-08: 放行合法安全的语音留声文件名（如 `voice_<id>.m4a` / `vn_<id>.aac`，严格限定单扩展名白名单
     *   `m4a|aac|mp4|wav|ogg|opus|mp3`，严禁 `..`、斜杠、前导 `.`、多 `.` 与任何 vault/decoy/wyv 关键字）。
     */
    fun sanitizeSyncBlobHashOrNull(rawHash: String?): String? {
        if (rawHash.isNullOrBlank()) return null
        for (ch in rawHash) {
            if (ch.code < 0x20 || ch.code == 0x7F) return null
        }
        val trimmed = rawHash.trim()
        if (trimmed.contains("..") || trimmed.contains('/') || trimmed.contains('\\') || trimmed.startsWith('.')) {
            return null
        }
        val lower = trimmed.lowercase(Locale.US)
        if (lower.contains("vault") || lower.contains("decoy") || lower.contains("wyv")) {
            return null
        }
        if (trimmed.contains('.')) {
            if (trimmed.count { it == '.' } != 1) return null
            if (!SAFE_VOICE_BLOB_KEY_REGEX.matches(trimmed)) return null
            return lower
        }
        if (!SAFE_SYNC_BLOB_HASH_REGEX.matches(trimmed)) return null
        return ThumbPyramidSpec.normalizeSha256OrNull(trimmed) ?: lower
    }

    /**
     * 解析 WebDAV OpLog 拉取的目标成员目录清单（纯函数，支持同账号手机+平板多设备互相同步）：
     * - 当 `includeSelfMember == true`（默认）且 `selfMemberId`/`memberId` 非空且不同于 `partnerMemberId` 时，
     *   同时返回 `partnerMemberId` 与 `selfMemberId`，避免同账号第二台设备漏拉自己发出的 OpLog；
     * - 当 `includeSelfMember == false` 且存在 `partnerMemberId` 时，仅返回 `partnerMemberId`。
     */
    fun resolveWebDavOpListTargetMembers(
        memberId: String?,
        selfMemberId: String?,
        partnerMemberId: String?,
        includeSelfMember: Boolean = true,
    ): List<String> {
        val resolvedPartner = partnerMemberId?.trim()?.takeIf { it.isNotEmpty() }
        val resolvedSelf = selfMemberId?.trim()?.takeIf { it.isNotEmpty() }
            ?: memberId?.trim()?.takeIf { it.isNotEmpty() }
        val targets = linkedSetOf<String>()
        if (resolvedPartner != null) {
            targets.add(resolvedPartner)
        }
        if (resolvedSelf != null && (includeSelfMember || targets.isEmpty())) {
            targets.add(resolvedSelf)
        }
        return targets.toList()
    }

    /** 根据层级、扩展名与文件头魔数推断同步媒体字节的 MIME 类型。 */
    fun inferSyncMediaMimeType(tier: String, fileName: String, headerBytes: ByteArray): String {
        if (tier == "thumb") return "image/webp"
        val lower = fileName.lowercase(Locale.US)
        if (tier == "voice") {
            return when {
                lower.endsWith(".ogg") || lower.endsWith(".opus") -> "audio/ogg"
                lower.endsWith(".wav") -> "audio/wav"
                lower.endsWith(".aac") -> "audio/aac"
                lower.endsWith(".mp3") -> "audio/mpeg"
                else -> "audio/mp4"
            }
        }
        if (headerBytes.size >= 12 &&
            headerBytes[0] == 'R'.code.toByte() &&
            headerBytes[1] == 'I'.code.toByte() &&
            headerBytes[2] == 'F'.code.toByte() &&
            headerBytes[3] == 'F'.code.toByte() &&
            headerBytes[8] == 'W'.code.toByte() &&
            headerBytes[9] == 'E'.code.toByte() &&
            headerBytes[10] == 'B'.code.toByte() &&
            headerBytes[11] == 'P'.code.toByte()
        ) {
            return "image/webp"
        }
        if (headerBytes.size >= 4 &&
            (headerBytes[0].toInt() and 0xFF) == 0x89 &&
            headerBytes[1] == 'P'.code.toByte() &&
            headerBytes[2] == 'N'.code.toByte() &&
            headerBytes[3] == 'G'.code.toByte()
        ) {
            return "image/png"
        }
        if (headerBytes.size >= 2 &&
            (headerBytes[0].toInt() and 0xFF) == 0xFF &&
            (headerBytes[1].toInt() and 0xFF) == 0xD8
        ) {
            return "image/jpeg"
        }
        return when {
            lower.endsWith(".webp") -> "image/webp"
            lower.endsWith(".png") -> "image/png"
            lower.endsWith(".heic") || lower.endsWith(".heif") -> "image/heif"
            lower.endsWith(".gif") -> "image/gif"
            else -> "image/jpeg"
        }
    }

    /**
     * 校验待生成缩略图金字塔的本地媒体源路径是否合法且严格远离暗室（Vault）与路径穿越。
     * 若提供了 `allowedRootDirs`，则强制要求规范化后的文件路径落在允许的应用目录之下。
     */
    fun isSafeLocalMediaPathForThumb(
        rawPath: String?,
        allowedRootCanonicalPaths: List<String> = emptyList(),
    ): Boolean {
        if (rawPath.isNullOrBlank()) return false
        val candidates = listOf(rawPath, SyncSecurityGuard.decodePercentEscapesRepeatedly(rawPath))
        for (candidate in candidates) {
            for (ch in candidate) {
                if (ch.code < 0x20 || ch.code == 0x7F) return false
            }
            val trimmed = candidate.trim()
            if (trimmed.isEmpty() || trimmed.contains("..") || trimmed.contains('\\')) return false
            val lower = trimmed.lowercase(Locale.US)
            if (lower.contains("%2e") || lower.contains("%2f") || lower.contains("%5c") || lower.contains("%00") || lower.contains("%25")) {
                return false
            }
            if (FORBIDDEN_VAULT_FRAGMENTS.any { lower.contains(it) }) return false
            if (lower.contains("/vault/") || lower.endsWith("/vault")) return false
        }

        if (allowedRootCanonicalPaths.isNotEmpty()) {
            val normalizedTarget = normalizeSlashPath(rawPath.trim())
            val insideAllowed = allowedRootCanonicalPaths.any { root ->
                val normalizedRoot = normalizeSlashPath(root).trimEnd('/')
                normalizedRoot.isNotEmpty() &&
                    (normalizedTarget == normalizedRoot || normalizedTarget.startsWith("$normalizedRoot/"))
            }
            if (!insideAllowed) return false
        }
        return true
    }

    /** 校验 `buildSyncMediaBytes` 原始直读（`original`/`voice`）的扩展名不属于敏感配置/库/密文类型。 */
    fun isAllowedRawSyncMediaFileName(fileName: String, tier: String): Boolean {
        val clean = fileName.trim().lowercase(Locale.US)
        if (clean.isEmpty() || clean.startsWith(".")) return false
        val dot = clean.lastIndexOf('.')
        if (dot > 0 && dot < clean.length - 1) {
            val ext = clean.substring(dot + 1)
            // sync_blobs 内缓存文件合法使用 .bin，仅放行已受目录白名单保护的 sync_blobs
            if (ext in FORBIDDEN_SYNC_RAW_MEDIA_EXTENSIONS && ext != "bin") {
                return false
            }
        }
        if (tier == "voice" && (clean.endsWith(".json") || clean.endsWith(".db") || clean.endsWith(".wyv"))) {
            return false
        }
        return true
    }

    /**
     * 校验 `upsertEntityRow` 写入的关系表与列集合，确保绝无暗室作用域、暗室路径、非 String 类型绕过或越界载荷进入同步关系表。
     * 命中任意违规条件立即抛出 [SecurityException]。
     */
    fun assertEntityColumnsSafeForSync(
        table: String,
        columns: Map<String, Any?>,
    ) {
        if (!LibraryRelationalSpec.isAllowedEntityTable(table)) {
            throw SecurityException("Disallowed relational entity table: $table")
        }
        val idColumns = setOf(
            "photo_id", "album_id", "whisper_id", "voice_id", "pin_id", "capsule_id",
            "space_id", "member_id", "device_id", "blob_sha256", "item_id",
            "anniversary_id", "session_id", "peer_key", "checkpoint_id", "meta_key",
        )
        val pathColumns = setOf(
            "local_path", "thumb_path", "voice_path", "bgm_path", "motion_video_path",
        )

        var syncScope: String? = null
        var payloadJson: String? = null

        for ((colName, rawVal) in columns) {
            if (rawVal == null) continue
            if (colName in RELATIONAL_NUMERIC_COLUMNS) {
                if (rawVal !is Number && rawVal !is Boolean) {
                    throw SecurityException("Invalid non-numeric value for column $colName in $table")
                }
                continue
            }
            // 所有非数值列严格拒绝 Map / List / ByteArray 等非 String 类型绕过安全守卫
            if (rawVal !is String) {
                throw SecurityException("Blocked non-String value for text column $colName in $table")
            }
            when {
                colName == "sync_scope" -> syncScope = rawVal
                colName == "payload_json" -> payloadJson = rawVal
                colName in idColumns -> {
                    SyncSecurityGuard.assertSyncPayloadSafe(
                        entityType = table,
                        entityId = rawVal,
                    )
                }
                colName in pathColumns -> {
                    if (rawVal.isNotEmpty() && !isSafeLocalMediaPathForThumb(rawVal)) {
                        throw SecurityException("Unsafe or vault $colName rejected in $table")
                    }
                }
                else -> {
                    // 其他文本列（如 meta_value / title / display_name / last_pulled_cursor）做暗室与路径外泄审计
                    SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = rawVal)
                }
            }
        }

        SyncSecurityGuard.assertSyncPayloadSafe(
            entityType = table,
            syncScope = syncScope,
            payloadJson = payloadJson,
        )
    }

    private fun normalizeSlashPath(path: String): String =
        path.replace('\\', '/').replace(Regex("/+"), "/")

    /**
     * 构造高阶 `SyncEnvelopeV1` 的权威 AEAD 附加认证数据（AAD），强绑定外层元数据，
     * 杜绝攻击者保留原 `aadB64` 仅篡改 `spaceId` / `senderMemberId` / `senderDeviceId` / `keyVersion` / `envelopeId` / `sentAtMs`。
     */
    fun buildEnvelopeAadBytes(
        spaceId: String,
        keyVersion: Int,
        senderMemberId: String,
        senderDeviceId: String,
    ): ByteArray {
        require(keyVersion >= 1) { "Invalid envelope keyVersion: $keyVersion" }
        require(!spaceId.contains('|') && !senderMemberId.contains('|') && !senderDeviceId.contains('|')) {
            "Envelope AAD field must not contain delimiter '|'"
        }
        return "$spaceId|$keyVersion|$senderMemberId|$senderDeviceId".toByteArray(StandardCharsets.UTF_8)
    }

    /** 长度前缀防定界符歧义的扩展信封 AAD（纳入 `envelopeId` 与 `sentAtMs` 防重放篡改）。 */
    fun buildExtendedEnvelopeAadBytes(
        spaceId: String,
        keyVersion: Int,
        senderMemberId: String,
        senderDeviceId: String,
        envelopeId: String,
        sentAtMs: Long,
    ): ByteArray {
        require(keyVersion >= 1) { "Invalid envelope keyVersion: $keyVersion" }
        val fields = listOf(
            "v2",
            spaceId,
            keyVersion.toString(),
            senderMemberId,
            senderDeviceId,
            envelopeId,
            sentAtMs.toString(),
        )
        val out = ByteArrayOutputStream(128)
        for (f in fields) {
            val bytes = f.toByteArray(StandardCharsets.UTF_8)
            out.write((bytes.size ushr 24) and 0xFF)
            out.write((bytes.size ushr 16) and 0xFF)
            out.write((bytes.size ushr 8) and 0xFF)
            out.write(bytes.size and 0xFF)
            out.write(bytes)
        }
        return out.toByteArray()
    }

    /** 兼容标准 Base64 与无填充 Base64URL（`-`/`_`），供 Dart `base64UrlEncode` 互操作。 */
    fun decodeFlexibleBase64OrNull(raw: String): ByteArray? {
        val cleaned = raw.filterNot { it == '\r' || it == '\n' || it == ' ' || it == '\t' }
        if (cleaned.isEmpty()) return ByteArray(0)
        val normalized = cleaned.replace('-', '+').replace('_', '/')
        val pad = (4 - (normalized.length % 4)) % 4
        val padded = if (pad == 0) normalized else normalized + "=".repeat(pad)
        return CoupleCryptoEngine.decodeBase64OrNull(padded)
    }

    /**
     * 校验同步缩略图（`tier == "thumb"`）文件头魔数，放行标准 WebP / JPEG / PNG / GIF / HEIF(AVIF)，
     * 拒绝非图片文本或损坏脏字节，避免拿缩略图哈希去比原图 SHA-256 导致 100% 落盘失败。
     */
    fun isValidThumbnailImageMagic(bytes: ByteArray): Boolean {
        if (bytes.size < 3) return false
        val b0 = bytes[0].toInt() and 0xFF
        val b1 = bytes[1].toInt() and 0xFF
        val b2 = bytes[2].toInt() and 0xFF
        // JPEG: FF D8 FF
        if (b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF) return true
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if (bytes.size >= 8 &&
            b0 == 0x89 && b1 == 0x50 && b2 == 0x4E &&
            (bytes[3].toInt() and 0xFF) == 0x47 &&
            (bytes[4].toInt() and 0xFF) == 0x0D &&
            (bytes[5].toInt() and 0xFF) == 0x0A &&
            (bytes[6].toInt() and 0xFF) == 0x1A &&
            (bytes[7].toInt() and 0xFF) == 0x0A
        ) {
            return true
        }
        // WebP: RIFF....WEBP
        if (bytes.size >= 12 &&
            b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && (bytes[3].toInt() and 0xFF) == 0x46 &&
            (bytes[8].toInt() and 0xFF) == 0x57 &&
            (bytes[9].toInt() and 0xFF) == 0x45 &&
            (bytes[10].toInt() and 0xFF) == 0x42 &&
            (bytes[11].toInt() and 0xFF) == 0x50
        ) {
            return true
        }
        // GIF87a / GIF89a
        if (bytes.size >= 6 &&
            b0 == 0x47 && b1 == 0x49 && b2 == 0x46 &&
            (bytes[3].toInt() and 0xFF) == 0x38 &&
            ((bytes[4].toInt() and 0xFF) == 0x37 || (bytes[4].toInt() and 0xFF) == 0x39) &&
            (bytes[5].toInt() and 0xFF) == 0x61
        ) {
            return true
        }
        // ISO BMFF (HEIF / AVIF): ....ftyp
        if (bytes.size >= 12 &&
            (bytes[4].toInt() and 0xFF) == 0x66 &&
            (bytes[5].toInt() and 0xFF) == 0x74 &&
            (bytes[6].toInt() and 0xFF) == 0x79 &&
            (bytes[7].toInt() and 0xFF) == 0x70
        ) {
            return true
        }
        return false
    }

    /**
     * 解析 WebDAV 密文块相对路径：
     * - 分层路径：`blobs/thumb/<sha>.enc`、`blobs/original/<sha>.enc`、`blobs/voice/<sha>.enc`
     * - 兼容旧路径：`blobs/<sha>.enc`
     */
    fun parseWebDavBlobRelativePath(relPath: String): Pair<String, String?>? {
        val clean = relPath.trim()
        if (clean.isEmpty() || !clean.startsWith("${WebDavSyncSpec.BLOBS_DIR}/")) return null
        if (clean.contains("..") || clean.contains('\\') || WebDavSyncSpec.containsForbiddenVaultKeyword(clean)) {
            throw SecurityException("Blocked unsafe WebDAV blob relativePath")
        }
        val parts = clean.split('/')
        if (parts.size == 2 && parts[0] == WebDavSyncSpec.BLOBS_DIR && parts[1].endsWith(WebDavSyncSpec.ENC_EXTENSION)) {
            val sha = parts[1].removeSuffix(WebDavSyncSpec.ENC_EXTENSION).lowercase(Locale.US)
            if (WebDavSyncSpec.isValidSha256Hex(sha)) return sha to null
        }
        if (parts.size == 3 &&
            parts[0] == WebDavSyncSpec.BLOBS_DIR &&
            parts[1] in setOf("thumb", "original", "voice") &&
            parts[2].endsWith(WebDavSyncSpec.ENC_EXTENSION)
        ) {
            val sha = parts[2].removeSuffix(WebDavSyncSpec.ENC_EXTENSION).lowercase(Locale.US)
            if (WebDavSyncSpec.isValidSha256Hex(sha)) return sha to parts[1]
        }
        return null
    }

    /**
     * 将逻辑 `sha256 + tier` 映射为 WebDAV 远端互不覆盖的 64-hex 槽位键：
     * - `thumb` / `thumbnail` -> `sha256Hex("withyou:v11.5:webdav:thumb:$sha")`
     * - `voice` / `voice_note` -> `sha256Hex("withyou:v11.5:webdav:voice:$sha")`
     * - `original` / 未指定 -> `$sha`
     */
    fun resolveWebDavBlobStorageSlotSha(rawShaOrKey: String, rawTier: String?): String {
        val canonicalSha = CoupleCryptoEngine.deriveLogicalBlobSha256(rawShaOrKey)
        val normalizedTier = rawTier?.trim()?.lowercase(Locale.US).orEmpty()
        return when (normalizedTier) {
            "thumb", "thumbnail" -> CoupleCryptoEngine.sha256Hex(
                "withyou:v11.5:webdav:thumb:$canonicalSha".toByteArray(StandardCharsets.UTF_8),
            )
            "voice", "voice_note" -> CoupleCryptoEngine.sha256Hex(
                "withyou:v11.5:webdav:voice:$canonicalSha".toByteArray(StandardCharsets.UTF_8),
            )
            else -> canonicalSha
        }
    }

    /**
     * 纯逻辑校验并解密高阶 `SyncEnvelopeV1`（供运行时与 JVM 红队单测共享）：
     * 1. 强校验 `envelope["spaceId"] == expectedSpaceId` 与 `keyVersion >= 1`；
     * 2. 根据权威字段重建 `expectedAad`（同时支持新 v2 长度前缀绑定 `envelopeId`/`sentAtMs` 与旧 v1 兼容格式）；
     *    若入站携带 `aadB64`，须与候选权威 `expectedAad` 常时相等；
     * 3. 始终使用权威 `expectedAad` 执行 AES-256-GCM 验签解密，并对解密后的 `opsJson` 过 [SyncSecurityGuard]。
     */
    fun verifyAndDecryptStructuredEnvelope(
        expectedSpaceId: String,
        envelopeMap: Map<*, *>,
        derivedKey32: ByteArray,
    ): String {
        val envSpaceId = envelopeMap["spaceId"]?.toString()?.trim().orEmpty()
        if (envSpaceId != expectedSpaceId) {
            throw SecurityException("Envelope spaceId mismatch")
        }
        val keyVersion = (envelopeMap["keyVersion"] as? Number)?.toInt() ?: 1
        if (keyVersion < 1) {
            throw SecurityException("Invalid envelope keyVersion: $keyVersion")
        }
        val senderMemberId = envelopeMap["senderMemberId"]?.toString()?.trim().orEmpty()
        val senderDeviceId = envelopeMap["senderDeviceId"]?.toString()?.trim().orEmpty()
        val envelopeId = envelopeMap["envelopeId"]?.toString()?.trim().orEmpty()
        val sentAtMs = (envelopeMap["sentAtMs"] as? Number)?.toLong() ?: 0L

        val legacyAad = buildEnvelopeAadBytes(expectedSpaceId, keyVersion, senderMemberId, senderDeviceId)
        val extendedAad = if (envelopeId.isNotEmpty() && sentAtMs > 0L) {
            buildExtendedEnvelopeAadBytes(
                spaceId = expectedSpaceId,
                keyVersion = keyVersion,
                senderMemberId = senderMemberId,
                senderDeviceId = senderDeviceId,
                envelopeId = envelopeId,
                sentAtMs = sentAtMs,
            )
        } else {
            null
        }

        val rawAadB64 = envelopeMap["aadB64"]?.toString()?.trim().orEmpty()
        val effectiveAad: ByteArray = if (rawAadB64.isNotEmpty()) {
            val providedAad = decodeFlexibleBase64OrNull(rawAadB64)
                ?: throw SecurityException("Malformed envelope aadB64")
            when {
                extendedAad != null && CoupleCryptoEngine.constantTimeEquals(providedAad, extendedAad) -> extendedAad
                CoupleCryptoEngine.constantTimeEquals(providedAad, legacyAad) -> legacyAad
                else -> throw SecurityException("Envelope AAD does not match envelope metadata")
            }
        } else {
            extendedAad ?: legacyAad
        }

        val nonceB64 = envelopeMap["nonceB64"]?.toString().orEmpty()
        val ctB64 = envelopeMap["ciphertextB64"]?.toString().orEmpty()
        val tagB64 = envelopeMap["authTagB64"]?.toString().orEmpty()
        val iv = decodeFlexibleBase64OrNull(nonceB64)
            ?: throw IllegalArgumentException("Invalid envelope nonceB64")
        val ctOnly = decodeFlexibleBase64OrNull(ctB64)
            ?: throw IllegalArgumentException("Invalid envelope ciphertextB64")
        val tag = decodeFlexibleBase64OrNull(tagB64)
            ?: throw IllegalArgumentException("Invalid envelope authTagB64")
        if (iv.size != CoupleCryptoEngine.GCM_IV_BYTES || tag.size != CoupleCryptoEngine.GCM_TAG_BYTES) {
            throw IllegalArgumentException("Invalid GCM IV or tag length")
        }
        val blob = ByteArray(1 + iv.size + ctOnly.size + tag.size)
        blob[0] = CoupleCryptoEngine.ENVELOPE_VERSION_1
        System.arraycopy(iv, 0, blob, 1, iv.size)
        System.arraycopy(ctOnly, 0, blob, 1 + iv.size, ctOnly.size)
        System.arraycopy(tag, 0, blob, 1 + iv.size + ctOnly.size, tag.size)

        val plain = try {
            CoupleCryptoEngine.decryptEnvelope(derivedKey32, blob, effectiveAad)
        } catch (firstErr: Throwable) {
            if (rawAadB64.isEmpty() && extendedAad != null && effectiveAad === extendedAad) {
                CoupleCryptoEngine.decryptEnvelope(derivedKey32, blob, legacyAad)
            } else {
                throw firstErr
            }
        }
        val opsJson = try {
            String(plain, StandardCharsets.UTF_8)
        } finally {
            CoupleCryptoEngine.zeroize(plain, blob, iv, tag)
        }
        SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = opsJson)
        return opsJson
    }
}

/**
 * P0-01: EventChannel 异步订阅/取消竞态隔离器（零 Android / Flutter 依赖，供 MainActivity 与 JVM 单测共用）。
 *
 * 为每次 onListen 创建独立 `(token, sink, subscriptionKey)` 闭环：
 * - 带 `subscriptionKey` 的旧订阅迟到触发 `onCancel(args)` 时，只移除该 key 对应的旧句柄，绝不清掉当前新活跃 sink；
 * - 无参 `onListen` 连续覆写旧无参订阅后旧订阅迟到触发 `onCancel(null)` 时，先消耗 `supersededNullCount`，绝不误杀新 sink；
 * - 仅当取消目标与当前活跃句柄的 `token` 和 `sink` 引用严格一致时才释放当前活跃 sink。
 */
class EventChannelSubscriptionGate<S : Any>(
    private val tokenSupplier: () -> Long,
) {
    data class SubscriptionHandle<S : Any>(
        val token: Long,
        val sink: S,
        val subscriptionKey: String?,
    )

    private val lock = Any()
    private var current: SubscriptionHandle<S>? = null
    // P2-NET-01: 限制具名订阅表上限 32，防止异常未触发 onCancel 时无限累积旧 EventSink 引用
    private val byKey = object : LinkedHashMap<String, SubscriptionHandle<S>>(16, 0.75f, false) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, SubscriptionHandle<S>>?): Boolean {
            if (size <= MAX_KEYED_SUBSCRIPTIONS) return false
            val cur = current
            return eldest?.value?.let { cur == null || it.token != cur.token || it.sink !== cur.sink } ?: true
        }
    }
    private var supersededNullCount: Int = 0

    companion object {
        const val MAX_KEYED_SUBSCRIPTIONS = 32
    }

    fun extractSubscriptionKey(arguments: Any?): String? {
        return when (arguments) {
            is String -> arguments.trim().takeIf { it.isNotEmpty() && it.length <= 128 }
            is Map<*, *> -> {
                val raw = arguments["subscriptionId"]
                    ?: arguments["listenerId"]
                    ?: arguments["clientId"]
                    ?: arguments["id"]
                (raw as? String)?.trim()?.takeIf { it.isNotEmpty() && it.length <= 128 }
            }
            else -> null
        }
    }

    fun onListen(arguments: Any?, sink: S?): SubscriptionHandle<S>? = synchronized(lock) {
        if (sink == null) return@synchronized null
        val key = extractSubscriptionKey(arguments)
        val prev = current
        if (prev != null && prev.subscriptionKey == null && key == null && prev.sink !== sink) {
            supersededNullCount++
        }
        val handle = SubscriptionHandle(
            token = tokenSupplier(),
            sink = sink,
            subscriptionKey = key,
        )
        current = handle
        if (key != null) {
            byKey[key] = handle
        }
        handle
    }

    fun onCancel(arguments: Any?): SubscriptionHandle<S>? = synchronized(lock) {
        val key = extractSubscriptionKey(arguments)
        if (key != null) {
            val matched = byKey.remove(key) ?: return@synchronized null
            val cur = current
            if (cur != null && cur.token == matched.token && cur.sink === matched.sink) {
                current = null
                return@synchronized matched
            }
            return@synchronized null
        }
        if (supersededNullCount > 0) {
            supersededNullCount--
            return@synchronized null
        }
        val cur = current ?: return@synchronized null
        if (cur.subscriptionKey != null) {
            return@synchronized null
        }
        current = null
        return@synchronized cur
    }

    fun currentHandle(): SubscriptionHandle<S>? = synchronized(lock) { current }

    fun clearAll() = synchronized(lock) {
        current = null
        byKey.clear()
        supersededNullCount = 0
    }
}

/**
 * 《与你同框》V11.0 情侣双人共管 Android 原生总控通道控制器。
 *
 * 工程红线与隔离设计：
 * - 在 `MainActivity.kt` 中采用 `by lazy` 延迟实例化，且本类内部对数据库、缩略图金字塔、LAN 与 WebDAV
 *   全部实行二次懒加载——单人未配对态 0 网络唤醒、0 `NsdManager` 注册、0 `ServerSocket` 监听；
 * - 所有传入的路径、实体列与同步 OpLog 均强制经 [SyncSecurityGuard] 与 [CoupleSyncChannelSpec] 守卫，
 *   100% 物理拦截暗室（Vault）数据与路径穿越；
 * - 所有空间主密钥通过 Android Keystore (`AES/GCM/NoPadding` 256-bit) 硬件加密包装后存入私有 SharedPreferences，
 *   不支持 Keystore 的极端 ROM 自动降级为应用沙盒随机种子 + PBKDF2-HMAC-SHA256 + AES-256-GCM 密文落盘，绝不崩溃；
 * - 全量耗时操作在后台线程池执行，所有 MethodChannel / EventChannel 回调切回主线程安全派发。
 */
class CoupleSyncChannelController(
    context: Context,
    private val sharedStorageGuard: ((() -> Any?) -> Any?)? = null,
) {
    private val appContext: Context = context.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private val secureRandom = SecureRandom()
    private val disposed = AtomicBoolean(false)

    private val keyStoreLock = Any()
    private val keyPrefs: SharedPreferences by lazy {
        appContext.getSharedPreferences(SPACE_KEY_PREFS_NAME, Context.MODE_PRIVATE)
    }

    // 独立于空间主密钥存储，且使用独立 Keystore Alias 与 Fallback Seed，
    // 确保 clearSpaceMasterKey("*") 销毁主密钥种子时绝不摧毁墓碑内已包装的 unbindKey（P0-NET-01）
    private val tombstoneLock = Any()
    private val tombstoneWrapLock = Any()
    private val tombstonePrefs: SharedPreferences by lazy {
        appContext.getSharedPreferences(UNBOUND_TOMBSTONE_PREFS_NAME, Context.MODE_PRIVATE)
    }

    // V11.8 R2: 物理隔离的独立云端会话安全存储（独立 Prefs / Keystore Alias / Fallback Seed / 锁与后端 Pin）
    private val cloudSessionLock = Any()
    private val cloudSessionPrefs: SharedPreferences by lazy {
        appContext.getSharedPreferences(CLOUD_SESSION_PREFS_NAME, Context.MODE_PRIVATE)
    }

    private val snapshotLock = Any()
    private val syncBlobLocks = ConcurrentHashMap<String, Any>()
    private val syncBlobEvictLock = Any()
    private val tempFileSeq = AtomicLong(0L)

    @Volatile
    private var inMemoryFallbackSeed: ByteArray? = null

    @Volatile
    private var inMemoryTombstoneFallbackSeed: ByteArray? = null

    @Volatile
    private var inMemoryCloudSessionFallbackSeed: ByteArray? = null

    private val eventSinkLock = Any()
    private val internalEventTokenSeq = AtomicLong(1_000_000L)
    @Volatile
    private var eventSink: EventChannel.EventSink? = null
    @Volatile
    private var activeEventToken: Long = 0L
    private val inflightEventBytes = AtomicLong(0L)
    private val droppedBackpressureEvents = AtomicLong(0L)

    @Suppress("UNCHECKED_CAST")
    private fun <T> withGateShared(block: () -> T): T {
        val guard = sharedStorageGuard ?: return block()
        return guard { block() } as T
    }

    private fun lockForSyncBlob(key: String): Any =
        syncBlobLocks.computeIfAbsent(key) { Any() }

    // 二次懒加载：按需创建各子引擎，绝不提前占用数据库/网络资源（使用进程级单例杜绝 Activity 旋转跨实例竞态）
    private val dbInitialized = AtomicBoolean(false)
    private val relationalDb: LibraryRelationalDb by lazy {
        dbInitialized.set(true)
        LibraryRelationalDb.getInstance(appContext)
    }

    private val thumbCache: ThumbPyramidCache by lazy {
        ThumbPyramidCache.getInstance(appContext)
    }

    private val lanInitialized = AtomicBoolean(false)
    private val lanController: LanSyncServerController by lazy {
        lanInitialized.set(true)
        LanSyncServerController(
            context = appContext,
            onTraffic = { sent, recv ->
                handleTransportTraffic("lan", sent, recv)
            },
            onInboundFrame = { peerId, bytes ->
                // 契约 5：仅透传单份 payloadBytes，彻底消除 bytes + payloadBytes + bytesBase64 三倍拷贝 OOM
                emitEvent(
                    mapOf(
                        "type" to "lan_frame",
                        "peerId" to peerId,
                        "payloadBytes" to bytes,
                        "receivedAtMs" to System.currentTimeMillis(),
                    ),
                )
            },
        ).also { controller ->
            val persisted = loadPersistedUnboundSpaceEntries()
            controller.setUnboundSpaceHashes(persisted.keys)
            for ((hash, unbindKey) in persisted) {
                if (unbindKey != null) {
                    controller.registerUnboundSpaceHash(hash, unbindKey)
                }
            }
            controller.setOnSpaceUnboundListener { host, port, spaceIdHash, statusCode ->
                emitEvent(
                    mapOf(
                        "type" to "lan_space_unbound",
                        "spaceUnbound" to true,
                        "verified" to true,
                        "verifiedCryptographically" to true,
                        "unbindProofVerified" to true,
                        "statusCode" to statusCode,
                        "errorCode" to LanSyncProtocolSpec.STATUS_SPACE_UNBOUND,
                        "host" to host,
                        "port" to port,
                        "spaceIdHash" to spaceIdHash,
                        "detectedAtMs" to System.currentTimeMillis(),
                    ),
                )
            }
            controller.setOnPeerConnectedListener { peerId, remoteHost, isInbound ->
                emitEvent(
                    mapOf(
                        "type" to "lan_peer_connected",
                        "peerId" to peerId,
                        "deviceId" to peerId,
                        "host" to remoteHost,
                        "remoteHost" to remoteHost,
                        "inbound" to isInbound,
                        "connectedAtMs" to System.currentTimeMillis(),
                    ),
                )
            }
            controller.setOnPeerDisconnectedListener { peerId ->
                emitEvent(
                    mapOf(
                        "type" to "lan_peer_disconnected",
                        "peerId" to peerId,
                        "deviceId" to peerId,
                        "disconnectedAtMs" to System.currentTimeMillis(),
                    ),
                )
            }
            controller.setOnServerStoppedListener { reason, disconnectedPeers ->
                emitEvent(
                    mapOf(
                        "type" to "lan_server_stopped",
                        "reason" to reason,
                        "disconnectedPeers" to disconnectedPeers,
                        "stoppedAtMs" to System.currentTimeMillis(),
                    ),
                )
            }
            controller.setOnAuthDiagnosticListener { code, host, port, details ->
                // P1-NET-06: 网关直连兜底遇到 CLOCK_SKEW 或未验签 410 时透传 lan_auth_error 诊断事件，绝不静默吞错
                val payload = LinkedHashMap<String, Any?>()
                payload["type"] = "lan_auth_error"
                payload["authError"] = code
                payload["errorCode"] = code
                payload["host"] = host
                payload["port"] = port
                payload["detectedAtMs"] = System.currentTimeMillis()
                for ((k, v) in details) {
                    if (k != "type") payload[k] = v
                }
                emitEvent(payload)
            }
            controller.setOnLocalNetworkChangedListener { diag ->
                emitEvent(
                    mapOf(
                        "type" to "lan_network_changed",
                        "host" to diag.host,
                        "port" to diag.port,
                        "gateway" to diag.gateway,
                        "gatewayIp" to diag.gateway,
                        "allLanIps" to diag.allLanIps,
                        "candidateHosts" to diag.allLanIps,
                        "changedAtMs" to System.currentTimeMillis(),
                    ),
                )
                val allPeers = controller.getStatus().discoveredPeers.map { p ->
                    mapOf(
                        "serviceName" to p.serviceName,
                        "peerId" to p.peerId,
                        "deviceId" to p.peerId,
                        "deviceName" to p.serviceName,
                        "host" to p.host,
                        "port" to p.port,
                        "discoveredAtMs" to p.discoveredAtMs,
                        "isOnline" to true,
                    )
                }
                emitEvent(
                    mapOf(
                        "type" to "lan_peers",
                        "peers" to allPeers,
                        "discoveredPeers" to allPeers,
                    ),
                )
            }
            controller.setOnPeerDiscoveredListener { peer ->
                val allPeers = controller.getStatus().discoveredPeers.map { p ->
                    mapOf(
                        "serviceName" to p.serviceName,
                        "peerId" to p.peerId,
                        "deviceId" to p.peerId,
                        "deviceName" to p.serviceName,
                        "host" to p.host,
                        "port" to p.port,
                        "discoveredAtMs" to p.discoveredAtMs,
                        "isOnline" to true,
                    )
                }
                emitEvent(
                    mapOf(
                        "type" to "lan_peers",
                        "peers" to allPeers,
                        "discoveredPeers" to allPeers,
                    ),
                )
                emitEvent(
                    mapOf(
                        "type" to "lan_peer_discovered",
                        "serviceName" to peer.serviceName,
                        "peerId" to peer.peerId,
                        "deviceId" to peer.peerId,
                        "host" to peer.host,
                        "port" to peer.port,
                        "discoveredAtMs" to peer.discoveredAtMs,
                    ),
                )
            }
        }
    }

    private val webDavInitialized = AtomicBoolean(false)
    private val webDavController: WebDavSyncController by lazy {
        webDavInitialized.set(true)
        WebDavSyncController(
            context = appContext,
            onTraffic = { sent, recv ->
                handleTransportTraffic("webdav", sent, recv)
            },
        )
    }

    private val dbExecutor: ExecutorService = Executors.newSingleThreadExecutor(
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-sync-db").apply { isDaemon = true }
        },
    )

    // 单线程 FIFO 快照与凭据持久化队列，根除多线程并发乱序旧快照覆写新状态
    private val snapshotExecutor: ExecutorService = Executors.newSingleThreadExecutor(
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-sync-snapshot").apply { isDaemon = true }
        },
    )

    private val ioThreadSeq = AtomicInteger(0)
    // 有界 I/O 线程池替代无界 newCachedThreadPool，防止并发大图/同步请求耗尽线程 OOM
    private val ioExecutor: ExecutorService = ThreadPoolExecutor(
        2,
        8,
        30L,
        TimeUnit.SECONDS,
        LinkedBlockingQueue(128),
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-sync-io-${ioThreadSeq.incrementAndGet()}").apply {
                isDaemon = true
            }
        },
    ).apply {
        allowCoreThreadTimeOut(true)
    }

    private val lanControlThreadSeq = AtomicInteger(0)
    // P1-05: 独立快速控制执行器（专供 stopLanService / onHostBackgrounded / getLanStatus / rescan），
    // 与可能阻塞数秒的大图编码、WebDAV 或 TCP 连接 ioExecutor 物理隔离，彻底杜绝停服排队饿死。
    private val lanControlExecutor: ExecutorService = ThreadPoolExecutor(
        1,
        2,
        30L,
        TimeUnit.SECONDS,
        LinkedBlockingQueue(32),
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-sync-ctrl-${lanControlThreadSeq.incrementAndGet()}").apply {
                isDaemon = true
            }
        },
    ).apply {
        allowCoreThreadTimeOut(true)
    }

    fun setEventSink(sink: EventChannel.EventSink?, token: Long = 0L) {
        synchronized(eventSinkLock) {
            eventSink = sink
            activeEventToken = if (sink == null) {
                0L
            } else if (token > 0L) {
                token
            } else {
                internalEventTokenSeq.incrementAndGet()
            }
        }
    }

    fun clearEventSink(sink: EventChannel.EventSink? = null, token: Long = 0L) {
        synchronized(eventSinkLock) {
            val matches = when {
                token > 0L && sink != null -> activeEventToken == token && eventSink === sink
                token > 0L -> activeEventToken == token
                sink != null -> eventSink === sink
                else -> true
            }
            if (matches) {
                eventSink = null
                activeEventToken = 0L
            }
        }
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed.get()) {
            replyError(result, "DISPOSED", "CoupleSyncChannelController has been disposed")
            return
        }
        when (call.method) {
            // =================================================================
            // 0. 能力探测（绝对纯静态返回，单人态 0 网络唤醒）
            // =================================================================
            "getCapabilities" -> mainHandler.post {
                runCatching {
                    result.success(
                        mapOf(
                            "available" to true,
                            "cryptoEngine" to "x25519_hkdf_aes256gcm",
                            "relationalDb" to true,
                            "thumbPyramid" to true,
                            "lanTransport" to true,
                            "lanUnbindTombstone" to true,
                            "webDavTransport" to true,
                            "qrScanner" to true,
                            "coupleSpaceSnapshot" to true,
                            "syncBlobCache" to true,
                            "syncBlobTierCompat" to true,
                            "verifiedLanUnbind" to true,
                            "storageGateGuarded" to (sharedStorageGuard != null),
                            "exclusiveBindingLock" to true,
                            "pairingReceiptMac" to true,
                            "cloudUnbindProof" to true,
                            "lanMutualAuth" to true,
                            "lanAuthenticatedUdpDiscovery" to true,
                            "lanServerStoppedEvent" to true,
                            "lanCandidateHosts" to true,
                            "orphanBindingLockReset" to true,
                            "cloudSessionSecureStorage" to true,
                            "boundSafetyEmblemsV2" to true,
                            "protocolVersion" to CoupleCryptoEngine.PROTOCOL_VERSION,
                        ),
                    )
                }
            }

            // =================================================================
            // 1. E2EE 密码学原语与空间主密钥 Keystore 包装
            // =================================================================
            "generateKeyPair" -> runAsync(ioExecutor, result) { handleGenerateKeyPair() }
            "deriveSharedKey" -> runAsync(ioExecutor, result) { handleDeriveSharedKey(call) }
            "encryptEnvelope" -> runAsync(ioExecutor, result) { handleEncryptEnvelope(call) }
            "decryptEnvelope" -> runAsync(ioExecutor, result) { handleDecryptEnvelope(call) }
            "encryptChunk" -> runAsync(ioExecutor, result) { handleEncryptChunk(call) }
            "decryptChunk" -> runAsync(ioExecutor, result) { handleDecryptChunk(call) }
            "deriveSafetyEmblems" -> runAsync(ioExecutor, result) { handleDeriveSafetyEmblems(call) }
            "computePairingReceiptMac" -> runAsync(snapshotExecutor, result) { handleComputePairingReceiptMac(call) }
            "verifyPairingReceiptMac" -> runAsync(snapshotExecutor, result) { handleVerifyPairingReceiptMac(call) }
            "computeCloudUnbindProof" -> runAsync(snapshotExecutor, result) { handleComputeCloudUnbindProof(call) }
            "verifyCloudUnbindProof" -> runAsync(snapshotExecutor, result) { handleVerifyCloudUnbindProof(call) }
            "sealExclusiveBindingPartner" -> runAsync(snapshotExecutor, result) { handleSealExclusiveBindingPartner(call) }
            "storeSpaceMasterKey" -> runAsync(snapshotExecutor, result) { handleStoreSpaceMasterKey(call) }
            "loadSpaceMasterKey" -> runAsync(snapshotExecutor, result) { handleLoadSpaceMasterKey(call) }
            "exportSpaceMasterKeyForDeviceAuth", "exportSameAccountDeviceAuthBundle" ->
                runAsync(snapshotExecutor, result) { handleExportSpaceMasterKeyForDeviceAuth(call) }
            "getExclusiveBindingLock" -> runAsync(snapshotExecutor, result) { handleGetExclusiveBindingLock() }
            "clearSpaceMasterKey" -> runAsync(snapshotExecutor, result) { handleClearSpaceMasterKey(call) }
            "forceResetOrphanExclusiveBindingLock" ->
                runAsync(snapshotExecutor, result) { handleForceResetOrphanExclusiveBindingLock() }
            "saveCloudSessionTokens" -> runAsync(snapshotExecutor, result) { handleSaveCloudSessionTokens(call) }
            "loadCloudSessionTokens" -> runAsync(snapshotExecutor, result) { handleLoadCloudSessionTokens(call) }
            "clearCloudSessionTokens" -> runAsync(snapshotExecutor, result) { handleClearCloudSessionTokens(call) }

            // =================================================================
            // 2. 真·行级 SQLite WAL 关系型存储与流量审计
            // =================================================================
            "upsertEntityRow" -> runAsync(dbExecutor, result) { handleUpsertEntityRow(call) }
            "deleteEntityRow" -> runAsync(dbExecutor, result) { handleDeleteEntityRow(call) }
            "clearRelationalDb" -> runAsync(dbExecutor, result) { handleClearRelationalDb() }
            "appendSyncOp" -> runAsync(dbExecutor, result) { handleAppendSyncOp(call) }
            "queryOpsAfterSeq" -> runAsync(dbExecutor, result) { handleQueryOpsAfterSeq(call) }
            "upsertPeerCursor" -> runAsync(dbExecutor, result) { handleUpsertPeerCursor(call) }
            "getPeerCursor" -> runAsync(dbExecutor, result) { handleGetPeerCursor(call) }
            "importLegacySnapshot" -> runAsync(dbExecutor, result) { handleImportLegacySnapshot(call) }
            "recordTraffic" -> runAsync(dbExecutor, result) { handleRecordTraffic(call) }
            "readTrafficAuditSummary" -> runAsync(dbExecutor, result) { handleReadTrafficAuditSummary(call) }
            "upsertBlobManifest" -> runAsync(dbExecutor, result) { handleUpsertBlobManifest(call) }
            "queryPendingBlobs" -> runAsync(dbExecutor, result) { handleQueryPendingBlobs(call) }

            // =================================================================
            // 3. 多级磁盘 WebP 缩略图金字塔
            // =================================================================
            "getOrBuildThumb" -> runAsync(ioExecutor, result) { handleGetOrBuildThumb(call) }
            "evictThumbBySha256" -> runAsync(ioExecutor, result) { handleEvictThumbBySha256(call) }
            "clearThumbPyramid" -> runAsync(ioExecutor, result) { handleClearThumbPyramid() }
            "evictThumbBudget" -> runAsync(ioExecutor, result) { withGateShared { thumbCache.evictToBudget().toMap() } }
            "pruneThumbOrphans" -> runAsync(ioExecutor, result) { handlePruneThumbOrphans(call) }
            "thumbStats" -> runAsync(ioExecutor, result) { withGateShared { thumbCache.stats().toMap() } }

            // =================================================================
            // 4. LAN 毫秒级实时直连通道（兼容标准名与 Dart 适配器别名）
            // =================================================================
            "startLanDiscoveryAndServer", "lanStartServer" -> runAsync(ioExecutor, result) { handleStartLan(call) }
            "lanStartDiscovery" -> runAsync(ioExecutor, result) {
                ensureNotDisposed()
                mapOf("ok" to lanController.startDiscovery())
            }
            "stopLanService", "lanStop" -> runAsync(lanControlExecutor, result) { handleStopLan(call) }
            "connectLanPeer", "lanConnectPeer" -> runAsync(ioExecutor, result) { handleConnectLanPeer(call) }
            "sendLanFrame", "lanSendEnvelopes", "lanSendCoViewSignal", "lanSendBlob" ->
                runAsync(ioExecutor, result) { handleSendLanFrame(call) }
            "listDiscoveredPeers", "lanGetStatus", "getLanStatus" ->
                runAsync(lanControlExecutor, result) { handleListDiscoveredPeers() }
            "rescanLanPeers", "lanRescan" -> runAsync(lanControlExecutor, result) { handleRescanLanPeers() }
            "getLocalLanAddress", "lanGetLocalAddress" ->
                runAsync(lanControlExecutor, result) { handleGetLocalLanAddress() }
            "markSpaceUnboundTombstone", "lanMarkSpaceUnboundTombstone" ->
                runAsync(snapshotExecutor, result) { handleMarkSpaceUnboundTombstone(call) }
            "isSpaceUnboundTombstone", "lanIsSpaceUnboundTombstone" ->
                runAsync(snapshotExecutor, result) { handleIsSpaceUnboundTombstone(call) }
            "buildPairingQrPayload" -> runAsync(ioExecutor, result) { handleBuildPairingQrPayload(call) }

            // =================================================================
            // 4.5 CoupleSpaceStore 原子持久化与同步媒体 Blob 本地缓存（零外联）
            // =================================================================
            "saveCoupleSpaceSnapshot" -> runAsync(snapshotExecutor, result) { handleSaveCoupleSpaceSnapshot(call) }
            "loadCoupleSpaceSnapshot" -> runAsync(snapshotExecutor, result) { handleLoadCoupleSpaceSnapshot() }
            "clearCoupleSpaceSnapshot" -> runAsync(snapshotExecutor, result) { handleClearCoupleSpaceSnapshot() }
            "writeSyncBlob" -> runAsync(ioExecutor, result) { handleWriteSyncBlob(call) }
            "readSyncBlob" -> runAsync(ioExecutor, result) { handleReadSyncBlob(call) }
            "resolveSyncBlobPath" -> runAsync(ioExecutor, result) { handleResolveSyncBlobPath(call) }
            "evictSyncBlob" -> runAsync(ioExecutor, result) { handleEvictSyncBlob(call) }
            "clearSyncBlobs" -> runAsync(ioExecutor, result) { handleClearSyncBlobs() }
            "buildSyncMediaBytes" -> runAsync(ioExecutor, result) { handleBuildSyncMediaBytes(call) }
            "clearAllForRestore" -> runAsync(snapshotExecutor, result) {
                val clearCreds = call.argument<Boolean>("clearCredentials") ?: true
                clearAllForRestore(clearCredentials = clearCreds)
                mapOf("ok" to true)
            }

            // =================================================================
            // 5. WebDAV 异地零知识加密同步通道（兼容标准名与 Dart 适配器别名）
            // =================================================================
            "saveWebDavConfig", "webdavSaveConfig" -> runAsync(ioExecutor, result) { handleSaveWebDavConfig(call) }
            "webDavEnsureDirs", "webdavEnsureDirs" -> runAsync(ioExecutor, result) { handleWebDavEnsureDirs(call) }
            "testWebDavConnection", "webdavTestConnection" -> runAsync(ioExecutor, result) { handleTestWebDavConnection(call) }
            "webDavListOps", "webdavListOpLogs" -> runAsync(ioExecutor, result) { handleWebDavListOps(call) }
            "webDavPutEncrypted", "webdavPutOpLog", "webdavPutBlob" ->
                runAsync(ioExecutor, result) { handleWebDavPutEncrypted(call) }
            "webDavGetEncrypted", "webdavGetOpLog", "webdavGetBlob" ->
                runAsync(ioExecutor, result) { handleWebDavGetEncrypted(call) }
            "webDavDelete", "webdavDelete" -> runAsync(ioExecutor, result) { handleWebDavDelete(call) }
            "clearWebDavConfig", "webdavClearConfig" -> runAsync(ioExecutor, result) { handleClearWebDavConfig() }

            else -> mainHandler.post { result.notImplemented() }
        }
    }

    /**
     * 宿主退入后台（`MainActivity.onStop()`）时异步停用 LAN 服务、NSD 广播发现与 `MulticastLock`，
     * 严防切后台后端口监听与组播锁驻留耗电。
     */
    fun onHostBackgrounded() {
        hostBackgrounded.set(true)
        if (disposed.get()) return
        runCatching {
            lanControlExecutor.execute {
                synchronized(lanListenerLifecycleLock) {
                    if (hostBackgrounded.get() && !disposed.get() && lanInitialized.get()) {
                        runCatching { lanController.stop("backgrounded") }
                        lanListenerOwner = null
                    }
                }
            }
        }
    }

    fun onHostForegrounded() {
        hostBackgrounded.set(false)
    }

    /**
     * 整库恢复（排他维护窗口内）及冷启自愈全量清理 V11 同步态、关系库、金字塔缓存、同步 Blob 与凭据，
     * 彻底阻断恢复历史离线备份后三源撕裂与残留配对会话跨空间污染。
     */
    fun clearAllForRestore(clearCredentials: Boolean = true) {
        if (lanInitialized.get()) {
            runCatching { lanController.stop() }
        }
        runCatching {
            if (dbInitialized.get()) {
                relationalDb.clearAll()
            } else {
                deleteRelationalDbFiles()
            }
        }
        runCatching { ThumbPyramidCache.clearAllInDir(appContext.cacheDir) }
        runCatching { clearCoupleSpaceSnapshotFiles() }
        runCatching { clearSyncBlobsDir() }
        if (clearCredentials) {
            synchronized(keyStoreLock) {
                runCatching { keyPrefs.edit().clear().commit() }
                inMemoryFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                inMemoryFallbackSeed = null
                wipeSeedVariants(appContext.filesDir, FALLBACK_SEED_FILE)
                deleteKeystoreAliasSafe()
            }
            synchronized(tombstoneLock) {
                runCatching { tombstonePrefs.edit().clear().commit() }
            }
            synchronized(tombstoneWrapLock) {
                inMemoryTombstoneFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                inMemoryTombstoneFallbackSeed = null
                wipeSeedVariants(appContext.filesDir, TOMBSTONE_FALLBACK_SEED_FILE)
                deleteKeystoreAliasSafe(TOMBSTONE_KEYSTORE_ALIAS)
            }
            runCatching { clearAllCloudSessionTokensInternal() }
            runCatching { handleClearWebDavConfig() }
        }
    }

    /**
     * 释放 LAN 服务与后台线程池（幂等安全，绝不在主线程同步写网或先关库后停池导致 ANR/句柄泄漏）：
     * 1. 先拒收新任务并关闭线程池；
     * 2. P1-NET-07: 在独立守护线程中**优先立即调用 `lanController.close()` 释放 TCP 48720 / UDP 48721 端口**，
     *    杜绝 Activity 重建期因等待 2.2s 线程池排空导致新实例绑定 UDP 48721 碰撞退回随机端口；
     * 3. 随后排空在途存储/控制任务并零化内存种子。
     */
    private fun ensureNotDisposed() {
        if (disposed.get()) {
            throw IllegalStateException("CoupleSyncChannelController has been disposed")
        }
    }

    fun dispose() {
        if (!disposed.compareAndSet(false, true)) return
        clearEventSink()
        runCatching { dbExecutor.shutdown() }
        runCatching { snapshotExecutor.shutdown() }
        runCatching { lanControlExecutor.shutdown() }
        runCatching { ioExecutor.shutdown() }
        val initiallyInitializedLan = lanInitialized.get()
        Thread(
            {
                if (initiallyInitializedLan) {
                    runCatching { lanController.close() }
                }
                runCatching { dbExecutor.awaitTermination(600L, TimeUnit.MILLISECONDS) }
                runCatching { snapshotExecutor.awaitTermination(600L, TimeUnit.MILLISECONDS) }
                runCatching { lanControlExecutor.awaitTermination(400L, TimeUnit.MILLISECONDS) }
                runCatching { ioExecutor.awaitTermination(600L, TimeUnit.MILLISECONDS) }
                runCatching { dbExecutor.shutdownNow() }
                runCatching { snapshotExecutor.shutdownNow() }
                runCatching { lanControlExecutor.shutdownNow() }
                runCatching { ioExecutor.shutdownNow() }
                // P1-R3-02: 排空并中断在途任务后二次幂等复检，兜底关闭在 dispose() 并发窗口内刚完成懒初始化的 LanSyncServerController
                runCatching { lanControlExecutor.awaitTermination(150L, TimeUnit.MILLISECONDS) }
                runCatching { ioExecutor.awaitTermination(150L, TimeUnit.MILLISECONDS) }
                if (lanInitialized.get()) {
                    runCatching { lanController.close() }
                }
                synchronized(keyStoreLock) {
                    inMemoryFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                    inMemoryFallbackSeed = null
                }
                synchronized(tombstoneWrapLock) {
                    inMemoryTombstoneFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                    inMemoryTombstoneFallbackSeed = null
                }
                synchronized(cloudSessionLock) {
                    inMemoryCloudSessionFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                    inMemoryCloudSessionFallbackSeed = null
                }
            },
            "withyou-sync-dispose",
        ).apply {
            isDaemon = true
            start()
        }
    }

    // =========================================================================
    // 1. E2EE 方法实现
    // =========================================================================

    private fun handleGenerateKeyPair(): Map<String, Any> {
        val kp = X25519Pure.generateKeyPair()
        val privB64 = CoupleCryptoEngine.encodeBase64(kp.privateKey)
        val pubB64 = CoupleCryptoEngine.encodeBase64(kp.publicKey)
        return mapOf(
            "privateKey" to kp.privateKey,
            "publicKey" to kp.publicKey,
            "privateKeyBase64" to privB64,
            "publicKeyBase64" to pubB64,
            "privateKeyB64" to privB64,
            "publicKeyB64" to pubB64,
        )
    }

    private fun handleDeriveSharedKey(call: MethodCall): Map<String, Any> {
        val priv = requireBytesArg(call, "privateKey", "privateKeyBase64")
        val peerPub = requireBytesArg(call, "peerPublicKey", "peerPublicKeyBase64")
        val salt = optionalBytesArg(call, "salt", "saltBase64")
        val infoStr = call.argument<String>("info")?.takeIf { it.isNotEmpty() }
            ?: CoupleSyncChannelSpec.DEFAULT_DERIVE_INFO
        val info = optionalBytesArg(call, "infoBytes", "infoBase64")
            ?: infoStr.toByteArray(StandardCharsets.UTF_8)
        val length = (call.argument<Number>("length")?.toInt() ?: CoupleCryptoEngine.KEY_SIZE_BYTES)
            .coerceIn(16, 64)

        val shared = X25519Pure.sharedSecret(priv, peerPub)
        val derived = CoupleCryptoEngine.hkdfDeriveKey(shared, salt, info, length)
        return try {
            mapOf(
                "sharedSecretBase64" to CoupleCryptoEngine.encodeBase64(shared),
                "derivedKey" to derived,
                "derivedKeyBase64" to CoupleCryptoEngine.encodeBase64(derived),
            )
        } finally {
            CoupleCryptoEngine.zeroize(priv, shared)
        }
    }

    private fun handleEncryptEnvelope(call: MethodCall): Map<String, Any?> {
        val opsJson = call.argument<String>("opsJson")
        val spaceId = call.argument<String>("spaceId")?.trim()
        if (opsJson != null && !spaceId.isNullOrEmpty()) {
            if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
                throw SecurityException("Unsafe spaceId in encryptEnvelope")
            }
            SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = opsJson)
            val storedMaster = loadStoredSpaceMasterKeyBytes(spaceId)
                ?: throw IllegalStateException("Space master key not found for $spaceId")
            val keyVersion = call.argument<Number>("keyVersion")?.toInt() ?: 1
            if (keyVersion < 1) {
                CoupleCryptoEngine.zeroize(storedMaster)
                throw IllegalArgumentException("Invalid envelope keyVersion: $keyVersion")
            }
            val envelopeId = call.argument<String>("envelopeId")?.trim().orEmpty()
            val senderMemberId = call.argument<String>("senderMemberId")?.trim().orEmpty()
            val senderDeviceId = call.argument<String>("senderDeviceId")?.trim().orEmpty()
            val sentAtMs = call.argument<Number>("sentAtMs")?.toLong() ?: System.currentTimeMillis()
            val aadBytes = if (envelopeId.isNotEmpty() && sentAtMs > 0L) {
                CoupleSyncChannelSpec.buildExtendedEnvelopeAadBytes(
                    spaceId = spaceId,
                    keyVersion = keyVersion,
                    senderMemberId = senderMemberId,
                    senderDeviceId = senderDeviceId,
                    envelopeId = envelopeId,
                    sentAtMs = sentAtMs,
                )
            } else {
                CoupleSyncChannelSpec.buildEnvelopeAadBytes(
                    spaceId = spaceId,
                    keyVersion = keyVersion,
                    senderMemberId = senderMemberId,
                    senderDeviceId = senderDeviceId,
                )
            }
            val derivedKey = deriveSpaceAesKey32(storedMaster, spaceId, keyVersion)
            val plainBytes = opsJson.toByteArray(StandardCharsets.UTF_8)
            return try {
                val blob = CoupleCryptoEngine.encryptEnvelope(
                    key32 = derivedKey,
                    plaintext = plainBytes,
                    aad = aadBytes,
                )
                val iv = blob.copyOfRange(1, CoupleCryptoEngine.ENVELOPE_HEADER_BYTES)
                val ctAndTag = blob.copyOfRange(CoupleCryptoEngine.ENVELOPE_HEADER_BYTES, blob.size)
                val ctOnly = ctAndTag.copyOfRange(0, ctAndTag.size - CoupleCryptoEngine.GCM_TAG_BYTES)
                val tag = ctAndTag.copyOfRange(ctAndTag.size - CoupleCryptoEngine.GCM_TAG_BYTES, ctAndTag.size)
                // 契约 5：结构化信封不再返回冗余 blob / blobBase64，彻底根治 5.7× 载荷膨胀
                mapOf(
                    "protocolVersion" to CoupleCryptoEngine.PROTOCOL_VERSION,
                    "envelopeId" to envelopeId,
                    "spaceId" to spaceId,
                    "senderMemberId" to senderMemberId,
                    "senderDeviceId" to senderDeviceId,
                    "keyVersion" to keyVersion,
                    "sentAtMs" to sentAtMs,
                    "nonceB64" to CoupleCryptoEngine.encodeBase64(iv),
                    "ciphertextB64" to CoupleCryptoEngine.encodeBase64(ctOnly),
                    "aadB64" to CoupleCryptoEngine.encodeBase64(aadBytes),
                    "authTagB64" to CoupleCryptoEngine.encodeBase64(tag),
                    "contentDigest" to CoupleCryptoEngine.sha256Hex(ctOnly),
                )
            } finally {
                CoupleCryptoEngine.zeroize(storedMaster, derivedKey, plainBytes)
            }
        }

        val key = requireBytesArg(call, "key", "keyBase64")
        val plaintext = requireBytesArg(call, "plaintext", "plaintextBase64")
        val aad = optionalBytesArg(call, "aad", "aadBase64")
            ?: call.argument<String>("aadText")?.toByteArray(StandardCharsets.UTF_8)
        return try {
            val blob = CoupleCryptoEngine.encryptEnvelope(key, plaintext, aad)
            mapOf(
                "blob" to blob,
                "blobBase64" to CoupleCryptoEngine.encodeBase64(blob),
            )
        } finally {
            CoupleCryptoEngine.zeroize(key)
        }
    }

    private fun handleDecryptEnvelope(call: MethodCall): Any {
        val envelopeMap = call.argument<Map<*, *>>("envelope")
        val spaceId = call.argument<String>("spaceId")?.trim()
        if (envelopeMap != null && !spaceId.isNullOrEmpty()) {
            if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
                throw SecurityException("Unsafe spaceId in decryptEnvelope")
            }
            val storedMaster = loadStoredSpaceMasterKeyBytes(spaceId)
                ?: throw IllegalStateException("Space master key not found for $spaceId")
            var derivedKey: ByteArray? = null
            var legacyDerivedKey: ByteArray? = null
            return try {
                val keyVersion = (envelopeMap["keyVersion"] as? Number)?.toInt() ?: 1
                if (keyVersion < 1) {
                    throw SecurityException("Invalid envelope keyVersion: $keyVersion")
                }
                derivedKey = deriveSpaceAesKey32(storedMaster, spaceId, keyVersion)
                try {
                    CoupleSyncChannelSpec.verifyAndDecryptStructuredEnvelope(
                        expectedSpaceId = spaceId,
                        envelopeMap = envelopeMap,
                        derivedKey32 = derivedKey,
                    )
                } catch (firstErr: Throwable) {
                    // 仅向后兼容未绑定 spaceId 的历史 v11.0 密文，仍强制执行完整 AAD 与 GCM 验签
                    val legacyKey = deriveLegacySpaceAesKey32(storedMaster, keyVersion)
                    legacyDerivedKey = legacyKey
                    CoupleSyncChannelSpec.verifyAndDecryptStructuredEnvelope(
                        expectedSpaceId = spaceId,
                        envelopeMap = envelopeMap,
                        derivedKey32 = legacyKey,
                    )
                }
            } finally {
                CoupleCryptoEngine.zeroize(storedMaster, derivedKey, legacyDerivedKey)
            }
        }

        val key = requireBytesArg(call, "key", "keyBase64")
        val blob = requireBytesArg(call, "blob", "blobBase64")
        val aad = optionalBytesArg(call, "aad", "aadBase64")
            ?: call.argument<String>("aadText")?.toByteArray(StandardCharsets.UTF_8)
        return try {
            val plaintext = CoupleCryptoEngine.decryptEnvelope(key, blob, aad)
            mapOf(
                "plaintext" to plaintext,
                "plaintextBase64" to CoupleCryptoEngine.encodeBase64(plaintext),
            )
        } finally {
            CoupleCryptoEngine.zeroize(key)
        }
    }

    private fun resolveChunkAesKey32(call: MethodCall): ByteArray {
        val explicit = optionalBytesArg(call, "key", "keyBase64")
        if (explicit != null) return explicit
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        if (spaceId.isEmpty()) {
            throw IllegalArgumentException("Missing key / keyBase64 or spaceId")
        }
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in chunk crypto")
        }
        val storedMaster = loadStoredSpaceMasterKeyBytes(spaceId)
            ?: throw IllegalStateException("Space master key not found for $spaceId")
        val keyVersion = call.argument<Number>("keyVersion")?.toInt() ?: 1
        if (keyVersion < 1) {
            CoupleCryptoEngine.zeroize(storedMaster)
            throw IllegalArgumentException("Invalid chunk keyVersion: $keyVersion")
        }
        return try {
            deriveSpaceAesKey32(storedMaster, spaceId, keyVersion)
        } finally {
            CoupleCryptoEngine.zeroize(storedMaster)
        }
    }

    /**
     * 契约 2：同时兼容原生标准参数名（`blobSha256`/`plaintext`/`plaintextChunk`）与 Dart 侧别名
     * （`spaceId`/`blobHash`/`plainBytes`），支持在原生 Keystore 直接派生密钥加密，避免明文主密钥出 Keystore。
     */
    private fun handleEncryptChunk(call: MethodCall): Map<String, Any> {
        val key = resolveChunkAesKey32(call)
        val rawBlobKey = (call.argument<String>("blobSha256") ?: call.argument<String>("blobHash"))
            ?.trim()
            ?: run {
                CoupleCryptoEngine.zeroize(key)
                throw IllegalArgumentException("Missing blobSha256 / blobHash")
            }
        val blobSha256 = try {
            CoupleCryptoEngine.deriveLogicalBlobSha256(rawBlobKey)
        } catch (t: Throwable) {
            CoupleCryptoEngine.zeroize(key)
            throw t
        }
        val chunkIndex = call.argument<Number>("chunkIndex")?.toInt() ?: 0
        val isFinal = call.argument<Boolean>("isFinal")
        val totalChunks = call.argument<Number>("totalChunks")?.toInt()
        val plaintext = optionalBytesArg(call, "plaintextChunk", "plaintextChunkBase64")
            ?: optionalBytesArg(call, "plainBytes", "plainBytesBase64")
            ?: requireBytesArg(call, "plaintext", "plaintextBase64")
        val extraAad = optionalBytesArg(call, "extraAad", "extraAadBase64")
            ?: optionalBytesArg(call, "aad", "aadBase64")
        return try {
            val encrypted = CoupleCryptoEngine.encryptChunk(
                key32 = key,
                blobSha256 = blobSha256,
                chunkIndex = chunkIndex,
                plaintextChunk = plaintext,
                extraAad = extraAad,
                isFinal = isFinal,
                totalChunks = totalChunks,
            )
            // 仅返回单份 ByteArray 语义键（Dart 优先读 encryptedBytes，原生旧调用读 chunk）；避免大块重复 Base64 OOM
            val out = LinkedHashMap<String, Any>(3)
            out["ok"] = true
            val preferEncryptedBytesKey = call.argument<Any>("plainBytes") != null || call.argument<String>("blobHash") != null
            if (preferEncryptedBytesKey) {
                out["encryptedBytes"] = encrypted
            } else {
                out["chunk"] = encrypted
                if (encrypted.size <= 1024 * 1024) {
                    out["chunkBase64"] = CoupleCryptoEngine.encodeBase64(encrypted)
                }
            }
            out
        } finally {
            CoupleCryptoEngine.zeroize(key, plaintext)
        }
    }

    /**
     * 契约 2：兼容 `blobSha256`/`blobHash`、`encryptedChunk`/`encryptedBytes`/`chunk` 及 `spaceId` 原生密钥托管解密。
     */
    private fun handleDecryptChunk(call: MethodCall): Map<String, Any> {
        val key = resolveChunkAesKey32(call)
        val rawBlobKey = (call.argument<String>("blobSha256") ?: call.argument<String>("blobHash"))
            ?.trim()
            ?: run {
                CoupleCryptoEngine.zeroize(key)
                throw IllegalArgumentException("Missing blobSha256 / blobHash")
            }
        val blobSha256 = try {
            CoupleCryptoEngine.deriveLogicalBlobSha256(rawBlobKey)
        } catch (t: Throwable) {
            CoupleCryptoEngine.zeroize(key)
            throw t
        }
        val chunkIndex = call.argument<Number>("chunkIndex")?.toInt() ?: 0
        val isFinal = call.argument<Boolean>("isFinal")
        val totalChunks = call.argument<Number>("totalChunks")?.toInt()
        val encrypted = optionalBytesArg(call, "encryptedChunk", "encryptedChunkBase64")
            ?: optionalBytesArg(call, "encryptedBytes", "encryptedBytesBase64")
            ?: requireBytesArg(call, "chunk", "chunkBase64")
        val extraAad = optionalBytesArg(call, "extraAad", "extraAadBase64")
            ?: optionalBytesArg(call, "aad", "aadBase64")
        return try {
            val plaintext = try {
                CoupleCryptoEngine.decryptChunk(
                    key32 = key,
                    blobSha256 = blobSha256,
                    chunkIndex = chunkIndex,
                    encryptedChunk = encrypted,
                    extraAad = extraAad,
                    isFinal = isFinal,
                    totalChunks = totalChunks,
                )
            } catch (firstErr: Throwable) {
                val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
                if (spaceId.isNotEmpty() && optionalBytesArg(call, "key", "keyBase64") == null) {
                    val storedMaster = loadStoredSpaceMasterKeyBytes(spaceId)
                    if (storedMaster != null) {
                        val keyVersion = call.argument<Number>("keyVersion")?.toInt() ?: 1
                        val legacyKey = deriveLegacySpaceAesKey32(storedMaster, keyVersion)
                        try {
                            CoupleCryptoEngine.decryptChunk(
                                key32 = legacyKey,
                                blobSha256 = blobSha256,
                                chunkIndex = chunkIndex,
                                encryptedChunk = encrypted,
                                extraAad = extraAad,
                                isFinal = isFinal,
                                totalChunks = totalChunks,
                            )
                        } finally {
                            CoupleCryptoEngine.zeroize(storedMaster, legacyKey)
                        }
                    } else {
                        throw firstErr
                    }
                } else {
                    throw firstErr
                }
            }
            val out = LinkedHashMap<String, Any>(3)
            out["ok"] = true
            val preferPlainBytesKey = call.argument<Any>("encryptedBytes") != null || call.argument<String>("blobHash") != null
            if (preferPlainBytesKey) {
                out["plainBytes"] = plaintext
            } else {
                out["plaintext"] = plaintext
                if (plaintext.size <= 1024 * 1024) {
                    out["plaintextBase64"] = CoupleCryptoEngine.encodeBase64(plaintext)
                }
            }
            out
        } finally {
            CoupleCryptoEngine.zeroize(key)
        }
    }

    private fun handleDeriveSafetyEmblems(call: MethodCall): Map<String, Any> {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        val publicKeyA = call.argument<String>("publicKeyA")?.trim().orEmpty()
        val publicKeyB = call.argument<String>("publicKeyB")?.trim().orEmpty()
        if (spaceId.isNotEmpty() && publicKeyA.isNotEmpty() && publicKeyB.isNotEmpty()) {
            if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
                throw SecurityException("Unsafe spaceId in deriveSafetyEmblems")
            }
            if (publicKeyA.length > 512 || publicKeyB.length > 512 ||
                publicKeyA.any { it.code < 0x20 || it.code == 0x7F } ||
                publicKeyB.any { it.code < 0x20 || it.code == 0x7F }
            ) {
                throw SecurityException("Unsafe public key in deriveSafetyEmblems")
            }
            val keyVersion = (call.argument<Number>("keyVersion")?.toInt() ?: 1).coerceAtLeast(1)
            val rawKey = optionalBytesArg(call, "spaceMasterKey", "spaceMasterKeyBase64")
                ?: optionalBytesArg(call, "key", "keyBase64")
                ?: (loadStoredSpaceMasterKeyBytes(spaceId)
                    ?: throw IllegalStateException("Space master key not found for $spaceId"))
            var derivedKey32: ByteArray? = null
            return try {
                val effectiveKey32 = if (rawKey.size == CoupleCryptoEngine.KEY_SIZE_BYTES) {
                    rawKey
                } else {
                    MessageDigest.getInstance("SHA-256").digest(rawKey).also { derivedKey32 = it }
                }
                val bound = CoupleCryptoEngine.deriveBoundSafetyEmblemsV2(
                    spaceMasterKey32 = effectiveKey32,
                    spaceId = spaceId,
                    publicKeyA = publicKeyA,
                    publicKeyB = publicKeyB,
                    keyVersion = keyVersion,
                )
                mapOf(
                    "ok" to true,
                    "protocolVersion" to bound.protocolVersion,
                    "scope" to bound.scope,
                    "emblemIds" to bound.emblemIds,
                    "checkCode" to bound.checkCode,
                    "formattedCheckCode" to bound.formattedCheckCode,
                    "commitmentHex" to bound.commitmentHex,
                    "keyVersion" to bound.keyVersion,
                )
            } finally {
                CoupleCryptoEngine.zeroize(rawKey, derivedKey32)
            }
        }

        val key = optionalBytesArg(call, "spaceMasterKey", "spaceMasterKeyBase64")
            ?: optionalBytesArg(call, "key", "keyBase64")
            ?: run {
                if (spaceId.isEmpty()) {
                    throw IllegalArgumentException("Missing spaceMasterKey / key / spaceId")
                }
                if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
                    throw SecurityException("Unsafe spaceId in deriveSafetyEmblems")
                }
                loadStoredSpaceMasterKeyBytes(spaceId)
                    ?: throw IllegalStateException("Space master key not found for $spaceId")
            }
        return try {
            CoupleCryptoEngine.deriveSafetyEmblems(key).toMap()
        } finally {
            CoupleCryptoEngine.zeroize(key)
        }
    }

    private class ExclusiveBindingLockedException(message: String) : RuntimeException(message)

    private data class ExclusiveBindingLockRecord(
        val spaceIdHash: String,
        val partnerMemberIdHash: String,
        val lockedAtMs: Long,
    )

    private fun computeLockHash(raw: String): String =
        CoupleCryptoEngine.sha256Hex(raw.toByteArray(StandardCharsets.UTF_8)).take(32)

    private fun validateExplicitPartnerHashOrThrow(raw: String): String {
        val clean = raw.trim().lowercase(Locale.US)
        if (clean.isEmpty()) return ""
        if (SyncSecurityGuard.isVaultOrUnsafePath(clean) || !HEX_HASH_32_OR_64_REGEX.matches(clean)) {
            throw SecurityException("Unsafe or malformed partnerMemberIdHash rejected")
        }
        return clean
    }

    private fun encodeBase64UrlWithPadding(raw: ByteArray): String =
        CoupleCryptoEngine.encodeBase64(raw).replace('+', '-').replace('/', '_')

    private fun computeSpaceKeyFingerprint(spaceId: String, masterKey: ByteArray): String {
        val material = "fp:${spaceId.trim()}:${encodeBase64UrlWithPadding(masterKey)}"
        return CoupleCryptoEngine.sha256Hex(material.toByteArray(StandardCharsets.UTF_8)).take(16)
    }

    private fun hmacSha256Hex(keyBytes: ByteArray, canonicalMessage: String): String {
        val mac = javax.crypto.Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(keyBytes, "HmacSHA256"))
        val digest = mac.doFinal(canonicalMessage.toByteArray(StandardCharsets.UTF_8))
        val chars = CharArray(digest.size * 2)
        val hex = "0123456789abcdef"
        for (i in digest.indices) {
            val v = digest[i].toInt() and 0xFF
            chars[i * 2] = hex[v ushr 4]
            chars[i * 2 + 1] = hex[v and 0x0F]
        }
        return String(chars)
    }

    private fun handleComputePairingReceiptMac(call: MethodCall): Map<String, Any> = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        val challengeCode = call.argument<String>("challengeCode")?.trim().orEmpty()
        val partnerMemberId = call.argument<String>("partnerMemberId")?.trim().orEmpty()
        val partnerPublicKeyB64 = call.argument<String>("partnerPublicKeyB64")?.trim().orEmpty()
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in computePairingReceiptMac")
        }
        if (challengeCode.isEmpty() || partnerMemberId.isEmpty() || partnerPublicKeyB64.isEmpty()) {
            throw IllegalArgumentException("Missing challengeCode / partnerMemberId / partnerPublicKeyB64")
        }
        val master = loadStoredSpaceMasterKeyBytes(spaceId)
            ?: throw IllegalStateException("Space master key not found for $spaceId")
        try {
            val canonical = "withyou:v11.2:pair_ack|$spaceId|$challengeCode|$partnerMemberId|$partnerPublicKeyB64"
            val macHex = hmacSha256Hex(master, canonical)
            mapOf("ok" to true, "ackMac" to macHex)
        } finally {
            CoupleCryptoEngine.zeroize(master)
        }
    }

    private fun handleVerifyPairingReceiptMac(call: MethodCall): Map<String, Any> = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        val challengeCode = call.argument<String>("challengeCode")?.trim().orEmpty()
        val partnerMemberId = call.argument<String>("partnerMemberId")?.trim().orEmpty()
        val partnerPublicKeyB64 = call.argument<String>("partnerPublicKeyB64")?.trim().orEmpty()
        val actualMac = call.argument<String>("ackMac")?.trim()?.lowercase(Locale.US).orEmpty()
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in verifyPairingReceiptMac")
        }
        if (challengeCode.isEmpty() || partnerMemberId.isEmpty() || partnerPublicKeyB64.isEmpty() || actualMac.length != 64) {
            return@withGateShared mapOf("ok" to true, "verified" to false)
        }
        val master = loadStoredSpaceMasterKeyBytes(spaceId)
            ?: return@withGateShared mapOf("ok" to true, "verified" to false)
        try {
            val canonical = "withyou:v11.2:pair_ack|$spaceId|$challengeCode|$partnerMemberId|$partnerPublicKeyB64"
            val expectedRaw = hmacSha256Hex(master, canonical)
            val matchedRaw = constantTimeEqualsAscii(expectedRaw, actualMac)
            val matched = if (matchedRaw) {
                true
            } else {
                // 兼容历史采用 base64UrlEncode(masterKey) UTF-8 字符串作为 HMAC key 的旧端回执
                val b64UrlBytes = encodeBase64UrlWithPadding(master).toByteArray(StandardCharsets.UTF_8)
                try {
                    val expectedLegacy = hmacSha256Hex(b64UrlBytes, canonical)
                    constantTimeEqualsAscii(expectedLegacy, actualMac)
                } finally {
                    CoupleCryptoEngine.zeroize(b64UrlBytes)
                }
            }
            mapOf("ok" to true, "verified" to matched)
        } finally {
            CoupleCryptoEngine.zeroize(master)
        }
    }

    private fun handleComputeCloudUnbindProof(call: MethodCall): Map<String, Any> = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        val unboundByMemberId = call.argument<String>("unboundByMemberId")?.trim().orEmpty()
        val unboundAtMs = call.argument<Number>("unboundAtMs")?.toLong() ?: 0L
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in computeCloudUnbindProof")
        }
        if (unboundByMemberId.isEmpty() || unboundAtMs <= 0L) {
            throw IllegalArgumentException("Missing unboundByMemberId or invalid unboundAtMs")
        }
        val master = loadStoredSpaceMasterKeyBytes(spaceId)
            ?: throw IllegalStateException("Space master key not found for $spaceId")
        try {
            val canonical = "withyou:v11.2:cloud_unbind|$spaceId|$unboundByMemberId|$unboundAtMs"
            val proofHex = hmacSha256Hex(master, canonical)
            mapOf("ok" to true, "unbindProof" to proofHex)
        } finally {
            CoupleCryptoEngine.zeroize(master)
        }
    }

    private fun handleVerifyCloudUnbindProof(call: MethodCall): Map<String, Any> = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        val unboundByMemberId = call.argument<String>("unboundByMemberId")?.trim().orEmpty()
        val unboundAtMs = call.argument<Number>("unboundAtMs")?.toLong() ?: 0L
        val actualProof = call.argument<String>("unbindProof")?.trim()?.lowercase(Locale.US).orEmpty()
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in verifyCloudUnbindProof")
        }
        if (unboundByMemberId.isEmpty() || unboundAtMs <= 0L || actualProof.length != 64) {
            return@withGateShared mapOf("ok" to true, "verified" to false)
        }
        val master = loadStoredSpaceMasterKeyBytes(spaceId)
            ?: return@withGateShared mapOf("ok" to true, "verified" to false)
        try {
            val canonical = "withyou:v11.2:cloud_unbind|$spaceId|$unboundByMemberId|$unboundAtMs"
            val expectedHex = hmacSha256Hex(master, canonical)
            mapOf("ok" to true, "verified" to constantTimeEqualsAscii(expectedHex, actualProof))
        } finally {
            CoupleCryptoEngine.zeroize(master)
        }
    }

    private fun handleSealExclusiveBindingPartner(call: MethodCall): Map<String, Any> = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId rejected")
        }
        val spaceIdHash = computeLockHash(spaceId)
        if (findPersistedUnboundTombstoneMs(spaceIdHash) != null) {
            throw ExclusiveBindingLockedException("Space $spaceIdHash has been unbound and tombstoned")
        }
        val partnerMemberId = call.argument<String>("partnerMemberId")?.trim().orEmpty()
        val explicitPartnerHash = validateExplicitPartnerHashOrThrow(
            call.argument<String>("partnerMemberIdHash")?.trim().orEmpty(),
        )
        val partnerHash = when {
            explicitPartnerHash.isNotEmpty() -> explicitPartnerHash
            partnerMemberId.isNotEmpty() -> computeLockHash(partnerMemberId)
            else -> ""
        }
        val lockedAtMs = call.argument<Number>("lockedAtMs")?.toLong()?.takeIf { it > 0L }
            ?: System.currentTimeMillis()
        val resultTriple = synchronized(keyStoreLock) {
            val activeLock = readExclusiveBindingLockLocked()
            if (activeLock != null && !constantTimeEqualsAscii(activeLock.spaceIdHash, spaceIdHash)) {
                throw ExclusiveBindingLockedException(
                    "Hardware exclusive binding lock is active for another space; cannot seal partner for $spaceIdHash",
                )
            }
            val master = loadStoredSpaceMasterKeyBytesLocked(spaceId)
                ?: throw IllegalStateException("Space master key not found for $spaceId")
            try {
                val fp = computeSpaceKeyFingerprint(spaceId, master)
                val finalPartnerHash = partnerHash.ifEmpty { activeLock?.partnerMemberIdHash.orEmpty() }
                val finalLockedAtMs = activeLock?.lockedAtMs?.takeIf { it > 0L } ?: lockedAtMs
                val committed = keyPrefs.edit()
                    .putString(LOCK_SPACE_ID_HASH_PREF, spaceIdHash)
                    .putString(LOCK_PARTNER_ID_HASH_PREF, finalPartnerHash)
                    .putString(LOCK_LOCKED_AT_PREF, finalLockedAtMs.toString())
                    .commit()
                if (!committed) {
                    throw IOException("Failed to commit exclusive binding partner seal")
                }
                Triple(finalPartnerHash, finalLockedAtMs, fp)
            } finally {
                CoupleCryptoEngine.zeroize(master)
            }
        }
        mapOf(
            "ok" to true,
            "spaceId" to spaceId,
            "spaceIdHash" to spaceIdHash,
            "partnerMemberIdHash" to resultTriple.first,
            "lockedAtMs" to resultTriple.second,
            "spaceKeyFingerprint" to resultTriple.third,
        )
    }

    private fun constantTimeEqualsAscii(a: String, b: String): Boolean {
        if (a.isEmpty() || b.isEmpty()) return false
        return java.security.MessageDigest.isEqual(
            a.toByteArray(StandardCharsets.US_ASCII),
            b.toByteArray(StandardCharsets.US_ASCII),
        )
    }

    private fun readExclusiveBindingLockLocked(): ExclusiveBindingLockRecord? {
        val spaceHash = keyPrefs.getString(LOCK_SPACE_ID_HASH_PREF, null)?.trim().orEmpty()
        if (spaceHash.isNotEmpty()) {
            val partnerHash = keyPrefs.getString(LOCK_PARTNER_ID_HASH_PREF, null)?.trim().orEmpty()
            val lockedAtMs = keyPrefs.getString(LOCK_LOCKED_AT_PREF, null)?.toLongOrNull() ?: 0L
            return ExclusiveBindingLockRecord(
                spaceIdHash = spaceHash,
                partnerMemberIdHash = partnerHash,
                lockedAtMs = lockedAtMs,
            )
        }
        // 兼容 V11.0/V11.1 老升级设备：若 keyPrefs 已存有某空间主密钥但尚未写显式排他锁键，则自动推导锁定态
        val allKeys = keyPrefs.getAll().keys
        for (prefKey in allKeys) {
            if (prefKey.startsWith("sk_") && prefKey.endsWith("_ct")) {
                val legacySpaceId = prefKey.removePrefix("sk_").removeSuffix("_ct")
                if (legacySpaceId.isNotEmpty() && CoupleSyncChannelSpec.isSafeSpaceId(legacySpaceId)) {
                    val derivedHash = computeLockHash(legacySpaceId)
                    return ExclusiveBindingLockRecord(
                        spaceIdHash = derivedHash,
                        partnerMemberIdHash = "",
                        lockedAtMs = 0L,
                    )
                }
            }
        }
        return null
    }

    private fun extractSpaceIdFromKeyPrefOrNull(prefKey: String): String? {
        if (!prefKey.startsWith("sk_")) return null
        val suffix = when {
            prefKey.endsWith("_mode") -> "_mode"
            prefKey.endsWith("_salt") -> "_salt"
            prefKey.endsWith("_iv") -> "_iv"
            prefKey.endsWith("_ct") -> "_ct"
            else -> return null
        }
        return prefKey.removePrefix("sk_").removeSuffix(suffix).takeIf { it.isNotEmpty() }
    }

    private fun removeMatchingOrAllSpaceKeyEntriesLocked(
        editor: SharedPreferences.Editor,
        targetSpaceIdHash: String?,
        removeAllSpaceKeys: Boolean,
    ): Int {
        var removed = 0
        for (prefKey in keyPrefs.getAll().keys) {
            val candidateSpaceId = extractSpaceIdFromKeyPrefOrNull(prefKey) ?: continue
            val shouldRemove = removeAllSpaceKeys ||
                (targetSpaceIdHash != null &&
                    CoupleSyncChannelSpec.isSafeSpaceId(candidateSpaceId) &&
                    constantTimeEqualsAscii(computeLockHash(candidateSpaceId), targetSpaceIdHash))
            if (shouldRemove) {
                editor.remove(prefKey)
                removed++
            }
        }
        return removed
    }

    private fun clearExclusiveBindingLockIfMatches(spaceIdHash: String?) {
        synchronized(keyStoreLock) {
            val current = readExclusiveBindingLockLocked()
            val matches = current == null ||
                spaceIdHash.isNullOrEmpty() ||
                constantTimeEqualsAscii(current.spaceIdHash, spaceIdHash)
            if (matches) {
                val editor = keyPrefs.edit()
                    .remove(LOCK_SPACE_ID_HASH_PREF)
                    .remove(LOCK_PARTNER_ID_HASH_PREF)
                    .remove(LOCK_LOCKED_AT_PREF)
                // P1-04: 同步清理匹配的 sk_*_ct，彻底杜绝删完显式锁键后被 readExclusiveBindingLockLocked() 的 legacy 推导借尸还魂
                removeMatchingOrAllSpaceKeyEntriesLocked(
                    editor = editor,
                    targetSpaceIdHash = spaceIdHash?.takeIf { it.isNotEmpty() },
                    removeAllSpaceKeys = spaceIdHash.isNullOrEmpty(),
                )
                editor.commit()
            }
        }
    }

    private fun handleForceResetOrphanExclusiveBindingLock(): Map<String, Any> = withGateShared {
        val clearedKeys = synchronized(keyStoreLock) {
            val editor = keyPrefs.edit()
                .remove(LOCK_SPACE_ID_HASH_PREF)
                .remove(LOCK_PARTNER_ID_HASH_PREF)
                .remove(LOCK_LOCKED_AT_PREF)
            val removedSpaceKeyEntries = removeMatchingOrAllSpaceKeyEntriesLocked(
                editor = editor,
                targetSpaceIdHash = null,
                removeAllSpaceKeys = true,
            )
            editor.commit()
            removedSpaceKeyEntries
        }
        mapOf(
            "ok" to true,
            "locked" to false,
            "clearedKeys" to clearedKeys,
        )
    }

    private fun handleGetExclusiveBindingLock(): Map<String, Any?> {
        val lock = synchronized(keyStoreLock) { readExclusiveBindingLockLocked() }
        return if (lock == null) {
            mapOf(
                "locked" to false,
                "spaceIdHash" to "",
                "partnerMemberIdHash" to "",
                "lockedAtMs" to 0L,
            )
        } else {
            mapOf(
                "locked" to true,
                "spaceIdHash" to lock.spaceIdHash,
                "partnerMemberIdHash" to lock.partnerMemberIdHash,
                "lockedAtMs" to lock.lockedAtMs,
            )
        }
    }

    private fun handleStoreSpaceMasterKey(call: MethodCall): Map<String, Any> = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId rejected")
        }
        val explicitKey = optionalBytesArg(call, "masterKey", "masterKeyBase64")
            ?: optionalBytesArg(call, "key", "keyBase64")
            ?: call.argument<String>("spaceKeyB64")?.trim()?.takeIf { it.isNotEmpty() }?.let { token ->
                // 严禁坏 Base64 静默转 UTF-8 乱码存作主密钥
                decodeFlexibleBase64OrNull(token)
                    ?: throw IllegalArgumentException("Malformed base64 for spaceKeyB64")
            }
        // 契约 C：允许仅传 spaceId + partnerMemberId（不传明文主密钥）对已存在主密钥原地补锁并回传指纹
        if (explicitKey == null) {
            val hasPartnerArg = !call.argument<String>("partnerMemberId").isNullOrBlank() ||
                !call.argument<String>("partnerMemberIdHash").isNullOrBlank()
            if (hasPartnerArg) {
                return@withGateShared handleSealExclusiveBindingPartner(call)
            }
            throw IllegalArgumentException("Missing masterKey / spaceKeyB64")
        }
        val masterKey = explicitKey
        if (masterKey.size !in 16..128) {
            CoupleCryptoEngine.zeroize(masterKey)
            throw IllegalArgumentException("Space master key material length out of range: ${masterKey.size}")
        }
        val spaceIdHash = computeLockHash(spaceId)
        val partnerMemberId = call.argument<String>("partnerMemberId")?.trim().orEmpty()
        val explicitPartnerHash = validateExplicitPartnerHashOrThrow(
            call.argument<String>("partnerMemberIdHash")?.trim().orEmpty(),
        )
        val partnerHash = when {
            explicitPartnerHash.isNotEmpty() -> explicitPartnerHash
            partnerMemberId.isNotEmpty() -> computeLockHash(partnerMemberId)
            else -> ""
        }
        val lockedAtMs = call.argument<Number>("lockedAtMs")?.toLong()?.takeIf { it > 0L }
            ?: System.currentTimeMillis()
        try {
            if (findPersistedUnboundTombstoneMs(spaceIdHash) != null) {
                throw ExclusiveBindingLockedException("Space $spaceIdHash has been unbound and tombstoned")
            }
            val fingerprint = computeSpaceKeyFingerprint(spaceId, masterKey)
            val storageMode = synchronized(keyStoreLock) {
                val activeLock = readExclusiveBindingLockLocked()
                if (activeLock != null && !constantTimeEqualsAscii(activeLock.spaceIdHash, spaceIdHash)) {
                    throw ExclusiveBindingLockedException(
                        "Hardware exclusive binding lock is active for another space; explicit unbind/clear is required before storing a new space master key",
                    )
                }
                val wrapped = wrapSecretBytesLocked(masterKey)
                val finalPartnerHash = partnerHash.ifEmpty { activeLock?.partnerMemberIdHash.orEmpty() }
                val finalLockedAtMs = activeLock?.lockedAtMs?.takeIf { it > 0L } ?: lockedAtMs
                val committed = keyPrefs.edit()
                    .putString(spaceKeyPref(spaceId, "mode"), wrapped.mode)
                    .putString(spaceKeyPref(spaceId, "salt"), wrapped.saltBase64)
                    .putString(spaceKeyPref(spaceId, "iv"), wrapped.ivBase64)
                    .putString(spaceKeyPref(spaceId, "ct"), wrapped.ciphertextBase64)
                    .putString(LOCK_SPACE_ID_HASH_PREF, spaceIdHash)
                    .putString(LOCK_PARTNER_ID_HASH_PREF, finalPartnerHash)
                    .putString(LOCK_LOCKED_AT_PREF, finalLockedAtMs.toString())
                    .commit()
                if (!committed) {
                    throw IOException("Failed to commit space master key to SharedPreferences")
                }
                wrapped.mode
            }
            mapOf(
                "ok" to true,
                "spaceId" to spaceId,
                "spaceIdHash" to spaceIdHash,
                "spaceKeyFingerprint" to fingerprint,
                "storageMode" to storageMode,
            )
        } finally {
            CoupleCryptoEngine.zeroize(masterKey)
        }
    }

    /**
     * 安全探测空间主密钥是否已存入 Keystore（严防明文主密钥跨越 MethodChannel 边界泄露至 Dart 堆）。
     */
    private fun handleLoadSpaceMasterKey(call: MethodCall): Map<String, Any?> = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId rejected")
        }
        val plain = loadStoredSpaceMasterKeyBytes(spaceId)
        val hasValidKey = plain != null && plain.isNotEmpty()
        CoupleCryptoEngine.zeroize(plain)
        mapOf(
            "found" to hasValidKey,
            "hasKey" to hasValidKey,
            "spaceId" to spaceId,
        )
    }

    /**
     * 仅在用户主动添加本人第二台设备时短时导出主密钥：
     * 强校验硬件排他锁 spaceIdHash 一致且未落入解绑墓碑，导出后原生侧立即零化明文缓冲。
     */
    private fun handleExportSpaceMasterKeyForDeviceAuth(call: MethodCall): Map<String, Any?> = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId rejected")
        }
        val spaceIdHash = computeLockHash(spaceId)
        if (findPersistedUnboundTombstoneMs(spaceIdHash) != null) {
            throw ExclusiveBindingLockedException("Cannot export key for unbound space")
        }
        val activeLock = synchronized(keyStoreLock) { readExclusiveBindingLockLocked() }
        if (activeLock != null && !constantTimeEqualsAscii(activeLock.spaceIdHash, spaceIdHash)) {
            throw ExclusiveBindingLockedException("Exclusive binding lock mismatch during device auth export")
        }
        val plain = loadStoredSpaceMasterKeyBytes(spaceId)
            ?: return@withGateShared mapOf(
                "ok" to false,
                "found" to false,
                "hasKey" to false,
                "spaceId" to spaceId,
            )
        try {
            val keyB64 = CoupleCryptoEngine.encodeBase64(plain)
            val nowMs = System.currentTimeMillis()
            mapOf(
                "ok" to true,
                "found" to true,
                "hasKey" to true,
                "spaceId" to spaceId,
                "spaceIdHash" to spaceIdHash,
                "spaceKeyB64" to keyB64,
                "issuedAtMs" to nowMs,
                "expiresAtMs" to (nowMs + 10L * 60_000L),
            )
        } finally {
            CoupleCryptoEngine.zeroize(plain)
        }
    }

    private fun loadStoredSpaceMasterKeyBytes(spaceId: String): ByteArray? =
        synchronized(keyStoreLock) { loadStoredSpaceMasterKeyBytesLocked(spaceId) }

    private fun loadStoredSpaceMasterKeyBytesLocked(spaceId: String): ByteArray? {
        val mode = keyPrefs.getString(spaceKeyPref(spaceId, "mode"), null) ?: return null
        val salt = keyPrefs.getString(spaceKeyPref(spaceId, "salt"), "") ?: ""
        val iv = keyPrefs.getString(spaceKeyPref(spaceId, "iv"), null) ?: return null
        val ct = keyPrefs.getString(spaceKeyPref(spaceId, "ct"), null) ?: return null
        val wrapped = WrappedSecret(mode = mode, saltBase64 = salt, ivBase64 = iv, ciphertextBase64 = ct)
        return unwrapSecretBytesLocked(wrapped)
    }

    private fun loadStoredSpaceMasterKeyBytesByHash(spaceIdHash: String): ByteArray? {
        val target = spaceIdHash.trim()
        if (target.isEmpty()) return null
        return synchronized(keyStoreLock) {
            for (prefKey in keyPrefs.getAll().keys) {
                if (prefKey.startsWith("sk_") && prefKey.endsWith("_ct")) {
                    val candidateSpaceId = prefKey.removePrefix("sk_").removeSuffix("_ct")
                    if (candidateSpaceId.isNotEmpty() &&
                        CoupleSyncChannelSpec.isSafeSpaceId(candidateSpaceId) &&
                        constantTimeEqualsAscii(computeLockHash(candidateSpaceId), target)
                    ) {
                        return@synchronized loadStoredSpaceMasterKeyBytesLocked(candidateSpaceId)
                    }
                }
            }
            null
        }
    }

    private fun deriveSpaceAesKey32(masterKeyMaterial: ByteArray, spaceId: String, keyVersion: Int): ByteArray =
        CoupleCryptoEngine.hkdfDeriveKey(
            ikm = masterKeyMaterial,
            salt = "withyou:v11:envelope:$spaceId:v$keyVersion".toByteArray(StandardCharsets.UTF_8),
            info = "withyou:v11:aes256gcm:$spaceId".toByteArray(StandardCharsets.UTF_8),
            length = CoupleCryptoEngine.KEY_SIZE_BYTES,
        )

    private fun deriveLegacySpaceAesKey32(masterKeyMaterial: ByteArray, keyVersion: Int): ByteArray =
        CoupleCryptoEngine.hkdfDeriveKey(
            ikm = masterKeyMaterial,
            salt = "withyou:v11:envelope:v$keyVersion".toByteArray(StandardCharsets.UTF_8),
            info = "withyou:v11:aes256gcm".toByteArray(StandardCharsets.UTF_8),
            length = CoupleCryptoEngine.KEY_SIZE_BYTES,
        )

    private fun handleClearSpaceMasterKey(call: MethodCall): Map<String, Any> = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim()
        val forceClearOrphanLock = call.argument<Boolean>("forceClearOrphanLock") == true
        val forceClearAll = call.argument<Boolean>("forceClearAll") == true
        synchronized(keyStoreLock) {
            if (spaceId.isNullOrEmpty() || spaceId == "*" || forceClearAll) {
                keyPrefs.edit().clear().commit()
                inMemoryFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                inMemoryFallbackSeed = null
                wipeSeedVariants(appContext.filesDir, FALLBACK_SEED_FILE)
                deleteKeystoreAliasSafe()
            } else {
                if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
                    throw SecurityException("Unsafe spaceId rejected")
                }
                val spaceIdHash = computeLockHash(spaceId)
                val activeLock = readExclusiveBindingLockLocked()
                val editor = keyPrefs.edit()
                    .remove(spaceKeyPref(spaceId, "mode"))
                    .remove(spaceKeyPref(spaceId, "salt"))
                    .remove(spaceKeyPref(spaceId, "iv"))
                    .remove(spaceKeyPref(spaceId, "ct"))
                val lockMatchesOrMissing = activeLock == null ||
                    constantTimeEqualsAscii(activeLock.spaceIdHash, spaceIdHash)
                if (forceClearOrphanLock || lockMatchesOrMissing) {
                    editor
                        .remove(LOCK_SPACE_ID_HASH_PREF)
                        .remove(LOCK_PARTNER_ID_HASH_PREF)
                        .remove(LOCK_LOCKED_AT_PREF)
                    // P1-04: 显式解绑清空当前主密钥或强制清孤儿锁时，一并扫清全部残留 sk_*_ct，防止死砖死锁
                    removeMatchingOrAllSpaceKeyEntriesLocked(
                        editor = editor,
                        targetSpaceIdHash = spaceIdHash,
                        removeAllSpaceKeys = true,
                    )
                }
                editor.commit()
            }
        }
        val remainingLock = synchronized(keyStoreLock) { readExclusiveBindingLockLocked() }
        mapOf(
            "ok" to true,
            "locked" to (remainingLock != null),
        )
    }

    // =========================================================================
    // 2. 关系型 SQLite WAL 方法实现
    // =========================================================================

    private fun handleUpsertEntityRow(call: MethodCall): Map<String, Any> = withGateShared {
        val table = call.argument<String>("table")?.trim().orEmpty()
        val rawCols = call.argument<Map<*, *>>("columns")
            ?: throw IllegalArgumentException("Missing columns map")
        val columns = LinkedHashMap<String, Any?>(rawCols.size)
        for ((k, v) in rawCols) {
            val key = k as? String ?: throw SecurityException("Non-String column key rejected")
            columns[key] = v
        }
        CoupleSyncChannelSpec.assertEntityColumnsSafeForSync(table, columns)
        val ok = relationalDb.upsertEntityRow(table, columns)
        mapOf("ok" to ok)
    }

    private fun handleDeleteEntityRow(call: MethodCall): Map<String, Any> = withGateShared {
        val table = call.argument<String>("table")?.trim().orEmpty()
        val pkCol = call.argument<String>("primaryKeyColumn")?.trim().orEmpty()
        val pkVal = call.argument<String>("primaryKeyValue")?.trim().orEmpty()
        if (!LibraryRelationalSpec.isAllowedEntityTable(table)) {
            throw SecurityException("Disallowed relational entity table: $table")
        }
        SyncSecurityGuard.assertSafeSyncIdentifierOrText("primaryKeyValue", pkVal)
        val deleted = relationalDb.deleteEntityRow(table, pkCol, pkVal)
        mapOf("ok" to (deleted >= 0), "deletedRows" to deleted)
    }

    private fun deleteRelationalDbFiles(): Boolean {
        val dbFile = appContext.getDatabasePath(LibraryRelationalSpec.DB_NAME)
        var ok = true
        for (suffix in arrayOf("", "-wal", "-shm", "-journal")) {
            val f = if (suffix.isEmpty()) dbFile else File("${dbFile.absolutePath}$suffix")
            if (f.exists() && !runCatching { f.delete() }.getOrDefault(false)) {
                ok = false
            }
        }
        return ok
    }

    private fun handleClearRelationalDb(): Map<String, Any> = withGateShared {
        val ok = if (dbInitialized.get()) {
            relationalDb.clearAll()
        } else {
            runCatching { deleteRelationalDbFiles() }.getOrDefault(true)
        }
        mapOf("ok" to ok)
    }

    private fun handleAppendSyncOp(call: MethodCall): Map<String, Any> = withGateShared {
        val opId = call.argument<String>("opId")?.trim().orEmpty()
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        val protocolVersion = call.argument<Number>("protocolVersion")?.toInt() ?: 1
        val actorMemberId = call.argument<String>("actorMemberId")?.trim().orEmpty()
        val actorDeviceId = call.argument<String>("actorDeviceId")?.trim().orEmpty()
        val hlc = call.argument<String>("hlc")?.trim().orEmpty()
        val entityType = call.argument<String>("entityType")?.trim().orEmpty()
        val entityId = call.argument<String>("entityId")?.trim().orEmpty()
        val opKind = call.argument<String>("opKind")?.trim().orEmpty()
        val payloadJson = call.argument<String>("payloadJson") ?: "{}"
        val createdAtMs = call.argument<Number>("createdAtMs")?.toLong() ?: System.currentTimeMillis()
        val syncedMask = call.argument<Number>("syncedMask")?.toLong() ?: 0L

        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in appendSyncOp")
        }
        SyncSecurityGuard.assertSafeSyncIdentifierOrText("opKind", opKind)
        SyncSecurityGuard.assertSafeSyncIdentifierOrText("actorMemberId", actorMemberId)
        SyncSecurityGuard.assertSafeSyncIdentifierOrText("actorDeviceId", actorDeviceId)
        SyncSecurityGuard.assertSafeSyncIdentifierOrText("hlc", hlc)
        SyncSecurityGuard.assertSyncPayloadSafe(
            entityType = entityType,
            entityId = entityId,
            syncScope = call.argument<String>("syncScope"),
            payloadJson = payloadJson,
        )

        val seq = relationalDb.appendSyncOp(
            LibraryRelationalSpec.SyncOpRecord(
                opId = opId,
                spaceId = spaceId,
                protocolVersion = protocolVersion,
                actorMemberId = actorMemberId,
                actorDeviceId = actorDeviceId,
                hlc = hlc,
                entityType = entityType,
                entityId = entityId,
                opKind = opKind,
                payloadJson = payloadJson,
                createdAtMs = createdAtMs,
                syncedMask = syncedMask,
            ),
        )
        mapOf(
            "ok" to (seq > 0L),
            "seq" to seq,
        )
    }

    private fun handleQueryOpsAfterSeq(call: MethodCall): List<Map<String, Any>> {
        val afterSeq = call.argument<Number>("afterSeq")?.toLong() ?: 0L
        val limit = call.argument<Number>("limit")?.toInt() ?: 200
        val spaceId = call.argument<String>("spaceId")?.trim()?.takeIf { it.isNotEmpty() }
        if (spaceId != null && !CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in queryOpsAfterSeq")
        }
        return relationalDb.queryOpsAfterSeq(afterSeq, limit, spaceId).map { op ->
            mapOf(
                "seq" to op.seq,
                "opId" to op.opId,
                "spaceId" to op.spaceId,
                "protocolVersion" to op.protocolVersion,
                "actorMemberId" to op.actorMemberId,
                "actorDeviceId" to op.actorDeviceId,
                "hlc" to op.hlc,
                "entityType" to op.entityType,
                "entityId" to op.entityId,
                "opKind" to op.opKind,
                "payloadJson" to op.payloadJson,
                "createdAtMs" to op.createdAtMs,
                "syncedMask" to op.syncedMask,
            )
        }
    }

    private fun handleUpsertPeerCursor(call: MethodCall): Map<String, Any> {
        val peerKey = call.argument<String>("peerKey")?.trim().orEmpty()
        val transportKind = call.argument<String>("transportKind")?.trim().orEmpty()
        val lastPushedSeq = call.argument<Number>("lastPushedSeq")?.toLong() ?: 0L
        val lastPulledCursor = call.argument<String>("lastPulledCursor") ?: ""
        val updatedAtMs = call.argument<Number>("updatedAtMs")?.toLong() ?: System.currentTimeMillis()
        if (peerKey.isEmpty() || peerKey.contains("..") || peerKey.lowercase(Locale.US).contains("vault")) {
            throw SecurityException("Unsafe peerKey rejected")
        }
        val ok = relationalDb.upsertPeerCursor(
            peerKey = peerKey,
            transportKind = transportKind,
            lastPushedSeq = lastPushedSeq,
            lastPulledCursor = lastPulledCursor,
            updatedAtMs = updatedAtMs,
        )
        return mapOf("ok" to ok)
    }

    private fun handleGetPeerCursor(call: MethodCall): Map<String, Any>? {
        val peerKey = call.argument<String>("peerKey")?.trim().orEmpty()
        if (peerKey.isEmpty()) return null
        val rec = relationalDb.getPeerCursor(peerKey) ?: return null
        return mapOf(
            "peerKey" to rec.peerKey,
            "transportKind" to rec.transportKind,
            "lastPushedSeq" to rec.lastPushedSeq,
            "lastPulledCursor" to rec.lastPulledCursor,
            "updatedAtMs" to rec.updatedAtMs,
        )
    }

    private fun handleImportLegacySnapshot(call: MethodCall): Map<String, Any> {
        val rawJson = call.argument<String>("rawJson") ?: call.argument<String>("json")
        val spaceId = call.argument<String>("spaceId")?.trim()?.takeIf { it.isNotEmpty() }
            ?: LibraryRelationalSpec.DEFAULT_SOLO_SPACE_ID
        val nowMs = call.argument<Number>("nowMs")?.toLong() ?: System.currentTimeMillis()
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in importLegacySnapshot")
        }
        return relationalDb.importLegacyJsonSnapshot(rawJson, spaceId, nowMs).toMap()
    }

    private fun handleRecordTraffic(call: MethodCall): Map<String, Any> {
        val transportKind = call.argument<String>("transportKind") ?: "unknown"
        val bytesSent = call.argument<Number>("bytesSent")?.toLong() ?: 0L
        val bytesReceived = call.argument<Number>("bytesReceived")?.toLong() ?: 0L
        val recordedAtMs = call.argument<Number>("recordedAtMs")?.toLong() ?: System.currentTimeMillis()
        val ok = relationalDb.recordTraffic(transportKind, bytesSent, bytesReceived, recordedAtMs)
        return mapOf("ok" to ok)
    }

    private fun handleReadTrafficAuditSummary(call: MethodCall): Map<String, Any> {
        val sinceMs = call.argument<Number>("sinceMs")?.toLong() ?: 0L
        if (!dbInitialized.get()) {
            // 若数据库尚未创建且磁盘无历史库，直接返回 0 字节摘要而不做多余写盘
            val dbFile = appContext.getDatabasePath(LibraryRelationalSpec.DB_NAME)
            if (!dbFile.isFile) {
                return LibraryRelationalSpec.summarizeTrafficAudit(emptyList(), sinceMs).toMap()
            }
        }
        return relationalDb.readTrafficAuditSummary(sinceMs).toMap()
    }

    private fun handleUpsertBlobManifest(call: MethodCall): Map<String, Any> {
        val sha = call.argument<String>("blobSha256")?.trim().orEmpty()
        val blobKind = call.argument<String>("blobKind")?.trim().orEmpty().ifEmpty { "photo" }
        val byteLength = call.argument<Number>("byteLength")?.toLong() ?: 0L
        val localPath = call.argument<String>("localPath")?.trim().orEmpty()
        val thumbPath = call.argument<String>("thumbPath")?.trim().orEmpty()
        val syncState = call.argument<String>("syncState")?.trim().orEmpty().ifEmpty { "pending" }
        val updatedAtMs = call.argument<Number>("updatedAtMs")?.toLong() ?: System.currentTimeMillis()

        if (!ThumbPyramidSpec.isValidSha256(sha)) {
            throw SecurityException("Invalid blobSha256 in upsertBlobManifest")
        }
        if (localPath.isNotEmpty() && !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(localPath)) {
            throw SecurityException("Blocked vault or unsafe localPath in upsertBlobManifest")
        }
        if (thumbPath.isNotEmpty() && !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(thumbPath)) {
            throw SecurityException("Blocked vault or unsafe thumbPath in upsertBlobManifest")
        }
        val ok = relationalDb.upsertBlobManifest(
            LibraryRelationalSpec.MediaBlobManifestRecord(
                blobSha256 = sha,
                blobKind = blobKind,
                byteLength = byteLength,
                localPath = localPath,
                thumbPath = thumbPath,
                syncState = syncState,
                updatedAtMs = updatedAtMs,
            ),
        )
        return mapOf("ok" to ok)
    }

    private fun handleQueryPendingBlobs(call: MethodCall): List<Map<String, Any>> {
        val limit = call.argument<Number>("limit")?.toInt() ?: 100
        val blobKind = call.argument<String>("blobKind")?.trim()?.takeIf { it.isNotEmpty() }
        return relationalDb.queryPendingBlobs(limit, blobKind).map { rec ->
            mapOf(
                "blobSha256" to rec.blobSha256,
                "blobKind" to rec.blobKind,
                "byteLength" to rec.byteLength,
                "localPath" to rec.localPath,
                "thumbPath" to rec.thumbPath,
                "syncState" to rec.syncState,
                "updatedAtMs" to rec.updatedAtMs,
            )
        }
    }

    // =========================================================================
    // 3. WebP 缩略图金字塔方法实现
    // =========================================================================

    private fun allowedPublicPhotoRoots(): List<String> = listOfNotNull(
        runCatching { File(appContext.filesDir, "user_photos").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
        runCatching { File(File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME), "original").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
        runCatching { File(File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME), "thumb").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
        runCatching { File(appContext.cacheDir, "share_cache").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
        runCatching { File(appContext.cacheDir, "export_cache").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
    )

    private fun allowedPublicVoiceRoots(): List<String> = listOfNotNull(
        runCatching { File(appContext.filesDir, "user_voice").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
        runCatching { File(appContext.filesDir, "user_voice_notes").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
        runCatching { File(appContext.filesDir, "user_audio").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
        runCatching { File(File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME), "voice").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
    )

    private fun handleGetOrBuildThumb(call: MethodCall): Map<String, Any?> = withGateShared {
        val rawPath = call.argument<String>("sourcePath") ?: call.argument<String>("path")
        val sha256 = call.argument<String>("sha256")?.trim().orEmpty()
        val tierWire = call.argument<String>("tier") ?: "micro"
        val tier = ThumbPyramidSpec.ThumbTier.fromWireName(tierWire)
            ?: throw IllegalArgumentException("Invalid thumb tier: $tierWire")

        val normalizedSha = ThumbPyramidSpec.normalizeSha256OrNull(sha256)
            ?: throw IllegalArgumentException("Invalid sha256 for getOrBuildThumb")

        // 先查是否已有缓存（允许不传 sourcePath 时纯命中缓存）
        if (rawPath.isNullOrBlank()) {
            val cached = thumbCache.getCachedThumb(normalizedSha, tier)
            return@withGateShared mapOf(
                "ok" to (cached != null),
                "path" to cached?.absolutePath,
                "tier" to tier.wireName,
                "sha256" to normalizedSha,
            )
        }

        // 契约 4：严格收紧允许根目录为显式公开照片白名单，彻底封堵 vault_staging / backup_* / envelope_*
        val allowedRoots = allowedPublicPhotoRoots()
        val sourceCanonical = runCatching { File(rawPath).canonicalPath.replace(File.separatorChar, '/') }.getOrNull()
        if (sourceCanonical == null ||
            !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(rawPath) ||
            !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(sourceCanonical, allowedRoots)
        ) {
            throw SecurityException("Blocked vault or out-of-sandbox sourcePath for thumbnail")
        }

        val outFile = thumbCache.getOrBuildThumb(File(sourceCanonical), normalizedSha, tier)
        mapOf(
            "ok" to (outFile != null),
            "path" to outFile?.absolutePath,
            "tier" to tier.wireName,
            "sha256" to normalizedSha,
            "byteLength" to (outFile?.length() ?: 0L),
        )
    }

    private fun handleEvictThumbBySha256(call: MethodCall): Map<String, Any> = withGateShared {
        val sha256 = call.argument<String>("sha256")?.trim().orEmpty()
        val deleted = ThumbPyramidCache.evictBySha256InDir(appContext.cacheDir, sha256)
        mapOf("ok" to true, "deletedFiles" to deleted)
    }

    private fun handleClearThumbPyramid(): Map<String, Any> = withGateShared {
        val deleted = ThumbPyramidCache.clearAllInDir(appContext.cacheDir)
        mapOf("ok" to true, "deletedFiles" to deleted)
    }

    private fun handlePruneThumbOrphans(call: MethodCall): Map<String, Any> = withGateShared {
        val refs = call.argument<List<*>>("referencedSha256s")
            ?.mapNotNull { it as? String }
            ?.toSet()
            ?: emptySet()
        thumbCache.pruneOrphans(refs).toMap()
    }

    // =========================================================================
    // 4. LAN 毫秒级实时直连通道方法实现
    // =========================================================================

    private val hostBackgrounded = AtomicBoolean(false)
    private val lanListenerLifecycleLock = Any()
    private var lanListenerOwner: String? = null

    private fun handleStartLan(call: MethodCall): Map<String, Any?> {
        ensureNotDisposed()
        val localPeerId = call.argument<String>("localPeerId")?.trim()?.takeIf { it.isNotEmpty() }
            ?: call.argument<String>("deviceId")?.trim()?.takeIf { it.isNotEmpty() }
            ?: throw IllegalArgumentException("Missing localPeerId / deviceId")
        val preferredPort = call.argument<Number>("preferredPort")?.toInt() ?: 0
        val advertiseNsd = call.argument<Boolean>("advertiseNsd") ?: true
        val startDiscovery = call.argument<Boolean>("startDiscovery") ?: true
        val spaceIdHash = resolveSpaceIdHash(call)
        val extraUnboundHashes = call.argument<List<*>>("unboundSpaceHashes")
            ?.mapNotNull { it as? String }
            .orEmpty()
        val nowMs = System.currentTimeMillis()
        for (rawHash in extraUnboundHashes) {
            val clean = rawHash.trim()
            if (clean.isNotEmpty()) {
                val normalized = validateExplicitSpaceIdHash(clean)
                // P0-05: 不覆盖已有带 unbindKey 的完整墓碑；若当前无证明密钥且本地尚存主密钥则顺手补齐派生
                val existingTombstoneMs = findPersistedUnboundTombstoneMs(normalized)
                if (existingTombstoneMs == null) {
                    val derivedKey = deriveUnbindKeyForSpaceOrNull("", normalized)
                    try {
                        persistUnboundSpaceHash(normalized, nowMs, derivedKey)
                    } finally {
                        CoupleCryptoEngine.zeroize(derivedKey)
                    }
                }
            }
        }
        val pairingToken = call.argument<String>("pairingToken")?.trim().orEmpty()
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        val lanKeys = deriveLanKeysForSpaceOrNull(spaceId, spaceIdHash)
        val persistedUnbound = loadPersistedUnboundSpaceEntries()

        val listenerOwner = call.argument<String>("listenerOwner")
        val (port, discovering) = try {
            synchronized(lanListenerLifecycleLock) {
                // P1-R3-02: 耗时密钥派生与墓碑读取后、首次触碰 lanController 懒加载前严格检查 disposed，杜绝 dispose() 后逃逸拉起端口
                ensureNotDisposed()
                check(!hostBackgrounded.get()) { "Cannot start a LAN listener while the host is backgrounded" }
                lanController.setUnboundSpaceTombstones(persistedUnbound)
                val listeningPort = lanController.startServer(
                    localPeerId = localPeerId,
                    preferredPort = preferredPort,
                    advertiseNsd = advertiseNsd,
                    expectedSpaceIdHash = spaceIdHash,
                    expectedPairingToken = pairingToken,
                    gatewayUnbindKey = lanKeys?.unbindKey,
                    lanAuthKey = lanKeys?.lanAuthKey,
                    lanDiscoveryKey = lanKeys?.lanDiscoveryKey,
                )
                if (disposed.get()) {
                    runCatching { lanController.close() }
                    throw IllegalStateException("CoupleSyncChannelController has been disposed")
                }
                val discoveryStarted = if (startDiscovery) {
                    lanController.startDiscovery()
                } else {
                    false
                }
                if (disposed.get()) {
                    runCatching { lanController.close() }
                    throw IllegalStateException("CoupleSyncChannelController has been disposed")
                }
                lanListenerOwner = listenerOwner
                listeningPort to discoveryStarted
            }
        } finally {
            lanKeys?.zeroize()
        }
        val diag = lanController.getLocalLanDiagnostics()
        return mapOf(
            "ok" to true,
            "port" to port,
            "host" to diag.host,
            "boundHost" to diag.host,
            "gateway" to diag.gateway,
            "gatewayIp" to diag.gateway,
            "allLanIps" to diag.allLanIps,
            "candidateHosts" to diag.allLanIps,
            "isLikelyEmulatorNat" to diag.isLikelyEmulatorNat,
            "serviceType" to LanSyncProtocolSpec.SERVICE_TYPE,
            "discovering" to discovering,
        )
    }

    private fun handleStopLan(call: MethodCall): Map<String, Any> {
        val listenerOwner = call.argument<String>("listenerOwner")
        synchronized(lanListenerLifecycleLock) {
            // A retired pairing transport cannot stop the listener it handed off.
            if (listenerOwner == null || listenerOwner == lanListenerOwner) {
                if (lanInitialized.get()) {
                    lanController.stop("user_stop")
                }
                lanListenerOwner = null
            }
        }
        return mapOf("ok" to true)
    }

    private fun handleConnectLanPeer(call: MethodCall): Map<String, Any> {
        ensureNotDisposed()
        val host = call.argument<String>("host")?.trim().orEmpty()
        val port = call.argument<Number>("port")?.toInt()
            ?: throw IllegalArgumentException("Missing LAN peer port")
        val localPeerId = call.argument<String>("localPeerId")?.trim()?.takeIf { it.isNotEmpty() }
            ?: call.argument<String>("localDeviceId")?.trim()?.takeIf { it.isNotEmpty() }
            ?: throw IllegalArgumentException("Missing localPeerId / localDeviceId")
        val remotePeerIdHint = call.argument<String>("remotePeerIdHint")?.trim()?.takeIf { it.isNotEmpty() }
            ?: call.argument<String>("peerIdHint")?.trim()?.takeIf { it.isNotEmpty() }
        val spaceIdHash = resolveSpaceIdHash(call)
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        val pairingToken = call.argument<String>("pairingToken")?.trim().orEmpty()
        // 契约 5 / R1-S-02: 从本地 Keystore 透明派生解绑证明密钥与 WS 双向鉴权密钥（零明文跨通道传递）
        val lanKeys = deriveLanKeysForSpaceOrNull(spaceId, spaceIdHash)

        return try {
            // P1-R3-02: 触碰 lanController 前复检 disposed，避免在途连接任务在 dispose() 后懒初始化并驻留后台线程
            ensureNotDisposed()
            val peerId = lanController.connectToPeer(
                host = host,
                port = port,
                localPeerId = localPeerId,
                remotePeerIdHint = remotePeerIdHint,
                spaceIdHash = spaceIdHash,
                unbindKey = lanKeys?.unbindKey,
                pairingToken = pairingToken,
                lanAuthKey = lanKeys?.lanAuthKey,
            )
            if (disposed.get()) {
                runCatching { lanController.close() }
                throw IllegalStateException("CoupleSyncChannelController has been disposed")
            }
            mapOf(
                "ok" to true,
                "spaceUnbound" to false,
                "statusCode" to LanSyncProtocolSpec.HTTP_STATUS_SWITCHING_PROTOCOLS,
                "peerId" to peerId,
                "host" to host,
                "port" to port,
                "bytesSent" to 0L,
                "bytesReceived" to 0L,
            )
        } catch (unbound: LanSyncProtocolSpec.SpaceUnboundException) {
            mapOf(
                "ok" to false,
                "spaceUnbound" to true,
                "verified" to true,
                "verifiedCryptographically" to true,
                "unbindProofVerified" to true,
                "statusCode" to unbound.statusCode,
                "errorCode" to LanSyncProtocolSpec.STATUS_SPACE_UNBOUND,
                "host" to unbound.host,
                "port" to unbound.port,
                "spaceIdHash" to unbound.spaceIdHash,
                "bytesSent" to 0L,
                "bytesReceived" to 0L,
            )
        } catch (unverified: LanSyncServerController.UnverifiedSpaceUnboundException) {
            // 严禁无认证/伪造 410 触发拆空间或销毁密钥，仅按普通连接异常返回
            mapOf(
                "ok" to false,
                "spaceUnbound" to false,
                "verified" to false,
                "verifiedCryptographically" to false,
                "unbindProofVerified" to false,
                "unverifiedSpaceUnbound" to true,
                "statusCode" to LanSyncProtocolSpec.HTTP_STATUS_GONE,
                "errorCode" to "UNVERIFIED_SPACE_UNBOUND",
                "host" to host,
                "port" to port,
                "spaceIdHash" to unverified.spaceIdHash,
                "bytesSent" to 0L,
                "bytesReceived" to 0L,
            )
        } finally {
            lanKeys?.zeroize()
        }
    }

    private fun handleSendLanFrame(call: MethodCall): Map<String, Any?> {
        if (disposed.get() || !lanInitialized.get()) {
            return mapOf(
                "ok" to false,
                "deliveredCount" to 0,
                "bytesSent" to 0L,
                "bytesReceived" to 0L,
                "sentBytes" to 0L,
                "receivedBytes" to 0L,
            )
        }
        val frameKind = call.argument<String>("frameKind")?.trim()?.lowercase(Locale.US).orEmpty()
        val peerId = call.argument<String>("peerId")?.trim()?.takeIf { it.isNotEmpty() }
        val explicitPayload = optionalBytesArg(call, "payloadBytes", "payloadBytesBase64")
            ?: optionalBytesArg(call, "bytes", "bytesBase64")
            ?: optionalBytesArg(call, "encryptedBytes", "encryptedBytesBase64")
            ?: optionalBytesArg(call, "payload", "payloadBase64")

        val payload: ByteArray = if (explicitPayload != null) {
            explicitPayload
        } else if (frameKind == "blob_get") {
            val blobHash = call.argument<String>("blobHash")?.trim()?.lowercase(Locale.US).orEmpty()
            val rawTier = call.argument<String>("tier")?.trim().orEmpty().ifEmpty { "thumb" }
            val normalizedTier = CoupleSyncChannelSpec.normalizeSyncBlobTierOrNull(rawTier)
                ?: throw SecurityException("Invalid tier in LAN blob_get request")
            val safeBlobKey = if (normalizedTier == "voice") {
                CoupleSyncChannelSpec.sanitizeSyncBlobHashOrNull(blobHash)
            } else {
                ThumbPyramidSpec.normalizeSha256OrNull(blobHash)
            } ?: throw SecurityException("Invalid blobHash in LAN blob_get request")
            // normalizedTier 与 safeBlobKey 均已通过严格字符白名单，绝无注入可能
            "{\"frameKind\":\"blob_get\",\"blobHash\":\"$safeBlobKey\",\"tier\":\"$normalizedTier\"}"
                .toByteArray(StandardCharsets.UTF_8)
        } else {
            throw IllegalArgumentException("Missing byte argument: payloadBytes / bytes / payload")
        }

        return if (peerId != null) {
            val sent = lanController.sendFrame(peerId, payload)
            val sentBytes = if (sent) payload.size.toLong() else 0L
            mapOf(
                "ok" to sent,
                "deliveredCount" to if (sent) 1 else 0,
                "alreadyExists" to false,
                "bytesSent" to sentBytes,
                "bytesReceived" to 0L,
                "sentBytes" to sentBytes,
                "receivedBytes" to 0L,
            )
        } else {
            val count = lanController.broadcastFrame(payload)
            val sentBytes = payload.size.toLong() * count
            mapOf(
                "ok" to (count > 0),
                "deliveredCount" to count,
                "alreadyExists" to false,
                "bytesSent" to sentBytes,
                "bytesReceived" to 0L,
                "sentBytes" to sentBytes,
                "receivedBytes" to 0L,
            )
        }
    }

    private fun handleGetLocalLanAddress(): Map<String, Any?> {
        if (lanInitialized.get()) {
            val diag = lanController.getLocalLanDiagnostics()
            return mapOf(
                "ok" to true,
                "host" to diag.host,
                "port" to diag.port,
                "serverRunning" to diag.serverRunning,
                "gateway" to diag.gateway,
                "gatewayIp" to diag.gateway,
                "allLanIps" to diag.allLanIps,
                "candidateHosts" to diag.allLanIps,
                "isLikelyEmulatorNat" to diag.isLikelyEmulatorNat,
            )
        }
        val diag = LanSyncServerController.collectLocalLanDiagnostics(appContext)
        return mapOf(
            "ok" to true,
            "host" to diag.host,
            "port" to 0,
            "serverRunning" to false,
            "gateway" to diag.gateway,
            "gatewayIp" to diag.gateway,
            "allLanIps" to diag.allLanIps,
            "candidateHosts" to diag.allLanIps,
            "isLikelyEmulatorNat" to diag.isLikelyEmulatorNat,
        )
    }

    private fun handleRescanLanPeers(): Map<String, Any?> {
        if (lanInitialized.get()) {
            lanController.triggerRescan()
        }
        return handleListDiscoveredPeers()
    }

    private fun handleListDiscoveredPeers(): Map<String, Any?> {
        if (!lanInitialized.get()) {
            val diag = LanSyncServerController.collectLocalLanDiagnostics(appContext)
            return mapOf(
                "running" to false,
                "port" to 0,
                "boundHost" to null,
                "localHost" to diag.host,
                "localPort" to 0,
                "gateway" to diag.gateway,
                "gatewayIp" to diag.gateway,
                "allLanIps" to diag.allLanIps,
                "candidateHosts" to diag.allLanIps,
                "isLikelyEmulatorNat" to diag.isLikelyEmulatorNat,
                "connectedPeers" to emptyList<String>(),
                "discoveredPeers" to emptyList<Map<String, Any>>(),
                "peers" to emptyList<Map<String, Any>>(),
            )
        }
        val status = lanController.getStatus()
        val diag = lanController.getLocalLanDiagnostics()
        val localHost = diag.host ?: status.boundHost
        val localPort = if (status.running) status.port else 0
        val peerMaps = status.discoveredPeers.map { peer ->
            mapOf(
                "serviceName" to peer.serviceName,
                "peerId" to peer.peerId,
                "deviceId" to peer.peerId,
                "deviceName" to peer.serviceName,
                "host" to peer.host,
                "port" to peer.port,
                "discoveredAtMs" to peer.discoveredAtMs,
                "isOnline" to true,
            )
        }
        return mapOf(
            "running" to status.running,
            "port" to status.port,
            "boundHost" to status.boundHost,
            "localHost" to localHost,
            "localPort" to localPort,
            "gateway" to diag.gateway,
            "gatewayIp" to diag.gateway,
            "allLanIps" to diag.allLanIps,
            "candidateHosts" to diag.allLanIps,
            "isLikelyEmulatorNat" to diag.isLikelyEmulatorNat,
            "connectedPeers" to status.connectedPeers,
            "discoveredPeers" to peerMaps,
            "peers" to peerMaps,
        )
    }

    private class DerivedLanKeys(
        val unbindKey: ByteArray,
        val lanAuthKey: ByteArray,
        val lanDiscoveryKey: ByteArray,
    ) {
        fun zeroize() {
            CoupleCryptoEngine.zeroize(unbindKey, lanAuthKey, lanDiscoveryKey)
        }
    }

    private fun loadSpaceMasterKeyForSpaceOrHash(spaceId: String, spaceIdHash: String = ""): ByteArray? = when {
        spaceId.isNotEmpty() && CoupleSyncChannelSpec.isSafeSpaceId(spaceId) ->
            loadStoredSpaceMasterKeyBytes(spaceId)
        spaceIdHash.isNotEmpty() ->
            loadStoredSpaceMasterKeyBytesByHash(spaceIdHash)
        else -> null
    }

    private fun deriveLanKeysForSpaceOrNull(spaceId: String, spaceIdHash: String = ""): DerivedLanKeys? {
        val master = loadSpaceMasterKeyForSpaceOrHash(spaceId, spaceIdHash) ?: return null
        return try {
            val effectiveHash = spaceIdHash.trim().ifEmpty {
                if (spaceId.isNotEmpty()) computeLockHash(spaceId) else ""
            }
            DerivedLanKeys(
                unbindKey = LanSyncProtocolSpec.deriveUnbindTombstoneKey(master),
                lanAuthKey = LanSyncProtocolSpec.deriveLanAuthKey(master, effectiveHash),
                lanDiscoveryKey = LanSyncProtocolSpec.deriveLanDiscoveryKey(master, effectiveHash),
            )
        } finally {
            CoupleCryptoEngine.zeroize(master)
        }
    }

    private fun deriveUnbindKeyForSpaceOrNull(spaceId: String, spaceIdHash: String = ""): ByteArray? {
        val master = loadSpaceMasterKeyForSpaceOrHash(spaceId, spaceIdHash) ?: return null
        return try {
            LanSyncProtocolSpec.deriveUnbindTombstoneKey(master)
        } finally {
            CoupleCryptoEngine.zeroize(master)
        }
    }

    private fun handleMarkSpaceUnboundTombstone(call: MethodCall): Map<String, Any> = withGateShared {
        val spaceIdHash = resolveSpaceIdHash(call)
        if (spaceIdHash.isEmpty()) {
            throw IllegalArgumentException("Missing spaceIdHash or spaceId")
        }
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        val recordedAtMs = call.argument<Number>("recordedAtMs")?.toLong()?.takeIf { it > 0L }
            ?: System.currentTimeMillis()
        // P0-05: 必须在清空主密钥/排他锁前先派生 unbindKey；若主密钥已先被清空则回退复用历史持久化的 unbindKey
        val derivedKey = deriveUnbindKeyForSpaceOrNull(spaceId, spaceIdHash)
        val unbindKey = derivedKey ?: run {
            val persisted = loadPersistedUnboundSpaceEntries()
            val matched = persisted[spaceIdHash]?.copyOf()
            for ((k, v) in persisted) {
                if (k != spaceIdHash) CoupleCryptoEngine.zeroize(v)
            }
            matched
        }
        if (unbindKey == null) {
            Log.w(TAG, "markSpaceUnboundTombstone: spaceMasterKey unavailable for hash=$spaceIdHash; tombstone written without HMAC proof key")
        }
        try {
            val tombstoneCount = persistUnboundSpaceHash(spaceIdHash, recordedAtMs, unbindKey)
            clearExclusiveBindingLockIfMatches(spaceIdHash)
            val lanSynced = if (lanInitialized.get()) {
                lanController.registerUnboundSpaceHash(spaceIdHash, unbindKey?.copyOf())
            } else {
                false
            }
            mapOf(
                "ok" to true,
                "spaceIdHash" to spaceIdHash,
                "recordedAtMs" to recordedAtMs,
                "tombstoneCount" to tombstoneCount,
                "lanSynced" to lanSynced,
                "hasUnbindProofKey" to (unbindKey != null),
            )
        } finally {
            CoupleCryptoEngine.zeroize(unbindKey)
        }
    }

    private fun handleIsSpaceUnboundTombstone(call: MethodCall): Map<String, Any?> {
        val spaceIdHash = resolveSpaceIdHash(call)
        if (spaceIdHash.isEmpty()) {
            throw IllegalArgumentException("Missing spaceIdHash or spaceId")
        }
        val persistedAtMs = findPersistedUnboundTombstoneMs(spaceIdHash)
        val inActiveLan = if (lanInitialized.get()) {
            lanController.isUnboundSpaceHash(spaceIdHash)
        } else {
            false
        }
        val isUnbound = persistedAtMs != null || inActiveLan
        return mapOf(
            "ok" to true,
            "isUnbound" to isUnbound,
            "unbound" to isUnbound,
            "spaceIdHash" to spaceIdHash,
            "recordedAtMs" to persistedAtMs,
        )
    }

    private fun encodeWrappedSecretCompact(wrapped: WrappedSecret): String =
        "${wrapped.mode}|${wrapped.saltBase64}|${wrapped.ivBase64}|${wrapped.ciphertextBase64}"

    private fun decodeWrappedSecretCompactOrNull(raw: String?): WrappedSecret? {
        if (raw.isNullOrBlank()) return null
        val parts = raw.split('|')
        if (parts.size != 4) return null
        val mode = parts[0].trim()
        val iv = parts[2].trim()
        val ct = parts[3].trim()
        if (mode.isEmpty() || iv.isEmpty() || ct.isEmpty()) return null
        return WrappedSecret(mode = mode, saltBase64 = parts[1].trim(), ivBase64 = iv, ciphertextBase64 = ct)
    }

    private fun persistUnboundSpaceHash(
        spaceIdHash: String,
        recordedAtMs: Long,
        unbindKey: ByteArray? = null,
    ): Int {
        // P0-NET-01: 使用独立 tombstoneWrapLock / TOMBSTONE_KEYSTORE_ALIAS / .withyou_tombstone_seed.bin 包装 unbindKey，
        // 物理隔离于空间主密钥种子，确保 clearSpaceMasterKey("*") 绝不摧毁离线 410 解绑证明密钥；且严守锁序零嵌套。
        val wrappedProofCompact = if (unbindKey != null && unbindKey.isNotEmpty()) {
            synchronized(tombstoneWrapLock) {
                runCatching { encodeWrappedSecretCompact(wrapTombstoneProofBytesLocked(unbindKey)) }.getOrNull()
            }
        } else {
            null
        }
        synchronized(tombstoneLock) {
            val entries = ArrayList<Pair<String, Long>>()
            for ((key, rawVal) in tombstonePrefs.getAll()) {
                // P1-R3-01: 严格排除元数据键（tombstone_wrap_backend_pin_v1）与证明密钥键（tombstone_key_* / tombstone_key_wrap_*）
                if (!isTombstoneTimestampKey(key)) continue
                val hash = key.removePrefix(UNBOUND_TOMBSTONE_KEY_PREFIX)
                if (!LanSyncProtocolSpec.isSafeProtocolId(hash)) continue
                val ts = (rawVal as? String)?.toLongOrNull() ?: 0L
                entries.add(hash to ts)
            }
            val editor = tombstonePrefs.edit()
            val targetKey = UNBOUND_TOMBSTONE_KEY_PREFIX + spaceIdHash
            editor.putString(targetKey, recordedAtMs.toString())
            if (wrappedProofCompact != null) {
                editor.putString(UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX + spaceIdHash, wrappedProofCompact)
                // 清除历史可能残留的明文键，确保零明文驻留 SharedPreferences
                editor.remove(UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX + spaceIdHash)
            }

            val existingWithoutTarget = entries.filterNot { it.first == spaceIdHash }
            val maxOthers = (LanSyncProtocolSpec.MAX_UNBOUND_TOMBSTONES - 1).coerceAtLeast(0)
            if (existingWithoutTarget.size > maxOthers) {
                val toEvict = existingWithoutTarget
                    .sortedBy { it.second }
                    .take(existingWithoutTarget.size - maxOthers)
                for ((evictHash, _) in toEvict) {
                    editor.remove(UNBOUND_TOMBSTONE_KEY_PREFIX + evictHash)
                    editor.remove(UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX + evictHash)
                    editor.remove(UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX + evictHash)
                }
            }
            editor.commit()
            return (existingWithoutTarget.size.coerceAtMost(maxOthers)) + 1
        }
    }

    private fun loadPersistedUnboundSpaceEntries(): Map<String, ByteArray?> {
        // 先在 tombstoneLock 内拷贝待解包映射，释放后分别在 tombstoneWrapLock（新独立格式）或 keyStoreLock（老升级兼容格式）解包，绝不双锁嵌套
        val isolatedWrappedMap = LinkedHashMap<String, WrappedSecret>()
        val legacyWrappedMap = LinkedHashMap<String, WrappedSecret>()
        val legacyPlainMap = LinkedHashMap<String, String>()
        val orderedHashes = ArrayList<String>()
        synchronized(tombstoneLock) {
            val all = tombstonePrefs.getAll()
            for (key in all.keys) {
                // P1-R3-01: 严格仅载入真实墓碑时间戳键，防止 pin 键与密文证明键污染内存墓碑表
                if (!isTombstoneTimestampKey(key)) continue
                val hash = key.removePrefix(UNBOUND_TOMBSTONE_KEY_PREFIX)
                if (!LanSyncProtocolSpec.isSafeProtocolId(hash)) continue
                orderedHashes.add(hash)
                val wrappedRaw = all[UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX + hash] as? String
                val parsedWrapped = decodeWrappedSecretCompactOrNull(wrappedRaw)
                if (parsedWrapped != null) {
                    if (parsedWrapped.mode == TOMBSTONE_WRAP_MODE_KEYSTORE_GCM ||
                        parsedWrapped.mode == TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2
                    ) {
                        isolatedWrappedMap[hash] = parsedWrapped
                    } else {
                        legacyWrappedMap[hash] = parsedWrapped
                    }
                } else {
                    val legacyB64 = all[UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX + hash] as? String
                    if (!legacyB64.isNullOrBlank()) {
                        legacyPlainMap[hash] = legacyB64
                    }
                }
            }
        }
        val unwrapped = HashMap<String, ByteArray?>(orderedHashes.size)
        val legacyProofsToMigrate = LinkedHashMap<String, ByteArray>()
        if (isolatedWrappedMap.isNotEmpty()) {
            synchronized(tombstoneWrapLock) {
                for ((hash, secret) in isolatedWrappedMap) {
                    unwrapped[hash] = unwrapTombstoneProofBytesLocked(secret)?.takeIf { it.isNotEmpty() }
                }
            }
        }
        if (legacyWrappedMap.isNotEmpty()) {
            synchronized(keyStoreLock) {
                for ((hash, secret) in legacyWrappedMap) {
                    if (!unwrapped.containsKey(hash)) {
                        val plain = unwrapSecretBytesLocked(secret)?.takeIf { it.isNotEmpty() }
                        unwrapped[hash] = plain
                        if (plain != null) {
                            legacyProofsToMigrate[hash] = plain.copyOf()
                        }
                    }
                }
            }
        }
        for ((hash, legacyB64) in legacyPlainMap) {
            if (!unwrapped.containsKey(hash)) {
                val plain = CoupleCryptoEngine.decodeBase64OrNull(legacyB64)?.takeIf { it.isNotEmpty() }
                unwrapped[hash] = plain
                if (plain != null) {
                    legacyProofsToMigrate[hash] = plain.copyOf()
                }
            }
        }
        // P2-R3-05: 老版本历史墓碑成功解包后，在释放 keyStoreLock 后按单向锁序原地重包装迁移至独立墓碑包装密钥，
        // 避免后续触发降级 clearSpaceMasterKey("*") 擦除旧主密钥种子时导致历史墓碑证明失效。
        if (legacyProofsToMigrate.isNotEmpty()) {
            val migratedCompacts = LinkedHashMap<String, String>(legacyProofsToMigrate.size)
            try {
                synchronized(tombstoneWrapLock) {
                    for ((hash, plainCopy) in legacyProofsToMigrate) {
                        val compact = runCatching {
                            encodeWrappedSecretCompact(wrapTombstoneProofBytesLocked(plainCopy))
                        }.getOrNull()
                        if (compact != null) {
                            migratedCompacts[hash] = compact
                        }
                    }
                }
            } finally {
                for (buf in legacyProofsToMigrate.values) {
                    Arrays.fill(buf, 0.toByte())
                }
            }
            if (migratedCompacts.isNotEmpty()) {
                synchronized(tombstoneLock) {
                    val editor = tombstonePrefs.edit()
                    var changed = false
                    for ((hash, compact) in migratedCompacts) {
                        if (tombstonePrefs.getString(UNBOUND_TOMBSTONE_KEY_PREFIX + hash, null) != null) {
                            editor.putString(UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX + hash, compact)
                            editor.remove(UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX + hash)
                            changed = true
                        }
                    }
                    if (changed) {
                        editor.commit()
                    }
                }
            }
        }
        val out = LinkedHashMap<String, ByteArray?>(orderedHashes.size)
        for (hash in orderedHashes) {
            out[hash] = unwrapped[hash]
        }
        return out
    }

    private fun loadPersistedUnboundSpaceHashes(): Set<String> = loadPersistedUnboundSpaceEntries().keys

    private fun findPersistedUnboundTombstoneMs(targetHash: String): Long? {
        synchronized(tombstoneLock) {
            var matchedTimestamp: Long? = null
            for ((key, rawValue) in tombstonePrefs.getAll()) {
                if (!isTombstoneTimestampKey(key)) continue
                val storedHash = key.removePrefix(UNBOUND_TOMBSTONE_KEY_PREFIX)
                if (LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(
                        expectedSpaceIdHash = "__never_match__",
                        actualSpaceIdHash = targetHash,
                        unboundSpaceHashes = setOf(storedHash),
                    ) == LanSyncProtocolSpec.HandshakeAuthDecision.SPACE_UNBOUND_410
                ) {
                    matchedTimestamp = (rawValue as? String)?.toLongOrNull() ?: 0L
                }
            }
            return matchedTimestamp
        }
    }

    private fun validateExplicitSpaceIdHash(raw: String): String {
        val clean = raw.trim()
        if (LanSyncProtocolSpec.containsForbiddenVaultKeyword(clean) || clean.contains("..")) {
            throw SecurityException("Unsafe spaceIdHash rejected")
        }
        require(LanSyncProtocolSpec.isSafeProtocolId(clean)) { "Unsafe spaceIdHash" }
        return clean
    }

    private fun resolveSpaceIdHash(call: MethodCall): String {
        val explicit = call.argument<String>("spaceIdHash")?.trim().orEmpty()
        if (explicit.isNotEmpty()) {
            return validateExplicitSpaceIdHash(explicit)
        }
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        if (spaceId.isEmpty()) return ""
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in LAN request")
        }
        return CoupleCryptoEngine.sha256Hex(spaceId.toByteArray(StandardCharsets.UTF_8)).take(32)
    }

    private fun handleBuildPairingQrPayload(call: MethodCall): Map<String, Any?> {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        val pubKeyB64 = call.argument<String>("ephemeralPubKeyBase64")
            ?: call.argument<String>("pubKeyBase64")
            ?: call.argument<String>("publicKeyB64")
            ?: throw IllegalArgumentException("Missing ephemeralPubKeyBase64")
        val pairingToken = call.argument<String>("pairingToken")?.trim().orEmpty()
        val deviceName = call.argument<String>("deviceName")?.trim().orEmpty()
        val diag = if (lanInitialized.get()) {
            lanController.getLocalLanDiagnostics()
        } else {
            LanSyncServerController.collectLocalLanDiagnostics(appContext)
        }
        val explicitHost = call.argument<String>("host")?.trim()?.takeIf { it.isNotEmpty() }
        val explicitCandidates = call.argument<List<*>>("candidateHosts")
            ?.mapNotNull { (it as? String)?.trim() }
            ?.filter { it.isNotEmpty() && LanSyncProtocolSpec.isAllowedLanAddress(it) }
            .orEmpty()
        val orderedCandidates = LinkedHashSet<String>()
        if (explicitHost != null && LanSyncProtocolSpec.isAllowedLanAddress(explicitHost)) {
            orderedCandidates.add(explicitHost)
        }
        orderedCandidates.addAll(explicitCandidates)
        orderedCandidates.addAll(diag.allLanIps)
        val rawHost = explicitHost
            ?: diag.host
            ?: orderedCandidates.firstOrNull()
            ?: throw IllegalStateException("No available LAN IPv4 address for pairing QR")
        // P2-03: 未起服或传入 port == 0 时安全回落默认端口 48720，避免抛出未预期 IllegalArgumentException
        val explicitPort = call.argument<Number>("port")?.toInt()
        val runningPort = if (lanInitialized.get()) lanController.getStatus().port else 0
        val rawPort = when {
            explicitPort != null && explicitPort in 1024..65535 -> explicitPort
            explicitPort != null && explicitPort != 0 -> explicitPort
            runningPort in 1024..65535 -> runningPort
            else -> LanSyncProtocolSpec.DEFAULT_LAN_PORT
        }
        val ttlMs = (call.argument<Number>("ttlMs")?.toLong() ?: LanSyncProtocolSpec.PAIRING_QR_TTL_MS)
            .coerceIn(30_000L, LanSyncProtocolSpec.PAIRING_QR_TTL_MS)
        val issuedAtMs = call.argument<Number>("issuedAtMs")?.toLong() ?: System.currentTimeMillis()
        val expiresAtMs = issuedAtMs + ttlMs
        val candidateList = orderedCandidates.toList().take(6)

        val qr = LanSyncProtocolSpec.PairingQrPayload(
            version = LanSyncProtocolSpec.PAIRING_QR_VERSION,
            spaceId = spaceId,
            host = rawHost,
            port = rawPort,
            ephemeralPubKeyBase64 = pubKeyB64,
            pairingToken = pairingToken,
            deviceName = deviceName,
            issuedAtMs = issuedAtMs,
            expiresAtMs = expiresAtMs,
            candidateHosts = candidateList,
        )
        val json = LanSyncProtocolSpec.encodePairingQrJson(qr)
        return mapOf(
            "ok" to true,
            "json" to json,
            "qrJson" to json,
            "host" to qr.host,
            "port" to qr.port,
            "candidateHosts" to candidateList,
            "gatewayIp" to diag.gateway,
            "issuedAtMs" to qr.issuedAtMs,
            "expiresAtMs" to qr.expiresAtMs,
        )
    }

    // =========================================================================
    // 4.5 CoupleSpaceStore 原子持久化与同步媒体 Blob 本地缓存（纯本地零外联）
    // =========================================================================

    private fun isValidJsonObjectString(raw: String): Boolean {
        val trimmed = raw.trim()
        if (trimmed.length < 2 || trimmed.first() != '{' || trimmed.last() != '}') return false
        // 优先走 Android 原生 org.json.JSONObject 完整语法校验，无 org.json 的独立 JVM 环境退化为平衡结构校验
        try {
            val cls = Class.forName("org.json.JSONObject")
            cls.getConstructor(String::class.java).newInstance(trimmed)
            return true
        } catch (_: ClassNotFoundException) {
            return hasBalancedJsonObjectStructure(trimmed)
        } catch (_: Throwable) {
            return false
        }
    }

    private fun hasBalancedJsonObjectStructure(trimmed: String): Boolean {
        var depth = 0
        var inString = false
        var escaped = false
        for (i in trimmed.indices) {
            val ch = trimmed[i]
            if (inString) {
                if (escaped) {
                    escaped = false
                } else if (ch == '\\') {
                    escaped = true
                } else if (ch == '"') {
                    inString = false
                }
                continue
            }
            when (ch) {
                '"' -> inString = true
                '{', '[' -> depth++
                '}', ']' -> {
                    depth--
                    if (depth < 0) return false
                    if (depth == 0 && i != trimmed.lastIndex) return false
                }
            }
        }
        return !inString && depth == 0
    }

    private fun renameAtomically(src: File, dst: File): Boolean {
        try {
            val osCls = Class.forName("android.system.Os")
            val renameMethod = osCls.getMethod("rename", String::class.java, String::class.java)
            renameMethod.invoke(null, src.absolutePath, dst.absolutePath)
            return true
        } catch (_: Throwable) {
        }
        return src.renameTo(dst)
    }

    private fun handleSaveCoupleSpaceSnapshot(call: MethodCall): Map<String, Any> = withGateShared {
        val json = call.argument<String>("json")
            ?: throw IllegalArgumentException("Missing json for saveCoupleSpaceSnapshot")
        if (json.indexOf('\u0000') >= 0) {
            throw SecurityException("NUL byte rejected in couple space snapshot")
        }
        if (!isValidJsonObjectString(json)) {
            throw IllegalArgumentException("Malformed JSON object in saveCoupleSpaceSnapshot")
        }
        SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = json)
        val bytes = json.toByteArray(StandardCharsets.UTF_8)
        if (bytes.size > CoupleSyncChannelSpec.MAX_COUPLE_SPACE_SNAPSHOT_BYTES) {
            throw IllegalArgumentException(
                "Couple space snapshot exceeds ${CoupleSyncChannelSpec.MAX_COUPLE_SPACE_SNAPSHOT_BYTES} bytes",
            )
        }
        val dir = appContext.filesDir
        val targetFile = File(dir, CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME)
        synchronized(snapshotLock) {
            if (!dir.exists()) dir.mkdirs()
            writeBytesAtomically(targetFile, bytes, preserveHealthyBackup = true)
        }
        mapOf(
            "ok" to true,
            "path" to targetFile.absolutePath,
            "bytes" to bytes.size,
        )
    }

    private fun handleLoadCoupleSpaceSnapshot(): Map<String, Any> = withGateShared {
        val dir = appContext.filesDir
        val targetFile = File(dir, CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME)
        val bakFile = File(dir, "${CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME}.bak")
        synchronized(snapshotLock) {
            // 优先主文件；若主文件缺失或崩溃截断损坏，自动回退读取健康的 `.bak` 容灾备份
            if (targetFile.isFile && targetFile.length() > 0L) {
                if (targetFile.length() > CoupleSyncChannelSpec.MAX_COUPLE_SPACE_SNAPSHOT_BYTES.toLong()) {
                    throw IllegalStateException("Persisted couple space snapshot exceeds 8MB limit")
                }
                val primaryText = runCatching { targetFile.readText(StandardCharsets.UTF_8) }.getOrNull()
                if (primaryText != null && isValidJsonObjectString(primaryText)) {
                    return@withGateShared mapOf(
                        "ok" to true,
                        "exists" to true,
                        "recoveredFromBackup" to false,
                        "json" to primaryText,
                    )
                }
            }
            if (bakFile.isFile && bakFile.length() > 0L &&
                bakFile.length() <= CoupleSyncChannelSpec.MAX_COUPLE_SPACE_SNAPSHOT_BYTES.toLong()
            ) {
                val bakText = runCatching { bakFile.readText(StandardCharsets.UTF_8) }.getOrNull()
                if (bakText != null && isValidJsonObjectString(bakText)) {
                    return@withGateShared mapOf(
                        "ok" to true,
                        "exists" to true,
                        "recoveredFromBackup" to true,
                        "json" to bakText,
                    )
                }
            }
            mapOf(
                "ok" to true,
                "exists" to false,
                "recoveredFromBackup" to false,
                "json" to "",
            )
        }
    }

    private fun clearCoupleSpaceSnapshotFiles() {
        val dir = appContext.filesDir
        val targetFile = File(dir, CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME)
        val bakFile = File(dir, "${CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME}.bak")
        synchronized(snapshotLock) {
            runCatching { if (targetFile.exists()) targetFile.delete() }
            runCatching { if (bakFile.exists()) bakFile.delete() }
            dir.listFiles()?.forEach { f ->
                if (f.isFile &&
                    f.name.startsWith("${CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME}.") &&
                    f.name.endsWith(".tmp")
                ) {
                    runCatching { f.delete() }
                }
            }
        }
    }

    private fun handleClearCoupleSpaceSnapshot(): Map<String, Any> = withGateShared {
        clearCoupleSpaceSnapshotFiles()
        mapOf("ok" to true)
    }

    private fun resolveSafeSyncBlobFile(rawBlobHash: String?, rawTier: String?): Pair<String, File> {
        val tier = CoupleSyncChannelSpec.normalizeSyncBlobTierOrNull(rawTier)
            ?: throw SecurityException("Disallowed sync blob tier rejected")
        val safeHash = CoupleSyncChannelSpec.sanitizeSyncBlobHashOrNull(rawBlobHash)
            ?: throw SecurityException("Unsafe or vault sync blobHash rejected")
        val rootDir = File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME)
        val tierDir = File(rootDir, tier)
        val tierCanonical = tierDir.canonicalFile
        val target = File(tierCanonical, "$safeHash.bin").canonicalFile
        if (target.parentFile != tierCanonical) {
            throw SecurityException("Sync blob path escaped sandbox directory")
        }
        return "${tier}_$safeHash" to target
    }

    private fun isValidSyncVoiceAudioBytes(bytes: ByteArray): Boolean {
        if (bytes.size < 4) return false
        val b0 = bytes[0].toInt() and 0xFF
        val b1 = bytes[1].toInt() and 0xFF
        val b2 = bytes[2].toInt() and 0xFF
        val b3 = bytes[3].toInt() and 0xFF
        // MP4 / M4A: ....ftyp
        if (bytes.size >= 8 &&
            bytes[4] == 'f'.code.toByte() &&
            bytes[5] == 't'.code.toByte() &&
            bytes[6] == 'y'.code.toByte() &&
            bytes[7] == 'p'.code.toByte()
        ) {
            return true
        }
        // Ogg/Opus: OggS
        if (b0 == 0x4F && b1 == 0x67 && b2 == 0x67 && b3 == 0x53) return true
        // WAV: RIFF....WAVE
        if (bytes.size >= 12 &&
            b0 == 0x52 && b1 == 0x49 && b2 == 0x46 && b3 == 0x46 &&
            bytes[8] == 'W'.code.toByte() &&
            bytes[9] == 'A'.code.toByte() &&
            bytes[10] == 'V'.code.toByte() &&
            bytes[11] == 'E'.code.toByte()
        ) {
            return true
        }
        // MP3 (ID3 / frame sync) 或 AAC ADTS
        if (b0 == 0x49 && b1 == 0x44 && b2 == 0x33) return true
        if (b0 == 0xFF && (b1 and 0xE0) == 0xE0) return true
        return false
    }

    private fun handleWriteSyncBlob(call: MethodCall): Map<String, Any> = withGateShared {
        val blobHash = call.argument<String>("blobHash")
        val rawTier = call.argument<String>("tier")
        val normalizedTier = CoupleSyncChannelSpec.normalizeSyncBlobTierOrNull(rawTier)
            ?: throw SecurityException("Disallowed sync blob tier rejected")
        val bytes = requireBytesArg(call, "bytes", "bytesBase64")
        if (bytes.isEmpty()) {
            throw IllegalArgumentException("Sync blob must not be empty")
        }
        if (bytes.size > CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES) {
            throw IllegalArgumentException("Sync blob exceeds ${CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES} bytes")
        }
        val (lockKey, targetFile) = resolveSafeSyncBlobFile(blobHash, normalizedTier)
        val rawContentSha = (call.argument<String>("contentSha256")
            ?: call.argument<String>("expectedContentSha256"))?.trim().orEmpty()
        // 契约 A（分级 CAS + 严保 V11.5 缩略图魔数 + 音频魔数）：
        // 1) 若调用方显式传 contentSha256，所有层级一律强校实测 SHA-256 一致；
        // 2) tier == "original" 且 blobHash 为 64-hex 时强校实测 SHA-256 == blobHash；
        // 3) tier == "thumb" 时沿用 V11.5 CoupleSyncChannelSpec.isValidThumbnailImageMagic 强校图像魔数；
        // 4) tier == "voice" 时强校音频魔数。
        if (rawContentSha.isNotEmpty()) {
            val expectedContentSha = ThumbPyramidSpec.normalizeSha256OrNull(rawContentSha)
                ?: throw SecurityException("Malformed contentSha256 rejected")
            val actualSha = CoupleCryptoEngine.sha256Hex(bytes)
            if (!constantTimeEqualsAscii(actualSha, expectedContentSha)) {
                throw SecurityException("Sync blob content SHA-256 mismatch")
            }
        } else if (normalizedTier == "original") {
            val normalizedExpectedSha = blobHash?.let { ThumbPyramidSpec.normalizeSha256OrNull(it) }
            if (normalizedExpectedSha != null) {
                val actualSha = CoupleCryptoEngine.sha256Hex(bytes)
                if (!constantTimeEqualsAscii(actualSha, normalizedExpectedSha)) {
                    throw SecurityException("Sync blob content SHA-256 mismatch")
                }
            }
        }
        if (normalizedTier == "thumb" && !CoupleSyncChannelSpec.isValidThumbnailImageMagic(bytes)) {
            throw SecurityException("Sync thumbnail blob has invalid image header magic")
        }
        if (normalizedTier == "voice" && !isValidSyncVoiceAudioBytes(bytes)) {
            throw SecurityException("Invalid voice audio magic header rejected")
        }
        synchronized(lockForSyncBlob(lockKey)) {
            val parent = targetFile.parentFile
            if (parent != null && !parent.exists()) {
                parent.mkdirs()
            }
            writeBytesAtomically(targetFile, bytes, preserveHealthyBackup = false)
        }
        evictSyncBlobsIfOverBudget(excludeCanonicalPath = targetFile.canonicalPath)
        mapOf(
            "ok" to true,
            "path" to targetFile.absolutePath,
            "bytes" to bytes.size,
        )
    }

    private fun handleReadSyncBlob(call: MethodCall): Map<String, Any?> = withGateShared {
        val blobHash = call.argument<String>("blobHash")
        val tier = call.argument<String>("tier")
        val (lockKey, targetFile) = resolveSafeSyncBlobFile(blobHash, tier)
        synchronized(lockForSyncBlob(lockKey)) {
            if (!targetFile.isFile || targetFile.length() <= 0L) {
                return@withGateShared mapOf(
                    "ok" to true,
                    "exists" to false,
                    "path" to targetFile.absolutePath,
                    "bytes" to null,
                )
            }
            if (targetFile.length() > CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong()) {
                throw IllegalStateException("Sync blob file exceeds 32MB safety limit")
            }
            val bytes = targetFile.readBytes()
            runCatching { targetFile.setLastModified(System.currentTimeMillis()) }
            mapOf(
                "ok" to true,
                "exists" to true,
                "path" to targetFile.absolutePath,
                "bytes" to bytes,
            )
        }
    }

    private fun handleResolveSyncBlobPath(call: MethodCall): Map<String, Any> = withGateShared {
        val blobHash = call.argument<String>("blobHash")
        val tier = call.argument<String>("tier")
        val (lockKey, targetFile) = resolveSafeSyncBlobFile(blobHash, tier)
        val exists = synchronized(lockForSyncBlob(lockKey)) {
            targetFile.isFile && targetFile.length() > 0L
        }
        mapOf(
            "ok" to true,
            "exists" to exists,
            "path" to targetFile.absolutePath,
        )
    }

    private fun handleEvictSyncBlob(call: MethodCall): Map<String, Any> = withGateShared {
        val blobHash = call.argument<String>("blobHash")
        val rawTier = call.argument<String>("tier")
        var deletedCount = 0
        if (!rawTier.isNullOrBlank()) {
            val (lockKey, targetFile) = resolveSafeSyncBlobFile(blobHash, rawTier)
            synchronized(lockForSyncBlob(lockKey)) {
                if (targetFile.isFile && targetFile.delete()) deletedCount++
            }
        } else {
            for (tier in CoupleSyncChannelSpec.ALLOWED_SYNC_BLOB_TIERS) {
                val (lockKey, targetFile) = resolveSafeSyncBlobFile(blobHash, tier)
                synchronized(lockForSyncBlob(lockKey)) {
                    if (targetFile.isFile && targetFile.delete()) deletedCount++
                }
            }
        }
        mapOf("ok" to true, "deletedFiles" to deletedCount)
    }

    private fun clearSyncBlobsDir(): Int {
        val rootDir = File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME)
        var deleted = 0
        synchronized(syncBlobEvictLock) {
            if (rootDir.exists()) {
                rootDir.walkBottomUp().forEach { f ->
                    if (f != rootDir) {
                        val wasFile = f.isFile
                        if (runCatching { f.delete() }.getOrDefault(false) && wasFile) {
                            deleted++
                        }
                    }
                }
            }
        }
        return deleted
    }

    private fun handleClearSyncBlobs(): Map<String, Any> = withGateShared {
        val deleted = clearSyncBlobsDir()
        mapOf("ok" to true, "deletedFiles" to deleted)
    }

    private fun evictSyncBlobsIfOverBudget(excludeCanonicalPath: String?) {
        synchronized(syncBlobEvictLock) {
            val rootDir = File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME)
            if (!rootDir.isDirectory) return
            val files = ArrayList<File>()
            var totalBytes = 0L
            val nowMs = System.currentTimeMillis()
            rootDir.walkTopDown().forEach { f ->
                if (!f.isFile) return@forEach
                if (f.name.endsWith(".tmp") && (nowMs - f.lastModified()) > 120_000L) {
                    runCatching { f.delete() }
                    return@forEach
                }
                if (f.name.endsWith(".bin")) {
                    files.add(f)
                    totalBytes += f.length().coerceAtLeast(0L)
                }
            }
            if (totalBytes <= CoupleSyncChannelSpec.MAX_SYNC_BLOBS_TOTAL_BYTES) return
            val targetBytes = (CoupleSyncChannelSpec.MAX_SYNC_BLOBS_TOTAL_BYTES / 100L) * 80L
            files.sortBy { it.lastModified() }
            for (f in files) {
                if (totalBytes <= targetBytes) break
                val canonical = runCatching { f.canonicalPath }.getOrNull()
                if (canonical != null && canonical == excludeCanonicalPath) continue
                val len = f.length().coerceAtLeast(0L)
                if (runCatching { f.delete() }.getOrDefault(false)) {
                    totalBytes = (totalBytes - len).coerceAtLeast(0L)
                }
            }
        }
    }

    private fun handleBuildSyncMediaBytes(call: MethodCall): Map<String, Any> = withGateShared {
        val rawPath = call.argument<String>("path")?.trim().orEmpty()
        val rawTier = call.argument<String>("tier")
        val tier = CoupleSyncChannelSpec.normalizeSyncBlobTierOrNull(rawTier)
            ?: throw SecurityException("Disallowed sync media tier rejected")
        val maxEdge = (call.argument<Number>("maxEdge")?.toInt()
            ?: CoupleSyncChannelSpec.DEFAULT_SYNC_THUMB_MAX_EDGE).coerceIn(64, 2048)
        val quality = (call.argument<Number>("quality")?.toInt()
            ?: CoupleSyncChannelSpec.DEFAULT_SYNC_THUMB_QUALITY).coerceIn(30, 100)

        // 契约 4：彻底收窄白名单至显式公开媒体子目录，封死对密钥种子/状态JSON/暗室暂存/备份目录的任意直读
        val allowedRoots = if (tier == "voice") allowedPublicVoiceRoots() else allowedPublicPhotoRoots()
        val sourceCanonicalRaw = runCatching { File(rawPath).canonicalPath }.getOrNull()
        val sourceCanonicalForCheck = sourceCanonicalRaw?.replace(File.separatorChar, '/')
        if (sourceCanonicalRaw == null ||
            sourceCanonicalForCheck == null ||
            !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(rawPath) ||
            !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(sourceCanonicalForCheck, allowedRoots)
        ) {
            throw SecurityException("Blocked vault, traversal, or out-of-sandbox path in buildSyncMediaBytes")
        }
        val sourceFile = File(sourceCanonicalRaw)
        if (!sourceFile.isFile || !sourceFile.canRead() || sourceFile.length() <= 0L) {
            throw IllegalArgumentException("Source media file is missing or unreadable")
        }

        if (tier == "thumb") {
            if (sourceFile.length() > CoupleSyncChannelSpec.MAX_SYNC_THUMB_SOURCE_BYTES) {
                throw IllegalArgumentException("Source image exceeds maximum size for thumbnail encoding")
            }
            val outBytes = encodeSyncThumbWebpBytes(sourceFile, maxEdge, quality)
                ?: throw IllegalStateException("Failed to decode or compress thumbnail WebP bytes")
            val sha256 = CoupleCryptoEngine.sha256Hex(outBytes)
            return@withGateShared mapOf(
                "ok" to true,
                "bytes" to outBytes,
                "sha256" to sha256,
                "mimeType" to "image/webp",
                "sizeBytes" to outBytes.size,
            )
        }

        if (!CoupleSyncChannelSpec.isAllowedRawSyncMediaFileName(sourceFile.name, tier)) {
            throw SecurityException("Blocked disallowed raw sync media file type")
        }
        if (sourceFile.length() > CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong()) {
            throw IllegalArgumentException(
                "Sync media file exceeds ${CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES} bytes limit",
            )
        }
        val outBytes = sourceFile.readBytes()
        val sha256 = CoupleCryptoEngine.sha256Hex(outBytes)
        val header = if (outBytes.size > 16) outBytes.copyOf(16) else outBytes
        val mimeType = CoupleSyncChannelSpec.inferSyncMediaMimeType(tier, sourceFile.name, header)
        mapOf(
            "ok" to true,
            "bytes" to outBytes,
            "sha256" to sha256,
            "mimeType" to mimeType,
            "sizeBytes" to outBytes.size,
        )
    }

    private fun encodeSyncThumbWebpBytes(sourceFile: File, maxEdge: Int, quality: Int): ByteArray? {
        var decoded: Bitmap? = null
        var transformed: Bitmap? = null
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(sourceFile.absolutePath, bounds)
            val rawW = bounds.outWidth
            val rawH = bounds.outHeight
            if (rawW <= 0 || rawH <= 0) return null
            if (rawW.toLong() * rawH.toLong() > CoupleSyncChannelSpec.MAX_SYNC_THUMB_TOTAL_PIXELS) {
                return null
            }

            val sampleSize = ThumbPyramidSpec.computeInSampleSize(rawW, rawH, maxEdge)
            decoded = BitmapFactory.decodeFile(
                sourceFile.absolutePath,
                BitmapFactory.Options().apply {
                    inSampleSize = sampleSize
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                },
            ) ?: return null

            val orientation = try {
                ExifInterface(sourceFile.absolutePath).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
            } catch (_: Throwable) {
                ExifInterface.ORIENTATION_NORMAL
            }
            transformed = transformSyncThumbBitmap(decoded, orientation, maxEdge)
            if (transformed !== decoded) {
                decoded.recycle()
                decoded = null
            }

            val compressFormat = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Bitmap.CompressFormat.WEBP_LOSSY
            } else {
                @Suppress("DEPRECATION")
                Bitmap.CompressFormat.WEBP
            }
            val baos = ByteArrayOutputStream(16 * 1024)
            if (!transformed.compress(compressFormat, quality, baos)) {
                return null
            }
            baos.toByteArray()
        } catch (_: Throwable) {
            null
        } finally {
            runCatching { transformed?.recycle() }
            runCatching { decoded?.recycle() }
        }
    }

    private fun transformSyncThumbBitmap(source: Bitmap, orientation: Int, maxEdge: Int): Bitmap {
        val matrix = Matrix()
        var rotatedQuarterTurn = false
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> {
                matrix.postRotate(90f)
                rotatedQuarterTurn = true
            }
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> {
                matrix.postRotate(270f)
                rotatedQuarterTurn = true
            }
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.postScale(-1f, 1f)
                rotatedQuarterTurn = true
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.postScale(-1f, 1f)
                rotatedQuarterTurn = true
            }
        }
        val orientedW = if (rotatedQuarterTurn) source.height else source.width
        val orientedH = if (rotatedQuarterTurn) source.width else source.height
        val (scaledW, scaledH) = ThumbPyramidSpec.computeScaledDimensions(orientedW, orientedH, maxEdge)
        val scaleX = scaledW.toFloat() / orientedW.coerceAtLeast(1).toFloat()
        val scaleY = scaledH.toFloat() / orientedH.coerceAtLeast(1).toFloat()
        val finalScale = minOf(scaleX, scaleY)
        if (finalScale < 0.999f) {
            matrix.postScale(finalScale, finalScale)
        }
        return if (matrix.isIdentity) {
            source
        } else {
            Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
        }
    }

    private fun writeBytesAtomically(
        targetFile: File,
        bytes: ByteArray,
        preserveHealthyBackup: Boolean = false,
    ) {
        val parent = targetFile.parentFile ?: appContext.filesDir
        val tmpFile = File(parent, "${targetFile.name}.${tempFileSeq.incrementAndGet()}.${System.nanoTime()}.tmp")
        val backupFile = File(parent, "${targetFile.name}.bak")
        var committed = false
        var movedBackup = false
        try {
            FileOutputStream(tmpFile).use { out ->
                out.write(bytes)
                out.flush()
                runCatching { out.fd.sync() }
            }
            if (preserveHealthyBackup && targetFile.isFile && targetFile.length() > 0L) {
                movedBackup = renameAtomically(targetFile, backupFile)
                if (!movedBackup) {
                    movedBackup = runCatching {
                        if (backupFile.exists()) backupFile.delete()
                        targetFile.renameTo(backupFile)
                    }.getOrDefault(false)
                }
            }
            val replaced = renameAtomically(tmpFile, targetFile)
            if (!replaced) {
                throw IOException("Failed to atomically commit ${targetFile.name}")
            }
            committed = true
            // preserveHealthyBackup == true 时保留 .bak 供崩溃容灾回退，不删 .bak
        } catch (t: Throwable) {
            if (movedBackup && !targetFile.exists() && backupFile.exists()) {
                runCatching { renameAtomically(backupFile, targetFile) }
            }
            throw t
        } finally {
            if (!committed) {
                runCatching { tmpFile.delete() }
            }
        }
    }

    // =========================================================================
    // 5. WebDAV 异地零知识加密同步方法实现
    // =========================================================================

    private fun handleSaveWebDavConfig(call: MethodCall): Map<String, Any> {
        val endpointUrl = call.argument<String>("endpointUrl")
            ?: throw IllegalArgumentException("Missing endpointUrl")
        val rootFolder = call.argument<String>("rootFolder") ?: WebDavSyncSpec.DEFAULT_ROOT_FOLDER
        val username = call.argument<String>("username")
            ?: throw IllegalArgumentException("Missing username")
        val password = call.argument<String>("password")
            ?: throw IllegalArgumentException("Missing password")
        val presetId = call.argument<String>("presetId")
            ?: WebDavSyncSpec.WebDavPresetId.CUSTOM.wireValue
        val allowPrivateLanHttps = call.argument<Boolean>("allowPrivateLanHttps") ?: false

        webDavController.saveConfig(
            endpointUrl = endpointUrl,
            rootFolder = rootFolder,
            username = username,
            password = password,
            presetId = presetId,
            allowPrivateLanHttps = allowPrivateLanHttps,
        )
        return mapOf("ok" to true)
    }

    private fun handleWebDavEnsureDirs(call: MethodCall): Map<String, Any?> {
        val memberId = call.argument<String>("memberId")?.trim().orEmpty()
        val res = webDavController.ensureRemoteDirectories(memberId)
        return mapOf(
            "ok" to res.ok,
            "statusCode" to res.statusCode,
            "errorMessage" to res.errorMessage,
            "sentBytes" to res.sentBytes,
            "receivedBytes" to res.receivedBytes,
            "bytesSent" to res.sentBytes,
            "bytesReceived" to res.receivedBytes,
        )
    }

    private fun handleTestWebDavConnection(call: MethodCall): Map<String, Any?> {
        val ensureDirs = call.argument<Boolean>("ensureDirs") ?: false
        val memberId = call.argument<String>("memberId")?.trim().orEmpty()
        if (ensureDirs && memberId.isNotEmpty()) {
            val ensured = webDavController.ensureRemoteDirectories(memberId)
            return mapOf(
                "ok" to ensured.ok,
                "statusCode" to ensured.statusCode,
                "errorMessage" to ensured.errorMessage,
                "sentBytes" to ensured.sentBytes,
                "receivedBytes" to ensured.receivedBytes,
                "bytesSent" to ensured.sentBytes,
                "bytesReceived" to ensured.receivedBytes,
            )
        }
        val res = webDavController.testConnection()
        return mapOf(
            "ok" to res.ok,
            "statusCode" to res.statusCode,
            "errorMessage" to res.errorMessage,
            "sentBytes" to res.sentBytes,
            "receivedBytes" to res.receivedBytes,
            "bytesSent" to res.sentBytes,
            "bytesReceived" to res.receivedBytes,
        )
    }

    private fun handleWebDavListOps(call: MethodCall): Map<String, Any?> {
        val kind = call.argument<String>("kind")?.trim()?.lowercase(Locale.US) ?: "ops"
        if (kind == "blobs" || kind == "blob") {
            val res = webDavController.listBlobs()
            val entries = (res.data ?: emptyList()).map { entry ->
                mapOf(
                    "href" to entry.href,
                    "decodedPath" to entry.decodedPath,
                    "name" to entry.normalizedName,
                    "isCollection" to entry.isCollection,
                    "contentLength" to entry.contentLength,
                    "etag" to entry.etag,
                    "lastModified" to entry.lastModified,
                )
            }
            return mapOf(
                "ok" to res.ok,
                "statusCode" to res.statusCode,
                "entries" to entries,
                "errorMessage" to res.errorMessage,
                "sentBytes" to res.sentBytes,
                "receivedBytes" to res.receivedBytes,
                "bytesSent" to res.sentBytes,
                "bytesReceived" to res.receivedBytes,
            )
        }

        val memberId = call.argument<String>("memberId")?.trim().orEmpty()
        val selfMemberId = call.argument<String>("selfMemberId")?.trim().orEmpty()
        val partnerMemberId = call.argument<String>("partnerMemberId")?.trim().orEmpty()
        val includeSelfMember = call.argument<Boolean>("includeSelfMember") ?: true
        val targetMembers = CoupleSyncChannelSpec.resolveWebDavOpListTargetMembers(
            memberId = memberId,
            selfMemberId = selfMemberId,
            partnerMemberId = partnerMemberId,
            includeSelfMember = includeSelfMember,
        )
        if (targetMembers.isEmpty()) {
            throw IllegalArgumentException("Missing memberId / selfMemberId / partnerMemberId for webDavListOps")
        }

        var totalSent = 0L
        var totalRecv = 0L
        var lastStatus = 200
        var firstHardError: String? = null
        var firstHardStatus: Int? = null
        val failedMembers = ArrayList<String>()
        var anyOk = false
        val seenRelativePaths = HashSet<String>()
        val mergedEntries = ArrayList<Map<String, Any?>>()
        val observedMemberDirs = LinkedHashSet<String>()

        // 契约 B：枚举远端 ops/ 根目录真实成员子目录，支撑 Dart 侧 1v1 防第 3 成员审计（THIRD_PARTY_MEMBER_DETECTED）
        val opsDirsRes = webDavController.listOpsMemberDirectories()
        totalSent += opsDirsRes.sentBytes
        totalRecv += opsDirsRes.receivedBytes
        if (opsDirsRes.ok && opsDirsRes.data != null) {
            observedMemberDirs.addAll(opsDirsRes.data)
        }

        for (target in targetMembers) {
            val res = webDavController.listOpLogs(target)
            totalSent += res.sentBytes
            totalRecv += res.receivedBytes
            lastStatus = res.statusCode
            if (res.ok) {
                anyOk = true
                observedMemberDirs.add(target)
                for (entry in res.data ?: emptyList()) {
                    val relativePath = "${WebDavSyncSpec.OPS_DIR}/$target/${entry.normalizedName}"
                    if (!seenRelativePaths.add(relativePath)) continue
                    val cursor = entry.normalizedName.removeSuffix(WebDavSyncSpec.ENC_EXTENSION)
                    mergedEntries.add(
                        mapOf(
                            "memberId" to target,
                            "cursor" to cursor,
                            "relativePath" to relativePath,
                            "href" to entry.href,
                            "decodedPath" to entry.decodedPath,
                            "name" to entry.normalizedName,
                            "isCollection" to entry.isCollection,
                            "contentLength" to entry.contentLength,
                            "etag" to entry.etag,
                            "lastModified" to entry.lastModified,
                        ),
                    )
                }
            } else if (res.statusCode == 404) {
                // 对端尚未建目录返回 404 视为该成员目录为空，不误判为硬故障
                anyOk = true
            } else {
                failedMembers.add(target)
                if (firstHardError == null) {
                    firstHardError = res.errorMessage ?: "WebDAV PROPFIND failed for $target (HTTP ${res.statusCode})"
                    firstHardStatus = res.statusCode
                }
            }
        }
        val overallOk = failedMembers.isEmpty() && anyOk
        return mapOf(
            "ok" to overallOk,
            "statusCode" to (firstHardStatus ?: lastStatus),
            "entries" to mergedEntries,
            "memberDirectories" to observedMemberDirs.toList(),
            "listedMembers" to targetMembers,
            "failedMembers" to failedMembers,
            "errorMessage" to if (overallOk) null else firstHardError,
            "sentBytes" to totalSent,
            "receivedBytes" to totalRecv,
            "bytesSent" to totalSent,
            "bytesReceived" to totalRecv,
        )
    }

    private fun handleWebDavPutEncrypted(call: MethodCall): Map<String, Any?> {
        val inferredBlob = call.method == "webdavPutBlob"
        val relPath = call.argument<String>("relativePath")?.trim().orEmpty()
        val kind = call.argument<String>("kind")?.trim()?.lowercase(Locale.US)
            ?: when {
                inferredBlob || relPath.startsWith("${WebDavSyncSpec.BLOBS_DIR}/") -> "blob"
                else -> "op"
            }
        val payload = optionalBytesArg(call, "encryptedBytes", "encryptedBytesBase64")
            ?: optionalBytesArg(call, "bytes", "bytesBase64")
            ?: requireBytesArg(call, "payload", "payloadBase64")
        val ensureDirs = call.argument<Boolean>("ensureDirs") ?: false

        val res = if (kind == "blob" || kind == "blobs") {
            val parsedRel = CoupleSyncChannelSpec.parseWebDavBlobRelativePath(relPath)
            val rawSha = call.argument<String>("sha256")?.trim()?.takeIf { it.isNotEmpty() }
                ?: parsedRel?.first
                ?: relPath.removePrefix("${WebDavSyncSpec.BLOBS_DIR}/").removeSuffix(WebDavSyncSpec.ENC_EXTENSION)
            val effectiveTier = call.argument<String>("tier")?.trim()?.takeIf { it.isNotEmpty() }
                ?: parsedRel?.second
            val slotSha = CoupleSyncChannelSpec.resolveWebDavBlobStorageSlotSha(rawSha, effectiveTier)
            if (ensureDirs) {
                webDavController.mkcol("${WebDavSyncSpec.BLOBS_DIR}/")
            }
            webDavController.putBlob(slotSha, payload)
        } else {
            val (memberId, cursor) = resolveOpMemberAndCursor(call, relPath)
            if (ensureDirs) {
                webDavController.ensureRemoteDirectories(memberId)
            }
            webDavController.putOpLog(memberId, cursor, payload)
        }
        return mapOf(
            "ok" to res.ok,
            "statusCode" to res.statusCode,
            "errorMessage" to res.errorMessage,
            "sentBytes" to res.sentBytes,
            "receivedBytes" to res.receivedBytes,
            "bytesSent" to res.sentBytes,
            "bytesReceived" to res.receivedBytes,
        )
    }

    private fun handleWebDavGetEncrypted(call: MethodCall): Map<String, Any?> {
        val inferredBlob = call.method == "webdavGetBlob"
        val relPath = call.argument<String>("relativePath")?.trim().orEmpty()
        val kind = call.argument<String>("kind")?.trim()?.lowercase(Locale.US)
            ?: when {
                inferredBlob || relPath.startsWith("${WebDavSyncSpec.BLOBS_DIR}/") -> "blob"
                else -> "op"
            }
        val res = if (kind == "blob" || kind == "blobs") {
            val parsedRel = CoupleSyncChannelSpec.parseWebDavBlobRelativePath(relPath)
            val rawSha = call.argument<String>("sha256")?.trim()?.takeIf { it.isNotEmpty() }
                ?: parsedRel?.first
                ?: relPath.removePrefix("${WebDavSyncSpec.BLOBS_DIR}/").removeSuffix(WebDavSyncSpec.ENC_EXTENSION)
            val effectiveTier = call.argument<String>("tier")?.trim()?.takeIf { it.isNotEmpty() }
                ?: parsedRel?.second
            val slotSha = CoupleSyncChannelSpec.resolveWebDavBlobStorageSlotSha(rawSha, effectiveTier)
            val primary = webDavController.getBlob(slotSha)
            if (!primary.ok && primary.statusCode == 404 && slotSha != rawSha.lowercase(Locale.US)) {
                val canonicalRaw = CoupleCryptoEngine.deriveLogicalBlobSha256(rawSha)
                val fallback = webDavController.getBlob(canonicalRaw)
                if (fallback.ok) fallback else primary
            } else {
                primary
            }
        } else {
            val (memberId, cursor) = resolveOpMemberAndCursor(call, relPath)
            webDavController.getOpLog(memberId, cursor)
        }
        val bytes = res.data
        // 契约 5：仅返回单份 encryptedBytes，彻底消除 bytes + encryptedBytes + bytesBase64 三倍拷贝 OOM
        return mapOf(
            "ok" to res.ok,
            "statusCode" to res.statusCode,
            "encryptedBytes" to bytes,
            "errorMessage" to res.errorMessage,
            "sentBytes" to res.sentBytes,
            "receivedBytes" to res.receivedBytes,
            "bytesSent" to res.sentBytes,
            "bytesReceived" to res.receivedBytes,
        )
    }

    private fun resolveOpMemberAndCursor(call: MethodCall, relPath: String): Pair<String, String> {
        var memberId = call.argument<String>("memberId")?.trim().orEmpty()
        var cursor = call.argument<String>("cursor")?.trim().orEmpty()
        if ((memberId.isEmpty() || cursor.isEmpty()) && relPath.isNotEmpty()) {
            if (!WebDavSyncSpec.isSafeRelativeSyncPath(relPath)) {
                throw SecurityException("Blocked unsafe WebDAV relativePath")
            }
            val parts = relPath.split('/')
            if (parts.size == 3 && parts[0] == WebDavSyncSpec.OPS_DIR) {
                if (memberId.isEmpty()) memberId = parts[1]
                if (cursor.isEmpty()) cursor = parts[2].removeSuffix(WebDavSyncSpec.ENC_EXTENSION)
            }
        }
        return memberId to cursor
    }

    private fun handleWebDavDelete(call: MethodCall): Map<String, Any?> {
        val rawRelPath = call.argument<String>("relativePath")?.trim().orEmpty()
        val parsedBlobRel = if (rawRelPath.isNotEmpty()) {
            CoupleSyncChannelSpec.parseWebDavBlobRelativePath(rawRelPath)
        } else {
            null
        }
        val relativePath = when {
            parsedBlobRel != null -> {
                val effectiveTier = call.argument<String>("tier")?.trim()?.takeIf { it.isNotEmpty() }
                    ?: parsedBlobRel.second
                val slotSha = CoupleSyncChannelSpec.resolveWebDavBlobStorageSlotSha(
                    parsedBlobRel.first,
                    effectiveTier,
                )
                WebDavSyncSpec.buildBlobRelativePath(slotSha)
            }
            rawRelPath.isNotEmpty() -> rawRelPath
            else -> {
                val kind = call.argument<String>("kind")?.trim()?.lowercase(Locale.US) ?: "op"
                if (kind == "blob" || kind == "blobs") {
                    val slotSha = CoupleSyncChannelSpec.resolveWebDavBlobStorageSlotSha(
                        call.argument<String>("sha256")?.trim().orEmpty(),
                        call.argument<String>("tier"),
                    )
                    WebDavSyncSpec.buildBlobRelativePath(slotSha)
                } else {
                    WebDavSyncSpec.buildOpLogRelativePath(
                        call.argument<String>("memberId")?.trim().orEmpty(),
                        call.argument<String>("cursor")?.trim().orEmpty(),
                    )
                }
            }
        }
        val res = webDavController.deleteResource(relativePath)
        return mapOf(
            "ok" to res.ok,
            "statusCode" to res.statusCode,
            "errorMessage" to res.errorMessage,
            "sentBytes" to res.sentBytes,
            "receivedBytes" to res.receivedBytes,
            "bytesSent" to res.sentBytes,
            "bytesReceived" to res.receivedBytes,
        )
    }

    private fun handleClearWebDavConfig(): Map<String, Any> {
        if (webDavInitialized.get()) {
            webDavController.clearConfig()
        } else {
            runCatching {
                appContext.getSharedPreferences("withyou_webdav_secure_prefs", Context.MODE_PRIVATE)
                    .edit()
                    .clear()
                    .commit()
            }
            wipeSeedVariants(appContext.filesDir, ".withyou_webdav_seed.bin")
            deleteKeystoreAliasSafe(WEBDAV_KEYSTORE_ALIAS)
        }
        return mapOf("ok" to true)
    }

    private fun wipeSeedVariants(dir: File, baseName: String) {
        wipeFileSafe(File(dir, baseName))
        wipeFileSafe(File(dir, "$baseName.bak"))
        wipeFileSafe(File(dir, "$baseName.tmp"))
        dir.listFiles()?.forEach { child ->
            if (child.isFile && child.name.startsWith("$baseName.") && child.name.endsWith(".tmp")) {
                wipeFileSafe(child)
            }
        }
    }

    private fun wipeFileSafe(file: File) {
        runCatching {
            if (file.isFile) {
                val len = file.length()
                if (len > 0L) {
                    runCatching {
                        RandomAccessFile(file, "rw").use { raf ->
                            val buf = ByteArray(4096)
                            var remaining = len
                            raf.seek(0L)
                            while (remaining > 0L) {
                                val chunk = minOf(remaining, buf.size.toLong()).toInt()
                                raf.write(buf, 0, chunk)
                                remaining -= chunk.toLong()
                            }
                            runCatching { raf.fd.sync() }
                        }
                    }
                }
                file.delete()
            }
        }
    }

    private fun deleteKeystoreAliasSafe(alias: String = KEYSTORE_ALIAS) {
        runCatching {
            val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
            ks.load(null)
            if (ks.containsAlias(alias)) {
                ks.deleteEntry(alias)
            }
        }
    }

    // =========================================================================
    // 内部通用封装：异步派发、流量记账、Keystore 主密钥包装与参数提取
    // =========================================================================

    private fun handleTransportTraffic(transportKind: String, sent: Long, received: Long) {
        if (sent <= 0L && received <= 0L) return
        val nowMs = System.currentTimeMillis()
        if (!disposed.get()) {
            runCatching {
                dbExecutor.execute {
                    if (!disposed.get()) {
                        runCatching {
                            withGateShared {
                                relationalDb.recordTraffic(transportKind, sent, received, nowMs)
                            }
                        }
                    }
                }
            }
        }
        emitEvent(
            mapOf(
                "type" to if (transportKind == "lan") "lan_traffic" else "traffic",
                "transportKind" to transportKind,
                "category" to "op_log",
                "bytesSent" to sent,
                "bytesReceived" to received,
                "sentBytes" to sent,
                "receivedBytes" to received,
                "recordedAtMs" to nowMs,
            ),
        )
    }

    private fun tryReserveInflightEventBytes(bytes: Long): Boolean {
        if (bytes <= 0L) return true
        while (true) {
            val cur = inflightEventBytes.get()
            if (cur + bytes > MAX_INFLIGHT_EVENT_BYTES) return false
            if (inflightEventBytes.compareAndSet(cur, cur + bytes)) return true
        }
    }

    private fun releaseInflightEventBytes(bytes: Long) {
        if (bytes <= 0L) return
        inflightEventBytes.updateAndGet { cur -> (cur - bytes).coerceAtLeast(0L) }
    }

    private fun isOnMainLooperSafe(): Boolean = runCatching {
        val myLooper = Looper::class.java.getMethod("myLooper").invoke(null)
        myLooper != null && myLooper === Looper.getMainLooper()
    }.getOrDefault(false)

    /**
     * P1-NET-03: 对大载荷 `lan_frame` 在后台读线程施加最高 200ms 的有界反向流控等待，
     * 既严守 `MAX_INFLIGHT_EVENT_BYTES`（32 MiB）OOM 红线，又避免高速连发大图分片被静默丢帧；
     * 主线程调用绝不 sleep，立判即返。
     */
    private fun tryReserveInflightEventBytesWithBackpressure(bytes: Long): Boolean {
        if (bytes <= 0L) return true
        if (tryReserveInflightEventBytes(bytes)) return true
        if (bytes > MAX_INFLIGHT_EVENT_BYTES || isOnMainLooperSafe()) return false
        val deadlineNanos = System.nanoTime() + EVENT_BACKPRESSURE_WAIT_MAX_MS * 1_000_000L
        while (!disposed.get() && System.nanoTime() < deadlineNanos) {
            try {
                Thread.sleep(EVENT_BACKPRESSURE_POLL_SLICE_MS)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return false
            }
            if (tryReserveInflightEventBytes(bytes)) return true
        }
        return false
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        val snapshotSink: EventChannel.EventSink
        val snapshotToken: Long
        synchronized(eventSinkLock) {
            snapshotSink = eventSink ?: return
            snapshotToken = activeEventToken
        }
        // R1-S-04 + P1-NET-03: 对 EventChannel 大载荷帧施加 32 MiB 在途字节背压上限 + 后台线程最高 200ms 反向流控等待；
        // 小型控制事件（解绑/连断/鉴权诊断状态通知）不受数据帧背压丢弃。
        val reservedBytes = (payload["payloadBytes"] as? ByteArray)?.size?.toLong() ?: 0L
        if (reservedBytes > 0L && !tryReserveInflightEventBytesWithBackpressure(reservedBytes)) {
            val dropped = droppedBackpressureEvents.incrementAndGet()
            if (dropped == 1L || dropped % 16L == 0L) {
                Log.w(TAG, "Dropped LAN frame event due to 32MiB EventChannel backpressure (dropped=$dropped)")
            }
            return
        }
        val posted = mainHandler.post {
            try {
                if (disposed.get()) return@post
                val stillValid = synchronized(eventSinkLock) {
                    eventSink === snapshotSink && activeEventToken == snapshotToken
                }
                if (stillValid) {
                    runCatching { snapshotSink.success(payload) }
                }
            } finally {
                releaseInflightEventBytes(reservedBytes)
            }
        }
        if (!posted) {
            releaseInflightEventBytes(reservedBytes)
        }
    }

    private fun runAsync(
        executor: ExecutorService,
        result: MethodChannel.Result,
        block: () -> Any?,
    ) {
        if (disposed.get()) {
            replyError(result, "DISPOSED", "CoupleSyncChannelController has been disposed")
            return
        }
        try {
            executor.execute {
                try {
                    val value = block()
                    mainHandler.post {
                        runCatching { result.success(value) }
                    }
                } catch (locked: ExclusiveBindingLockedException) {
                    Log.w(TAG, "Exclusive binding lock rejected call: ${locked.message}")
                    replyError(result, "EXCLUSIVE_BINDING_LOCKED", locked.message ?: "Exclusive binding lock active")
                } catch (skew: LanSyncServerController.ClockSkewAuthException) {
                    Log.w(TAG, "LAN handshake rejected by CLOCK_SKEW on ${skew.host}:${skew.port}")
                    val details = LinkedHashMap<String, Any?>()
                    details["authError"] = skew.authError
                    if (skew.serverTsMs != null) {
                        details["serverTsMs"] = skew.serverTsMs
                    }
                    details["localTsMs"] = skew.localTsMs
                    details["host"] = skew.host
                    details["port"] = skew.port
                    replyError(
                        result,
                        "SECURITY_BLOCKED",
                        skew.message ?: "LAN handshake rejected due to CLOCK_SKEW",
                        details,
                    )
                } catch (sec: SecurityException) {
                    Log.w(TAG, "Security rejection: ${sec.message}")
                    replyError(result, "SECURITY_BLOCKED", sec.message ?: "Blocked by sync security guard")
                } catch (arg: IllegalArgumentException) {
                    replyError(result, "INVALID_ARGUMENT", arg.message ?: "Invalid argument")
                } catch (t: Throwable) {
                    if (t is CodedError && t.errorCode == ErrorClassifier.CODE_RESTORE_IN_PROGRESS) {
                        replyError(result, ErrorClassifier.CODE_RESTORE_IN_PROGRESS, t.message ?: "Storage frozen")
                    } else {
                        val safeMsg = WebDavSyncSpec.redactForLog("${t.javaClass.simpleName}: ${t.message.orEmpty()}")
                        Log.w(TAG, "CoupleSync call failed: $safeMsg")
                        replyError(result, "SYNC_NATIVE_ERROR", safeMsg)
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            replyError(result, "DISPOSED", "CoupleSyncChannelController executor rejected task")
        }
    }

    private fun replyError(
        result: MethodChannel.Result,
        code: String,
        message: String,
        details: Any? = null,
    ) {
        mainHandler.post {
            runCatching { result.error(code, message, details) }
        }
    }

    private fun requireBytesArg(call: MethodCall, rawKey: String, base64Key: String): ByteArray =
        optionalBytesArg(call, rawKey, base64Key)
            ?: throw IllegalArgumentException("Missing byte argument: $rawKey / $base64Key")

    private fun optionalBytesArg(call: MethodCall, rawKey: String, base64Key: String): ByteArray? {
        val raw = call.argument<Any>(rawKey)
        when (raw) {
            is ByteArray -> return raw.copyOf()
            is String -> if (raw.isNotEmpty()) {
                return decodeFlexibleBase64OrNull(raw)
                    ?: throw IllegalArgumentException("Malformed base64 for $rawKey")
            }
        }
        val b64 = call.argument<String>(base64Key)
        if (!b64.isNullOrEmpty()) {
            return decodeFlexibleBase64OrNull(b64)
                ?: throw IllegalArgumentException("Malformed base64 for $base64Key")
        }
        return null
    }

    private fun decodeFlexibleBase64OrNull(raw: String): ByteArray? =
        CoupleSyncChannelSpec.decodeFlexibleBase64OrNull(raw)

    private data class WrappedSecret(
        val mode: String,
        val saltBase64: String,
        val ivBase64: String,
        val ciphertextBase64: String,
    )

    private fun spaceKeyPref(spaceId: String, suffix: String): String = "sk_${spaceId}_$suffix"

    /**
     * 必须在持有 `keyStoreLock` 内调用：
     * - 记录持久化后端模式（`keystore` vs `fallback`），已绑定 Keystore 后遇瞬态异常直接抛错绝不静默降级至明文种子；
     * - 仅在无 AndroidKeyStore Provider（如纯 JVM 单测或极端无 Keystore ROM）时使用受控 PBKDF2 降级模式。
     */
    private fun wrapSecretBytesLocked(plainBytes: ByteArray): WrappedSecret {
        val pinnedBackend = keyPrefs.getString(WRAP_BACKEND_PIN_PREF, null)
        val hasKeystoreProvider = runCatching {
            KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
            true
        }.getOrDefault(false)

        if (pinnedBackend == WRAP_MODE_KEYSTORE_GCM || (pinnedBackend == null && hasKeystoreProvider)) {
            val ksResult = runCatching {
                val key = getOrCreateMasterWrapKeyLocked()
                val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                cipher.init(Cipher.ENCRYPT_MODE, key)
                val iv = cipher.iv
                val ct = cipher.doFinal(plainBytes)
                WrappedSecret(
                    mode = WRAP_MODE_KEYSTORE_GCM,
                    saltBase64 = "",
                    ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
                    ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
                )
            }
            if (ksResult.isSuccess) {
                if (pinnedBackend == null) {
                    keyPrefs.edit().putString(WRAP_BACKEND_PIN_PREF, WRAP_MODE_KEYSTORE_GCM).commit()
                }
                return ksResult.getOrThrow()
            }
            if (pinnedBackend == WRAP_MODE_KEYSTORE_GCM) {
                throw IllegalStateException(
                    "AndroidKeyStore transient failure while Keystore backend is pinned; refusing silent fallback",
                    ksResult.exceptionOrNull(),
                )
            }
        }

        val salt = ByteArray(16).also { secureRandom.nextBytes(it) }
        val iv = ByteArray(12).also { secureRandom.nextBytes(it) }
        val keyBytes = deriveFallbackKeyLocked(salt)
        return try {
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
            val ct = cipher.doFinal(plainBytes)
            if (pinnedBackend == null) {
                keyPrefs.edit().putString(WRAP_BACKEND_PIN_PREF, WRAP_MODE_FALLBACK_PBKDF2).commit()
            }
            WrappedSecret(
                mode = WRAP_MODE_FALLBACK_PBKDF2,
                saltBase64 = CoupleCryptoEngine.encodeBase64(salt),
                ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
                ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
            )
        } finally {
            Arrays.fill(keyBytes, 0.toByte())
        }
    }

    private fun unwrapSecretBytesLocked(wrapped: WrappedSecret): ByteArray? {
        val iv = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ivBase64) ?: return null
        val ct = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ciphertextBase64) ?: return null
        return when (wrapped.mode) {
            WRAP_MODE_KEYSTORE_GCM -> runCatching {
                // 解包绝不调用 getOrCreate，避免别名丢失时静默生成新随机 Key 永久破坏状态诊断
                val key = getExistingMasterWrapKeyLocked() ?: return@runCatching null
                val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
                cipher.doFinal(ct)
            }.getOrNull()

            WRAP_MODE_FALLBACK_PBKDF2 -> runCatching {
                val salt = CoupleCryptoEngine.decodeBase64OrNull(wrapped.saltBase64) ?: return null
                val keyBytes = deriveFallbackKeyLocked(salt)
                try {
                    val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                    cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
                    cipher.doFinal(ct)
                } finally {
                    Arrays.fill(keyBytes, 0.toByte())
                }
            }.getOrNull()

            else -> null
        }
    }

    private fun getExistingMasterWrapKeyLocked(): SecretKey? {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
        ks.load(null)
        return ks.getKey(KEYSTORE_ALIAS, null) as? SecretKey
    }

    private fun getOrCreateMasterWrapKeyLocked(): SecretKey {
        getExistingMasterWrapKeyLocked()?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE_PROVIDER)
        val spec = KeyGenParameterSpec.Builder(
            KEYSTORE_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setKeySize(256)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .build()
        gen.init(spec)
        return gen.generateKey()
    }

    private fun deriveFallbackKeyLocked(salt: ByteArray): ByteArray {
        val seed = getOrCreateFallbackSeedLocked()
        val chars = CoupleCryptoEngine.encodeBase64(seed).toCharArray()
        return try {
            val spec = PBEKeySpec(chars, salt, FALLBACK_PBKDF2_ITERATIONS, 256)
            SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        } finally {
            Arrays.fill(seed, 0.toByte())
            Arrays.fill(chars, '\u0000')
        }
    }

    private fun getOrCreateFallbackSeedLocked(): ByteArray {
        val dir = appContext.filesDir
        val file = File(dir, FALLBACK_SEED_FILE)
        if (file.isFile && file.length() == 32L) {
            val existing = runCatching { file.readBytes() }.getOrNull()
            if (existing != null && existing.size == 32) {
                inMemoryFallbackSeed = existing.copyOf()
                return existing
            }
        }
        val cached = inMemoryFallbackSeed
        if (cached != null && cached.size == 32) return cached.copyOf()
        val fresh = ByteArray(32).also { secureRandom.nextBytes(it) }
        inMemoryFallbackSeed = fresh.copyOf()
        runCatching {
            if (!dir.exists()) dir.mkdirs()
            writeBytesAtomically(file, fresh, preserveHealthyBackup = false)
        }
        return fresh
    }

    /**
     * P0-NET-01: 必须在持有 `tombstoneWrapLock` 内调用，专用于包装离线 410 墓碑 `unbindKey`：
     * 使用独立的 `TOMBSTONE_KEYSTORE_ALIAS` 与 `.withyou_tombstone_seed.bin`，与空间主密钥存储 100% 物理隔离。
     */
    private fun wrapTombstoneProofBytesLocked(plainBytes: ByteArray): WrappedSecret {
        val pinnedBackend = synchronized(tombstoneLock) {
            tombstonePrefs.getString(TOMBSTONE_WRAP_BACKEND_PIN_PREF, null)
        }
        val hasKeystoreProvider = runCatching {
            KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
            true
        }.getOrDefault(false)

        if (pinnedBackend == TOMBSTONE_WRAP_MODE_KEYSTORE_GCM || (pinnedBackend == null && hasKeystoreProvider)) {
            val ksResult = runCatching {
                val key = getOrCreateKeystoreWrapKeyLocked(TOMBSTONE_KEYSTORE_ALIAS)
                val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                cipher.init(Cipher.ENCRYPT_MODE, key)
                val iv = cipher.iv
                val ct = cipher.doFinal(plainBytes)
                WrappedSecret(
                    mode = TOMBSTONE_WRAP_MODE_KEYSTORE_GCM,
                    saltBase64 = "",
                    ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
                    ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
                )
            }
            if (ksResult.isSuccess) {
                if (pinnedBackend == null) {
                    synchronized(tombstoneLock) {
                        tombstonePrefs.edit().putString(TOMBSTONE_WRAP_BACKEND_PIN_PREF, TOMBSTONE_WRAP_MODE_KEYSTORE_GCM).commit()
                    }
                }
                return ksResult.getOrThrow()
            }
            if (pinnedBackend == TOMBSTONE_WRAP_MODE_KEYSTORE_GCM) {
                throw IllegalStateException(
                    "AndroidKeyStore transient failure for tombstone wrap key; refusing silent fallback",
                    ksResult.exceptionOrNull(),
                )
            }
        }

        val salt = ByteArray(16).also { secureRandom.nextBytes(it) }
        val iv = ByteArray(12).also { secureRandom.nextBytes(it) }
        val keyBytes = deriveTombstoneFallbackKeyLocked(salt)
        return try {
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
            val ct = cipher.doFinal(plainBytes)
            if (pinnedBackend == null) {
                synchronized(tombstoneLock) {
                    tombstonePrefs.edit().putString(TOMBSTONE_WRAP_BACKEND_PIN_PREF, TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2).commit()
                }
            }
            WrappedSecret(
                mode = TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2,
                saltBase64 = CoupleCryptoEngine.encodeBase64(salt),
                ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
                ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
            )
        } finally {
            Arrays.fill(keyBytes, 0.toByte())
        }
    }

    private fun unwrapTombstoneProofBytesLocked(wrapped: WrappedSecret): ByteArray? {
        val iv = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ivBase64) ?: return null
        val ct = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ciphertextBase64) ?: return null
        return when (wrapped.mode) {
            TOMBSTONE_WRAP_MODE_KEYSTORE_GCM -> runCatching {
                val key = getExistingKeystoreWrapKeyLocked(TOMBSTONE_KEYSTORE_ALIAS) ?: return@runCatching null
                val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
                cipher.doFinal(ct)
            }.getOrNull()

            TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2 -> runCatching {
                val salt = CoupleCryptoEngine.decodeBase64OrNull(wrapped.saltBase64) ?: return null
                val keyBytes = deriveTombstoneFallbackKeyLocked(salt)
                try {
                    val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                    cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
                    cipher.doFinal(ct)
                } finally {
                    Arrays.fill(keyBytes, 0.toByte())
                }
            }.getOrNull()

            else -> null
        }
    }

    private fun getExistingKeystoreWrapKeyLocked(alias: String): SecretKey? {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
        ks.load(null)
        return ks.getKey(alias, null) as? SecretKey
    }

    private fun getOrCreateKeystoreWrapKeyLocked(alias: String): SecretKey {
        getExistingKeystoreWrapKeyLocked(alias)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE_PROVIDER)
        val spec = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setKeySize(256)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .build()
        gen.init(spec)
        return gen.generateKey()
    }

    private fun deriveTombstoneFallbackKeyLocked(salt: ByteArray): ByteArray {
        val seed = getOrCreateTombstoneFallbackSeedLocked()
        val chars = CoupleCryptoEngine.encodeBase64(seed).toCharArray()
        return try {
            val spec = PBEKeySpec(chars, salt, FALLBACK_PBKDF2_ITERATIONS, 256)
            SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        } finally {
            Arrays.fill(seed, 0.toByte())
            Arrays.fill(chars, '\u0000')
        }
    }

    private fun getOrCreateTombstoneFallbackSeedLocked(): ByteArray {
        val dir = appContext.filesDir
        val file = File(dir, TOMBSTONE_FALLBACK_SEED_FILE)
        if (file.isFile && file.length() == 32L) {
            val existing = runCatching { file.readBytes() }.getOrNull()
            if (existing != null && existing.size == 32) {
                inMemoryTombstoneFallbackSeed = existing.copyOf()
                return existing
            }
        }
        val cached = inMemoryTombstoneFallbackSeed
        if (cached != null && cached.size == 32) return cached.copyOf()
        val fresh = ByteArray(32).also { secureRandom.nextBytes(it) }
        inMemoryTombstoneFallbackSeed = fresh.copyOf()
        runCatching {
            if (!dir.exists()) dir.mkdirs()
            writeBytesAtomically(file, fresh, preserveHealthyBackup = false)
        }
        return fresh
    }

    // =========================================================================
    // V11.8 R2: 物理隔离的原生 Keystore 加密云端会话安全存储
    // =========================================================================

    private data class CloudSessionTokenRecord(
        val spaceId: String,
        val memberId: String,
        val deviceId: String,
        val baseUrl: String,
        val accessToken: String,
        val refreshToken: String,
        val accessTokenExpiresAtMs: Long,
        val refreshTokenExpiresAtMs: Long,
    )

    private fun cloudSessionPref(spaceIdHash: String, suffix: String): String =
        "${CLOUD_SESSION_ENTRY_PREFIX}${spaceIdHash}_$suffix"

    private fun buildCloudSessionAad(spaceIdHash: String): ByteArray =
        "withyou:v11.8:cloud-session:$spaceIdHash".toByteArray(StandardCharsets.UTF_8)

    private class ZeroizableByteArrayOutputStream(size: Int) : ByteArrayOutputStream(size) {
        fun zeroizeInternalBuffer() {
            Arrays.fill(buf, 0.toByte())
        }
    }

    private fun encodeCloudSessionRecord(record: CloudSessionTokenRecord): ByteArray {
        val baos = ZeroizableByteArrayOutputStream(512)
        return try {
            val dos = DataOutputStream(baos)
            dos.writeByte('W'.code)
            dos.writeByte('C'.code)
            dos.writeByte('S'.code)
            dos.writeByte(CLOUD_SESSION_RECORD_FORMAT_VERSION)

            fun writeUtf8Field(fieldName: String, value: String) {
                val bytes = value.toByteArray(StandardCharsets.UTF_8)
                try {
                    if (bytes.size > MAX_CLOUD_SESSION_FIELD_BYTES) {
                        throw IllegalArgumentException("Cloud session field $fieldName exceeds size limit")
                    }
                    dos.writeInt(bytes.size)
                    dos.write(bytes)
                } finally {
                    Arrays.fill(bytes, 0.toByte())
                }
            }

            writeUtf8Field("spaceId", record.spaceId)
            writeUtf8Field("memberId", record.memberId)
            writeUtf8Field("deviceId", record.deviceId)
            writeUtf8Field("baseUrl", record.baseUrl)
            writeUtf8Field("accessToken", record.accessToken)
            writeUtf8Field("refreshToken", record.refreshToken)
            dos.writeLong(record.accessTokenExpiresAtMs)
            dos.writeLong(record.refreshTokenExpiresAtMs)
            dos.flush()

            val encoded = baos.toByteArray()
            if (encoded.size > MAX_CLOUD_SESSION_PAYLOAD_BYTES) {
                CoupleCryptoEngine.zeroize(encoded)
                throw IllegalArgumentException("Cloud session payload exceeds size limit")
            }
            encoded
        } finally {
            baos.zeroizeInternalBuffer()
        }
    }

    private fun decodeCloudSessionRecordOrNull(plainBytes: ByteArray): CloudSessionTokenRecord? {
        if (plainBytes.size < 4 + 6 * 4 + 2 * 8 || plainBytes.size > MAX_CLOUD_SESSION_PAYLOAD_BYTES) {
            return null
        }
        if (plainBytes[0] != 'W'.code.toByte() ||
            plainBytes[1] != 'C'.code.toByte() ||
            plainBytes[2] != 'S'.code.toByte() ||
            (plainBytes[3].toInt() and 0xFF) != CLOUD_SESSION_RECORD_FORMAT_VERSION
        ) {
            return null
        }
        return runCatching {
            val bais = ByteArrayInputStream(plainBytes, 4, plainBytes.size - 4)
            val dis = DataInputStream(bais)

            fun readUtf8Field(): String {
                val len = dis.readInt()
                if (len < 0 || len > MAX_CLOUD_SESSION_FIELD_BYTES || len > bais.available()) {
                    throw IOException("Malformed cloud session field length")
                }
                val buf = ByteArray(len)
                try {
                    dis.readFully(buf)
                    return String(buf, StandardCharsets.UTF_8)
                } finally {
                    Arrays.fill(buf, 0.toByte())
                }
            }

            val spaceId = readUtf8Field()
            val memberId = readUtf8Field()
            val deviceId = readUtf8Field()
            val baseUrl = readUtf8Field()
            val accessToken = readUtf8Field()
            val refreshToken = readUtf8Field()
            val accessTokenExpiresAtMs = dis.readLong()
            val refreshTokenExpiresAtMs = dis.readLong()
            if (bais.available() != 0) {
                return@runCatching null
            }
            CloudSessionTokenRecord(
                spaceId = spaceId,
                memberId = memberId,
                deviceId = deviceId,
                baseUrl = baseUrl,
                accessToken = accessToken,
                refreshToken = refreshToken,
                accessTokenExpiresAtMs = accessTokenExpiresAtMs,
                refreshTokenExpiresAtMs = refreshTokenExpiresAtMs,
            )
        }.getOrNull()
    }

    /**
     * 必须在单线程 FIFO `snapshotExecutor` 内执行：
     * 加密持久化指定 `spaceId` 的云端会话凭据，使用同步 `.commit()` 落盘，严防 refresh token rotation 并发乱序写回旧 token。
     */
    private fun handleSaveCloudSessionTokens(call: MethodCall): Boolean = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        if (spaceId.isEmpty()) {
            throw IllegalArgumentException("Missing spaceId")
        }
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId rejected")
        }
        val memberId = call.argument<String>("memberId")?.trim().orEmpty()
        val deviceId = call.argument<String>("deviceId")?.trim().orEmpty()
        val baseUrl = CoupleSyncChannelSpec.normalizeCloudSessionBaseUrl(call.argument<String>("baseUrl"))
        val accessToken = call.argument<String>("accessToken")?.trim().orEmpty()
        val refreshToken = call.argument<String>("refreshToken")?.trim().orEmpty()
        val accessTokenExpiresAtMs = call.argument<Number>("accessTokenExpiresAtMs")?.toLong() ?: 0L
        val refreshTokenExpiresAtMs = call.argument<Number>("refreshTokenExpiresAtMs")?.toLong() ?: 0L

        val record = CloudSessionTokenRecord(
            spaceId = spaceId,
            memberId = memberId,
            deviceId = deviceId,
            baseUrl = baseUrl,
            accessToken = accessToken,
            refreshToken = refreshToken,
            accessTokenExpiresAtMs = accessTokenExpiresAtMs,
            refreshTokenExpiresAtMs = refreshTokenExpiresAtMs,
        )
        val plainBytes = encodeCloudSessionRecord(record)
        val spaceIdHash = computeLockHash(spaceId)
        val aad = buildCloudSessionAad(spaceIdHash)
        try {
            synchronized(cloudSessionLock) {
                val pinnedBackend = cloudSessionPrefs.getString(CLOUD_SESSION_WRAP_BACKEND_PIN_PREF, null)
                val wrapped = wrapCloudSessionBytesLocked(plainBytes, aad, pinnedBackend)
                val editor = cloudSessionPrefs.edit()
                    .putString(cloudSessionPref(spaceIdHash, "mode"), wrapped.mode)
                    .putString(cloudSessionPref(spaceIdHash, "salt"), wrapped.saltBase64)
                    .putString(cloudSessionPref(spaceIdHash, "iv"), wrapped.ivBase64)
                    .putString(cloudSessionPref(spaceIdHash, "ct"), wrapped.ciphertextBase64)
                if (pinnedBackend == null) {
                    editor.putString(CLOUD_SESSION_WRAP_BACKEND_PIN_PREF, wrapped.mode)
                }
                val committed = editor.commit()
                if (!committed) {
                    throw IOException("Failed to synchronously commit cloud session tokens")
                }
                true
            }
        } finally {
            CoupleCryptoEngine.zeroize(plainBytes)
        }
    }

    /**
     * 解密读取指定 `spaceId` 的云端会话凭据：
     * - 记录不存在、解密失败、或调用方提供了非空 `baseUrl`/`deviceId` 与存档不匹配时返回 `null`；
     * - `baseUrl` 规范化去尾斜杠并忽略 scheme/host 大小写比较。
     */
    private fun handleLoadCloudSessionTokens(call: MethodCall): Map<String, Any?>? = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        if (spaceId.isEmpty()) {
            return@withGateShared null
        }
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId rejected")
        }
        val expectedBaseUrl = CoupleSyncChannelSpec.normalizeCloudSessionBaseUrl(call.argument<String>("baseUrl"))
        val expectedDeviceId = call.argument<String>("deviceId")?.trim().orEmpty()
        val spaceIdHash = computeLockHash(spaceId)
        val aad = buildCloudSessionAad(spaceIdHash)

        val plainBytes = synchronized(cloudSessionLock) {
            val mode = cloudSessionPrefs.getString(cloudSessionPref(spaceIdHash, "mode"), null)
                ?: return@synchronized null
            val salt = cloudSessionPrefs.getString(cloudSessionPref(spaceIdHash, "salt"), "") ?: ""
            val iv = cloudSessionPrefs.getString(cloudSessionPref(spaceIdHash, "iv"), null)
                ?: return@synchronized null
            val ct = cloudSessionPrefs.getString(cloudSessionPref(spaceIdHash, "ct"), null)
                ?: return@synchronized null
            val pinnedBackend = cloudSessionPrefs.getString(CLOUD_SESSION_WRAP_BACKEND_PIN_PREF, null)
            val wrapped = WrappedSecret(
                mode = mode,
                saltBase64 = salt,
                ivBase64 = iv,
                ciphertextBase64 = ct,
            )
            unwrapCloudSessionBytesLocked(wrapped, aad, pinnedBackend)
        } ?: return@withGateShared null

        val record = try {
            decodeCloudSessionRecordOrNull(plainBytes)
        } finally {
            CoupleCryptoEngine.zeroize(plainBytes)
        } ?: return@withGateShared null

        if (record.spaceId != spaceId) {
            return@withGateShared null
        }
        if (expectedBaseUrl.isNotEmpty() &&
            CoupleSyncChannelSpec.normalizeCloudSessionBaseUrl(record.baseUrl) != expectedBaseUrl
        ) {
            return@withGateShared null
        }
        if (expectedDeviceId.isNotEmpty() && record.deviceId != expectedDeviceId) {
            return@withGateShared null
        }

        mapOf(
            "spaceId" to record.spaceId,
            "memberId" to record.memberId,
            "deviceId" to record.deviceId,
            "baseUrl" to record.baseUrl,
            "accessToken" to record.accessToken,
            "refreshToken" to record.refreshToken,
            "accessTokenExpiresAtMs" to record.accessTokenExpiresAtMs,
            "refreshTokenExpiresAtMs" to record.refreshTokenExpiresAtMs,
        )
    }

    /**
     * 清理云端会话安全存储：
     * - `spaceId` 为空或 `"*"` 时清空整个 `CLOUD_SESSION_PREFS_NAME`、删除独立 Keystore Alias 并物理覆写擦除 fallback seed；
     * - 否则删除指定 `spaceId` 条目，若删除后已无剩余条目也一并完整清理。
     */
    private fun handleClearCloudSessionTokens(call: MethodCall): Boolean = withGateShared {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        if (spaceId.isEmpty() || spaceId == "*") {
            clearAllCloudSessionTokensInternal()
            return@withGateShared true
        }
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId rejected")
        }
        val spaceIdHash = computeLockHash(spaceId)
        synchronized(cloudSessionLock) {
            val committed = cloudSessionPrefs.edit()
                .remove(cloudSessionPref(spaceIdHash, "mode"))
                .remove(cloudSessionPref(spaceIdHash, "salt"))
                .remove(cloudSessionPref(spaceIdHash, "iv"))
                .remove(cloudSessionPref(spaceIdHash, "ct"))
                .commit()
            if (!committed) {
                throw IOException("Failed to synchronously clear cloud session tokens")
            }
            val hasRemainingEntries = cloudSessionPrefs.getAll().keys.any {
                it.startsWith(CLOUD_SESSION_ENTRY_PREFIX)
            }
            if (!hasRemainingEntries) {
                runCatching { cloudSessionPrefs.edit().clear().commit() }
                inMemoryCloudSessionFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                inMemoryCloudSessionFallbackSeed = null
                wipeSeedVariants(appContext.filesDir, CLOUD_SESSION_FALLBACK_SEED_FILE)
                deleteKeystoreAliasSafe(CLOUD_SESSION_KEYSTORE_ALIAS)
            }
        }
        true
    }

    private fun clearAllCloudSessionTokensInternal() {
        synchronized(cloudSessionLock) {
            runCatching { cloudSessionPrefs.edit().clear().commit() }
            inMemoryCloudSessionFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
            inMemoryCloudSessionFallbackSeed = null
            wipeSeedVariants(appContext.filesDir, CLOUD_SESSION_FALLBACK_SEED_FILE)
            deleteKeystoreAliasSafe(CLOUD_SESSION_KEYSTORE_ALIAS)
        }
    }

    /**
     * 必须在持有 `cloudSessionLock` 内调用：
     * - 已锁定 Keystore 后端的设备遇瞬态异常直接抛错，绝不静默降级到沙盒 PBKDF2；
     * - 仅在无 AndroidKeyStore Provider（如纯 JVM 单测或极端无 Keystore ROM）或首次 Keystore 不可用时受控降级。
     */
    private fun wrapCloudSessionBytesLocked(
        plainBytes: ByteArray,
        aad: ByteArray,
        pinnedBackend: String?,
    ): WrappedSecret {
        val hasKeystoreProvider = runCatching {
            val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
            ks.load(null)
            true
        }.getOrDefault(false)

        if (pinnedBackend == CLOUD_SESSION_WRAP_MODE_KEYSTORE_GCM ||
            (pinnedBackend == null && hasKeystoreProvider)
        ) {
            val ksResult = runCatching {
                val key = getOrCreateCloudSessionKeystoreKeyLocked()
                val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                cipher.init(Cipher.ENCRYPT_MODE, key)
                if (aad.isNotEmpty()) {
                    cipher.updateAAD(aad)
                }
                val iv = cipher.iv
                val ct = cipher.doFinal(plainBytes)
                WrappedSecret(
                    mode = CLOUD_SESSION_WRAP_MODE_KEYSTORE_GCM,
                    saltBase64 = "",
                    ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
                    ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
                )
            }
            if (ksResult.isSuccess) {
                return ksResult.getOrThrow()
            }
            if (pinnedBackend == CLOUD_SESSION_WRAP_MODE_KEYSTORE_GCM) {
                throw IllegalStateException(
                    "AndroidKeyStore transient failure for cloud session wrap key; refusing silent fallback",
                    ksResult.exceptionOrNull(),
                )
            }
        }

        val salt = ByteArray(16).also { secureRandom.nextBytes(it) }
        val iv = ByteArray(12).also { secureRandom.nextBytes(it) }
        val keyBytes = deriveCloudSessionFallbackKeyLocked(salt, createSeedIfMissing = true)
            ?: throw IOException("Unable to derive cloud session fallback key")
        return try {
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
            if (aad.isNotEmpty()) {
                cipher.updateAAD(aad)
            }
            val ct = cipher.doFinal(plainBytes)
            WrappedSecret(
                mode = CLOUD_SESSION_WRAP_MODE_FALLBACK_PBKDF2,
                saltBase64 = CoupleCryptoEngine.encodeBase64(salt),
                ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
                ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
            )
        } finally {
            Arrays.fill(keyBytes, 0.toByte())
        }
    }

    private fun unwrapCloudSessionBytesLocked(
        wrapped: WrappedSecret,
        aad: ByteArray,
        pinnedBackend: String?,
    ): ByteArray? {
        if (pinnedBackend != null && wrapped.mode != pinnedBackend) return null
        val iv = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ivBase64) ?: return null
        val ct = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ciphertextBase64) ?: return null
        return when (wrapped.mode) {
            CLOUD_SESSION_WRAP_MODE_KEYSTORE_GCM -> runCatching {
                val key = getExistingKeystoreWrapKeyLocked(CLOUD_SESSION_KEYSTORE_ALIAS) ?: return@runCatching null
                val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
                if (aad.isNotEmpty()) {
                    cipher.updateAAD(aad)
                }
                cipher.doFinal(ct)
            }.getOrNull()

            CLOUD_SESSION_WRAP_MODE_FALLBACK_PBKDF2 -> runCatching {
                val salt = CoupleCryptoEngine.decodeBase64OrNull(wrapped.saltBase64)
                    ?.takeIf { it.isNotEmpty() }
                    ?: return@runCatching null
                val keyBytes = deriveCloudSessionFallbackKeyLocked(salt, createSeedIfMissing = false)
                    ?: return@runCatching null
                try {
                    val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                    cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
                    if (aad.isNotEmpty()) {
                        cipher.updateAAD(aad)
                    }
                    cipher.doFinal(ct)
                } finally {
                    Arrays.fill(keyBytes, 0.toByte())
                }
            }.getOrNull()

            else -> null
        }
    }

    private fun getOrCreateCloudSessionKeystoreKeyLocked(): SecretKey {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
        ks.load(null)
        if (ks.containsAlias(CLOUD_SESSION_KEYSTORE_ALIAS)) {
            return (ks.getKey(CLOUD_SESSION_KEYSTORE_ALIAS, null) as? SecretKey)
                ?: throw IOException("Existing Keystore alias $CLOUD_SESSION_KEYSTORE_ALIAS is temporarily unreadable; refusing overwrite")
        }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE_PROVIDER)
        val spec = KeyGenParameterSpec.Builder(
            CLOUD_SESSION_KEYSTORE_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setKeySize(256)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .build()
        gen.init(spec)
        return gen.generateKey()
    }

    private fun deriveCloudSessionFallbackKeyLocked(salt: ByteArray, createSeedIfMissing: Boolean): ByteArray? {
        val seed = getCloudSessionFallbackSeedLocked(createIfMissing = createSeedIfMissing) ?: return null
        val chars = CoupleCryptoEngine.encodeBase64(seed).toCharArray()
        return try {
            val spec = PBEKeySpec(chars, salt, FALLBACK_PBKDF2_ITERATIONS, 256)
            SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        } finally {
            Arrays.fill(seed, 0.toByte())
            Arrays.fill(chars, '\u0000')
        }
    }

    private fun getCloudSessionFallbackSeedLocked(createIfMissing: Boolean): ByteArray? {
        val dir = appContext.filesDir
        val file = File(dir, CLOUD_SESSION_FALLBACK_SEED_FILE)
        if (file.isFile && file.length() == 32L) {
            val existing = runCatching { file.readBytes() }.getOrNull()
            if (existing != null && existing.size == 32) {
                inMemoryCloudSessionFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                inMemoryCloudSessionFallbackSeed = existing.copyOf()
                return existing
            }
        }
        val cached = inMemoryCloudSessionFallbackSeed
        if (cached != null && cached.size == 32) return cached.copyOf()
        if (!createIfMissing) return null
        val fresh = ByteArray(32).also { secureRandom.nextBytes(it) }
        if (!dir.exists()) dir.mkdirs()
        writeBytesAtomically(file, fresh, preserveHealthyBackup = false)
        inMemoryCloudSessionFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
        inMemoryCloudSessionFallbackSeed = fresh.copyOf()
        return fresh
    }

    companion object {
        const val METHOD_CHANNEL = CoupleSyncChannelSpec.METHOD_CHANNEL
        const val EVENT_CHANNEL = CoupleSyncChannelSpec.EVENT_CHANNEL

        private const val TAG = "CoupleSyncChannel"
        private const val SPACE_KEY_PREFS_NAME = "withyou_couple_space_keys_v1"
        private const val WRAP_BACKEND_PIN_PREF = "space_key_wrap_backend_pin_v1"
        private const val LOCK_SPACE_ID_HASH_PREF = "exclusive_binding_lock_space_id_hash"
        private const val LOCK_PARTNER_ID_HASH_PREF = "exclusive_binding_lock_partner_member_id_hash"
        private const val LOCK_LOCKED_AT_PREF = "exclusive_binding_lock_locked_at_ms"
        private const val UNBOUND_TOMBSTONE_PREFS_NAME = "withyou_unbound_tombstones_v1"
        private const val UNBOUND_TOMBSTONE_KEY_PREFIX = "tombstone_"
        private const val UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX = "tombstone_key_"
        private const val UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX = "tombstone_key_wrap_"
        private const val TOMBSTONE_WRAP_BACKEND_PIN_PREF = "tombstone_wrap_backend_pin_v1"
        private const val CLOUD_SESSION_PREFS_NAME = "withyou_cloud_session_secure_v1"
        private const val CLOUD_SESSION_KEYSTORE_ALIAS = "withyou_cloud_session_wrap_v1"
        private const val CLOUD_SESSION_FALLBACK_SEED_FILE = ".withyou_cloud_session_seed.bin"
        private const val CLOUD_SESSION_WRAP_BACKEND_PIN_PREF = "cloud_session_wrap_backend_pin_v1"
        private const val CLOUD_SESSION_ENTRY_PREFIX = "cs_"
        private const val CLOUD_SESSION_RECORD_FORMAT_VERSION = 1
        private const val MAX_CLOUD_SESSION_FIELD_BYTES = 16 * 1024
        private const val MAX_CLOUD_SESSION_PAYLOAD_BYTES = 64 * 1024
        private const val ANDROID_KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val KEYSTORE_ALIAS = "withyou_couple_master_wrap_v1"
        private const val TOMBSTONE_KEYSTORE_ALIAS = "withyou_couple_tombstone_wrap_v1"
        private const val WEBDAV_KEYSTORE_ALIAS = "withyou_webdav_cred_key_v1"
        private val HEX_HASH_32_OR_64_REGEX = Regex("^[0-9a-f]{32}([0-9a-f]{32})?$")
        private const val MAX_INFLIGHT_EVENT_BYTES = 32L * 1024L * 1024L
        private const val EVENT_BACKPRESSURE_WAIT_MAX_MS = 200L
        private const val EVENT_BACKPRESSURE_POLL_SLICE_MS = 10L
        private const val AES_GCM_TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_BITS = 128
        private const val FALLBACK_PBKDF2_ITERATIONS = 60_000
        private const val FALLBACK_SEED_FILE = ".withyou_space_key_seed.bin"
        private const val TOMBSTONE_FALLBACK_SEED_FILE = ".withyou_tombstone_seed.bin"
        private const val WRAP_MODE_KEYSTORE_GCM = "keystore_aes_gcm_v1"
        private const val WRAP_MODE_FALLBACK_PBKDF2 = "pbkdf2_fallback_v1"
        private const val TOMBSTONE_WRAP_MODE_KEYSTORE_GCM = "tomb_ks_aes_gcm_v1"
        private const val TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2 = "tomb_pbkdf2_fb_v1"
        private const val CLOUD_SESSION_WRAP_MODE_KEYSTORE_GCM = "cs_ks_aes_gcm_v1"
        private const val CLOUD_SESSION_WRAP_MODE_FALLBACK_PBKDF2 = "cs_pbkdf2_fb_v1"

        /**
         * P1-R3-01: 严格识别 `tombstonePrefs` 中的真实墓碑时间戳键（`tombstone_<spaceIdHash>`），
         * 排除 `TOMBSTONE_WRAP_BACKEND_PIN_PREF`、`tombstone_key_*` 与 `tombstone_key_wrap_*`，
         * 防止元数据与证明密钥被误当成 `ts=0L` 的假墓碑载入或优先淘汰。
         */
        fun isTombstoneTimestampKey(key: String): Boolean {
            if (!key.startsWith(UNBOUND_TOMBSTONE_KEY_PREFIX)) return false
            if (key == TOMBSTONE_WRAP_BACKEND_PIN_PREF) return false
            if (key.startsWith(UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX)) return false
            if (key.startsWith(UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX)) return false
            return true
        }
    }
}
