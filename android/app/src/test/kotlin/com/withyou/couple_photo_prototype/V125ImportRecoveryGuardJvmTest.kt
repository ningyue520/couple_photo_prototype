package com.withyou.couple_photo_prototype

import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class V125ImportRecoveryGuardJvmTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun exactSkipRequiresUnmodifiedStillAndNeverAcceptsMotionOrAnimation() {
        val still = MotionPhotoParser.MEDIA_TYPE_STILL
        assertTrue(canExactSkipImport(false, false, still, false))
        assertFalse(canExactSkipImport(true, false, still, false))
        assertFalse(canExactSkipImport(false, true, still, false))
        assertFalse(canExactSkipImport(false, false, still, true))
        assertFalse(canExactSkipImport(false, false, MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO, false))
    }

    @Test
    fun exactImportMatchVerifiesOriginalAndRejectsExternalOrChangedFile() {
        val photos = tempFolder.newFolder("photos")
        val original = File(photos, "original.photo").apply { writeText("original bytes") }
        val external = tempFolder.newFile("external.photo").apply { writeText("original bytes") }
        val hash = MediaFingerprintMath.computeSha256(original)
        fun candidate(file: File) = mapOf("sha256" to hash, "path" to file.absolutePath, "photoId" to "photo-1")
        assertEquals("photo-1", findExactImportMatch(photos, hash, listOf(candidate(original))))
        assertNull(findExactImportMatch(photos, hash, listOf(candidate(external))))
        original.writeText("changed")
        assertNull(findExactImportMatch(photos, hash, listOf(candidate(original))))
        assertTrue(external.exists())
    }

    @Test
    fun readyJournalPreservesBatchIdentityAndAcceptsSkipAndFailure() {
        val batch = mapOf<String, Any?>("operationId" to "op", "batchId" to "batch",
            "chunkIndex" to 1, "attemptId" to 2, "sourceIndices" to listOf(3, 4),
            "items" to listOf(mapOf("index" to 0, "skipped" to true, "matchedPhotoId" to "photo"),
                mapOf("index" to 1, "errorCode" to "open_failed")))
        val value = evaluateReadyImportJournalMap(batch).envelope!!
        assertEquals("batch", value["batchId"])
        assertEquals("partial", value["status"])
        assertEquals(listOf(3, 4), value["sourceIndices"])
        val failuresOnly = batch + ("items" to listOf(mapOf("index" to 0, "errorCode" to "interrupted")))
        assertEquals("failure", evaluateReadyImportJournalMap(failuresOnly).envelope!!["status"])
        val skipOnly = listOf(mapOf<String, Any>("index" to 0, "skipped" to true,
            "matchedPhotoId" to "photo", "skipCleanupState" to "staged_cleaned"))
        val failedWrite = buildFinishImportPayload("op", "success", skipOnly, false)
        assertEquals("success", failedWrite["status"])
        assertEquals(false, failedWrite["journalPersisted"])
        assertEquals(skipOnly, failedWrite["items"])
    }

    @Test
    fun unreadableAndPendingJournalsProtectStagingFilesWhilePurgingOnlyOrphans() {
        val journalDir = tempFolder.newFolder("media_imports")
        val photosDir = tempFolder.newFolder("user_photos")
        val cameraCacheDir = tempFolder.newFolder("camera_cache")
        val importTmpDir = tempFolder.newFolder("media_import_tmp")
        val audioDir = tempFolder.newFolder("user_audio")

        val opUnreadable = "11111111-1111-4111-8111-111111111111"
        val opPending = "22222222-2222-4222-8222-222222222222"
        val opActive = "33333333-3333-4333-8333-333333333333"
        val opOrphan = "44444444-4444-4444-8444-444444444444"

        // Corrupted / unreadable journal and valid unacknowledged journal on disk.
        val unreadableJournal = File(journalDir, "$opUnreadable.json").apply {
            writeText("{truncated_corrupted_json")
        }
        val pendingJournal = File(journalDir, "$opPending.json").apply {
            writeText("""{"operationId":"$opPending","state":"ready","items":[]}""")
        }

        // Staging files belonging to unreadable, pending, active, and orphan operations.
        val unreadablePart = File(importTmpDir, "$opUnreadable.0.part").apply { writeText("u") }
        val unreadableCapture = File(cameraCacheDir, "$opUnreadable.capture.part.jpg").apply { writeText("uc") }
        val unreadableMotionTmp = File(importTmpDir, "$opUnreadable.0.motion.mp4").apply { writeText("um") }
        val pendingPart = File(photosDir, "$opPending.0.part").apply { writeText("p") }
        val activePart = File(importTmpDir, "$opActive.0.part").apply { writeText("a") }

        val orphanPart = File(importTmpDir, "$opOrphan.0.part").apply { writeText("o") }
        val orphanCapture = File(cameraCacheDir, "$opOrphan.capture.part.jpg").apply { writeText("oc") }
        val orphanMotionTmp = File(importTmpDir, "$opOrphan.0.motion.mp4").apply { writeText("om") }

        // Committed originals in user_photos/ must NEVER be deleted even for orphan prefix.
        val committedPhoto = File(photosDir, "$opOrphan.0.photo").apply { writeText("committed-photo") }
        val committedMotion = File(photosDir, "$opOrphan.0.motion.mp4").apply { writeText("committed-motion") }

        // Audio temp vs committed files.
        val activeAudioPart = File(audioDir, "active.audio.part").apply { writeText("aa") }
        val orphanAudioPart = File(audioDir, "orphan.audio.part").apply { writeText("oa") }
        val committedAudio = File(audioDir, "track.m4a").apply { writeText("ca") }

        val protectedIds = collectProtectedOperationIdsFromJournalDir(
            journalDir = journalDir,
            activeOperationIds = setOf(opActive),
        )
        assertNotNull(protectedIds)
        assertTrue(opUnreadable in protectedIds!!)
        assertTrue(opPending in protectedIds)
        assertTrue(opActive in protectedIds)
        assertFalse(opOrphan in protectedIds)

        val cleared = clearUnprotectedPendingImportFiles(
            photosDir = photosDir,
            cameraCacheDir = cameraCacheDir,
            importTmpDir = importTmpDir,
            audioDir = audioDir,
            protectedOperationIds = protectedIds,
            isActiveAudioTemp = { name -> name == activeAudioPart.name },
        )
        assertTrue(cleared)

        // Protected journals and all associated staging files remain intact.
        assertTrue(unreadableJournal.exists())
        assertTrue(pendingJournal.exists())
        assertTrue(unreadablePart.exists())
        assertTrue(unreadableCapture.exists())
        assertTrue(unreadableMotionTmp.exists())
        assertTrue(pendingPart.exists())
        assertTrue(activePart.exists())

        // Committed originals and active audio temp remain intact.
        assertTrue(committedPhoto.exists())
        assertTrue(committedMotion.exists())
        assertTrue(activeAudioPart.exists())
        assertTrue(committedAudio.exists())

        // Unprotected orphan staging files and inactive audio part are removed.
        assertFalse(orphanPart.exists())
        assertFalse(orphanCapture.exists())
        assertFalse(orphanMotionTmp.exists())
        assertFalse(orphanAudioPart.exists())
    }

    @Test
    fun unreadableJournalDirectoryFailsClosedAndDeletesNothing() {
        val journalDir = tempFolder.newFolder("unreadable_journals")
        val importTmpDir = tempFolder.newFolder("tmp_for_unreadable_dir")
        val stagingFile = File(importTmpDir, "99999999-9999-4999-8999-999999999999.0.part").apply {
            writeText("must-survive")
        }

        val protectedIds = collectProtectedOperationIdsFromJournalDir(
            journalDir = journalDir,
            activeOperationIds = emptySet(),
            listFiles = { null },
        )
        assertNull("Unreadable journal directory must fail closed with null", protectedIds)
        assertTrue(stagingFile.exists())
    }

    @Test
    fun pendingScanPayloadPreservesCountsAndLiveIdProtection() {
        val liveIds = mutableSetOf<String>()
        val unreadable = readPendingImportJournal<String>("op-bad", liveIds) { null }
        assertNull(unreadable)
        assertTrue("op-bad" in liveIds)

        val payload = buildPendingImportScanPayload(
            batches = listOf(mapOf("operationId" to "op-ok", "status" to "success", "items" to emptyList<Any>())),
            unreadableCount = 2,
            inProgressCount = -1,
        )
        assertEquals(1, (payload["batches"] as List<*>).size)
        assertEquals(2, payload["unreadableCount"])
        assertEquals(0, payload["inProgressCount"])
    }

    @Test
    fun unavailableOriginalRetainsWholeBatchAndRecoversOnceVisibleAgain() {
        val photosDir = tempFolder.newFolder("r3_unavailable_photos")
        val photo0 = File(photosDir, "op1.0.photo").apply { writeText("img0") }
        val photo1 = File(photosDir, "op1.1.photo") // temporarily unavailable

        val journalMap = mapOf<String, Any?>(
            "operationId" to "op1",
            "state" to "ready",
            "items" to listOf(
                mapOf(
                    "index" to 0,
                    "record" to mapOf("path" to photo0.absolutePath, "width" to 10, "height" to 10),
                ),
                mapOf(
                    "index" to 1,
                    "record" to mapOf("path" to photo1.absolutePath, "width" to 10, "height" to 10),
                ),
            ),
        )

        // While photo1 is unavailable, do NOT convert op1 into a confirmable missing_file partial batch.
        val firstEval = evaluateReadyImportJournalMap(journalMap)
        assertNull(firstEval.envelope)
        assertTrue(firstEval.hasUnavailableMedia)
        assertFalse(firstEval.isMalformed)

        // Once photo1 becomes visible again, the complete batch recovers cleanly.
        photo1.writeText("img1")
        val recoveredEval = evaluateReadyImportJournalMap(journalMap)
        assertNotNull(recoveredEval.envelope)
        assertFalse(recoveredEval.hasUnavailableMedia)
        assertEquals("success", recoveredEval.envelope!!["status"])
        assertEquals(2, (recoveredEval.envelope["items"] as List<*>).size)
    }

    @Test
    fun existingItemErrorRemainsRecoverableWhileUnavailableMotionCompanionBlocksSilentDowngrade() {
        val photosDir = tempFolder.newFolder("r3_motion_photos")
        val stillPhoto = File(photosDir, "op_partial.0.photo").apply { writeText("still") }
        val motionPhoto = File(photosDir, "op_motion.0.photo").apply { writeText("live-still") }
        val motionVideo = File(photosDir, "op_motion.0.photo.motion.mp4") // temporarily missing

        // 1) Existing explicit errorCode alongside available record is a valid partial batch.
        val existingPartialJournal = mapOf<String, Any?>(
            "operationId" to "op_partial",
            "state" to "ready",
            "items" to listOf(
                mapOf(
                    "index" to 0,
                    "record" to mapOf("path" to stillPhoto.absolutePath, "width" to 10, "height" to 10),
                ),
                mapOf(
                    "index" to 1,
                    "errorCode" to "permission_denied",
                ),
            ),
        )
        val partialEval = evaluateReadyImportJournalMap(existingPartialJournal)
        assertNotNull(partialEval.envelope)
        assertEquals("partial", partialEval.envelope!!["status"])

        // 2) Live photo with temporarily missing companion video must NOT be silently downgraded to still.
        val motionJournal = mapOf<String, Any?>(
            "operationId" to "op_motion",
            "state" to "ready",
            "items" to listOf(
                mapOf(
                    "index" to 0,
                    "record" to mapOf(
                        "path" to motionPhoto.absolutePath,
                        "width" to 10,
                        "height" to 10,
                        "mediaType" to MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO,
                        "motionVideoPath" to motionVideo.absolutePath,
                    ),
                ),
            ),
        )
        val blockedMotion = evaluateReadyImportJournalMap(motionJournal)
        assertNull(blockedMotion.envelope)
        assertTrue(blockedMotion.hasUnavailableMedia)

        // Once companion returns, full motion_photo metadata is preserved intact.
        motionVideo.writeText("mp4-bytes")
        val restoredMotion = evaluateReadyImportJournalMap(motionJournal)
        assertNotNull(restoredMotion.envelope)
        val items = restoredMotion.envelope!!["items"] as List<*>
        val rec = (items.single() as Map<*, *>)["record"] as Map<*, *>
        assertEquals(MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO, rec["mediaType"])
        assertEquals(motionVideo.absolutePath, rec["motionVideoPath"])
    }

    @Test
    fun residualTmpJournalProtectsTempFilesAndAcknowledgeRespectsMissingOrTmpState() {
        val journalDir = tempFolder.newFolder("r3_tmp_journals")
        val opTmpOnly = "55555555-5555-4555-8555-555555555555"
        val opAbsent = "66666666-6666-4666-8666-666666666666"
        val opReady = "77777777-7777-4777-8777-777777777777"

        val residualTmp = File(journalDir, "$opTmpOnly.tmp").apply { writeText("{partial") }
        val readyJson = File(journalDir, "$opReady.json").apply {
            writeText("""{"operationId":"$opReady","state":"ready","items":[]}""")
        }

        // Residual .tmp protects its operation ID during cleanup scanning.
        val protectedIds = collectProtectedOperationIdsFromJournalDir(journalDir, emptySet())
        assertNotNull(protectedIds)
        assertTrue(opTmpOnly in protectedIds!!)
        assertTrue(residualTmp.exists())

        // Ack fails when only .tmp exists (uncertain state).
        assertEquals(
            JournalAckOutcome.FAILED,
            acknowledgeImportJournalFile(journalDir, opTmpOnly) { null },
        )
        assertTrue(residualTmp.exists())

        // Ack on absent journal returns ALREADY_ABSENT (never DELETED_READY -> must not delete unowned temp files).
        assertEquals(
            JournalAckOutcome.ALREADY_ABSENT,
            acknowledgeImportJournalFile(journalDir, opAbsent) { null },
        )

        // A newer pending rename blocks both stale JSON recovery and acknowledgement.
        val newer = File(journalDir, "$opReady.tmp").apply { writeText("newer") }
        val other = File(journalDir, "$opAbsent.json").apply { writeText("other") }
        val (eligible, uncertain) = partitionImportJournals(journalDir.listFiles()!!)
        assertEquals(listOf(other), eligible)
        assertEquals(setOf(opTmpOnly, opReady), uncertain)
        assertEquals(
            JournalAckOutcome.FAILED,
            acknowledgeImportJournalFile(journalDir, opReady) { "ready" },
        )
        assertTrue(readyJson.exists())
        assertEquals("newer", newer.readText())
        assertTrue(newer.delete())
        assertEquals(
            JournalAckOutcome.DELETED_READY,
            acknowledgeImportJournalFile(journalDir, opReady) { "ready" },
        )
        assertFalse(readyJson.exists())
    }

    @Test
    fun concurrentNewImportStartingAfterSnapshotAbortsCleanupAndProtectsNewPartFile() {
        val journalDir = tempFolder.newFolder("r3_race_journals")
        val photosDir = tempFolder.newFolder("r3_race_photos")
        val cameraCacheDir = tempFolder.newFolder("r3_race_camera")
        val importTmpDir = tempFolder.newFolder("r3_race_tmp")
        val audioDir = tempFolder.newFolder("r3_race_audio")

        val opOldOrphan = "88888888-8888-4888-8888-888888888888"
        val opNewConcurrent = "99999999-9999-4999-8999-999999999999"

        // T1: Snapshot taken before the new import starts -> protectedIds does NOT contain opNewConcurrent.
        val protectedSnapshot = collectProtectedOperationIdsFromJournalDir(journalDir, emptySet())!!
        assertFalse(opNewConcurrent in protectedSnapshot)

        // T2: Before cleanup deletes, a new import starts (epoch increments) and creates a brand-new .part file.
        val startEpoch = 1L
        var currentEpoch = 1L
        val oldOrphanPart = File(importTmpDir, "$opOldOrphan.0.part").apply { writeText("old") }
        val newConcurrentPart = File(importTmpDir, "$opNewConcurrent.0.part").apply { writeText("new-active") }
        currentEpoch = 2L

        // Guarded cleanup rechecks epoch/active state before every deletion -> aborts immediately and preserves new .part!
        val result = clearUnprotectedPendingImportFiles(
            photosDir = photosDir,
            cameraCacheDir = cameraCacheDir,
            importTmpDir = importTmpDir,
            audioDir = audioDir,
            protectedOperationIds = protectedSnapshot,
            isActiveAudioTemp = { false },
            canDeleteOperationTemp = {
                if (currentEpoch != startEpoch) {
                    PendingTempDeleteDecision.ABORT_SWEEP
                } else {
                    PendingTempDeleteDecision.ALLOW_DELETE
                }
            },
        )
        assertFalse("Cleanup must abort when a new import started after snapshot", result)
        assertTrue("Newly created .part from concurrent import must survive", newConcurrentPart.exists())
        assertTrue("Sweep aborted before deleting files under concurrent activity", oldOrphanPart.exists())
    }

    @Test
    fun buildFinishImportPayloadPreservesCommittedRecordsWhenJournalWriteFails() {
        val committedItem = mapOf<String, Any>(
            "index" to 0,
            "record" to mapOf("path" to "/private/user_photos/op_jwf.0.photo", "width" to 10, "height" to 10),
        )
        val failedItem = mapOf<String, Any>(
            "index" to 1,
            "errorCode" to "disk_full",
        )

        val partialUnpersisted = buildFinishImportPayload(
            id = "op_jwf",
            status = "partial",
            items = listOf(committedItem, failedItem),
            journalPersisted = false,
        )
        assertEquals("partial", partialUnpersisted["status"])
        assertEquals(false, partialUnpersisted["journalPersisted"])
        assertEquals("journal_write_failed", partialUnpersisted["errorCode"])
        assertEquals(2, (partialUnpersisted["items"] as List<*>).size)

        val allSuccessUnpersisted = buildFinishImportPayload(
            id = "op_jwf_ok",
            status = "success",
            items = listOf(committedItem),
            journalPersisted = false,
        )
        assertEquals("success", allSuccessUnpersisted["status"])
        assertEquals(false, allSuccessUnpersisted["journalPersisted"])
        assertEquals("journal_write_failed", allSuccessUnpersisted["errorCode"])

        val zeroSuccessUnpersisted = buildFinishImportPayload(
            id = "op_jwf_fail",
            status = "failure",
            items = listOf(failedItem),
            journalPersisted = false,
        )
        assertEquals("failure", zeroSuccessUnpersisted["status"])
        assertEquals(false, zeroSuccessUnpersisted["journalPersisted"])
    }

    @Test
    fun multithreadedStagingBoundaryInterleavingProtectsActivePartFilesWithoutDeadlock() {
        val journalDir = tempFolder.newFolder("r4_mt_journals")
        val photosDir = tempFolder.newFolder("r4_mt_photos")
        val cameraCacheDir = tempFolder.newFolder("r4_mt_camera")
        val importTmpDir = tempFolder.newFolder("r4_mt_tmp")
        val audioDir = tempFolder.newFolder("r4_mt_audio")

        val stagingBoundaryLock = Any()
        val journalLock = Any()
        val stateLock = Any()
        val epoch = AtomicLong(0L)
        val running = mutableSetOf<String>()
        val pool = Executors.newFixedThreadPool(2)

        try {
            repeat(25) { round ->
                val orphanId = "aaaa0000-0000-4000-8000-%012d".format(round)
                val concurrentId = "bbbb0000-0000-4000-8000-%012d".format(round)
                val orphanPart = File(importTmpDir, "$orphanId.0.part").apply { writeText("orphan-$round") }
                val committedOriginal = File(photosDir, "$orphanId.0.photo").apply { writeText("keep-$round") }
                val concurrentPart = File(importTmpDir, "$concurrentId.0.part")

                val sweepEnteredDelete = CountDownLatch(1)
                val importRegistered = CountDownLatch(1)
                val sweepDone = AtomicBoolean(false)

                val sweepFuture = pool.submit {
                    synchronized(stagingBoundaryLock) {
                        val (startEpoch, protectedIds) = synchronized(journalLock) {
                            val start = synchronized(stateLock) {
                                if (running.isNotEmpty()) -1L else epoch.get()
                            }
                            if (start < 0L) {
                                -1L to emptySet<String>()
                            } else {
                                start to (collectProtectedOperationIdsFromJournalDir(journalDir, emptySet()) ?: emptySet())
                            }
                        }
                        if (startEpoch >= 0L) {
                            clearUnprotectedPendingImportFiles(
                                photosDir = photosDir,
                                cameraCacheDir = cameraCacheDir,
                                importTmpDir = importTmpDir,
                                audioDir = audioDir,
                                protectedOperationIds = protectedIds,
                                isActiveAudioTemp = { false },
                                canDeleteOperationTemp = { prefixId ->
                                    sweepEnteredDelete.countDown()
                                    importRegistered.await(2, TimeUnit.SECONDS)
                                    synchronized(journalLock) {
                                        val changed = synchronized(stateLock) {
                                            epoch.get() != startEpoch || running.isNotEmpty()
                                        }
                                        if (changed) {
                                            PendingTempDeleteDecision.ABORT_SWEEP
                                        } else if (prefixId != null &&
                                            (File(journalDir, "$prefixId.json").exists() ||
                                                File(journalDir, "$prefixId.tmp").exists())
                                        ) {
                                            PendingTempDeleteDecision.SKIP_FILE
                                        } else {
                                            PendingTempDeleteDecision.ALLOW_DELETE
                                        }
                                    }
                                },
                            )
                        }
                    }
                    sweepDone.set(true)
                }

                val importFuture = pool.submit {
                    sweepEnteredDelete.await(2, TimeUnit.SECONDS)
                    // Main-thread registration: acquires only stateLock (level 5), never deadlocks with sweep.
                    synchronized(stateLock) {
                        epoch.incrementAndGet()
                        running.add(concurrentId)
                    }
                    importRegistered.countDown()
                    // Worker-thread staging barrier: strictly ordered stagingBoundaryLock -> journalLock.
                    synchronized(stagingBoundaryLock) {
                        synchronized(journalLock) {
                            File(journalDir, "$concurrentId.json").writeText(
                                """{"operationId":"$concurrentId","state":"working","items":[]}""",
                            )
                        }
                        concurrentPart.writeText("active-$round")
                    }
                    synchronized(stateLock) {
                        running.remove(concurrentId)
                    }
                }

                sweepFuture.get(5, TimeUnit.SECONDS)
                importFuture.get(5, TimeUnit.SECONDS)

                assertTrue("Sweep must finish without deadlock", sweepDone.get())
                assertTrue("Committed original must never be deleted", committedOriginal.exists())
                assertTrue("Concurrent import .part must survive interleaved cleanup", concurrentPart.exists())
                // Clean up round-local files for next round.
                File(journalDir, "$concurrentId.json").delete()
                concurrentPart.delete()
                orphanPart.delete()
            }
        } finally {
            pool.shutdownNow()
        }
    }
}
