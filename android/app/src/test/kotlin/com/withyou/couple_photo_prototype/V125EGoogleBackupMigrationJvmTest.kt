package com.withyou.couple_photo_prototype

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.charset.StandardCharsets

/**
 * V12.5 Stage E (Google) Android JVM unit tests (zero org.json runtime dependency)
 * covering BackupArchivePolicy whitelist exclusions, WYE1 encrypted backup tamper/passphrase
 * guards, LAN migration invitation & private-IP rules, and delta WAL merge / space guards.
 *
 * Full end-to-end BackupArchiveEngine ZIP/restore/rollback tests using full org.json run via
 * `test/v125_e_google_backup_migration_native_test.ps1`.
 */
class V125EGoogleBackupMigrationJvmTest {

    private fun newTempDir(prefix: String): File {
        val dir = File(
            System.getProperty("java.io.tmpdir"),
            "withyou_v125_e_jvm_${prefix}_${System.nanoTime()}",
        )
        assertTrue(dir.mkdirs())
        return dir
    }

    @Test
    fun backupPolicyWhitelistStrictlyExcludesReportsTriageJournalsTmpBakAndZipSlip() {
        val disallowed = listOf(
            "import_report_history.json",
            "import_report_history.json.bak",
            "import_report_history.json.tmp",
            "import_triage_state.json",
            "import_triage_state.json.bak",
            "import_triage_state.json.tmp",
            "media_imports/11111111-1111-4111-8111-111111111111.json",
            "media_imports/11111111-1111-4111-8111-111111111111.tmp",
            "library_state.json.bak",
            "library_state.json.tmp",
            "memories_state.json.bak",
            "memories_state.delta.ndjson",
            "couple_space_state.json",
            "user_photos/tmp_copy.part",
            "user_photos/photo.jpg.tmp",
            "user_audio/bgm.audio.part",
            "user_audio/bgm.tmp",
            "user_voice/invalid.m4a",
            "user_voice/vn_short.m4a",
            "../library_state.json",
            "/library_state.json",
            "user_photos/../vault_header.json",
            "vault_media/primary/not_wyvm.photo",
        )
        for (entry in disallowed) {
            assertFalse("Disallowed entry must be rejected: $entry", BackupArchivePolicy.isSafeArchiveEntryPath(entry))
        }

        val allowed = listOf(
            "manifest.json",
            "library_state.json",
            "memories_state.json",
            "rituals_state.json",
            "user_photos/syn_still_01.photo",
            "user_photos/syn_live_01.motion.mp4",
            "user_audio/syn_bgm_01.m4a",
            "user_voice/vn_1234567890ab.m4a",
        )
        for (entry in allowed) {
            assertTrue("Allowed entry must pass whitelist: $entry", BackupArchivePolicy.isSafeArchiveEntryPath(entry))
        }
        assertFalse(BackupArchivePolicy.isSafeArchiveDirectoryPath("media_imports/"))
        assertTrue(BackupArchivePolicy.isSafeArchiveDirectoryPath("user_photos/"))
        assertTrue(BackupArchivePolicy.isSafeArchiveDirectoryPath("user_voice/"))
    }

    @Test
    fun restoreSpaceGuardRejectsInsufficientOrOverflowEstimates() {
        val margin = BackupArchivePolicy.SPACE_SAFETY_MARGIN_BYTES
        assertFalse(BackupArchivePolicy.hasSufficientRestoreSpace(0L, 1024L))
        assertFalse(BackupArchivePolicy.hasSufficientRestoreSpace(margin, 1L))
        assertTrue(BackupArchivePolicy.hasSufficientRestoreSpace(margin + 1024L, 1024L))
        assertFalse(BackupArchivePolicy.hasSufficientRestoreSpace(Long.MAX_VALUE, Long.MAX_VALUE))
    }

    @Test
    fun backupPolicyBase64AndChunkNonceRoundTripWithoutApi26Apis() {
        val sample = ByteArray(257) { it.toByte() }
        val encoded = BackupArchivePolicy.base64Encode(sample)
        assertTrue(sample.contentEquals(BackupArchivePolicy.base64Decode(encoded)))

        val baseNonce = ByteArray(BackupArchivePolicy.WYE1_NONCE_BYTES) { (it + 1).toByte() }
        val n0 = BackupArchivePolicy.deriveChunkNonce(baseNonce, 0)
        val n1 = BackupArchivePolicy.deriveChunkNonce(baseNonce, 1)
        val n256 = BackupArchivePolicy.deriveChunkNonce(baseNonce, 256)
        assertFalse(n0.contentEquals(n1))
        assertFalse(n1.contentEquals(n256))
    }

