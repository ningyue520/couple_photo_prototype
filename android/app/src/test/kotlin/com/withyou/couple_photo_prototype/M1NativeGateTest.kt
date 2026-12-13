package com.withyou.couple_photo_prototype

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.nio.charset.StandardCharsets

/**
 * V12.0 M1 标准 Gradle JUnit 原生门禁测试套件（终结 `testDebugUnitTest = NO-SOURCE` 盲区）：
 * - 校验 `build.gradle.kts` 正式版 Release 签名强校验护栏（B-01）与 `qaRelease` 显式变体；
 * - 校验 `proguard-rules.pro` R8 Full Mode 关键控制器保活规则（B-14）；
 * - 校验 `QrScannerSpec` SAF 路径穿越与连续点文件名、暗室 URI 拦截；
 * - 校验 `BackupArchivePolicy` Zip-Slip 拦截与安全文件名白名单；
 * - 校验 `StorageMaintenanceGate` 共享读写 vs 排他冻结租约隔离；
 * - 校验 `CoupleCryptoEngine` X25519 + HKDF + AES-256-GCM 零知识信封与篡改拒绝。
 */
class M1NativeGateTest {

    private fun resolveRepoRoot(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").canonicalFile
        while (dir != null) {
            if (File(dir, "pubspec.yaml").isFile && File(dir, "android/app/build.gradle.kts").isFile) {
                return dir
            }
            dir = dir.parentFile
        }
        throw IllegalStateException("Could not locate repository root from user.dir=${System.getProperty("user.dir")}")
    }

    @Test
    fun releaseSigningGuardAndQaVariantConfiguredInBuildGradle() {
        val repoRoot = resolveRepoRoot()
        val gradleText = File(repoRoot, "android/app/build.gradle.kts").readText(StandardCharsets.UTF_8)
        assertTrue(
            "build.gradle.kts must define explicit qaRelease variant for debug-signed R8 QA builds",
            gradleText.contains("""create("qaRelease")"""),
        )
        assertTrue(
            "build.gradle.kts must block unconfigured production release builds unless allowDebugSignedRelease is explicitly set",
            gradleText.contains("allowDebugSignedRelease") &&
                gradleText.contains("GradleException(") &&
                gradleText.contains("Production release signing config missing"),
        )
        assertTrue(
            "build.gradle.kts must support optional certificate SHA-256 fingerprint pinning",
            gradleText.contains("WITHYOU_EXPECTED_CERT_SHA256"),
        )
    }

    @Test
    fun proguardRulesPreserveCriticalNativeControllersForR8() {
        val repoRoot = resolveRepoRoot()
        val rules = File(repoRoot, "android/app/proguard-rules.pro").readText(StandardCharsets.UTF_8)
        assertTrue(!rules.contains("WebDavSync"))
        assertTrue(repoRoot.resolve("android/app/src/main").walkTopDown().none { it.name.startsWith("WebDavSync") })
        val requiredKeptClasses = listOf(
            "MainActivity",
            "CoupleCryptoEngine",
            "CoupleSyncChannelController",
            "LanSyncServerController",
            "VaultSecurityController",
            "VaultTransferJournalEngine",
            "QrScannerController",
            "LibraryStateDb",
            "LibraryRelationalDb",
            "MotionPhotoParser",
        )
        for (cls in requiredKeptClasses) {
            assertTrue(
                "proguard-rules.pro must keep $cls under R8 minification",
                rules.contains("com.withyou.couple_photo_prototype.$cls"),
            )
        }
    }

    @Test
    fun qrScannerSpecAllowsConsecutiveDotsInFilenameButBlocksTraversalAndVault() {
        assertFalse(
            "Legitimate filename with consecutive dots should be allowed",
            QrScannerSpec.isForbiddenPickedContentUri(
                "content://com.android.providers.media.documents/document/image%3A2026..wedding...qr.png",
            ),
        )
        assertTrue(
            "Encoded parent traversal segment must be blocked",
            QrScannerSpec.isForbiddenPickedContentUri(
                "content://com.android.externalstorage.documents/document/primary%3ADCIM%2F..%2Fprivate%2Fqr.png",
            ),
        )
        assertTrue(
            "App's own package authority must be blocked",
            QrScannerSpec.isForbiddenPickedContentUri(
                "content://com.withyou.couple_photo_prototype.fileprovider/shared/qr.png",
            ),
        )
        assertTrue(
            "Vault encrypted media path must be blocked",
            QrScannerSpec.isForbiddenPickedContentUri(
                "content://com.android.externalstorage.documents/document/primary%3ADownload%2Fsecret.wyv",
            ),
        )
    }

