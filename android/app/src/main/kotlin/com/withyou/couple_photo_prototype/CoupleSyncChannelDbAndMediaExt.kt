package com.withyou.couple_photo_prototype

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.os.Build
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.common.MethodCall
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.util.Locale

// =========================================================================
// 2. 关系型 SQLite WAL 方法实现
// =========================================================================
internal fun CoupleSyncChannelController.handleUpsertEntityRow(call: MethodCall): Map<String, Any> = withGateShared {
    val table = call.argument<String>("table")?.trim().orEmpty()
    val rawCols = call.argument<Map<*, *>>("columns")
        ?: throw IllegalArgumentException("Missing columns map")
    val columns = LinkedHashMap<String, Any?>(rawCols.size)
    for ((k, v) in rawCols) {
        val key = k as? String ?: throw SecurityException("Non-String column key rejected")
        columns[key] = v
    }
    CoupleSyncChannelSpec.assertEntityColumnsSafeForSync(table, columns)
    val ok = relationalDb.upsertEntityRow(table, columns)
    mapOf("ok" to ok)
}

internal fun CoupleSyncChannelController.handleDeleteEntityRow(call: MethodCall): Map<String, Any> = withGateShared {
    val table = call.argument<String>("table")?.trim().orEmpty()
    val pkCol = call.argument<String>("primaryKeyColumn")?.trim().orEmpty()
    val pkVal = call.argument<String>("primaryKeyValue")?.trim().orEmpty()
    if (!LibraryRelationalSpec.isAllowedEntityTable(table)) {
        throw SecurityException("Disallowed relational entity table: $table")
    }
    SyncSecurityGuard.assertSafeSyncIdentifierOrText("primaryKeyValue", pkVal)
    val deleted = relationalDb.deleteEntityRow(table, pkCol, pkVal)
    mapOf("ok" to (deleted >= 0), "deletedRows" to deleted)
}

internal fun CoupleSyncChannelController.deleteRelationalDbFiles(): Boolean {
    val dbFile = appContext.getDatabasePath(LibraryRelationalSpec.DB_NAME)
    var ok = true
    for (suffix in arrayOf("", "-wal", "-shm", "-journal")) {
        val f = if (suffix.isEmpty()) dbFile else File("${dbFile.absolutePath}$suffix")
        if (f.exists() && !runCatching { f.delete() }.getOrDefault(false)) {
            ok = false
        }
    }
    return ok
}

internal fun CoupleSyncChannelController.handleClearRelationalDb(): Map<String, Any> = withGateShared {
    val ok = if (dbInitialized.get()) {
        relationalDb.clearAll()
    } else {
        runCatching { deleteRelationalDbFiles() }.getOrDefault(true)
    }
    mapOf("ok" to ok)
}

internal fun CoupleSyncChannelController.handleAppendSyncOp(call: MethodCall): Map<String, Any> = withGateShared {
    val opId = call.argument<String>("opId")?.trim().orEmpty()
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val protocolVersion = call.argument<Number>("protocolVersion")?.toInt() ?: 1
    val actorMemberId = call.argument<String>("actorMemberId")?.trim().orEmpty()
    val actorDeviceId = call.argument<String>("actorDeviceId")?.trim().orEmpty()
    val hlc = call.argument<String>("hlc")?.trim().orEmpty()
    val entityType = call.argument<String>("entityType")?.trim().orEmpty()
    val entityId = call.argument<String>("entityId")?.trim().orEmpty()
    val opKind = call.argument<String>("opKind")?.trim().orEmpty()
    val payloadJson = call.argument<String>("payloadJson") ?: "{}"
    val createdAtMs = call.argument<Number>("createdAtMs")?.toLong() ?: System.currentTimeMillis()
    val syncedMask = call.argument<Number>("syncedMask")?.toLong() ?: 0L

    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId in appendSyncOp")
    }
    SyncSecurityGuard.assertSafeSyncIdentifierOrText("opKind", opKind)
    SyncSecurityGuard.assertSafeSyncIdentifierOrText("actorMemberId", actorMemberId)
    SyncSecurityGuard.assertSafeSyncIdentifierOrText("actorDeviceId", actorDeviceId)
    SyncSecurityGuard.assertSafeSyncIdentifierOrText("hlc", hlc)
    SyncSecurityGuard.assertSyncPayloadSafe(
        entityType = entityType,
        entityId = entityId,
        syncScope = call.argument<String>("syncScope"),
        payloadJson = payloadJson,
    )

    val seq = relationalDb.appendSyncOp(
        LibraryRelationalSpec.SyncOpRecord(
            opId = opId,
            spaceId = spaceId,
            protocolVersion = protocolVersion,
            actorMemberId = actorMemberId,
            actorDeviceId = actorDeviceId,
            hlc = hlc,
            entityType = entityType,
            entityId = entityId,
            opKind = opKind,
            payloadJson = payloadJson,
            createdAtMs = createdAtMs,
            syncedMask = syncedMask,
        ),
    )
    mapOf(
        "ok" to (seq > 0L),
        "seq" to seq,
    )
}

internal fun CoupleSyncChannelController.handleQueryOpsAfterSeq(call: MethodCall): List<Map<String, Any>> {
    val afterSeq = call.argument<Number>("afterSeq")?.toLong() ?: 0L
    val limit = call.argument<Number>("limit")?.toInt() ?: 200
    val spaceId = call.argument<String>("spaceId")?.trim()?.takeIf { it.isNotEmpty() }
    if (spaceId != null && !CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId in queryOpsAfterSeq")
    }
    return relationalDb.queryOpsAfterSeq(afterSeq, limit, spaceId).map { op ->
        mapOf(
            "seq" to op.seq,
            "opId" to op.opId,
            "spaceId" to op.spaceId,
            "protocolVersion" to op.protocolVersion,
            "actorMemberId" to op.actorMemberId,
            "actorDeviceId" to op.actorDeviceId,
            "hlc" to op.hlc,
            "entityType" to op.entityType,
            "entityId" to op.entityId,
            "opKind" to op.opKind,
            "payloadJson" to op.payloadJson,
            "createdAtMs" to op.createdAtMs,
            "syncedMask" to op.syncedMask,
        )
    }
}

internal fun CoupleSyncChannelController.handleUpsertPeerCursor(call: MethodCall): Map<String, Any> {
    val peerKey = call.argument<String>("peerKey")?.trim().orEmpty()
    val transportKind = call.argument<String>("transportKind")?.trim().orEmpty()
    val lastPushedSeq = call.argument<Number>("lastPushedSeq")?.toLong() ?: 0L
    val lastPulledCursor = call.argument<String>("lastPulledCursor") ?: ""
    val updatedAtMs = call.argument<Number>("updatedAtMs")?.toLong() ?: System.currentTimeMillis()
    if (peerKey.isEmpty() || peerKey.contains("..") || peerKey.lowercase(Locale.US).contains("vault")) {
        throw SecurityException("Unsafe peerKey rejected")
    }
    val ok = relationalDb.upsertPeerCursor(
        peerKey = peerKey,
        transportKind = transportKind,
        lastPushedSeq = lastPushedSeq,
        lastPulledCursor = lastPulledCursor,
        updatedAtMs = updatedAtMs,
    )
    return mapOf("ok" to ok)
}

