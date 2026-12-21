package com.withyou.couple_photo_prototype

import java.io.IOException
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import org.junit.Rule
import org.junit.rules.TemporaryFolder

class V125OrphanJournalGuardTest {
    @get:Rule val folder = TemporaryFolder()
    private val id = "9d61e8b9-3c4b-41f0-a950-295560a51ebc"

    @Test fun validJournalProtectsReferencesRegardlessOfFilenamePrefix() {
        val items = listOf(
            mapOf("record" to mapOf("path" to "/photos/other.photo", "motionVideoPath" to "/photos/clip.mp4")),
            mapOf("skipped" to true), mapOf("errorCode" to "interrupted"),
        )
        assertEquals(setOf("other.photo", "clip.mp4"),
            importJournalProtectedNames(id, mapOf("operationId" to id, "items" to items)))
    }

    @Test fun unreadableOrMalformedJournalStopsPurge() {
        val cases = listOf<Map<String, Any?>?>(
            null,
            mapOf("operationId" to "different", "items" to emptyList<Any>()),
            mapOf("operationId" to id),
            mapOf("operationId" to id, "items" to listOf("bad")),
            mapOf("operationId" to id, "items" to listOf(mapOf("record" to "bad"))),
            mapOf("operationId" to id, "items" to listOf(mapOf("record" to emptyMap<String, String>()))),
            mapOf("operationId" to id, "items" to listOf(mapOf("index" to 1))),
        )
        cases.forEach { journal -> assertThrows(IOException::class.java) { importJournalProtectedNames(id, journal) } }
    }

    @Test fun sharedThumbnailIsRetainedButLastCopyIsEvicted() {
        val first = folder.newFile("first.photo").apply { writeText("same content") }
        val other = folder.newFile("other.photo").apply { writeText("same content") }
        val hash: (File) -> String = MediaFingerprintMath::computeSha256
        assertEquals(false, canEvictContentThumbnail(first, folder.root.listFiles(), hash))
        assertEquals(false, canEvictContentThumbnail(first, null, hash))
        assertEquals(false, canEvictContentThumbnail(first, folder.root.listFiles()) { throw IOException("unreadable") })
        other.writeText("different bytes")
        assertEquals(true, canEvictContentThumbnail(first, folder.root.listFiles(), hash))
        assertEquals(true, other.delete())
        assertEquals(true, canEvictContentThumbnail(first, folder.root.listFiles(), hash))
    }
}
