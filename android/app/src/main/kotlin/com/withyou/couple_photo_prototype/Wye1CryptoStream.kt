package com.withyou.couple_photo_prototype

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
 * `WYE1` 256KB 分块流式 AES-256-GCM 离线备份加密容器（纯 JVM 可独立单测，兼容 Android API 24+）。
 *
 * 物理布局（大端序）：
 * - `[4B]` Magic `"WYE1"`
 * - `[4B]` `headerLen` (UInt32 BE, 2..65536)
 * - `[headerLen B]` UTF-8 `headerJson`（作为全局 AAD 参与所有块认证）
 * - `[32B]` Key-Check 块（chunkIndex=0，加密 16B `"WYE1_KEY_CHECK!!"` + 16B GCM Tag，错口令 `<50ms` 秒拒）
 * - 连续分块流（chunkIndex = 1, 2, ...）：
 *   - `[4B]` `plainLen` (0..chunkSize)
 *   - `[1B]` `isFinal` (0 或 1)
 *   - `[plainLen + 16 B]` AES-256-GCM 密文 + 16B Tag，nonce = `baseNonce XOR chunkIndex`，
 *     AAD = `headerBytes || chunkIndex(4B BE) || isFinal(1B)`
 */
internal object Wye1CryptoStream {
    val MAGIC = byteArrayOf('W'.code.toByte(), 'Y'.code.toByte(), 'E'.code.toByte(), '1'.code.toByte())
    const val FORMAT_VERSION = 1
    const val PACKAGE_TYPE_FULL_BACKUP = "full_backup"
    const val CHUNK_SIZE = 256 * 1024
    const val KDF_NAME = "pbkdf2_hmac_sha256"
    const val KDF_ITERATIONS = 120_000
    const val SALT_BYTES = 16
    const val NONCE_BYTES = BackupArchivePolicy.WYE1_NONCE_BYTES
    const val GCM_TAG_BITS = 128
    const val GCM_TAG_BYTES = 16
    private const val MAX_HEADER_BYTES = 64 * 1024
    private const val KEY_BITS = 256
    private val KEY_CHECK_PLAINTEXT = "WYE1_KEY_CHECK!!".toByteArray(StandardCharsets.US_ASCII)

    data class Wye1HeaderInfo(
        val version: Int,
        val packageType: String,
        val chunkSize: Int,
        val kdf: String,
        val iterations: Int,
        val salt: ByteArray,
        val baseNonce: ByteArray,
        val hasVault: Boolean,
        val vaultItemCount: Int,
        val vaultAlbumCount: Int,
        val trashCount: Int,
        val schemaVersion: Int,
        val headerBytes: ByteArray,
        val keyCheckCiphertext: ByteArray,
        val dataStartOffset: Long,
    )

