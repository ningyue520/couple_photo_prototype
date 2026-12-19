package com.withyou.couple_photo_prototype

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * V12.4 Batch 1 (FIX-01) 双人同步语音读写原生安全底座 JUnit 门禁测试：
 * 覆盖正常读写往返、不存在/空/超限(2MiB)/非M4A/目录穿越/非法文件名/Vault路径/符号链接/
 * 原子替换失败保留旧文件及同名冲突保护。
 */
class V124VoiceSyncIoTest {

    private fun withVoiceSandbox(block: (root: File, voiceDir: File) -> Unit) {
        val root = Files.createTempDirectory("v124-fix01-voice-io").toFile()
        try {
            val voiceDir = File(root, VoiceNoteSupport.USER_VOICE_DIR_NAME).apply { mkdirs() }
            block(root, voiceDir)
        } finally {
            root.deleteRecursively()
        }
    }

    private fun validM4aBytes(tag: String = "v1", extraLen: Int = 64): ByteArray {
        val header = byteArrayOf(
            0x00, 0x00, 0x00, 0x18,
            'f'.code.toByte(), 't'.code.toByte(), 'y'.code.toByte(), 'p'.code.toByte(),
            'M'.code.toByte(), '4'.code.toByte(), 'A'.code.toByte(), ' '.code.toByte(),
            0x00, 0x00, 0x00, 0x00,
            'i'.code.toByte(), 's'.code.toByte(), 'o'.code.toByte(), 'm'.code.toByte(),
            'm'.code.toByte(), 'p'.code.toByte(), '4'.code.toByte(), '2'.code.toByte(),
        )
        val payload = tag.toByteArray(Charsets.UTF_8) + ByteArray(extraLen) { (it and 0x7F).toByte() }
        return header + payload
    }

    @Test
    fun roundTripWriteAndReadValidM4a() = withVoiceSandbox { _, voiceDir ->
        val fileName = "vn_abcdef0123456789.m4a"
        val data = validM4aBytes("hello-partner")

        assertTrue(VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, fileName, data))
        val readBack = VoiceNoteSupport.readPublicVoiceFileBytes(voiceDir, fileName)
        assertNotNull(readBack)
        assertArrayEquals(data, readBack)

