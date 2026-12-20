package com.withyou.couple_photo_prototype

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class ImportJournalRecoveryGuardTest {
    @get:Rule
    val folder = TemporaryFolder()

    @Test
    fun failedReadPreservesEvidenceWhileOtherJournalsRemainAvailableAndRetrySucceeds() {
        val first = File(folder.root, "first.json").apply { writeText("first result") }
        val second = File(folder.root, "second.json").apply { writeText("second result") }
        val liveIds = mutableSetOf<String>()

        val failed = readPendingImportJournal<String>("first", liveIds) { null }
        val other = readPendingImportJournal("second", liveIds) { second.readText() }
        assertEquals(null, failed)
        assertEquals("second result", other)
        assertTrue(first.exists())
        assertTrue("Unreadable journal must protect temporary files", "first" in liveIds)
        assertFalse("Readable journal does not need read-failure protection", "second" in liveIds)

        val retry = readPendingImportJournal("first", mutableSetOf()) { first.readText() }
        assertEquals("first result", retry)
        assertTrue(first.exists())
    }
}
