package com.withyou.couple_photo_prototype

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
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

    /**
     * 单文档写入 SQLite WAL 的安全字节上限（1.5 MB），严格避开 Android CursorWindow 2 MB 硬限，
     * 杜绝大相册陷入“写进 WAL -> 下次读抛 SQLiteBlobTooBigException -> 回退 JSON 再写回 WAL”死循环。
     */
    const val MAX_WAL_DOCUMENT_BYTES = 1_536_000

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

    data class DiskStateReadOutcome(
        val content: String?,
        val exists: Boolean,
        val hasError: Boolean,
        val errorCode: String? = null,
        val recoveredFromBackup: Boolean = false,
    )

    /**
     * 轻量纯 Kotlin RFC-8259 JSON 对象语法校验器（零 Android `org.json` 桩依赖，JVM 与 ART 表现 100% 一致）。
     */
    fun isStrictJsonObject(raw: String?): Boolean {
        if (raw == null) return false
        val s = raw.trim()
        if (s.length < 2 || s.first() != '{' || s.last() != '}') return false
        var i = 0
        val n = s.length

        fun skipWs() {
            while (i < n && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t')) i++
        }

        fun parseString(): Boolean {
            if (i >= n || s[i] != '"') return false
            i++
            while (i < n) {
                val c = s[i++]
                if (c == '"') return true
                if (c.code < 0x20) return false
                if (c == '\\') {
                    if (i >= n) return false
                    val esc = s[i++]
                    if (esc == 'u') {
                        if (i + 4 > n) return false
                        for (k in 0 until 4) {
                            val h = s[i++]
                            val ok = (h in '0'..'9') || (h in 'a'..'f') || (h in 'A'..'F')
                            if (!ok) return false
                        }
                    } else if (esc !in "\"\\/bfnrt") {
                        return false
                    }
                }
            }
            return false
        }

        fun parseNumber(): Boolean {
            if (i < n && s[i] == '-') i++
            if (i >= n || s[i] !in '0'..'9') return false
            if (s[i] == '0') {
                i++
            } else {
                while (i < n && s[i] in '0'..'9') i++
            }
            if (i < n && s[i] == '.') {
                i++
                if (i >= n || s[i] !in '0'..'9') return false
                while (i < n && s[i] in '0'..'9') i++
            }
            if (i < n && (s[i] == 'e' || s[i] == 'E')) {
                i++
                if (i < n && (s[i] == '+' || s[i] == '-')) i++
                if (i >= n || s[i] !in '0'..'9') return false
                while (i < n && s[i] in '0'..'9') i++
            }
            return true
        }

        fun parseLiteral(lit: String): Boolean {
            if (!s.regionMatches(i, lit, 0, lit.length)) return false
            i += lit.length
            return true
        }

        fun parseValue(depth: Int): Boolean {
            if (depth > 64) return false
            skipWs()
            if (i >= n) return false
            return when (s[i]) {
                '"' -> parseString()
                '{' -> {
                    i++
                    skipWs()
                    if (i < n && s[i] == '}') {
                        i++
                        true
                    } else {
                        while (true) {
                            skipWs()
                            if (!parseString()) return false
                            skipWs()
                            if (i >= n || s[i] != ':') return false
                            i++
                            if (!parseValue(depth + 1)) return false
                            skipWs()
                            if (i >= n) return false
                            if (s[i] == '}') {
                                i++
                                return true
                            }
                            if (s[i] != ',') return false
                            i++
                        }
                        false
                    }
                }
                '[' -> {
                    i++
                    skipWs()
                    if (i < n && s[i] == ']') {
                        i++
                        true
                    } else {
                        while (true) {
                            if (!parseValue(depth + 1)) return false
                            skipWs()
                            if (i >= n) return false
                            if (s[i] == ']') {
                                i++
                                return true
                            }
                            if (s[i] != ',') return false
                            i++
                        }
                        false
                    }
                }
                't' -> parseLiteral("true")
                'f' -> parseLiteral("false")
                'n' -> parseLiteral("null")
                '-', in '0'..'9' -> parseNumber()
                else -> false
            }
        }

        if (!parseValue(0)) return false
        skipWs()
        return i == n
    }

    /**
     * 精确区分「首次安装文件不存在」、「底层瞬时 I/O 读取异常」与「真实 JSON 损坏」：
     * - 主备均不存在 -> `exists = false, hasError = false, content = null`
     * - 主文件或备份可读且为合法 JSON 对象 -> `exists = true, hasError = false, content = ...`
     * - 主文件可读但非合法 JSON，且备份未能挽救 -> 返回原损坏文本供旧 `read` 通道触发 `FormatException`，
     *   同时通过 `errorCode = CODE_CORRUPT_STATE` 让 `readDetailed` 精确上报损坏码；
     * - 主/备读取抛出 I/O 异常且无任何可读损坏文本 -> `hasError = true, errorCode = classifiedIoCode`（绝不伪装为 `corrupt_state`）。
     */
    fun evaluateDiskStateWithBackup(
        file: File,
        backup: File,
        jsonValidator: (String) -> Boolean = ::isStrictJsonObject,
    ): DiskStateReadOutcome {
        val primaryExists = file.exists()
        val backupExists = backup.exists()
        if (!primaryExists && !backupExists) {
            return DiskStateReadOutcome(
                content = null,
                exists = false,
                hasError = false,
                errorCode = null,
                recoveredFromBackup = false,
            )
        }
        var primaryText: String? = null
        var primaryIoCode: String? = null
        if (primaryExists) {
            try {
                if (!file.isFile) {
                    primaryIoCode = ErrorClassifier.CODE_IO_ERROR
                } else {
                    primaryText = file.readText(Charsets.UTF_8)
                    if (jsonValidator(primaryText)) {
                        return DiskStateReadOutcome(
                            content = primaryText,
                            exists = true,
                            hasError = false,
                            errorCode = null,
                            recoveredFromBackup = false,
                        )
                    }
                }
            } catch (error: Exception) {
                primaryIoCode = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            }
        }

        var backupIoCode: String? = null
        var backupCorrupt = false
        if (backupExists) {
            try {
                if (!backup.isFile) {
                    backupIoCode = ErrorClassifier.CODE_IO_ERROR
                } else {
                    val backupText = backup.readText(Charsets.UTF_8)
                    if (jsonValidator(backupText)) {
                        return DiskStateReadOutcome(
                            content = backupText,
                            exists = true,
                            hasError = false,
                            errorCode = null,
                            recoveredFromBackup = true,
                        )
                    }
                    backupCorrupt = true
                }
            } catch (error: Exception) {
                backupIoCode = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            }
        }

        if (primaryText != null) {
            // Preserve unreadable primary text for legacy `read` callers while marking corrupt_state for `readDetailed`.
            return DiskStateReadOutcome(
                content = primaryText,
                exists = true,
                hasError = false,
                errorCode = ErrorClassifier.CODE_CORRUPT_STATE,
                recoveredFromBackup = false,
            )
        }

        val resolvedError = primaryIoCode
            ?: backupIoCode
            ?: if (backupCorrupt) ErrorClassifier.CODE_CORRUPT_STATE else ErrorClassifier.CODE_IO_ERROR
        return DiskStateReadOutcome(
            content = null,
            exists = true,
            hasError = true,
            errorCode = resolvedError,
            recoveredFromBackup = false,
        )
    }

    fun buildReadDetailedPayload(outcome: DiskStateReadOutcome): Map<String, Any?> {
        if (outcome.hasError || outcome.errorCode != null) {
            return mapOf(
                "ok" to false,
                "exists" to outcome.exists,
                "errorCode" to (outcome.errorCode ?: ErrorClassifier.CODE_IO_ERROR),
                "recoveredFromBackup" to false,
            )
        }
        val payload = mutableMapOf<String, Any?>(
            "ok" to true,
            "exists" to outcome.exists,
            "recoveredFromBackup" to outcome.recoveredFromBackup,
        )
        if (outcome.content != null) {
            payload["content"] = outcome.content
        }
        return payload
    }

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

    /** 流式计算磁盘文件 UTF-8 原始字节 SHA-256（零大字符串分配，免疫同毫秒同长度不同内容冲突）。 */
    fun computeFileSha256Hex(file: File): String? {
        if (!file.isFile || !file.canRead()) return null
        return try {
            val md = MessageDigest.getInstance("SHA-256")
            val buf = ByteArray(16 * 1024)
            BufferedInputStream(FileInputStream(file), buf.size).use { input ->
                while (true) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    md.update(buf, 0, n)
                }
            }
            val digest = md.digest()
            val sb = StringBuilder(digest.size * 2)
            for (byte in digest) {
                val v = byte.toInt() and 0xFF
                sb.append(HEX_CHARS[v ushr 4])
                sb.append(HEX_CHARS[v and 0x0F])
            }
            sb.toString()
        } catch (_: Throwable) {
            null
        }
    }

    /** 主文件原子提交成功但 WAL 更新与删除均失败时落盘的持久化失效标记，跨冷启防止旧 WAL 覆盖新主文件。 */
    fun staleWalFlagFile(filesDir: File, fileName: String): File =
        File(filesDir, ".wal_stale_${fileName}.flag")

    /**
     * 严苛 WAL 快路径校验（零大 JSON 字符串解析，但严格基于字节长度 + 磁盘文件流式 SHA-256 校验）：
     * 彻底免疫「同毫秒、同长度、不同内容」导致的旧 WAL 误命中。
     */
    fun canUseWalFastPath(
        walDoc: StoredDocument?,
        primaryFile: File,
        walStaleFlagged: Boolean = false,
    ): Boolean {
        if (walDoc == null || walStaleFlagged || !primaryFile.isFile) return false
        if (primaryFile.length() != walDoc.byteLength.toLong()) return false
        val diskSha = computeFileSha256Hex(primaryFile) ?: return false
        if (!diskSha.equals(walDoc.sha256.trim(), ignoreCase = true)) return false
        return verifyDocumentIntegrity(walDoc.content, walDoc.sha256)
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
     * - 若明确传入 `jsonFileExists = false`（磁盘上无该状态文件，例如整库恢复移除了可选 JSON），
     *   严禁凭残留旧 WAL 幽灵复活，直接返回 `NONE`；
     * - 若磁盘 JSON 存在且有效，且其内容与 WAL 不同，主文件提交优先于镜像的墙钟时间，
     *   则优先采信磁盘 JSON 并标记回灌 WAL；
     * - 若 WAL 完整有效且内容一致或磁盘 JSON 已损坏（`jsonFileExists == true && !jsonValid`），
     *   命中 WAL 并由健康 WAL 兜底挽救。
     */
    fun selectPreferredContent(
        walContent: String?,
        walSha256: String?,
        walUpdatedAtMs: Long,
        jsonContent: String?,
        jsonValid: Boolean,
        jsonLastModifiedMs: Long,
        jsonFileExists: Boolean = true,
        walStaleFlagged: Boolean = false,
        recoveredFromBackup: Boolean = false,
    ): StorageReadDecision {
        val walValid = !walStaleFlagged &&
            walContent != null &&
            verifyDocumentIntegrity(walContent, walSha256)
        val walCorrupted = walContent != null && !walStaleFlagged && !walValid

        if (!jsonFileExists) {
            return StorageReadDecision(
                source = ReadSource.NONE,
                content = null,
                needsWalBackfill = false,
                walCorrupted = walCorrupted,
            )
        }

        if (walValid) {
            val safeWalContent: String = walContent
            val jsonDiffersAndCurrent = jsonValid &&
                !jsonContent.isNullOrEmpty() &&
                jsonContent != safeWalContent &&
                // A commit can precede a crash before the old mirror is invalidated.
                (!recoveredFromBackup || jsonLastModifiedMs >= walUpdatedAtMs)
            if (jsonDiffersAndCurrent) {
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
    companion object {
        private val processLock = Any()

        /**
         * 进程级同步清理 WAL 状态表并执行 `wal_checkpoint(TRUNCATE)`（供备份恢复排他写锁内同步调用，绝不异步逃逸）。
         */
        @JvmStatic
        @JvmOverloads
        fun clearAllForContext(context: Context, forceDeleteOnError: Boolean = true) {
            synchronized(processLock) {
                val helper = LibraryStateDb(context.applicationContext)
                try {
                    helper.clearAll(forceDeleteOnError = forceDeleteOnError)
                } finally {
                    try {
                        helper.close()
                    } catch (_: Throwable) {
                    }
                }
            }
        }
    }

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
        try {
            db.rawQuery("PRAGMA secure_delete=ON", null).use { }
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

    fun upsertDocument(
        docKey: String,
        content: String,
        updatedAtMs: Long = System.currentTimeMillis(),
    ): LibraryStateWalSpec.WriteReceipt = synchronized(processLock) {
        val safeKey = docKey.trim()
        if (safeKey.isEmpty() || !LibraryStateWalSpec.looksLikeJsonObject(content)) {
            return@synchronized LibraryStateWalSpec.WriteReceipt(ok = false, revision = 0L, byteLength = 0, sha256 = "")
        }
        val utf8Bytes = content.toByteArray(StandardCharsets.UTF_8)
        val byteLen = utf8Bytes.size
        // 超过 1.5MB 时主动失效该 doc_key 的 WAL 记录，彻底避免读取触发 CursorWindow 2MB SQLiteBlobTooBigException
        if (byteLen > LibraryStateWalSpec.MAX_WAL_DOCUMENT_BYTES) {
            deleteDocument(safeKey)
            return@synchronized LibraryStateWalSpec.WriteReceipt(ok = false, revision = 0L, byteLength = byteLen, sha256 = "")
        }
        val sha = LibraryStateWalSpec.computeSha256Hex(content)
        try {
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
                check(db.insertWithOnConflict(
                    LibraryStateWalSpec.TABLE_DOCUMENTS,
                    null,
                    values,
                    SQLiteDatabase.CONFLICT_REPLACE,
                ) != -1L) { "WAL insert failed" }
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

    fun upsertDocumentsBatch(
        documents: Map<String, String>,
        updatedAtMs: Long = System.currentTimeMillis(),
    ): Int = synchronized(processLock) {
        if (documents.isEmpty()) return@synchronized 0
        try {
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
                    val byteLen = content.toByteArray(StandardCharsets.UTF_8).size
                    if (byteLen > LibraryStateWalSpec.MAX_WAL_DOCUMENT_BYTES) {
                        db.delete(LibraryStateWalSpec.TABLE_DOCUMENTS, "doc_key = ?", arrayOf(safeKey))
                        continue
                    }
                    val sha = LibraryStateWalSpec.computeSha256Hex(content)
                    val values = ContentValues().apply {
                        put("doc_key", safeKey)
                        put("content", content)
                        put("content_sha256", sha)
                        put("byte_length", byteLen)
                        put("revision", nextRev)
                        put("updated_at_ms", updatedAtMs)
                    }
                    check(db.insertWithOnConflict(
                        LibraryStateWalSpec.TABLE_DOCUMENTS,
                        null,
                        values,
                        SQLiteDatabase.CONFLICT_REPLACE,
                    ) != -1L) { "WAL insert failed" }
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

    fun deleteDocument(docKey: String): Boolean = synchronized(processLock) {
        val safeKey = docKey.trim()
        if (safeKey.isEmpty()) return@synchronized false
        try {
            val db = writableDatabase
            db.delete(
                LibraryStateWalSpec.TABLE_DOCUMENTS,
                "doc_key = ?",
                arrayOf(safeKey),
            )
            true
        } catch (error: Throwable) {
            degraded.set(true)
            ErrorClassifier.DiagnosticRing.record(
                "storage_wal",
                "delete",
                ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
            )
            false
        }
    }

    fun readDocument(docKey: String): LibraryStateWalSpec.StoredDocument? = synchronized(processLock) {
        totalReads.incrementAndGet()
        val safeKey = docKey.trim()
        if (safeKey.isEmpty()) return@synchronized null
        try {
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
                if (!cursor.moveToFirst()) return@synchronized null
                val content = cursor.getString(0) ?: return@synchronized null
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
                    return@synchronized null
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

    fun clearAll() {
        clearAll(forceDeleteOnError = true)
    }

    fun clearAll(forceDeleteOnError: Boolean) = synchronized(processLock) {
        try {
            val db = writableDatabase
            db.beginTransactionNonExclusive()
            try {
                db.delete(LibraryStateWalSpec.TABLE_DOCUMENTS, null, null)
                db.setTransactionSuccessful()
            } finally {
                db.endTransaction()
            }
            try {
                db.rawQuery("PRAGMA wal_checkpoint(TRUNCATE)", null).use { }
            } catch (_: Throwable) {
            }
        } catch (error: Throwable) {
            if (!forceDeleteOnError) throw error
            try {
                close()
            } catch (_: Throwable) {
            }
            val deleted = try {
                appContext.deleteDatabase(LibraryStateWalSpec.DB_NAME)
            } catch (_: Throwable) {
                false
            }
            if (!deleted) throw IllegalStateException("WAL cleanup incomplete", error)
        }
    }

    fun getEngineStats(): Map<String, Any> = synchronized(processLock) {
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
        mapOf(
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
