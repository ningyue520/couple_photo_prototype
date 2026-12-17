package com.withyou.couple_photo_prototype

import java.io.File
import java.io.RandomAccessFile
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class StageOneStreamTest {
    @Test fun proofEnvelopeReconstructsAadAndRejectsTampering() {
        val key = ByteArray(32).also { java.security.SecureRandom().nextBytes(it) }
        val aad = CoupleSyncChannelSpec.buildExtendedEnvelopeAadBytes("space", 1, "member", "phone", "proof_test", 123L)
        val plain = """{"kind":"blob_has_query","queryId":"challenge","session":"handshake","items":[]}"""
        val blob = CoupleCryptoEngine.encryptEnvelope(key, plain.toByteArray(), aad)
        val offset = CoupleCryptoEngine.ENVELOPE_HEADER_BYTES
        val end = blob.size - CoupleCryptoEngine.GCM_TAG_BYTES
        val envelope = mapOf(
            "spaceId" to "space", "senderMemberId" to "member", "senderDeviceId" to "phone",
            "envelopeId" to "proof_test", "sentAtMs" to 123L, "keyVersion" to 1,
            "nonceB64" to CoupleCryptoEngine.encodeBase64(blob.copyOfRange(1, offset)),
            "ciphertextB64" to CoupleCryptoEngine.encodeBase64(blob.copyOfRange(offset, end)),
            "authTagB64" to CoupleCryptoEngine.encodeBase64(blob.copyOfRange(end, blob.size)),
        )
        fun open(fields: Map<String, Any>) = CoupleSyncChannelSpec.verifyAndDecryptStructuredEnvelope("space", fields, key)
        assertEquals(plain, open(envelope))
        for (field in listOf("envelopeId", "senderDeviceId", "authTagB64", "ciphertextB64")) {
            assertTrue(runCatching { open(envelope + (field to "AAAAAAAAAAAAAAAAAAAAAA==")) }.isFailure)
        }
        assertTrue(runCatching { open(mapOf("opsJson" to plain)) }.isFailure)
    }

    @Test fun motionProofPinsDigestAndVersionThroughPublicationLock() {
        val hash = "a".repeat(64)
        val space = "test_space"
        val scope = CoupleCryptoEngine.sha256Hex(space.toByteArray())
        val video = File(folder.root, "sync_blobs/$scope/motion/$hash.motion.mp4")
        video.parentFile!!.mkdirs()
        val bytes = byteArrayOf(0, 0, 0, 16) + "ftypmp42".toByteArray() + ByteArray(256)
        video.writeBytes(bytes)
        val version = requireNotNull(motionVersion(video, motionDigest(video)))
        val stamp = video.lastModified()
        fun trim() = SyncBlobCacheEvictor.trim(
            files = folder.root, space = space, allowedOriginals = emptySet(), allowedMotions = setOf(hash),
            limit = 1L, migrationProvider = { emptySet() }, lock = { this }, deleteLock = Any(),
            verifyMotion = { _, target -> matchesMotionVersion(target, version) }, current = { true },
        )
        video.writeBytes(bytes.clone().apply { this[lastIndex] = 1 })
        assertTrue(video.setLastModified(stamp))
        assertTrue(trim().isEmpty())
        assertTrue(video.exists())
        video.writeBytes(bytes)
        assertTrue(video.setLastModified(stamp + 5000))
        assertTrue(trim().isEmpty())
        assertTrue(video.setLastModified(stamp))
        assertEquals(listOf(video.path), trim())
        assertFalse(matchesMotionVersion(video, version))
    }

    @get:Rule val folder = TemporaryFolder()
    private val key = ByteArray(32) { it.toByte() }

    @Test fun fullMotionResumeAndTamperedTag() {
        val original = folder.newFile("source.mp4")
        RandomAccessFile(original, "rw").use {
            it.writeInt(16)
            it.writeBytes("ftypisom0000")
            it.setLength(32L * 1024 * 1024)
        }
        val hash = motionDigest(original)
        val cipher = File(folder.root, "encrypted")
        CoupleCryptoEngine.encryptFileToStreamedFile(key, hash, original, cipher, 65536)
        val staging = folder.newFolder("sync_staging")
        val target = File(folder.root, "result.mp4")
        val id = "${"a".repeat(64)}_${hash}_motion"
        val total = cipher.length().toInt()
        val width = 1024 * 1024
        fun commit() {
            val digest = motionDigest(cipher)
            var pool = SyncStagingPool(staging)
            cipher.inputStream().use { stream ->
                for (i in 0..(total - 1) / width) {
                    if (i == 9) {
                        pool = SyncStagingPool(staging)
                        assertEquals(9 * width, pool.process(id, total, width, digest)["bytes"])
                        assertFalse(target.exists())
                    }
                    val chunk = stream.readNBytes(minOf(width, total - i * width))
                    pool.process(id, total, width, digest, i, chunk)
                }
            }
            val start = System.nanoTime()
            val result = pool.process(id, total, width, digest, finish = true) { file ->
                val handoff = System.nanoTime()
                val written = decryptStagedMedia(file, target, key, hash, "motion", digest) { true }
                println("N12 bytes=$written handoffMs=${(handoff-start)/1e6} decryptAndPublishMs=${(System.nanoTime()-handoff)/1e6}")
                mapOf("bytes" to written)
            }
            assertEquals(original.length(), result["bytes"])
            assertFalse(result.values.any { it is ByteArray })
        }
        commit()
        assertEquals(hash, motionDigest(target))
        assertTrue(target.delete())
        RandomAccessFile(cipher, "rw").use {
            it.seek(total - 1L)
            val last = it.read()
            it.seek(total - 1L)
            it.write(last xor 1)
        }
        assertTrue(runCatching { commit() }.isFailure)
        assertFalse(target.exists())
        assertTrue(staging.listFiles()!!.isEmpty())
        assertFalse(folder.root.listFiles()!!.any { it.extension == "tmp" })
    }

    @Test fun bitmapOriginalRequiresConsistentPixelsAndNeverRelaxesThumbnailChecks() {
        val bmp = java.nio.ByteBuffer.allocate(58).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            .put(0x42).put(0x4d).putInt(58).putInt(0).putInt(54)
            .putInt(40).putInt(1).putInt(1).putShort(1).putShort(24)
            .putInt(0).putInt(4).putInt(0).putInt(0).putInt(0).putInt(0)
            .putInt(0xff0000).array()
        val cipher = folder.newFile("bmp.enc")
        val target = File(folder.root, "bitmap.bin")
        fun commit(bytes: ByteArray, tier: String = "original") {
            val hash = CoupleCryptoEngine.sha256Hex(bytes)
            cipher.writeBytes(CoupleCryptoEngine.encryptChunk(key, hash, 0, bytes))
            decryptStagedMedia(cipher, target, key, hash, tier, motionDigest(cipher)) { true }
        }
        assertTrue(runCatching { commit(bmp, "thumb") }.isFailure)
        for (offset in listOf(2, 10, 14, 18, 22, 26, 28, 30, 34)) {
            val bad = bmp.clone()
            bad[offset] = 99
            assertTrue("offset $offset", runCatching { commit(bad) }.isFailure)
        }
        assertFalse(target.exists())
        commit(bmp)
        assertArrayEquals(bmp, target.readBytes())
    }

    @Test fun motionPublicationSerializesWithOriginalEviction() {
        val hash = "a".repeat(64)
        val dir = folder.newFolder("sync_blobs", "original")
        val photo = File(dir, "$hash.bin").apply { writeBytes(ByteArray(64)) }
        val locks = java.util.concurrent.ConcurrentHashMap<String, Any>()
        fun lock(name: String) = locks.computeIfAbsent(name) { Any() }
        val ready = java.util.concurrent.CountDownLatch(1)
        val worker = java.util.concurrent.Executors.newSingleThreadExecutor()
        try {
            val trim = withMediaPublicationLock("video", photo, ::lock) {
                assertTrue(Thread.holdsLock(lock("original_$hash")))
                val queued = worker.submit<List<String>> {
                    SyncBlobCacheEvictor.trim(folder.root, "test_space", setOf(hash), 1, emptySet(), {
                        if (it == "original_$hash") ready.countDown()
                        lock(it)
                    }) { true }
                }
                assertTrue(ready.await(5, java.util.concurrent.TimeUnit.SECONDS))
                assertTrue(photo.isFile)
                assertFalse(queued.isDone)
                queued
            }
            assertEquals(listOf(photo.path), trim!!.get(5, java.util.concurrent.TimeUnit.SECONDS))
            assertNull(withMediaPublicationLock("video", photo, ::lock) { fail("published after eviction") })
        } finally {
            worker.shutdownNow()
        }
    }

    @Test fun validTagDoesNotAllowVideoInOriginalTier() {
        val bytes = java.nio.ByteBuffer.allocate(16).putInt(16).put("ftypisom0000".toByteArray()).array()
        val hash = CoupleCryptoEngine.sha256Hex(bytes)
        val cipher = folder.newFile("encrypted")
        cipher.writeBytes(CoupleCryptoEngine.encryptChunk(key, hash, 0, bytes))
        val target = File(folder.root, "photo.bin")
        assertTrue(runCatching {
            decryptStagedMedia(cipher, target, key, hash, "original", motionDigest(cipher)) { true }
        }.isFailure)
        assertFalse(target.exists())
        assertEquals(1, folder.root.listFiles()!!.size)
    }

    @Test fun singleEnvelopeAndFailedPublicationPreservePreviousFile() {
        val plain = ByteArray(1024 * 1024 + 7)
        byteArrayOf(-1, -40, -1, -32).copyInto(plain)
        val hash = CoupleCryptoEngine.sha256Hex(plain)
        val source = folder.newFile("cipher")
        source.writeBytes(CoupleCryptoEngine.encryptChunk(key, hash, 0, plain))
        val target = File(folder.root, "photo.bin")
        val digest = motionDigest(source)
        decryptStagedMedia(source, target, key, hash, "original", digest) { true }
        assertEquals(hash, motionDigest(target))
        target.writeText("old")
        var checks = 0
        assertTrue(runCatching {
            decryptStagedMedia(source, target, key, hash, "original", digest) { ++checks == 1 }
        }.isFailure)
        assertTrue(runCatching {
            decryptStagedMedia(source, target, key, hash, "motion", digest) { true }
        }.isFailure)
        assertTrue(runCatching {
            decryptStagedMedia(source, target, key, hash, "original", "0".repeat(64)) { true }
        }.isFailure)
        assertEquals("old", target.readText())
        assertEquals(2, folder.root.listFiles()!!.size)
    }

    @Test fun largePartialFramePreservesOldFileOnRevocationInterruptionAndDigestFailure() {
        val original = folder.newFile("partial.mp4")
        RandomAccessFile(original, "rw").use {
            it.writeInt(16)
            it.writeBytes("ftypisom0000")
            it.setLength(5L * 1024 * 1024 + 137)
            it.seek(it.length() - 1)
            it.write(71)
        }
        val hash = motionDigest(original)
        val source = folder.newFile("partial.enc")
        CoupleCryptoEngine.encryptFileToStreamedFile(key, hash, original, source, 65536)
        val cipherSha = motionDigest(source)
        val target = folder.newFile("previous.mp4")
        target.writeText("previous")
        for (failure in listOf("revoked", "digest", "interrupted")) {
            var calls = 0
            try {
                val attempt = runCatching {
                    decryptStagedMedia(source, target, key, hash, "motion",
                        if (failure == "digest") "0".repeat(64) else cipherSha) {
                        if (++calls == 2 && failure == "interrupted") Thread.currentThread().interrupt()
                        calls == 1 || failure != "revoked"
                    }
                }
                assertTrue(failure, attempt.isFailure)
            } finally {
                Thread.interrupted()
            }
            assertEquals("previous", target.readText())
            assertFalse(folder.root.listFiles()!!.any { it.extension == "tmp" })
        }
        val fresh = File(folder.root, "new-publication.mp4")
        var checks = 0
        try {
            val attempt = runCatching {
                decryptStagedMedia(source, fresh, key, hash, "motion", cipherSha) {
                    if (++checks == 2) Thread.currentThread().interrupt()
                    true
                }
            }
            assertTrue(attempt.isFailure)
        } finally {
            Thread.interrupted()
        }
        assertFalse(fresh.exists())
        assertEquals(original.length(), decryptStagedMedia(source, fresh, key, hash, "motion", cipherSha) { true })
        assertEquals(hash, motionDigest(fresh))
        for (size in listOf(128 * 1024, 256 * 1024, 512 * 1024)) {
            val other = File(folder.root, "frame-$size.enc")
            CoupleCryptoEngine.encryptFileToStreamedFile(key, hash, original, other, size)
            val sha = motionDigest(other)
            for (yieldIo in listOf(false, true)) {
                val output = File(folder.root, "frame-$size-$yieldIo.mp4")
                assertEquals(original.length(), decryptStagedMedia(
                    other, output, key, hash, "motion", sha, yieldIo = yieldIo,
                ) { true })
                assertEquals(hash, motionDigest(output))
            }
        }
        assertEquals("previous", target.readText())
    }
    @Test fun streamed32MiBAnd8MiBHeapAndBreakdown() {
        fun buildStreamedSample(name: String, sizeBytes: Long): Triple<File, File, String> {
            val orig = folder.newFile(name)
            RandomAccessFile(orig, "rw").use {
                it.writeInt(16)
                it.writeBytes("ftypisom0000")
                it.setLength(sizeBytes)
            }
            val hash = motionDigest(orig)
            val cipher = File(folder.root, "$name.enc")
            CoupleCryptoEngine.encryptFileToStreamedFile(key, hash, orig, cipher, 65536)
            return Triple(orig, cipher, hash)
        }

        val (_, cipher8, hash8) = buildStreamedSample("sample8.mp4", 8L * 1024 * 1024)
        val (_, cipher32, hash32) = buildStreamedSample("sample32.mp4", 32L * 1024 * 1024)
        val digest8 = motionDigest(cipher8)
        val digest32 = motionDigest(cipher32)

        // Verify wrong key throws AEADBadTagException on WYSF so legacy-key fallback triggers.
        val wrongKey = ByteArray(32) { (it xor 0x5A).toByte() }
        val authErr = runCatching {
            decryptStagedMedia(cipher8, File(folder.root, "wrong.mp4"), wrongKey, hash8, "motion", digest8) { true }
        }.exceptionOrNull()
        assertTrue("Expected AEADBadTagException, got $authErr", authErr is javax.crypto.AEADBadTagException)

        // Production-entry cold vs warm multi-round measurement (handoff + full decryptStagedMedia
        // with cipher SHA, per-frame AEAD, plain SHA, auth recheck, magic validation, fsync, rename).
        val stagingDir = folder.newFolder("prod_bench_staging")
        val id32 = "${"b".repeat(64)}_${hash32}_motion"
        val total32 = cipher32.length().toInt()
        val chunkWidth = 1024 * 1024
        val chunkParts = (total32 + chunkWidth - 1) / chunkWidth
        val partBytes = cipher32.readBytes()
        val idxBytes = java.io.ByteArrayOutputStream().apply {
            val sha = java.security.MessageDigest.getInstance("SHA-256")
            for (i in 0 until chunkParts) {
                val off = i * chunkWidth
                val len = minOf(chunkWidth, total32 - off)
                sha.reset()
                sha.update(partBytes, off, len)
                write(sha.digest())
            }
        }.toByteArray()

        data class ProdRound(
            val label: String,
            val handoffMs: Double,
            val totalMs: Double,
            val e2eMs: Double,
            val readMs: Double,
            val cShaMs: Double,
            val decryptMs: Double,
            val pShaMs: Double,
            val writeMs: Double,
            val valMs: Double,
            val fsyncMs: Double,
            val renameMs: Double,
        )

        fun runProductionRound(label: String): ProdRound {
            File(stagingDir, "$id32.part").writeBytes(partBytes)
            File(stagingDir, "$id32.idx").writeBytes(idxBytes)
            val target = File(folder.root, "prod_$label.mp4")
            target.delete()
            val pool = SyncStagingPool(stagingDir)
            val metrics = StagedDecryptMetrics()
            val tStart = System.nanoTime()
            var tHandoff = 0L
            val res = pool.process(id32, total32, chunkWidth, digest32, finish = true) { stagedFile ->
                tHandoff = System.nanoTime()
                val written = decryptStagedMedia(
                    stagedFile, target, key, hash32, "motion", digest32,
                    yieldIo = false, metrics = metrics,
                ) { true }
                mapOf("bytes" to written)
            }
            val tEnd = System.nanoTime()
            assertEquals(32L * 1024 * 1024, res["bytes"])
            assertTrue(target.isFile && target.length() == 32L * 1024 * 1024)
            target.delete()
            val r = ProdRound(
                label = label,
                handoffMs = (tHandoff - tStart) / 1e6,
                totalMs = metrics.totalNs / 1e6,
                e2eMs = (tEnd - tStart) / 1e6,
                readMs = metrics.readNs / 1e6,
                cShaMs = metrics.cipherShaNs / 1e6,
                decryptMs = metrics.decryptNs / 1e6,
                pShaMs = metrics.plainShaNs / 1e6,
                writeMs = metrics.writeNs / 1e6,
                valMs = metrics.validateNs / 1e6,
                fsyncMs = metrics.fsyncNs / 1e6,
                renameMs = metrics.renameNs / 1e6,
            )
            println(
                "N12_PROD_ROUND[%s] e2e=%.3fms handoff=%.3fms total=%.3fms read=%.3fms cSha=%.3fms decrypt=%.3fms pSha=%.3fms write=%.3fms val=%.3fms fsync=%.3fms rename=%.3fms".format(
                    r.label, r.e2eMs, r.handoffMs, r.totalMs, r.readMs, r.cShaMs,
                    r.decryptMs, r.pShaMs, r.writeMs, r.valMs, r.fsyncMs, r.renameMs,
                )
            )
            return r
        }

        val cold = runProductionRound("cold0")
        val warmRounds = (1..9).map { idx -> runProductionRound("warm$idx") }
        fun percentile(values: List<Double>, p: Double): Double {
            val sorted = values.sorted()
            val pos = kotlin.math.ceil(p * sorted.size).toInt().coerceIn(1, sorted.size) - 1
            return sorted[pos]
        }
        val warmTotals = warmRounds.map { it.totalMs }
        val warmE2e = warmRounds.map { it.e2eMs }
        println(
            "N12_PROD_SUMMARY cold_total=%.3fms cold_e2e=%.3fms warm_n=%d warm_total_min=%.3fms warm_total_p50=%.3fms warm_total_p95=%.3fms warm_total_max=%.3fms warm_e2e_min=%.3fms warm_e2e_p50=%.3fms warm_e2e_p95=%.3fms warm_e2e_max=%.3fms".format(
                cold.totalMs, cold.e2eMs, warmRounds.size,
                warmTotals.min(), percentile(warmTotals, 0.50), percentile(warmTotals, 0.95), warmTotals.max(),
                warmE2e.min(), percentile(warmE2e, 0.50), percentile(warmE2e, 0.95), warmE2e.max(),
            )
        )
        assertTrue(warmRounds.size == 9)

        // Heap peak delta measurement (MemoryPoolMXBean + Runtime sampler) for 8 MiB vs 32 MiB
        val mfClass = Class.forName("java.lang.management.ManagementFactory")
        val poolIface = Class.forName("java.lang.management.MemoryPoolMXBean")
        val usageClass = Class.forName("java.lang.management.MemoryUsage")
        val memTypeClass = Class.forName("java.lang.management.MemoryType")
        val heapType = memTypeClass.getField("HEAP").get(null)
        val getTypeMethod = poolIface.getMethod("getType")
        val getUsageMethod = poolIface.getMethod("getUsage")
        val getPeakUsageMethod = poolIface.getMethod("getPeakUsage")
        val resetPeakUsageMethod = poolIface.getMethod("resetPeakUsage")
        val getUsedMethod = usageClass.getMethod("getUsed")
        val allPools = mfClass.getMethod("getMemoryPoolMXBeans").invoke(null) as List<*>
        val heapPools = allPools.filter { pool -> pool != null && getTypeMethod.invoke(pool) == heapType }
        fun poolUsed(pool: Any, peak: Boolean): Long {
            val usage = (if (peak) getPeakUsageMethod else getUsageMethod).invoke(pool)
            return getUsedMethod.invoke(usage) as Long
        }
        fun measureDecryptHeapDelta(label: String, cipher: File, hash: String, digest: String): Pair<Long, Long> {
            val target = File(folder.root, "heap_$label.mp4")
            target.delete()
            System.gc()
            Thread.sleep(60)
            System.gc()
            Thread.sleep(40)
            val rt = Runtime.getRuntime()
            val rtBase = rt.totalMemory() - rt.freeMemory()
            var rtPeak = rtBase
            val baseUsed = heapPools.sumOf { poolUsed(it!!, peak = false) }
            heapPools.forEach { resetPeakUsageMethod.invoke(it!!) }
            val running = java.util.concurrent.atomic.AtomicBoolean(true)
            val sampler = Thread {
                while (running.get()) {
                    val cur = rt.totalMemory() - rt.freeMemory()
                    if (cur > rtPeak) rtPeak = cur
                    Thread.yield()
                }
            }.apply { isDaemon = true; start() }
            val t0 = System.nanoTime()
            val written = decryptStagedMedia(cipher, target, key, hash, "motion", digest) { true }
            val elapsedMs = (System.nanoTime() - t0) / 1e6
            running.set(false)
            sampler.join(200)
            val rtEnd = rt.totalMemory() - rt.freeMemory()
            if (rtEnd > rtPeak) rtPeak = rtEnd
            val peakUsed = heapPools.sumOf { poolUsed(it!!, peak = true) }
            val poolDelta = (peakUsed - baseUsed).coerceAtLeast(0L)
            val rtDelta = (rtPeak - rtBase).coerceAtLeast(0L)
            println("N12_HEAP[$label] bytes=$written elapsedMs=%.3f poolDeltaMiB=%.3f rtDeltaMiB=%.3f (base=%.2f peak=%.2f)".format(
                elapsedMs, poolDelta / (1024.0 * 1024.0), rtDelta / (1024.0 * 1024.0),
                baseUsed / (1024.0 * 1024.0), peakUsed / (1024.0 * 1024.0)
            ))
            target.delete()
            return poolDelta to rtDelta
        }
        measureDecryptHeapDelta("warmup8", cipher8, hash8, digest8)
        val (p8, r8) = measureDecryptHeapDelta("8MiB", cipher8, hash8, digest8)
        val (p32, r32) = measureDecryptHeapDelta("32MiB", cipher32, hash32, digest32)
        val poolDiff = (p32 - p8).coerceAtLeast(0L)
        val rtDiff = (r32 - r8).coerceAtLeast(0L)
        println("N12_HEAP_DIFF pool(32-8)=%.3fMiB rt(32-8)=%.3fMiB".format(
            poolDiff / (1024.0 * 1024.0), rtDiff / (1024.0 * 1024.0)
        ))
        assertTrue("32 MiB heap delta must be <= 12 MiB, got ${p32 / (1024.0 * 1024.0)} MiB", p32 <= 12L * 1024 * 1024)
        assertTrue("32 MiB - 8 MiB heap delta diff must be <= 4 MiB, got ${poolDiff / (1024.0 * 1024.0)} MiB", poolDiff <= 4L * 1024 * 1024)
    }

    @Test fun cleanupOrphanedIncomingTempsHandlesKillRestartAndConcurrentWrite() {
        val filesDir = folder.newFolder("app_files")
        val spaceHash = CoupleCryptoEngine.sha256Hex("r8_space".toByteArray())
        val origDir = File(filesDir, "sync_blobs/original").apply { mkdirs() }
        val thumbDir = File(filesDir, "sync_blobs/thumb").apply { mkdirs() }
        val motionDir = File(filesDir, "sync_blobs/$spaceHash/motion").apply { mkdirs() }
        val outsideDir = File(filesDir, "user_photos").apply { mkdirs() }

        // Simulate leftovers after SIGKILL (including unauthenticated legacy plaintext)
        val orphanOrig = File(origDir, "incoming-kill1.tmp").apply { writeText("partial-unauthenticated-plaintext") }
        val orphanThumb = File(thumbDir, "incoming-kill2.tmp").apply { writeText("partial-thumb") }
        val orphanMotion = File(motionDir, "incoming-kill3.tmp").apply { writeText("partial-motion") }
        val validOrig = File(origDir, "${"a".repeat(64)}.bin").apply { writeText("official-original") }
        val validMotion = File(motionDir, "${"a".repeat(64)}.motion.mp4").apply { writeText("official-motion") }
        val unrelatedTmp = File(outsideDir, "incoming-keep.tmp").apply { writeText("outside-sync-blobs") }

        val cleanedOnRestart = cleanupOrphanedIncomingTemps(filesDir)
        assertEquals(3, cleanedOnRestart)
        assertFalse(orphanOrig.exists())
        assertFalse(orphanThumb.exists())
        assertFalse(orphanMotion.exists())
        assertTrue(validOrig.exists())
        assertTrue(validMotion.exists())
        assertTrue(unrelatedTmp.exists())

        // Concurrent write test: active decryptStagedMedia must never have its temp deleted by cleanup
        val sample = folder.newFile("r8_concurrent_8m.mp4")
        RandomAccessFile(sample, "rw").use {
            it.writeInt(16)
            it.writeBytes("ftypisom0000")
            it.setLength(8L * 1024 * 1024)
        }
        val sampleHash = motionDigest(sample)
        val cipher = File(folder.root, "r8_concurrent_8m.enc")
        CoupleCryptoEngine.encryptFileToStreamedFile(key, sampleHash, sample, cipher, 65536)
        val cipherSha = motionDigest(cipher)
        val target = File(motionDir, "$sampleHash.motion.mp4")
        val concurrentOrphan = File(motionDir, "incoming-orphan-during-write.tmp").apply {
            writeText("stale-leftover")
        }

        val done = java.util.concurrent.atomic.AtomicBoolean(false)
        val writerError = java.util.concurrent.atomic.AtomicReference<Throwable?>(null)
        val writer = Thread {
            try {
                val written = decryptStagedMedia(cipher, target, key, sampleHash, "motion", cipherSha, yieldIo = true) { true }
                assertEquals(sample.length(), written)
            } catch (t: Throwable) {
                writerError.set(t)
            } finally {
                done.set(true)
            }
        }
        writer.start()
        var reclaimedDuringWrite = 0
        while (!done.get()) {
            reclaimedDuringWrite += cleanupOrphanedIncomingTemps(filesDir)
            Thread.yield()
        }
        writer.join(10_000)
        assertNull("Concurrent cleanup must not break active decryptStagedMedia", writerError.get())
        assertTrue("Target published cleanly", target.isFile && motionDigest(target) == sampleHash)
        assertFalse("Orphan tmp reclaimed during concurrent write", concurrentOrphan.exists())
        assertTrue("Reclaimed at least the orphan tmp", reclaimedDuringWrite >= 1)
        assertFalse(
            "No incoming-*.tmp leftovers after completion",
            motionDir.listFiles().orEmpty().any { it.name.startsWith("incoming-") && it.name.endsWith(".tmp") },
        )
    }
}
