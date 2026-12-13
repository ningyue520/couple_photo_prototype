package com.withyou.couple_photo_prototype

import android.content.Context
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.RejectedExecutionException
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.ExclusiveBindingLockedException
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.TAG
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.WEBDAV_KEYSTORE_ALIAS
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.MAX_INFLIGHT_EVENT_BYTES
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.EVENT_BACKPRESSURE_WAIT_MAX_MS
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.EVENT_BACKPRESSURE_POLL_SLICE_MS

// =========================================================================
// 5. WebDAV 异地零知识加密同步方法实现
// =========================================================================
internal fun CoupleSyncChannelController.handleSaveWebDavConfig(call: MethodCall): Map<String, Any?> {
    val endpointUrl = call.argument<String>("endpointUrl")
        ?: throw IllegalArgumentException("Missing endpointUrl")
    val rootFolder = call.argument<String>("rootFolder")
        ?: call.argument<String>("remoteBasePath")
        ?: call.argument<String>("webdavRootPath")
        ?: WebDavSyncSpec.DEFAULT_ROOT_FOLDER
    val username = call.argument<String>("username")
        ?: throw IllegalArgumentException("Missing username")
    val password = call.argument<String>("password")
        ?: throw IllegalArgumentException("Missing password")
    val presetId = call.argument<String>("presetId")
        ?: WebDavSyncSpec.WebDavPresetId.CUSTOM.wireValue
    val allowPrivateLanHttps = call.argument<Boolean>("allowPrivateLanHttps") ?: false
    val commitGeneration = extractOptionalLongArg(call, "commitGeneration", "saveEpoch")
    val expectedRevision = extractOptionalLongArg(call, "expectedRevision")

    val saveRes = webDavController.saveConfigGuarded(
        endpointUrl = endpointUrl,
        rootFolder = rootFolder,
        username = username,
        password = password,
        presetId = presetId,
        allowPrivateLanHttps = allowPrivateLanHttps,
        commitGeneration = commitGeneration,
        expectedRevision = expectedRevision,
    )
    if (saveRes.ok && !saveRes.staleCommit) {
        val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
        if (spaceId.isNotEmpty()) {
            activeWebDavSpaceId = spaceId
        }
    }
    val out = LinkedHashMap<String, Any?>()
    out["ok"] = saveRes.ok
    out["staleCommit"] = saveRes.staleCommit
    if (saveRes.errorCode != null) {
        out["errorCode"] = saveRes.errorCode
    }
    if (saveRes.errorMessage != null) {
        out["errorMessage"] = saveRes.errorMessage
    }
    if (saveRes.commitGeneration != null) {
        out["commitGeneration"] = saveRes.commitGeneration
    }
    out["committedGeneration"] = saveRes.committedGeneration
    out["configRevision"] = saveRes.configRevision
    return out
}

internal fun CoupleSyncChannelController.handleWebDavEnsureDirs(call: MethodCall): Map<String, Any?> {
    val memberId = call.argument<String>("memberId")?.trim().orEmpty()
    val res = webDavController.ensureRemoteDirectories(memberId)
    return mapOf(
        "ok" to res.ok,
        "statusCode" to res.statusCode,
        "errorCode" to res.errorCode,
        "errorMessage" to res.errorMessage,
        "sentBytes" to res.sentBytes,
        "receivedBytes" to res.receivedBytes,
        "bytesSent" to res.sentBytes,
        "bytesReceived" to res.receivedBytes,
    )
}

internal fun CoupleSyncChannelController.handleProbeWebDavCredentials(call: MethodCall): Map<String, Any?> =
    executeWebDavProbeCall(call)

