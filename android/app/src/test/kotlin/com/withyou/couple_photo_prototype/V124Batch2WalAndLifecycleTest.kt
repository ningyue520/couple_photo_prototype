package com.withyou.couple_photo_prototype

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * V12.4 Batch 2 (FIX-06 / FIX-07) 原生 WAL 一致性、主文件/备份恢复与加密安全边界 JVM 单测。
 */
class V124Batch2WalAndLifecycleTest {

    private fun withSandbox(block: (dir: File) -> Unit) {
        val dir = Files.createTempDirectory("v124-batch2-wal").toFile()
        try {
            block(dir)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun committedPrimaryWinsAfterClockRollbackButOlderBackupDoesNot() {
        val old = """{"rev":1}"""
        val latest = """{"rev":2}"""
        fun read(backup: Boolean) = LibraryStateWalSpec.selectPreferredContent(
            walContent = old, walSha256 = LibraryStateWalSpec.computeSha256Hex(old),
            walUpdatedAtMs = 5000L, jsonContent = latest, jsonValid = true,
            jsonLastModifiedMs = 1000L, recoveredFromBackup = backup,
        )
        assertEquals(latest, read(false).content)
        assertTrue(read(false).needsWalBackfill)
        assertEquals(old, read(true).content)
    }

    @Test
    fun sameTimestampSameLengthDifferentContentRejectsWalFastPath() {
        withSandbox { dir ->
            val primary = File(dir, "library_state.json")
            val walJson = """{"albums":[{"id":"a1","title":"AAA"}],"rev":1}"""
            val diskJson = """{"albums":[{"id":"a1","title":"BBB"}],"rev":2}"""
            assertEquals(walJson.toByteArray(Charsets.UTF_8).size, diskJson.toByteArray(Charsets.UTF_8).size)

            primary.writeText(diskJson, Charsets.UTF_8)
            val ts = 1_760_000_000_000L
            primary.setLastModified(ts)

            val walDoc = LibraryStateWalSpec.StoredDocument(
                docKey = "library_state.json",
                content = walJson,
                sha256 = LibraryStateWalSpec.computeSha256Hex(walJson),
                byteLength = walJson.toByteArray(Charsets.UTF_8).size,
                revision = 1L,
                updatedAtMs = ts,
            )

            // 同时间、同长度、不同内容必须拒绝 WAL 快路径
            assertFalse(
                LibraryStateWalSpec.canUseWalFastPath(
                    walDoc = walDoc,
                    primaryFile = primary,
                    walStaleFlagged = false,
                ),
            )

            // 仲裁必须优先选择最新磁盘主文件并要求回灌 WAL
            val decision = LibraryStateWalSpec.selectPreferredContent(
                walContent = walDoc.content,
                walSha256 = walDoc.sha256,
                walUpdatedAtMs = ts,
                jsonContent = diskJson,
                jsonValid = LibraryStateWalSpec.isStrictJsonObject(diskJson),
                jsonLastModifiedMs = ts,
                jsonFileExists = true,
                walStaleFlagged = false,
            )
            assertEquals(LibraryStateWalSpec.ReadSource.JSON_PRIMARY, decision.source)
            assertEquals(diskJson, decision.content)
            assertTrue(decision.needsWalBackfill)
            assertFalse(decision.walCorrupted)
        }
    }

    @Test
    fun walFastPathMatchesIdenticalContentAndHonorsStaleFlagAfterRestart() {
        withSandbox { dir ->
            val primary = File(dir, "library_state.json")
            val json = """{"albums":[{"id":"a1"}],"count":1}"""
            primary.writeText(json, Charsets.UTF_8)
            val sha = LibraryStateWalSpec.computeSha256Hex(json)
            val walDoc = LibraryStateWalSpec.StoredDocument(
                docKey = "library_state.json",
                content = json,
                sha256 = sha,
                byteLength = json.toByteArray(Charsets.UTF_8).size,
                revision = 3L,
                updatedAtMs = primary.lastModified(),
            )

            assertTrue(
                LibraryStateWalSpec.canUseWalFastPath(
                    walDoc = walDoc,
                    primaryFile = primary,
                    walStaleFlagged = false,
                ),
            )

            // 主文件成功提交但 WAL 更新失败后落盘的持久化 stale flag，跨冷启必须阻断旧 WAL
            val staleFlag = LibraryStateWalSpec.staleWalFlagFile(dir, "library_state.json")
            staleFlag.writeText("1", Charsets.UTF_8)
            assertTrue(staleFlag.exists())
            assertFalse(
                LibraryStateWalSpec.canUseWalFastPath(
                    walDoc = walDoc,
                    primaryFile = primary,
                    walStaleFlagged = staleFlag.exists(),
                ),
            )

            // 即使文件系统时间戳粗粒度回退，存在 stale flag 时也必须采信磁盘主文件
            val newerDiskJson = """{"albums":[{"id":"a2"}],"count":2}"""
            val decision = LibraryStateWalSpec.selectPreferredContent(
                walContent = walDoc.content,
                walSha256 = walDoc.sha256,
                walUpdatedAtMs = primary.lastModified() + 5_000L,
                jsonContent = newerDiskJson,
                jsonValid = LibraryStateWalSpec.isStrictJsonObject(newerDiskJson),
                jsonLastModifiedMs = primary.lastModified(),
                jsonFileExists = true,
                walStaleFlagged = true,
            )
            assertEquals(LibraryStateWalSpec.ReadSource.JSON_PRIMARY, decision.source)
            assertEquals(newerDiskJson, decision.content)
            assertTrue(decision.needsWalBackfill)
        }
    }

    @Test
    fun corruptWalFallsBackToPrimaryJson() {
        withSandbox { dir ->
            val primary = File(dir, "interactions.json")
            val json = """{"hearts":{"p1":3}}"""
            primary.writeText(json, Charsets.UTF_8)

            val corruptWal = LibraryStateWalSpec.StoredDocument(
                docKey = "interactions.json",
                content = """{"hearts":{"p1":999}}""",
                sha256 = LibraryStateWalSpec.computeSha256Hex(json), // 故意不匹配
                byteLength = json.toByteArray(Charsets.UTF_8).size,
                revision = 2L,
                updatedAtMs = primary.lastModified(),
            )
            assertFalse(LibraryStateWalSpec.canUseWalFastPath(corruptWal, primary))

            val decision = LibraryStateWalSpec.selectPreferredContent(
                walContent = corruptWal.content,
                walSha256 = corruptWal.sha256,
                walUpdatedAtMs = corruptWal.updatedAtMs,
                jsonContent = json,
                jsonValid = LibraryStateWalSpec.isStrictJsonObject(json),
                jsonLastModifiedMs = primary.lastModified(),
                jsonFileExists = true,
            )
            assertEquals(LibraryStateWalSpec.ReadSource.JSON_PRIMARY, decision.source)
            assertEquals(json, decision.content)
            assertTrue(decision.walCorrupted)
            assertTrue(decision.needsWalBackfill)
        }
    }

    @Test
    fun corruptPrimaryRecoversFromBackupAndDoubleCorruptionNeverReturnsEmptySuccess() {
        withSandbox { dir ->
            val primary = File(dir, "library_state.json")
            val backup = File(dir, "library_state.json.bak")

            // 1. 主文件损坏，备份完整 -> 自动恢复备份
            primary.writeText("{corrupt_json", Charsets.UTF_8)
            val backupJson = """{"albums":[{"id":"recovered"}]}"""
            backup.writeText(backupJson, Charsets.UTF_8)
            val recovered = LibraryStateWalSpec.evaluateDiskStateWithBackup(primary, backup)
            assertFalse(recovered.hasError)
            assertNull(recovered.errorCode)
            assertTrue(recovered.recoveredFromBackup)
            assertEquals(backupJson, recovered.content)

            // 2. 主文件与备份同时损坏 -> 返回 corrupt_state 错误，禁止空态成功覆盖
            backup.writeText("not_json_either", Charsets.UTF_8)
            val bothCorrupt = LibraryStateWalSpec.evaluateDiskStateWithBackup(primary, backup)
            assertTrue(bothCorrupt.exists)
            assertEquals(ErrorClassifier.CODE_CORRUPT_STATE, bothCorrupt.errorCode)
            val detailedPayload = LibraryStateWalSpec.buildReadDetailedPayload(bothCorrupt)
            assertEquals(false, detailedPayload["ok"])
            assertEquals(true, detailedPayload["exists"])
            assertEquals(ErrorClassifier.CODE_CORRUPT_STATE, detailedPayload["errorCode"])
        }
    }

    @Test
    fun missingPrimaryOnDiskPreventsGhostWalResurrection() {
        val walJson = """{"albums":[{"id":"ghost"}]}"""
        val decision = LibraryStateWalSpec.selectPreferredContent(
            walContent = walJson,
            walSha256 = LibraryStateWalSpec.computeSha256Hex(walJson),
            walUpdatedAtMs = 1000L,
            jsonContent = null,
            jsonValid = false,
            jsonLastModifiedMs = 0L,
            jsonFileExists = false,
        )
        assertEquals(LibraryStateWalSpec.ReadSource.NONE, decision.source)
        assertNull(decision.content)
    }

    @Test
    fun storageCategoryScannerReusesSharedMediaMeasurementAccurately() {
        withSandbox { dir ->
            val syncBlobs = File(dir, "sync_blobs").apply { mkdirs() }
            File(syncBlobs, "a.bin").writeBytes(ByteArray(128))
            File(syncBlobs, "nested").apply { mkdirs() }
            File(syncBlobs, "nested/b.bin").writeBytes(ByteArray(256))
            val measured = StorageCategoryScanner.measure(listOf(syncBlobs))
            assertNotNull(measured)
            assertEquals(384L, measured)
        }
    }
}
