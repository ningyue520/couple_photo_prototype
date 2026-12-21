package com.withyou.couple_photo_prototype

import java.io.File
import java.util.UUID

/** Call while holding the storage gate. Pending restores can still replay old import cleanup. */
internal object RestoreImportWriteGuard {
    const val ERROR_CODE = "restore_pending"

    fun isBlocked(filesDir: File): Boolean {
        if (!filesDir.isDirectory) return true
        val entries = filesDir.list() ?: return true
        if (BackupArchiveEngine.RESTORE_TX_FILE_NAME !in entries) return false
        if (!File(filesDir, BackupArchiveEngine.RESTORE_TX_FILE_NAME).isFile) return true
        return try {
            BackupArchiveController.requiresImportWriteGate(filesDir)
        } catch (_: Exception) {
            true
        }
    }

    // A committed restore moves the previous directory away while the controller stays alive.
    fun prepareJournalDirectory(filesDir: File, journalDir: File) {
        requireNoPendingRestore(filesDir)
        if (!journalDir.isDirectory && !journalDir.mkdirs() && !journalDir.isDirectory) {
            throw java.io.IOException("Import journal directory unavailable")
        }
    }

    fun requireNoPendingRestore(filesDir: File) {
        if (isBlocked(filesDir)) throw RestoreImportPendingException()
    }
}

internal class RestoreImportPendingException : IllegalStateException("Library recovery needs attention"), CodedError {
    override val errorCode: String = RestoreImportWriteGuard.ERROR_CODE
}

/** Only the settings prompt that observed this transaction can confirm it. Storage executor only. */
internal class PendingImportReview {
    private var pending: Pair<String, String>? = null

    fun issue(session: String?): String? {
        pending = session?.let { it to UUID.randomUUID().toString() }
        return pending?.second
    }

    fun consume(session: String?, reviewId: String?): Boolean {
        val current = pending ?: return false
        if (session != current.first || reviewId != current.second) return false
        pending = null
        return true
    }
}