internal fun CoupleSyncChannelController.executeWebDavProbeCall(call: MethodCall): Map<String, Any?> {
    val endpointUrl = (call.argument<String>("endpointUrl")
        ?: call.argument<String>("webdavBaseUrl")
        ?: call.argument<String>("url")
        ?: "").trim()
    val username = (call.argument<String>("username")
        ?: call.argument<String>("webdavUsername")
        ?: "").trim()
    val password = call.argument<String>("password")
        ?: call.argument<String>("webdavPassword")
        ?: ""
    val rootFolder = call.argument<String>("rootFolder")
        ?: call.argument<String>("remoteBasePath")
        ?: call.argument<String>("webdavRootPath")
        ?: WebDavSyncSpec.DEFAULT_ROOT_FOLDER
    val allowPrivateLanHttps = call.argument<Boolean>("allowPrivateLanHttps") ?: false
    val ensureDirs = call.argument<Boolean>("ensureDirs") ?: false
    val memberId = call.argument<String>("memberId")?.trim().orEmpty()

    if (endpointUrl.isEmpty()) {
        return mapOf(
            "ok" to false,
            "statusCode" to 0,
            "errorCode" to WebDavSyncSpec.ERROR_CODE_INVALID_ENDPOINT,
            "errorMessage" to "Missing endpointUrl for WebDAV probe",
            "probeOnly" to true,
            "sentBytes" to 0L,
            "receivedBytes" to 0L,
            "bytesSent" to 0L,
            "bytesReceived" to 0L,
        )
    }
    if (username.isEmpty() || password.isEmpty()) {
        return mapOf(
            "ok" to false,
            "statusCode" to 0,
            "errorCode" to WebDavSyncSpec.ERROR_CODE_INVALID_CREDENTIALS,
            "errorMessage" to "Missing username or password for WebDAV probe",
            "probeOnly" to true,
            "sentBytes" to 0L,
            "receivedBytes" to 0L,
            "bytesSent" to 0L,
            "bytesReceived" to 0L,
        )
    }

    val res = webDavController.probeConnection(
        endpointUrl = endpointUrl,
        username = username,
        password = password,
        rootFolder = rootFolder,
        allowPrivateLanHttps = allowPrivateLanHttps,
        ensureDirs = ensureDirs,
        memberId = memberId,
    )
    return mapOf(
        "ok" to res.ok,
        "statusCode" to res.statusCode,
        "errorCode" to res.errorCode,
        "errorMessage" to res.errorMessage,
        "probeOnly" to true,
        "sentBytes" to res.sentBytes,
        "receivedBytes" to res.receivedBytes,
        "bytesSent" to res.sentBytes,
        "bytesReceived" to res.receivedBytes,
    )
}

internal fun CoupleSyncChannelController.handleTestWebDavConnection(call: MethodCall): Map<String, Any?> {
    if (call.argument<Boolean>("probeOnly") == true) {
        return executeWebDavProbeCall(call)
    }
    val requestSpaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val ensureDirs = call.argument<Boolean>("ensureDirs") ?: false
    val memberId = call.argument<String>("memberId")?.trim().orEmpty()
    if (ensureDirs && memberId.isNotEmpty()) {
        val ensured = webDavController.ensureRemoteDirectories(memberId)
        if (ensured.ok && requestSpaceId.isNotEmpty()) {
            activeWebDavSpaceId = requestSpaceId
        }
        return mapOf(
            "ok" to ensured.ok,
            "statusCode" to ensured.statusCode,
            "errorCode" to ensured.errorCode,
            "errorMessage" to ensured.errorMessage,
            "sentBytes" to ensured.sentBytes,
            "receivedBytes" to ensured.receivedBytes,
            "bytesSent" to ensured.sentBytes,
            "bytesReceived" to ensured.receivedBytes,
        )
    }
    val res = webDavController.testConnection()
    if (res.ok && requestSpaceId.isNotEmpty()) {
        activeWebDavSpaceId = requestSpaceId
    }
    return mapOf(
        "ok" to res.ok,
        "statusCode" to res.statusCode,
        "errorCode" to res.errorCode,
        "errorMessage" to res.errorMessage,
        "sentBytes" to res.sentBytes,
        "receivedBytes" to res.receivedBytes,
        "bytesSent" to res.sentBytes,
        "bytesReceived" to res.receivedBytes,
    )
}

