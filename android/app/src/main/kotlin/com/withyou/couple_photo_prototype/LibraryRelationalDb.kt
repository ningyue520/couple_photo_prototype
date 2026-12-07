package com.withyou.couple_photo_prototype

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.util.Log
import java.lang.reflect.InvocationTargetException
import java.lang.reflect.Method
import java.nio.charset.StandardCharsets
import java.util.ArrayDeque
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * 《与你同框》V11.0 真·行级 SQLite WAL 关系数据库规范与纯逻辑协作者（零 Android 依赖，支持独立 JVM 单测）。
 *
 * 设计红线：
 * - 18 张规范化关系表支撑情侣双人共管、HLC/CRDT 增量 OpLog、CAS 媒体清单、检查点与实时流量审计；
 * - 严格表/列名白名单防 SQL 注入，严格拦截暗室（Vault）表或记录进入同步关系表；
 * - 自带零依赖 RFC 8259 轻量 JSON 解析器用于老库（V8/V9/V10 `library_state.json`）无损迁移计数与行提取；
 * - 兼容 Android 7.0 (API 24) 至 Android 16，零新增第三方依赖。
 */
object LibraryRelationalSpec {
    const val DB_NAME = "withyou_relational_v11.db"
    const val DB_VERSION = 2
    const val DEFAULT_SOLO_SPACE_ID = "local_solo_space"
    const val SCHEMA_ENGINE_TAG = "v11_sqlite_wal_relational"
    const val MAX_SYNC_PAYLOAD_BYTES = 512 * 1024
    const val TRAFFIC_AUDIT_RETENTION_MAX_ROWS = 10_000
    const val TRAFFIC_AUDIT_RETENTION_MS = 90L * 24L * 60L * 60L * 1000L

    const val TABLE_SPACES = "spaces"
    const val TABLE_SPACE_MEMBERS = "space_members"
    const val TABLE_MEMBER_DEVICES = "member_devices"
    const val TABLE_ALBUMS = "albums"
    const val TABLE_PHOTOS = "photos"
    const val TABLE_WHISPERS = "whispers"
    const val TABLE_VOICE_NOTES = "voice_notes"
    const val TABLE_PHOTO_PIN_NOTES = "photo_pin_notes"
    const val TABLE_BUCKET_ENTRIES = "bucket_entries"
    const val TABLE_CAPSULES = "capsules"
    const val TABLE_ANNIVERSARIES = "anniversaries"
    const val TABLE_CO_TRIAGE_VOTES = "co_triage_votes"
    const val TABLE_SYNC_OPLOG = "sync_oplog"
    const val TABLE_SYNC_PEER_CURSORS = "sync_peer_cursors"
    const val TABLE_MEDIA_BLOB_MANIFEST = "media_blob_manifest"
    const val TABLE_SYNC_CHECKPOINTS = "sync_checkpoints"
    const val TABLE_TRAFFIC_AUDIT_LOG = "traffic_audit_log"
    const val TABLE_RELATIONAL_META = "relational_meta"

    /** 所有规范化实体表白名单（供 O(1) 行级 `upsertEntityRow` 校验，严格隔离自增审计表与未知表）。 */
    val ALLOWED_ENTITY_TABLES: Set<String> = linkedSetOf(
        TABLE_SPACES,
        TABLE_SPACE_MEMBERS,
        TABLE_MEMBER_DEVICES,
        TABLE_ALBUMS,
        TABLE_PHOTOS,
        TABLE_WHISPERS,
        TABLE_VOICE_NOTES,
        TABLE_PHOTO_PIN_NOTES,
        TABLE_BUCKET_ENTRIES,
        TABLE_CAPSULES,
        TABLE_ANNIVERSARIES,
        TABLE_CO_TRIAGE_VOTES,
        TABLE_SYNC_PEER_CURSORS,
        TABLE_MEDIA_BLOB_MANIFEST,
        TABLE_SYNC_CHECKPOINTS,
        TABLE_RELATIONAL_META,
    )

    /** 全库 18 张表完整名录。 */
    val ALL_TABLE_NAMES: List<String> = listOf(
        TABLE_SPACES,
        TABLE_SPACE_MEMBERS,
        TABLE_MEMBER_DEVICES,
        TABLE_ALBUMS,
        TABLE_PHOTOS,
        TABLE_WHISPERS,
        TABLE_VOICE_NOTES,
        TABLE_PHOTO_PIN_NOTES,
        TABLE_BUCKET_ENTRIES,
        TABLE_CAPSULES,
        TABLE_ANNIVERSARIES,
        TABLE_CO_TRIAGE_VOTES,
        TABLE_SYNC_OPLOG,
        TABLE_SYNC_PEER_CURSORS,
        TABLE_MEDIA_BLOB_MANIFEST,
        TABLE_SYNC_CHECKPOINTS,
        TABLE_TRAFFIC_AUDIT_LOG,
        TABLE_RELATIONAL_META,
    )

    /** 各实体表合法列白名单，防止拼错列名或注入异常。 */
    val ALLOWED_COLUMNS_BY_TABLE: Map<String, Set<String>> = mapOf(
        TABLE_SPACES to setOf(
            "space_id", "title", "key_epoch", "protocol_version",
            "sync_mode", "media_policy", "updated_at_ms",
        ),
        TABLE_SPACE_MEMBERS to setOf(
            "member_id", "space_id", "display_name", "accent_hex",
            "is_self", "identity_pub_b64", "joined_at_ms",
        ),
        TABLE_MEMBER_DEVICES to setOf(
            "device_id", "member_id", "space_id", "device_name",
            "form_factor", "transport_pub_b64", "last_seen_ms",
        ),
        TABLE_ALBUMS to setOf(
            "album_id", "space_id", "sync_scope", "collab_mode",
            "curator_member_id", "sort_key", "hlc", "deleted",
            "payload_json", "updated_at_ms",
        ),
        TABLE_PHOTOS to setOf(
            "photo_id", "album_id", "sha256", "owner_member_id",
            "sort_key", "taken_at_ms", "hlc", "deleted",
            "local_hidden", "protected_lock", "payload_json", "updated_at_ms",
        ),
        TABLE_WHISPERS to setOf(
            "whisper_id", "photo_id", "author_member_id", "hlc",
            "deleted", "read_by_partner_ms", "payload_json",
        ),
        TABLE_VOICE_NOTES to setOf(
            "voice_id", "photo_id", "author_member_id", "blob_sha256",
            "duration_ms", "hlc", "deleted", "listened_by_partner_ms", "payload_json",
        ),
        TABLE_PHOTO_PIN_NOTES to setOf(
            "pin_id", "photo_id", "author_member_id", "norm_x",
            "norm_y", "hlc", "deleted", "payload_json",
        ),
        TABLE_BUCKET_ENTRIES to setOf(
            "item_id", "hlc", "payload_json", "updated_at_ms",
        ),
        TABLE_CAPSULES to setOf(
            "capsule_id", "sender_member_id", "unlock_at_ms",
            "sealed_ciphertext_b64", "hlc", "deleted", "payload_json",
        ),
        TABLE_ANNIVERSARIES to setOf(
            "anniversary_id", "hlc", "deleted", "payload_json",
        ),
        TABLE_CO_TRIAGE_VOTES to setOf(
            "session_id", "photo_id", "member_id", "vote", "hlc",
        ),
        TABLE_SYNC_PEER_CURSORS to setOf(
            "peer_key", "transport_kind", "last_pushed_seq",
            "last_pulled_cursor", "updated_at_ms",
        ),
        TABLE_MEDIA_BLOB_MANIFEST to setOf(
            "blob_sha256", "blob_kind", "byte_length", "local_path",
            "thumb_path", "sync_state", "updated_at_ms",
        ),
        TABLE_SYNC_CHECKPOINTS to setOf(
            "checkpoint_id", "space_id", "up_to_seq", "op_count",
            "snapshot_sha256", "created_at_ms",
        ),
        TABLE_RELATIONAL_META to setOf(
            "meta_key", "meta_value",
        ),
    )

    /** 各实体表合法主键列白名单（供 O(1) 先 UPDATE 后 INSERT 及 deleteEntityRow 校验）。 */
    val PRIMARY_KEY_COLUMNS_BY_TABLE: Map<String, List<String>> = mapOf(
        TABLE_SPACES to listOf("space_id"),
        TABLE_SPACE_MEMBERS to listOf("member_id"),
        TABLE_MEMBER_DEVICES to listOf("device_id"),
        TABLE_ALBUMS to listOf("album_id"),
        TABLE_PHOTOS to listOf("photo_id"),
        TABLE_WHISPERS to listOf("whisper_id"),
        TABLE_VOICE_NOTES to listOf("voice_id"),
        TABLE_PHOTO_PIN_NOTES to listOf("pin_id"),
        TABLE_BUCKET_ENTRIES to listOf("item_id"),
        TABLE_CAPSULES to listOf("capsule_id"),
        TABLE_ANNIVERSARIES to listOf("anniversary_id"),
        TABLE_CO_TRIAGE_VOTES to listOf("session_id", "photo_id", "member_id"),
        TABLE_SYNC_PEER_CURSORS to listOf("peer_key"),
        TABLE_MEDIA_BLOB_MANIFEST to listOf("blob_sha256"),
        TABLE_SYNC_CHECKPOINTS to listOf("checkpoint_id"),
        TABLE_RELATIONAL_META to listOf("meta_key"),
    )

    internal enum class ColumnKind { TEXT, INTEGER, REAL }

    /** 各实体表列类型元数据，确保所有 TEXT 列严格拒绝非 String 入参（彻底堵死 Map/List/ByteArray 绕过）。 */
    private val COLUMN_KINDS_BY_TABLE: Map<String, Map<String, ColumnKind>> = mapOf(
        TABLE_SPACES to mapOf(
            "space_id" to ColumnKind.TEXT,
            "title" to ColumnKind.TEXT,
            "key_epoch" to ColumnKind.INTEGER,
            "protocol_version" to ColumnKind.INTEGER,
            "sync_mode" to ColumnKind.TEXT,
            "media_policy" to ColumnKind.TEXT,
            "updated_at_ms" to ColumnKind.INTEGER,
        ),
        TABLE_SPACE_MEMBERS to mapOf(
            "member_id" to ColumnKind.TEXT,
            "space_id" to ColumnKind.TEXT,
            "display_name" to ColumnKind.TEXT,
            "accent_hex" to ColumnKind.TEXT,
            "is_self" to ColumnKind.INTEGER,
            "identity_pub_b64" to ColumnKind.TEXT,
            "joined_at_ms" to ColumnKind.INTEGER,
        ),
        TABLE_MEMBER_DEVICES to mapOf(
            "device_id" to ColumnKind.TEXT,
            "member_id" to ColumnKind.TEXT,
            "space_id" to ColumnKind.TEXT,
            "device_name" to ColumnKind.TEXT,
            "form_factor" to ColumnKind.TEXT,
            "transport_pub_b64" to ColumnKind.TEXT,
            "last_seen_ms" to ColumnKind.INTEGER,
        ),
        TABLE_ALBUMS to mapOf(
            "album_id" to ColumnKind.TEXT,
            "space_id" to ColumnKind.TEXT,
            "sync_scope" to ColumnKind.TEXT,
            "collab_mode" to ColumnKind.TEXT,
            "curator_member_id" to ColumnKind.TEXT,
            "sort_key" to ColumnKind.TEXT,
            "hlc" to ColumnKind.TEXT,
            "deleted" to ColumnKind.INTEGER,
            "payload_json" to ColumnKind.TEXT,
            "updated_at_ms" to ColumnKind.INTEGER,
        ),
        TABLE_PHOTOS to mapOf(
            "photo_id" to ColumnKind.TEXT,
            "album_id" to ColumnKind.TEXT,
            "sha256" to ColumnKind.TEXT,
            "owner_member_id" to ColumnKind.TEXT,
            "sort_key" to ColumnKind.TEXT,
            "taken_at_ms" to ColumnKind.INTEGER,
            "hlc" to ColumnKind.TEXT,
            "deleted" to ColumnKind.INTEGER,
            "local_hidden" to ColumnKind.INTEGER,
            "protected_lock" to ColumnKind.INTEGER,
            "payload_json" to ColumnKind.TEXT,
            "updated_at_ms" to ColumnKind.INTEGER,
        ),
        TABLE_WHISPERS to mapOf(
            "whisper_id" to ColumnKind.TEXT,
            "photo_id" to ColumnKind.TEXT,
            "author_member_id" to ColumnKind.TEXT,
            "hlc" to ColumnKind.TEXT,
            "deleted" to ColumnKind.INTEGER,
            "read_by_partner_ms" to ColumnKind.INTEGER,
            "payload_json" to ColumnKind.TEXT,
        ),
        TABLE_VOICE_NOTES to mapOf(
            "voice_id" to ColumnKind.TEXT,
            "photo_id" to ColumnKind.TEXT,
            "author_member_id" to ColumnKind.TEXT,
            "blob_sha256" to ColumnKind.TEXT,
            "duration_ms" to ColumnKind.INTEGER,
            "hlc" to ColumnKind.TEXT,
            "deleted" to ColumnKind.INTEGER,
            "listened_by_partner_ms" to ColumnKind.INTEGER,
            "payload_json" to ColumnKind.TEXT,
        ),
        TABLE_PHOTO_PIN_NOTES to mapOf(
            "pin_id" to ColumnKind.TEXT,
            "photo_id" to ColumnKind.TEXT,
            "author_member_id" to ColumnKind.TEXT,
            "norm_x" to ColumnKind.REAL,
            "norm_y" to ColumnKind.REAL,
            "hlc" to ColumnKind.TEXT,
            "deleted" to ColumnKind.INTEGER,
            "payload_json" to ColumnKind.TEXT,
        ),
        TABLE_BUCKET_ENTRIES to mapOf(
            "item_id" to ColumnKind.TEXT,
            "hlc" to ColumnKind.TEXT,
            "payload_json" to ColumnKind.TEXT,
            "updated_at_ms" to ColumnKind.INTEGER,
        ),
        TABLE_CAPSULES to mapOf(
            "capsule_id" to ColumnKind.TEXT,
            "sender_member_id" to ColumnKind.TEXT,
            "unlock_at_ms" to ColumnKind.INTEGER,
            "sealed_ciphertext_b64" to ColumnKind.TEXT,
            "hlc" to ColumnKind.TEXT,
            "deleted" to ColumnKind.INTEGER,
            "payload_json" to ColumnKind.TEXT,
        ),
        TABLE_ANNIVERSARIES to mapOf(
            "anniversary_id" to ColumnKind.TEXT,
            "hlc" to ColumnKind.TEXT,
            "deleted" to ColumnKind.INTEGER,
            "payload_json" to ColumnKind.TEXT,
        ),
        TABLE_CO_TRIAGE_VOTES to mapOf(
            "session_id" to ColumnKind.TEXT,
            "photo_id" to ColumnKind.TEXT,
            "member_id" to ColumnKind.TEXT,
            "vote" to ColumnKind.TEXT,
            "hlc" to ColumnKind.TEXT,
        ),
        TABLE_SYNC_PEER_CURSORS to mapOf(
            "peer_key" to ColumnKind.TEXT,
            "transport_kind" to ColumnKind.TEXT,
            "last_pushed_seq" to ColumnKind.INTEGER,
            "last_pulled_cursor" to ColumnKind.TEXT,
            "updated_at_ms" to ColumnKind.INTEGER,
        ),
        TABLE_MEDIA_BLOB_MANIFEST to mapOf(
            "blob_sha256" to ColumnKind.TEXT,
            "blob_kind" to ColumnKind.TEXT,
            "byte_length" to ColumnKind.INTEGER,
            "local_path" to ColumnKind.TEXT,
            "thumb_path" to ColumnKind.TEXT,
            "sync_state" to ColumnKind.TEXT,
            "updated_at_ms" to ColumnKind.INTEGER,
        ),
        TABLE_SYNC_CHECKPOINTS to mapOf(
            "checkpoint_id" to ColumnKind.TEXT,
            "space_id" to ColumnKind.TEXT,
            "up_to_seq" to ColumnKind.INTEGER,
            "op_count" to ColumnKind.INTEGER,
            "snapshot_sha256" to ColumnKind.TEXT,
            "created_at_ms" to ColumnKind.INTEGER,
        ),
        TABLE_RELATIONAL_META to mapOf(
            "meta_key" to ColumnKind.TEXT,
            "meta_value" to ColumnKind.TEXT,
        ),
    )

