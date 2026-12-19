package com.withyou.couple_photo_prototype

import io.flutter.plugin.common.MethodCall
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.bouncycastle.crypto.InvalidCipherTextException
import org.bouncycastle.crypto.engines.AESEngine
import org.bouncycastle.crypto.modes.GCMBlockCipher
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.KeyParameter

private const val BLOCK = 64 * 1024
private const val IO_BUFFER = 256 * 1024

private val incomingTempLock = Any()
private val activeIncomingTempPaths = HashSet<String>()
private val spaceScopeRegex = Regex("[a-f0-9]{64}")

internal class StagedDecryptMetrics {
    var readNs: Long = 0L
    var cipherShaNs: Long = 0L
    var decryptNs: Long = 0L
    var plainShaNs: Long = 0L
    var writeNs: Long = 0L
    var validateNs: Long = 0L
    var fsyncNs: Long = 0L
    var renameNs: Long = 0L
    var totalNs: Long = 0L
}

/**
 * Reclaims orphaned `incoming-*.tmp` files left behind by process kills (SIGKILL/power-loss)
 * inside controlled sync_blobs directories while strictly skipping any temp file owned by
 * an active in-process writer.
 */
internal fun cleanupOrphanedIncomingTemps(
    filesDir: File,
    isLink: (File) -> Boolean = { it != it.canonicalFile },
): Int {
    val root = File(filesDir.canonicalFile, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME)
    if (isLink(root) || root != root.canonicalFile || !root.isDirectory) return 0
    val dirs = mutableListOf<File>()
    for (name in listOf("original", "thumb", "voice")) {
        val candidate = File(root, name)
        if (!isLink(candidate) && candidate == candidate.canonicalFile && candidate.isDirectory) {
            dirs.add(candidate)
        }
    }
    for (child in root.listFiles().orEmpty()) {
        if (!isLink(child) && child == child.canonicalFile && child.isDirectory && spaceScopeRegex.matches(child.name)) {
            val motionDir = File(child, "motion")
            if (!isLink(motionDir) && motionDir == motionDir.canonicalFile && motionDir.isDirectory) {
                dirs.add(motionDir)
            }
        }
    }
    var deleted = 0
    for (dir in dirs) {
        for (file in dir.listFiles().orEmpty()) {
            if (!file.name.startsWith("incoming-") || !file.name.endsWith(".tmp")) continue
            synchronized(incomingTempLock) {
                if (!isLink(file) && file == file.canonicalFile && file.isFile &&
                    file.canonicalPath !in activeIncomingTempPaths && file.delete()) {
                    deleted++
                }
            }
        }
    }
    return deleted
}

/** Both WYSF frames and v1 envelopes use the same AAD as CoupleCryptoEngine.encryptChunk.
 * WYSF frames are bounded (64 KiB..2 MiB), so a single reused JCA AES/GCM Cipher gives
 * hardware AES-NI / ARMv8-CE acceleration with O(frame) heap. Unframed single-envelope
 * legacy blobs retain incremental BouncyCastle GCM so Android JCA never buffers 32 MiB.
 */
