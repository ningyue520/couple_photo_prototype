package com.withyou.couple_photo_prototype

import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.charset.StandardCharsets
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Arrays
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * 「火漆信封」纯 Kotlin 密码学与容器协议引擎（零 Android 依赖，支持 JVM 单测直接验证）。
 *
 * 复用 `WYE1` 256KB 分块流式 AES-256-GCM 容器格式，同时承载：
 * - `.withyou-album`（`packageType = "single_album_delta"`）：单册无损增量协作包
 * - `.withyou-capsule`（`packageType = "time_capsule"`）：离线时光胶囊信
 *
 * 核心安全保障：
 * 1. 入口魔数强校验（仅放行 `WYE1` 加密容器或 `PK\x03\x04` 明文 ZIP）；
 * 2. 明文封面头 `coverMeta` 编入 `headerBytes` 并绑定为全块 GCM AAD，任意字节篡改即刻触发 `AEADBadTagException`；
 * 3. 首块 32B Key-Check 实现 `<50ms` 秒判错误口令（`wrong_passphrase`）；
 * 4. 严格 Zip Slip 防御、条目白名单校验与 `sha256` 去重工具函数。
 */
object WaxEnvelopeCrypto {
    val MAGIC_WYE1 = byteArrayOf('W'.code.toByte(), 'Y'.code.toByte(), 'E'.code.toByte(), '1'.code.toByte())
    val MAGIC_ZIP = byteArrayOf(0x50, 0x4B, 0x03, 0x04)

    const val FORMAT_VERSION = 1
    const val PACKAGE_TYPE_SINGLE_ALBUM = "single_album_delta"
    const val PACKAGE_TYPE_TIME_CAPSULE = "time_capsule"

    const val CHUNK_SIZE = 256 * 1024
    const val KDF_NAME = "pbkdf2_hmac_sha256"
    const val KDF_ITERATIONS = 120_000
    const val SALT_BYTES = 16
    const val NONCE_BYTES = 12
    const val GCM_TAG_BITS = 128
    const val GCM_TAG_BYTES = 16
    const val MAX_HEADER_BYTES = 64 * 1024
    const val MAX_ZIP_ENTRIES = 2000
    const val MAX_TOTAL_UNCOMPRESSED_BYTES = 1536L * 1024L * 1024L // 1.5 GB 上限防 Zip Bomb

    const val ERR_CORRUPT_ARCHIVE = "corrupt_archive"
    const val ERR_WRONG_PASSPHRASE = "wrong_passphrase"
    const val ERR_UNSUPPORTED_VERSION = "unsupported_version"
    const val ERR_VAULT_LOCKED = "vault_locked"
    const val ERR_DISK_FULL = "disk_full"
    const val ERR_INVALID_ARGUMENT = "invalid_argument"

    private const val KEY_BITS = 256
    private val KEY_CHECK_PLAINTEXT = "WYE1_KEY_CHECK!!".toByteArray(StandardCharsets.US_ASCII)
    private const val BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    private val ALLOWED_ZIP_ROOT_FILES = setOf(
        "manifest.json",
        "album_payload.json",
        "whispers.json",
        "capsule_payload.json",
    )
    private val ALLOWED_ZIP_DIRS = setOf("media/", "motions/", "audio/")
    private val SAFE_ENTRY_FILENAME = Regex("^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$")
    private val ENVELOPE_EXTENSION_REGEX = Regex(".*\\.(withyou-album|withyou-capsule)$", RegexOption.IGNORE_CASE)

    enum class ContainerKind {
        WYE1,
        ZIP,
        INVALID,
    }

    class EnvelopeException(
        override val errorCode: String,
        message: String,
        cause: Throwable? = null,
    ) : Exception(message, cause), CodedError

