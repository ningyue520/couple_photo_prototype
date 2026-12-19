package com.withyou.couple_photo_prototype

import android.content.Context
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.security.MessageDigest

/**
 * V12.4.0 终审补强 JVM 验收单测：
 * - B3-03: 6 组真实缩略图文件（活跃、回收站、两个共享别名、未计算摘要、孤儿）+ 预算驱逐与孤儿清理分离核验；
 * - B3-05: 反射目标类、Companion/INSTANCE 字段及精确方法签名核验；
 * - S07: 语音同名同内容幂等、同名异内容保护旧文件、超限与非法目录拒收；
 * - S11: IdleOcrClient 晚完成任务 inFlightTasks 防误关与 close 抛错后 10s 重试。
 */
class V124FinalAcceptanceJvmTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun digestNames(names: Collection<String>): String {
        val sorted = names.sorted().joinToString("|")
        return MessageDigest.getInstance("SHA-256")
            .digest(sorted.toByteArray())
            .joinToString("") { "%02x".format(it) }
    }

    @Test
    fun b3_03_thumbPyramidCachePrunesOnlyOrphansAcrossSixGroups() {
        val cacheDir = tempFolder.newFolder("thumb_pyramid_b3_03")
        val cache = ThumbPyramidCache(cacheRootDir = cacheDir, maxBytes = 1024L * 1024L)

        val activeSha = "1".repeat(64)
        val trashSha = "2".repeat(64)
        val alias1Sha = "3".repeat(64)
        val alias2Sha = "4".repeat(64)
        val unindexedSha = "5".repeat(64)
        val orphanSha = "6".repeat(64)

        val allShas = listOf(activeSha, trashSha, alias1Sha, alias2Sha, unindexedSha, orphanSha)
        for (sha in allShas) {
            val file = File(cacheDir, ThumbPyramidSpec.thumbFileName(sha, ThumbPyramidSpec.ThumbTier.MICRO))
            file.writeBytes(ByteArray(256) { 0x5A })
        }

        // 预算未超限：evictToBudget 应 0 驱逐
        val budgetRes = cache.evictToBudget()
        assertEquals(0, budgetRes.evictedCount)
        assertTrue(budgetRes.evictedFileNames.isEmpty())

        // 当全部 5 组合法引用在列时，仅 orphanSha 被清理，其余 5 组全部保留
        val refs = setOf(activeSha, trashSha, alias1Sha, alias2Sha, unindexedSha)
        val pruneRes = cache.pruneOrphans(refs)
        val expectedOrphanFile = ThumbPyramidSpec.thumbFileName(orphanSha, ThumbPyramidSpec.ThumbTier.MICRO)
        assertEquals(1, pruneRes.evictedCount)
        assertEquals(digestNames(listOf(expectedOrphanFile)), digestNames(pruneRes.evictedFileNames))

        assertFalse(File(cacheDir, expectedOrphanFile).exists())
        for (keptSha in refs) {
            val keptFile = File(cacheDir, ThumbPyramidSpec.thumbFileName(keptSha, ThumbPyramidSpec.ThumbTier.MICRO))
            assertTrue("Protected thumb should remain: $keptSha", keptFile.exists())
        }
    }

    @Test
    fun b3_05_reflectedTargetsAndExactSignaturesExist() {
        val widgetCls = Class.forName("com.withyou.couple_photo_prototype.WithYouWidgetRenderer")
        val widgetInstance = widgetCls.getField("INSTANCE").get(null)
        assertNotNull(widgetInstance)
        val evictMethod = widgetCls.getMethod("evictThumbForSourcePath", Context::class.java, String::class.java)
        assertNotNull(evictMethod)

        val vaultCls = Class.forName("com.withyou.couple_photo_prototype.VaultSecurityController")
        assertNotNull(vaultCls.getField("Companion"))
        assertNotNull(vaultCls.getMethod("markCrossDeviceMigrationPending", Context::class.java))
        val vaultCompCls = Class.forName("com.withyou.couple_photo_prototype.VaultSecurityController\$Companion")
        assertNotNull(vaultCompCls.getMethod("markCrossDeviceMigrationPending", Context::class.java))

        val dbCls = Class.forName("com.withyou.couple_photo_prototype.LibraryStateDb")
        assertNotNull(dbCls.getField("Companion"))
        assertNotNull(dbCls.getMethod("clearAllForContext", Context::class.java))
        val dbCompCls = Class.forName("com.withyou.couple_photo_prototype.LibraryStateDb\$Companion")
        assertNotNull(dbCompCls.getMethod("clearAllForContext", Context::class.java))
    }

    @Test
    fun s07_voiceSyncIoProtectsExistingConflictAndRejectsOversizedOrBadDir() {
        val root = tempFolder.newFolder("voice_s07")
        val voiceDir = File(root, VoiceNoteSupport.USER_VOICE_DIR_NAME).apply { mkdirs() }
        val wrongDir = File(root, "not_user_voice").apply { mkdirs() }

        val validM4aA = byteArrayOf(0, 0, 0, 24, 'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte(), 'M'.code.toByte(), '4'.code.toByte(), 'A'.code.toByte(), ' '.code.toByte(), 1, 2, 3, 4)
        val validM4aB = byteArrayOf(0, 0, 0, 24, 'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte(), 'M'.code.toByte(), '4'.code.toByte(), 'A'.code.toByte(), ' '.code.toByte(), 9, 8, 7, 6)
        val name = "vn_20261219_123456.m4a"

        assertTrue(VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, name, validM4aA))
        // 同名同内容幂等成功
        assertTrue(VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, name, validM4aA))
        // 同名异内容默认拒绝并保护旧文件
        assertFalse(VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, name, validM4aB))
        assertEquals(
            VoiceNoteSupport.sha256Hex(File(voiceDir, name)),
            MessageDigest.getInstance("SHA-256").digest(validM4aA).joinToString("") { "%02x".format(it) },
        )
        // 非法目录拒收
        assertFalse(VoiceNoteSupport.writePublicVoiceFileBytes(wrongDir, name, validM4aA))
        // 超限拒收
        val oversized = ByteArray(VoiceNoteSupport.MAX_VOICE_FILE_BYTES + 1)
        System.arraycopy(validM4aA, 0, oversized, 0, validM4aA.size)
        assertFalse(VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, "vn_20261219_999999.m4a", oversized))
    }

    @Test
    fun s11_idleOcrClientDefersCloseWhileInFlightTaskRemainsAndRetriesFailedClose() {
        val scheduled = ArrayList<Pair<Long, () -> Unit>>()
        var closeAttempts = 0
        var failFirstClose = true
        var createdCount = 0

        val client = IdleOcrClient(
            create = {
                createdCount++
                AutoCloseable {
                    closeAttempts++
                    if (failFirstClose) {
                        failFirstClose = false
                        throw IllegalStateException("transient close failure")
                    }
                }
            },
            schedule = { delay, action -> scheduled.add(delay to action) },
        )

        // 模拟一个超时后仍未结束的晚完成 OCR 任务
        client.run {
            client.beginInFlightTask()
        }
        assertEquals(1, createdCount)
        assertEquals(2, scheduled.size)

        // 5s 和 10s 定时触发时任务仍在途 -> 绝不可误关
        scheduled.forEach { it.second.invoke() }
        assertEquals(0, closeAttempts)

        // 晚完成任务结束后，再触发新排期的空闲关闭 -> 首次关闭抛错保留句柄，第二次重试成功关闭
        scheduled.clear()
        client.endInFlightTask()
        assertEquals(1, scheduled.size)
        scheduled.first().second.invoke()
        assertEquals(1, closeAttempts) // 首次抛错保留句柄

        // 再次尝试关闭（模拟 10s 重试）应成功关闭
        client.close()
        assertEquals(2, closeAttempts)
        // 已清空句柄后再次 close 不重复调用底层 close
        client.close()
        assertEquals(2, closeAttempts)
    }
}
