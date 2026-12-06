package com.withyou.couple_photo_prototype

import java.io.ByteArrayOutputStream

/**
 * 整库备份与归档纯策略与编解码协作者（从 `BackupArchiveController.kt` 领域拆离，零 Android 依赖）。
 *
 * 职责边界：
 * - 白名单状态文件、媒体/音频/留声/暗室密文文件名正则守卫；
 * - Zip Slip 路径穿越与非法归档条目拦截；
 * - 恢复前可用空间安全余量判定；
 * - WYE1 加密备份流分块 Nonce 派生与 API 24+ 兼容 Base64 编解码。
 */
object BackupArchivePolicy {
    const val SCHEMA_VERSION = 3
    const val SPACE_SAFETY_MARGIN_BYTES = 16L * 1024L * 1024L

    const val ENTRY_MANIFEST = "manifest.json"
    const val ENTRY_LIBRARY = "library_state.json"
    const val ENTRY_MEMORIES = "memories_state.json"
    const val ENTRY_RITUALS = "rituals_state.json"
    const val ENTRY_VAULT_HEADER = "vault_header.json"
    const val ENTRY_VAULT_STATE_PRIMARY = "vault_state_primary.enc"
    const val ENTRY_VAULT_STATE_DECOY = "vault_state_decoy.enc"

    const val USER_PHOTOS_PREFIX = "user_photos/"
    const val USER_AUDIO_PREFIX = "user_audio/"
    const val USER_VOICE_PREFIX = "user_voice/"
    const val VAULT_MEDIA_PREFIX = "vault_media/"
    const val VAULT_MEDIA_PRIMARY_PREFIX = "vault_media/primary/"
    const val VAULT_MEDIA_DECOY_PREFIX = "vault_media/decoy/"

    const val MAX_VOICE_FILE_BYTES = 2 * 1024 * 1024
    const val WYE1_NONCE_BYTES = 12

    private const val BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    private val SAFE_MEDIA_NAME_REGEX = Regex("""^[A-Za-z0-9._-]+$""")
    private val VALID_VOICE_NAME_REGEX = Regex("""^vn_[a-zA-Z0-9_-]{8,64}\.m4a$""")
    private val ALLOWED_AUDIO_EXTENSIONS = setOf(
        "mp3", "m4a", "ogg", "aac", "flac", "wav", "opus", "audio",
    )

    fun isAllowedMediaFileName(name: String): Boolean {
        if (name.isEmpty() || name == "." || name == "..") return false
        if (name.contains('/') || name.contains('\\') || name.contains("..")) return false
        if (!SAFE_MEDIA_NAME_REGEX.matches(name)) return false
        return name.endsWith(".photo") || name.endsWith(".motion.mp4")
    }

    fun isAllowedAudioFileName(name: String): Boolean {
        if (name.isEmpty() || name == "." || name == "..") return false
        if (name.contains('/') || name.contains('\\') || name.contains("..")) return false
        if (!SAFE_MEDIA_NAME_REGEX.matches(name)) return false
        val lower = name.lowercase()
        if (lower.endsWith(".part") || lower.endsWith(".tmp")) return false
        val dot = lower.lastIndexOf('.')
        if (dot <= 0 || dot >= lower.length - 1) return false
        return lower.substring(dot + 1) in ALLOWED_AUDIO_EXTENSIONS
    }

    fun isAllowedVaultMediaFileName(name: String): Boolean {
        if (name.isEmpty() || name == "." || name == "..") return false
        if (name.contains('/') || name.contains('\\') || name.contains("..")) return false
        if (!SAFE_MEDIA_NAME_REGEX.matches(name)) return false
        return name.endsWith(".wyvm")
    }

    fun isAllowedVoiceFileName(name: String): Boolean {
        if (name.isEmpty() || name == "." || name == "..") return false
        if (name.contains('/') || name.contains('\\') || name.contains("..") || name.indexOf('\u0000') >= 0) {
            return false
        }
        return VALID_VOICE_NAME_REGEX.matches(name)
    }

    /**
     * 严防 Zip Slip 路径穿越与非法条目：仅放行白名单状态文件、`user_photos/`、`user_audio/`、`user_voice/` 与暗室密文条目。
     */
    fun isSafeArchiveEntryPath(entryName: String): Boolean {
        if (entryName.isEmpty()) return false
        if (entryName.startsWith("/") || entryName.startsWith("\\")) return false
        if (entryName.contains('\\') || entryName.contains("..") || entryName.contains(':')) return false
        for (ch in entryName) {
            if (ch.code < 0x20) return false
        }
        if (entryName == ENTRY_MANIFEST ||
            entryName == ENTRY_LIBRARY ||
            entryName == ENTRY_MEMORIES ||
            entryName == ENTRY_RITUALS ||
            entryName == ENTRY_VAULT_HEADER ||
            entryName == ENTRY_VAULT_STATE_PRIMARY ||
            entryName == ENTRY_VAULT_STATE_DECOY
        ) {
            return true
        }
        if (entryName.startsWith(USER_PHOTOS_PREFIX)) {
            return isAllowedMediaFileName(entryName.removePrefix(USER_PHOTOS_PREFIX))
        }
        if (entryName.startsWith(USER_AUDIO_PREFIX)) {
            return isAllowedAudioFileName(entryName.removePrefix(USER_AUDIO_PREFIX))
        }
        if (entryName.startsWith(USER_VOICE_PREFIX)) {
            return isAllowedVoiceFileName(entryName.removePrefix(USER_VOICE_PREFIX))
        }
        if (entryName.startsWith(VAULT_MEDIA_PRIMARY_PREFIX)) {
            return isAllowedVaultMediaFileName(entryName.removePrefix(VAULT_MEDIA_PRIMARY_PREFIX))
        }
        if (entryName.startsWith(VAULT_MEDIA_DECOY_PREFIX)) {
            return isAllowedVaultMediaFileName(entryName.removePrefix(VAULT_MEDIA_DECOY_PREFIX))
        }
        return false
    }