    data class EnvelopeHeaderInfo(
        val version: Int,
        val packageType: String,
        val chunkSize: Int,
        val kdf: String,
        val iterations: Int,
        val salt: ByteArray,
        val baseNonce: ByteArray,
        val coverMeta: JSONObject,
        val headerBytes: ByteArray,
        val keyCheckCiphertext: ByteArray,
        val dataStartOffset: Long,
    )

    data class ManifestPhotoRef(
        val entryName: String,
        val fileName: String,
        val originalPath: String,
        val sha256: String,
        val sizeBytes: Long,
    )

    data class DeduplicationPlan(
        val toImport: List<ManifestPhotoRef>,
        val skippedDuplicates: List<ManifestPhotoRef>,
    )

    fun isSupportedPackageType(raw: String?): Boolean =
        raw == PACKAGE_TYPE_SINGLE_ALBUM || raw == PACKAGE_TYPE_TIME_CAPSULE

    /**
     * 统计 `whispersJson` 中的悄悄话总条数（纯函数，兼容 Dart 真实嵌套结构与扁平历史结构）：
     * 1. Dart `interactionStore.snapshotInteractions(photoIds)` 标准结构：
     *    `{"hearts": {"p1": 2}, "whispers": {"p1": [{...}, {...}], "p2": [{...}]}}`
     * 2. 扁平兼容结构：
     *    `{"p1": [{...}], "p2": {"whispers": [{...}]}}`
     */
    fun countWhispersInSnapshotJson(whispersJson: String?): Int {
        if (whispersJson.isNullOrBlank()) return 0
        return try {
            val root = JSONObject(whispersJson)
            if (root.has("whispers")) {
                val topWhispers = root.opt("whispers")
                return when {
                    topWhispers is JSONArray -> topWhispers.length()
                    topWhispers is JSONObject -> countNestedWhisperMap(topWhispers)
                    else -> 0
                }
            }
            var count = 0
            val keys = root.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                if (k == "hearts") continue
                val v = root.opt(k)
                when {
                    v is JSONArray -> count += v.length()
                    v is JSONObject -> {
                        val notes = v.optJSONArray("whispers")
                        if (notes != null) count += notes.length()
                    }
                }
            }
            count
        } catch (_: Exception) {
            0
        }
    }

    private fun countNestedWhisperMap(mapObj: JSONObject): Int {
        var count = 0
        val keys = mapObj.keys()
        while (keys.hasNext()) {
            val k = keys.next()
            val v = mapObj.opt(k)
            when {
                v is JSONArray -> count += v.length()
                v is JSONObject -> {
                    val notes = v.optJSONArray("whispers")
                    if (notes != null) count += notes.length()
                }
            }
        }
        return count
    }

    fun isEnvelopeFileName(raw: String?): Boolean {
        val trimmed = raw?.trim() ?: return false
        return trimmed.isNotEmpty() && ENVELOPE_EXTENSION_REGEX.matches(trimmed)
    }

    fun normalizeSha256(raw: String?): String {
        val cleaned = raw?.trim()?.lowercase() ?: return ""
        return if (cleaned.length == 64 && cleaned.all { it in '0'..'9' || it in 'a'..'f' }) cleaned else ""
    }

    /**
     * 严格入口魔数校验：仅放行 `WYE1` 或 `PK\x03\x04`，杜绝伪造文件。
     */
    fun detectContainerKind(file: File): ContainerKind {
        if (!file.isFile || file.length() < 4L) return ContainerKind.INVALID
        return try {
            FileInputStream(file).use { input ->
                val magic = ByteArray(4)
                if (!readFullyOrFalse(input, magic)) return ContainerKind.INVALID
                when {
                    magic.contentEquals(MAGIC_WYE1) -> ContainerKind.WYE1
                    magic.contentEquals(MAGIC_ZIP) -> ContainerKind.ZIP
                    else -> ContainerKind.INVALID
                }
            }
        } catch (_: Exception) {
            ContainerKind.INVALID
        }
    }

    /**
     * 严格校验信封 ZIP 条目路径，彻底拦截 Zip Slip (`../`)、绝对路径、反斜杠与非白名单路径。
     */
    fun isSafeZipEntryName(rawName: String?): Boolean {
        if (rawName.isNullOrBlank()) return false
        if (rawName.contains('\u0000') || rawName.contains('\\') || rawName.contains("..")) return false
        if (rawName.startsWith("/") || rawName.endsWith("/")) return false
        if (rawName in ALLOWED_ZIP_ROOT_FILES) return true
        for (prefix in ALLOWED_ZIP_DIRS) {
            if (rawName.startsWith(prefix)) {
                val leaf = rawName.substring(prefix.length)
                return !leaf.contains('/') && SAFE_ENTRY_FILENAME.matches(leaf)
            }
        }
        return false
    }

    /**
     * 基于 64 位小写 SHA-256 规划增量去重清单：
     * - 目标库已存在相同 `sha256` 的照片记入 `skippedDuplicates` 避免重复占空间；
     * - 同包内重复出现相同 `sha256` 亦不重复落盘；
     * - 缺失或非标准 `sha256` 的条目一律按新图导入保证不误丢照片。
     */
    fun planSha256Deduplication(
        manifestPhotos: List<ManifestPhotoRef>,
        existingSha256Set: Set<String>,
    ): DeduplicationPlan {
        val known = HashSet<String>(existingSha256Set.size)
        for (s in existingSha256Set) {
            val norm = normalizeSha256(s)
            if (norm.isNotEmpty()) known.add(norm)
        }
        val toImport = mutableListOf<ManifestPhotoRef>()
        val skipped = mutableListOf<ManifestPhotoRef>()
        for (photo in manifestPhotos) {
            val norm = normalizeSha256(photo.sha256)
            if (norm.isNotEmpty() && !known.add(norm)) {
                skipped.add(photo)
            } else {
                toImport.add(photo)
            }
        }
        return DeduplicationPlan(toImport = toImport, skippedDuplicates = skipped)
    }

    /**
     * 脱敏构造可放入明文头部 AAD 的 `coverMeta`（严禁包含任何文件路径、正文或密钥信息）。
     */
    fun sanitizeCoverMeta(raw: JSONObject): JSONObject {
        val out = JSONObject()
        val allowedStringKeys = listOf(
            "packageType",
            "greeting",
            "senderLabel",
            "themeId",
            "albumTitle",
            "sealStyle",
        )
        for (k in allowedStringKeys) {
            val v = raw.optString(k, "").trim()
            if (v.isNotEmpty()) {
                out.put(k, v.take(200))
            }
        }
        val allowedLongKeys = listOf("unlockAtMs", "createdAtMs", "estimatedBytes")
        for (k in allowedLongKeys) {
            if (raw.has(k) && !raw.isNull(k)) {
                out.put(k, raw.optLong(k, 0L))
            }
        }
        val allowedIntKeys = listOf("photoCount", "motionCount", "whisperCount")
        for (k in allowedIntKeys) {
            if (raw.has(k) && !raw.isNull(k)) {
                out.put(k, raw.optInt(k, 0).coerceAtLeast(0))
            }
        }
        if (raw.has("hasBgm") && !raw.isNull("hasBgm")) {
            out.put("hasBgm", raw.optBoolean("hasBgm", false))
        }
        return out
    }

    fun deriveKey(
        passphrase: String,
        salt: ByteArray,
        iterations: Int = KDF_ITERATIONS,
    ): SecretKeySpec {
        val chars = passphrase.toCharArray()
        val spec = PBEKeySpec(chars, salt, iterations, KEY_BITS)
        return try {
            val factory = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")
            val keyBytes = factory.generateSecret(spec).encoded
            try {
                SecretKeySpec(keyBytes, "AES")
            } finally {
                Arrays.fill(keyBytes, 0.toByte())
            }
        } finally {
            spec.clearPassword()
            Arrays.fill(chars, '\u0000')
        }
    }

    fun readWye1Header(file: File): EnvelopeHeaderInfo {
        if (!file.isFile || file.length() < 40L) {
            throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Encrypted envelope file is truncated")
        }
        return try {
            BufferedInputStream(FileInputStream(file), 8192).use { input ->
                val magic = ByteArray(4)
                readExact(input, magic)
                if (!magic.contentEquals(MAGIC_WYE1)) {
                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Invalid WYE1 magic header")
                }
                val headerLen = readIntBE(input)
                if (headerLen < 2 || headerLen > MAX_HEADER_BYTES) {
                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Invalid WYE1 header length")
                }
                val headerBytes = ByteArray(headerLen)
                readExact(input, headerBytes)
                val headerJson = try {
                    JSONObject(String(headerBytes, StandardCharsets.UTF_8))
                } catch (_: Exception) {
                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Malformed WYE1 header JSON")
                }

                val version = headerJson.optInt("version", -1)
                if (version != FORMAT_VERSION) {
                    throw EnvelopeException(ERR_UNSUPPORTED_VERSION, "Unsupported WYE1 version: $version")
                }
                val packageType = headerJson.optString("packageType", "")
                if (!isSupportedPackageType(packageType)) {
                    throw EnvelopeException(ERR_UNSUPPORTED_VERSION, "Unsupported envelope packageType: $packageType")
                }
                val chunkSize = headerJson.optInt("chunkSize", 0)
                if (chunkSize < 1024 || chunkSize > 4 * 1024 * 1024) {
                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Invalid WYE1 chunkSize: $chunkSize")
                }
                val kdf = headerJson.optString("kdf", "")
                if (kdf != KDF_NAME) {
                    throw EnvelopeException(ERR_UNSUPPORTED_VERSION, "Unsupported KDF: $kdf")
                }
                val iterations = headerJson.optInt("iterations", 0)
                if (iterations !in 10_000..2_000_000) {
                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Invalid KDF iterations")
                }
                val salt = try {
                    base64Decode(headerJson.optString("saltBase64", ""))
                } catch (_: Exception) {
                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Malformed saltBase64")
                }
                val baseNonce = try {
                    base64Decode(headerJson.optString("baseNonce12Base64", ""))
                } catch (_: Exception) {
                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Malformed baseNonce12Base64")
                }
                if (salt.size != SALT_BYTES || baseNonce.size != NONCE_BYTES) {
                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Invalid salt or nonce size")
                }

                val keyCheckSize = KEY_CHECK_PLAINTEXT.size + GCM_TAG_BYTES
                val keyCheckCiphertext = ByteArray(keyCheckSize)
                readExact(input, keyCheckCiphertext)

                val coverMeta = headerJson.optJSONObject("coverMeta") ?: JSONObject()
                val dataStartOffset = 8L + headerLen.toLong() + keyCheckSize.toLong()
                EnvelopeHeaderInfo(
                    version = version,
                    packageType = packageType,
                    chunkSize = chunkSize,
                    kdf = kdf,
                    iterations = iterations,
                    salt = salt,
                    baseNonce = baseNonce,
                    coverMeta = coverMeta,
                    headerBytes = headerBytes,
                    keyCheckCiphertext = keyCheckCiphertext,
                    dataStartOffset = dataStartOffset,
                )
            }
        } catch (error: EnvelopeException) {
            throw error
        } catch (_: EOFException) {
            throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Truncated WYE1 header")
        } catch (error: Exception) {
            throw EnvelopeException(ERR_CORRUPT_ARCHIVE, error.message ?: "Failed to read WYE1 header", error)
        }
    }

    /**
     * 首块 Key-Check 快速校验口令（`<50ms` 秒判错口令或篡改 `coverMeta` AAD）。
     */
    fun verifyPassphraseFast(header: EnvelopeHeaderInfo, passphrase: String): SecretKeySpec {
        if (passphrase.isEmpty()) {
            throw EnvelopeException(ERR_WRONG_PASSPHRASE, "Passphrase cannot be empty")
        }
        val key = deriveKey(passphrase, header.salt, header.iterations)
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            val nonce = deriveChunkNonce(header.baseNonce, 0)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, nonce))
            cipher.updateAAD(header.headerBytes)
            cipher.updateAAD(byteArrayOf(0))
            val plain = cipher.doFinal(header.keyCheckCiphertext)
            if (!MessageDigest.isEqual(plain, KEY_CHECK_PLAINTEXT)) {
                throw EnvelopeException(ERR_WRONG_PASSPHRASE, "Passphrase verification mismatch")
            }
            key
        } catch (error: EnvelopeException) {
            throw error
        } catch (_: AEADBadTagException) {
            throw EnvelopeException(ERR_WRONG_PASSPHRASE, "Incorrect passphrase or tampered cover header")
        } catch (_: GeneralSecurityException) {
            throw EnvelopeException(ERR_WRONG_PASSPHRASE, "Incorrect passphrase")
        }
    }

    /**
     * 创建流式加密输出流：整份 `headerBytes`（含 `coverMeta`）绑定为全局 AAD，每满 256KB 流式加密落盘。
     */
    fun openEncryptingOutputStream(
        delegate: OutputStream,
        packageType: String,
        coverMeta: JSONObject,
        passphrase: String,
        iterations: Int = KDF_ITERATIONS,
        chunkSize: Int = CHUNK_SIZE,
    ): OutputStream {
        if (!isSupportedPackageType(packageType)) {
            throw EnvelopeException(ERR_INVALID_ARGUMENT, "Invalid packageType: $packageType")
        }
        if (passphrase.isEmpty()) {
            throw EnvelopeException(ERR_WRONG_PASSPHRASE, "Passphrase is required for WYE1 encryption")
        }
        val rng = SecureRandom()
        val salt = ByteArray(SALT_BYTES).also { rng.nextBytes(it) }
        val baseNonce = ByteArray(NONCE_BYTES).also { rng.nextBytes(it) }
        val cleanCover = sanitizeCoverMeta(coverMeta).apply {
            put("packageType", packageType)
        }
        val headerObj = JSONObject().apply {
            put("version", FORMAT_VERSION)
            put("packageType", packageType)
            put("chunkSize", chunkSize)
            put("kdf", KDF_NAME)
            put("iterations", iterations)
            put("saltBase64", base64Encode(salt))
            put("baseNonce12Base64", base64Encode(baseNonce))
            put("coverMeta", cleanCover)
        }
        val headerBytes = headerObj.toString().toByteArray(StandardCharsets.UTF_8)
        if (headerBytes.size > MAX_HEADER_BYTES) {
            throw EnvelopeException(ERR_INVALID_ARGUMENT, "Envelope header exceeds max length")
        }
        val key = deriveKey(passphrase, salt, iterations)

        val keyCheckCipher = Cipher.getInstance("AES/GCM/NoPadding")
        keyCheckCipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, deriveChunkNonce(baseNonce, 0)))
        keyCheckCipher.updateAAD(headerBytes)
        keyCheckCipher.updateAAD(byteArrayOf(0))
        val keyCheckCiphertext = keyCheckCipher.doFinal(KEY_CHECK_PLAINTEXT)

        val buffered = BufferedOutputStream(delegate, 32 * 1024)
        buffered.write(MAGIC_WYE1)
        writeIntBE(buffered, headerBytes.size)
        buffered.write(headerBytes)
        buffered.write(keyCheckCiphertext)

        return ChunkEncryptingOutputStream(
            out = buffered,
            key = key,
            baseNonce = baseNonce,
            headerBytes = headerBytes,
            chunkSize = chunkSize,
        )
    }

    fun encryptFile(
        plainSourceFile: File,
        encryptedDestFile: File,
        packageType: String,
        coverMeta: JSONObject,
        passphrase: String,
        iterations: Int = KDF_ITERATIONS,
        chunkSize: Int = CHUNK_SIZE,
    ) {
        val tmp = File(encryptedDestFile.parentFile ?: File("."), "${encryptedDestFile.name}.part")
        var ok = false
        try {
            BufferedInputStream(FileInputStream(plainSourceFile), 32 * 1024).use { input ->
                FileOutputStream(tmp).use { fos ->
                    openEncryptingOutputStream(
                        delegate = fos,
                        packageType = packageType,
                        coverMeta = coverMeta,
                        passphrase = passphrase,
                        iterations = iterations,
                        chunkSize = chunkSize,
                    ).use { encOut ->
                        val buf = ByteArray(32 * 1024)
                        while (true) {
                            val n = input.read(buf)
                            if (n <= 0) break
                            encOut.write(buf, 0, n)
                        }
                    }
                    try { fos.fd.sync() } catch (_: Exception) {}
                }
            }
            if (encryptedDestFile.exists()) encryptedDestFile.delete()
            if (!tmp.renameTo(encryptedDestFile)) {
                throw IOException("Failed to rename encrypted envelope file")
            }
            ok = true
        } finally {
            if (!ok) tmp.delete()
        }
    }

    /**
     * 流式解密 `WYE1` 至目标明文文件，校验每块 GCM Tag、`isFinal` 结束帧及文件尾无截断/追加脏数据。
     */
    fun decryptToFile(
        encryptedFile: File,
        header: EnvelopeHeaderInfo,
        key: SecretKeySpec,
        destFile: File,
    ) {
        val tmp = File(destFile.parentFile ?: File("."), "${destFile.name}.dec.part")
        var ok = false
        try {
            FileInputStream(encryptedFile).use { fis ->
                skipExact(fis, header.dataStartOffset)
                BufferedInputStream(fis, 32 * 1024).use { input ->
                    FileOutputStream(tmp).use { fos ->
                        BufferedOutputStream(fos, 32 * 1024).use { out ->
                            var chunkIndex = 1
                            var sawFinal = false
                            while (!sawFinal) {
                                val plainLen = readIntBE(input)
                                if (plainLen < 0 || plainLen > header.chunkSize) {
                                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Invalid encrypted chunk length")
                                }
                                val isFinalByte = input.read()
                                if (isFinalByte != 0 && isFinalByte != 1) {
                                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Invalid chunk final marker")
                                }
                                val cipherLen = plainLen + GCM_TAG_BYTES
                                val cipherBuf = ByteArray(cipherLen)
                                readExact(input, cipherBuf)

                                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                                val nonce = deriveChunkNonce(header.baseNonce, chunkIndex)
                                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, nonce))
                                cipher.updateAAD(header.headerBytes)
                                cipher.updateAAD(buildChunkAadTail(chunkIndex, isFinalByte.toByte()))
                                val plain = try {
                                    cipher.doFinal(cipherBuf)
                                } catch (e: GeneralSecurityException) {
                                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Envelope chunk authentication failed", e)
                                }
                                if (plain.size != plainLen) {
                                    throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Decrypted chunk size mismatch")
                                }
                                if (plain.isNotEmpty()) {
                                    out.write(plain)
                                }
                                sawFinal = (isFinalByte == 1)
                                chunkIndex++
                            }
                            // 严禁尾部拼接未认证脏数据
                            if (input.read() != -1) {
                                throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Trailing unauthenticated bytes detected")
                            }
                            out.flush()
                        }
                        try { fos.fd.sync() } catch (_: Exception) {}
                    }
                }
            }
            if (destFile.exists()) destFile.delete()
            if (!tmp.renameTo(destFile)) {
                throw IOException("Failed to rename decrypted zip")
            }
            ok = true
        } catch (error: EnvelopeException) {
            throw error
        } catch (_: EOFException) {
            throw EnvelopeException(ERR_CORRUPT_ARCHIVE, "Truncated encrypted envelope stream")
        } catch (error: Exception) {
            throw EnvelopeException(ERR_CORRUPT_ARCHIVE, error.message ?: "Failed to decrypt envelope", error)
        } finally {
            if (!ok) tmp.delete()
        }
    }

    private class ChunkEncryptingOutputStream(
        private val out: BufferedOutputStream,
        private val key: SecretKeySpec,
        private val baseNonce: ByteArray,
        private val headerBytes: ByteArray,
        private val chunkSize: Int,
    ) : OutputStream() {
        private val buffer = ByteArray(chunkSize)
        private var bufferedLen = 0
        private var chunkIndex = 1
        private var closed = false

        override fun write(b: Int) {
            if (closed) throw IOException("Stream closed")
            if (bufferedLen == chunkSize) {
                flushChunk(isFinal = false)
            }
            buffer[bufferedLen++] = b.toByte()
        }

        override fun write(b: ByteArray, off: Int, len: Int) {
            if (closed) throw IOException("Stream closed")
            var offset = off
            var remaining = len
            while (remaining > 0) {
                if (bufferedLen == chunkSize) {
                    flushChunk(isFinal = false)
                }
                val copyLen = minOf(remaining, chunkSize - bufferedLen)
                System.arraycopy(b, offset, buffer, bufferedLen, copyLen)
                bufferedLen += copyLen
                offset += copyLen
                remaining -= copyLen
            }
        }

        private fun flushChunk(isFinal: Boolean) {
            val isFinalByte: Byte = if (isFinal) 1 else 0
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            val nonce = deriveChunkNonce(baseNonce, chunkIndex)
            cipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, nonce))
            cipher.updateAAD(headerBytes)
            cipher.updateAAD(buildChunkAadTail(chunkIndex, isFinalByte))
            val encrypted = cipher.doFinal(buffer, 0, bufferedLen)
            writeIntBE(out, bufferedLen)
            out.write(isFinalByte.toInt())
            out.write(encrypted)
            bufferedLen = 0
            chunkIndex++
        }

        override fun close() {
            if (closed) return
            closed = true
            try {
                flushChunk(isFinal = true)
                out.flush()
            } finally {
                Arrays.fill(buffer, 0.toByte())
                out.close()
            }
        }
    }

    private fun deriveChunkNonce(baseNonce: ByteArray, chunkIndex: Int): ByteArray {
        val nonce = baseNonce.copyOf()
        nonce[8] = (nonce[8].toInt() xor ((chunkIndex ushr 24) and 0xFF)).toByte()
        nonce[9] = (nonce[9].toInt() xor ((chunkIndex ushr 16) and 0xFF)).toByte()
        nonce[10] = (nonce[10].toInt() xor ((chunkIndex ushr 8) and 0xFF)).toByte()
        nonce[11] = (nonce[11].toInt() xor (chunkIndex and 0xFF)).toByte()
        return nonce
    }

    private fun buildChunkAadTail(chunkIndex: Int, isFinalByte: Byte): ByteArray = byteArrayOf(
        ((chunkIndex ushr 24) and 0xFF).toByte(),
        ((chunkIndex ushr 16) and 0xFF).toByte(),
        ((chunkIndex ushr 8) and 0xFF).toByte(),
        (chunkIndex and 0xFF).toByte(),
        isFinalByte,
    )

    private fun readFullyOrFalse(input: InputStream, dest: ByteArray): Boolean {
        var read = 0
        while (read < dest.size) {
            val n = input.read(dest, read, dest.size - read)
            if (n <= 0) return false
            read += n
        }
        return true
    }

    private fun readExact(input: InputStream, dest: ByteArray) {
        if (!readFullyOrFalse(input, dest)) {
            throw EOFException("Unexpected end of stream")
        }
    }

    private fun skipExact(input: InputStream, bytesToSkip: Long) {
        var remaining = bytesToSkip
        val scratch = ByteArray(4096)
        while (remaining > 0L) {
            val skipped = input.skip(remaining)
            if (skipped > 0L) {
                remaining -= skipped
            } else {
                val n = input.read(scratch, 0, minOf(remaining, scratch.size.toLong()).toInt())
                if (n <= 0) throw EOFException("Unexpected EOF while skipping")
                remaining -= n.toLong()
            }
        }
    }

    private fun writeIntBE(out: OutputStream, value: Int) {
        out.write((value ushr 24) and 0xFF)
        out.write((value ushr 16) and 0xFF)
        out.write((value ushr 8) and 0xFF)
        out.write(value and 0xFF)
    }

    private fun readIntBE(input: InputStream): Int {
        val b0 = input.read()
        val b1 = input.read()
        val b2 = input.read()
        val b3 = input.read()
        if ((b0 or b1 or b2 or b3) < 0) throw EOFException("Unexpected EOF reading int")
        return (b0 shl 24) or (b1 shl 16) or (b2 shl 8) or b3
    }

    fun base64Encode(bytes: ByteArray): String {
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

    fun base64Decode(raw: String): ByteArray {
        val cleaned = raw.filterNot { it == '\r' || it == '\n' || it == ' ' || it == '\t' }
        if (cleaned.isEmpty()) return ByteArray(0)
        if (cleaned.length % 4 != 0) throw IllegalArgumentException("Invalid base64 length")
        val pad = when {
            cleaned.endsWith("==") -> 2
            cleaned.endsWith("=") -> 1
            else -> 0
        }
        val outLen = (cleaned.length / 4) * 3 - pad
        val out = ByteArray(outLen)
        var outIdx = 0
        var i = 0
        while (i < cleaned.length) {
            val c0 = decodeB64Char(cleaned[i])
            val c1 = decodeB64Char(cleaned[i + 1])
            val isLast = (i + 4 == cleaned.length)
            val c2 = if (cleaned[i + 2] == '=' && isLast && cleaned[i + 3] == '=') 0 else decodeB64Char(cleaned[i + 2])
            val c3 = if (cleaned[i + 3] == '=' && isLast) 0 else decodeB64Char(cleaned[i + 3])
            val triple = (c0 shl 18) or (c1 shl 12) or (c2 shl 6) or c3
            if (outIdx < outLen) out[outIdx++] = ((triple ushr 16) and 0xFF).toByte()
            if (outIdx < outLen) out[outIdx++] = ((triple ushr 8) and 0xFF).toByte()
            if (outIdx < outLen) out[outIdx++] = (triple and 0xFF).toByte()
            i += 4
        }
        return out
    }

    private fun decodeB64Char(ch: Char): Int {
        val idx = BASE64_ALPHABET.indexOf(ch)
        if (idx < 0) throw IllegalArgumentException("Invalid base64 char: $ch")
        return idx
    }

    fun jsonObjectToMap(obj: JSONObject?): Map<String, Any?> {
        if (obj == null) return emptyMap()
        val out = LinkedHashMap<String, Any?>()
        val keys = obj.keys()
        while (keys.hasNext()) {
            val k = keys.next()
            val v = obj.opt(k)
            out[k] = when {
                v == null || v === JSONObject.NULL -> null
                v is JSONObject -> jsonObjectToMap(v)
                v is JSONArray -> jsonArrayToList(v)
                else -> v
            }
        }
        return out
    }

    private fun jsonArrayToList(arr: JSONArray): List<Any?> {
        val out = ArrayList<Any?>(arr.length())
        for (i in 0 until arr.length()) {
            val v = arr.opt(i)
            out.add(
                when {
                    v == null || v === JSONObject.NULL -> null
                    v is JSONObject -> jsonObjectToMap(v)
                    v is JSONArray -> jsonArrayToList(v)
                    else -> v
                },
            )
        }
        return out
    }
}
