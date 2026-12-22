package com.withyou.couple_photo_prototype

import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.lang.reflect.Method
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID
import java.util.zip.ZipEntry
import java.util.zip.ZipException
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream
import java.util.zip.ZipInputStream

/**
 * 离线整库 `.withyou` 备份与预览原子恢复引擎（纯 JVM 逻辑层，便于独立单测验证）。
 */
internal object BackupArchiveEngine {
    const val SCHEMA_VERSION = BackupArchivePolicy.SCHEMA_VERSION
    const val SPACE_SAFETY_MARGIN_BYTES = BackupArchivePolicy.SPACE_SAFETY_MARGIN_BYTES
    const val ENTRY_MANIFEST = BackupArchivePolicy.ENTRY_MANIFEST
    const val ENTRY_LIBRARY = BackupArchivePolicy.ENTRY_LIBRARY
    const val ENTRY_MEMORIES = BackupArchivePolicy.ENTRY_MEMORIES
    const val ENTRY_RITUALS = BackupArchivePolicy.ENTRY_RITUALS
    const val ENTRY_VAULT_HEADER = BackupArchivePolicy.ENTRY_VAULT_HEADER
    const val ENTRY_VAULT_STATE_PRIMARY = BackupArchivePolicy.ENTRY_VAULT_STATE_PRIMARY
    const val ENTRY_VAULT_STATE_DECOY = BackupArchivePolicy.ENTRY_VAULT_STATE_DECOY
    const val ENTRY_VAULT_TRANSFER_JOURNAL = "vault_transfer_journal.json"
    const val VAULT_STAGING_DIR_NAME = "vault_staging"
    const val USER_PHOTOS_PREFIX = BackupArchivePolicy.USER_PHOTOS_PREFIX
    const val USER_AUDIO_PREFIX = BackupArchivePolicy.USER_AUDIO_PREFIX
    const val USER_VOICE_PREFIX = BackupArchivePolicy.USER_VOICE_PREFIX
    const val MAX_VOICE_FILE_BYTES = BackupArchivePolicy.MAX_VOICE_FILE_BYTES
    const val VAULT_MEDIA_PREFIX = BackupArchivePolicy.VAULT_MEDIA_PREFIX

    /**
     * R-01 (B-12) 离线备份原生兜底合并（纯 Kotlin JSON 实现，零 Android stub 依赖，支持 JVM 单测）：
     * 若 `memories_state.delta.ndjson` 在导出快照时仍有未合并的增量互动行，
     * 将其确定性重放进 `memories_state.json` 归档字节，彻底杜绝归档遗漏近期点赞/收藏。
     */
    fun mergeMemoriesDeltaFileIntoBytes(baseBytes: ByteArray?, deltaFile: File): ByteArray? {
        if (!deltaFile.isFile || deltaFile.length() <= 0L) return baseBytes
        val lines = try {
            deltaFile.readLines(StandardCharsets.UTF_8)
                .map { it.trim() }
                .filter { it.isNotEmpty() }
        } catch (_: Exception) {
            return baseBytes
        }
        if (lines.isEmpty()) return baseBytes

        val rootObj: MutableMap<String, Any?> = if (baseBytes != null && baseBytes.isNotEmpty()) {
            val parsed = parsePureJson(String(baseBytes, StandardCharsets.UTF_8))
            if (parsed is Map<*, *>) {
                val copy = LinkedHashMap<String, Any?>()
                for ((k, v) in parsed) {
                    if (k is String) copy[k] = v
                }
                copy
            } else {
                throw BackupException(
                    ErrorClassifier.CODE_CORRUPT_STATE,
                    "Invalid base memories_state.json while merging delta WAL",
                )
            }
        } else {
            linkedMapOf(
                "schemaVersion" to 3L,
                "hearts" to LinkedHashMap<String, Any?>(),
                "whispers" to LinkedHashMap<String, Any?>(),
                "hasDiscoveredFlip" to false,
            )
        }

        val heartsMap = LinkedHashMap<String, Any?>().apply {
            val existing = rootObj["hearts"] as? Map<*, *>
            if (existing != null) {
                for ((k, v) in existing) {
                    if (k is String && v is Number) put(k, v.toLong())
                }
            }
        }
        val favSet = LinkedHashSet<String>().apply {
            val existing = rootObj["favoritePhotoIds"] as? List<*>
            if (existing != null) {
                for (item in existing) {
                    if (item is String && item.trim().isNotEmpty()) add(item.trim())
                }
            }
        }
        var hasDiscoveredFlip = rootObj["hasDiscoveredFlip"] == true
        var appliedAny = false

        fun applyOp(opMap: Map<*, *>) {
            val op = (opMap["op"] as? String)?.trim().orEmpty()
            when (op) {
                "heart" -> {
                    val photoId = (opMap["p"] as? String)?.trim().orEmpty()
                    val v = (opMap["v"] as? Number)?.toLong()
                    if (photoId.isNotEmpty() && v != null) {
                        if (v <= 0L) heartsMap.remove(photoId) else heartsMap[photoId] = v
                        appliedAny = true
                    }
                }
                "fav" -> {
                    val photoId = (opMap["p"] as? String)?.trim().orEmpty()
                    val v = opMap["v"] as? Boolean
                    if (photoId.isNotEmpty() && v != null) {
                        if (v) favSet.add(photoId) else favSet.remove(photoId)
                        appliedAny = true
                    }
                }
                "flip" -> {
                    if (opMap["v"] == true) {
                        hasDiscoveredFlip = true
                        appliedAny = true
                    }
                }
            }
        }

        for (line in lines) {
            val parsed = try {
                parsePureJson(line)
            } catch (_: Exception) {
                null
            } ?: continue
            if (parsed is Map<*, *>) {
                val ops = parsed["ops"] as? List<*>
                if (ops != null) {
                    for (entry in ops) {
                        if (entry is Map<*, *>) applyOp(entry)
                    }
                } else {
                    applyOp(parsed)
                }
            }
        }
        if (!appliedAny) return baseBytes

        rootObj["hearts"] = heartsMap
        if (favSet.isNotEmpty()) {
            rootObj["favoritePhotoIds"] = favSet.toList()
        } else {
            rootObj.remove("favoritePhotoIds")
        }
        rootObj["hasDiscoveredFlip"] = hasDiscoveredFlip
        return encodePureJson(rootObj).toByteArray(StandardCharsets.UTF_8)
    }

    private fun parsePureJson(raw: String): Any? {
        var idx = 0
        val len = raw.length
        fun skipWs() {
            while (idx < len && raw[idx] <= ' ') idx++
        }
        fun parseString(): String {
            if (idx >= len || raw[idx] != '"') throw IllegalArgumentException("Expected '\"'")
            idx++
            val sb = StringBuilder()
            while (idx < len) {
                val c = raw[idx++]
                if (c == '"') return sb.toString()
                if (c == '\\') {
                    if (idx >= len) throw IllegalArgumentException("Unterminated escape")
                    when (val e = raw[idx++]) {
                        '"', '\\', '/' -> sb.append(e)
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> {
                            if (idx + 4 > len) throw IllegalArgumentException("Short unicode escape")
                            sb.append(raw.substring(idx, idx + 4).toInt(16).toChar())
                            idx += 4
                        }
                        else -> throw IllegalArgumentException("Bad escape: $e")
                    }
                } else {
                    sb.append(c)
                }
            }
            throw IllegalArgumentException("Unterminated string")
        }
        fun parseValue(): Any? {
            skipWs()
            if (idx >= len) throw IllegalArgumentException("Unexpected EOF")
            return when (val c = raw[idx]) {
                '{' -> {
                    idx++
                    val map = LinkedHashMap<String, Any?>()
                    skipWs()
                    if (idx < len && raw[idx] == '}') {
                        idx++
                        return map
                    }
                    while (true) {
                        skipWs()
                        val key = parseString()
                        skipWs()
                        if (idx >= len || raw[idx] != ':') throw IllegalArgumentException("Expected ':'")
                        idx++
                        map[key] = parseValue()
                        skipWs()
                        if (idx < len && raw[idx] == ',') {
                            idx++
                        } else if (idx < len && raw[idx] == '}') {
                            idx++
                            break
                        } else {
                            throw IllegalArgumentException("Expected ',' or '}'")
                        }
                    }
                    map
                }
                '[' -> {
                    idx++
                    val list = ArrayList<Any?>()
                    skipWs()
                    if (idx < len && raw[idx] == ']') {
                        idx++
                        return list
                    }
                    while (true) {
                        list.add(parseValue())
                        skipWs()
                        if (idx < len && raw[idx] == ',') {
                            idx++
                        } else if (idx < len && raw[idx] == ']') {
                            idx++
                            break
                        } else {
                            throw IllegalArgumentException("Expected ',' or ']'")
                        }
                    }
                    list
                }
                '"' -> parseString()
                't' -> {
                    if (!raw.startsWith("true", idx)) throw IllegalArgumentException("Invalid token")
                    idx += 4
                    true
                }
                'f' -> {
                    if (!raw.startsWith("false", idx)) throw IllegalArgumentException("Invalid token")
                    idx += 5
                    false
                }
                'n' -> {
                    if (!raw.startsWith("null", idx)) throw IllegalArgumentException("Invalid token")
                    idx += 4
                    null
                }
                else -> {
                    val start = idx
                    if (c == '-') idx++
                    while (idx < len && (raw[idx].isDigit() || raw[idx] == '.' || raw[idx] == 'e' || raw[idx] == 'E' || raw[idx] == '+' || raw[idx] == '-')) {
                        idx++
                    }
                    val token = raw.substring(start, idx)
                    if (token.contains('.') || token.contains('e') || token.contains('E')) {
                        token.toDouble()
                    } else {
                        token.toLong()
                    }
                }
            }
        }
        val out = parseValue()
        skipWs()
        if (idx != len) throw IllegalArgumentException("Trailing JSON content")
        return out
    }

    private fun encodePureJson(value: Any?): String {
        val sb = StringBuilder()
        fun appendEscaped(s: String) {
            sb.append('"')
            for (ch in s) {
                when (ch) {
                    '"' -> sb.append("\\\"")
                    '\\' -> sb.append("\\\\")
                    '\b' -> sb.append("\\b")
                    '\u000C' -> sb.append("\\f")
                    '\n' -> sb.append("\\n")
                    '\r' -> sb.append("\\r")
                    '\t' -> sb.append("\\t")
                    else -> if (ch.code < 0x20) {
                        sb.append(String.format(Locale.US, "\\u%04x", ch.code))
                    } else {
                        sb.append(ch)
                    }
                }
            }
            sb.append('"')
        }
        fun writeVal(v: Any?) {
            when (v) {
                null -> sb.append("null")
                is Boolean -> sb.append(if (v) "true" else "false")
                is Number -> sb.append(v.toString())
                is String -> appendEscaped(v)
                is Map<*, *> -> {
                    sb.append('{')
                    var first = true
                    for ((k, item) in v) {
                        if (k !is String) continue
                        if (!first) sb.append(',')
                        first = false
                        appendEscaped(k)
                        sb.append(':')
                        writeVal(item)
                    }
                    sb.append('}')
                }
                is Iterable<*> -> {
                    sb.append('[')
                    var first = true
                    for (item in v) {
                        if (!first) sb.append(',')
                        first = false
                        writeVal(item)
                    }
                    sb.append(']')
                }
                else -> appendEscaped(v.toString())
            }
        }
        writeVal(value)
        return sb.toString()
    }
    const val VAULT_MEDIA_PRIMARY_PREFIX = BackupArchivePolicy.VAULT_MEDIA_PRIMARY_PREFIX
    const val VAULT_MEDIA_DECOY_PREFIX = BackupArchivePolicy.VAULT_MEDIA_DECOY_PREFIX
    const val RESTORE_TX_FILE_NAME = "restore_tx.json"
    const val RESTORE_TX_PROGRESS_FILE_NAME = ".restore_tx_cleanup_state.json"
    const val RESTORE_RB_TMP_DIR_NAME = ".restore_rb_tmp"
    const val TX_IMPORT_QUARANTINE_DIR_NAME = ".tx_import_artifacts"
    const val CODE_COMMITTED_CLEANUP_PENDING = "committed_cleanup_pending"
    const val CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED = "committed_cleanup_verification_required"
    const val CODE_ROLLED_BACK_CLEANUP_PENDING = "rolled_back_cleanup_pending"

    const val CAPTURE_STATE_NOT_STARTED = "NOT_STARTED"
    const val CAPTURE_STATE_CAPTURED = "CAPTURED"
    const val CAPTURE_STATE_UNCERTAIN = "UNCERTAIN"

    const val TX_PHASE_PREPARE = "PREPARE"
    const val TX_PHASE_SWAP_FILES = "SWAP_FILES"
    const val TX_PHASE_COMMITTED = "COMMITTED"
    const val TX_PHASE_ROLLED_BACK = "ROLLED_BACK"

    enum class TxRecoveryStatus {
        NO_TX,
        CLEANED_COMMITTED,
        COMMITTED_CLEANUP_PENDING,
        ROLLED_BACK,
        ROLLED_BACK_CLEANUP_PENDING,
        ROLLBACK_INCOMPLETE,
    }

    enum class UnverifiedLegacyCleanupResolution {
        /** 默认安全策略：原位保留全部待核实导入文件，仅清理事务专属回滚仓与事务日志 */
        KEEP_ALL_UNVERIFIED,
        /** 仅删除调用方提供确凿 (relPath -> expectedSha256) 且实时摘要精确匹配的旧文件，其余一律保留 */
        DELETE_ONLY_VERIFIED_DIGESTS,
    }

    data class TxRecoveryResult(
        val status: TxRecoveryStatus,
        val errorCode: String? = null,
        val failedItems: List<String> = emptyList(),
        val missingRollbackItems: List<String> = emptyList(),
        val replacedVault: Boolean = false,
        val walInvalidated: Boolean = false,
        val vaultNotified: Boolean = false,
        val txFileRemaining: Boolean = false,
        val verificationRequired: Boolean = false,
        val unverifiedItems: List<String> = emptyList(),
        val statePersistenceFailed: Boolean = false,
        val writeGateRequired: Boolean = false,
    ) {
        val handled: Boolean get() = status != TxRecoveryStatus.NO_TX
        val completedCleanly: Boolean
            get() = (status == TxRecoveryStatus.CLEANED_COMMITTED || status == TxRecoveryStatus.ROLLED_BACK) &&
                !txFileRemaining &&
                !verificationRequired &&
                !statePersistenceFailed
        val isCommitted: Boolean
            get() = status == TxRecoveryStatus.CLEANED_COMMITTED ||
                status == TxRecoveryStatus.COMMITTED_CLEANUP_PENDING
        val isRolledBack: Boolean
            get() = status == TxRecoveryStatus.ROLLED_BACK ||
                status == TxRecoveryStatus.ROLLED_BACK_CLEANUP_PENDING
        val cleanupPending: Boolean
            get() = status == TxRecoveryStatus.COMMITTED_CLEANUP_PENDING ||
                status == TxRecoveryStatus.ROLLED_BACK_CLEANUP_PENDING
    }

    private data class PendingImportEntry(
        val relPath: String,
        val kind: String,
        val size: Long? = null,
        val sha256: String? = null,
        val reason: String? = null,
    )

    private data class InMemoryCleanupFallback(
        val rootCaptureState: String,
        val mediaImportsCaptureState: String,
        val pendingImportEntries: List<PendingImportEntry>,
        val unverifiedImportEntries: List<PendingImportEntry>,
        val verificationRequired: Boolean,
        val walInvalidated: Boolean,
        val vaultNotified: Boolean,
    )

    private data class LibraryRefSnapshot(
        val albumIds: Set<String>,
        val photoIds: Set<String>,
        val mediaNames: Set<String>,
    )

    private val inMemoryCleanupFallbacks = java.util.concurrent.ConcurrentHashMap<String, InMemoryCleanupFallback>()

    private val IMPORT_ARTIFACT_BASES = listOf("import_report_history.json", "import_triage_state.json")
    private const val MEDIA_IMPORTS_DIR_NAME = "media_imports"

    private const val IO_BUFFER_SIZE = 32 * 1024
    internal const val MAX_ARCHIVE_ENTRIES = 250_000
    private const val MAX_VAULT_HEADER_BYTES = 1L * 1024L * 1024L
    private const val MAX_VAULT_STATE_BYTES = 32L * 1024L * 1024L
    private const val MIN_VAULT_STATE_BYTES = 36L
    private val WYVM_MAGIC = byteArrayOf('W'.code.toByte(), 'Y'.code.toByte(), 'V'.code.toByte(), 'M'.code.toByte())
    private val WYVS_MAGIC = byteArrayOf('W'.code.toByte(), 'Y'.code.toByte(), 'V'.code.toByte(), 'S'.code.toByte())
    private val SHA256_HEX_REGEX = Regex("""^[0-9a-fA-F]{64}$""")
    private val ALLOWED_VOICE_M4A_BRANDS = setOf(
        "m4a ", "m4b ", "m4p ", "m4v ", "mp4a", "mp41", "mp42",
        "isom", "iso2", "iso5", "iso6", "dash", "3gp4", "3gp5", "3gp6", "3g2a", "qt  ",
    )

    private val osRenameMethod: Method? by lazy {
        try {
            Class.forName("android.system.Os")
                .getMethod("rename", String::class.java, String::class.java)
                .takeIf { java.lang.reflect.Modifier.isStatic(it.modifiers) }
        } catch (_: Throwable) {
            null
        }
    }

    private val osLinkMethod: Method? by lazy {
        try {
            Class.forName("android.system.Os")
                .getMethod("link", String::class.java, String::class.java)
                .takeIf { java.lang.reflect.Modifier.isStatic(it.modifiers) }
        } catch (_: Throwable) {
            null
        }
    }

    class BackupException(override val errorCode: String, message: String) : Exception(message), CodedError

    data class VaultExportFiles(
        val headerBytes: ByteArray? = null,
        val primaryStateBytes: ByteArray? = null,
        val decoyStateBytes: ByteArray? = null,
        val primaryMediaFiles: List<File> = emptyList(),
        val decoyMediaFiles: List<File> = emptyList(),
        val vaultAlbumCount: Int = 0,
    ) {
        val hasAnyVaultData: Boolean
            get() = headerBytes != null ||
                primaryStateBytes != null ||
                decoyStateBytes != null ||
                primaryMediaFiles.isNotEmpty() ||
                decoyMediaFiles.isNotEmpty()
    }

    data class ExportSummary(
        val albumCount: Int,
        val photoCount: Int,
        val motionPhotoCount: Int,
        val whisperCount: Int,
        val customAudioCount: Int = 0,
        val customAudioBytes: Long = 0L,
        val trashCount: Int = 0,
        val hasVault: Boolean = false,
        val vaultItemCount: Int = 0,
        val vaultAlbumCount: Int = 0,
        val voiceNoteCount: Int = 0,
        val voiceNoteBytes: Long = 0L,
    )

    data class InspectSummary(
        val albumCount: Int,
        val photoCount: Int,
        val motionPhotoCount: Int,
        val whisperCount: Int,
        val exportedAtMs: Long,
        val estimatedBytes: Long,
        val customAudioCount: Int = 0,
        val customAudioBytes: Long = 0L,
        val trashCount: Int = 0,
        val hasVault: Boolean = false,
        val vaultItemCount: Int = 0,
        val vaultAlbumCount: Int = 0,
        val schemaVersion: Int = SCHEMA_VERSION,
        val voiceNoteCount: Int = 0,
        val voiceNoteBytes: Long = 0L,
    )

    private data class RecordedFile(
        val path: String,
        val size: Long,
        val sha256: String,
    )

    private data class ExpectedFile(
        val path: String,
        val size: Long?,
        val sha256: String?,
    )

    private data class StateStats(
        val albumCount: Int,
        val photoCount: Int,
        val motionPhotoCount: Int,
        val whisperCount: Int,
        val trashCount: Int,
    )

    fun isAllowedMediaFileName(name: String): Boolean = BackupArchivePolicy.isAllowedMediaFileName(name)

    fun isAllowedAudioFileName(name: String): Boolean = BackupArchivePolicy.isAllowedAudioFileName(name)

    fun isAllowedVaultMediaFileName(name: String): Boolean = BackupArchivePolicy.isAllowedVaultMediaFileName(name)

    fun isAllowedVoiceFileName(name: String): Boolean = BackupArchivePolicy.isAllowedVoiceFileName(name)

    /**
     * 严防 Zip Slip 路径穿越与非法条目：仅放行白名单状态文件、`user_photos/`、`user_audio/`、`user_voice/` 与暗室密文条目。
     */
    fun isSafeArchiveEntryPath(entryName: String): Boolean = BackupArchivePolicy.isSafeArchiveEntryPath(entryName)

    fun isSafeArchiveDirectoryPath(entryName: String): Boolean =
        BackupArchivePolicy.isSafeArchiveDirectoryPath(entryName)

    /**
     * 严格读取状态 JSON：
     * - 主备均不存在 -> 返回 `null`；
     * - 至少存在其一但主备均损坏 -> 抛出 `BackupException("corrupt_state")`，绝不静默导出空库。
     */
    fun readHealthyStateBytesStrict(filesDir: File, fileName: String): ByteArray? {
        val primary = File(filesDir, fileName)
        val backup = File(filesDir, "$fileName.bak")
        val primaryExists = primary.exists()
        val backupExists = backup.exists()
        if (!primaryExists && !backupExists) return null

        if (primary.isFile) {
            try {
                val text = primary.readText(StandardCharsets.UTF_8)
                JSONObject(text)
                return text.toByteArray(StandardCharsets.UTF_8)
            } catch (_: Exception) {
            }
        }
        if (backup.isFile) {
            try {
                val text = backup.readText(StandardCharsets.UTF_8)
                JSONObject(text)
                return text.toByteArray(StandardCharsets.UTF_8)
            } catch (_: Exception) {
            }
        }
        throw BackupException(
            ErrorClassifier.CODE_CORRUPT_STATE,
            "State file $fileName and its backup are unreadable or corrupted",
        )
    }

    /**
     * 从 `library_state.json`（含 `albums` 与 `trashItems`）与可选 `rituals_state.json`（含时光胶囊 `attachedPhotoPaths`）
     * 提取全部媒体及音频引用文件名（防导出孤儿且不丢回收站与伴侣寄来的时光胶囊附图）。
     */
    fun collectReferencedMediaAndAudioNames(
        libraryBytes: ByteArray?,
        ritualsBytes: ByteArray? = null,
    ): Pair<Set<String>, Set<String>>? {
        if (libraryBytes == null && ritualsBytes == null) return null
        val photoNames = mutableSetOf<String>()
        val audioNames = mutableSetOf<String>()

        fun collectMediaPath(raw: String?) {
            val trimmed = raw?.trim() ?: return
            if (trimmed.isEmpty() || trimmed.startsWith("assets/")) return
            val name = trimmed.replace('\\', '/').substringAfterLast('/')
            if (isAllowedMediaFileName(name)) photoNames.add(name)
        }

        fun collectPhotoObject(photo: JSONObject?) {
            if (photo == null) return
            collectMediaPath(photo.optString("assetPath", ""))
            collectMediaPath(photo.optString("motionVideoPath", ""))
        }

        fun collectAudioPath(raw: String?) {
            val trimmed = raw?.trim() ?: return
            if (trimmed.isEmpty() || trimmed.startsWith("assets/")) return
            val name = trimmed.replace('\\', '/').substringAfterLast('/')
            if (isAllowedAudioFileName(name)) audioNames.add(name)
        }

        fun collectAlbumObject(album: JSONObject?) {
            if (album == null) return
            if (album.has("bgmPath") && !album.isNull("bgmPath")) {
                collectAudioPath(album.optString("bgmPath", ""))
            }
            val photos = album.optJSONArray("photos") ?: return
            for (i in 0 until photos.length()) {
                collectPhotoObject(photos.optJSONObject(i))
            }
        }

        fun collectRitualsCapsules(ritualsRoot: JSONObject) {
            for (key in listOf("timeCapsules", "capsules")) {
                val capsules = ritualsRoot.optJSONArray(key) ?: continue
                for (i in 0 until capsules.length()) {
                    val cap = capsules.optJSONObject(i) ?: continue
                    val attached = cap.optJSONArray("attachedPhotoPaths")
                    if (attached != null) {
                        for (j in 0 until attached.length()) {
                            collectMediaPath(attached.optString(j, ""))
                        }
                    }
                    if (cap.has("photoPathSnapshot") && !cap.isNull("photoPathSnapshot")) {
                        collectMediaPath(cap.optString("photoPathSnapshot", ""))
                    }
                }
            }
            val completions = ritualsRoot.optJSONObject("bucketList")?.optJSONObject("completions")
            if (completions != null) {
                val keys = completions.keys()
                while (keys.hasNext()) {
                    val comp = completions.optJSONObject(keys.next()) ?: continue
                    if (comp.has("photoPathSnapshot") && !comp.isNull("photoPathSnapshot")) {
                        collectMediaPath(comp.optString("photoPathSnapshot", ""))
                    }
                }
            }
            val anniversaries = ritualsRoot.optJSONArray("anniversaries")
            if (anniversaries != null) {
                for (i in 0 until anniversaries.length()) {
                    val anniv = anniversaries.optJSONObject(i) ?: continue
                    if (anniv.has("photoPathSnapshot") && !anniv.isNull("photoPathSnapshot")) {
                        collectMediaPath(anniv.optString("photoPathSnapshot", ""))
                    }
                }
            }
        }

        return try {
            if (libraryBytes != null) {
                val root = JSONObject(String(libraryBytes, StandardCharsets.UTF_8))
                val albums = root.optJSONArray("albums")
                if (albums != null) {
                    for (i in 0 until albums.length()) {
                        collectAlbumObject(albums.optJSONObject(i))
                    }
                }
                val trashItems = root.optJSONArray("trashItems")
                if (trashItems != null) {
                    for (i in 0 until trashItems.length()) {
                        val entry = trashItems.optJSONObject(i) ?: continue
                        collectPhotoObject(entry.optJSONObject("photo"))
                        collectAlbumObject(entry.optJSONObject("album"))
                        if (entry.has("originalBgmPath") && !entry.isNull("originalBgmPath")) {
                            collectAudioPath(entry.optString("originalBgmPath", ""))
                        }
                        collectPhotoObject(entry)
                    }
                }
            }
            if (ritualsBytes != null) {
                try {
                    val ritualsRoot = JSONObject(String(ritualsBytes, StandardCharsets.UTF_8))
                    collectRitualsCapsules(ritualsRoot)
                } catch (_: Exception) {
                    if (libraryBytes == null) return null
                }
            }
            photoNames to audioNames
        } catch (_: Exception) {
            null
        }
    }

    /**
     * 汇总活跃库（含回收站）、互动记录与时光胶囊引用的全部合法公开语音文件名（不打包孤儿语音）。
     * 仅依赖基础 JSONObject/JSONArray 接口，兼容轻量 JVM 测试桩。
     */
    fun collectReferencedVoiceFileNames(
        libraryBytes: ByteArray?,
        memoriesBytes: ByteArray?,
        ritualsBytes: ByteArray?,
    ): Set<String> {
        val result = LinkedHashSet<String>()

        fun extractCandidate(raw: String?): String? {
            val trimmed = raw?.trim() ?: return null
            if (trimmed.isEmpty() || trimmed.contains("..") || trimmed.contains('\\') || trimmed.indexOf('\u0000') >= 0) {
                return null
            }
            if (isAllowedVoiceFileName(trimmed)) return trimmed
            if (trimmed.startsWith(USER_VOICE_PREFIX)) {
                val leaf = trimmed.removePrefix(USER_VOICE_PREFIX)
                return if (isAllowedVoiceFileName(leaf)) leaf else null
            }
            val marker = "/$USER_VOICE_PREFIX"
            if (trimmed.contains(marker)) {
                val leaf = trimmed.substringAfterLast(marker)
                return if (isAllowedVoiceFileName(leaf)) leaf else null
            }
            return null
        }

        fun addName(raw: String?) {
            extractCandidate(raw)?.let(result::add)
        }

        fun collectVoiceAttachmentObj(obj: JSONObject?) {
            if (obj == null) return
            if (obj.has("voiceFileName") && !obj.isNull("voiceFileName")) {
                addName(obj.optString("voiceFileName", ""))
            }
            if (obj.has("fileName") && !obj.isNull("fileName")) {
                addName(obj.optString("fileName", ""))
            }
        }

        fun collectVoiceMap(mapObj: JSONObject?) {
            if (mapObj == null) return
            val keys = mapObj.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                if (mapObj.isNull(key)) continue
                val childObj = mapObj.optJSONObject(key)
                if (childObj != null) {
                    collectVoiceAttachmentObj(childObj)
                } else {
                    addName(mapObj.optString(key, ""))
                }
            }
        }

