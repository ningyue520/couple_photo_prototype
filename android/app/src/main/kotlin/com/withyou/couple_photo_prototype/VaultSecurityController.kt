package com.withyou.couple_photo_prototype

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.AudioAttributes
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.system.Os
import android.view.Surface
import android.view.WindowManager
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.exifinterface.media.ExifInterface
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.StandardCharsets
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.UnrecoverableKeyException
import java.util.Arrays
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.ThreadFactory
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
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
    private val PIN_REGEX = Regex("""^[0-9]{4,8}$""")
    private val SAFE_VAULT_FILE_REGEX = Regex("""^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$""")
    private val SAFE_VAULT_VOICE_ID_REGEX = Regex("""^[a-zA-Z0-9][a-zA-Z0-9._-]{0,95}$""")
    private val VALID_PUBLIC_VOICE_FILE_REGEX = Regex("""^vn_[a-zA-Z0-9_-]{8,64}\.m4a$""")
    private val ALLOWED_VOICE_M4A_BRANDS = setOf(
        "m4a ", "m4b ", "m4p ", "m4v ", "mp4a", "mp41", "mp42",
        "isom", "iso2", "iso5", "iso6", "dash", "3gp4", "3gp5", "3gp6", "3g2a", "qt  ",
    )
    private val SAFE_EXT_REGEX = Regex("""^[a-zA-Z0-9]{1,10}$""")
    private val ALLOWED_RESTORE_DIRS = setOf("user_photos", "user_audio", "user_voice")

    private val secureRandom = SecureRandom()

    fun randomBytes(length: Int): ByteArray {
        val out = ByteArray(length)
        secureRandom.nextBytes(out)
        return out
    }

    private const val BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    private val BASE64_DECODE_TABLE = IntArray(128) { -1 }.apply {
        for (i in BASE64_ALPHABET.indices) {
            this[BASE64_ALPHABET[i].code] = i
        }
    }

    /** 纯 Kotlin RFC 4648 Base64 编码（100% 兼容 Android API 24+，避免依赖 API 26 的 java.util.Base64）。 */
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

    /** 纯 Kotlin RFC 4648 Base64 解码（严格校验非法字符与长度，兼容 API 24+ 与 JVM 单测）。 */
    fun decodeBase64(raw: String): ByteArray {
        val cleaned = raw.filterNot { it == '\r' || it == '\n' || it == ' ' || it == '\t' }
        if (cleaned.isEmpty()) return ByteArray(0)
        if (cleaned.length % 4 != 0) {
            throw VaultException(ERR_CORRUPT_VAULT, "Invalid base64 length in vault data")
        }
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
            val ch2 = cleaned[i + 2]
            val ch3 = cleaned[i + 3]
            val isLastQuad = (i + 4 == cleaned.length)
            val c2 = if (ch2 == '=' && isLastQuad && ch3 == '=') 0 else decodeBase64Char(ch2)
            val c3 = if (ch3 == '=' && isLastQuad) 0 else decodeBase64Char(ch3)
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
        val value = if (code in 0..127) BASE64_DECODE_TABLE[code] else -1
        if (value < 0) {
            throw VaultException(ERR_CORRUPT_VAULT, "Invalid base64 character in vault data")
        }
        return value
    }

    fun validatePinFormat(pin: String?) {
        if (pin == null || !PIN_REGEX.matches(pin)) {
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

    fun isSafeVaultFileName(raw: String?): Boolean {
        if (raw.isNullOrBlank()) return false
        if (raw.contains("..") || raw.contains('/') || raw.contains('\\')) return false
        return SAFE_VAULT_FILE_REGEX.matches(raw)
    }

    fun isValidPublicVoiceFileName(raw: String?): Boolean {
        if (raw.isNullOrEmpty()) return false
        if (raw.contains("..") || raw.contains('/') || raw.contains('\\') || raw.indexOf('\u0000') >= 0) return false
        return VALID_PUBLIC_VOICE_FILE_REGEX.matches(raw)
    }

    fun isSafeVaultVoiceId(raw: String?): Boolean {
        if (raw.isNullOrBlank()) return false
        if (raw.contains("..") || raw.contains('/') || raw.contains('\\') || raw.indexOf('\u0000') >= 0) return false
        return SAFE_VAULT_VOICE_ID_REGEX.matches(raw)
    }

    /** 将逻辑 `vaultId`（或已有 `.wyvm` 密文名）规范化为暗室语音密文文件名。 */
    fun resolveVaultVoiceFileName(vaultId: String): String {
        val trimmed = vaultId.trim()
        if (!isSafeVaultVoiceId(trimmed)) {
            throw VaultException(ERR_INVALID_ARGUMENT, "Invalid vaultId for voice note.")
        }
        return if (trimmed.endsWith(".wyvm")) trimmed else "vv_${trimmed}.voice.wyvm"
    }

    fun isValidM4aHeaderBytes(bytes: ByteArray): Boolean {
        if (bytes.size < 12) return false
        if (bytes[4] != 'f'.code.toByte() ||
            bytes[5] != 't'.code.toByte() ||
            bytes[6] != 'y'.code.toByte() ||
            bytes[7] != 'p'.code.toByte()
        ) {
            return false
        }
        val boxSize = ((bytes[0].toInt() and 0xFF) shl 24) or
            ((bytes[1].toInt() and 0xFF) shl 16) or
            ((bytes[2].toInt() and 0xFF) shl 8) or
            (bytes[3].toInt() and 0xFF)
        if (boxSize != 0 && (boxSize < 12 || boxSize > 4096)) return false
        fun fourCc(off: Int): String? {
            if (off < 0 || off + 4 > bytes.size) return null
            val cs = CharArray(4)
            for (i in 0 until 4) {
                val c = bytes[off + i].toInt() and 0xFF
                if (c < 0x20 || c > 0x7E) return null
                cs[i] = c.toChar().lowercaseChar()
            }
            return String(cs)
        }
        val major = fourCc(8) ?: return false
        if (major in ALLOWED_VOICE_M4A_BRANDS) return true
        val scanEnd = minOf(bytes.size, if (boxSize > 0) boxSize else bytes.size)
        var offset = 16
        while (offset + 4 <= scanEnd) {
            val brand = fourCc(offset)
            if (brand != null && brand in ALLOWED_VOICE_M4A_BRANDS) return true
            offset += 4
        }
        return false
    }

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

    /** 覆写零字节并删除明文语音文件，彻底杜绝明文残影。 */
    fun secureDeletePlainFile(file: File): Boolean {
        if (!file.exists()) return false
        try {
            if (file.isFile) {
                val len = file.length().coerceAtMost(MAX_VOICE_FILE_BYTES.toLong())
                if (len > 0L) {
                    val zeros = ByteArray(minOf(len, 16 * 1024L).toInt())
                    FileOutputStream(file).use { out ->
                        var remaining = len
                        while (remaining > 0L) {
                            val chunk = minOf(remaining, zeros.size.toLong()).toInt()
                            out.write(zeros, 0, chunk)
                            remaining -= chunk.toLong()
                        }
                        out.flush()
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
            // 兼容火漆信封直入暗室：信封解包阶段已零明文预加密落盘为 vv_<cleanName>.voice.wyvm，此处原子绑定至 vaultId
            val preEncryptedName = resolveVaultVoiceFileName(cleanName)
            val preEncryptedFile = File(vaultDir, preEncryptedName).canonicalFile
            if (preEncryptedFile.parentFile == vaultDir.canonicalFile && preEncryptedFile.isFile) {
                if (preEncryptedFile != destFile) {
                    atomicRename(preEncryptedFile, destFile)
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
     * 按源图 64 位小写 SHA-256 清除 `cacheDir/thumb_cache/${sha16}_*.webp` 明文缩略图（P0-1 防御），
     * 防止照片移入暗室后明文缩略图残留在磁盘缓存目录。
     */
    fun evictThumbnailsForSha256(cacheDir: File, sha256: String): Int {
        val normalized = sha256.trim().lowercase()
        if (normalized.length < 16) return 0
        val thumbDir = File(cacheDir, "thumb_cache")
        if (!thumbDir.isDirectory) return 0
        val prefix = "${normalized.substring(0, 16)}_"
        var deleted = 0
        thumbDir.listFiles()?.forEach { candidate ->
            if (candidate.isFile && candidate.name.startsWith(prefix)) {
                if (candidate.delete()) {
                    deleted++
                }
            }
        }
        return deleted
    }

    fun sanitizeRestoreExtension(rawExt: String?, targetDir: String): String {
        val cleaned = rawExt?.trim()?.trimStart('.')?.lowercase().orEmpty()
        if (targetDir == "user_photos" && cleaned == "motion.mp4") {
            return "motion.mp4"
        }
        if (targetDir == USER_VOICE_DIR_NAME) {
            return "m4a"
        }
        if (cleaned.isNotEmpty() && SAFE_EXT_REGEX.matches(cleaned)) {
            return cleaned
        }
        return if (targetDir == "user_audio") "audio" else "photo"
    }

    fun computeCooldownDurationMs(failedAttempts: Int): Long = when {
        failedAttempts < 5 -> 0L
        failedAttempts == 5 -> COOLDOWN_5_ATTEMPTS_MS
        failedAttempts == 6 -> COOLDOWN_6_ATTEMPTS_MS
        else -> COOLDOWN_7_PLUS_ATTEMPTS_MS
    }

    fun remainingLockoutMs(header: VaultHeaderData, nowMs: Long): Long {
        if (header.lockoutUntilMs <= 0L) return 0L
        if (header.lastAttemptAtMs > 0L && nowMs < header.lastAttemptAtMs - CLOCK_ROLLBACK_TOLERANCE_MS) {
            return (header.lockoutUntilMs - header.lastAttemptAtMs).coerceAtLeast(0L)
        }
        return (header.lockoutUntilMs - nowMs).coerceAtLeast(0L)
    }

    fun cooldownDetails(failedAttempts: Int, remainingMs: Long): Map<String, Any> {
        val safeAttempts = failedAttempts.coerceAtLeast(0)
        val safeRemainingMs = remainingMs.coerceAtLeast(0L)
        val remainingSeconds = if (safeRemainingMs == 0L) 0L else (safeRemainingMs + 999L) / 1000L
        val remainingAttempts = (5 - safeAttempts).coerceAtLeast(0)
        return mapOf(
            "lockoutRemainingMs" to safeRemainingMs,
            "lockoutRemainingSeconds" to remainingSeconds,
            "failedAttempts" to safeAttempts,
            "remainingAttempts" to remainingAttempts,
        )
    }

    fun derivePinKek(pin: String, salt: ByteArray, iterations: Int = PBKDF2_ITERATIONS): ByteArray {
        val chars = pin.toCharArray()
        val spec = PBEKeySpec(chars, salt, iterations, DEK_SIZE_BYTES * 8)
        return try {
            val factory = SecretKeyFactory.getInstance(PBKDF2_ALGORITHM)
            factory.generateSecret(spec).encoded
        } finally {
            spec.clearPassword()
            Arrays.fill(chars, '\u0000')
        }
    }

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
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(kek, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
            cipher.updateAAD("WYVH:v$HEADER_VERSION:$modeLabel".toByteArray(StandardCharsets.UTF_8))
            val wrapped = cipher.doFinal(dek)
            return WrappedKeyBlob(
                saltBase64 = encodeBase64(salt),
                ivBase64 = encodeBase64(iv),
                wrappedBase64 = encodeBase64(wrapped),
            )
        } finally {
            Arrays.fill(kek, 0.toByte())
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
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(kek, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
            cipher.updateAAD("WYVH:v$HEADER_VERSION:$modeLabel".toByteArray(StandardCharsets.UTF_8))
            val plain = cipher.doFinal(wrapped)
            if (plain.size != DEK_SIZE_BYTES) {
                Arrays.fill(plain, 0.toByte())
                throw VaultException(ERR_CORRUPT_VAULT, "Unexpected DEK size")
            }
            plain
        } catch (_: AEADBadTagException) {
            null
        } finally {
            Arrays.fill(kek, 0.toByte())
        }
    }

    /** 使用主 DEK 单向封装伪装 DEK（仅主模式改密时可解回原伪装 DEK，伪装 DEK 永远无法反推主 DEK）。 */
    fun wrapDecoyDekWithPrimary(decoyDek: ByteArray, primaryDek: ByteArray): BioWrappedKeyBlob {
        require(decoyDek.size == DEK_SIZE_BYTES && primaryDek.size == DEK_SIZE_BYTES) {
            "DEK must be $DEK_SIZE_BYTES bytes"
        }
        val iv = randomBytes(GCM_NONCE_BYTES)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(primaryDek, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
        cipher.updateAAD("WYVH:v$HEADER_VERSION:decoy_by_primary".toByteArray(StandardCharsets.UTF_8))
        val wrapped = cipher.doFinal(decoyDek)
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
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(primaryDek, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
            cipher.updateAAD("WYVH:v$HEADER_VERSION:decoy_by_primary".toByteArray(StandardCharsets.UTF_8))
            val plain = cipher.doFinal(wrapped)
            if (plain.size != DEK_SIZE_BYTES) {
                Arrays.fill(plain, 0.toByte())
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

        val decoyBlob = effectiveHeader.decoy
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
        validatePinFormat(currentPrimaryPin)
        validatePinPair(newPrimaryPin, newDecoyPin)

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
            val newPrimaryBlob = wrapDekWithPin(primaryDek, newPrimaryPin, "primary", header.iterations)
            var nextDecoyWrappedByPrimary = header.decoyWrappedByPrimary
            val newDecoyBlob = if (!newDecoyPin.isNullOrEmpty()) {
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
                wrapDekWithPin(targetDecoyDek, newDecoyPin, "decoy", header.iterations)
            } else {
                null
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

        // 防碰撞：新伪装密码绝不能与主密码相同（泛化报错，不泄露存在主密码）。
        val primaryCollision = unwrapDekWithPin(header.primary, newDecoyPin, "primary", header.iterations)
        if (primaryCollision != null) {
            Arrays.fill(primaryCollision, 0.toByte())
            Arrays.fill(decoyDek, 0.toByte())
            throw VaultException(ERR_INVALID_PIN, "Unable to use this PIN.")
        }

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
        if (plainSize < 0L) {
            throw AEADBadTagException("Negative WYVM plainSize: $plainSize")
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
        if (plainSize == 0L) return 1L
        return (plainSize + chunkSize.toLong() - 1L) / chunkSize.toLong()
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

    private fun defaultJvmRename(src: File, dst: File) {
        if (dst.exists() && !dst.delete()) {
            // 某些平台上先删后重命名，若 renameTo 仍失败则抛错
        }
        if (!src.renameTo(dst)) {
            throw IOException("Failed to atomically move ${src.name} to ${dst.name}")
        }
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

        val plainSize = VaultCryptoEngine.encryptFileToWyvm(
            sourceFile = canonicalSource,
            destFile = stagedFile,
            dek = dek,
            chunkSize = VaultCryptoEngine.WYVM_DEFAULT_CHUNK_SIZE,
            atomicRename = atomicRename,
        )
        return StagedEncryptResult(
            vaultFileName = vaultFileName,
            fileSizeBytes = plainSize,
            stagedPath = stagedFile.absolutePath,
        )
    }

    /**
     * 将本批次已暂存的密文文件逐项原子发布到 `vault_media/<mode>/`（重放幂等）：
     * 强制要求已解锁、存在归属当前模式的 `to_vault` 日志，且仅放行 `vt_*.wyvm` 密文文件。
     */
    fun publishStagedVaultFiles(
        filesDir: File,
        opId: String,
        mode: VaultMode,
        vaultFileNames: List<String>,
        atomicRename: (File, File) -> Unit = ::defaultJvmRename,
    ): Boolean {
        if (mode == VaultMode.NONE) {
            throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault is locked.")
        }
        val safeOpId = requireSafeOpId(opId)
        requireMatchingJournal(filesDir, safeOpId, mode, DIRECTION_TO_VAULT)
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
        return true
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

/**
 * Android Keystore 硬件保护的 `vault_header.json` 防篡改 HMAC 签名器。
 * 若极端机型不支持 Keystore HmacSHA256，平滑回落到私有目录固定 32B 随机密钥文件，永不崩溃。
 */
private class AndroidVaultIntegritySigner(
    context: Context,
) : VaultIntegritySigner {
    companion object {
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val HMAC_KEY_ALIAS = "withyou_vault_header_hmac_v1"
        private const val PREFS_NAME = "withyou_vault_prefs"
        private const val PREF_HMAC_KEY_ID = "header_hmac_key_id"
        private const val FALLBACK_KEY_FILE = ".vault_hmac_fallback"
    }

    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val lock = Any()

    override val keyId: String by lazy {
        synchronized(lock) {
            prefs.getString(PREF_HMAC_KEY_ID, null)?.takeIf { it.isNotBlank() }
                ?: UUID.randomUUID().toString().also {
                    prefs.edit().putString(PREF_HMAC_KEY_ID, it).apply()
                }
        }
    }

    override fun computeMac(payload: ByteArray): ByteArray {
        synchronized(lock) {
            val keystoreKey = getOrCreateKeystoreHmacKey()
            if (keystoreKey != null) {
                return try {
                    val mac = Mac.getInstance("HmacSHA256")
                    mac.init(keystoreKey)
                    mac.doFinal(payload)
                } catch (_: Exception) {
                    computeFallbackMac(payload)
                }
            }
            return computeFallbackMac(payload)
        }
    }

    private fun getOrCreateKeystoreHmacKey(): SecretKey? {
        return try {
            val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
            val existing = ks.getKey(HMAC_KEY_ALIAS, null) as? SecretKey
            if (existing != null) return existing

            val keyGen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_HMAC_SHA256, KEYSTORE_PROVIDER)
            val spec = KeyGenParameterSpec.Builder(
                HMAC_KEY_ALIAS,
                KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY,
            )
                .setKeySize(256)
                .build()
            keyGen.init(spec)
            keyGen.generateKey()
        } catch (_: Exception) {
            null
        }
    }

    private fun computeFallbackMac(payload: ByteArray): ByteArray {
        val file = File(appContext.filesDir, FALLBACK_KEY_FILE)
        val keyBytes = if (file.isFile && file.length() == 32L) {
            file.readBytes()
        } else {
            VaultCryptoEngine.randomBytes(32).also { generated ->
                try {
                    FileOutputStream(file).use { fos ->
                        fos.write(generated)
                        fos.flush()
                        fos.fd.sync()
                    }
                } catch (_: Exception) {
                }
            }
        }
        val mac = Mac.getInstance("HmacSHA256")
        return try {
            mac.init(SecretKeySpec(keyBytes, "HmacSHA256"))
            mac.doFinal(payload)
        } finally {
            Arrays.fill(keyBytes, 0.toByte())
        }
    }
}

/**
 * V7.0 真隐私暗室 Android 原生安全控制器。
 *
 * - 通道：`couple_photo_prototype/vault`
 * - 双密码（主/伪装）PBKDF2-HMAC-SHA256 (120,000 次) + Android Keystore `KEK_bio` + `BiometricPrompt`
 * - 64KB 分块 `WYVM` AES-256-GCM 媒体加解密与全内存零落盘图片解码（`<750KB` JPEG / `<=12MB` 动图透传）
 * - `VaultMediaDataSource` + `MediaPlayer` 零明文落盘暗室音视频流式播放
 * - 动态 `FLAG_SECURE` 与切后台立即清零内存 DEK + 释放流式播放器
 */
class VaultSecurityController(
    private val activity: FragmentActivity,
    private val storageGate: StorageMaintenanceGate,
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/vault"

        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val BIO_KEY_ALIAS = "withyou_vault_kek_bio_v1"
        private const val PREFS_NAME = "withyou_vault_prefs"
        private const val PREF_SCREEN_SECURE = "screen_secure_enabled"
        private const val PREF_HEADER_BOUND = "vault_header_bound"
        private const val PREF_MIGRATION_PENDING = "vault_migration_pending"

        private const val HEADER_FILE_NAME = "vault_header.json"
        private const val VAULT_MEDIA_DIR = "vault_media"
        private const val DEFAULT_MAX_IMAGE_DIMENSION = 1280
        private const val MIN_IMAGE_DIMENSION = 64
        private const val MAX_IMAGE_DIMENSION = 2400
    }

    private class VideoPlayerSession(
        val textureEntry: TextureRegistry.SurfaceTextureEntry,
        val surface: Surface,
        val mediaPlayer: MediaPlayer,
        val dataSource: VaultMediaDataSource,
        var muted: Boolean,
        var pendingPrepareResult: MethodChannel.Result?,
    ) {
        val textureId: Long = textureEntry.id()
        val prepareReplied = AtomicBoolean(false)
        var prepared: Boolean = false
        var disposed: Boolean = false
        var displayWidth: Int = 0
        var displayHeight: Int = 0
        var durationMs: Int = 0
    }

    private class AudioPlayerSession(
        val mediaPlayer: MediaPlayer,
        val dataSource: VaultMediaDataSource,
        var pendingPlayResult: MethodChannel.Result?,
    ) {
        val playReplied = AtomicBoolean(false)
        @Volatile
        var disposed: Boolean = false
    }

    private val appContext: Context = activity.applicationContext
    private val filesDir: File = appContext.filesDir
    private val headerFile: File = File(filesDir, HEADER_FILE_NAME)
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val integritySigner: VaultIntegritySigner = AndroidVaultIntegritySigner(appContext)
    private val mainHandler = Handler(Looper.getMainLooper())

    private val threadSeq = AtomicInteger(1)
    private val vaultExecutor = Executors.newFixedThreadPool(
        2,
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-vault-${threadSeq.getAndIncrement()}").apply {
                isDaemon = true
            }
        },
    )

    private val sessionLock = Any()
    private val journalLock = Any()
    private val sessionEpoch = AtomicLong(0L)
    @Volatile
    private var disposed: Boolean = false
    private var activeMode: VaultMode = VaultMode.NONE
    private var activeDek: ByteArray? = null

    private var methodChannel: MethodChannel? = null
    private var textureRegistry: TextureRegistry? = null
    private var activeVideoSession: VideoPlayerSession? = null
    private var activeAudioSession: AudioPlayerSession? = null
    private var activeBiometricPrompt: BiometricPrompt? = null
    @Volatile
    private var onVaultLockedListener: (() -> Unit)? = null
    @Volatile
    private var lastAppliedScreenSecureFlag: Boolean? = null
    @Volatile
    private var cachedStatusSnapshot: Map<String, Any>? = null
    private val pendingScreenSecureSyncRunnable = Runnable {
        if (!disposed) {
            applyScreenSecureFlagOnMainThread(shouldApplyScreenSecureFlag())
        }
    }

    fun register(messenger: BinaryMessenger, textureRegistry: TextureRegistry) {
        this.textureRegistry = textureRegistry
        val channel = MethodChannel(messenger, METHOD_CHANNEL)
        channel.setMethodCallHandler(::onMethodCall)
        this.methodChannel = channel

        // 恢复持久化的全局防截屏窗口标志（或当前暗室解锁态保护）。
        if (shouldApplyScreenSecureFlag()) {
            applyScreenSecureFlagOnMainThread(true)
        }
    }

    /** 绑定暗室锁定回调（供 `MainActivity` 通知 `VoiceNoteController` 立即停播并清空临时明文语音）。 */
    fun setOnVaultLockedListener(listener: (() -> Unit)?) {
        onVaultLockedListener = listener
    }

    /**
     * App 回到前台时由 `MainActivity.onResume()` 调用：
     * 按当前「全局防截屏偏好 || 暗室解锁态」同步窗口 `FLAG_SECURE`。
     * 这样切后台时（`onStop`）无需过早清除 `FLAG_SECURE`（保障最近任务黑屏防泄露），
     * 回到前台且暗室已锁定时自动恢复至用户的全局开关偏好。
     */
    fun onAppResumed() {
        if (disposed) return
        syncScreenSecureFlagOnMainThread()
    }

    /**
     * 备份恢复覆盖本机暗室分舱后由 `MainActivity` / `BackupArchiveController` 通知：
     * 立即清空旧内存密钥并锁定，同时放行一次性异机 `vault_header.json` HMAC 迁移重签（P1-2）。
     */
    fun onVaultReplacedByBackupRestore() {
        prefs.edit()
            .putBoolean(PREF_HEADER_BOUND, false)
            .putBoolean(PREF_MIGRATION_PENDING, true)
            .apply()
        onAppBackgrounded()
    }

    /**
     * App 切后台时由 `MainActivity.onStop()` 同步调用：
     * 立刻清零内存 DEK、切 `mode="none"`、取消在途生物识别弹窗、停播并释放全部暗室流式播放资源。
     */
    fun onAppBackgrounded() {
        clearInMemoryKeyAndLock()
        try { onVaultLockedListener?.invoke() } catch (_: Exception) {}
        purgeVaultVoiceTemp(appContext.cacheDir)
        runOnMainThread {
            cancelActiveBiometricPrompt()
            releaseVideoSessionLocked("Vault locked due to app backgrounding")
            releaseAudioSessionLocked()
        }
    }

    /** Activity 销毁时彻底清零密钥、释放所有流式播放器并关闭 `vaultExecutor`。 */
    fun dispose() {
        disposed = true
        mainHandler.removeCallbacks(pendingScreenSecureSyncRunnable)
        clearInMemoryKeyAndLock()
        try { onVaultLockedListener?.invoke() } catch (_: Exception) {}
        purgeVaultVoiceTemp(appContext.cacheDir)
        onVaultLockedListener = null
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        textureRegistry = null
        runOnMainThread {
            cancelActiveBiometricPrompt()
            releaseVideoSessionLocked("Vault controller disposed")
            releaseAudioSessionLocked()
        }
        vaultExecutor.shutdownNow()
    }

    private fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            result.error(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault controller disposed.", null)
            return
        }
        when (call.method) {
            "getVaultStatus" -> submitVaultTask(result, "status") {
                buildStatusMap()
            }
            "setupVault" -> {
                val primaryPin = call.argument<String>("primaryPin")
                val decoyPin = call.argument<String>("decoyPin")
                val enableBiometric = call.argument<Boolean>("enableBiometric") ?: false
                handleSetupVault(primaryPin, decoyPin, enableBiometric, result)
            }
            "unlockWithPin" -> {
                val pin = call.argument<String>("pin")
                submitVaultTask(result, "unlock_pin") {
                    handleUnlockWithPin(pin)
                }
            }
            "unlockWithBiometric" -> {
                val title = call.argument<String>("title")
                val subtitle = call.argument<String>("subtitle")
                handleUnlockWithBiometric(title, subtitle, result)
            }
            "lockVault" -> {
                clearInMemoryKeyAndLock()
                try { onVaultLockedListener?.invoke() } catch (_: Exception) {}
                purgeVaultVoiceTemp(appContext.cacheDir)
                runOnMainThread {
                    cancelActiveBiometricPrompt()
                    releaseVideoSessionLocked("Vault locked")
                    releaseAudioSessionLocked()
                    syncScreenSecureFlagOnMainThread()
                    submitVaultTask(result, "lock") {
                        ErrorClassifier.DiagnosticRing.record("vault", "lock", "ok")
                        buildStatusMap()
                    }
                }
            }
            "changePins" -> {
                val currentPrimaryPin = call.argument<String>("currentPrimaryPin")
                val newPrimaryPin = call.argument<String>("newPrimaryPin")
                val newDecoyPin = call.argument<String>("newDecoyPin")
                submitVaultTask(result, "change_pins") {
                    handleChangePins(currentPrimaryPin, newPrimaryPin, newDecoyPin)
                }
            }
            "setBiometricEnabled" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                handleSetBiometricEnabled(enabled, result)
            }
            "setScreenSecure" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                prefs.edit().putBoolean(PREF_SCREEN_SECURE, enabled).apply()
                scheduleScreenSecureSyncAfterAnimation()
                ErrorClassifier.DiagnosticRing.record("vault", "screen_secure", "ok")
                result.success(buildLightweightScreenSecureStatusMap(enabled))
            }
            "readVaultState" -> submitVaultTask(result, "read_state") {
                handleReadVaultState()
            }
            "writeVaultState" -> {
                val json = call.argument<String>("json")
                submitVaultTask(result, "write_state") {
                    handleWriteVaultState(json)
                }
            }
            "encryptFileIntoVault" -> {
                val sourcePath = call.argument<String>("sourcePath")
                val deleteSource = call.argument<Boolean>("deleteSource") ?: false
                submitVaultTask(result, "encrypt") {
                    handleEncryptFileIntoVault(sourcePath, deleteSource)
                }
            }
            "decryptFileFromVault" -> {
                val vaultFileName = call.argument<String>("vaultFileName")
                val targetDir = call.argument<String>("targetDir")
                val targetExtension = call.argument<String>("targetExtension")
                val deleteVaultFile = call.argument<Boolean>("deleteVaultFile") ?: false
                submitVaultTask(result, "decrypt") {
                    handleDecryptFileFromVault(vaultFileName, targetDir, targetExtension, deleteVaultFile)
                }
            }
            "readVaultImageBytes" -> {
                val vaultFileName = call.argument<String>("vaultFileName")
                val maxDimension = call.argument<Number>("maxDimension")?.toInt()
                val allowAnimated = call.argument<Boolean>("allowAnimated") ?: false
                submitVaultTask(result, "read_image") {
                    handleReadVaultImageBytes(vaultFileName, maxDimension, allowAnimated)
                }
            }
            "deleteVaultMedia" -> {
                val vaultFileName = call.argument<String>("vaultFileName")
                submitVaultTask(result, "delete_media") {
                    handleDeleteVaultMedia(vaultFileName)
                }
            }
            "openVaultVideo" -> {
                val vaultFileName = call.argument<String>("vaultFileName")
                val muted = call.argument<Boolean>("muted") ?: true
                val looping = call.argument<Boolean>("looping") ?: false
                handleOpenVaultVideo(vaultFileName, muted, looping, result)
            }
            "playVaultVideo" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                runOnMainThread { result.success(handlePlayVaultVideo(textureId)) }
            }
            "pauseVaultVideo" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                runOnMainThread { result.success(handlePauseVaultVideo(textureId)) }
            }
            "setVaultVideoMuted" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                val muted = call.argument<Boolean>("muted") ?: true
                runOnMainThread { result.success(handleSetVaultVideoMuted(textureId, muted)) }
            }
            "disposeVaultVideo" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                runOnMainThread { result.success(handleDisposeVaultVideo(textureId)) }
            }
            "playVaultAudio" -> {
                val vaultFileName = call.argument<String>("vaultFileName")
                val looping = call.argument<Boolean>("looping") ?: true
                handlePlayVaultAudio(vaultFileName, looping, result)
            }
            "stopVaultAudio" -> {
                runOnMainThread {
                    releaseAudioSessionLocked()
                    result.success(true)
                }
            }
            "beginTransferJournal" -> {
                val opId = call.argument<String>("opId")
                val direction = call.argument<String>("direction")
                val mode = call.argument<String>("mode")
                val phase = call.argument<String>("phase")
                val rawItemIds = call.argument<Any>("itemIds")
                submitVaultTask(result, "journal_begin") {
                    handleBeginTransferJournal(
                        opId = opId,
                        direction = direction,
                        requestedMode = mode,
                        rawItemIds = rawItemIds,
                        phase = phase,
                    )
                }
            }
            "updateTransferJournal" -> {
                val opId = call.argument<String>("opId")
                val phase = call.argument<String>("phase")
                val rawStagingPaths = call.argument<Any>("stagingPaths")
                val rawCleanupPaths = call.argument<Any>("cleanupPaths")
                submitVaultTask(result, "journal_update") {
                    handleUpdateTransferJournal(
                        opId = opId,
                        phase = phase,
                        rawStagingPaths = rawStagingPaths,
                        rawCleanupPaths = rawCleanupPaths,
                    )
                }
            }
            "readTransferJournals" -> submitVaultTask(result, "journal_read") {
                handleReadTransferJournals()
            }
            "completeTransferJournal" -> {
                val opId = call.argument<String>("opId")
                submitVaultTask(result, "journal_complete") {
                    handleCompleteTransferJournal(opId)
                }
            }
            "stageEncryptFileIntoVault" -> {
                val opId = call.argument<String>("opId")
                val photoId = call.argument<String>("photoId")
                val role = call.argument<String>("role")
                val sourcePath = call.argument<String>("sourcePath")
                submitVaultTask(result, "stage_encrypt") {
                    handleStageEncryptFileIntoVault(
                        opId = opId,
                        photoId = photoId,
                        role = role,
                        sourcePath = sourcePath,
                    )
                }
            }
            "publishStagedVaultFiles" -> {
                val opId = call.argument<String>("opId")
                val rawVaultFileNames = call.argument<Any>("vaultFileNames")
                submitVaultTask(result, "publish_staged") {
                    handlePublishStagedVaultFiles(opId, rawVaultFileNames)
                }
            }
            "cleanupStagedTransferFiles" -> {
                val opId = call.argument<String>("opId")
                submitVaultTask(result, "cleanup_staged") {
                    handleCleanupStagedTransferFiles(opId)
                }
            }
            "stageDecryptFileFromVault" -> {
                val opId = call.argument<String>("opId")
                val photoId = call.argument<String>("photoId")
                val role = call.argument<String>("role")
                val vaultFileName = call.argument<String>("vaultFileName")
                val targetDir = call.argument<String>("targetDir")
                val targetExtension = call.argument<String>("targetExtension")
                submitVaultTask(result, "stage_decrypt") {
                    handleStageDecryptFileFromVault(
                        opId = opId,
                        photoId = photoId,
                        role = role,
                        vaultFileName = vaultFileName,
                        targetDir = targetDir,
                        targetExtension = targetExtension,
                    )
                }
            }
            "commitStagedRestoredFiles" -> {
                val opId = call.argument<String>("opId")
                val rawFiles = call.argument<Any>("files")
                submitVaultTask(result, "commit_restored") {
                    handleCommitStagedRestoredFiles(opId, rawFiles)
                }
            }
            "encryptVoiceToVault" -> {
                val voiceFileName = call.argument<String>("voiceFileName").orEmpty()
                val vaultId = call.argument<String>("vaultId").orEmpty()
                val deleteSource = call.argument<Boolean>("deleteSource") ?: true
                submitVaultTask(result, "encrypt_voice") {
                    encryptVoiceToVault(voiceFileName, vaultId, deleteSource)
                }
            }
            "decryptVoiceFromVaultToPublic" -> {
                val vaultId = call.argument<String>("vaultId").orEmpty()
                val voiceFileName = call.argument<String>("voiceFileName").orEmpty()
                val deleteVaultFile = call.argument<Boolean>("deleteVaultFile") ?: true
                submitVaultTask(result, "decrypt_voice") {
                    decryptVoiceFromVaultToPublic(vaultId, voiceFileName, deleteVaultFile)
                }
            }
            "deleteVaultVoice" -> {
                val vaultId = call.argument<String>("vaultId").orEmpty()
                submitVaultTask(result, "delete_voice") {
                    deleteVaultVoice(vaultId)
                }
            }
            "purgeVaultVoiceTemp" -> {
                submitVaultTask(result, "purge_voice_tmp") {
                    purgeVaultVoiceTemp(appContext.cacheDir)
                }
            }
            else -> result.notImplemented()
        }
    }

    // =========================================================================
    // 状态查询、初始化、PIN 解锁与改密
    // =========================================================================

    private fun buildStatusMap(): Map<String, Any> {
        val header = readHeaderOrNull()
        val nowMs = System.currentTimeMillis()
        val mode: VaultMode
        val unlocked: Boolean
        synchronized(sessionLock) {
            mode = activeMode
            unlocked = activeMode != VaultMode.NONE && activeDek != null
        }
        val remainingMs = if (header != null) VaultCryptoEngine.remainingLockoutMs(header, nowMs) else 0L
        val failedAttempts = header?.failedAttempts ?: 0
        val bioAvailable = isBiometricAvailable()
        // P1-1: 伪装模式下绝不暴露主暗室是否启用了生物识别。
        val bioEnabled = if (mode == VaultMode.DECOY) false else (header?.biometric != null && bioAvailable)
        val map = mapOf(
            "initialized" to (header != null),
            "unlocked" to unlocked,
            "mode" to mode.wireValue,
            "biometricAvailable" to bioAvailable,
            "biometricEnabled" to bioEnabled,
            "screenSecureEnabled" to isScreenSecureEnabled(),
            "lockoutRemainingMs" to remainingMs,
            "failedAttempts" to failedAttempts,
        )
        cachedStatusSnapshot = map
        return map
    }

    private fun buildLightweightScreenSecureStatusMap(enabled: Boolean): Map<String, Any> {
        val mode: VaultMode
        val unlocked: Boolean
        synchronized(sessionLock) {
            mode = activeMode
            unlocked = activeMode != VaultMode.NONE && activeDek != null
        }
        val base = cachedStatusSnapshot
        val updated = mapOf<String, Any>(
            "initialized" to ((base?.get("initialized") as? Boolean) ?: headerFile.isFile),
            "unlocked" to unlocked,
            "mode" to mode.wireValue,
            "biometricAvailable" to ((base?.get("biometricAvailable") as? Boolean) ?: false),
            "biometricEnabled" to if (mode == VaultMode.DECOY) {
                false
            } else {
                (base?.get("biometricEnabled") as? Boolean) ?: false
            },
            "screenSecureEnabled" to enabled,
            "lockoutRemainingMs" to ((base?.get("lockoutRemainingMs") as? Long) ?: 0L),
            "failedAttempts" to ((base?.get("failedAttempts") as? Int) ?: 0),
        )
        cachedStatusSnapshot = updated
        return updated
    }

    private fun handleSetupVault(
        primaryPin: String?,
        decoyPin: String?,
        enableBiometric: Boolean,
        result: MethodChannel.Result,
    ) {
        val replied = AtomicBoolean(false)
        vaultExecutor.execute {
            try {
                // P1-3: 严禁重复初始化覆盖既有 vault_header.json 导致原暗室 DEK 永久变砖。
                if (headerFile.isFile) {
                    throw VaultException(
                        VaultCryptoEngine.ERR_VAULT_ALREADY_INITIALIZED,
                        "Vault is already initialized.",
                    )
                }
                val pPin = primaryPin ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_PIN, "Primary PIN is required.")
                val normalizedDecoy = decoyPin?.takeIf { it.isNotEmpty() }
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES)
                val nowMs = System.currentTimeMillis()
                val (newHeader, primaryDek) = VaultCryptoEngine.createInitialHeader(
                    primaryPin = pPin,
                    decoyPin = normalizedDecoy,
                    signer = integritySigner,
                    nowMs = nowMs,
                )
                deleteKeystoreBioKey()
                storageGate.withSharedAccess {
                    if (headerFile.isFile) {
                        Arrays.fill(primaryDek, 0.toByte())
                        throw VaultException(
                            VaultCryptoEngine.ERR_VAULT_ALREADY_INITIALIZED,
                            "Vault is already initialized.",
                        )
                    }
                    writeHeaderAtomic(newHeader)
                }
                markHeaderBoundOnThisDevice()
                setActiveSession(VaultMode.PRIMARY, primaryDek)
                ErrorClassifier.DiagnosticRing.record("vault", "setup", "ok")

                if (enableBiometric && isBiometricAvailable()) {
                    val dekForBio = copyActiveDekForMode(VaultMode.PRIMARY)?.first
                    if (dekForBio != null) {
                        bindBiometricKeyWithPrompt(
                            primaryDekCopy = dekForBio,
                            title = "开启生物识别解锁",
                            subtitle = "验证指纹或面容以绑定隐私暗室",
                            onSuccess = {
                                vaultExecutor.execute {
                                    replySuccessOnce(replied, result, buildStatusMap())
                                }
                            },
                            onCancelledOrError = { _, _ ->
                                // 首次初始化时用户取消生物识别绑定，保留已完成的 PIN 暗室。
                                vaultExecutor.execute {
                                    replySuccessOnce(replied, result, buildStatusMap())
                                }
                            },
                        )
                        return@execute
                    }
                }
                replySuccessOnce(replied, result, buildStatusMap())
            } catch (error: Throwable) {
                replyErrorOnce(replied, result, "setup", error)
            }
        }
    }

    private fun handleUnlockWithPin(pin: String?): Map<String, Any> {
        val header = readHeaderOrNull()
            ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED, "Vault is not initialized.")
        val rawPin = pin ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_PIN, "PIN is required.")
        val nowMs = System.currentTimeMillis()
        val allowMigration = isCrossDeviceMigrationAllowed()
        val unlocked = VaultCryptoEngine.verifyPinAndUnlock(
            header = header,
            pin = rawPin,
            signer = integritySigner,
            nowMs = nowMs,
            allowCrossDeviceMigration = allowMigration,
            onHeaderUpdated = { updated ->
                storageGate.withSharedAccess {
                    writeHeaderAtomic(updated)
                }
                markHeaderBoundOnThisDevice()
            },
        )
        setActiveSession(unlocked.mode, unlocked.dek)
        ErrorClassifier.DiagnosticRing.record("vault", "unlock_pin", "ok")
        return buildStatusMap()
    }

    private fun handleChangePins(
        currentPrimaryPin: String?,
        newPrimaryPin: String?,
        newDecoyPin: String?,
    ): Map<String, Any> {
        val header = readHeaderOrNull()
            ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED, "Vault is not initialized.")
        val current = currentPrimaryPin
            ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_PIN, "Current PIN is required.")
        val nextPrimary = newPrimaryPin
            ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_PIN, "New PIN is required.")
        val normalizedDecoy = newDecoyPin?.takeIf { it.isNotEmpty() }

        ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES)
        val nowMs = System.currentTimeMillis()
        val allowMigration = isCrossDeviceMigrationAllowed()
        val currentMode = synchronized(sessionLock) { activeMode }

        // P1-1: 伪装模式下修改当前密码，仅验证并重封伪装 DEK，不动主密码/主 DEK 且绝不暴露双轨。
        if (currentMode == VaultMode.DECOY) {
            val (_, decoyDek) = VaultCryptoEngine.changeDecoyPinInDecoyMode(
                header = header,
                currentDecoyPin = current,
                newDecoyPin = nextPrimary,
                signer = integritySigner,
                nowMs = nowMs,
                allowCrossDeviceMigration = allowMigration,
                onHeaderUpdated = { updated ->
                    storageGate.withSharedAccess {
                        writeHeaderAtomic(updated)
                    }
                    markHeaderBoundOnThisDevice()
                },
            )
            setActiveSession(VaultMode.DECOY, decoyDek)
            ErrorClassifier.DiagnosticRing.record("vault", "change_pins", "ok")
            return buildStatusMap()
        }

        val (_, primaryDek) = VaultCryptoEngine.changePins(
            header = header,
            currentPrimaryPin = current,
            newPrimaryPin = nextPrimary,
            newDecoyPin = normalizedDecoy,
            existingDecoyDek = null,
            signer = integritySigner,
            nowMs = nowMs,
            allowCrossDeviceMigration = allowMigration,
            onHeaderUpdated = { updated ->
                storageGate.withSharedAccess {
                    writeHeaderAtomic(updated)
                }
                markHeaderBoundOnThisDevice()
            },
        )
        // 若当前已处于主密码解锁态，保持主密码解锁态并刷新内存副本；若在锁定态则不留明文 DEK。
        val keepPrimaryUnlocked = synchronized(sessionLock) { activeMode == VaultMode.PRIMARY }
        if (keepPrimaryUnlocked) {
            setActiveSession(VaultMode.PRIMARY, primaryDek)
        } else {
            Arrays.fill(primaryDek, 0.toByte())
        }
        ErrorClassifier.DiagnosticRing.record("vault", "change_pins", "ok")
        return buildStatusMap()
    }

    // =========================================================================
    // Android Keystore KEK_bio + BiometricPrompt
    // =========================================================================

    private fun isBiometricAvailable(): Boolean {
        return try {
            val manager = BiometricManager.from(activity)
            manager.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
                BiometricManager.BIOMETRIC_SUCCESS
        } catch (_: Throwable) {
            false
        }
    }

    private fun handleSetBiometricEnabled(enabled: Boolean, result: MethodChannel.Result) {
        val replied = AtomicBoolean(false)
        vaultExecutor.execute {
            try {
                val header = readHeaderOrNull()
                    ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED, "Vault is not initialized.")
                // P1-1: 伪装模式下不抛「私密暗室已锁定」穿帮，也不触碰主暗室生物识别密钥。
                val currentMode = synchronized(sessionLock) { activeMode }
                if (currentMode == VaultMode.DECOY) {
                    replySuccessOnce(replied, result, buildStatusMap())
                    return@execute
                }
                val session = copyActiveDekForMode(VaultMode.PRIMARY)
                    ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault must be unlocked first.")
                val dekCopy = session.first

                if (!enabled) {
                    Arrays.fill(dekCopy, 0.toByte())
                    deleteKeystoreBioKey()
                    val updated = VaultCryptoEngine.signHeader(header.copy(biometric = null), integritySigner)
                    storageGate.withSharedAccess {
                        writeHeaderAtomic(updated)
                    }
                    ErrorClassifier.DiagnosticRing.record("vault", "bio_disable", "ok")
                    replySuccessOnce(replied, result, buildStatusMap())
                    return@execute
                }

                if (!isBiometricAvailable()) {
                    Arrays.fill(dekCopy, 0.toByte())
                    throw VaultException(
                        VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                        "Strong biometric authentication is not available on this device.",
                    )
                }

                bindBiometricKeyWithPrompt(
                    primaryDekCopy = dekCopy,
                    title = "开启生物识别解锁",
                    subtitle = "验证指纹或面容以保护隐私暗室密钥",
                    onSuccess = {
                        vaultExecutor.execute {
                            ErrorClassifier.DiagnosticRing.record("vault", "bio_enable", "ok")
                            replySuccessOnce(replied, result, buildStatusMap())
                        }
                    },
                    onCancelledOrError = { code, message ->
                        ErrorClassifier.DiagnosticRing.record("vault", "bio_enable", code)
                        replyErrorCodeOnce(replied, result, code, message, null)
                    },
                )
            } catch (error: Throwable) {
                replyErrorOnce(replied, result, "bio_toggle", error)
            }
        }
    }

    private fun handleUnlockWithBiometric(
        title: String?,
        subtitle: String?,
        channelResult: MethodChannel.Result,
    ) {
        val replied = AtomicBoolean(false)
        vaultExecutor.execute {
            try {
                val header = readHeaderOrNull()
                    ?: throw VaultException(VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED, "Vault is not initialized.")
                // P1-3 + P1-2: 生物识别解锁前置校验防篡改 MAC 与冷却期，彻底杜绝冷却期生物识别绕过。
                VaultCryptoEngine.checkBiometricUnlockPreconditions(
                    header = header,
                    signer = integritySigner,
                    nowMs = System.currentTimeMillis(),
                    allowCrossDeviceMigration = isCrossDeviceMigrationAllowed(),
                    onHeaderUpdated = { penalized ->
                        storageGate.withSharedAccess {
                            writeHeaderAtomic(penalized)
                        }
                        markHeaderBoundOnThisDevice()
                    },
                )
                val bioBlob = header.biometric
                if (bioBlob == null || !isBiometricAvailable()) {
                    throw VaultException(
                        VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                        "Biometric unlock is not enabled or unavailable.",
                    )
                }
                val iv = VaultCryptoEngine.decodeBase64(bioBlob.ivBase64)
                val wrappedDek = VaultCryptoEngine.decodeBase64(bioBlob.wrappedBase64)
                val decryptCipher = try {
                    initBiometricDecryptCipher(iv)
                } catch (invalidated: KeyPermanentlyInvalidatedException) {
                    clearInvalidatedBiometricKey(header)
                    throw VaultException(
                        VaultCryptoEngine.ERR_BIOMETRIC_INVALIDATED,
                        "Biometric enrollment changed; please unlock with PIN.",
                        cause = invalidated,
                    )
                } catch (unrecoverable: UnrecoverableKeyException) {
                    clearInvalidatedBiometricKey(header)
                    throw VaultException(
                        VaultCryptoEngine.ERR_BIOMETRIC_INVALIDATED,
                        "Biometric key invalidated; please unlock with PIN.",
                        cause = unrecoverable,
                    )
                }

                runOnMainThread {
                    if (disposed || activity.isFinishing || activity.isDestroyed) {
                        replyErrorCodeOnce(
                            replied,
                            channelResult,
                            VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                            "Activity is not active for biometric prompt.",
                            null,
                        )
                        return@runOnMainThread
                    }
                    try {
                        cancelActiveBiometricPrompt()
                        val prompt = BiometricPrompt(
                            activity,
                            ContextCompat.getMainExecutor(activity),
                            object : BiometricPrompt.AuthenticationCallback() {
                                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                                    activeBiometricPrompt = null
                                    val authedCipher = result.cryptoObject?.cipher
                                    if (authedCipher == null) {
                                        replyErrorCodeOnce(
                                            replied,
                                            channelResult,
                                            VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                                            "Biometric crypto object missing.",
                                            null,
                                        )
                                        return
                                    }
                                    vaultExecutor.execute {
                                        try {
                                            val plainDek = authedCipher.doFinal(wrappedDek)
                                            if (plainDek.size != VaultCryptoEngine.DEK_SIZE_BYTES) {
                                                Arrays.fill(plainDek, 0.toByte())
                                                throw VaultException(
                                                    VaultCryptoEngine.ERR_CORRUPT_VAULT,
                                                    "Invalid biometric unwrapped DEK.",
                                                )
                                            }
                                            val currentHeader = readHeaderOrNull() ?: header
                                            val cleared = VaultCryptoEngine.signHeader(
                                                currentHeader.copy(
                                                    failedAttempts = 0,
                                                    lockoutUntilMs = 0L,
                                                    lastAttemptAtMs = System.currentTimeMillis(),
                                                ),
                                                integritySigner,
                                            )
                                            storageGate.withSharedAccess {
                                                writeHeaderAtomic(cleared)
                                            }
                                            setActiveSession(VaultMode.PRIMARY, plainDek)
                                            ErrorClassifier.DiagnosticRing.record("vault", "unlock_bio", "ok")
                                            replySuccessOnce(replied, channelResult, buildStatusMap())
                                        } catch (error: Throwable) {
                                            replyErrorOnce(replied, channelResult, "unlock_bio", error)
                                        }
                                    }
                                }

                                override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                                    activeBiometricPrompt = null
                                    val mappedCode = mapBiometricErrorCode(errorCode)
                                    ErrorClassifier.DiagnosticRing.record("vault", "unlock_bio", mappedCode)
                                    replyErrorCodeOnce(replied, channelResult, mappedCode, errString.toString(), null)
                                }
                            },
                        )
                        activeBiometricPrompt = prompt
                        val promptInfo = BiometricPrompt.PromptInfo.Builder()
                            .setTitle(title?.takeIf { it.isNotBlank() } ?: "解锁隐私暗室")
                            .setSubtitle(subtitle?.takeIf { it.isNotBlank() } ?: "验证生物识别以进入主暗室")
                            .setNegativeButtonText("使用密码")
                            .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                            .build()
                        prompt.authenticate(promptInfo, BiometricPrompt.CryptoObject(decryptCipher))
                    } catch (error: Throwable) {
                        activeBiometricPrompt = null
                        replyErrorOnce(replied, channelResult, "unlock_bio", error)
                    }
                }
            } catch (error: Throwable) {
                replyErrorOnce(replied, channelResult, "unlock_bio", error)
            }
        }
    }

    private fun bindBiometricKeyWithPrompt(
        primaryDekCopy: ByteArray,
        title: String,
        subtitle: String,
        onSuccess: () -> Unit,
        onCancelledOrError: (String, String) -> Unit,
    ) {
        val encryptCipher = try {
            createFreshBiometricKeyAndEncryptCipher()
        } catch (error: Throwable) {
            Arrays.fill(primaryDekCopy, 0.toByte())
            onCancelledOrError(
                VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                error.message ?: "Failed to initialize biometric key.",
            )
            return
        }

        runOnMainThread {
            if (disposed || activity.isFinishing || activity.isDestroyed) {
                Arrays.fill(primaryDekCopy, 0.toByte())
                onCancelledOrError(
                    VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                    "Activity is not active for biometric binding.",
                )
                return@runOnMainThread
            }
            try {
                cancelActiveBiometricPrompt()
                val prompt = BiometricPrompt(
                    activity,
                    ContextCompat.getMainExecutor(activity),
                    object : BiometricPrompt.AuthenticationCallback() {
                        override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                            activeBiometricPrompt = null
                            val authedCipher = result.cryptoObject?.cipher
                            if (authedCipher == null) {
                                Arrays.fill(primaryDekCopy, 0.toByte())
                                onCancelledOrError(
                                    VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                                    "Missing authenticated cipher for biometric enrollment.",
                                )
                                return
                            }
                            vaultExecutor.execute {
                                try {
                                    val wrapped = authedCipher.doFinal(primaryDekCopy)
                                    val iv = authedCipher.iv
                                    val header = readHeaderOrNull()
                                        ?: throw VaultException(
                                            VaultCryptoEngine.ERR_VAULT_NOT_INITIALIZED,
                                            "Vault header missing.",
                                        )
                                    val bioBlob = BioWrappedKeyBlob(
                                        ivBase64 = VaultCryptoEngine.encodeBase64(iv),
                                        wrappedBase64 = VaultCryptoEngine.encodeBase64(wrapped),
                                    )
                                    val updated = VaultCryptoEngine.signHeader(
                                        header.copy(biometric = bioBlob),
                                        integritySigner,
                                    )
                                    storageGate.withSharedAccess {
                                        writeHeaderAtomic(updated)
                                    }
                                    onSuccess()
                                } catch (error: Throwable) {
                                    onCancelledOrError(
                                        ErrorClassifier.classify(error, VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE),
                                        error.message ?: "Failed to save biometric key.",
                                    )
                                } finally {
                                    Arrays.fill(primaryDekCopy, 0.toByte())
                                }
                            }
                        }

                        override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                            activeBiometricPrompt = null
                            Arrays.fill(primaryDekCopy, 0.toByte())
                            deleteKeystoreBioKey()
                            onCancelledOrError(mapBiometricErrorCode(errorCode), errString.toString())
                        }
                    },
                )
                activeBiometricPrompt = prompt
                val promptInfo = BiometricPrompt.PromptInfo.Builder()
                    .setTitle(title)
                    .setSubtitle(subtitle)
                    .setNegativeButtonText("取消")
                    .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                    .build()
                prompt.authenticate(promptInfo, BiometricPrompt.CryptoObject(encryptCipher))
            } catch (error: Throwable) {
                activeBiometricPrompt = null
                Arrays.fill(primaryDekCopy, 0.toByte())
                deleteKeystoreBioKey()
                onCancelledOrError(
                    VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE,
                    error.message ?: "Biometric prompt failed.",
                )
            }
        }
    }

    private fun createFreshBiometricKeyAndEncryptCipher(): Cipher {
        deleteKeystoreBioKey()
        val keyGenerator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE_PROVIDER)
        val builder = KeyGenParameterSpec.Builder(
            BIO_KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
            .setRandomizedEncryptionRequired(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            builder.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            builder.setInvalidatedByBiometricEnrollment(true)
        }
        keyGenerator.init(builder.build())
        val secretKey = keyGenerator.generateKey()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secretKey)
        return cipher
    }

    private fun initBiometricDecryptCipher(iv: ByteArray): Cipher {
        val keyStore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        val secretKey = keyStore.getKey(BIO_KEY_ALIAS, null) as? SecretKey
            ?: throw UnrecoverableKeyException("Biometric Keystore entry missing")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, secretKey, GCMParameterSpec(VaultCryptoEngine.GCM_TAG_BITS, iv))
        return cipher
    }

    private fun clearInvalidatedBiometricKey(header: VaultHeaderData) {
        deleteKeystoreBioKey()
        try {
            val cleaned = VaultCryptoEngine.signHeader(header.copy(biometric = null), integritySigner)
            storageGate.withSharedAccess {
                writeHeaderAtomic(cleaned)
            }
        } catch (_: Exception) {
        }
    }

    private fun deleteKeystoreBioKey() {
        try {
            val ks = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
            if (ks.containsAlias(BIO_KEY_ALIAS)) {
                ks.deleteEntry(BIO_KEY_ALIAS)
            }
        } catch (_: Exception) {
        }
    }

    private fun mapBiometricErrorCode(errorCode: Int): String = when (errorCode) {
        BiometricPrompt.ERROR_USER_CANCELED,
        BiometricPrompt.ERROR_NEGATIVE_BUTTON,
        BiometricPrompt.ERROR_CANCELED,
        -> VaultCryptoEngine.ERR_BIOMETRIC_CANCELLED
        else -> VaultCryptoEngine.ERR_BIOMETRIC_UNAVAILABLE
    }

    private fun cancelActiveBiometricPrompt() {
        try {
            activeBiometricPrompt?.cancelAuthentication()
        } catch (_: Exception) {
        } finally {
            activeBiometricPrompt = null
        }
    }

    // =========================================================================
    // 加密状态文件读写（filesDir/vault_state_<mode>.enc）
    // =========================================================================

    private fun handleReadVaultState(): String? {
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val stateFile = stateFileForMode(mode)
            if (!stateFile.isFile) return null
            val raw = stateFile.readBytes()
            ensureSessionUnchanged(epoch)
            val json = try {
                VaultCryptoEngine.decryptVaultState(raw, dek, mode)
            } catch (error: AEADBadTagException) {
                throw VaultException(VaultCryptoEngine.ERR_CORRUPT_VAULT, "Vault state integrity check failed.", cause = error)
            }
            ensureSessionUnchanged(epoch)
            ErrorClassifier.DiagnosticRing.record("vault", "read_state", "ok")
            return json
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleWriteVaultState(json: String?): Boolean {
        val content = json ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "State JSON is required.")
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val encrypted = VaultCryptoEngine.encryptVaultState(content, dek, mode)
            ensureSessionUnchanged(epoch)
            storageGate.withSharedAccess {
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + encrypted.size.toLong())
                ensureSessionUnchanged(epoch)
                writeBytesAtomic(stateFileForMode(mode), encrypted)
            }
            ErrorClassifier.DiagnosticRing.record("vault", "write_state", "ok")
            return true
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    // =========================================================================
    // WYVM 媒体加解密、删除与零明文落盘内存解码
    // =========================================================================

    private fun handleEncryptFileIntoVault(
        sourcePath: String?,
        deleteSource: Boolean,
    ): Map<String, Any> {
        val cleanPath = sourcePath?.trim().orEmpty()
        if (cleanPath.isEmpty()) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "sourcePath is required.")
        }
        val sourceFile = validateReadableSourceFile(cleanPath)
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val sourceSize = sourceFile.length()
            val expectedOutBytes = VaultCryptoEngine.expectedWyvmEncryptedSize(
                sourceSize,
                VaultCryptoEngine.WYVM_DEFAULT_CHUNK_SIZE,
            )
            val vaultFileName = "${UUID.randomUUID()}.wyvm"
            val destFile = File(mediaDirForMode(mode), vaultFileName)
            var sourceSha256: String? = null
            val plainSize = storageGate.withSharedAccess {
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + expectedOutBytes)
                ensureSessionUnchanged(epoch)
                VaultCryptoEngine.encryptFileToWyvm(
                    sourceFile = sourceFile,
                    destFile = destFile,
                    dek = dek,
                    chunkSize = VaultCryptoEngine.WYVM_DEFAULT_CHUNK_SIZE,
                    atomicRename = ::androidAtomicRename,
                    onSourceSha256 = { sha -> sourceSha256 = sha },
                )
            }
            // P0-1: 加密入暗室后同步清除该源图在 cacheDir/thumb_cache/ 的明文 480px WebP 缩略图。
            sourceSha256?.let { sha ->
                VaultCryptoEngine.evictThumbnailsForSha256(appContext.cacheDir, sha)
            }
            if (deleteSource) {
                sourceFile.delete()
            }
            ErrorClassifier.DiagnosticRing.record("vault", "encrypt", "ok")
            return mapOf(
                "vaultFileName" to vaultFileName,
                "fileSizeBytes" to plainSize,
            )
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleDecryptFileFromVault(
        vaultFileName: String?,
        targetDir: String?,
        targetExtension: String?,
        deleteVaultFile: Boolean,
    ): Map<String, Any> {
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.")
        }
        if (!VaultCryptoEngine.isAllowedRestoreTargetDir(targetDir)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Unsupported restore targetDir.")
        }
        val safeName = vaultFileName!!
        val safeTargetDir = targetDir!!
        val safeExt = VaultCryptoEngine.sanitizeRestoreExtension(targetExtension, safeTargetDir)
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val wyvmFile = resolveVaultMediaFile(mode, safeName)
            if (!wyvmFile.isFile) {
                throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Vault media file not found.")
            }
            val header = readWyvmHeaderOnly(wyvmFile)
            val restoreDir = File(filesDir, safeTargetDir).apply { mkdirs() }
            val destFile = File(restoreDir, "${UUID.randomUUID()}.$safeExt")
            val restoredBytes = storageGate.withSharedAccess {
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + header.plainSize)
                ensureSessionUnchanged(epoch)
                try {
                    VaultCryptoEngine.decryptWyvmToFile(
                        sourceWyvmFile = wyvmFile,
                        destFile = destFile,
                        dek = dek,
                        atomicRename = ::androidAtomicRename,
                    )
                } catch (error: AEADBadTagException) {
                    throw VaultException(
                        VaultCryptoEngine.ERR_CORRUPT_VAULT,
                        "Vault media authentication failed.",
                        cause = error,
                    )
                }
            }
            if (deleteVaultFile) {
                wyvmFile.delete()
            }
            ErrorClassifier.DiagnosticRing.record("vault", "decrypt", "ok")
            return mapOf(
                "restoredPath" to destFile.absolutePath,
                "fileSizeBytes" to restoredBytes,
            )
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleDeleteVaultMedia(vaultFileName: String?): Boolean {
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.")
        }
        val (dek, mode, _) = copyActiveUnlockedSession()
        try {
            val file = resolveVaultMediaFile(mode, vaultFileName!!)
            return storageGate.withSharedAccess {
                if (!file.isFile) false else file.delete()
            }
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    // =========================================================================
    // V9.0 暗室留声语音 AES-256-GCM 同步加密迁移、受控临时解密与彻底抹除
    // =========================================================================

    /**
     * 将公开 `filesDir/user_voice/<voiceFileName>` 加密移入暗室当前分舱，
     * 加密落盘后立即抹除公开明文，杜绝 `user_voice/` 残留。
     */
    fun encryptVoiceToVault(
        voiceFileName: String,
        vaultId: String,
        deleteSource: Boolean = true,
    ): Map<String, Any> {
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val vaultFileName = storageGate.withSharedAccess {
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + VaultCryptoEngine.MAX_VOICE_FILE_BYTES.toLong())
                ensureSessionUnchanged(epoch)
                VaultCryptoEngine.encryptVoiceToVault(
                    filesDir = filesDir,
                    mode = mode,
                    dek = dek,
                    voiceFileName = voiceFileName,
                    vaultId = vaultId,
                    deleteSource = deleteSource,
                    atomicRename = ::androidAtomicRename,
                )
            }
            ErrorClassifier.DiagnosticRing.record("vault", "encrypt_voice", "ok")
            return mapOf(
                "ok" to true,
                "vaultFileName" to vaultFileName,
                "vaultId" to vaultId,
            )
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    /**
     * 将暗室语音密文解密还原回公开 `filesDir/user_voice/<voiceFileName>`，默认同步删除原密文。
     */
    fun decryptVoiceFromVaultToPublic(
        vaultId: String,
        voiceFileName: String,
        deleteVaultFile: Boolean = true,
    ): Map<String, Any> {
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val restoredFile = storageGate.withSharedAccess {
                ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES + VaultCryptoEngine.MAX_VOICE_FILE_BYTES.toLong())
                ensureSessionUnchanged(epoch)
                VaultCryptoEngine.decryptVoiceFromVaultToPublic(
                    filesDir = filesDir,
                    mode = mode,
                    dek = dek,
                    vaultId = vaultId,
                    voiceFileName = voiceFileName,
                    deleteVaultFile = deleteVaultFile,
                    atomicRename = ::androidAtomicRename,
                )
            }
            ErrorClassifier.DiagnosticRing.record("vault", "decrypt_voice", "ok")
            return mapOf(
                "ok" to true,
                "voiceFileName" to restoredFile.name,
                "restoredPath" to restoredFile.absolutePath,
                "fileSizeBytes" to restoredFile.length(),
            )
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    /**
     * 受控解密暗室语音至 `cacheDir/vault_voice_tmp/` 供 `VoiceNoteController` 瞬态播放。
     */
    fun decryptVoiceToTempForPlayback(
        vaultId: String,
        cacheDir: File = appContext.cacheDir,
    ): File {
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            ensureSessionUnchanged(epoch)
            val tempFile = VaultCryptoEngine.decryptVoiceToTempForPlayback(
                filesDir = filesDir,
                mode = mode,
                dek = dek,
                vaultId = vaultId,
                cacheDir = cacheDir,
                atomicRename = ::androidAtomicRename,
            )
            if (disposed || sessionEpoch.get() != epoch) {
                VaultCryptoEngine.secureDeletePlainFile(tempFile)
                throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault locked during voice decryption.")
            }
            return tempFile
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    /** 立即覆写并清空 `cacheDir/vault_voice_tmp/` 下全部临时解密语音明文。 */
    fun purgeVaultVoiceTemp(cacheDir: File = appContext.cacheDir): Int =
        VaultCryptoEngine.purgeVaultVoiceTemp(cacheDir)

    /** 删除暗室当前分舱内指定 `vaultId` 对应的语音密文文件。 */
    fun deleteVaultVoice(vaultId: String): Boolean {
        val (dek, mode, _) = copyActiveUnlockedSession()
        try {
            return storageGate.withSharedAccess {
                VaultCryptoEngine.deleteVaultVoice(filesDir, mode, vaultId)
            }
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    // =========================================================================
    // 可恢复暗室移入/移出事务日志与确定性私有暂存（阶段 2）
    // =========================================================================

    private fun handleBeginTransferJournal(
        opId: String?,
        direction: String?,
        requestedMode: String?,
        rawItemIds: Any?,
        phase: String?,
    ): Boolean {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val safeDirection = VaultTransferJournalEngine.validateDirection(direction)
        val safePhase = VaultTransferJournalEngine.validatePhase(phase ?: VaultTransferJournalEngine.PHASE_STAGING)
        val itemIds = parseOptionalStringList(rawItemIds, "itemIds") ?: emptyList()

        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            VaultTransferJournalEngine.requireUnlockedModeMatch(mode, requestedMode)
            val ok = storageGate.withSharedAccess {
                synchronized(journalLock) {
                    ensureSessionUnchanged(epoch)
                    ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES)
                    VaultTransferJournalEngine.beginJournal(
                        filesDir = filesDir,
                        opId = safeOpId,
                        direction = safeDirection,
                        activeMode = mode,
                        requestedMode = requestedMode,
                        itemIds = itemIds,
                        phase = safePhase,
                        nowMs = System.currentTimeMillis(),
                        atomicRename = ::androidAtomicRename,
                    )
                }
            }
            ErrorClassifier.DiagnosticRing.record("vault", "journal_begin", "ok")
            return ok
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleUpdateTransferJournal(
        opId: String?,
        phase: String?,
        rawStagingPaths: Any?,
        rawCleanupPaths: Any?,
    ): Boolean {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val safePhase = VaultTransferJournalEngine.validatePhase(phase)
        val stagingPaths = parseOptionalStringList(rawStagingPaths, "stagingPaths")
        val cleanupPaths = parseOptionalStringList(rawCleanupPaths, "cleanupPaths")

        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val updated = storageGate.withSharedAccess {
                synchronized(journalLock) {
                    ensureSessionUnchanged(epoch)
                    ensureFreeSpace(VaultCryptoEngine.MIN_FREE_SPACE_BYTES)
                    VaultTransferJournalEngine.updateJournal(
                        filesDir = filesDir,
                        opId = safeOpId,
                        activeMode = mode,
                        phase = safePhase,
                        stagingPaths = stagingPaths,
                        cleanupPaths = cleanupPaths,
                        nowMs = System.currentTimeMillis(),
                        atomicRename = ::androidAtomicRename,
                    )
                }
            }
            ErrorClassifier.DiagnosticRing.record("vault", "journal_update", "ok")
            return updated
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleReadTransferJournals(): List<Map<String, Any>> {
        val entries = synchronized(journalLock) {
            VaultTransferJournalEngine.readJournals(filesDir)
        }
        ErrorClassifier.DiagnosticRing.record("vault", "journal_read", "ok")
        return entries.map { it.toMap() }
    }

    private fun handleCompleteTransferJournal(opId: String?): Boolean {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val currentMode = synchronized(sessionLock) { activeMode }
        val removed = storageGate.withSharedAccess {
            synchronized(journalLock) {
                VaultTransferJournalEngine.completeJournal(
                    filesDir = filesDir,
                    opId = safeOpId,
                    activeMode = currentMode,
                    atomicRename = ::androidAtomicRename,
                )
            }
        }
        ErrorClassifier.DiagnosticRing.record("vault", "journal_complete", "ok")
        return removed
    }

    private fun handleStageEncryptFileIntoVault(
        opId: String?,
        photoId: String?,
        role: String?,
        sourcePath: String?,
    ): Map<String, Any> {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val safePhotoId = VaultTransferJournalEngine.validatePhotoId(photoId)
        val safeRole = VaultTransferJournalEngine.validateRole(role)
        val cleanPath = sourcePath?.trim().orEmpty()
        if (cleanPath.isEmpty()) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "sourcePath is required.")
        }
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val staged = storageGate.withSharedAccess {
                VaultTransferJournalEngine.stageEncryptFile(
                    filesDir = filesDir,
                    opId = safeOpId,
                    photoId = safePhotoId,
                    role = safeRole,
                    sourceFile = File(cleanPath),
                    dek = dek,
                    mode = mode,
                    ensureSpace = ::ensureFreeSpace,
                    onBeforeWrite = { ensureSessionUnchanged(epoch) },
                    atomicRename = ::androidAtomicRename,
                )
            }
            ErrorClassifier.DiagnosticRing.record("vault", "stage_encrypt", "ok")
            return staged.toMap()
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handlePublishStagedVaultFiles(
        opId: String?,
        rawVaultFileNames: Any?,
    ): Boolean {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val vaultFileNames = parseOptionalStringList(rawVaultFileNames, "vaultFileNames")
            ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "vaultFileNames is required.")
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val ok = storageGate.withSharedAccess {
                synchronized(journalLock) {
                    ensureSessionUnchanged(epoch)
                    VaultTransferJournalEngine.publishStagedVaultFiles(
                        filesDir = filesDir,
                        opId = safeOpId,
                        mode = mode,
                        vaultFileNames = vaultFileNames,
                        atomicRename = ::androidAtomicRename,
                    )
                }
            }
            ErrorClassifier.DiagnosticRing.record("vault", "publish_staged", "ok")
            return ok
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleCleanupStagedTransferFiles(opId: String?): Boolean {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val currentMode = synchronized(sessionLock) { activeMode }
        val cleaned = storageGate.withSharedAccess {
            synchronized(journalLock) {
                VaultTransferJournalEngine.cleanupStagingForOp(
                    filesDir = filesDir,
                    opId = safeOpId,
                    activeMode = currentMode,
                )
            }
        }
        ErrorClassifier.DiagnosticRing.record("vault", "cleanup_staged", "ok")
        return cleaned
    }

    private fun handleStageDecryptFileFromVault(
        opId: String?,
        photoId: String?,
        role: String?,
        vaultFileName: String?,
        targetDir: String?,
        targetExtension: String?,
    ): Map<String, Any> {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val safePhotoId = VaultTransferJournalEngine.validatePhotoId(photoId)
        val safeRole = VaultTransferJournalEngine.validateRole(role)
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.")
        }
        if (!VaultCryptoEngine.isAllowedRestoreTargetDir(targetDir)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Unsupported restore targetDir.")
        }
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val staged = storageGate.withSharedAccess {
                VaultTransferJournalEngine.stageDecryptFile(
                    filesDir = filesDir,
                    opId = safeOpId,
                    photoId = safePhotoId,
                    role = safeRole,
                    vaultFileName = vaultFileName!!,
                    targetDir = targetDir!!,
                    targetExtension = targetExtension,
                    dek = dek,
                    mode = mode,
                    ensureSpace = ::ensureFreeSpace,
                    onBeforeWrite = { ensureSessionUnchanged(epoch) },
                    atomicRename = ::androidAtomicRename,
                )
            }
            ErrorClassifier.DiagnosticRing.record("vault", "stage_decrypt", "ok")
            return staged.toMap()
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun handleCommitStagedRestoredFiles(
        opId: String?,
        rawFiles: Any?,
    ): List<String> {
        val safeOpId = VaultTransferJournalEngine.requireSafeOpId(opId)
        val filePairs = parseCommitFilePairs(rawFiles)
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val committed = storageGate.withSharedAccess {
                synchronized(journalLock) {
                    ensureSessionUnchanged(epoch)
                    VaultTransferJournalEngine.commitStagedRestoredFiles(
                        filesDir = filesDir,
                        opId = safeOpId,
                        activeMode = mode,
                        filePairs = filePairs,
                        atomicRename = ::androidAtomicRename,
                    )
                }
            }
            ErrorClassifier.DiagnosticRing.record("vault", "commit_restored", "ok")
            return committed
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun parseOptionalStringList(raw: Any?, key: String): List<String>? {
        if (raw == null) return null
        if (raw !is List<*>) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "$key must be a list of strings.")
        }
        return raw.map { item ->
            (item as? String)
                ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "$key must contain only strings.")
        }
    }

    private fun parseCommitFilePairs(raw: Any?): List<Pair<String, String>> {
        if (raw == null || raw !is List<*>) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "files must be a list.")
        }
        return raw.map { item ->
            val map = item as? Map<*, *>
                ?: throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "files entries must be maps.")
            val stagedPath = (map["stagedPath"] as? String)?.trim().orEmpty()
            val targetPath = (map["targetPath"] as? String)?.trim().orEmpty()
            if (stagedPath.isEmpty() || targetPath.isEmpty()) {
                throw VaultException(
                    VaultCryptoEngine.ERR_INVALID_ARGUMENT,
                    "Each commit file entry requires stagedPath and targetPath.",
                )
            }
            stagedPath to targetPath
        }
    }

    /**
     * 全内存解密暗室图片：严禁任何明文落盘！
     * - 若 `allowAnimated == true` 且文件明文 `<= 12MB` 且头部为 GIF/动画 WebP，原样返回明文字节；
     * - 否则按 `maxDimension` 降采样、校正 EXIF 旋转并压缩为严格 `< 750KB` 的 JPEG 返回。
     */
    private fun handleReadVaultImageBytes(
        vaultFileName: String?,
        maxDimension: Int?,
        allowAnimated: Boolean,
    ): ByteArray {
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.")
        }
        val targetMaxEdge = (maxDimension ?: DEFAULT_MAX_IMAGE_DIMENSION)
            .coerceIn(MIN_IMAGE_DIMENSION, MAX_IMAGE_DIMENSION)
        val (dek, mode, epoch) = copyActiveUnlockedSession()
        try {
            val wyvmFile = resolveVaultMediaFile(mode, vaultFileName!!)
            if (!wyvmFile.isFile) {
                throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Vault image file not found.")
            }
            WyvmRandomAccessReader(wyvmFile, dek, maxCachedChunks = 2).use { reader ->
                ensureSessionUnchanged(epoch)
                val plainSize = reader.size
                if (plainSize <= 0L) {
                    throw VaultException(ErrorClassifier.CODE_DECODE_FAILED, "Vault image is empty.")
                }

                // 1. 若允许动图且明文 <= 12MB，检查首块魔数判断是否透传 GIF / 动画 WebP 原字节。
                if (allowAnimated && plainSize <= VaultCryptoEngine.MAX_ANIMATED_PASSTHROUGH_BYTES) {
                    val probeLen = minOf(plainSize, 256L).toInt()
                    val probe = ByteArray(probeLen)
                    val isAnimated = try {
                        val read = reader.readAt(0L, probe, 0, probeLen)
                        read > 0 && VaultCryptoEngine.isAnimatedImageHeader(probe, read)
                    } finally {
                        Arrays.fill(probe, 0.toByte())
                    }
                    if (isAnimated) {
                        val fullBytes = ByteArray(plainSize.toInt())
                        var pos = 0
                        while (pos < fullBytes.size) {
                            ensureSessionUnchanged(epoch)
                            val n = reader.readAt(pos.toLong(), fullBytes, pos, fullBytes.size - pos)
                            if (n <= 0) {
                                Arrays.fill(fullBytes, 0.toByte())
                                throw AEADBadTagException("Truncated animated vault image")
                            }
                            pos += n
                        }
                        ensureSessionUnchanged(epoch)
                        return fullBytes
                    }
                }

                // 2. 静图或超 12MB 动图降级：通过 WyvmInputStream 零落盘内存降采样 + EXIF 旋转 + JPEG <750KB。
                val stream = WyvmInputStream(reader)
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeStream(stream, null, bounds)
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0) {
                    throw VaultException(ErrorClassifier.CODE_DECODE_FAILED, "Failed to decode vault image bounds.")
                }

                val orientation = try {
                    stream.seekToStart()
                    ExifInterface(stream).getAttributeInt(
                        ExifInterface.TAG_ORIENTATION,
                        ExifInterface.ORIENTATION_NORMAL,
                    )
                } catch (_: Exception) {
                    ExifInterface.ORIENTATION_NORMAL
                }

                val sampleSize = computeInSampleSize(bounds.outWidth, bounds.outHeight, targetMaxEdge)
                stream.seekToStart()
                val decodeOpts = BitmapFactory.Options().apply {
                    inSampleSize = sampleSize
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                }
                var bitmap = BitmapFactory.decodeStream(stream, null, decodeOpts)
                    ?: throw VaultException(ErrorClassifier.CODE_DECODE_FAILED, "Failed to decode vault bitmap.")

                try {
                    ensureSessionUnchanged(epoch)
                    bitmap = applyExifOrientation(bitmap, orientation)
                    bitmap = scaleDownIfNeeded(bitmap, targetMaxEdge)
                    ensureSessionUnchanged(epoch)
                    return compressBitmapUnderBudget(bitmap, VaultCryptoEngine.MAX_STILL_IMAGE_BYTES)
                } finally {
                    if (!bitmap.isRecycled) {
                        bitmap.recycle()
                    }
                }
            }
        } catch (error: AEADBadTagException) {
            throw VaultException(VaultCryptoEngine.ERR_CORRUPT_VAULT, "Vault image authentication failed.", cause = error)
        } finally {
            Arrays.fill(dek, 0.toByte())
        }
    }

    private fun computeInSampleSize(width: Int, height: Int, targetMaxEdge: Int): Int {
        var sample = 1
        var longest = maxOf(width, height)
        while (longest / 2 >= targetMaxEdge) {
            sample *= 2
            longest /= 2
        }
        return sample.coerceAtLeast(1)
    }

    private fun applyExifOrientation(source: Bitmap, orientation: Int): Bitmap {
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.preScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.preScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.postRotate(90f)
                matrix.preScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.postRotate(270f)
                matrix.preScale(-1f, 1f)
            }
            else -> return source
        }
        val transformed = Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
        if (transformed !== source) {
            source.recycle()
        }
        return transformed
    }

    private fun scaleDownIfNeeded(source: Bitmap, maxEdge: Int): Bitmap {
        val longest = maxOf(source.width, source.height)
        if (longest <= maxEdge) return source
        val scale = maxEdge.toFloat() / longest.toFloat()
        val targetW = (source.width * scale).toInt().coerceAtLeast(1)
        val targetH = (source.height * scale).toInt().coerceAtLeast(1)
        val scaled = Bitmap.createScaledBitmap(source, targetW, targetH, true)
        if (scaled !== source) {
            source.recycle()
        }
        return scaled
    }

    private fun compressBitmapUnderBudget(source: Bitmap, maxBytes: Int): ByteArray {
        val qualities = intArrayOf(88, 82, 74, 66, 56)
        var current = source
        var ownsCurrent = false
        try {
            for (scaleRound in 0..3) {
                for (q in qualities) {
                    val baos = ByteArrayOutputStream(64 * 1024)
                    current.compress(Bitmap.CompressFormat.JPEG, q, baos)
                    val bytes = baos.toByteArray()
                    if (bytes.size < maxBytes) {
                        return bytes
                    }
                }
                val nextW = (current.width * 0.75f).toInt().coerceAtLeast(64)
                val nextH = (current.height * 0.75f).toInt().coerceAtLeast(64)
                if (nextW == current.width && nextH == current.height) break
                val smaller = Bitmap.createScaledBitmap(current, nextW, nextH, true)
                if (ownsCurrent && smaller !== current && !current.isRecycled) {
                    current.recycle()
                }
                current = smaller
                ownsCurrent = (smaller !== source)
            }
            val fallback = ByteArrayOutputStream(32 * 1024)
            current.compress(Bitmap.CompressFormat.JPEG, 50, fallback)
            return fallback.toByteArray()
        } finally {
            if (ownsCurrent && !current.isRecycled) {
                current.recycle()
            }
        }
    }

    // =========================================================================
    // 零明文落盘暗室音视频流式播放（VaultMediaDataSource + MediaPlayer）
    // =========================================================================

    private fun handleOpenVaultVideo(
        vaultFileName: String?,
        muted: Boolean,
        looping: Boolean,
        result: MethodChannel.Result,
    ) {
        val replied = AtomicBoolean(false)
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            replyErrorCodeOnce(replied, result, VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.", null)
            return
        }
        val registry = textureRegistry
        if (registry == null) {
            replyErrorCodeOnce(replied, result, ErrorClassifier.CODE_IO_ERROR, "TextureRegistry unavailable.", null)
            return
        }

        vaultExecutor.execute {
            val (dek, mode, epoch) = try {
                copyActiveUnlockedSession()
            } catch (error: Throwable) {
                replyErrorOnce(replied, result, "video_open", error)
                return@execute
            }

            var metaWidth = 0
            var metaHeight = 0
            var metaDurationMs = 0
            var playerDataSource: VaultMediaDataSource? = null
            try {
                val wyvmFile = resolveVaultMediaFile(mode, vaultFileName!!)
                if (!wyvmFile.isFile) {
                    throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Vault video file not found.")
                }

                // 在后台线程用独立 VaultMediaDataSource 读取旋转和尺寸元数据，绝不阻塞主线程。
                val probeSource = VaultMediaDataSource(wyvmFile, dek, maxCachedChunks = 2)
                val retriever = MediaMetadataRetriever()
                try {
                    retriever.setDataSource(probeSource)
                    val rawW = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
                    val rawH = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
                    val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
                    metaDurationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toIntOrNull() ?: 0
                    if (rotation == 90 || rotation == 270) {
                        metaWidth = rawH
                        metaHeight = rawW
                    } else {
                        metaWidth = rawW
                        metaHeight = rawH
                    }
                } catch (_: Exception) {
                } finally {
                    try {
                        retriever.release()
                    } catch (_: Exception) {
                    }
                    probeSource.close()
                }

                ensureSessionUnchanged(epoch)
                playerDataSource = VaultMediaDataSource(wyvmFile, dek, maxCachedChunks = 4)
            } catch (error: Throwable) {
                playerDataSource?.close()
                replyErrorOnce(replied, result, "video_open", error)
                return@execute
            } finally {
                Arrays.fill(dek, 0.toByte())
            }

            val readyDataSource = playerDataSource
            runOnMainThread {
                if (disposed || sessionEpoch.get() != epoch) {
                    readyDataSource.close()
                    replyErrorCodeOnce(replied, result, VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault locked during video open.", null)
                    return@runOnMainThread
                }
                releaseVideoSessionLocked("Superseded by a newer vault video open request")

                var textureEntry: TextureRegistry.SurfaceTextureEntry? = null
                var surface: Surface? = null
                var mediaPlayer: MediaPlayer? = null
                try {
                    textureEntry = registry.createSurfaceTexture()
                    surface = Surface(textureEntry.surfaceTexture())
                    mediaPlayer = MediaPlayer()

                    val session = VideoPlayerSession(
                        textureEntry = textureEntry,
                        surface = surface,
                        mediaPlayer = mediaPlayer,
                        dataSource = readyDataSource,
                        muted = muted,
                        pendingPrepareResult = result,
                    )
                    session.displayWidth = metaWidth
                    session.displayHeight = metaHeight
                    session.durationMs = metaDurationMs
                    activeVideoSession = session

                    mediaPlayer.setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                            .build(),
                    )
                    mediaPlayer.setSurface(surface)
                    mediaPlayer.isLooping = looping
                    applyPlayerVolume(mediaPlayer, muted)

                    mediaPlayer.setOnPreparedListener { mp ->
                        if (activeVideoSession !== session || session.disposed || sessionEpoch.get() != epoch) {
                            return@setOnPreparedListener
                        }
                        session.prepared = true
                        applyPlayerVolume(mp, session.muted)
                        if (session.displayWidth <= 0 || session.displayHeight <= 0) {
                            session.displayWidth = mp.videoWidth.coerceAtLeast(0)
                            session.displayHeight = mp.videoHeight.coerceAtLeast(0)
                        }
                        if (session.durationMs <= 0) {
                            session.durationMs = safeDuration(mp)
                        }
                        if (session.prepareReplied.compareAndSet(false, true)) {
                            val pending = session.pendingPrepareResult
                            session.pendingPrepareResult = null
                            if (replied.compareAndSet(false, true)) {
                                ErrorClassifier.DiagnosticRing.record("vault", "video_open", "ok")
                                pending?.success(
                                    mapOf(
                                        "textureId" to session.textureId,
                                        "width" to session.displayWidth,
                                        "height" to session.displayHeight,
                                        "durationMs" to session.durationMs,
                                    ),
                                )
                            }
                        }
                    }

                    mediaPlayer.setOnErrorListener { _, what, extra ->
                        if (activeVideoSession !== session || session.disposed) return@setOnErrorListener true
                        ErrorClassifier.DiagnosticRing.record("vault", "video_play", ErrorClassifier.CODE_DECODE_FAILED)
                        if (session.prepareReplied.compareAndSet(false, true)) {
                            val pending = session.pendingPrepareResult
                            session.pendingPrepareResult = null
                            releaseVideoSessionResources(session)
                            if (activeVideoSession === session) {
                                activeVideoSession = null
                            }
                            if (replied.compareAndSet(false, true)) {
                                pending?.error(
                                    ErrorClassifier.CODE_DECODE_FAILED,
                                    "Vault video MediaPlayer error (what=$what, extra=$extra)",
                                    null,
                                )
                            }
                        }
                        true
                    }

                    mediaPlayer.setDataSource(readyDataSource)
                    mediaPlayer.prepareAsync()
                } catch (error: Throwable) {
                    val existing = activeVideoSession
                    if (existing != null && existing.mediaPlayer === mediaPlayer) {
                        existing.pendingPrepareResult = null
                        releaseVideoSessionResources(existing)
                        activeVideoSession = null
                    } else {
                        try { mediaPlayer?.reset() } catch (_: Exception) {}
                        try { mediaPlayer?.release() } catch (_: Exception) {}
                        try { surface?.release() } catch (_: Exception) {}
                        try { textureEntry?.release() } catch (_: Exception) {}
                        readyDataSource.close()
                    }
                    replyErrorOnce(replied, result, "video_open", error)
                }
            }
        }
    }

    private fun handlePlayVaultVideo(textureId: Long?): Boolean {
        val session = activeVideoSession ?: return false
        if (session.disposed || !session.prepared) return false
        if (textureId != null && session.textureId != textureId) return false
        return try {
            applyPlayerVolume(session.mediaPlayer, session.muted)
            if (!session.mediaPlayer.isPlaying) {
                session.mediaPlayer.start()
            }
            true
        } catch (_: IllegalStateException) {
            false
        }
    }

    private fun handlePauseVaultVideo(textureId: Long?): Boolean {
        val session = activeVideoSession ?: return false
        if (session.disposed || !session.prepared) return false
        if (textureId != null && session.textureId != textureId) return false
        return try {
            if (session.mediaPlayer.isPlaying) {
                session.mediaPlayer.pause()
            }
            true
        } catch (_: IllegalStateException) {
            false
        }
    }

    private fun handleSetVaultVideoMuted(textureId: Long?, muted: Boolean): Boolean {
        val session = activeVideoSession ?: return false
        if (session.disposed) return false
        if (textureId != null && session.textureId != textureId) return false
        session.muted = muted
        return try {
            applyPlayerVolume(session.mediaPlayer, muted)
            true
        } catch (_: IllegalStateException) {
            false
        }
    }

    private fun handleDisposeVaultVideo(textureId: Long?): Boolean {
        val session = activeVideoSession ?: return false
        if (textureId != null && session.textureId != textureId) return false
        releaseVideoSessionLocked("Disposed by caller")
        return true
    }

    private fun handlePlayVaultAudio(
        vaultFileName: String?,
        looping: Boolean,
        result: MethodChannel.Result,
    ) {
        val replied = AtomicBoolean(false)
        if (!VaultCryptoEngine.isSafeVaultFileName(vaultFileName)) {
            replyErrorCodeOnce(replied, result, VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Invalid vaultFileName.", null)
            return
        }
        vaultExecutor.execute {
            val (dek, mode, epoch) = try {
                copyActiveUnlockedSession()
            } catch (error: Throwable) {
                replyErrorOnce(replied, result, "audio_play", error)
                return@execute
            }

            val dataSource = try {
                val wyvmFile = resolveVaultMediaFile(mode, vaultFileName!!)
                if (!wyvmFile.isFile) {
                    throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Vault audio file not found.")
                }
                VaultMediaDataSource(wyvmFile, dek, maxCachedChunks = 4)
            } catch (error: Throwable) {
                replyErrorOnce(replied, result, "audio_play", error)
                return@execute
            } finally {
                Arrays.fill(dek, 0.toByte())
            }

            runOnMainThread {
                if (disposed || sessionEpoch.get() != epoch) {
                    dataSource.close()
                    replyErrorCodeOnce(replied, result, VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault locked during audio open.", null)
                    return@runOnMainThread
                }
                releaseAudioSessionLocked()
                var player: MediaPlayer? = null
                try {
                    player = MediaPlayer()
                    val session = AudioPlayerSession(player, dataSource, result)
                    activeAudioSession = session

                    player.setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                            .build(),
                    )
                    player.isLooping = looping
                    player.setOnPreparedListener { mp ->
                        if (activeAudioSession !== session || session.disposed || sessionEpoch.get() != epoch) {
                            if (session.playReplied.compareAndSet(false, true)) {
                                val pending = session.pendingPlayResult
                                session.pendingPlayResult = null
                                if (replied.compareAndSet(false, true)) {
                                    pending?.success(false)
                                }
                            }
                            return@setOnPreparedListener
                        }
                        try {
                            mp.start()
                            ErrorClassifier.DiagnosticRing.record("vault", "audio_play", "ok")
                            if (session.playReplied.compareAndSet(false, true)) {
                                val pending = session.pendingPlayResult
                                session.pendingPlayResult = null
                                if (replied.compareAndSet(false, true)) {
                                    pending?.success(true)
                                }
                            }
                        } catch (error: Throwable) {
                            session.playReplied.set(true)
                            session.pendingPlayResult = null
                            releaseAudioSessionLocked()
                            replyErrorOnce(replied, result, "audio_play", error)
                        }
                    }
                    player.setOnErrorListener { _, what, extra ->
                        if (activeAudioSession !== session || session.disposed) return@setOnErrorListener true
                        session.playReplied.set(true)
                        session.pendingPlayResult = null
                        releaseAudioSessionLocked()
                        replyErrorCodeOnce(
                            replied,
                            result,
                            ErrorClassifier.CODE_DECODE_FAILED,
                            "Vault audio MediaPlayer error (what=$what, extra=$extra)",
                            null,
                        )
                        true
                    }
                    player.setDataSource(dataSource)
                    player.prepareAsync()
                } catch (error: Throwable) {
                    val existing = activeAudioSession
                    if (existing != null && existing.mediaPlayer === player) {
                        existing.playReplied.set(true)
                        existing.pendingPlayResult = null
                        releaseAudioSessionLocked()
                    } else {
                        try { player?.reset() } catch (_: Exception) {}
                        try { player?.release() } catch (_: Exception) {}
                        dataSource.close()
                    }
                    replyErrorOnce(replied, result, "audio_play", error)
                }
            }
        }
    }

    private fun releaseVideoSessionLocked(cancelMessage: String) {
        val session = activeVideoSession ?: return
        activeVideoSession = null
        if (session.prepareReplied.compareAndSet(false, true)) {
            val pending = session.pendingPrepareResult
            session.pendingPrepareResult = null
            pending?.error(ErrorClassifier.CODE_CANCELLED, cancelMessage, null)
        } else {
            session.pendingPrepareResult = null
        }
        releaseVideoSessionResources(session)
    }

    private fun releaseVideoSessionResources(session: VideoPlayerSession) {
        if (session.disposed) return
        session.disposed = true
        try {
            if (session.prepared && session.mediaPlayer.isPlaying) {
                session.mediaPlayer.stop()
            }
        } catch (_: Exception) {
        }
        try { session.mediaPlayer.setSurface(null) } catch (_: Exception) {}
        try { session.mediaPlayer.reset() } catch (_: Exception) {}
        try { session.mediaPlayer.release() } catch (_: Exception) {}
        try { session.surface.release() } catch (_: Exception) {}
        try { session.textureEntry.release() } catch (_: Exception) {}
        session.dataSource.close()
    }

    private fun releaseAudioSessionLocked() {
        val session = activeAudioSession ?: return
        activeAudioSession = null
        // P1-10 / P2-2: 立即结束在途 playVaultAudio 的挂起 Result，绝不让 Dart Future 永久挂起。
        if (session.playReplied.compareAndSet(false, true)) {
            val pending = session.pendingPlayResult
            session.pendingPlayResult = null
            pending?.success(false)
        } else {
            session.pendingPlayResult = null
        }
        if (session.disposed) return
        session.disposed = true
        try {
            if (session.mediaPlayer.isPlaying) {
                session.mediaPlayer.stop()
            }
        } catch (_: Exception) {
        }
        try { session.mediaPlayer.reset() } catch (_: Exception) {}
        try { session.mediaPlayer.release() } catch (_: Exception) {}
        session.dataSource.close()
    }

    private fun applyPlayerVolume(player: MediaPlayer, muted: Boolean) {
        val vol = if (muted) 0f else 1f
        player.setVolume(vol, vol)
    }

    private fun safeDuration(player: MediaPlayer): Int = try {
        player.duration.coerceAtLeast(0)
    } catch (_: IllegalStateException) {
        0
    }

    // =========================================================================
    // 内部会话管理、文件系统安全与线程辅助
    // =========================================================================

    private fun setActiveSession(mode: VaultMode, newDek: ByteArray) {
        synchronized(sessionLock) {
            activeDek?.let { Arrays.fill(it, 0.toByte()) }
            activeDek = newDek
            activeMode = mode
            sessionEpoch.incrementAndGet()
        }
        syncScreenSecureFlagOnMainThread()
    }

    internal fun isVaultUnlocked(): Boolean = synchronized(sessionLock) {
        activeDek != null && activeMode != VaultMode.NONE
    }

    /** 供火漆信封等本应用原生模块在暗室已解锁时获取短期 DEK 副本（调用方用毕须立即 Arrays.fill 清零）。 */
    internal fun copyUnlockedSessionOrNull(): Pair<ByteArray, VaultMode>? = synchronized(sessionLock) {
        val dek = activeDek ?: return null
        val mode = activeMode
        if (mode == VaultMode.NONE) return null
        dek.copyOf() to mode
    }

    internal fun shouldApplyScreenSecureFlag(): Boolean =
        isScreenSecureEnabled() || isVaultUnlocked()

    private fun syncScreenSecureFlagOnMainThread() {
        mainHandler.removeCallbacks(pendingScreenSecureSyncRunnable)
        applyScreenSecureFlagOnMainThread(shouldApplyScreenSecureFlag())
    }

    /**
     * 仅在用户主动拨动防截屏开关时延迟 190ms 同步 Window FLAG_SECURE：
     * 让 Flutter 滑块动画先 60/120fps 完整播完，避免 Android SurfaceFlinger 重配打断动画卡帧。
     */
    private fun scheduleScreenSecureSyncAfterAnimation() {
        mainHandler.removeCallbacks(pendingScreenSecureSyncRunnable)
        mainHandler.postDelayed(pendingScreenSecureSyncRunnable, 190L)
    }

    private fun clearInMemoryKeyAndLock() {
        synchronized(sessionLock) {
            activeDek?.let { Arrays.fill(it, 0.toByte()) }
            activeDek = null
            activeMode = VaultMode.NONE
            sessionEpoch.incrementAndGet()
        }
    }

    private fun copyActiveUnlockedSession(): Triple<ByteArray, VaultMode, Long> {
        synchronized(sessionLock) {
            val dek = activeDek
            val mode = activeMode
            if (dek == null || mode == VaultMode.NONE) {
                throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault is locked.")
            }
            return Triple(dek.copyOf(), mode, sessionEpoch.get())
        }
    }

    private fun copyActiveDekForMode(requiredMode: VaultMode): Pair<ByteArray, Long>? {
        synchronized(sessionLock) {
            val dek = activeDek ?: return null
            if (activeMode != requiredMode) return null
            return dek.copyOf() to sessionEpoch.get()
        }
    }

    private fun ensureSessionUnchanged(expectedEpoch: Long) {
        if (disposed || sessionEpoch.get() != expectedEpoch) {
            throw VaultException(VaultCryptoEngine.ERR_VAULT_LOCKED, "Vault session changed or locked.")
        }
    }

    private fun isScreenSecureEnabled(): Boolean = prefs.getBoolean(PREF_SCREEN_SECURE, false)

    private fun isCrossDeviceMigrationAllowed(): Boolean =
        !prefs.getBoolean(PREF_HEADER_BOUND, false) || prefs.getBoolean(PREF_MIGRATION_PENDING, false)

    private fun markHeaderBoundOnThisDevice() {
        prefs.edit()
            .putBoolean(PREF_HEADER_BOUND, true)
            .putBoolean(PREF_MIGRATION_PENDING, false)
            .apply()
    }

    private fun applyScreenSecureFlagOnMainThread(enabled: Boolean) {
        runOnMainThread {
            if (activity.isDestroyed) return@runOnMainThread
            if (lastAppliedScreenSecureFlag == enabled) return@runOnMainThread
            lastAppliedScreenSecureFlag = enabled
            if (enabled) {
                activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
            } else {
                activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            }
        }
    }

    private fun stateFileForMode(mode: VaultMode): File =
        File(filesDir, "vault_state_${mode.wireValue}.enc")

    private fun mediaDirForMode(mode: VaultMode): File =
        File(File(filesDir, VAULT_MEDIA_DIR), mode.wireValue).apply { mkdirs() }

    private fun resolveVaultMediaFile(mode: VaultMode, vaultFileName: String): File {
        val dir = mediaDirForMode(mode)
        val candidate = File(dir, vaultFileName)
        val dirCanon = dir.canonicalPath
        val fileCanon = candidate.canonicalPath
        if (!fileCanon.startsWith("$dirCanon${File.separator}")) {
            throw VaultException(VaultCryptoEngine.ERR_INVALID_ARGUMENT, "Vault path escapes media directory.")
        }
        return candidate
    }

    private fun validateReadableSourceFile(sourcePath: String): File {
        val file = File(sourcePath)
        if (!file.isFile) {
            throw VaultException(VaultCryptoEngine.ERR_FILE_NOT_FOUND, "Source media file does not exist.")
        }
        // P0-3: 严格收紧至 user_photos/ 与 user_audio/ 单层合法文件，禁止任何跨分舱或状态文件访问。
        if (!VaultCryptoEngine.isAllowedEncryptSourceFile(file, filesDir)) {
            throw VaultException(
                ErrorClassifier.CODE_PERMISSION_DENIED,
                "Source path must be a direct file inside user_photos or user_audio.",
            )
        }
        return file.canonicalFile
    }

    private fun readWyvmHeaderOnly(file: File): WyvmHeader {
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

    private fun readHeaderOrNull(): VaultHeaderData? {
        if (!headerFile.isFile) return null
        val raw = headerFile.readText(StandardCharsets.UTF_8)
        return VaultCryptoEngine.parseHeader(raw)
    }

    private fun writeHeaderAtomic(header: VaultHeaderData) {
        val bytes = VaultCryptoEngine.serializeHeader(header).toByteArray(StandardCharsets.UTF_8)
        writeBytesAtomic(headerFile, bytes)
    }

    private fun writeBytesAtomic(target: File, data: ByteArray) {
        val parent = target.parentFile
        if (parent != null && !parent.isDirectory && !parent.mkdirs()) {
            throw IOException("Failed to create parent directory")
        }
        val tmp = File(parent ?: filesDir, "${target.name}.tmp.${UUID.randomUUID()}")
        var committed = false
        try {
            FileOutputStream(tmp).use { fos ->
                fos.write(data)
                fos.flush()
                fos.fd.sync()
            }
            androidAtomicRename(tmp, target)
            committed = true
        } finally {
            if (!committed) {
                tmp.delete()
            }
        }
    }

    private fun androidAtomicRename(src: File, dst: File) {
        Os.rename(src.absolutePath, dst.absolutePath)
    }

    private fun ensureFreeSpace(requiredBytes: Long) {
        if (!filesDir.isDirectory) {
            filesDir.mkdirs()
        }
        val available = filesDir.usableSpace
        if (available < requiredBytes) {
            throw VaultException(ErrorClassifier.CODE_DISK_FULL, "Insufficient storage space for vault operation.")
        }
    }

    private fun submitVaultTask(
        result: MethodChannel.Result,
        action: String,
        block: () -> Any?,
    ) {
        val replied = AtomicBoolean(false)
        try {
            vaultExecutor.execute {
                try {
                    val value = block()
                    replySuccessOnce(replied, result, value)
                } catch (error: Throwable) {
                    replyErrorOnce(replied, result, action, error)
                }
            }
        } catch (error: Throwable) {
            replyErrorOnce(replied, result, action, error)
        }
    }

    private fun replySuccessOnce(replied: AtomicBoolean, result: MethodChannel.Result, value: Any?) {
        if (!replied.compareAndSet(false, true)) return
        runOnMainThread {
            result.success(value)
        }
    }

    private fun replyErrorOnce(
        replied: AtomicBoolean,
        result: MethodChannel.Result,
        action: String,
        error: Throwable,
    ) {
        val code = if (error is VaultException) {
            error.errorCode
        } else {
            ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
        }
        val details = (error as? VaultException)?.details
        ErrorClassifier.DiagnosticRing.record("vault", action, code)
        replyErrorCodeOnce(replied, result, code, error.message ?: code, details)
    }

    private fun replyErrorCodeOnce(
        replied: AtomicBoolean,
        result: MethodChannel.Result,
        code: String,
        message: String,
        details: Map<String, Any>?,
    ) {
        if (!replied.compareAndSet(false, true)) return
        runOnMainThread {
            result.error(code, message, details)
        }
    }

    private fun runOnMainThread(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            action()
        } else {
            mainHandler.post(action)
        }
    }
}