internal fun decryptStagedMedia(
    source: File, target: File, key: ByteArray, hash: String, tier: String, cipherSha: String,
    yieldIo: Boolean = false, metrics: StagedDecryptMetrics? = null, authorized: () -> Boolean,
): Long {
    val totalStart = if (metrics != null) System.nanoTime() else 0L
    val valStart0 = if (metrics != null) System.nanoTime() else 0L
    require(key.size == 32 && target.canonicalFile == target && authorized())
    val dir = requireNotNull(target.parentFile)
    require(dir.isDirectory || dir.mkdirs() || dir.isDirectory)
    require(dir.canonicalFile == dir)
    if (metrics != null) metrics.validateNs += System.nanoTime() - valStart0
    val temp: File
    val tempCanonicalPath: String
    synchronized(incomingTempLock) {
        temp = File.createTempFile("incoming-", ".tmp", dir)
        tempCanonicalPath = temp.canonicalPath
        activeIncomingTempPaths.add(tempCanonicalPath)
    }
    var encrypted = ByteArray(BLOCK + 32)
    var plain = ByteArray(BLOCK + 32)
    val digest = MessageDigest.getInstance("SHA-256")
    val cipherDigest = MessageDigest.getInstance("SHA-256")
    val prefix = ByteArray(64)
    var written = 0L
    try {
        FileOutputStream(temp).use { fos ->
            val out = BufferedOutputStream(fos, IO_BUFFER)
            fun write(bytes: ByteArray, n: Int) {
                    if (n <= 0) return
                    require(written + n <= CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES)
                    if (written < 64) bytes.copyInto(prefix, written.toInt(), 0, minOf(n, 64 - written.toInt()))
                    val ps0 = if (metrics != null) System.nanoTime() else 0L
                    digest.update(bytes, 0, n)
                    if (metrics != null) {
                        val ps1 = System.nanoTime()
                        metrics.plainShaNs += ps1 - ps0
                        out.write(bytes, 0, n)
                        metrics.writeNs += System.nanoTime() - ps1
                    } else {
                        out.write(bytes, 0, n)
                    }
                    written += n
                }
                DataInputStream(BufferedInputStream(source.inputStream(), IO_BUFFER)).use { input ->
                    val hdr = ByteArray(13)
                    val rh0 = if (metrics != null) System.nanoTime() else 0L
                    val first = input.readUnsignedByte()
                    hdr[0] = first.toByte()
                    val streamed = first == 'W'.code
                    val frames: Int
                    val size: Int
                    if (streamed) {
                        input.readFully(hdr, 1, 12)
                        val cs0 = if (metrics != null) System.nanoTime() else 0L
                        if (metrics != null) metrics.readNs += cs0 - rh0
                        cipherDigest.update(hdr, 0, 13)
                        if (metrics != null) metrics.cipherShaNs += System.nanoTime() - cs0
                        val bb = java.nio.ByteBuffer.wrap(hdr, 1, 12)
                        require(bb.int == 0x59534601)
                        frames = bb.int
                        size = bb.int
                        require(frames in 1..16384 && size in 4096..2097152)
                    } else {
                        val cs0 = if (metrics != null) System.nanoTime() else 0L
                        if (metrics != null) metrics.readNs += cs0 - rh0
                        cipherDigest.update(hdr, 0, 1)
                        if (metrics != null) metrics.cipherShaNs += System.nanoTime() - cs0
                        frames = 1
                        size = CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES
                    }
                    val iv = ByteArray(12)
                    if (streamed) {
                        val frameNeed = size + 16
                        if (encrypted.size < frameNeed) encrypted = ByteArray(frameNeed)
                        val frameHdr = ByteArray(17)
                        val keySpec = SecretKeySpec(key, "AES")
                        val jca = Cipher.getInstance("AES/GCM/NoPadding")
                        // A single outstanding write overlaps the next authenticated batch.
                        // Constrained and small transfers keep their original serial path.
                        val overlap = !yieldIo && size in BLOCK..IO_BUFFER &&
                            source.length() >= 4L * 1024 * 1024
                        val capacity = if (overlap) 2 * IO_BUFFER else size
                        if (plain.size < capacity + 32) plain = ByteArray(capacity + 32)
                        var spare = if (overlap) ByteArray(plain.size) else null
                        val writer = if (overlap) sharedDecryptOverlapWriterExecutor else null
                        var pending: CompletableFuture<Void>? = null
                        var buffered = 0
                        try {
                            repeat(frames) { index ->
                                check(!Thread.currentThread().isInterrupted)
                                val r0 = if (metrics != null) System.nanoTime() else 0L
                                input.readFully(frameHdr, 0, 17)
                                val cs0 = if (metrics != null) System.nanoTime() else 0L
                                if (metrics != null) metrics.readNs += cs0 - r0
                                cipherDigest.update(frameHdr, 0, 17)
                                if (metrics != null) metrics.cipherShaNs += System.nanoTime() - cs0
                                val fbb = java.nio.ByteBuffer.wrap(frameHdr)
                                val length = fbb.int
                                val version = frameHdr[4].toInt() and 0xFF
                                require(version == 1 && length in 30..size + 29)
                                if (index < frames - 1) require(length == size + 29)
                                System.arraycopy(frameHdr, 5, iv, 0, 12)
                                val bodyLen = length - 13
                                val r1 = if (metrics != null) System.nanoTime() else 0L
                                input.readFully(encrypted, 0, bodyLen)
                                val cs1 = if (metrics != null) System.nanoTime() else 0L
                                if (metrics != null) metrics.readNs += cs1 - r1
                                cipherDigest.update(encrypted, 0, bodyLen)
                                if (metrics != null) metrics.cipherShaNs += System.nanoTime() - cs1
                                val aad = CoupleCryptoEngine.buildChunkAad(
                                    hash, index, isFinal = index == frames - 1, totalChunks = frames,
                                )
                                val d0 = if (metrics != null) System.nanoTime() else 0L
                                jca.init(Cipher.DECRYPT_MODE, keySpec, GCMParameterSpec(128, iv))
                                jca.updateAAD(aad)
                                val decLen = jca.doFinal(encrypted, 0, bodyLen, plain, buffered)
                                if (metrics != null) metrics.decryptNs += System.nanoTime() - d0
                                buffered += decLen
                                if (writer == null) {
                                    write(plain, buffered)
                                    if (yieldIo && written % (1024 * 1024) < size) Thread.sleep(1)
                                } else if (buffered + size > capacity || index == frames - 1) {
                                    pending?.join()
                                    val batch = plain
                                    val count = buffered
                                    plain = checkNotNull(spare)
                                    spare = batch
                                    pending = CompletableFuture.runAsync({ write(batch, count) }, writer)
                                } else {
                                    return@repeat
                                }
                                buffered = 0
                            }
                        } finally {
                            // join waits even when interrupted. Never clear or close a live buffer.
                            try {
                                pending?.join()
                            } finally {
                                spare?.fill(0)
                            }
                        }
                    } else {
                        val length = source.length().toInt()
                        require(first == 1 && length in 30..size + 29)
                        val r0 = if (metrics != null) System.nanoTime() else 0L
                        input.readFully(iv)
                        val cs0 = if (metrics != null) System.nanoTime() else 0L
                        if (metrics != null) metrics.readNs += cs0 - r0
                        cipherDigest.update(iv, 0, 12)
                        if (metrics != null) metrics.cipherShaNs += System.nanoTime() - cs0
                        val aad = CoupleCryptoEngine.buildChunkAad(hash, 0, isFinal = null, totalChunks = null)
                        val gcm = GCMBlockCipher.newInstance(AESEngine.newInstance())
                        gcm.init(false, AEADParameters(KeyParameter(key), 128, iv, aad))
                        var left = length - 13
                        while (left > 0) {
                            check(!Thread.currentThread().isInterrupted)
                            val n = minOf(left, BLOCK)
                            val rb0 = if (metrics != null) System.nanoTime() else 0L
                            input.readFully(encrypted, 0, n)
                            val csb0 = if (metrics != null) System.nanoTime() else 0L
                            if (metrics != null) metrics.readNs += csb0 - rb0
                            cipherDigest.update(encrypted, 0, n)
                            if (metrics != null) metrics.cipherShaNs += System.nanoTime() - csb0
                            val db0 = if (metrics != null) System.nanoTime() else 0L
                            val decN = gcm.processBytes(encrypted, 0, n, plain, 0)
                            if (metrics != null) metrics.decryptNs += System.nanoTime() - db0
                            write(plain, decN)
                            left -= n
                            if (yieldIo && written % (1024 * 1024) < BLOCK) Thread.sleep(1)
                        }
                        val df0 = if (metrics != null) System.nanoTime() else 0L
                        val finalN = gcm.doFinal(plain, 0)
                        if (metrics != null) metrics.decryptNs += System.nanoTime() - df0
                        write(plain, finalN)
                    }
                    require(input.read() == -1)
                }
                val csFin0 = if (metrics != null) System.nanoTime() else 0L
                require(MessageDigest.isEqual(cipherDigest.digest(), hexDigest(cipherSha)))
                if (metrics != null) metrics.cipherShaNs += System.nanoTime() - csFin0
                val psFin0 = if (metrics != null) System.nanoTime() else 0L
                if (tier != "thumb") require(MessageDigest.isEqual(digest.digest(), hexDigest(hash)))
                if (metrics != null) metrics.plainShaNs += System.nanoTime() - psFin0
                val valStart1 = if (metrics != null) System.nanoTime() else 0L
                val header = prefix.copyOf(minOf(64L, written).toInt())
                when (tier) {
                    "motion" -> {
                        CoupleSyncChannelSpec.validateSyncBlobMagicHeader(tier, header)
                        require(java.nio.ByteBuffer.wrap(prefix).int in 8..written.toInt())
                    }
                    "original", "thumb" -> {
                        require(CoupleSyncChannelSpec.isValidThumbnailImageMagic(header) ||
                            (tier == "original" && isBitmapOriginal(header, written)))
                        // An MP4 or M4A also has an ftyp box. Accept only image brands.
                        if (header.size >= 12 && String(header, 4, 4, Charsets.US_ASCII) == "ftyp") {
                            val box = java.nio.ByteBuffer.wrap(header).int
                            require(box in 12..written.toInt() && box % 4 == 0)
                            require(String(header, 8, 4, Charsets.US_ASCII) in setOf(
                                "heic", "heix", "hevc", "hevx", "mif1", "msf1", "avif", "avis", "heis", "heim",
                            ))
                        }
                    }
                    else -> throw SecurityException("Invalid staged media tier")
                }
                if (metrics != null) metrics.validateNs += System.nanoTime() - valStart1
            val fl0 = if (metrics != null) System.nanoTime() else 0L
            check(!Thread.currentThread().isInterrupted)
            out.flush()
            if (metrics != null) metrics.writeNs += System.nanoTime() - fl0
            val fs0 = if (metrics != null) System.nanoTime() else 0L
            fos.fd.sync()
            if (metrics != null) metrics.fsyncNs += System.nanoTime() - fs0
        }
        val valStart2 = if (metrics != null) System.nanoTime() else 0L
        check(authorized() && target == target.canonicalFile && temp == temp.canonicalFile)
        check(!Thread.currentThread().isInterrupted)
        if (metrics != null) metrics.validateNs += System.nanoTime() - valStart2
        val rn0 = if (metrics != null) System.nanoTime() else 0L
        check(temp.renameTo(target))
        if (metrics != null) {
            val rn1 = System.nanoTime()
            metrics.renameNs += rn1 - rn0
            metrics.totalNs = rn1 - totalStart
        }
        return written
    } finally {
        encrypted.fill(0)
        plain.fill(0)
        prefix.fill(0)
        synchronized(incomingTempLock) {
            temp.delete()
            activeIncomingTempPaths.remove(tempCanonicalPath)
        }
    }
}