        fun collectPhotoVoice(photo: JSONObject?) {
            if (photo == null) return
            if (photo.has("voiceFileName") && !photo.isNull("voiceFileName")) {
                addName(photo.optString("voiceFileName", ""))
            }
            if (photo.has("voiceNote") && !photo.isNull("voiceNote")) {
                val vnObj = photo.optJSONObject("voiceNote")
                if (vnObj != null) {
                    collectVoiceAttachmentObj(vnObj)
                } else {
                    addName(photo.optString("voiceNote", ""))
                }
            }
        }

        fun collectAlbumVoice(album: JSONObject?) {
            if (album == null) return
            if (album.has("voiceNote") && !album.isNull("voiceNote")) {
                collectVoiceAttachmentObj(album.optJSONObject("voiceNote"))
            }
            collectVoiceMap(album.optJSONObject("voiceNotes"))
            val photos = album.optJSONArray("photos") ?: return
            for (i in 0 until photos.length()) {
                collectPhotoVoice(photos.optJSONObject(i))
            }
        }

        if (libraryBytes != null) {
            try {
                val lib = JSONObject(String(libraryBytes, StandardCharsets.UTF_8))
                val albums = lib.optJSONArray("albums")
                if (albums != null) {
                    for (i in 0 until albums.length()) {
                        collectAlbumVoice(albums.optJSONObject(i))
                    }
                }
                val trashItems = lib.optJSONArray("trashItems")
                if (trashItems != null) {
                    for (i in 0 until trashItems.length()) {
                        val entry = trashItems.optJSONObject(i) ?: continue
                        collectPhotoVoice(entry.optJSONObject("photo"))
                        collectAlbumVoice(entry.optJSONObject("album"))
                        collectPhotoVoice(entry)
                        collectVoiceMap(entry.optJSONObject("voiceNotes"))
                        val interactions = entry.optJSONObject("interactions")
                        if (interactions != null) {
                            collectVoiceMap(interactions.optJSONObject("voiceNotes"))
                        }
                    }
                }
            } catch (_: Exception) {
            }
        }