internal fun CoupleSyncChannelController.handleGetPeerCursor(call: MethodCall): Map<String, Any>? {
    val peerKey = call.argument<String>("peerKey")?.trim().orEmpty()
    if (peerKey.isEmpty()) return null
    val rec = relationalDb.getPeerCursor(peerKey) ?: return null
    return mapOf(
        "peerKey" to rec.peerKey,
        "transportKind" to rec.transportKind,
        "lastPushedSeq" to rec.lastPushedSeq,
        "lastPulledCursor" to rec.lastPulledCursor,
        "updatedAtMs" to rec.updatedAtMs,
    )
}

internal fun CoupleSyncChannelController.handleImportLegacySnapshot(call: MethodCall): Map<String, Any> {
    val rawJson = call.argument<String>("rawJson") ?: call.argument<String>("json")
    val spaceId = call.argument<String>("spaceId")?.trim()?.takeIf { it.isNotEmpty() }
        ?: LibraryRelationalSpec.DEFAULT_SOLO_SPACE_ID
    val nowMs = call.argument<Number>("nowMs")?.toLong() ?: System.currentTimeMillis()
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId in importLegacySnapshot")
    }
    return relationalDb.importLegacyJsonSnapshot(rawJson, spaceId, nowMs).toMap()
}

internal fun CoupleSyncChannelController.handleRecordTraffic(call: MethodCall): Map<String, Any> {
    val transportKind = call.argument<String>("transportKind") ?: "unknown"
    val bytesSent = call.argument<Number>("bytesSent")?.toLong() ?: 0L
    val bytesReceived = call.argument<Number>("bytesReceived")?.toLong() ?: 0L
    val recordedAtMs = call.argument<Number>("recordedAtMs")?.toLong() ?: System.currentTimeMillis()
    val ok = relationalDb.recordTraffic(transportKind, bytesSent, bytesReceived, recordedAtMs)
    return mapOf("ok" to ok)
}

internal fun CoupleSyncChannelController.handleReadTrafficAuditSummary(call: MethodCall): Map<String, Any> {
    val sinceMs = call.argument<Number>("sinceMs")?.toLong() ?: 0L
    if (!dbInitialized.get()) {
        // 若数据库尚未创建且磁盘无历史库，直接返回 0 字节摘要而不做多余写盘
        val dbFile = appContext.getDatabasePath(LibraryRelationalSpec.DB_NAME)
        if (!dbFile.isFile) {
            return LibraryRelationalSpec.summarizeTrafficAudit(emptyList(), sinceMs).toMap()
        }
    }
    return relationalDb.readTrafficAuditSummary(sinceMs).toMap()
}

internal fun CoupleSyncChannelController.handleUpsertBlobManifest(call: MethodCall): Map<String, Any> {
    val sha = call.argument<String>("blobSha256")?.trim().orEmpty()
    val blobKind = call.argument<String>("blobKind")?.trim().orEmpty().ifEmpty { "photo" }
    val byteLength = call.argument<Number>("byteLength")?.toLong() ?: 0L
    val localPath = call.argument<String>("localPath")?.trim().orEmpty()
    val thumbPath = call.argument<String>("thumbPath")?.trim().orEmpty()
    val syncState = call.argument<String>("syncState")?.trim().orEmpty().ifEmpty { "pending" }
    val updatedAtMs = call.argument<Number>("updatedAtMs")?.toLong() ?: System.currentTimeMillis()

    if (!ThumbPyramidSpec.isValidSha256(sha)) {
        throw SecurityException("Invalid blobSha256 in upsertBlobManifest")
    }
    if (localPath.isNotEmpty() && !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(localPath)) {
        throw SecurityException("Blocked vault or unsafe localPath in upsertBlobManifest")
    }
    if (thumbPath.isNotEmpty() && !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(thumbPath)) {
        throw SecurityException("Blocked vault or unsafe thumbPath in upsertBlobManifest")
    }
    val ok = relationalDb.upsertBlobManifest(
        LibraryRelationalSpec.MediaBlobManifestRecord(
            blobSha256 = sha,
            blobKind = blobKind,
            byteLength = byteLength,
            localPath = localPath,
            thumbPath = thumbPath,
            syncState = syncState,
            updatedAtMs = updatedAtMs,
        ),
    )
    return mapOf("ok" to ok)
}

internal fun CoupleSyncChannelController.handleQueryPendingBlobs(call: MethodCall): List<Map<String, Any>> {
    val limit = call.argument<Number>("limit")?.toInt() ?: 100
    val blobKind = call.argument<String>("blobKind")?.trim()?.takeIf { it.isNotEmpty() }
    return relationalDb.queryPendingBlobs(limit, blobKind).map { rec ->
        mapOf(
            "blobSha256" to rec.blobSha256,
            "blobKind" to rec.blobKind,
            "byteLength" to rec.byteLength,
            "localPath" to rec.localPath,
            "thumbPath" to rec.thumbPath,
            "syncState" to rec.syncState,
            "updatedAtMs" to rec.updatedAtMs,
        )
    }
}


