package com.withyou.couple_photo_prototype

import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.charset.StandardCharsets
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * V12.5 5239 Google independent JVM regression tests for Android motion photo import
 * failure handling, companion integrity validation, exact-skip boundaries, and
 * partial-batch recovery. Directly exercises production classes without source slicing.
 */
class V125GoogleMotionImportJvmTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun writeUInt32BE(out: ByteArrayOutputStream, value: Int) {
        out.write((value ushr 24) and 0xFF)
        out.write((value ushr 16) and 0xFF)
        out.write((value ushr 8) and 0xFF)
        out.write(value and 0xFF)
    }

    private fun buildBox(type: String, payload: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        writeUInt32BE(out, 8 + payload.size)
        out.write(type.toByteArray(StandardCharsets.US_ASCII))
        out.write(payload)
        return out.toByteArray()
    }

    private fun buildSyntheticMp4(
        brand: String = "mp42",
        mdatPayload: ByteArray = ByteArray(128) { (it + 1).toByte() },
    ): ByteArray {
        val ftypPayload = ByteArrayOutputStream().apply {
            write(brand.toByteArray(StandardCharsets.US_ASCII))
            writeUInt32BE(this, 0)
            write("isom".toByteArray(StandardCharsets.US_ASCII))
            write("mp42".toByteArray(StandardCharsets.US_ASCII))
        }.toByteArray()
        return ByteArrayOutputStream().apply {
            write(buildBox("ftyp", ftypPayload))
            write(buildBox("moov", ByteArray(48) { 0x42 }))
            write(buildBox("mdat", mdatPayload))
        }.toByteArray()
    }

    private fun buildJpegWithOptionalXmp(xmpXml: String?): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(0xFF)
        out.write(0xD8)
        if (xmpXml != null) {
            val header = "http://ns.adobe.com/xap/1.0/\u0000".toByteArray(StandardCharsets.ISO_8859_1)
            val body = xmpXml.toByteArray(StandardCharsets.UTF_8)
            val segLen = 2 + header.size + body.size
            out.write(0xFF)
            out.write(0xE1)
            out.write((segLen ushr 8) and 0xFF)
            out.write(segLen and 0xFF)
            out.write(header)
            out.write(body)
        }
        out.write(0xFF)
        out.write(0xDA)
        out.write(0x00)
        out.write(0x08)
        out.write(byteArrayOf(0x01, 0x01, 0x00, 0x00, 0x3F, 0x00))
        out.write(ByteArray(40) { 0x55 })
        out.write(0xFF)
        out.write(0xD9)
        return out.toByteArray()
    }

    private fun buildLivePhotoBytes(mp4: ByteArray): ByteArray {
        val xmp = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
              <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                <rdf:Description GCamera:MotionPhoto="1" GCamera:MotionPhotoVersion="1">
                  <Container:Directory>
                    <rdf:Seq>
                      <rdf:li rdf:parseType="Resource">
                        <Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary"/>
                      </rdf:li>
                      <rdf:li rdf:parseType="Resource">
                        <Container:Item Item:Mime="video/mp4" Item:Semantic="MotionPhoto" Item:Length="${mp4.size}" Item:Padding="0"/>
                      </rdf:li>
                    </rdf:Seq>
                  </Container:Directory>
                </rdf:Description>
              </rdf:RDF>
            </x:xmpmeta>
        """.trimIndent()
        return buildJpegWithOptionalXmp(xmp) + mp4
    }

    @Test
    fun readyJournalRejectsMissingDirectoryEmptyAndTruncatedMotionCompanionsWhilePreservingOriginals() {
        val photosDir = tempFolder.newFolder("user_photos")
        val mp4 = buildSyntheticMp4(mdatPayload = ByteArray(144) { (it + 7).toByte() })
        val liveBytes = buildLivePhotoBytes(mp4)
        val stillBytes = buildJpegWithOptionalXmp(null)

        val liveFile = File(photosDir, "op_live.0.photo").apply { writeBytes(liveBytes) }
        val stillFile = File(photosDir, "op_live.1.photo").apply { writeBytes(stillBytes) }
        val companion = MotionPhotoParser.companionVideoFile(liveFile)
        val expectedLiveSha = MediaFingerprintMath.computeSha256(liveFile)
        val expectedStillSha = MediaFingerprintMath.computeSha256(stillFile)

        fun buildJournal(
            declaredPrimaryBytes: Long = liveBytes.size.toLong(),
            mediaType: String = MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO,
        ): Map<String, Any?> = mapOf(
            "operationId" to "op_live",
            "batchId" to "batch_live",
            "chunkIndex" to 0,
            "attemptId" to 0,
            "sourceIndices" to listOf(0, 1),
            "state" to "ready",
            "items" to listOf(
                mapOf(
                    "index" to 0,
                    "record" to mapOf(
                        "path" to liveFile.absolutePath,
                        "width" to 1080,
                        "height" to 1440,
                        "fileSizeBytes" to declaredPrimaryBytes,
                        "mediaType" to mediaType,
                        "motionVideoPath" to companion.absolutePath,
                        "motionDurationMs" to 1800,
                    ),
                ),
                mapOf(
                    "index" to 1,
                    "record" to mapOf(
                        "path" to stillFile.absolutePath,
                        "width" to 1080,
                        "height" to 1440,
                        "fileSizeBytes" to stillBytes.size.toLong(),
                        "mediaType" to MotionPhotoParser.MEDIA_TYPE_STILL,
                    ),
                ),
            ),
        )

        // 1) Missing companion -> withheld, never downgraded to still or marked success.
        val missingEval = evaluateReadyImportJournalMap(buildJournal())
        assertNull("Missing companion must withhold batch", missingEval.envelope)
        assertTrue(missingEval.hasUnavailableMedia)
        assertFalse(missingEval.isMalformed)

        // 2) Directory at companion path -> withheld.
        assertTrue(companion.mkdirs())
        val dirEval = evaluateReadyImportJournalMap(buildJournal())
        assertNull("Directory at companion path must withhold batch", dirEval.envelope)
        assertTrue(dirEval.hasUnavailableMedia)
        assertTrue(companion.delete())

        // 3) Zero-length empty companion file -> MUST NOT be counted as complete success!
        companion.writeBytes(byteArrayOf())
        val emptyEval = evaluateReadyImportJournalMap(buildJournal())
        assertNull("Zero-length companion must not succeed", emptyEval.envelope)
        assertTrue("Zero-length companion must flag unavailable media", emptyEval.hasUnavailableMedia)

        // 4) Truncated MP4 companion (missing tail bytes of mdat) -> MUST NOT succeed!
        companion.writeBytes(mp4.copyOf(mp4.size - 16))
        val truncatedMdatEval = evaluateReadyImportJournalMap(buildJournal())
        assertNull("Truncated mdat companion must not succeed", truncatedMdatEval.envelope)
        assertTrue(truncatedMdatEval.hasUnavailableMedia)

        // 5) Severely truncated companion (shorter than ftyp header, only 4 bytes) -> MUST NOT succeed!
        companion.writeBytes(mp4.copyOf(4))
        val tinyTruncatedEval = evaluateReadyImportJournalMap(buildJournal())
        assertNull("4-byte truncated companion must not succeed", tinyTruncatedEval.envelope)
        assertTrue(tinyTruncatedEval.hasUnavailableMedia)

        // 6) Companion with valid ftyp+moov but truncated mdat even when primary photo does not embed MP4
        val externalStillOnly = File(photosDir, "op_ext.0.photo").apply { writeBytes(stillBytes) }
        val extCompanion = MotionPhotoParser.companionVideoFile(externalStillOnly).apply {
            writeBytes(mp4.copyOf(mp4.size - 8))
        }
        val externalTruncatedJournal = mapOf<String, Any?>(
            "operationId" to "op_ext",
            "batchId" to "batch_ext",
            "state" to "ready",
            "items" to listOf(
                mapOf(
                    "index" to 0,
                    "record" to mapOf(
                        "path" to externalStillOnly.absolutePath,
                        "mediaType" to MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO,
                        "motionVideoPath" to extCompanion.absolutePath,
                    ),
                ),
            ),
        )
        val extTruncatedEval = evaluateReadyImportJournalMap(externalTruncatedJournal)
        assertNull("Standalone truncated MP4 companion must not succeed", extTruncatedEval.envelope)
        assertTrue(extTruncatedEval.hasUnavailableMedia)

        // 7) Declared motionVideoPath with empty mediaType must still enforce companion integrity.
        companion.writeBytes(byteArrayOf())
        val implicitCompanionEval = evaluateReadyImportJournalMap(buildJournal(mediaType = ""))
        assertNull("Empty companion declared via motionVideoPath must not succeed", implicitCompanionEval.envelope)
        assertTrue(implicitCompanionEval.hasUnavailableMedia)

        // 8) Truncated primary photo against declared fileSizeBytes must not succeed.
        companion.writeBytes(mp4)
        val truncatedPrimaryEval = evaluateReadyImportJournalMap(
            buildJournal(declaredPrimaryBytes = liveBytes.size.toLong() + 64L),
        )
        assertNull("Truncated primary photo must not succeed", truncatedPrimaryEval.envelope)
        assertTrue(truncatedPrimaryEval.hasUnavailableMedia)

        // 9) Restored complete companion passes cleanly, preserves both originals & exact hashes.
        val validEval = evaluateReadyImportJournalMap(buildJournal())
        assertNotNull("Valid full live + still batch must recover cleanly", validEval.envelope)
        assertEquals("success", validEval.envelope!!["status"])
        assertEquals(2, (validEval.envelope["items"] as List<*>).size)
        assertEquals(expectedLiveSha, MediaFingerprintMath.computeSha256(liveFile))
        assertEquals(expectedStillSha, MediaFingerprintMath.computeSha256(stillFile))
        assertArrayEquals(mp4, companion.readBytes())
    }

    @Test
    fun motionPhotoParserRejectsTruncatedPreexistingCompanionAndSelfHealsFromOriginal() {
        val dir = tempFolder.newFolder("self_heal")
        val mp4 = buildSyntheticMp4(mdatPayload = ByteArray(112) { (it + 3).toByte() })
        val liveBytes = buildLivePhotoBytes(mp4)
        val photoFile = File(dir, "op_heal.0.photo").apply { writeBytes(liveBytes) }
        val companion = MotionPhotoParser.companionVideoFile(photoFile)

        // Place a truncated MP4 at the target companion path while stub probe optimistically returns valid metadata.
        companion.writeBytes(mp4.copyOf(mp4.size - 20))
        val result = MotionPhotoParser.inspectAndExtract(
            photoFile = photoFile,
            videoProbe = { file ->
                // Even if a permissive probe did not fail, parser must not trust a structurally truncated MP4.
                if (file.isFile && file.length() > 0L) {
                    MotionPhotoParser.MotionVideoInfo(durationMs = 1900, hasAudio = true)
                } else {
                    null
                }
            },
        )
        assertEquals(MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO, result.mediaType)
        assertEquals(companion.absolutePath, result.motionVideoPath)
        assertArrayEquals("Truncated preexisting companion must be replaced with full MP4 bytes", mp4, companion.readBytes())
        assertArrayEquals("Original photo bytes must stay unmodified", liveBytes, photoFile.readBytes())
    }

    @Test
    fun stillAmbiguousAndCrossAlbumExactSkipBoundariesStayAccurate() {
        val dir = tempFolder.newFolder("boundaries")
        val photosDir = File(dir, "user_photos").apply { mkdirs() }
        val stillBytes = buildJpegWithOptionalXmp(null)
        val differentBytesSameName = buildJpegWithOptionalXmp("<x:xmpmeta><rdf:RDF><rdf:Description dc:title='other'/></rdf:RDF></x:xmpmeta>")
        val mp4 = buildSyntheticMp4(mdatPayload = ByteArray(96) { 0x2A })
        val liveBytes = buildLivePhotoBytes(mp4)

        // Ambiguous live shell: XMP declares MotionPhoto="1", but video tail was stripped.
        val strippedXmp = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
              <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                <rdf:Description GCamera:MotionPhoto="1" GCamera:MicroVideoOffset="4096"/>
              </rdf:RDF>
            </x:xmpmeta>
        """.trimIndent()
        val ambiguousFile = File(dir, "ambiguous.photo").apply { writeBytes(buildJpegWithOptionalXmp(strippedXmp)) }
        val ambiguousMeta = MotionPhotoParser.inspectAndExtract(
            photoFile = ambiguousFile,
            videoProbe = { MotionPhotoParser.MotionVideoInfo(durationMs = 1500, hasAudio = false) },
        )
        assertEquals(MotionPhotoParser.MEDIA_TYPE_STILL, ambiguousMeta.mediaType)
        assertNull(ambiguousMeta.motionVideoPath)
        assertFalse(MotionPhotoParser.companionVideoFile(ambiguousFile).exists())

        // Exact-skip matching: same-album identical bytes match; cross-album (empty candidates) and same-name different bytes never skip.
        val existingStill = File(photosDir, "same_name.photo").apply { writeBytes(stillBytes) }
        val existingHash = MediaFingerprintMath.computeSha256(existingStill)
        val otherStill = File(dir, "same_name.photo").apply { writeBytes(differentBytesSameName) }
        val otherHash = MediaFingerprintMath.computeSha256(otherStill)
        val albumACandidates = listOf(
            mapOf("photoId" to "p_album_a", "sha256" to existingHash, "path" to existingStill.absolutePath),
        )
        assertTrue(canExactSkipImport(isCapture = false, transcoded = false, mediaType = MotionPhotoParser.MEDIA_TYPE_STILL, animated = false))
        assertEquals("p_album_a", findExactImportMatch(photosDir, existingHash, albumACandidates))
        assertNull("Cross-album import supplies no candidates for target album", findExactImportMatch(photosDir, existingHash, emptyList<Any>()))
        assertNull("Same-name different bytes must never skip", findExactImportMatch(photosDir, otherHash, albumACandidates))

        // True live photo never qualifies for still exact-skip even if identical bytes were previously stored as still.
        val priorDegraded = File(photosDir, "degraded.photo").apply { writeBytes(liveBytes) }
        val liveHash = MediaFingerprintMath.computeSha256(priorDegraded)
        val liveCandidates = listOf(
            mapOf("photoId" to "p_degraded", "sha256" to liveHash, "path" to priorDegraded.absolutePath),
        )
        assertFalse(canExactSkipImport(isCapture = false, transcoded = false, mediaType = MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO, animated = false))
        assertNotNull(findExactImportMatch(photosDir, liveHash, liveCandidates))
    }

    @Test
    fun strictMotionExtractionReportsDiskFullRenameFailureAndDirectoryBlockerWithoutDegradingToStill() {
        val dir = tempFolder.newFolder("strict_extract")
        val mp4 = buildSyntheticMp4(mdatPayload = ByteArray(160) { (it + 9).toByte() })
        val liveBytes = buildLivePhotoBytes(mp4)
        val stillBytes = buildJpegWithOptionalXmp(null)

        val liveFile = File(dir, "strict_live.0.photo").apply { writeBytes(liveBytes) }
        val stillFile = File(dir, "strict_still.0.photo").apply { writeBytes(stillBytes) }
        val expectedLiveSha = MediaFingerprintMath.computeSha256(liveFile)

        // 1) Insufficient space -> throws MotionExtractionException(CODE_DISK_FULL), leaves no companion or temp.
        val lowSpaceTarget = File(dir, "low_space.motion.mp4")
        val lowSpaceTemp = File(dir, "low_space.motion.part")
        var lowSpaceEx: MotionPhotoParser.MotionExtractionException? = null
        try {
            MotionPhotoParser.inspectAndExtractStrict(
                photoFile = liveFile,
                targetVideoFile = lowSpaceTarget,
                tempVideoFile = lowSpaceTemp,
                usableSpaceProvider = { 1024L },
                videoProbe = { MotionPhotoParser.MotionVideoInfo(durationMs = 1800, hasAudio = true) },
            )
        } catch (e: MotionPhotoParser.MotionExtractionException) {
            lowSpaceEx = e
        }
        assertNotNull("Insufficient space must throw MotionExtractionException", lowSpaceEx)
        assertEquals(MotionPhotoParser.MotionExtractionException.CODE_DISK_FULL, lowSpaceEx!!.code)
        assertFalse(lowSpaceTarget.exists())
        assertFalse(lowSpaceTemp.exists())

        // 2) Rename failure during extraction -> throws CODE_IO_ERROR, cleans temp, never downgrades to still.
        val renameFailTarget = File(dir, "rename_fail.motion.mp4")
        val renameFailTemp = File(dir, "rename_fail.motion.part")
        var renameEx: MotionPhotoParser.MotionExtractionException? = null
        try {
            MotionPhotoParser.inspectAndExtractStrict(
                photoFile = liveFile,
                targetVideoFile = renameFailTarget,
                tempVideoFile = renameFailTemp,
                renameFile = { _, _ -> false },
                videoProbe = { MotionPhotoParser.MotionVideoInfo(durationMs = 1800, hasAudio = true) },
            )
        } catch (e: MotionPhotoParser.MotionExtractionException) {
            renameEx = e
        }
        assertNotNull("Extraction rename failure must throw MotionExtractionException", renameEx)
        assertEquals(MotionPhotoParser.MotionExtractionException.CODE_IO_ERROR, renameEx!!.code)
        assertFalse(renameFailTarget.exists())
        assertFalse(renameFailTemp.exists())

        // 3) Directory blocking targetVideoFile -> throws CODE_IO_ERROR and does NOT delete the directory.
        val dirBlockerTarget = File(dir, "dir_target.motion.mp4").apply { mkdirs() }
        val dirBlockerTemp = File(dir, "dir_target.motion.part")
        var dirTargetEx: MotionPhotoParser.MotionExtractionException? = null
        try {
            MotionPhotoParser.inspectAndExtractStrict(
                photoFile = liveFile,
                targetVideoFile = dirBlockerTarget,
                tempVideoFile = dirBlockerTemp,
                videoProbe = { MotionPhotoParser.MotionVideoInfo(durationMs = 1800, hasAudio = true) },
            )
        } catch (e: MotionPhotoParser.MotionExtractionException) {
            dirTargetEx = e
        }
        assertNotNull("Directory at companion target must throw MotionExtractionException", dirTargetEx)
        assertEquals(MotionPhotoParser.MotionExtractionException.CODE_IO_ERROR, dirTargetEx!!.code)
        assertTrue("Directory blocker must not be deleted as a file", dirBlockerTarget.isDirectory)
        assertFalse(dirBlockerTemp.exists())

        // 4) Directory blocking tempVideoFile -> throws CODE_IO_ERROR without degrading to still.
        val dirBlockerTemp2 = File(dir, "dir_temp.motion.part").apply { mkdirs() }
        val dirBlockerTarget2 = File(dir, "dir_temp.motion.mp4")
        var dirTempEx: MotionPhotoParser.MotionExtractionException? = null
        try {
            MotionPhotoParser.inspectAndExtractStrict(
                photoFile = liveFile,
                targetVideoFile = dirBlockerTarget2,
                tempVideoFile = dirBlockerTemp2,
                videoProbe = { MotionPhotoParser.MotionVideoInfo(durationMs = 1800, hasAudio = true) },
            )
        } catch (e: MotionPhotoParser.MotionExtractionException) {
            dirTempEx = e
        }
        assertNotNull("Directory at temp path must throw MotionExtractionException", dirTempEx)
        assertEquals(MotionPhotoParser.MotionExtractionException.CODE_IO_ERROR, dirTempEx!!.code)
        assertFalse(dirBlockerTarget2.exists())

        // 5) Plain still image MUST NOT fail even under strict mode and low usable space.
        val stillMeta = MotionPhotoParser.inspectAndExtractStrict(
            photoFile = stillFile,
            targetVideoFile = File(dir, "still_unused.motion.mp4"),
            tempVideoFile = File(dir, "still_unused.motion.part"),
            usableSpaceProvider = { 0L },
            videoProbe = { MotionPhotoParser.MotionVideoInfo(durationMs = 1800, hasAudio = true) },
        )
        assertEquals(MotionPhotoParser.MEDIA_TYPE_STILL, stillMeta.mediaType)
        assertNull(stillMeta.motionVideoPath)

        // 6) Unplayable videoProbe rejection still classifies cleanly as still without throwing I/O error.
        val probeRejectedTarget = File(dir, "probe_reject.motion.mp4")
        val probeRejectedTemp = File(dir, "probe_reject.motion.part")
        val probeRejectedMeta = MotionPhotoParser.inspectAndExtractStrict(
            photoFile = liveFile,
            targetVideoFile = probeRejectedTarget,
            tempVideoFile = probeRejectedTemp,
            videoProbe = { null },
        )
        assertEquals(MotionPhotoParser.MEDIA_TYPE_STILL, probeRejectedMeta.mediaType)
        assertNull(probeRejectedMeta.motionVideoPath)
        assertFalse(probeRejectedTarget.exists())
        assertFalse(probeRejectedTemp.exists())

        // Original photo bytes remain intact throughout every failure mode.
        assertEquals(expectedLiveSha, MediaFingerprintMath.computeSha256(liveFile))
    }

    @Test
    fun atomicCommitFallbackCopyDualFailureLowSpaceAndCollisionBehaveCleanly() {
        val stagingDir = tempFolder.newFolder("commit_staging")
        val photosDir = tempFolder.newFolder("commit_photos")
        val payload = buildSyntheticMp4(mdatPayload = ByteArray(200) { (it + 5).toByte() })
        val expectedSha = MediaFingerprintMath.computeSha256(
            File(stagingDir, "ref.bin").apply { writeBytes(payload) },
        )

        // 1) Direct rename fails, fallback copy + rename succeeds with exact bytes and no .commit.part left.
        val staged1 = File(stagingDir, "op1.0.motion.mp4").apply { writeBytes(payload) }
        val target1 = File(photosDir, "op1.0.motion.mp4")
        var directAttempts = 0
        commitStagedFileAtomically(
            staged = staged1,
            target = target1,
            photosDir = photosDir,
            renameOp = { src, dst ->
                if (!src.endsWith(".commit.part")) {
                    directAttempts++
                    throw java.io.IOException("EXDEV simulated")
                }
                assertTrue(File(src).renameTo(File(dst)))
            },
        )
        assertEquals(1, directAttempts)
        assertTrue(target1.isFile)
        assertEquals(expectedSha, MediaFingerprintMath.computeSha256(target1))
        assertFalse(staged1.exists())
        assertTrue(photosDir.listFiles().orEmpty().none { it.name.endsWith(".commit.part") })

        // 2) Both direct and fallback renames fail -> throws, target absent, .commit.part cleaned, staging kept.
        val staged2 = File(stagingDir, "op2.0.motion.mp4").apply { writeBytes(payload) }
        val target2 = File(photosDir, "op2.0.motion.mp4")
        var bothFailed = false
        try {
            commitStagedFileAtomically(
                staged = staged2,
                target = target2,
                photosDir = photosDir,
                renameOp = { _, _ -> throw java.io.IOException("Simulated rename failure") },
            )
        } catch (_: java.io.IOException) {
            bothFailed = true
        }
        assertTrue("Both rename failures must throw", bothFailed)
        assertFalse(target2.exists())
        assertTrue(staged2.isFile)
        assertTrue(photosDir.listFiles().orEmpty().none { it.name.endsWith(".commit.part") })

        // 3) Fallback copy low space -> throws CODE_DISK_FULL without leaving .commit.part.
        val staged3 = File(stagingDir, "op3.0.motion.mp4").apply { writeBytes(payload) }
        val target3 = File(photosDir, "op3.0.motion.mp4")
        var lowSpaceCommitEx: MotionPhotoParser.MotionExtractionException? = null
        try {
            commitStagedFileAtomically(
                staged = staged3,
                target = target3,
                photosDir = photosDir,
                usableSpaceProvider = { 64L },
                renameOp = { _, _ -> throw java.io.IOException("EXDEV simulated") },
            )
        } catch (e: MotionPhotoParser.MotionExtractionException) {
            lowSpaceCommitEx = e
        }
        assertNotNull(lowSpaceCommitEx)
        assertEquals(ErrorClassifier.CODE_DISK_FULL, lowSpaceCommitEx!!.code)
        assertFalse(target3.exists())
        assertTrue(photosDir.listFiles().orEmpty().none { it.name.endsWith(".commit.part") })

        // 4) Destination collision preserves existing file bytes completely untouched.
        val existingBytes = "existing-original-content".toByteArray(StandardCharsets.UTF_8)
        val collidingTarget = File(photosDir, "op4.0.motion.mp4").apply { writeBytes(existingBytes) }
        val staged4 = File(stagingDir, "op4.0.motion.mp4").apply { writeBytes(payload) }
        var collisionFailed = false
        try {
            commitStagedFileAtomically(
                staged = staged4,
                target = collidingTarget,
                photosDir = photosDir,
                renameOp = { src, dst -> assertTrue(File(src).renameTo(File(dst))) },
            )
        } catch (_: java.io.IOException) {
            collisionFailed = true
        }
        assertTrue("Destination collision must throw", collisionFailed)
        assertArrayEquals(existingBytes, collidingTarget.readBytes())
        assertTrue(photosDir.listFiles().orEmpty().none { it.name.endsWith(".commit.part") })
    }
}