    @Test
    fun backupArchivePolicyBlocksZipSlipAndAcceptsWhitelistedEntries() {
        assertTrue(BackupArchivePolicy.isSafeArchiveEntryPath(BackupArchivePolicy.ENTRY_MANIFEST))
        assertTrue(BackupArchivePolicy.isSafeArchiveEntryPath("user_photos/img_001.photo"))
        assertTrue(BackupArchivePolicy.isSafeArchiveEntryPath("vault_media/primary/item_01.wyvm"))
        assertFalse(BackupArchivePolicy.isSafeArchiveEntryPath("../manifest.json"))
        assertFalse(BackupArchivePolicy.isSafeArchiveEntryPath("user_photos/../../etc/passwd"))
        assertFalse(BackupArchivePolicy.isSafeArchiveEntryPath("/absolute/path.photo"))
        assertFalse(BackupArchivePolicy.isSafeArchiveEntryPath("C:drive.photo"))
    }

    @Test
    fun storageMaintenanceGateIsolatesSharedAndExclusiveFreezeLeases() {
        val gate = StorageMaintenanceGate()
        assertEquals("ok", gate.withSharedAccess { "ok" })

        val leaseId = gate.enterExclusiveFreezeLease(ownerId = "restore_worker", ttlMs = 10_000L)
        assertNotNull(leaseId)
        assertTrue(gate.isExclusiveActive)

        try {
            gate.withSharedAccess { "should_fail" }
            fail("Shared access must throw StorageFrozenException while freeze lease is active")
        } catch (expected: StorageFrozenException) {
            assertEquals(ErrorClassifier.CODE_RESTORE_IN_PROGRESS, expected.errorCode)
        }

        gate.exitExclusiveFreeze(leaseId)
        assertFalse(gate.isExclusiveActive)
        assertEquals("recovered", gate.withSharedAccess { "recovered" })
    }

    @Test
    fun coupleCryptoEngineRoundtripsAeadEnvelopeAndRejectsTampering() {
        val alice = X25519Pure.generateKeyPair()
        val bob = X25519Pure.generateKeyPair()
        val sharedAlice = X25519Pure.sharedSecret(alice.privateKey, bob.publicKey)
        val sharedBob = X25519Pure.sharedSecret(bob.privateKey, alice.publicKey)
        assertArrayEquals(sharedAlice, sharedBob)

        val mediaKey = CoupleCryptoEngine.derivePurposeSubkey(sharedAlice, "media", keyEpoch = 1)
        val aad = "photo-sha256-aad".toByteArray(StandardCharsets.UTF_8)
        val plain = "WithYou V12 M1 zero-knowledge test payload".toByteArray(StandardCharsets.UTF_8)

        val encrypted = CoupleCryptoEngine.encryptEnvelope(mediaKey, plain, aad)
        val decrypted = CoupleCryptoEngine.decryptEnvelope(mediaKey, encrypted, aad)
        assertArrayEquals(plain, decrypted)

        val tampered = encrypted.copyOf()
        tampered[tampered.lastIndex] = (tampered[tampered.lastIndex].toInt() xor 0x01).toByte()
        try {
            CoupleCryptoEngine.decryptEnvelope(mediaKey, tampered, aad)
            fail("Tampered GCM tag must fail authentication")
        } catch (_: Exception) {
            // Expected AEAD authentication failure
        }
    }