// Imported originals can retain their Windows bitmap bytes. Do not accept a bare BM signature.
private fun isBitmapOriginal(header: ByteArray, length: Long): Boolean {
    if (header.size < 54 || header[0] != 0x42.toByte() || header[1] != 0x4d.toByte()) return false
    val b = java.nio.ByteBuffer.wrap(header).order(java.nio.ByteOrder.LITTLE_ENDIAN)
    val offset = b.getInt(10)
    val dib = b.getInt(14)
    val width = b.getInt(18)
    val height = kotlin.math.abs(b.getInt(22).toLong())
    val bits = b.getShort(28).toInt()
    if (b.getInt(2).toLong() != length || b.getInt(6) != 0 || dib !in setOf(40, 52, 56, 108, 124) ||
        width <= 0 || height == 0L || b.getShort(26).toInt() != 1 ||
        bits !in setOf(1, 4, 8, 16, 24, 32) || b.getInt(30) != 0) return false
    val colors = b.getInt(46)
    if (colors < 0 || (bits <= 8 && colors > (1 shl bits))) return false
    val palette = if (bits <= 8 && colors == 0) 1 shl bits else colors
    if (offset < 14L + dib + 4L * palette || offset >= length) return false
    val stride = ((width.toLong() * bits + 31) / 32) * 4
    if (height > (length - offset) / stride) return false
    val declared = b.getInt(34)
    return declared == 0 || declared.toLong() == stride * height
}

