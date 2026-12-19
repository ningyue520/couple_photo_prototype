package com.withyou.couple_photo_prototype

import io.flutter.plugin.common.MethodCall
import java.io.File

/** Only explicit, re-fetchable partner hashes are candidates. Never walk the library. */
internal object SyncBlobCacheEvictor {
    private val digest = Regex("[a-f0-9]{64}")
    private data class Entry(val hash: String, val file: File, val time: Long, val length: Long, val priority: Long)

    fun trim(
        files: File, space: String, allowed: Set<String>, limit: Long,
        migration: Set<String>, lock: (String) -> Any, viewed: Map<String, Number> = emptyMap(), current: () -> Boolean,
    ): List<String> = trim(
        files = files,
        space = space,
        allowedOriginals = allowed,
        allowedMotions = allowed,
        limit = limit,
        migrationProvider = { migration },
        lock = lock,
        deleteLock = Any(),
        viewed = viewed,
        current = current,
    )

    fun trim(
        files: File,
        space: String,
        allowedOriginals: Set<String>,
        allowedMotions: Set<String>,
        limit: Long,
        migrationProvider: () -> Set<String>,
        lock: (String) -> Any,
        deleteLock: Any,
        verifyMotion: (String, File) -> Boolean = { _, _ -> true },
        viewed: Map<String, Number> = emptyMap(),
        current: () -> Boolean,
    ): List<String> {
        if (limit <= 0 || (allowedOriginals.isEmpty() && allowedMotions.isEmpty())) return emptyList()
        val initialOk = synchronized(deleteLock) { migrationProvider().isEmpty() && current() }
        if (!initialOk) return emptyList()
        require(CoupleSyncChannelSpec.isSafeSpaceId(space))
        val root = File(files.canonicalFile, "sync_blobs")
        val scope = CoupleCryptoEngine.sha256Hex(space.toByteArray())
        val entries = mutableListOf<Entry>()
        var total = 0L
        val scopes = listOf(
            Triple("original", ".bin", allowedOriginals),
            Triple("$scope/motion", ".motion.mp4", allowedMotions),
        )
        for ((dir, suffix, allowedSet) in scopes) {
            if (allowedSet.isEmpty()) continue
            val parent = File(root, dir)
            if (parent.canonicalFile != parent || !parent.isDirectory) continue
            for (file in parent.listFiles().orEmpty()) {
                if (!current()) return emptyList()
                val hash = file.name.removeSuffix(suffix)
                if (!file.name.endsWith(suffix) || !digest.matches(hash) || hash !in allowedSet ||
                    file != file.canonicalFile || !file.isFile) continue
                val seen = viewed[hash]?.toLong() ?: 0L
                val priority = if (seen <= System.currentTimeMillis()) maxOf(seen, file.lastModified()) else file.lastModified()
                val length = file.length()
                entries.add(Entry(hash, file, file.lastModified(), length, priority))
                total += length
            }
        }
        if (total <= limit) return emptyList()
        val removed = mutableListOf<String>()
        for ((hash, file, time, length) in entries.sortedBy { it.priority }) {
            if (total <= limit || removed.size >= 8 || !current()) break
            val original = file.name.endsWith(".bin")
            synchronized(lock(if (original) "original_$hash" else file.path)) {
                // Streaming SHA-256 holds only the per-file publication lock. Reader cancellation stays responsive.
                val verified = original || verifyMotion(hash, file)
                synchronized(deleteLock) {
                    if (verified && current() && migrationProvider().isEmpty() && file == file.canonicalFile && file.isFile &&
                        file.lastModified() == time && file.length() == length && file.delete()) {
                        total -= length
                        removed.add(file.path)
                    }
                }
            }
        }
        return removed
    }
}

internal fun CoupleSyncChannelController.trimPartnerCache(call: MethodCall, revision: Long): List<String> = withGateShared {
    val budget = requireNotNull(call.argument<Int>("budgetGiB"))
    require(budget in setOf(0, 1, 3, 5))
    val space = requireNotNull(call.argument<String>("spaceId"))
    val peer = call.argument<String>("peerId")?.trim().orEmpty()
    if (peer.isEmpty() || !LanSyncProtocolSpec.isSafePeerId(peer) ||
        !isLanInitialized() ||
        !requireLanController().hasActiveSessionForPeer(peer)) {
        return@withGateShared emptyList()
    }
    val session = call.argument<String>("proofSession") ?: return@withGateShared emptyList()
    val allowedOriginals = call.argument<List<String>>("recoverableOriginals").orEmpty().toSet()
    val versions = call.argument<Map<String, Map<String, Any>>>("motionVersions").orEmpty()
    SyncBlobCacheEvictor.trim(
        files = appContext.filesDir,
        space = space,
        allowedOriginals = allowedOriginals,
        allowedMotions = versions.keys,
        verifyMotion = { hash, file -> matchesMotionVersion(file, versions[hash]) },
        limit = budget * 1073741824L,
        migrationProvider = { migrationOriginals },
        lock = ::lockForSyncBlob,
        deleteLock = syncBlobEvictLock,
        viewed = call.argument<Map<String, Number>>("viewed").orEmpty(),
    ) {
        revision == cacheRevision.get() && space == activeLanSpaceId &&
            requireLanController().proofSession(peer) == session
    }
}

internal fun motionVersion(file: File, expected: String): Map<String, Any>? {
    if (!expected.matches(Regex("[a-f0-9]{64}")) || !file.isFile || file.canonicalFile != file) return null
    val length = file.length()
    val modified = file.lastModified()
    if (length !in 16L..CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong() || modified <= 0L) return null
    validateMotionFile(file)
    if (motionDigest(file) != expected || !file.isFile || file.canonicalFile != file ||
        file.length() != length || file.lastModified() != modified) return null
    return mapOf("digest" to expected, "length" to length, "modified" to modified)
}

internal fun matchesMotionVersion(file: File, version: Map<String, Any>?): Boolean = runCatching {
    val hash = version?.get("digest") as? String ?: return false
    val actual = motionVersion(file, hash) ?: return false
    listOf("length", "modified").all { actual[it] == (version[it] as? Number)?.toLong() }
}.getOrDefault(false)

internal fun CoupleSyncChannelController.snapshotPartnerMotion(call: MethodCall): Map<String, Any>? = withGateShared {
    val space = call.argument<String>("spaceId").orEmpty()
    val photo = call.argument<String>("photoHash").orEmpty()
    if (activeLanSpaceId != space || !photo.matches(Regex("[a-f0-9]{64}"))) return@withGateShared null
    val scope = CoupleCryptoEngine.sha256Hex(space.toByteArray())
    val file = File(appContext.filesDir.canonicalFile, "sync_blobs/$scope/motion/$photo.motion.mp4")
    synchronized(lockForSyncBlob(file.path)) {
        runCatching { motionVersion(file, call.argument<String>("digest").orEmpty()) }.getOrNull()
    }
}
