package com.withyou.couple_photo_prototype

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class V125RestoreImportWriteGuardTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun noTransactionAllowsImportAndReportWrites() {
        assertFalse(RestoreImportWriteGuard.isBlocked(folder.root))
        RestoreImportWriteGuard.requireNoPendingRestore(folder.root)
        assertFalse(RestoreImportWriteGuard.isBlocked(folder.root))
    }

    @Test fun unsafeOrCorruptPhaseBlocksUntilJournalIsRemoved() {
        val tx = folder.newFile(BackupArchiveEngine.RESTORE_TX_FILE_NAME)
        for (body in listOf("{}", "broken", "{\"phase\":\"PREPARE\"}",
                "{\"phase\":\"SWAP_FILES\"}", "{\"phase\":\"COMMITTED\"}",
                "{\"phase\":\"UNKNOWN\"}")) {
            tx.writeText(body)
            assertTrue(RestoreImportWriteGuard.isBlocked(folder.root))
            val error = assertThrows(RestoreImportPendingException::class.java) {
                RestoreImportWriteGuard.requireNoPendingRestore(folder.root)
            }
            assertEquals("restore_pending", error.errorCode)
        }
        assertTrue(tx.delete())
        assertFalse(RestoreImportWriteGuard.isBlocked(folder.root))
    }

    @Test fun recreatesOnlyAfterThePreviousJournalDirectoryIsQuarantinedAndCommitted() {
        val dir = folder.newFolder("media_imports")
        File(dir, "old.json").writeText("{}")
        val tx = folder.newFile(BackupArchiveEngine.RESTORE_TX_FILE_NAME)
        val quarantined = File(folder.root, "isolated")
        assertTrue(dir.renameTo(quarantined))
        assertThrows(RestoreImportPendingException::class.java) {
            RestoreImportWriteGuard.prepareJournalDirectory(folder.root, dir)
        }
        assertFalse(dir.exists())
        assertTrue(tx.delete())
        RestoreImportWriteGuard.prepareJournalDirectory(folder.root, dir)
        assertTrue(dir.isDirectory)
        assertTrue(dir.list()!!.isEmpty())
        assertTrue(File(quarantined, "old.json").isFile)
    }
    @Test fun confirmationIsBoundToTheObservedTransactionAndCanOnlyRunOnce() {
        val review = PendingImportReview()
        val id = review.issue("A")
        assertFalse(review.consume("B", id))
        assertFalse(review.consume("A", null))
        assertTrue(review.consume("A", id))
        assertFalse(review.consume("A", id))
        assertFalse(review.consume(null, null))
    }

    @Test fun unexpectedTransactionDirectoryAndInvalidRootFailClosed() {
        folder.newFolder(BackupArchiveEngine.RESTORE_TX_FILE_NAME)
        assertTrue(RestoreImportWriteGuard.isBlocked(folder.root))
        assertTrue(RestoreImportWriteGuard.isBlocked(File(folder.root, "absent")))
    }
}