internal fun CoupleSyncChannelController.handleWebDavListOps(call: MethodCall): Map<String, Any?> {
    val kind = call.argument<String>("kind")?.trim()?.lowercase(Locale.US) ?: "ops"
    if (kind == "blobs" || kind == "blob") {
        val res = webDavController.listBlobs()
        val entries = (res.data ?: emptyList()).map { entry ->
            mapOf(
                "href" to entry.href,
                "decodedPath" to entry.decodedPath,
                "name" to entry.normalizedName,
                "isCollection" to entry.isCollection,
                "contentLength" to entry.contentLength,
                "etag" to entry.etag,
                "lastModified" to entry.lastModified,
            )
        }
        return mapOf(
            "ok" to res.ok,
            "statusCode" to res.statusCode,
            "entries" to entries,
            "errorCode" to res.errorCode,
            "errorMessage" to res.errorMessage,
            "sentBytes" to res.sentBytes,
            "receivedBytes" to res.receivedBytes,
            "bytesSent" to res.sentBytes,
            "bytesReceived" to res.receivedBytes,
        )
    }

    val memberId = call.argument<String>("memberId")?.trim().orEmpty()
    val selfMemberId = call.argument<String>("selfMemberId")?.trim().orEmpty()
    val partnerMemberId = call.argument<String>("partnerMemberId")?.trim().orEmpty()
    val includeSelfMember = call.argument<Boolean>("includeSelfMember") ?: true
    val targetMembers = CoupleSyncChannelSpec.resolveWebDavOpListTargetMembers(
        memberId = memberId,
        selfMemberId = selfMemberId,
        partnerMemberId = partnerMemberId,
        includeSelfMember = includeSelfMember,
    )
    if (targetMembers.isEmpty()) {
        throw IllegalArgumentException("Missing memberId / selfMemberId / partnerMemberId for webDavListOps")
    }

    var totalSent = 0L
    var totalRecv = 0L
    var lastStatus = 200
    var firstHardError: String? = null
    var firstHardErrorCode: String? = null
    var firstHardStatus: Int? = null
    val failedMembers = ArrayList<String>()
    var anyOk = false
    val seenRelativePaths = HashSet<String>()
    val mergedEntries = ArrayList<Map<String, Any?>>()
    val observedMemberDirs = LinkedHashSet<String>()

    // 契约 B：枚举远端 ops/ 根目录真实成员子目录，支撑 Dart 侧 1v1 防第 3 成员审计（THIRD_PARTY_MEMBER_DETECTED）
    val opsDirsRes = webDavController.listOpsMemberDirectories()
    totalSent += opsDirsRes.sentBytes
    totalRecv += opsDirsRes.receivedBytes
    if (opsDirsRes.ok && opsDirsRes.data != null) {
        observedMemberDirs.addAll(opsDirsRes.data)
    }

    for (target in targetMembers) {
        val res = webDavController.listOpLogs(target)
        totalSent += res.sentBytes
        totalRecv += res.receivedBytes
        lastStatus = res.statusCode
        if (res.ok) {
            anyOk = true
            observedMemberDirs.add(target)
            for (entry in res.data ?: emptyList()) {
                val relativePath = "${WebDavSyncSpec.OPS_DIR}/$target/${entry.normalizedName}"
                if (!seenRelativePaths.add(relativePath)) continue
                val cursor = entry.normalizedName.removeSuffix(WebDavSyncSpec.ENC_EXTENSION)
                mergedEntries.add(
                    mapOf(
                        "memberId" to target,
                        "cursor" to cursor,
                        "relativePath" to relativePath,
                        "href" to entry.href,
                        "decodedPath" to entry.decodedPath,
                        "name" to entry.normalizedName,
                        "isCollection" to entry.isCollection,
                        "contentLength" to entry.contentLength,
                        "etag" to entry.etag,
                        "lastModified" to entry.lastModified,
                    ),
                )
            }
        } else if (res.statusCode == 404) {
            // 对端尚未建目录返回 404 视为该成员目录为空，不误判为硬故障
            anyOk = true
        } else {
            failedMembers.add(target)
            if (firstHardError == null) {
                firstHardError = res.errorMessage ?: "WebDAV PROPFIND failed for $target (HTTP ${res.statusCode})"
                firstHardErrorCode = res.errorCode ?: WebDavSyncSpec.classifyHttpStatusErrorCode(res.statusCode)
                firstHardStatus = res.statusCode
            }
        }
    }
    val overallOk = failedMembers.isEmpty() && anyOk
    return mapOf(
        "ok" to overallOk,
        "statusCode" to (firstHardStatus ?: lastStatus),
        "entries" to mergedEntries,
        "memberDirectories" to observedMemberDirs.toList(),
        "listedMembers" to targetMembers,
        "failedMembers" to failedMembers,
        "errorCode" to if (overallOk) null else firstHardErrorCode,
        "errorMessage" to if (overallOk) null else firstHardError,
        "sentBytes" to totalSent,
        "receivedBytes" to totalRecv,
        "bytesSent" to totalSent,
        "bytesReceived" to totalRecv,
    )
}