// =========================================================================
// 3. WebP 缩略图金字塔方法实现
// =========================================================================
internal fun CoupleSyncChannelController.allowedPublicPhotoRoots(): List<String> = listOfNotNull(
    runCatching { File(appContext.filesDir, "user_photos").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
    runCatching { File(File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME), "original").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
    runCatching { File(File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME), "thumb").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
    runCatching { File(appContext.cacheDir, "share_cache").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
    runCatching { File(appContext.cacheDir, "export_cache").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
)

internal fun CoupleSyncChannelController.allowedPublicVoiceRoots(): List<String> = listOfNotNull(
    runCatching { File(appContext.filesDir, "user_voice").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
    runCatching { File(appContext.filesDir, "user_voice_notes").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
    runCatching { File(appContext.filesDir, "user_audio").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
    runCatching { File(File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME), "voice").canonicalPath.replace(File.separatorChar, '/') }.getOrNull(),
)

internal fun CoupleSyncChannelController.handleGetOrBuildThumb(call: MethodCall): Map<String, Any?> = withGateShared {
    val rawPath = call.argument<String>("sourcePath") ?: call.argument<String>("path")
    val sha256 = call.argument<String>("sha256")?.trim().orEmpty()
    val tierWire = call.argument<String>("tier") ?: "micro"
    val tier = ThumbPyramidSpec.ThumbTier.fromWireName(tierWire)
        ?: throw IllegalArgumentException("Invalid thumb tier: $tierWire")

    val normalizedSha = ThumbPyramidSpec.normalizeSha256OrNull(sha256)
        ?: throw IllegalArgumentException("Invalid sha256 for getOrBuildThumb")

    // 先查是否已有缓存（允许不传 sourcePath 时纯命中缓存）
    if (rawPath.isNullOrBlank()) {
        val cached = thumbCache.getCachedThumb(normalizedSha, tier)
        return@withGateShared mapOf(
            "ok" to (cached != null),
            "path" to cached?.absolutePath,
            "tier" to tier.wireName,
            "sha256" to normalizedSha,
        )
    }

    // 契约 4：严格收紧允许根目录为显式公开照片白名单，彻底封堵 vault_staging / backup_* / envelope_*
    val allowedRoots = allowedPublicPhotoRoots()
    val sourceCanonical = runCatching { File(rawPath).canonicalPath.replace(File.separatorChar, '/') }.getOrNull()
    if (sourceCanonical == null ||
        !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(rawPath) ||
        !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(sourceCanonical, allowedRoots)
    ) {
        throw SecurityException("Blocked vault or out-of-sandbox sourcePath for thumbnail")
    }

    val outFile = thumbCache.getOrBuildThumb(File(sourceCanonical), normalizedSha, tier)
    mapOf(
        "ok" to (outFile != null),
        "path" to outFile?.absolutePath,
        "tier" to tier.wireName,
        "sha256" to normalizedSha,
        "byteLength" to (outFile?.length() ?: 0L),
    )
}

internal fun CoupleSyncChannelController.handleEvictThumbBySha256(call: MethodCall): Map<String, Any> = withGateShared {
    val sha256 = call.argument<String>("sha256")?.trim().orEmpty()
    val deleted = ThumbPyramidCache.evictBySha256InDir(appContext.cacheDir, sha256)
    mapOf("ok" to true, "deletedFiles" to deleted)
}

internal fun CoupleSyncChannelController.handleClearThumbPyramid(): Map<String, Any> = withGateShared {
    val deleted = ThumbPyramidCache.clearAllInDir(appContext.cacheDir)
    mapOf("ok" to true, "deletedFiles" to deleted)
}

internal fun CoupleSyncChannelController.handlePruneThumbOrphans(call: MethodCall): Map<String, Any> = withGateShared {
    val refs = call.argument<List<*>>("referencedSha256s")
        ?.mapNotNull { it as? String }
        ?.toSet()
        ?: emptySet()
    thumbCache.pruneOrphans(refs).toMap()
}


// =========================================================================
// 4.5 CoupleSpaceStore 原子持久化与同步媒体 Blob 本地缓存（纯本地零外联）
// =========================================================================
internal fun CoupleSyncChannelController.isValidJsonObjectString(raw: String): Boolean {
    val trimmed = raw.trim()
    if (trimmed.length < 2 || trimmed.first() != '{' || trimmed.last() != '}') return false
    // 优先走 Android 原生 org.json.JSONObject 完整语法校验，无 org.json 的独立 JVM 环境退化为平衡结构校验
    try {
        val cls = Class.forName("org.json.JSONObject")
        cls.getConstructor(String::class.java).newInstance(trimmed)
        return true
    } catch (_: ClassNotFoundException) {
        return hasBalancedJsonObjectStructure(trimmed)
    } catch (_: Throwable) {
        return false
    }
}

internal fun CoupleSyncChannelController.hasBalancedJsonObjectStructure(trimmed: String): Boolean {
    var depth = 0
    var inString = false
    var escaped = false
    for (i in trimmed.indices) {
        val ch = trimmed[i]
        if (inString) {
            if (escaped) {
                escaped = false
            } else if (ch == '\\') {
                escaped = true
            } else if (ch == '"') {
                inString = false
            }
            continue
        }
        when (ch) {
            '"' -> inString = true
            '{', '[' -> depth++
            '}', ']' -> {
                depth--
                if (depth < 0) return false
                if (depth == 0 && i != trimmed.lastIndex) return false
            }
        }
    }
    return !inString && depth == 0
}

internal fun CoupleSyncChannelController.renameAtomically(src: File, dst: File): Boolean {
    try {
        val osCls = Class.forName("android.system.Os")
        val renameMethod = osCls.getMethod("rename", String::class.java, String::class.java)
        renameMethod.invoke(null, src.absolutePath, dst.absolutePath)
        return true
    } catch (_: Throwable) {
    }
    return src.renameTo(dst)
}

internal fun CoupleSyncChannelController.handleSaveCoupleSpaceSnapshot(call: MethodCall): Map<String, Any> = withGateShared {
    val json = call.argument<String>("json")
        ?: throw IllegalArgumentException("Missing json for saveCoupleSpaceSnapshot")
    if (json.indexOf('\u0000') >= 0) {
        throw SecurityException("NUL byte rejected in couple space snapshot")
    }
    if (!isValidJsonObjectString(json)) {
        throw IllegalArgumentException("Malformed JSON object in saveCoupleSpaceSnapshot")
    }
    SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = json)
    val bytes = json.toByteArray(StandardCharsets.UTF_8)
    if (bytes.size > CoupleSyncChannelSpec.MAX_COUPLE_SPACE_SNAPSHOT_BYTES) {
        throw IllegalArgumentException(
            "Couple space snapshot exceeds ${CoupleSyncChannelSpec.MAX_COUPLE_SPACE_SNAPSHOT_BYTES} bytes",
        )
    }
    val dir = appContext.filesDir
    val targetFile = File(dir, CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME)
    synchronized(snapshotLock) {
        if (!dir.exists()) dir.mkdirs()
        writeBytesAtomically(targetFile, bytes, preserveHealthyBackup = true)
    }
    mapOf(
        "ok" to true,
        "path" to targetFile.absolutePath,
        "bytes" to bytes.size,
    )
}

internal fun CoupleSyncChannelController.handleLoadCoupleSpaceSnapshot(): Map<String, Any> = withGateShared {
    val dir = appContext.filesDir
    val targetFile = File(dir, CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME)
    val bakFile = File(dir, "${CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME}.bak")
    synchronized(snapshotLock) {
        // 优先主文件；若主文件缺失或崩溃截断损坏，自动回退读取健康的 `.bak` 容灾备份
        if (targetFile.isFile && targetFile.length() > 0L) {
            if (targetFile.length() > CoupleSyncChannelSpec.MAX_COUPLE_SPACE_SNAPSHOT_BYTES.toLong()) {
                throw IllegalStateException("Persisted couple space snapshot exceeds 8MB limit")
            }
            val primaryText = runCatching { targetFile.readText(StandardCharsets.UTF_8) }.getOrNull()
            if (primaryText != null && isValidJsonObjectString(primaryText)) {
                return@withGateShared mapOf(
                    "ok" to true,
                    "exists" to true,
                    "recoveredFromBackup" to false,
                    "json" to primaryText,
                )
            }
        }
        if (bakFile.isFile && bakFile.length() > 0L &&
            bakFile.length() <= CoupleSyncChannelSpec.MAX_COUPLE_SPACE_SNAPSHOT_BYTES.toLong()
        ) {
            val bakText = runCatching { bakFile.readText(StandardCharsets.UTF_8) }.getOrNull()
            if (bakText != null && isValidJsonObjectString(bakText)) {
                return@withGateShared mapOf(
                    "ok" to true,
                    "exists" to true,
                    "recoveredFromBackup" to true,
                    "json" to bakText,
                )
            }
        }
        mapOf(
            "ok" to true,
            "exists" to false,
            "recoveredFromBackup" to false,
            "json" to "",
        )
    }
}

internal fun CoupleSyncChannelController.clearCoupleSpaceSnapshotFiles() {
    val dir = appContext.filesDir
    val targetFile = File(dir, CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME)
    val bakFile = File(dir, "${CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME}.bak")
    synchronized(snapshotLock) {
        runCatching { if (targetFile.exists()) targetFile.delete() }
        runCatching { if (bakFile.exists()) bakFile.delete() }
        dir.listFiles()?.forEach { f ->
            if (f.isFile &&
                f.name.startsWith("${CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME}.") &&
                f.name.endsWith(".tmp")
            ) {
                runCatching { f.delete() }
            }
        }
    }
}

internal fun CoupleSyncChannelController.handleClearCoupleSpaceSnapshot(): Map<String, Any> = withGateShared {
    clearCoupleSpaceSnapshotFiles()
    mapOf("ok" to true)
}

internal fun CoupleSyncChannelController.resolveSafeSyncBlobFile(rawBlobHash: String?, rawTier: String?): Pair<String, File> {
    val tier = CoupleSyncChannelSpec.normalizeSyncBlobTierOrNull(rawTier)
        ?: throw SecurityException("Disallowed sync blob tier rejected")
    require(tier != "motion") { "Use the space-scoped motion channel" }
    val safeHash = CoupleSyncChannelSpec.sanitizeSyncBlobHashOrNull(rawBlobHash)
        ?: throw SecurityException("Unsafe or vault sync blobHash rejected")
    val rootDir = File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME)
    val tierDir = File(rootDir, tier)
    val tierCanonical = tierDir.canonicalFile
    val target = File(tierCanonical, "$safeHash.bin").canonicalFile
    if (target.parentFile != tierCanonical) {
        throw SecurityException("Sync blob path escaped sandbox directory")
    }
    return "${tier}_$safeHash" to target
}

internal fun CoupleSyncChannelController.isValidSyncVoiceAudioBytes(bytes: ByteArray): Boolean =
    CoupleSyncChannelSpec.isValidSyncVoiceAudioMagic(bytes)

internal fun CoupleSyncChannelController.handleWriteSyncBlob(call: MethodCall): Map<String, Any> = withGateShared {
    val blobHash = call.argument<String>("blobHash")
    val rawTier = call.argument<String>("tier")
    val normalizedTier = CoupleSyncChannelSpec.normalizeSyncBlobTierOrNull(rawTier)
        ?: throw SecurityException("Disallowed sync blob tier rejected")
    val bytes = requireBytesArg(call, "bytes", "bytesBase64")
    if (bytes.isEmpty()) {
        throw IllegalArgumentException("Sync blob must not be empty")
    }
    if (bytes.size > CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES) {
        throw IllegalArgumentException("Sync blob exceeds ${CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES} bytes")
    }
    val (lockKey, targetFile) = resolveSafeSyncBlobFile(blobHash, normalizedTier)
    val rawContentSha = (call.argument<String>("contentSha256")
        ?: call.argument<String>("expectedContentSha256"))?.trim().orEmpty()
    // 契约 A（分级 CAS + 严保 V11.5 缩略图魔数 + 音频魔数）：
    // 1) 若调用方显式传 contentSha256，所有层级一律强校实测 SHA-256 一致；
    // 2) tier == "original" 且 blobHash 为 64-hex 时强校实测 SHA-256 == blobHash；
    // 3) tier == "thumb" 时沿用 V11.5 CoupleSyncChannelSpec.isValidThumbnailImageMagic 强校图像魔数；
    // 4) tier == "voice" 时强校音频魔数。
    if (rawContentSha.isNotEmpty()) {
        val expectedContentSha = ThumbPyramidSpec.normalizeSha256OrNull(rawContentSha)
            ?: throw SecurityException("Malformed contentSha256 rejected")
        val actualSha = CoupleCryptoEngine.sha256Hex(bytes)
        if (!constantTimeEqualsAscii(actualSha, expectedContentSha)) {
            throw SecurityException("Sync blob content SHA-256 mismatch")
        }
    } else if (normalizedTier == "original") {
        val normalizedExpectedSha = blobHash?.let { ThumbPyramidSpec.normalizeSha256OrNull(it) }
        if (normalizedExpectedSha != null) {
            val actualSha = CoupleCryptoEngine.sha256Hex(bytes)
            if (!constantTimeEqualsAscii(actualSha, normalizedExpectedSha)) {
                throw SecurityException("Sync blob content SHA-256 mismatch")
            }
        }
    }
    if (normalizedTier == "thumb" && !CoupleSyncChannelSpec.isValidThumbnailImageMagic(bytes)) {
        throw SecurityException("Sync thumbnail blob has invalid image header magic")
    }
    if (normalizedTier == "voice" && !isValidSyncVoiceAudioBytes(bytes)) {
        throw SecurityException("Invalid voice audio magic header rejected")
    }
    synchronized(lockForSyncBlob(lockKey)) {
        val parent = targetFile.parentFile
        if (parent != null && !parent.exists()) {
            parent.mkdirs()
        }
        writeBytesAtomically(targetFile, bytes, preserveHealthyBackup = false)
    }
    evictSyncBlobsIfOverBudget(excludeCanonicalPath = targetFile.canonicalPath)
    mapOf(
        "ok" to true,
        "path" to targetFile.absolutePath,
        "bytes" to bytes.size,
    )
}

internal fun CoupleSyncChannelController.handleReadSyncBlob(call: MethodCall): Map<String, Any?> = withGateShared {
    val blobHash = call.argument<String>("blobHash")
    val tier = call.argument<String>("tier")
    val (lockKey, targetFile) = resolveSafeSyncBlobFile(blobHash, tier)
    synchronized(lockForSyncBlob(lockKey)) {
        if (!targetFile.isFile || targetFile.length() <= 0L) {
            return@withGateShared mapOf(
                "ok" to true,
                "exists" to false,
                "path" to targetFile.absolutePath,
                "bytes" to null,
            )
        }
        if (targetFile.length() > CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong()) {
            throw IllegalStateException("Sync blob file exceeds 32MB safety limit")
        }
        val bytes = targetFile.readBytes()
        runCatching { targetFile.setLastModified(System.currentTimeMillis()) }
        mapOf(
            "ok" to true,
            "exists" to true,
            "path" to targetFile.absolutePath,
            "bytes" to bytes,
        )
    }
}

internal fun CoupleSyncChannelController.handleResolveSyncBlobPath(call: MethodCall): Map<String, Any> = withGateShared {
    val blobHash = call.argument<String>("blobHash")
    val tier = call.argument<String>("tier")
    val (lockKey, targetFile) = resolveSafeSyncBlobFile(blobHash, tier)
    val exists = synchronized(lockForSyncBlob(lockKey)) {
        targetFile.isFile && targetFile.length() > 0L
    }
    mapOf(
        "ok" to true,
        "exists" to exists,
        "path" to targetFile.absolutePath,
    )
}

internal fun CoupleSyncChannelController.handleEvictSyncBlob(call: MethodCall): Map<String, Any> = withGateShared {
    val blobHash = call.argument<String>("blobHash")
    val rawTier = call.argument<String>("tier")
    var deletedCount = 0
    if (!rawTier.isNullOrBlank()) {
        val (lockKey, targetFile) = resolveSafeSyncBlobFile(blobHash, rawTier)
        synchronized(lockForSyncBlob(lockKey)) {
            if (targetFile.isFile && targetFile.delete()) deletedCount++
        }
    } else {
        for (tier in CoupleSyncChannelSpec.ALLOWED_SYNC_BLOB_TIERS) {
            val (lockKey, targetFile) = resolveSafeSyncBlobFile(blobHash, tier)
            synchronized(lockForSyncBlob(lockKey)) {
                if (targetFile.isFile && targetFile.delete()) deletedCount++
            }
        }
    }
    mapOf("ok" to true, "deletedFiles" to deletedCount)
}

internal fun CoupleSyncChannelController.clearSyncBlobsDir(): Int {
    val rootDir = File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME)
    var deleted = 0
    synchronized(syncBlobEvictLock) {
        if (rootDir.exists()) {
            rootDir.walkBottomUp().forEach { f ->
                if (f != rootDir) {
                    val wasFile = f.isFile
                    if (runCatching { f.delete() }.getOrDefault(false) && wasFile) {
                        deleted++
                    }
                }
            }
        }
    }
    return deleted
}

internal fun CoupleSyncChannelController.handleClearSyncBlobs(): Map<String, Any> = withGateShared {
    val deleted = clearSyncBlobsDir()
    mapOf("ok" to true, "deletedFiles" to deleted)
}

/** Temporary exemption from LRU only. Explicit deletion and unbinding still win. */
internal fun CoupleSyncChannelController.handleMigrationPins(call: MethodCall): Boolean = withGateShared {
    val hashes = requireNotNull(call.argument<List<String>>("originals"))
    val names = hashes.mapTo(mutableSetOf()) {
        requireNotNull(ThumbPyramidSpec.normalizeSha256OrNull(it)) + ".bin"
    }
    synchronized(syncBlobEvictLock) {
        migrationOriginals = names
        if (names.isEmpty()) evictSyncBlobsIfOverBudget(null)
    }
    true
}

internal fun CoupleSyncChannelController.evictSyncBlobsIfOverBudget(excludeCanonicalPath: String?) {
    synchronized(syncBlobEvictLock) {
        val rootDir = File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME)
        if (!rootDir.isDirectory) return
        val files = ArrayList<File>()
        var totalBytes = 0L
        val nowMs = System.currentTimeMillis()
        rootDir.walkTopDown().forEach { f ->
            if (!f.isFile) return@forEach
            if (f.name.endsWith(".tmp") && (nowMs - f.lastModified()) > 120_000L) {
                runCatching { f.delete() }
                return@forEach
            }
            if (f.name.endsWith(".bin") || (f.parentFile?.name == "motion" && f.name.endsWith(".motion.mp4"))) {
                if (f.parentFile?.name == "original" && f.name in migrationOriginals) return@forEach
                if (f.parentFile?.name == "motion" && f.name.removeSuffix(".motion.mp4") + ".bin" in migrationOriginals) return@forEach
                files.add(f)
                totalBytes += f.length().coerceAtLeast(0L)
            }
        }
        if (totalBytes <= CoupleSyncChannelSpec.MAX_SYNC_BLOBS_TOTAL_BYTES) return
        val targetBytes = (CoupleSyncChannelSpec.MAX_SYNC_BLOBS_TOTAL_BYTES / 100L) * 80L
        files.sortBy { it.lastModified() }
        for (f in files) {
            if (totalBytes <= targetBytes) break
            val canonical = runCatching { f.canonicalPath }.getOrNull()
            if (canonical != null && canonical == excludeCanonicalPath) continue
            val len = f.length().coerceAtLeast(0L)
            if (runCatching { f.delete() }.getOrDefault(false)) {
                totalBytes = (totalBytes - len).coerceAtLeast(0L)
            }
        }
    }
}

internal fun CoupleSyncChannelController.handleBuildSyncMediaBytes(call: MethodCall): Map<String, Any> = withGateShared {
    val rawPath = call.argument<String>("path")?.trim().orEmpty()
    val rawTier = call.argument<String>("tier")
    val tier = CoupleSyncChannelSpec.normalizeSyncBlobTierOrNull(rawTier)
        ?: throw SecurityException("Disallowed sync media tier rejected")
    require(tier != "motion")
    val maxEdge = (call.argument<Number>("maxEdge")?.toInt()
        ?: CoupleSyncChannelSpec.DEFAULT_SYNC_THUMB_MAX_EDGE).coerceIn(64, 2048)
    val quality = (call.argument<Number>("quality")?.toInt()
        ?: CoupleSyncChannelSpec.DEFAULT_SYNC_THUMB_QUALITY).coerceIn(30, 100)

    // 契约 4：彻底收窄白名单至显式公开媒体子目录，封死对密钥种子/状态JSON/暗室暂存/备份目录的任意直读
    val allowedRoots = if (tier == "voice") allowedPublicVoiceRoots() else allowedPublicPhotoRoots()
    val sourceCanonicalRaw = runCatching { File(rawPath).canonicalPath }.getOrNull()
    val sourceCanonicalForCheck = sourceCanonicalRaw?.replace(File.separatorChar, '/')
    if (sourceCanonicalRaw == null ||
        sourceCanonicalForCheck == null ||
        !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(rawPath) ||
        !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(sourceCanonicalForCheck, allowedRoots)
    ) {
        throw SecurityException("Blocked vault, traversal, or out-of-sandbox path in buildSyncMediaBytes")
    }
    val sourceFile = File(sourceCanonicalRaw)
    if (!sourceFile.isFile || !sourceFile.canRead() || sourceFile.length() <= 0L) {
        throw IllegalArgumentException("Source media file is missing or unreadable")
    }

    if (tier == "thumb") {
        if (sourceFile.length() > CoupleSyncChannelSpec.MAX_SYNC_THUMB_SOURCE_BYTES) {
            throw IllegalArgumentException("Source image exceeds maximum size for thumbnail encoding")
        }
        val outBytes = encodeSyncThumbWebpBytes(sourceFile, maxEdge, quality)
            ?: throw IllegalStateException("Failed to decode or compress thumbnail WebP bytes")
        val sha256 = CoupleCryptoEngine.sha256Hex(outBytes)
        return@withGateShared mapOf(
            "ok" to true,
            "bytes" to outBytes,
            "sha256" to sha256,
            "mimeType" to "image/webp",
            "sizeBytes" to outBytes.size,
        )
    }

    if (!CoupleSyncChannelSpec.isAllowedRawSyncMediaFileName(sourceFile.name, tier)) {
        throw SecurityException("Blocked disallowed raw sync media file type")
    }
    if (sourceFile.length() > CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong()) {
        throw IllegalArgumentException(
            "Sync media file exceeds ${CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES} bytes limit",
        )
    }
    val outBytes = sourceFile.readBytes()
    val sha256 = CoupleCryptoEngine.sha256Hex(outBytes)
    val header = if (outBytes.size > 16) outBytes.copyOf(16) else outBytes
    val mimeType = CoupleSyncChannelSpec.inferSyncMediaMimeType(tier, sourceFile.name, header)
    mapOf(
        "ok" to true,
        "bytes" to outBytes,
        "sha256" to sha256,
        "mimeType" to mimeType,
        "sizeBytes" to outBytes.size,
    )
}


/**
 * B-03：原生端「读缓存/源媒体 -> Keystore 加密」一体化零往返管道，
 * 彻底消除 20MB 明文原图先跨 MethodChannel 到 Dart 再跨回 Kotlin 加密的 2 次全量拷贝。
 */
internal fun CoupleSyncChannelController.handleReadAndEncryptSyncBlob(call: MethodCall): Map<String, Any?> = withGateShared {
    val rawBlobHash = (call.argument<String>("blobHash") ?: call.argument<String>("blobSha256"))
        ?.trim()
        ?.takeIf { it.isNotEmpty() }
        ?: throw IllegalArgumentException("Missing blobHash")
    val normalizedTier = CoupleSyncChannelSpec.normalizeSyncBlobTierOrNull(call.argument<String>("tier"))
        ?: throw SecurityException("Disallowed sync media tier rejected")
    require(normalizedTier != "motion") { "Use the space-scoped motion channel" }
    val canonicalBlobSha = CoupleCryptoEngine.deriveLogicalBlobSha256(rawBlobHash)
    val key = resolveChunkAesKey32(call)

    var plainBytes: ByteArray? = null
    try {
        // 1. 优先命中本地 sync_blobs 缓存
        runCatching {
            val (lockKey, cachedFile) = resolveSafeSyncBlobFile(rawBlobHash, normalizedTier)
            synchronized(lockForSyncBlob(lockKey)) {
                if (cachedFile.isFile &&
                    cachedFile.length() in 1L..CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong()
                ) {
                    plainBytes = cachedFile.readBytes()
                    runCatching { cachedFile.setLastModified(System.currentTimeMillis()) }
                }
            }
        }

        // 2. 缓存未命中时按严格公开媒体沙箱读取 assetPath
        val rawAssetPath = call.argument<String>("assetPath")?.trim().orEmpty()
        if (plainBytes?.isNotEmpty() != true && rawAssetPath.isNotEmpty()) {
            val allowedRoots = if (normalizedTier == "voice") allowedPublicVoiceRoots() else allowedPublicPhotoRoots()
            val sourceCanonicalRaw = runCatching { File(rawAssetPath).canonicalPath }.getOrNull()
            val sourceCanonicalForCheck = sourceCanonicalRaw?.replace(File.separatorChar, '/')
            if (sourceCanonicalRaw == null ||
                sourceCanonicalForCheck == null ||
                !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(rawAssetPath) ||
                !CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(sourceCanonicalForCheck, allowedRoots)
            ) {
                throw SecurityException("Blocked vault, traversal, or out-of-sandbox path in readAndEncryptSyncBlob")
            }
            val sourceFile = File(sourceCanonicalRaw)
            if (sourceFile.isFile && sourceFile.canRead() && sourceFile.length() > 0L) {
                if (normalizedTier == "thumb") {
                    if (sourceFile.length() > CoupleSyncChannelSpec.MAX_SYNC_THUMB_SOURCE_BYTES) {
                        throw IllegalArgumentException("Source image exceeds maximum size for thumbnail encoding")
                    }
                    val maxEdge = (call.argument<Number>("maxEdge")?.toInt()
                        ?: CoupleSyncChannelSpec.DEFAULT_SYNC_THUMB_MAX_EDGE).coerceIn(64, 2048)
                    val quality = (call.argument<Number>("quality")?.toInt()
                        ?: CoupleSyncChannelSpec.DEFAULT_SYNC_THUMB_QUALITY).coerceIn(30, 100)
                    plainBytes = encodeSyncThumbWebpBytes(sourceFile, maxEdge, quality)
                } else {
                    if (!CoupleSyncChannelSpec.isAllowedRawSyncMediaFileName(sourceFile.name, normalizedTier)) {
                        throw SecurityException("Blocked disallowed raw sync media file type")
                    }
                    if (sourceFile.length() > CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong()) {
                        throw IllegalArgumentException("Sync media file exceeds ${CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES} bytes")
                    }
                    plainBytes = sourceFile.readBytes()
                }
            }
        }

        val resolvedPlain = plainBytes
        if (resolvedPlain == null || resolvedPlain.isEmpty()) {
            return@withGateShared mapOf("ok" to false, "exists" to false)
        }
        val plainSha256 = CoupleCryptoEngine.sha256Hex(resolvedPlain)
        val encrypted = CoupleCryptoEngine.encryptChunk(
            key32 = key,
            blobSha256 = canonicalBlobSha,
            chunkIndex = 0,
            plaintextChunk = resolvedPlain,
        )
        mapOf(
            "ok" to true,
            "exists" to true,
            "encryptedBytes" to encrypted,
            "sha256" to plainSha256,
            "byteLength" to resolvedPlain.size,
        )
    } finally {
        CoupleCryptoEngine.zeroize(key)
        plainBytes?.let { CoupleCryptoEngine.zeroize(it) }
    }
}


/**
 * B-03：原生端「Keystore 解密 -> C/JVM SHA-256 & 魔数强校验 -> 原子写入 sync_blobs」一体化零往返管道，
 * 同时兼容 `encryptedFilePath`（流式 WYSF / 单信封零内存峰值落盘）与 `encryptedBytes`（消除明文往返 Dart 及 Dart UI 线程 SHA-256）。
 */
internal fun CoupleSyncChannelController.handleDecryptAndWriteSyncBlob(call: MethodCall): Map<String, Any> = withGateShared {
    val rawBlobHash = (call.argument<String>("blobHash") ?: call.argument<String>("blobSha256"))
        ?.trim()
        ?.takeIf { it.isNotEmpty() }
        ?: throw IllegalArgumentException("Missing blobHash / blobSha256")
    val normalizedTier = CoupleSyncChannelSpec.normalizeSyncBlobTierOrNull(call.argument<String>("tier"))
        ?: throw SecurityException("Disallowed sync blob tier rejected")
    val canonicalBlobSha = CoupleCryptoEngine.deriveLogicalBlobSha256(rawBlobHash)
    val key = resolveChunkAesKey32(call)
    val (lockKey, targetFile) = resolveSafeSyncBlobFile(rawBlobHash, normalizedTier)
    val verifyOriginalSha = call.argument<Boolean>("verifyOriginalSha256") ?: (normalizedTier == "original")
    val explicitExpectedSha = (call.argument<String>("contentSha256")
        ?: call.argument<String>("expectedContentSha256"))
        ?.trim()
        ?.takeIf { it.isNotEmpty() }
        ?.let {
            ThumbPyramidSpec.normalizeSha256OrNull(it)
                ?: throw SecurityException("Malformed contentSha256 rejected")
        }
        ?: if (verifyOriginalSha && normalizedTier == "original") {
            ThumbPyramidSpec.normalizeSha256OrNull(rawBlobHash)
        } else {
            null
        }

    val rawEncFilePath = call.argument<String>("encryptedFilePath")?.trim().orEmpty()
    try {
        if (rawEncFilePath.isNotEmpty()) {
            val stagingRoot = File(appContext.cacheDir, CoupleSyncChannelSpec.SYNC_ENCRYPTED_STAGING_DIR_NAME)
            val encFile = CoupleSyncChannelSpec.resolveAuthorizedSyncStagingSourceFile(
                allowedStagingRoot = stagingRoot,
                rawPath = rawEncFilePath,
            )
            val magicValidator: (ByteArray) -> Unit = { headerBytes ->
                CoupleSyncChannelSpec.validateSyncBlobMagicHeader(normalizedTier, headerBytes)
            }
            val stats = synchronized(lockForSyncBlob(lockKey)) {
                try {
                    CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                        key32 = key,
                        blobSha256 = canonicalBlobSha,
                        sourceFile = encFile,
                        destFile = targetFile,
                        expectedPlainSha256 = explicitExpectedSha,
                        maxPlaintextBytes = CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong(),
                        headerValidator = magicValidator,
                    )
                } catch (firstErr: Throwable) {
                    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
                    if (spaceId.isNotEmpty() && optionalBytesArg(call, "key", "keyBase64") == null &&
                        firstErr is java.security.GeneralSecurityException
                    ) {
                        val storedMaster = loadStoredSpaceMasterKeyBytes(spaceId)
                        if (storedMaster != null) {
                            val keyVersion = call.argument<Number>("keyVersion")?.toInt() ?: 1
                            val legacyKey = deriveLegacySpaceAesKey32(storedMaster, keyVersion)
                            try {
                                CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                                    key32 = legacyKey,
                                    blobSha256 = canonicalBlobSha,
                                    sourceFile = encFile,
                                    destFile = targetFile,
                                    expectedPlainSha256 = explicitExpectedSha,
                                    maxPlaintextBytes = CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong(),
                                    headerValidator = magicValidator,
                                )
                            } finally {
                                CoupleCryptoEngine.zeroize(storedMaster, legacyKey)
                            }
                        } else {
                            throw firstErr
                        }
                    } else {
                        throw firstErr
                    }
                }
            }
            evictSyncBlobsIfOverBudget(excludeCanonicalPath = targetFile.canonicalPath)
            return@withGateShared mapOf(
                "ok" to true,
                "path" to targetFile.absolutePath,
                "contentSha256" to stats.plaintextSha256,
                "bytes" to stats.plaintextBytes.toInt(),
            )
        }

        val encrypted = optionalBytesArg(call, "encryptedBytes", "encryptedBytesBase64")
            ?: optionalBytesArg(call, "encryptedChunk", "encryptedChunkBase64")
            ?: requireBytesArg(call, "chunk", "chunkBase64")
        val plaintext = try {
            CoupleCryptoEngine.decryptChunk(
                key32 = key,
                blobSha256 = canonicalBlobSha,
                chunkIndex = 0,
                encryptedChunk = encrypted,
            )
        } catch (firstErr: Throwable) {
            val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
            if (spaceId.isNotEmpty() && optionalBytesArg(call, "key", "keyBase64") == null) {
                val storedMaster = loadStoredSpaceMasterKeyBytes(spaceId)
                if (storedMaster != null) {
                    val keyVersion = call.argument<Number>("keyVersion")?.toInt() ?: 1
                    val legacyKey = deriveLegacySpaceAesKey32(storedMaster, keyVersion)
                    try {
                        CoupleCryptoEngine.decryptChunk(
                            key32 = legacyKey,
                            blobSha256 = canonicalBlobSha,
                            chunkIndex = 0,
                            encryptedChunk = encrypted,
                        )
                    } finally {
                        CoupleCryptoEngine.zeroize(storedMaster, legacyKey)
                    }
                } else {
                    throw firstErr
                }
            } else {
                throw firstErr
            }
        }
        try {
            if (plaintext.isEmpty()) {
                throw IllegalArgumentException("Decrypted sync blob must not be empty")
            }
            if (plaintext.size > CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES) {
                throw IllegalArgumentException("Decrypted sync blob exceeds ${CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES} bytes")
            }
            val actualSha = CoupleCryptoEngine.sha256Hex(plaintext)
            if (explicitExpectedSha != null && !constantTimeEqualsAscii(actualSha, explicitExpectedSha)) {
                throw SecurityException("Sync blob content SHA-256 mismatch")
            }
            CoupleSyncChannelSpec.validateSyncBlobMagicHeader(normalizedTier, plaintext)
            synchronized(lockForSyncBlob(lockKey)) {
                val parent = targetFile.parentFile
                if (parent != null && !parent.exists()) {
                    parent.mkdirs()
                }
                writeBytesAtomically(targetFile, plaintext, preserveHealthyBackup = false)
            }
            evictSyncBlobsIfOverBudget(excludeCanonicalPath = targetFile.canonicalPath)
            mapOf(
                "ok" to true,
                "path" to targetFile.absolutePath,
                "contentSha256" to actualSha,
                "bytes" to plaintext.size,
            )
        } finally {
            CoupleCryptoEngine.zeroize(plaintext)
        }
    } finally {
        CoupleCryptoEngine.zeroize(key)
    }
}

