package com.withyou.couple_photo_prototype

import java.io.File
import java.io.RandomAccessFile
import java.security.MessageDigest

/** Only app-generated leaf names are accepted. Every index record commits one durable chunk. */
internal class SyncStagingPool(
    private val root: File,
    private val isLink: (File) -> Boolean = { it != it.canonicalFile },
) {
    private val namePattern = Regex("[a-f0-9]{64}_[a-f0-9]{64}_(original|thumbnail|preview|thumb|motion)")
    private val limit = CoupleSyncChannelSpec.STAGING_BUDGET
    // A dangling link may have the same canonical path as its own name.
    private fun regularPath(file: File): Boolean =
        !isLink(file) && file == file.canonicalFile && (file.exists() || file.parentFile?.list()?.contains(file.name) == false)

    private fun checked(name: String): File {
        val dir = File(requireNotNull(root.parentFile).canonicalFile, root.name)
        check(regularPath(dir) && (dir.isDirectory || dir.mkdirs()))
        val file = File(dir, name)
        require(regularPath(file) && (!file.exists() || file.isFile))
        return file
    }

    @Synchronized
    fun prune(needed: Long = 0, keep: String = ""): Boolean {
        val dir = checked("probe").parentFile!!
        val files = checkNotNull(dir.listFiles()).filter { regularPath(it) && it.isFile }
        var used = files.sumOf { it.length() }
        val cutoff = System.currentTimeMillis() - CoupleSyncChannelSpec.STAGING_TTL_MS
        val groups = files.filter {
            it.extension in setOf("part", "idx") && namePattern.matches(it.nameWithoutExtension)
        }.groupBy { it.nameWithoutExtension }
        for ((key, group) in groups.entries.sortedBy { it.value.maxOf(File::lastModified) }) {
            val stale = group.maxOf(File::lastModified) < cutoff || group.size != 2
            if (stale || (key != keep && used + needed > limit)) {
                group.forEach { file ->
                    val len = file.length()
                    if (file.delete()) used -= len
                }
            }
        }
        check(needed in 0..limit && used + needed <= limit)
        return true
    }

    @Synchronized
    fun process(
        key: String, total: Int, width: Int, cipher: String,
        index: Int? = null, chunk: ByteArray? = null, finish: Boolean = false,
        consume: ((File) -> Map<String, Any>)? = null,
    ): Map<String, Any> {
        require(namePattern.matches(key) && Regex("[a-f0-9]{64}").matches(cipher))
        require(total in 28..(CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES + if (key.endsWith("_motion")) 1048576 else 0) && width in 1..total)
        val parts = (total + width - 1) / width
        require(parts in 1..128)
        if (index != null) {
            require(index in 0 until parts && chunk != null && chunk.size == minOf(width, total - index * width))
        }
        val data = checked("$key.part")
        val journal = checked("$key.idx")
        // Check before replacing a resumable prefix or entering destructive finalization.
        if (index != null || (finish && consume != null && data.exists())) {
            val outstanding = if (index == null) 0L else
                total - index.toLong() * width + (parts - index) * 32L
            val reserve = 16L * 1024 * 1024
            if (root.usableSpace < outstanding + total + reserve) {
                throw java.io.IOException("ENOSPC: insufficient sync staging space")
            }
        }
        prune(if (chunk == null) 0 else chunk.size + 32L, key)
        val sha = MessageDigest.getInstance("SHA-256")
        if (index == null && !data.exists()) return mapOf("bytes" to 0)
        if (index != null && index > 0) require(data.isFile && journal.isFile)
        if (index == 0) {
            check(!data.exists() || data.delete())
            check(!journal.exists() || journal.delete())
        }
        var offset = 0
        RandomAccessFile(data, "rw").use { body ->
            RandomAccessFile(journal, "rw").use { log ->
                val records = minOf(parts.toLong(), log.length() / 32).toInt()
                if (index == null && finish && consume != null &&
                    records == parts && log.length() == parts * 32L && body.length() == total.toLong()
                ) {
                    // Consume path verifies full-file cipher SHA-256 and per-frame AEAD in one pass.
                    offset = total
                } else if (index == null) {
                    val scratch = ByteArray(minOf(width, 65536))
                    val digest = ByteArray(32)
                    for (i in 0 until records) {
                        val size = minOf(width, total - offset)
                        if (body.length() < offset + size) break
                        var left = size
                        while (left > 0) {
                            val n = minOf(left, scratch.size)
                            body.readFully(scratch, 0, n)
                            sha.update(scratch, 0, n)
                            left -= n
                        }
                        log.readFully(digest)
                        if (!MessageDigest.isEqual(sha.digest(), digest)) break
                        offset += size
                    }
                    body.setLength(offset.toLong())
                    log.setLength(((offset + width - 1) / width) * 32L)
                } else {
                    require(index == records && log.length() == index * 32L && body.length() == index.toLong() * width)
                    body.seek(body.length())
                    body.write(checkNotNull(chunk))
                    body.fd.sync()
                    log.seek(log.length())
                    log.write(sha.digest(chunk))
                    log.fd.sync()
                    offset = body.length().toInt()
                }
            }
        }
        if (!finish) return mapOf("bytes" to offset)
        try {
            check(offset == total)
            val verified = CoupleSyncChannelSpec.resolveAuthorizedSyncStagingSourceFile(root, data.path)
            if (consume != null) return consume(verified)
            val bytes = verified.readBytes()
            check(sha.digest(bytes).joinToString("") { "%02x".format(it) } == cipher)
            return mapOf("bytes" to offset, "data" to bytes)
        } finally {
            data.delete()
            journal.delete()
        }
    }
}