internal fun CoupleSyncChannelController.handleWebDavPutEncrypted(call: MethodCall): Map<String, Any?> {
    val requestedSpaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val currentWebDavSpaceId = activeWebDavSpaceId
    if (requestedSpaceId.isNotEmpty() &&
        !currentWebDavSpaceId.isNullOrEmpty() &&
        requestedSpaceId != currentWebDavSpaceId) {
        return mapOf(
            "ok" to false,
            "statusCode" to 0,
            "errorCode" to "session_space_mismatch",
            "errorMessage" to "WebDAV space session mismatch",
            "sentBytes" to 0L,
            "receivedBytes" to 0L,
            "bytesSent" to 0L,
            "bytesReceived" to 0L,
        )
    }
    val inferredBlob = call.method == "webdavPutBlob"
    val relPath = call.argument<String>("relativePath")?.trim().orEmpty()
    val kind = call.argument<String>("kind")?.trim()?.lowercase(Locale.US)
        ?: when {
            inferredBlob || relPath.startsWith("${WebDavSyncSpec.BLOBS_DIR}/") -> "blob"
            else -> "op"
        }
    val payload = optionalBytesArg(call, "encryptedBytes", "encryptedBytesBase64")
        ?: optionalBytesArg(call, "bytes", "bytesBase64")
        ?: requireBytesArg(call, "payload", "payloadBase64")
    val ensureDirs = call.argument<Boolean>("ensureDirs") ?: false

    val res = if (kind == "blob" || kind == "blobs") {
        val parsedRel = CoupleSyncChannelSpec.parseWebDavBlobRelativePath(relPath)
        val rawSha = call.argument<String>("sha256")?.trim()?.takeIf { it.isNotEmpty() }
            ?: parsedRel?.first
            ?: relPath.removePrefix("${WebDavSyncSpec.BLOBS_DIR}/").removeSuffix(WebDavSyncSpec.ENC_EXTENSION)
        val effectiveTier = call.argument<String>("tier")?.trim()?.takeIf { it.isNotEmpty() }
            ?: parsedRel?.second
        val slotSha = CoupleSyncChannelSpec.resolveWebDavBlobStorageSlotSha(rawSha, effectiveTier)
        if (ensureDirs) {
            webDavController.mkcol("${WebDavSyncSpec.BLOBS_DIR}/")
        }
        webDavController.putBlob(slotSha, payload)
    } else {
        val (memberId, cursor) = resolveOpMemberAndCursor(call, relPath)
        if (ensureDirs) {
            webDavController.ensureRemoteDirectories(memberId)
        }
        webDavController.putOpLog(memberId, cursor, payload)
    }
    return mapOf(
        "ok" to res.ok,
        "statusCode" to res.statusCode,
        "errorCode" to res.errorCode,
        "errorMessage" to res.errorMessage,
        "sentBytes" to res.sentBytes,
        "receivedBytes" to res.receivedBytes,
        "bytesSent" to res.sentBytes,
        "bytesReceived" to res.receivedBytes,
    )
}