    private val IDENTIFIER_TEXT_COLUMNS: Set<String> = setOf(
        "space_id", "member_id", "device_id", "album_id", "photo_id",
        "whisper_id", "voice_id", "pin_id", "item_id", "capsule_id",
        "anniversary_id", "session_id", "peer_key", "checkpoint_id",
        "blob_sha256", "curator_member_id", "owner_member_id",
        "author_member_id", "sender_member_id", "sha256", "snapshot_sha256",
        "meta_key",
    )

    private val BASE64_BLOB_TEXT_COLUMNS: Set<String> = setOf(
        "identity_pub_b64", "transport_pub_b64", "sealed_ciphertext_b64",
    )

    private val PATH_TEXT_COLUMNS: Set<String> = setOf(
        "local_path", "thumb_path",
    )

    private val FREEFORM_DISPLAY_TEXT_COLUMNS: Set<String> = setOf(
        "title", "display_name", "device_name",
    )

    private val SAFE_RELATIVE_MEDIA_PREFIXES: List<String> = listOf(
        "user_photos/",
        "user_audio/",
        "user_voice/",
        "sync_blobs/",
        "assets/",
    )

    private val LEGACY_VAULT_CHECK_PATH_KEYS: List<String> = listOf(
        "assetPath", "asset_path",
        "localPath", "local_path",
        "thumbPath", "thumb_path",
        "bgmPath", "bgm_path",
        "motionVideoPath", "motion_video_path",
        "voicePath", "voice_path",
        "audioPath", "audio_path",
        "coverPath", "cover_path",
        "filePath", "file_path",
    )

    private val ABSOLUTE_SYSTEM_PATH_FRAGMENTS: List<String> = listOf(
        "/data/user/",
        "/data/data/",
        "/data/user_de/",
        "/storage/emulated/",
        "/sdcard/",
        "/system/",
        "/proc/",
        "/etc/",
        "file://",
        "content://",
    )

    private val WINDOWS_DRIVE_REGEX = Regex("^[a-zA-Z]:[/\\\\]")

    private val FORBIDDEN_MEDIA_PATH_FRAGMENTS: List<String> = listOf(
        "private_vault",
        "vault_media",
        "vault_state",
        "vault_header",
        "vault_voice_tmp",
        "vault_staging",
        "vault_transfer_journal",
        ".vault_hmac_fallback",
        "backup_staging",
        "backup_restore_tmp",
        "backup_rollback_tmp",
        ".restore_rb_tmp",
        "restore_tx",
        "envelope_work",
        "envelope_sessions",
        "shared_envelopes",
        "media_import_tmp",
        ".withyou_space_key_seed.bin",
        ".withyou_webdav_seed.bin",
        "decoy",
        ".wyvm",
    )

    data class SyncOpRecord(
        val seq: Long = 0L,
        val opId: String,
        val spaceId: String,
        val protocolVersion: Int = 1,
        val actorMemberId: String,
        val actorDeviceId: String,
        val hlc: String,
        val entityType: String,
        val entityId: String,
        val opKind: String,
        val payloadJson: String,
        val createdAtMs: Long,
        val syncedMask: Long = 0L,
    )

    data class PeerCursorRecord(
        val peerKey: String,
        val transportKind: String,
        val lastPushedSeq: Long,
        val lastPulledCursor: String,
        val updatedAtMs: Long,
    )

    data class MediaBlobManifestRecord(
        val blobSha256: String,
        val blobKind: String,
        val byteLength: Long,
        val localPath: String,
        val thumbPath: String = "",
        val syncState: String = "pending",
        val updatedAtMs: Long = 0L,
    )

    data class TrafficAuditEntry(
        val transportKind: String,
        val bytesSent: Long,
        val bytesReceived: Long,
        val recordedAtMs: Long,
    )

    data class TransportTrafficTotal(
        val transportKind: String,
        val bytesSent: Long,
        val bytesReceived: Long,
        val recordCount: Int,
    ) {
        val totalBytes: Long
            get() = bytesSent + bytesReceived

        fun toMap(): Map<String, Any> = mapOf(
            "transportKind" to transportKind,
            "bytesSent" to bytesSent,
            "bytesReceived" to bytesReceived,
            "totalBytes" to totalBytes,
            "recordCount" to recordCount,
        )
    }

    data class TrafficAuditSummary(
        val totalBytesSent: Long,
        val totalBytesReceived: Long,
        val totalBytes: Long,
        val recordCount: Int,
        val byTransport: Map<String, TransportTrafficTotal>,
        val latestRecordedAtMs: Long,
    ) {
        fun toMap(): Map<String, Any> = mapOf(
            "totalBytesSent" to totalBytesSent,
            "totalBytesReceived" to totalBytesReceived,
            "totalBytes" to totalBytes,
            "recordCount" to recordCount,
            "latestRecordedAtMs" to latestRecordedAtMs,
            "byTransport" to byTransport.mapValues { it.value.toMap() },
        )
    }

    data class LegacyPhotoRow(
        val photoId: String,
        val albumId: String,
        val sha256: String,
        val sortKey: String,
        val takenAtMs: Long,
        val updatedAtMs: Long,
        val payloadJson: String,
    )

    data class LegacyAlbumRow(
        val albumId: String,
        val spaceId: String,
        val sortKey: String,
        val updatedAtMs: Long,
        val payloadJson: String,
        val photos: List<LegacyPhotoRow>,
        val syncScope: String = "shared",
        val collabMode: String = "co_manage",
    )

    data class LegacySnapshotParseResult(
        val ok: Boolean,
        val albumCount: Int,
        val photoCount: Int,
        val skippedCount: Int,
        val albums: List<LegacyAlbumRow>,
        val errorCode: String? = null,
    )

    data class LegacyImportResult(
        val ok: Boolean,
        val importedAlbums: Int,
        val importedPhotos: Int,
        val skippedEntries: Int,
        val errorCode: String? = null,
    ) {
        fun toMap(): Map<String, Any> = buildMap {
            put("ok", ok)
            put("importedAlbums", importedAlbums)
            put("importedPhotos", importedPhotos)
            put("skippedEntries", skippedEntries)
            if (errorCode != null) put("errorCode", errorCode)
        }
    }

    private val SHA256_HEX_REGEX = Regex("^[0-9a-f]{64}$")

    fun isValidBlobSha256(raw: String?): Boolean {
        if (raw.isNullOrBlank()) return false
        return SHA256_HEX_REGEX.matches(raw.trim().lowercase(Locale.US))
    }

    /** 校验媒体清单或行记录中的本地路径是否严格无暗室特征、无循环 URL 编码穿越与无控制字符。 */
    fun isSafeManagedMediaPath(rawPath: String?): Boolean {
        if (rawPath.isNullOrEmpty()) return true
        var candidate: String = rawPath
        for (round in 0..4) {
            for (ch in candidate) {
                if (ch.code < 0x20 || ch.code == 0x7F) return false
            }
            val normalized = candidate.trim().replace('\\', '/')
            if (normalized.contains("..")) return false
            val lower = normalized.lowercase(Locale.US)
            if (lower.contains("%2e") || lower.contains("%2f") || lower.contains("%5c") || lower.contains("%00")) {
                return false
            }
            if (looksLikeVaultText(lower) ||
                lower.contains("/vault/") ||
                lower.endsWith("/vault") ||
                lower.startsWith("vault/") ||
                FORBIDDEN_MEDIA_PATH_FRAGMENTS.any { lower.contains(it) } ||
                lower.endsWith(".wyv") ||
                lower.contains(".wyv/") ||
                lower.contains(".wyv.")
            ) {
                return false
            }
            val next = decodePercentOnce(candidate)
            if (next == candidate) break
            candidate = next
        }
        return true
    }

    /** 校验表名是否在允许行级写入的实体表白名单内（大小写精确匹配，彻底防止 SQL 注入）。 */
    fun isAllowedEntityTable(table: String): Boolean = table in ALLOWED_ENTITY_TABLES

    /** 校验指定表下某列名是否合法。 */
    fun isAllowedColumn(table: String, column: String): Boolean =
        ALLOWED_COLUMNS_BY_TABLE[table]?.contains(column) == true

    /** 校验指定表下某列名是否为合法主键列。 */
    fun isAllowedPrimaryKeyColumn(table: String, column: String): Boolean =
        PRIMARY_KEY_COLUMNS_BY_TABLE[table]?.contains(column) == true

    /** 返回指定实体表的全部主键列白名单（未授权表返回空列表）。 */
    fun primaryKeyColumnsOf(table: String): List<String> =
        PRIMARY_KEY_COLUMNS_BY_TABLE[table] ?: emptyList()

    /** 返回指定表某列的 schema 类型元数据（非法表或非法列返回 null）。 */
    internal fun columnKindOf(table: String, column: String): ColumnKind? =
        COLUMN_KINDS_BY_TABLE[table]?.get(column)

    /**
     * 全字段严格校验实体行写入参数（P0-N10 零绕过防线）：
     * - 拒绝非白名单表与任何非白名单列（不再静默 continue 忽略）；
     * - 拒绝向 TEXT 列传入非 String（如 Map/List/ByteArray/Number）或 null；
     * - 消除 primaryId 短路：对全部白名单 TEXT 列逐一独立过 SyncSecurityGuard；
     * - 拒绝 payload_json 超过 512 KiB（防 CursorWindow 毒丸）。
     * 命中安全红线抛 [SecurityException]，命中类型/列名/主键非法抛 [IllegalArgumentException]。
     */
    fun validateEntityRowColumns(
        table: String,
        columns: Map<String, Any?>,
    ) {
        if (!isAllowedEntityTable(table)) {
            throw SecurityException("Disallowed relational entity table: $table")
        }
        if (columns.isEmpty()) {
            throw IllegalArgumentException("Empty column map for $table")
        }
        SyncSecurityGuard.assertSyncPayloadSafe(entityType = table)

        val pkCols = PRIMARY_KEY_COLUMNS_BY_TABLE[table]
            ?: throw SecurityException("Missing primary key metadata for $table")
        val colKinds = COLUMN_KINDS_BY_TABLE[table]
            ?: throw SecurityException("Missing column metadata for $table")

        for (pk in pkCols) {
            if (!columns.containsKey(pk)) {
                throw IllegalArgumentException("Missing required primary key column '$pk' for $table")
            }
        }

        for ((col, rawVal) in columns) {
            val kind = colKinds[col]
                ?: throw IllegalArgumentException("Disallowed column '$col' for table $table")
            if (rawVal == null) {
                throw IllegalArgumentException("Null value is not allowed for NOT NULL column '$col' in $table")
            }
            when (kind) {
                ColumnKind.TEXT -> {
                    if (rawVal !is String) {
                        throw SecurityException("Non-String value (${rawVal.javaClass.simpleName}) rejected for TEXT column '$col' in $table")
                    }
                    validateTextColumnValue(table, col, rawVal, col in pkCols)
                }
                ColumnKind.INTEGER -> {
                    if (rawVal !is Int && rawVal !is Long && rawVal !is Short && rawVal !is Boolean) {
                        throw IllegalArgumentException("Non-integer value rejected for INTEGER column '$col' in $table")
                    }
                }
                ColumnKind.REAL -> {
                    val d = when (rawVal) {
                        is Double -> rawVal
                        is Float -> rawVal.toDouble()
                        is Int -> rawVal.toDouble()
                        is Long -> rawVal.toDouble()
                        is Short -> rawVal.toDouble()
                        else -> throw IllegalArgumentException("Non-real value rejected for REAL column '$col' in $table")
                    }
                    if (!d.isFinite()) {
                        throw IllegalArgumentException("Non-finite REAL value rejected for column '$col' in $table")
                    }
                }
            }
        }

        if (table == TABLE_MEDIA_BLOB_MANIFEST) {
            val sha = columns["blob_sha256"] as? String
            if (!isValidBlobSha256(sha)) {
                throw SecurityException("Invalid blob_sha256 in $TABLE_MEDIA_BLOB_MANIFEST")
            }
        }
    }

