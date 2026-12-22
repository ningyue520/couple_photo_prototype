package com.withyou.couple_photo_prototype

import android.database.sqlite.SQLiteFullException
import android.system.ErrnoException
import android.system.OsConstants
import java.util.ArrayDeque
import java.util.concurrent.CancellationException
import java.util.concurrent.RejectedExecutionException
import java.util.zip.ZipException

/** 带有稳定结构化错误码的原生异常接口，避免 ErrorClassifier 与具体业务控制器循环耦合。 */
internal interface CodedError {
    val errorCode: String
}

/**
 * 统一结构化错误分类器与线程安全脱敏内存诊断环。
 *
 * 所有对外错误码与诊断记录仅包含白名单稳定标识，严禁写入任何路径、文件名、
 * 相册名、曲名、异常 message 原文或悄悄话正文。
 */
object ErrorClassifier {
    const val CODE_DISK_FULL = "disk_full"
    const val CODE_PERMISSION_DENIED = "permission_denied"
    const val CODE_DECODE_FAILED = "decode_failed"
    const val CODE_UNSUPPORTED_AUDIO = "unsupported_audio"
    const val CODE_AUDIO_TOO_LARGE = "audio_too_large"
    const val CODE_AUDIO_TOO_LONG = "audio_too_long"
    const val CODE_AUDIO_TOO_SHORT = "audio_too_short"
    const val CODE_CORRUPTED_ARCHIVE = "corrupted_archive"
    const val CODE_CORRUPT_STATE = "corrupt_state"
    const val CODE_WRONG_PASSPHRASE = "wrong_passphrase"
    const val CODE_VAULT_LOCKED = "vault_locked"
    const val CODE_VAULT_LOCKED_COOLDOWN = "vault_locked_cooldown"
    const val CODE_WRONG_PIN = "wrong_pin"
    const val CODE_BIOMETRIC_INVALIDATED = "biometric_invalidated"
    const val CODE_INVALID_FILE_NAME = "invalid_file_name"
    const val CODE_UNSUPPORTED_VERSION = "unsupported_version"
    const val CODE_RESTORE_IN_PROGRESS = "restore_in_progress"
    const val CODE_ROLLBACK_INCOMPLETE = "rollback_incomplete"
    const val CODE_MISSING_MEDIA_FILE = "missing_media_file"
    const val CODE_STORAGE_BUSY = "storage_busy"
    const val CODE_CANCELLED = "cancelled"
    const val CODE_BUSY = "busy"
    const val CODE_IO_ERROR = "io_error"

    private const val MAX_CAUSE_DEPTH = 32
    private val STRICT_TOKEN_REGEX = Regex("""^[a-z0-9_]{1,40}$""")
    private val FORBIDDEN_STORAGE_SUBSTRINGS = listOf(
        "user_photos",
        "user_audio",
        "user_voice",
        "vault_voice_tmp",
        "library_state",
        "memories_state",
        "vault_media",
        "vault_state",
        "vault_header",
        "rituals_state",
        "widget_snapshot",
        "restore_tx",
        "import_report_history",
        "import_triage_state",
        "media_imports",
    )

    private val KNOWN_STRUCTURED_CODES = setOf(
        CODE_DISK_FULL,
        "insufficient_space",
        CODE_PERMISSION_DENIED,
        CODE_DECODE_FAILED,
        CODE_UNSUPPORTED_AUDIO,
        CODE_AUDIO_TOO_LARGE,
        CODE_AUDIO_TOO_LONG,
        CODE_AUDIO_TOO_SHORT,
        CODE_CORRUPTED_ARCHIVE,
        "corrupt_archive",
        CODE_CORRUPT_STATE,
        CODE_WRONG_PASSPHRASE,
        CODE_VAULT_LOCKED,
        CODE_VAULT_LOCKED_COOLDOWN,
        CODE_WRONG_PIN,
        CODE_BIOMETRIC_INVALIDATED,
        CODE_INVALID_FILE_NAME,
        CODE_UNSUPPORTED_VERSION,
        CODE_RESTORE_IN_PROGRESS,
        CODE_ROLLBACK_INCOMPLETE,
        CODE_MISSING_MEDIA_FILE,
        CODE_STORAGE_BUSY,
        "invalid_manifest",
        "checksum_mismatch",
        "unreadable_media",
        "invalid_session",
        CODE_CANCELLED,
        CODE_BUSY,
        CODE_IO_ERROR,
    )

    /**
     * 沿 `Throwable.cause` 链递归归类为稳定错误码（内置引用去重防止环路死循环）。
     */
    fun classify(error: Throwable?, fallback: String = CODE_IO_ERROR): String {
        val safeFallback = sanitizeToken(fallback, CODE_IO_ERROR)
        if (error == null) return safeFallback

        val visited = ArrayList<Throwable>(8)
        var current: Throwable? = error
        var depth = 0
        while (current != null && depth < MAX_CAUSE_DEPTH) {
            if (visited.any { it === current }) break
            visited.add(current)

            classifySingle(current)?.let { return it }

            current = current.cause
            depth++
        }
        return safeFallback
    }

