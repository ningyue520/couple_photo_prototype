package com.withyou.couple_photo_prototype

import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.StandardCharsets
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.util.Arrays
import java.util.UUID
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/** 暗室解锁模式枚举，与 Dart `VaultMode` 线协议严格对齐。 */
internal enum class VaultMode(val wireValue: String) {
    NONE("none"),
    PRIMARY("primary"),
    DECOY("decoy");

    companion object {
        fun fromWire(raw: String?): VaultMode = when (raw) {
            "primary" -> PRIMARY
            "decoy" -> DECOY
            else -> NONE
        }
    }
}

/** 暗室结构化异常，携带稳定错误码与可选前端详情载荷。 */
internal class VaultException(
    override val errorCode: String,
    message: String,
    val details: Map<String, Any>? = null,
    cause: Throwable? = null,
) : Exception(message, cause), CodedError

/** WYVM 64KB 分块 AES-256-GCM 文件头（固定 48 字节大端序）。 */
internal data class WyvmHeader(
    val version: Int,
    val chunkSize: Int,
    val plainSize: Long,
    val baseNonce: ByteArray,
    val fileId: ByteArray,
)

/** PIN 派生的 AES-256-GCM DEK 封装块。 */
internal data class WrappedKeyBlob(
    val saltBase64: String,
    val ivBase64: String,
    val wrappedBase64: String,
)

/** Android Keystore 生物识别密钥封装块。 */
internal data class BioWrappedKeyBlob(
    val ivBase64: String,
    val wrappedBase64: String,
)

/** `vault_header.json` 内存表示。 */
internal data class VaultHeaderData(
    val version: Int,
    val iterations: Int,
    val primary: WrappedKeyBlob,
    val decoy: WrappedKeyBlob?,
    val biometric: BioWrappedKeyBlob?,
    val decoyWrappedByPrimary: BioWrappedKeyBlob? = null,
    val failedAttempts: Int,
    val lockoutUntilMs: Long,
    val lastAttemptAtMs: Long,
    val macKeyId: String,
    val integrityMacBase64: String,
)

/** PIN 解锁返回结果。 */
internal data class VaultPinUnlockResult(
    val mode: VaultMode,
    val dek: ByteArray,
    val updatedHeader: VaultHeaderData,
)

/** Header 防篡改签名器接口（生产用 AndroidKeyStore HMAC，单测可注入内存签名器）。 */
internal interface VaultIntegritySigner {
    val keyId: String
    fun computeMac(payload: ByteArray): ByteArray
}

/** 纯 JVM 内存 HMAC-SHA256 签名器，供原生单测矩阵与极端降级场景使用。 */
internal class MemoryHmacIntegritySigner(
    override val keyId: String,
    keyBytes: ByteArray,
) : VaultIntegritySigner {
    private val keySpec = SecretKeySpec(keyBytes.copyOf(), "HmacSHA256")

    override fun computeMac(payload: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(keySpec)
        return mac.doFinal(payload)
    }
}

/**
 * 纯 Kotlin 暗室加密、WYVM 64KB 分块容器、Header 防篡改与冷却状态机引擎。
 *
 * 严格零 Android Framework 依赖，可在 JVM 环境下通过 `kotlinc` + `java` 直接执行完整单测矩阵。
 */
internal object VaultCryptoEngine {
    const val HEADER_VERSION = 1
    const val PBKDF2_ITERATIONS = 120_000
    const val PBKDF2_ALGORITHM = "PBKDF2WithHmacSHA256"
    const val SALT_SIZE_BYTES = 16
    const val DEK_SIZE_BYTES = 32
    const val GCM_NONCE_BYTES = 12
    const val GCM_TAG_BYTES = 16
    const val GCM_TAG_BITS = 128

    // WYVM 分块媒体容器常量
    const val WYVM_VERSION = 1
    const val WYVM_DEFAULT_CHUNK_SIZE = 65_536
    const val WYVM_MIN_CHUNK_SIZE = 1024
    const val WYVM_MAX_CHUNK_SIZE = 1024 * 1024
    const val WYVM_FILE_ID_BYTES = 16
    const val WYVM_HEADER_SIZE = 4 + 4 + 4 + 8 + GCM_NONCE_BYTES + WYVM_FILE_ID_BYTES // 48 bytes
    const val MAX_WYVM_PLAIN_SIZE = 4L * 1024L * 1024L * 1024L // 4 GiB hard cap against crafted headers
    const val MAX_WYVM_CHUNK_COUNT = (MAX_WYVM_PLAIN_SIZE / WYVM_MIN_CHUNK_SIZE.toLong()) + 1L

    // WYVS 加密状态文件常量
    const val WYVS_VERSION = 1
    const val WYVS_HEADER_SIZE = 4 + 4 + GCM_NONCE_BYTES // 20 bytes

    // 存储与媒体阈值
    const val MIN_FREE_SPACE_BYTES = 32L * 1024L * 1024L
    const val MAX_STILL_IMAGE_BYTES = 750 * 1024
    const val MAX_ANIMATED_PASSTHROUGH_BYTES = 12L * 1024L * 1024L

    // 冷却阶梯
    const val COOLDOWN_5_ATTEMPTS_MS = 30_000L
    const val COOLDOWN_6_ATTEMPTS_MS = 60_000L
    const val COOLDOWN_7_PLUS_ATTEMPTS_MS = 300_000L
    const val CLOCK_ROLLBACK_TOLERANCE_MS = 60_000L

    // 错误码常量
    const val ERR_WRONG_PIN = "wrong_pin"
    const val ERR_VAULT_LOCKED = "vault_locked"
    const val ERR_VAULT_LOCKED_COOLDOWN = "vault_locked_cooldown"
    const val ERR_VAULT_NOT_INITIALIZED = "vault_not_initialized"
    const val ERR_VAULT_ALREADY_INITIALIZED = "vault_already_initialized"
    const val ERR_INVALID_PIN = "invalid_pin"
    const val ERR_SAME_PIN_NOT_ALLOWED = "same_pin_not_allowed"
    const val ERR_BIOMETRIC_CANCELLED = "biometric_cancelled"
    const val ERR_BIOMETRIC_UNAVAILABLE = "biometric_unavailable"
    const val ERR_BIOMETRIC_INVALIDATED = "biometric_invalidated"
    const val ERR_INVALID_ARGUMENT = "invalid_argument"
    const val ERR_FILE_NOT_FOUND = "file_not_found"
    const val ERR_CORRUPT_VAULT = "corrupt_vault"

    // 暗室留声语音常量（自洽声明，避免破坏既有单独编译本文件的原生 JVM 测试脚本）
    const val USER_VOICE_DIR_NAME = "user_voice"
    const val VAULT_VOICE_TEMP_DIR_NAME = "vault_voice_tmp"
    const val MAX_VOICE_FILE_BYTES = 2 * 1024 * 1024

    private val WYVM_MAGIC = byteArrayOf(0x57, 0x59, 0x56, 0x4D) // "WYVM"
    private val WYVS_MAGIC = byteArrayOf(0x57, 0x59, 0x56, 0x53) // "WYVS"
    private val ALLOWED_RESTORE_DIRS = setOf("user_photos", "user_audio", "user_voice")

    fun randomBytes(length: Int): ByteArray = VaultCryptoPrimitives.randomBytes(length)

    /** 纯 Kotlin RFC 4648 Base64 编码（委托 [VaultCryptoPrimitives]，兼容 API 24+）。 */
    fun encodeBase64(bytes: ByteArray): String = VaultCryptoPrimitives.encodeBase64(bytes)

    /** 纯 Kotlin RFC 4648 Base64 解码（严格校验非法字符与长度，兼容 API 24+ 与 JVM 单测）。 */
    fun decodeBase64(raw: String): ByteArray =
        VaultCryptoPrimitives.decodeBase64OrNull(raw)
            ?: throw VaultException(ERR_CORRUPT_VAULT, "Invalid base64 data in vault")

    fun validatePinFormat(pin: String?) {
        if (!VaultCryptoPrimitives.isValidPinFormat(pin)) {
            throw VaultException(ERR_INVALID_PIN, "PIN must be 4 to 8 ASCII digits.")
        }
    }

    fun validatePinPair(primaryPin: String?, decoyPin: String?) {
        validatePinFormat(primaryPin)
        if (!decoyPin.isNullOrEmpty()) {
            validatePinFormat(decoyPin)
            if (primaryPin == decoyPin) {
                throw VaultException(ERR_SAME_PIN_NOT_ALLOWED, "Primary PIN and decoy PIN must not be identical.")
            }
        }
    }

    fun isSafeVaultFileName(raw: String?): Boolean = VaultCryptoPrimitives.isSafeVaultFileName(raw)

    fun isValidPublicVoiceFileName(raw: String?): Boolean = VaultCryptoPrimitives.isValidPublicVoiceFileName(raw)

    fun isSafeVaultVoiceId(raw: String?): Boolean = VaultCryptoPrimitives.isSafeVaultVoiceId(raw)

    /** 将逻辑 `vaultId`（或已有 `.wyvm` 密文名）规范化为暗室语音密文文件名。 */
    fun resolveVaultVoiceFileName(vaultId: String): String {
        val trimmed = vaultId.trim()
        if (!isSafeVaultVoiceId(trimmed)) {
            throw VaultException(ERR_INVALID_ARGUMENT, "Invalid vaultId for voice note.")
        }
        return if (trimmed.endsWith(".wyvm")) trimmed else "vv_${trimmed}.voice.wyvm"
    }

