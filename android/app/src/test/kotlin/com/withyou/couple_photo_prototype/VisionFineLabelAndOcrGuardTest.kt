package com.withyou.couple_photo_prototype

import com.withyou.couple_photo_prototype.VisionLabelMapper.RawLabel
import java.io.File
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class VisionFineLabelAndOcrGuardTest {
    @get:Rule val temp = TemporaryFolder()
    private val sha = "a".repeat(64)
    private val path = "/files/user_photos/1.jpg"

    @Test fun fineLabelsAndSynonyms() {
        val labels = """fireworks sunset sunrise beach wave cat dog cake coffee milk_tea sakura rose snow star
            moon neon candle campfire amusement_park camping train airplane bookstore museum wedding hot_spring
            strawberry hot_pot ice_cream bridge castle lantern rainbow sunflower tulip forest lake mountain
            balloon bicycle waterfall sand sea flower sky cloud pizza sushi""".trim().split(Regex("\\s+"))
        val expected = """烟花 晚霞 日出 海边 海浪 猫咪 修勾 蛋糕 咖啡 奶茶 樱花 花束 初雪 星空
            月亮 霓虹 烛光 篝火 摩天轮 露营 高铁 航班 书店 博物馆 婚礼 温泉
            草莓 火锅 冰淇淋 桥 城堡 灯笼 彩虹 向日葵 郁金香 森林 湖泊 山峰
            气球 自行车 瀑布 沙滩 大海 鲜花 天空 云朵 披萨 寿司""".trim().split(Regex("\\s+"))
        assertEquals(48, labels.size)
        assertEquals(labels.size, expected.size)
        val all = labels.map { RawLabel(it.replace('_', ' ').uppercase(), 0.8f) }
        all.forEachIndexed { i, raw ->
            assertTrue(raw.text, expected[i] in VisionLabelMapper.mapLabelsToFineKeywords(listOf(raw)))
        }
        assertEquals(64, VisionLabelMapper.mapLabelsToFineKeywords(all + all).size)
    }

    @Test fun clusterContractAndNoise() {
        val keys = listOf("couple", "scenery", "food", "night", "pet", "flower", "city", "travel")
        assertEquals(keys, VisionLabelMapper.ALL_CLUSTER_KEYS)
        val labels = "beach cake fireworks dog rose bridge snow".split(' ').map { RawLabel(it, 0.9f) }
        labels.forEachIndexed { i, raw ->
            assertEquals(listOf(keys[i + 1]), VisionLabelMapper.mapLabelsToClusterTags(listOf(raw), 0))
        }
        assertEquals(keys.take(4), VisionLabelMapper.mapLabelsToClusterTags(labels, 2))
        assertTrue(VisionLabelMapper.mapLabelsToFineKeywords(listOf(
            RawLabel("cat", Float.NaN), RawLabel("dog", 0.599f), RawLabel("catalog", 1f),
        )).isEmpty())
    }

    @Test fun privatePathsNeverReachLookupOrInference() {
        val root = temp.root
        val photos = temp.newFolder("user_photos")
        val allowed = File(photos, "one.jpg").apply { writeText("photo") }
        assertEquals(allowed.canonicalFile, OcrGuard.publicFile(root, allowed.path))
        val privateFile = File(temp.newFolder("private_vault"), "one.jpg").apply { writeText("secret") }
        assertNull(OcrGuard.publicFile(root, privateFile.path))
        assertNull(OcrGuard.publicFile(root, File(root, "other.jpg").apply { writeText("other") }.path))
        assertNull(OcrGuard.publicFile(root, File(photos, "missing.jpg").path))
        for (unsafe in listOf("/private_vault/x.jpg", "$path.wyv", "/p/../one.jpg", "/recycle_bin/one.jpg")) {
            assertFalse(OcrGuard.scan(unsafe, sha, { false }, { error("lookup") }, { error("read") }, { error("write") }))
        }
    }

    @Test fun decodingIsBoundedEvenForAlphaImages() {
        for ((w, h) in listOf(1281 to 700, 1280 to 1280, 4032 to 3024, 800 to 32000, 1280 to 720)) {
            val sample = OcrGuard.sampleSize(w, h)
            val width = (w + sample - 1) / sample
            val height = (h + sample - 1) / sample
            assertTrue(maxOf(width, height) <= 1280)
            assertTrue(width * height * 4 < 4000000)
        }
    }

    @Test fun pausesAndUnreadableFilesStayRetryable() {
        var writes = 0
        var reads = 0
        for (state in listOf("frozen", "lowBattery", "touch", "unreadable", "pausedInFlight")) {
            var paused = state in listOf("frozen", "lowBattery", "touch")
            val skipped = !OcrGuard.scan(path, sha, { paused }, { OcrEntry(false) }, {
                reads++
                paused = state == "pausedInFlight"
                if (state == "unreadable") null else "ticket"
            }, { writes++; true })
            assertTrue(state, skipped)
        }
        assertEquals(2, reads)
        assertEquals(0, writes)
    }

    @Test fun freezeBetweenChecksAndIoExceptionsNeverCommit() {
        val gate = StorageMaintenanceGate()
        val lease = requireNotNull(gate.enterExclusiveFreezeLease())
        try {
            assertFalse(OcrGuard.scan(path, sha, { false }, { gate.withSharedAccess { OcrEntry(false) } },
                { error("read") }, { error("write") }))
        } finally {
            gate.exitExclusiveFreeze(lease)
        }
        assertFalse(OcrGuard.scan(path, sha, { false }, { OcrEntry(false) },
            { throw java.io.IOException("temporarily unreadable") }, { error("write") }))
        assertFalse(OcrGuard.scan(path, sha, { false }, { OcrEntry(false) },
            { "text" }, { throw StorageFrozenException() }))
    }

    @Test fun cacheHitAndSuccessfulEmptyAreDistinctFromFailure() {
        var text: String? = null
        var reads = 0
        repeat(2) {
            assertTrue(OcrGuard.scan(path, sha, { false }, { OcrEntry(text != null) },
                { reads++; "!" }, { text = it; true }))
        }
        assertEquals("", text)
        assertEquals(1, reads)
        assertTrue(OcrGuard.scan(path, sha, { false }, { OcrEntry(false, "G1234") },
            { error("duplicate read") }, { it == "G1234" }))
        assertEquals("北京 G1234 Ticket 2026", OcrGuard.clean("! a 北京 G1234 Ticket 2026 ?"))
        assertEquals(4000, OcrGuard.clean("文".repeat(8000)).length)
    }

    @Test fun lazyCloseAfterFiveIdleSecondsAndRecheck() {
        val timers = mutableListOf<Pair<Long, () -> Unit>>()
        var opens = 0
        var closes = 0
        val client = IdleOcrClient({ opens++; AutoCloseable { closes++ } }) { ms, run -> timers.add(ms to run) }
        assertEquals(0, opens)
        client.run {}
        client.run {}
        assertEquals(listOf(5000L, 10000L, 5000L, 10000L), timers.map { it.first })
        timers.first().second()
        assertEquals(0, closes)
        timers[2].second()
        assertEquals(1, closes)
        timers[3].second()
        assertEquals(1, closes)
        assertEquals(1, opens)
    }

    @Test fun bundledOnlyAndReleaseGateContract() {
        val root = generateSequence(File(".").canonicalFile) { it.parentFile }
            .first { File(it, "android/app/build.gradle.kts").exists() }
        val gradle = File(root, "android/app/build.gradle.kts").readText()
        assertTrue(gradle.contains("com.google.mlkit:text-recognition-chinese:16.0.1"))
        assertFalse(gradle.contains("play-services-mlkit-text-recognition"))
        val manifest = File(root, "android/app/src/main/AndroidManifest.xml").readText()
        for (component in listOf("TransportBackendDiscovery", "JobInfoSchedulerService",
            "AlarmManagerSchedulerBroadcastReceiver", "com.google.mlkit.vision.DEPENDENCIES")) {
            assertTrue(Regex(Regex.escape(component) + "\"\\s+tools:node=\"remove\"").containsMatchIn(manifest))
        }
        val rules = File(root, "android/app/proguard-rules.pro").readText()
        val gate = File(root, "scripts/verify_v12_release.ps1").readText()
        for (name in listOf("TextRegistrar", "ChineseTextRecognizerOptions", "NativePipelineImpl")) {
            assertTrue(name in rules && name in gate)
        }
        assertTrue("len(found) == 17" in gate && "datatransport" in gate && "100000000" in gate)
    }
}