    @Test
    fun lanMigrationInvitationValidationRejectsPublicIpsAndMalformedCodes() {
        val validSecret = "a".repeat(64)
        val encoded = "wym1:192.168.1.42:43210:$validSecret"
        val parsed = LanDeviceMigration.Invitation.decode(encoded)
        assertEquals("192.168.1.42", parsed.host)
        assertEquals(43210, parsed.port)
        assertEquals(encoded, parsed.encode())

        val invalidCodes = listOf(
            "wym1:8.8.8.8:43210:$validSecret",
            "wym1:127.0.0.1:43210:$validSecret",
            "wym1:172.32.0.1:43210:$validSecret",
            "wym1:192.168.1.1:80:$validSecret",
            "wym1:192.168.1.1:43210:short",
            "wym2:192.168.1.1:43210:$validSecret",
        )
        for (bad in invalidCodes) {
            try {
                LanDeviceMigration.Invitation.decode(bad)
                fail("Expected invalid migration code to be rejected: $bad")
            } catch (_: IllegalArgumentException) {
                // expected
            }
        }
    }

    @Test
    fun mediaValidatorsAndMemoriesDeltaMergeWorkOnPureJvm() {
        val root = newTempDir("validators")
        try {
            val validVoice = File(root, "vn_1234567890ab.m4a").apply {
                writeBytes(
                    byteArrayOf(
                        0x00, 0x00, 0x00, 0x14,
                        'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte(),
                        'M'.code.toByte(), '4'.code.toByte(), 'A'.code.toByte(), ' '.code.toByte(),
                        0x00, 0x00, 0x00, 0x00,
                        'm'.code.toByte(), 'p'.code.toByte(), '4'.code.toByte(), '2'.code.toByte(),
                    ),
                )
            }
            val invalidVoice = File(root, "vn_1234567890cd.m4a").apply {
                writeBytes("not-an-m4a-header-bytes".toByteArray(StandardCharsets.UTF_8))
            }
            assertTrue(BackupArchiveEngine.isReadableVoiceFile(validVoice))
            assertFalse(BackupArchiveEngine.isReadableVoiceFile(invalidVoice))

            val baseMemories = """{"schemaVersion":3,"hearts":{"p1":1},"favoritePhotoIds":["p1"]}"""
                .toByteArray(StandardCharsets.UTF_8)
            val delta = File(root, "memories_state.delta.ndjson").apply {
                writeText(
                    """{"op":"heart","p":"p1","v":3}""" + "\n" +
                        """{"op":"fav","p":"p2","v":true}""" + "\n",
                    StandardCharsets.UTF_8,
                )
            }
            val merged = String(
                BackupArchiveEngine.mergeMemoriesDeltaFileIntoBytes(baseMemories, delta)!!,
                StandardCharsets.UTF_8,
            )
            assertTrue(merged.contains("\"p1\":3"))
            assertTrue(merged.contains("\"p2\""))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun backupArchiveEngineNeverSwitchesZipCompressionLevelMidStream() {
        val candidates = listOf(
            File("src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveEngine.kt"),
            File("app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveEngine.kt"),
            File("android/app/src/main/kotlin/com/withyou/couple_photo_prototype/BackupArchiveEngine.kt"),
        )
        val sourceFile = candidates.firstOrNull { it.isFile }
            ?: error("Could not locate BackupArchiveEngine.kt from ${File(".").absolutePath}")
        val source = sourceFile.readText(StandardCharsets.UTF_8)
        assertFalse(
            "BackupArchiveEngine must not call ZipOutputStream.setLevel mid-stream (corrupts next entry on Android 12 ART/zlib)",
            source.contains(".setLevel("),
        )
    }

    @Test
    fun txRecoveryResultAndControllerPayloadDistinguishCommittedCleanupPending() {
        val clean = BackupArchiveEngine.TxRecoveryResult(
            status = BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED,
            walInvalidated = true,
            txFileRemaining = false,
        )
        assertTrue(clean.handled)
        assertTrue(clean.completedCleanly)
        assertTrue(clean.isCommitted)
        assertFalse(clean.cleanupPending)
        val cleanPayload = BackupArchiveController.buildCommitRestorePayload(clean)
        assertEquals("success", cleanPayload["status"])
        assertFalse(cleanPayload.containsKey("cleanupPending"))

        val pending = BackupArchiveEngine.TxRecoveryResult(
            status = BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING,
            errorCode = BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING,
            failedItems = listOf("import_triage_state.json.tmp", "restore_tx.json"),
            walInvalidated = true,
            txFileRemaining = true,
        )
        assertTrue(pending.handled)
        assertFalse(pending.completedCleanly)
        assertTrue(pending.isCommitted)
        assertTrue(pending.cleanupPending)
        val pendingPayload = BackupArchiveController.buildCommitRestorePayload(pending)
        assertEquals("success", pendingPayload["status"])
        assertEquals(true, pendingPayload["cleanupPending"])
        assertEquals(true, pendingPayload["committedCleanupPending"])
        assertEquals(BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING, pendingPayload["errorCode"])
        assertEquals(2, pendingPayload["failedCleanupCount"])

        val rolledBackPending = BackupArchiveEngine.TxRecoveryResult(
            status = BackupArchiveEngine.TxRecoveryStatus.ROLLED_BACK_CLEANUP_PENDING,
            errorCode = BackupArchiveEngine.CODE_ROLLED_BACK_CLEANUP_PENDING,
            failedItems = listOf("rollback_dir"),
            txFileRemaining = true,
        )
        assertTrue(rolledBackPending.handled)
        assertFalse(rolledBackPending.completedCleanly)
        assertTrue(rolledBackPending.isRolledBack)
        assertFalse(rolledBackPending.isCommitted)
        assertTrue(rolledBackPending.cleanupPending)

        val leakedTx = BackupArchiveEngine.TxRecoveryResult(
            status = BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED,
            txFileRemaining = true,
        )
        assertFalse("Remaining tx file must never report completedCleanly=true", leakedTx.completedCleanly)

        val verificationPending = BackupArchiveEngine.TxRecoveryResult(
            status = BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING,
            errorCode = BackupArchiveEngine.CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED,
            failedItems = listOf("list:filesDir", "list:media_imports"),
            walInvalidated = true,
            txFileRemaining = true,
            verificationRequired = true,
            unverifiedItems = listOf("import_report_history.json", "media_imports/22222222-2222-4222-8222-222222222222.json"),
            writeGateRequired = true,
        )
        assertFalse(verificationPending.completedCleanly)
        val verPayload = BackupArchiveController.buildCommitRestorePayload(verificationPending)
        assertEquals("success", verPayload["status"])
        assertEquals(true, verPayload["cleanupPending"])
        assertEquals(true, verPayload["verificationRequired"])
        assertEquals(true, verPayload["writeGateRequired"])
        assertEquals(2, verPayload["unverifiedCleanupCount"])
        assertEquals(
            BackupArchiveEngine.CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED,
            verPayload["errorCode"],
        )

        val persistFailed = BackupArchiveEngine.TxRecoveryResult(
            status = BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED,
            statePersistenceFailed = true,
        )
        assertFalse("State persistence failure must never report completedCleanly=true", persistFailed.completedCleanly)

        val emptyDir = newTempDir("write_gate_empty")
        try {
            assertFalse(BackupArchiveController.requiresImportWriteGate(emptyDir))
            assertFalse(BackupArchiveController.hasPendingRestoreTransaction(emptyDir))
        } finally {
            emptyDir.deleteRecursively()
        }
    }

    @Test
    fun backupPolicyExcludesTxProgressSidecarAndQuarantineNames() {
        assertFalse(BackupArchivePolicy.isSafeArchiveEntryPath(BackupArchiveEngine.RESTORE_TX_PROGRESS_FILE_NAME))
        assertFalse(BackupArchivePolicy.isSafeArchiveEntryPath(BackupArchiveEngine.TX_IMPORT_QUARANTINE_DIR_NAME))
        assertFalse(BackupArchivePolicy.isSafeArchiveEntryPath("${BackupArchiveEngine.TX_IMPORT_QUARANTINE_DIR_NAME}/import_report_history.json"))
        assertTrue(BackupArchiveEngine.isLocalImportArtifactTopLevelName("import_report_history.json"))
        assertTrue(BackupArchiveEngine.isLocalImportArtifactTopLevelName("import_triage_state.json.tmp"))
        assertTrue(BackupArchiveEngine.isLocalImportArtifactTopLevelName("import_report_history.json.abc.tmp"))
        assertTrue(BackupArchiveEngine.isLocalImportArtifactTopLevelName("media_imports"))
        assertFalse(BackupArchiveEngine.isLocalImportArtifactTopLevelName("library_state.json"))
        assertFalse(BackupArchiveEngine.isLocalImportArtifactTopLevelName("user_photos"))
        assertEquals(
            BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING,
            ErrorClassifier.sanitizeToken(BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING),
        )
        assertEquals(
            BackupArchiveEngine.CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED,
            ErrorClassifier.sanitizeToken(BackupArchiveEngine.CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED),
        )
        assertEquals(
            BackupArchiveEngine.CODE_ROLLED_BACK_CLEANUP_PENDING,
            ErrorClassifier.sanitizeToken(BackupArchiveEngine.CODE_ROLLED_BACK_CLEANUP_PENDING),
        )
    }
}
