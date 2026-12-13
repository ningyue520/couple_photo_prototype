package com.withyou.couple_photo_prototype

import java.io.ByteArrayOutputStream
import java.io.File
import java.net.URI
import java.nio.charset.StandardCharsets
import java.util.Locale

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
    const val SYNC_ENCRYPTED_STAGING_DIR_NAME = "sync_staging"
    const val MAX_SYNC_BLOB_BYTES = 32 * 1024 * 1024
    const val MAX_ENCRYPTED_SYNC_BLOB_FILE_BYTES = MAX_SYNC_BLOB_BYTES.toLong() + (2L * 1024L * 1024L)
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
     * R-03 (B-03)：统一的语音音频魔数校验（供字节分支与流式文件分支共享同一套准入基线）。
     */
    fun isValidSyncVoiceAudioMagic(bytes: ByteArray): Boolean {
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

    /**
     * R-03 (B-03)：对任意同步媒体分档执行统一的文件头魔数校验（`thumb`/`voice` 必检，不匹配即抛 [SecurityException]）。
     */
    fun validateSyncBlobMagicHeader(normalizedTier: String, headerBytes: ByteArray) {
        when (normalizedTier) {
            "thumb" -> {
                if (!isValidThumbnailImageMagic(headerBytes)) {
                    throw SecurityException("Sync thumbnail blob has invalid image header magic")
                }
            }
            "voice" -> {
                if (!isValidSyncVoiceAudioMagic(headerBytes)) {
                    throw SecurityException("Invalid voice audio magic header rejected")
                }
            }
        }
    }

    /**
     * R-03 (B-03)：校验流式加密源文件路径必须严格落在应用私有同步暂存目录（`sync_staging`）边界内，
     * 规范化路径抵御 `..` 遍历与符号链接逃逸，同时拦截暗室敏感片段与超限密文文件。
     */
    fun resolveAuthorizedSyncStagingSourceFile(allowedStagingRoot: File, rawPath: String): File {
        val cleaned = rawPath.trim()
        if (cleaned.isEmpty() || cleaned.any { it == '\u0000' || it.code < 0x20 }) {
            throw SecurityException("Malformed encryptedFilePath rejected")
        }
        val lowerRaw = cleaned.lowercase(Locale.ROOT)
        if (FORBIDDEN_VAULT_FRAGMENTS.any { lowerRaw.contains(it) }) {
            throw SecurityException("Vault or forbidden path fragment rejected in encryptedFilePath")
        }
        val rootCanonical = allowedStagingRoot.canonicalFile
        val candidateCanonical = File(cleaned).canonicalFile
        val rootPrefix = rootCanonical.path.trimEnd(File.separatorChar) + File.separator
        if (candidateCanonical == rootCanonical || !candidateCanonical.path.startsWith(rootPrefix)) {
            throw SecurityException("encryptedFilePath escaped authorized sync_staging sandbox")
        }
        val lowerCanon = candidateCanonical.path.lowercase(Locale.ROOT)
        if (FORBIDDEN_VAULT_FRAGMENTS.any { lowerCanon.contains(it) }) {
            throw SecurityException("Canonical encryptedFilePath matched forbidden fragment")
        }
        if (!candidateCanonical.isFile || !candidateCanonical.canRead()) {
            throw SecurityException("Authorized sync staging source file missing or unreadable")
        }
        val len = candidateCanonical.length()
        if (len <= 0L || len > MAX_ENCRYPTED_SYNC_BLOB_FILE_BYTES) {
            throw IllegalArgumentException("Encrypted sync staging file exceeds size limit: $len")
        }
        return candidateCanonical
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
