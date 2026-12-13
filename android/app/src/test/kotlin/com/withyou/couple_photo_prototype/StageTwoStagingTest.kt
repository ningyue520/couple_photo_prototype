package com.withyou.couple_photo_prototype

import java.io.File
import java.io.RandomAccessFile
import java.nio.file.Files
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import org.junit.Assert.*
import org.junit.Test

class StageTwoStagingTest {
    private val name = "a".repeat(64) + "_" + "b".repeat(64) + "_original"

    @Test fun restartAfterNinePartsAndAuthenticateOriginal() {
        val dir = Files.createTempDirectory("resume").toFile()
        try {
            val source = ByteArray(24 * 1024 * 1024) { (it * 31).toByte() }
            val aes = Cipher.getInstance("AES/GCM/NoPadding")
            val key = KeyGenerator.getInstance("AES").generateKey()
            aes.init(Cipher.ENCRYPT_MODE, key)
            val encrypted = aes.doFinal(source)
            val parameters = aes.parameters
            fun hash(data: ByteArray) = MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }
            val digest = hash(encrypted)
            val width = encrypted.size / 16
            var pool = SyncStagingPool(dir)
            fun send(i: Int) = pool.process(name, encrypted.size, width, digest, i,
                encrypted.copyOfRange(i * width, (i + 1) * width))
            repeat(9) { send(it) }
            File(dir, "$name.part").appendBytes(byteArrayOf(1, 2))
            pool = SyncStagingPool(dir)
            val offset = pool.process(name, encrypted.size, width, digest)["bytes"] as Int
            assertEquals(9 * width, offset)
            val remaining = (offset / width until 16).toList()
            assertEquals(7, remaining.size)
            remaining.forEach { send(it) }
            val complete = pool.process(name, encrypted.size, width, digest, finish = true)["data"] as ByteArray
            aes.init(Cipher.DECRYPT_MODE, key, parameters)
            val photo = File(dir, "verified.photo")
            photo.writeBytes(aes.doFinal(complete))
            assertEquals(hash(source), hash(photo.readBytes()))
            println("24 MiB restart 9/16, sent parts 10..16, SHA-256 " + hash(source) + " = " + hash(photo.readBytes()))
            assertFalse(File(dir, "$name.part").exists())
        } finally { dir.deleteRecursively() }
    }

    @Test fun rejectsUnsafeNamesAndQuotaAndRollsBackCorruption() {
        val dir = Files.createTempDirectory("stage").toFile()
        try {
            val pool = SyncStagingPool(dir)
            val hash = "0".repeat(64)
            for (bad in listOf("../$name", "vault", ".wyvm", "/tmp/blob")) {
                assertTrue(runCatching { pool.process(bad, 128, 32, hash) }.isFailure)
            }
            assertTrue(runCatching { pool.prune(128L * 1024 * 1024 + 1) }.isFailure)
            repeat(3) { pool.process(name, 128, 32, hash, it, ByteArray(32)) }
            val part = File(dir, "$name.part")
            RandomAccessFile(part, "rw").use { it.seek(65); it.write(1) }
            assertEquals(64, pool.process(name, 128, 32, hash)["bytes"])
            assertEquals(64L, part.length())
            val old = System.currentTimeMillis() - 90_000_000
            dir.listFiles()!!.forEach { it.setLastModified(old) }
            pool.prune()
            assertFalse(part.exists())
        } finally { dir.deleteRecursively() }
    }
}
