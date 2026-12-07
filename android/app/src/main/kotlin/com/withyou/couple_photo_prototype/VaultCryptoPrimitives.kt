package com.withyou.couple_photo_prototype

import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Arrays
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * 暗室纯密码学原语与校验协作者（从 `VaultSecurityController.kt` 领域拆离，零 Android 依赖）。
 *
 * 职责边界：
 * - 安全随机数、内存密钥覆写清零、常时比较；
 * - API 24+ 兼容 RFC 4648 Base64 编解码；
 * - PBKDF2-HMAC-SHA256 密钥派生与 AES-256-GCM AEAD 加密/解密；
 * - PIN 格式、安全文件名、留声 M4A 魔数头校验与防爆破指数退避冷却计算。
 */
object VaultCryptoPrimitives {
    const val PBKDF2_ITERATIONS = 120_000
    const val PBKDF2_ALGORITHM = "PBKDF2WithHmacSHA256"
    const val SALT_SIZE_BYTES = 16
    const val DEK_SIZE_BYTES = 32
    const val GCM_NONCE_BYTES = 12
    const val GCM_TAG_BYTES = 16
    const val GCM_TAG_BITS = 128

    const val COOLDOWN_5_ATTEMPTS_MS = 30_000L
    const val COOLDOWN_6_ATTEMPTS_MS = 60_000L
    const val COOLDOWN_7_PLUS_ATTEMPTS_MS = 300_000L
    const val CLOCK_ROLLBACK_TOLERANCE_MS = 60_000L

    const val USER_VOICE_DIR_NAME = "user_voice"

    private const val BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    private val BASE64_DECODE_TABLE = IntArray(128) { -1 }.apply {
        for (i in BASE64_ALPHABET.indices) {
            this[BASE64_ALPHABET[i].code] = i
        }
    }

    private val PIN_REGEX = Regex("""^[0-9]{4,8}$""")
    private val SAFE_VAULT_FILE_REGEX = Regex("""^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$""")
    private val SAFE_VAULT_VOICE_ID_REGEX = Regex("""^[a-zA-Z0-9][a-zA-Z0-9._-]{0,95}$""")
    private val VALID_PUBLIC_VOICE_FILE_REGEX = Regex("""^vn_[a-zA-Z0-9_-]{8,64}\.m4a$""")
    private val SAFE_EXT_REGEX = Regex("""^[a-zA-Z0-9]{1,10}$""")
    private val ALLOWED_VOICE_M4A_BRANDS = setOf(
        "m4a ", "m4b ", "m4p ", "m4v ", "mp4a", "mp41", "mp42",
        "isom", "iso2", "iso5", "iso6", "dash", "3gp4", "3gp5", "3gp6", "3g2a", "qt  ",
    )

    private val secureRandom = SecureRandom()

    fun randomBytes(length: Int): ByteArray {
        require(length >= 0) { "length must be non-negative" }
        val out = ByteArray(length)
        if (length > 0) secureRandom.nextBytes(out)
        return out
    }

    fun zeroize(vararg arrays: ByteArray?) {
        for (arr in arrays) {
            if (arr != null) Arrays.fill(arr, 0.toByte())
        }
    }

    fun zeroizeChars(chars: CharArray?) {
        if (chars != null) Arrays.fill(chars, '\u0000')
    }

    fun constantTimeEquals(a: ByteArray, b: ByteArray): Boolean = MessageDigest.isEqual(a, b)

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

