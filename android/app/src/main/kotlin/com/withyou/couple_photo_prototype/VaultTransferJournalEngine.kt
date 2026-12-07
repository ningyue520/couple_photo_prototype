package com.withyou.couple_photo_prototype

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Arrays
import java.util.UUID
import javax.crypto.AEADBadTagException

/**
 * 暗室移入/移出可恢复事务日志条目（仅记录公开恢复元数据，严禁包含明文悄悄话、原相册名或密文内容）。
 */
internal data class VaultTransferJournalEntry(
    val opId: String,
    val direction: String,
    val mode: String,
    val phase: String,
    val itemIds: List<String>,
    val stagingPaths: List<String>,
    val cleanupPaths: List<String>,
    val createdAtMs: Long,
    val updatedAtMs: Long,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "opId" to opId,
        "direction" to direction,
        "mode" to mode,
        "phase" to phase,
        "itemIds" to itemIds,
        "stagingPaths" to stagingPaths,
        "cleanupPaths" to cleanupPaths,
        "createdAtMs" to createdAtMs,
        "updatedAtMs" to updatedAtMs,
    )
}

internal data class StagedEncryptResult(
    val vaultFileName: String,
    val fileSizeBytes: Long,
    val stagedPath: String,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "vaultFileName" to vaultFileName,
        "fileSizeBytes" to fileSizeBytes,
        "stagedPath" to stagedPath,
    )
}

internal data class StagedDecryptResult(
    val stagedPath: String,
    val targetPath: String,
    val fileSizeBytes: Long,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "stagedPath" to stagedPath,
        "targetPath" to targetPath,
        "fileSizeBytes" to fileSizeBytes,
    )
}

/**
 * 纯 Kotlin 暗室可恢复迁移日志与确定性私有暂存引擎（零 Android Framework 依赖，支持 JVM 独立单测）。
 *
 * 安全设计红线：
 * 1. 先原子落盘公开日志 `filesDir/vault_transfer_journal.json`，再创建暂存目录 `filesDir/vault_staging/<opId>/`；
 *    完成时先清空暂存目录，再原子移除日志条目，确保任一崩溃点均可完整恢复或清理。
 * 2. 公开日志严禁存储明文悄悄话、原相册名或密文数据；锁定态下可零密钥执行 `readJournals`、`cleanupStagingForOp`、
 *    `completeJournal` 与 `commitStagedRestoredFiles`。
 * 3. 基于 `SHA-256("$opId:$photoId:$role")` 前 24 位十六进制生成确定性暂存与目标文件名，确保重放幂等且不产生孤儿文件。
 */
internal object VaultTransferJournalEngine {
    const val JOURNAL_SCHEMA_VERSION = 1
    const val JOURNAL_FILE_NAME = "vault_transfer_journal.json"
    const val STAGING_ROOT_DIR = "vault_staging"
    const val VAULT_MEDIA_DIR = "vault_media"

    const val DIRECTION_TO_VAULT = "to_vault"
    const val DIRECTION_FROM_VAULT = "from_vault"

    const val PHASE_STAGING = "staging"
    const val PHASE_COMMITTED = "committed"
    const val PHASE_COMPLETED = "completed"

    const val ROLE_PHOTO = "photo"
    const val ROLE_MOTION = "motion"
    const val ROLE_BGM = "bgm"
    const val ROLE_VOICE = "voice"

    const val STAGED_VAULT_FILE_PREFIX = "vt_"
    const val STAGED_RESTORE_FILE_PREFIX = "vr_"
    private const val STAGED_EVICT_SHA_FILE = ".evict_sha256.json"
    private val HEX_SHA256_EXTRACT_REGEX = Regex("""([0-9a-f]{64})""")

    private val OP_ID_REGEX = Regex("""^[a-zA-Z0-9_-]{1,64}$""")
    private val ALLOWED_DIRECTIONS = setOf(DIRECTION_TO_VAULT, DIRECTION_FROM_VAULT)
    private val ALLOWED_MODES = setOf(VaultMode.PRIMARY.wireValue, VaultMode.DECOY.wireValue)
    private val ALLOWED_PHASES = setOf(PHASE_STAGING, PHASE_COMMITTED, PHASE_COMPLETED)
    private val ALLOWED_ROLES = setOf(ROLE_PHOTO, ROLE_MOTION, ROLE_BGM, ROLE_VOICE)

    fun isSafeOpId(opId: String?): Boolean =
        opId != null && OP_ID_REGEX.matches(opId)

    fun requireSafeOpId(opId: String?): String {
        if (!isSafeOpId(opId)) {
            throw VaultException(
                VaultCryptoEngine.ERR_INVALID_ARGUMENT,
                "Invalid transfer opId: must match [a-zA-Z0-9_-]{1,64}.",
            )
        }
        return opId!!
    }

    fun validateDirection(direction: String?): String {
        if (direction == null || direction !in ALLOWED_DIRECTIONS) {
            throw VaultException(
                VaultCryptoEngine.ERR_INVALID_ARGUMENT,
                "Unsupported transfer direction.",
            )
        }
        return direction
    }

    fun validateMode(mode: String?): String {
        if (mode == null || mode !in ALLOWED_MODES) {
            throw VaultException(
                VaultCryptoEngine.ERR_INVALID_ARGUMENT,
                "Unsupported transfer mode.",
            )
        }
        return mode
    }

    fun validatePhase(phase: String?): String {
        if (phase == null || phase !in ALLOWED_PHASES) {
            throw VaultException(
                VaultCryptoEngine.ERR_INVALID_ARGUMENT,
                "Unsupported transfer journal phase.",
            )
        }
        return phase
    }