private fun hexDigest(value: String): ByteArray {
    require(value.length == 64)
    return ByteArray(32) { value.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
}

private val sharedDecryptOverlapWriterExecutor = java.util.concurrent.ThreadPoolExecutor(
    2,
    2,
    30L,
    java.util.concurrent.TimeUnit.SECONDS,
    java.util.concurrent.LinkedBlockingQueue(8),
    { runnable ->
        Thread(runnable, "withyou-decrypt-overlap-io").apply { isDaemon = true }
    },
    java.util.concurrent.ThreadPoolExecutor.CallerRunsPolicy(),
).apply {
    allowCoreThreadTimeOut(true)
}

internal fun CoupleSyncChannelController.commitStagedBlob(call: MethodCall): Map<String, Any> = withGateShared {
    fun field(name: String) = requireNotNull(call.argument<String>(name))
    val space = field("spaceId")
    val peer = field("peerId")
    val hash = field("blobHash")
    val wire = field("tier")
    val tier = if (wire == "thumbnail") "thumb" else wire
    val total = requireNotNull(call.argument<Int>("totalBytes"))
    val width = requireNotNull(call.argument<Int>("chunkBytes"))
    val cipher = field("cipherSha256")
    require(CoupleSyncChannelSpec.isSafeSpaceId(space) && LanSyncProtocolSpec.isSafePeerId(peer))
    require(wire in setOf("original", "thumbnail", "motion") && hash.matches(Regex("[0-9a-f]{64}")))
    require(call.argument<Any>("key") == null && call.argument<Any>("keyBase64") == null)
    val scope = CoupleCryptoEngine.sha256Hex("""["$space","$peer","$cipher",$width,$total]""".toByteArray())
    val id = field("stagingId")
    require(id == "${scope}_${hash}_$wire")
    fun authorized() = activeLanSpaceId == space && requireLanController().hasActiveSessionForPeer(peer)
    require(authorized())
    val root = File(appContext.filesDir.canonicalFile, "sync_blobs")
    val (lock, target, requiredOriginal) = if (tier == "motion") {
        val photo = field("photoHash")
        require(photo.matches(Regex("[a-f0-9]{64}")))
        val original = File(root, "original/$photo.bin")
        require(original.isFile && original == original.canonicalFile)
        val spaceHash = CoupleCryptoEngine.sha256Hex(space.toByteArray())
        val video = File(root, "$spaceHash/motion/$photo.motion.mp4")
        Triple(video.path, video, original)
    } else {
        Triple("${tier}_$hash", File(root, "$tier/$hash.bin"), null)
    }
    stagingPool.process(id, total, width, cipher, finish = true) { source ->
        val key = resolveChunkAesKey32(call)
        try {
            withMediaPublicationLock(lock, requiredOriginal, ::lockForSyncBlob) {
                fun decrypt(material: ByteArray) = decryptStagedMedia(
                    source, target, material, hash, tier, cipher, call.argument<Boolean>("yieldIo") == true, authorized = ::authorized,
                )
                val count = try {
                    decrypt(key)
                } catch (authentication: Exception) {
                    if (authentication !is InvalidCipherTextException && authentication !is AEADBadTagException) {
                        throw authentication
                    }
                    // Older paired devices used the original HKDF domain. Retry only after a tag failure.
                    val master = loadStoredSpaceMasterKeyBytes(space) ?: throw authentication
                    try {
                        val version = call.argument<Number>("keyVersion")?.toInt() ?: 1
                        val legacy = deriveLegacySpaceAesKey32(master, version)
                        try { decrypt(legacy) } finally { legacy.fill(0) }
                    } finally { master.fill(0) }
                }
                mapOf("bytes" to total, "plainBytes" to count, "path" to target.path)
            } ?: throw IllegalStateException("Motion original unavailable")
        } finally { key.fill(0) }
    }
}