        // 临时文件必须完全清理干净
        val leftovers = voiceDir.listFiles()?.filter { it.name.endsWith(".tmp") } ?: emptyList()
        assertTrue(leftovers.isEmpty())
    }

    @Test
    fun rejectsMissingEmptyOversizedAndNonM4aFiles() = withVoiceSandbox { _, voiceDir ->
        val missingName = "vn_missing01234567.m4a"
        assertNull(VoiceNoteSupport.readPublicVoiceFileBytes(voiceDir, missingName))

        // 空字节与非 M4A 数据禁止写入
        assertFalse(VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, missingName, ByteArray(0)))
        assertFalse(VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, missingName, "not-an-m4a-payload".toByteArray()))

        // 超出 MAX_VOICE_FILE_BYTES (2 MiB) 禁止写入与读取
        val oversized = validM4aBytes(extraLen = VoiceNoteSupport.MAX_VOICE_FILE_BYTES + 64)
        assertTrue(oversized.size > VoiceNoteSupport.MAX_VOICE_FILE_BYTES)
        assertFalse(VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, missingName, oversized))

        val rawOversizedFile = File(voiceDir, "vn_oversized123456.m4a")
        rawOversizedFile.writeBytes(oversized)
        assertNull(VoiceNoteSupport.readPublicVoiceFileBytes(voiceDir, rawOversizedFile.name))

        // 磁盘中损坏的非 M4A 文件拒绝读取
        val corruptFile = File(voiceDir, "vn_corrupt12345678.m4a")
        corruptFile.writeBytes("corrupt-header-1234567890".toByteArray())
        assertNull(VoiceNoteSupport.readPublicVoiceFileBytes(voiceDir, corruptFile.name))
    }

    @Test
    fun rejectsTraversalInvalidNamesAndVaultPaths() = withVoiceSandbox { root, voiceDir ->
        val data = validM4aBytes("safe")
        val vaultDir = File(root, "private_vault").apply { mkdirs() }
        val vaultFile = File(vaultDir, "vn_vaultsecret1234.m4a")
        vaultFile.writeBytes(data)

        val rejectedNames = listOf(
            "",
            "   ",
            "../private_vault/vn_vaultsecret1234.m4a",
            "..\\private_vault\\vn_vaultsecret1234.m4a",
            "/etc/passwd",
            "user_voice/vn_abcdef0123456789.m4a",
            "vault_voice_tmp/vn_abcdef0123456789.m4a",
            "vn_short.m4a",
            "other_prefix_12345678.m4a",
            "vn_badname_12345678.wav",
            "vn_null\u000012345678.m4a",
            vaultFile.absolutePath,
        )
        for (bad in rejectedNames) {
            assertFalse("Write should reject: $bad", VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, bad, data))
            assertNull("Read should reject: $bad", VoiceNoteSupport.readPublicVoiceFileBytes(voiceDir, bad))
        }
    }

    @Test
    fun atomicReplaceFailurePreservesOriginalFileAndCleansTemp() = withVoiceSandbox { _, voiceDir ->
        val fileName = "vn_atomic123456789.m4a"
        val oldData = validM4aBytes("original-v1")
        val newData = validM4aBytes("updated-v2")

        assertTrue(VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, fileName, oldData))
        assertFalse(
            VoiceNoteSupport.writePublicVoiceFileBytes(
                voiceDir = voiceDir,
                voiceFileName = fileName,
                bytes = newData,
                allowOverwriteDifferentContent = true,
                atomicReplace = { _, _ -> false },
            ),
        )

        // 旧文件完整保留，无临时文件遗留
        val readBack = VoiceNoteSupport.readPublicVoiceFileBytes(voiceDir, fileName)
        assertArrayEquals(oldData, readBack)
        val leftovers = voiceDir.listFiles()?.filter { it.name.endsWith(".tmp") } ?: emptyList()
        assertTrue(leftovers.isEmpty())
    }

    @Test
    fun conflictProtectionBlocksDifferentContentWhenOverwriteDisabled() = withVoiceSandbox { _, voiceDir ->
        val fileName = "vn_conflict1234567.m4a"
        val v1 = validM4aBytes("v1")
        val v2 = validM4aBytes("v2")

        assertTrue(VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, fileName, v1))
        // 同内容幂等成功
        assertTrue(
            VoiceNoteSupport.writePublicVoiceFileBytes(
                voiceDir = voiceDir,
                voiceFileName = fileName,
                bytes = v1,
                allowOverwriteDifferentContent = false,
            ),
        )
        // 不同内容被拒绝，原文件不受损
        assertFalse(
            VoiceNoteSupport.writePublicVoiceFileBytes(
                voiceDir = voiceDir,
                voiceFileName = fileName,
                bytes = v2,
            ),
        )
        assertArrayEquals(v1, VoiceNoteSupport.readPublicVoiceFileBytes(voiceDir, fileName))
    }

    @Test
    fun rejectNonPublicRootAndRedirectedDirectory() = withVoiceSandbox { root, voiceDir ->
        val vault = File(root, "vault").apply { mkdirs() }
        val name = "vn_abcdef0123456789.m4a"
        val bytes = validM4aBytes()
        File(vault, name).writeBytes(bytes)
        assertNull(VoiceNoteSupport.readPublicVoiceFileBytes(vault, name))
        assertFalse(VoiceNoteSupport.writePublicVoiceFileBytes(vault, name, bytes))
        assertTrue(voiceDir.delete())
        try {
            Files.createSymbolicLink(voiceDir.toPath(), vault.toPath())
        } catch (_: java.io.IOException) {
            return@withVoiceSandbox // Windows may deny link creation.
        }
        assertNull(VoiceNoteSupport.readPublicVoiceFileBytes(voiceDir, name))
        assertFalse(VoiceNoteSupport.writePublicVoiceFileBytes(voiceDir, name, bytes))
    }

    @Test
    fun voiceNoteControllerRegistersBothVoiceByteMethods() {
        val controllerSrc = File("src/main/kotlin/com/withyou/couple_photo_prototype/VoiceNoteController.kt")
            .takeIf { it.isFile }
            ?: File("android/app/src/main/kotlin/com/withyou/couple_photo_prototype/VoiceNoteController.kt")
        assertTrue("VoiceNoteController.kt must exist", controllerSrc.isFile)
        val text = controllerSrc.readText(Charsets.UTF_8)
        assertTrue(text.contains("\"readVoiceFileBytes\" ->"))
        assertTrue(text.contains("\"writeVoiceFileBytes\" ->"))
    }
}
