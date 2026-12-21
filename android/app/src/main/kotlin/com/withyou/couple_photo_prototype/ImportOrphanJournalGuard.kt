package com.withyou.couple_photo_prototype

import java.io.IOException
import java.io.File

/** Do not evict shared cache entries unless the remaining physical files are checked. */
internal fun canEvictContentThumbnail(source: File, siblings: Array<File>?, hash: (File) -> String): Boolean {
    if (siblings == null || !source.isFile) return false
    return try {
        val sourcePath = source.canonicalFile
        val size = source.length()
        val candidates = siblings.filter { it.isFile && it.canonicalFile != sourcePath && it.length() == size }
        if (candidates.isEmpty()) return true
        val digest = hash(source)
        candidates.none { hash(it) == digest }
    } catch (_: Exception) {
        false
    }
}

/** Extract every reference or stop the purge when a journal cannot be trusted. */
internal fun importJournalProtectedNames(opId: String, journal: Map<String, Any?>?): Set<String> {
    if (journal == null || journal["operationId"] != opId) {
        throw IOException("Cannot verify pending import journal identity")
    }
    val items = journal["items"] as? List<*>
        ?: throw IOException("Cannot verify pending import journal items")
    val protected = mutableSetOf<String>()
    for (raw in items) {
        val item = raw as? Map<*, *> ?: throw IOException("Cannot verify pending import journal item")
        if (!item.containsKey("record")) {
            if (item["skipped"] == true || (item["errorCode"] as? String)?.isNotBlank() == true) continue
            throw IOException("Cannot verify pending import journal outcome")
        }
        val record = item["record"] as? Map<*, *>
            ?: throw IOException("Cannot verify pending import journal record")
        val path = record["path"] as? String
        if (path.isNullOrBlank()) throw IOException("Cannot verify pending import journal media")
        protected.add(path.substringAfterLast('/').substringAfterLast('\\'))
        val motion = record["motionVideoPath"]
        if (motion != null && motion !is String) throw IOException("Cannot verify pending motion media")
        if (motion is String && motion.isNotBlank()) {
            protected.add(motion.substringAfterLast('/').substringAfterLast('\\'))
        }
    }
    return protected
}
