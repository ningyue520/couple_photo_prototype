package com.withyou.couple_photo_prototype

import android.app.Activity
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.lang.reflect.Method
import java.nio.charset.StandardCharsets
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.SecureRandom
import java.text.SimpleDateFormat
import java.util.Arrays
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ExecutorService
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.Deflater
import java.util.zip.ZipEntry
import java.util.zip.ZipException
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream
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
    const val NONCE_BYTES = 12
    const val GCM_TAG_BITS = 128
    const val GCM_TAG_BYTES = 16
    private const val MAX_HEADER_BYTES = 64 * 1024
    private const val KEY_BITS = 256
    private val KEY_CHECK_PLAINTEXT = "WYE1_KEY_CHECK!!".toByteArray(StandardCharsets.US_ASCII)
    private const val BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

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
            if (!MessageDigest.isEqual(plain, KEY_CHECK_PLAINTEXT)) {
                throw BackupArchiveEngine.BackupException(ErrorClassifier.CODE_WRONG_PASSPHRASE, "Passphrase verification failed")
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
        try {
            while (true) {
                val read = plainInput.read(buf)
                if (read <= 0) break
                encOut.write(buf, 0, read)
            }
            encOut.close()
        } catch (error: BackupArchiveEngine.BackupException) {
            throw error
        } catch (error: Exception) {
            throw BackupArchiveEngine.BackupException("io_error", error.message ?: "Failed to encrypt stream")
        } finally {
            Arrays.fill(buf, 0.toByte())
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
        private var closed = false

        override fun write(b: Int) {
            ensureOpen()
            if (bufferedLen == chunkSize) {
                flushChunk(isFinal = false)
            }
            buffer[bufferedLen++] = b.toByte()
        }

        override fun write(b: ByteArray, off: Int, len: Int) {
            ensureOpen()
            if (len <= 0) return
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
        }

        override fun flush() {
            if (!closed) {
                out.flush()
            }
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

        private fun ensureOpen() {
            if (closed) throw IOException("WYE1 stream already closed")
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

    internal fun deriveChunkNonce(baseNonce: ByteArray, chunkIndex: Int): ByteArray {
        val nonce = baseNonce.copyOf(NONCE_BYTES)
        nonce[8] = (nonce[8].toInt() xor ((chunkIndex ushr 24) and 0xFF)).toByte()
        nonce[9] = (nonce[9].toInt() xor ((chunkIndex ushr 16) and 0xFF)).toByte()
        nonce[10] = (nonce[10].toInt() xor ((chunkIndex ushr 8) and 0xFF)).toByte()
        nonce[11] = (nonce[11].toInt() xor (chunkIndex and 0xFF)).toByte()
        return nonce
    }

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

    internal fun base64Encode(data: ByteArray): String {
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

    internal fun base64Decode(raw: String): ByteArray {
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

    private fun jsonOptBoolean(obj: JSONObject, key: String, fallback: Boolean): Boolean {
        if (!obj.has(key) || obj.isNull(key)) return fallback
        return when (obj.optString(key, "").trim().lowercase()) {
            "true", "1" -> true
            "false", "0" -> false
            else -> fallback
        }
    }
}

/**
 * 离线整库 `.withyou` 备份与预览原子恢复引擎（纯 JVM 逻辑层，便于独立单测验证）。
 */
internal object BackupArchiveEngine {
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
    const val MAX_VOICE_FILE_BYTES = 2 * 1024 * 1024
    const val VAULT_MEDIA_PREFIX = "vault_media/"
    const val VAULT_MEDIA_PRIMARY_PREFIX = "vault_media/primary/"
    const val VAULT_MEDIA_DECOY_PREFIX = "vault_media/decoy/"
    const val RESTORE_TX_FILE_NAME = "restore_tx.json"
    const val RESTORE_RB_TMP_DIR_NAME = ".restore_rb_tmp"

    const val TX_PHASE_PREPARE = "PREPARE"
    const val TX_PHASE_SWAP_FILES = "SWAP_FILES"
    const val TX_PHASE_COMMITTED = "COMMITTED"
    const val TX_PHASE_ROLLED_BACK = "ROLLED_BACK"

    enum class TxRecoveryStatus {
        NO_TX,
        CLEANED_COMMITTED,
        ROLLED_BACK,
        ROLLBACK_INCOMPLETE,
    }

    data class TxRecoveryResult(
        val status: TxRecoveryStatus,
        val errorCode: String? = null,
        val failedItems: List<String> = emptyList(),
        val missingRollbackItems: List<String> = emptyList(),
    ) {
        val handled: Boolean get() = status != TxRecoveryStatus.NO_TX
        val completedCleanly: Boolean
            get() = status == TxRecoveryStatus.CLEANED_COMMITTED || status == TxRecoveryStatus.ROLLED_BACK
    }

    private const val IO_BUFFER_SIZE = 32 * 1024
    private const val MAX_ARCHIVE_ENTRIES = 50_000
    private val WYVM_MAGIC = byteArrayOf('W'.code.toByte(), 'Y'.code.toByte(), 'V'.code.toByte(), 'M'.code.toByte())
    private val SAFE_MEDIA_NAME_REGEX = Regex("""^[A-Za-z0-9._-]+$""")
    private val VALID_VOICE_NAME_REGEX = Regex("""^vn_[a-zA-Z0-9_-]{8,64}\.m4a$""")
    private val ALLOWED_VOICE_M4A_BRANDS = setOf(
        "m4a ", "m4b ", "m4p ", "m4v ", "mp4a", "mp41", "mp42",
        "isom", "iso2", "iso5", "iso6", "dash", "3gp4", "3gp5", "3gp6", "3g2a", "qt  ",
    )
    private val ALLOWED_AUDIO_EXTENSIONS = setOf(
        "mp3", "m4a", "ogg", "aac", "flac", "wav", "opus", "audio",
    )

    private val osRenameMethod: Method? by lazy {
        try {
            Class.forName("android.system.Os")
                .getMethod("rename", String::class.java, String::class.java)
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
        if (name.contains('/') || name.contains('\\') || name.contains("..") || name.indexOf('\u0000') >= 0) return false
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
            val fileName = entryName.removePrefix(USER_PHOTOS_PREFIX)
            return isAllowedMediaFileName(fileName)
        }
        if (entryName.startsWith(USER_AUDIO_PREFIX)) {
            val fileName = entryName.removePrefix(USER_AUDIO_PREFIX)
            return isAllowedAudioFileName(fileName)
        }
        if (entryName.startsWith(USER_VOICE_PREFIX)) {
            val fileName = entryName.removePrefix(USER_VOICE_PREFIX)
            return isAllowedVoiceFileName(fileName)
        }
        if (entryName.startsWith(VAULT_MEDIA_PRIMARY_PREFIX)) {
            val fileName = entryName.removePrefix(VAULT_MEDIA_PRIMARY_PREFIX)
            return isAllowedVaultMediaFileName(fileName)
        }
        if (entryName.startsWith(VAULT_MEDIA_DECOY_PREFIX)) {
            val fileName = entryName.removePrefix(VAULT_MEDIA_DECOY_PREFIX)
            return isAllowedVaultMediaFileName(fileName)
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
                    val attached = cap.optJSONArray("attachedPhotoPaths") ?: continue
                    for (j in 0 until attached.length()) {
                        collectMediaPath(attached.optString(j, ""))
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

        if (memoriesBytes != null) {
            try {
                val mem = JSONObject(String(memoriesBytes, StandardCharsets.UTF_8))
                collectVoiceMap(mem.optJSONObject("voiceNotes"))
                if (mem.has("voiceNote") && !mem.isNull("voiceNote")) {
                    collectVoiceAttachmentObj(mem.optJSONObject("voiceNote"))
                }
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
        var processed = 0
        var customAudioBytes = 0L
        var voiceNoteBytes = 0L
        val recordedFiles = mutableListOf<RecordedFile>()

        onProgress(0, totalUnits)

        val zos = ZipOutputStream(BufferedOutputStream(outputStream, IO_BUFFER_SIZE))
        try {
            // JSON 文本条目使用默认压缩，已压缩的媒体/音频/密文条目切 NO_COMPRESSION 节省 CPU 与耗时
            zos.setLevel(Deflater.DEFAULT_COMPRESSION)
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

            zos.setLevel(Deflater.NO_COMPRESSION)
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

            zos.setLevel(Deflater.DEFAULT_COMPRESSION)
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
    ): ExportSummary {
        var summaryRef: ExportSummary? = null
        var succeeded = false
        tempArchiveFile.parentFile?.mkdirs()
        if (tempArchiveFile.exists()) {
            tempArchiveFile.delete()
        }
        try {
            runExclusiveSnapshot {
                val photosDir = File(filesDir, "user_photos")
                val audioDir = File(filesDir, "user_audio")
                val voiceDir = File(filesDir, "user_voice")

                val libraryBytes = readHealthyStateBytesStrict(filesDir, ENTRY_LIBRARY)
                val memoriesBytes = readHealthyStateBytesStrict(filesDir, ENTRY_MEMORIES)
                val ritualsBytes = readHealthyStateBytesStrict(filesDir, ENTRY_RITUALS)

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
                        val f = File(photosDir, name)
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
                val requiredSpace = if (estimatedPayloadBytes > Long.MAX_VALUE - SPACE_SAFETY_MARGIN_BYTES) {
                    Long.MAX_VALUE
                } else {
                    estimatedPayloadBytes + SPACE_SAFETY_MARGIN_BYTES
                }
                if (availableSpaceBytes < requiredSpace) {
                    throw BackupException("insufficient_space", "Insufficient space to stage private export archive")
                }

                val isEncrypted = !passphrase.isNullOrEmpty()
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
                    summaryRef = exportArchive(
                        libraryBytes = libraryBytes,
                        memoriesBytes = memoriesBytes,
                        ritualsBytes = ritualsBytes,
                        photoFiles = mediaFiles,
                        audioFiles = audioFiles,
                        voiceFiles = voiceFiles,
                        vaultFiles = vaultFiles,
                        outputStream = targetOut,
                        exportedAtMs = exportedAtMs,
                        onProgress = onProgress,
                        requiredPhotoNames = requiredPhotos,
                        requiredAudioNames = requiredAudio,
                        requiredVoiceNames = referencedVoices,
                        afterIndexCollectedHook = afterIndexCollectedHook,
                    )
                    if (isEncrypted) {
                        targetOut.close()
                    } else {
                        rawOut.flush()
                    }
                    try {
                        rawOut.fd.sync()
                    } catch (_: Exception) {
                    }
                }
            }
            succeeded = true
            return summaryRef ?: throw BackupException("io_error", "Failed to build snapshot backup archive")
        } finally {
            if (!succeeded) {
                try { tempArchiveFile.delete() } catch (_: Exception) {}
            }
        }
    }

    internal fun collectVaultExportFilesFromDir(filesDir: File): VaultExportFiles? {
        val headerFile = File(filesDir, ENTRY_VAULT_HEADER)
        val primaryStateFile = File(filesDir, ENTRY_VAULT_STATE_PRIMARY)
        val decoyStateFile = File(filesDir, ENTRY_VAULT_STATE_DECOY)
        val primaryMediaDir = File(filesDir, "vault_media/primary")
        val decoyMediaDir = File(filesDir, "vault_media/decoy")

        val headerBytes = if (headerFile.isFile) headerFile.readBytes() else null
        val primaryStateBytes = if (primaryStateFile.isFile) primaryStateFile.readBytes() else null
        val decoyStateBytes = if (decoyStateFile.isFile) decoyStateFile.readBytes() else null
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

            val expectedFiles = parseExpectedFiles(manifest)
            for ((expectedPath, _) in expectedFiles) {
                if (!entries.containsKey(expectedPath)) {
                    throw BackupException("corrupt_archive", "Archive is missing declared file: $expectedPath")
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

            val requiredSpace = if (estimatedBytes > Long.MAX_VALUE - SPACE_SAFETY_MARGIN_BYTES) {
                Long.MAX_VALUE
            } else {
                estimatedBytes + SPACE_SAFETY_MARGIN_BYTES
            }
            if (availableSpaceBytes < requiredSpace) {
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
        archiveFile: File,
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
    ) {
        // 先复用全量包体、白名单路径、manifest 与空间校验。
        inspectArchive(
            archiveFile = archiveFile,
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
            val sandboxCanonicalPrefix = sandboxDir.canonicalPath + File.separator
            val zip = try {
                ZipFile(archiveFile)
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
                val expectedFiles = parseExpectedFiles(manifest)

                val dataEntries = mutableListOf<ZipEntry>()
                val enumeration = zf.entries()
                while (enumeration.hasMoreElements()) {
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
                        dataEntries.add(entry)
                    }
                }

                val totalSteps = (dataEntries.size + 2).coerceAtLeast(1)
                var processed = 0
                var totalExtractedBytes = 0L
                val maxExtractableBytes = (availableSpaceBytes - SPACE_SAFETY_MARGIN_BYTES).coerceAtLeast(0L)
                val emitRestoreStep = { step: Int ->
                    onProgress((10 + (step * 90 / totalSteps)).coerceIn(10, 100), 100)
                }
                emitRestoreStep(0)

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
                    emitRestoreStep(processed)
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

                processed++
                emitRestoreStep(processed)

                // 仅当调用方显式同意替换且归档确实包含暗室数据时才覆盖本机暗室，恢复无暗室老包绝不误删本机暗室！
                val effectiveReplaceVault = replaceLocalVault && sandboxHasVault

                // 最终两阶段事务日志切换：先排空写盘队列再拿独占锁，任何失败或进程强杀均支持可重复幂等回滚/自愈
                runExclusiveSwap {
                    performAtomicSwapWithTxLog(
                        filesDir = filesDir,
                        sandboxDir = sandboxDir,
                        rollbackDir = rollbackDir,
                        sessionId = sessionId,
                        replaceVault = effectiveReplaceVault,
                        onBeforeFinalizeSwap = onBeforeFinalizeSwap,
                        simulateCrashBeforeCommit = simulateCrashBeforeCommit,
                        rollbackItemFailureHook = rollbackItemFailureHook,
                        simulateCrashAfterRolledBackMarker = simulateCrashAfterRolledBackMarker,
                    )
                }

                if (effectiveReplaceVault && !simulateCrashBeforeCommit) {
                    try {
                        onVaultReplaced()
                    } catch (_: Exception) {
                    }
                }

                processed++
                emitRestoreStep(processed)
            }
        } finally {
            sandboxDir.deleteRecursively()
        }
    }

    /**
     * 冷启动事务自愈（兼容 Boolean 返回值）：内部直接收敛至 [recoverIncompleteRestoreDetailed]。
     * 返回 true 表示存在活跃事务并已完整收敛（`CLEANED_COMMITTED` 或 `ROLLED_BACK`）。
     */
    fun recoverIncompleteRestoreIfNeeded(filesDir: File): Boolean =
        recoverIncompleteRestoreDetailed(filesDir).completedCleanly

    /**
     * 完整版冷启动事务自愈（与即时回滚共享同一套幂等恢复函数 [executeTxRollback]）：
     * - `COMMITTED` / `ROLLED_BACK`：线上数据已处于最终一致态，仅补做回滚仓、暂存区与事务日志清理；
     * - `PREPARE`：仅从回滚仓以同分区暂存副本恢复已搬入的项，严禁删除未搬走的线上原文件；
     * - `SWAP_FILES`：绝不移动消耗回滚源，校验 `backedUpItems` 回滚源完整性后逐项以同分区暂存副本替换线上目标；
     *   仅删除切换前本来就不存在的线上半成品；全部确认成功后先原子记录 `ROLLED_BACK`，再清理回滚仓与事务日志；
     * - 旧版 `SWAP_FILES` 日志若缺失预期回滚源，保留现有线上目标与剩余回滚仓，返回 `ROLLBACK_INCOMPLETE`。
     */
    fun recoverIncompleteRestoreDetailed(
        filesDir: File,
        rollbackItemFailureHook: ((String) -> Boolean)? = null,
        simulateCrashAfterRolledBackMarker: Boolean = false,
    ): TxRecoveryResult {
        val txFile = File(filesDir, RESTORE_TX_FILE_NAME)
        if (!txFile.isFile) {
            return TxRecoveryResult(TxRecoveryStatus.NO_TX)
        }
        val tx = try {
            JSONObject(txFile.readText(StandardCharsets.UTF_8))
        } catch (_: Exception) {
            txFile.delete()
            return TxRecoveryResult(TxRecoveryStatus.NO_TX)
        }
        return executeTxRollback(
            filesDir = filesDir,
            txFile = txFile,
            tx = tx,
            rollbackItemFailureHook = rollbackItemFailureHook,
            simulateCrashAfterRolledBackMarker = simulateCrashAfterRolledBackMarker,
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
    ): TxRecoveryResult {
        val sessionId = tx.optString("sessionId", "").trim()
        val phase = tx.optString("phase", "").trim()
        val rollbackPath = tx.optString("rollbackDir", "").trim()
        val rollbackDir = if (rollbackPath.isNotEmpty()) File(rollbackPath) else null
        val replaceVault = jsonOptBoolean(tx, "replaceVault", false)
        val touchedItems = parseStringArray(tx.optJSONArray("touchedItems")).filter(::isAllowedTxManagedItem)
        val backedUpItems = parseStringArray(tx.optJSONArray("backedUpItems")).filter(::isAllowedTxManagedItem)
        val stagingTmpRoot = File(filesDir, RESTORE_RB_TMP_DIR_NAME)

        // 终态：COMMITTED 或 ROLLED_BACK 均绝不再修改任何线上数据，只补做回滚仓、暂存目录与事务日志清理。
        if (phase == TX_PHASE_COMMITTED || phase == TX_PHASE_ROLLED_BACK) {
            try { stagingTmpRoot.deleteRecursively() } catch (_: Exception) {}
            val cleanedRollback = rollbackDir == null || !rollbackDir.exists() || rollbackDir.deleteRecursively()
            if (cleanedRollback) {
                txFile.delete()
            }
            return TxRecoveryResult(
                status = if (phase == TX_PHASE_COMMITTED) TxRecoveryStatus.CLEANED_COMMITTED else TxRecoveryStatus.ROLLED_BACK,
            )
        }

        val failedItems = mutableListOf<String>()

        if (phase == TX_PHASE_PREPARE) {
            // PREPARE 阶段中断：尚未写入任何新文件，严禁删除未搬走的线上原文件，仅用副本还原已进入 rollbackDir 的项。
            if (rollbackDir != null && rollbackDir.isDirectory) {
                val restoreOrder = LinkedHashSet<String>()
                backedUpItems.forEach(restoreOrder::add)
                rollbackDir.listFiles()?.forEach { child ->
                    if (isAllowedTxManagedItem(child.name)) restoreOrder.add(child.name)
                }
                for (itemName in restoreOrder) {
                    val rbSource = File(rollbackDir, itemName)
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
        } else {
            // SWAP_FILES（或未知非终态）：
            // 1. 先校验所有预期 backedUpItems 回滚源均完整存在；若旧版日志缺失预期回滚源，保留现有目标与剩余回滚仓并报错。
            val missingSources = mutableListOf<String>()
            for (itemName in backedUpItems) {
                val rbSource = if (rollbackDir != null) File(rollbackDir, itemName) else null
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
                )
            }

            // 2. 逐项从完整的 rollbackDir 以同分区暂存副本原子覆盖线上目标（全程绝不移动/删除 rollbackDir 中的源项）。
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

            // 3. 仅对切换前本来就不存在（在 touchedItems 中但不在 backedUpSet 中）的项，删除其线上半成品。
            if (failedItems.isEmpty()) {
                for (itemName in touchedItems) {
                    if (itemName in backedUpSet) continue
                    val liveTarget = File(filesDir, itemName)
                    if (liveTarget.exists()) {
                        try {
                            if (liveTarget.isDirectory) liveTarget.deleteRecursively() else liveTarget.delete()
                        } catch (_: Exception) {
                            failedItems.add(itemName)
                        }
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
            )
        }

        // 全部回滚项 100% 确认成功：先原子落盘 ROLLED_BACK 标记，再清理回滚仓与事务日志。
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
                )
            } catch (_: Exception) {
                return TxRecoveryResult(
                    status = TxRecoveryStatus.ROLLBACK_INCOMPLETE,
                    errorCode = ErrorClassifier.CODE_ROLLBACK_INCOMPLETE,
                    failedItems = listOf(RESTORE_TX_FILE_NAME),
                )
            }
        }

        // 测试断点钩子：模拟 ROLLED_BACK 落盘后、清理完成前进程退出。
        if (simulateCrashAfterRolledBackMarker) {
            return TxRecoveryResult(status = TxRecoveryStatus.ROLLED_BACK)
        }

        val cleanedRollback = rollbackDir == null || !rollbackDir.exists() || rollbackDir.deleteRecursively()
        if (cleanedRollback) {
            txFile.delete()
        }
        return TxRecoveryResult(status = TxRecoveryStatus.ROLLED_BACK)
    }

    /**
     * 非破坏性回滚恢复单项：保持 `rbSource` 完整不消耗，复制到 `filesDir` 同分区暂存副本并 `fsync` 后原子替换 `liveTarget`。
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
                copyDirectoryTreeSynced(rbSource, tmpDir)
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
                copyFileSynced(rbSource, tmpFile)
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

    private fun copyFileSynced(source: File, dest: File) {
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

    private fun copyDirectoryTreeSynced(sourceDir: File, destDir: File) {
        if (!destDir.mkdirs() && !destDir.isDirectory) {
            throw IOException("Could not create staging directory ${destDir.name}")
        }
        val children = sourceDir.listFiles() ?: return
        for (child in children) {
            val target = File(destDir, child.name)
            if (child.isDirectory) {
                copyDirectoryTreeSynced(child, target)
            } else if (child.isFile) {
                copyFileSynced(child, target)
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

    private fun isAllowedTxManagedItem(name: String): Boolean = name in setOf(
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
    ) {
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
        if (replaceVault) {
            managedItems.add(ENTRY_VAULT_HEADER)
            managedItems.add(ENTRY_VAULT_STATE_PRIMARY)
            managedItems.add(ENTRY_VAULT_STATE_DECOY)
            managedItems.add("vault_media")
        }

        val backedUpItems = mutableListOf<String>()
        val plannedBackupItems = managedItems.filter { File(filesDir, it).exists() }
        val txFile = File(filesDir, RESTORE_TX_FILE_NAME)
        var currentPhase = TX_PHASE_PREPARE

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
            )

            for (itemName in managedItems) {
                val live = File(filesDir, itemName)
                if (live.exists()) {
                    moveReplace(live, File(rollbackDir, itemName))
                    backedUpItems.add(itemName)
                }
            }

            // 阶段 2 (SWAP_FILES)：全部旧文件已安全移入回滚仓，落盘 SWAP_FILES 后再移入新文件
            writeTxLogAtomic(
                txFile = txFile,
                sessionId = sessionId,
                phase = TX_PHASE_SWAP_FILES,
                rollbackDir = rollbackDir,
                replaceVault = replaceVault,
                touchedItems = managedItems,
                backedUpItems = backedUpItems,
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
                return
            }

            // 阶段 3 (COMMITTED)：事务提交落盘后清理回滚快照与事务日志
            writeTxLogAtomic(
                txFile = txFile,
                sessionId = sessionId,
                phase = TX_PHASE_COMMITTED,
                rollbackDir = rollbackDir,
                replaceVault = replaceVault,
                touchedItems = managedItems,
                backedUpItems = backedUpItems,
            )
            rollbackDir.deleteRecursively()
            txFile.delete()
        } catch (error: Throwable) {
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
                )
            }
            val rollbackOutcome = executeTxRollback(
                filesDir = filesDir,
                txFile = txFile,
                tx = txObj,
                rollbackItemFailureHook = rollbackItemFailureHook,
                simulateCrashAfterRolledBackMarker = simulateCrashAfterRolledBackMarker,
            )
            if (rollbackOutcome.status == TxRecoveryStatus.ROLLBACK_INCOMPLETE) {
                throw BackupException(
                    ErrorClassifier.CODE_ROLLBACK_INCOMPLETE,
                    "Restore failed and original library rollback is incomplete; restart app to finish recovery",
                )
            }

            if (error is BackupException) throw error
            throw BackupException("io_error", error.message ?: "Atomic restore swap failed and rolled back")
        }
    }

    private fun buildTxJsonObject(
        sessionId: String,
        phase: String,
        rollbackDir: File,
        replaceVault: Boolean,
        touchedItems: List<String>,
        backedUpItems: List<String>,
    ): JSONObject = JSONObject().apply {
        put("sessionId", sessionId)
        put("phase", phase)
        put("rollbackDir", rollbackDir.absolutePath)
        put("replaceVault", replaceVault)
        put("updatedAtMs", System.currentTimeMillis())
        put("touchedItems", JSONArray().apply { touchedItems.forEach(::put) })
        put("backedUpItems", JSONArray().apply { backedUpItems.forEach(::put) })
    }

    private fun writeTxLogAtomic(
        txFile: File,
        sessionId: String,
        phase: String,
        rollbackDir: File,
        replaceVault: Boolean,
        touchedItems: List<String>,
        backedUpItems: List<String>,
    ) {
        val obj = buildTxJsonObject(
            sessionId = sessionId,
            phase = phase,
            rollbackDir = rollbackDir,
            replaceVault = replaceVault,
            touchedItems = touchedItems,
            backedUpItems = backedUpItems,
        )
        val tmp = File(txFile.parentFile, "${txFile.name}.tmp")
        writeTextSynced(tmp, obj.toString())
        if (!atomicRenameFile(tmp, txFile)) {
            tmp.delete()
            throw IOException("Failed to atomically persist restore_tx.json")
        }
    }

    private fun atomicRenameFile(source: File, target: File): Boolean {
        val renameMethod = osRenameMethod
        if (renameMethod != null) {
            try {
                renameMethod.invoke(null, source.absolutePath, target.absolutePath)
                return true
            } catch (_: Throwable) {
            }
        }
        if (target.exists()) {
            target.delete()
        }
        return source.renameTo(target)
    }

    private fun moveReplace(source: File, target: File) {
        if (target.exists()) {
            if (target.isDirectory) target.deleteRecursively() else target.delete()
        }
        target.parentFile?.mkdirs()
        if (!source.isDirectory && atomicRenameFile(source, target)) return
        if (source.renameTo(target)) return
        if (source.isDirectory) {
            if (!source.copyRecursively(target, overwrite = true)) {
                throw IOException("Failed to move directory ${source.name}")
            }
            source.deleteRecursively()
        } else {
            source.copyTo(target, overwrite = true)
            if (!source.delete()) {
                throw IOException("Failed to remove source after copy: ${source.name}")
            }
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

    private fun parseExpectedFiles(manifest: JSONObject): Map<String, ExpectedFile> {
        val result = LinkedHashMap<String, ExpectedFile>()
        val files = manifest.optJSONArray("files") ?: return result
        for (i in 0 until files.length()) {
            val item = files.optJSONObject(i)
                ?: throw BackupException("invalid_manifest", "Invalid manifest files entry")
            val path = item.optString("path", "").trim()
            if (!isSafeArchiveEntryPath(path) || path == ENTRY_MANIFEST) {
                throw BackupException("invalid_manifest", "Unsafe or invalid path in manifest: $path")
            }
            val size = if (item.has("size") && !item.isNull("size")) item.optLong("size", -1L) else null
            if (size != null && size < 0L) {
                throw BackupException("invalid_manifest", "Negative file size in manifest: $path")
            }
            val sha256 = item.optString("sha256", "").trim().takeIf { it.isNotEmpty() }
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

    private fun extractEntryAndHash(
        zf: ZipFile,
        entry: ZipEntry,
        destFile: File,
        remainingBudget: Long,
    ): Pair<Long, String> {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(IO_BUFFER_SIZE)
        var written = 0L
        zf.getInputStream(entry).use { input ->
            FileOutputStream(destFile).use { out ->
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    written += read.toLong()
                    if (written > remainingBudget) {
                        throw BackupException("insufficient_space", "Archive extraction exceeded available storage budget")
                    }
                    out.write(buffer, 0, read)
                    digest.update(buffer, 0, read)
                }
                out.flush()
                try {
                    out.fd.sync()
                } catch (_: Exception) {
                }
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

/**
 * Android 原生整库离线备份与恢复控制器：
 * - 支持 V7.0 `WYE1` 256KB 分块 AES-256-GCM 零明文落盘流式加密导出与 `<50ms` 错口令快检解锁；
 * - 支持暗室分舱导出与受保护恢复（恢复无暗室老包默认不触碰本机暗室）；
 * - 接入 `StorageMaintenanceGate` 共享/独占写盘闸门与 `restore_tx.json` 两阶段事务崩溃自愈。
 */
internal class BackupArchiveController(
    private val activity: Activity,
    private val storageExecutor: ExecutorService,
    @Suppress("UNUSED_PARAMETER") sharedStorageGuard: (() -> Unit) -> Unit = { it() },
    private val exclusiveStorageGuard: (() -> Unit) -> Unit = { it() },
    private val onClearThumbCache: () -> Unit = {},
    private val onVaultReplaced: () -> Unit = {},
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/backup"
        const val EVENT_CHANNEL = "couple_photo_prototype/backup_progress"
        const val EXPORT_REQUEST = 4201
        const val INSPECT_REQUEST = 4202

        private const val STAGING_EXPIRE_MS = 24L * 60L * 60L * 1000L
        private val backupExecutor = ThreadPoolExecutor(1, 1, 0L, TimeUnit.SECONDS, ArrayBlockingQueue(4))
        private val mainHandler = Handler(Looper.getMainLooper())
        private val activeExportTempNames = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

        private val uriParseMethod: Method? by lazy {
            try {
                Uri::class.java.getMethod("parse", String::class.java)
            } catch (_: Throwable) {
                null
            }
        }

        fun recoverIncompleteRestoreIfNeeded(filesDir: File): Boolean =
            BackupArchiveEngine.recoverIncompleteRestoreIfNeeded(filesDir)

        fun recoverIncompleteRestoreDetailed(filesDir: File): BackupArchiveEngine.TxRecoveryResult =
            BackupArchiveEngine.recoverIncompleteRestoreDetailed(filesDir)

        /**
         * 立即清理暂存目录中所有已解密明文 ZIP（`*.decrypted.withyou`）。
         * 仅在冷启动（`includeExportTemp = true`）时顺带清理非活跃的未完成导出临时包（`*.export.tmp`），
         * 防止切后台（`onStop`）或 `dispose` 误删正在进行中的导出临时归档。
         */
        fun purgeDecryptedStagingFiles(cacheDir: File, includeExportTemp: Boolean = false) {
            val dir = File(cacheDir, "backup_staging")
            if (!dir.isDirectory) return
            dir.listFiles()?.filter { file ->
                if (!file.isFile) return@filter false
                if (file.name.endsWith(".decrypted.withyou")) {
                    true
                } else {
                    includeExportTemp &&
                        file.name.endsWith(".export.tmp") &&
                        !activeExportTempNames.contains(file.name)
                }
            }?.forEach {
                try { it.delete() } catch (_: Exception) {}
            }
        }
    }

    private val filesDir: File by lazy { activity.filesDir }
    private val stagingDir: File by lazy { File(activity.cacheDir, "backup_staging").apply { mkdirs() } }
    private val restoreTmpRoot: File by lazy { File(filesDir, "backup_restore_tmp").apply { mkdirs() } }
    private val rollbackTmpRoot: File by lazy { File(filesDir, "backup_rollback_tmp").apply { mkdirs() } }

    private val busy = AtomicBoolean(false)
    @Volatile
    private var runningInBackground = false
    @Volatile
    private var pendingRequestCode: Int? = null
    @Volatile
    private var pendingResult: MethodChannel.Result? = null
    @Volatile
    private var pendingToken: String? = null
    @Volatile
    private var pendingExportPassphrase: String? = null
    @Volatile
    private var pendingIncludeVault: Boolean = false
    @Volatile
    private var progressSink: EventChannel.EventSink? = null
    @Volatile
    private var progressSinkToken: Any? = null
    private var pendingResumeCheck: Runnable? = null
    private val uriToSessionMap = java.util.concurrent.ConcurrentHashMap<String, String>()

    fun setProgressSink(sink: EventChannel.EventSink?, token: Any? = null) {
        progressSink = sink
        progressSinkToken = token
    }

    fun clearProgressSink(sink: EventChannel.EventSink?, token: Any? = null) {
        if (token != null) {
            if (progressSinkToken == token) {
                progressSink = null
                progressSinkToken = null
            }
        } else if (sink == null || progressSink === sink) {
            progressSink = null
            progressSinkToken = null
        }
    }

    private fun isFullscreenHostFocused(): Boolean {
        val inMultiWindow = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
            activity.isInMultiWindowMode
        return !inMultiWindow && activity.hasWindowFocus()
    }

    fun onHostPaused() {
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        pendingResumeCheck = null
    }

    fun onHostResumed() = scheduleResumeRecoveryIfEligible()

    fun onHostWindowFocusGained() = scheduleResumeRecoveryIfEligible()

    private fun scheduleResumeRecoveryIfEligible() {
        val token = pendingToken ?: return
        if (pendingRequestCode == null || pendingResult == null || !isFullscreenHostFocused()) return
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        val check = Runnable {
            pendingResumeCheck = null
            if (!isFullscreenHostFocused()) return@Runnable
            if (pendingToken == token) {
                val callback = pendingResult
                pendingResult = null
                pendingRequestCode = null
                pendingToken = null
                pendingExportPassphrase = null
                pendingIncludeVault = false
                busy.set(false)
                if (callback != null) {
                    ErrorClassifier.DiagnosticRing.record("backup", "resume_recover", ErrorClassifier.CODE_CANCELLED)
                    callback.success(mapOf("status" to "cancelled"))
                }
            }
        }
        pendingResumeCheck = check
        mainHandler.postDelayed(check, 1200L)
    }

    private fun reclaimStaleAwaitingIfPossible() {
        if (!busy.get() || runningInBackground || pendingToken == null) return
        if (!activity.hasWindowFocus()) return
        onHostPaused()
        val callback = pendingResult
        pendingResult = null
        pendingRequestCode = null
        pendingToken = null
        pendingExportPassphrase = null
        pendingIncludeVault = false
        busy.set(false)
        if (callback != null) {
            ErrorClassifier.DiagnosticRing.record("backup", "stale_reclaim", ErrorClassifier.CODE_CANCELLED)
            callback.success(mapOf("status" to "cancelled"))
        }
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "exportBackup" -> {
                val passphrase = call.argument<String>("passphrase")?.takeIf { it.isNotEmpty() }
                val includeVault = call.argument<Boolean>("includeVault") ?: false
                launchExport(passphrase, includeVault, result)
            }
            "inspectBackup" -> {
                val rawUri = call.argument<String>("uri")?.trim()?.takeIf { it.isNotEmpty() }
                if (rawUri != null) {
                    inspectDirectUri(rawUri, result)
                } else {
                    launchInspect(result)
                }
            }
            "unlockInspectBackup" -> {
                val rawSessionId = resolveSessionIdArg(
                    call.argument<String>("sessionId"),
                    call.argument<String>("uri"),
                )
                val passphrase = call.argument<String>("passphrase")
                unlockInspectBackup(rawSessionId, passphrase, result)
            }
            "commitRestore" -> {
                val rawSessionId = resolveSessionIdArg(
                    call.argument<String>("sessionId"),
                    call.argument<String>("uri"),
                )
                val passphrase = call.argument<String>("passphrase")?.takeIf { it.isNotEmpty() }
                val replaceLocalVault = call.argument<Boolean>("replaceLocalVault") ?: false
                commitRestore(rawSessionId, passphrase, replaceLocalVault, result)
            }
            "cancelRestore" -> {
                val rawSessionId = resolveSessionIdArg(
                    call.argument<String>("sessionId"),
                    call.argument<String>("uri"),
                )
                cancelRestore(rawSessionId, result)
            }
            else -> result.notImplemented()
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != EXPORT_REQUEST && requestCode != INSPECT_REQUEST) return false
        onHostPaused()
        val expected = pendingRequestCode
        val callback = pendingResult
        if (expected != requestCode || callback == null) return true
        val exportPassphrase = pendingExportPassphrase
        val includeVault = pendingIncludeVault
        pendingRequestCode = null
        pendingResult = null
        pendingToken = null
        pendingExportPassphrase = null
        pendingIncludeVault = false

        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            busy.set(false)
            callback.success(mapOf("status" to "cancelled"))
            return true
        }

        runningInBackground = true
        try {
            backupExecutor.execute {
                try {
                    if (requestCode == EXPORT_REQUEST) {
                        runExportTask(uri, exportPassphrase, includeVault, callback)
                    } else {
                        runInspectTask(uri, null, callback)
                    }
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("backup", "activity_task", code)
                    postResult(callback, mapOf("status" to "failure", "errorCode" to code))
                } finally {
                    runningInBackground = false
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            runningInBackground = false
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "activity_result", ErrorClassifier.CODE_BUSY)
            callback.success(mapOf("status" to "failure", "errorCode" to "busy"))
        } catch (t: Throwable) {
            runningInBackground = false
            busy.set(false)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "activity_submit", code)
            callback.success(mapOf("status" to "failure", "errorCode" to code))
        }
        return true
    }

    fun dispose() {
        onHostPaused()
        progressSink = null
        progressSinkToken = null
        val callback = pendingResult
        pendingResult = null
        pendingRequestCode = null
        pendingToken = null
        pendingExportPassphrase = null
        pendingIncludeVault = false
        try {
            purgeDecryptedStagingFiles(activity.cacheDir)
        } catch (_: Exception) {
        }
        if (callback != null && !runningInBackground) {
            busy.set(false)
            mainHandler.post {
                callback.success(mapOf("status" to "cancelled"))
            }
        }
    }

    private fun launchExport(
        passphrase: String?,
        includeVault: Boolean,
        result: MethodChannel.Result,
    ) {
        if (includeVault && passphrase.isNullOrEmpty()) {
            ErrorClassifier.DiagnosticRing.record("backup", "export", ErrorClassifier.CODE_WRONG_PASSPHRASE)
            result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_WRONG_PASSPHRASE))
            return
        }
        reclaimStaleAwaitingIfPossible()
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "export", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        val dateStamp = SimpleDateFormat("yyyyMMdd", Locale.US).format(Date())
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "application/octet-stream"
            putExtra(Intent.EXTRA_TITLE, "withyou-backup-$dateStamp.withyou")
        }
        pendingToken = UUID.randomUUID().toString()
        pendingRequestCode = EXPORT_REQUEST
        pendingResult = result
        pendingExportPassphrase = passphrase
        pendingIncludeVault = includeVault
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, EXPORT_REQUEST)
        } catch (error: Exception) {
            pendingToken = null
            pendingRequestCode = null
            pendingResult = null
            pendingExportPassphrase = null
            pendingIncludeVault = false
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "launch_export", ErrorClassifier.classify(error))
            result.success(mapOf("status" to "failure", "errorCode" to "io_error"))
        }
    }

    private fun launchInspect(result: MethodChannel.Result) {
        reclaimStaleAwaitingIfPossible()
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        pendingToken = UUID.randomUUID().toString()
        pendingRequestCode = INSPECT_REQUEST
        pendingResult = result
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, INSPECT_REQUEST)
        } catch (error: Exception) {
            pendingToken = null
            pendingRequestCode = null
            pendingResult = null
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "launch_inspect", ErrorClassifier.classify(error))
            result.success(mapOf("status" to "failure", "errorCode" to "io_error"))
        }
    }

    private fun inspectDirectUri(rawUri: String, result: MethodChannel.Result) {
        val uri = parseUriSafely(rawUri)
        if (uri == null) {
            result.success(mapOf("status" to "failure", "errorCode" to "corrupt_archive"))
            return
        }
        reclaimStaleAwaitingIfPossible()
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        runningInBackground = true
        try {
            backupExecutor.execute {
                try {
                    runInspectTask(uri, rawUri, result)
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("backup", "inspect_direct", code)
                    postResult(result, mapOf("status" to "failure", "errorCode" to code))
                } finally {
                    runningInBackground = false
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            runningInBackground = false
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
        } catch (t: Throwable) {
            runningInBackground = false
            busy.set(false)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "inspect_direct_submit", code)
            result.success(mapOf("status" to "failure", "errorCode" to code))
        }
    }

    private fun unlockInspectBackup(
        rawSessionId: String?,
        passphrase: String?,
        result: MethodChannel.Result,
    ) {
        val sessionId = rawSessionId?.trim()
        if (sessionId.isNullOrEmpty() || !isValidUuid(sessionId)) {
            ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", "invalid_session")
            result.success(mapOf("status" to "failure", "errorCode" to "invalid_session"))
            return
        }
        if (passphrase.isNullOrEmpty()) {
            ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", ErrorClassifier.CODE_WRONG_PASSPHRASE)
            result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_WRONG_PASSPHRASE))
            return
        }
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        try {
            backupExecutor.execute {
                val decryptedFile = File(stagingDir, "$sessionId.decrypted.withyou")
                try {
                    val staged = File(stagingDir, "$sessionId.withyou")
                    if (!staged.isFile) {
                        ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", "invalid_session")
                        postResult(result, mapOf("status" to "failure", "errorCode" to "invalid_session"))
                        return@execute
                    }
                    if (!Wye1CryptoStream.isWye1File(staged)) {
                        val summary = BackupArchiveEngine.inspectArchive(
                            archiveFile = staged,
                            availableSpaceBytes = filesDir.usableSpace,
                            onProgress = { processed, total -> emitProgress("inspect", processed, total) },
                        )
                        postResult(result, buildReadyInspectPayload(sessionId, summary, isEncrypted = false))
                        return@execute
                    }
                    val maxBudget = (stagingDir.usableSpace - BackupArchiveEngine.SPACE_SAFETY_MARGIN_BYTES)
                        .coerceAtLeast(0L)
                    Wye1CryptoStream.decryptFileToFile(
                        encryptedFile = staged,
                        plainOutputFile = decryptedFile,
                        passphrase = passphrase,
                        maxOutputBytes = maxBudget,
                    )
                    val summary = BackupArchiveEngine.inspectArchive(
                        archiveFile = decryptedFile,
                        availableSpaceBytes = filesDir.usableSpace,
                        onProgress = { processed, total -> emitProgress("inspect", processed, total) },
                    )
                    postResult(result, buildReadyInspectPayload(sessionId, summary, isEncrypted = true))
                } catch (error: BackupArchiveEngine.BackupException) {
                    decryptedFile.delete()
                    ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", error.errorCode)
                    postResult(result, mapOf("status" to "failure", "errorCode" to error.errorCode))
                } catch (t: Throwable) {
                    decryptedFile.delete()
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", code)
                    postResult(result, mapOf("status" to "failure", "errorCode" to code))
                } finally {
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
        } catch (t: Throwable) {
            busy.set(false)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect_submit", code)
            result.success(mapOf("status" to "failure", "errorCode" to code))
        }
    }

    private fun commitRestore(
        rawSessionId: String?,
        passphrase: String?,
        replaceLocalVault: Boolean,
        result: MethodChannel.Result,
    ) {
        val sessionId = rawSessionId?.trim()
        if (sessionId.isNullOrEmpty() || !isValidUuid(sessionId)) {
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", "invalid_session")
            result.success(mapOf("status" to "failure", "errorCode" to "invalid_session"))
            return
        }
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        try {
            backupExecutor.execute {
                val staged = File(stagingDir, "$sessionId.withyou")
                val decrypted = File(stagingDir, "$sessionId.decrypted.withyou")
                try {
                    val archiveToCommit: File = when {
                        decrypted.isFile -> decrypted
                        staged.isFile && Wye1CryptoStream.isWye1File(staged) -> {
                            if (passphrase.isNullOrEmpty()) {
                                throw BackupArchiveEngine.BackupException(
                                    ErrorClassifier.CODE_WRONG_PASSPHRASE,
                                    "Passphrase required to restore encrypted backup",
                                )
                            }
                            val maxBudget = (stagingDir.usableSpace - BackupArchiveEngine.SPACE_SAFETY_MARGIN_BYTES)
                                .coerceAtLeast(0L)
                            Wye1CryptoStream.decryptFileToFile(
                                encryptedFile = staged,
                                plainOutputFile = decrypted,
                                passphrase = passphrase,
                                maxOutputBytes = maxBudget,
                            )
                            decrypted
                        }
                        staged.isFile -> staged
                        else -> {
                            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", "invalid_session")
                            postResult(result, mapOf("status" to "failure", "errorCode" to "invalid_session"))
                            return@execute
                        }
                    }

                    val sandboxDir = File(restoreTmpRoot, sessionId)
                    val rollbackDir = File(rollbackTmpRoot, sessionId)
                    BackupArchiveEngine.commitRestoreArchive(
                        archiveFile = archiveToCommit,
                        filesDir = filesDir,
                        sandboxDir = sandboxDir,
                        rollbackDir = rollbackDir,
                        availableSpaceBytes = filesDir.usableSpace,
                        imageValidator = ::isDecodableImageFile,
                        videoValidator = BackupArchiveEngine::isReadableMotionVideoFile,
                        audioValidator = BackupArchiveEngine::isReadableAudioFile,
                        runExclusiveSwap = { swapBlock ->
                            // 统一全局锁序：先进入 storageExecutor 排空在途写盘，再进入 exclusiveStorageGuard（绝无 AB-BA 死锁）
                            storageExecutor.submit {
                                exclusiveStorageGuard {
                                    swapBlock()
                                }
                            }.get()
                        },
                        onProgress = { processed, total ->
                            emitProgress("restore", processed, total)
                        },
                        replaceLocalVault = replaceLocalVault,
                        sessionId = sessionId,
                        onVaultReplaced = onVaultReplaced,
                    )
                    staged.delete()
                    decrypted.delete()
                    try {
                        onClearThumbCache()
                    } catch (_: Exception) {
                    }
                    ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", "ok")
                    postResult(result, mapOf("status" to "success"))
                } catch (error: BackupArchiveEngine.BackupException) {
                    ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", error.errorCode)
                    val failureMap = mutableMapOf<String, Any>(
                        "status" to "failure",
                        "errorCode" to error.errorCode,
                    )
                    if (error.errorCode == ErrorClassifier.CODE_ROLLBACK_INCOMPLETE) {
                        failureMap["rollbackIncomplete"] = true
                    }
                    postResult(result, failureMap)
                } catch (t: Throwable) {
                    val cause = t.cause
                    val code = if (cause is BackupArchiveEngine.BackupException) {
                        cause.errorCode
                    } else {
                        ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    }
                    ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", code)
                    val failureMap = mutableMapOf<String, Any>(
                        "status" to "failure",
                        "errorCode" to code,
                    )
                    if (code == ErrorClassifier.CODE_ROLLBACK_INCOMPLETE) {
                        failureMap["rollbackIncomplete"] = true
                    }
                    postResult(result, failureMap)
                } finally {
                    try { decrypted.delete() } catch (_: Exception) {}
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
        } catch (t: Throwable) {
            busy.set(false)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore_submit", code)
            result.success(mapOf("status" to "failure", "errorCode" to code))
        }
    }

    private fun cancelRestore(rawSessionId: String?, result: MethodChannel.Result) {
        val sessionId = rawSessionId?.trim()
        if (sessionId.isNullOrEmpty() || !isValidUuid(sessionId)) {
            result.success(false)
            return
        }
        try {
            backupExecutor.execute {
                val activeTxId = BackupArchiveEngine.activeTxSessionId(filesDir)
                val staged = File(stagingDir, "$sessionId.withyou")
                val decrypted = File(stagingDir, "$sessionId.decrypted.withyou")
                val sandbox = File(restoreTmpRoot, sessionId)
                val rollback = File(rollbackTmpRoot, sessionId)
                val deletedStaged = !staged.exists() || staged.delete()
                val deletedDecrypted = !decrypted.exists() || decrypted.delete()
                val deletedSandbox = !sandbox.exists() || sandbox.deleteRecursively()
                val deletedRollback = if (activeTxId == sessionId) {
                    true
                } else {
                    !rollback.exists() || rollback.deleteRecursively()
                }
                postResult(result, deletedStaged && deletedDecrypted && deletedSandbox && deletedRollback)
            }
        } catch (_: RejectedExecutionException) {
            result.success(false)
        }
    }

    private fun runExportTask(
        uri: Uri,
        passphrase: String?,
        includeVault: Boolean,
        result: MethodChannel.Result,
    ) {
        cleanupExpiredStagingFiles()
        val tempExportFile = File(stagingDir, "${UUID.randomUUID()}.export.tmp")
        activeExportTempNames.add(tempExportFile.name)
        try {
            // 1. 先在无锁状态下排空已排队的 storageExecutor 写入（统一锁序：绝不在持有闸门期间等待 storageExecutor）
            storageExecutor.submit { }.get()

            val isEncrypted = !passphrase.isNullOrEmpty()
            // 2. 通过 exclusiveStorageGuard 排他采集状态/引用并打包到应用私有临时归档（不向外部 SAF URI 写流，与 delete() 严格互斥）
            val summary = BackupArchiveEngine.exportLibrarySnapshotToTempFile(
                filesDir = filesDir,
                tempArchiveFile = tempExportFile,
                passphrase = passphrase,
                includeVault = includeVault,
                availableSpaceBytes = stagingDir.usableSpace,
                onProgress = { processed, total ->
                    emitProgress("export", processed, total)
                },
                runExclusiveSnapshot = exclusiveStorageGuard,
            )

            // 3. 排他闸门已释放后再流式复制到用户选择的 SAF URI，杜绝外部慢存储长占写盘闸门
            val outputStream = activity.contentResolver.openOutputStream(uri, "w")
                ?: activity.contentResolver.openOutputStream(uri)
                ?: throw BackupArchiveEngine.BackupException("io_error", "Could not open export destination")

            val buffer = ByteArray(32 * 1024)
            BufferedInputStream(FileInputStream(tempExportFile), 32 * 1024).use { input ->
                outputStream.use { out ->
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        out.write(buffer, 0, read)
                    }
                    out.flush()
                }
            }

            ErrorClassifier.DiagnosticRing.record("backup", "export", "ok", summary.photoCount + summary.customAudioCount)
            postResult(
                result,
                mapOf(
                    "status" to "success",
                    "albumCount" to summary.albumCount,
                    "photoCount" to summary.photoCount,
                    "motionPhotoCount" to summary.motionPhotoCount,
                    "whisperCount" to summary.whisperCount,
                    "customAudioCount" to summary.customAudioCount,
                    "voiceNoteCount" to summary.voiceNoteCount,
                    "voiceNoteBytes" to summary.voiceNoteBytes,
                    "isEncrypted" to isEncrypted,
                    "encrypted" to isEncrypted,
                    "hasVault" to summary.hasVault,
                    "vaultItemCount" to summary.vaultItemCount,
                    "vaultAlbumCount" to summary.vaultAlbumCount,
                    "trashCount" to summary.trashCount,
                ),
            )
        } catch (error: BackupArchiveEngine.BackupException) {
            ErrorClassifier.DiagnosticRing.record("backup", "export", error.errorCode)
            postResult(result, mapOf("status" to "failure", "errorCode" to error.errorCode))
        } catch (t: Throwable) {
            val cause = t.cause
            val code = if (cause is BackupArchiveEngine.BackupException) {
                cause.errorCode
            } else {
                ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            }
            ErrorClassifier.DiagnosticRing.record("backup", "export", code)
            postResult(result, mapOf("status" to "failure", "errorCode" to code))
        } finally {
            try { tempExportFile.delete() } catch (_: Exception) {}
            activeExportTempNames.remove(tempExportFile.name)
        }
    }

    private fun runInspectTask(uri: Uri, rawUriKey: String?, result: MethodChannel.Result) {
        cleanupExpiredStagingFiles()
        val sessionId = UUID.randomUUID().toString()
        val stagedFile = File(stagingDir, "$sessionId.withyou")
        try {
            // 同分区预留空间按 2 * declaredSize + 16MB（加密包需额外容纳解锁明文暂存或解压）
            val usableCache = stagingDir.usableSpace
            val maxStagingBytes = (usableCache - BackupArchiveEngine.SPACE_SAFETY_MARGIN_BYTES).coerceAtLeast(0L)
            val declaredSize = queryUriSize(uri)
            if (declaredSize > 0L) {
                val neededForDouble = if (declaredSize > (Long.MAX_VALUE - BackupArchiveEngine.SPACE_SAFETY_MARGIN_BYTES) / 2L) {
                    Long.MAX_VALUE
                } else {
                    declaredSize * 2L + BackupArchiveEngine.SPACE_SAFETY_MARGIN_BYTES
                }
                if (usableCache < neededForDouble) {
                    throw BackupArchiveEngine.BackupException("insufficient_space", "Not enough space to stage and inspect backup")
                }
            }

            val input = activity.contentResolver.openInputStream(uri)
                ?: throw BackupArchiveEngine.BackupException("io_error", "Could not open selected backup file")
            emitProgress("inspect", 0, 100)
            input.use { source ->
                BackupArchiveEngine.copyStreamWithBudget(
                    source = source,
                    destFile = stagedFile,
                    maxBytes = maxStagingBytes,
                    onBytesCopied = { copied ->
                        if (declaredSize > 0L) {
                            emitProgress("inspect", ((copied * 50L) / declaredSize).toInt().coerceIn(0, 50), 100)
                        }
                    },
                )
            }

            if (rawUriKey != null) {
                uriToSessionMap[rawUriKey] = sessionId
            }

            if (Wye1CryptoStream.isWye1File(stagedFile)) {
                val header = Wye1CryptoStream.readHeader(stagedFile)
                postResult(
                    result,
                    mapOf(
                        "status" to "ready",
                        "sessionId" to sessionId,
                        "isEncrypted" to true,
                        "encrypted" to true,
                        "requiresPassphrase" to true,
                        "schemaVersion" to header.schemaVersion,
                        "localHasVault" to hasLocalVaultFiles(),
                    ),
                )
                return
            }

            val summary = BackupArchiveEngine.inspectArchive(
                archiveFile = stagedFile,
                availableSpaceBytes = filesDir.usableSpace,
                onProgress = { processed, total ->
                    val base = if (declaredSize > 0L) 50 else 0
                    val span = 100 - base
                    val step = if (total > 0) (processed * span / total).coerceIn(0, span) else 0
                    emitProgress("inspect", (base + step).coerceIn(0, 100), 100)
                },
            )
            postResult(result, buildReadyInspectPayload(sessionId, summary, isEncrypted = false))
        } catch (error: BackupArchiveEngine.BackupException) {
            stagedFile.delete()
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", error.errorCode)
            postResult(result, mapOf("status" to "failure", "errorCode" to error.errorCode))
        } catch (t: Throwable) {
            stagedFile.delete()
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", code)
            postResult(result, mapOf("status" to "failure", "errorCode" to code))
        }
    }

    private fun buildReadyInspectPayload(
        sessionId: String,
        summary: BackupArchiveEngine.InspectSummary,
        isEncrypted: Boolean,
    ): Map<String, Any> = mapOf(
        "status" to "ready",
        "sessionId" to sessionId,
        "albumCount" to summary.albumCount,
        "photoCount" to summary.photoCount,
        "motionPhotoCount" to summary.motionPhotoCount,
        "whisperCount" to summary.whisperCount,
        "customAudioCount" to summary.customAudioCount,
        "customAudioBytes" to summary.customAudioBytes,
        "voiceNoteCount" to summary.voiceNoteCount,
        "voiceNoteBytes" to summary.voiceNoteBytes,
        "exportedAtMs" to summary.exportedAtMs,
        "estimatedBytes" to summary.estimatedBytes,
        "trashCount" to summary.trashCount,
        "hasVault" to summary.hasVault,
        "vaultItemCount" to summary.vaultItemCount,
        "vaultAlbumCount" to summary.vaultAlbumCount,
        "schemaVersion" to summary.schemaVersion,
        "isEncrypted" to isEncrypted,
        "encrypted" to isEncrypted,
        "requiresPassphrase" to false,
        "localHasVault" to hasLocalVaultFiles(),
    )

    private fun hasLocalVaultFiles(): Boolean {
        if (File(filesDir, BackupArchiveEngine.ENTRY_VAULT_HEADER).isFile) return true
        if (File(filesDir, BackupArchiveEngine.ENTRY_VAULT_STATE_PRIMARY).isFile) return true
        val primaryDir = File(filesDir, "vault_media/primary")
        return primaryDir.isDirectory && (primaryDir.listFiles()?.any { it.isFile } == true)
    }

    private fun resolveSessionIdArg(sessionId: String?, uri: String?): String? {
        val direct = sessionId?.trim()?.takeIf { it.isNotEmpty() }
        if (direct != null) {
            if (isValidUuid(direct)) return direct
            uriToSessionMap[direct]?.let { return it }
        }
        val uriKey = uri?.trim()?.takeIf { it.isNotEmpty() }
        if (uriKey != null) {
            if (isValidUuid(uriKey)) return uriKey
            uriToSessionMap[uriKey]?.let { return it }
        }
        return direct ?: uriKey
    }

    private fun parseUriSafely(rawUri: String): Uri? {
        val method = uriParseMethod ?: return null
        return try {
            method.invoke(null, rawUri) as? Uri
        } catch (_: Throwable) {
            null
        }
    }

    private fun isDecodableImageFile(file: File): Boolean {
        if (!file.isFile || file.length() <= 0L) return false
        return try {
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, options)
            options.outWidth > 0 && options.outHeight > 0
        } catch (_: Exception) {
            false
        }
    }

    private fun queryUriSize(uri: Uri): Long = try {
        activity.contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: -1L
    } catch (_: Exception) {
        -1L
    }

    private fun cleanupExpiredStagingFiles() {
        val cutoff = System.currentTimeMillis() - STAGING_EXPIRE_MS
        val protectedTxSessionId = BackupArchiveEngine.activeTxSessionId(filesDir)
        stagingDir.listFiles()?.filter {
            it.isFile && !activeExportTempNames.contains(it.name) && it.lastModified() in 1L until cutoff
        }?.forEach { it.delete() }
        restoreTmpRoot.listFiles()?.filter {
            it.name != protectedTxSessionId && it.lastModified() in 1L until cutoff
        }?.forEach { it.deleteRecursively() }
        rollbackTmpRoot.listFiles()?.filter {
            it.name != protectedTxSessionId && it.lastModified() in 1L until cutoff
        }?.forEach { it.deleteRecursively() }
    }

    private fun isValidUuid(id: String): Boolean = try {
        UUID.fromString(id).toString() == id
    } catch (_: Exception) {
        false
    }

    private fun emitProgress(phase: String, processed: Int, total: Int) {
        val payload = mapOf(
            "phase" to phase,
            "processed" to processed,
            "total" to total,
        )
        mainHandler.post {
            progressSink?.success(payload)
        }
    }

    private fun postResult(result: MethodChannel.Result, payload: Any) {
        mainHandler.post {
            result.success(payload)
        }
    }
}