    private fun classifySingle(error: Throwable): String? {
        if (error is CodedError) {
            return normalizeCodedError(error.errorCode)
        }
        if (error is ErrnoException) {
            return when (error.errno) {
                OsConstants.ENOSPC -> CODE_DISK_FULL
                OsConstants.EACCES, OsConstants.EPERM -> CODE_PERMISSION_DENIED
                else -> null
            }
        }
        if (error is SQLiteFullException) {
            return CODE_DISK_FULL
        }
        if (error is SecurityException) {
            return CODE_PERMISSION_DENIED
        }
        if (error is CancellationException) {
            return CODE_CANCELLED
        }
        if (error is RejectedExecutionException) {
            return CODE_BUSY
        }
        if (error is ZipException) {
            return CODE_CORRUPTED_ARCHIVE
        }

        val msg = error.message?.lowercase() ?: return null
        return when {
            msg.contains("enospc") ||
                msg.contains("no space left") ||
                msg.contains("disk full") ||
                msg.contains("not enough space") ||
                msg.contains("edquot") -> CODE_DISK_FULL

            msg.contains("permission denied") ||
                msg.contains("eacces") ||
                msg.contains("eperm") -> CODE_PERMISSION_DENIED

            msg.contains("zip slip") ||
                msg.contains("not a valid zip") ||
                msg.contains("corrupt archive") ||
                msg.contains("corrupted archive") -> CODE_CORRUPTED_ARCHIVE

            msg.contains("decode failed") ||
                msg.contains("failed to decode") ||
                msg.contains("media extractor") -> CODE_DECODE_FAILED

            else -> null
        }
    }

    private fun normalizeCodedError(rawCode: String): String {
        val cleaned = sanitizeToken(rawCode, CODE_IO_ERROR)
        return when (cleaned) {
            "insufficient_space" -> CODE_DISK_FULL
            "corrupt_archive" -> CODE_CORRUPTED_ARCHIVE
            else -> if (cleaned in KNOWN_STRUCTURED_CODES) cleaned else cleaned
        }
    }

    /**
     * 严格清洗脱敏标识符：仅允许 ASCII `[a-z0-9_]` 且最长 40 字符；
     * 任何包含路径分隔符、点号、空格、私有目录/存储关键词或非 ASCII 文本（如中文路径/相册名/曲名/悄悄话）一律拦截回退。
     */
    fun sanitizeToken(raw: String?, fallback: String = "unknown"): String {
        if (raw.isNullOrBlank()) return fallback
        val normalized = raw.trim().lowercase().replace('-', '_')
        if (normalized.contains('/') ||
            normalized.contains('\\') ||
            normalized.contains(':') ||
            normalized.contains('.') ||
            normalized.contains(' ')
        ) {
            return fallback
        }
        if (FORBIDDEN_STORAGE_SUBSTRINGS.any { normalized.contains(it) }) {
            return fallback
        }
        return if (STRICT_TOKEN_REGEX.matches(normalized)) normalized else fallback
    }

    /**
     * 线程安全内存环形诊断缓冲（上限 80 条）。
     * 每条仅保留 `timestampMs`、`module`、`action`、`code`、`count` 五项脱敏字段。
     */
    object DiagnosticRing {
        const val MAX_CAPACITY = 80

        private data class Entry(
            val timestampMs: Long,
            val module: String,
            val action: String,
            val code: String,
            val count: Int,
        )

        private val lock = Any()
        private val buffer = ArrayDeque<Entry>(MAX_CAPACITY)

        fun record(
            module: String,
            action: String,
            code: String,
            count: Int = 1,
            timestampMs: Long = System.currentTimeMillis(),
        ) {
            val safeModule = sanitizeToken(module, "native")
            val safeAction = sanitizeToken(action, "event")
            val safeCode = sanitizeToken(code, CODE_IO_ERROR)
            val safeCount = count.coerceAtLeast(1)
            val safeTs = timestampMs.coerceAtLeast(0L)
            synchronized(lock) {
                if (buffer.size >= MAX_CAPACITY) {
                    buffer.removeFirst()
                }
                buffer.addLast(
                    Entry(
                        timestampMs = safeTs,
                        module = safeModule,
                        action = safeAction,
                        code = safeCode,
                        count = safeCount,
                    ),
                )
            }
        }

        fun snapshot(): List<Map<String, Any>> {
            synchronized(lock) {
                return buffer.map { entry ->
                    mapOf(
                        "timestampMs" to entry.timestampMs,
                        "module" to entry.module,
                        "action" to entry.action,
                        "code" to entry.code,
                        "count" to entry.count,
                    )
                }
            }
        }

        fun clear() {
            synchronized(lock) {
                buffer.clear()
            }
        }
    }
}