    /** 严格 RFC 4648 Base64 解码；长度或字符非法时返回 `null`。 */
    fun decodeBase64OrNull(raw: String): ByteArray? {
        val cleaned = raw.filterNot { it == '\r' || it == '\n' || it == ' ' || it == '\t' }
        if (cleaned.isEmpty()) return ByteArray(0)
        if (cleaned.length % 4 != 0) return null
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
            val c0 = decodeBase64CharOrNeg(cleaned[i])
            val c1 = decodeBase64CharOrNeg(cleaned[i + 1])
            if (c0 < 0 || c1 < 0) return null
            val ch2 = cleaned[i + 2]
            val ch3 = cleaned[i + 3]
            val isLastQuad = (i + 4 == cleaned.length)
            val c2 = if (ch2 == '=' && isLastQuad && ch3 == '=') 0 else decodeBase64CharOrNeg(ch2)
            val c3 = if (ch3 == '=' && isLastQuad) 0 else decodeBase64CharOrNeg(ch3)
            if (c2 < 0 || c3 < 0) return null
            // 严校验规范 RFC 4648 末尾填充低位必须为 0，消除非规范延展性
            if (isLastQuad) {
                if (ch2 == '=' && ch3 == '=' && (c1 and 0x0F) != 0) return null
                if (ch2 != '=' && ch3 == '=' && (c2 and 0x03) != 0) return null
            }
            val triple = (c0 shl 18) or (c1 shl 12) or (c2 shl 6) or c3
            if (outIdx < outLen) out[outIdx++] = ((triple ushr 16) and 0xFF).toByte()
            if (outIdx < outLen) out[outIdx++] = ((triple ushr 8) and 0xFF).toByte()
            if (outIdx < outLen) out[outIdx++] = (triple and 0xFF).toByte()
            i += 4
        }
        return out
    }

    private fun decodeBase64CharOrNeg(ch: Char): Int {
        val code = ch.code
        return if (code in 0..127) BASE64_DECODE_TABLE[code] else -1
    }

    fun derivePinKek(
        pin: String,
        salt: ByteArray,
        iterations: Int = PBKDF2_ITERATIONS,
    ): ByteArray {
        val chars = pin.toCharArray()
        val spec = PBEKeySpec(chars, salt, iterations, DEK_SIZE_BYTES * 8)
        return try {
            val factory = SecretKeyFactory.getInstance(PBKDF2_ALGORITHM)
            factory.generateSecret(spec).encoded
        } finally {
            spec.clearPassword()
            zeroizeChars(chars)
        }
    }

    fun aesGcmEncrypt(
        key: ByteArray,
        iv: ByteArray,
        plaintext: ByteArray,
        aad: ByteArray? = null,
    ): ByteArray {
        require(key.size == DEK_SIZE_BYTES) { "AES-256 key must be $DEK_SIZE_BYTES bytes" }
        require(iv.size == GCM_NONCE_BYTES) { "GCM nonce must be $GCM_NONCE_BYTES bytes" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
        if (aad != null && aad.isNotEmpty()) {
            cipher.updateAAD(aad)
        }
        return cipher.doFinal(plaintext)
    }

    fun aesGcmDecrypt(
        key: ByteArray,
        iv: ByteArray,
        ciphertext: ByteArray,
        aad: ByteArray? = null,
    ): ByteArray {
        require(key.size == DEK_SIZE_BYTES) { "AES-256 key must be $DEK_SIZE_BYTES bytes" }
        require(iv.size == GCM_NONCE_BYTES) { "GCM nonce must be $GCM_NONCE_BYTES bytes" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
        if (aad != null && aad.isNotEmpty()) {
            cipher.updateAAD(aad)
        }
        return cipher.doFinal(ciphertext)
    }

    fun isValidPinFormat(pin: String?): Boolean = pin != null && PIN_REGEX.matches(pin)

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
        if (boxSize == 1) {
            // 64-bit extended size box: header 16B + major(4) + minor(4)
            if (bytes.size < 20) return false
            val extLen = ((bytes[8].toLong() and 0xFF) shl 56) or
                ((bytes[9].toLong() and 0xFF) shl 48) or
                ((bytes[10].toLong() and 0xFF) shl 40) or
                ((bytes[11].toLong() and 0xFF) shl 32) or
                ((bytes[12].toLong() and 0xFF) shl 24) or
                ((bytes[13].toLong() and 0xFF) shl 16) or
                ((bytes[14].toLong() and 0xFF) shl 8) or
                (bytes[15].toLong() and 0xFF)
            if (extLen < 20L || extLen > 4096L) return false
        } else if (boxSize != 0 && (boxSize < 12 || boxSize > 4096)) {
            return false
        }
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
        val majorOffset = if (boxSize == 1) 16 else 8
        val major = fourCc(majorOffset) ?: return false
        if (major in ALLOWED_VOICE_M4A_BRANDS) return true
        val scanEnd = minOf(bytes.size, if (boxSize > 1) boxSize else bytes.size)
        var offset = majorOffset + 8
        while (offset + 4 <= scanEnd) {
            val brand = fourCc(offset)
            if (brand != null && brand in ALLOWED_VOICE_M4A_BRANDS) return true
            offset += 4
        }
        return false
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

    fun computeRemainingLockoutMs(
        lockoutUntilMs: Long,
        lastAttemptAtMs: Long,
        nowMs: Long,
    ): Long {
        if (lockoutUntilMs <= 0L) return 0L
        if (lastAttemptAtMs > 0L && nowMs < lastAttemptAtMs - CLOCK_ROLLBACK_TOLERANCE_MS) {
            return (lockoutUntilMs - lastAttemptAtMs).coerceAtLeast(0L)
        }
        return (lockoutUntilMs - nowMs).coerceAtLeast(0L)
    }

    /**
     * 结合墙上时钟与单调时钟 + 设备重启计数（`bootCount`）计算有效剩余冷却时间：
     * - 同一次开机周期（`savedBootCount >= 0 && currentBootCount == savedBootCount`）内，取墙钟与单调时钟剩余值的较大者，
     *   彻底阻断手动前拨/回拨系统时间绕过防爆破冷却；
     * - 跨重启或无单调锚点时平滑回落至墙钟剩余值。
     */
    fun computeEffectiveRemainingLockoutMs(
        lockoutUntilMs: Long,
        lastAttemptAtMs: Long,
        nowMs: Long,
        savedMonoDeadlineMs: Long,
        nowMonoMs: Long,
        savedBootCount: Int,
        currentBootCount: Int,
    ): Long {
        val wallRemaining = computeRemainingLockoutMs(lockoutUntilMs, lastAttemptAtMs, nowMs)
        if (savedMonoDeadlineMs <= 0L) return wallRemaining
        if (savedBootCount < 0 || currentBootCount != savedBootCount) return wallRemaining
        val monoRemaining = (savedMonoDeadlineMs - nowMonoMs).coerceAtLeast(0L)
        return maxOf(wallRemaining, monoRemaining)
    }

    fun buildCooldownDetails(failedAttempts: Int, remainingMs: Long): Map<String, Any> {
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
}
