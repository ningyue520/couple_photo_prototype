package com.withyou.couple_photo_prototype

import java.io.File
import java.io.RandomAccessFile
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class StageOneStreamTest {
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

        fun breakdownOnce(label: String, cipher: File, hash: String, useJca: Boolean, doFsync: Boolean) {
            val outFile = File(folder.root, "prof_$label.tmp")
            outFile.delete()
            val t0 = System.nanoTime()
            var readNs = 0L
            var decryptNs = 0L
            var plainShaNs = 0L
            var writeNs = 0L
            val block = 64 * 1024
            val encrypted = ByteArray(block + 64)
            val plain = ByteArray(block + 64)
            val plainDigest = java.security.MessageDigest.getInstance("SHA-256")
            val cipherDigest = java.security.MessageDigest.getInstance("SHA-256")
            val keySpec = javax.crypto.spec.SecretKeySpec(key, "AES")
            val jcaCipher = if (useJca) javax.crypto.Cipher.getInstance("AES/GCM/NoPadding") else null
            java.io.FileOutputStream(outFile).use { fos ->
                val bos = java.io.BufferedOutputStream(fos, 256 * 1024)
                java.io.DataInputStream(java.io.BufferedInputStream(cipher.inputStream(), 256 * 1024)).use { input ->
                    val hdr = ByteArray(13)
                    input.readFully(hdr)
                    cipherDigest.update(hdr)
                    val bb = java.nio.ByteBuffer.wrap(hdr, 1, 12)
                    require(hdr[0].toInt() == 'W'.code && bb.int == 0x59534601)
                    val frames = bb.int
                    val iv = ByteArray(12)
                    val frameHdr = ByteArray(17)
                    repeat(frames) { index ->
                        val r0 = System.nanoTime()
                        input.readFully(frameHdr)
                        cipherDigest.update(frameHdr)
                        val length = java.nio.ByteBuffer.wrap(frameHdr).int
                        System.arraycopy(frameHdr, 5, iv, 0, 12)
                        val bodyLen = length - 13
                        input.readFully(encrypted, 0, bodyLen)
                        cipherDigest.update(encrypted, 0, bodyLen)
                        val r1 = System.nanoTime()
                        readNs += (r1 - r0)

                        val aad = CoupleCryptoEngine.buildChunkAad(hash, index, isFinal = index == frames - 1, totalChunks = frames)
                        val d0 = System.nanoTime()
                        val plainLen = if (useJca) {
                            jcaCipher!!.init(javax.crypto.Cipher.DECRYPT_MODE, keySpec, javax.crypto.spec.GCMParameterSpec(128, iv))
                            jcaCipher.updateAAD(aad)
                            jcaCipher.doFinal(encrypted, 0, bodyLen, plain, 0)
                        } else {
                            val gcm = org.bouncycastle.crypto.modes.GCMBlockCipher.newInstance(org.bouncycastle.crypto.engines.AESEngine.newInstance())
                            gcm.init(false, org.bouncycastle.crypto.params.AEADParameters(org.bouncycastle.crypto.params.KeyParameter(key), 128, iv, aad))
                            val n1 = gcm.processBytes(encrypted, 0, bodyLen, plain, 0)
                            n1 + gcm.doFinal(plain, n1)
                        }
                        val d1 = System.nanoTime()
                        decryptNs += (d1 - d0)

                        val s0 = System.nanoTime()
                        plainDigest.update(plain, 0, plainLen)
                        val s1 = System.nanoTime()
                        plainShaNs += (s1 - s0)

                        val w0 = System.nanoTime()
                        bos.write(plain, 0, plainLen)
                        val w1 = System.nanoTime()
                        writeNs += (w1 - w0)
                    }
                }
                bos.flush()
                val f0 = System.nanoTime()
                if (doFsync) fos.fd.sync()
                val f1 = System.nanoTime()
                println(
                    "N12_PROFILE[$label] total=%.3fms read+cSha=%.3fms decrypt=%.3fms pSha=%.3fms write=%.3fms fsync=%.3fms".format(
                        (f1 - t0) / 1e6, readNs / 1e6, decryptNs / 1e6, plainShaNs / 1e6, writeNs / 1e6, (f1 - f0) / 1e6,
                    )
                )
            }
            outFile.delete()
        }

        // Warmup + comparative breakdown (BC software vs JCA hardware, fsync vs no-fsync)
        breakdownOnce("32M_BC_warm0", cipher32, hash32, useJca = false, doFsync = true)
        breakdownOnce("32M_JCA_warm0", cipher32, hash32, useJca = true, doFsync = true)
        breakdownOnce("32M_BC_warm1", cipher32, hash32, useJca = false, doFsync = true)
        breakdownOnce("32M_JCA_warm1", cipher32, hash32, useJca = true, doFsync = true)
        breakdownOnce("32M_JCA_nofsync", cipher32, hash32, useJca = true, doFsync = false)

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
}
