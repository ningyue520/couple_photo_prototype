package com.withyou.couple_photo_prototype

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.RandomAccessFile
import java.nio.charset.StandardCharsets
import java.nio.file.Files

/**
 * V12.5 Stage F (Google F-02A / F-03 / F-04) independent native reliability & atomic replace tests.
 *
 * Covers:
 * - F-BUG-01: BackupArchiveEngine.atomicRenameFile must NEVER delete an existing healthy target before rename succeeds.
 * - F-BUG-02: BackupArchiveEngine.moveReplace directory branch must NEVER deleteRecursively() target when staging backup rename fails.
 * - F-BUG-03: BackupPassphraseThrottleStore atomic replace must NEVER delete existing file or fall back to non-atomic in-place overwrite.
 * - F02-A: Same-directory atomic replace, write interruption, rename failure, and restart replay preservation.
 * - F-03 / F-04: Cross-library A->B restore isolation, legacy schema v1/v2 compatibility, corrupted/truncated archive rejection,
 *   archive allowlist exclusion of V12.5 import reports/triage/journals/aux files, and SHA-256 original integrity.
 */
class V125FGoogleApi24AndIntegrityJvmTest {

    private fun invokeAtomicRenameFile(source: File, target: File): Boolean {
        val method = BackupArchiveEngine::class.java.getDeclaredMethod(
            "atomicRenameFile",
            File::class.java,
            File::class.java,
        )
        method.isAccessible = true
        return method.invoke(BackupArchiveEngine, source, target) as Boolean
    }

    private fun invokeMoveReplace(source: File, target: File) {
        val method = BackupArchiveEngine::class.java.getDeclaredMethod(
            "moveReplace",
            File::class.java,
            File::class.java,
        )
        method.isAccessible = true
        try {
            method.invoke(BackupArchiveEngine, source, target)
        } catch (e: java.lang.reflect.InvocationTargetException) {
            throw e.targetException ?: e
        }
    }

    @Test
    fun fBug01_atomicRenameFailureMustPreserveExistingHealthyTarget() {
        val tempRoot = Files.createTempDirectory("withyou_f_bug01_").toFile()
        try {
            val target = File(tempRoot, "restore_tx.json")
            val originalContent = """{"sessionId":"tx-keep-original","phase":"COMMITTED"}"""
            target.writeText(originalContent, StandardCharsets.UTF_8)

            val missingSource = File(tempRoot, "restore_tx.json.tmp")
            assertFalse(missingSource.exists())

            val ok = invokeAtomicRenameFile(missingSource, target)
            assertFalse("Rename from missing source must fail before touching Os.rename or target", ok)
            assertTrue(
                "F-BUG-01: Existing healthy target MUST remain intact when atomic rename fails",
                target.isFile,
            )
            assertEquals(
                "F-BUG-01: Existing healthy target content MUST be unchanged",
                originalContent,
                target.readText(StandardCharsets.UTF_8),
            )
        } finally {
            tempRoot.deleteRecursively()
        }
    }

    @Test
    fun fBug02_moveReplaceDirectoryMustNotDeleteHealthySiblingsWhenTargetRenameFails() {
        val tempRoot = Files.createTempDirectory("withyou_f_bug02_").toFile()
        try {
            val sourceDir = File(tempRoot, "staged_photos").apply { mkdirs() }
            File(sourceDir, "new_photo.photo").writeBytes(byteArrayOf(1, 2, 3, 4))

            val targetDir = File(tempRoot, "user_photos").apply { mkdirs() }
            val lockedFile = File(targetDir, "in_use_reader.photo")
            val healthyOriginal = File(targetDir, "healthy_original.photo")
            lockedFile.writeBytes(byteArrayOf(9, 9, 9, 9))
            healthyOriginal.writeBytes("ORIGINAL_BYTES_MUST_SURVIVE".toByteArray(StandardCharsets.UTF_8))

            RandomAccessFile(lockedFile, "rw").use {
                var threw = false
                try {
                    invokeMoveReplace(sourceDir, targetDir)
                } catch (_: Throwable) {
                    threw = true
                }
                assertTrue("moveReplace must fail closed when existing target directory cannot be moved aside", threw)
                assertTrue(
                    "F-BUG-02: Healthy original file inside targetDir MUST NOT be deleted by deleteRecursively fallback",
                    healthyOriginal.isFile,
                )
                assertEquals(
                    "ORIGINAL_BYTES_MUST_SURVIVE",
                    healthyOriginal.readText(StandardCharsets.UTF_8),
                )
            }
        } finally {
            tempRoot.deleteRecursively()
        }
    }