internal fun CoupleSyncChannelController.encodeSyncThumbWebpBytes(sourceFile: File, maxEdge: Int, quality: Int): ByteArray? {
    var decoded: Bitmap? = null
    var transformed: Bitmap? = null
    return try {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(sourceFile.absolutePath, bounds)
        val rawW = bounds.outWidth
        val rawH = bounds.outHeight
        if (rawW <= 0 || rawH <= 0) return null
        if (rawW.toLong() * rawH.toLong() > CoupleSyncChannelSpec.MAX_SYNC_THUMB_TOTAL_PIXELS) {
            return null
        }

        val sampleSize = ThumbPyramidSpec.computeInSampleSize(rawW, rawH, maxEdge)
        decoded = BitmapFactory.decodeFile(
            sourceFile.absolutePath,
            BitmapFactory.Options().apply {
                inSampleSize = sampleSize
                inPreferredConfig = Bitmap.Config.ARGB_8888
            },
        ) ?: return null

        val orientation = try {
            ExifInterface(sourceFile.absolutePath).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
        } catch (_: Throwable) {
            ExifInterface.ORIENTATION_NORMAL
        }
        transformed = transformSyncThumbBitmap(decoded, orientation, maxEdge)
        if (transformed !== decoded) {
            decoded.recycle()
            decoded = null
        }

        val compressFormat = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Bitmap.CompressFormat.WEBP_LOSSY
        } else {
            @Suppress("DEPRECATION")
            Bitmap.CompressFormat.WEBP
        }
        val baos = ByteArrayOutputStream(16 * 1024)
        if (!transformed.compress(compressFormat, quality, baos)) {
            return null
        }
        baos.toByteArray()
    } catch (_: Throwable) {
        null
    } finally {
        runCatching { transformed?.recycle() }
        runCatching { decoded?.recycle() }
    }
}

