package com.withyou.couple_photo_prototype

import io.flutter.plugin.common.MethodCall
import java.io.File

/** Only explicit, re-fetchable partner hashes are candidates. Never walk the library. */
internal object SyncBlobCacheEvictor {
    private val digest = Regex("[a-f0-9]{64}")
    private data class Entry(val hash: String, val file: File, val time: Long, val length: Long)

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
                if (seen > file.lastModified() && seen <= System.currentTimeMillis()) file.setLastModified(seen)
                val length = file.length()
                entries.add(Entry(hash, file, file.lastModified(), length))
                total += length
            }
        }
        if (total <= limit) return emptyList()
        val removed = mutableListOf<String>()
        for ((hash, file, time, length) in entries.sortedBy { it.time }) {
            if (total <= limit || removed.size >= 8 || !current()) break
            val original = file.name.endsWith(".bin")
            synchronized(lock(if (original) "original_$hash" else file.path)) {
                synchronized(deleteLock) {
                    if (current() && migrationProvider().isEmpty() && file == file.canonicalFile && file.isFile &&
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
        !requireLanController().hasActiveSessionForPeer(peer)) {
        return@withGateShared emptyList()
    }
    val rawOriginals = call.argument<List<String>>("recoverableOriginals")
    val rawMotions = call.argument<List<String>>("recoverableMotions")
    val allowedOriginals: Set<String>
    val allowedMotions: Set<String>
    if (rawOriginals != null || rawMotions != null) {
        allowedOriginals = rawOriginals.orEmpty().toSet()
        allowedMotions = rawMotions.orEmpty().toSet()
    } else {
        val legacyAllowed = call.argument<List<String>>("recoverable").orEmpty().toSet()
        allowedOriginals = legacyAllowed
        allowedMotions = emptySet()
    }
    SyncBlobCacheEvictor.trim(
        files = appContext.filesDir,
        space = space,
        allowedOriginals = allowedOriginals,
        allowedMotions = allowedMotions,
        limit = budget * 1073741824L,
        migrationProvider = { migrationOriginals },
        lock = ::lockForSyncBlob,
        deleteLock = syncBlobEvictLock,
        viewed = call.argument<Map<String, Number>>("viewed").orEmpty(),
    ) {
        revision == cacheRevision.get() && space == activeLanSpaceId &&
            requireLanController().hasActiveSessionForPeer(peer)
    }
}