    fun isValidM4aHeaderBytes(bytes: ByteArray): Boolean = VaultCryptoPrimitives.isValidM4aHeaderBytes(bytes)

    fun isValidM4aVoiceFile(file: File): Boolean {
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
            isValidM4aHeaderBytes(header)
        } catch (_: Exception) {
            false
        }
    }

    /** 原位覆写零字节并 fsync 后删除明文语音文件，彻底杜绝明文残影。 */
    fun secureDeletePlainFile(file: File): Boolean {
        if (!file.exists()) return false
        try {
            if (file.isFile) {
                val len = file.length().coerceAtMost(MAX_VOICE_FILE_BYTES.toLong())
                if (len > 0L) {
                    val zeros = ByteArray(minOf(len, 16 * 1024L).toInt())
                    RandomAccessFile(file, "rw").use { raf ->
                        raf.seek(0L)
                        var remaining = len
                        while (remaining > 0L) {
                            val chunk = minOf(remaining, zeros.size.toLong()).toInt()
                            raf.write(zeros, 0, chunk)
                            remaining -= chunk.toLong()
                        }
                        raf.fd.sync()
                    }
                }
            }
        } catch (_: Exception) {
        }
        return file.delete()
    }

    /**
     * 将公开 `filesDir/user_voice/<voiceFileName>` 以暗室 DEK AES-256-GCM 加密写入 `vault_media/<mode>/`，
     * 并在加密落盘后立即覆写抹除公开明文文件（绝不留 `user_voice/` 明文残留）。
     */
    fun encryptVoiceToVault(
        filesDir: File,
        mode: VaultMode,
        dek: ByteArray,
        voiceFileName: String,
        vaultId: String,
        deleteSource: Boolean = true,
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
    ): String {
        if (mode == VaultMode.NONE) {
            throw VaultException(ERR_VAULT_LOCKED, "Vault is locked.")
        }
        val cleanName = voiceFileName.trim()
        if (!isValidPublicVoiceFileName(cleanName)) {
            throw VaultException(ERR_INVALID_ARGUMENT, "Invalid public voiceFileName.")
        }
        val vaultVoiceName = resolveVaultVoiceFileName(vaultId)
        val vaultDir = File(File(filesDir, "vault_media"), mode.wireValue).apply { mkdirs() }
        val destFile = File(vaultDir, vaultVoiceName).canonicalFile
        if (destFile.parentFile != vaultDir.canonicalFile) {
            throw VaultException(ERR_INVALID_ARGUMENT, "Vault voice target escapes vault_media directory.")
        }
        val voiceDir = File(filesDir, USER_VOICE_DIR_NAME).canonicalFile
        val sourceFile = File(voiceDir, cleanName).canonicalFile
        if (sourceFile.parentFile != voiceDir) {
            throw VaultException(ERR_INVALID_ARGUMENT, "Voice source escapes user_voice directory.")
        }
        if (!sourceFile.isFile) {
            // 兼容火漆信封直入暗室：优先匹配 vv_<cleanName>.voice.wyvm，次选按修改时间倒序匹配批次隔离的 vv_env_<batch>_<cleanName>.voice.wyvm
            val directPreEncrypted = File(vaultDir, resolveVaultVoiceFileName(cleanName)).canonicalFile
            val preEncryptedFile: File? = when {
                directPreEncrypted.parentFile == vaultDir.canonicalFile && directPreEncrypted.isFile -> directPreEncrypted
                else -> {
                    val suffix = "_${cleanName}.voice.wyvm"
                    vaultDir.listFiles()
                        ?.asSequence()
                        ?.filter { f -> f.isFile && f.name.startsWith("vv_env_") && f.name.endsWith(suffix) }
                        ?.sortedByDescending { it.lastModified() }
                        ?.map { it.canonicalFile }
                        ?.firstOrNull { it.parentFile == vaultDir.canonicalFile }
                }
            }
            if (preEncryptedFile != null && preEncryptedFile.isFile) {
                if (preEncryptedFile != destFile) {
                    if (deleteSource) {
                        atomicRename(preEncryptedFile, destFile)
                    } else {
                        // deleteSource=false（如信封多图共用语音）采用原子复制，保留源文件待批次尾统一清理
                        val tmpCopy = File(vaultDir, "${destFile.name}.tmp.${UUID.randomUUID()}")
                        var copied = false
                        try {
                            FileInputStream(preEncryptedFile).use { input ->
                                FileOutputStream(tmpCopy).use { output ->
                                    val buf = ByteArray(16 * 1024)
                                    while (true) {
                                        val n = input.read(buf)
                                        if (n <= 0) break
                                        output.write(buf, 0, n)
                                    }
                                    output.flush()
                                    output.fd.sync()
                                }
                            }
                            atomicRename(tmpCopy, destFile)
                            copied = true
                        } finally {
                            if (!copied) tmpCopy.delete()
                        }
                    }
                }
                return vaultVoiceName
            }
            if (destFile.isFile) {
                return vaultVoiceName
            }
            throw VaultException(ERR_FILE_NOT_FOUND, "Public voice file does not exist.")
        }
        if (!isValidM4aVoiceFile(sourceFile)) {
            throw VaultException(ErrorClassifier.CODE_UNSUPPORTED_AUDIO, "Invalid or oversized M4A voice file.")
        }
        encryptFileToWyvm(
            sourceFile = sourceFile,
            destFile = destFile,
            dek = dek,
            chunkSize = WYVM_DEFAULT_CHUNK_SIZE,
            atomicRename = atomicRename,
        )
        if (deleteSource) {
            secureDeletePlainFile(sourceFile)
        }
        return vaultVoiceName
    }

    /**
     * 将暗室语音密文解密还原回公开 `filesDir/user_voice/<voiceFileName>`，默认同步删除原暗室密文。
     */
    fun decryptVoiceFromVaultToPublic(
        filesDir: File,
        mode: VaultMode,
        dek: ByteArray,
        vaultId: String,
        voiceFileName: String,
        deleteVaultFile: Boolean = true,
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
    ): File {
        if (mode == VaultMode.NONE) {
            throw VaultException(ERR_VAULT_LOCKED, "Vault is locked.")
        }
        val cleanName = voiceFileName.trim()
        if (!isValidPublicVoiceFileName(cleanName)) {
            throw VaultException(ERR_INVALID_ARGUMENT, "Invalid target voiceFileName.")
        }
        val vaultVoiceName = resolveVaultVoiceFileName(vaultId)
        val vaultDir = File(File(filesDir, "vault_media"), mode.wireValue).canonicalFile
        val sourceWyvm = File(vaultDir, vaultVoiceName).canonicalFile
        if (sourceWyvm.parentFile != vaultDir || !sourceWyvm.isFile) {
            throw VaultException(ERR_FILE_NOT_FOUND, "Vault voice ciphertext not found.")
        }
        val voiceDir = File(filesDir, USER_VOICE_DIR_NAME).apply { mkdirs() }.canonicalFile
        val destFile = File(voiceDir, cleanName).canonicalFile
        if (destFile.parentFile != voiceDir) {
            throw VaultException(ERR_INVALID_ARGUMENT, "Target voice file escapes user_voice directory.")
        }
        try {
            decryptWyvmToFile(
                sourceWyvmFile = sourceWyvm,
                destFile = destFile,
                dek = dek,
                atomicRename = atomicRename,
            )
        } catch (error: AEADBadTagException) {
            throw VaultException(ERR_CORRUPT_VAULT, "Vault voice authentication failed.", cause = error)
        }
        if (deleteVaultFile) {
            sourceWyvm.delete()
        }
        return destFile
    }

    /**
     * 受控临时解密暗室语音至 `cacheDir/vault_voice_tmp/` 供播放器瞬态播放，
     * 必须在停播、锁暗室或退后台时由 [purgeVaultVoiceTemp] 立即彻底抹除。
     */
    fun decryptVoiceToTempForPlayback(
        filesDir: File,
        mode: VaultMode,
        dek: ByteArray,
        vaultId: String,
        cacheDir: File,
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
    ): File {
        if (mode == VaultMode.NONE) {
            throw VaultException(ERR_VAULT_LOCKED, "Vault is locked.")
        }
        val vaultVoiceName = resolveVaultVoiceFileName(vaultId)
        val vaultDir = File(File(filesDir, "vault_media"), mode.wireValue).canonicalFile
        val sourceWyvm = File(vaultDir, vaultVoiceName).canonicalFile
        if (sourceWyvm.parentFile != vaultDir || !sourceWyvm.isFile) {
            throw VaultException(ERR_FILE_NOT_FOUND, "Vault voice ciphertext not found.")
        }
        val tempDir = File(cacheDir, VAULT_VOICE_TEMP_DIR_NAME).apply { mkdirs() }.canonicalFile
        val tempFile = File(tempDir, "play_${UUID.randomUUID().toString().replace("-", "")}.m4a")
        try {
            decryptWyvmToFile(
                sourceWyvmFile = sourceWyvm,
                destFile = tempFile,
                dek = dek,
                atomicRename = atomicRename,
            )
        } catch (error: AEADBadTagException) {
            secureDeletePlainFile(tempFile)
            throw VaultException(ERR_CORRUPT_VAULT, "Vault voice authentication failed.", cause = error)
        }
        return tempFile
    }

    /** 彻底覆写并清除 `cacheDir/vault_voice_tmp/` 下的全部临时明文语音文件与目录。 */
    fun purgeVaultVoiceTemp(cacheDir: File): Int {
        val tempDir = File(cacheDir, VAULT_VOICE_TEMP_DIR_NAME)
        if (!tempDir.exists()) return 0
        var deleted = 0
        tempDir.listFiles()?.forEach { child ->
            if (child.isFile) {
                if (secureDeletePlainFile(child)) deleted++
            } else if (child.isDirectory) {
                child.walkBottomUp().forEach { sub ->
                    if (sub.isFile) {
                        if (secureDeletePlainFile(sub)) deleted++
                    } else {
                        sub.delete()
                    }
                }
            }
        }
        tempDir.delete()
        return deleted
    }

    /** 删除指定 `vaultId` 对应的暗室语音密文文件。 */
    fun deleteVaultVoice(filesDir: File, mode: VaultMode, vaultId: String): Boolean {
        if (mode == VaultMode.NONE) {
            throw VaultException(ERR_VAULT_LOCKED, "Vault is locked.")
        }
        val vaultVoiceName = resolveVaultVoiceFileName(vaultId)
        val vaultDir = File(File(filesDir, "vault_media"), mode.wireValue).canonicalFile
        val target = File(vaultDir, vaultVoiceName).canonicalFile
        if (target.parentFile != vaultDir || !target.isFile) return false
        return target.delete()
    }

    fun isAllowedRestoreTargetDir(targetDir: String?): Boolean =
        targetDir != null && targetDir in ALLOWED_RESTORE_DIRS

    /**
     * 严格校验待加密入暗室的明文源文件路径（P0-3 防御）：
     * 仅允许 `filesDir/user_photos/<safeFileName>`、`filesDir/user_audio/<safeFileName>` 或
     * `filesDir/user_voice/<validVoiceFileName>` 单层合法文件，
     * 彻底阻断任何跨分舱（如 `decoy` 读删 `vault_media/primary/<file>`）、状态文件或 `cacheDir` 越权访问。
     */
    fun isAllowedEncryptSourceFile(sourceFile: File, filesDir: File): Boolean {
        if (!sourceFile.isFile) return false
        return try {
            val canonFile = sourceFile.canonicalFile
            val parentCanon = canonFile.parentFile?.canonicalPath ?: return false
            val photosCanon = File(filesDir, "user_photos").canonicalPath
            val audioCanon = File(filesDir, "user_audio").canonicalPath
            val voiceCanon = File(filesDir, USER_VOICE_DIR_NAME).canonicalPath
            when (parentCanon) {
                photosCanon, audioCanon -> isSafeVaultFileName(canonFile.name)
                voiceCanon -> isValidPublicVoiceFileName(canonFile.name)
                else -> false
            }
        } catch (_: IOException) {
            false
        }
    }

    /**
     * 按源图 64 位小写 SHA-256 同步清除旧 `cacheDir/thumb_cache/${sha16}_*.webp` 与
     * 新 `cacheDir/thumb_pyramid_v11/${sha64}_<256|720>.webp`（含 `.tmp`）明文缩略图（P0-N04 防御），
     * 防止照片移入暗室后明文缩略图残留在磁盘缓存目录。
     */
    fun evictThumbnailsForSha256(cacheDir: File, sha256: String): Int {
        val normalized = sha256.trim().lowercase()
        if (normalized.length < 16) return 0
        var deleted = 0
        val thumbDir = File(cacheDir, "thumb_cache")
        if (thumbDir.isDirectory) {
            val prefix = "${normalized.substring(0, 16)}_"
            thumbDir.listFiles()?.forEach { candidate ->
                if (candidate.isFile && candidate.name.startsWith(prefix)) {
                    if (candidate.delete()) {
                        deleted++
                    }
                }
            }
        }
        val pyramidDir = File(cacheDir, "thumb_pyramid_v11")
        if (pyramidDir.isDirectory) {
            val fullPrefix = "${normalized}_"
            pyramidDir.listFiles()?.forEach { candidate ->
                if (candidate.isFile && candidate.name.startsWith(fullPrefix)) {
                    if (candidate.delete()) {
                        deleted++
                    }
                }
            }
        }
        return deleted
    }

    fun sanitizeRestoreExtension(rawExt: String?, targetDir: String): String =
        VaultCryptoPrimitives.sanitizeRestoreExtension(rawExt, targetDir)

    fun computeCooldownDurationMs(failedAttempts: Int): Long =
        VaultCryptoPrimitives.computeCooldownDurationMs(failedAttempts)

    fun remainingLockoutMs(header: VaultHeaderData, nowMs: Long): Long =
        VaultCryptoPrimitives.computeRemainingLockoutMs(header.lockoutUntilMs, header.lastAttemptAtMs, nowMs)

    fun cooldownDetails(failedAttempts: Int, remainingMs: Long): Map<String, Any> =
        VaultCryptoPrimitives.buildCooldownDetails(failedAttempts, remainingMs)

    fun derivePinKek(pin: String, salt: ByteArray, iterations: Int = PBKDF2_ITERATIONS): ByteArray =
        VaultCryptoPrimitives.derivePinKek(pin, salt, iterations)

    fun wrapDekWithPin(
        dek: ByteArray,
        pin: String,
        modeLabel: String,
        iterations: Int = PBKDF2_ITERATIONS,
    ): WrappedKeyBlob {
        require(dek.size == DEK_SIZE_BYTES) { "DEK must be $DEK_SIZE_BYTES bytes" }
        val salt = randomBytes(SALT_SIZE_BYTES)
        val iv = randomBytes(GCM_NONCE_BYTES)
        val kek = derivePinKek(pin, salt, iterations)
        try {
            val wrapped = VaultCryptoPrimitives.aesGcmEncrypt(
                key = kek,
                iv = iv,
                plaintext = dek,
                aad = "WYVH:v$HEADER_VERSION:$modeLabel".toByteArray(StandardCharsets.UTF_8),
            )
            return WrappedKeyBlob(
                saltBase64 = encodeBase64(salt),
                ivBase64 = encodeBase64(iv),
                wrappedBase64 = encodeBase64(wrapped),
            )
        } finally {
            VaultCryptoPrimitives.zeroize(kek)
        }
    }

    fun unwrapDekWithPin(
        blob: WrappedKeyBlob,
        pin: String,
        modeLabel: String,
        iterations: Int,
    ): ByteArray? {
        val salt = decodeBase64(blob.saltBase64)
        val iv = decodeBase64(blob.ivBase64)
        val wrapped = decodeBase64(blob.wrappedBase64)
        if (salt.isEmpty() || iv.size != GCM_NONCE_BYTES || wrapped.size < DEK_SIZE_BYTES + GCM_TAG_BYTES) {
            throw VaultException(ERR_CORRUPT_VAULT, "Malformed wrapped key blob")
        }
        val kek = derivePinKek(pin, salt, iterations)
        return try {
            val plain = VaultCryptoPrimitives.aesGcmDecrypt(
                key = kek,
                iv = iv,
                ciphertext = wrapped,
                aad = "WYVH:v$HEADER_VERSION:$modeLabel".toByteArray(StandardCharsets.UTF_8),
            )
            if (plain.size != DEK_SIZE_BYTES) {
                VaultCryptoPrimitives.zeroize(plain)
                throw VaultException(ERR_CORRUPT_VAULT, "Unexpected DEK size")
            }
            plain
        } catch (_: AEADBadTagException) {
            null
        } finally {
            VaultCryptoPrimitives.zeroize(kek)
        }
    }

    /** 使用主 DEK 单向封装伪装 DEK（仅主模式改密时可解回原伪装 DEK，伪装 DEK 永远无法反推主 DEK）。 */
    fun wrapDecoyDekWithPrimary(decoyDek: ByteArray, primaryDek: ByteArray): BioWrappedKeyBlob {
        require(decoyDek.size == DEK_SIZE_BYTES && primaryDek.size == DEK_SIZE_BYTES) {
            "DEK must be $DEK_SIZE_BYTES bytes"
        }
        val iv = randomBytes(GCM_NONCE_BYTES)
        val wrapped = VaultCryptoPrimitives.aesGcmEncrypt(
            key = primaryDek,
            iv = iv,
            plaintext = decoyDek,
            aad = "WYVH:v$HEADER_VERSION:decoy_by_primary".toByteArray(StandardCharsets.UTF_8),
        )
        return BioWrappedKeyBlob(
            ivBase64 = encodeBase64(iv),
            wrappedBase64 = encodeBase64(wrapped),
        )
    }

    /** 使用主 DEK 解封已保存的伪装 DEK 备份。 */
    fun unwrapDecoyDekWithPrimary(blob: BioWrappedKeyBlob, primaryDek: ByteArray): ByteArray? {
        require(primaryDek.size == DEK_SIZE_BYTES) { "Primary DEK must be $DEK_SIZE_BYTES bytes" }
        val iv = decodeBase64(blob.ivBase64)
        val wrapped = decodeBase64(blob.wrappedBase64)
        if (iv.size != GCM_NONCE_BYTES || wrapped.size < DEK_SIZE_BYTES + GCM_TAG_BYTES) {
            return null
        }
        return try {
            val plain = VaultCryptoPrimitives.aesGcmDecrypt(
                key = primaryDek,
                iv = iv,
                ciphertext = wrapped,
                aad = "WYVH:v$HEADER_VERSION:decoy_by_primary".toByteArray(StandardCharsets.UTF_8),
            )
            if (plain.size != DEK_SIZE_BYTES) {
                VaultCryptoPrimitives.zeroize(plain)
                null
            } else {
                plain
            }
        } catch (_: AEADBadTagException) {
            null
        }
    }

    fun buildHeaderMacPayload(header: VaultHeaderData): ByteArray {
        val canonical = buildString {
            append("WYVH_MAC|v=").append(header.version)
            append("|iter=").append(header.iterations)
            append("|p=").append(header.primary.saltBase64).append(':').append(header.primary.ivBase64).append(':').append(header.primary.wrappedBase64)
            append("|d=").append(header.decoy?.let { "${it.saltBase64}:${it.ivBase64}:${it.wrappedBase64}" } ?: "")
            append("|b=").append(header.biometric?.let { "${it.ivBase64}:${it.wrappedBase64}" } ?: "")
            append("|dp=").append(header.decoyWrappedByPrimary?.let { "${it.ivBase64}:${it.wrappedBase64}" } ?: "")
            append("|f=").append(header.failedAttempts)
            append("|l=").append(header.lockoutUntilMs)
            append("|t=").append(header.lastAttemptAtMs)
            append("|k=").append(header.macKeyId)
        }
        return canonical.toByteArray(StandardCharsets.UTF_8)
    }

    fun signHeader(header: VaultHeaderData, signer: VaultIntegritySigner): VaultHeaderData {
        val withKeyId = header.copy(macKeyId = signer.keyId)
        val mac = signer.computeMac(buildHeaderMacPayload(withKeyId))
        return withKeyId.copy(integrityMacBase64 = encodeBase64(mac))
    }

    /**
     * 校验 `vault_header.json` 防篡改 HMAC（P1-2 加固）：
     * 默认严格要求 `header.macKeyId == signer.keyId`，彻底封堵篡改 `macKeyId` 绕过冷却的攻击；
     * 仅在显式允许一次性跨设备备份迁移（`allowCrossDeviceMigration == true`）时放行异机 `macKeyId`。
     */
    fun verifyHeaderIntegrity(
        header: VaultHeaderData,
        signer: VaultIntegritySigner,
        allowCrossDeviceMigration: Boolean = false,
    ): Boolean {
        if (header.macKeyId != signer.keyId) {
            return allowCrossDeviceMigration
        }
        if (header.integrityMacBase64.isBlank()) return false
        val actual = try {
            decodeBase64(header.integrityMacBase64)
        } catch (_: VaultException) {
            return false
        }
        val expected = signer.computeMac(buildHeaderMacPayload(header))
        return MessageDigest.isEqual(actual, expected)
    }

    fun serializeHeader(header: VaultHeaderData): String {
        val root = JSONObject()
        root.put("version", header.version)
        root.put("kdf", PBKDF2_ALGORITHM)
        root.put("iterations", header.iterations)
        root.put(
            "primary",
            JSONObject()
                .put("saltBase64", header.primary.saltBase64)
                .put("ivBase64", header.primary.ivBase64)
                .put("wrappedBase64", header.primary.wrappedBase64),
        )
        if (header.decoy != null) {
            root.put(
                "decoy",
                JSONObject()
                    .put("saltBase64", header.decoy.saltBase64)
                    .put("ivBase64", header.decoy.ivBase64)
                    .put("wrappedBase64", header.decoy.wrappedBase64),
            )
        }
        if (header.biometric != null) {
            root.put(
                "biometric",
                JSONObject()
                    .put("ivBase64", header.biometric.ivBase64)
                    .put("wrappedBase64", header.biometric.wrappedBase64),
            )
        }
        if (header.decoyWrappedByPrimary != null) {
            root.put(
                "decoyWrappedByPrimary",
                JSONObject()
                    .put("ivBase64", header.decoyWrappedByPrimary.ivBase64)
                    .put("wrappedBase64", header.decoyWrappedByPrimary.wrappedBase64),
            )
        }
        root.put(
            "security",
            JSONObject()
                .put("failedAttempts", header.failedAttempts)
                .put("lockoutUntilMs", header.lockoutUntilMs)
                .put("lastAttemptAtMs", header.lastAttemptAtMs)
                .put("macKeyId", header.macKeyId)
                .put("integrityMacBase64", header.integrityMacBase64),
        )
        return root.toString()
    }

    fun parseHeader(rawJson: String): VaultHeaderData {
        val root = try {
            JSONObject(rawJson)
        } catch (error: Exception) {
            throw VaultException(ERR_CORRUPT_VAULT, "Invalid vault header JSON", cause = error)
        }
        val version = root.optInt("version", -1)
        if (version != HEADER_VERSION) {
            throw VaultException(ERR_CORRUPT_VAULT, "Unsupported vault header version: $version")
        }
        val iterations = root.optInt("iterations", PBKDF2_ITERATIONS)
        if (iterations < 10_000 || iterations > 2_000_000) {
            throw VaultException(ERR_CORRUPT_VAULT, "Invalid PBKDF2 iteration count: $iterations")
        }
        val primaryObj = root.optJSONObject("primary")
            ?: throw VaultException(ERR_CORRUPT_VAULT, "Missing primary key block")
        val primary = parseWrappedBlob(primaryObj)
        val decoy = root.optJSONObject("decoy")?.let { parseWrappedBlob(it) }
        val bio = root.optJSONObject("biometric")?.let { obj ->
            val iv = obj.optString("ivBase64", "")
            val wrapped = obj.optString("wrappedBase64", "")
            if (iv.isBlank() || wrapped.isBlank()) null else BioWrappedKeyBlob(iv, wrapped)
        }
        val decoyByPrimary = root.optJSONObject("decoyWrappedByPrimary")?.let { obj ->
            val iv = obj.optString("ivBase64", "")
            val wrapped = obj.optString("wrappedBase64", "")
            if (iv.isBlank() || wrapped.isBlank()) null else BioWrappedKeyBlob(iv, wrapped)
        }
        val secObj = root.optJSONObject("security")
        return VaultHeaderData(
            version = version,
            iterations = iterations,
            primary = primary,
            decoy = decoy,
            biometric = bio,
            decoyWrappedByPrimary = decoyByPrimary,
            failedAttempts = secObj?.optInt("failedAttempts", 0)?.coerceAtLeast(0) ?: 0,
            lockoutUntilMs = secObj?.optLong("lockoutUntilMs", 0L)?.coerceAtLeast(0L) ?: 0L,
            lastAttemptAtMs = secObj?.optLong("lastAttemptAtMs", 0L)?.coerceAtLeast(0L) ?: 0L,
            macKeyId = secObj?.optString("macKeyId", "").orEmpty(),
            integrityMacBase64 = secObj?.optString("integrityMacBase64", "").orEmpty(),
        )
    }

    private fun parseWrappedBlob(obj: JSONObject): WrappedKeyBlob {
        val salt = obj.optString("saltBase64", "")
        val iv = obj.optString("ivBase64", "")
        val wrapped = obj.optString("wrappedBase64", "")
        if (salt.isBlank() || iv.isBlank() || wrapped.isBlank()) {
            throw VaultException(ERR_CORRUPT_VAULT, "Incomplete wrapped key block")
        }
        return WrappedKeyBlob(saltBase64 = salt, ivBase64 = iv, wrappedBase64 = wrapped)
    }

    /**
     * 创建新的暗室 Header（返回 Header、明文主 DEK 与可选明文伪装 DEK；调用方负责使用完毕后清零不需要的 DEK）。
     */
    fun createInitialHeader(
        primaryPin: String,
        decoyPin: String?,
        signer: VaultIntegritySigner,
        nowMs: Long,
        iterations: Int = PBKDF2_ITERATIONS,
    ): Pair<VaultHeaderData, ByteArray> {
        validatePinPair(primaryPin, decoyPin)
        val primaryDek = randomBytes(DEK_SIZE_BYTES)
        val decoyDek = if (!decoyPin.isNullOrEmpty()) randomBytes(DEK_SIZE_BYTES) else null
        try {
            val primaryBlob = wrapDekWithPin(primaryDek, primaryPin, "primary", iterations)
            val decoyBlob = if (decoyDek != null && !decoyPin.isNullOrEmpty()) {
                wrapDekWithPin(decoyDek, decoyPin, "decoy", iterations)
            } else {
                null
            }
            val decoyByPrimary = if (decoyDek != null) {
                wrapDecoyDekWithPrimary(decoyDek, primaryDek)
            } else {
                null
            }
            val unsigned = VaultHeaderData(
                version = HEADER_VERSION,
                iterations = iterations,
                primary = primaryBlob,
                decoy = decoyBlob,
                biometric = null,
                decoyWrappedByPrimary = decoyByPrimary,
                failedAttempts = 0,
                lockoutUntilMs = 0L,
                lastAttemptAtMs = nowMs,
                macKeyId = signer.keyId,
                integrityMacBase64 = "",
            )
            return signHeader(unsigned, signer) to primaryDek
        } catch (error: Throwable) {
            Arrays.fill(primaryDek, 0.toByte())
            throw error
        } finally {
            decoyDek?.let { Arrays.fill(it, 0.toByte()) }
        }
    }

    /**
     * 生物识别解锁前置安全门禁（P1-3 加固）：强制验签防篡改 MAC 并拦截冷却期，防生物识别绕过冷却。
     */
    fun checkBiometricUnlockPreconditions(
        header: VaultHeaderData,
        signer: VaultIntegritySigner,
        nowMs: Long,
        allowCrossDeviceMigration: Boolean = false,
        onHeaderUpdated: (VaultHeaderData) -> Unit,
    ) {
        if (!verifyHeaderIntegrity(header, signer, allowCrossDeviceMigration)) {
            val penalizedAttempts = maxOf(header.failedAttempts + 1, 7)
            val penalized = signHeader(
                header.copy(
                    failedAttempts = penalizedAttempts,
                    lockoutUntilMs = nowMs + COOLDOWN_7_PLUS_ATTEMPTS_MS,
                    lastAttemptAtMs = nowMs,
                ),
                signer,
            )
            onHeaderUpdated(penalized)
            throw VaultException(
                ERR_VAULT_LOCKED_COOLDOWN,
                "Vault security metadata tampered; cooldown enforced.",
                details = cooldownDetails(penalizedAttempts, COOLDOWN_7_PLUS_ATTEMPTS_MS),
            )
        }
        val remainingMs = remainingLockoutMs(header, nowMs)
        if (remainingMs > 0L) {
            throw VaultException(
                ERR_VAULT_LOCKED_COOLDOWN,
                "Vault is in cooldown after too many failed attempts.",
                details = cooldownDetails(header.failedAttempts, remainingMs),
            )
        }
    }

    /**
     * 校验防篡改计数、冷却期与双密码（主/伪装），更新失败计数或成功清零。
     * 回调 `onHeaderUpdated` 负责持久化最新 Header（即使密码错误也必须持久化计数与冷却截止时间）。
     */
    fun verifyPinAndUnlock(
        header: VaultHeaderData,
        pin: String,
        signer: VaultIntegritySigner,
        nowMs: Long,
        allowCrossDeviceMigration: Boolean = false,
        allowDecoy: Boolean = true,
        onHeaderUpdated: (VaultHeaderData) -> Unit,
    ): VaultPinUnlockResult {
        val effectiveHeader = header

        // 1. 校验防篡改 MAC：若本机文件被恶意改小错误次数、冷却时间或篡改 macKeyId，立即强制触发最高冷却惩罚。
        if (!verifyHeaderIntegrity(effectiveHeader, signer, allowCrossDeviceMigration)) {
            val penalizedAttempts = maxOf(effectiveHeader.failedAttempts + 1, 7)
            val penalizedUntil = nowMs + COOLDOWN_7_PLUS_ATTEMPTS_MS
            val penalized = signHeader(
                effectiveHeader.copy(
                    failedAttempts = penalizedAttempts,
                    lockoutUntilMs = penalizedUntil,
                    lastAttemptAtMs = nowMs,
                ),
                signer,
            )
            onHeaderUpdated(penalized)
            throw VaultException(
                ERR_VAULT_LOCKED_COOLDOWN,
                "Vault security metadata tampered; cooldown enforced.",
                details = cooldownDetails(penalizedAttempts, COOLDOWN_7_PLUS_ATTEMPTS_MS),
            )
        }

        // 2. 冷却期拦截（不执行 PBKDF2，避免耗时与侧信道）。
        val remainingMs = remainingLockoutMs(effectiveHeader, nowMs)
        if (remainingMs > 0L) {
            throw VaultException(
                ERR_VAULT_LOCKED_COOLDOWN,
                "Vault is in cooldown after too many failed attempts.",
                details = cooldownDetails(effectiveHeader.failedAttempts, remainingMs),
            )
        }

        // 3. 校验格式，非法格式同样不绕过失败计数（或先行验证）。
        validatePinFormat(pin)

        // 4. 依次尝试主密码与伪装密码。
        val primaryDek = unwrapDekWithPin(effectiveHeader.primary, pin, "primary", effectiveHeader.iterations)
        if (primaryDek != null) {
            val resetBiometric = if (effectiveHeader.macKeyId != signer.keyId) null else effectiveHeader.biometric
            val cleared = signHeader(
                effectiveHeader.copy(
                    biometric = resetBiometric,
                    failedAttempts = 0,
                    lockoutUntilMs = 0L,
                    lastAttemptAtMs = nowMs,
                ),
                signer,
            )
            onHeaderUpdated(cleared)
            return VaultPinUnlockResult(VaultMode.PRIMARY, primaryDek, cleared)
        }

        val decoyBlob = if (allowDecoy) effectiveHeader.decoy else null
        if (decoyBlob != null) {
            val decoyDek = unwrapDekWithPin(decoyBlob, pin, "decoy", effectiveHeader.iterations)
            if (decoyDek != null) {
                val resetBiometric = if (effectiveHeader.macKeyId != signer.keyId) null else effectiveHeader.biometric
                val cleared = signHeader(
                    effectiveHeader.copy(
                        biometric = resetBiometric,
                        failedAttempts = 0,
                        lockoutUntilMs = 0L,
                        lastAttemptAtMs = nowMs,
                    ),
                    signer,
                )
                onHeaderUpdated(cleared)
                return VaultPinUnlockResult(VaultMode.DECOY, decoyDek, cleared)
            }
        }

        // 5. 密码错误：累加失败次数并根据 5/6/7+ 阶梯计算冷却时间并持久化。
        val nextAttempts = effectiveHeader.failedAttempts + 1
        val cooldownMs = computeCooldownDurationMs(nextAttempts)
        val nextLockoutUntil = if (cooldownMs > 0L) nowMs + cooldownMs else 0L
        val failedHeader = signHeader(
            effectiveHeader.copy(
                failedAttempts = nextAttempts,
                lockoutUntilMs = nextLockoutUntil,
                lastAttemptAtMs = nowMs,
            ),
            signer,
        )
        onHeaderUpdated(failedHeader)
        throw VaultException(
            ERR_WRONG_PIN,
            "Incorrect vault PIN.",
            details = cooldownDetails(nextAttempts, cooldownMs),
        )
    }

    /**
     * 修改主密码/伪装密码：仅重封 DEK，不重加密媒体文件。
     * - 通过 `decoyWrappedByPrimary` 保护既有伪装空间 DEK，修改/重设伪装密码时绝不让旧伪装密文变砖（P1-6）；
     * - 支持显式 `decoyAction`: `"keep"`（保留既有伪装密码）、`"set"` / `"update"`（设置/更新伪装密码）、`"clear"`（清除伪装密码）；
     *   未显式传入 `decoyAction` 时：有非空 `newDecoyPin` 视作 `"set"`，否则默认 `"keep"` 绝不静默抹除伪装密码；
     * - 仅允许主密码校验，伪装密码无法改写主密码。
     */
    fun changePins(
        header: VaultHeaderData,
        currentPrimaryPin: String,
        newPrimaryPin: String,
        newDecoyPin: String?,
        existingDecoyDek: ByteArray?,
        signer: VaultIntegritySigner,
        nowMs: Long,
        allowCrossDeviceMigration: Boolean = false,
        decoyAction: String? = null,
        onHeaderUpdated: (VaultHeaderData) -> Unit,
    ): Pair<VaultHeaderData, ByteArray> {
        if (!verifyHeaderIntegrity(header, signer, allowCrossDeviceMigration)) {
            val penalizedAttempts = maxOf(header.failedAttempts + 1, 7)
            val penalized = signHeader(
                header.copy(
                    failedAttempts = penalizedAttempts,
                    lockoutUntilMs = nowMs + COOLDOWN_7_PLUS_ATTEMPTS_MS,
                    lastAttemptAtMs = nowMs,
                ),
                signer,
            )
            onHeaderUpdated(penalized)
            throw VaultException(
                ERR_VAULT_LOCKED_COOLDOWN,
                "Vault security metadata tampered; cooldown enforced.",
                details = cooldownDetails(penalizedAttempts, COOLDOWN_7_PLUS_ATTEMPTS_MS),
            )
        }
        val remainingMs = remainingLockoutMs(header, nowMs)
        if (remainingMs > 0L) {
            throw VaultException(
                ERR_VAULT_LOCKED_COOLDOWN,
                "Vault is in cooldown.",
                details = cooldownDetails(header.failedAttempts, remainingMs),
            )
        }

        val normalizedAction = when (decoyAction?.trim()?.lowercase()) {
            null, "" -> if (!newDecoyPin.isNullOrEmpty()) "set" else "keep"
            "keep" -> "keep"
            "clear" -> "clear"
            "set", "update" -> "set"
            else -> throw VaultException(ERR_INVALID_ARGUMENT, "Unsupported decoyAction: $decoyAction")
        }

        validatePinFormat(currentPrimaryPin)
        when (normalizedAction) {
            "set" -> {
                if (newDecoyPin.isNullOrEmpty()) {
                    throw VaultException(ERR_INVALID_PIN, "Decoy PIN is required when decoyAction=set.")
                }
                validatePinPair(newPrimaryPin, newDecoyPin)
            }
            "keep", "clear" -> validatePinFormat(newPrimaryPin)
        }

        val primaryDek = unwrapDekWithPin(header.primary, currentPrimaryPin, "primary", header.iterations)
        if (primaryDek == null) {
            val nextAttempts = header.failedAttempts + 1
            val cooldownMs = computeCooldownDurationMs(nextAttempts)
            val nextLockoutUntil = if (cooldownMs > 0L) nowMs + cooldownMs else 0L
            val failed = signHeader(
                header.copy(
                    failedAttempts = nextAttempts,
                    lockoutUntilMs = nextLockoutUntil,
                    lastAttemptAtMs = nowMs,
                ),
                signer,
            )
            onHeaderUpdated(failed)
            throw VaultException(
                ERR_WRONG_PIN,
                "Current PIN is incorrect.",
                details = cooldownDetails(nextAttempts, cooldownMs),
            )
        }

        var recoveredDecoyDek: ByteArray? = null
        var tempDecoyDek: ByteArray? = null
        try {
            // 保留伪装密码时校验新主密码不与现存伪装密码碰撞（主密码已验真，不构成未授权预言机）
            if (normalizedAction == "keep" && header.decoy != null) {
                val decoyCollision = unwrapDekWithPin(header.decoy, newPrimaryPin, "decoy", header.iterations)
                if (decoyCollision != null) {
                    Arrays.fill(decoyCollision, 0.toByte())
                    throw VaultException(ERR_SAME_PIN_NOT_ALLOWED, "Primary PIN and decoy PIN must not be identical.")
                }
            }

            val newPrimaryBlob = wrapDekWithPin(primaryDek, newPrimaryPin, "primary", header.iterations)
            var nextDecoyWrappedByPrimary = header.decoyWrappedByPrimary
            val newDecoyBlob = when (normalizedAction) {
                "keep" -> header.decoy
                "clear" -> null
                "set" -> {
                    val targetDecoyDek = when {
                        header.decoyWrappedByPrimary != null -> {
                            unwrapDecoyDekWithPrimary(header.decoyWrappedByPrimary, primaryDek)?.also {
                                recoveredDecoyDek = it
                            } ?: if (existingDecoyDek != null && existingDecoyDek.size == DEK_SIZE_BYTES) {
                                existingDecoyDek
                            } else {
                                randomBytes(DEK_SIZE_BYTES).also { tempDecoyDek = it }
                            }
                        }
                        existingDecoyDek != null && existingDecoyDek.size == DEK_SIZE_BYTES -> existingDecoyDek
                        else -> randomBytes(DEK_SIZE_BYTES).also { tempDecoyDek = it }
                    }
                    nextDecoyWrappedByPrimary = wrapDecoyDekWithPrimary(targetDecoyDek, primaryDek)
                    wrapDekWithPin(targetDecoyDek, newDecoyPin!!, "decoy", header.iterations)
                }
                else -> null
            }
            val updated = signHeader(
                header.copy(
                    primary = newPrimaryBlob,
                    decoy = newDecoyBlob,
                    decoyWrappedByPrimary = nextDecoyWrappedByPrimary,
                    failedAttempts = 0,
                    lockoutUntilMs = 0L,
                    lastAttemptAtMs = nowMs,
                ),
                signer,
            )
            onHeaderUpdated(updated)
            return updated to primaryDek
        } catch (error: Throwable) {
            Arrays.fill(primaryDek, 0.toByte())
            throw error
        } finally {
            recoveredDecoyDek?.let { Arrays.fill(it, 0.toByte()) }
            tempDecoyDek?.let { Arrays.fill(it, 0.toByte()) }
        }
    }

    /**
     * 伪装模式下修改当前密码（P1-1 无破绽双轨）：
     * 仅验证当前伪装密码并重封同一个原 `decoyDek`，绝不触碰主密码/主 DEK/生物识别，
     * 且新密码若碰撞主密码则返回泛化错误码不泄露双轨存在。
     */
    fun changeDecoyPinInDecoyMode(
        header: VaultHeaderData,
        currentDecoyPin: String,
        newDecoyPin: String,
        signer: VaultIntegritySigner,
        nowMs: Long,
        allowCrossDeviceMigration: Boolean = false,
        onHeaderUpdated: (VaultHeaderData) -> Unit,
    ): Pair<VaultHeaderData, ByteArray> {
        if (!verifyHeaderIntegrity(header, signer, allowCrossDeviceMigration)) {
            val penalizedAttempts = maxOf(header.failedAttempts + 1, 7)
            val penalized = signHeader(
                header.copy(
                    failedAttempts = penalizedAttempts,
                    lockoutUntilMs = nowMs + COOLDOWN_7_PLUS_ATTEMPTS_MS,
                    lastAttemptAtMs = nowMs,
                ),
                signer,
            )
            onHeaderUpdated(penalized)
            throw VaultException(
                ERR_VAULT_LOCKED_COOLDOWN,
                "Vault security metadata tampered; cooldown enforced.",
                details = cooldownDetails(penalizedAttempts, COOLDOWN_7_PLUS_ATTEMPTS_MS),
            )
        }
        val remainingMs = remainingLockoutMs(header, nowMs)
        if (remainingMs > 0L) {
            throw VaultException(
                ERR_VAULT_LOCKED_COOLDOWN,
                "Vault is in cooldown.",
                details = cooldownDetails(header.failedAttempts, remainingMs),
            )
        }
        validatePinFormat(currentDecoyPin)
        validatePinFormat(newDecoyPin)

        val decoyBlob = header.decoy
        val decoyDek = if (decoyBlob != null) {
            unwrapDekWithPin(decoyBlob, currentDecoyPin, "decoy", header.iterations)
        } else {
            null
        }
        if (decoyDek == null) {
            val nextAttempts = header.failedAttempts + 1
            val cooldownMs = computeCooldownDurationMs(nextAttempts)
            val nextLockoutUntil = if (cooldownMs > 0L) nowMs + cooldownMs else 0L
            val failed = signHeader(
                header.copy(
                    failedAttempts = nextAttempts,
                    lockoutUntilMs = nextLockoutUntil,
                    lastAttemptAtMs = nowMs,
                ),
                signer,
            )
            onHeaderUpdated(failed)
            throw VaultException(
                ERR_WRONG_PIN,
                "Current PIN is incorrect.",
                details = cooldownDetails(nextAttempts, cooldownMs),
            )
        }

        // P0-N15 修复：严禁在伪装改密路径探测 header.primary（否则构成无冷却主密码碰撞预言机）；
        // 伪装空间与主空间严格信息隔离，且 verifyPinAndUnlock 优先校验主密码，绝不暴露双轨存在。

        try {
            val newDecoyBlob = wrapDekWithPin(decoyDek, newDecoyPin, "decoy", header.iterations)
            val updated = signHeader(
                header.copy(
                    decoy = newDecoyBlob,
                    failedAttempts = 0,
                    lockoutUntilMs = 0L,
                    lastAttemptAtMs = nowMs,
                ),
                signer,
            )
            onHeaderUpdated(updated)
            return updated to decoyDek
        } catch (error: Throwable) {
            Arrays.fill(decoyDek, 0.toByte())
            throw error
        }
    }

    // =========================================================================
    // WYVS 加密状态文件（vault_state_<mode>.enc）
    // =========================================================================

    fun encryptVaultState(json: String, dek: ByteArray, mode: VaultMode): ByteArray {
        require(dek.size == DEK_SIZE_BYTES) { "DEK must be $DEK_SIZE_BYTES bytes" }
        require(mode != VaultMode.NONE) { "Vault mode must be unlocked" }
        val plain = json.toByteArray(StandardCharsets.UTF_8)
        val nonce = randomBytes(GCM_NONCE_BYTES)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(GCM_TAG_BITS, nonce))
        cipher.updateAAD("WYVS:v$WYVS_VERSION:${mode.wireValue}".toByteArray(StandardCharsets.UTF_8))
        val encrypted = cipher.doFinal(plain)
        Arrays.fill(plain, 0.toByte())

        val out = ByteBuffer.allocate(WYVS_HEADER_SIZE + encrypted.size).order(ByteOrder.BIG_ENDIAN)
        out.put(WYVS_MAGIC)
        out.putInt(WYVS_VERSION)
        out.put(nonce)
        out.put(encrypted)
        return out.array()
    }

    fun decryptVaultState(encryptedBytes: ByteArray, dek: ByteArray, mode: VaultMode): String {
        require(dek.size == DEK_SIZE_BYTES) { "DEK must be $DEK_SIZE_BYTES bytes" }
        require(mode != VaultMode.NONE) { "Vault mode must be unlocked" }
        if (encryptedBytes.size < WYVS_HEADER_SIZE + GCM_TAG_BYTES) {
            throw AEADBadTagException("Vault state file too short")
        }
        val buf = ByteBuffer.wrap(encryptedBytes).order(ByteOrder.BIG_ENDIAN)
        val magic = ByteArray(4)
        buf.get(magic)
        if (!Arrays.equals(magic, WYVS_MAGIC)) {
            throw AEADBadTagException("Invalid vault state magic")
        }
        val version = buf.int
        if (version != WYVS_VERSION) {
            throw AEADBadTagException("Unsupported vault state version: $version")
        }
        val nonce = ByteArray(GCM_NONCE_BYTES)
        buf.get(nonce)
        val cipherPayload = ByteArray(encryptedBytes.size - WYVS_HEADER_SIZE)
        buf.get(cipherPayload)

        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(GCM_TAG_BITS, nonce))
        cipher.updateAAD("WYVS:v$WYVS_VERSION:${mode.wireValue}".toByteArray(StandardCharsets.UTF_8))
        val plain = cipher.doFinal(cipherPayload)
        return try {
            String(plain, StandardCharsets.UTF_8)
        } finally {
            Arrays.fill(plain, 0.toByte())
        }
    }

    // =========================================================================
    // WYVM 64KB 分块 AES-256-GCM 媒体容器
    // =========================================================================

    fun encodeWyvmHeader(header: WyvmHeader): ByteArray {
        require(header.version == WYVM_VERSION) { "Unsupported WYVM version" }
        require(header.chunkSize in WYVM_MIN_CHUNK_SIZE..WYVM_MAX_CHUNK_SIZE) { "Invalid chunkSize" }
        require(header.plainSize >= 0L) { "Negative plainSize" }
        require(header.baseNonce.size == GCM_NONCE_BYTES) { "Invalid baseNonce length" }
        require(header.fileId.size == WYVM_FILE_ID_BYTES) { "Invalid fileId length" }

        val buf = ByteBuffer.allocate(WYVM_HEADER_SIZE).order(ByteOrder.BIG_ENDIAN)
        buf.put(WYVM_MAGIC)
        buf.putInt(header.version)
        buf.putInt(header.chunkSize)
        buf.putLong(header.plainSize)
        buf.put(header.baseNonce)
        buf.put(header.fileId)
        return buf.array()
    }

    fun parseWyvmHeader(bytes: ByteArray): WyvmHeader {
        if (bytes.size < WYVM_HEADER_SIZE) {
            throw AEADBadTagException("WYVM header truncated")
        }
        val buf = ByteBuffer.wrap(bytes, 0, WYVM_HEADER_SIZE).order(ByteOrder.BIG_ENDIAN)
        val magic = ByteArray(4)
        buf.get(magic)
        if (!Arrays.equals(magic, WYVM_MAGIC)) {
            throw AEADBadTagException("Invalid WYVM magic")
        }
        val version = buf.int
        if (version != WYVM_VERSION) {
            throw AEADBadTagException("Unsupported WYVM version: $version")
        }
        val chunkSize = buf.int
        if (chunkSize !in WYVM_MIN_CHUNK_SIZE..WYVM_MAX_CHUNK_SIZE) {
            throw AEADBadTagException("Invalid WYVM chunkSize: $chunkSize")
        }
        val plainSize = buf.long
        if (plainSize < 0L || plainSize > MAX_WYVM_PLAIN_SIZE) {
            throw AEADBadTagException("Invalid WYVM plainSize: $plainSize")
        }
        val chunkCount = expectedWyvmChunkCount(plainSize, chunkSize)
        if (chunkCount <= 0L || chunkCount > MAX_WYVM_CHUNK_COUNT) {
            throw AEADBadTagException("Invalid WYVM chunkCount: $chunkCount")
        }
        val baseNonce = ByteArray(GCM_NONCE_BYTES)
        buf.get(baseNonce)
        val fileId = ByteArray(WYVM_FILE_ID_BYTES)
        buf.get(fileId)
        return WyvmHeader(
            version = version,
            chunkSize = chunkSize,
            plainSize = plainSize,
            baseNonce = baseNonce,
            fileId = fileId,
        )
    }

    fun expectedWyvmChunkCount(plainSize: Long, chunkSize: Int): Long {
        if (plainSize <= 0L) return 1L
        return ((plainSize - 1L) / chunkSize.toLong()) + 1L
    }

    fun expectedWyvmEncryptedSize(plainSize: Long, chunkSize: Int): Long {
        val chunks = expectedWyvmChunkCount(plainSize, chunkSize)
        return WYVM_HEADER_SIZE.toLong() + plainSize + chunks * GCM_TAG_BYTES.toLong()
    }

    fun expectedChunkPlainLength(plainSize: Long, chunkSize: Int, chunkIndex: Int): Int {
        if (plainSize == 0L) {
            if (chunkIndex == 0) return 0
            throw EOFException("Invalid chunkIndex=$chunkIndex for empty WYVM")
        }
        val startOffset = chunkIndex.toLong() * chunkSize.toLong()
        if (startOffset < 0L || startOffset >= plainSize) {
            throw EOFException("Chunk index $chunkIndex out of range for plainSize=$plainSize")
        }
        return minOf(chunkSize.toLong(), plainSize - startOffset).toInt()
    }

    fun wyvmChunkFileOffset(chunkSize: Int, chunkIndex: Int): Long =
        WYVM_HEADER_SIZE.toLong() + chunkIndex.toLong() * (chunkSize.toLong() + GCM_TAG_BYTES.toLong())

    fun deriveChunkNonce(baseNonce: ByteArray, chunkIndex: Int): ByteArray {
        val nonce = baseNonce.copyOf()
        nonce[8] = (nonce[8].toInt() xor ((chunkIndex ushr 24) and 0xFF)).toByte()
        nonce[9] = (nonce[9].toInt() xor ((chunkIndex ushr 16) and 0xFF)).toByte()
        nonce[10] = (nonce[10].toInt() xor ((chunkIndex ushr 8) and 0xFF)).toByte()
        nonce[11] = (nonce[11].toInt() xor (chunkIndex and 0xFF)).toByte()
        return nonce
    }

    /**
     * 每块 AAD 严格绑定 `version(4B) || chunkSize(4B) || fileId(16B) || chunkIndex(4B) || plainLen(4B) || plainSize(8B)`，
     * 同时防块交换、跨文件替换、块长伪造以及 Header 任意字段篡改+截断。
     */
    fun buildWyvmChunkAad(
        version: Int,
        chunkSize: Int,
        fileId: ByteArray,
        chunkIndex: Int,
        plainLen: Int,
        plainSize: Long,
    ): ByteArray {
        val buf = ByteBuffer.allocate(4 + 4 + WYVM_FILE_ID_BYTES + 4 + 4 + 8).order(ByteOrder.BIG_ENDIAN)
        buf.putInt(version)
        buf.putInt(chunkSize)
        buf.put(fileId)
        buf.putInt(chunkIndex)
        buf.putInt(plainLen)
        buf.putLong(plainSize)
        return buf.array()
    }

    fun encryptWyvmChunk(
        dek: ByteArray,
        header: WyvmHeader,
        chunkIndex: Int,
        plainBytes: ByteArray,
        plainLen: Int,
    ): ByteArray {
        val nonce = deriveChunkNonce(header.baseNonce, chunkIndex)
        val aad = buildWyvmChunkAad(
            version = header.version,
            chunkSize = header.chunkSize,
            fileId = header.fileId,
            chunkIndex = chunkIndex,
            plainLen = plainLen,
            plainSize = header.plainSize,
        )
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(GCM_TAG_BITS, nonce))
        cipher.updateAAD(aad)
        return cipher.doFinal(plainBytes, 0, plainLen)
    }

    fun decryptWyvmChunk(
        dek: ByteArray,
        header: WyvmHeader,
        chunkIndex: Int,
        expectedPlainLen: Int,
        cipherWithTag: ByteArray,
    ): ByteArray {
        if (cipherWithTag.size != expectedPlainLen + GCM_TAG_BYTES) {
            throw AEADBadTagException(
                "WYVM chunk $chunkIndex length mismatch: expected=${expectedPlainLen + GCM_TAG_BYTES} actual=${cipherWithTag.size}",
            )
        }
        val nonce = deriveChunkNonce(header.baseNonce, chunkIndex)
        val aad = buildWyvmChunkAad(
            version = header.version,
            chunkSize = header.chunkSize,
            fileId = header.fileId,
            chunkIndex = chunkIndex,
            plainLen = expectedPlainLen,
            plainSize = header.plainSize,
        )
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(dek, "AES"), GCMParameterSpec(GCM_TAG_BITS, nonce))
        cipher.updateAAD(aad)
        return cipher.doFinal(cipherWithTag)
    }

    /**
     * 流式 64KB 分块加密明文文件到 WYVM 密文文件（支持 0 字节、单块、跨多块）。
     * 先写 `.tmp` + `fd.sync()`，再由 `atomicRename` 原子落盘，可选同步单趟回调源明文 SHA-256（零二次读盘），返回明文字节数。
     */
    fun encryptFileToWyvm(
        sourceFile: File,
        destFile: File,
        dek: ByteArray,
        chunkSize: Int = WYVM_DEFAULT_CHUNK_SIZE,
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
        onSourceSha256: ((String) -> Unit)? = null,
    ): Long {
        require(dek.size == DEK_SIZE_BYTES) { "DEK must be $DEK_SIZE_BYTES bytes" }
        if (!sourceFile.isFile) {
            throw VaultException(ERR_FILE_NOT_FOUND, "Source file does not exist")
        }
        val plainSize = sourceFile.length()
        val parent = destFile.parentFile
        if (parent != null && !parent.isDirectory && !parent.mkdirs()) {
            throw IOException("Failed to create vault media directory")
        }
        val tmpFile = File(destFile.parentFile ?: File("."), "${destFile.name}.tmp.${UUID.randomUUID()}")
        val header = WyvmHeader(
            version = WYVM_VERSION,
            chunkSize = chunkSize,
            plainSize = plainSize,
            baseNonce = randomBytes(GCM_NONCE_BYTES),
            fileId = randomBytes(WYVM_FILE_ID_BYTES),
        )
        val readBuf = ByteArray(chunkSize)
        val digest = if (onSourceSha256 != null) MessageDigest.getInstance("SHA-256") else null
        var committed = false
        try {
            FileInputStream(sourceFile).use { input ->
                FileOutputStream(tmpFile).use { output ->
                    output.write(encodeWyvmHeader(header))
                    if (plainSize == 0L) {
                        val emptyCipher = encryptWyvmChunk(dek, header, 0, readBuf, 0)
                        output.write(emptyCipher)
                    } else {
                        var totalRead = 0L
                        var chunkIndex = 0
                        while (totalRead < plainSize) {
                            val expectedThisChunk = minOf(chunkSize.toLong(), plainSize - totalRead).toInt()
                            val actualRead = readFullyUpTo(input, readBuf, expectedThisChunk)
                            if (actualRead != expectedThisChunk) {
                                throw IOException("Source file size changed during encryption")
                            }
                            digest?.update(readBuf, 0, actualRead)
                            val encryptedChunk = encryptWyvmChunk(dek, header, chunkIndex, readBuf, actualRead)
                            output.write(encryptedChunk)
                            totalRead += actualRead.toLong()
                            chunkIndex++
                        }
                        if (input.read() != -1) {
                            throw IOException("Source file grew during encryption")
                        }
                    }
                    output.flush()
                    output.fd.sync()
                }
            }
            atomicRename(tmpFile, destFile)
            committed = true
            if (digest != null && onSourceSha256 != null) {
                onSourceSha256(bytesToLowerHex(digest.digest()))
            }
            return plainSize
        } finally {
            Arrays.fill(readBuf, 0.toByte())
            if (!committed) {
                tmpFile.delete()
            }
        }
    }

    private fun bytesToLowerHex(bytes: ByteArray): String {
        val digits = "0123456789abcdef"
        val out = CharArray(bytes.size * 2)
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            out[i * 2] = digits[v ushr 4]
            out[i * 2 + 1] = digits[v and 0x0F]
        }
        return String(out)
    }

    /**
     * 流式 64KB 分块认证解密 WYVM 文件到目标明文文件，任何篡改/截断立即中止并清理 `.tmp`。
     */
    fun decryptWyvmToFile(
        sourceWyvmFile: File,
        destFile: File,
        dek: ByteArray,
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
    ): Long {
        require(dek.size == DEK_SIZE_BYTES) { "DEK must be $DEK_SIZE_BYTES bytes" }
        if (!sourceWyvmFile.isFile) {
            throw VaultException(ERR_FILE_NOT_FOUND, "Vault media file does not exist")
        }
        val parent = destFile.parentFile
        if (parent != null && !parent.isDirectory && !parent.mkdirs()) {
            throw IOException("Failed to create restore target directory")
        }
        val tmpFile = File(destFile.parentFile ?: File("."), "${destFile.name}.tmp.${UUID.randomUUID()}")
        var committed = false
        try {
            WyvmRandomAccessReader(sourceWyvmFile, dek, maxCachedChunks = 1).use { reader ->
                val plainSize = reader.size
                val copyBuf = ByteArray(reader.header.chunkSize)
                try {
                    FileOutputStream(tmpFile).use { output ->
                        var pos = 0L
                        while (pos < plainSize) {
                            val toRead = minOf(copyBuf.size.toLong(), plainSize - pos).toInt()
                            val n = reader.readAt(pos, copyBuf, 0, toRead)
                            if (n <= 0) {
                                throw AEADBadTagException("Unexpected EOF while decrypting WYVM")
                            }
                            output.write(copyBuf, 0, n)
                            pos += n.toLong()
                        }
                        output.flush()
                        output.fd.sync()
                    }
                } finally {
                    Arrays.fill(copyBuf, 0.toByte())
                }
                atomicRename(tmpFile, destFile)
                committed = true
                return plainSize
            }
        } finally {
            if (!committed) {
                tmpFile.delete()
            }
        }
    }

    /** 全内存认证解密 WYVM 文件（绝不落盘），用于动图原字节透传或小文件读取。 */
    fun decryptWyvmToMemory(
        sourceWyvmFile: File,
        dek: ByteArray,
        maxPlainBytes: Long = Long.MAX_VALUE,
    ): ByteArray {
        WyvmRandomAccessReader(sourceWyvmFile, dek, maxCachedChunks = 1).use { reader ->
            val plainSize = reader.size
            if (plainSize > maxPlainBytes || plainSize > Int.MAX_VALUE.toLong()) {
                throw IOException("Vault media exceeds in-memory decode limit: $plainSize")
            }
            val total = plainSize.toInt()
            val out = ByteArray(total)
            var pos = 0
            while (pos < total) {
                val n = reader.readAt(pos.toLong(), out, pos, total - pos)
                if (n <= 0) {
                    Arrays.fill(out, 0.toByte())
                    throw AEADBadTagException("Unexpected EOF while reading WYVM into memory")
                }
                pos += n
            }
            return out
        }
    }

    /** 纯字节头检测 GIF (`GIF87a`/`GIF89a`) 或 动画 WebP (`RIFF....WEBP` + `VP8X` 动画位或 `ANIM` 块)。 */
    fun isAnimatedImageHeader(prefix: ByteArray, length: Int = prefix.size): Boolean {
        val len = minOf(length, prefix.size)
        if (len >= 6) {
            val isGif = prefix[0] == 'G'.code.toByte() &&
                prefix[1] == 'I'.code.toByte() &&
                prefix[2] == 'F'.code.toByte() &&
                prefix[3] == '8'.code.toByte() &&
                (prefix[4] == '7'.code.toByte() || prefix[4] == '9'.code.toByte()) &&
                prefix[5] == 'a'.code.toByte()
            if (isGif) return true
        }
        if (len >= 12) {
            val isWebp = prefix[0] == 'R'.code.toByte() &&
                prefix[1] == 'I'.code.toByte() &&
                prefix[2] == 'F'.code.toByte() &&
                prefix[3] == 'F'.code.toByte() &&
                prefix[8] == 'W'.code.toByte() &&
                prefix[9] == 'E'.code.toByte() &&
                prefix[10] == 'B'.code.toByte() &&
                prefix[11] == 'P'.code.toByte()
            if (isWebp) {
                // VP8X 扩展头位于 offset 12..21，flag byte 在 offset 20，bit 1 (0x02) 表示 Animation。
                if (len >= 21 &&
                    prefix[12] == 'V'.code.toByte() &&
                    prefix[13] == 'P'.code.toByte() &&
                    prefix[14] == '8'.code.toByte() &&
                    prefix[15] == 'X'.code.toByte() &&
                    (prefix[20].toInt() and 0x02) != 0
                ) {
                    return true
                }
                // 兼容部分未置位或直接扫描到 ANIM 块头的动画 WebP。
                val scanLimit = minOf(len - 4, 256)
                var i = 12
                while (i <= scanLimit) {
                    if (prefix[i] == 'A'.code.toByte() &&
                        prefix[i + 1] == 'N'.code.toByte() &&
                        prefix[i + 2] == 'I'.code.toByte() &&
                        prefix[i + 3] == 'M'.code.toByte()
                    ) {
                        return true
                    }
                    i++
                }
            }
        }
        return false
    }

    private fun readFullyUpTo(input: InputStream, buf: ByteArray, targetLen: Int): Int {
        var total = 0
        while (total < targetLen) {
            val n = input.read(buf, total, targetLen - total)
            if (n <= 0) break
            total += n
        }
        return total
    }

    internal fun defaultJvmRename(src: File, dst: File) {
        if (src.renameTo(dst)) return
        // Windows JVM tests cannot rename over an existing file. Android must
        // leave the previous file in place after a failed same-directory rename.
        if (File.separatorChar == '\\' && src.isFile && dst.isFile) {
            val previous = File(dst.parentFile, ".${dst.name}.${java.util.UUID.randomUUID()}.prev")
            if (dst.renameTo(previous)) {
                if (src.renameTo(dst)) {
                    previous.delete()
                    return
                }
                previous.renameTo(dst)
            }
        }
        throw IOException("Failed to publish vault data")
    }
}