internal fun CoupleSyncChannelController.transformSyncThumbBitmap(source: Bitmap, orientation: Int, maxEdge: Int): Bitmap {
    val matrix = Matrix()
    var rotatedQuarterTurn = false
    when (orientation) {
        ExifInterface.ORIENTATION_ROTATE_90 -> {
            matrix.postRotate(90f)
            rotatedQuarterTurn = true
        }
        ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
        ExifInterface.ORIENTATION_ROTATE_270 -> {
            matrix.postRotate(270f)
            rotatedQuarterTurn = true
        }
        ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
        ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
        ExifInterface.ORIENTATION_TRANSPOSE -> {
            matrix.postRotate(90f)
            matrix.postScale(-1f, 1f)
            rotatedQuarterTurn = true
        }
        ExifInterface.ORIENTATION_TRANSVERSE -> {
            matrix.postRotate(270f)
            matrix.postScale(-1f, 1f)
            rotatedQuarterTurn = true
        }
    }
    val orientedW = if (rotatedQuarterTurn) source.height else source.width
    val orientedH = if (rotatedQuarterTurn) source.width else source.height
    val (scaledW, scaledH) = ThumbPyramidSpec.computeScaledDimensions(orientedW, orientedH, maxEdge)
    val scaleX = scaledW.toFloat() / orientedW.coerceAtLeast(1).toFloat()
    val scaleY = scaledH.toFloat() / orientedH.coerceAtLeast(1).toFloat()
    val finalScale = minOf(scaleX, scaleY)
    if (finalScale < 0.999f) {
        matrix.postScale(finalScale, finalScale)
    }
    return if (matrix.isIdentity) {
        source
    } else {
        Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
    }
}