    fun isWye1File(file: File): Boolean {
        if (!file.isFile || file.length() < 8L) return false
        return try {
            FileInputStream(file).use { input ->
                val magic = ByteArray(4)
                readFullyOrFalse(input, magic) && magic.contentEquals(MAGIC)
            }
        } catch (_: Exception) {
            false
        }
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

    fun readHeader(file: File): Wye1HeaderInfo {
        if (!file.isFile || file.length() < 40L) {
            throw BackupArchiveEngine.BackupException("corrupt_archive", "Encrypted backup file is truncated")
        }
        return try {
            BufferedInputStream(FileInputStream(file), 8192).use { input ->
                val magic = ByteArray(4)
                readExact(input, magic)
                if (!magic.contentEquals(MAGIC)) {
                    throw BackupArchiveEngine.BackupException("corrupt_archive", "Invalid WYE1 magic header")
                }
                val headerLen = readIntBE(input)
                if (headerLen < 2 || headerLen > MAX_HEADER_BYTES) {
                    throw BackupArchiveEngine.BackupException("corrupt_archive", "Invalid WYE1 header length")
                }
                val headerBytes = ByteArray(headerLen)
                readExact(input, headerBytes)
                val headerJson = try {
                    JSONObject(String(headerBytes, StandardCharsets.UTF_8))
                } catch (_: Exception) {
                    throw BackupArchiveEngine.BackupException("corrupt_archive", "Malformed WYE1 header JSON")
                }

                val version = headerJson.optInt("version", -1)
                if (version != FORMAT_VERSION) {
                    throw BackupArchiveEngine.BackupException(
                        ErrorClassifier.CODE_UNSUPPORTED_VERSION,
                        "Unsupported WYE1 container version: $version",
                    )
                }
                val chunkSize = headerJson.optInt("chunkSize", 0)
                if (chunkSize < 1024 || chunkSize > 4 * 1024 * 1024) {
                    throw BackupArchiveEngine.BackupException("corrupt_archive", "Unsupported WYE1 chunkSize: $chunkSize")
                }
                val kdf = headerJson.optString("kdf", "")
                if (kdf != KDF_NAME) {
                    throw BackupArchiveEngine.BackupException(
                        ErrorClassifier.CODE_UNSUPPORTED_VERSION,
                        "Unsupported WYE1 KDF: $kdf",
                    )
                }
                val iterations = headerJson.optInt("iterations", 0)
                if (iterations !in 10_000..2_000_000) {
                    throw BackupArchiveEngine.BackupException("corrupt_archive", "Invalid WYE1 KDF iterations")
                }
                val salt = try {
                    base64Decode(headerJson.optString("saltBase64", ""))
                } catch (_: Exception) {
                    throw BackupArchiveEngine.BackupException("corrupt_archive", "Malformed WYE1 salt")
                }
                val baseNonce = try {
                    base64Decode(headerJson.optString("baseNonce12Base64", ""))
                } catch (_: Exception) {
                    throw BackupArchiveEngine.BackupException("corrupt_archive", "Malformed WYE1 nonce")
                }
                if (salt.size != SALT_BYTES || baseNonce.size != NONCE_BYTES) {
                    throw BackupArchiveEngine.BackupException("corrupt_archive", "Invalid WYE1 salt or nonce size")
                }

                val keyCheckSize = KEY_CHECK_PLAINTEXT.size + GCM_TAG_BYTES
                val keyCheckCiphertext = ByteArray(keyCheckSize)
                readExact(input, keyCheckCiphertext)

                val dataStartOffset = 8L + headerLen.toLong() + keyCheckSize.toLong()
                Wye1HeaderInfo(
                    version = version,
                    packageType = headerJson.optString("packageType", PACKAGE_TYPE_FULL_BACKUP),
                    chunkSize = chunkSize,
                    kdf = kdf,
                    iterations = iterations,
                    salt = salt,
                    baseNonce = baseNonce,
                    hasVault = jsonOptBoolean(headerJson, "hasVault", false),
                    vaultItemCount = headerJson.optInt("vaultItemCount", 0).coerceAtLeast(0),
                    vaultAlbumCount = headerJson.optInt("vaultAlbumCount", 0).coerceAtLeast(0),
                    trashCount = headerJson.optInt("trashCount", 0).coerceAtLeast(0),
                    schemaVersion = headerJson.optInt("schemaVersion", BackupArchiveEngine.SCHEMA_VERSION),
                    headerBytes = headerBytes,
                    keyCheckCiphertext = keyCheckCiphertext,
                    dataStartOffset = dataStartOffset,
                )
            }
        } catch (error: BackupArchiveEngine.BackupException) {
            throw error
        } catch (_: EOFException) {
            throw BackupArchiveEngine.BackupException("corrupt_archive", "Truncated WYE1 header")
        } catch (error: Exception) {
            throw BackupArchiveEngine.BackupException("corrupt_archive", error.message ?: "Failed to parse WYE1 header")
        }
    }

    /**
     * 快速密钥验证：仅认证解密 32 字节首块 Key-Check，错口令 < 50ms 立即抛出 `wrong_passphrase`。
     */
    fun verifyPassphraseFast(header: Wye1HeaderInfo, passphrase: String): SecretKeySpec {
        if (passphrase.isEmpty()) {
            throw BackupArchiveEngine.BackupException(ErrorClassifier.CODE_WRONG_PASSPHRASE, "Empty passphrase")
        }
        val key = deriveKey(passphrase, header.salt, header.iterations)
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            val nonce = deriveChunkNonce(header.baseNonce, 0)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, nonce))
            cipher.updateAAD(header.headerBytes)
            cipher.updateAAD(byteArrayOf(0))
            val plain = cipher.doFinal(header.keyCheckCiphertext)
            try {
                if (!MessageDigest.isEqual(plain, KEY_CHECK_PLAINTEXT)) {
                    throw BackupArchiveEngine.BackupException(ErrorClassifier.CODE_WRONG_PASSPHRASE, "Passphrase verification failed")
                }
            } finally {
                Arrays.fill(plain, 0.toByte())
            }
            key
        } catch (error: BackupArchiveEngine.BackupException) {
            throw error
        } catch (_: AEADBadTagException) {
            throw BackupArchiveEngine.BackupException(ErrorClassifier.CODE_WRONG_PASSPHRASE, "Incorrect backup passphrase")
        } catch (_: GeneralSecurityException) {
            throw BackupArchiveEngine.BackupException(ErrorClassifier.CODE_WRONG_PASSPHRASE, "Incorrect backup passphrase")
        }
    }

    /**
     * 创建流式加密输出流：写入流的数据每满 256KB 即刻加密落盘，全程零明文落盘且内存恒定。
     */
    fun openEncryptingOutputStream(
        delegate: OutputStream,
        passphrase: String,
        hasVault: Boolean = false,
        vaultItemCount: Int = 0,
        vaultAlbumCount: Int = 0,
        trashCount: Int = 0,
        schemaVersion: Int = BackupArchiveEngine.SCHEMA_VERSION,
        iterations: Int = KDF_ITERATIONS,
        chunkSize: Int = CHUNK_SIZE,
    ): OutputStream {
        if (passphrase.isEmpty()) {
            throw BackupArchiveEngine.BackupException(ErrorClassifier.CODE_WRONG_PASSPHRASE, "Passphrase is required")
        }
        if (chunkSize !in 1024..(4 * 1024 * 1024)) {
            throw BackupArchiveEngine.BackupException("invalid_argument", "Invalid WYE1 chunkSize: $chunkSize")
        }
        if (iterations !in 10_000..2_000_000) {
            throw BackupArchiveEngine.BackupException("invalid_argument", "Invalid WYE1 iterations: $iterations")
        }
        if (schemaVersion !in 1..BackupArchivePolicy.SCHEMA_VERSION) {
            throw BackupArchiveEngine.BackupException("invalid_argument", "Invalid backup schemaVersion: $schemaVersion")
        }
        val rng = SecureRandom()
        val salt = ByteArray(SALT_BYTES).also { rng.nextBytes(it) }
        val baseNonce = ByteArray(NONCE_BYTES).also { rng.nextBytes(it) }
        // 仅保留解密所必需的非敏感容器协议字段，严禁在未加密明文头泄露 hasVault/vaultItemCount/trashCount 等隐私规模信息
        val headerObj = JSONObject().apply {
            put("version", FORMAT_VERSION)
            put("packageType", PACKAGE_TYPE_FULL_BACKUP)
            put("chunkSize", chunkSize)
            put("kdf", KDF_NAME)
            put("iterations", iterations)
            put("saltBase64", base64Encode(salt))
            put("baseNonce12Base64", base64Encode(baseNonce))
            put("schemaVersion", schemaVersion)
        }
        val headerBytes = headerObj.toString().toByteArray(StandardCharsets.UTF_8)
        if (headerBytes.size > MAX_HEADER_BYTES) {
            throw BackupArchiveEngine.BackupException("invalid_argument", "WYE1 header exceeds max length")
        }
        val key = deriveKey(passphrase, salt, iterations)

        val keyCheckCipher = Cipher.getInstance("AES/GCM/NoPadding")
        keyCheckCipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, deriveChunkNonce(baseNonce, 0)))
        keyCheckCipher.updateAAD(headerBytes)
        keyCheckCipher.updateAAD(byteArrayOf(0))
        val keyCheckCiphertext = keyCheckCipher.doFinal(KEY_CHECK_PLAINTEXT)

        val buffered = BufferedOutputStream(delegate, 32 * 1024)
        buffered.write(MAGIC)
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

    /**
     * 写出 WYE1 结束认证块并刷出内层缓冲区，但保持底层 `OutputStream` 打开，
     * 以便在关闭流之前对底层 `FileOutputStream.fd.sync()` 执行真实刷盘。
     */
    fun finishEncryptingStreamWithoutClosingUnderlying(stream: OutputStream) {
        if (stream is ChunkEncryptingOutputStream) {
            stream.finishWithoutClosingUnderlying()
        } else {
            stream.flush()
        }
    }

    fun abortEncryptingStreamQuietly(stream: OutputStream) {
        if (stream is ChunkEncryptingOutputStream) {
            stream.abortAndCloseQuietly()
        } else {
            try { stream.close() } catch (_: Exception) {}
        }
    }

    fun encryptStream(
        plainInput: InputStream,
        encryptedOutput: OutputStream,
        passphrase: String,
        hasVault: Boolean = false,
        vaultItemCount: Int = 0,
        vaultAlbumCount: Int = 0,
        trashCount: Int = 0,
        schemaVersion: Int = BackupArchiveEngine.SCHEMA_VERSION,
        iterations: Int = KDF_ITERATIONS,
        chunkSize: Int = CHUNK_SIZE,
    ) {
        val encOut = openEncryptingOutputStream(
            delegate = encryptedOutput,
            passphrase = passphrase,
            hasVault = hasVault,
            vaultItemCount = vaultItemCount,
            vaultAlbumCount = vaultAlbumCount,
            trashCount = trashCount,
            schemaVersion = schemaVersion,
            iterations = iterations,
            chunkSize = chunkSize,
        )
        val buf = ByteArray(32 * 1024)
        var succeeded = false
        try {
            while (true) {
                val read = plainInput.read(buf)
                if (read <= 0) break
                encOut.write(buf, 0, read)
            }
            finishEncryptingStreamWithoutClosingUnderlying(encOut)
            succeeded = true
        } catch (error: BackupArchiveEngine.BackupException) {
            throw error
        } catch (error: Exception) {
            throw BackupArchiveEngine.BackupException("io_error", error.message ?: "Failed to encrypt stream")
        } finally {
            Arrays.fill(buf, 0.toByte())
            if (encOut is ChunkEncryptingOutputStream) {
                if (succeeded) {
                    try { encOut.close() } catch (_: Exception) {}
                } else {
                    encOut.abortAndCloseQuietly()
                }
            } else {
                try { encOut.close() } catch (_: Exception) {}
            }
        }
    }

    /**
     * 先执行 `<50ms` 快速口令校验，通过后流式逐块认证解密至目标明文文件，彻底防御截断与篡改。
     */
    fun decryptFileToFile(
        encryptedFile: File,
        plainOutputFile: File,
        passphrase: String,
        maxOutputBytes: Long = Long.MAX_VALUE,
        onChunkDecrypted: (Long) -> Unit = {},
    ): Wye1HeaderInfo {
        if (maxOutputBytes < 0L) {
            throw BackupArchiveEngine.BackupException("insufficient_space", "Insufficient space to decrypt backup")
        }
        val header = readHeader(encryptedFile)
        val key = verifyPassphraseFast(header, passphrase)

        var succeeded = false
        plainOutputFile.parentFile?.mkdirs()
        try {
            BufferedInputStream(FileInputStream(encryptedFile), 32 * 1024).use { input ->
                skipExact(input, header.dataStartOffset)
                FileOutputStream(plainOutputFile).use { out ->
                    var chunkIndex = 1
                    var totalPlainBytes = 0L
                    var sawFinal = false
                    val chunkHeader = ByteArray(5)

                    while (!sawFinal) {
                        readExact(input, chunkHeader)
                        val plainLen = bytesToIntBE(chunkHeader, 0)
                        val finalFlag = chunkHeader[4].toInt() and 0xFF
                        if (plainLen < 0 || plainLen > header.chunkSize) {
                            throw BackupArchiveEngine.BackupException("corrupt_archive", "Invalid WYE1 chunk length")
                        }
                        if (finalFlag != 0 && finalFlag != 1) {
                            throw BackupArchiveEngine.BackupException("corrupt_archive", "Invalid WYE1 final flag")
                        }
                        if (finalFlag == 0 && plainLen == 0) {
                            throw BackupArchiveEngine.BackupException("corrupt_archive", "Empty non-final WYE1 chunk")
                        }
                        if (totalPlainBytes > maxOutputBytes - plainLen.toLong()) {
                            throw BackupArchiveEngine.BackupException("insufficient_space", "Decrypted backup exceeds available space")
                        }

                        val cipherBuf = ByteArray(plainLen + GCM_TAG_BYTES)
                        readExact(input, cipherBuf)

                        val plainBytes = try {
                            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                            val nonce = deriveChunkNonce(header.baseNonce, chunkIndex)
                            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, nonce))
                            cipher.updateAAD(header.headerBytes)
                            cipher.updateAAD(buildChunkAadSuffix(chunkIndex, finalFlag))
                            cipher.doFinal(cipherBuf)
                        } catch (_: AEADBadTagException) {
                            throw BackupArchiveEngine.BackupException("corrupt_archive", "WYE1 chunk authentication failed at #$chunkIndex")
                        } catch (_: GeneralSecurityException) {
                            throw BackupArchiveEngine.BackupException("corrupt_archive", "WYE1 chunk decryption error at #$chunkIndex")
                        } finally {
                            Arrays.fill(cipherBuf, 0.toByte())
                        }
                        try {
                            if (plainBytes.size != plainLen) {
                                throw BackupArchiveEngine.BackupException("corrupt_archive", "WYE1 decoded chunk length mismatch")
                            }
                            if (plainBytes.isNotEmpty()) {
                                out.write(plainBytes)
                                totalPlainBytes += plainBytes.size.toLong()
                            }
                        } finally {
                            Arrays.fill(plainBytes, 0.toByte())
                        }
                        onChunkDecrypted(totalPlainBytes)
                        if (finalFlag == 1) {
                            sawFinal = true
                        } else {
                            if (chunkIndex == Int.MAX_VALUE) {
                                throw BackupArchiveEngine.BackupException("corrupt_archive", "WYE1 chunk counter overflow")
                            }
                            chunkIndex++
                        }
                    }

                    // 严格防御尾部额外字节注入
                    if (input.read() != -1) {
                        throw BackupArchiveEngine.BackupException("corrupt_archive", "Unexpected trailing bytes after WYE1 final chunk")
                    }

                    out.flush()
                    try {
                        out.fd.sync()
                    } catch (_: Exception) {
                    }
                }
            }
            succeeded = true
            return header
        } catch (error: BackupArchiveEngine.BackupException) {
            throw error
        } catch (_: EOFException) {
            throw BackupArchiveEngine.BackupException("corrupt_archive", "Truncated WYE1 encrypted backup stream")
        } catch (error: Exception) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            throw BackupArchiveEngine.BackupException(code, error.message ?: "Failed to decrypt backup archive")
        } finally {
            if (!succeeded) {
                plainOutputFile.delete()
            }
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
        private var finished = false
        private var failed = false
        private var closed = false

        override fun write(b: Int) {
            ensureOpen()
            try {
                if (bufferedLen == chunkSize) {
                    flushChunk(isFinal = false)
                }
                buffer[bufferedLen++] = b.toByte()
            } catch (error: Throwable) {
                failed = true
                throw error
            }
        }

        override fun write(b: ByteArray, off: Int, len: Int) {
            ensureOpen()
            if (len <= 0) return
            try {
                var offset = off
                var remaining = len
                while (remaining > 0) {
                    if (bufferedLen == chunkSize) {
                        flushChunk(isFinal = false)
                    }
                    val toCopy = minOf(remaining, chunkSize - bufferedLen)
                    System.arraycopy(b, offset, buffer, bufferedLen, toCopy)
                    bufferedLen += toCopy
                    offset += toCopy
                    remaining -= toCopy
                }
            } catch (error: Throwable) {
                failed = true
                throw error
            }
        }

        override fun flush() {
            if (!closed) {
                out.flush()
            }
        }

        fun finishWithoutClosingUnderlying() {
            if (finished) return
            if (closed) throw IOException("WYE1 stream already closed")
            finished = true
            try {
                flushChunk(isFinal = true)
                out.flush()
            } catch (error: Throwable) {
                failed = true
                throw error
            } finally {
                Arrays.fill(buffer, 0.toByte())
            }
        }

        fun abortAndCloseQuietly() {
            failed = true
            if (closed) {
                Arrays.fill(buffer, 0.toByte())
                return
            }
            closed = true
            try {
                Arrays.fill(buffer, 0.toByte())
            } finally {
                try { out.close() } catch (_: Exception) {}
            }
        }

        override fun close() {
            if (closed) return
            closed = true
            try {
                if (!finished && !failed) {
                    finished = true
                    flushChunk(isFinal = true)
                    out.flush()
                }
            } finally {
                Arrays.fill(buffer, 0.toByte())
                out.close()
            }
        }

        private fun ensureOpen() {
            if (closed || finished) throw IOException("WYE1 stream already closed")
        }

        private fun flushChunk(isFinal: Boolean) {
            if (chunkIndex <= 0) {
                throw IOException("WYE1 chunk counter overflow")
            }
            val finalFlag = if (isFinal) 1 else 0
            val len = bufferedLen
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            val nonce = deriveChunkNonce(baseNonce, chunkIndex)
            cipher.init(Cipher.ENCRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, nonce))
            cipher.updateAAD(headerBytes)
            cipher.updateAAD(buildChunkAadSuffix(chunkIndex, finalFlag))
            val encrypted = cipher.doFinal(buffer, 0, len)
            Arrays.fill(buffer, 0, len, 0.toByte())
            writeIntBE(out, len)
            out.write(finalFlag)
            out.write(encrypted)
            bufferedLen = 0
            if (!isFinal) {
                if (chunkIndex == Int.MAX_VALUE) {
                    throw IOException("WYE1 chunk counter overflow")
                }
                chunkIndex++
            }
        }
    }

    internal fun deriveChunkNonce(baseNonce: ByteArray, chunkIndex: Int): ByteArray =
        BackupArchivePolicy.deriveChunkNonce(baseNonce, chunkIndex)

    private fun buildChunkAadSuffix(chunkIndex: Int, finalFlag: Int): ByteArray = byteArrayOf(
        ((chunkIndex ushr 24) and 0xFF).toByte(),
        ((chunkIndex ushr 16) and 0xFF).toByte(),
        ((chunkIndex ushr 8) and 0xFF).toByte(),
        (chunkIndex and 0xFF).toByte(),
        (finalFlag and 0xFF).toByte(),
    )

    private fun writeIntBE(out: OutputStream, value: Int) {
        out.write((value ushr 24) and 0xFF)
        out.write((value ushr 16) and 0xFF)
        out.write((value ushr 8) and 0xFF)
        out.write(value and 0xFF)
    }

    private fun readIntBE(input: InputStream): Int {
        val buf = ByteArray(4)
        readExact(input, buf)
        return bytesToIntBE(buf, 0)
    }

    private fun bytesToIntBE(buf: ByteArray, offset: Int): Int =
        ((buf[offset].toInt() and 0xFF) shl 24) or
            ((buf[offset + 1].toInt() and 0xFF) shl 16) or
            ((buf[offset + 2].toInt() and 0xFF) shl 8) or
            (buf[offset + 3].toInt() and 0xFF)

    private fun readExact(input: InputStream, buf: ByteArray) {
        var offset = 0
        while (offset < buf.size) {
            val n = input.read(buf, offset, buf.size - offset)
            if (n <= 0) throw EOFException("Unexpected EOF")
            offset += n
        }
    }

    private fun readFullyOrFalse(input: InputStream, buf: ByteArray): Boolean {
        var offset = 0
        while (offset < buf.size) {
            val n = input.read(buf, offset, buf.size - offset)
            if (n <= 0) return false
            offset += n
        }
        return true
    }

    private fun skipExact(input: InputStream, count: Long) {
        var remaining = count
        while (remaining > 0L) {
            val skipped = input.skip(remaining)
            if (skipped > 0L) {
                remaining -= skipped
            } else {
                if (input.read() == -1) throw EOFException("Unexpected EOF while skipping")
                remaining -= 1L
            }
        }
    }

    internal fun base64Encode(data: ByteArray): String = BackupArchivePolicy.base64Encode(data)

    internal fun base64Decode(raw: String): ByteArray = BackupArchivePolicy.base64Decode(raw)

    private fun jsonOptBoolean(obj: JSONObject, key: String, fallback: Boolean): Boolean {
        if (!obj.has(key) || obj.isNull(key)) return fallback
        return when (obj.optString(key, "").trim().lowercase()) {
            "true", "1" -> true
            "false", "0" -> false
            else -> fallback
        }
    }
}