/**
 * 基于 `WyvmRandomAccessReader` 的轻量输入流包装，支持向 `BitmapFactory.decodeStream`
 * 与 `ExifInterface(InputStream)` 全内存流式投喂，全程零明文临时文件落盘。
 */
internal class WyvmInputStream(
    private val reader: WyvmRandomAccessReader,
) : InputStream() {
    private var position: Long = 0L
    private var markedPosition: Long = 0L

    override fun read(): Int {
        val one = ByteArray(1)
        val n = read(one, 0, 1)
        return if (n <= 0) -1 else (one[0].toInt() and 0xFF)
    }

    override fun read(b: ByteArray, off: Int, len: Int): Int {
        if (len == 0) return 0
        val n = try {
            reader.readAt(position, b, off, len)
        } catch (error: GeneralSecurityException) {
            throw IOException("Vault media authentication failed", error)
        }
        if (n > 0) {
            position += n.toLong()
        }
        return n
    }

    override fun skip(n: Long): Long {
        if (n <= 0L) return 0L
        val remaining = (reader.size - position).coerceAtLeast(0L)
        val skipped = minOf(n, remaining)
        position += skipped
        return skipped
    }

    override fun available(): Int =
        (reader.size - position).coerceAtLeast(0L).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()

    override fun markSupported(): Boolean = true

    override fun mark(readlimit: Int) {
        markedPosition = position
    }

    override fun reset() {
        position = markedPosition
    }

    fun seekToStart() {
        position = 0L
    }
}