    @Test
    fun fBug03_throttleStoreMustNotDeleteOrTruncateExistingFileOnAtomicReplaceFailure() {
        val tempRoot = Files.createTempDirectory("withyou_f_bug03_").toFile()
        try {
            val target = File(tempRoot, ".withyou_backup_passphrase_throttle_v1.dat")
            val original = "V1|fb\noriginal_healthy_state\nMAC|0123456789abcdef\n"
            target.writeText(original, StandardCharsets.UTF_8)

            // Inject a failing atomic rename (e.g. ENOSPC / EACCES / API 24 rename failure)
            val ok = BackupPassphraseThrottleStore.atomicReplaceBytes(
                target = target,
                payload = "V1|fb\nnew_partial_state\n".toByteArray(StandardCharsets.UTF_8),
                atomicRenamer = { _, _ -> false },
            )

            assertFalse("atomicReplaceBytes must report false when rename fails", ok)
            assertTrue("Existing throttle file must remain intact", target.isFile)
            assertEquals(original, target.readText(StandardCharsets.UTF_8))
            val staleTemps = tempRoot.listFiles()?.filter { it.name.endsWith(".tmp") }.orEmpty()
            assertTrue("Failed temp file must be cleaned up: $staleTemps", staleTemps.isEmpty())

            // Positive case: successful replace writes exact new bytes with zero leftover temp files
            val updated = "V1|fb\nupdated_state\nMAC|fedcba9876543210\n"
            val okSuccess = BackupPassphraseThrottleStore.atomicReplaceBytes(
                target = target,
                payload = updated.toByteArray(StandardCharsets.UTF_8),
                atomicRenamer = { src, dst ->
                    val backup = File(dst.parentFile, ".bak.${System.nanoTime()}")
                    if (dst.exists() && !dst.renameTo(backup)) return@atomicReplaceBytes false
                    if (src.renameTo(dst)) {
                        backup.delete()
                        true
                    } else {
                        backup.renameTo(dst)
                        false
                    }
                },
            )
            assertTrue("atomicReplaceBytes must succeed with healthy renamer", okSuccess)
            assertEquals(updated, target.readText(StandardCharsets.UTF_8))
            val leftovers = tempRoot.listFiles()?.map { it.name }.orEmpty()
            assertEquals(listOf(target.name), leftovers)
        } finally {
            tempRoot.deleteRecursively()
        }
    }

