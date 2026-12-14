package com.withyou.couple_photo_prototype

import java.io.File
import java.io.RandomAccessFile
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class StageOneR4CacheSafetyTest {
    @get:Rule val folder = TemporaryFolder()
    private val space = "r4_space"
    private val scope = CoupleCryptoEngine.sha256Hex(space.toByteArray())
    private val hashA = "a".repeat(64)
    private val hashB = "b".repeat(64)

    private fun makeBlob(path: String, time: Long, sizeBytes: Long = 600L * 1024 * 1024): File {
        val file = File(folder.root, path)
        requireNotNull(file.parentFile).mkdirs()
        RandomAccessFile(file, "rw").use { it.setLength(sizeBytes) }
        assertTrue(file.setLastModified(time))
        return file
    }

    @Test fun originalAndMotionRecoverabilityAreEvaluatedIndependently() {
        val origA = makeBlob("sync_blobs/original/$hashA.bin", 1000)
        val motionA = makeBlob("sync_blobs/$scope/motion/$hashA.motion.mp4", 1500)
        val origB = makeBlob("sync_blobs/original/$hashB.bin", 2000)
        val motionB = makeBlob("sync_blobs/$scope/motion/$hashB.motion.mp4", 2500)
        val lock = Any()

        // Remote has original for A and motion for B, but is missing motion for A and original for B.
        val removed = SyncBlobCacheEvictor.trim(
            files = folder.root,
            space = space,
            allowedOriginals = setOf(hashA),
            allowedMotions = setOf(hashB),
            limit = 1073741824L,
            migrationProvider = { emptySet() },
            lock = { lock },
            deleteLock = lock,
        ) { true }

        assertEquals(listOf(origA.path), removed)
        assertFalse(origA.exists())
        assertTrue("Missing remote motion must keep local motion", motionA.exists())
        assertTrue("Missing remote original must keep local original", origB.exists())
        assertTrue("Remaining motion fits under 1 GiB after origA removal", motionB.exists())
    }

    @Test fun dynamicMigrationAndRevisionInvalidationSerializeWithDeleteLock() {
        val origA = makeBlob("sync_blobs/original/$hashA.bin", 1000)
        val origB = makeBlob("sync_blobs/original/$hashB.bin", 2000)
        val deleteLock = Any()
        val revision = AtomicLong(1L)
        val migrationPins = java.util.concurrent.atomic.AtomicReference<Set<String>>(emptySet())
        val startedMigration = AtomicBoolean(false)

        // When trim checks before deleting the first file, simulate migration pinning acquiring deleteLock.
        var checks = 0
        val removed = SyncBlobCacheEvictor.trim(
            files = folder.root,
            space = space,
            allowedOriginals = setOf(hashA, hashB),
            allowedMotions = emptySet(),
            limit = 1073741824L,
            migrationProvider = { migrationPins.get() },
            lock = { this },
            deleteLock = deleteLock,
        ) {
            if (++checks >= 4 && startedMigration.compareAndSet(false, true)) {
                synchronized(deleteLock) {
                    migrationPins.set(setOf("$hashA.bin"))
                    revision.incrementAndGet()
                }
            }
            revision.get() == 1L
        }

        assertTrue("Mid-trim migration pin must cancel deletion", removed.isEmpty())
        assertTrue(origA.exists())
        assertTrue(origB.exists())
    }
}