    private fun validateTextColumnValue(
        table: String,
        col: String,
        value: String,
        isPrimaryKey: Boolean,
    ) {
        if (value.indexOf('\u0000') >= 0) {
            throw SecurityException("NUL byte rejected in column '$col' of $table")
        }
        val utf8Bytes = value.toByteArray(StandardCharsets.UTF_8).size
        if (utf8Bytes > MAX_SYNC_PAYLOAD_BYTES) {
            throw IllegalArgumentException("Column '$col' exceeds max payload size ($utf8Bytes > $MAX_SYNC_PAYLOAD_BYTES)")
        }

        val allowWhitespaceControl = (col == "payload_json" || col in FREEFORM_DISPLAY_TEXT_COLUMNS)
        for (ch in value) {
            val code = ch.code
            if (code == 0x7F) {
                throw SecurityException("Control char DEL rejected in column '$col' of $table")
            }
            if (code < 0x20) {
                val allowedWs = allowWhitespaceControl && (ch == '\t' || ch == '\n' || ch == '\r')
                if (!allowedWs) {
                    throw SecurityException("Control character rejected in column '$col' of $table")
                }
            }
        }

        when {
            col in PATH_TEXT_COLUMNS -> {
                if (!isSafeManagedMediaPath(value)) {
                    throw SecurityException("Blocked vault or unsafe media path in $table.$col")
                }
                if (value.isNotEmpty()) {
                    SyncSecurityGuard.assertSyncPayloadSafe(syncScope = value)
                }
            }
            col == "sync_scope" -> {
                SyncSecurityGuard.assertSyncPayloadSafe(syncScope = value, payloadJson = value)
            }
            col == "payload_json" -> {
                SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = value)
            }
            col in IDENTIFIER_TEXT_COLUMNS -> {
                if (isPrimaryKey || value.isNotEmpty()) {
                    SyncSecurityGuard.assertSyncPayloadSafe(
                        entityId = value,
                        syncScope = value,
                        payloadJson = value,
                    )
                }
            }
            col in BASE64_BLOB_TEXT_COLUMNS -> {
                if (value.isNotEmpty()) {
                    SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = value)
                }
            }
            else -> {
                if (value.isNotEmpty()) {
                    SyncSecurityGuard.assertSyncPayloadSafe(
                        syncScope = value,
                        payloadJson = value,
                    )
                }
            }
        }
    }

    /**
     * 全部 18 张规范化 SQLite WAL 建表 DDL。
     * 注：CRDT 分布式同步允许子实体与父实体乱序到达，因此业务表保留逻辑外键并建覆盖索引避免乱序拒写。
     */
    fun allCreateTableSqls(): List<String> = listOf(
        """
        CREATE TABLE IF NOT EXISTS $TABLE_SPACES (
            space_id TEXT PRIMARY KEY NOT NULL,
            title TEXT NOT NULL DEFAULT '',
            key_epoch INTEGER NOT NULL DEFAULT 1,
            protocol_version INTEGER NOT NULL DEFAULT 1,
            sync_mode TEXT NOT NULL DEFAULT 'solo',
            media_policy TEXT NOT NULL DEFAULT 'thumb_first',
            updated_at_ms INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_SPACE_MEMBERS (
            member_id TEXT PRIMARY KEY NOT NULL,
            space_id TEXT NOT NULL,
            display_name TEXT NOT NULL DEFAULT '',
            accent_hex TEXT NOT NULL DEFAULT '#DDA8B3',
            is_self INTEGER NOT NULL DEFAULT 0,
            identity_pub_b64 TEXT NOT NULL DEFAULT '',
            joined_at_ms INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_MEMBER_DEVICES (
            device_id TEXT PRIMARY KEY NOT NULL,
            member_id TEXT NOT NULL,
            space_id TEXT NOT NULL,
            device_name TEXT NOT NULL DEFAULT '',
            form_factor TEXT NOT NULL DEFAULT 'phone',
            transport_pub_b64 TEXT NOT NULL DEFAULT '',
            last_seen_ms INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_ALBUMS (
            album_id TEXT PRIMARY KEY NOT NULL,
            space_id TEXT NOT NULL DEFAULT '$DEFAULT_SOLO_SPACE_ID',
            sync_scope TEXT NOT NULL DEFAULT 'shared',
            collab_mode TEXT NOT NULL DEFAULT 'co_manage',
            curator_member_id TEXT NOT NULL DEFAULT '',
            sort_key TEXT NOT NULL DEFAULT '',
            hlc TEXT NOT NULL DEFAULT '',
            deleted INTEGER NOT NULL DEFAULT 0,
            payload_json TEXT NOT NULL DEFAULT '{}',
            updated_at_ms INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_PHOTOS (
            photo_id TEXT PRIMARY KEY NOT NULL,
            album_id TEXT NOT NULL,
            sha256 TEXT NOT NULL DEFAULT '',
            owner_member_id TEXT NOT NULL DEFAULT '',
            sort_key TEXT NOT NULL DEFAULT '',
            taken_at_ms INTEGER NOT NULL DEFAULT 0,
            hlc TEXT NOT NULL DEFAULT '',
            deleted INTEGER NOT NULL DEFAULT 0,
            local_hidden INTEGER NOT NULL DEFAULT 0,
            protected_lock INTEGER NOT NULL DEFAULT 0,
            payload_json TEXT NOT NULL DEFAULT '{}',
            updated_at_ms INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_WHISPERS (
            whisper_id TEXT PRIMARY KEY NOT NULL,
            photo_id TEXT NOT NULL,
            author_member_id TEXT NOT NULL DEFAULT '',
            hlc TEXT NOT NULL DEFAULT '',
            deleted INTEGER NOT NULL DEFAULT 0,
            read_by_partner_ms INTEGER NOT NULL DEFAULT 0,
            payload_json TEXT NOT NULL DEFAULT '{}'
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_VOICE_NOTES (
            voice_id TEXT PRIMARY KEY NOT NULL,
            photo_id TEXT NOT NULL,
            author_member_id TEXT NOT NULL DEFAULT '',
            blob_sha256 TEXT NOT NULL DEFAULT '',
            duration_ms INTEGER NOT NULL DEFAULT 0,
            hlc TEXT NOT NULL DEFAULT '',
            deleted INTEGER NOT NULL DEFAULT 0,
            listened_by_partner_ms INTEGER NOT NULL DEFAULT 0,
            payload_json TEXT NOT NULL DEFAULT '{}'
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_PHOTO_PIN_NOTES (
            pin_id TEXT PRIMARY KEY NOT NULL,
            photo_id TEXT NOT NULL,
            author_member_id TEXT NOT NULL DEFAULT '',
            norm_x REAL NOT NULL DEFAULT 0.5,
            norm_y REAL NOT NULL DEFAULT 0.5,
            hlc TEXT NOT NULL DEFAULT '',
            deleted INTEGER NOT NULL DEFAULT 0,
            payload_json TEXT NOT NULL DEFAULT '{}'
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_BUCKET_ENTRIES (
            item_id TEXT PRIMARY KEY NOT NULL,
            hlc TEXT NOT NULL DEFAULT '',
            payload_json TEXT NOT NULL DEFAULT '{}',
            updated_at_ms INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_CAPSULES (
            capsule_id TEXT PRIMARY KEY NOT NULL,
            sender_member_id TEXT NOT NULL DEFAULT '',
            unlock_at_ms INTEGER NOT NULL DEFAULT 0,
            sealed_ciphertext_b64 TEXT NOT NULL DEFAULT '',
            hlc TEXT NOT NULL DEFAULT '',
            deleted INTEGER NOT NULL DEFAULT 0,
            payload_json TEXT NOT NULL DEFAULT '{}'
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_ANNIVERSARIES (
            anniversary_id TEXT PRIMARY KEY NOT NULL,
            hlc TEXT NOT NULL DEFAULT '',
            deleted INTEGER NOT NULL DEFAULT 0,
            payload_json TEXT NOT NULL DEFAULT '{}'
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_CO_TRIAGE_VOTES (
            session_id TEXT NOT NULL,
            photo_id TEXT NOT NULL,
            member_id TEXT NOT NULL,
            vote TEXT NOT NULL DEFAULT '',
            hlc TEXT NOT NULL DEFAULT '',
            PRIMARY KEY (session_id, photo_id, member_id)
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_SYNC_OPLOG (
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            op_id TEXT NOT NULL UNIQUE,
            space_id TEXT NOT NULL,
            protocol_version INTEGER NOT NULL DEFAULT 1,
            actor_member_id TEXT NOT NULL DEFAULT '',
            actor_device_id TEXT NOT NULL DEFAULT '',
            hlc TEXT NOT NULL DEFAULT '',
            entity_type TEXT NOT NULL,
            entity_id TEXT NOT NULL,
            op_kind TEXT NOT NULL,
            payload_json TEXT NOT NULL DEFAULT '{}',
            created_at_ms INTEGER NOT NULL DEFAULT 0,
            synced_mask INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_SYNC_PEER_CURSORS (
            peer_key TEXT PRIMARY KEY NOT NULL,
            transport_kind TEXT NOT NULL DEFAULT '',
            last_pushed_seq INTEGER NOT NULL DEFAULT 0,
            last_pulled_cursor TEXT NOT NULL DEFAULT '',
            updated_at_ms INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_MEDIA_BLOB_MANIFEST (
            blob_sha256 TEXT PRIMARY KEY NOT NULL,
            blob_kind TEXT NOT NULL DEFAULT 'photo',
            byte_length INTEGER NOT NULL DEFAULT 0,
            local_path TEXT NOT NULL DEFAULT '',
            thumb_path TEXT NOT NULL DEFAULT '',
            sync_state TEXT NOT NULL DEFAULT 'pending',
            updated_at_ms INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_SYNC_CHECKPOINTS (
            checkpoint_id TEXT PRIMARY KEY NOT NULL,
            space_id TEXT NOT NULL,
            up_to_seq INTEGER NOT NULL DEFAULT 0,
            op_count INTEGER NOT NULL DEFAULT 0,
            snapshot_sha256 TEXT NOT NULL DEFAULT '',
            created_at_ms INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_TRAFFIC_AUDIT_LOG (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            transport_kind TEXT NOT NULL,
            bytes_sent INTEGER NOT NULL DEFAULT 0,
            bytes_received INTEGER NOT NULL DEFAULT 0,
            recorded_at_ms INTEGER NOT NULL DEFAULT 0
        )
        """.trimIndent(),
        """
        CREATE TABLE IF NOT EXISTS $TABLE_RELATIONAL_META (
            meta_key TEXT PRIMARY KEY NOT NULL,
            meta_value TEXT NOT NULL
        )
        """.trimIndent(),
    )

    /** 流量审计时间窗口聚合专用覆盖索引 DDL（v2 迁移新增，保持 allCreateIndexSqls 16 条基线兼容）。 */
    const val CREATE_TRAFFIC_TIME_INDEX_SQL =
        "CREATE INDEX IF NOT EXISTS idx_traffic_audit_recorded_at ON $TABLE_TRAFFIC_AUDIT_LOG(recorded_at_ms DESC, transport_kind)"

    /** 全库额外迁移索引 DDL。 */
    fun allExtraMigrationIndexSqls(): List<String> = listOf(
        CREATE_TRAFFIC_TIME_INDEX_SQL,
    )

    /** 全库高频查询索引 DDL。 */
    fun allCreateIndexSqls(): List<String> = listOf(
        "CREATE INDEX IF NOT EXISTS idx_space_members_space ON $TABLE_SPACE_MEMBERS(space_id)",
        "CREATE INDEX IF NOT EXISTS idx_member_devices_member_space ON $TABLE_MEMBER_DEVICES(member_id, space_id)",
        "CREATE INDEX IF NOT EXISTS idx_albums_space_deleted_sort ON $TABLE_ALBUMS(space_id, deleted, sort_key)",
        "CREATE INDEX IF NOT EXISTS idx_photos_album_deleted_sort ON $TABLE_PHOTOS(album_id, deleted, sort_key)",
        "CREATE INDEX IF NOT EXISTS idx_photos_sha256 ON $TABLE_PHOTOS(sha256)",
        "CREATE INDEX IF NOT EXISTS idx_photos_deleted_taken ON $TABLE_PHOTOS(deleted, taken_at_ms DESC)",
        "CREATE INDEX IF NOT EXISTS idx_whispers_photo_deleted_hlc ON $TABLE_WHISPERS(photo_id, deleted, hlc)",
        "CREATE INDEX IF NOT EXISTS idx_voice_notes_photo_deleted_hlc ON $TABLE_VOICE_NOTES(photo_id, deleted, hlc)",
        "CREATE INDEX IF NOT EXISTS idx_photo_pin_notes_photo_deleted ON $TABLE_PHOTO_PIN_NOTES(photo_id, deleted)",
        "CREATE INDEX IF NOT EXISTS idx_capsules_deleted_unlock ON $TABLE_CAPSULES(deleted, unlock_at_ms)",
        "CREATE INDEX IF NOT EXISTS idx_co_triage_session_photo ON $TABLE_CO_TRIAGE_VOTES(session_id, photo_id)",
        "CREATE INDEX IF NOT EXISTS idx_sync_oplog_space_seq ON $TABLE_SYNC_OPLOG(space_id, seq)",
        "CREATE INDEX IF NOT EXISTS idx_sync_oplog_entity_hlc ON $TABLE_SYNC_OPLOG(entity_type, entity_id, hlc)",
        "CREATE INDEX IF NOT EXISTS idx_media_blob_state_kind ON $TABLE_MEDIA_BLOB_MANIFEST(sync_state, blob_kind)",
        "CREATE INDEX IF NOT EXISTS idx_sync_checkpoints_space_seq ON $TABLE_SYNC_CHECKPOINTS(space_id, up_to_seq DESC)",
        "CREATE INDEX IF NOT EXISTS idx_traffic_audit_transport_time ON $TABLE_TRAFFIC_AUDIT_LOG(transport_kind, recorded_at_ms DESC)",
    )

    /**
     * 纯函数汇总实时流量审计数据（支持时间窗口过滤、负数钳制与按传输通道分桶统计）。
     */
    fun summarizeTrafficAudit(
        entries: List<TrafficAuditEntry>,
        sinceMs: Long = 0L,
    ): TrafficAuditSummary {
        var totalSent = 0L
        var totalRecv = 0L
        var totalRecords = 0
        var latestTs = 0L
        val sentByKind = LinkedHashMap<String, Long>()
        val recvByKind = LinkedHashMap<String, Long>()
        val countByKind = LinkedHashMap<String, Int>()

        for (entry in entries) {
            if (entry.recordedAtMs < sinceMs) continue
            val kind = normalizeTransportKind(entry.transportKind)
            val sent = entry.bytesSent.coerceAtLeast(0L)
            val recv = entry.bytesReceived.coerceAtLeast(0L)
            totalSent += sent
            totalRecv += recv
            totalRecords++
            if (entry.recordedAtMs > latestTs) latestTs = entry.recordedAtMs

            sentByKind[kind] = (sentByKind[kind] ?: 0L) + sent
            recvByKind[kind] = (recvByKind[kind] ?: 0L) + recv
            countByKind[kind] = (countByKind[kind] ?: 0) + 1
        }

        val byTransport = LinkedHashMap<String, TransportTrafficTotal>(sentByKind.size)
        for (kind in sentByKind.keys) {
            byTransport[kind] = TransportTrafficTotal(
                transportKind = kind,
                bytesSent = sentByKind[kind] ?: 0L,
                bytesReceived = recvByKind[kind] ?: 0L,
                recordCount = countByKind[kind] ?: 0,
            )
        }

        return TrafficAuditSummary(
            totalBytesSent = totalSent,
            totalBytesReceived = totalRecv,
            totalBytes = totalSent + totalRecv,
            recordCount = totalRecords,
            byTransport = byTransport,
            latestRecordedAtMs = latestTs,
        )
    }

    fun normalizeTransportKind(raw: String?): String {
        val clean = raw?.trim()?.lowercase(Locale.US).orEmpty()
        return if (clean.isEmpty()) "unknown" else clean
    }

    /**
     * 老库（V8/V9/V10 `library_state.json`）无损迁移计数与行提取解析器（纯 Kotlin，零 Android/org.json 依赖）。
     *
     * 安全保证（P0-N11）：
     * - 剥离 `albums.payload_json` 中的整册 `photos` 数组并剔除所有暗室照片与本机绝对路径（含 `bgmPath`/`motionVideoPath`/`voicePath`），
     *   绝不把原始 `albumObj.rawSlice` 直接落库；
     * - 保留原相册的 `sync_scope` 与 `collab_mode`，不硬编码覆盖；
     * - 清洗 `photos.payload_json` 中的 `/data/user/` 等本机绝对路径；
     * - 自动过滤任何暗室（Vault）特征条目并容错跳过残缺项，绝不抛异常。
     */
    fun parseLegacyLibraryJson(
        rawJson: String?,
        defaultSpaceId: String = DEFAULT_SOLO_SPACE_ID,
    ): LegacySnapshotParseResult {
        if (rawJson.isNullOrBlank()) {
            return LegacySnapshotParseResult(
                ok = false,
                albumCount = 0,
                photoCount = 0,
                skippedCount = 0,
                albums = emptyList(),
                errorCode = "empty_json",
            )
        }
        return try {
            val root = MinimalJsonParser(rawJson).parseRoot()
            if (root !is JsonNode.Obj) {
                return LegacySnapshotParseResult(
                    ok = false,
                    albumCount = 0,
                    photoCount = 0,
                    skippedCount = 0,
                    albums = emptyList(),
                    errorCode = "root_not_object",
                )
            }
            val albumsNode = root.fields["albums"] as? JsonNode.Arr
                ?: return LegacySnapshotParseResult(
                    ok = true,
                    albumCount = 0,
                    photoCount = 0,
                    skippedCount = 0,
                    albums = emptyList(),
                )

            val parsedAlbums = ArrayList<LegacyAlbumRow>(albumsNode.items.size)
            var totalPhotos = 0
            var skipped = 0

            for ((albumIdx, item) in albumsNode.items.withIndex()) {
                val albumObj = item as? JsonNode.Obj
                if (albumObj == null) {
                    skipped++
                    continue
                }
                val albumId = (albumObj.stringField("albumId") ?: albumObj.stringField("id"))?.trim().orEmpty()
                if (albumId.isEmpty() || !isSafeIdentifierText(albumId)) {
                    skipped++
                    continue
                }
                if (hasVaultFlagOrScope(albumObj)) {
                    skipped++
                    continue
                }
                val rawSyncScope = (albumObj.stringField("syncScope") ?: albumObj.stringField("sync_scope"))?.trim()
                if (rawSyncScope != null && rawSyncScope.isNotEmpty() && !isSafeScopeOrMode(rawSyncScope)) {
                    skipped++
                    continue
                }
                val resolvedSyncScope = rawSyncScope?.takeIf { it.isNotEmpty() } ?: "shared"

                val rawCollabMode = (albumObj.stringField("collabMode") ?: albumObj.stringField("collab_mode"))?.trim()
                if (rawCollabMode != null && rawCollabMode.isNotEmpty() && !isSafeScopeOrMode(rawCollabMode)) {
                    skipped++
                    continue
                }
                val resolvedCollabMode = rawCollabMode?.takeIf { it.isNotEmpty() } ?: "co_manage"

                val albumUpdatedAt = albumObj.longField("updatedAtMs")
                    ?: albumObj.longField("createdAtMs")
                    ?: 0L
                val albumSortKey = albumObj.stringField("sortKey")?.takeIf { it.isNotBlank() && isSafeScopeOrMode(it) }
                    ?: formatIndexSortKey(albumIdx)

                val sanitizedAlbumPayload = buildSanitizedPayloadJson(
                    obj = albumObj,
                    excludeKeys = setOf("photos"),
                )
                if (sanitizedAlbumPayload == null) {
                    skipped++
                    continue
                }
                val albumSafe = try {
                    SyncSecurityGuard.assertSyncPayloadSafe(
                        entityType = TABLE_ALBUMS,
                        entityId = albumId,
                        syncScope = resolvedSyncScope,
                        payloadJson = sanitizedAlbumPayload,
                    )
                    true
                } catch (_: SecurityException) {
                    false
                }
                if (!albumSafe) {
                    skipped++
                    continue
                }

                val rawPhotosNode = albumObj.fields["photos"] as? JsonNode.Arr
                val parsedPhotos = ArrayList<LegacyPhotoRow>(rawPhotosNode?.items?.size ?: 0)
                if (rawPhotosNode != null) {
                    for ((photoIdx, photoNode) in rawPhotosNode.items.withIndex()) {
                        val photoObj = photoNode as? JsonNode.Obj
                        if (photoObj == null) {
                            skipped++
                            continue
                        }
                        val photoId = (photoObj.stringField("id") ?: photoObj.stringField("photoId"))?.trim().orEmpty()
                        if (photoId.isEmpty() || !isSafeIdentifierText(photoId)) {
                            skipped++
                            continue
                        }
                        if (hasVaultFlagOrScope(photoObj) || hasVaultPathField(photoObj)) {
                            skipped++
                            continue
                        }
                        val sanitizedPhotoPayload = buildSanitizedPayloadJson(photoObj)
                        if (sanitizedPhotoPayload == null) {
                            skipped++
                            continue
                        }
                        val photoSafe = try {
                            SyncSecurityGuard.assertSyncPayloadSafe(
                                entityType = TABLE_PHOTOS,
                                entityId = photoId,
                                payloadJson = sanitizedPhotoPayload,
                            )
                            true
                        } catch (_: SecurityException) {
                            false
                        }
                        if (!photoSafe) {
                            skipped++
                            continue
                        }

                        val rawSha = photoObj.stringField("sha256")?.trim()?.lowercase(Locale.US).orEmpty()
                        val sha = if (rawSha.isEmpty() || isValidBlobSha256(rawSha)) rawSha else ""
                        val takenAt = photoObj.longField("takenAtMs")
                            ?: photoObj.longField("capturedAtEpochMs")
                            ?: photoObj.longField("createdAtMs")
                            ?: 0L
                        val updatedAt = photoObj.longField("updatedAtMs")
                            ?: photoObj.longField("createdAtMs")
                            ?: takenAt
                        val photoSortKey = photoObj.stringField("sortKey")?.takeIf { it.isNotBlank() && isSafeScopeOrMode(it) }
                            ?: formatIndexSortKey(photoIdx)
                        parsedPhotos.add(
                            LegacyPhotoRow(
                                photoId = photoId,
                                albumId = albumId,
                                sha256 = sha,
                                sortKey = photoSortKey,
                                takenAtMs = takenAt,
                                updatedAtMs = updatedAt,
                                payloadJson = sanitizedPhotoPayload,
                            ),
                        )
                    }
                }
                totalPhotos += parsedPhotos.size
                parsedAlbums.add(
                    LegacyAlbumRow(
                        albumId = albumId,
                        spaceId = defaultSpaceId,
                        sortKey = albumSortKey,
                        updatedAtMs = albumUpdatedAt,
                        payloadJson = sanitizedAlbumPayload,
                        photos = parsedPhotos,
                        syncScope = resolvedSyncScope,
                        collabMode = resolvedCollabMode,
                    ),
                )
            }

            LegacySnapshotParseResult(
                ok = true,
                albumCount = parsedAlbums.size,
                photoCount = totalPhotos,
                skippedCount = skipped,
                albums = parsedAlbums,
            )
        } catch (_: Throwable) {
            LegacySnapshotParseResult(
                ok = false,
                albumCount = 0,
                photoCount = 0,
                skippedCount = 0,
                albums = emptyList(),
                errorCode = "corrupt_json",
            )
        }
    }

    private fun isSafeIdentifierText(raw: String): Boolean {
        if (raw.isEmpty() || looksLikeVaultText(raw)) return false
        return try {
            SyncSecurityGuard.assertSyncPayloadSafe(entityId = raw, syncScope = raw)
            true
        } catch (_: SecurityException) {
            false
        }
    }

    private fun isSafeScopeOrMode(raw: String): Boolean {
        if (raw.isEmpty() || looksLikeVaultText(raw)) return false
        for (ch in raw) {
            if (ch.code < 0x20 || ch.code == 0x7F) return false
        }
        return try {
            SyncSecurityGuard.assertSyncPayloadSafe(syncScope = raw, payloadJson = raw)
            true
        } catch (_: SecurityException) {
            false
        }
    }

    private fun hasVaultFlagOrScope(obj: JsonNode.Obj): Boolean {
        if (obj.boolField("isVault") == true || obj.boolField("is_vault") == true) return true
        val vaultMode = (obj.stringField("vaultMode") ?: obj.stringField("vault_mode"))?.trim().orEmpty()
        if (vaultMode.isNotEmpty() && !vaultMode.equals("none", ignoreCase = true)) return true
        val syncScope = (obj.stringField("syncScope") ?: obj.stringField("sync_scope") ?: obj.stringField("scope")).orEmpty()
        if (looksLikeVaultText(syncScope)) return true
        return false
    }

    private fun hasVaultPathField(obj: JsonNode.Obj): Boolean {
        for (key in LEGACY_VAULT_CHECK_PATH_KEYS) {
            val pathVal = obj.stringField(key) ?: continue
            if (pathVal.isEmpty()) continue
            if (!isSafeManagedMediaPath(pathVal)) return true
        }
        return false
    }

    private fun buildSanitizedPayloadJson(
        obj: JsonNode.Obj,
        excludeKeys: Set<String> = emptySet(),
    ): String? {
        val sanitized = sanitizeJsonObject(obj, excludeKeys, depth = 0) ?: return null
        val json = serializeJsonNode(sanitized)
        if (json.toByteArray(StandardCharsets.UTF_8).size > MAX_SYNC_PAYLOAD_BYTES) return null
        return json
    }

    private fun sanitizeJsonObject(
        obj: JsonNode.Obj,
        excludeKeys: Set<String>,
        depth: Int,
    ): JsonNode.Obj? {
        if (depth > 32) return null
        val out = LinkedHashMap<String, JsonNode>(obj.fields.size)
        for ((key, value) in obj.fields) {
            if (key in excludeKeys) continue
            val keyLower = key.lowercase(Locale.US)
            if (keyLower.contains("vault") || keyLower.contains("decoy")) continue
            val cleaned = sanitizeJsonNode(key, value, depth + 1) ?: continue
            out[key] = cleaned
        }
        return JsonNode.Obj(out, "")
    }

    private fun sanitizeJsonNode(
        parentKey: String?,
        node: JsonNode,
        depth: Int,
    ): JsonNode? {
        if (depth > 32) return null
        return when (node) {
            is JsonNode.Obj -> sanitizeJsonObject(node, emptySet(), depth)
            is JsonNode.Arr -> {
                val list = ArrayList<JsonNode>(node.items.size)
                for (item in node.items) {
                    val cleaned = sanitizeJsonNode(null, item, depth + 1) ?: continue
                    list.add(cleaned)
                }
                JsonNode.Arr(list)
            }
            is JsonNode.Str -> {
                val cleaned = sanitizeLegacyStringValue(parentKey, node.value) ?: return null
                JsonNode.Str(cleaned)
            }
            is JsonNode.Num, is JsonNode.Bool, JsonNode.Null -> node
        }
    }

    private fun sanitizeLegacyStringValue(parentKey: String?, raw: String): String? {
        if (raw.indexOf('\u0000') >= 0) return null
        val lower = raw.lowercase(Locale.US)
        if (looksLikeVaultText(lower) || !isSafeManagedMediaPathIfPathLike(parentKey, raw)) {
            return null
        }
        val looksLikeAbsPath = isAbsoluteLocalPath(raw)
        if (!looksLikeAbsPath) {
            return raw
        }
        val normalized = raw.trim().replace('\\', '/')
        val normalizedLower = normalized.lowercase(Locale.US)
        for (prefix in SAFE_RELATIVE_MEDIA_PREFIXES) {
            val idx = normalizedLower.indexOf("/$prefix")
            if (idx >= 0) {
                val rel = normalized.substring(idx + 1)
                if (isSafeManagedMediaPath(rel) && !SyncSecurityGuard.isVaultOrUnsafePath(rel)) {
                    return rel
                }
            }
        }
        // 无法归一化为安全相对路径的本机绝对路径直接剥离，杜绝 /data/user/ 等绝对路径泄露
        return null
    }

    private fun isSafeManagedMediaPathIfPathLike(parentKey: String?, raw: String): Boolean {
        val keyLower = parentKey?.lowercase(Locale.US).orEmpty()
        val isPathKey = keyLower.endsWith("path") || keyLower.endsWith("uri") || keyLower.endsWith("file")
        if (isPathKey || isAbsoluteLocalPath(raw) || raw.contains("..")) {
            return isSafeManagedMediaPath(raw)
        }
        return true
    }

    private fun isAbsoluteLocalPath(raw: String): Boolean {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return false
        val normalized = trimmed.replace('\\', '/')
        val lower = normalized.lowercase(Locale.US)
        if (ABSOLUTE_SYSTEM_PATH_FRAGMENTS.any { lower.contains(it) }) return true
        if (WINDOWS_DRIVE_REGEX.containsMatchIn(trimmed)) return true
        return false
    }

    private fun serializeJsonNode(node: JsonNode): String {
        val sb = StringBuilder(128)
        appendJsonNode(sb, node)
        return sb.toString()
    }

    private fun appendJsonNode(sb: StringBuilder, node: JsonNode) {
        when (node) {
            is JsonNode.Obj -> {
                sb.append('{')
                var first = true
                for ((k, v) in node.fields) {
                    if (!first) sb.append(',')
                    first = false
                    appendJsonString(sb, k)
                    sb.append(':')
                    appendJsonNode(sb, v)
                }
                sb.append('}')
            }
            is JsonNode.Arr -> {
                sb.append('[')
                for (i in node.items.indices) {
                    if (i > 0) sb.append(',')
                    appendJsonNode(sb, node.items[i])
                }
                sb.append(']')
            }
            is JsonNode.Str -> appendJsonString(sb, node.value)
            is JsonNode.Num -> sb.append(node.raw)
            is JsonNode.Bool -> sb.append(if (node.value) "true" else "false")
            JsonNode.Null -> sb.append("null")
        }
    }

    private fun appendJsonString(sb: StringBuilder, raw: String) {
        sb.append('"')
        for (ch in raw) {
            when (ch) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> {
                    if (ch.code < 0x20) {
                        sb.append(String.format(Locale.US, "\\u%04x", ch.code))
                    } else {
                        sb.append(ch)
                    }
                }
            }
        }
        sb.append('"')
    }

    private fun formatIndexSortKey(index: Int): String =
        String.format(Locale.US, "a%08d", index.coerceAtLeast(0))

    private fun looksLikeVaultText(raw: String): Boolean {
        if (raw.isEmpty()) return false
        var candidate = raw
        for (round in 0..4) {
            val lower = candidate.lowercase(Locale.US)
            if (lower.contains("vault") ||
                lower.contains(".wyvm") ||
                lower.endsWith(".wyv") ||
                lower.contains(".wyv/") ||
                lower.contains(".wyv.") ||
                lower.contains("decoy")
            ) {
                return true
            }
            val next = decodePercentOnce(candidate)
            if (next == candidate) break
            candidate = next
        }
        return false
    }

    private fun decodePercentOnce(raw: String): String {
        if (!raw.contains('%')) return raw
        val sb = StringBuilder(raw.length)
        var i = 0
        while (i < raw.length) {
            val ch = raw[i]
            if (ch == '%' && i + 2 < raw.length) {
                val hi = hexDigit(raw[i + 1])
                val lo = hexDigit(raw[i + 2])
                if (hi >= 0 && lo >= 0) {
                    sb.append(((hi shl 4) or lo).toChar())
                    i += 3
                    continue
                }
            }
            sb.append(ch)
            i++
        }
        return sb.toString()
    }

    private fun hexDigit(ch: Char): Int = when (ch) {
        in '0'..'9' -> ch - '0'
        in 'a'..'f' -> ch - 'a' + 10
        in 'A'..'F' -> ch - 'A' + 10
        else -> -1
    }

    // -------------------------------------------------------------------------
    // 零依赖 RFC 8259 轻量 JSON 解析器（专供纯 JVM 老库迁移解析使用）
    // -------------------------------------------------------------------------
    private sealed class JsonNode {
        data class Obj(val fields: Map<String, JsonNode>, val rawSlice: String) : JsonNode() {
            fun stringField(key: String): String? = (fields[key] as? Str)?.value
            fun longField(key: String): Long? = (fields[key] as? Num)?.asLongOrNull()
            fun boolField(key: String): Boolean? = (fields[key] as? Bool)?.value
        }

        data class Arr(val items: List<JsonNode>) : JsonNode()
        data class Str(val value: String) : JsonNode()
        data class Num(val raw: String) : JsonNode() {
            fun asLongOrNull(): Long? = raw.toLongOrNull() ?: raw.toDoubleOrNull()?.toLong()
        }

        data class Bool(val value: Boolean) : JsonNode()
        object Null : JsonNode()
    }

    private class MinimalJsonParser(private val src: String) {
        private var pos: Int = 0
        private val len: Int = src.length

        fun parseRoot(): JsonNode {
            skipWhitespace()
            val value = parseValue(0)
            skipWhitespace()
            if (pos != len) throw IllegalArgumentException("Trailing characters in JSON")
            return value
        }

        private fun parseValue(depth: Int): JsonNode {
            if (depth > 64) throw IllegalArgumentException("JSON nesting too deep")
            skipWhitespace()
            if (pos >= len) throw IllegalArgumentException("Unexpected end of JSON")
            return when (src[pos]) {
                '{' -> parseObject(depth + 1)
                '[' -> parseArray(depth + 1)
                '"' -> JsonNode.Str(parseString())
                't' -> {
                    expectLiteral("true")
                    JsonNode.Bool(true)
                }
                'f' -> {
                    expectLiteral("false")
                    JsonNode.Bool(false)
                }
                'n' -> {
                    expectLiteral("null")
                    JsonNode.Null
                }
                '-', in '0'..'9' -> JsonNode.Num(parseNumber())
                else -> throw IllegalArgumentException("Unexpected JSON token at $pos")
            }
        }

        private fun parseObject(depth: Int): JsonNode.Obj {
            val start = pos
            pos++ // '{'
            val map = LinkedHashMap<String, JsonNode>()
            skipWhitespace()
            if (pos < len && src[pos] == '}') {
                pos++
                return JsonNode.Obj(map, src.substring(start, pos))
            }
            while (true) {
                skipWhitespace()
                if (pos >= len || src[pos] != '"') throw IllegalArgumentException("Expected string key")
                val key = parseString()
                skipWhitespace()
                if (pos >= len || src[pos] != ':') throw IllegalArgumentException("Expected ':'")
                pos++
                val value = parseValue(depth)
                map[key] = value
                skipWhitespace()
                if (pos >= len) throw IllegalArgumentException("Unterminated JSON object")
                when (src[pos]) {
                    ',' -> pos++
                    '}' -> {
                        pos++
                        return JsonNode.Obj(map, src.substring(start, pos))
                    }
                    else -> throw IllegalArgumentException("Expected ',' or '}'")
                }
            }
        }

        private fun parseArray(depth: Int): JsonNode.Arr {
            pos++ // '['
            val list = ArrayList<JsonNode>()
            skipWhitespace()
            if (pos < len && src[pos] == ']') {
                pos++
                return JsonNode.Arr(list)
            }
            while (true) {
                list.add(parseValue(depth))
                skipWhitespace()
                if (pos >= len) throw IllegalArgumentException("Unterminated JSON array")
                when (src[pos]) {
                    ',' -> pos++
                    ']' -> {
                        pos++
                        return JsonNode.Arr(list)
                    }
                    else -> throw IllegalArgumentException("Expected ',' or ']'")
                }
            }
        }

        private fun parseString(): String {
            pos++ // opening '"'
            val sb = StringBuilder()
            while (pos < len) {
                val ch = src[pos++]
                when (ch) {
                    '"' -> return sb.toString()
                    '\\' -> {
                        if (pos >= len) throw IllegalArgumentException("Unterminated escape")
                        when (val esc = src[pos++]) {
                            '"' -> sb.append('"')
                            '\\' -> sb.append('\\')
                            '/' -> sb.append('/')
                            'b' -> sb.append('\b')
                            'f' -> sb.append('\u000C')
                            'n' -> sb.append('\n')
                            'r' -> sb.append('\r')
                            't' -> sb.append('\t')
                            'u' -> {
                                if (pos + 4 > len) throw IllegalArgumentException("Incomplete unicode escape")
                                val hex = src.substring(pos, pos + 4)
                                val codePoint = hex.toIntOrNull(16)
                                    ?: throw IllegalArgumentException("Invalid unicode escape")
                                sb.append(codePoint.toChar())
                                pos += 4
                            }
                            else -> throw IllegalArgumentException("Invalid escape char: $esc")
                        }
                    }
                    else -> {
                        if (ch.code < 0x20) throw IllegalArgumentException("Unescaped control character in string")
                        sb.append(ch)
                    }
                }
            }
            throw IllegalArgumentException("Unterminated JSON string")
        }

        private fun parseNumber(): String {
            val start = pos
            if (pos < len && src[pos] == '-') pos++
            if (pos >= len || src[pos] !in '0'..'9') throw IllegalArgumentException("Invalid number")
            if (src[pos] == '0') {
                pos++
            } else {
                while (pos < len && src[pos] in '0'..'9') pos++
            }
            if (pos < len && src[pos] == '.') {
                pos++
                if (pos >= len || src[pos] !in '0'..'9') throw IllegalArgumentException("Invalid fraction")
                while (pos < len && src[pos] in '0'..'9') pos++
            }
            if (pos < len && (src[pos] == 'e' || src[pos] == 'E')) {
                pos++
                if (pos < len && (src[pos] == '+' || src[pos] == '-')) pos++
                if (pos >= len || src[pos] !in '0'..'9') throw IllegalArgumentException("Invalid exponent")
                while (pos < len && src[pos] in '0'..'9') pos++
            }
            return src.substring(start, pos)
        }

        private fun expectLiteral(lit: String) {
            if (pos + lit.length > len || !src.regionMatches(pos, lit, 0, lit.length)) {
                throw IllegalArgumentException("Expected literal $lit")
            }
            pos += lit.length
        }

        private fun skipWhitespace() {
            while (pos < len) {
                when (src[pos]) {
                    ' ', '\t', '\r', '\n' -> pos++
                    else -> return
                }
            }
        }
    }
}