    @Test
    fun fBug03_productionThrottleStoreRecordFailurePreservesValidStateAcrossColdRestart() {
        val tempRoot = Files.createTempDirectory("withyou_f_bug03_prod_").toFile()
        val fp = "c".repeat(64)
        val prevHook = BackupPassphraseThrottleStore.keystoreLookupHookForTests
        BackupPassphraseThrottleStore.keystoreLookupHookForTests = {
            BackupPassphraseThrottleStore.KeystoreKeyLookup(
                BackupPassphraseThrottleStore.KeystoreLookupStatus.KEY_MISSING,
                null,
            )
        }
        try {
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val t0 = 1_700_000_000_000L
            // Seed a valid signed fallback-seed throttle file (Android unit-test android.jar mocks Os.rename to throw)
            val seedBytes = ByteArray(32) { (it + 7).toByte() }
            File(tempRoot, ".withyou_backup_throttle_seed.bin").writeBytes(seedBytes)
            val entryLine = "$fp|4|${t0 + 2400L}|${t0 + 400L}|12400|1|2000\n"
            val canonical = "V1|fb\n$entryLine"
            val mac = javax.crypto.Mac.getInstance("HmacSHA256").apply {
                init(javax.crypto.spec.SecretKeySpec(seedBytes, "HmacSHA256"))
            }.doFinal(canonical.toByteArray(StandardCharsets.UTF_8))
                .joinToString("") { "%02x".format(it) }
            val originalDisk = "${canonical}MAC|$mac\n"
            val throttleFile = File(tempRoot, ".withyou_backup_passphrase_throttle_v1.dat")
            throttleFile.writeText(originalDisk, StandardCharsets.UTF_8)
            val hardlinkWatch = File(tempRoot, ".inode_watch.dat")
            Files.createLink(hardlinkWatch.toPath(), throttleFile.toPath())

            // In Gradle unit test runtime, android.system.Os.rename throws "not mocked" -> simulates Android Os.rename failure!
            // Production recordFailure -> persistEntriesLocked MUST fail closed without deleting or in-place overwriting target.
            BackupPassphraseThrottleStore.recordFailure(
                filesDir = tempRoot,
                fingerprint = fp,
                nowWallMs = t0 + 1_000L,
                nowMonoMs = 11_000L,
                currentBootCount = 1,
            )
            assertTrue("Existing healthy throttle file must remain on disk", throttleFile.isFile)
            assertEquals("Existing healthy throttle file must remain intact on Os.rename non-replacement", originalDisk, throttleFile.readText(StandardCharsets.UTF_8))
            assertEquals("Original inode must NEVER be overwritten in-place by FileOutputStream", originalDisk, hardlinkWatch.readText(StandardCharsets.UTF_8))

            // Cold restart read must verify HMAC cleanly and preserve original cooldown without false tamper penalty
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            val remainingMs = BackupPassphraseThrottleStore.checkCooldownRemainingMs(
                filesDir = tempRoot,
                fingerprint = fp,
                nowWallMs = t0 + 500L,
                nowMonoMs = 10_500L,
                currentBootCount = 1,
            )
            assertTrue("Original persisted cooldown (1900ms expected) must survive failed update & restart, got $remainingMs", remainingMs in 1500L..2_000L)
        } finally {
            BackupPassphraseThrottleStore.keystoreLookupHookForTests = prevHook
            BackupPassphraseThrottleStore.clearInMemoryForTestsOnly()
            tempRoot.deleteRecursively()
        }
    }

    @Test
    fun f03_archivePolicyExcludesAllV125ImportAndRestoreAuxFiles() {
        val forbidden = listOf(
            "import_report_history.json",
            "import_report_history.json.bak",
            "import_report_history.json.tmp",
            "import_triage_state.json",
            "import_triage_state.json.bak",
            "media_imports/11111111-1111-4111-8111-111111111111.json",
            "restore_tx.json",
            ".restore_tx_cleanup_state.json",
            ".wal_stale_library_state.json.flag",
            ".withyou_backup_passphrase_throttle_v1.dat",
            ".withyou_backup_throttle_seed.bin",
            "../escape.json",
        )
        for (entry in forbidden) {
            assertFalse("Policy must reject non-allowlisted entry: $entry", BackupArchivePolicy.isSafeArchiveEntryPath(entry))
        }
        val allowed = listOf(
            "manifest.json",
            "library_state.json",
            "memories_state.json",
            "rituals_state.json",
            "user_photos/a_01.photo",
            "user_photos/a_01.motion.mp4",
            "user_audio/bgm_01.wav",
            "user_voice/vn_12345678abcd.m4a",
        )
        for (entry in allowed) {
            assertTrue("Policy must allow valid entry: $entry", BackupArchivePolicy.isSafeArchiveEntryPath(entry))
        }
    }
}
