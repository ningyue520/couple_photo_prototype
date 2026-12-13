package com.withyou.couple_photo_prototype

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * V12.0 M2 (`P-04` / `P-08`) Android 原生性能门禁 JUnit 测试套件：
 * - 校验 `DisplayRefreshModeSelector` 在 120Hz 高刷、时钟静态 30–60Hz 省电、90/120Hz 回退与分辨率隔离下的确定性选择；
 * - 校验 `ThumbPyramidSpec` 三级缩略图金字塔（120px `SCRUB` / 256px `MICRO` / 720px `PREVIEW`）命名、正则与暗室隔离兼容。
 */
class M2PerformanceGateTest {

    @Test
    fun displayRefreshModeSelectorPicksHighestForHighAndLowPowerForAmbient() {
        val candidates = listOf(
            RefreshModeCandidate(modeId = 1, physicalWidth = 1080, physicalHeight = 2400, refreshRate = 60f),
            RefreshModeCandidate(modeId = 2, physicalWidth = 1080, physicalHeight = 2400, refreshRate = 90f),
            RefreshModeCandidate(modeId = 3, physicalWidth = 1080, physicalHeight = 2400, refreshRate = 120f),
            RefreshModeCandidate(modeId = 4, physicalWidth = 1080, physicalHeight = 2400, refreshRate = 30f),
            // 不同分辨率的 144Hz 模式不得混选
            RefreshModeCandidate(modeId = 5, physicalWidth = 1440, physicalHeight = 3200, refreshRate = 144f),
        )

        val highMode = DisplayRefreshModeSelector.selectPreferredMode(
            candidates = candidates,
            currentWidth = 1080,
            currentHeight = 2400,
            preference = RefreshPreferenceMode.HIGH,
        )
        assertNotNull(highMode)
        assertEquals(3, highMode!!.modeId)
        assertEquals(120f, highMode.refreshRate, 0.01f)

        val ambientMode = DisplayRefreshModeSelector.selectPreferredMode(
            candidates = candidates,
            currentWidth = 1080,
            currentHeight = 2400,
            preference = RefreshPreferenceMode.AMBIENT_LOW_POWER,
        )
        assertNotNull(ambientMode)
        assertEquals(4, ambientMode!!.modeId)
        assertEquals(30f, ambientMode.refreshRate, 0.01f)
    }

    @Test
    fun displayRefreshModeSelectorFallsBackToLowestRateWhenOnly90And120Supported() {
        val candidates = listOf(
            RefreshModeCandidate(modeId = 10, physicalWidth = 1600, physicalHeight = 2560, refreshRate = 90f),
            RefreshModeCandidate(modeId = 11, physicalWidth = 1600, physicalHeight = 2560, refreshRate = 120f),
        )
        val ambientMode = DisplayRefreshModeSelector.selectPreferredMode(
            candidates = candidates,
            currentWidth = 1600,
            currentHeight = 2560,
            preference = RefreshPreferenceMode.AMBIENT_LOW_POWER,
        )
        assertNotNull(ambientMode)
        assertEquals(10, ambientMode!!.modeId)
        assertEquals(90f, ambientMode.refreshRate, 0.01f)

        val mismatchRes = DisplayRefreshModeSelector.selectPreferredMode(
            candidates = candidates,
            currentWidth = 720,
            currentHeight = 1280,
            preference = RefreshPreferenceMode.HIGH,
        )
        assertNull(mismatchRes)
    }

    @Test
    fun thumbPyramidSpecSupports120PxScrubTierAlongside256And720AndBlocksVault() {
        val sha = "a".repeat(64)
        assertEquals(ThumbPyramidSpec.ThumbTier.SCRUB, ThumbPyramidSpec.ThumbTier.fromWireName("scrub"))
        assertEquals(ThumbPyramidSpec.ThumbTier.SCRUB, ThumbPyramidSpec.ThumbTier.fromWireName("120"))

        val scrubName = ThumbPyramidSpec.thumbFileName(sha, ThumbPyramidSpec.ThumbTier.SCRUB)
        assertEquals("${sha}_120.webp", scrubName)
        assertEquals(sha, ThumbPyramidSpec.extractSha256FromFileName(scrubName))

        val orphans = ThumbPyramidSpec.findOrphanFiles(
            existingFiles = setOf("${sha}_120.webp", "${sha}_256.webp", "${sha}_720.webp"),
            referencedSha256s = emptySet(),
        )
        assertEquals(3, orphans.size)
        assertTrue(ThumbPyramidSpec.isForbiddenVaultSourcePath("/data/app/private_vault/img.jpg"))
    }
}