    @Test
    fun storageReadDetailedContractDistinguishesMissingIoErrorAndCorruptState() {
        val tempDir = File(System.getProperty("java.io.tmpdir"), "withyou_m1_read_${System.nanoTime()}")
        assertTrue(tempDir.mkdirs())
        try {
            val missingFile = File(tempDir, "library_state.json")
            val missingBak = File(tempDir, "library_state.json.bak")

            // 1. Brand-new install: neither primary nor backup exists -> ok=true, exists=false
            val missingOutcome = LibraryStateWalSpec.evaluateDiskStateWithBackup(missingFile, missingBak)
            val missingMap = LibraryStateWalSpec.buildReadDetailedPayload(missingOutcome)
            assertEquals(true, missingMap["ok"])
            assertEquals(false, missingMap["exists"])
            assertFalse(missingMap.containsKey("content"))

            // 2. Transient I/O failure (e.g., path is an unreadable directory instead of regular file)
            //    -> ok=false, exists=true, errorCode=io_error (NEVER fake corrupt_state!)
            val unreadableAsDir = File(tempDir, "io_fail_state.json")
            assertTrue(unreadableAsDir.mkdirs())
            val noBak = File(tempDir, "io_fail_state.json.bak")
            val ioOutcome = LibraryStateWalSpec.evaluateDiskStateWithBackup(unreadableAsDir, noBak)
            val ioMap = LibraryStateWalSpec.buildReadDetailedPayload(ioOutcome)
            assertEquals(false, ioMap["ok"])
            assertEquals(true, ioMap["exists"])
            assertEquals(ErrorClassifier.CODE_IO_ERROR, ioMap["errorCode"])

            // 3. Genuine corrupt backup JSON when primary is absent -> ok=false, exists=true, errorCode=corrupt_state
            val absentPrimary = File(tempDir, "corrupt_only.json")
            val corruptBackup = File(tempDir, "corrupt_only.json.bak")
            corruptBackup.writeText("{broken-json", StandardCharsets.UTF_8)
            val corruptOutcome = LibraryStateWalSpec.evaluateDiskStateWithBackup(absentPrimary, corruptBackup)
            val corruptMap = LibraryStateWalSpec.buildReadDetailedPayload(corruptOutcome)
            assertEquals(false, corruptMap["ok"])
            assertEquals(true, corruptMap["exists"])
            assertEquals(ErrorClassifier.CODE_CORRUPT_STATE, corruptMap["errorCode"])

            // 4. Healthy primary JSON -> ok=true, exists=true, content preserved
            val goodPrimary = File(tempDir, "healthy.json")
            goodPrimary.writeText("""{"albums":[]}""", StandardCharsets.UTF_8)
            val goodOutcome = LibraryStateWalSpec.evaluateDiskStateWithBackup(goodPrimary, File(tempDir, "healthy.json.bak"))
            val goodMap = LibraryStateWalSpec.buildReadDetailedPayload(goodOutcome)
            assertEquals(true, goodMap["ok"])
            assertEquals(true, goodMap["exists"])
            assertEquals("""{"albums":[]}""", goodMap["content"])
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun lanCandidateOrderingRejectsProxyTunPointToPointAndFakeIpSubnets() {
        val candidates = listOf(
            LanSyncServerController.InterfaceIpv4Candidate(
                ifaceName = "clash0",
                ipv4 = "172.19.0.1",
                prefixLength = 30,
            ),
            LanSyncServerController.InterfaceIpv4Candidate(
                ifaceName = "meta0",
                ipv4 = "198.18.0.1",
                prefixLength = 15,
            ),
            LanSyncServerController.InterfaceIpv4Candidate(
                ifaceName = "fwmark0",
                ipv4 = "10.0.0.2",
                prefixLength = 32,
                isPointToPoint = true,
            ),
            LanSyncServerController.InterfaceIpv4Candidate(
                ifaceName = "unknown_tun9",
                ipv4 = "172.19.0.2",
                prefixLength = 30,
            ),
            LanSyncServerController.InterfaceIpv4Candidate(
                ifaceName = "wlan0",
                ipv4 = "192.168.31.42",
                prefixLength = 24,
            ),
            LanSyncServerController.InterfaceIpv4Candidate(
                ifaceName = "ap0",
                ipv4 = "192.168.43.1",
                prefixLength = 24,
            ),
        )
        val ordered = LanSyncServerController.orderLocalLanIpCandidates(candidates)
        assertEquals(listOf("192.168.43.1", "192.168.31.42"), ordered)
    }

    @Test
    fun streamedFileEncryptionRoundTripsMultiChunkPayloadAndRejectsTruncationOrTamper() {
        val tempDir = File(
            System.getProperty("java.io.tmpdir"),
            "withyou_m1_stream_crypto_${System.nanoTime()}",
        )
        assertTrue(tempDir.mkdirs())
        try {
            val key32 = ByteArray(32) { idx -> (0x3A xor (idx * 7)).toByte() }
            // 1.35 MiB payload -> 6 chunks at 256 KiB chunk size
            val plainBytes = ByteArray(1350 * 1024) { idx -> ((idx * 31 + 17) and 0xFF).toByte() }
            val expectedSha = CoupleCryptoEngine.sha256Hex(plainBytes)
            val srcFile = File(tempDir, "source_photo.jpg")
            val encFile = File(tempDir, "photo.wysf")
            val decFile = File(tempDir, "restored_photo.jpg")
            srcFile.writeBytes(plainBytes)

            val encStats = CoupleCryptoEngine.encryptFileToStreamedFile(
                key32 = key32,
                blobSha256 = expectedSha,
                sourceFile = srcFile,
                destFile = encFile,
                chunkPlainBytes = 256 * 1024,
            )
            assertEquals(6, encStats.chunkCount)
            assertEquals(plainBytes.size.toLong(), encStats.plaintextBytes)
            assertEquals(expectedSha, encStats.plaintextSha256)
            assertTrue(encFile.isFile && encFile.length() > plainBytes.size)

            val decStats = CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                key32 = key32,
                blobSha256 = expectedSha,
                sourceFile = encFile,
                destFile = decFile,
                expectedPlainSha256 = expectedSha,
            )
            assertEquals(6, decStats.chunkCount)
            assertEquals(expectedSha, decStats.plaintextSha256)
            assertArrayEquals(plainBytes, decFile.readBytes())

            // Tamper check: flip 1 bit in chunk body -> must fail AEAD and leave zero partial output file
            val tamperedEncFile = File(tempDir, "tampered.wysf")
            val tamperedBytes = encFile.readBytes()
            tamperedBytes[tamperedBytes.size / 2] = (tamperedBytes[tamperedBytes.size / 2].toInt() xor 0x01).toByte()
            tamperedEncFile.writeBytes(tamperedBytes)
            val badOut = File(tempDir, "bad_out.jpg")
            try {
                CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                    key32 = key32,
                    blobSha256 = expectedSha,
                    sourceFile = tamperedEncFile,
                    destFile = badOut,
                    expectedPlainSha256 = expectedSha,
                )
                fail("Expected AEAD authentication failure on tampered streamed ciphertext")
            } catch (_: Exception) {
                // expected
            }
            assertFalse("Tampered streamed decrypt must never leave partial plaintext file", badOut.exists())

            // Truncation check: drop trailing chunk -> must fail totalChunks / EOF guard and leave zero output
            val truncatedEncFile = File(tempDir, "truncated.wysf")
            truncatedEncFile.writeBytes(tamperedBytes.copyOf(tamperedBytes.size - 4096))
            try {
                CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                    key32 = key32,
                    blobSha256 = expectedSha,
                    sourceFile = truncatedEncFile,
                    destFile = badOut,
                    expectedPlainSha256 = expectedSha,
                )
                fail("Expected truncation failure on incomplete streamed ciphertext")
            } catch (_: Exception) {
                // expected
            }
            assertFalse("Truncated streamed decrypt must never leave partial plaintext file", badOut.exists())
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun motionPhotoParserDetectsAndroid15HevcOemLivePhotoProtectsSpaceSaverAndNormalizesExif() {
        val tempDir = File(
            System.getProperty("java.io.tmpdir"),
            "withyou_m1_motion_b13_${System.nanoTime()}",
        )
        assertTrue(tempDir.mkdirs())
        try {
            // Build minimal valid HEVC MP4 container (ftyp majorBrand='hvc1' + moov + mdat)
            val ftyp = byteArrayOf(
                0x00, 0x00, 0x00, 0x14, // size=20
                'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte(),
                'h'.code.toByte(), 'v'.code.toByte(), 'c'.code.toByte(), '1'.code.toByte(),
                0x00, 0x00, 0x00, 0x00,
                'h'.code.toByte(), 'e'.code.toByte(), 'v'.code.toByte(), '1'.code.toByte(),
            )
            val moov = byteArrayOf(
                0x00, 0x00, 0x00, 0x10,
                'm'.code.toByte(), 'o'.code.toByte(), 'o'.code.toByte(), 'v'.code.toByte(),
                0, 0, 0, 0, 0, 0, 0, 0,
            )
            val mdat = byteArrayOf(
                0x00, 0x00, 0x00, 0x18,
                'm'.code.toByte(), 'd'.code.toByte(), 'a'.code.toByte(), 't'.code.toByte(),
                1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
            )
            val embeddedMp4 = ftyp + moov + mdat

            // Build minimal JPEG with Android 15 domestic OEM XMP V2 (Semantic="MotionPhotoVideo", Mime="video/hevc")
            val xmpXml = """
                <x:xmpmeta xmlns:x="adobe:ns:meta/">
                  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                    <rdf:Description xmlns:GCamera="http://ns.google.com/photos/1.0/camera/"
                      xmlns:Container="http://ns.google.com/photos/1.0/container/"
                      xmlns:Item="http://ns.google.com/photos/1.0/container/item/"
                      GCamera:MotionPhotoPresentationTimestampUs="1250000">
                      <Container:Directory>
                        <rdf:Seq>
                          <rdf:li rdf:parseType="Resource">
                            <Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary"/>
                          </rdf:li>
                          <rdf:li rdf:parseType="Resource">
                            <Container:Item Item:Mime="video/hevc" Item:Semantic="MotionPhotoVideo" Item:Length="${embeddedMp4.size}" Item:Padding="0"/>
                          </rdf:li>
                        </rdf:Seq>
                      </Container:Directory>
                    </rdf:Description>
                  </rdf:RDF>
                </x:xmpmeta>
            """.trimIndent()
            val xmpPayload = "http://ns.adobe.com/xap/1.0/\u0000".toByteArray(StandardCharsets.ISO_8859_1) +
                xmpXml.toByteArray(StandardCharsets.UTF_8)
            val app1Len = xmpPayload.size + 2
            val jpegHead = byteArrayOf(
                0xFF.toByte(), 0xD8.toByte(), // SOI
                0xFF.toByte(), 0xE1.toByte(), // APP1
                ((app1Len shr 8) and 0xFF).toByte(), (app1Len and 0xFF).toByte(),
            ) + xmpPayload + byteArrayOf(
                0xFF.toByte(), 0xDA.toByte(), 0x00, 0x04, 0x00, 0x00, // dummy SOS
                0xFF.toByte(), 0xD9.toByte(), // EOI
            )

            val livePhotoFile = File(tempDir, "hyperos_live.jpg")
            livePhotoFile.writeBytes(jpegHead + embeddedMp4)

            val candidates = MotionPhotoParser.findEmbeddedVideoCandidates(livePhotoFile)
            assertTrue("Must detect embedded HEVC (hvc1) MotionPhotoVideo range", candidates.isNotEmpty())
            assertEquals(jpegHead.size.toLong(), candidates.first().offset)
            assertEquals(embeddedMp4.size.toLong(), candidates.first().length)
            assertTrue(
                "Space-saver mode must skip re-encoding domestic Android 15 live photo",
                MotionPhotoParser.shouldSkipSpaceSaverTranscode(livePhotoFile),
            )

            // EXIF 8-orientation normalization check
            assertEquals(4000 to 3000, MotionPhotoParser.normalizeExifDimensions(4000, 3000, 1))
            assertEquals(4000 to 3000, MotionPhotoParser.normalizeExifDimensions(4000, 3000, 3))
            assertEquals(3000 to 4000, MotionPhotoParser.normalizeExifDimensions(4000, 3000, 5))
            assertEquals(3000 to 4000, MotionPhotoParser.normalizeExifDimensions(4000, 3000, 6))
            assertEquals(3000 to 4000, MotionPhotoParser.normalizeExifDimensions(4000, 3000, 7))
            assertEquals(3000 to 4000, MotionPhotoParser.normalizeExifDimensions(4000, 3000, 8))
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun backupArchiveEngineMergesUncompactedMemoryDeltaWalIntoArchivedMemoriesJson() {
        val tempDir = File(
            System.getProperty("java.io.tmpdir"),
            "withyou_m1_backup_delta_merge_${System.nanoTime()}",
        )
        assertTrue(tempDir.mkdirs())
        try {
            val baseJson = """{"schemaVersion":3,"hearts":{"p_old":1},"favoritePhotoIds":["p_old"],"whispers":{},"hasDiscoveredFlip":false}"""
            val deltaFile = File(tempDir, "memories_state.delta.ndjson")
            deltaFile.writeText(
                listOf(
                    """{"v":1,"ops":[{"op":"heart","p":"p_new","v":2},{"op":"fav","p":"p_new","v":true}]}""",
                    """{"v":1,"ops":[{"op":"fav","p":"p_old","v":false},{"op":"flip","v":true}]}""",
                ).joinToString("\n") + "\n",
                StandardCharsets.UTF_8,
            )
            val mergedBytes = BackupArchiveEngine.mergeMemoriesDeltaFileIntoBytes(
                baseBytes = baseJson.toByteArray(StandardCharsets.UTF_8),
                deltaFile = deltaFile,
            )
            assertNotNull(mergedBytes)
            val mergedText = String(mergedBytes!!, StandardCharsets.UTF_8)
            assertTrue("Merged JSON must keep p_old heart=1", mergedText.contains("\"p_old\":1"))
            assertTrue("Merged JSON must include WAL p_new heart=2", mergedText.contains("\"p_new\":2"))
            assertTrue("Merged JSON must include WAL favorite p_new", mergedText.contains("\"p_new\""))
            assertTrue("Merged JSON must reflect flip=true", mergedText.contains("\"hasDiscoveredFlip\":true"))
            assertFalse(
                "Merged JSON favoritePhotoIds must remove un-favorited p_old",
                mergedText.substringAfter("favoritePhotoIds").substringBefore("]").contains("p_old"),
            )
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun streamedSyncBlobEnforcesStagingSandboxMagicSizeAndAtomicRollback() {
        val tempDir = File(
            System.getProperty("java.io.tmpdir"),
            "withyou_r03_stream_sync_${System.nanoTime()}",
        )
        val stagingDir = File(tempDir, CoupleSyncChannelSpec.SYNC_ENCRYPTED_STAGING_DIR_NAME)
        val outsideDir = File(tempDir, "outside_private")
        val blobsDir = File(tempDir, "sync_blobs")
        assertTrue(stagingDir.mkdirs())
        assertTrue(outsideDir.mkdirs())
        assertTrue(blobsDir.mkdirs())
        try {
            val key32 = ByteArray(32) { (it + 19).toByte() }
            val blobSha = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

            // 1. Source sandbox validation: reject outside, traversal, vault, and accept inside stagingDir
            val outsideFile = File(outsideDir, "secret.enc").apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
            val vaultFile = File(stagingDir, "vault_media_leak.enc").apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
            val validStaged = File(stagingDir, "inbound_01.enc").apply { writeBytes(byteArrayOf(1, 2, 3, 4)) }
            try {
                CoupleSyncChannelSpec.resolveAuthorizedSyncStagingSourceFile(stagingDir, outsideFile.absolutePath)
                fail("Outside directory encryptedFilePath must be rejected")
            } catch (_: SecurityException) {
            }
            try {
                CoupleSyncChannelSpec.resolveAuthorizedSyncStagingSourceFile(
                    stagingDir,
                    File(stagingDir, "../outside_private/secret.enc").path,
                )
                fail("Traversal encryptedFilePath must be rejected")
            } catch (_: SecurityException) {
            }
            try {
                CoupleSyncChannelSpec.resolveAuthorizedSyncStagingSourceFile(stagingDir, vaultFile.absolutePath)
                fail("Vault-named encryptedFilePath must be rejected")
            } catch (_: SecurityException) {
            }
            assertEquals(
                validStaged.canonicalFile,
                CoupleSyncChannelSpec.resolveAuthorizedSyncStagingSourceFile(stagingDir, validStaged.absolutePath),
            )

            // 2. Valid streamed thumb (JPEG), voice (M4A ftyp), and multi-chunk original succeed
            val validJpeg = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xE0.toByte(), 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF.toByte(), 0xD9.toByte())
            val validVoice = byteArrayOf(0x00, 0x00, 0x00, 0x18, 'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte(), 'M'.code.toByte(), '4'.code.toByte(), 'A'.code.toByte(), ' '.code.toByte())
            val validOriginal = ByteArray(140 * 1024) { ((it * 31) and 0xFF).toByte() }

            val thumbPlainSrc = File(tempDir, "thumb_src.jpg").apply { writeBytes(validJpeg) }
            val thumbEnc = File(stagingDir, "thumb_stream.enc")
            val thumbStatsEnc = CoupleCryptoEngine.encryptFileToStreamedFile(key32, blobSha, thumbPlainSrc, thumbEnc, chunkPlainBytes = 64 * 1024)
            val thumbDest = File(blobsDir, "thumb.bin")
            val thumbDec = CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                key32 = key32,
                blobSha256 = blobSha,
                sourceFile = thumbEnc,
                destFile = thumbDest,
                expectedPlainSha256 = thumbStatsEnc.plaintextSha256,
                maxPlaintextBytes = CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong(),
                headerValidator = { hdr -> CoupleSyncChannelSpec.validateSyncBlobMagicHeader("thumb", hdr) },
            )
            assertArrayEquals(validJpeg, thumbDest.readBytes())
            assertEquals(validJpeg.size.toLong(), thumbDec.plaintextBytes)

            val voicePlainSrc = File(tempDir, "voice_src.m4a").apply { writeBytes(validVoice) }
            val voiceEnc = File(stagingDir, "voice_stream.enc")
            CoupleCryptoEngine.encryptFileToStreamedFile(key32, blobSha, voicePlainSrc, voiceEnc, chunkPlainBytes = 64 * 1024)
            val voiceDest = File(blobsDir, "voice.bin")
            CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                key32 = key32,
                blobSha256 = blobSha,
                sourceFile = voiceEnc,
                destFile = voiceDest,
                maxPlaintextBytes = CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong(),
                headerValidator = { hdr -> CoupleSyncChannelSpec.validateSyncBlobMagicHeader("voice", hdr) },
            )
            assertArrayEquals(validVoice, voiceDest.readBytes())

            val origPlainSrc = File(tempDir, "orig_src.bin").apply { writeBytes(validOriginal) }
            val origEnc = File(stagingDir, "orig_stream.enc")
            val origStatsEnc = CoupleCryptoEngine.encryptFileToStreamedFile(key32, blobSha, origPlainSrc, origEnc, chunkPlainBytes = 64 * 1024)
            val origDest = File(blobsDir, "orig.bin")
            val origDec = CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                key32 = key32,
                blobSha256 = blobSha,
                sourceFile = origEnc,
                destFile = origDest,
                expectedPlainSha256 = origStatsEnc.plaintextSha256,
                maxPlaintextBytes = CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong(),
                headerValidator = { hdr -> CoupleSyncChannelSpec.validateSyncBlobMagicHeader("original", hdr) },
            )
            assertEquals(3, origDec.chunkCount)
            assertArrayEquals(validOriginal, origDest.readBytes())

            // 3. Invalid thumb / invalid voice magic MUST reject, preserve pre-existing healthy target, and clean up tmp files
            val badPayload = "<html>not-an-image-or-audio</html>".toByteArray(StandardCharsets.UTF_8)
            val badPlainSrc = File(tempDir, "bad_src.txt").apply { writeBytes(badPayload) }
            val badEnc = File(stagingDir, "bad_stream.enc")
            CoupleCryptoEngine.encryptFileToStreamedFile(key32, blobSha, badPlainSrc, badEnc, chunkPlainBytes = 64 * 1024)

            try {
                CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                    key32 = key32,
                    blobSha256 = blobSha,
                    sourceFile = badEnc,
                    destFile = thumbDest,
                    maxPlaintextBytes = CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong(),
                    headerValidator = { hdr -> CoupleSyncChannelSpec.validateSyncBlobMagicHeader("thumb", hdr) },
                )
                fail("Invalid thumbnail magic in streamed file must be rejected")
            } catch (_: SecurityException) {
            }
            assertArrayEquals("Existing healthy thumb must remain untouched after magic rejection", validJpeg, thumbDest.readBytes())

            try {
                CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                    key32 = key32,
                    blobSha256 = blobSha,
                    sourceFile = badEnc,
                    destFile = voiceDest,
                    maxPlaintextBytes = CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong(),
                    headerValidator = { hdr -> CoupleSyncChannelSpec.validateSyncBlobMagicHeader("voice", hdr) },
                )
                fail("Invalid voice magic in streamed file must be rejected")
            } catch (_: SecurityException) {
            }
            assertArrayEquals("Existing healthy voice must remain untouched after magic rejection", validVoice, voiceDest.readBytes())

            // 4. Oversize streamed payload MUST reject, preserve healthy destination, and leave zero .dec.tmp files
            try {
                CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                    key32 = key32,
                    blobSha256 = blobSha,
                    sourceFile = origEnc,
                    destFile = origDest,
                    maxPlaintextBytes = 100 * 1024L,
                )
                fail("Oversize streamed payload must be rejected before publishing")
            } catch (_: IllegalArgumentException) {
            }
            assertArrayEquals("Existing healthy original must remain untouched after oversize rejection", validOriginal, origDest.readBytes())
            val leftoverTmps = blobsDir.listFiles()?.filter { it.name.contains(".dec.tmp.") || it.name.contains(".prev.tmp.") }.orEmpty()
            assertTrue("All temporary decrypt files must be cleaned up on failure, found=$leftoverTmps", leftoverTmps.isEmpty())
        } finally {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun staticDomesticOemJpegsAreNotSkippedBySpaceSaverWhileRealLivePhotosAreProtected() {
        val tempDir = File(
            System.getProperty("java.io.tmpdir"),
            "withyou_r04_motion_static_${System.nanoTime()}",
        )
        assertTrue(tempDir.mkdirs())
        try {
            fun buildStaticJpegWithApp1(app1PayloadText: String, includeThumbSoi: Boolean = false): ByteArray {
                val payload = app1PayloadText.toByteArray(StandardCharsets.UTF_8)
                val app1Len = payload.size + 2
                val thumbSegment = if (includeThumbSoi) {
                    // Simulated EXIF embedded thumbnail SOI inside APP1/tail
                    byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte(), 0xDB.toByte(), 0x00, 0x04, 0x01, 0x02, 0xFF.toByte(), 0xD9.toByte())
                } else {
                    ByteArray(0)
                }
                return byteArrayOf(
                    0xFF.toByte(), 0xD8.toByte(),
                    0xFF.toByte(), 0xE1.toByte(),
                    ((app1Len shr 8) and 0xFF).toByte(), (app1Len and 0xFF).toByte(),
                ) + payload + thumbSegment + byteArrayOf(
                    0xFF.toByte(), 0xDA.toByte(), 0x00, 0x04, 0x00, 0x00,
                    0xFF.toByte(), 0xD9.toByte(),
                )
            }

            // 1. Negative matrix: plain static JPEGs from Honor / vivo / Xiaomi / OPPO / Huawei / Meizu + EXIF thumbnail + UltraHDR GainMap + MotionPhoto="0"
            val staticCases = listOf(
                "honor_static.jpg" to buildStaticJpegWithApp1("Exif\u0000\u0000Make=HONOR;Model=Magic7 Pro;Software=MagicOS 9.0", includeThumbSoi = true),
                "vivo_static.jpg" to buildStaticJpegWithApp1("Exif\u0000\u0000Make=vivo;Model=X200 Pro;Software=OriginOS 5", includeThumbSoi = true),
                "xiaomi_static.jpg" to buildStaticJpegWithApp1("Exif\u0000\u0000Make=Xiaomi;Software=HyperOS 2.0;MiCamera"),
                "oppo_static.jpg" to buildStaticJpegWithApp1("Exif\u0000\u0000Make=OPPO;Software=ColorOS 15;Oplus;OpCamera"),
                "huawei_static.jpg" to buildStaticJpegWithApp1("Exif\u0000\u0000Make=HUAWEI;HwCamera"),
                "meizu_static.jpg" to buildStaticJpegWithApp1("Exif\u0000\u0000Make=Meizu;Software=Flyme 11"),
                "ultrahdr_gainmap_static.jpg" to buildStaticJpegWithApp1(
                    "http://ns.adobe.com/xap/1.0/\u0000<x:xmpmeta><rdf:RDF><rdf:Description GCamera:MotionPhoto=\"0\"><Container:Directory><rdf:Seq><rdf:li Container:Item:Semantic=\"Primary\" Container:Item:Mime=\"image/jpeg\"/><rdf:li Container:Item:Semantic=\"GainMap\" Container:Item:Mime=\"image/jpeg\" Container:Item:Length=\"1234\"/></rdf:Seq></Container:Directory></rdf:Description></rdf:RDF></x:xmpmeta>",
                ),
            )
            for ((name, bytes) in staticCases) {
                val f = File(tempDir, name).apply { writeBytes(bytes) }
                assertFalse(
                    "Static photo $name must NOT trigger hasMotionPhotoHint",
                    MotionPhotoParser.hasMotionPhotoHint(f),
                )
                assertFalse(
                    "Static photo $name must NOT skip space-saver transcode",
                    MotionPhotoParser.shouldSkipSpaceSaverTranscode(f),
                )
            }

            // 2. Positive matrix: genuine structured live photo metadata (XMP V2 MotionPhoto="1", OEM OplusLivePhoto / MiLivePhoto / MotionPhoto_Data / LIVE_123456)
            val positiveCases = listOf(
                "xmp_v2_live.jpg" to buildStaticJpegWithApp1(
                    "http://ns.adobe.com/xap/1.0/\u0000<x:xmpmeta><rdf:RDF><rdf:Description GCamera:MotionPhoto=\"1\" GCamera:MotionPhotoVersion=\"1\"/></rdf:RDF></x:xmpmeta>",
                ),
                "oplus_live_marker.jpg" to buildStaticJpegWithApp1("Exif\u0000\u0000OplusLivePhoto=1"),
                "mi_live_marker.jpg" to buildStaticJpegWithApp1("Exif\u0000\u0000MiLivePhoto:1"),
                "samsung_motion_data.jpg" to buildStaticJpegWithApp1("Exif\u0000\u0000MotionPhoto_Data"),
                "huawei_live_trailer.jpg" to buildStaticJpegWithApp1("Exif\u0000\u0000LIVE_20261210"),
            )
            for ((name, bytes) in positiveCases) {
                val f = File(tempDir, name).apply { writeBytes(bytes) }
                assertTrue(
                    "Real structured live photo $name MUST trigger hasMotionPhotoHint",
                    MotionPhotoParser.hasMotionPhotoHint(f),
                )
                assertTrue(
                    "Real structured live photo $name MUST skip space-saver transcode",
                    MotionPhotoParser.shouldSkipSpaceSaverTranscode(f),
                )
            }
        } finally {
            tempDir.deleteRecursively()
        }
    }
}
