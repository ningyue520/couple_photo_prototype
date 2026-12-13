package com.withyou.couple_photo_prototype

import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.io.RandomAccessFile
import java.nio.file.Files

class StageThreeMotionTest {
    private val mp4 = byteArrayOf(0, 0, 0, 16) + "ftypmp42".toByteArray() + ByteArray(600000)
    private fun sandbox(block: (File, File) -> Unit) {
        val root = Files.createTempDirectory("motion-test").toFile()
        try {
            val source = File(root, "user_photos/live.motion.mp4")
            source.parentFile!!.mkdirs()
            source.writeBytes(mp4)
            block(root, source)
        } finally { root.deleteRecursively() }
    }

    @Test fun rejectsForgedBrandAndMagic() = sandbox { root, file ->
        assertEquals("motion", CoupleSyncChannelSpec.normalizeSyncBlobTierOrNull("motion_video"))
        assertEquals(file, localMotionFile(root, file.path))
        for (i in listOf(0, 4, 8)) {
            file.writeBytes(mp4.clone().apply { this[i] = 42 })
            assertTrue(runCatching { validateMotionFile(file) }.isFailure)
        }
    }

    @Test fun rejectsOversizeAndPrivatePaths() = sandbox { root, file ->
        for (name in listOf("private_vault", "other", "user_photos/hidden")) {
            val privateFile = File(root, "$name/live.motion.mp4")
            privateFile.parentFile!!.mkdirs()
            privateFile.writeBytes(mp4)
            assertTrue(runCatching { localMotionFile(root, privateFile.path) }.isFailure)
        }
        RandomAccessFile(file, "rw").use { it.setLength(33554433) }
        assertTrue(runCatching { validateMotionFile(file) }.isFailure)
    }

    @Test fun authenticatedTrackRoundTripAndTamper() = sandbox { root, file ->
        val key = ByteArray(32) { it.toByte() }
        val hash = motionDigest(file)
        val encrypted = File(root, "cipher")
        val target = File(root, "decoded")
        CoupleCryptoEngine.encryptFileToStreamedFile(key, hash, file, encrypted)
        fun decode() = CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(key, hash, encrypted, target, hash,
            headerValidator = { CoupleSyncChannelSpec.validateSyncBlobMagicHeader("motion", it) })
        assertEquals(hash, decode().plaintextSha256)
        assertArrayEquals(mp4, target.readBytes())
        encrypted.writeBytes(encrypted.readBytes().apply { this[lastIndex] = (last().toInt() xor 1).toByte() })
        assertTrue(runCatching { decode() }.isFailure)
        assertArrayEquals(mp4, target.readBytes())
    }
}
