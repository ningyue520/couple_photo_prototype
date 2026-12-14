package com.withyou.couple_photo_prototype

import java.io.File
import java.io.RandomAccessFile
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class StageOneStreamTest {
    @get:Rule val folder = TemporaryFolder()
    private val key = ByteArray(32) { it.toByte() }

    @Test fun fullMotionResumeAndTamperedTag() {
        val original = folder.newFile("source.mp4")
        RandomAccessFile(original, "rw").use {
            it.writeInt(16)
            it.writeBytes("ftypisom0000")
            it.setLength(32L * 1024 * 1024)
        }
        val hash = motionDigest(original)
        val cipher = File(folder.root, "encrypted")
        CoupleCryptoEngine.encryptFileToStreamedFile(key, hash, original, cipher, 65536)
        val staging = folder.newFolder("sync_staging")
        val target = File(folder.root, "result.mp4")
        val id = "${"a".repeat(64)}_${hash}_motion"
        val total = cipher.length().toInt()
        val width = 1024 * 1024
        fun commit() {
            val digest = motionDigest(cipher)
            var pool = SyncStagingPool(staging)
            cipher.inputStream().use { stream ->
                for (i in 0..(total - 1) / width) {
                    if (i == 9) {
                        pool = SyncStagingPool(staging)
                        assertEquals(9 * width, pool.process(id, total, width, digest)["bytes"])
                        assertFalse(target.exists())
                    }
                    val chunk = stream.readNBytes(minOf(width, total - i * width))
                    pool.process(id, total, width, digest, i, chunk)
                }
            }
            val start = System.nanoTime()
            val result = pool.process(id, total, width, digest, finish = true) { file ->
                val handoff = System.nanoTime()
                val written = decryptStagedMedia(file, target, key, hash, "motion", digest) { true }
                println("N12 bytes=$written handoffMs=${(handoff-start)/1e6} decryptAndPublishMs=${(System.nanoTime()-handoff)/1e6}")
                mapOf("bytes" to written)
            }
            assertEquals(original.length(), result["bytes"])
            assertFalse(result.values.any { it is ByteArray })
        }
        commit()
        assertEquals(hash, motionDigest(target))
        assertTrue(target.delete())
        RandomAccessFile(cipher, "rw").use {
            it.seek(total - 1L)
            val last = it.read()
            it.seek(total - 1L)
            it.write(last xor 1)
        }
        assertTrue(runCatching { commit() }.isFailure)
        assertFalse(target.exists())
        assertTrue(staging.listFiles()!!.isEmpty())
        assertFalse(folder.root.listFiles()!!.any { it.extension == "tmp" })
    }

    @Test fun validTagDoesNotAllowVideoInOriginalTier() {
        val bytes = java.nio.ByteBuffer.allocate(16).putInt(16).put("ftypisom0000".toByteArray()).array()
        val hash = CoupleCryptoEngine.sha256Hex(bytes)
        val cipher = folder.newFile("encrypted")
        cipher.writeBytes(CoupleCryptoEngine.encryptChunk(key, hash, 0, bytes))
        val target = File(folder.root, "photo.bin")
        assertTrue(runCatching {
            decryptStagedMedia(cipher, target, key, hash, "original", motionDigest(cipher)) { true }
        }.isFailure)
        assertFalse(target.exists())
        assertEquals(1, folder.root.listFiles()!!.size)
    }

    @Test fun singleEnvelopeAndFailedPublicationPreservePreviousFile() {
        val plain = ByteArray(1024 * 1024 + 7)
        byteArrayOf(-1, -40, -1, -32).copyInto(plain)
        val hash = CoupleCryptoEngine.sha256Hex(plain)
        val source = folder.newFile("cipher")
        source.writeBytes(CoupleCryptoEngine.encryptChunk(key, hash, 0, plain))
        val target = File(folder.root, "photo.bin")
        val digest = motionDigest(source)
        decryptStagedMedia(source, target, key, hash, "original", digest) { true }
        assertEquals(hash, motionDigest(target))
        target.writeText("old")
        var checks = 0
        assertTrue(runCatching {
            decryptStagedMedia(source, target, key, hash, "original", digest) { ++checks == 1 }
        }.isFailure)
        assertTrue(runCatching {
            decryptStagedMedia(source, target, key, hash, "motion", digest) { true }
        }.isFailure)
        assertTrue(runCatching {
            decryptStagedMedia(source, target, key, hash, "original", "0".repeat(64)) { true }
        }.isFailure)
        assertEquals("old", target.readText())
        assertEquals(2, folder.root.listFiles()!!.size)
    }
}