    fun isSafeArchiveDirectoryPath(entryName: String): Boolean =
        entryName == USER_PHOTOS_PREFIX ||
            entryName == USER_AUDIO_PREFIX ||
            entryName == USER_VOICE_PREFIX ||
            entryName == VAULT_MEDIA_PREFIX ||
            entryName == VAULT_MEDIA_PRIMARY_PREFIX ||
            entryName == VAULT_MEDIA_DECOY_PREFIX

    fun hasSufficientRestoreSpace(
        availableBytes: Long,
        estimatedBytes: Long,
        marginBytes: Long = SPACE_SAFETY_MARGIN_BYTES,
    ): Boolean {
        if (availableBytes <= 0L) return false
        val safeEstimate = estimatedBytes.coerceAtLeast(0L)
        val safeMargin = marginBytes.coerceAtLeast(0L)
        val required = safeEstimate + safeMargin
        if (required < safeEstimate) return false // overflow guard
        return availableBytes >= required
    }

    fun deriveChunkNonce(baseNonce: ByteArray, chunkIndex: Int): ByteArray {
        val nonce = baseNonce.copyOf(WYE1_NONCE_BYTES)
        nonce[8] = (nonce[8].toInt() xor ((chunkIndex ushr 24) and 0xFF)).toByte()
        nonce[9] = (nonce[9].toInt() xor ((chunkIndex ushr 16) and 0xFF)).toByte()
        nonce[10] = (nonce[10].toInt() xor ((chunkIndex ushr 8) and 0xFF)).toByte()
        nonce[11] = (nonce[11].toInt() xor (chunkIndex and 0xFF)).toByte()
        return nonce
    }

    fun base64Encode(data: ByteArray): String {
        if (data.isEmpty()) return ""
        val out = StringBuilder(((data.size + 2) / 3) * 4)
        var i = 0
        while (i < data.size) {
            val b0 = data[i++].toInt() and 0xFF
            val hasB1 = i < data.size
            val b1 = if (hasB1) data[i++].toInt() and 0xFF else 0
            val hasB2 = i < data.size
            val b2 = if (hasB2) data[i++].toInt() and 0xFF else 0
            out.append(BASE64_ALPHABET[b0 ushr 2])
            out.append(BASE64_ALPHABET[((b0 and 0x03) shl 4) or (b1 ushr 4)])
            out.append(if (hasB1) BASE64_ALPHABET[((b1 and 0x0F) shl 2) or (b2 ushr 6)] else '=')
            out.append(if (hasB2) BASE64_ALPHABET[b2 and 0x3F] else '=')
        }
        return out.toString()
    }

    fun base64Decode(raw: String): ByteArray {
        val clean = raw.filterNot { it == '\n' || it == '\r' || it == ' ' || it == '\t' }
        if (clean.isEmpty()) return ByteArray(0)
        if (clean.length % 4 != 0) throw IllegalArgumentException("Invalid base64 length")
        val out = ByteArrayOutputStream((clean.length / 4) * 3)
        var i = 0
        while (i < clean.length) {
            val c0 = decodeBase64Char(clean[i++])
            val c1 = decodeBase64Char(clean[i++])
            val ch2 = clean[i++]
            val ch3 = clean[i++]
            if (c0 < 0 || c1 < 0) throw IllegalArgumentException("Invalid base64 char")
            out.write((c0 shl 2) or (c1 ushr 4))
            if (ch2 != '=') {
                val c2 = decodeBase64Char(ch2)
                if (c2 < 0) throw IllegalArgumentException("Invalid base64 char")
                out.write(((c1 and 0x0F) shl 4) or (c2 ushr 2))
                if (ch3 != '=') {
                    val c3 = decodeBase64Char(ch3)
                    if (c3 < 0) throw IllegalArgumentException("Invalid base64 char")
                    out.write(((c2 and 0x03) shl 6) or c3)
                }
            }
        }
        return out.toByteArray()
    }

    private fun decodeBase64Char(c: Char): Int = when (c) {
        in 'A'..'Z' -> c.code - 'A'.code
        in 'a'..'z' -> c.code - 'a'.code + 26
        in '0'..'9' -> c.code - '0'.code + 52
        '+' -> 62
        '/' -> 63
        else -> -1
    }
}
