package com.withyou.couple_photo_prototype

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import java.io.File
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * SQLite WAL 状态文档底座纯逻辑协议与完整性校验器（零 Android 依赖，支持 JVM 单测）。
 *
 * 设计红线：
 * 1. WAL 数据库作为 `couple_photo_prototype/storage` 的透明高速镜像与掉电保护层；
 * 2. 仍与原子 JSON 文件 100% 同步，彻底兼容 `BackupArchiveController`、`WithYouWidgetRenderer` 与旧版恢复；
 * 3. 每条状态文档落盘时记录 UTF-8 SHA-256，读取时做强完整性校验；任何异常或损坏自动无感降级回退原子 JSON。
 */
object LibraryStateWalSpec {
    const val DB_NAME = "withyou_state_wal.db"
    const val DB_VERSION = 1
    const val TABLE_DOCUMENTS = "state_documents"
    const val TABLE_META = "state_wal_meta"
    const val ENGINE_NAME_WAL = "sqlite_wal"
    const val ENGINE_NAME_FALLBACK = "json_fallback"

    /** 当磁盘 JSON 文件修改时间明显新于 WAL（如整库恢复或外部文件替换）时优先 JSON 真源并回灌 WAL。 */
    const val EXTERNAL_JSON_NEWER_TOLERANCE_MS = 1500L

    data class StoredDocument(
        val docKey: String,
        val content: String,
        val sha256: String,
        val byteLength: Int,
        val revision: Long,
        val updatedAtMs: Long,
    )

    data class DocumentSummary(
        val docKey: String,
        val byteLength: Int,
        val revision: Long,
        val updatedAtMs: Long,
    )

    data class WriteReceipt(
        val ok: Boolean,
        val revision: Long,
        val byteLength: Int,
        val sha256: String,
    )

    enum class ReadSource(val wireName: String) {
        SQLITE_WAL("sqlite_wal"),
        JSON_PRIMARY("json_primary"),
        JSON_BACKUP("json_backup"),
        NONE("none"),
    }

    data class StorageReadDecision(
        val source: ReadSource,
        val content: String?,
        val needsWalBackfill: Boolean,
        val walCorrupted: Boolean,
    )

    fun createDocumentsTableSql(): String =
        """
        CREATE TABLE IF NOT EXISTS $TABLE_DOCUMENTS (
            doc_key TEXT PRIMARY KEY NOT NULL,
            content TEXT NOT NULL,
            content_sha256 TEXT NOT NULL,
            byte_length INTEGER NOT NULL,
            revision INTEGER NOT NULL DEFAULT 1,
            updated_at_ms INTEGER NOT NULL
        )
        """.trimIndent()

    fun createMetaTableSql(): String =
        """
        CREATE TABLE IF NOT EXISTS $TABLE_META (
            meta_key TEXT PRIMARY KEY NOT NULL,
            meta_value TEXT NOT NULL
        )
        """.trimIndent()

    fun computeSha256Hex(content: String): String {
        val digest = MessageDigest.getInstance("SHA-256")
            .digest(content.toByteArray(StandardCharsets.UTF_8))
        val sb = StringBuilder(digest.size * 2)
        for (byte in digest) {
            val v = byte.toInt() and 0xFF
            sb.append(HEX_CHARS[v ushr 4])
            sb.append(HEX_CHARS[v and 0x0F])
        }
        return sb.toString()
    }

    fun looksLikeJsonObject(raw: String?): Boolean {
        if (raw == null) return false
        val trimmed = raw.trim()
        return trimmed.length >= 2 && trimmed.startsWith('{') && trimmed.endsWith('}')
    }

    fun verifyDocumentIntegrity(content: String?, expectedSha256: String?): Boolean {
        if (content.isNullOrEmpty() || expectedSha256.isNullOrBlank()) return false
        if (!looksLikeJsonObject(content)) return false
        val actual = computeSha256Hex(content)
        return actual.equals(expectedSha256.trim(), ignoreCase = true)
    }

