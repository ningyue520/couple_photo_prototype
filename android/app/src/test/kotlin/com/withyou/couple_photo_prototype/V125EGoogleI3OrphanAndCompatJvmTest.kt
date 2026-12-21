package com.withyou.couple_photo_prototype

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.charset.StandardCharsets
import java.security.MessageDigest

/**
 * V12.5 Stage E (Google) independent JVM verification for:
 * - I3 import journal recovery boundaries (legacy journal, zero-success, skip-only,
 *   same-name .tmp conflict, unreadable journal, shared original / shared thumbnail protection,
 *   concurrent active import/transfer cleanup protection);
 * - G2 legacy Android compatibility (API 24/25 atomic replacement without java.nio.file,
 *   zero API 26+ java.nio.file / java.util.Base64 leakage in main Kotlin sources,
 *   and API 24-28 permission & MediaStore fallback checks).
 */
class V125EGoogleI3OrphanAndCompatJvmTest {

    private fun newTempDir(prefix: String): File {
        val dir = File(
            System.getProperty("java.io.tmpdir"),
            "withyou_v125_e_i3_${prefix}_${System.nanoTime()}",
        )
        assertTrue(dir.mkdirs())
        return dir
    }

    private fun sha256Hex(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(8192)
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                md.update(buf, 0, n)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    private fun locateRepoRoot(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").canonicalFile
        while (dir != null) {
            if (File(dir, "pubspec.yaml").isFile &&
                File(dir, "android/app/src/main/kotlin").isDirectory
            ) {
                return dir
            }
            dir = dir.parentFile
        }
        error("Unable to locate repository root from ${System.getProperty("user.dir")}")
    }

    @Test
    fun i3JournalBoundariesLegacyZeroSuccessSkipOnlyTmpConflictAndUnreadable() {
        val root = newTempDir("journals")
        try {
            val photosDir = File(root, "user_photos").apply { mkdirs() }
            val journalDir = File(root, "media_imports").apply { mkdirs() }
            val committedStill = File(photosDir, "op-legacy.0.photo").apply {
                writeBytes("still-bytes-legacy".toByteArray(StandardCharsets.UTF_8))
            }
            val committedHashBefore = sha256Hex(committedStill)

            // 1. Legacy journal (no batchId) with committed record remains recoverable.
            val legacyMap = mapOf(
                "operationId" to "11111111-1111-4111-8111-111111111111",
                "state" to "ready",
                "items" to listOf(
                    mapOf(
                        "index" to 0,
                        "record" to mapOf(
                            "path" to committedStill.absolutePath,
                            "mediaType" to MotionPhotoParser.MEDIA_TYPE_STILL,
                        ),
                    ),
                ),
            )
            val legacyEval = evaluateReadyImportJournalMap(legacyMap)
            assertNotNull("Legacy journal with committed photo must recover", legacyEval.envelope)
            assertFalse(legacyEval.hasUnavailableMedia)
            assertFalse(legacyEval.isMalformed)
            assertEquals("success", legacyEval.envelope!!["status"])

            // 2. Legacy journal with zero successes is treated as malformed (no blind legacy ack).
            val legacyZeroMap = mapOf(
                "operationId" to "11111111-1111-4111-8111-111111111112",
                "state" to "ready",
                "items" to listOf(mapOf("index" to 0, "errorCode" to "read_failed")),
            )
            val legacyZeroEval = evaluateReadyImportJournalMap(legacyZeroMap)
            assertNull(legacyZeroEval.envelope)
            assertTrue(legacyZeroEval.isMalformed)

            // 3. Batch-scoped zero-success (all failed) journal IS preserved for truthful report reconciliation.
            val batchZeroFailedMap = mapOf(
                "operationId" to "22222222-2222-4222-8222-222222222221",
                "batchId" to "bg_import_zero_fail",
                "chunkIndex" to 0,
                "attemptId" to 0,
                "sourceIndices" to listOf(0, 1),
                "state" to "ready",
                "items" to listOf(
                    mapOf("index" to 0, "errorCode" to "read_failed"),
                    mapOf("index" to 1, "errorCode" to "decode_failed"),
                ),
            )
            val batchZeroEval = evaluateReadyImportJournalMap(batchZeroFailedMap)
            assertNotNull("Batch-scoped zero-success journal must recover as failure report", batchZeroEval.envelope)
            assertEquals("failure", batchZeroEval.envelope!!["status"])
            assertEquals("bg_import_zero_fail", batchZeroEval.envelope["batchId"])

            // 4. Batch-scoped skip-only journal recovers as success with matchedPhotoId preserved.
            val skipOnlyMap = mapOf(
                "operationId" to "22222222-2222-4222-8222-222222222222",
                "batchId" to "bg_import_skip_only",
                "chunkIndex" to 0,
                "attemptId" to 0,
                "sourceIndices" to listOf(0),
                "state" to "ready",
                "items" to listOf(
                    mapOf(
                        "index" to 0,
                        "skipped" to true,
                        "matchedPhotoId" to "photo_existing_1",
                    ),
                ),
            )
            val skipOnlyEval = evaluateReadyImportJournalMap(skipOnlyMap)
            assertNotNull("Skip-only journal must recover", skipOnlyEval.envelope)
            assertEquals("success", skipOnlyEval.envelope!!["status"])

            // 5. Same-name .tmp conflict: .tmp may be newer than .json; partitionImportJournals excludes .json
            // and acknowledgeImportJournalFile refuses deletion while .tmp exists.
            val conflictOp = "33333333-3333-4333-8333-333333333333"
            val conflictJsonFile = File(journalDir, "$conflictOp.json").apply {
                writeText("""{"operationId":"$conflictOp","state":"ready","items":[]}""", StandardCharsets.UTF_8)
            }
            val conflictTmpFile = File(journalDir, "$conflictOp.tmp").apply {
                writeText("""{"operationId":"$conflictOp","state":"working","items":[]}""", StandardCharsets.UTF_8)
            }
            val normalOp = "44444444-4444-4444-8444-444444444444"
            val normalJsonFile = File(journalDir, "$normalOp.json").apply {
                writeText("""{"operationId":"$normalOp","state":"ready","items":[]}""", StandardCharsets.UTF_8)
            }
            val (readyFiles, pendingTmpIds) = partitionImportJournals(journalDir.listFiles()!!)
            assertTrue(pendingTmpIds.contains(conflictOp))
            assertFalse("Conflicting .json must not be parsed as ready while .tmp exists", readyFiles.any { it.name == conflictJsonFile.name })
            assertTrue(readyFiles.any { it.name == normalJsonFile.name })

            assertEquals(
                "Ack must fail while same-name .tmp exists",
                JournalAckOutcome.FAILED,
                acknowledgeImportJournalFile(journalDir, conflictOp) { "ready" },
            )
            assertTrue(conflictJsonFile.isFile)
            assertTrue(conflictTmpFile.isFile)

            // Idempotent ack on clean ready file: first deletes, second returns ALREADY_ABSENT.
            assertEquals(
                JournalAckOutcome.DELETED_READY,
                acknowledgeImportJournalFile(journalDir, normalOp) { "ready" },
            )
            assertFalse(normalJsonFile.exists())
            assertEquals(
                JournalAckOutcome.ALREADY_ABSENT,
                acknowledgeImportJournalFile(journalDir, normalOp) { null },
            )

            // 6. Unreadable / corrupted journal still protects its opId; unreadable dir fails closed (null).
            val corruptOp = "55555555-5555-4555-8555-555555555555"
            File(journalDir, "$corruptOp.json").writeText("{corrupted-json", StandardCharsets.UTF_8)
            val protectedIds = collectProtectedOperationIdsFromJournalDir(journalDir, emptySet())
            assertNotNull(protectedIds)
            assertTrue(protectedIds!!.contains(corruptOp))
            assertTrue(protectedIds.contains(conflictOp))
            assertNull(
                "Unreadable journalDir must fail closed and return null",
                collectProtectedOperationIdsFromJournalDir(journalDir, emptySet(), listFiles = { null }),
            )

            // Committed original hash unchanged throughout all evaluations.
            assertEquals(committedHashBefore, sha256Hex(committedStill))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun i3ExactSkipSharedOriginalSharedThumbAndConcurrentCleanupProtection() {
        val root = newTempDir("shared_cleanup")
        try {
            val photosDir = File(root, "user_photos").apply { mkdirs() }
            val cameraDir = File(root, "camera_cache").apply { mkdirs() }
            val importTmpDir = File(root, "media_import_tmp").apply { mkdirs() }
            val audioDir = File(root, "user_audio").apply { mkdirs() }

            val sharedOriginal = File(photosDir, "shared_still.photo").apply {
                writeBytes("shared-still-original-bytes".toByteArray(StandardCharsets.UTF_8))
            }
            val sharedSha = sha256Hex(sharedOriginal)
            val sharedMotion = File(photosDir, "shared_live.motion.mp4").apply {
                writeBytes("shared-motion-bytes".toByteArray(StandardCharsets.UTF_8))
            }
            val sharedMotionSha = sha256Hex(sharedMotion)

            // 1. Exact skip verifies real file bytes inside photosDir, never trusts digest alone or external paths.
            val externalFile = File(root, "outside.photo").apply { writeBytes(sharedOriginal.readBytes()) }
            assertNull(
                "Must not match file outside private photosDir",
                findExactImportMatch(
                    photosDir,
                    sharedSha,
                    listOf(mapOf("photoId" to "ext", "sha256" to sharedSha, "path" to externalFile.absolutePath)),
                ),
            )
            assertEquals(
                "photo_shared_1",
                findExactImportMatch(
                    photosDir,
                    sharedSha,
                    listOf(mapOf("photoId" to "photo_shared_1", "sha256" to sharedSha, "path" to sharedOriginal.absolutePath)),
                ),
            )
            assertFalse(canExactSkipImport(isCapture = true, transcoded = false, mediaType = MotionPhotoParser.MEDIA_TYPE_STILL, animated = false))
            assertFalse(canExactSkipImport(isCapture = false, transcoded = true, mediaType = MotionPhotoParser.MEDIA_TYPE_STILL, animated = false))
            assertFalse(canExactSkipImport(isCapture = false, transcoded = false, mediaType = MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO, animated = false))
            assertFalse(canExactSkipImport(isCapture = false, transcoded = false, mediaType = MotionPhotoParser.MEDIA_TYPE_STILL, animated = true))

            // 2. Shared thumbnail orphan filter keeps thumbnails whose SHA-256 is still referenced by another copy.
            val orphanSha = "a".repeat(64)
            val existingThumbs = setOf(
                "${sharedSha}_256.webp",
                "${sharedSha}_720.webp",
                "${orphanSha}_256.webp",
                "import_report_history.json",
                "import_report_history.json.tmp",
            )
            val thumbOrphans = ThumbPyramidSpec.findOrphanFiles(
                existingFiles = existingThumbs,
                referencedSha256s = setOf(sharedSha),
            )
            assertEquals(listOf("${orphanSha}_256.webp"), thumbOrphans)

            // 3. Pending temp cleanup protects committed originals, protected opIds, and aborts on concurrent active work.
            val protectedOp = "66666666-6666-4666-8666-666666666666"
            val unprotectedOp = "77777777-7777-4777-8777-777777777777"
            val protectedPart = File(photosDir, "$protectedOp.0.part").apply { writeText("protected") }
            val unprotectedPart = File(photosDir, "$unprotectedOp.0.part").apply { writeText("unprotected") }

            // Concurrent import/transfer signal aborts sweep immediately before deleting unprotected file.
            val aborted = clearUnprotectedPendingImportFiles(
                photosDir = photosDir,
                cameraCacheDir = cameraDir,
                importTmpDir = importTmpDir,
                audioDir = audioDir,
                protectedOperationIds = setOf(protectedOp),
                isActiveAudioTemp = { false },
                canDeleteOperationTemp = { PendingTempDeleteDecision.ABORT_SWEEP },
            )
            assertFalse(aborted)
            assertTrue("Aborted sweep must leave file untouched", unprotectedPart.isFile)
            assertTrue(protectedPart.isFile)

            // When idle, sweep removes only unprotected staging temp and preserves committed originals & protected temps.
            val completed = clearUnprotectedPendingImportFiles(
                photosDir = photosDir,
                cameraCacheDir = cameraDir,
                importTmpDir = importTmpDir,
                audioDir = audioDir,
                protectedOperationIds = setOf(protectedOp),
                isActiveAudioTemp = { false },
            )
            assertTrue(completed)
            assertFalse(unprotectedPart.exists())
            assertTrue("Protected op temp must remain", protectedPart.isFile)
            assertEquals(sharedSha, sha256Hex(sharedOriginal))
            assertEquals(sharedMotionSha, sha256Hex(sharedMotion))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun g2LegacyAndroidApi24To28StaticAndJvmAtomicReplacementCompat() {
        val repoRoot = locateRepoRoot()
        val kotlinRoot = File(repoRoot, "android/app/src/main/kotlin")
        val ktFiles = kotlinRoot.walkTopDown().filter { it.isFile && it.extension == "kt" }.toList()
        assertTrue("Expected Kotlin production sources", ktFiles.size >= 20)

        // 1. Static check: zero API 26+ java.nio.file / java.util.Base64 imports or usages across all Kotlin sources.
        val forbiddenImportPatterns = listOf(
            Regex("""(?m)^\s*import\s+java\.nio\.file\."""),
            Regex("""(?m)^\s*import\s+java\.util\.Base64\b"""),
            Regex("""\bjava\.nio\.file\.Files\b"""),
            Regex("""\bjava\.nio\.file\.Paths\b"""),
            Regex("""\bStandardCopyOption\.ATOMIC_MOVE\b"""),
        )
        val violations = mutableListOf<String>()
        for (kt in ktFiles) {
            val text = kt.readText(StandardCharsets.UTF_8)
            for (pattern in forbiddenImportPatterns) {
                if (pattern.containsMatchIn(text)) {
                    violations.add("${kt.name} matched ${pattern.pattern}")
                }
            }
        }
        assertTrue("API 24/25 incompatible java.nio.file / java.util.Base64 found: $violations", violations.isEmpty())

        // 2. Static check: API 24-28 permission & MediaStore fallback guards are intact.
        val manifestText = File(repoRoot, "android/app/src/main/AndroidManifest.xml").readText(StandardCharsets.UTF_8)
        assertTrue(manifestText.contains("""android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32""""))
        assertTrue(manifestText.contains("""android.permission.WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="28""""))
        assertTrue(manifestText.contains("""android:allowBackup="false""""))

        val galleryKt = File(kotlinRoot, "com/withyou/couple_photo_prototype/LocalMediaGalleryController.kt")
            .readText(StandardCharsets.UTF_8)
        assertTrue(galleryKt.contains("Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q"))
        assertTrue(galleryKt.contains("MediaStore.Images.Media.SIZE"))
        assertTrue(galleryKt.contains("Manifest.permission.READ_EXTERNAL_STORAGE"))

        val exportKt = File(kotlinRoot, "com/withyou/couple_photo_prototype/PostcardExportController.kt")
            .readText(StandardCharsets.UTF_8)
        assertTrue(exportKt.contains("Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q"))
        assertTrue(exportKt.contains("Manifest.permission.WRITE_EXTERNAL_STORAGE"))

        // 3. Static & JVM check: API 24/25 compatible Base64 round-trip and same-directory atomic replacement
        // using android.system.Os.rename (API 21+) with File.renameTo fallback (never java.nio.file).
        val sampleBytes = ByteArray(257) { it.toByte() }
        val encoded = BackupArchivePolicy.base64Encode(sampleBytes)
        assertTrue(sampleBytes.contentEquals(BackupArchivePolicy.base64Decode(encoded)))

        val mainActivityKt = File(kotlinRoot, "com/withyou/couple_photo_prototype/MainActivity.kt")
            .readText(StandardCharsets.UTF_8)
        assertTrue("MainActivity atomic state writes must use Os.rename (API 21+)", mainActivityKt.contains("Os.rename("))
        val mediaImportKt = File(kotlinRoot, "com/withyou/couple_photo_prototype/MediaImportController.kt")
            .readText(StandardCharsets.UTF_8)
        assertTrue("MediaImportController journal writes must use Os.rename (API 21+)", mediaImportKt.contains("Os.rename("))
        val backupEngineKt = File(kotlinRoot, "com/withyou/couple_photo_prototype/BackupArchiveEngine.kt")
            .readText(StandardCharsets.UTF_8)
        assertTrue("BackupArchiveEngine must keep Os.rename + renameTo fallback", backupEngineKt.contains("source.renameTo(target)"))

        // Verify same-directory temp->target replacement on JVM (delete-then-rename fallback path)
        val root = newTempDir("api24_replace")
        try {
            val target = File(root, "state_atomic.json").apply { writeText("""{"v":1}""", StandardCharsets.UTF_8) }
            for (v in 2..8) {
                val tmp = File(root, "state_atomic.json.tmp")
                tmp.writeText("""{"v":$v}""", StandardCharsets.UTF_8)
                if (target.exists()) assertTrue(target.delete())
                assertTrue("Same-directory rename iteration $v must succeed", tmp.renameTo(target))
                assertFalse(tmp.exists())
                assertEquals("""{"v":$v}""", target.readText(StandardCharsets.UTF_8))
            }
        } finally {
            root.deleteRecursively()
        }
    }
}