internal fun CoupleSyncChannelController.handleWebDavGetEncrypted(call: MethodCall): Map<String, Any?> {
    val inferredBlob = call.method == "webdavGetBlob"
    val relPath = call.argument<String>("relativePath")?.trim().orEmpty()
    val kind = call.argument<String>("kind")?.trim()?.lowercase(Locale.US)
        ?: when {
            inferredBlob || relPath.startsWith("${WebDavSyncSpec.BLOBS_DIR}/") -> "blob"
            else -> "op"
        }
    val res = if (kind == "blob" || kind == "blobs") {
        val parsedRel = CoupleSyncChannelSpec.parseWebDavBlobRelativePath(relPath)
        val rawSha = call.argument<String>("sha256")?.trim()?.takeIf { it.isNotEmpty() }
            ?: parsedRel?.first
            ?: relPath.removePrefix("${WebDavSyncSpec.BLOBS_DIR}/").removeSuffix(WebDavSyncSpec.ENC_EXTENSION)
        val effectiveTier = call.argument<String>("tier")?.trim()?.takeIf { it.isNotEmpty() }
            ?: parsedRel?.second
        val slotSha = CoupleSyncChannelSpec.resolveWebDavBlobStorageSlotSha(rawSha, effectiveTier)
        val primary = webDavController.getBlob(slotSha)
        if (!primary.ok && primary.statusCode == 404 && slotSha != rawSha.lowercase(Locale.US)) {
            val canonicalRaw = CoupleCryptoEngine.deriveLogicalBlobSha256(rawSha)
            val fallback = webDavController.getBlob(canonicalRaw)
            if (fallback.ok) fallback else primary
        } else {
            primary
        }
    } else {
        val (memberId, cursor) = resolveOpMemberAndCursor(call, relPath)
        webDavController.getOpLog(memberId, cursor)
    }
    val bytes = res.data
    // 契约 5：仅返回单份 encryptedBytes，彻底消除 bytes + encryptedBytes + bytesBase64 三倍拷贝 OOM
    return mapOf(
        "ok" to res.ok,
        "statusCode" to res.statusCode,
        "encryptedBytes" to bytes,
        "errorCode" to res.errorCode,
        "errorMessage" to res.errorMessage,
        "sentBytes" to res.sentBytes,
        "receivedBytes" to res.receivedBytes,
        "bytesSent" to res.sentBytes,
        "bytesReceived" to res.receivedBytes,
    )
}

internal fun CoupleSyncChannelController.resolveOpMemberAndCursor(call: MethodCall, relPath: String): Pair<String, String> {
    var memberId = call.argument<String>("memberId")?.trim().orEmpty()
    var cursor = call.argument<String>("cursor")?.trim().orEmpty()
    if ((memberId.isEmpty() || cursor.isEmpty()) && relPath.isNotEmpty()) {
        if (!WebDavSyncSpec.isSafeRelativeSyncPath(relPath)) {
            throw SecurityException("Blocked unsafe WebDAV relativePath")
        }
        val parts = relPath.split('/')
        if (parts.size == 3 && parts[0] == WebDavSyncSpec.OPS_DIR) {
            if (memberId.isEmpty()) memberId = parts[1]
            if (cursor.isEmpty()) cursor = parts[2].removeSuffix(WebDavSyncSpec.ENC_EXTENSION)
        }
    }
    return memberId to cursor
}