    /**
     * 在 WAL 镜像与磁盘原子 JSON 之间做确定性仲裁：
     * - 校验 WAL 完整性（JSON 外形 + SHA-256）；
     * - 若磁盘 JSON 存在且有效，且其修改时间明显新于 WAL（> 1.5s）或 WAL 缺失/损坏，则优先磁盘 JSON 并要求回灌 WAL；
     * - 若 WAL 完整有效且不落后于磁盘 JSON，直接命中 WAL（零磁盘大文件扫描），且当磁盘 JSON 损坏或缺失时由 WAL 兜底挽救。
     */
    fun selectPreferredContent(
        walContent: String?,
        walSha256: String?,
        walUpdatedAtMs: Long,
        jsonContent: String?,
        jsonValid: Boolean,
        jsonLastModifiedMs: Long,
    ): StorageReadDecision {
        val walValid = walContent != null && verifyDocumentIntegrity(walContent, walSha256)
        val walCorrupted = walContent != null && !walValid

        if (walValid) {
            val safeWalContent: String = walContent
            val jsonLooksNewer = jsonValid &&
                !jsonContent.isNullOrEmpty() &&
                jsonContent != safeWalContent &&
                jsonLastModifiedMs > walUpdatedAtMs + EXTERNAL_JSON_NEWER_TOLERANCE_MS
            if (jsonLooksNewer) {
                return StorageReadDecision(
                    source = ReadSource.JSON_PRIMARY,
                    content = jsonContent,
                    needsWalBackfill = true,
                    walCorrupted = false,
                )
            }
            return StorageReadDecision(
                source = ReadSource.SQLITE_WAL,
                content = safeWalContent,
                needsWalBackfill = false,
                walCorrupted = false,
            )
        }

        if (jsonValid && !jsonContent.isNullOrEmpty()) {
            return StorageReadDecision(
                source = ReadSource.JSON_PRIMARY,
                content = jsonContent,
                needsWalBackfill = true,
                walCorrupted = walCorrupted,
            )
        }

        return StorageReadDecision(
            source = ReadSource.NONE,
            content = null,
            needsWalBackfill = false,
            walCorrupted = walCorrupted,
        )
    }

    private val HEX_CHARS = "0123456789abcdef".toCharArray()
}

/**
 * V10.0 SQLite WAL 增量状态底座（`withyou_state_wal.db`）。
 *
 * - 启用 WAL 模式与 `PRAGMA synchronous=NORMAL`，提供单文档/多文档增量事务读写；
 * - 所有写入按 `doc_key`（白名单 JSON 文件名）记录 SHA-256 摘要、字节数、单调修订号与时间戳；
 * - 读取或写入出现任何 SQLite 异常时自动置位 `degraded` 并平滑回退原子 JSON 文件，绝不阻断业务。
 */
