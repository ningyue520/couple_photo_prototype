package com.withyou.couple_photo_prototype

import java.io.File
import java.io.RandomAccessFile
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class StageOneCacheTest {
    @get:Rule val folder = TemporaryFolder()
    private val space = "test_space"
    private val scope = CoupleCryptoEngine.sha256Hex(space.toByteArray())
    private val star = "a".repeat(64)
    private val older = "b".repeat(64)
    private val recent = "c".repeat(64)
    private val allowed = setOf(older, recent)
    private fun file(path: String, time: Long): File {
        val file = File(folder.root, path)
        requireNotNull(file.parentFile).mkdirs()
        RandomAccessFile(file, "rw").use { it.setLength(600L * 1024 * 1024) }
        assertTrue(file.setLastModified(time))
        return file
    }

    @Test fun trimOneGiBProtectsLocalPinnedUnknownAndMigration() {
        val keep = listOf(
            file("user_photos/$older.bin", 1000),
            file("sync_blobs/original/$star.bin", 1000),
            file("sync_blobs/$scope/motion/$star.motion.mp4", 1000),
            file("sync_blobs/voice/$older.bin", 1000),
            file("sync_blobs/thumb/$older.bin", 1000),
            file("sync_blobs/other/motion/$older.motion.mp4", 1000),
            file("sync_blobs/original/unrecognized.bin", 1000),
        )
        val old = file("sync_blobs/original/$older.bin", 2000)
        val live = file("sync_blobs/$scope/motion/$recent.motion.mp4", 3000)
        fun trim(pins: Set<String> = emptySet(), active: Boolean = true, budget: Long = 1073741824L) =
            SyncBlobCacheEvictor.trim(folder.root, space, allowed, budget, pins, { this }) { active }
        assertTrue(trim(setOf("$older.bin")).isEmpty())
        assertTrue(trim(active = false).isEmpty())
        assertTrue(trim(budget = 0).isEmpty())
        assertEquals(listOf(old.path), trim())
        assertFalse(old.exists())
        assertTrue(live.exists())
        assertTrue(keep.all { it.exists() })
    }

    @Test fun recentViewOverridesCreationAndCancellationWins() {
        val old = file("sync_blobs/original/$older.bin", 2000)
        val live = file("sync_blobs/$scope/motion/$recent.motion.mp4", 3000)
        fun trim(active: () -> Boolean) = SyncBlobCacheEvictor.trim(
            folder.root, space, allowed, 1073741824L, emptySet(), { this }, mapOf(older to 9000L), active,
        )
        var checks = 0
        assertTrue(trim { ++checks < 4 }.isEmpty())
        assertEquals(listOf(live.path), trim { true })
        assertTrue(old.exists())
    }
}
