package com.withyou.couple_photo_prototype

import java.io.File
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
}