class LibraryStateDb(context: Context) : SQLiteOpenHelper(
    context.applicationContext,
    LibraryStateWalSpec.DB_NAME,
    null,
    LibraryStateWalSpec.DB_VERSION,
) {
    private val appContext = context.applicationContext
    private val walEnabled = AtomicBoolean(false)
    private val degraded = AtomicBoolean(false)
    private val totalReads = AtomicLong(0L)
    private val walHits = AtomicLong(0L)
    private val jsonFallbacks = AtomicLong(0L)
    private val totalWrites = AtomicLong(0L)
    private val corruptDetections = AtomicLong(0L)

    override fun onConfigure(db: SQLiteDatabase) {
        super.onConfigure(db)
        try {
            walEnabled.set(db.enableWriteAheadLogging())
        } catch (_: Throwable) {
            walEnabled.set(false)
        }
        try {
            db.rawQuery("PRAGMA synchronous=NORMAL", null).use { }
        } catch (_: Throwable) {
        }
        try {
            db.rawQuery("PRAGMA busy_timeout=3000", null).use { }
        } catch (_: Throwable) {
        }
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(LibraryStateWalSpec.createMetaTableSql())
        db.execSQL(LibraryStateWalSpec.createDocumentsTableSql())
        val meta = ContentValues().apply {
            put("meta_key", "schema_engine")
            put("meta_value", "v10_sqlite_wal")
        }
        db.insertWithOnConflict(
            LibraryStateWalSpec.TABLE_META,
            null,
            meta,
            SQLiteDatabase.CONFLICT_REPLACE,
        )
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        try {
            db.execSQL("DROP TABLE IF EXISTS ${LibraryStateWalSpec.TABLE_DOCUMENTS}")
            db.execSQL("DROP TABLE IF EXISTS ${LibraryStateWalSpec.TABLE_META}")
        } catch (_: Throwable) {
        }
        onCreate(db)
    }

    @Synchronized
    fun upsertDocument(
        docKey: String,
        content: String,
        updatedAtMs: Long = System.currentTimeMillis(),
    ): LibraryStateWalSpec.WriteReceipt {
        val safeKey = docKey.trim()
        if (safeKey.isEmpty() || !LibraryStateWalSpec.looksLikeJsonObject(content)) {
            return LibraryStateWalSpec.WriteReceipt(ok = false, revision = 0L, byteLength = 0, sha256 = "")
        }
        val sha = LibraryStateWalSpec.computeSha256Hex(content)
        val byteLen = content.toByteArray(StandardCharsets.UTF_8).size
        return try {
            val db = writableDatabase
            var nextRev = 1L
            db.beginTransactionNonExclusive()
            try {
                db.rawQuery(
                    "SELECT revision FROM ${LibraryStateWalSpec.TABLE_DOCUMENTS} WHERE doc_key = ?",
                    arrayOf(safeKey),
                ).use { c ->
                    if (c.moveToFirst()) {
                        nextRev = c.getLong(0) + 1L
                    }
                }
                val values = ContentValues().apply {
                    put("doc_key", safeKey)
                    put("content", content)
                    put("content_sha256", sha)
                    put("byte_length", byteLen)
                    put("revision", nextRev)
                    put("updated_at_ms", updatedAtMs)
                }
                db.insertWithOnConflict(
                    LibraryStateWalSpec.TABLE_DOCUMENTS,
                    null,
                    values,
                    SQLiteDatabase.CONFLICT_REPLACE,
                )
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
            degraded.set(false)
            totalWrites.incrementAndGet()
            LibraryStateWalSpec.WriteReceipt(
                ok = true,
                revision = nextRev,
                byteLength = byteLen,
                sha256 = sha,
            )
        } catch (error: Throwable) {
            degraded.set(true)
            ErrorClassifier.DiagnosticRing.record(
                "storage_wal",
                "upsert",
                ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
            )
            LibraryStateWalSpec.WriteReceipt(ok = false, revision = 0L, byteLength = byteLen, sha256 = sha)
        }
    }

    @Synchronized
    fun upsertDocumentsBatch(
        documents: Map<String, String>,
        updatedAtMs: Long = System.currentTimeMillis(),
    ): Int {
        if (documents.isEmpty()) return 0
        return try {
            val db = writableDatabase
            var written = 0
            db.beginTransactionNonExclusive()
            try {
                for ((rawKey, content) in documents) {
                    val safeKey = rawKey.trim()
                    if (safeKey.isEmpty() || !LibraryStateWalSpec.looksLikeJsonObject(content)) continue
                    var nextRev = 1L
                    db.rawQuery(
                        "SELECT revision FROM ${LibraryStateWalSpec.TABLE_DOCUMENTS} WHERE doc_key = ?",
                        arrayOf(safeKey),
                    ).use { c ->
                        if (c.moveToFirst()) {
                            nextRev = c.getLong(0) + 1L
                        }
                    }
                    val sha = LibraryStateWalSpec.computeSha256Hex(content)
                    val byteLen = content.toByteArray(StandardCharsets.UTF_8).size
                    val values = ContentValues().apply {
                        put("doc_key", safeKey)
                        put("content", content)
                        put("content_sha256", sha)
                        put("byte_length", byteLen)
                        put("revision", nextRev)
                        put("updated_at_ms", updatedAtMs)
                    }
                    db.insertWithOnConflict(
                        LibraryStateWalSpec.TABLE_DOCUMENTS,
                        null,
                        values,
                        SQLiteDatabase.CONFLICT_REPLACE,
                    )
                    written++
                }
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
            degraded.set(false)
            if (written > 0) totalWrites.addAndGet(written.toLong())
            written
        } catch (error: Throwable) {
            degraded.set(true)
            ErrorClassifier.DiagnosticRing.record(
                "storage_wal",
                "upsert_batch",
                ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
            )
            0
        }
    }

    @Synchronized
    fun readDocument(docKey: String): LibraryStateWalSpec.StoredDocument? {
        totalReads.incrementAndGet()
        val safeKey = docKey.trim()
        if (safeKey.isEmpty()) return null
        return try {
            val db = readableDatabase
            db.rawQuery(
                """
                SELECT content, content_sha256, byte_length, revision, updated_at_ms
                FROM ${LibraryStateWalSpec.TABLE_DOCUMENTS}
                WHERE doc_key = ?
                LIMIT 1
                """.trimIndent(),
                arrayOf(safeKey),
            ).use { cursor ->
                if (!cursor.moveToFirst()) return null
                val content = cursor.getString(0) ?: return null
                val sha = cursor.getString(1) ?: ""
                val byteLen = cursor.getInt(2)
                val revision = cursor.getLong(3)
                val updatedAtMs = cursor.getLong(4)
                if (!LibraryStateWalSpec.verifyDocumentIntegrity(content, sha)) {
                    corruptDetections.incrementAndGet()
                    ErrorClassifier.DiagnosticRing.record(
                        "storage_wal",
                        "integrity_mismatch",
                        ErrorClassifier.CODE_CORRUPT_STATE,
                    )
                    return null
                }
                degraded.set(false)
                LibraryStateWalSpec.StoredDocument(
                    docKey = safeKey,
                    content = content,
                    sha256 = sha,
                    byteLength = byteLen,
                    revision = revision,
                    updatedAtMs = updatedAtMs,
                )
            }
        } catch (error: Throwable) {
            degraded.set(true)
            ErrorClassifier.DiagnosticRing.record(
                "storage_wal",
                "read",
                ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
            )
            null
        }
    }

    fun recordWalHit() {
        walHits.incrementAndGet()
    }

    fun recordJsonFallback() {
        jsonFallbacks.incrementAndGet()
    }

    @Synchronized
    fun clearAll() {
        try {
            val db = writableDatabase
            db.beginTransactionNonExclusive()
            try {
                db.delete(LibraryStateWalSpec.TABLE_DOCUMENTS, null, null)
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
        } catch (_: Throwable) {
            try {
                close()
            } catch (_: Throwable) {
            }
            try {
                appContext.deleteDatabase(LibraryStateWalSpec.DB_NAME)
            } catch (_: Throwable) {
            }
        }
    }

    @Synchronized
    fun getEngineStats(): Map<String, Any> {
        val docs = mutableListOf<Map<String, Any>>()
        var totalDocBytes = 0L
        var isWalActive = walEnabled.get()
        try {
            val db = readableDatabase
            try {
                db.rawQuery("PRAGMA journal_mode", null).use { c ->
                    if (c.moveToFirst()) {
                        isWalActive = c.getString(0)?.equals("wal", ignoreCase = true) == true
                    }
                }
            } catch (_: Throwable) {
            }
            db.rawQuery(
                """
                SELECT doc_key, byte_length, revision, updated_at_ms
                FROM ${LibraryStateWalSpec.TABLE_DOCUMENTS}
                ORDER BY doc_key ASC
                """.trimIndent(),
                null,
            ).use { cursor ->
                while (cursor.moveToNext()) {
                    val key = cursor.getString(0) ?: continue
                    val len = cursor.getInt(1).coerceAtLeast(0)
                    val rev = cursor.getLong(2)
                    val ts = cursor.getLong(3)
                    totalDocBytes += len.toLong()
                    docs.add(
                        mapOf(
                            "docKey" to key,
                            "byteLength" to len,
                            "revision" to rev,
                            "updatedAtMs" to ts,
                        ),
                    )
                }
            }
        } catch (_: Throwable) {
            degraded.set(true)
        }

        val dbFile = try {
            appContext.getDatabasePath(LibraryStateWalSpec.DB_NAME)
        } catch (_: Throwable) {
            null
        }
        val walDiskBytes = if (dbFile != null) {
            listOf(
                dbFile,
                File("${dbFile.absolutePath}-wal"),
                File("${dbFile.absolutePath}-shm"),
            ).sumOf { if (it.isFile) it.length() else 0L }
        } else {
            0L
        }

        val isDegraded = degraded.get()
        return mapOf(
            "engine" to if (isDegraded) {
                LibraryStateWalSpec.ENGINE_NAME_FALLBACK
            } else {
                LibraryStateWalSpec.ENGINE_NAME_WAL
            },
            "dbName" to LibraryStateWalSpec.DB_NAME,
            "walEnabled" to isWalActive,
            "degraded" to isDegraded,
            "documentCount" to docs.size,
            "totalDocumentBytes" to totalDocBytes,
            "walDiskBytes" to walDiskBytes,
            "totalReads" to totalReads.get(),
            "walHits" to walHits.get(),
            "jsonFallbacks" to jsonFallbacks.get(),
            "totalWrites" to totalWrites.get(),
            "corruptDetections" to corruptDetections.get(),
            "documents" to docs,
        )
    }
}