internal fun CoupleSyncChannelController.writeBytesAtomically(
    targetFile: File,
    bytes: ByteArray,
    preserveHealthyBackup: Boolean = false,
) {
    val parent = targetFile.parentFile ?: appContext.filesDir
    val tmpFile = File(parent, "${targetFile.name}.${tempFileSeq.incrementAndGet()}.${System.nanoTime()}.tmp")
    val backupFile = File(parent, "${targetFile.name}.bak")
    var committed = false
    var movedBackup = false
    try {
        FileOutputStream(tmpFile).use { out ->
            out.write(bytes)
            out.flush()
            runCatching { out.fd.sync() }
        }
        if (preserveHealthyBackup && targetFile.isFile && targetFile.length() > 0L) {
            movedBackup = renameAtomically(targetFile, backupFile)
            if (!movedBackup) {
                movedBackup = runCatching {
                    if (backupFile.exists()) backupFile.delete()
                    targetFile.renameTo(backupFile)
                }.getOrDefault(false)
            }
        }
        val replaced = renameAtomically(tmpFile, targetFile)
        if (!replaced) {
            throw IOException("Failed to atomically commit ${targetFile.name}")
        }
        committed = true
        // preserveHealthyBackup == true 时保留 .bak 供崩溃容灾回退，不删 .bak
    } catch (t: Throwable) {
        if (movedBackup && !targetFile.exists() && backupFile.exists()) {
            runCatching { renameAtomically(backupFile, targetFile) }
        }
        throw t
    } finally {
        if (!committed) {
            runCatching { tmpFile.delete() }
        }
    }
}

internal fun CoupleSyncChannelController.handleSyncStaging(call: MethodCall): Any = withGateShared {
    if (call.method == "pruneExpiredSyncStaging") return@withGateShared stagingPool.prune()
    val append = call.method == "appendSyncStagingChunk"
    stagingPool.process(
        key = requireNotNull(call.argument<String>("key")),
        total = requireNotNull(call.argument<Int>("totalBytes")),
        width = requireNotNull(call.argument<Int>("chunkBytes")),
        cipher = requireNotNull(call.argument<String>("cipherSha256")),
        index = if (append) requireNotNull(call.argument<Int>("partIndex")) else null,
        chunk = if (append) requireNotNull(call.argument<ByteArray>("data")) else null,
        finish = !append && call.argument<Boolean>("finish") == true,
    )
}