internal fun CoupleSyncChannelController.handleWebDavDelete(call: MethodCall): Map<String, Any?> {
    val rawRelPath = call.argument<String>("relativePath")?.trim().orEmpty()
    val parsedBlobRel = if (rawRelPath.isNotEmpty()) {
        CoupleSyncChannelSpec.parseWebDavBlobRelativePath(rawRelPath)
    } else {
        null
    }
    val relativePath = when {
        parsedBlobRel != null -> {
            val effectiveTier = call.argument<String>("tier")?.trim()?.takeIf { it.isNotEmpty() }
                ?: parsedBlobRel.second
            val slotSha = CoupleSyncChannelSpec.resolveWebDavBlobStorageSlotSha(
                parsedBlobRel.first,
                effectiveTier,
            )
            WebDavSyncSpec.buildBlobRelativePath(slotSha)
        }
        rawRelPath.isNotEmpty() -> rawRelPath
        else -> {
            val kind = call.argument<String>("kind")?.trim()?.lowercase(Locale.US) ?: "op"
            if (kind == "blob" || kind == "blobs") {
                val slotSha = CoupleSyncChannelSpec.resolveWebDavBlobStorageSlotSha(
                    call.argument<String>("sha256")?.trim().orEmpty(),
                    call.argument<String>("tier"),
                )
                WebDavSyncSpec.buildBlobRelativePath(slotSha)
            } else {
                WebDavSyncSpec.buildOpLogRelativePath(
                    call.argument<String>("memberId")?.trim().orEmpty(),
                    call.argument<String>("cursor")?.trim().orEmpty(),
                )
            }
        }
    }
    val res = webDavController.deleteResource(relativePath)
    return mapOf(
        "ok" to res.ok,
        "statusCode" to res.statusCode,
        "errorCode" to res.errorCode,
        "errorMessage" to res.errorMessage,
        "sentBytes" to res.sentBytes,
        "receivedBytes" to res.receivedBytes,
        "bytesSent" to res.sentBytes,
        "bytesReceived" to res.receivedBytes,
    )
}

internal fun CoupleSyncChannelController.handleClearWebDavConfig(call: MethodCall): Map<String, Any?> {
    val commitGeneration = extractOptionalLongArg(call, "commitGeneration", "saveEpoch")
    return clearWebDavConfigInternal(minCommitGeneration = commitGeneration)
}

internal fun CoupleSyncChannelController.clearWebDavConfigInternal(minCommitGeneration: Long? = null): Map<String, Any?> {
    activeWebDavSpaceId = null
    if (minCommitGeneration != null || webDavInitialized.get()) {
        webDavController.clearConfig(minCommitGeneration = minCommitGeneration)
        val (committedGen, revision) = webDavController.getCommitState()
        return mapOf(
            "ok" to true,
            "committedGeneration" to committedGen,
            "configRevision" to revision,
        )
    } else {
        runCatching {
            appContext.getSharedPreferences("withyou_webdav_secure_prefs", Context.MODE_PRIVATE)
                .edit()
                .clear()
                .commit()
        }
        wipeSeedVariants(appContext.filesDir, ".withyou_webdav_seed.bin")
        deleteKeystoreAliasSafe(WEBDAV_KEYSTORE_ALIAS)
        return mapOf(
            "ok" to true,
            "committedGeneration" to 0L,
            "configRevision" to 0L,
        )
    }
}

internal fun CoupleSyncChannelController.handleInvalidateWebDavCommitGeneration(call: MethodCall): Map<String, Any?> {
    val commitGeneration = extractOptionalLongArg(call, "commitGeneration", "saveEpoch")
        ?: throw IllegalArgumentException("Missing commitGeneration")
    val (committedGen, revision) = webDavController.advanceCommitGeneration(commitGeneration)
    return mapOf(
        "ok" to true,
        "committedGeneration" to committedGen,
        "configRevision" to revision,
    )
}


// =========================================================================
// 内部通用封装：异步派发、流量记账、Keystore 主密钥包装与参数提取
// =========================================================================
internal fun CoupleSyncChannelController.handleTransportTraffic(transportKind: String, sent: Long, received: Long) {
    if (sent <= 0L && received <= 0L) return
    val nowMs = System.currentTimeMillis()
    if (!isDisposedFlag()) {
        runCatching {
            dbExecutor.execute {
                if (!isDisposedFlag()) {
                    runCatching {
                        withGateShared {
                            relationalDb.recordTraffic(transportKind, sent, received, nowMs)
                        }
                    }
                }
            }
        }
    }
    emitEvent(
        mapOf(
            "type" to if (transportKind == "lan") "lan_traffic" else "traffic",
            "transportKind" to transportKind,
            "category" to "op_log",
            "bytesSent" to sent,
            "bytesReceived" to received,
            "sentBytes" to sent,
            "receivedBytes" to received,
            "recordedAtMs" to nowMs,
        ),
    )
}

