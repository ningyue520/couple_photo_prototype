package com.withyou.couple_photo_prototype

import java.io.File
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class V124StorageCategoryTest {
    @Test fun measuresKnownDirectoriesOnceAndKeepsMissingRootEmpty() {
        val base = Files.createTempDirectory("storage-category").toFile()
        try {
            val category = base.resolve("category").apply { mkdir() }
            category.resolve("one").writeBytes(ByteArray(7))
            val nested = category.resolve("nested").apply { mkdir() }
            nested.resolve("two").writeBytes(ByteArray(11))
            assertEquals(18L, StorageCategoryScanner.measure(listOf(category, nested)))
            assertEquals(0L, StorageCategoryScanner.measure(listOf(base.resolve("missing"))))
            assertNull(StorageCategoryScanner.measure(listOf(base.resolve("missing/child"))))
        } finally {
            base.deleteRecursively()
        }
    }

    @Test fun rejectsLinkedRootsInsteadOfCountingAnUntrustedTree() {
        val base = Files.createTempDirectory("storage-link").toFile()
        try {
            val category = base.resolve("category").apply { mkdir() }
            val other = base.resolve("other").apply { mkdir() }
            other.resolve("original").writeBytes(ByteArray(9))
            val linkedRoot = object : File(category.path) {
                override fun getCanonicalFile(): File = other.canonicalFile
            }
            assertNull(StorageCategoryScanner.measure(listOf(linkedRoot)))
            assertEquals(9L, StorageCategoryScanner.measure(listOf(other)))
        } finally {
            base.deleteRecursively()
        }
    }
}
