package com.withyou.couple_photo_prototype

import android.media.MediaDataSource
import java.io.Closeable
import java.io.EOFException
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.security.GeneralSecurityException
import java.util.Arrays
import javax.crypto.AEADBadTagException

/**
 * 纯 Kotlin 的 WYVM 随机访问解密阅读器（零 Android Framework 依赖，支持 JVM 独立单测）。
 *
 * 按任意明文字节偏移 `position` 以 O(1) 定位对应 64KB 密文块并即时执行 AES-256-GCM 认证解密，
 * 内置小容量 LRU 块缓存（默认 4 块 = 256KB）防止播放器连续小步长读取重复解密；
 * 缓存淘汰与 `close()` 时均对明文块和 DEK 副本执行 `Arrays.fill(..., 0)` 内存清零。
 */
internal class WyvmRandomAccessReader(
    file: File,
    dek: ByteArray,
    private val maxCachedChunks: Int = DEFAULT_CACHE_CHUNKS,
) : Closeable {
    companion object {
        const val DEFAULT_CACHE_CHUNKS = 4
    }

    private val lock = Any()
    private val dekCopy: ByteArray = dek.copyOf()
    private val raf: RandomAccessFile
    val header: WyvmHeader
    private val chunkCount: Long
    private var closed: Boolean = false

    private val chunkCache = object : LinkedHashMap<Int, ByteArray>(
        maxCachedChunks.coerceAtLeast(1) + 1,
        0.75f,
        true,
    ) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Int, ByteArray>?): Boolean {
            if (size > maxCachedChunks.coerceAtLeast(1)) {
                eldest?.value?.let { Arrays.fill(it, 0.toByte()) }
                return true
            }
            return false
        }
    }

    init {
        if (dekCopy.size != VaultCryptoEngine.DEK_SIZE_BYTES) {
            Arrays.fill(dekCopy, 0.toByte())
            throw IllegalArgumentException("DEK must be ${VaultCryptoEngine.DEK_SIZE_BYTES} bytes")
        }
        var openedRaf: RandomAccessFile? = null
        try {
            openedRaf = RandomAccessFile(file, "r")
            val headerBytes = ByteArray(VaultCryptoEngine.WYVM_HEADER_SIZE)
            openedRaf.readFully(headerBytes)
            val parsed = VaultCryptoEngine.parseWyvmHeader(headerBytes)
            val expectedChunkCount = VaultCryptoEngine.expectedWyvmChunkCount(parsed.plainSize, parsed.chunkSize)
            val expectedEncryptedSize = VaultCryptoEngine.expectedWyvmEncryptedSize(parsed.plainSize, parsed.chunkSize)
            val actualSize = openedRaf.length()
            if (actualSize != expectedEncryptedSize) {
                throw AEADBadTagException(
                    "WYVM file size mismatch: expected=$expectedEncryptedSize actual=$actualSize",
                )
            }
            raf = openedRaf
            header = parsed
            chunkCount = expectedChunkCount
            if (parsed.plainSize == 0L) {
                // 0 字节文件在打开时即完成第 0 空块 GCM 认证，防 Header 或 tag 篡改。
                val emptyPlain = loadChunkLocked(0)
                Arrays.fill(emptyPlain, 0.toByte())
            }
        } catch (error: Throwable) {
            Arrays.fill(dekCopy, 0.toByte())
            try {
                openedRaf?.close()
            } catch (_: Exception) {
            }
            throw error
        }
    }

    val size: Long
        get() = header.plainSize

    val isClosed: Boolean
        get() = synchronized(lock) { closed }

    /**
     * 从明文偏移 `position` 读取最多 `size` 字节到 `buffer[offset .. offset + read)`。
     * 达到文件尾或已关闭时返回 `-1`；若任何块认证失败直接抛出 `AEADBadTagException`。
     */
    fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        if (position < 0L) {
            throw IllegalArgumentException("Negative read position: $position")
        }
        if (offset < 0 || size < 0 || offset > buffer.size || size > buffer.size - offset) {
            throw IndexOutOfBoundsException(
                "Invalid buffer range: offset=$offset size=$size bufferLen=${buffer.size}",
            )
        }
        if (size == 0) return 0

        synchronized(lock) {
            if (closed) return -1
            if (position >= header.plainSize) return -1

            val maxReadable = minOf(size.toLong(), header.plainSize - position).toInt()
            var totalRead = 0
            var currentPos = position

            while (totalRead < maxReadable) {
                val chunkIndexLong = currentPos / header.chunkSize.toLong()
                if (chunkIndexLong < 0L || chunkIndexLong >= chunkCount || chunkIndexLong > Int.MAX_VALUE.toLong()) {
                    throw EOFException("Chunk index out of bounds: $chunkIndexLong")
                }
                val chunkIndex = chunkIndexLong.toInt()
                val chunkPlain = getOrLoadChunkLocked(chunkIndex)
                val inChunkOffset = (currentPos % header.chunkSize.toLong()).toInt()
                val availableInChunk = chunkPlain.size - inChunkOffset
                if (availableInChunk <= 0) break

                val toCopy = minOf(maxReadable - totalRead, availableInChunk)
                System.arraycopy(chunkPlain, inChunkOffset, buffer, offset + totalRead, toCopy)
                totalRead += toCopy
                currentPos += toCopy.toLong()
            }
            return if (totalRead == 0) -1 else totalRead
        }
    }

    /** 仅供单测或诊断观察：返回当前缓存块数量。 */
    internal fun cachedChunkCountForTest(): Int = synchronized(lock) { chunkCache.size }

    private fun getOrLoadChunkLocked(chunkIndex: Int): ByteArray {
        chunkCache[chunkIndex]?.let { return it }
        val decrypted = loadChunkLocked(chunkIndex)
        chunkCache[chunkIndex] = decrypted
        return decrypted
    }

    private fun loadChunkLocked(chunkIndex: Int): ByteArray {
        val expectedPlainLen = VaultCryptoEngine.expectedChunkPlainLength(
            plainSize = header.plainSize,
            chunkSize = header.chunkSize,
            chunkIndex = chunkIndex,
        )
        val encOffset = VaultCryptoEngine.wyvmChunkFileOffset(header.chunkSize, chunkIndex)
        val encLen = expectedPlainLen + VaultCryptoEngine.GCM_TAG_BYTES
        val cipherBytes = ByteArray(encLen)
        raf.seek(encOffset)
        raf.readFully(cipherBytes)
        return VaultCryptoEngine.decryptWyvmChunk(
            dek = dekCopy,
            header = header,
            chunkIndex = chunkIndex,
            expectedPlainLen = expectedPlainLen,
            cipherWithTag = cipherBytes,
        )
    }

    override fun close() {
        synchronized(lock) {
            if (closed) return
            closed = true
            Arrays.fill(dekCopy, 0.toByte())
            for (chunk in chunkCache.values) {
                Arrays.fill(chunk, 0.toByte())
            }
            chunkCache.clear()
            try {
                raf.close()
            } catch (_: IOException) {
            }
        }
    }
}

/**
 * 零明文落盘暗室音视频流式播放数据源。
 *
 * 直接投喂 Android `MediaPlayer.setDataSource(MediaDataSource)`，支持随机寻址（seek）
 * 与实时逐块 AES-256-GCM 认证解密，绝不在 `filesDir` 或 `cacheDir` 产生任何明文临时文件。
 */
class VaultMediaDataSource(
    file: File,
    dek: ByteArray,
    maxCachedChunks: Int = WyvmRandomAccessReader.DEFAULT_CACHE_CHUNKS,
) : MediaDataSource() {
    private val reader = WyvmRandomAccessReader(
        file = file,
        dek = dek,
        maxCachedChunks = maxCachedChunks,
    )

    override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
        return try {
            reader.readAt(position, buffer, offset, size)
        } catch (error: GeneralSecurityException) {
            throw IOException("Vault media integrity check failed", error)
        }
    }

    override fun getSize(): Long = reader.size

    override fun close() {
        reader.close()
    }
}