        fun scanNestedVoiceFields(obj: JSONObject?, depth: Int) {
            if (obj == null || depth > 6) return
            if (obj.has("voiceFileName") && !obj.isNull("voiceFileName")) {
                addName(obj.optString("voiceFileName", ""))
            }
            if (obj.has("voiceNote") && !obj.isNull("voiceNote")) {
                val vnObj = obj.optJSONObject("voiceNote")
                if (vnObj != null) {
                    collectVoiceAttachmentObj(vnObj)
                } else {
                    addName(obj.optString("voiceNote", ""))
                }
            }
            collectVoiceMap(obj.optJSONObject("voiceNotes"))
            val keys = obj.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                if (key == "voiceFileName" || key == "voiceNote" || key == "voiceNotes" || obj.isNull(key)) {
                    continue
                }
                val childObj = obj.optJSONObject(key)
                if (childObj != null) {
                    scanNestedVoiceFields(childObj, depth + 1)
                    continue
                }
                val childArr = obj.optJSONArray(key)
                if (childArr != null) {
                    for (i in 0 until childArr.length()) {
                        val itemObj = childArr.optJSONObject(i)
                        if (itemObj != null) {
                            scanNestedVoiceFields(itemObj, depth + 1)
                        } else {
                            addName(childArr.optString(i, ""))
                        }
                    }
                }
            }
        }

        if (memoriesBytes != null) {
            try {
                val mem = JSONObject(String(memoriesBytes, StandardCharsets.UTF_8))
                scanNestedVoiceFields(mem, depth = 0)
                archivedVoiceNames(mem).forEach(::addName)
            } catch (_: Exception) {
            }
        }

        if (ritualsBytes != null) {
            try {
                val rit = JSONObject(String(ritualsBytes, StandardCharsets.UTF_8))
                for (arrKey in listOf("timeCapsules", "capsules")) {
                    val capsules = rit.optJSONArray(arrKey) ?: continue
                    for (i in 0 until capsules.length()) {
                        val cap = capsules.optJSONObject(i) ?: continue
                        collectPhotoVoice(cap)
                    }
                }
                collectVoiceMap(rit.optJSONObject("voiceNotes"))
            } catch (_: Exception) {
            }
        }

        return result
    }

    fun exportArchive(
        libraryBytes: ByteArray?,
        memoriesBytes: ByteArray?,
        photoFiles: List<File>,
        outputStream: OutputStream,
        exportedAtMs: Long = System.currentTimeMillis(),
        audioFiles: List<File> = emptyList(),
        onProgress: (processed: Int, total: Int) -> Unit = { _, _ -> },
        ritualsBytes: ByteArray? = null,
        vaultFiles: VaultExportFiles? = null,
        requiredPhotoNames: Set<String>? = null,
        requiredAudioNames: Set<String>? = null,
        afterIndexCollectedHook: (() -> Unit)? = null,
        voiceFiles: List<File> = emptyList(),
        requiredVoiceNames: Set<String>? = null,
        migrationProgress: LanMigrationProgress? = null,
    ): ExportSummary {
        val validMedia = photoFiles
            .filter { it.isFile && it.canRead() && isAllowedMediaFileName(it.name) }
            .distinctBy { it.name }
            .sortedBy { it.name }
        val validAudio = audioFiles
            .filter { it.isFile && it.canRead() && isAllowedAudioFileName(it.name) }
            .distinctBy { it.name }
            .sortedBy { it.name }
        val validVoice = voiceFiles
            .filter { it.isFile && it.canRead() && isAllowedVoiceFileName(it.name) && it.length() <= MAX_VOICE_FILE_BYTES.toLong() }
            .distinctBy { it.name }
            .sortedBy { it.name }
        val validVaultPrimary = vaultFiles?.primaryMediaFiles
            ?.filter { it.isFile && it.canRead() && isAllowedVaultMediaFileName(it.name) }
            ?.distinctBy { it.name }
            ?.sortedBy { it.name }
            ?: emptyList()
        val validVaultDecoy = vaultFiles?.decoyMediaFiles
            ?.filter { it.isFile && it.canRead() && isAllowedVaultMediaFileName(it.name) }
            ?.distinctBy { it.name }
            ?.sortedBy { it.name }
            ?: emptyList()

        // 核对必需文件集合（覆盖主图、实况视频、时光胶囊附图、自定义 BGM、留声语音与回收站引用），缺失任一文件立即失败绝不静默略过。
        val inferredRefs = if (requiredPhotoNames == null && requiredAudioNames == null &&
            (libraryBytes != null || ritualsBytes != null)
        ) {
            collectReferencedMediaAndAudioNames(libraryBytes, ritualsBytes)
        } else {
            null
        }
        val expectedPhotos = requiredPhotoNames ?: inferredRefs?.first
        val expectedAudio = requiredAudioNames ?: inferredRefs?.second
        val expectedVoices = requiredVoiceNames ?: collectReferencedVoiceFileNames(libraryBytes, memoriesBytes, ritualsBytes)
        if (expectedPhotos != null) {
            val presentPhotos = validMedia.map { it.name }.toSet()
            val missingPhoto = expectedPhotos.firstOrNull { it !in presentPhotos }
            if (missingPhoto != null) {
                throw BackupException(
                    ErrorClassifier.CODE_MISSING_MEDIA_FILE,
                    "Missing required media file referenced by snapshot: $missingPhoto",
                )
            }
        }
        if (expectedAudio != null) {
            val presentAudio = validAudio.map { it.name }.toSet()
            val missingAudio = expectedAudio.firstOrNull { it !in presentAudio }
            if (missingAudio != null) {
                throw BackupException(
                    ErrorClassifier.CODE_MISSING_MEDIA_FILE,
                    "Missing required audio file referenced by snapshot: $missingAudio",
                )
            }
        }
        if (expectedVoices.isNotEmpty()) {
            val presentVoices = validVoice.map { it.name }.toSet()
            val missingVoice = expectedVoices.firstOrNull { it !in presentVoices }
            if (missingVoice != null) {
                throw BackupException(
                    ErrorClassifier.CODE_MISSING_MEDIA_FILE,
                    "Missing required voice file referenced by snapshot: $missingVoice",
                )
            }
        }

        // 测试同步点：索引与必需媒体集合采集核对完毕，即将读取媒体写入归档流。
        afterIndexCollectedHook?.invoke()

        val hasVault = vaultFiles?.hasAnyVaultData == true
        val vaultItemCount = countLogicalVaultItems(validVaultPrimary)
        val vaultAlbumCount = if (vaultFiles != null && hasVault) vaultFiles.vaultAlbumCount.coerceAtLeast(0) else 0

        val stats = computeStats(libraryBytes, memoriesBytes, validMedia)
        val totalUnits = (if (libraryBytes != null) 1 else 0) +
            (if (memoriesBytes != null) 1 else 0) +
            (if (ritualsBytes != null) 1 else 0) +
            (if (vaultFiles?.headerBytes != null) 1 else 0) +
            (if (vaultFiles?.primaryStateBytes != null) 1 else 0) +
            (if (vaultFiles?.decoyStateBytes != null) 1 else 0) +
            validMedia.size + validAudio.size + validVoice.size + validVaultPrimary.size + validVaultDecoy.size + 1
        if (totalUnits > MAX_ARCHIVE_ENTRIES) {
            throw BackupException("archive_entry_limit", "Backup exceeds the supported archive entry count")
        }
        var processed = 0
        var customAudioBytes = 0L
        var voiceNoteBytes = 0L
        val recordedFiles = mutableListOf<RecordedFile>()

        onProgress(0, totalUnits)

        val buffered = BufferedOutputStream(outputStream, IO_BUFFER_SIZE)
        migrationProgress?.totals(totalUnits - 1,
            (validMedia + validAudio + validVoice + validVaultPrimary + validVaultDecoy).sumOf { it.length() } +
                listOfNotNull(libraryBytes, memoriesBytes, ritualsBytes, vaultFiles?.headerBytes,
                    vaultFiles?.primaryStateBytes, vaultFiles?.decoyStateBytes).sumOf { it.size.toLong() })
        val zos = migrationProgress?.output(buffered) ?: ZipOutputStream(buffered)
        try {
            // Keep ZipOutputStream at its default compression level across all entries:
            // switching setLevel() after closeEntry() triggers an Android ART/libcore zlib
            // deflateParams bug that corrupts the next entry with "invalid distance too far back".
            if (libraryBytes != null) {
                recordedFiles.add(writeBytesEntry(zos, ENTRY_LIBRARY, libraryBytes))
                processed++
                onProgress(processed, totalUnits)
            }
            if (memoriesBytes != null) {
                recordedFiles.add(writeBytesEntry(zos, ENTRY_MEMORIES, memoriesBytes))
                processed++
                onProgress(processed, totalUnits)
            }
            if (ritualsBytes != null) {
                recordedFiles.add(writeBytesEntry(zos, ENTRY_RITUALS, ritualsBytes))
                processed++
                onProgress(processed, totalUnits)
            }
            if (vaultFiles?.headerBytes != null) {
                recordedFiles.add(writeBytesEntry(zos, ENTRY_VAULT_HEADER, vaultFiles.headerBytes))
                processed++
                onProgress(processed, totalUnits)
            }

            if (vaultFiles?.primaryStateBytes != null) {
                recordedFiles.add(writeBytesEntry(zos, ENTRY_VAULT_STATE_PRIMARY, vaultFiles.primaryStateBytes))
                processed++
                onProgress(processed, totalUnits)
            }
            if (vaultFiles?.decoyStateBytes != null) {
                recordedFiles.add(writeBytesEntry(zos, ENTRY_VAULT_STATE_DECOY, vaultFiles.decoyStateBytes))
                processed++
                onProgress(processed, totalUnits)
            }
            for (mediaFile in validMedia) {
                val entryPath = USER_PHOTOS_PREFIX + mediaFile.name
                recordedFiles.add(writeFileEntryStreaming(zos, entryPath, mediaFile))
                processed++
                onProgress(processed, totalUnits)
            }
            for (audioFile in validAudio) {
                val entryPath = USER_AUDIO_PREFIX + audioFile.name
                val rec = writeFileEntryStreaming(zos, entryPath, audioFile)
                recordedFiles.add(rec)
                customAudioBytes += rec.size
                processed++
                onProgress(processed, totalUnits)
            }
            for (voiceFile in validVoice) {
                val entryPath = USER_VOICE_PREFIX + voiceFile.name
                val rec = writeFileEntryStreaming(zos, entryPath, voiceFile)
                recordedFiles.add(rec)
                voiceNoteBytes += rec.size
                processed++
                onProgress(processed, totalUnits)
            }
            for (vaultFile in validVaultPrimary) {
                val entryPath = VAULT_MEDIA_PRIMARY_PREFIX + vaultFile.name
                recordedFiles.add(writeFileEntryStreaming(zos, entryPath, vaultFile))
                processed++
                onProgress(processed, totalUnits)
            }
            for (vaultFile in validVaultDecoy) {
                val entryPath = VAULT_MEDIA_DECOY_PREFIX + vaultFile.name
                recordedFiles.add(writeFileEntryStreaming(zos, entryPath, vaultFile))
                processed++
                onProgress(processed, totalUnits)
            }

            val manifest = JSONObject().apply {
                put("schemaVersion", SCHEMA_VERSION)
                put("exportedAtMs", exportedAtMs)
                put("albumCount", stats.albumCount)
                put("photoCount", stats.photoCount)
                put("motionPhotoCount", stats.motionPhotoCount)
                put("whisperCount", stats.whisperCount)
                put("trashCount", stats.trashCount)
                put("customAudioCount", validAudio.size)
                put("customAudioBytes", customAudioBytes)
                put("voiceNoteCount", validVoice.size)
                put("voiceNoteBytes", voiceNoteBytes)
                put("hasVault", hasVault)
                put("vaultItemCount", vaultItemCount)
                put("vaultAlbumCount", vaultAlbumCount)
                val filesArray = JSONArray()
                for (rec in recordedFiles) {
                    filesArray.put(
                        JSONObject().apply {
                            put("path", rec.path)
                            put("size", rec.size)
                            put("sha256", rec.sha256)
                        },
                    )
                }
                put("files", filesArray)
            }
            val manifestBytes = manifest.toString().toByteArray(StandardCharsets.UTF_8)
            writeBytesEntry(zos, ENTRY_MANIFEST, manifestBytes)
            migrationProgress?.advance(0, terminal = true)
            processed++
            onProgress(processed, totalUnits)
            zos.finish()
            zos.flush()
        } catch (error: BackupException) {
            throw error
        } catch (error: FileNotFoundException) {
            throw BackupException(
                ErrorClassifier.CODE_MISSING_MEDIA_FILE,
                error.message ?: "Required media file disappeared during backup export",
            )
        } catch (error: Exception) {
            throw BackupException("io_error", error.message ?: "Failed to write backup archive")
        }

        return ExportSummary(
            albumCount = stats.albumCount,
            photoCount = stats.photoCount,
            motionPhotoCount = stats.motionPhotoCount,
            whisperCount = stats.whisperCount,
            customAudioCount = validAudio.size,
            customAudioBytes = customAudioBytes,
            trashCount = stats.trashCount,
            hasVault = hasVault,
            vaultItemCount = vaultItemCount,
            vaultAlbumCount = vaultAlbumCount,
            voiceNoteCount = validVoice.size,
            voiceNoteBytes = voiceNoteBytes,
        )
    }

    /**
     * 在排他闸门保护下原子采集同一份状态快照与引用媒体/音频/暗室，核对必需文件无缺失后直接打包至应用私有临时归档文件。
     * 持有闸门期间绝不等待 `storageExecutor`，也不向外部 SAF URI 写流；WYE1 模式直接流式生成加密临时归档。
     */
    fun exportLibrarySnapshotToTempFile(
        filesDir: File,
        tempArchiveFile: File,
        passphrase: String? = null,
        includeVault: Boolean = false,
        availableSpaceBytes: Long = tempArchiveFile.parentFile?.usableSpace ?: Long.MAX_VALUE,
        exportedAtMs: Long = System.currentTimeMillis(),
        onProgress: (processed: Int, total: Int) -> Unit = { _, _ -> },
        afterIndexCollectedHook: (() -> Unit)? = null,
        runExclusiveSnapshot: (() -> Unit) -> Unit = { it() },
        stateReader: ((String) -> ByteArray?)? = null,
        streamOutput: OutputStream? = null,
        exchangeHistoryJson: String? = null,
        migrationProgress: LanMigrationProgress? = null,
    ): ExportSummary {
        var summaryRef: ExportSummary? = null
        var succeeded = false
        tempArchiveFile.parentFile?.mkdirs()
        if (tempArchiveFile.exists()) {
            tempArchiveFile.delete()
        }

        data class SnapshotExportBundle(
            val libraryBytes: ByteArray?,
            val memoriesBytes: ByteArray?,
            val ritualsBytes: ByteArray?,
            val mediaFiles: List<File>,
            val audioFiles: List<File>,
            val voiceFiles: List<File>,
            val vaultFiles: VaultExportFiles?,
            val requiredPhotos: Set<String>?,
            val requiredAudio: Set<String>?,
            val referencedVoices: Set<String>,
            val snapshotTempDir: File?,
        )

        fun readStateBytesUnified(fileName: String): ByteArray? {
            if (stateReader != null) {
                val fromUnified = stateReader.invoke(fileName)
                if (fromUnified != null) {
                    try {
                        JSONObject(String(fromUnified, StandardCharsets.UTF_8))
                    } catch (_: Exception) {
                        throw BackupException(
                            ErrorClassifier.CODE_CORRUPT_STATE,
                            "Unified state reader returned corrupted JSON for $fileName",
                        )
                    }
                    return fromUnified
                }
                val primary = File(filesDir, fileName)
                val backup = File(filesDir, "$fileName.bak")
                if (primary.exists() || backup.exists()) {
                    return readHealthyStateBytesStrict(filesDir, fileName)
                }
                return null
            }
            return readHealthyStateBytesStrict(filesDir, fileName)
        }

        val migrationOriginals = linkedMapOf<String, File>()

        fun tryHardLinkSnapshot(
            mediaFiles: List<File>,
            audioFiles: List<File>,
            voiceFiles: List<File>,
            vaultFiles: VaultExportFiles?,
        ): Pair<File, Triple<List<File>, List<File>, Pair<List<File>, VaultExportFiles?>>>? {
            if (osLinkMethod == null) return null
            val snapRoot = File(filesDir, ".backup_export_snap_${UUID.randomUUID().toString().take(8)}")
            try {
                fun linkList(
                    srcList: List<File>,
                    subDirName: String,
                    namesBySource: Map<File, String> = emptyMap(),
                ): List<File> {
                    if (srcList.isEmpty()) return emptyList()
                    val subDir = File(snapRoot, subDirName)
                    if (!subDir.isDirectory && !subDir.mkdirs()) {
                        throw IOException("Cannot create export snapshot subdir")
                    }
                    val linked = ArrayList<File>(srcList.size)
                    for (src in srcList) {
                        val dst = File(subDir, namesBySource[src] ?: src.name)
                        if (!tryHardLinkFile(src, dst)) {
                            throw IOException("Hardlink unsupported for ${src.name}")
                        }
                        linked.add(dst)
                    }
                    return linked
                }

                val snapMedia = linkList(mediaFiles, "user_photos", migrationOriginals.entries.associate { (name, file) -> file to name })
                val snapAudio = linkList(audioFiles, "user_audio")
                val snapVoice = linkList(voiceFiles, "user_voice")
                val snapVault = if (vaultFiles != null) {
                    val snapPrimary = linkList(vaultFiles.primaryMediaFiles, "vault_media/primary")
                    val snapDecoy = linkList(vaultFiles.decoyMediaFiles, "vault_media/decoy")
                    vaultFiles.copy(
                        primaryMediaFiles = snapPrimary,
                        decoyMediaFiles = snapDecoy,
                    )
                } else {
                    null
                }
                return snapRoot to Triple(snapMedia, snapAudio, snapVoice to snapVault)
            } catch (_: Throwable) {
                try { snapRoot.deleteRecursively() } catch (_: Exception) {}
                return null
            }
        }

        fun writeSnapshot(bundle: SnapshotExportBundle, targetOut: OutputStream): ExportSummary =
            exportArchive(
                libraryBytes = bundle.libraryBytes,
                memoriesBytes = bundle.memoriesBytes,
                ritualsBytes = bundle.ritualsBytes,
                photoFiles = bundle.mediaFiles,
                audioFiles = bundle.audioFiles,
                voiceFiles = bundle.voiceFiles,
                vaultFiles = bundle.vaultFiles,
                outputStream = targetOut,
                exportedAtMs = exportedAtMs,
                onProgress = onProgress,
                requiredPhotoNames = bundle.requiredPhotos,
                requiredAudioNames = bundle.requiredAudio,
                requiredVoiceNames = bundle.referencedVoices,
                migrationProgress = migrationProgress,
            )

        fun writeSnapshotArchiveToTemp(bundle: SnapshotExportBundle): ExportSummary {
            if (streamOutput != null) return writeSnapshot(bundle, streamOutput)
            val isEncrypted = !passphrase.isNullOrEmpty()
            var builtSummary: ExportSummary? = null
            FileOutputStream(tempArchiveFile).use { rawOut ->
                val targetOut: OutputStream = if (isEncrypted) {
                    Wye1CryptoStream.openEncryptingOutputStream(
                        delegate = rawOut,
                        passphrase = passphrase,
                        schemaVersion = SCHEMA_VERSION,
                    )
                } else {
                    rawOut
                }
                var writeOk = false
                try {
                    builtSummary = writeSnapshot(bundle, targetOut)
                    if (isEncrypted) {
                        Wye1CryptoStream.finishEncryptingStreamWithoutClosingUnderlying(targetOut)
                        rawOut.flush()
                    } else {
                        rawOut.flush()
                    }
                    try {
                        rawOut.fd.sync()
                    } catch (_: Exception) {
                    }
                    writeOk = true
                } finally {
                    if (isEncrypted) {
                        if (writeOk) {
                            try { targetOut.close() } catch (_: Exception) {}
                        } else {
                            Wye1CryptoStream.abortEncryptingStreamQuietly(targetOut)
                        }
                    }
                }
            }
            return builtSummary ?: throw BackupException("io_error", "Failed to build snapshot backup archive")
        }

        var unlockedBundle: SnapshotExportBundle? = null
        try {
            runExclusiveSnapshot {
                val photosDir = File(filesDir, "user_photos")
                val audioDir = File(filesDir, "user_audio")
                val voiceDir = File(filesDir, "user_voice")

                var libraryBytes = readStateBytesUnified(ENTRY_LIBRARY)
                var memoriesBytes = mergeMemoriesDeltaFileIntoBytes(
                    readStateBytesUnified(ENTRY_MEMORIES),
                    File(filesDir, "memories_state.delta.ndjson"),
                )
                var ritualsBytes = readStateBytesUnified(ENTRY_RITUALS)
                if (streamOutput != null) {
                    libraryBytes = materializeMigrationPaths(libraryBytes, filesDir, migrationOriginals)
                    ritualsBytes = materializeMigrationPaths(ritualsBytes, filesDir, migrationOriginals)
                    memoriesBytes = mergeMigrationExchangeHistory(memoriesBytes, exchangeHistoryJson)
                    requireArchivedVoiceFiles(memoriesBytes, voiceDir)
                }

                val refPair = collectReferencedMediaAndAudioNames(libraryBytes, ritualsBytes)
                val mediaFiles: List<File>
                val audioFiles: List<File>
                val requiredPhotos: Set<String>?
                val requiredAudio: Set<String>?

                if (refPair != null) {
                    requiredPhotos = refPair.first
                    requiredAudio = refPair.second
                    val resolvedPhotos = mutableListOf<File>()
                    for (name in refPair.first.sorted()) {
                        val f = migrationOriginals[name] ?: File(photosDir, name)
                        if (!f.isFile || !f.canRead()) {
                            throw BackupException(
                                ErrorClassifier.CODE_MISSING_MEDIA_FILE,
                                "Missing required media file: $name",
                            )
                        }
                        resolvedPhotos.add(f)
                    }
                    val resolvedAudio = mutableListOf<File>()
                    for (name in refPair.second.sorted()) {
                        val f = File(audioDir, name)
                        if (!f.isFile || !f.canRead()) {
                            throw BackupException(
                                ErrorClassifier.CODE_MISSING_MEDIA_FILE,
                                "Missing required audio file: $name",
                            )
                        }
                        resolvedAudio.add(f)
                    }
                    mediaFiles = resolvedPhotos
                    audioFiles = resolvedAudio
                } else {
                    // 兼容无 library_state.json 的旧版/极简快照场景
                    requiredPhotos = null
                    requiredAudio = null
                    mediaFiles = photosDir.listFiles()
                        ?.filter { it.isFile && it.canRead() && isAllowedMediaFileName(it.name) }
                        ?.sortedBy { it.name }
                        ?: emptyList()
                    audioFiles = audioDir.listFiles()
                        ?.filter { it.isFile && it.canRead() && isAllowedAudioFileName(it.name) }
                        ?.sortedBy { it.name }
                        ?: emptyList()
                }

                // 精确收集被引用的公开语音文件，绝不打包 user_voice/ 下的孤儿语音
                val referencedVoices = collectReferencedVoiceFileNames(libraryBytes, memoriesBytes, ritualsBytes)
                val voiceFiles = mutableListOf<File>()
                for (voiceName in referencedVoices.sorted()) {
                    val vf = File(voiceDir, voiceName)
                    if (!vf.isFile || !vf.canRead()) {
                        throw BackupException(
                            ErrorClassifier.CODE_MISSING_MEDIA_FILE,
                            "Missing required voice file: $voiceName",
                        )
                    }
                    voiceFiles.add(vf)
                }

                val vaultFiles = if (includeVault) collectVaultExportFilesFromDir(filesDir) else null
                val estimatedPayloadBytes = computeEstimatedExportBytes(
                    libraryBytes = libraryBytes,
                    memoriesBytes = memoriesBytes,
                    ritualsBytes = ritualsBytes,
                    mediaFiles = mediaFiles,
                    audioFiles = audioFiles,
                    voiceFiles = voiceFiles,
                    vaultFiles = vaultFiles,
                )
                if (streamOutput == null && !BackupArchivePolicy.hasSufficientRestoreSpace(availableSpaceBytes, estimatedPayloadBytes)) {
                    throw BackupException("insufficient_space", "Insufficient space to stage private export archive")
                }

                // 测试同步点：索引与必需媒体集合采集核对完毕，仍在排他闸门保护中。
                afterIndexCollectedHook?.invoke()

                // 优先同分区硬链接快照到隔离临时目录，立即释放排他写锁并在锁外流式打包（消除 GB 级导出阻塞全应用存储读写）
                val hardLinked = tryHardLinkSnapshot(mediaFiles, audioFiles, voiceFiles, vaultFiles)
                if (hardLinked != null) {
                    val (snapRoot, filesTriple) = hardLinked
                    val (snapMedia, snapAudio, voiceAndVault) = filesTriple
                    unlockedBundle = SnapshotExportBundle(
                        libraryBytes = libraryBytes,
                        memoriesBytes = memoriesBytes,
                        ritualsBytes = ritualsBytes,
                        mediaFiles = snapMedia,
                        audioFiles = snapAudio,
                        voiceFiles = voiceAndVault.first,
                        vaultFiles = voiceAndVault.second,
                        requiredPhotos = requiredPhotos,
                        requiredAudio = requiredAudio,
                        referencedVoices = referencedVoices,
                        snapshotTempDir = snapRoot,
                    )
                } else {
                    val inlineBundle = SnapshotExportBundle(
                        libraryBytes = libraryBytes,
                        memoriesBytes = memoriesBytes,
                        ritualsBytes = ritualsBytes,
                        mediaFiles = mediaFiles,
                        audioFiles = audioFiles,
                        voiceFiles = voiceFiles,
                        vaultFiles = vaultFiles,
                        requiredPhotos = requiredPhotos,
                        requiredAudio = requiredAudio,
                        referencedVoices = referencedVoices,
                        snapshotTempDir = null,
                    )
                    if (streamOutput != null) {
                        throw BackupException("io_error", "Could not pin media files for device migration")
                    }
                    summaryRef = writeSnapshotArchiveToTemp(inlineBundle)
                }
            }

            val offLockBundle = unlockedBundle
            if (offLockBundle != null) {
                summaryRef = writeSnapshotArchiveToTemp(offLockBundle)
            }

            succeeded = true
            return summaryRef ?: throw BackupException("io_error", "Failed to build snapshot backup archive")
        } finally {
            try { unlockedBundle?.snapshotTempDir?.deleteRecursively() } catch (_: Exception) {}
            if (!succeeded) {
                try { tempArchiveFile.delete() } catch (_: Exception) {}
            }
        }
    }

    internal fun mergeMigrationExchangeHistory(memories: ByteArray?, historyJson: String?): ByteArray? {
        if (historyJson.isNullOrEmpty()) return memories
        val jsonByteLimit = 64 * 1024 * 1024
        if (historyJson.length > jsonByteLimit) throw BackupException("archive_entry_limit", "Exchange history is too large")
        val incoming = JSONObject(historyJson).optJSONArray("entries")
            ?: throw BackupException("corrupt_archive", "Invalid exchange history snapshot")
        val root = memories?.let { JSONObject(String(it, StandardCharsets.UTF_8)) } ?: JSONObject()
        val entriesById = linkedMapOf<String, JSONObject>()
        for (array in listOfNotNull(root.optJSONArray("archivedExchangeDiary"), incoming)) {
            for (i in 0 until array.length()) {
                val entry = array.optJSONObject(i)
                    ?: throw BackupException("corrupt_archive", "Malformed exchange history entry")
                val id = entry.optString("entryId", "")
                if (id.isBlank() || entry.optString("photoId", "").isBlank()) {
                    throw BackupException("corrupt_archive", "Exchange history entry lacks a photo or entry identifier")
                }
                entriesById[id] = entry
            }
        }
        val entries = JSONArray()
        entriesById.values.forEach { entries.put(it) }
        root.put("archivedExchangeDiary", entries)
        val bytes = root.toString().toByteArray(StandardCharsets.UTF_8)
        if (bytes.size > jsonByteLimit) throw BackupException("archive_entry_limit", "Exchange history is too large")
        return bytes
    }

    private fun archivedVoiceNames(memories: JSONObject): Set<String> {
        val entries = memories.optJSONArray("archivedExchangeDiary") ?: return emptySet()
        val names = linkedSetOf<String>()
        for (i in 0 until entries.length()) {
            val entry = entries.optJSONObject(i) ?: continue
            if (entry.optLong("voiceDurationMs", 0L) <= 0L) continue
            val voice = entry.optString("voiceBlobHash", "")
            if (!isAllowedVoiceFileName(voice)) {
                throw BackupException("migration_missing_voice", "Exchange history contains a voice clip without a local filename")
            }
            names.add(voice)
        }
        return names
    }

    internal fun requireArchivedVoiceFiles(memories: ByteArray?, voiceDir: File) {
        if (memories == null) return
        for (name in archivedVoiceNames(JSONObject(String(memories, StandardCharsets.UTF_8)))) {
            val file = File(voiceDir, name)
            if (!file.isFile || !file.canRead() || file.length() !in 1L..MAX_VOICE_FILE_BYTES.toLong()) {
                throw BackupException("migration_missing_voice", "An exchange history voice clip is unavailable")
            }
        }
    }

    internal fun materializeMigrationPaths(
        bytes: ByteArray?,
        filesDir: File,
        originals: MutableMap<String, File>,
        missing: MutableSet<String>? = null,
    ): ByteArray? {
        if (bytes == null) return null
        val root = JSONObject(String(bytes, StandardCharsets.UTF_8))
        val originalDirectory = File(filesDir, "sync_blobs/original").canonicalFile

        fun normalize(path: String, photoHash: String = ""): String {
            if (!path.startsWith("sync://blob/")) return path
            val uriKey = path.removePrefix("sync://blob/").lowercase(Locale.US)
            val hash = photoHash.lowercase(Locale.US).takeIf(SHA256_HEX_REGEX::matches) ?: uriKey
            if (!SHA256_HEX_REGEX.matches(hash)) {
                throw BackupException("migration_missing_originals", "Unknown original for a synchronized image")
            }
            val source = File(originalDirectory, "$hash.bin").canonicalFile
            if (source.parentFile != originalDirectory || !source.isFile || source.length() <= 0L) {
                if (missing != null) {
                    missing.add(hash)
                    return path
                }
                throw BackupException("migration_missing_originals", "A synchronized image original has not been downloaded")
            }
            val name = "m4_$hash.photo"
            originals[name] = source
            return "$USER_PHOTOS_PREFIX$name"
        }

        fun walk(value: Any, depth: Int) {
            if (depth > 64) throw BackupException("corrupt_archive", "Migration metadata exceeds nesting limit")
            when (value) {
                is JSONObject -> {
                    for (field in listOf("assetPath", "photoPathSnapshot")) {
                        val original = value.optString(field, "")
                        val updated = normalize(original, if (field == "assetPath") value.optString("sha256", "") else "")
                        if (updated != original) {
                            value.put(field, updated)
                            val track = value.optString("motionVideoPath", "")
                            if (field == "assetPath" && track.isNotBlank()) {
                                val hash = updated.substringAfterLast("m4_").removeSuffix(".photo")
                                val video = File(track)
                                val rootDir = File(filesDir.canonicalFile, "sync_blobs")
                                val relative = video.relativeToOrNull(rootDir)?.invariantSeparatorsPath.orEmpty()
                                if (!Regex("[a-f0-9]{64}/motion/$hash[.]motion[.]mp4").matches(relative) ||
                                    video != video.canonicalFile || !video.isFile) {
                                    if (missing == null) throw BackupException("migration_missing_originals", "Missing motion track")
                                    missing.add(hash)
                                } else {
                                    val name = "m4_$hash.motion.mp4"
                                    originals[name] = video
                                    value.put("motionVideoPath", "$USER_PHOTOS_PREFIX$name")
                                }
                            }
                        }
                    }
                    value.optJSONArray("attachedPhotoPaths")?.let { attached ->
                        val rewritten = JSONArray()
                        for (i in 0 until attached.length()) rewritten.put(normalize(attached.optString(i, "")))
                        value.put("attachedPhotoPaths", rewritten)
                    }
                    val keys = value.keys()
                    while (keys.hasNext()) {
                        val key = keys.next()
                        (value.optJSONObject(key) ?: value.optJSONArray(key))?.let { walk(it, depth + 1) }
                    }
                }
                is JSONArray -> for (i in 0 until value.length()) value.optJSONObject(i)?.let { walk(it, depth + 1) }
            }
        }
        walk(root, 0)
        return root.toString().toByteArray(StandardCharsets.UTF_8)
    }

    internal fun collectVaultExportFilesFromDir(filesDir: File): VaultExportFiles? {
        val headerFile = File(filesDir, ENTRY_VAULT_HEADER)
        val primaryStateFile = File(filesDir, ENTRY_VAULT_STATE_PRIMARY)
        val decoyStateFile = File(filesDir, ENTRY_VAULT_STATE_DECOY)
        val primaryMediaDir = File(filesDir, "vault_media/primary")
        val decoyMediaDir = File(filesDir, "vault_media/decoy")

        val headerBytes = if (headerFile.isFile) {
            val bytes = readFileBoundedStrict(headerFile, MAX_VAULT_HEADER_BYTES, ErrorClassifier.CODE_CORRUPT_STATE)
            try {
                JSONObject(String(bytes, StandardCharsets.UTF_8))
            } catch (_: Exception) {
                throw BackupException(ErrorClassifier.CODE_CORRUPT_STATE, "Corrupted vault_header.json")
            }
            bytes
        } else {
            null
        }
        val primaryStateBytes = if (primaryStateFile.isFile) {
            val bytes = readFileBoundedStrict(primaryStateFile, MAX_VAULT_STATE_BYTES, ErrorClassifier.CODE_CORRUPT_STATE)
            if (!hasValidWyvsMagic(bytes)) {
                throw BackupException(ErrorClassifier.CODE_CORRUPT_STATE, "Corrupted vault_state_primary.enc")
            }
            bytes
        } else {
            null
        }
        val decoyStateBytes = if (decoyStateFile.isFile) {
            val bytes = readFileBoundedStrict(decoyStateFile, MAX_VAULT_STATE_BYTES, ErrorClassifier.CODE_CORRUPT_STATE)
            if (!hasValidWyvsMagic(bytes)) {
                throw BackupException(ErrorClassifier.CODE_CORRUPT_STATE, "Corrupted vault_state_decoy.enc")
            }
            bytes
        } else {
            null
        }
        val primaryMedia = primaryMediaDir.listFiles()
            ?.filter { it.isFile && it.canRead() && isAllowedVaultMediaFileName(it.name) }
            ?.sortedBy { it.name }
            ?: emptyList()
        val decoyMedia = decoyMediaDir.listFiles()
            ?.filter { it.isFile && it.canRead() && isAllowedVaultMediaFileName(it.name) }
            ?.sortedBy { it.name }
            ?: emptyList()

        val bundle = VaultExportFiles(
            headerBytes = headerBytes,
            primaryStateBytes = primaryStateBytes,
            decoyStateBytes = decoyStateBytes,
            primaryMediaFiles = primaryMedia,
            decoyMediaFiles = decoyMedia,
        )
        return if (bundle.hasAnyVaultData) bundle else null
    }

    private fun readFileBoundedStrict(file: File, maxBytes: Long, errorCode: String): ByteArray {
        val len = file.length()
        if (len <= 0L || len > maxBytes) {
            throw BackupException(errorCode, "File ${file.name} size out of bounds")
        }
        return BufferedInputStream(FileInputStream(file), IO_BUFFER_SIZE).use { input ->
            val out = ByteArrayOutputStream(minOf(len, 64L * 1024L).toInt())
            val buf = ByteArray(8192)
            var total = 0L
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                total += n.toLong()
                if (total > maxBytes) {
                    throw BackupException(errorCode, "File ${file.name} exceeds size limit")
                }
                out.write(buf, 0, n)
            }
            out.toByteArray()
        }
    }

    private fun hasValidWyvsMagic(bytes: ByteArray): Boolean =
        bytes.size >= MIN_VAULT_STATE_BYTES.toInt() &&
            bytes[0] == WYVS_MAGIC[0] &&
            bytes[1] == WYVS_MAGIC[1] &&
            bytes[2] == WYVS_MAGIC[2] &&
            bytes[3] == WYVS_MAGIC[3]

    fun isReadableVaultStateFile(file: File): Boolean {
        if (!file.isFile || !file.canRead()) return false
        val len = file.length()
        if (len < MIN_VAULT_STATE_BYTES || len > MAX_VAULT_STATE_BYTES) return false
        return try {
            FileInputStream(file).use { input ->
                val magic = ByteArray(4)
                var read = 0
                while (read < magic.size) {
                    val n = input.read(magic, read, magic.size - read)
                    if (n <= 0) return false
                    read += n
                }
                magic.contentEquals(WYVS_MAGIC)
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun computeEstimatedExportBytes(
        libraryBytes: ByteArray?,
        memoriesBytes: ByteArray?,
        ritualsBytes: ByteArray?,
        mediaFiles: List<File>,
        audioFiles: List<File>,
        voiceFiles: List<File> = emptyList(),
        vaultFiles: VaultExportFiles?,
    ): Long {
        var total = 0L
        fun addSafe(size: Long) {
            val s = size.coerceAtLeast(0L)
            total = if (total > Long.MAX_VALUE - s) Long.MAX_VALUE else total + s
        }
        libraryBytes?.let { addSafe(it.size.toLong()) }
        memoriesBytes?.let { addSafe(it.size.toLong()) }
        ritualsBytes?.let { addSafe(it.size.toLong()) }
        mediaFiles.forEach { addSafe(it.length()) }
        audioFiles.forEach { addSafe(it.length()) }
        voiceFiles.forEach { addSafe(it.length()) }
        if (vaultFiles != null) {
            vaultFiles.headerBytes?.let { addSafe(it.size.toLong()) }
            vaultFiles.primaryStateBytes?.let { addSafe(it.size.toLong()) }
            vaultFiles.decoyStateBytes?.let { addSafe(it.size.toLong()) }
            vaultFiles.primaryMediaFiles.forEach { addSafe(it.length()) }
            vaultFiles.decoyMediaFiles.forEach { addSafe(it.length()) }
        }
        return total
    }

    fun inspectArchive(
        archiveFile: File,
        availableSpaceBytes: Long,
        onProgress: (processed: Int, total: Int) -> Unit = { _, _ -> },
    ): InspectSummary {
        if (!archiveFile.isFile || archiveFile.length() <= 0L) {
            throw BackupException("corrupt_archive", "Backup archive does not exist or is empty")
        }
        val zip = try {
            ZipFile(archiveFile)
        } catch (error: ZipException) {
            throw BackupException("corrupt_archive", "Backup file is not a valid ZIP archive")
        } catch (error: IOException) {
            throw BackupException("corrupt_archive", error.message ?: "Could not open backup archive")
        }

        zip.use { zf ->
            val entries = mutableMapOf<String, ZipEntry>()
            val enumeration = zf.entries()
            var count = 0
            while (enumeration.hasMoreElements()) {
                count++
                if (count > MAX_ARCHIVE_ENTRIES) {
                    throw BackupException("corrupt_archive", "Backup archive exceeds maximum allowed entries")
                }
                val entry = enumeration.nextElement()
                val name = entry.name
                if (entry.isDirectory) {
                    if (!isSafeArchiveDirectoryPath(name)) {
                        throw BackupException("corrupt_archive", "Unsafe directory entry in archive")
                    }
                    continue
                }
                if (!isSafeArchiveEntryPath(name)) {
                    throw BackupException("corrupt_archive", "Unsafe entry path in archive")
                }
                if (entries.containsKey(name)) {
                    throw BackupException("corrupt_archive", "Duplicate entry in archive")
                }
                entries[name] = entry
            }

            val totalSteps = (entries.size + 1).coerceAtLeast(1)
            onProgress(0, totalSteps)

            val manifestEntry = entries[ENTRY_MANIFEST]
                ?: throw BackupException("invalid_manifest", "Missing manifest.json")
            val manifestText = readEntryUtf8(zf, manifestEntry, "invalid_manifest")
            val manifest = try {
                JSONObject(manifestText)
            } catch (_: Exception) {
                throw BackupException("invalid_manifest", "Malformed manifest.json")
            }

            val schemaVersion = manifest.optInt("schemaVersion", -1)
            if (schemaVersion !in 1..SCHEMA_VERSION) {
                throw BackupException("invalid_manifest", "Unsupported backup schemaVersion: $schemaVersion")
            }

            if (!entries.containsKey(ENTRY_LIBRARY) && !entries.containsKey(ENTRY_MEMORIES)) {
                throw BackupException("invalid_manifest", "Backup contains neither library_state.json nor memories_state.json")
            }

            val expectedFiles = parseExpectedFiles(manifest, schemaVersion)
            for ((expectedPath, _) in expectedFiles) {
                if (!entries.containsKey(expectedPath)) {
                    throw BackupException("corrupt_archive", "Archive is missing declared file: $expectedPath")
                }
            }
            if (schemaVersion >= 2) {
                val actualDataKeys = entries.keys - ENTRY_MANIFEST
                if (actualDataKeys != expectedFiles.keys) {
                    val undeclared = actualDataKeys.firstOrNull { it !in expectedFiles }
                    throw BackupException(
                        "corrupt_archive",
                        if (undeclared != null) {
                            "Archive contains undeclared entry: $undeclared"
                        } else {
                            "Archive entries do not match manifest files"
                        },
                    )
                }
            }

            var estimatedBytes = 0L
            var actualAudioCount = 0
            var actualAudioBytes = 0L
            var actualVoiceCount = 0
            var actualVoiceBytes = 0L
            val vaultPrimaryNames = mutableListOf<String>()
            var processed = 1
            onProgress(processed, totalSteps)

            for ((name, entry) in entries) {
                if (name != ENTRY_MANIFEST) {
                    val zipDeclaredSize = entry.size
                    val manifestDeclaredSize = expectedFiles[name]?.size ?: -1L
                    val effectiveSize = when {
                        zipDeclaredSize >= 0L && manifestDeclaredSize >= 0L -> maxOf(zipDeclaredSize, manifestDeclaredSize)
                        zipDeclaredSize >= 0L -> zipDeclaredSize
                        manifestDeclaredSize >= 0L -> manifestDeclaredSize
                        entry.compressedSize >= 0L -> entry.compressedSize * 2L
                        else -> 0L
                    }
                    if (effectiveSize < 0L || estimatedBytes > Long.MAX_VALUE - effectiveSize) {
                        throw BackupException("corrupt_archive", "Archive size overflow")
                    }
                    estimatedBytes += effectiveSize
                    if (name.startsWith(USER_AUDIO_PREFIX)) {
                        actualAudioCount++
                        actualAudioBytes += effectiveSize
                    } else if (name.startsWith(USER_VOICE_PREFIX)) {
                        actualVoiceCount++
                        actualVoiceBytes += effectiveSize
                    } else if (name.startsWith(VAULT_MEDIA_PRIMARY_PREFIX)) {
                        vaultPrimaryNames.add(name.removePrefix(VAULT_MEDIA_PRIMARY_PREFIX))
                    }
                }
                processed++
                onProgress(processed, totalSteps)
            }

            val libraryBytes = entries[ENTRY_LIBRARY]?.let { entry ->
                val text = readEntryUtf8(zf, entry, "corrupt_archive")
                try {
                    JSONObject(text)
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Invalid library_state.json")
                }
                text.toByteArray(StandardCharsets.UTF_8)
            }
            val memoriesBytes = entries[ENTRY_MEMORIES]?.let { entry ->
                val text = readEntryUtf8(zf, entry, "corrupt_archive")
                try {
                    JSONObject(text)
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Invalid memories_state.json")
                }
                text.toByteArray(StandardCharsets.UTF_8)
            }
            entries[ENTRY_RITUALS]?.let { entry ->
                val text = readEntryUtf8(zf, entry, "corrupt_archive")
                try {
                    JSONObject(text)
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Invalid rituals_state.json")
                }
            }
            entries[ENTRY_VAULT_HEADER]?.let { entry ->
                val text = readEntryUtf8(zf, entry, "corrupt_archive")
                try {
                    JSONObject(text)
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Invalid vault_header.json")
                }
            }

            if (!BackupArchivePolicy.hasSufficientRestoreSpace(availableSpaceBytes, estimatedBytes)) {
                throw BackupException("insufficient_space", "Insufficient storage space to restore backup")
            }

            val fallbackStats = computeStatsFromEntryNames(libraryBytes, memoriesBytes, entries.keys)
            val albumCount = manifest.optInt("albumCount", fallbackStats.albumCount).coerceAtLeast(0)
            val photoCount = manifest.optInt("photoCount", fallbackStats.photoCount).coerceAtLeast(0)
            val motionPhotoCount = manifest.optInt("motionPhotoCount", fallbackStats.motionPhotoCount).coerceAtLeast(0)
            val whisperCount = manifest.optInt("whisperCount", fallbackStats.whisperCount).coerceAtLeast(0)
            val trashCount = manifest.optInt("trashCount", fallbackStats.trashCount).coerceAtLeast(0)
            val exportedAtMs = manifest.optLong("exportedAtMs", 0L).coerceAtLeast(0L)
            val customAudioCount = if (manifest.has("customAudioCount") && !manifest.isNull("customAudioCount")) {
                manifest.optInt("customAudioCount", actualAudioCount).coerceAtLeast(0)
            } else {
                actualAudioCount
            }
            val customAudioBytes = if (manifest.has("customAudioBytes") && !manifest.isNull("customAudioBytes")) {
                manifest.optLong("customAudioBytes", actualAudioBytes).coerceAtLeast(0L)
            } else {
                actualAudioBytes
            }
            val voiceNoteCount = if (manifest.has("voiceNoteCount") && !manifest.isNull("voiceNoteCount")) {
                manifest.optInt("voiceNoteCount", actualVoiceCount).coerceAtLeast(0)
            } else {
                actualVoiceCount
            }
            val voiceNoteBytes = if (manifest.has("voiceNoteBytes") && !manifest.isNull("voiceNoteBytes")) {
                manifest.optLong("voiceNoteBytes", actualVoiceBytes).coerceAtLeast(0L)
            } else {
                actualVoiceBytes
            }
            val detectedVault = entries.containsKey(ENTRY_VAULT_HEADER) ||
                entries.containsKey(ENTRY_VAULT_STATE_PRIMARY) ||
                entries.keys.any { it.startsWith(VAULT_MEDIA_PREFIX) }
            val hasVault = jsonOptBoolean(manifest, "hasVault", detectedVault) || detectedVault
            val actualVaultItems = countLogicalVaultItemNames(vaultPrimaryNames)
            val vaultItemCount = if (manifest.has("vaultItemCount") && !manifest.isNull("vaultItemCount")) {
                manifest.optInt("vaultItemCount", actualVaultItems).coerceAtLeast(0)
            } else {
                actualVaultItems
            }
            val vaultAlbumCount = if (manifest.has("vaultAlbumCount") && !manifest.isNull("vaultAlbumCount")) {
                manifest.optInt("vaultAlbumCount", 0).coerceAtLeast(0)
            } else {
                0
            }

            return InspectSummary(
                albumCount = albumCount,
                photoCount = photoCount,
                motionPhotoCount = motionPhotoCount,
                whisperCount = whisperCount,
                exportedAtMs = exportedAtMs,
                estimatedBytes = estimatedBytes,
                customAudioCount = customAudioCount,
                customAudioBytes = customAudioBytes,
                trashCount = trashCount,
                hasVault = hasVault,
                vaultItemCount = vaultItemCount,
                vaultAlbumCount = vaultAlbumCount,
                schemaVersion = schemaVersion,
                voiceNoteCount = voiceNoteCount,
                voiceNoteBytes = voiceNoteBytes,
            )
        }
    }

    fun commitRestoreArchive(
        archiveFile: File?,
        filesDir: File,
        sandboxDir: File,
        rollbackDir: File,
        availableSpaceBytes: Long,
        imageValidator: (File) -> Boolean,
        videoValidator: (File) -> Boolean = ::isReadableMotionVideoFile,
        audioValidator: (File) -> Boolean = ::isReadableAudioFile,
        runExclusiveSwap: (() -> Unit) -> Unit = { it() },
        onProgress: (processed: Int, total: Int) -> Unit = { _, _ -> },
        onBeforeFinalizeSwap: (() -> Unit)? = null,
        replaceLocalVault: Boolean = false,
        vaultMediaValidator: (File) -> Boolean = ::isReadableVaultMediaFile,
        sessionId: String = rollbackDir.name.ifEmpty { UUID.randomUUID().toString() },
        simulateCrashBeforeCommit: Boolean = false,
        onVaultReplaced: () -> Unit = {},
        rollbackItemFailureHook: ((String) -> Boolean)? = null,
        simulateCrashAfterRolledBackMarker: Boolean = false,
        voiceValidator: (File) -> Boolean = ::isReadableVoiceFile,
        onInvalidateStateWal: () -> Unit = {},
        onInvalidateWalCacheOnly: (() -> Unit)? = null,
        archiveInput: InputStream? = null,
        migrationProgress: LanMigrationProgress? = null,
        cleanupFailureHook: ((String) -> Boolean)? = null,
    ): TxRecoveryResult {
        // 先复用全量包体、白名单路径、manifest 与空间校验。
        if (archiveInput == null) inspectArchive(
            archiveFile = requireNotNull(archiveFile),
            availableSpaceBytes = availableSpaceBytes,
            onProgress = { p, t ->
                if (t > 0) {
                    onProgress((p * 10 / t).coerceIn(0, 10), 100)
                }
            },
        )

        if (sandboxDir.exists()) sandboxDir.deleteRecursively()
        val sandboxPhotosDir = File(sandboxDir, "user_photos")
        val sandboxAudioDir = File(sandboxDir, "user_audio")
        val sandboxVoiceDir = File(sandboxDir, "user_voice")
        if ((!sandboxPhotosDir.mkdirs() && !sandboxPhotosDir.isDirectory) ||
            (!sandboxAudioDir.mkdirs() && !sandboxAudioDir.isDirectory) ||
            (!sandboxVoiceDir.mkdirs() && !sandboxVoiceDir.isDirectory)
        ) {
            throw BackupException("io_error", "Could not create restore sandbox directory")
        }

        try {
            if (archiveInput != null) {
                extractStreamingBackup(archiveInput, sandboxDir, availableSpaceBytes, onProgress, migrationProgress)
            } else {
                val sandboxCanonicalPrefix = sandboxDir.canonicalPath + File.separator
                val zip = try {
                    ZipFile(requireNotNull(archiveFile))
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Could not reopen staged backup archive")
                }

                zip.use { zf ->
                    val manifestEntry = zf.getEntry(ENTRY_MANIFEST)
                        ?: throw BackupException("invalid_manifest", "Missing manifest.json")
                    val manifest = try {
                        JSONObject(readEntryUtf8(zf, manifestEntry, "invalid_manifest"))
                    } catch (_: Exception) {
                        throw BackupException("invalid_manifest", "Malformed manifest.json")
                    }
                    val schemaVersion = manifest.optInt("schemaVersion", -1)
                    if (schemaVersion !in 1..SCHEMA_VERSION) {
                        throw BackupException("invalid_manifest", "Unsupported backup schemaVersion: $schemaVersion")
                    }
                    val expectedFiles = parseExpectedFiles(manifest, schemaVersion)

                    val dataEntries = mutableListOf<ZipEntry>()
                    val seenDataNames = LinkedHashSet<String>()
                    val enumeration = zf.entries()
                    var entryCount = 0
                    while (enumeration.hasMoreElements()) {
                        entryCount++
                        if (entryCount > MAX_ARCHIVE_ENTRIES) {
                            throw BackupException("corrupt_archive", "Backup archive exceeds maximum allowed entries")
                        }
                        val entry = enumeration.nextElement()
                        if (entry.isDirectory) {
                            if (!isSafeArchiveDirectoryPath(entry.name)) {
                                throw BackupException("corrupt_archive", "Unsafe directory entry")
                            }
                            continue
                        }
                        if (!isSafeArchiveEntryPath(entry.name)) {
                            throw BackupException("corrupt_archive", "Unsafe archive entry path")
                        }
                        if (entry.name != ENTRY_MANIFEST) {
                            if (!seenDataNames.add(entry.name)) {
                                throw BackupException("corrupt_archive", "Duplicate entry in archive")
                            }
                            dataEntries.add(entry)
                        }
                    }
                    if (schemaVersion >= 2 && seenDataNames != expectedFiles.keys) {
                        throw BackupException("corrupt_archive", "Archive entries do not match manifest files")
                    }

                    val totalSteps = (dataEntries.size + 2).coerceAtLeast(1)
                    var totalExtractedBytes = 0L
                    val maxExtractableBytes = (availableSpaceBytes - SPACE_SAFETY_MARGIN_BYTES).coerceAtLeast(0L)
            var processed = 0

                    for (entry in dataEntries) {
                        val outFile = File(sandboxDir, entry.name)
                        if (!outFile.canonicalPath.startsWith(sandboxCanonicalPrefix)) {
                            throw BackupException("corrupt_archive", "Zip Slip blocked during extraction")
                        }
                        outFile.parentFile?.mkdirs()

                        val (written, actualSha256) = extractEntryAndHash(
                            zf = zf,
                            entry = entry,
                            destFile = outFile,
                            remainingBudget = maxExtractableBytes - totalExtractedBytes,
                        )
                        totalExtractedBytes += written

                        val expected = expectedFiles[entry.name]
                        if (schemaVersion >= 2 && expected == null) {
                            throw BackupException("corrupt_archive", "Undeclared archive entry: ${entry.name}")
                        }
                        if (expected != null) {
                            if (expected.size != null && expected.size >= 0L && written != expected.size) {
                                throw BackupException("checksum_mismatch", "File size mismatch for ${entry.name}")
                            }
                            if (!expected.sha256.isNullOrBlank() &&
                                !actualSha256.equals(expected.sha256, ignoreCase = true)
                            ) {
                                throw BackupException("checksum_mismatch", "SHA-256 mismatch for ${entry.name}")
                            }
                        }

                        processed++
                        onProgress(10 + processed * 80 / totalSteps, 100)
                    }
                }
            }

            // 校验所有解压后的 JSON 与媒体文件可读性
            val sandboxLibrary = File(sandboxDir, ENTRY_LIBRARY)
            val sandboxMemories = File(sandboxDir, ENTRY_MEMORIES)
            val sandboxRituals = File(sandboxDir, ENTRY_RITUALS)
            val sandboxVaultHeader = File(sandboxDir, ENTRY_VAULT_HEADER)
            val sandboxVaultPrimaryState = File(sandboxDir, ENTRY_VAULT_STATE_PRIMARY)
            val sandboxVaultDecoyState = File(sandboxDir, ENTRY_VAULT_STATE_DECOY)
            val sandboxVaultMedia = File(sandboxDir, "vault_media")

            if (sandboxLibrary.isFile) {
                val rawLib = sandboxLibrary.readText(StandardCharsets.UTF_8)
                val remapped = try {
                    remapLibraryStateJson(
                        rawJson = rawLib,
                        targetPhotosDir = File(filesDir, "user_photos"),
                        sandboxPhotosDir = sandboxPhotosDir,
                        targetAudioDir = File(filesDir, "user_audio"),
                        sandboxAudioDir = sandboxAudioDir,
                    )
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Invalid library_state.json")
                }
                writeTextSynced(sandboxLibrary, remapped)
                try {
                    JSONObject(sandboxLibrary.readText(StandardCharsets.UTF_8))
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Remapped library_state.json failed validation")
                }
            }
            if (sandboxMemories.isFile) {
                try {
                    JSONObject(sandboxMemories.readText(StandardCharsets.UTF_8))
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Invalid memories_state.json")
                }
                if (archiveInput != null) {
                    requireArchivedVoiceFiles(sandboxMemories.readBytes(), sandboxVoiceDir)
                }
            }
            if (sandboxRituals.isFile) {
                val rawRituals = sandboxRituals.readText(StandardCharsets.UTF_8)
                val remappedRituals = try {
                    remapRitualsStateJson(
                        rawJson = rawRituals,
                        targetPhotosDir = File(filesDir, "user_photos"),
                        sandboxPhotosDir = sandboxPhotosDir,
                    )
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Invalid rituals_state.json")
                }
                writeTextSynced(sandboxRituals, remappedRituals)
                try {
                    JSONObject(sandboxRituals.readText(StandardCharsets.UTF_8))
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Remapped rituals_state.json failed validation")
                }
            }
            if (sandboxVaultHeader.isFile) {
                try {
                    JSONObject(sandboxVaultHeader.readText(StandardCharsets.UTF_8))
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Invalid vault_header.json")
                }
            }

            val extractedMedia = sandboxPhotosDir.listFiles()?.filter { it.isFile } ?: emptyList()
            for (media in extractedMedia) {
                when {
                    media.name.endsWith(".photo") -> {
                        if (!imageValidator(media)) {
                            throw BackupException("unreadable_media", "Unreadable photo in archive: ${media.name}")
                        }
                    }
                    media.name.endsWith(".motion.mp4") -> {
                        if (!videoValidator(media)) {
                            throw BackupException("unreadable_media", "Unreadable motion video in archive: ${media.name}")
                        }
                    }
                    else -> throw BackupException("corrupt_archive", "Unexpected media file: ${media.name}")
                }
            }
            val extractedAudio = sandboxAudioDir.listFiles()?.filter { it.isFile } ?: emptyList()
            for (audio in extractedAudio) {
                if (!isAllowedAudioFileName(audio.name)) {
                    throw BackupException("corrupt_archive", "Unexpected audio file: ${audio.name}")
                }
                if (!audioValidator(audio)) {
                    throw BackupException("unreadable_media", "Unreadable audio in archive: ${audio.name}")
                }
            }
            val extractedVoice = sandboxVoiceDir.listFiles()?.filter { it.isFile } ?: emptyList()
            for (voice in extractedVoice) {
                if (!isAllowedVoiceFileName(voice.name)) {
                    throw BackupException("corrupt_archive", "Unexpected voice file: ${voice.name}")
                }
                if (!voiceValidator(voice)) {
                    throw BackupException("unreadable_media", "Unreadable voice note in archive: ${voice.name}")
                }
            }

            val sandboxHasVault = sandboxVaultHeader.isFile ||
                sandboxVaultPrimaryState.isFile ||
                sandboxVaultDecoyState.isFile ||
                (sandboxVaultMedia.isDirectory &&
                    sandboxVaultMedia.walkTopDown().any { it.isFile })
            if (sandboxHasVault && replaceLocalVault) {
                if (!sandboxVaultHeader.isFile) {
                    throw BackupException("corrupt_archive", "Vault archive is missing vault_header.json")
                }
                try {
                    val headerJson = JSONObject(sandboxVaultHeader.readText(StandardCharsets.UTF_8))
                    if (headerJson.optInt("version", -1) < 1) {
                        throw BackupException("corrupt_archive", "Invalid vault_header.json version")
                    }
                } catch (e: BackupException) {
                    throw e
                } catch (_: Exception) {
                    throw BackupException("corrupt_archive", "Invalid vault_header.json")
                }
                if (sandboxVaultPrimaryState.isFile && !isReadableVaultStateFile(sandboxVaultPrimaryState)) {
                    throw BackupException("corrupt_archive", "Invalid WYVS header in vault_state_primary.enc")
                }
                if (sandboxVaultDecoyState.isFile && !isReadableVaultStateFile(sandboxVaultDecoyState)) {
                    throw BackupException("corrupt_archive", "Invalid WYVS header in vault_state_decoy.enc")
                }
                for (subName in listOf("primary", "decoy")) {
                    val subDir = File(sandboxVaultMedia, subName)
                    if (subDir.isDirectory) {
                        subDir.listFiles()?.filter { it.isFile }?.forEach { wyvm ->
                            if (!isAllowedVaultMediaFileName(wyvm.name)) {
                                throw BackupException("corrupt_archive", "Unexpected vault file: ${wyvm.name}")
                            }
                            if (!vaultMediaValidator(wyvm)) {
                                throw BackupException("unreadable_media", "Unreadable vault media: ${wyvm.name}")
                            }
                        }
                    }
                }
            }

            onProgress(95, 100)

            // 仅当调用方显式同意替换且归档确实包含完整合法暗室数据时才覆盖本机暗室，恢复无暗室老包绝不误删本机暗室！
            val effectiveReplaceVault = replaceLocalVault && sandboxHasVault

            // 最终两阶段事务日志切换：先排空写盘队列再拿独占锁，WAL 失效与暗室重置严格同步在独占写锁内部完成
            var commitOutcome = TxRecoveryResult(
                status = TxRecoveryStatus.CLEANED_COMMITTED,
                replacedVault = effectiveReplaceVault,
            )
            runExclusiveSwap {
                commitOutcome = performAtomicSwapWithTxLog(
                    filesDir = filesDir,
                    sandboxDir = sandboxDir,
                    rollbackDir = rollbackDir,
                    sessionId = sessionId,
                    replaceVault = effectiveReplaceVault,
                    onBeforeFinalizeSwap = onBeforeFinalizeSwap,
                    simulateCrashBeforeCommit = simulateCrashBeforeCommit,
                    rollbackItemFailureHook = rollbackItemFailureHook,
                    simulateCrashAfterRolledBackMarker = simulateCrashAfterRolledBackMarker,
                    onVaultReplaced = onVaultReplaced,
                    onInvalidateStateWal = onInvalidateStateWal,
                    onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
                    cleanupFailureHook = cleanupFailureHook,
                )
            }

            onProgress(100, 100)
            return commitOutcome
        } finally {
            sandboxDir.deleteRecursively()
        }
    }

    /**
     * 检查当前 `filesDir` 是否存在尚未彻底终结清理的恢复事务日志。
     * 供宿主冷启动、恢复入口或后台导入做写入门禁边界判断。
     */
    fun hasPendingRestoreTransaction(filesDir: File): Boolean =
        File(filesDir, RESTORE_TX_FILE_NAME).isFile

    /** Called under the shared storage lock. A pending cleanup may still invalidate sync state. */
    internal fun blocksSyncAccess(filesDir: File): Boolean {
        val file = File(filesDir, RESTORE_TX_FILE_NAME)
        if (!file.exists()) return false
        return try {
            val tx = JSONObject(file.readText(StandardCharsets.UTF_8))
            when (tx.optString("phase")) {
                TX_PHASE_ROLLED_BACK -> false
                TX_PHASE_COMMITTED -> !jsonOptBoolean(tx, "walInvalidated", false)
                else -> true
            }
        } catch (_: Exception) {
            true
        }
    }

    internal fun pendingReviewSession(filesDir: File): String? {
        val file = File(filesDir, RESTORE_TX_FILE_NAME)
        if (!file.isFile) return null
        val tx = JSONObject(file.readText(StandardCharsets.UTF_8))
        if (tx.optString("phase") != TX_PHASE_COMMITTED) return null
        val id = tx.optString("sessionId").trim().ifEmpty { return null }
        val path = tx.optString("rollbackDir", "").trim()
        val sidecar = readMatchingSidecarProgress(filesDir, id, TX_PHASE_COMMITTED, path)
        val mem = inMemoryCleanupFallbacks[inMemoryFallbackKey(filesDir, id, path)]
        if (!jsonOptBoolean(tx, "verificationRequired", false) &&
            !(sidecar != null && jsonOptBoolean(sidecar, "verificationRequired", false)) &&
            mem?.verificationRequired != true) return null
        return id
    }

    /**
     * 精准判断宿主当前是否必须开启“导入写入门禁”（阻止后台导入向 `filesDir` 写入新报告/整理项/原生日志）：
     * - 开启条件：存在 `PREPARE`/`SWAP_FILES`/损坏事务日志，或存在旧版无物理隔离且尚未可靠落盘 `CAPTURED` 的 `COMMITTED` 事务，
     *   或存在待核实（`verificationRequired`）/状态双写失败残留事务；
     * - 放行条件：不存在 `restore_tx.json`（`NO_TX`）、或 `ROLLED_BACK`、或新事务已将旧导入产物物理隔离在
     *   `rollbackDir/.tx_import_artifacts` 且 `rootCaptureState == CAPTURED && mediaImportsCaptureState == CAPTURED && !verificationRequired`。
     */
    fun requiresImportWriteGate(filesDir: File): Boolean {
        val txFile = File(filesDir, RESTORE_TX_FILE_NAME)
        if (!txFile.isFile) return false
        val tx = try {
            JSONObject(txFile.readText(StandardCharsets.UTF_8))
        } catch (_: Exception) {
            return true
        }
        val phase = tx.optString("phase", "").trim()
        if (phase == TX_PHASE_PREPARE || phase == TX_PHASE_SWAP_FILES) return true
        if (phase == TX_PHASE_ROLLED_BACK) return false
        if (phase != TX_PHASE_COMMITTED) return true

        val sessionId = tx.optString("sessionId", "").trim()
        val rollbackPath = tx.optString("rollbackDir", "").trim()
        val key = inMemoryFallbackKey(filesDir, sessionId, rollbackPath)
        val mem = inMemoryCleanupFallbacks[key]
        if (mem != null && (mem.verificationRequired || mem.rootCaptureState != CAPTURE_STATE_CAPTURED || mem.mediaImportsCaptureState != CAPTURE_STATE_CAPTURED)) {
            return true
        }
        val sidecar = readMatchingSidecarProgress(filesDir, sessionId, TX_PHASE_COMMITTED, rollbackPath)
        val rootState = resolveMergedCaptureState(tx, sidecar, "rootCaptureState")
        val mediaState = resolveMergedCaptureState(tx, sidecar, "mediaImportsCaptureState")
        val verificationReq = jsonOptBoolean(tx, "verificationRequired", false) ||
            (sidecar != null && jsonOptBoolean(sidecar, "verificationRequired", false))
        return verificationReq || rootState != CAPTURE_STATE_CAPTURED || mediaState != CAPTURE_STATE_CAPTURED
    }

    /**
     * 仅用于测试模拟跨进程重启时清空进程内兜底状态表。
     */
    internal fun clearInMemoryCleanupStateForTestsOnly() {
        inMemoryCleanupFallbacks.clear()
    }

    /**
     * 显式核实并收敛处于待核实态（`verificationRequired == true`）的旧版已提交事务：
     * - [UnverifiedLegacyCleanupResolution.KEEP_ALL_UNVERIFIED]：原位保留所有未核实导入文件不动，仅清理事务专属回滚仓与事务日志；
     * - [UnverifiedLegacyCleanupResolution.DELETE_ONLY_VERIFIED_DIGESTS]：仅删除调用方提供 `(relPath -> expectedSha256)`
     *   且磁盘实时摘要精确一致的文件，任何摘要缺失、读取失败或不匹配的文件均保留不动。
     */
    fun resolveUnverifiedCommittedCleanup(
        filesDir: File,
        resolution: UnverifiedLegacyCleanupResolution = UnverifiedLegacyCleanupResolution.KEEP_ALL_UNVERIFIED,
        verifiedStaleFileDigests: Map<String, String> = emptyMap(),
        onInvalidateStateWal: () -> Unit = {},
        onInvalidateWalCacheOnly: (() -> Unit)? = null,
        onVaultReplaced: () -> Unit = {},
        cleanupFailureHook: ((String) -> Boolean)? = null,
    ): TxRecoveryResult {
        val txFile = File(filesDir, RESTORE_TX_FILE_NAME)
        val sidecarFile = File(filesDir, RESTORE_TX_PROGRESS_FILE_NAME)
        if (!txFile.isFile) {
            if (sidecarFile.exists()) {
                try { sidecarFile.delete() } catch (_: Throwable) {}
            }
            return TxRecoveryResult(TxRecoveryStatus.NO_TX)
        }
        val tx = try {
            JSONObject(txFile.readText(StandardCharsets.UTF_8))
        } catch (_: Exception) {
            return recoverIncompleteRestoreDetailed(
                filesDir = filesDir,
                onInvalidateStateWal = onInvalidateStateWal,
                onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
                onVaultReplaced = onVaultReplaced,
                cleanupFailureHook = cleanupFailureHook,
            )
        }
        if (tx.optString("phase", "").trim() != TX_PHASE_COMMITTED) {
            return executeTxRollback(
                filesDir = filesDir,
                txFile = txFile,
                tx = tx,
                onInvalidateStateWal = onInvalidateStateWal,
                onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
                onVaultReplaced = onVaultReplaced,
                cleanupFailureHook = cleanupFailureHook,
            )
        }

        val sessionId = tx.optString("sessionId", "").trim()
        val rollbackPath = tx.optString("rollbackDir", "").trim()
        val rollbackDir = if (rollbackPath.isNotEmpty()) File(rollbackPath) else null
        val replaceVault = jsonOptBoolean(tx, "replaceVault", false)
        val touchedItems = parseStringArray(tx.optJSONArray("touchedItems")).filter(::isAllowedTxManagedItem)
        val backedUpItems = parseStringArray(tx.optJSONArray("backedUpItems")).filter(::isAllowedTxManagedItem)
        val quarantinedImportItems = parseStringArray(tx.optJSONArray("quarantinedImportItems"))
            .filter(::isLocalImportArtifactTopLevelName)
        val sidecar = readMatchingSidecarProgress(filesDir, sessionId, TX_PHASE_COMMITTED, rollbackPath)
        val fallbackKey = inMemoryFallbackKey(filesDir, sessionId, rollbackPath)
        val mem = inMemoryCleanupFallbacks[fallbackKey]
        val quarantinePath = tx.optString("importQuarantineDir", "").trim()
            .ifEmpty { sidecar?.optString("importQuarantineDir", "")?.trim().orEmpty() }
        val importQuarantineDir = if (quarantinePath.isNotEmpty()) {
            File(quarantinePath)
        } else if (rollbackDir != null) {
            File(rollbackDir, TX_IMPORT_QUARANTINE_DIR_NAME).takeIf { it.exists() }
        } else {
            null
        }

        val failedItems = mutableListOf<String>()
        val remainingUnverified = mutableListOf<PendingImportEntry>()

        if (resolution == UnverifiedLegacyCleanupResolution.DELETE_ONLY_VERIFIED_DIGESTS) {
            for ((rawPath, rawSha) in verifiedStaleFileDigests) {
                val relPath = rawPath.trim()
                val expectedSha = rawSha.trim()
                if (!isSafePendingImportRelPath(relPath)) continue
                val target = File(filesDir, relPath)
                if (!target.exists()) continue
                if (!target.isFile || !SHA256_HEX_REGEX.matches(expectedSha)) {
                    remainingUnverified.add(PendingImportEntry(relPath = relPath, kind = if (target.isDirectory) "dir" else "file", reason = "invalid_verified_digest"))
                    failedItems.add("hash:$relPath")
                    continue
                }
                val currentSha = sha256FileChecked(target, relPath, cleanupFailureHook)
                if (currentSha == null) {
                    remainingUnverified.add(PendingImportEntry(relPath = relPath, kind = "file", size = target.length(), sha256 = expectedSha, reason = "digest_read_failed"))
                    failedItems.add("hash:$relPath")
                    continue
                }
                if (!currentSha.equals(expectedSha, ignoreCase = true)) {
                    // 内容已改变（可能为新图库文件），原位保留不动
                    continue
                }
                if (!deleteSingleTargetChecked(target, relPath, cleanupFailureHook) && target.exists()) {
                    remainingUnverified.add(PendingImportEntry(relPath = relPath, kind = "file", size = target.length(), sha256 = expectedSha, reason = "delete_failed"))
                    failedItems.add(relPath)
                }
            }
        }

        val walInvalidatedPrev = jsonOptBoolean(tx, "walInvalidated", false) ||
            (sidecar != null && jsonOptBoolean(sidecar, "walInvalidated", false)) ||
            (mem?.walInvalidated == true)
        val vaultNotifiedPrev = !replaceVault ||
            jsonOptBoolean(tx, "vaultNotified", false) ||
            (sidecar != null && jsonOptBoolean(sidecar, "vaultNotified", false)) ||
            (mem?.vaultNotified == true)

        if (failedItems.isNotEmpty() || remainingUnverified.isNotEmpty()) {
            val stillPendingObj = buildTxJsonObject(
                sessionId = sessionId,
                phase = TX_PHASE_COMMITTED,
                rollbackDir = rollbackDir,
                replaceVault = replaceVault,
                touchedItems = touchedItems,
                backedUpItems = backedUpItems,
                importQuarantineDir = importQuarantineDir,
                quarantinedImportItems = quarantinedImportItems,
                importCleanupCaptured = false,
                pendingImportCleanup = emptyList(),
                walInvalidated = walInvalidatedPrev,
                vaultNotified = vaultNotifiedPrev,
                legacyCleanupAttempted = true,
                rootCaptureState = CAPTURE_STATE_UNCERTAIN,
                mediaImportsCaptureState = CAPTURE_STATE_UNCERTAIN,
                verificationRequired = true,
                unverifiedImportItems = remainingUnverified,
            )
            persistCommittedProgressWithFallback(
                filesDir = filesDir,
                txFile = txFile,
                progressObj = stillPendingObj,
                fallbackKey = fallbackKey,
                rootCaptureState = CAPTURE_STATE_UNCERTAIN,
                mediaImportsCaptureState = CAPTURE_STATE_UNCERTAIN,
                pendingImportEntries = emptyList(),
                unverifiedImportEntries = remainingUnverified,
                verificationRequired = true,
                walInvalidated = walInvalidatedPrev,
                vaultNotified = vaultNotifiedPrev,
                cleanupFailureHook = cleanupFailureHook,
            )
            return TxRecoveryResult(
                status = TxRecoveryStatus.COMMITTED_CLEANUP_PENDING,
                errorCode = CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED,
                failedItems = failedItems.distinct(),
                replacedVault = replaceVault,
                walInvalidated = walInvalidatedPrev,
                vaultNotified = vaultNotifiedPrev,
                txFileRemaining = txFile.exists(),
                verificationRequired = true,
                unverifiedItems = remainingUnverified.map { it.relPath }.distinct(),
                writeGateRequired = true,
            )
        }

        // 显式核实完成：将事务推进到 CAPTURED & pending=[] & verificationRequired=false，再走统一终态收口
        inMemoryCleanupFallbacks.remove(fallbackKey)
        val resolvedTx = buildTxJsonObject(
            sessionId = sessionId,
            phase = TX_PHASE_COMMITTED,
            rollbackDir = rollbackDir,
            replaceVault = replaceVault,
            touchedItems = touchedItems,
            backedUpItems = backedUpItems,
            importQuarantineDir = importQuarantineDir,
            quarantinedImportItems = quarantinedImportItems,
            importCleanupCaptured = true,
            pendingImportCleanup = emptyList(),
            walInvalidated = walInvalidatedPrev,
            vaultNotified = vaultNotifiedPrev,
            legacyCleanupAttempted = true,
            rootCaptureState = CAPTURE_STATE_CAPTURED,
            mediaImportsCaptureState = CAPTURE_STATE_CAPTURED,
            verificationRequired = false,
            unverifiedImportItems = emptyList(),
        )
        // 先尝试覆写 txFile/sidecar 清除旧的 UNCERTAIN 标记，再交 finalizeCommittedTx 删除回滚仓与日志
        try { writeTxJsonAtomicChecked(txFile, resolvedTx, cleanupFailureHook) } catch (_: Throwable) {}
        writeSidecarProgressAtomicChecked(filesDir, resolvedTx, cleanupFailureHook)
        return finalizeCommittedTx(
            filesDir = filesDir,
            txFile = txFile,
            tx = resolvedTx,
            onInvalidateStateWal = onInvalidateStateWal,
            onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
            onVaultReplaced = onVaultReplaced,
            cleanupFailureHook = cleanupFailureHook,
        )
    }

    /**
     * 读取当前残留恢复事务的阶段名（`PREPARE`/`SWAP_FILES`/`COMMITTED`/`ROLLED_BACK`），不存在或损坏时返回 null。
     */
    fun inspectPendingRestorePhase(filesDir: File): String? {
        val txFile = File(filesDir, RESTORE_TX_FILE_NAME)
        if (!txFile.isFile) return null
        return try {
            JSONObject(txFile.readText(StandardCharsets.UTF_8)).optString("phase", "").trim().ifEmpty { null }
        } catch (_: Exception) {
            null
        }
    }

    /**
     * 冷启动事务自愈（兼容 Boolean 返回值）：内部直接收敛至 [recoverIncompleteRestoreDetailed]。
     * 仅在存在活跃事务并已**完全**收敛且删除事务日志（`CLEANED_COMMITTED` 或 `ROLLED_BACK` 且 `!txFileRemaining`）时返回 true。
     */
    fun recoverIncompleteRestoreIfNeeded(filesDir: File): Boolean =
        recoverIncompleteRestoreDetailed(filesDir).completedCleanly

    /**
     * 完整版冷启动事务自愈（与即时回滚/提交终态清理共享同一套幂等函数）：
     * - `COMMITTED`：新图库已提交落盘，绝不回滚；按事务隔离仓/已捕获旧清单清理旧导入产物，
     *   独立执行缓存失效与暗室通知，并清理回滚仓与事务日志；任一步失败均返回 `COMMITTED_CLEANUP_PENDING`
     *   （`completedCleanly=false`）且落盘已捕获状态，后续重试绝不误删新图库写入的导入记录；
     * - `ROLLED_BACK`：原图库已完整恢复，仅失效非破坏性缓存并清理回滚仓与事务日志；清理失败返回 `ROLLED_BACK_CLEANUP_PENDING`；
     * - `PREPARE`：仅从回滚仓与隔离仓以同分区暂存副本恢复已搬入的项，严禁删除未搬走的线上原文件；
     * - `SWAP_FILES`：绝不移动消耗回滚源，校验 `backedUpItems` 与 `quarantinedImportItems` 完整性后逐项以同分区暂存副本替换线上目标；
     *   全部确认成功后先原子记录 `ROLLED_BACK`，再清理回滚仓与事务日志；
     * - 缺失预期回滚源或回滚写入失败时，保留现有线上目标与剩余回滚仓，返回 `ROLLBACK_INCOMPLETE`。
     */
    fun recoverIncompleteRestoreDetailed(
        filesDir: File,
        rollbackItemFailureHook: ((String) -> Boolean)? = null,
        simulateCrashAfterRolledBackMarker: Boolean = false,
        onInvalidateStateWal: () -> Unit = {},
        onInvalidateWalCacheOnly: (() -> Unit)? = null,
        onVaultReplaced: () -> Unit = {},
        cleanupFailureHook: ((String) -> Boolean)? = null,
    ): TxRecoveryResult {
        val txFile = File(filesDir, RESTORE_TX_FILE_NAME)
        val sidecarFile = File(filesDir, RESTORE_TX_PROGRESS_FILE_NAME)
        if (!txFile.isFile) {
            if (sidecarFile.exists()) {
                try { sidecarFile.delete() } catch (_: Throwable) {}
            }
            return TxRecoveryResult(TxRecoveryStatus.NO_TX)
        }
        val tx = try {
            JSONObject(txFile.readText(StandardCharsets.UTF_8))
        } catch (_: Exception) {
            return TxRecoveryResult(
                status = TxRecoveryStatus.ROLLBACK_INCOMPLETE,
                errorCode = ErrorClassifier.CODE_ROLLBACK_INCOMPLETE,
                failedItems = listOf(RESTORE_TX_FILE_NAME),
                txFileRemaining = true,
            )
        }
        if (tx.optString("phase").trim() !in setOf(
                TX_PHASE_PREPARE, TX_PHASE_SWAP_FILES, TX_PHASE_COMMITTED, TX_PHASE_ROLLED_BACK,
            )) {
            return TxRecoveryResult(
                status = TxRecoveryStatus.ROLLBACK_INCOMPLETE,
                errorCode = ErrorClassifier.CODE_ROLLBACK_INCOMPLETE,
                txFileRemaining = true,
            )
        }
        return executeTxRollback(
            filesDir = filesDir,
            txFile = txFile,
            tx = tx,
            rollbackItemFailureHook = rollbackItemFailureHook,
            simulateCrashAfterRolledBackMarker = simulateCrashAfterRolledBackMarker,
            onInvalidateStateWal = onInvalidateStateWal,
            onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
            onVaultReplaced = onVaultReplaced,
            cleanupFailureHook = cleanupFailureHook,
        )
    }

    internal fun isLocalImportArtifactTopLevelName(name: String): Boolean {
        if (name == MEDIA_IMPORTS_DIR_NAME) return true
        for (base in IMPORT_ARTIFACT_BASES) {
            if (name == base || name == "$base.bak" || name == "$base.tmp") return true
            if (name.startsWith("$base.") && (name.endsWith(".bak") || name.endsWith(".tmp"))) return true
        }
        return false
    }

    private fun isSafePendingImportRelPath(relPath: String): Boolean {
        if (relPath.isEmpty() || relPath.contains("..") || relPath.contains('\\') || relPath.startsWith('/')) {
            return false
        }
        if (!relPath.contains('/')) {
            return relPath != MEDIA_IMPORTS_DIR_NAME && isLocalImportArtifactTopLevelName(relPath)
        }
        if (!relPath.startsWith("$MEDIA_IMPORTS_DIR_NAME/")) return false
        val child = relPath.substring(MEDIA_IMPORTS_DIR_NAME.length + 1)
        return child.isNotEmpty() && !child.contains('/') && child != "." && child != ".."
    }

    private fun listDirChecked(
        dir: File,
        hookLabel: String,
        cleanupFailureHook: ((String) -> Boolean)?,
    ): Array<File>? {
        if (cleanupFailureHook?.invoke("list:$hookLabel") == true) {
            return null
        }
        return try {
            dir.listFiles()
        } catch (_: Throwable) {
            null
        }
    }

    private fun deleteSingleTargetChecked(
        target: File,
        hookLabel: String,
        cleanupFailureHook: ((String) -> Boolean)?,
    ): Boolean {
        if (cleanupFailureHook?.invoke("delete:$hookLabel") == true) {
            return false
        }
        if (!target.exists()) return true
        val deleted = try {
            target.delete()
        } catch (_: Throwable) {
            false
        }
        return deleted && !target.exists()
    }

    private fun deleteTreeChecked(
        target: File,
        hookLabel: String,
        cleanupFailureHook: ((String) -> Boolean)?,
    ): Boolean {
        if (cleanupFailureHook?.invoke("delete:$hookLabel") == true) {
            return false
        }
        if (!target.exists()) return true
        if (target.isDirectory) {
            val children = listDirChecked(target, hookLabel, cleanupFailureHook) ?: return false
            var allChildrenDeleted = true
            for (child in children) {
                if (!deleteTreeChecked(child, "$hookLabel/${child.name}", cleanupFailureHook)) {
                    allChildrenDeleted = false
                }
            }
            if (!allChildrenDeleted) return false
        }
        val deleted = try {
            target.delete()
        } catch (_: Throwable) {
            false
        }
        return deleted && !target.exists()
    }

    private fun sha256FileOrNull(file: File): String? =
        sha256FileChecked(file = file, hookLabel = null, cleanupFailureHook = null)

    private fun sha256FileChecked(
        file: File,
        hookLabel: String?,
        cleanupFailureHook: ((String) -> Boolean)?,
    ): String? {
        if (hookLabel != null && cleanupFailureHook?.invoke("hash:$hookLabel") == true) {
            return null
        }
        if (!file.isFile) return null
        return try {
            val digest = MessageDigest.getInstance("SHA-256")
            val buf = ByteArray(IO_BUFFER_SIZE)
            FileInputStream(file).use { input ->
                while (true) {
                    val read = input.read(buf)
                    if (read <= 0) break
                    digest.update(buf, 0, read)
                }
            }
            toHex(digest.digest())
        } catch (_: Throwable) {
            null
        }
    }

    private fun parsePendingImportEntries(arr: JSONArray?): MutableList<PendingImportEntry> {
        val result = mutableListOf<PendingImportEntry>()
        if (arr == null) return result
        val seen = LinkedHashSet<String>()
        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i)
            if (obj != null) {
                val relPath = obj.optString("path", "").trim()
                if (!isSafePendingImportRelPath(relPath) || !seen.add(relPath)) continue
                val kind = obj.optString("kind", "file").trim().ifEmpty { "file" }
                val size = if (obj.has("size") && !obj.isNull("size")) obj.optLong("size", -1L).takeIf { it >= 0L } else null
                val sha = obj.optString("sha256", "").trim().ifEmpty { null }
                val reason = obj.optString("reason", "").trim().ifEmpty { null }
                result.add(PendingImportEntry(relPath = relPath, kind = kind, size = size, sha256 = sha, reason = reason))
            } else {
                val relPath = arr.optString(i, "").trim()
                if (!isSafePendingImportRelPath(relPath) || !seen.add(relPath)) continue
                result.add(PendingImportEntry(relPath = relPath, kind = "file"))
            }
        }
        return result
    }

    private fun encodePendingImportEntries(entries: List<PendingImportEntry>): JSONArray = JSONArray().apply {
        for (entry in entries) {
            put(
                JSONObject().apply {
                    put("path", entry.relPath)
                    put("kind", entry.kind)
                    if (entry.size != null) put("size", entry.size)
                    if (!entry.sha256.isNullOrBlank()) put("sha256", entry.sha256)
                    if (!entry.reason.isNullOrBlank()) put("reason", entry.reason)
                },
            )
        }
    }

    private fun inMemoryFallbackKey(filesDir: File, sessionId: String, rollbackPath: String): String {
        val canonicalDir = try {
            filesDir.canonicalPath
        } catch (_: Throwable) {
            filesDir.absolutePath
        }
        return "$canonicalDir|$sessionId|$rollbackPath"
    }

    private fun normalizeCaptureState(raw: String?): String? = when (raw?.trim()) {
        CAPTURE_STATE_NOT_STARTED -> CAPTURE_STATE_NOT_STARTED
        CAPTURE_STATE_CAPTURED -> CAPTURE_STATE_CAPTURED
        CAPTURE_STATE_UNCERTAIN -> CAPTURE_STATE_UNCERTAIN
        else -> null
    }

    private fun resolveCaptureStateFromObj(obj: JSONObject?, key: String): String {
        if (obj == null) return CAPTURE_STATE_NOT_STARTED
        val explicit = normalizeCaptureState(obj.optString(key, ""))
        if (explicit != null) return explicit
        return if (jsonOptBoolean(obj, "importCleanupCaptured", false)) {
            CAPTURE_STATE_CAPTURED
        } else {
            CAPTURE_STATE_NOT_STARTED
        }
    }

    private fun resolveMergedCaptureState(tx: JSONObject, sidecar: JSONObject?, key: String): String {
        val txState = resolveCaptureStateFromObj(tx, key)
        if (sidecar == null) return txState
        val scState = resolveCaptureStateFromObj(sidecar, key)
        // UNCERTAIN 永不被旧的 NOT_STARTED 覆写；CAPTURED 仅在明确更晚更新时推进（用于显式核实收口）
        val txUpdated = tx.optLong("updatedAtMs", 0L)
        val scUpdated = sidecar.optLong("updatedAtMs", 0L)
        return when {
            txState == scState -> txState
            txState == CAPTURE_STATE_NOT_STARTED -> scState
            scState == CAPTURE_STATE_NOT_STARTED -> txState
            scUpdated >= txUpdated -> scState
            else -> txState
        }
    }

    private fun readMatchingSidecarProgress(
        filesDir: File,
        sessionId: String,
        phase: String,
        rollbackPath: String,
    ): JSONObject? {
        val sidecar = File(filesDir, RESTORE_TX_PROGRESS_FILE_NAME)
        if (!sidecar.isFile) return null
        return try {
            val obj = JSONObject(sidecar.readText(StandardCharsets.UTF_8))
            if (obj.optString("sessionId", "").trim() == sessionId &&
                obj.optString("phase", "").trim() == phase &&
                obj.optString("rollbackDir", "").trim() == rollbackPath
            ) {
                obj
            } else {
                null
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun writeTxJsonAtomicChecked(
        txFile: File,
        obj: JSONObject,
        cleanupFailureHook: ((String) -> Boolean)? = null,
    ): Boolean {
        if (cleanupFailureHook?.invoke("write:$RESTORE_TX_FILE_NAME") == true) {
            return false
        }
        return try {
            writeTxJsonAtomic(txFile, obj)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun writeSidecarProgressAtomicChecked(
        filesDir: File,
        progressObj: JSONObject,
        cleanupFailureHook: ((String) -> Boolean)? = null,
    ): Boolean {
        if (cleanupFailureHook?.invoke("write:$RESTORE_TX_PROGRESS_FILE_NAME") == true) {
            return false
        }
        val sidecar = File(filesDir, RESTORE_TX_PROGRESS_FILE_NAME)
        val tmp = File(filesDir, "$RESTORE_TX_PROGRESS_FILE_NAME.tmp")
        return try {
            writeTextSynced(tmp, progressObj.toString())
            if (!atomicRenameFile(tmp, sidecar)) {
                try { tmp.delete() } catch (_: Throwable) {}
                false
            } else {
                true
            }
        } catch (_: Throwable) {
            try { tmp.delete() } catch (_: Throwable) {}
            false
        }
    }

    private fun persistCommittedProgressWithFallback(
        filesDir: File,
        txFile: File,
        progressObj: JSONObject,
        fallbackKey: String,
        rootCaptureState: String,
        mediaImportsCaptureState: String,
        pendingImportEntries: List<PendingImportEntry>,
        unverifiedImportEntries: List<PendingImportEntry>,
        verificationRequired: Boolean,
        walInvalidated: Boolean,
        vaultNotified: Boolean,
        cleanupFailureHook: ((String) -> Boolean)?,
    ): Boolean {
        val txSaved = writeTxJsonAtomicChecked(txFile, progressObj, cleanupFailureHook)
        val sidecarSaved = writeSidecarProgressAtomicChecked(filesDir, progressObj, cleanupFailureHook)
        if (!txSaved && !sidecarSaved) {
            inMemoryCleanupFallbacks[fallbackKey] = InMemoryCleanupFallback(
                rootCaptureState = if (rootCaptureState == CAPTURE_STATE_NOT_STARTED) CAPTURE_STATE_UNCERTAIN else rootCaptureState,
                mediaImportsCaptureState = if (mediaImportsCaptureState == CAPTURE_STATE_NOT_STARTED) CAPTURE_STATE_UNCERTAIN else mediaImportsCaptureState,
                pendingImportEntries = pendingImportEntries.toList(),
                unverifiedImportEntries = unverifiedImportEntries.toList(),
                verificationRequired = true,
                walInvalidated = walInvalidated,
                vaultNotified = vaultNotified,
            )
            return false
        }
        inMemoryCleanupFallbacks.remove(fallbackKey)
        return true
    }

    private fun extractLibraryRefSnapshot(dir: File?): LibraryRefSnapshot? {
        if (dir == null) return null
        val libFile = File(dir, ENTRY_LIBRARY)
        if (!libFile.isFile) return null
        return try {
            val obj = JSONObject(libFile.readText(StandardCharsets.UTF_8))
            val albums = obj.optJSONArray("albums") ?: return null
            val albumIds = LinkedHashSet<String>()
            val photoIds = LinkedHashSet<String>()
            val mediaNames = LinkedHashSet<String>()
            for (i in 0 until albums.length()) {
                val album = albums.optJSONObject(i) ?: continue
                val aid = album.optString("albumId", "").trim()
                if (aid.isNotEmpty()) albumIds.add(aid)
                val photos = album.optJSONArray("photos") ?: continue
                for (j in 0 until photos.length()) {
                    val photo = photos.optJSONObject(j) ?: continue
                    val pid = photo.optString("id", "").trim()
                    if (pid.isNotEmpty()) photoIds.add(pid)
                    extractBaseFileName(photo.optString("assetPath", ""))?.let(mediaNames::add)
                    extractBaseFileName(photo.optString("motionVideoPath", ""))?.let(mediaNames::add)
                }
            }
            val trash = obj.optJSONArray("trashItems")
            if (trash != null) {
                for (i in 0 until trash.length()) {
                    val item = trash.optJSONObject(i) ?: continue
                    val pid = item.optString("id", "").trim()
                    if (pid.isNotEmpty()) photoIds.add(pid)
                    extractBaseFileName(item.optString("assetPath", ""))?.let(mediaNames::add)
                    extractBaseFileName(item.optString("motionVideoPath", ""))?.let(mediaNames::add)
                }
            }
            if (albumIds.isEmpty() && photoIds.isEmpty() && mediaNames.isEmpty()) null
            else LibraryRefSnapshot(albumIds = albumIds, photoIds = photoIds, mediaNames = mediaNames)
        } catch (_: Throwable) {
            null
        }
    }

    private fun extractBaseFileName(rawPath: String): String? {
        val clean = rawPath.trim()
        if (clean.isEmpty()) return null
        val slash = maxOf(clean.lastIndexOf('/'), clean.lastIndexOf('\\'))
        val name = if (slash >= 0) clean.substring(slash + 1) else clean
        return name.trim().ifEmpty { null }
    }

    /**
     * 跨进程双写失败兜底的严格新库归属判定：
     * 仅在具备明确证据（`createdAtMs > txUpdatedAtMs`，或对比 `rollbackDir` 证明引用了仅属于当前新图库 B 的相册/照片/原件/新报告批次）
     * 时判定为新图库文件并阻止误删，绝不误伤普通旧版遗留事务。
     */
    private fun isProvenNewLibraryArtifact(
        file: File,
        relPath: String,
        txUpdatedAtMs: Long,
        newOnlyAlbums: Set<String>,
        newOnlyPhotos: Set<String>,
        newOnlyMedia: Set<String>,
        protectedOperationIds: Set<String>,
        protectedBatchIds: Set<String>,
    ): Boolean {
        if (!file.isFile) return false
        val obj = try {
            JSONObject(file.readText(StandardCharsets.UTF_8))
        } catch (_: Throwable) {
            return false
        }
        val isReport = relPath.startsWith("import_report_history.json")
        val isTriage = relPath.startsWith("import_triage_state.json")
        val isJournal = relPath.startsWith("$MEDIA_IMPORTS_DIR_NAME/")

        if (isReport || isTriage) {
            val batches = obj.optJSONArray("batches") ?: return false
            for (i in 0 until batches.length()) {
                val batch = batches.optJSONObject(i) ?: continue
                val createdAtMs = batch.optLong("createdAtMs", 0L)
                if (txUpdatedAtMs > 0L && createdAtMs > txUpdatedAtMs) {
                    return true
                }
                if (isReport) {
                    val targetAlbumId = batch.optString("targetAlbumId", "").trim()
                    if (targetAlbumId.isNotEmpty() && targetAlbumId in newOnlyAlbums) return true
                    val items = batch.optJSONArray("items")
                    if (items != null) {
                        for (j in 0 until items.length()) {
                            val pid = items.optJSONObject(j)?.optString("photoId", "")?.trim().orEmpty()
                            if (pid.isNotEmpty() && pid in newOnlyPhotos) return true
                        }
                    }
                } else {
                    val photos = batch.optJSONArray("photos")
                    if (photos != null) {
                        for (j in 0 until photos.length()) {
                            val pid = photos.optString(j, "").trim()
                            if (pid.isNotEmpty() && pid in newOnlyPhotos) return true
                        }
                    }
                }
            }
            return false
        }

        if (isJournal) {
            val opId = obj.optString("operationId", "").trim()
            if (opId.isNotEmpty() && opId in protectedOperationIds) return true
            val batchId = obj.optString("batchId", "").trim()
            if (batchId.isNotEmpty() && batchId in protectedBatchIds) return true
            val targetAlbumId = obj.optString("targetAlbumId", "").trim()
            if (targetAlbumId.isNotEmpty() && targetAlbumId in newOnlyAlbums) return true
            val createdAtMs = obj.optLong("createdAtMs", 0L)
            if (txUpdatedAtMs > 0L && createdAtMs > txUpdatedAtMs) return true
            val items = obj.optJSONArray("items")
            if (items != null) {
                for (i in 0 until items.length()) {
                    val item = items.optJSONObject(i) ?: continue
                    val record = item.optJSONObject("record") ?: item
                    val pid = record.optString("photoId", "").trim().ifEmpty { record.optString("id", "").trim() }
                    if (pid.isNotEmpty() && pid in newOnlyPhotos) return true
                    val assetName = extractBaseFileName(record.optString("assetPath", ""))
                    if (assetName != null && assetName in newOnlyMedia) return true
                    val motionName = extractBaseFileName(record.optString("motionVideoPath", ""))
                    if (motionName != null && motionName in newOnlyMedia) return true
                }
            }
            return false
        }
        return false
    }

    private fun collectProtectedReportRefs(
        reportFile: File,
        protectedOperationIdsOut: MutableSet<String>,
        protectedBatchIdsOut: MutableSet<String>,
    ) {
        if (!reportFile.isFile) return
        try {
            val obj = JSONObject(reportFile.readText(StandardCharsets.UTF_8))
            val batches = obj.optJSONArray("batches") ?: return
            for (i in 0 until batches.length()) {
                val batch = batches.optJSONObject(i) ?: continue
                val bid = batch.optString("batchId", "").trim()
                if (bid.isNotEmpty()) protectedBatchIdsOut.add(bid)
                val chunks = batch.optJSONArray("chunks") ?: continue
                for (j in 0 until chunks.length()) {
                    val opId = chunks.optJSONObject(j)?.optString("operationId", "")?.trim().orEmpty()
                    if (opId.isNotEmpty()) protectedOperationIdsOut.add(opId)
                }
            }
        } catch (_: Throwable) {
        }
    }

    private fun addOrUpdateUnverifiedEntry(
        list: MutableList<PendingImportEntry>,
        entry: PendingImportEntry,
    ) {
        val idx = list.indexOfFirst { it.relPath == entry.relPath }
        if (idx >= 0) {
            list[idx] = entry
        } else {
            list.add(entry)
        }
    }

    private fun inventoryUncertainRoot(
        filesDir: File,
        unverifiedOut: MutableList<PendingImportEntry>,
        failedOut: MutableList<String>,
        cleanupFailureHook: ((String) -> Boolean)?,
    ) {
        val listedRoot = listDirChecked(filesDir, "filesDir", cleanupFailureHook)
        if (listedRoot == null) {
            failedOut.add("list:filesDir")
            return
        }
        for (candidate in listedRoot) {
            if (candidate.name == MEDIA_IMPORTS_DIR_NAME || !isLocalImportArtifactTopLevelName(candidate.name)) continue
            if (!candidate.exists()) continue
            val isDir = candidate.isDirectory
            addOrUpdateUnverifiedEntry(
                unverifiedOut,
                PendingImportEntry(
                    relPath = candidate.name,
                    kind = if (isDir) "dir" else "file",
                    size = if (isDir) null else candidate.length(),
                    sha256 = if (isDir) null else sha256FileChecked(candidate, candidate.name, cleanupFailureHook),
                    reason = "uncertain_root_scope",
                ),
            )
        }
    }

    private fun inventoryUncertainMediaImports(
        filesDir: File,
        unverifiedOut: MutableList<PendingImportEntry>,
        failedOut: MutableList<String>,
        cleanupFailureHook: ((String) -> Boolean)?,
    ) {
        val mediaImportsDir = File(filesDir, MEDIA_IMPORTS_DIR_NAME)
        if (!mediaImportsDir.isDirectory) return
        val entries = listDirChecked(mediaImportsDir, MEDIA_IMPORTS_DIR_NAME, cleanupFailureHook)
        if (entries == null) {
            failedOut.add("list:$MEDIA_IMPORTS_DIR_NAME")
            return
        }
        for (entry in entries) {
            if (!entry.exists()) continue
            val relPath = "$MEDIA_IMPORTS_DIR_NAME/${entry.name}"
            val isDir = entry.isDirectory
            addOrUpdateUnverifiedEntry(
                unverifiedOut,
                PendingImportEntry(
                    relPath = relPath,
                    kind = if (isDir) "dir" else "file",
                    size = if (isDir) null else entry.length(),
                    sha256 = if (isDir) null else sha256FileChecked(entry, relPath, cleanupFailureHook),
                    reason = "uncertain_media_imports_scope",
                ),
            )
        }
    }

    /**
     * 兼容内部清理入口：按严格 fail-closed 规则清理旧库导入产物（枚举失败时不盲删）。
     */
    internal fun clearLocalImportArtifactsAfterCommit(
        filesDir: File,
        cleanupFailureHook: ((String) -> Boolean)? = null,
    ): Boolean {
        val failed = mutableListOf<String>()
        val pending = mutableListOf<PendingImportEntry>()
        val unverified = mutableListOf<PendingImportEntry>()
        val rootState = captureAndCleanLegacyRootScope(
            filesDir = filesDir,
            txUpdatedAtMs = 0L,
            newOnlyAlbums = emptySet(),
            newOnlyPhotos = emptySet(),
            newOnlyMedia = emptySet(),
            protectedOperationIdsOut = linkedSetOf(),
            protectedBatchIdsOut = linkedSetOf(),
            pendingOut = pending,
            unverifiedOut = unverified,
            failedOut = failed,
            cleanupFailureHook = cleanupFailureHook,
        )
        val mediaState = captureAndCleanLegacyMediaImportsScope(
            filesDir = filesDir,
            txUpdatedAtMs = 0L,
            newOnlyAlbums = emptySet(),
            newOnlyPhotos = emptySet(),
            newOnlyMedia = emptySet(),
            protectedOperationIds = emptySet(),
            protectedBatchIds = emptySet(),
            pendingOut = pending,
            unverifiedOut = unverified,
            failedOut = failed,
            cleanupFailureHook = cleanupFailureHook,
        )
        return rootState == CAPTURE_STATE_CAPTURED &&
            mediaState == CAPTURE_STATE_CAPTURED &&
            pending.isEmpty() &&
            unverified.isEmpty() &&
            failed.isEmpty()
    }

    private fun captureAndCleanLegacyRootScope(
        filesDir: File,
        txUpdatedAtMs: Long,
        newOnlyAlbums: Set<String>,
        newOnlyPhotos: Set<String>,
        newOnlyMedia: Set<String>,
        protectedOperationIdsOut: MutableSet<String>,
        protectedBatchIdsOut: MutableSet<String>,
        pendingOut: MutableList<PendingImportEntry>,
        unverifiedOut: MutableList<PendingImportEntry>,
        failedOut: MutableList<String>,
        cleanupFailureHook: ((String) -> Boolean)?,
    ): String {
        val listedRoot = listDirChecked(filesDir, "filesDir", cleanupFailureHook)
        if (listedRoot == null) {
            failedOut.add("list:filesDir")
            // 首次目录枚举失败：严禁盲删顶层文件，直接转入 UNCERTAIN 待核实态
            return CAPTURE_STATE_UNCERTAIN
        }

        val topLevelNames = LinkedHashSet<String>()
        for (base in IMPORT_ARTIFACT_BASES) {
            topLevelNames.add(base)
            topLevelNames.add("$base.bak")
            topLevelNames.add("$base.tmp")
        }
        listedRoot.forEach { candidate ->
            if (candidate.name != MEDIA_IMPORTS_DIR_NAME && isLocalImportArtifactTopLevelName(candidate.name)) {
                topLevelNames.add(candidate.name)
            }
        }

        for (name in topLevelNames) {
            val target = File(filesDir, name)
            if (!target.exists()) continue
            val isDir = target.isDirectory
            if (!isDir && isProvenNewLibraryArtifact(
                    file = target,
                    relPath = name,
                    txUpdatedAtMs = txUpdatedAtMs,
                    newOnlyAlbums = newOnlyAlbums,
                    newOnlyPhotos = newOnlyPhotos,
                    newOnlyMedia = newOnlyMedia,
                    protectedOperationIds = protectedOperationIdsOut,
                    protectedBatchIds = protectedBatchIdsOut,
                )
            ) {
                if (name.startsWith("import_report_history.json")) {
                    collectProtectedReportRefs(target, protectedOperationIdsOut, protectedBatchIdsOut)
                }
                addOrUpdateUnverifiedEntry(
                    unverifiedOut,
                    PendingImportEntry(
                        relPath = name,
                        kind = "file",
                        size = target.length(),
                        sha256 = sha256FileChecked(target, name, cleanupFailureHook),
                        reason = "proven_new_library_artifact",
                    ),
                )
                continue
            }
            val deleted = deleteSingleTargetChecked(target, name, cleanupFailureHook)
            if (!deleted && target.exists()) {
                if (isDir) {
                    failedOut.add(name)
                    pendingOut.add(PendingImportEntry(relPath = name, kind = "dir"))
                } else {
                    val digest = sha256FileChecked(target, name, cleanupFailureHook)
                    if (digest != null && SHA256_HEX_REGEX.matches(digest)) {
                        failedOut.add(name)
                        pendingOut.add(
                            PendingImportEntry(
                                relPath = name,
                                kind = "file",
                                size = target.length(),
                                sha256 = digest,
                            ),
                        )
                    } else {
                        // 首次捕获即无法读取摘要：缺证据时绝不放入无摘要待删列表，转入待核实保留
                        failedOut.add("hash:$name")
                        addOrUpdateUnverifiedEntry(
                            unverifiedOut,
                            PendingImportEntry(
                                relPath = name,
                                kind = "file",
                                size = target.length(),
                                sha256 = null,
                                reason = "missing_digest_on_capture",
                            ),
                        )
                    }
                }
            }
        }
        return CAPTURE_STATE_CAPTURED
    }

    private fun captureAndCleanLegacyMediaImportsScope(
        filesDir: File,
        txUpdatedAtMs: Long,
        newOnlyAlbums: Set<String>,
        newOnlyPhotos: Set<String>,
        newOnlyMedia: Set<String>,
        protectedOperationIds: Set<String>,
        protectedBatchIds: Set<String>,
        pendingOut: MutableList<PendingImportEntry>,
        unverifiedOut: MutableList<PendingImportEntry>,
        failedOut: MutableList<String>,
        cleanupFailureHook: ((String) -> Boolean)?,
    ): String {
        val mediaImportsDir = File(filesDir, MEDIA_IMPORTS_DIR_NAME)
        if (!mediaImportsDir.isDirectory) {
            return CAPTURE_STATE_CAPTURED
        }
        val entries = listDirChecked(mediaImportsDir, MEDIA_IMPORTS_DIR_NAME, cleanupFailureHook)
        if (entries == null) {
            failedOut.add("list:$MEDIA_IMPORTS_DIR_NAME")
            // 首次枚举 media_imports 失败：严禁后续无条件重扫清空，直接转入 UNCERTAIN 待核实态
            return CAPTURE_STATE_UNCERTAIN
        }
        for (entry in entries) {
            val relPath = "$MEDIA_IMPORTS_DIR_NAME/${entry.name}"
            val isDir = entry.isDirectory
            if (!isDir && isProvenNewLibraryArtifact(
                    file = entry,
                    relPath = relPath,
                    txUpdatedAtMs = txUpdatedAtMs,
                    newOnlyAlbums = newOnlyAlbums,
                    newOnlyPhotos = newOnlyPhotos,
                    newOnlyMedia = newOnlyMedia,
                    protectedOperationIds = protectedOperationIds,
                    protectedBatchIds = protectedBatchIds,
                )
            ) {
                addOrUpdateUnverifiedEntry(
                    unverifiedOut,
                    PendingImportEntry(
                        relPath = relPath,
                        kind = "file",
                        size = entry.length(),
                        sha256 = sha256FileChecked(entry, relPath, cleanupFailureHook),
                        reason = "proven_new_library_artifact",
                    ),
                )
                continue
            }
            val deleted = deleteTreeChecked(entry, relPath, cleanupFailureHook)
            if (!deleted && entry.exists()) {
                if (isDir) {
                    failedOut.add(relPath)
                    pendingOut.add(PendingImportEntry(relPath = relPath, kind = "dir"))
                } else {
                    val digest = sha256FileChecked(entry, relPath, cleanupFailureHook)
                    if (digest != null && SHA256_HEX_REGEX.matches(digest)) {
                        failedOut.add(relPath)
                        pendingOut.add(
                            PendingImportEntry(
                                relPath = relPath,
                                kind = "file",
                                size = entry.length(),
                                sha256 = digest,
                            ),
                        )
                    } else {
                        failedOut.add("hash:$relPath")
                        addOrUpdateUnverifiedEntry(
                            unverifiedOut,
                            PendingImportEntry(
                                relPath = relPath,
                                kind = "file",
                                size = entry.length(),
                                sha256 = null,
                                reason = "missing_digest_on_capture",
                            ),
                        )
                    }
                }
            }
        }
        return CAPTURE_STATE_CAPTURED
    }

    /**
     * 统一幂等已提交终态清理引擎（供正常提交与冷启动自愈共用，零分叉）：
     * - 绝不回滚已提交的新图库；
     * - 新事务仅清理 `rollbackDir/.tx_import_artifacts`；旧版无隔离事务首次捕获失败后禁止无条件重扫清空当前目录；
     * - 重试清理严格 fail-closed：摘要缺失、读取失败或无法证明归属时一律保留并标记待核实，绝不误删新库记录或误报完成；
     * - 清理异常绝不跳过缓存失效；双写持久化失败时显式上报并登记进程内兜底门禁。
     */
    private fun finalizeCommittedTx(
        filesDir: File,
        txFile: File,
        tx: JSONObject,
        onInvalidateStateWal: () -> Unit = {},
        onInvalidateWalCacheOnly: (() -> Unit)? = null,
        onVaultReplaced: () -> Unit = {},
        cleanupFailureHook: ((String) -> Boolean)? = null,
    ): TxRecoveryResult {
        val sessionId = tx.optString("sessionId", "").trim()
        val rollbackPath = tx.optString("rollbackDir", "").trim()
        val rollbackDir = if (rollbackPath.isNotEmpty()) File(rollbackPath) else null
        val replaceVault = jsonOptBoolean(tx, "replaceVault", false)
        val touchedItems = parseStringArray(tx.optJSONArray("touchedItems")).filter(::isAllowedTxManagedItem)
        val backedUpItems = parseStringArray(tx.optJSONArray("backedUpItems")).filter(::isAllowedTxManagedItem)
        val quarantinedImportItems = parseStringArray(tx.optJSONArray("quarantinedImportItems"))
            .filter(::isLocalImportArtifactTopLevelName)
        val quarantinePathFromTx = tx.optString("importQuarantineDir", "").trim()
        val txUpdatedAtMs = tx.optLong("updatedAtMs", 0L)
        val fallbackKey = inMemoryFallbackKey(filesDir, sessionId, rollbackPath)
        val mem = inMemoryCleanupFallbacks[fallbackKey]

        val sidecar = readMatchingSidecarProgress(
            filesDir = filesDir,
            sessionId = sessionId,
            phase = TX_PHASE_COMMITTED,
            rollbackPath = rollbackPath,
        )
        val effectiveQuarantinePath = quarantinePathFromTx.ifEmpty {
            sidecar?.optString("importQuarantineDir", "")?.trim().orEmpty()
        }
        val importQuarantineDir = if (effectiveQuarantinePath.isNotEmpty()) {
            File(effectiveQuarantinePath)
        } else if (rollbackDir != null) {
            File(rollbackDir, TX_IMPORT_QUARANTINE_DIR_NAME).takeIf { it.exists() }
        } else {
            null
        }

        var rootCaptureState = resolveMergedCaptureState(tx, sidecar, "rootCaptureState")
        var mediaImportsCaptureState = resolveMergedCaptureState(tx, sidecar, "mediaImportsCaptureState")
        if (mem != null) {
            if (mem.rootCaptureState == CAPTURE_STATE_UNCERTAIN || rootCaptureState == CAPTURE_STATE_NOT_STARTED) {
                rootCaptureState = mem.rootCaptureState
            }
            if (mem.mediaImportsCaptureState == CAPTURE_STATE_UNCERTAIN || mediaImportsCaptureState == CAPTURE_STATE_NOT_STARTED) {
                mediaImportsCaptureState = mem.mediaImportsCaptureState
            }
        }

        val txCapturedAny = jsonOptBoolean(tx, "importCleanupCaptured", false) ||
            rootCaptureState == CAPTURE_STATE_CAPTURED ||
            mediaImportsCaptureState == CAPTURE_STATE_CAPTURED
        val sidecarCapturedAny = sidecar != null && (
            jsonOptBoolean(sidecar, "importCleanupCaptured", false) ||
                resolveCaptureStateFromObj(sidecar, "rootCaptureState") == CAPTURE_STATE_CAPTURED ||
                resolveCaptureStateFromObj(sidecar, "mediaImportsCaptureState") == CAPTURE_STATE_CAPTURED
            )

        val pendingImportEntries: MutableList<PendingImportEntry> = when {
            mem != null -> mem.pendingImportEntries.toMutableList()
            sidecarCapturedAny && !txCapturedAny -> parsePendingImportEntries(sidecar.optJSONArray("pendingImportCleanup"))
            sidecarCapturedAny && txCapturedAny -> {
                val txUp = tx.optLong("updatedAtMs", 0L)
                val scUp = sidecar.optLong("updatedAtMs", 0L)
                if (scUp >= txUp) {
                    parsePendingImportEntries(sidecar.optJSONArray("pendingImportCleanup"))
                } else {
                    parsePendingImportEntries(tx.optJSONArray("pendingImportCleanup"))
                }
            }
            txCapturedAny -> parsePendingImportEntries(tx.optJSONArray("pendingImportCleanup"))
            else -> mutableListOf()
        }

        val unverifiedEntries: MutableList<PendingImportEntry> = mutableListOf()
        parsePendingImportEntries(tx.optJSONArray("unverifiedImportItems")).forEach { addOrUpdateUnverifiedEntry(unverifiedEntries, it) }
        if (sidecar != null) {
            parsePendingImportEntries(sidecar.optJSONArray("unverifiedImportItems")).forEach { addOrUpdateUnverifiedEntry(unverifiedEntries, it) }
        }
        mem?.unverifiedImportEntries?.forEach { addOrUpdateUnverifiedEntry(unverifiedEntries, it) }

        var verificationRequired = jsonOptBoolean(tx, "verificationRequired", false) ||
            (sidecar != null && jsonOptBoolean(sidecar, "verificationRequired", false)) ||
            (mem?.verificationRequired == true) ||
            rootCaptureState == CAPTURE_STATE_UNCERTAIN ||
            mediaImportsCaptureState == CAPTURE_STATE_UNCERTAIN ||
            unverifiedEntries.isNotEmpty()

        var walInvalidated = jsonOptBoolean(tx, "walInvalidated", false) ||
            (sidecar != null && jsonOptBoolean(sidecar, "walInvalidated", false)) ||
            (mem?.walInvalidated == true)
        var vaultNotified = if (!replaceVault) {
            true
        } else {
            jsonOptBoolean(tx, "vaultNotified", false) ||
                (sidecar != null && jsonOptBoolean(sidecar, "vaultNotified", false)) ||
                (mem?.vaultNotified == true)
        }

        val stagingTmpRoot = File(filesDir, RESTORE_RB_TMP_DIR_NAME)
        val failedItems = mutableListOf<String>()

        // 1. 按事务隔离边界与严格 fail-closed 归属核验清理旧图库导入产物（任何异常均不得跳过后续缓存失效）
        try {
            if (importQuarantineDir != null && importQuarantineDir.exists()) {
                if (!deleteTreeChecked(importQuarantineDir, TX_IMPORT_QUARANTINE_DIR_NAME, cleanupFailureHook)) {
                    failedItems.add(TX_IMPORT_QUARANTINE_DIR_NAME)
                }
            }

            // 为跨进程双写失败等极端场景准备新旧图库差异引用证据
            val liveRefs = extractLibraryRefSnapshot(filesDir)
            val oldRefs = extractLibraryRefSnapshot(rollbackDir)
            val newOnlyAlbums = if (liveRefs != null && oldRefs != null) liveRefs.albumIds - oldRefs.albumIds else emptySet()
            val newOnlyPhotos = if (liveRefs != null && oldRefs != null) liveRefs.photoIds - oldRefs.photoIds else emptySet()
            val newOnlyMedia = if (liveRefs != null && oldRefs != null) liveRefs.mediaNames - oldRefs.mediaNames else emptySet()
            val protectedOpIds = LinkedHashSet<String>()
            val protectedBatchIds = LinkedHashSet<String>()

            // 1a. 先对已有精确待删清单执行严格 fail-closed 摘要核验与清理
            if (pendingImportEntries.isNotEmpty()) {
                val stillPending = mutableListOf<PendingImportEntry>()
                for (entry in pendingImportEntries) {
                    if (!isSafePendingImportRelPath(entry.relPath)) continue
                    val target = File(filesDir, entry.relPath)
                    if (!target.exists()) continue
                    if (entry.kind == "file") {
                        if (!target.isFile) continue
                        val expectedSha = entry.sha256?.trim()
                        if (expectedSha.isNullOrEmpty() || !SHA256_HEX_REGEX.matches(expectedSha)) {
                            // 缺摘要证据：严禁删除！转入待核实并阻止误报完成
                            verificationRequired = true
                            failedItems.add("hash:${entry.relPath}")
                            addOrUpdateUnverifiedEntry(
                                unverifiedEntries,
                                PendingImportEntry(
                                    relPath = entry.relPath,
                                    kind = "file",
                                    size = target.length(),
                                    sha256 = null,
                                    reason = "missing_expected_digest",
                                ),
                            )
                            continue
                        }
                        val currentSha = sha256FileChecked(target, entry.relPath, cleanupFailureHook)
                        if (currentSha == null) {
                            // 重试时摘要读取失败：缺证据时严禁删除，保留在待重试队列
                            stillPending.add(entry)
                            failedItems.add("hash:${entry.relPath}")
                            continue
                        }
                        val sizeMismatch = entry.size != null && target.length() != entry.size
                        if (!currentSha.equals(expectedSha, ignoreCase = true) || sizeMismatch) {
                            // 确凿已被新图库同名替换：原位保留新文件，移出旧待删清单
                            continue
                        }
                        if (!deleteSingleTargetChecked(target, entry.relPath, cleanupFailureHook) && target.exists()) {
                            stillPending.add(entry)
                            failedItems.add(entry.relPath)
                        }
                    } else {
                        if (!target.isDirectory) continue
                        val deleted = if (entry.relPath.startsWith("$MEDIA_IMPORTS_DIR_NAME/")) {
                            deleteTreeChecked(target, entry.relPath, cleanupFailureHook)
                        } else {
                            deleteSingleTargetChecked(target, entry.relPath, cleanupFailureHook)
                        }
                        if (!deleted && target.exists()) {
                            stillPending.add(entry)
                            failedItems.add(entry.relPath)
                        }
                    }
                }
                pendingImportEntries.clear()
                pendingImportEntries.addAll(stillPending)
            }

            // 1b. 处理顶层 filesDir 捕获状态：仅 NOT_STARTED 允许首次扫描清理；UNCERTAIN 严禁无条件清扫
            when (rootCaptureState) {
                CAPTURE_STATE_NOT_STARTED -> {
                    val newlyPending = mutableListOf<PendingImportEntry>()
                    rootCaptureState = captureAndCleanLegacyRootScope(
                        filesDir = filesDir,
                        txUpdatedAtMs = txUpdatedAtMs,
                        newOnlyAlbums = newOnlyAlbums,
                        newOnlyPhotos = newOnlyPhotos,
                        newOnlyMedia = newOnlyMedia,
                        protectedOperationIdsOut = protectedOpIds,
                        protectedBatchIdsOut = protectedBatchIds,
                        pendingOut = newlyPending,
                        unverifiedOut = unverifiedEntries,
                        failedOut = failedItems,
                        cleanupFailureHook = cleanupFailureHook,
                    )
                    pendingImportEntries.addAll(newlyPending)
                    if (rootCaptureState == CAPTURE_STATE_UNCERTAIN || unverifiedEntries.isNotEmpty()) {
                        verificationRequired = true
                    }
                }
                CAPTURE_STATE_UNCERTAIN -> {
                    verificationRequired = true
                    inventoryUncertainRoot(filesDir, unverifiedEntries, failedItems, cleanupFailureHook)
                }
            }

            // 1c. 处理 media_imports/ 捕获状态：仅 NOT_STARTED 允许首次扫描清理；UNCERTAIN 严禁无条件清空
            when (mediaImportsCaptureState) {
                CAPTURE_STATE_NOT_STARTED -> {
                    val newlyPending = mutableListOf<PendingImportEntry>()
                    mediaImportsCaptureState = captureAndCleanLegacyMediaImportsScope(
                        filesDir = filesDir,
                        txUpdatedAtMs = txUpdatedAtMs,
                        newOnlyAlbums = newOnlyAlbums,
                        newOnlyPhotos = newOnlyPhotos,
                        newOnlyMedia = newOnlyMedia,
                        protectedOperationIds = protectedOpIds,
                        protectedBatchIds = protectedBatchIds,
                        pendingOut = newlyPending,
                        unverifiedOut = unverifiedEntries,
                        failedOut = failedItems,
                        cleanupFailureHook = cleanupFailureHook,
                    )
                    pendingImportEntries.addAll(newlyPending)
                    if (mediaImportsCaptureState == CAPTURE_STATE_UNCERTAIN || unverifiedEntries.isNotEmpty()) {
                        verificationRequired = true
                    }
                }
                CAPTURE_STATE_UNCERTAIN -> {
                    verificationRequired = true
                    inventoryUncertainMediaImports(filesDir, unverifiedEntries, failedItems, cleanupFailureHook)
                }
            }
        } catch (_: Throwable) {
            failedItems.add("import_artifacts_cleanup")
        }

        // 2. 独立执行缓存失效（绝不因清理异常而跳过；已完成则不再重复调用破坏性 onInvalidateStateWal）
        if (!walInvalidated) {
            try {
                // Older writers did not include the delta in the swap. Preserve ambiguous bytes
                // outside the replay path instead of applying them to a different library.
                val delta = File(filesDir, "memories_state.delta.ndjson")
                if (delta.name !in touchedItems && delta.exists()) {
                    val saved = File(filesDir, ".restore_delta_${java.util.UUID.randomUUID()}")
                    if (!delta.isFile || !delta.renameTo(saved)) throw IOException("Delta isolation failed")
                }
                onInvalidateStateWal()
                walInvalidated = true
            } catch (_: Throwable) {
                walInvalidated = false
                failedItems.add("wal_invalidation")
                try {
                    onInvalidateWalCacheOnly?.invoke()
                } catch (_: Throwable) {
                }
            }
        } else {
            try {
                onInvalidateWalCacheOnly?.invoke()
            } catch (_: Throwable) {
            }
        }

        // 3. 独立执行暗室替换通知
        if (replaceVault && !vaultNotified) {
            try {
                onVaultReplaced()
                vaultNotified = true
            } catch (_: Throwable) {
                vaultNotified = false
                failedItems.add("vault_replaced_hook")
            }
        }

        // 4. 独立清理暂存区与回滚仓（严格检查目录枚举与删除结果；未完成旧库安全捕获前保留回滚仓以保归属证据）
        if (stagingTmpRoot.exists() && !deleteTreeChecked(stagingTmpRoot, RESTORE_RB_TMP_DIR_NAME, cleanupFailureHook)) {
            failedItems.add(RESTORE_RB_TMP_DIR_NAME)
        }
        val canSafelyDeleteRollbackDir = rootCaptureState == CAPTURE_STATE_CAPTURED &&
            mediaImportsCaptureState == CAPTURE_STATE_CAPTURED &&
            !verificationRequired
        if (canSafelyDeleteRollbackDir && rollbackDir != null && rollbackDir.exists()) {
            if (!deleteTreeChecked(rollbackDir, "rollback_dir", cleanupFailureHook)) {
                failedItems.add("rollback_dir")
            }
        }

        val allScopesCaptured = rootCaptureState == CAPTURE_STATE_CAPTURED &&
            mediaImportsCaptureState == CAPTURE_STATE_CAPTURED
        val quarantineCleared = importQuarantineDir == null || !importQuarantineDir.exists()
        val rollbackCleared = rollbackDir == null || !rollbackDir.exists()
        val stagingCleared = !stagingTmpRoot.exists()
        val readyToDeleteTx = allScopesCaptured &&
            !verificationRequired &&
            unverifiedEntries.isEmpty() &&
            pendingImportEntries.isEmpty() &&
            quarantineCleared &&
            walInvalidated &&
            vaultNotified &&
            stagingCleared &&
            rollbackCleared &&
            failedItems.isEmpty()

        val updatedTxObj = buildTxJsonObject(
            sessionId = sessionId,
            phase = TX_PHASE_COMMITTED,
            rollbackDir = rollbackDir,
            replaceVault = replaceVault,
            touchedItems = touchedItems,
            backedUpItems = backedUpItems,
            importQuarantineDir = importQuarantineDir,
            quarantinedImportItems = quarantinedImportItems,
            importCleanupCaptured = allScopesCaptured,
            pendingImportCleanup = pendingImportEntries,
            walInvalidated = walInvalidated,
            vaultNotified = vaultNotified,
            legacyCleanupAttempted = true,
            rootCaptureState = rootCaptureState,
            mediaImportsCaptureState = mediaImportsCaptureState,
            verificationRequired = verificationRequired,
            unverifiedImportItems = unverifiedEntries,
        )
        val sidecarFile = File(filesDir, RESTORE_TX_PROGRESS_FILE_NAME)

        if (!readyToDeleteTx) {
            val persisted = persistCommittedProgressWithFallback(
                filesDir = filesDir,
                txFile = txFile,
                progressObj = updatedTxObj,
                fallbackKey = fallbackKey,
                rootCaptureState = rootCaptureState,
                mediaImportsCaptureState = mediaImportsCaptureState,
                pendingImportEntries = pendingImportEntries,
                unverifiedImportEntries = unverifiedEntries,
                verificationRequired = verificationRequired,
                walInvalidated = walInvalidated,
                vaultNotified = vaultNotified,
                cleanupFailureHook = cleanupFailureHook,
            )
            val statePersistFailed = !persisted
            if (statePersistFailed) {
                verificationRequired = true
                failedItems.add("write:$RESTORE_TX_FILE_NAME")
                failedItems.add("write:$RESTORE_TX_PROGRESS_FILE_NAME")
            }
            val effectiveCode = if (verificationRequired || statePersistFailed) {
                CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED
            } else {
                CODE_COMMITTED_CLEANUP_PENDING
            }
            return TxRecoveryResult(
                status = TxRecoveryStatus.COMMITTED_CLEANUP_PENDING,
                errorCode = effectiveCode,
                failedItems = failedItems.distinct(),
                replacedVault = replaceVault,
                walInvalidated = walInvalidated,
                vaultNotified = vaultNotified,
                txFileRemaining = txFile.exists(),
                verificationRequired = verificationRequired,
                unverifiedItems = unverifiedEntries.map { it.relPath }.distinct(),
                statePersistenceFailed = statePersistFailed,
                writeGateRequired = verificationRequired || statePersistFailed || !allScopesCaptured,
            )
        }

        // 5. 所有前置清理均 100% 完成后，删除 txFile 与 sidecar，严格校验删除结果
        val txDeleted = deleteSingleTargetChecked(txFile, RESTORE_TX_FILE_NAME, cleanupFailureHook)
        if (!txDeleted) {
            // 删除 txFile 失败时，立刻把“已捕获+已清完+WAL 已失效”同步写入 sidecar（并尽力更新 txFile），
            // 若双写亦失败则启用进程内兜底并显式上报 statePersistenceFailed。
            val persisted = persistCommittedProgressWithFallback(
                filesDir = filesDir,
                txFile = txFile,
                progressObj = updatedTxObj,
                fallbackKey = fallbackKey,
                rootCaptureState = rootCaptureState,
                mediaImportsCaptureState = mediaImportsCaptureState,
                pendingImportEntries = emptyList(),
                unverifiedImportEntries = emptyList(),
                verificationRequired = false,
                walInvalidated = walInvalidated,
                vaultNotified = vaultNotified,
                cleanupFailureHook = cleanupFailureHook,
            )
            val statePersistFailed = !persisted
            val txFailList = mutableListOf(RESTORE_TX_FILE_NAME)
            if (statePersistFailed) {
                txFailList.add("write:$RESTORE_TX_FILE_NAME")
                txFailList.add("write:$RESTORE_TX_PROGRESS_FILE_NAME")
            }
            return TxRecoveryResult(
                status = TxRecoveryStatus.COMMITTED_CLEANUP_PENDING,
                errorCode = if (statePersistFailed) CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED else CODE_COMMITTED_CLEANUP_PENDING,
                failedItems = txFailList,
                replacedVault = replaceVault,
                walInvalidated = walInvalidated,
                vaultNotified = vaultNotified,
                txFileRemaining = txFile.exists(),
                verificationRequired = statePersistFailed,
                statePersistenceFailed = statePersistFailed,
                writeGateRequired = statePersistFailed,
            )
        }

        inMemoryCleanupFallbacks.remove(fallbackKey)
        if (sidecarFile.exists()) {
            val sidecarDeleted = deleteSingleTargetChecked(sidecarFile, RESTORE_TX_PROGRESS_FILE_NAME, cleanupFailureHook)
            if (!sidecarDeleted) {
                return TxRecoveryResult(
                    status = TxRecoveryStatus.COMMITTED_CLEANUP_PENDING,
                    errorCode = CODE_COMMITTED_CLEANUP_PENDING,
                    failedItems = listOf(RESTORE_TX_PROGRESS_FILE_NAME),
                    replacedVault = replaceVault,
                    walInvalidated = walInvalidated,
                    vaultNotified = vaultNotified,
                    txFileRemaining = false,
                )
            }
        }

        return TxRecoveryResult(
            status = TxRecoveryStatus.CLEANED_COMMITTED,
            replacedVault = replaceVault,
            walInvalidated = walInvalidated,
            vaultNotified = vaultNotified,
            txFileRemaining = false,
        )
    }

    /**
     * 统一幂等已回滚终态清理引擎：原图库数据已 100% 恢复，绝不触碰原库导入报告/同步凭据，
     * 仅失效非破坏性缓存并清理回滚仓与事务日志；任一清理或删日志失败均返回 `ROLLED_BACK_CLEANUP_PENDING`。
     */
    private fun finalizeRolledBackTx(
        filesDir: File,
        txFile: File,
        rollbackDir: File?,
        replaceVault: Boolean,
        onInvalidateWalCacheOnly: (() -> Unit)? = null,
        cleanupFailureHook: ((String) -> Boolean)? = null,
    ): TxRecoveryResult {
        val stagingTmpRoot = File(filesDir, RESTORE_RB_TMP_DIR_NAME)
        val sidecarFile = File(filesDir, RESTORE_TX_PROGRESS_FILE_NAME)
        val failedItems = mutableListOf<String>()

        var cacheInvalidated = true
        try {
            onInvalidateWalCacheOnly?.invoke()
        } catch (_: Throwable) {
            cacheInvalidated = false
            failedItems.add("wal_cache_invalidation")
        }

        if (stagingTmpRoot.exists() && !deleteTreeChecked(stagingTmpRoot, RESTORE_RB_TMP_DIR_NAME, cleanupFailureHook)) {
            failedItems.add(RESTORE_RB_TMP_DIR_NAME)
        }
        if (rollbackDir != null && rollbackDir.exists()) {
            if (!deleteTreeChecked(rollbackDir, "rollback_dir", cleanupFailureHook)) {
                failedItems.add("rollback_dir")
            }
        }

        val readyToDeleteTx = cacheInvalidated &&
            !stagingTmpRoot.exists() &&
            (rollbackDir == null || !rollbackDir.exists()) &&
            failedItems.isEmpty()

        if (!readyToDeleteTx) {
            return TxRecoveryResult(
                status = TxRecoveryStatus.ROLLED_BACK_CLEANUP_PENDING,
                errorCode = CODE_ROLLED_BACK_CLEANUP_PENDING,
                failedItems = failedItems.distinct(),
                replacedVault = replaceVault,
                walInvalidated = cacheInvalidated,
                txFileRemaining = txFile.exists(),
            )
        }

        val txDeleted = deleteSingleTargetChecked(txFile, RESTORE_TX_FILE_NAME, cleanupFailureHook)
        if (!txDeleted) {
            return TxRecoveryResult(
                status = TxRecoveryStatus.ROLLED_BACK_CLEANUP_PENDING,
                errorCode = CODE_ROLLED_BACK_CLEANUP_PENDING,
                failedItems = listOf(RESTORE_TX_FILE_NAME),
                replacedVault = replaceVault,
                walInvalidated = cacheInvalidated,
                txFileRemaining = txFile.exists(),
            )
        }
        if (sidecarFile.exists()) {
            deleteSingleTargetChecked(sidecarFile, RESTORE_TX_PROGRESS_FILE_NAME, cleanupFailureHook)
        }
        return TxRecoveryResult(
            status = TxRecoveryStatus.ROLLED_BACK,
            replacedVault = replaceVault,
            walInvalidated = cacheInvalidated,
            txFileRemaining = false,
        )
    }

    /**
     * 统一幂等回滚与终态清理引擎（供即时回滚与冷启动自愈共同调用，零分叉）。
     */
    private fun executeTxRollback(
        filesDir: File,
        txFile: File,
        tx: JSONObject,
        rollbackItemFailureHook: ((String) -> Boolean)? = null,
        simulateCrashAfterRolledBackMarker: Boolean = false,
        onInvalidateStateWal: () -> Unit = {},
        onInvalidateWalCacheOnly: (() -> Unit)? = null,
        onVaultReplaced: () -> Unit = {},
        cleanupFailureHook: ((String) -> Boolean)? = null,
    ): TxRecoveryResult {
        val sessionId = tx.optString("sessionId", "").trim()
        val phase = tx.optString("phase", "").trim()
        val rollbackPath = tx.optString("rollbackDir", "").trim()
        val rollbackDir = if (rollbackPath.isNotEmpty()) File(rollbackPath) else null
        val replaceVault = jsonOptBoolean(tx, "replaceVault", false)
        val touchedItems = parseStringArray(tx.optJSONArray("touchedItems")).filter(::isAllowedTxManagedItem)
        val backedUpItems = parseStringArray(tx.optJSONArray("backedUpItems")).filter(::isAllowedTxManagedItem)
        val quarantinedImportItems = parseStringArray(tx.optJSONArray("quarantinedImportItems"))
            .filter(::isLocalImportArtifactTopLevelName)
        val quarantinePath = tx.optString("importQuarantineDir", "").trim()
        val importQuarantineDir = if (quarantinePath.isNotEmpty()) {
            File(quarantinePath)
        } else if (rollbackDir != null) {
            File(rollbackDir, TX_IMPORT_QUARANTINE_DIR_NAME).takeIf { it.isDirectory }
        } else {
            null
        }
        val stagingTmpRoot = File(filesDir, RESTORE_RB_TMP_DIR_NAME)

        // 终态：COMMITTED 或 ROLLED_BACK 均绝不再修改任何线上媒体/状态数据，走各自严格终态清理。
        if (phase == TX_PHASE_COMMITTED) {
            return finalizeCommittedTx(
                filesDir = filesDir,
                txFile = txFile,
                tx = tx,
                onInvalidateStateWal = onInvalidateStateWal,
                onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
                onVaultReplaced = onVaultReplaced,
                cleanupFailureHook = cleanupFailureHook,
            )
        }
        if (phase == TX_PHASE_ROLLED_BACK) {
            return finalizeRolledBackTx(
                filesDir = filesDir,
                txFile = txFile,
                rollbackDir = rollbackDir,
                replaceVault = replaceVault,
                onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
                cleanupFailureHook = cleanupFailureHook,
            )
        }

        val failedItems = mutableListOf<String>()

        if (phase == TX_PHASE_PREPARE) {
            // PREPARE records planned moves. Each original must still exist on one side.
            val missing = backedUpItems.filterNot {
                File(filesDir, it).exists() || (rollbackDir != null && File(rollbackDir, it).exists())
            } + quarantinedImportItems.filterNot {
                File(filesDir, it).exists() || (importQuarantineDir != null && File(importQuarantineDir, it).exists())
            }
            if (missing.isNotEmpty()) {
                return TxRecoveryResult(
                    status = TxRecoveryStatus.ROLLBACK_INCOMPLETE,
                    errorCode = ErrorClassifier.CODE_ROLLBACK_INCOMPLETE,
                    missingRollbackItems = missing,
                    replacedVault = replaceVault,
                    txFileRemaining = txFile.exists(),
                )
            }
            // PREPARE 阶段中断：尚未写入任何新文件，保护完好线上目录/文件不被覆盖；
            // 目录仅在 !liveTarget.exists() 时从 rollbackDir 还原；单文件仅在缺失或 JSON 损坏时才还原。
            if (rollbackDir != null && rollbackDir.isDirectory) {
                val restoreOrder = LinkedHashSet<String>()
                backedUpItems.forEach(restoreOrder::add)
                rollbackDir.listFiles()?.forEach { child ->
                    if (isAllowedTxManagedItem(child.name)) restoreOrder.add(child.name)
                }
                for (itemName in restoreOrder) {
                    val rbSource = File(rollbackDir, itemName)
                    if (!rbSource.exists()) continue
                    val liveTarget = File(filesDir, itemName)
                    if (liveTarget.exists()) {
                        if (rbSource.isDirectory || !shouldReplaceCorruptedJsonInPrepare(liveTarget, rbSource)) {
                            continue
                        }
                    }
                    try {
                        restoreItemFromRollbackCopy(
                            rbSource = rbSource,
                            liveTarget = liveTarget,
                            stagingTmpRoot = stagingTmpRoot,
                            itemName = itemName,
                            rollbackItemFailureHook = rollbackItemFailureHook,
                        )
                    } catch (_: Exception) {
                        failedItems.add(itemName)
                        break
                    }
                }
            }
            // 同步还原在 PREPARE 中已移入事务隔离仓的原图库导入产物
            if (failedItems.isEmpty() && importQuarantineDir != null && importQuarantineDir.isDirectory) {
                val importRestoreOrder = LinkedHashSet<String>()
                quarantinedImportItems.forEach(importRestoreOrder::add)
                importQuarantineDir.listFiles()?.forEach { child ->
                    if (isLocalImportArtifactTopLevelName(child.name)) importRestoreOrder.add(child.name)
                }
                for (itemName in importRestoreOrder) {
                    val rbSource = File(importQuarantineDir, itemName)
                    if (!rbSource.exists()) continue
                    val liveTarget = File(filesDir, itemName)
                    if (liveTarget.exists()) {
                        if (rbSource.isDirectory || !shouldReplaceCorruptedJsonInPrepare(liveTarget, rbSource)) {
                            continue
                        }
                    }
                    try {
                        restoreItemFromRollbackCopy(
                            rbSource = rbSource,
                            liveTarget = liveTarget,
                            stagingTmpRoot = stagingTmpRoot,
                            itemName = itemName,
                            rollbackItemFailureHook = rollbackItemFailureHook,
                        )
                    } catch (_: Exception) {
                        failedItems.add(itemName)
                        break
                    }
                }
            }
        } else {
            // SWAP_FILES（或未知非终态）：
            // 1. 先校验所有预期 backedUpItems 与 quarantinedImportItems 回滚源均完整存在；若缺失则保留现场并报错。
            val missingSources = mutableListOf<String>()
            for (itemName in backedUpItems) {
                val rbSource = if (rollbackDir != null) File(rollbackDir, itemName) else null
                if (rbSource == null || !rbSource.exists()) {
                    missingSources.add(itemName)
                }
            }
            for (itemName in quarantinedImportItems) {
                val rbSource = if (importQuarantineDir != null) File(importQuarantineDir, itemName) else null
                if (rbSource == null || !rbSource.exists()) {
                    missingSources.add(itemName)
                }
            }
            if (missingSources.isNotEmpty()) {
                try { stagingTmpRoot.deleteRecursively() } catch (_: Exception) {}
                return TxRecoveryResult(
                    status = TxRecoveryStatus.ROLLBACK_INCOMPLETE,
                    errorCode = ErrorClassifier.CODE_ROLLBACK_INCOMPLETE,
                    missingRollbackItems = missingSources,
                    replacedVault = replaceVault,
                    txFileRemaining = txFile.exists(),
                )
            }

            // 2. 逐项从完整的 rollbackDir 以同分区硬链接/暂存副本原子覆盖线上目标（全程绝不移动/删除 rollbackDir 中的源项）。
            val restoreOrder = LinkedHashSet<String>()
            backedUpItems.forEach(restoreOrder::add)
            rollbackDir?.listFiles()?.forEach { child ->
                if (isAllowedTxManagedItem(child.name)) restoreOrder.add(child.name)
            }
            val backedUpSet = restoreOrder.toSet()

            for (itemName in restoreOrder) {
                val rbSource = if (rollbackDir != null) File(rollbackDir, itemName) else null
                if (rbSource == null || !rbSource.exists()) continue
                try {
                    restoreItemFromRollbackCopy(
                        rbSource = rbSource,
                        liveTarget = File(filesDir, itemName),
                        stagingTmpRoot = stagingTmpRoot,
                        itemName = itemName,
                        rollbackItemFailureHook = rollbackItemFailureHook,
                    )
                } catch (_: Exception) {
                    failedItems.add(itemName)
                    break
                }
            }

            // 2b. 从事务隔离仓非破坏性还原原图库的本地导入产物（报告、待整理与 media_imports/）
            if (failedItems.isEmpty() && importQuarantineDir != null && importQuarantineDir.isDirectory) {
                val importRestoreOrder = LinkedHashSet<String>()
                quarantinedImportItems.forEach(importRestoreOrder::add)
                importQuarantineDir.listFiles()?.forEach { child ->
                    if (isLocalImportArtifactTopLevelName(child.name)) importRestoreOrder.add(child.name)
                }
                for (itemName in importRestoreOrder) {
                    val rbSource = File(importQuarantineDir, itemName)
                    if (!rbSource.exists()) continue
                    try {
                        restoreItemFromRollbackCopy(
                            rbSource = rbSource,
                            liveTarget = File(filesDir, itemName),
                            stagingTmpRoot = stagingTmpRoot,
                            itemName = itemName,
                            rollbackItemFailureHook = rollbackItemFailureHook,
                        )
                    } catch (_: Exception) {
                        failedItems.add(itemName)
                        break
                    }
                }
            }

            // 3. 仅对切换前本来就不存在（在 touchedItems 中但不在 backedUpSet 中）的项，删除其线上半成品。
            if (failedItems.isEmpty()) {
                for (itemName in touchedItems) {
                    if (itemName in backedUpSet) continue
                    val liveTarget = File(filesDir, itemName)
                    if (liveTarget.exists() && !deleteTreeChecked(liveTarget, itemName, cleanupFailureHook)) {
                        failedItems.add(itemName)
                    }
                }
            }
        }

        try { File(filesDir, "user_photos").mkdirs() } catch (_: Exception) {}
        try { File(filesDir, "user_audio").mkdirs() } catch (_: Exception) {}
        try { File(filesDir, "user_voice").mkdirs() } catch (_: Exception) {}
        try { stagingTmpRoot.deleteRecursively() } catch (_: Exception) {}

        if (failedItems.isNotEmpty()) {
            return TxRecoveryResult(
                status = TxRecoveryStatus.ROLLBACK_INCOMPLETE,
                errorCode = ErrorClassifier.CODE_ROLLBACK_INCOMPLETE,
                failedItems = failedItems,
                replacedVault = replaceVault,
                txFileRemaining = txFile.exists(),
            )
        }

        // 全部回滚项 100% 确认成功：先原子落盘 ROLLED_BACK 标记，再失效非破坏性缓存并清理回滚仓与事务日志。
        if (rollbackDir != null) {
            try {
                writeTxLogAtomic(
                    txFile = txFile,
                    sessionId = sessionId,
                    phase = TX_PHASE_ROLLED_BACK,
                    rollbackDir = rollbackDir,
                    replaceVault = replaceVault,
                    touchedItems = touchedItems,
                    backedUpItems = backedUpItems,
                    importQuarantineDir = importQuarantineDir,
                    quarantinedImportItems = quarantinedImportItems,
                )
            } catch (_: Exception) {
                return TxRecoveryResult(
                    status = TxRecoveryStatus.ROLLBACK_INCOMPLETE,
                    errorCode = ErrorClassifier.CODE_ROLLBACK_INCOMPLETE,
                    failedItems = listOf(RESTORE_TX_FILE_NAME),
                    replacedVault = replaceVault,
                    txFileRemaining = txFile.exists(),
                )
            }
        }

        // 测试断点钩子：模拟 ROLLED_BACK 落盘后、清理完成前进程退出。
        if (simulateCrashAfterRolledBackMarker) {
            return TxRecoveryResult(
                status = TxRecoveryStatus.ROLLED_BACK,
                replacedVault = replaceVault,
                txFileRemaining = txFile.exists(),
            )
        }

        return finalizeRolledBackTx(
            filesDir = filesDir,
            txFile = txFile,
            rollbackDir = rollbackDir,
            replaceVault = replaceVault,
            onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
            cleanupFailureHook = cleanupFailureHook,
        )
    }

    private fun shouldReplaceCorruptedJsonInPrepare(liveTarget: File, rbSource: File): Boolean {
        if (!liveTarget.isFile || !rbSource.isFile) return false
        if (!liveTarget.name.endsWith(".json")) return false
        val liveValid = try {
            JSONObject(liveTarget.readText(StandardCharsets.UTF_8))
            true
        } catch (_: Exception) {
            false
        }
        if (liveValid) return false
        return try {
            JSONObject(rbSource.readText(StandardCharsets.UTF_8))
            true
        } catch (_: Exception) {
            false
        }
    }

    /**
     * 非破坏性回滚恢复单项：保持 `rbSource` 完整不消耗，同分区优先 `Os.link` 硬链接零空间构筑暂存副本，
     * 跨分区/不支持硬链接时降级物理拷贝并 `fsync` 后原子替换 `liveTarget`。
     */
    private fun restoreItemFromRollbackCopy(
        rbSource: File,
        liveTarget: File,
        stagingTmpRoot: File,
        itemName: String,
        rollbackItemFailureHook: ((String) -> Boolean)?,
    ) {
        if (rollbackItemFailureHook?.invoke(itemName) == true) {
            throw IOException("Injected rollback failure on $itemName")
        }
        if (!stagingTmpRoot.isDirectory && !stagingTmpRoot.mkdirs()) {
            throw IOException("Could not create rollback staging directory")
        }

        if (rbSource.isDirectory) {
            val tmpDir = File(stagingTmpRoot, "$itemName.dir.tmp")
            val oldSwapDir = File(stagingTmpRoot, "$itemName.old.tmp")
            if (tmpDir.exists()) tmpDir.deleteRecursively()
            if (oldSwapDir.exists()) oldSwapDir.deleteRecursively()
            var movedOld = false
            try {
                copyDirectoryTreeSynced(rbSource, tmpDir, preferHardLink = true)
                if (liveTarget.exists()) {
                    moveReplace(liveTarget, oldSwapDir)
                    movedOld = true
                }
                moveReplace(tmpDir, liveTarget)
                if (movedOld && oldSwapDir.exists()) {
                    try { oldSwapDir.deleteRecursively() } catch (_: Exception) {}
                }
            } catch (error: Throwable) {
                try { tmpDir.deleteRecursively() } catch (_: Exception) {}
                if (movedOld && !liveTarget.exists() && oldSwapDir.exists()) {
                    try { moveReplace(oldSwapDir, liveTarget) } catch (_: Exception) {}
                }
                throw error
            }
        } else {
            val tmpFile = File(stagingTmpRoot, "$itemName.rb.tmp")
            if (tmpFile.exists()) tmpFile.delete()
            try {
                copyFileSynced(rbSource, tmpFile, preferHardLink = true)
                liveTarget.parentFile?.mkdirs()
                if (!atomicRenameFile(tmpFile, liveTarget)) {
                    throw IOException("Failed to atomically replace $itemName from rollback copy")
                }
            } catch (error: Throwable) {
                try { tmpFile.delete() } catch (_: Exception) {}
                throw error
            }
        }
    }

    private fun tryHardLinkFile(source: File, dest: File): Boolean {
        val linkMethod = osLinkMethod ?: return false
        return try {
            dest.parentFile?.mkdirs()
            if (dest.exists()) dest.delete()
            linkMethod.invoke(null, source.absolutePath, dest.absolutePath)
            dest.isFile && dest.length() == source.length()
        } catch (_: Throwable) {
            try { dest.delete() } catch (_: Exception) {}
            false
        }
    }

    private fun copyFileSynced(source: File, dest: File, preferHardLink: Boolean = false) {
        if (preferHardLink && tryHardLinkFile(source, dest)) {
            return
        }
        dest.parentFile?.mkdirs()
        val buffer = ByteArray(IO_BUFFER_SIZE)
        BufferedInputStream(FileInputStream(source), IO_BUFFER_SIZE).use { input ->
            FileOutputStream(dest).use { out ->
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    out.write(buffer, 0, read)
                }
                out.flush()
                try {
                    out.fd.sync()
                } catch (_: Exception) {
                }
            }
        }
        if (dest.length() != source.length()) {
            throw IOException("Rollback copy size mismatch for ${source.name}")
        }
    }

    private fun copyDirectoryTreeSynced(sourceDir: File, destDir: File, preferHardLink: Boolean = false) {
        if (!destDir.mkdirs() && !destDir.isDirectory) {
            throw IOException("Could not create staging directory ${destDir.name}")
        }
        val children = sourceDir.listFiles() ?: return
        for (child in children) {
            val target = File(destDir, child.name)
            if (child.isDirectory) {
                copyDirectoryTreeSynced(child, target, preferHardLink = preferHardLink)
            } else if (child.isFile) {
                copyFileSynced(child, target, preferHardLink = preferHardLink)
            }
        }
    }

    internal fun activeTxSessionId(filesDir: File): String? {
        val txFile = File(filesDir, RESTORE_TX_FILE_NAME)
        if (!txFile.isFile) return null
        return try {
            JSONObject(txFile.readText(StandardCharsets.UTF_8)).optString("sessionId", "").trim().takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            null
        }
    }

    /**
     * 将 `rituals_state.json` 中时光胶囊的 `attachedPhotoPaths` 与 `photoPathSnapshot`（含恋爱百事志打卡照片快照）
     * 内指向私有 `user_photos/` 的路径前缀重映射为当前设备的 `targetPhotosDir`，确保换机/重装后胶囊附图不失效。
     */
    fun remapRitualsStateJson(
        rawJson: String,
        targetPhotosDir: File,
        sandboxPhotosDir: File? = null,
    ): String {
        val root = JSONObject(rawJson)

        fun remapSnapshotField(obj: JSONObject?, key: String) {
            if (obj == null || !obj.has(key) || obj.isNull(key)) return
            val rawPath = obj.optString(key, "")
            if (rawPath.isEmpty()) return
            val remapped = remapPrivateMediaPath(rawPath, targetPhotosDir, sandboxPhotosDir)
            if (remapped != rawPath) {
                obj.put(key, remapped)
            }
        }

        for (capsuleKey in listOf("timeCapsules", "capsules")) {
            val capsules = root.optJSONArray(capsuleKey) ?: continue
            for (i in 0 until capsules.length()) {
                val cap = capsules.optJSONObject(i) ?: continue
                val attached = cap.optJSONArray("attachedPhotoPaths")
                if (attached != null) {
                    val remappedArr = JSONArray()
                    for (j in 0 until attached.length()) {
                        val rawPath = attached.optString(j, "")
                        if (rawPath.isEmpty()) continue
                        remappedArr.put(remapPrivateMediaPath(rawPath, targetPhotosDir, sandboxPhotosDir))
                    }
                    cap.put("attachedPhotoPaths", remappedArr)
                }
                remapSnapshotField(cap, "photoPathSnapshot")
            }
        }

        val bucketList = root.optJSONObject("bucketList")
        val completions = bucketList?.optJSONObject("completions")
        if (completions != null) {
            val keys = completions.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                remapSnapshotField(completions.optJSONObject(key), "photoPathSnapshot")
            }
        }

        val anniversaries = root.optJSONArray("anniversaries")
        if (anniversaries != null) {
            for (i in 0 until anniversaries.length()) {
                remapSnapshotField(anniversaries.optJSONObject(i), "photoPathSnapshot")
            }
        }

        return root.toString()
    }

    /**
     * 将 `library_state.json` 中指向私有 `user_photos/` 与 `user_audio/` 的路径前缀
     * 重映射为当前设备的 `targetPhotosDir` 与 `targetAudioDir`（同时覆盖 `albums` 与 `trashItems`）。
     */
    fun remapLibraryStateJson(
        rawJson: String,
        targetPhotosDir: File,
        sandboxPhotosDir: File? = null,
        targetAudioDir: File = File(targetPhotosDir.parentFile ?: targetPhotosDir, "user_audio"),
        sandboxAudioDir: File? = null,
    ): String {
        val root = JSONObject(rawJson)

        fun remapPhotoObj(photo: JSONObject?) {
            if (photo == null) return
            val assetPath = photo.optString("assetPath", "")
            if (assetPath.isNotEmpty()) {
                val remappedAsset = remapPrivateMediaPath(assetPath, targetPhotosDir, sandboxPhotosDir)
                if (remappedAsset != assetPath) {
                    photo.put("assetPath", remappedAsset)
                }
            }
            if (photo.has("motionVideoPath") && !photo.isNull("motionVideoPath")) {
                val motionPath = photo.optString("motionVideoPath", "")
                if (motionPath.isNotEmpty()) {
                    val remappedVideo = remapPrivateMediaPath(motionPath, targetPhotosDir, sandboxPhotosDir)
                    if (remappedVideo != motionPath) {
                        photo.put("motionVideoPath", remappedVideo)
                    }
                }
            }
        }

        fun remapAlbumObj(album: JSONObject?) {
            if (album == null) return
            if (album.has("bgmPath") && !album.isNull("bgmPath")) {
                val bgmPath = album.optString("bgmPath", "")
                if (bgmPath.isNotEmpty()) {
                    val remappedBgm = remapPrivateAudioPath(bgmPath, targetAudioDir, sandboxAudioDir)
                    if (remappedBgm != bgmPath) {
                        album.put("bgmPath", remappedBgm)
                    }
                }
            }
            val photos = album.optJSONArray("photos") ?: return
            for (j in 0 until photos.length()) {
                remapPhotoObj(photos.optJSONObject(j))
            }
        }

        val albums = root.optJSONArray("albums")
        if (albums != null) {
            for (i in 0 until albums.length()) {
                remapAlbumObj(albums.optJSONObject(i))
            }
        }

        val trashItems = root.optJSONArray("trashItems")
        if (trashItems != null) {
            for (i in 0 until trashItems.length()) {
                val item = trashItems.optJSONObject(i) ?: continue
                remapPhotoObj(item.optJSONObject("photo"))
                remapAlbumObj(item.optJSONObject("album"))
                if (item.has("originalBgmPath") && !item.isNull("originalBgmPath")) {
                    val origBgm = item.optString("originalBgmPath", "")
                    if (origBgm.isNotEmpty()) {
                        val remapped = remapPrivateAudioPath(origBgm, targetAudioDir, sandboxAudioDir)
                        if (remapped != origBgm) {
                            item.put("originalBgmPath", remapped)
                        }
                    }
                }
                remapPhotoObj(item)
            }
        }

        val pendingDeletions = root.optJSONArray("pendingFileDeletions")
        if (pendingDeletions != null) {
            val remapped = JSONArray()
            for (i in 0 until pendingDeletions.length()) {
                val item = pendingDeletions.optString(i, "")
                if (item.isNotEmpty()) {
                    val remappedPath = remapAnyPrivatePath(
                        rawPath = item,
                        targetPhotosDir = targetPhotosDir,
                        sandboxPhotosDir = sandboxPhotosDir,
                        targetAudioDir = targetAudioDir,
                        sandboxAudioDir = sandboxAudioDir,
                    )
                    remapped.put(remappedPath)
                }
            }
            root.put("pendingFileDeletions", remapped)
        }

        val pendingCleanups = root.optJSONArray("pendingInteractionCleanups")
        if (pendingCleanups != null) {
            for (i in 0 until pendingCleanups.length()) {
                val entry = pendingCleanups.optJSONObject(i) ?: continue
                val path = entry.optString("path", "")
                if (path.isNotEmpty()) {
                    entry.put(
                        "path",
                        remapAnyPrivatePath(
                            rawPath = path,
                            targetPhotosDir = targetPhotosDir,
                            sandboxPhotosDir = sandboxPhotosDir,
                            targetAudioDir = targetAudioDir,
                            sandboxAudioDir = sandboxAudioDir,
                        ),
                    )
                }
            }
        }

        return root.toString()
    }

    private fun remapAnyPrivatePath(
        rawPath: String,
        targetPhotosDir: File,
        sandboxPhotosDir: File?,
        targetAudioDir: File,
        sandboxAudioDir: File?,
    ): String {
        val audioMapped = remapPrivateAudioPath(rawPath, targetAudioDir, sandboxAudioDir)
        if (audioMapped != rawPath) return audioMapped
        return remapPrivateMediaPath(rawPath, targetPhotosDir, sandboxPhotosDir)
    }

    fun remapPrivateAudioPath(
        rawPath: String,
        targetAudioDir: File,
        sandboxAudioDir: File? = null,
    ): String {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty() || trimmed.startsWith("assets/")) return rawPath
        val normalized = trimmed.replace('\\', '/')
        val marker = "/$USER_AUDIO_PREFIX"
        val fileName = when {
            normalized.contains(marker) -> normalized.substringAfterLast(marker)
            normalized.startsWith(USER_AUDIO_PREFIX) -> normalized.removePrefix(USER_AUDIO_PREFIX)
            else -> {
                val tail = normalized.substringAfterLast('/')
                if (sandboxAudioDir != null && isAllowedAudioFileName(tail) && File(sandboxAudioDir, tail).isFile) {
                    tail
                } else {
                    return rawPath
                }
            }
        }
        if (!isAllowedAudioFileName(fileName)) return rawPath
        return File(targetAudioDir, fileName).absolutePath
    }

    fun isReadableAudioFile(file: File): Boolean =
        file.isFile && file.length() > 0L && file.canRead()

    fun isReadableVoiceFile(file: File): Boolean {
        if (!file.isFile || !file.canRead()) return false
        val len = file.length()
        if (len < 12L || len > MAX_VOICE_FILE_BYTES.toLong()) return false
        return try {
            val probeLen = minOf(len, 64L).toInt()
            val header = ByteArray(probeLen)
            FileInputStream(file).use { input ->
                var read = 0
                while (read < probeLen) {
                    val n = input.read(header, read, probeLen - read)
                    if (n <= 0) return false
                    read += n
                }
            }
            if (header[4] != 'f'.code.toByte() ||
                header[5] != 't'.code.toByte() ||
                header[6] != 'y'.code.toByte() ||
                header[7] != 'p'.code.toByte()
            ) {
                return false
            }
            val boxSize = ((header[0].toInt() and 0xFF) shl 24) or
                ((header[1].toInt() and 0xFF) shl 16) or
                ((header[2].toInt() and 0xFF) shl 8) or
                (header[3].toInt() and 0xFF)
            if (boxSize != 0 && (boxSize < 12 || boxSize > 4096)) return false
            fun fourCc(off: Int): String? {
                if (off < 0 || off + 4 > header.size) return null
                val cs = CharArray(4)
                for (i in 0 until 4) {
                    val c = header[off + i].toInt() and 0xFF
                    if (c < 0x20 || c > 0x7E) return null
                    cs[i] = c.toChar().lowercaseChar()
                }
                return String(cs)
            }
            val major = fourCc(8) ?: return false
            if (major in ALLOWED_VOICE_M4A_BRANDS) return true
            val scanEnd = minOf(header.size, if (boxSize > 0) boxSize else header.size)
            var off = 16
            while (off + 4 <= scanEnd) {
                val brand = fourCc(off)
                if (brand != null && brand in ALLOWED_VOICE_M4A_BRANDS) return true
                off += 4
            }
            false
        } catch (_: Exception) {
            false
        }
    }

    fun isReadableVaultMediaFile(file: File): Boolean {
        if (!file.isFile || file.length() < 48L || !file.canRead()) return false
        return try {
            FileInputStream(file).use { input ->
                val magic = ByteArray(4)
                var read = 0
                while (read < magic.size) {
                    val n = input.read(magic, read, magic.size - read)
                    if (n <= 0) return false
                    read += n
                }
                magic.contentEquals(WYVM_MAGIC)
            }
        } catch (_: Exception) {
            false
        }
    }

    fun remapPrivateMediaPath(
        rawPath: String,
        targetPhotosDir: File,
        sandboxPhotosDir: File? = null,
    ): String {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty() || trimmed.startsWith("assets/")) return rawPath
        val normalized = trimmed.replace('\\', '/')
        val marker = "/$USER_PHOTOS_PREFIX"
        val fileName = when {
            normalized.contains(marker) -> normalized.substringAfterLast(marker)
            normalized.startsWith(USER_PHOTOS_PREFIX) -> normalized.removePrefix(USER_PHOTOS_PREFIX)
            else -> {
                val tail = normalized.substringAfterLast('/')
                if (sandboxPhotosDir != null && isAllowedMediaFileName(tail) && File(sandboxPhotosDir, tail).isFile) {
                    tail
                } else {
                    return rawPath
                }
            }
        }
        if (!isAllowedMediaFileName(fileName)) return rawPath
        return File(targetPhotosDir, fileName).absolutePath
    }

    fun copyStreamWithBudget(
        source: InputStream,
        destFile: File,
        maxBytes: Long,
        onBytesCopied: (copiedBytes: Long) -> Unit = {},
    ): Long {
        if (maxBytes <= 0L) {
            throw BackupException("insufficient_space", "Not enough cache space to stage archive")
        }
        var copiedBytes = 0L
        var lastReportedBytes = 0L
        FileOutputStream(destFile).use { out ->
            val buffer = ByteArray(IO_BUFFER_SIZE)
            while (true) {
                val read = source.read(buffer)
                if (read <= 0) break
                copiedBytes += read.toLong()
                if (copiedBytes > maxBytes) {
                    throw BackupException("insufficient_space", "Backup archive exceeded available staging space budget")
                }
                out.write(buffer, 0, read)
                if (copiedBytes - lastReportedBytes >= 128L * 1024L) {
                    lastReportedBytes = copiedBytes
                    onBytesCopied(copiedBytes)
                }
            }
            out.flush()
        }
        if (copiedBytes != lastReportedBytes) {
            onBytesCopied(copiedBytes)
        }
        return copiedBytes
    }

    fun isReadableMotionVideoFile(file: File): Boolean {
        if (!file.isFile || file.length() < 32L || !file.canRead()) return false
        return try {
            FileInputStream(file).use { input ->
                val header = ByteArray(12)
                var read = 0
                while (read < header.size) {
                    val n = input.read(header, read, header.size - read)
                    if (n <= 0) return false
                    read += n
                }
                header[4] == 'f'.code.toByte() &&
                    header[5] == 't'.code.toByte() &&
                    header[6] == 'y'.code.toByte() &&
                    header[7] == 'p'.code.toByte()
            }
        } catch (_: Exception) {
            false
        }
    }

    // Excluded from exports. Quarantine before commit so a crash cannot replay the previous library.
    private val localReplayFiles = listOf(
        "memories_state.delta.ndjson",
        "couple_space_state.json",
        "couple_space_state.json.bak",
    )

    private fun isAllowedTxManagedItem(name: String): Boolean = name in localReplayFiles || name in setOf(
        ENTRY_LIBRARY,
        "$ENTRY_LIBRARY.bak",
        ENTRY_MEMORIES,
        "$ENTRY_MEMORIES.bak",
        ENTRY_RITUALS,
        "$ENTRY_RITUALS.bak",
        "user_photos",
        "user_audio",
        "user_voice",
        ENTRY_VAULT_HEADER,
        ENTRY_VAULT_STATE_PRIMARY,
        ENTRY_VAULT_STATE_DECOY,
        "vault_media",
        ENTRY_VAULT_TRANSFER_JOURNAL,
        VAULT_STAGING_DIR_NAME,
    )

    private fun performAtomicSwapWithTxLog(
        filesDir: File,
        sandboxDir: File,
        rollbackDir: File,
        sessionId: String,
        replaceVault: Boolean,
        onBeforeFinalizeSwap: (() -> Unit)?,
        simulateCrashBeforeCommit: Boolean,
        rollbackItemFailureHook: ((String) -> Boolean)? = null,
        simulateCrashAfterRolledBackMarker: Boolean = false,
        onVaultReplaced: () -> Unit = {},
        onInvalidateStateWal: () -> Unit = {},
        onInvalidateWalCacheOnly: (() -> Unit)? = null,
        cleanupFailureHook: ((String) -> Boolean)? = null,
    ): TxRecoveryResult {
        val txFile = File(filesDir, RESTORE_TX_FILE_NAME)
        // 写入边界门禁：绝不盲目覆写尚未收敛的残留事务日志；终态待清理先尝试收敛，仍失败则拒入
        if (txFile.isFile) {
            val existingPhase = inspectPendingRestorePhase(filesDir)
            if (existingPhase == TX_PHASE_COMMITTED || existingPhase == TX_PHASE_ROLLED_BACK) {
                val prior = recoverIncompleteRestoreDetailed(
                    filesDir = filesDir,
                    onInvalidateStateWal = onInvalidateStateWal,
                    onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
                    onVaultReplaced = onVaultReplaced,
                    cleanupFailureHook = cleanupFailureHook,
                )
                if (!prior.completedCleanly || txFile.exists()) {
                    throw BackupException(
                        prior.errorCode ?: CODE_COMMITTED_CLEANUP_PENDING,
                        "Previous restore transaction still has pending cleanup",
                    )
                }
            } else {
                throw BackupException(
                    ErrorClassifier.CODE_ROLLBACK_INCOMPLETE,
                    "Previous incomplete restore transaction must finish recovery first",
                )
            }
        }
        val leftoverSidecar = File(filesDir, RESTORE_TX_PROGRESS_FILE_NAME)
        if (leftoverSidecar.exists()) {
            try { leftoverSidecar.delete() } catch (_: Throwable) {}
        }

        if (rollbackDir.exists()) rollbackDir.deleteRecursively()
        if (!rollbackDir.mkdirs() && !rollbackDir.isDirectory) {
            throw BackupException("io_error", "Could not create rollback directory")
        }

        val managedItems = mutableListOf(
            ENTRY_LIBRARY,
            "$ENTRY_LIBRARY.bak",
            ENTRY_MEMORIES,
            "$ENTRY_MEMORIES.bak",
            ENTRY_RITUALS,
            "$ENTRY_RITUALS.bak",
            "user_photos",
            "user_audio",
            "user_voice",
        )
        managedItems.addAll(localReplayFiles)
        if (replaceVault) {
            managedItems.add(ENTRY_VAULT_HEADER)
            managedItems.add(ENTRY_VAULT_STATE_PRIMARY)
            managedItems.add(ENTRY_VAULT_STATE_DECOY)
            managedItems.add("vault_media")
            managedItems.add(ENTRY_VAULT_TRANSFER_JOURNAL)
            managedItems.add(VAULT_STAGING_DIR_NAME)
        }

        // 先枚举旧图库本地导入产物并规划按事务隔离目录（listFiles 失败则立即在动文件前中止）
        val rootEntries = listDirChecked(filesDir, "filesDir", cleanupFailureHook)
            ?: throw BackupException("io_error", "Could not list filesDir before restore swap")
        val plannedImportItems = rootEntries
            .map { it.name }
            .filter(::isLocalImportArtifactTopLevelName)
            .sorted()
        val importQuarantineDir = File(rollbackDir, TX_IMPORT_QUARANTINE_DIR_NAME)

        val backedUpItems = mutableListOf<String>()
        val quarantinedImportItems = mutableListOf<String>()
        val plannedBackupItems = managedItems.filter { File(filesDir, it).exists() }
        var currentPhase = TX_PHASE_PREPARE
        var committedTxObj: JSONObject? = null

        try {
            // 阶段 1 (PREPARE)：在搬动第 1 个线上文件前先原子落盘事务日志，保证任意点强杀均可冷启自愈
            writeTxLogAtomic(
                txFile = txFile,
                sessionId = sessionId,
                phase = TX_PHASE_PREPARE,
                rollbackDir = rollbackDir,
                replaceVault = replaceVault,
                touchedItems = managedItems,
                backedUpItems = plannedBackupItems,
                importQuarantineDir = importQuarantineDir,
                quarantinedImportItems = plannedImportItems,
                importCleanupCaptured = false,
            )

            for (itemName in managedItems) {
                val live = File(filesDir, itemName)
                if (live.exists()) {
                    moveReplace(live, File(rollbackDir, itemName))
                    backedUpItems.add(itemName)
                }
            }

            // 将旧图库的本机导入产物（报告、待整理与 media_imports/）按事务移入专属隔离仓，
            // 提交后仅清理该隔离仓，绝不再按文件名全局清扫从而杜绝重放误删新库数据；回滚时完整还原。
            if (plannedImportItems.isNotEmpty()) {
                if (!importQuarantineDir.mkdirs() && !importQuarantineDir.isDirectory) {
                    throw BackupException("io_error", "Could not create import quarantine directory")
                }
                for (itemName in plannedImportItems) {
                    val live = File(filesDir, itemName)
                    if (live.exists()) {
                        moveReplace(live, File(importQuarantineDir, itemName))
                        quarantinedImportItems.add(itemName)
                    }
                }
            }

            // 阶段 2 (SWAP_FILES)：全部旧文件与旧导入产物均已安全移入回滚仓/隔离仓，落盘 SWAP_FILES 后再移入新文件
            writeTxLogAtomic(
                txFile = txFile,
                sessionId = sessionId,
                phase = TX_PHASE_SWAP_FILES,
                rollbackDir = rollbackDir,
                replaceVault = replaceVault,
                touchedItems = managedItems,
                backedUpItems = backedUpItems,
                importQuarantineDir = importQuarantineDir,
                quarantinedImportItems = quarantinedImportItems,
                importCleanupCaptured = true,
            )
            currentPhase = TX_PHASE_SWAP_FILES

            for (stateName in listOf(ENTRY_LIBRARY, ENTRY_MEMORIES, ENTRY_RITUALS)) {
                val newState = File(sandboxDir, stateName)
                if (newState.isFile) {
                    moveReplace(newState, File(filesDir, stateName))
                }
            }

            // 测试钩子：允许单测在切换中途注入异常以验证可重复幂等回滚
            onBeforeFinalizeSwap?.invoke()

            val newPhotos = File(sandboxDir, "user_photos")
            val livePhotos = File(filesDir, "user_photos")
            if (newPhotos.isDirectory) {
                moveReplace(newPhotos, livePhotos)
            } else {
                livePhotos.mkdirs()
            }

            val newAudio = File(sandboxDir, "user_audio")
            val liveAudio = File(filesDir, "user_audio")
            if (newAudio.isDirectory) {
                moveReplace(newAudio, liveAudio)
            } else {
                liveAudio.mkdirs()
            }

            val newVoice = File(sandboxDir, "user_voice")
            val liveVoice = File(filesDir, "user_voice")
            if (newVoice.isDirectory) {
                moveReplace(newVoice, liveVoice)
            } else {
                liveVoice.mkdirs()
            }

            if (replaceVault) {
                for (vaultName in listOf(ENTRY_VAULT_HEADER, ENTRY_VAULT_STATE_PRIMARY, ENTRY_VAULT_STATE_DECOY)) {
                    val newVaultFile = File(sandboxDir, vaultName)
                    if (newVaultFile.isFile) {
                        moveReplace(newVaultFile, File(filesDir, vaultName))
                    }
                }
                val newVaultMedia = File(sandboxDir, "vault_media")
                val liveVaultMedia = File(filesDir, "vault_media")
                if (newVaultMedia.isDirectory) {
                    moveReplace(newVaultMedia, liveVaultMedia)
                }
            }

            // 仅用于单测模拟 SWAP_FILES 阶段进程被强杀：有意保留 txFile 与 rollbackDir，不进入 COMMITTED
            if (simulateCrashBeforeCommit) {
                return TxRecoveryResult(
                    status = TxRecoveryStatus.NO_TX,
                    replacedVault = replaceVault,
                    txFileRemaining = txFile.exists(),
                )
            }

            // 阶段 3 (COMMITTED)：不可逆提交分界线落盘。落盘后跳出回滚 catch 块，绝不再回滚已提交的新图库。
            val committedObj = buildTxJsonObject(
                sessionId = sessionId,
                phase = TX_PHASE_COMMITTED,
                rollbackDir = rollbackDir,
                replaceVault = replaceVault,
                touchedItems = managedItems,
                backedUpItems = backedUpItems,
                importQuarantineDir = importQuarantineDir,
                quarantinedImportItems = quarantinedImportItems,
                importCleanupCaptured = true,
                pendingImportCleanup = emptyList(),
                walInvalidated = false,
                vaultNotified = !replaceVault,
                legacyCleanupAttempted = true,
                rootCaptureState = CAPTURE_STATE_CAPTURED,
                mediaImportsCaptureState = CAPTURE_STATE_CAPTURED,
                verificationRequired = false,
                unverifiedImportItems = emptyList(),
            )
            writeTxJsonAtomic(txFile, committedObj)
            committedTxObj = committedObj
        } catch (error: Throwable) {
            // 回滚前先立刻释放 sandboxDir 腾出磁盘空间，彻底消除低空间回滚 ENOSPC 死循环
            try { sandboxDir.deleteRecursively() } catch (_: Exception) {}

            // 与冷启动自愈收敛到同一套幂等恢复流程 executeTxRollback
            val txObj = try {
                if (txFile.isFile) {
                    JSONObject(txFile.readText(StandardCharsets.UTF_8))
                } else {
                    buildTxJsonObject(
                        sessionId = sessionId,
                        phase = currentPhase,
                        rollbackDir = rollbackDir,
                        replaceVault = replaceVault,
                        touchedItems = managedItems,
                        backedUpItems = if (currentPhase == TX_PHASE_SWAP_FILES) backedUpItems else plannedBackupItems,
                        importQuarantineDir = importQuarantineDir,
                        quarantinedImportItems = if (currentPhase == TX_PHASE_SWAP_FILES) quarantinedImportItems else plannedImportItems,
                        importCleanupCaptured = currentPhase == TX_PHASE_SWAP_FILES,
                    )
                }
            } catch (_: Exception) {
                buildTxJsonObject(
                    sessionId = sessionId,
                    phase = currentPhase,
                    rollbackDir = rollbackDir,
                    replaceVault = replaceVault,
                    touchedItems = managedItems,
                    backedUpItems = if (currentPhase == TX_PHASE_SWAP_FILES) backedUpItems else plannedBackupItems,
                    importQuarantineDir = importQuarantineDir,
                    quarantinedImportItems = if (currentPhase == TX_PHASE_SWAP_FILES) quarantinedImportItems else plannedImportItems,
                    importCleanupCaptured = currentPhase == TX_PHASE_SWAP_FILES,
                )
            }
            val rollbackOutcome = executeTxRollback(
                filesDir = filesDir,
                txFile = txFile,
                tx = txObj,
                rollbackItemFailureHook = rollbackItemFailureHook,
                simulateCrashAfterRolledBackMarker = simulateCrashAfterRolledBackMarker,
                onInvalidateStateWal = onInvalidateStateWal,
                onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
                onVaultReplaced = onVaultReplaced,
                cleanupFailureHook = cleanupFailureHook,
            )
            if (rollbackOutcome.status == TxRecoveryStatus.ROLLBACK_INCOMPLETE) {
                throw BackupException(
                    ErrorClassifier.CODE_ROLLBACK_INCOMPLETE,
                    "Restore failed and original library rollback is incomplete; restart app to finish recovery",
                )
            }

            if (rollbackOutcome.status == TxRecoveryStatus.ROLLED_BACK_CLEANUP_PENDING) {
                throw BackupException(CODE_ROLLED_BACK_CLEANUP_PENDING, "Original library restored, cleanup pending")
            }
            if (error is BackupException) throw error
            throw BackupException("io_error", error.message ?: "Atomic restore swap failed and rolled back")
        }

        // 已原子落盘 COMMITTED：在排他写锁内执行统一幂等终态清理（与冷启动共享同一实现）
        return finalizeCommittedTx(
            filesDir = filesDir,
            txFile = txFile,
            tx = requireNotNull(committedTxObj),
            onInvalidateStateWal = onInvalidateStateWal,
            onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
            onVaultReplaced = onVaultReplaced,
            cleanupFailureHook = cleanupFailureHook,
        )
    }

    private fun buildTxJsonObject(
        sessionId: String,
        phase: String,
        rollbackDir: File?,
        replaceVault: Boolean,
        touchedItems: List<String>,
        backedUpItems: List<String>,
        importQuarantineDir: File? = null,
        quarantinedImportItems: List<String> = emptyList(),
        importCleanupCaptured: Boolean = false,
        pendingImportCleanup: List<PendingImportEntry> = emptyList(),
        walInvalidated: Boolean = false,
        vaultNotified: Boolean = !replaceVault,
        legacyCleanupAttempted: Boolean = importCleanupCaptured,
        rootCaptureState: String = if (importCleanupCaptured) CAPTURE_STATE_CAPTURED else CAPTURE_STATE_NOT_STARTED,
        mediaImportsCaptureState: String = if (importCleanupCaptured) CAPTURE_STATE_CAPTURED else CAPTURE_STATE_NOT_STARTED,
        verificationRequired: Boolean = false,
        unverifiedImportItems: List<PendingImportEntry> = emptyList(),
    ): JSONObject = JSONObject().apply {
        put("sessionId", sessionId)
        put("phase", phase)
        if (rollbackDir != null) {
            put("rollbackDir", rollbackDir.absolutePath)
        }
        put("replaceVault", replaceVault)
        put("updatedAtMs", System.currentTimeMillis())
        put("touchedItems", JSONArray().apply { touchedItems.forEach(::put) })
        put("backedUpItems", JSONArray().apply { backedUpItems.forEach(::put) })
        if (importQuarantineDir != null) {
            put("importQuarantineDir", importQuarantineDir.absolutePath)
        }
        if (quarantinedImportItems.isNotEmpty()) {
            put("quarantinedImportItems", JSONArray().apply { quarantinedImportItems.forEach(::put) })
        }
        put("importCleanupCaptured", importCleanupCaptured)
        put("legacyCleanupAttempted", legacyCleanupAttempted)
        put("rootCaptureState", rootCaptureState)
        put("mediaImportsCaptureState", mediaImportsCaptureState)
        put("verificationRequired", verificationRequired)
        if (pendingImportCleanup.isNotEmpty()) {
            put("pendingImportCleanup", encodePendingImportEntries(pendingImportCleanup))
        }
        if (unverifiedImportItems.isNotEmpty()) {
            put("unverifiedImportItems", encodePendingImportEntries(unverifiedImportItems))
        }
        put("walInvalidated", walInvalidated)
        put("vaultNotified", vaultNotified)
    }

    private fun writeTxJsonAtomic(txFile: File, obj: JSONObject) {
        val tmp = File(txFile.parentFile, "${txFile.name}.tmp")
        writeTextSynced(tmp, obj.toString())
        if (!atomicRenameFile(tmp, txFile)) {
            tmp.delete()
            throw IOException("Failed to atomically persist restore_tx.json")
        }
    }

    private fun writeTxLogAtomic(
        txFile: File,
        sessionId: String,
        phase: String,
        rollbackDir: File?,
        replaceVault: Boolean,
        touchedItems: List<String>,
        backedUpItems: List<String>,
        importQuarantineDir: File? = null,
        quarantinedImportItems: List<String> = emptyList(),
        importCleanupCaptured: Boolean = false,
        pendingImportCleanup: List<PendingImportEntry> = emptyList(),
        walInvalidated: Boolean = false,
        vaultNotified: Boolean = !replaceVault,
    ) {
        val obj = buildTxJsonObject(
            sessionId = sessionId,
            phase = phase,
            rollbackDir = rollbackDir,
            replaceVault = replaceVault,
            touchedItems = touchedItems,
            backedUpItems = backedUpItems,
            importQuarantineDir = importQuarantineDir,
            quarantinedImportItems = quarantinedImportItems,
            importCleanupCaptured = importCleanupCaptured,
            pendingImportCleanup = pendingImportCleanup,
            walInvalidated = walInvalidated,
            vaultNotified = vaultNotified,
        )
        writeTxJsonAtomic(txFile, obj)
    }

    private fun atomicRenameFile(source: File, target: File): Boolean {
        if (!source.exists()) return false
        val renameMethod = osRenameMethod
        if (renameMethod != null) {
            // Android API 24-36 (POSIX): Os.rename atomically replaces an existing same-directory
            // target. Never delete target on failure (e.g. ENOSPC, EXDEV, EACCES) so existing
            // healthy files / restore_tx.json are always preserved intact.
            return try {
                renameMethod.invoke(null, source.absolutePath, target.absolutePath)
                true
            } catch (_: Throwable) {
                false
            }
        }
        // Non-Android JVM fallback (e.g. Windows host tests where renameTo cannot overwrite):
        if (source.renameTo(target)) return true
        if (!target.exists() || target.isDirectory || source.isDirectory) return false
        val parent = target.parentFile ?: File(".")
        val oldBackup = File(parent, ".${target.name}.${UUID.randomUUID().toString().take(8)}.old.rename.tmp")
        if (!target.renameTo(oldBackup)) {
            return false
        }
        if (source.renameTo(target)) {
            try { oldBackup.delete() } catch (_: Throwable) {}
            return true
        }
        try { oldBackup.renameTo(target) } catch (_: Throwable) {}
        return false
    }

    private fun moveReplace(source: File, target: File) {
        val parent = target.parentFile
        parent?.mkdirs()
        if (!source.isDirectory) {
            if (!target.isDirectory && atomicRenameFile(source, target)) return
            val partFile = File(parent ?: File("."), ".${target.name}.${UUID.randomUUID().toString().take(8)}.move.part")
            var replaced = false
            try {
                copyFileSynced(source, partFile, preferHardLink = false)
                if (target.isDirectory) {
                    target.deleteRecursively()
                }
                if (!atomicRenameFile(partFile, target)) {
                    throw IOException("Failed to atomically move file ${source.name}")
                }
                replaced = true
                if (!source.delete()) {
                    throw IOException("Failed to remove source after copy: ${source.name}")
                }
            } finally {
                if (!replaced) {
                    try { partFile.delete() } catch (_: Exception) {}
                }
            }
            return
        }

        // 目录原子搬移：优先同分区直接 renameTo；目标已存在时先暂存旧目标再切换；降级拷贝先完整写同级 .move.part 再替换
        if (!target.exists() && source.renameTo(target)) return

        val suffix = UUID.randomUUID().toString().take(8)
        val oldTargetBackup = File(parent ?: File("."), ".${target.name}.$suffix.old.move.part")
        var movedOldTarget = false
        if (target.exists()) {
            if (target.renameTo(oldTargetBackup)) {
                movedOldTarget = true
            } else {
                throw IOException("Failed to stage existing target before atomic directory replace: ${target.name}")
            }
        }

        if (source.renameTo(target)) {
            if (movedOldTarget && oldTargetBackup.exists()) {
                try { oldTargetBackup.deleteRecursively() } catch (_: Exception) {}
            }
            return
        }

        val partDir = File(parent ?: File("."), ".${target.name}.$suffix.move.part")
        var succeeded = false
        try {
            copyDirectoryTreeSynced(source, partDir, preferHardLink = false)
            if (!partDir.renameTo(target)) {
                throw IOException("Failed to atomically rename staged directory ${source.name}")
            }
            succeeded = true
            if (movedOldTarget && oldTargetBackup.exists()) {
                try { oldTargetBackup.deleteRecursively() } catch (_: Exception) {}
            }
            source.deleteRecursively()
        } catch (error: Throwable) {
            try { partDir.deleteRecursively() } catch (_: Exception) {}
            if (!succeeded && movedOldTarget && !target.exists() && oldTargetBackup.exists()) {
                try { oldTargetBackup.renameTo(target) } catch (_: Exception) {}
            }
            throw error
        }
    }

    private fun parseStringArray(arr: JSONArray?): List<String> {
        if (arr == null) return emptyList()
        val result = mutableListOf<String>()
        for (i in 0 until arr.length()) {
            val s = arr.optString(i, "").trim()
            if (s.isNotEmpty()) result.add(s)
        }
        return result
    }

    private fun parseExpectedFiles(manifest: JSONObject, schemaVersion: Int = SCHEMA_VERSION): Map<String, ExpectedFile> {
        val requireStrict = schemaVersion >= 2
        val result = LinkedHashMap<String, ExpectedFile>()
        val files = manifest.optJSONArray("files")
        if (files == null) {
            if (requireStrict) {
                throw BackupException("invalid_manifest", "Missing files list in manifest")
            }
            return result
        }
        if (requireStrict && files.length() == 0) {
            throw BackupException("invalid_manifest", "Empty files list in manifest")
        }
        for (i in 0 until files.length()) {
            val item = files.optJSONObject(i)
                ?: throw BackupException("invalid_manifest", "Invalid manifest files entry")
            val path = item.optString("path", "").trim()
            if (!isSafeArchiveEntryPath(path) || path == ENTRY_MANIFEST) {
                throw BackupException("invalid_manifest", "Unsafe or invalid path in manifest: $path")
            }
            if (result.containsKey(path)) {
                throw BackupException("invalid_manifest", "Duplicate path in manifest: $path")
            }
            val size = if (item.has("size") && !item.isNull("size")) item.optLong("size", -1L) else null
            if (size != null && size < 0L) {
                throw BackupException("invalid_manifest", "Negative file size in manifest: $path")
            }
            if (requireStrict && (size == null || size < 0L)) {
                throw BackupException("invalid_manifest", "Missing file size in manifest: $path")
            }
            val rawSha = item.optString("sha256", "").trim()
            val sha256 = if (rawSha.isNotEmpty()) {
                if (!SHA256_HEX_REGEX.matches(rawSha)) {
                    throw BackupException("invalid_manifest", "Invalid sha256 format in manifest: $path")
                }
                rawSha.lowercase(Locale.US)
            } else {
                if (requireStrict) {
                    throw BackupException("invalid_manifest", "Missing sha256 in manifest: $path")
                }
                null
            }
            result[path] = ExpectedFile(path = path, size = size, sha256 = sha256)
        }
        return result
    }

    private fun writeBytesEntry(zos: ZipOutputStream, entryName: String, bytes: ByteArray): RecordedFile {
        val entry = ZipEntry(entryName)
        zos.putNextEntry(entry)
        zos.write(bytes)
        zos.closeEntry()
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return RecordedFile(
            path = entryName,
            size = bytes.size.toLong(),
            sha256 = toHex(digest),
        )
    }

    private fun writeFileEntryStreaming(zos: ZipOutputStream, entryName: String, file: File): RecordedFile {
        val entry = ZipEntry(entryName)
        zos.putNextEntry(entry)
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(IO_BUFFER_SIZE)
        var total = 0L
        BufferedInputStream(FileInputStream(file), IO_BUFFER_SIZE).use { input ->
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                zos.write(buffer, 0, read)
                digest.update(buffer, 0, read)
                total += read.toLong()
            }
        }
        zos.closeEntry()
        return RecordedFile(
            path = entryName,
            size = total,
            sha256 = toHex(digest.digest()),
        )
    }

    fun verifyExportedCopy(stagedFile: File, savedInput: InputStream, passphrase: String?) {
        FileInputStream(stagedFile).use { stagedInput ->
            val archiveInput = if (passphrase.isNullOrEmpty()) stagedInput else {
                Wye1CryptoStream.openDecryptingInputStream(stagedInput, passphrase, Long.MAX_VALUE).second
            }
            verifyStagedArchive(archiveInput)
        }

        BufferedInputStream(FileInputStream(stagedFile), IO_BUFFER_SIZE).use { original ->
            val expected = ByteArray(IO_BUFFER_SIZE)
            val actual = ByteArray(IO_BUFFER_SIZE)
            while (true) {
                val count = original.read(expected)
                if (count < 0) break
                var offset = 0
                while (offset < count) {
                    val read = savedInput.read(actual, offset, count - offset)
                    if (read <= 0) throw BackupException("checksum_mismatch", "Saved backup is incomplete")
                    offset += read
                }
                for (i in 0 until count) {
                    if (expected[i] != actual[i])
                        throw BackupException("checksum_mismatch", "Saved backup bytes do not match")
                }
            }
            if (savedInput.read() != -1)
                throw BackupException("checksum_mismatch", "Saved backup has unexpected trailing bytes")
        }
    }

    private fun verifyStagedArchive(archiveInput: InputStream) {
        val received = linkedMapOf<String, Pair<Long, String>>()
        var manifest: JSONObject? = null
        val buffer = ByteArray(IO_BUFFER_SIZE)
        ZipInputStream(archiveInput).use { zip ->
            while (true) {
                val entry = zip.nextEntry ?: break
                val name = entry.name
                if (manifest != null || received.size >= MAX_ARCHIVE_ENTRIES ||
                    entry.isDirectory || !isSafeArchiveEntryPath(name) || name in received
                ) throw BackupException("corrupt_archive", "Unexpected export entry")
                if (name == ENTRY_MANIFEST) {
                    val contents = ByteArrayOutputStream()
                    while (true) {
                        val count = zip.read(buffer)
                        if (count < 0) break
                        if (contents.size().toLong() + count > 64L * 1024L * 1024L)
                            throw BackupException("corrupt_archive", "Export manifest exceeds limit")
                        contents.write(buffer, 0, count)
                    }
                    manifest = try {
                        JSONObject(contents.toString(StandardCharsets.UTF_8.name()))
                    } catch (_: Exception) {
                        throw BackupException("invalid_manifest", "Malformed export manifest")
                    }
                } else {
                    val digest = MessageDigest.getInstance("SHA-256")
                    var size = 0L
                    while (true) {
                        val count = zip.read(buffer)
                        if (count < 0) break
                        if (size > Long.MAX_VALUE - count)
                            throw BackupException("corrupt_archive", "Export entry exceeds limit")
                        digest.update(buffer, 0, count)
                        size += count
                    }
                    received[name] = size to toHex(digest.digest())
                }
                zip.closeEntry()
            }
            // Consume the final authenticated WYE1 chunk even after the ZIP reader finishes.
            while (archiveInput.read(buffer) != -1) { }
        }
        val index = manifest ?: throw BackupException("invalid_manifest", "Missing export manifest")
        val version = index.optInt("schemaVersion", -1)
        if (version != SCHEMA_VERSION || (ENTRY_LIBRARY !in received && ENTRY_MEMORIES !in received))
            throw BackupException("invalid_manifest", "Unsupported or incomplete export")
        val expected = parseExpectedFiles(index, version)
        if (expected.keys != received.keys || expected.any { (name, record) ->
                received[name] != (record.size to record.sha256)
            }
        ) throw BackupException("checksum_mismatch", "Saved backup integrity check failed")
    }

    private fun extractStreamingBackup(
        archiveInput: InputStream,
        sandboxDir: File,
        availableSpaceBytes: Long,
        onProgress: (Int, Int) -> Unit,
        migrationProgress: LanMigrationProgress?,
    ) {
        val received = linkedMapOf<String, Pair<Long, String>>()
        var manifest: JSONObject? = null
        var remaining = (availableSpaceBytes - SPACE_SAFETY_MARGIN_BYTES).coerceAtLeast(0L)
        val jsonLimit = 64L * 1024L * 1024L
        val manifestFile = File(sandboxDir, ENTRY_MANIFEST)
        try {
            ZipInputStream(archiveInput).use { zip ->
                while (true) {
                    val entry = zip.nextEntry ?: break
                    val name = entry.name
                    if (manifest != null || received.size >= MAX_ARCHIVE_ENTRIES ||
                        entry.isDirectory || !isSafeArchiveEntryPath(name) || name in received) {
                        throw BackupException("corrupt_archive", "Unexpected device migration entry")
                    }
                    if (name == ENTRY_MANIFEST) {
                        extractAndHash(zip, manifestFile, minOf(remaining, jsonLimit))
                        manifest = JSONObject(manifestFile.readText(StandardCharsets.UTF_8))
                        if (!manifestFile.delete()) throw BackupException("io_error", "Could not clear migration manifest")
                    } else {
                        val destination = File(sandboxDir, name)
                        destination.parentFile?.mkdirs()
                        val limit = if (name.endsWith(".json")) minOf(remaining, jsonLimit) else remaining
                        migrationProgress?.readTotals(entry.extra)
                        val record = extractAndHash(zip, destination, limit, migrationProgress)
                        migrationProgress?.item()
                        received[name] = record
                        remaining -= record.first
                        onProgress(received.size, 0)
                    }
                }
                // The ZIP parser stops at the central directory. Read through the authenticated final chunk.
                val buffer = ByteArray(IO_BUFFER_SIZE)
                while (archiveInput.read(buffer) != -1) { /* bounded by the decrypting stream */ }
            }
        } catch (error: BackupException) {
            throw error
        } catch (error: ZipException) {
            throw BackupException("corrupt_archive", error.message ?: "Corrupted streaming backup archive")
        } catch (error: java.io.EOFException) {
            throw BackupException("corrupt_archive", error.message ?: "Truncated streaming backup archive")
        }
        migrationProgress?.advance(0, terminal = true)
        val index = manifest ?: throw BackupException("invalid_manifest", "Missing migration manifest")
        val version = index.optInt("schemaVersion", -1)
        if (version != SCHEMA_VERSION || (ENTRY_LIBRARY !in received && ENTRY_MEMORIES !in received)) {
            throw BackupException("invalid_manifest", "Unsupported or incomplete migration snapshot")
        }
        val expected = parseExpectedFiles(index, version)
        if (expected.keys != received.keys || expected.any { (name, record) ->
                received[name] != (record.size to record.sha256)
            }) {
            throw BackupException("checksum_mismatch", "Migration snapshot checksum mismatch")
        }
    }

    private fun extractEntryAndHash(
        zf: ZipFile,
        entry: ZipEntry,
        destFile: File,
        remainingBudget: Long,
    ): Pair<Long, String> = zf.getInputStream(entry).use { input ->
        extractAndHash(input, destFile, remainingBudget)
    }

    private fun extractAndHash(
        input: InputStream,
        destFile: File,
        remainingBudget: Long,
        migrationProgress: LanMigrationProgress? = null,
    ): Pair<Long, String> {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(IO_BUFFER_SIZE)
        var written = 0L
        FileOutputStream(destFile).use { out ->
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                written += read.toLong()
                if (written > remainingBudget) {
                    throw BackupException("insufficient_space", "Archive extraction exceeded available storage budget")
                }
                out.write(buffer, 0, read)
                migrationProgress?.advance(read)
                digest.update(buffer, 0, read)
            }
            out.flush()
            try {
                out.fd.sync()
            } catch (_: Exception) {
            }
        }
        return written to toHex(digest.digest())
    }

    private fun readEntryUtf8(zf: ZipFile, entry: ZipEntry, errorCode: String): String {
        val maxJsonBytes = 64L * 1024L * 1024L
        if (entry.size > maxJsonBytes) {
            throw BackupException(errorCode, "JSON entry exceeds size limit")
        }
        return try {
            zf.getInputStream(entry).use { input ->
                val out = ByteArrayOutputStream()
                val buf = ByteArray(8192)
                var total = 0L
                while (true) {
                    val read = input.read(buf)
                    if (read <= 0) break
                    total += read.toLong()
                    if (total > maxJsonBytes) {
                        throw BackupException(errorCode, "JSON entry exceeds size limit")
                    }
                    out.write(buf, 0, read)
                }
                out.toString(StandardCharsets.UTF_8.name())
            }
        } catch (error: BackupException) {
            throw error
        } catch (_: Exception) {
            throw BackupException(errorCode, "Could not read ${entry.name}")
        }
    }

    private fun writeTextSynced(file: File, content: String) {
        FileOutputStream(file).use { out ->
            out.write(content.toByteArray(StandardCharsets.UTF_8))
            out.flush()
            try {
                out.fd.sync()
            } catch (_: Exception) {
            }
        }
    }

    private fun countLogicalVaultItems(files: List<File>): Int =
        countLogicalVaultItemNames(files.map { it.name })

    private fun countLogicalVaultItemNames(names: List<String>): Int =
        names.count { it.endsWith(".wyvm") && !it.endsWith(".motion.wyvm") && !it.endsWith(".voice.wyvm") }

    private fun computeStats(
        libraryBytes: ByteArray?,
        memoriesBytes: ByteArray?,
        mediaFiles: List<File>,
    ): StateStats {
        val entryNames = mediaFiles.map { USER_PHOTOS_PREFIX + it.name }.toSet()
        return computeStatsFromEntryNames(libraryBytes, memoriesBytes, entryNames)
    }

    private fun computeStatsFromEntryNames(
        libraryBytes: ByteArray?,
        memoriesBytes: ByteArray?,
        entryNames: Set<String>,
    ): StateStats {
        var albumCount = 0
        var photoCount = 0
        var motionPhotoCount = 0
        var whisperCount = 0
        var trashCount = 0

        if (libraryBytes != null) {
            try {
                val lib = JSONObject(String(libraryBytes, StandardCharsets.UTF_8))
                val albums = lib.optJSONArray("albums")
                if (albums != null) {
                    albumCount = albums.length()
                    for (i in 0 until albums.length()) {
                        val album = albums.optJSONObject(i) ?: continue
                        val photos = album.optJSONArray("photos") ?: continue
                        photoCount += photos.length()
                        for (j in 0 until photos.length()) {
                            val photo = photos.optJSONObject(j) ?: continue
                            val mediaType = photo.optString("mediaType", "").trim()
                            if (mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO ||
                                mediaType == MotionPhotoParser.MEDIA_TYPE_ANIMATED_GIF ||
                                mediaType == MotionPhotoParser.MEDIA_TYPE_ANIMATED_WEBP
                            ) {
                                motionPhotoCount++
                            }
                        }
                    }
                }
                val trashItems = lib.optJSONArray("trashItems")
                if (trashItems != null) {
                    trashCount = trashItems.length()
                }
            } catch (_: Exception) {
            }
        } else {
            photoCount = entryNames.count { it.startsWith(USER_PHOTOS_PREFIX) && it.endsWith(".photo") }
            motionPhotoCount = entryNames.count { it.startsWith(USER_PHOTOS_PREFIX) && it.endsWith(".motion.mp4") }
        }

        if (memoriesBytes != null) {
            try {
                val mem = JSONObject(String(memoriesBytes, StandardCharsets.UTF_8))
                val whispers = mem.optJSONObject("whispers")
                if (whispers != null) {
                    val keys = whispers.keys()
                    while (keys.hasNext()) {
                        val key = keys.next()
                        val list = whispers.optJSONArray(key)
                        if (list != null) {
                            whisperCount += list.length()
                        }
                    }
                }
            } catch (_: Exception) {
            }
        }

        return StateStats(
            albumCount = albumCount,
            photoCount = photoCount,
            motionPhotoCount = motionPhotoCount,
            whisperCount = whisperCount,
            trashCount = trashCount,
        )
    }

    private fun jsonOptBoolean(obj: JSONObject, key: String, fallback: Boolean): Boolean {
        if (!obj.has(key) || obj.isNull(key)) return fallback
        return when (obj.optString(key, "").trim().lowercase()) {
            "true", "1" -> true
            "false", "0" -> false
            else -> fallback
        }
    }

    private fun toHex(bytes: ByteArray): String {
        val hex = CharArray(bytes.size * 2)
        val digits = "0123456789abcdef"
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            hex[i * 2] = digits[v ushr 4]
            hex[i * 2 + 1] = digits[v and 0x0F]
        }
        return String(hex)
    }
}
