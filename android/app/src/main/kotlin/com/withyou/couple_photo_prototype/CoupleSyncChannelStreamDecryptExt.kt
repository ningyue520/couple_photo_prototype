package com.withyou.couple_photo_prototype

import io.flutter.plugin.common.MethodCall
import java.io.DataInputStream
import java.io.File
import java.io.FileOutputStream
import java.security.DigestInputStream
import java.security.MessageDigest
import org.bouncycastle.crypto.engines.AESEngine
import org.bouncycastle.crypto.modes.GCMBlockCipher
import org.bouncycastle.crypto.params.AEADParameters
import org.bouncycastle.crypto.params.KeyParameter

private const val BLOCK = 64 * 1024

/** Both WYSF frames and v1 envelopes use the same AAD as CoupleCryptoEngine.encryptChunk.
 * Android's JCA GCM provider can retain all input until doFinal, so use incremental GCM.
 */
internal fun decryptStagedMedia(
    source: File, target: File, key: ByteArray, hash: String, tier: String, cipherSha: String,
    yieldIo: Boolean = false, authorized: () -> Boolean,
): Long {
    require(key.size == 32 && target.canonicalFile == target && authorized())
    val dir = requireNotNull(target.parentFile)
    require(dir.isDirectory || dir.mkdirs() || dir.isDirectory)
    require(dir.canonicalFile == dir)
    val temp = File.createTempFile("incoming-", ".tmp", dir)
    val encrypted = ByteArray(BLOCK)
    val plain = ByteArray(BLOCK + 32)
    val digest = MessageDigest.getInstance("SHA-256")
    val cipherDigest = MessageDigest.getInstance("SHA-256")
    val prefix = ByteArray(64)
    var written = 0L
    try {
        FileOutputStream(temp).use { out ->
            fun write(n: Int) {
                require(written + n <= CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES)
                if (written < 64) plain.copyInto(prefix, written.toInt(), 0, minOf(n, 64 - written.toInt()))
                digest.update(plain, 0, n)
                out.write(plain, 0, n)
                written += n
            }
            DataInputStream(DigestInputStream(source.inputStream().buffered(BLOCK), cipherDigest)).use { input ->
                val first = input.readUnsignedByte()
                val streamed = first == 'W'.code
                val frames: Int
                val size: Int
                if (streamed) {
                    require(input.readInt() == 0x59534601)
                    frames = input.readInt()
                    size = input.readInt()
                    require(frames in 1..16384 && size in 4096..2097152)
                } else {
                    frames = 1
                    size = CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES
                }
                val iv = ByteArray(12)
                repeat(frames) { index ->
                    val length = if (streamed) input.readInt() else source.length().toInt()
                    val version = if (streamed) input.readUnsignedByte() else first
                    require(version == 1 && length in 30..size + 29)
                    if (index < frames - 1) require(length == size + 29)
                    input.readFully(iv)
                    val aad = CoupleCryptoEngine.buildChunkAad(
                        hash, index, isFinal = if (streamed) index == frames - 1 else null,
                        totalChunks = if (streamed) frames else null,
                    )
                    val gcm = GCMBlockCipher.newInstance(AESEngine.newInstance())
                    gcm.init(false, AEADParameters(KeyParameter(key), 128, iv, aad))
                    var left = length - 13
                    while (left > 0) {
                        check(!Thread.currentThread().isInterrupted)
                        val n = minOf(left, BLOCK)
                        input.readFully(encrypted, 0, n)
                        write(gcm.processBytes(encrypted, 0, n, plain, 0))
                        left -= n
                        if (yieldIo && written % (1024 * 1024) < BLOCK) Thread.sleep(1)
                    }
                    write(gcm.doFinal(plain, 0))
                }
                require(input.read() == -1)
            }
            require(MessageDigest.isEqual(cipherDigest.digest(), hexDigest(cipherSha)))
            if (tier != "thumb") require(MessageDigest.isEqual(digest.digest(), hexDigest(hash)))
            val header = prefix.copyOf(minOf(64L, written).toInt())
            when (tier) {
                "motion" -> {
                    CoupleSyncChannelSpec.validateSyncBlobMagicHeader(tier, header)
                    require(java.nio.ByteBuffer.wrap(prefix).int in 8..written.toInt())
                }
                "original", "thumb" -> {
                    require(CoupleSyncChannelSpec.isValidThumbnailImageMagic(header))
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
            out.fd.sync()
        }
        check(authorized() && target == target.canonicalFile && temp == temp.canonicalFile)
        check(temp.renameTo(target))
        return written
    } finally {
        plain.fill(0)
        prefix.fill(0)
        temp.delete()
    }
}

private fun hexDigest(value: String): ByteArray {
    require(value.length == 64)
    return ByteArray(32) { value.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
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
    val (lock, target) = if (tier == "motion") {
        val photo = field("photoHash")
        require(photo.matches(Regex("[a-f0-9]{64}")))
        val original = File(root, "original/$photo.bin")
        require(original.isFile && original == original.canonicalFile)
        val spaceHash = CoupleCryptoEngine.sha256Hex(space.toByteArray())
        val video = File(root, "$spaceHash/motion/$photo.motion.mp4")
        video.path to video
    } else {
        "${tier}_$hash" to File(root, "$tier/$hash.bin")
    }
    stagingPool.process(id, total, width, cipher, finish = true) { source ->
        val key = resolveChunkAesKey32(call)
        try {
            synchronized(lockForSyncBlob(lock)) {
                fun decrypt(material: ByteArray) = decryptStagedMedia(
                    source, target, material, hash, tier, cipher, call.argument<Boolean>("yieldIo") == true, ::authorized,
                )
                val count = try {
                    decrypt(key)
                } catch (authentication: org.bouncycastle.crypto.InvalidCipherTextException) {
                    // Older paired devices used the original HKDF domain. Retry only after a tag failure.
                    val master = loadStoredSpaceMasterKeyBytes(space) ?: throw authentication
                    try {
                        val version = call.argument<Number>("keyVersion")?.toInt() ?: 1
                        val legacy = deriveLegacySpaceAesKey32(master, version)
                        try { decrypt(legacy) } finally { legacy.fill(0) }
                    } finally { master.fill(0) }
                }
                mapOf("bytes" to total, "plainBytes" to count, "path" to target.path)
            }
        } finally { key.fill(0) }
    }
}