    fun validateRole(role: String?): String {
        if (role == null || role !in ALLOWED_ROLES) {
            throw VaultException(
                VaultCryptoEngine.ERR_INVALID_ARGUMENT,
                "Unsupported transfer media role.",
            )
        }
        return role
    }

    fun validatePhotoId(photoId: String?): String {
        val cleaned = photoId?.trim().orEmpty()
        if (cleaned.isEmpty() || cleaned.length > 128 || cleaned.indexOf('\u0000') >= 0) {
            throw VaultException(
                VaultCryptoEngine.ERR_INVALID_ARGUMENT,
                "Invalid photoId for transfer staging.",
            )
        }
        return cleaned
    }

    fun computeDeterministicHash24(opId: String, photoId: String, role: String): String {
        val safeOpId = requireSafeOpId(opId)
        val safePhotoId = validatePhotoId(photoId)
        val safeRole = validateRole(role)
        val digest = MessageDigest.getInstance("SHA-256")
            .digest("$safeOpId:$safePhotoId:$safeRole".toByteArray(StandardCharsets.UTF_8))
        val hex = StringBuilder(24)
        for (i in 0 until 12) {
            val v = digest[i].toInt() and 0xFF
            hex.append(Character.forDigit((v ushr 4) and 0x0F, 16))
            hex.append(Character.forDigit(v and 0x0F, 16))
        }
        return hex.toString()
    }

    fun deterministicVaultFileName(opId: String, photoId: String, role: String): String =
        "vt_${computeDeterministicHash24(opId, photoId, role)}.wyvm"

    fun deterministicRestoreFileName(
        opId: String,
        photoId: String,
        role: String,
        targetDir: String,
        targetExtension: String?,
    ): String {
        if (!VaultCryptoEngine.isAllowedRestoreTargetDir(targetDir)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Unsupported restore targetDir.")
        }
        val safeExt = VaultCryptoEngine.sanitizeRestoreExtension(targetExtension, targetDir)
        return "vr_${computeDeterministicHash24(opId, photoId, role)}.$safeExt"
    }

    fun journalFile(filesDir: File): File = File(filesDir, JOURNAL_FILE_NAME)

    fun stagingRootDir(filesDir: File): File = File(filesDir, STAGING_ROOT_DIR)