internal fun CoupleSyncChannelController.tryReserveInflightEventBytes(bytes: Long): Boolean {
    if (bytes <= 0L) return true
    while (true) {
        val cur = inflightEventBytes.get()
        if (cur + bytes > MAX_INFLIGHT_EVENT_BYTES) return false
        if (inflightEventBytes.compareAndSet(cur, cur + bytes)) return true
    }
}

internal fun CoupleSyncChannelController.releaseInflightEventBytes(bytes: Long) {
    if (bytes <= 0L) return
    inflightEventBytes.updateAndGet { cur -> (cur - bytes).coerceAtLeast(0L) }
}

internal fun CoupleSyncChannelController.isOnMainLooperSafe(): Boolean = runCatching {
    val myLooper = Looper::class.java.getMethod("myLooper").invoke(null)
    myLooper != null && myLooper === Looper.getMainLooper()
}.getOrDefault(false)


/**
 * P1-NET-03: 对大载荷 `lan_frame` 在后台读线程施加最高 200ms 的有界反向流控等待，
 * 既严守 `MAX_INFLIGHT_EVENT_BYTES`（32 MiB）OOM 红线，又避免高速连发大图分片被静默丢帧；
 * 主线程调用绝不 sleep，立判即返。
 */
internal fun CoupleSyncChannelController.tryReserveInflightEventBytesWithBackpressure(bytes: Long): Boolean {
    if (bytes <= 0L) return true
    if (tryReserveInflightEventBytes(bytes)) return true
    if (bytes > MAX_INFLIGHT_EVENT_BYTES || isOnMainLooperSafe()) return false
    val deadlineNanos = System.nanoTime() + EVENT_BACKPRESSURE_WAIT_MAX_MS * 1_000_000L
    while (!isDisposedFlag() && System.nanoTime() < deadlineNanos) {
        try {
            Thread.sleep(EVENT_BACKPRESSURE_POLL_SLICE_MS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return false
        }
        if (tryReserveInflightEventBytes(bytes)) return true
    }
    return false
}

internal fun CoupleSyncChannelController.emitEvent(payload: Map<String, Any?>) {
    val snapshotSink: EventChannel.EventSink
    val snapshotToken: Long
    synchronized(eventSinkLock) {
        snapshotSink = eventSink ?: return
        snapshotToken = activeEventToken
    }
    // R1-S-04 + P1-NET-03: 对 EventChannel 大载荷帧施加 32 MiB 在途字节背压上限 + 后台线程最高 200ms 反向流控等待；
    // 小型控制事件（解绑/连断/鉴权诊断状态通知）不受数据帧背压丢弃。
    val reservedBytes = (payload["payloadBytes"] as? ByteArray)?.size?.toLong() ?: 0L
    if (reservedBytes > 0L && !tryReserveInflightEventBytesWithBackpressure(reservedBytes)) {
        val dropped = droppedBackpressureEvents.incrementAndGet()
        if (dropped == 1L || dropped % 16L == 0L) {
            Log.w(TAG, "Dropped LAN frame event due to 32MiB EventChannel backpressure (dropped=$dropped)")
        }
        return
    }
    val posted = mainHandler.post {
        try {
            if (isDisposedFlag()) return@post
            val stillValid = synchronized(eventSinkLock) {
                eventSink === snapshotSink && activeEventToken == snapshotToken
            }
            if (stillValid) {
                runCatching { snapshotSink.success(payload) }
            }
        } finally {
            releaseInflightEventBytes(reservedBytes)
        }
    }
    if (!posted) {
        releaseInflightEventBytes(reservedBytes)
    }
}

internal fun CoupleSyncChannelController.runAsync(

    executor: ExecutorService,

    result: MethodChannel.Result,

    block: () -> Any?,
) {
    if (isDisposedFlag()) {
        replyError(result, "DISPOSED", "CoupleSyncChannelController has been disposed")
        return
    }
    try {
        executor.execute {
            try {
                val value = block()
                mainHandler.post {
                    runCatching { result.success(value) }
                }
            } catch (locked: ExclusiveBindingLockedException) {
                Log.w(TAG, "Exclusive binding lock rejected call: ${locked.message}")
                replyError(result, "EXCLUSIVE_BINDING_LOCKED", locked.message ?: "Exclusive binding lock active")
            } catch (skew: LanSyncServerController.ClockSkewAuthException) {
                Log.w(TAG, "LAN handshake rejected by CLOCK_SKEW on ${skew.host}:${skew.port}")
                val details = LinkedHashMap<String, Any?>()
                details["authError"] = skew.authError
                if (skew.serverTsMs != null) {
                    details["serverTsMs"] = skew.serverTsMs
                }
                details["localTsMs"] = skew.localTsMs
                details["host"] = skew.host
                details["port"] = skew.port
                replyError(
                    result,
                    "SECURITY_BLOCKED",
                    skew.message ?: "LAN handshake rejected due to CLOCK_SKEW",
                    details,
                )
            } catch (sec: SecurityException) {
                Log.w(TAG, "Security rejection: ${sec.message}")
                replyError(result, "SECURITY_BLOCKED", sec.message ?: "Blocked by sync security guard")
            } catch (arg: IllegalArgumentException) {
                replyError(result, "INVALID_ARGUMENT", arg.message ?: "Invalid argument")
            } catch (t: Throwable) {
                if (t is CodedError && t.errorCode == ErrorClassifier.CODE_RESTORE_IN_PROGRESS) {
                    replyError(result, ErrorClassifier.CODE_RESTORE_IN_PROGRESS, t.message ?: "Storage frozen")
                } else {
                    val safeMsg = WebDavSyncSpec.redactForLog("${t.javaClass.simpleName}: ${t.message.orEmpty()}")
                    Log.w(TAG, "CoupleSync call failed: $safeMsg")
                    replyError(result, "SYNC_NATIVE_ERROR", safeMsg)
                }
            }
        }
    } catch (_: RejectedExecutionException) {
        replyError(result, "DISPOSED", "CoupleSyncChannelController executor rejected task")
    }
}

internal fun CoupleSyncChannelController.replyError(
    result: MethodChannel.Result,
    code: String,
    message: String,
    details: Any? = null,
) {
    mainHandler.post {
        runCatching { result.error(code, message, details) }
    }
}

internal fun CoupleSyncChannelController.requireBytesArg(call: MethodCall, rawKey: String, base64Key: String): ByteArray =
    optionalBytesArg(call, rawKey, base64Key)
        ?: throw IllegalArgumentException("Missing byte argument: $rawKey / $base64Key")

internal fun CoupleSyncChannelController.optionalBytesArg(call: MethodCall, rawKey: String, base64Key: String): ByteArray? {
    val raw = call.argument<Any>(rawKey)
    when (raw) {
        is ByteArray -> return raw.copyOf()
        is String -> if (raw.isNotEmpty()) {
            return decodeFlexibleBase64OrNull(raw)
                ?: throw IllegalArgumentException("Malformed base64 for $rawKey")
        }
    }
    val b64 = call.argument<String>(base64Key)
    if (!b64.isNullOrEmpty()) {
        return decodeFlexibleBase64OrNull(b64)
            ?: throw IllegalArgumentException("Malformed base64 for $base64Key")
    }
    return null
}

internal fun CoupleSyncChannelController.decodeFlexibleBase64OrNull(raw: String): ByteArray? =
    CoupleSyncChannelSpec.decodeFlexibleBase64OrNull(raw)