/**
 * 《与你同框》V11.0 真·行级 SQLite WAL 关系数据库引擎（`withyou_relational_v11.db`）。
 *
 * - 在 `onConfigure` 启用 WAL 模式、外键约束、`PRAGMA synchronous=NORMAL` 与 3s 锁等待；
 * - 提供 O(1) 单行实体 upsert、幂等 OpLog 追加与游标查询、对端游标持久化、媒体清单管理、
 *   实时流量审计读写以及老库 JSON 幂等迁移导入；
 * - 全部公开接口捕获异常并写入脱敏诊断缓冲，绝不向上抛出未捕获崩溃。
 */
class LibraryRelationalDb(
    context: Context,
    private val errorReporter: ((module: String, action: String, code: String) -> Unit)? = null,
) : SQLiteOpenHelper(
    context.applicationContext,
    LibraryRelationalSpec.DB_NAME,
    null,
    LibraryRelationalSpec.DB_VERSION,
) {
    private val walEnabled = AtomicBoolean(false)
    private val foreignKeysEnabled = AtomicBoolean(false)
    private val diagnosticLock = Any()
    private val recentDiagnostics = ArrayDeque<Map<String, Any>>(MAX_DIAGNOSTIC_ENTRIES)

    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        try {
            walEnabled.set(db.enableWriteAheadLogging())
        } catch (_: Throwable) {
            walEnabled.set(false)
        }
        try {
            db.setForeignKeyConstraintsEnabled(true)
            foreignKeysEnabled.set(true)
        } catch (_: Throwable) {
            try {
                db.execSQL("PRAGMA foreign_keys=ON")
                foreignKeysEnabled.set(true)
            } catch (_: Throwable) {
                foreignKeysEnabled.set(false)
            }
        }
        try {
            db.rawQuery("PRAGMA synchronous=NORMAL", null).use { it.moveToFirst() }
        } catch (_: Throwable) {
        }
        try {
            db.rawQuery("PRAGMA busy_timeout=3000", null).use { it.moveToFirst() }
        } catch (_: Throwable) {
        }
        try {
            db.rawQuery("PRAGMA secure_delete=ON", null).use { it.moveToFirst() }
        } catch (_: Throwable) {
        }
    }

    override fun onCreate(db: SQLiteDatabase) {
        for (sql in LibraryRelationalSpec.allCreateTableSqls()) {
            db.execSQL(sql)
        }
        for (sql in LibraryRelationalSpec.allCreateIndexSqls()) {
            db.execSQL(sql)
        }
        for (sql in LibraryRelationalSpec.allExtraMigrationIndexSqls()) {
            db.execSQL(sql)
        }
        val nowMs = System.currentTimeMillis()
        putMetaInternal(db, "schema_engine", LibraryRelationalSpec.SCHEMA_ENGINE_TAG)
        putMetaInternal(db, "schema_version", LibraryRelationalSpec.DB_VERSION.toString())
        putMetaInternal(db, "created_at_ms", nowMs.toString())
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // 严格升级：任一建表/建索引步骤失败必须记录脱敏诊断并抛出以触发 SQLiteOpenHelper 回滚，绝不静默吞错提交残缺 Schema
        try {
            for (sql in LibraryRelationalSpec.allCreateTableSqls()) {
                db.execSQL(sql)
            }
            for (sql in LibraryRelationalSpec.allCreateIndexSqls()) {
                db.execSQL(sql)
            }
            for (sql in LibraryRelationalSpec.allExtraMigrationIndexSqls()) {
                db.execSQL(sql)
            }
            putMetaInternal(db, "schema_version", newVersion.toString())
        } catch (error: Throwable) {
            val code = classifyErrorCode(error)
            recordDiagnostic("on_upgrade", code)
            Log.e(TAG, "Schema upgrade failed ($oldVersion->$newVersion): $code")
            throw error
        }
    }

    /**
     * O(1) 行级实体 Upsert：
     * - 严格全列白名单、类型校验与逐列独立 `SyncSecurityGuard` 拦截（绝不静默跳过非法列或非 String 绕过）；
     * - 进程级锁与事务内按主键先 `UPDATE`（仅更新传入的非主键列），未命中再 `INSERT`，彻底杜绝 `CONFLICT_REPLACE` 抹列。
     */
    fun upsertEntityRow(
        table: String,
        columns: Map<String, Any?>,
    ): Boolean {
        if (!LibraryRelationalSpec.isAllowedEntityTable(table)) {
            recordDiagnostic("upsert_entity_row", "disallowed_table")
            return false
        }
        try {
            LibraryRelationalSpec.validateEntityRowColumns(table, columns)
        } catch (_: SecurityException) {
            recordDiagnostic("upsert_entity_row", "security_blocked")
            return false
        } catch (_: IllegalArgumentException) {
            recordDiagnostic("upsert_entity_row", "invalid_argument")
            return false
        }

        val pkCols = LibraryRelationalSpec.primaryKeyColumnsOf(table)
        val pkSet = pkCols.toSet()
        val fullValues = ContentValues()
        val updateValues = ContentValues()
        for ((col, rawVal) in columns) {
            putTypedColumnValue(fullValues, col, rawVal)
            if (col !in pkSet) {
                putTypedColumnValue(updateValues, col, rawVal)
            }
        }
        if (fullValues.size() == 0) {
            return false
        }

        val whereClause = pkCols.joinToString(" AND ") { "$it = ?" }
        val whereArgs = Array(pkCols.size) { idx -> columns[pkCols[idx]] as String }

        return synchronized(processDbLock) {
            try {
                val db = writableDatabase
                var ok = false
                db.beginTransactionNonExclusive()
                try {
                    ok = upsertInTransactionLocked(
                        db = db,
                        table = table,
                        fullValues = fullValues,
                        updateValues = updateValues,
                        whereClause = whereClause,
                        whereArgs = whereArgs,
                    )
                    if (ok) {
                        db.setTransactionSuccessful()
                    }
                } finally {
                    db.endTransaction()
                }
                ok
            } catch (error: Throwable) {
                recordDiagnostic("upsert_entity_row", classifyErrorCode(error))
                false
            }
        }
    }

    /**
     * 严格表名/主键白名单校验后按主键删除单行实体，返回实际删除行数（非法或失败返回 0）。
     */
    fun deleteEntityRow(
        tableName: String,
        primaryKeyColumn: String,
        primaryKeyValue: String,
    ): Int {
        val safeTable = tableName.trim()
        val safePkCol = primaryKeyColumn.trim()
        if (!LibraryRelationalSpec.isAllowedEntityTable(safeTable)) {
            recordDiagnostic("delete_entity_row", "disallowed_table")
            return 0
        }
        if (!LibraryRelationalSpec.isAllowedPrimaryKeyColumn(safeTable, safePkCol) ||
            !LibraryRelationalSpec.isAllowedColumn(safeTable, safePkCol)
        ) {
            recordDiagnostic("delete_entity_row", "invalid_argument")
            return 0
        }
        if (primaryKeyValue.isEmpty() || primaryKeyValue.any { it.code < 0x20 || it.code == 0x7F }) {
            recordDiagnostic("delete_entity_row", "invalid_argument")
            return 0
        }
        return synchronized(processDbLock) {
            try {
                val db = writableDatabase
                var deleted = 0
                db.beginTransactionNonExclusive()
                try {
                    deleted = sqliteDelete(db, safeTable, "$safePkCol = ?", arrayOf(primaryKeyValue))
                    db.setTransactionSuccessful()
                } finally {
                    db.endTransaction()
                }
                deleted.coerceAtLeast(0)
            } catch (error: Throwable) {
                recordDiagnostic("delete_entity_row", classifyErrorCode(error))
                0
            }
        }
    }

    /**
     * 在进程锁与单事务内清空全部 18 张业务/同步/审计/元数据表并执行 `PRAGMA wal_checkpoint(TRUNCATE)`。
     */
    fun clearAll(): Boolean {
        return synchronized(processDbLock) {
            try {
                val db = writableDatabase
                db.beginTransactionNonExclusive()
                try {
                    for (table in LibraryRelationalSpec.ALL_TABLE_NAMES) {
                        sqliteDeleteAll(db, table)
                    }
                    try {
                        db.execSQL("DELETE FROM sqlite_sequence")
                    } catch (_: Throwable) {
                        // 若尚未产生 AUTOINCREMENT 序列行则 sqlite_sequence 可能不存在，安全忽略
                    }
                    db.setTransactionSuccessful()
                } finally {
                    db.endTransaction()
                }
                try {
                    db.rawQuery("PRAGMA wal_checkpoint(TRUNCATE)", null).use { it.moveToFirst() }
                } catch (_: Throwable) {
                }
                true
            } catch (error: Throwable) {
                recordDiagnostic("clear_all", classifyErrorCode(error))
                false
            }
        }
    }

    /**
     * 幂等追加一条 CRDT 同步操作日志（按 `op_id UNIQUE` 去重）。
     * 全字段过 `SyncSecurityGuard`（含 `opKind`/`actorMemberId`/`actorDeviceId`/`hlc`/`entityType`/`entityId`/`payloadJson`），
     * 并硬限 `payloadJson` UTF-8 字节上限 `<= 512 KiB`。
     * 成功返回数据库自增 `seq`（> 0）；重复 `op_id` 返回已存在的 `seq`；失败返回 `-1L`。
     */
    fun appendSyncOp(op: LibraryRelationalSpec.SyncOpRecord): Long {
        val safeOpId = op.opId.trim()
        val safeSpaceId = op.spaceId.trim()
        val safeEntityType = op.entityType.trim()
        val safeEntityId = op.entityId.trim()
        val safeOpKind = op.opKind.trim()
        if (safeOpId.isEmpty() ||
            safeSpaceId.isEmpty() ||
            safeEntityType.isEmpty() ||
            safeEntityId.isEmpty() ||
            safeOpKind.isEmpty()
        ) {
            recordDiagnostic("append_sync_op", "invalid_argument")
            return -1L
        }
        val payloadUtf8Size = op.payloadJson.toByteArray(StandardCharsets.UTF_8).size
        if (payloadUtf8Size > LibraryRelationalSpec.MAX_SYNC_PAYLOAD_BYTES) {
            recordDiagnostic("append_sync_op", "payload_too_large")
            return -1L
        }
        try {
            SyncSecurityGuard.assertSyncPayloadSafe(
                entityType = safeEntityType,
                entityId = safeEntityId,
                payloadJson = op.payloadJson,
            )
            SyncSecurityGuard.assertSyncPayloadSafe(entityId = safeSpaceId, syncScope = safeSpaceId, payloadJson = safeSpaceId)
            SyncSecurityGuard.assertSyncPayloadSafe(entityId = safeOpId, syncScope = safeOpId, payloadJson = safeOpId)
            SyncSecurityGuard.assertSyncPayloadSafe(entityId = safeOpKind, syncScope = safeOpKind, payloadJson = safeOpKind)
            if (op.actorMemberId.isNotEmpty()) {
                SyncSecurityGuard.assertSyncPayloadSafe(
                    entityId = op.actorMemberId,
                    syncScope = op.actorMemberId,
                    payloadJson = op.actorMemberId,
                )
            }
            if (op.actorDeviceId.isNotEmpty()) {
                SyncSecurityGuard.assertSyncPayloadSafe(
                    entityId = op.actorDeviceId,
                    syncScope = op.actorDeviceId,
                    payloadJson = op.actorDeviceId,
                )
            }
            if (op.hlc.isNotEmpty()) {
                SyncSecurityGuard.assertSyncPayloadSafe(
                    entityId = op.hlc,
                    syncScope = op.hlc,
                    payloadJson = op.hlc,
                )
            }
        } catch (_: SecurityException) {
            recordDiagnostic("append_sync_op", "security_blocked")
            return -1L
        }
        return synchronized(processDbLock) {
            try {
                val db = writableDatabase
                var resolvedSeq = -1L
                db.beginTransactionNonExclusive()
                try {
                    val values = ContentValues().apply {
                        put("op_id", safeOpId)
                        put("space_id", safeSpaceId)
                        put("protocol_version", op.protocolVersion)
                        put("actor_member_id", op.actorMemberId)
                        put("actor_device_id", op.actorDeviceId)
                        put("hlc", op.hlc)
                        put("entity_type", safeEntityType)
                        put("entity_id", safeEntityId)
                        put("op_kind", safeOpKind)
                        put("payload_json", op.payloadJson)
                        put("created_at_ms", op.createdAtMs)
                        put("synced_mask", op.syncedMask)
                    }
                    val insertedSeq = db.insertWithOnConflict(
                        LibraryRelationalSpec.TABLE_SYNC_OPLOG,
                        null,
                        values,
                        SQLiteDatabase.CONFLICT_IGNORE,
                    )
                    resolvedSeq = if (insertedSeq > 0L) {
                        insertedSeq
                    } else {
                        db.rawQuery(
                            "SELECT seq FROM ${LibraryRelationalSpec.TABLE_SYNC_OPLOG} WHERE op_id = ? LIMIT 1",
                            arrayOf(safeOpId),
                        ).use { cursor ->
                            if (cursor.moveToFirst()) cursor.getLong(0) else -1L
                        }
                    }
                    db.setTransactionSuccessful()
                } finally {
                    db.endTransaction()
                }
                resolvedSeq
            } catch (error: Throwable) {
                recordDiagnostic("append_sync_op", classifyErrorCode(error))
                -1L
            }
        }
    }

    /**
     * 按自增游标 `seq > afterSeq` 增量拉取 OpLog（可选按 `spaceId` 过滤）。
     */
    fun queryOpsAfterSeq(
        afterSeq: Long,
        limit: Int = 200,
        spaceId: String? = null,
    ): List<LibraryRelationalSpec.SyncOpRecord> {
        val safeLimit = limit.coerceIn(1, 2000)
        return synchronized(processDbLock) {
            try {
                val db = readableDatabase
                val trimmedSpace = spaceId?.trim()?.takeIf { it.isNotEmpty() }
                val sql = if (trimmedSpace != null) {
                    """
                    SELECT seq, op_id, space_id, protocol_version, actor_member_id, actor_device_id,
                           hlc, entity_type, entity_id, op_kind, payload_json, created_at_ms, synced_mask
                    FROM ${LibraryRelationalSpec.TABLE_SYNC_OPLOG}
                    WHERE seq > ? AND space_id = ?
                    ORDER BY seq ASC
                    LIMIT ?
                    """.trimIndent()
                } else {
                    """
                    SELECT seq, op_id, space_id, protocol_version, actor_member_id, actor_device_id,
                           hlc, entity_type, entity_id, op_kind, payload_json, created_at_ms, synced_mask
                    FROM ${LibraryRelationalSpec.TABLE_SYNC_OPLOG}
                    WHERE seq > ?
                    ORDER BY seq ASC
                    LIMIT ?
                    """.trimIndent()
                }
                val args = if (trimmedSpace != null) {
                    arrayOf(afterSeq.toString(), trimmedSpace, safeLimit.toString())
                } else {
                    arrayOf(afterSeq.toString(), safeLimit.toString())
                }
                val result = ArrayList<LibraryRelationalSpec.SyncOpRecord>()
                db.rawQuery(sql, args).use { c ->
                    while (c.moveToNext()) {
                        result.add(
                            LibraryRelationalSpec.SyncOpRecord(
                                seq = c.getLong(0),
                                opId = c.getString(1) ?: "",
                                spaceId = c.getString(2) ?: "",
                                protocolVersion = c.getInt(3),
                                actorMemberId = c.getString(4) ?: "",
                                actorDeviceId = c.getString(5) ?: "",
                                hlc = c.getString(6) ?: "",
                                entityType = c.getString(7) ?: "",
                                entityId = c.getString(8) ?: "",
                                opKind = c.getString(9) ?: "",
                                payloadJson = c.getString(10) ?: "{}",
                                createdAtMs = c.getLong(11),
                                syncedMask = c.getLong(12),
                            ),
                        )
                    }
                }
                result
            } catch (error: Throwable) {
                recordDiagnostic("query_ops_after_seq", classifyErrorCode(error))
                emptyList()
            }
        }
    }

    /** 持久化对端设备的推送/拉取同步游标。 */
    fun upsertPeerCursor(
        peerKey: String,
        transportKind: String,
        lastPushedSeq: Long,
        lastPulledCursor: String,
        updatedAtMs: Long = System.currentTimeMillis(),
    ): Boolean {
        val safePeerKey = peerKey.trim()
        if (safePeerKey.isEmpty()) return false
        return upsertEntityRow(
            table = LibraryRelationalSpec.TABLE_SYNC_PEER_CURSORS,
            columns = mapOf(
                "peer_key" to safePeerKey,
                "transport_kind" to LibraryRelationalSpec.normalizeTransportKind(transportKind),
                "last_pushed_seq" to lastPushedSeq.coerceAtLeast(0L),
                "last_pulled_cursor" to lastPulledCursor,
                "updated_at_ms" to updatedAtMs.coerceAtLeast(0L),
            ),
        )
    }

    /** 读取指定对端设备的同步游标；不存在或异常返回 `null`。 */
    fun getPeerCursor(peerKey: String): LibraryRelationalSpec.PeerCursorRecord? {
        val safePeerKey = peerKey.trim()
        if (safePeerKey.isEmpty()) return null
        return synchronized(processDbLock) {
            try {
                val db = readableDatabase
                db.rawQuery(
                    """
                    SELECT peer_key, transport_kind, last_pushed_seq, last_pulled_cursor, updated_at_ms
                    FROM ${LibraryRelationalSpec.TABLE_SYNC_PEER_CURSORS}
                    WHERE peer_key = ?
                    LIMIT 1
                    """.trimIndent(),
                    arrayOf(safePeerKey),
                ).use { c ->
                    if (!c.moveToFirst()) return@synchronized null
                    LibraryRelationalSpec.PeerCursorRecord(
                        peerKey = c.getString(0) ?: safePeerKey,
                        transportKind = c.getString(1) ?: "",
                        lastPushedSeq = c.getLong(2),
                        lastPulledCursor = c.getString(3) ?: "",
                        updatedAtMs = c.getLong(4),
                    )
                }
            } catch (error: Throwable) {
                recordDiagnostic("get_peer_cursor", classifyErrorCode(error))
                null
            }
        }
    }

    /** 写入一条同步通道流量审计记录，并定期裁剪超过 90 天或超过 10,000 条的历史记录。 */
    fun recordTraffic(
        transportKind: String,
        bytesSent: Long,
        bytesReceived: Long,
        recordedAtMs: Long = System.currentTimeMillis(),
    ): Boolean {
        val safeRecordedAtMs = recordedAtMs.coerceAtLeast(0L)
        return synchronized(processDbLock) {
            try {
                val db = writableDatabase
                val values = ContentValues().apply {
                    put("transport_kind", LibraryRelationalSpec.normalizeTransportKind(transportKind))
                    put("bytes_sent", bytesSent.coerceAtLeast(0L))
                    put("bytes_received", bytesReceived.coerceAtLeast(0L))
                    put("recorded_at_ms", safeRecordedAtMs)
                }
                val ok = db.insert(LibraryRelationalSpec.TABLE_TRAFFIC_AUDIT_LOG, null, values) >= 0L
                if (ok && trafficInsertCounter.incrementAndGet() % TRAFFIC_PRUNE_INTERVAL == 0L) {
                    pruneTrafficAuditLocked(db, safeRecordedAtMs)
                }
                ok
            } catch (error: Throwable) {
                recordDiagnostic("record_traffic", classifyErrorCode(error))
                false
            }
        }
    }

    /** 使用 SQL `GROUP BY transport_kind` 聚合时间窗口内的实时流量审计结果，避免全表载入 JVM 内存。 */
    fun readTrafficAuditSummary(sinceMs: Long = 0L): LibraryRelationalSpec.TrafficAuditSummary {
        return synchronized(processDbLock) {
            try {
                val db = readableDatabase
                var totalSent = 0L
                var totalRecv = 0L
                var totalRecords = 0
                var latestTs = 0L
                val sentByKind = LinkedHashMap<String, Long>()
                val recvByKind = LinkedHashMap<String, Long>()
                val countByKind = LinkedHashMap<String, Int>()

                db.rawQuery(
                    """
                    SELECT transport_kind,
                           SUM(CASE WHEN bytes_sent > 0 THEN bytes_sent ELSE 0 END),
                           SUM(CASE WHEN bytes_received > 0 THEN bytes_received ELSE 0 END),
                           COUNT(*),
                           MAX(recorded_at_ms)
                    FROM ${LibraryRelationalSpec.TABLE_TRAFFIC_AUDIT_LOG}
                    WHERE recorded_at_ms >= ?
                    GROUP BY transport_kind
                    """.trimIndent(),
                    arrayOf(sinceMs.toString()),
                ).use { c ->
                    while (c.moveToNext()) {
                        val kind = LibraryRelationalSpec.normalizeTransportKind(c.getString(0))
                        val sent = c.getLong(1).coerceAtLeast(0L)
                        val recv = c.getLong(2).coerceAtLeast(0L)
                        val count = c.getInt(3).coerceAtLeast(0)
                        val maxTs = c.getLong(4).coerceAtLeast(0L)
                        totalSent += sent
                        totalRecv += recv
                        totalRecords += count
                        if (maxTs > latestTs) latestTs = maxTs

                        sentByKind[kind] = (sentByKind[kind] ?: 0L) + sent
                        recvByKind[kind] = (recvByKind[kind] ?: 0L) + recv
                        countByKind[kind] = (countByKind[kind] ?: 0) + count
                    }
                }

                val byTransport = LinkedHashMap<String, LibraryRelationalSpec.TransportTrafficTotal>(sentByKind.size)
                for (kind in sentByKind.keys) {
                    byTransport[kind] = LibraryRelationalSpec.TransportTrafficTotal(
                        transportKind = kind,
                        bytesSent = sentByKind[kind] ?: 0L,
                        bytesReceived = recvByKind[kind] ?: 0L,
                        recordCount = countByKind[kind] ?: 0,
                    )
                }

                LibraryRelationalSpec.TrafficAuditSummary(
                    totalBytesSent = totalSent,
                    totalBytesReceived = totalRecv,
                    totalBytes = totalSent + totalRecv,
                    recordCount = totalRecords,
                    byTransport = byTransport,
                    latestRecordedAtMs = latestTs,
                )
            } catch (error: Throwable) {
                recordDiagnostic("read_traffic_audit", classifyErrorCode(error))
                LibraryRelationalSpec.summarizeTrafficAudit(emptyList(), sinceMs)
            }
        }
    }

    /** 写入或更新内容寻址媒体清单（CAS Manifest）记录。 */
    fun upsertBlobManifest(blob: LibraryRelationalSpec.MediaBlobManifestRecord): Boolean {
        val safeSha = blob.blobSha256.trim().lowercase(Locale.US)
        if (!LibraryRelationalSpec.isValidBlobSha256(safeSha)) {
            recordDiagnostic("upsert_blob_manifest", "security_blocked")
            return false
        }
        if (!LibraryRelationalSpec.isSafeManagedMediaPath(blob.localPath) ||
            !LibraryRelationalSpec.isSafeManagedMediaPath(blob.thumbPath)
        ) {
            recordDiagnostic("upsert_blob_manifest", "security_blocked")
            return false
        }
        return upsertEntityRow(
            table = LibraryRelationalSpec.TABLE_MEDIA_BLOB_MANIFEST,
            columns = mapOf(
                "blob_sha256" to safeSha,
                "blob_kind" to blob.blobKind.ifBlank { "photo" },
                "byte_length" to blob.byteLength.coerceAtLeast(0L),
                "local_path" to blob.localPath,
                "thumb_path" to blob.thumbPath,
                "sync_state" to blob.syncState.ifBlank { "pending" },
                "updated_at_ms" to if (blob.updatedAtMs > 0L) blob.updatedAtMs else System.currentTimeMillis(),
            ),
        )
    }

    /** 查询尚未完全同步的媒体清单条目（`sync_state != 'synced'`）。 */
    fun queryPendingBlobs(
        limit: Int = 100,
        blobKind: String? = null,
    ): List<LibraryRelationalSpec.MediaBlobManifestRecord> {
        val safeLimit = limit.coerceIn(1, 1000)
        return synchronized(processDbLock) {
            try {
                val db = readableDatabase
                val trimmedKind = blobKind?.trim()?.takeIf { it.isNotEmpty() }
                val sql = if (trimmedKind != null) {
                    """
                    SELECT blob_sha256, blob_kind, byte_length, local_path, thumb_path, sync_state, updated_at_ms
                    FROM ${LibraryRelationalSpec.TABLE_MEDIA_BLOB_MANIFEST}
                    WHERE sync_state != 'synced' AND blob_kind = ?
                    ORDER BY updated_at_ms ASC
                    LIMIT ?
                    """.trimIndent()
                } else {
                    """
                    SELECT blob_sha256, blob_kind, byte_length, local_path, thumb_path, sync_state, updated_at_ms
                    FROM ${LibraryRelationalSpec.TABLE_MEDIA_BLOB_MANIFEST}
                    WHERE sync_state != 'synced'
                    ORDER BY updated_at_ms ASC
                    LIMIT ?
                    """.trimIndent()
                }
                val args = if (trimmedKind != null) {
                    arrayOf(trimmedKind, safeLimit.toString())
                } else {
                    arrayOf(safeLimit.toString())
                }
                val result = ArrayList<LibraryRelationalSpec.MediaBlobManifestRecord>()
                db.rawQuery(sql, args).use { c ->
                    while (c.moveToNext()) {
                        result.add(
                            LibraryRelationalSpec.MediaBlobManifestRecord(
                                blobSha256 = c.getString(0) ?: "",
                                blobKind = c.getString(1) ?: "photo",
                                byteLength = c.getLong(2),
                                localPath = c.getString(3) ?: "",
                                thumbPath = c.getString(4) ?: "",
                                syncState = c.getString(5) ?: "pending",
                                updatedAtMs = c.getLong(6),
                            ),
                        )
                    }
                }
                result
            } catch (error: Throwable) {
                recordDiagnostic("query_pending_blobs", classifyErrorCode(error))
                emptyList()
            }
        }
    }

    /**
     * 幂等无损导入老库 JSON 快照（`library_state.json`）到关系表 `spaces`、`albums` 与 `photos`。
     *
     * 安全保证（P0-N11）：
     * - 全程进程锁 + 单事务提交，采用先 UPDATE 后 INSERT，不抹除已有同步列；
     * - 保留原相册的 `sync_scope` 与 `collab_mode`（绝不硬编码覆盖）；
     * - 彻底剥离 `albums.payload_json` 中的 `photos` 数组并清洗本机绝对路径与暗室条目；
     * - 事务内对比并删除已不存在于新快照中的旧相册与旧照片，杜绝幽灵残留。
     */
    fun importLegacyJsonSnapshot(
        rawJson: String?,
        spaceId: String = LibraryRelationalSpec.DEFAULT_SOLO_SPACE_ID,
        nowMs: Long = System.currentTimeMillis(),
    ): LibraryRelationalSpec.LegacyImportResult {
        val safeSpaceId = spaceId.trim().ifEmpty { LibraryRelationalSpec.DEFAULT_SOLO_SPACE_ID }
        try {
            SyncSecurityGuard.assertSyncPayloadSafe(entityId = safeSpaceId, syncScope = safeSpaceId)
        } catch (_: SecurityException) {
            recordDiagnostic("import_legacy_json", "security_blocked")
            return LibraryRelationalSpec.LegacyImportResult(
                ok = false,
                importedAlbums = 0,
                importedPhotos = 0,
                skippedEntries = 0,
                errorCode = "security_blocked",
            )
        }
        val parsed = LibraryRelationalSpec.parseLegacyLibraryJson(rawJson, safeSpaceId)
        if (!parsed.ok) {
            val code = parsed.errorCode ?: "corrupt_json"
            recordDiagnostic("import_legacy_json", code)
            return LibraryRelationalSpec.LegacyImportResult(
                ok = false,
                importedAlbums = 0,
                importedPhotos = 0,
                skippedEntries = parsed.skippedCount,
                errorCode = code,
            )
        }

        return synchronized(processDbLock) {
            try {
                val db = writableDatabase
                var importedAlbums = 0
                var importedPhotos = 0
                val incomingAlbumIds = LinkedHashSet<String>(parsed.albums.size)
                val incomingPhotosByAlbum = HashMap<String, MutableSet<String>>(parsed.albums.size)

                db.beginTransactionNonExclusive()
                try {
                    // 幂等确保默认空间存在（不覆写已配对空间的既有配置）
                    val spaceValues = ContentValues().apply {
                        put("space_id", safeSpaceId)
                        put("title", "我的相册空间")
                        put("key_epoch", 1)
                        put("protocol_version", 1)
                        put("sync_mode", "solo")
                        put("media_policy", "thumb_first")
                        put("updated_at_ms", nowMs)
                    }
                    db.insertWithOnConflict(
                        LibraryRelationalSpec.TABLE_SPACES,
                        null,
                        spaceValues,
                        SQLiteDatabase.CONFLICT_IGNORE,
                    )

                    for (album in parsed.albums) {
                        incomingAlbumIds.add(album.albumId)
                        val albumUpdatedAt = if (album.updatedAtMs > 0L) album.updatedAtMs else nowMs
                        val albumUpdateValues = ContentValues().apply {
                            put("space_id", album.spaceId)
                            put("sync_scope", album.syncScope)
                            put("collab_mode", album.collabMode)
                            put("sort_key", album.sortKey)
                            put("deleted", 0)
                            put("payload_json", album.payloadJson)
                            put("updated_at_ms", albumUpdatedAt)
                        }
                        val albumFullValues = ContentValues().apply {
                            put("album_id", album.albumId)
                            put("space_id", album.spaceId)
                            put("sync_scope", album.syncScope)
                            put("collab_mode", album.collabMode)
                            put("curator_member_id", "")
                            put("sort_key", album.sortKey)
                            put("hlc", "")
                            put("deleted", 0)
                            put("payload_json", album.payloadJson)
                            put("updated_at_ms", albumUpdatedAt)
                        }
                        upsertInTransactionLocked(
                            db = db,
                            table = LibraryRelationalSpec.TABLE_ALBUMS,
                            fullValues = albumFullValues,
                            updateValues = albumUpdateValues,
                            whereClause = "album_id = ?",
                            whereArgs = arrayOf(album.albumId),
                        )
                        importedAlbums++

                        val photoIdSet = incomingPhotosByAlbum.getOrPut(album.albumId) { LinkedHashSet() }
                        for (photo in album.photos) {
                            photoIdSet.add(photo.photoId)
                            val photoUpdatedAt = if (photo.updatedAtMs > 0L) photo.updatedAtMs else nowMs
                            val photoUpdateValues = ContentValues().apply {
                                put("album_id", photo.albumId)
                                put("sha256", photo.sha256)
                                put("sort_key", photo.sortKey)
                                put("taken_at_ms", photo.takenAtMs)
                                put("deleted", 0)
                                put("payload_json", photo.payloadJson)
                                put("updated_at_ms", photoUpdatedAt)
                            }
                            val photoFullValues = ContentValues().apply {
                                put("photo_id", photo.photoId)
                                put("album_id", photo.albumId)
                                put("sha256", photo.sha256)
                                put("owner_member_id", "")
                                put("sort_key", photo.sortKey)
                                put("taken_at_ms", photo.takenAtMs)
                                put("hlc", "")
                                put("deleted", 0)
                                put("local_hidden", 0)
                                put("protected_lock", 0)
                                put("payload_json", photo.payloadJson)
                                put("updated_at_ms", photoUpdatedAt)
                            }
                            upsertInTransactionLocked(
                                db = db,
                                table = LibraryRelationalSpec.TABLE_PHOTOS,
                                fullValues = photoFullValues,
                                updateValues = photoUpdateValues,
                                whereClause = "photo_id = ?",
                                whereArgs = arrayOf(photo.photoId),
                            )
                            importedPhotos++
                        }
                    }

                    // 清理该空间下已不存在于新快照中的旧相册及其照片，杜绝幽灵残留
                    val existingAlbumIds = ArrayList<String>()
                    db.rawQuery(
                        "SELECT album_id FROM ${LibraryRelationalSpec.TABLE_ALBUMS} WHERE space_id = ?",
                        arrayOf(safeSpaceId),
                    ).use { c ->
                        while (c.moveToNext()) {
                            val id = c.getString(0)
                            if (!id.isNullOrEmpty()) existingAlbumIds.add(id)
                        }
                    }
                    for (existingAlbumId in existingAlbumIds) {
                        if (existingAlbumId !in incomingAlbumIds) {
                            sqliteDelete(
                                db,
                                LibraryRelationalSpec.TABLE_PHOTOS,
                                "album_id = ?",
                                arrayOf(existingAlbumId),
                            )
                            sqliteDelete(
                                db,
                                LibraryRelationalSpec.TABLE_ALBUMS,
                                "album_id = ? AND space_id = ?",
                                arrayOf(existingAlbumId, safeSpaceId),
                            )
                        } else {
                            val keepPhotoIds = incomingPhotosByAlbum[existingAlbumId] ?: emptySet()
                            val stalePhotoIds = ArrayList<String>()
                            db.rawQuery(
                                "SELECT photo_id FROM ${LibraryRelationalSpec.TABLE_PHOTOS} WHERE album_id = ?",
                                arrayOf(existingAlbumId),
                            ).use { c ->
                                while (c.moveToNext()) {
                                    val pid = c.getString(0)
                                    if (!pid.isNullOrEmpty() && pid !in keepPhotoIds) {
                                        stalePhotoIds.add(pid)
                                    }
                                }
                            }
                            for (stalePid in stalePhotoIds) {
                                sqliteDelete(
                                    db,
                                    LibraryRelationalSpec.TABLE_PHOTOS,
                                    "photo_id = ? AND album_id = ?",
                                    arrayOf(stalePid, existingAlbumId),
                                )
                            }
                        }
                    }

                    putMetaInternal(db, "legacy_import_at_ms", nowMs.toString())
                    putMetaInternal(db, "legacy_import_albums", importedAlbums.toString())
                    putMetaInternal(db, "legacy_import_photos", importedPhotos.toString())
                    db.setTransactionSuccessful()
                } finally {
                    db.endTransaction()
                }
                LibraryRelationalSpec.LegacyImportResult(
                    ok = true,
                    importedAlbums = importedAlbums,
                    importedPhotos = importedPhotos,
                    skippedEntries = parsed.skippedCount,
                )
            } catch (error: Throwable) {
                val code = classifyErrorCode(error)
                recordDiagnostic("import_legacy_json", code)
                LibraryRelationalSpec.LegacyImportResult(
                    ok = false,
                    importedAlbums = 0,
                    importedPhotos = 0,
                    skippedEntries = parsed.skippedCount,
                    errorCode = code,
                )
            }
        }
    }

    /** 返回最近脱敏诊断记录快照（不含任何路径、相册名或明文载荷）。 */
    fun diagnosticSnapshot(): List<Map<String, Any>> {
        synchronized(diagnosticLock) {
            return recentDiagnostics.toList()
        }
    }

    fun isWalEnabled(): Boolean = walEnabled.get()

    fun isForeignKeysEnabled(): Boolean = foreignKeysEnabled.get()

    private fun upsertInTransactionLocked(
        db: SQLiteDatabase,
        table: String,
        fullValues: ContentValues,
        updateValues: ContentValues,
        whereClause: String,
        whereArgs: Array<String>,
    ): Boolean {
        if (updateValues.size() > 0) {
            val updated = sqliteUpdate(db, table, updateValues, whereClause, whereArgs)
            if (updated > 0) {
                return true
            }
        }
        val inserted = db.insertWithOnConflict(
            table,
            null,
            fullValues,
            SQLiteDatabase.CONFLICT_IGNORE,
        )
        if (inserted >= 0L) {
            return true
        }
        if (updateValues.size() > 0) {
            return sqliteUpdate(db, table, updateValues, whereClause, whereArgs) > 0
        }
        return db.rawQuery(
            "SELECT 1 FROM $table WHERE $whereClause LIMIT 1",
            whereArgs,
        ).use { c -> c.moveToFirst() }
    }

    private fun pruneTrafficAuditLocked(db: SQLiteDatabase, referenceNowMs: Long) {
        try {
            val cutoffMs = referenceNowMs - LibraryRelationalSpec.TRAFFIC_AUDIT_RETENTION_MS
            if (cutoffMs > 0L) {
                sqliteDelete(
                    db,
                    LibraryRelationalSpec.TABLE_TRAFFIC_AUDIT_LOG,
                    "recorded_at_ms < ?",
                    arrayOf(cutoffMs.toString()),
                )
            }
            val overflowId = db.rawQuery(
                """
                SELECT id
                FROM ${LibraryRelationalSpec.TABLE_TRAFFIC_AUDIT_LOG}
                ORDER BY id DESC
                LIMIT 1 OFFSET ?
                """.trimIndent(),
                arrayOf(LibraryRelationalSpec.TRAFFIC_AUDIT_RETENTION_MAX_ROWS.toString()),
            ).use { c ->
                if (c.moveToFirst()) c.getLong(0) else -1L
            }
            if (overflowId > 0L) {
                sqliteDelete(
                    db,
                    LibraryRelationalSpec.TABLE_TRAFFIC_AUDIT_LOG,
                    "id <= ?",
                    arrayOf(overflowId.toString()),
                )
            }
        } catch (error: Throwable) {
            recordDiagnostic("prune_traffic_audit", classifyErrorCode(error))
        }
    }

    private fun putTypedColumnValue(values: ContentValues, col: String, rawVal: Any?) {
        when (rawVal) {
            null -> values.putNull(col)
            is String -> values.put(col, rawVal)
            is Int -> values.put(col, rawVal)
            is Long -> values.put(col, rawVal)
            is Short -> values.put(col, rawVal.toInt())
            is Boolean -> values.put(col, if (rawVal) 1 else 0)
            is Double -> values.put(col, rawVal)
            is Float -> values.put(col, rawVal)
            is Number -> values.put(col, rawVal.toLong())
        }
    }

    private fun putMetaInternal(db: SQLiteDatabase, key: String, value: String) {
        val updateValues = ContentValues().apply {
            put("meta_value", value)
        }
        val fullValues = ContentValues().apply {
            put("meta_key", key)
            put("meta_value", value)
        }
        upsertInTransactionLocked(
            db = db,
            table = LibraryRelationalSpec.TABLE_RELATIONAL_META,
            fullValues = fullValues,
            updateValues = updateValues,
            whereClause = "meta_key = ?",
            whereArgs = arrayOf(key),
        )
    }

    private fun recordDiagnostic(action: String, code: String) {
        val ts = System.currentTimeMillis()
        synchronized(diagnosticLock) {
            if (recentDiagnostics.size >= MAX_DIAGNOSTIC_ENTRIES) {
                recentDiagnostics.removeFirst()
            }
            recentDiagnostics.addLast(
                mapOf(
                    "timestampMs" to ts,
                    "module" to "relational_db",
                    "action" to action,
                    "code" to code,
                ),
            )
        }
        try {
            errorReporter?.invoke("relational_db", action, code)
        } catch (_: Throwable) {
        }
    }

    private fun classifyErrorCode(error: Throwable): String {
        val name = error.javaClass.simpleName.lowercase(Locale.US)
        val msg = error.message?.lowercase(Locale.US).orEmpty()
        return when {
            name.contains("full") || msg.contains("disk full") || msg.contains("enospc") -> "disk_full"
            name.contains("corrupt") || msg.contains("malformed") -> "corrupt_state"
            name.contains("locked") || name.contains("busy") || msg.contains("busy") -> "storage_busy"
            name.contains("constraint") -> "constraint_violation"
            else -> "sqlite_error"
        }
    }

    companion object {
        private const val TAG = "LibraryRelationalDb"
        private const val MAX_DIAGNOSTIC_ENTRIES = 40
        private const val TRAFFIC_PRUNE_INTERVAL = 64L

        private val processDbLock = Any()
        private val trafficInsertCounter = AtomicLong(0L)

        @Volatile
        private var sharedInstance: LibraryRelationalDb? = null

        private val sqliteUpdateMethod: Method? by lazy {
            try {
                SQLiteDatabase::class.java.getMethod(
                    "update",
                    String::class.java,
                    ContentValues::class.java,
                    String::class.java,
                    Array<String>::class.java,
                )
            } catch (_: Throwable) {
                null
            }
        }

        private val sqliteDeleteMethod: Method? by lazy {
            try {
                SQLiteDatabase::class.java.getMethod(
                    "delete",
                    String::class.java,
                    String::class.java,
                    Array<String>::class.java,
                )
            } catch (_: Throwable) {
                null
            }
        }

        /** 进程级单例入口（与主构造器并存，保证 Activity 重建复用同一 SQLiteOpenHelper 与进程锁）。 */
        fun getInstance(context: Context): LibraryRelationalDb {
            sharedInstance?.let { return it }
            return synchronized(processDbLock) {
                sharedInstance ?: LibraryRelationalDb(
                    context = context.applicationContext,
                    errorReporter = { module, action, code ->
                        ErrorClassifier.DiagnosticRing.record(module, action, code)
                    },
                ).also { sharedInstance = it }
            }
        }

        private fun sqliteUpdate(
            db: SQLiteDatabase,
            table: String,
            values: ContentValues,
            whereClause: String,
            whereArgs: Array<String>,
        ): Int {
            val method = sqliteUpdateMethod ?: return 0
            return try {
                (method.invoke(db, table, values, whereClause, whereArgs) as? Int) ?: 0
            } catch (e: InvocationTargetException) {
                throw e.targetException ?: e
            }
        }

        private fun sqliteDelete(
            db: SQLiteDatabase,
            table: String,
            whereClause: String?,
            whereArgs: Array<String>?,
        ): Int {
            val method = sqliteDeleteMethod
            if (method == null) {
                if (whereClause == null) {
                    db.execSQL("DELETE FROM $table")
                }
                return 0
            }
            return try {
                (method.invoke(db, table, whereClause, whereArgs) as? Int) ?: 0
            } catch (e: InvocationTargetException) {
                throw e.targetException ?: e
            }
        }

        private fun sqliteDeleteAll(db: SQLiteDatabase, table: String) {
            val method = sqliteDeleteMethod
            if (method == null) {
                db.execSQL("DELETE FROM $table")
                return
            }
            try {
                method.invoke(db, table, null, null)
            } catch (e: InvocationTargetException) {
                throw e.targetException ?: e
            }
        }
    }
}