    fun stagingDirForOp(filesDir: File, opId: String): File {
        val safeOpId = requireSafeOpId(opId)
        val rootCanon = stagingRootDir(filesDir).canonicalFile
        val candidate = File(rootCanon, safeOpId).canonicalFile
        if (candidate.parentFile != rootCanon || candidate.name != safeOpId) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Staging path escapes vault_staging root.")
        }
        return candidate
    }

    fun resolveStagedFileForOp(filesDir: File, opId: String, fileName: String): File {
        if (!VaultCryptoEngine.isSafeVaultFileName(fileName)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid staged file name.")
        }
        val opDir = stagingDirForOp(filesDir, opId)
        val candidate = File(opDir, fileName).canonicalFile
        if (candidate.parentFile != opDir || candidate.name != fileName) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Staged file escapes op staging directory.")
        }
        return candidate
    }

    fun resolvePathInsideOpStaging(filesDir: File, opId: String, rawPath: String): File {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty() || trimmed.indexOf('\u0000') >= 0) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid stagedPath.")
        }
        val opDir = stagingDirForOp(filesDir, opId)
        val candidate = try {
            File(trimmed).canonicalFile
        } catch (error: IOException) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Unresolvable stagedPath.", cause = error)
        }
        if (candidate.parentFile != opDir || !VaultCryptoEngine.isSafeVaultFileName(candidate.name)) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "stagedPath must be a direct file inside op staging directory.",
            )
        }
        return candidate
    }

    fun resolveAllowedCommitTargetFile(
        filesDir: File,
        rawTargetPath: String,
        expectedFileName: String,
    ): File {
        if (!VaultCryptoEngine.isSafeVaultFileName(expectedFileName)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid commit target file name.")
        }
        val trimmed = rawTargetPath.trim()
        if (trimmed.isEmpty() || trimmed.indexOf('\u0000') >= 0) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid targetPath.")
        }
        val candidate = try {
            File(trimmed).canonicalFile
        } catch (error: IOException) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Unresolvable targetPath.", cause = error)
        }
        val photosCanon = File(filesDir, "user_photos").canonicalFile
        val audioCanon = File(filesDir, "user_audio").canonicalFile
        val voiceCanon = File(filesDir, VaultCryptoEngine.USER_VOICE_DIR_NAME).canonicalFile
        if (candidate.parentFile != photosCanon &&
            candidate.parentFile != audioCanon &&
            candidate.parentFile != voiceCanon
        ) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "targetPath must be a direct file inside user_photos, user_audio, or user_voice.",
            )
        }
        if (candidate.name != expectedFileName || !VaultCryptoEngine.isSafeVaultFileName(candidate.name)) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "targetPath file name must match staged file name.",
            )
        }
        return candidate
    }

    /** 仅校验源路径是否位于 `user_photos/`、`user_audio/` 或 `user_voice/` 单层合法路径（不要求文件此时必须仍存在）。 */
    fun isAllowedEncryptSourcePath(sourceFile: File, filesDir: File): Boolean {
        return try {
            val canonFile = sourceFile.canonicalFile
            val parentCanon = canonFile.parentFile?.canonicalPath ?: return false
            val photosCanon = File(filesDir, "user_photos").canonicalPath
            val audioCanon = File(filesDir, "user_audio").canonicalPath
            val voiceCanon = File(filesDir, VaultCryptoEngine.USER_VOICE_DIR_NAME).canonicalPath
            when (parentCanon) {
                photosCanon, audioCanon -> VaultCryptoEngine.isSafeVaultFileName(canonFile.name)
                voiceCanon -> VaultCryptoEngine.isValidPublicVoiceFileName(canonFile.name) ||
                    VaultCryptoEngine.isSafeVaultFileName(canonFile.name)
                else -> false
            }
        } catch (_: IOException) {
            false
        }
    }

    /** 强制校验已解锁会话，且若调用方显式传了 `requestedMode`，必须与当前会话模式严格一致。 */
    fun requireUnlockedModeMatch(activeMode: VaultMode, requestedMode: String? = null): String {
        if (activeMode == VaultMode.NONE) {
            throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault is locked.")
        }
        if (!requestedMode.isNullOrBlank()) {
            val validated = validateMode(requestedMode)
            if (validated != activeMode.wireValue) {
                throw VaultException(
                    ErrorClassifier.CODE_PERMISSION_DENIED,
                    "Transfer mode does not match active vault session.",
                )
            }
        }
        return activeMode.wireValue
    }

    fun validateJournalStagingPaths(filesDir: File, opId: String, paths: List<String>): List<String> {
        val safeOpId = requireSafeOpId(opId)
        val out = ArrayList<String>(paths.size)
        for (raw in paths) {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) continue
            val resolved = resolvePathInsideOpStaging(filesDir, safeOpId, trimmed)
            out.add(resolved.absolutePath)
        }
        return out
    }

    fun validateJournalCleanupPaths(filesDir: File, paths: List<String>): List<String> {
        val out = ArrayList<String>(paths.size)
        for (raw in paths) {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) continue
            if (trimmed.indexOf('\u0000') >= 0) {
                throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid control character in cleanupPaths.")
            }
            val file = File(trimmed)
            if (!isAllowedEncryptSourcePath(file, filesDir)) {
                throw VaultException(
                    ErrorClassifier.CODE_PERMISSION_DENIED,
                    "cleanupPath must be a direct file inside user_photos or user_audio.",
                )
            }
            out.add(file.canonicalFile.absolutePath)
        }
        return out
    }

    fun requireMatchingJournal(
        filesDir: File,
        opId: String,
        expectedMode: VaultMode,
        expectedDirection: String,
    ): VaultTransferJournalEntry {
        if (expectedMode == VaultMode.NONE) {
            throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault is locked.")
        }
        val safeOpId = requireSafeOpId(opId)
        val safeDirection = validateDirection(expectedDirection)
        val entry = readJournals(filesDir).firstOrNull { it.opId == safeOpId }
            ?: throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "Missing matching transfer journal for opId.",
            )
        if (entry.mode != expectedMode.wireValue) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "Transfer journal belongs to another vault mode.",
            )
        }
        if (entry.direction != safeDirection) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "Transfer journal direction mismatch.",
            )
        }
        return entry
    }

    private fun assertNoConflictingJournal(
        filesDir: File,
        opId: String,
        activeMode: VaultMode,
        expectedDirection: String,
    ) {
        val existing = readJournals(filesDir).firstOrNull { it.opId == opId } ?: return
        if (existing.mode != activeMode.wireValue || existing.direction != expectedDirection) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "Transfer opId conflicts with active vault mode or journal direction.",
            )
        }
    }

    private fun assertCanCleanupOrCompleteJournal(
        filesDir: File,
        opId: String,
        activeMode: VaultMode,
    ) {
        if (activeMode == VaultMode.NONE) return
        val existing = readJournals(filesDir).firstOrNull { it.opId == opId } ?: return
        if (existing.mode != activeMode.wireValue) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "Cannot cleanup or complete transfer journal belonging to another vault mode.",
            )
        }
    }

    fun readJournals(filesDir: File): List<VaultTransferJournalEntry> {
        val file = journalFile(filesDir)
        if (!file.isFile) return emptyList()
        val raw = file.readText(StandardCharsets.UTF_8)
        if (raw.isBlank()) return emptyList()
        return parseJournalList(raw)
    }

    /**
     * 开启迁移事务日志（强制已解锁且与当前会话模式严格一致）：
     * 严格先原子落盘 `vault_transfer_journal.json`，成功后再创建 `vault_staging/<opId>/`。
     * 若 `opId` 已存在且方向与模式一致，幂等保留既有时间戳与路径并更新状态。
     */
    fun beginJournal(
        filesDir: File,
        opId: String,
        direction: String,
        activeMode: VaultMode,
        requestedMode: String? = null,
        itemIds: List<String>,
        phase: String = PHASE_STAGING,
        nowMs: Long = System.currentTimeMillis(),
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
    ): Boolean {
        val safeMode = requireUnlockedModeMatch(activeMode, requestedMode)
        val safeOpId = requireSafeOpId(opId)
        val safeDirection = validateDirection(direction)
        val safePhase = validatePhase(phase)
        val cleanedItemIds = sanitizeStringList(itemIds)

        val current = readJournals(filesDir).toMutableList()
        val existingIdx = current.indexOfFirst { it.opId == safeOpId }
        if (existingIdx >= 0) {
            val existing = current[existingIdx]
            if (existing.mode != safeMode) {
                throw VaultException(
                    ErrorClassifier.CODE_PERMISSION_DENIED,
                    "Existing transfer journal opId belongs to another vault mode.",
                )
            }
            if (existing.direction != safeDirection) {
                throw VaultException(
                    VaultCryptoEngine.ERR_INVALID_ARGUMENT,
                    "Existing transfer journal opId conflicts with direction.",
                )
            }
            current[existingIdx] = existing.copy(
                phase = safePhase,
                itemIds = if (cleanedItemIds.isNotEmpty()) cleanedItemIds else existing.itemIds,
                updatedAtMs = nowMs,
            )
        } else {
            current.add(
                VaultTransferJournalEntry(
                    opId = safeOpId,
                    direction = safeDirection,
                    mode = safeMode,
                    phase = safePhase,
                    itemIds = cleanedItemIds,
                    stagingPaths = emptyList(),
                    cleanupPaths = emptyList(),
                    createdAtMs = nowMs,
                    updatedAtMs = nowMs,
                ),
            )
        }

        // 先落盘意图日志，落盘失败则绝不创建暂存目录。
        writeJournalsAtomic(filesDir, current, atomicRename)

        val opStagingDir = stagingDirForOp(filesDir, safeOpId)
        if (!opStagingDir.isDirectory && !opStagingDir.mkdirs()) {
            throw IOException("Failed to create transfer staging directory.")
        }
        return true
    }

    /**
     * 更新迁移事务日志（强制已解锁、强制 `existing.mode == activeMode`、强制校验路径归属）。
     */
    fun updateJournal(
        filesDir: File,
        opId: String,
        activeMode: VaultMode,
        phase: String,
        stagingPaths: List<String>? = null,
        cleanupPaths: List<String>? = null,
        nowMs: Long = System.currentTimeMillis(),
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
    ): Boolean {
        val safeMode = requireUnlockedModeMatch(activeMode)
        val safeOpId = requireSafeOpId(opId)
        val safePhase = validatePhase(phase)
        val validatedStaging = stagingPaths?.let { validateJournalStagingPaths(filesDir, safeOpId, it) }
        val validatedCleanup = cleanupPaths?.let { validateJournalCleanupPaths(filesDir, it) }

        val current = readJournals(filesDir).toMutableList()
        val existingIdx = current.indexOfFirst { it.opId == safeOpId }
        if (existingIdx < 0) return false
        val existing = current[existingIdx]
        if (existing.mode != safeMode) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "Cannot update transfer journal belonging to another vault mode.",
            )
        }
        current[existingIdx] = existing.copy(
            phase = safePhase,
            stagingPaths = validatedStaging ?: existing.stagingPaths,
            cleanupPaths = validatedCleanup ?: existing.cleanupPaths,
            updatedAtMs = nowMs,
        )
        writeJournalsAtomic(filesDir, current, atomicRename)
        return true
    }

    /**
     * 清理 `filesDir/vault_staging/<opId>/` 及其下所有暂存文件（锁定态无密钥即可调用；
     * 若当前处于已解锁态，则禁止跨模式清理另一模式的在途日志暂存）。
     * 若目录存在并已彻底清除返回 `true`，若原本不存在返回 `false`。
     */
    fun cleanupStagingForOp(
        filesDir: File,
        opId: String,
        activeMode: VaultMode = VaultMode.NONE,
    ): Boolean {
        val safeOpId = requireSafeOpId(opId)
        assertCanCleanupOrCompleteJournal(filesDir, safeOpId, activeMode)
        val opDir = stagingDirForOp(filesDir, safeOpId)
        if (!opDir.exists()) return false
        deleteRecursivelyChecked(opDir)
        if (opDir.exists()) {
            throw IOException("Failed to completely remove transfer staging directory.")
        }
        return true
    }

    /**
     * 完成并移除指定 `opId` 日志（锁定态无密钥即可调用；若处于已解锁态则禁止跨模式完结另一模式日志）：
     * 严格先递归清理 `vault_staging/<opId>/`，再原子移除 `vault_transfer_journal.json` 中的对应记录。
     */
    fun completeJournal(
        filesDir: File,
        opId: String,
        activeMode: VaultMode = VaultMode.NONE,
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
    ): Boolean {
        val safeOpId = requireSafeOpId(opId)
        assertCanCleanupOrCompleteJournal(filesDir, safeOpId, activeMode)
        // 先删暂存文件，确保中途崩溃时日志仍在、下次冷启动可继续清理。
        cleanupStagingForOp(filesDir, safeOpId, activeMode)

        val file = journalFile(filesDir)
        if (!file.isFile) return false
        val current = readJournals(filesDir)
        val remaining = current.filterNot { it.opId == safeOpId }
        if (remaining.size == current.size) {
            return false
        }
        writeJournalsAtomic(filesDir, remaining, atomicRename)
        return true
    }

    /**
     * 全块流式认证校验一个 WYVM 密文文件是否完整且匹配当前 `dek`（全程零明文落盘，读后即清零缓冲）。
     * 返回明文字节长度；任何头部损坏、长度不符、密钥错误或块认证失败都会抛出异常。
     */
    fun verifyWyvmFileIntegrity(file: File, dek: ByteArray): Long {
        WyvmRandomAccessReader(file, dek, maxCachedChunks = 1).use { reader ->
            val plainSize = reader.size
            if (plainSize == 0L) {
                return 0L
            }
            val buf = ByteArray(reader.header.chunkSize)
            try {
                var pos = 0L
                while (pos < plainSize) {
                    val toRead = minOf(buf.size.toLong(), plainSize - pos).toInt()
                    val n = reader.readAt(pos, buf, 0, toRead)
                    if (n <= 0) {
                        throw AEADBadTagException("Unexpected EOF while verifying WYVM file")
                    }
                    pos += n.toLong()
                }
            } finally {
                Arrays.fill(buf, 0.toByte())
            }
            return plainSize
        }
    }

    /**
     * 确定性加密暂存（移入暗室阶段 1）：
     * 加密写入 `vault_staging/<opId>/vt_<hash24>.wyvm`，严禁删除 `sourceFile` 或原图缩略图；
     * 若最终暗室文件或完整暂存文件已存在且认证通过，直接幂等返回。
     */
    fun stageEncryptFile(
        filesDir: File,
        opId: String,
        photoId: String,
        role: String,
        sourceFile: File,
        dek: ByteArray,
        mode: VaultMode,
        ensureSpace: (Long) -> Unit = {},
        onBeforeWrite: () -> Unit = {},
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
    ): StagedEncryptResult {
        if (mode == VaultMode.NONE) {
            throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault is locked.")
        }
        val safeOpId = requireSafeOpId(opId)
        val safePhotoId = validatePhotoId(photoId)
        val safeRole = validateRole(role)
        assertNoConflictingJournal(filesDir, safeOpId, mode, DIRECTION_TO_VAULT)
        if (!isAllowedEncryptSourcePath(sourceFile, filesDir)) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "Source path must be a direct file inside user_photos or user_audio.",
            )
        }

        val vaultFileName = deterministicVaultFileName(safeOpId, safePhotoId, safeRole)
        val stagedFile = resolveStagedFileForOp(filesDir, safeOpId, vaultFileName)
        val finalDir = resolveVaultMediaDir(filesDir, mode)
        val finalFile = File(finalDir, vaultFileName)

        // 重放幂等 1：若最终暗室目标已发布，全块验签通过直接复用；若已被外部破坏则拒绝静默覆盖。
        if (finalFile.isFile) {
            val verifiedPlainSize = try {
                verifyWyvmFileIntegrity(finalFile, dek)
            } catch (error: Throwable) {
                throw VaultException(
                    VaultCryptoEngine.ERR_CORRUPT_VAULT,
                    "Published vault media failed integrity verification.",
                    cause = error,
                )
            }
            if (sourceFile.isFile) {
                computeFileSha256HexOrNull(sourceFile)?.let { sha ->
                    recordStagedSourceSha256(filesDir, safeOpId, vaultFileName, sha, atomicRename)
                }
            }
            return StagedEncryptResult(
                vaultFileName = vaultFileName,
                fileSizeBytes = verifiedPlainSize,
                stagedPath = stagedFile.absolutePath,
            )
        }

        // 重放幂等 2：若暂存密文已存在且全块验签通过且与当前源文件大小一致，直接复用；若残缺则清理重写。
        if (stagedFile.isFile) {
            val verifiedSize = try {
                verifyWyvmFileIntegrity(stagedFile, dek)
            } catch (_: Throwable) {
                null
            }
            if (verifiedSize != null && (!sourceFile.isFile || verifiedSize == sourceFile.length())) {
                if (sourceFile.isFile) {
                    computeFileSha256HexOrNull(sourceFile)?.let { sha ->
                        recordStagedSourceSha256(filesDir, safeOpId, vaultFileName, sha, atomicRename)
                    }
                }
                return StagedEncryptResult(
                    vaultFileName = vaultFileName,
                    fileSizeBytes = verifiedSize,
                    stagedPath = stagedFile.absolutePath,
                )
            }
            stagedFile.delete()
        }

        if (!sourceFile.isFile) {
            throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Source media file does not exist.")
        }
        if (!VaultCryptoEngine.isAllowedEncryptSourceFile(sourceFile, filesDir)) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "Source path must be a direct file inside user_photos or user_audio.",
            )
        }

        val opStagingDir = stagingDirForOp(filesDir, safeOpId)
        if (!opStagingDir.isDirectory && !opStagingDir.mkdirs()) {
            throw IOException("Failed to create transfer staging directory.")
        }

        val canonicalSource = sourceFile.canonicalFile
        val expectedOutBytes = VaultCryptoEngine.expectedWyvmEncryptedSize(
            canonicalSource.length(),
            VaultCryptoEngine.WYVM_DEFAULT_CHUNK_SIZE,
        )
        ensureSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + expectedOutBytes)
        onBeforeWrite()

        var sourceSha256: String? = null
        val plainSize = VaultCryptoEngine.encryptFileToWyvm(
            sourceFile = canonicalSource,
            destFile = stagedFile,
            dek = dek,
            chunkSize = VaultCryptoEngine.WYVM_DEFAULT_CHUNK_SIZE,
            atomicRename = atomicRename,
            onSourceSha256 = { sha -> sourceSha256 = sha },
        )
        sourceSha256?.let { sha ->
            recordStagedSourceSha256(filesDir, safeOpId, vaultFileName, sha, atomicRename)
        }
        return StagedEncryptResult(
            vaultFileName = vaultFileName,
            fileSizeBytes = plainSize,
            stagedPath = stagedFile.absolutePath,
        )
    }

    /**
     * 将本批次已暂存的密文文件逐项原子发布到 `vault_media/<mode>/`（重放幂等）：
     * 强制要求已解锁、存在归属当前模式的 `to_vault` 日志，且仅放行 `vt_*.wyvm` 密文文件。
     * 发布完成后若传入 [cacheDir]，同步清理全部入库源图的旧 `thumb_cache/` 与新 `thumb_pyramid_v11/` 明文缩略图（P0-N04）。
     */
    fun publishStagedVaultFiles(
        filesDir: File,
        opId: String,
        mode: VaultMode,
        vaultFileNames: List<String>,
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
        cacheDir: File? = null,
    ): Boolean {
        if (mode == VaultMode.NONE) {
            throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault is locked.")
        }
        val safeOpId = requireSafeOpId(opId)
        val journal = requireMatchingJournal(filesDir, safeOpId, mode, DIRECTION_TO_VAULT)
        val finalDir = resolveVaultMediaDir(filesDir, mode)

        // 先全量校验文件名与存在性，避免半截发现缺失导致部分发布。
        val plan = vaultFileNames.map { name ->
            if (!VaultCryptoEngine.isSafeVaultFileName(name)) {
                throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName in publish list.")
            }
            if (!name.startsWith(STAGED_VAULT_FILE_PREFIX) || !name.endsWith(".wyvm")) {
                throw VaultException(
                    ErrorClassifier.CODE_PERMISSION_DENIED,
                    "Only vt_*.wyvm staged files may be published to vault media.",
                )
            }
            val stagedFile = resolveStagedFileForOp(filesDir, safeOpId, name)
            val finalFile = File(finalDir, name).canonicalFile
            if (finalFile.parentFile != finalDir.canonicalFile) {
                throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Target escapes vault media directory.")
            }
            if (!stagedFile.isFile && !finalFile.isFile) {
                throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Staged vault file not found: $name")
            }
            stagedFile to finalFile
        }

        if (plan.isNotEmpty() && !finalDir.isDirectory && !finalDir.mkdirs()) {
            throw IOException("Failed to create vault media directory.")
        }
        for ((stagedFile, finalFile) in plan) {
            if (stagedFile.isFile) {
                atomicRename(stagedFile, finalFile)
            }
            // 若 stagedFile 已不存在而 finalFile 已就位，属于幂等重放，直接跳过。
        }

        // P0-N04: 暗室发布完成后同步清理所有入库照片对应的明文缩略图（覆盖旧 thumb_cache 与新 thumb_pyramid_v11）
        if (cacheDir != null) {
            evictThumbnailsForPublishedOp(
                filesDir = filesDir,
                cacheDir = cacheDir,
                opId = safeOpId,
                vaultFileNames = vaultFileNames,
                cleanupPaths = journal.cleanupPaths,
            )
        }
        return true
    }

    private fun recordStagedSourceSha256(
        filesDir: File,
        opId: String,
        vaultFileName: String,
        sha256: String,
        atomicRename: (File, File) -> Unit,
    ) {
        val normalizedSha = sha256.trim().lowercase()
        if (normalizedSha.length != 64) return
        try {
            val opDir = stagingDirForOp(filesDir, opId)
            if (!opDir.isDirectory && !opDir.mkdirs()) return
            val mapFile = File(opDir, STAGED_EVICT_SHA_FILE)
            val obj = if (mapFile.isFile) {
                try {
                    JSONObject(mapFile.readText(StandardCharsets.UTF_8))
                } catch (_: Throwable) {
                    JSONObject()
                }
            } else {
                JSONObject()
            }
            obj.put(vaultFileName, normalizedSha)
            val tmp = File(opDir, "$STAGED_EVICT_SHA_FILE.tmp.${UUID.randomUUID()}")
            var committed = false
            try {
                FileOutputStream(tmp).use { fos ->
                    fos.write(obj.toString().toByteArray(StandardCharsets.UTF_8))
                    fos.flush()
                    fos.fd.sync()
                }
                atomicRename(tmp, mapFile)
                committed = true
            } finally {
                if (!committed) tmp.delete()
            }
        } catch (_: Throwable) {
        }
    }

    private fun evictThumbnailsForPublishedOp(
        filesDir: File,
        cacheDir: File,
        opId: String,
        vaultFileNames: List<String>,
        cleanupPaths: List<String>,
    ) {
        val shas = LinkedHashSet<String>()
        // 1) 从 staging 阶段记录的源图 SHA-256 映射读取（覆盖共享引用或崩溃重放场景）
        try {
            val mapFile = File(stagingDirForOp(filesDir, opId), STAGED_EVICT_SHA_FILE)
            if (mapFile.isFile) {
                val obj = JSONObject(mapFile.readText(StandardCharsets.UTF_8))
                for (name in vaultFileNames) {
                    val mapped = obj.optString(name, "").trim().lowercase()
                    if (mapped.length == 64) shas.add(mapped)
                }
                val keys = obj.keys()
                while (keys.hasNext()) {
                    val v = obj.optString(keys.next(), "").trim().lowercase()
                    if (v.length == 64) shas.add(v)
                }
            }
        } catch (_: Throwable) {
        }
        // 2) 遍历日志中待清理的公开明文源图路径计算 SHA-256（含文件名 64-hex 兜底）
        for (rawPath in cleanupPaths) {
            try {
                val candidate = File(rawPath)
                if (!isAllowedEncryptSourcePath(candidate, filesDir)) continue
                HEX_SHA256_EXTRACT_REGEX.find(candidate.name.lowercase())?.groupValues?.getOrNull(1)?.let {
                    shas.add(it)
                }
                if (candidate.isFile) {
                    computeFileSha256HexOrNull(candidate)?.let { shas.add(it) }
                }
            } catch (_: Throwable) {
            }
        }
        for (sha in shas) {
            try {
                VaultCryptoEngine.evictThumbnailsForSha256(cacheDir, sha)
            } catch (_: Throwable) {
            }
        }
    }

    private fun computeFileSha256HexOrNull(file: File): String? {
        return try {
            val digest = MessageDigest.getInstance("SHA-256")
            val buf = ByteArray(16 * 1024)
            FileInputStream(file).use { input ->
                while (true) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    digest.update(buf, 0, n)
                }
            }
            val hash = digest.digest()
            val sb = StringBuilder(64)
            for (b in hash) {
                val v = b.toInt() and 0xFF
                sb.append(Character.forDigit((v ushr 4) and 0x0F, 16))
                sb.append(Character.forDigit(v and 0x0F, 16))
            }
            sb.toString()
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * 确定性解密暂存（移出暗室阶段 1）：
     * 流式认证解密写入 `vault_staging/<opId>/vr_<hash24>.<ext>`，严格保留原 `.wyvm` 密文不动；
     * 若最终目标或完整暂存文件已存在，直接幂等返回。
     */
    fun stageDecryptFile(
        filesDir: File,
        opId: String,
        photoId: String,
        role: String,
        vaultFileName: String,
        targetDir: String,
        targetExtension: String?,
        dek: ByteArray,
        mode: VaultMode,
        ensureSpace: (Long) -> Unit = {},
        onBeforeWrite: () -> Unit = {},
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
    ): StagedDecryptResult {
        if (mode == VaultMode.NONE) {
            throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault is locked.")
        }
        val safeOpId = requireSafeOpId(opId)
        val safePhotoId = validatePhotoId(photoId)
        val safeRole = validateRole(role)
        assertNoConflictingJournal(filesDir, safeOpId, mode, DIRECTION_FROM_VAULT)
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.")
        }
        if (!VaultCryptoEngine.isAllowedRestoreTargetDir(targetDir)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Unsupported restore targetDir.")
        }

        val mediaDir = resolveVaultMediaDir(filesDir, mode)
        val wyvmFile = File(mediaDir, vaultFileName).canonicalFile
        if (wyvmFile.parentFile != mediaDir.canonicalFile) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Vault path escapes media directory.")
        }

        val restoreFileName = deterministicRestoreFileName(
            opId = safeOpId,
            photoId = safePhotoId,
            role = safeRole,
            targetDir = targetDir,
            targetExtension = targetExtension,
        )
        val stagedFile = resolveStagedFileForOp(filesDir, safeOpId, restoreFileName)
        val restoreDir = File(filesDir, targetDir).canonicalFile
        val targetFile = File(restoreDir, restoreFileName).canonicalFile
        if (targetFile.parentFile != restoreDir) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Restore target escapes directory.")
        }

        val header = if (wyvmFile.isFile) readWyvmHeader(wyvmFile) else null

        // 重放幂等 1：若目标公开文件已就位且（当密文存在时）长度匹配，直接复用。
        if (targetFile.isFile) {
            if (header == null || targetFile.length() == header.plainSize) {
                return StagedDecryptResult(
                    stagedPath = stagedFile.absolutePath,
                    targetPath = targetFile.absolutePath,
                    fileSizeBytes = targetFile.length(),
                )
            }
        }

        if (header == null) {
            throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Vault media file not found.")
        }

        // 重放幂等 2：暂存文件经 `.tmp + fd.sync() + rename` 原子写入，长度一致即可直接复用；否则清残重解。
        if (stagedFile.isFile) {
            if (stagedFile.length() == header.plainSize) {
                return StagedDecryptResult(
                    stagedPath = stagedFile.absolutePath,
                    targetPath = targetFile.absolutePath,
                    fileSizeBytes = header.plainSize,
                )
            }
            stagedFile.delete()
        }

        val opStagingDir = stagingDirForOp(filesDir, safeOpId)
        if (!opStagingDir.isDirectory && !opStagingDir.mkdirs()) {
            throw IOException("Failed to create transfer staging directory.")
        }

        ensureSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + header.plainSize)
        onBeforeWrite()

        val restoredBytes = try {
            VaultCryptoEngine.decryptWyvmToFile(
                sourceWyvmFile = wyvmFile,
                destFile = stagedFile,
                dek = dek,
                atomicRename = atomicRename,
            )
        } catch (error: AEADBadTagException) {
            throw VaultException(
                VaultCryptoEngine.ERR_CORRUPT_VAULT,
                "Vault media authentication failed.",
                cause = error,
            )
        }
        return StagedDecryptResult(
            stagedPath = stagedFile.absolutePath,
            targetPath = targetFile.absolutePath,
            fileSizeBytes = restoredBytes,
        )
    }

    /**
     * 将本批次已暂存的解密还原文件逐项原子移动到 `user_photos/` 或 `user_audio/`（支持重放幂等）：
     * 强制要求已解锁 + 存在归属当前模式的 `from_vault` 日志 + 仅允许 `vr_` 开头非 `.wyvm` 还原文件；
     * 严密校验每个 `stagedPath` 必须直属 `vault_staging/<opId>/`，且 `targetPath` 必须直属允许目录且文件名一致。
     */
    fun commitStagedRestoredFiles(
        filesDir: File,
        opId: String,
        activeMode: VaultMode,
        filePairs: List<Pair<String, String>>,
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
    ): List<String> {
        val safeOpId = requireSafeOpId(opId)
        requireMatchingJournal(filesDir, safeOpId, activeMode, DIRECTION_FROM_VAULT)
        val plan = filePairs.map { (rawStagedPath, rawTargetPath) ->
            val stagedFile = resolvePathInsideOpStaging(filesDir, safeOpId, rawStagedPath)
            if (!stagedFile.name.startsWith(STAGED_RESTORE_FILE_PREFIX) || stagedFile.name.endsWith(".wyvm")) {
                throw VaultException(
                    ErrorClassifier.CODE_PERMISSION_DENIED,
                    "Only vr_ restored files may be committed to public storage.",
                )
            }
            val targetFile = resolveAllowedCommitTargetFile(filesDir, rawTargetPath, stagedFile.name)
            if (!stagedFile.isFile && !targetFile.isFile) {
                throw VaultException(
                    VaultCryptoEngine.ERR_FILE_NOT_FOUND,
                    "Staged restored file not found: ${stagedFile.name}",
                )
            }
            stagedFile to targetFile
        }

        val committedPaths = ArrayList<String>(plan.size)
        for ((stagedFile, targetFile) in plan) {
            if (stagedFile.isFile) {
                val parent = targetFile.parentFile
                if (parent != null && !parent.isDirectory && !parent.mkdirs()) {
                    throw IOException("Failed to create restore target directory.")
                }
                atomicRename(stagedFile, targetFile)
            }
            committedPaths.add(targetFile.absolutePath)
        }
        return committedPaths
    }

    private fun resolveVaultMediaDir(filesDir: File, mode: VaultMode): File =
        File(File(filesDir, VAULT_MEDIA_DIR), mode.wireValue)

    private fun readWyvmHeader(file: File): WyvmHeader {
        val headerBytes = ByteArray(VaultCryptoEngine.WYVM_HEADER_SIZE)
        FileInputStream(file).use { input ->
            var offset = 0
            while (offset < headerBytes.size) {
                val n = input.read(headerBytes, offset, headerBytes.size - offset)
                if (n <= 0) {
                    throw VaultException(VaultCryptoEngine.ERR_CORRUPT_VAULT, "Truncated WYVM header.")
                }
                offset += n
            }
        }
        return try {
            VaultCryptoEngine.parseWyvmHeader(headerBytes)
        } catch (error: AEADBadTagException) {
            throw VaultException(VaultCryptoEngine.ERR_CORRUPT_VAULT, "Invalid WYVM header.", cause = error)
        }
    }

    private fun parseJournalList(rawJson: String): List<VaultTransferJournalEntry> {
        try {
            val root = JSONObject(rawJson)
            val arr = root.optJSONArray("entries") ?: return emptyList()
            val list = ArrayList<VaultTransferJournalEntry>(arr.length())
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                val opId = item.optString("opId", "")
                val direction = item.optString("direction", "")
                val mode = item.optString("mode", "")
                val phase = item.optString("phase", "")
                if (!isSafeOpId(opId) || direction !in ALLOWED_DIRECTIONS || mode !in ALLOWED_MODES || phase !in ALLOWED_PHASES) {
                    throw VaultException(VaultCryptoEngine.ERR_CORRUPT_VAULT, "Corrupt transfer journal entry.")
                }
                list.add(
                    VaultTransferJournalEntry(
                        opId = opId,
                        direction = direction,
                        mode = mode,
                        phase = phase,
                        itemIds = readJsonStringArray(item.optJSONArray("itemIds")),
                        stagingPaths = readJsonStringArray(item.optJSONArray("stagingPaths")),
                        cleanupPaths = readJsonStringArray(item.optJSONArray("cleanupPaths")),
                        createdAtMs = item.optLong("createdAtMs", 0L),
                        updatedAtMs = item.optLong("updatedAtMs", 0L),
                    ),
                )
            }
            return list.sortedBy { it.createdAtMs }
        } catch (error: VaultException) {
            throw error
        } catch (error: Throwable) {
            throw VaultException(
                VaultCryptoEngine.ERR_CORRUPT_VAULT,
                "Failed to parse vault transfer journal.",
                cause = error,
            )
        }
    }

    private fun writeJournalsAtomic(
        filesDir: File,
        entries: List<VaultTransferJournalEntry>,
        atomicRename: (File, File) -> Unit,
    ) {
        if (!filesDir.isDirectory && !filesDir.mkdirs()) {
            throw IOException("Failed to create files directory for transfer journal.")
        }
        val sorted = entries.sortedBy { it.createdAtMs }
        val entriesArray = JSONArray()
        for (entry in sorted) {
            val obj = JSONObject()
            obj.put("opId", entry.opId)
            obj.put("direction", entry.direction)
            obj.put("mode", entry.mode)
            obj.put("phase", entry.phase)
            obj.put("itemIds", toJsonStringArray(entry.itemIds))
            obj.put("stagingPaths", toJsonStringArray(entry.stagingPaths))
            obj.put("cleanupPaths", toJsonStringArray(entry.cleanupPaths))
            obj.put("createdAtMs", entry.createdAtMs)
            obj.put("updatedAtMs", entry.updatedAtMs)
            entriesArray.put(obj)
        }
        val root = JSONObject()
        root.put("schemaVersion", JOURNAL_SCHEMA_VERSION)
        root.put("entries", entriesArray)

        val target = journalFile(filesDir)
        val tmp = File(filesDir, "${target.name}.tmp.${UUID.randomUUID()}")
        val bytes = root.toString().toByteArray(StandardCharsets.UTF_8)
        var committed = false
        try {
            FileOutputStream(tmp).use { fos ->
                fos.write(bytes)
                fos.flush()
                fos.fd.sync()
            }
            atomicRename(tmp, target)
            committed = true
        } finally {
            if (!committed) {
                tmp.delete()
            }
        }
    }

    private fun readJsonStringArray(array: JSONArray?): List<String> {
        if (array == null) return emptyList()
        val out = ArrayList<String>(array.length())
        for (i in 0 until array.length()) {
            val v = array.optString(i, "")
            if (v.isNotEmpty()) {
                out.add(v)
            }
        }
        return out
    }

    private fun toJsonStringArray(items: List<String>): JSONArray {
        val arr = JSONArray()
        for (item in items) {
            arr.put(item)
        }
        return arr
    }

    private fun sanitizeStringList(items: List<String>): List<String> {
        val out = ArrayList<String>(items.size)
        for (raw in items) {
            val trimmed = raw.trim()
            if (trimmed.indexOf('\u0000') >= 0) {
                throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid control character in list.")
            }
            if (trimmed.isNotEmpty()) {
                out.add(trimmed)
            }
        }
        return out
    }

    private fun deleteRecursivelyChecked(target: File) {
        if (target.isDirectory) {
            target.listFiles()?.forEach { child ->
                deleteRecursivelyChecked(child)
            }
        }
        if (target.exists() && !target.delete()) {
            throw IOException("Failed to delete staged path: ${target.name}")
        }
    }

    private fun defaultJvmRename(src: File, dst: File) {
        if (dst.exists() && !dst.delete()) {
            // 部分平台上先删后移，若 renameTo 仍失败则抛错
        }
        if (!src.renameTo(dst)) {
            throw IOException("Failed to atomically move ${src.name} to ${dst.name}")
        }
    }
}
