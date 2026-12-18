package com.withyou.couple_photo_prototype

import java.io.File
import java.io.IOException
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class V123CapacityTest {
    @Test fun capacityFailurePreservesResumeAndDoesNotPublish() {
        val dir = Files.createTempDirectory("v123-capacity").toFile()
        var available = 64L * 1024 * 1024
        val volume = object : File(dir.path) {
            override fun getUsableSpace() = available
        }
        try {
            val key = "a".repeat(64) + "_" + "b".repeat(64) + "_original"
            val digest = "0".repeat(64)
            val pool = SyncStagingPool(volume)
            fun append(index: Int) = pool.process(key, 128, 64, digest, index, ByteArray(64))
            fun offset() = SyncStagingPool(volume).process(key, 128, 64, digest)["bytes"]
            fun insufficient(action: () -> Unit) {
                val error = runCatching { action() }.exceptionOrNull()
                assertTrue(error is IOException && error.message?.contains("ENOSPC") == true)
            }
            append(0)
            available = 0
            insufficient { append(1) }
            insufficient { append(0) }
            assertEquals(64, offset())
            available = 16L * 1024 * 1024 + 64 + 32 + 128
            append(1)
            var published = false
            fun finish() = pool.process(key, 128, 64, digest, finish = true) {
                published = true
                mapOf("bytes" to it.length().toInt())
            }
            available = 0
            insufficient { finish() }
            assertFalse(published)
            assertEquals(128, offset())
            available = 16L * 1024 * 1024 + 128
            assertEquals(128, finish()["bytes"])
            assertTrue(published)
            assertEquals(0, offset())
        } finally {
            dir.deleteRecursively()
        }
    }
}
