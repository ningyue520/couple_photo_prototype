package com.withyou.couple_photo_prototype

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.file.Files
import java.util.concurrent.TimeUnit
import kotlin.math.sin

/**
 * V12.1 Stage 4 (`C-08`) 声纹拍立得离线振幅包络采样器 JUnit 门禁测试：
 * - 验证 `.wav` 真实 PCM 采样提取精确 36 段 `[0.12..1.0]` 包络且忠实反映强弱起伏；
 * - 验证 `.m4a` / `.aac` / `.ogg` 容器帧能量采样提取 36 段 `[0.12..1.0]` 包络；
 * - 验证 2,000 ms 超时硬守卫触发后立即中断并返回确定性降级包络；
 * - 验证损坏/空载荷音频确定性降级可复现；
 * - 验证暗室（`private_vault` / `vault_media` / `.wyvm`）、路径穿越 `../` 与子目录逃逸 100% 硬拦截。
 */
class StageFourVoiceWaveformTest {

    private fun withSandbox(block: (File) -> Unit) {
        val root = Files.createTempDirectory("c08-voice-waveform").toFile()
        try {
            File(root, "user_voice").mkdirs()
            File(root, "user_audio").mkdirs()
            block(root)
        } finally {
            root.deleteRecursively()
        }
    }

    private fun buildPcm16MonoWav(sampleCount: Int = 8_820): ByteArray {
        val pcm = ByteBuffer.allocate(sampleCount * 2).order(ByteOrder.LITTLE_ENDIAN)
        for (i in 0 until sampleCount) {
            val progress = i.toDouble() / sampleCount.toDouble()
            // 前半段轻声低语 (0.12)，后半段清晰高音量 (0.92)
            val gain = if (progress < 0.45) 0.12 else 0.92
            val wave = sin(2.0 * Math.PI * 440.0 * i / 22_050.0)
            val sample = (wave * gain * 32_000.0).toInt().coerceIn(-32_767, 32_767).toShort()
            pcm.putShort(sample)
        }
        val pcmBytes = pcm.array()
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        header.put("RIFF".toByteArray(Charsets.US_ASCII))
        header.putInt(36 + pcmBytes.size)
        header.put("WAVE".toByteArray(Charsets.US_ASCII))
        header.put("fmt ".toByteArray(Charsets.US_ASCII))
        header.putInt(16)
        header.putShort(1) // PCM
        header.putShort(1) // Mono
        header.putInt(22_050)
        header.putInt(22_050 * 2)
        header.putShort(2)
        header.putShort(16)
        header.put("data".toByteArray(Charsets.US_ASCII))
        header.putInt(pcmBytes.size)
        return header.array() + pcmBytes
    }

    private fun buildValidM4aWithDynamicMdat(): ByteArray {
        val out = ByteArrayOutputStream()
        // ftyp box (16 bytes)
        out.write(byteArrayOf(0, 0, 0, 16))
        out.write("ftypM4A ".toByteArray(Charsets.US_ASCII))
        out.write(byteArrayOf(0, 0, 0, 0))
        // mdat box with 36 * 256 bytes of varying frame activity
        val payload = ByteArray(36 * 256)
        for (seg in 0 until 36) {
            val intensity = if (seg in 12..26) 110 else 14
            for (j in 0 until 256) {
                val base = 128 + (if ((j and 1) == 0) intensity else -intensity)
                payload[seg * 256 + j] = ((base + (j * 7) % 19) and 0xFF).toByte()
            }
        }
        val mdatSize = 8 + payload.size
        val mdatHead = ByteBuffer.allocate(8).order(ByteOrder.BIG_ENDIAN)
            .putInt(mdatSize)
            .put("mdat".toByteArray(Charsets.US_ASCII))
            .array()
        out.write(mdatHead)
        out.write(payload)
        return out.toByteArray()
    }

    @Test
    fun extractsReal36BarEnvelopeFromWavWithDynamicContrast() = withSandbox { filesDir ->
        val wavFile = File(filesDir, "user_voice/vn_stage4_test01.wav")
        wavFile.writeBytes(buildPcm16MonoWav())

        val res = VoiceWaveformExtractor.extractFromAuthorizedDir(
            filesDir = filesDir,
            rawNameOrPath = "vn_stage4_test01.wav",
            barCount = 36,
        )
        assertNotNull(res)
        res!!
        assertEquals(36, res.bars.size)
        assertFalse("Real WAV PCM must not fall back", res.usedFallback)
        assertFalse(res.timedOut)
        assertTrue(res.bars.all { it.isFinite() && it in 0.12f..1.0f })

        val headAvg = res.bars.take(12).average()
        val tailAvg = res.bars.takeLast(14).average()
        assertTrue(
            "Loud tail ($tailAvg) must exceed quiet intro ($headAvg)",
            tailAvg > headAvg + 0.25,
        )

        // 同时覆盖 IEEE Float 32-bit WAV (audioFormat=3)
        val floatSamples = 4_410
        val floatPcm = ByteBuffer.allocate(floatSamples * 4).order(ByteOrder.LITTLE_ENDIAN)
        for (i in 0 until floatSamples) {
            val gain = if (i < floatSamples / 2) 0.10f else 0.90f
            val wave = sin(2.0 * Math.PI * 440.0 * i / 22_050.0).toFloat()
            floatPcm.putFloat(wave * gain)
        }
        val floatData = floatPcm.array()
        val floatHead = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
            .put("RIFF".toByteArray(Charsets.US_ASCII))
            .putInt(36 + floatData.size)
            .put("WAVE".toByteArray(Charsets.US_ASCII))
            .put("fmt ".toByteArray(Charsets.US_ASCII))
            .putInt(16)
            .putShort(3) // IEEE Float
            .putShort(1) // Mono
            .putInt(22_050)
            .putInt(22_050 * 4)
            .putShort(4)
            .putShort(32)
            .put("data".toByteArray(Charsets.US_ASCII))
            .putInt(floatData.size)
            .array()
        val floatWav = File(filesDir, "user_voice/vn_stage4_float32.wav")
        floatWav.writeBytes(floatHead + floatData)
        val floatRes = VoiceWaveformExtractor.extractFromAuthorizedDir(
            filesDir = filesDir,
            rawNameOrPath = floatWav.name,
            barCount = 36,
        )
        assertNotNull(floatRes)
        assertFalse(floatRes!!.usedFallback)
        assertEquals(36, floatRes.bars.size)
        assertTrue(floatRes.bars.takeLast(14).average() > floatRes.bars.take(12).average() + 0.25)
    }

    @Test
    fun extracts36BarsAcrossM4aAacAndOggContainers() = withSandbox { filesDir ->
        val m4a = File(filesDir, "user_voice/vn_sample_m4a_0001.m4a")
        m4a.writeBytes(buildValidM4aWithDynamicMdat())

        val aacPayload = ByteArray(4096) { idx ->
            if (idx == 0) 0xFF.toByte()
            else if (idx == 1) 0xF1.toByte()
            else ((idx * 37 + (idx / 128) * 19) and 0xFE).coerceAtLeast(1).toByte()
        }
        val aac = File(filesDir, "user_voice/vn_sample_aac_0002.aac")
        aac.writeBytes(aacPayload)

        val oggPayload = "OggS".toByteArray(Charsets.US_ASCII) + ByteArray(4096) { idx ->
            ((idx * 53 + (idx / 96) * 29) and 0xFE).coerceAtLeast(1).toByte()
        }
        val ogg = File(filesDir, "user_audio/bg_sample_ogg_0003.ogg")
        ogg.writeBytes(oggPayload)

        for (name in listOf(m4a.name, aac.name, ogg.name)) {
            val extracted = VoiceWaveformExtractor.extractFromAuthorizedDir(
                filesDir = filesDir,
                rawNameOrPath = name,
                barCount = 36,
            )
            assertNotNull("Expected extraction result for $name", extracted)
            assertEquals(36, extracted!!.bars.size)
            assertTrue(
                "Bars out of [0.12..1.0] for $name: ${extracted.bars}",
                extracted.bars.all { it.isFinite() && it in 0.12f..1.0f },
            )
        }
    }

    @Test
    fun enforcesTwoSecondTimeoutAndReturnsDeterministicEnvelope() = withSandbox { filesDir ->
        val wavFile = File(filesDir, "user_voice/vn_timeout_guard01.wav")
        wavFile.writeBytes(buildPcm16MonoWav())

        var clockNanos = 1_000_000L
        val stepNanos = TimeUnit.MILLISECONDS.toNanos(350L)
        val timedOutRes = VoiceWaveformExtractor.extractFromAuthorizedDir(
            filesDir = filesDir,
            rawNameOrPath = wavFile.name,
            barCount = 36,
            timeoutMs = 2_000L,
            nanoClock = {
                val now = clockNanos
                clockNanos += stepNanos
                now
            },
        )
        assertNotNull(timedOutRes)
        timedOutRes!!
        assertTrue("Expected timeout guard to trigger", timedOutRes.timedOut)
        assertTrue("Expected deterministic fallback on timeout", timedOutRes.usedFallback)
        assertEquals(36, timedOutRes.bars.size)
        assertTrue(timedOutRes.bars.all { it in 0.12f..1.0f })

        // 损坏文件二次提取必须返回逐位一致的确定性包络
        val corrupted = File(filesDir, "user_voice/vn_corrupted_audio1.m4a")
        corrupted.writeBytes("not-an-iso-bmff-container".toByteArray())
        val first = VoiceWaveformExtractor.extractFromFile(corrupted, barCount = 36)
        val second = VoiceWaveformExtractor.extractFromFile(corrupted, barCount = 36)
        assertTrue(first.usedFallback)
        assertEquals(first.bars, second.bars)
    }

    @Test
    fun blocksVaultPathsTraversalAndNestedDirectories() = withSandbox { filesDir ->
        val validBytes = buildValidM4aWithDynamicMdat()
        val vaultDir = File(filesDir, "private_vault").apply { mkdirs() }
        val vaultFile = File(vaultDir, "vn_secret_vault01.m4a").apply { writeBytes(validBytes) }
        val wyvmFile = File(filesDir, "user_voice/vn_secret_item01.wyvm").apply { writeBytes(validBytes) }
        val nestedDir = File(filesDir, "user_voice/nested").apply { mkdirs() }
        val nestedFile = File(nestedDir, "vn_nested_voice01.m4a").apply { writeBytes(validBytes) }

        val forbiddenInputs = listOf(
            "../private_vault/vn_secret_vault01.m4a",
            "../../etc/passwd",
            vaultFile.absolutePath,
            wyvmFile.absolutePath,
            "vn_secret_item01.wyvm",
            nestedFile.absolutePath,
            "nested/vn_nested_voice01.m4a",
            "/vault_voice_tmp/vn_temp_12345678.m4a",
        )
        for (bad in forbiddenInputs) {
            assertNull(
                "Must reject unauthorized voice path: $bad",
                VoiceWaveformExtractor.resolveAuthorizedVoiceFile(filesDir, bad),
            )
            assertNull(
                "extractFromAuthorizedDir must reject: $bad",
                VoiceWaveformExtractor.extractFromAuthorizedDir(filesDir, bad),
            )
        }
    }
}
