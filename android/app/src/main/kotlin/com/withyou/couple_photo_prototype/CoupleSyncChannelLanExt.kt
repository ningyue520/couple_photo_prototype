package com.withyou.couple_photo_prototype

import android.util.Log
import io.flutter.plugin.common.MethodCall
import java.nio.charset.StandardCharsets
import java.util.Arrays
import java.util.Locale
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.DerivedLanKeys
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.WrappedSecret
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.TAG
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.UNBOUND_TOMBSTONE_KEY_PREFIX
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.TOMBSTONE_WRAP_MODE_KEYSTORE_GCM
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.isTombstoneTimestampKey

internal fun CoupleSyncChannelController.handleStartLanImpl(call: MethodCall): Map<String, Any?> {
    ensureNotDisposed()
    val localPeerId = call.argument<String>("localPeerId")?.trim()?.takeIf { it.isNotEmpty() }
        ?: call.argument<String>("deviceId")?.trim()?.takeIf { it.isNotEmpty() }
        ?: throw IllegalArgumentException("Missing localPeerId / deviceId")
    val preferredPort = call.argument<Number>("preferredPort")?.toInt() ?: 0
    val advertiseNsd = call.argument<Boolean>("advertiseNsd") ?: true
    val startDiscovery = call.argument<Boolean>("startDiscovery") ?: true
    val spaceIdHash = resolveSpaceIdHash(call)
    val extraUnboundHashes = call.argument<List<*>>("unboundSpaceHashes")
        ?.mapNotNull { it as? String }
        .orEmpty()
    val nowMs = System.currentTimeMillis()
    for (rawHash in extraUnboundHashes) {
        val clean = rawHash.trim()
        if (clean.isNotEmpty()) {
            val normalized = validateExplicitSpaceIdHash(clean)
            // P0-05: 不覆盖已有带 unbindKey 的完整墓碑；若当前无证明密钥且本地尚存主密钥则顺手补齐派生
            val existingTombstoneMs = findPersistedUnboundTombstoneMs(normalized)
            if (existingTombstoneMs == null) {
                val derivedKey = deriveUnbindKeyForSpaceOrNull("", normalized)
                try {
                    persistUnboundSpaceHash(normalized, nowMs, derivedKey)
                } finally {
                    CoupleCryptoEngine.zeroize(derivedKey)
                }
            }
        }
    }
    val pairingToken = call.argument<String>("pairingToken")?.trim().orEmpty()
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val lanKeys = deriveLanKeysForSpaceOrNull(spaceId, spaceIdHash)
    val persistedUnbound = loadPersistedUnboundSpaceEntriesImpl()

    val listenerOwner = call.argument<String>("listenerOwner")
    val (port, discovering) = try {
        synchronized(lanListenerLifecycleLock) {
            // P1-R3-02: 耗时密钥派生与墓碑读取后、首次触碰 lanController 懒加载前严格检查 disposed，杜绝 dispose() 后逃逸拉起端口
            ensureNotDisposed()
            check(!hostBackgrounded.get()) { "Cannot start a LAN listener while the host is backgrounded" }
            requireLanController().setUnboundSpaceTombstones(persistedUnbound)
            val listeningPort = requireLanController().startServer(
                localPeerId = localPeerId,
                preferredPort = preferredPort,
                advertiseNsd = advertiseNsd && lanKeys == null,
                expectedSpaceIdHash = spaceIdHash,
                expectedPairingToken = pairingToken,
                gatewayUnbindKey = lanKeys?.unbindKey,
                lanAuthKey = lanKeys?.lanAuthKey,
                lanDiscoveryKey = lanKeys?.lanDiscoveryKey,
            )
            if (isDisposedFlag()) {
                runCatching { requireLanController().close() }
                throw IllegalStateException("CoupleSyncChannelController has been disposed")
            }
            val discoveryStarted = if (startDiscovery) {
                requireLanController().startDiscovery()
            } else {
                false
            }
            if (isDisposedFlag()) {
                runCatching { requireLanController().close() }
                throw IllegalStateException("CoupleSyncChannelController has been disposed")
            }
            lanListenerOwner = listenerOwner
            if (spaceId.isNotEmpty()) {
                activeLanSpaceId = spaceId
            }
            listeningPort to discoveryStarted
        }
    } finally {
        lanKeys?.zeroize()
    }
    val diag = requireLanController().getLocalLanDiagnostics()
    return mapOf(
        "ok" to true,
        "port" to port,
        "host" to diag.host,
        "boundHost" to diag.host,
        "gateway" to diag.gateway,
        "gatewayIp" to diag.gateway,
        "allLanIps" to diag.allLanIps,
        "candidateHosts" to diag.allLanIps,
        "hasReachableLanIp" to diag.hasReachableLanIp,
        "isLikelyEmulatorNat" to diag.isLikelyEmulatorNat,
        "serviceType" to LanSyncProtocolSpec.SERVICE_TYPE,
        "discovering" to discovering,
    )
}

internal fun CoupleSyncChannelController.handleStopLan(call: MethodCall): Map<String, Any> {
    val listenerOwner = call.argument<String>("listenerOwner")
    synchronized(lanListenerLifecycleLock) {
        // A retired pairing transport cannot stop the listener it handed off.
        if (listenerOwner == null || listenerOwner == lanListenerOwner) {
            if (isLanInitialized()) {
                requireLanController().stop("user_stop")
            }
            lanListenerOwner = null
            activeLanSpaceId = null
        }
    }
    return mapOf("ok" to true)
}

internal fun CoupleSyncChannelController.handleConnectLanPeerImpl(call: MethodCall): Map<String, Any> {
    ensureNotDisposed()
    val host = call.argument<String>("host")?.trim().orEmpty()
    val port = call.argument<Number>("port")?.toInt()
        ?: throw IllegalArgumentException("Missing LAN peer port")
    val localPeerId = call.argument<String>("localPeerId")?.trim()?.takeIf { it.isNotEmpty() }
        ?: call.argument<String>("localDeviceId")?.trim()?.takeIf { it.isNotEmpty() }
        ?: throw IllegalArgumentException("Missing localPeerId / localDeviceId")
    val remotePeerIdHint = call.argument<String>("remotePeerIdHint")?.trim()?.takeIf { it.isNotEmpty() }
        ?: call.argument<String>("peerIdHint")?.trim()?.takeIf { it.isNotEmpty() }
    val spaceIdHash = resolveSpaceIdHash(call)
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val pairingToken = call.argument<String>("pairingToken")?.trim().orEmpty()
    // 契约 5 / R1-S-02: 从本地 Keystore 透明派生解绑证明密钥与 WS 双向鉴权密钥（零明文跨通道传递）
    val lanKeys = deriveLanKeysForSpaceOrNull(spaceId, spaceIdHash)

    return try {
        // P1-R3-02: 触碰 lanController 前复检 disposed，避免在途连接任务在 dispose() 后懒初始化并驻留后台线程
        ensureNotDisposed()
        val peerId = requireLanController().connectToPeer(
            host = host,
            port = port,
            localPeerId = localPeerId,
            remotePeerIdHint = remotePeerIdHint,
            spaceIdHash = spaceIdHash,
            unbindKey = lanKeys?.unbindKey,
            pairingToken = pairingToken,
            lanAuthKey = lanKeys?.lanAuthKey,
        )
        if (isDisposedFlag()) {
            runCatching { requireLanController().close() }
            throw IllegalStateException("CoupleSyncChannelController has been disposed")
        }
        mapOf(
            "ok" to true,
            "spaceUnbound" to false,
            "statusCode" to LanSyncProtocolSpec.HTTP_STATUS_SWITCHING_PROTOCOLS,
            "peerId" to peerId,
            "host" to host,
            "port" to port,
            "bytesSent" to 0L,
            "bytesReceived" to 0L,
        )
    } catch (unbound: LanSyncProtocolSpec.SpaceUnboundException) {
        mapOf(
            "ok" to false,
            "spaceUnbound" to true,
            "verified" to true,
            "verifiedCryptographically" to true,
            "unbindProofVerified" to true,
            "statusCode" to unbound.statusCode,
            "errorCode" to LanSyncProtocolSpec.STATUS_SPACE_UNBOUND,
            "host" to unbound.host,
            "port" to unbound.port,
            "spaceIdHash" to unbound.spaceIdHash,
            "bytesSent" to 0L,
            "bytesReceived" to 0L,
        )
    } catch (unverified: LanSyncServerController.UnverifiedSpaceUnboundException) {
        // 严禁无认证/伪造 410 触发拆空间或销毁密钥，仅按普通连接异常返回
        mapOf(
            "ok" to false,
            "spaceUnbound" to false,
            "verified" to false,
            "verifiedCryptographically" to false,
            "unbindProofVerified" to false,
            "unverifiedSpaceUnbound" to true,
            "statusCode" to LanSyncProtocolSpec.HTTP_STATUS_GONE,
            "errorCode" to "UNVERIFIED_SPACE_UNBOUND",
            "host" to host,
            "port" to port,
            "spaceIdHash" to unverified.spaceIdHash,
            "bytesSent" to 0L,
            "bytesReceived" to 0L,
        )
    } finally {
        lanKeys?.zeroize()
    }
}

// Both standalone LAN JVM harnesses run without Android's org.json classes.
// Accept only the flat JSON object emitted by EncryptedCoViewEnvelope.toJson.
// Parsing from the current offset rejects duplicate keys and trailing data.
internal object LanControlFrameGuard {
    private val dataKinds = setOf("blob_chunk_part", "blob_put", "blob_response")
    private val kinds = dataKinds + setOf(
        "blob_get", "blob_resume_query", "blob_resume_reply", "blob_has_query", "blob_has_reply", "blob_chunk_end",
    )
    private val otherKinds = setOf("sync_hello", "envelopes", "co_view", "space_unbound", "pair_ack")
    private val fields = setOf(
        "algorithm", "keyVersion", "nonceB64", "ciphertextB64", "authTagB64",
        "senderMemberId", "senderDeviceId", "envelopeId", "sentAtMs",
    )
    private val token = Regex("""\s*("[^"\\\x00-\x1F]*+"|[1-9][0-9]*+|[{}:,])""")

    private fun reject(): Nothing = throw SecurityException("Unsealed LAN control frame rejected")

    // Android's regex matcher can reject valid multi-MiB Base64 tokens.
    // Scan in place, keeping the same alphabet, padding and quote boundaries.
    private fun endOfData(json: String, start: Int): Int {
        var i = start
        while (i < json.length && json[i] in " \n\r\t") i++
        if (json.getOrNull(i) != '"') reject()
        val first = ++i
        while (i < json.length) {
            when (json[i]) {
                in 'A'..'Z', in 'a'..'z', in '0'..'9', '+', '/' -> i++
                else -> break
            }
        }
        if (i == first) reject()
        if (json.getOrNull(i) == '=') i++
        if (json.getOrNull(i) == '=') i++
        if (json.getOrNull(i) != '"') reject()
        return i + 1
    }

    fun requirePayload(kind: String, bytes: ByteArray?, peer: String?): ByteArray {
        if (bytes == null) reject()
        val json = bytes.toString(StandardCharsets.UTF_8).trim()
        if (kind !in kinds) {
            // Match the canonical Dart header, including the optional protocol version.
            if (kind !in otherKinds || !Regex("""^\{(?:"protocolVersion":[0-9]+,)?"frameKind":"$kind",""").containsMatchIn(json) ||
                json.indexOf("\"frameKind\"") != json.lastIndexOf("\"frameKind\"")) reject()
            return bytes
        }
        if (peer.isNullOrBlank()) reject()
        var offset = 0
        fun next(): String {
            val match = token.matchAt(json, offset) ?: reject()
            offset = match.range.last + 1
            return match.groupValues[1]
        }
        fun expect(value: String) {
            if (next() != value) reject()
        }
        fun readObject(readValue: (String) -> Unit): Set<String> {
            expect("{")
            val keys = mutableSetOf<String>()
            while (true) {
                val key = next()
                if (!key.startsWith('"') || !keys.add(key.removeSurrounding("\""))) reject()
                expect(":")
                readValue(key.removeSurrounding("\""))
                when (next()) {
                    "}" -> return keys
                    "," -> continue
                    else -> reject()
                }
            }
        }
        readObject { key ->
            when (key) {
                "frameKind" -> expect("\"$kind\"")
                "data" -> {
                    if (kind !in dataKinds) reject()
                    offset = endOfData(json, offset)
                }
                "sealed" -> {
                    val keys = readObject { field ->
                        if (field !in fields) reject()
                        val value = next()
                        if (field == "keyVersion" || field == "sentAtMs") {
                            if (value.toLongOrNull() == null) reject()
                        } else if (!value.startsWith('"') || value.length <= 2) reject()
                    }
                    if (keys != fields) reject()
                }
                else -> reject()
            }
        }.also {
            val expected = if (kind in dataKinds) 3 else 2
            if (it.size != expected || offset != json.length) reject()
        }
        return bytes
    }
}

internal fun CoupleSyncChannelController.handleSendLanFrame(call: MethodCall): Map<String, Any?> {
    if (isDisposedFlag() || !isLanInitialized()) {
        return mapOf(
            "ok" to false,
            "deliveredCount" to 0,
            "bytesSent" to 0L,
            "bytesReceived" to 0L,
            "sentBytes" to 0L,
            "receivedBytes" to 0L,
        )
    }
    val requestedSpaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val currentLanSpaceId = activeLanSpaceId
    if (requestedSpaceId.isNotEmpty() &&
        !currentLanSpaceId.isNullOrEmpty() &&
        requestedSpaceId != currentLanSpaceId) {
        return mapOf(
            "ok" to false,
            "errorCode" to "session_space_mismatch",
            "errorMessage" to "LAN space session mismatch",
            "deliveredCount" to 0,
            "bytesSent" to 0L,
            "bytesReceived" to 0L,
            "sentBytes" to 0L,
            "receivedBytes" to 0L,
        )
    }
    val frameKind = call.argument<String>("frameKind")?.trim()?.lowercase(Locale.US).orEmpty()
    val peerId = call.argument<String>("peerId")?.trim()?.takeIf { it.isNotEmpty() }
    val explicitPayload = optionalBytesArg(call, "payloadBytes", "payloadBytesBase64")
        ?: optionalBytesArg(call, "bytes", "bytesBase64")
        ?: optionalBytesArg(call, "encryptedBytes", "encryptedBytesBase64")
        ?: optionalBytesArg(call, "payload", "payloadBase64")

    val payload = LanControlFrameGuard.requirePayload(frameKind, explicitPayload, peerId)

    return if (peerId != null) {
        val sent = requireLanController().sendFrame(peerId, payload)
        val sentBytes = if (sent) payload.size.toLong() else 0L
        mapOf(
            "ok" to sent,
            "deliveredCount" to if (sent) 1 else 0,
            "alreadyExists" to false,
            "bytesSent" to sentBytes,
            "bytesReceived" to 0L,
            "sentBytes" to sentBytes,
            "receivedBytes" to 0L,
        )
    } else {
        val count = requireLanController().broadcastFrame(payload)
        val sentBytes = payload.size.toLong() * count
        mapOf(
            "ok" to (count > 0),
            "deliveredCount" to count,
            "alreadyExists" to false,
            "bytesSent" to sentBytes,
            "bytesReceived" to 0L,
            "sentBytes" to sentBytes,
            "receivedBytes" to 0L,
        )
    }
}

internal fun CoupleSyncChannelController.handleGetLocalLanAddress(): Map<String, Any?> {
    val diag = if (isLanInitialized()) {
        requireLanController().getLocalLanDiagnostics()
    } else {
        LanSyncServerController.collectLocalLanDiagnostics(appContext)
    }
    val hostValue = diag.host.orEmpty()
    val gatewayValue = diag.gateway.orEmpty()
    return mapOf(
        "ok" to true,
        "host" to hostValue,
        "port" to diag.port,
        "serverRunning" to diag.serverRunning,
        "gateway" to gatewayValue,
        "gatewayIp" to gatewayValue,
        "allLanIps" to diag.allLanIps,
        "candidateHosts" to diag.allLanIps,
        "hasReachableLanIp" to diag.hasReachableLanIp,
        "isLikelyEmulatorNat" to diag.isLikelyEmulatorNat,
    )
}

internal fun CoupleSyncChannelController.handleRescanLanPeers(): Map<String, Any?> {
    if (isLanInitialized()) {
        requireLanController().triggerRescan()
    }
    return handleListDiscoveredPeers()
}

internal fun CoupleSyncChannelController.handleListDiscoveredPeers(): Map<String, Any?> {
    if (!isLanInitialized()) {
        val diag = LanSyncServerController.collectLocalLanDiagnostics(appContext)
        return mapOf(
            "running" to false,
            "port" to 0,
            "boundHost" to null,
            "localHost" to diag.host.orEmpty(),
            "localPort" to 0,
            "gateway" to diag.gateway.orEmpty(),
            "gatewayIp" to diag.gateway.orEmpty(),
            "allLanIps" to diag.allLanIps,
            "candidateHosts" to diag.allLanIps,
            "hasReachableLanIp" to diag.hasReachableLanIp,
            "isLikelyEmulatorNat" to diag.isLikelyEmulatorNat,
            "connectedPeers" to emptyList<String>(),
            "discoveredPeers" to emptyList<Map<String, Any>>(),
            "peers" to emptyList<Map<String, Any>>(),
        )
    }
    val status = requireLanController().getStatus()
    val diag = requireLanController().getLocalLanDiagnostics()
    val localHost = diag.host.orEmpty()
    val localPort = if (status.running) status.port else 0
    val peerMaps = status.discoveredPeers.map { peer ->
        mapOf(
            "serviceName" to peer.serviceName,
            "peerId" to peer.peerId,
            "deviceId" to peer.peerId,
            "deviceName" to peer.serviceName,
            "host" to peer.host,
            "port" to peer.port,
            "discoveredAtMs" to peer.discoveredAtMs,
            "isOnline" to true,
        )
    }
    return mapOf(
        "running" to status.running,
        "port" to status.port,
        "boundHost" to diag.host,
        "localHost" to localHost,
        "localPort" to localPort,
        "gateway" to diag.gateway.orEmpty(),
        "gatewayIp" to diag.gateway.orEmpty(),
        "allLanIps" to diag.allLanIps,
        "candidateHosts" to diag.allLanIps,
        "hasReachableLanIp" to diag.hasReachableLanIp,
        "isLikelyEmulatorNat" to diag.isLikelyEmulatorNat,
        "connectedPeers" to status.connectedPeers,
        "discoveredPeers" to peerMaps,
        "peers" to peerMaps,
    )
}

internal fun CoupleSyncChannelController.loadSpaceMasterKeyForSpaceOrHash(spaceId: String, spaceIdHash: String = ""): ByteArray? = when {
    spaceId.isNotEmpty() && CoupleSyncChannelSpec.isSafeSpaceId(spaceId) ->
        loadStoredSpaceMasterKeyBytes(spaceId)
    spaceIdHash.isNotEmpty() ->
        loadStoredSpaceMasterKeyBytesByHash(spaceIdHash)
    else -> null
}

internal fun CoupleSyncChannelController.deriveLanKeysForSpaceOrNull(spaceId: String, spaceIdHash: String = ""): DerivedLanKeys? {
    val master = loadSpaceMasterKeyForSpaceOrHash(spaceId, spaceIdHash) ?: return null
    return try {
        val effectiveHash = spaceIdHash.trim().ifEmpty {
            if (spaceId.isNotEmpty()) computeLockHash(spaceId) else ""
        }
        DerivedLanKeys(
            unbindKey = LanSyncProtocolSpec.deriveUnbindTombstoneKey(master),
            lanAuthKey = LanSyncProtocolSpec.deriveLanAuthKey(master, effectiveHash),
            lanDiscoveryKey = LanSyncProtocolSpec.deriveLanDiscoveryKey(master, effectiveHash),
        )
    } finally {
        CoupleCryptoEngine.zeroize(master)
    }
}

internal fun CoupleSyncChannelController.deriveUnbindKeyForSpaceOrNull(spaceId: String, spaceIdHash: String = ""): ByteArray? {
    val master = loadSpaceMasterKeyForSpaceOrHash(spaceId, spaceIdHash) ?: return null
    return try {
        LanSyncProtocolSpec.deriveUnbindTombstoneKey(master)
    } finally {
        CoupleCryptoEngine.zeroize(master)
    }
}

internal fun CoupleSyncChannelController.handleMarkSpaceUnboundTombstone(call: MethodCall): Map<String, Any> = withGateShared {
    val spaceIdHash = resolveSpaceIdHash(call)
    if (spaceIdHash.isEmpty()) {
        throw IllegalArgumentException("Missing spaceIdHash or spaceId")
    }
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val recordedAtMs = call.argument<Number>("recordedAtMs")?.toLong()?.takeIf { it > 0L }
        ?: System.currentTimeMillis()
    // P0-05: 必须在清空主密钥/排他锁前先派生 unbindKey；若主密钥已先被清空则回退复用历史持久化的 unbindKey
    val derivedKey = deriveUnbindKeyForSpaceOrNull(spaceId, spaceIdHash)
    val unbindKey = derivedKey ?: run {
        val persisted = loadPersistedUnboundSpaceEntriesImpl()
        val matched = persisted[spaceIdHash]?.copyOf()
        for ((k, v) in persisted) {
            if (k != spaceIdHash) CoupleCryptoEngine.zeroize(v)
        }
        matched
    }
    if (unbindKey == null) {
        Log.w(TAG, "markSpaceUnboundTombstone: spaceMasterKey unavailable for hash=$spaceIdHash; tombstone written without HMAC proof key")
    }
    try {
        val tombstoneCount = persistUnboundSpaceHash(spaceIdHash, recordedAtMs, unbindKey)
        clearExclusiveBindingLockIfMatches(spaceIdHash)
        val lanSynced = if (isLanInitialized()) {
            requireLanController().registerUnboundSpaceHash(spaceIdHash, unbindKey?.copyOf())
        } else {
            false
        }
        mapOf(
            "ok" to true,
            "spaceIdHash" to spaceIdHash,
            "recordedAtMs" to recordedAtMs,
            "tombstoneCount" to tombstoneCount,
            "lanSynced" to lanSynced,
            "hasUnbindProofKey" to (unbindKey != null),
        )
    } finally {
        CoupleCryptoEngine.zeroize(unbindKey)
    }
}

internal fun CoupleSyncChannelController.handleIsSpaceUnboundTombstone(call: MethodCall): Map<String, Any?> {
    val spaceIdHash = resolveSpaceIdHash(call)
    if (spaceIdHash.isEmpty()) {
        throw IllegalArgumentException("Missing spaceIdHash or spaceId")
    }
    val persistedAtMs = findPersistedUnboundTombstoneMs(spaceIdHash)
    val inActiveLan = if (isLanInitialized()) {
        requireLanController().isUnboundSpaceHash(spaceIdHash)
    } else {
        false
    }
    val isUnbound = persistedAtMs != null || inActiveLan
    return mapOf(
        "ok" to true,
        "isUnbound" to isUnbound,
        "unbound" to isUnbound,
        "spaceIdHash" to spaceIdHash,
        "recordedAtMs" to persistedAtMs,
    )
}

internal fun CoupleSyncChannelController.encodeWrappedSecretCompactImpl(wrapped: WrappedSecret): String =
    "${wrapped.mode}|${wrapped.saltBase64}|${wrapped.ivBase64}|${wrapped.ciphertextBase64}"

internal fun CoupleSyncChannelController.decodeWrappedSecretCompactOrNull(raw: String?): WrappedSecret? {
    if (raw.isNullOrBlank()) return null
    val parts = raw.split('|')
    if (parts.size != 4) return null
    val mode = parts[0].trim()
    val iv = parts[2].trim()
    val ct = parts[3].trim()
    if (mode.isEmpty() || iv.isEmpty() || ct.isEmpty()) return null
    return WrappedSecret(mode = mode, saltBase64 = parts[1].trim(), ivBase64 = iv, ciphertextBase64 = ct)
}

internal fun CoupleSyncChannelController.persistUnboundSpaceHash(
    spaceIdHash: String,
    recordedAtMs: Long,
    unbindKey: ByteArray? = null,
): Int {
    // P0-NET-01: 使用独立 tombstoneWrapLock / TOMBSTONE_KEYSTORE_ALIAS / .withyou_tombstone_seed.bin 包装 unbindKey，
    // 物理隔离于空间主密钥种子，确保 clearSpaceMasterKey("*") 绝不摧毁离线 410 解绑证明密钥；且严守锁序零嵌套。
    val wrappedProofCompact = if (unbindKey != null && unbindKey.isNotEmpty()) {
        synchronized(tombstoneWrapLock) {
            runCatching { encodeWrappedSecretCompactImpl(wrapTombstoneProofBytesLocked(unbindKey)) }.getOrNull()
        }
    } else {
        null
    }
    synchronized(tombstoneLock) {
        val entries = ArrayList<Pair<String, Long>>()
        for ((key, rawVal) in tombstonePrefs.getAll()) {
            // P1-R3-01: 严格排除元数据键（tombstone_wrap_backend_pin_v1）与证明密钥键（tombstone_key_* / tombstone_key_wrap_*）
            if (!isTombstoneTimestampKey(key)) continue
            val hash = key.removePrefix(UNBOUND_TOMBSTONE_KEY_PREFIX)
            if (!LanSyncProtocolSpec.isSafeProtocolId(hash)) continue
            val ts = (rawVal as? String)?.toLongOrNull() ?: 0L
            entries.add(hash to ts)
        }
        val editor = tombstonePrefs.edit()
        val targetKey = UNBOUND_TOMBSTONE_KEY_PREFIX + spaceIdHash
        editor.putString(targetKey, recordedAtMs.toString())
        if (wrappedProofCompact != null) {
            editor.putString(UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX + spaceIdHash, wrappedProofCompact)
            // 清除历史可能残留的明文键，确保零明文驻留 SharedPreferences
            editor.remove(UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX + spaceIdHash)
        }

        val existingWithoutTarget = entries.filterNot { it.first == spaceIdHash }
        val maxOthers = (LanSyncProtocolSpec.MAX_UNBOUND_TOMBSTONES - 1).coerceAtLeast(0)
        if (existingWithoutTarget.size > maxOthers) {
            val toEvict = existingWithoutTarget
                .sortedBy { it.second }
                .take(existingWithoutTarget.size - maxOthers)
            for ((evictHash, _) in toEvict) {
                editor.remove(UNBOUND_TOMBSTONE_KEY_PREFIX + evictHash)
                editor.remove(UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX + evictHash)
                editor.remove(UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX + evictHash)
            }
        }
        editor.commit()
        return (existingWithoutTarget.size.coerceAtMost(maxOthers)) + 1
    }
}

internal fun CoupleSyncChannelController.loadPersistedUnboundSpaceEntriesImpl(): Map<String, ByteArray?> {
    // 先在 tombstoneLock 内拷贝待解包映射，释放后分别在 tombstoneWrapLock（新独立格式）或 keyStoreLock（老升级兼容格式）解包，绝不双锁嵌套
    val isolatedWrappedMap = LinkedHashMap<String, WrappedSecret>()
    val legacyWrappedMap = LinkedHashMap<String, WrappedSecret>()
    val legacyPlainMap = LinkedHashMap<String, String>()
    val orderedHashes = ArrayList<String>()
    synchronized(tombstoneLock) {
        val all = tombstonePrefs.getAll()
        for (key in all.keys) {
            // P1-R3-01: 严格仅载入真实墓碑时间戳键，防止 pin 键与密文证明键污染内存墓碑表
            if (!isTombstoneTimestampKey(key)) continue
            val hash = key.removePrefix(UNBOUND_TOMBSTONE_KEY_PREFIX)
            if (!LanSyncProtocolSpec.isSafeProtocolId(hash)) continue
            orderedHashes.add(hash)
            val wrappedRaw = all[UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX + hash] as? String
            val parsedWrapped = decodeWrappedSecretCompactOrNull(wrappedRaw)
            if (parsedWrapped != null) {
                if (parsedWrapped.mode == TOMBSTONE_WRAP_MODE_KEYSTORE_GCM ||
                    parsedWrapped.mode == TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2
                ) {
                    isolatedWrappedMap[hash] = parsedWrapped
                } else {
                    legacyWrappedMap[hash] = parsedWrapped
                }
            } else {
                val legacyB64 = all[UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX + hash] as? String
                if (!legacyB64.isNullOrBlank()) {
                    legacyPlainMap[hash] = legacyB64
                }
            }
        }
    }
    val unwrapped = HashMap<String, ByteArray?>(orderedHashes.size)
    val legacyProofsToMigrate = LinkedHashMap<String, ByteArray>()
    if (isolatedWrappedMap.isNotEmpty()) {
        synchronized(tombstoneWrapLock) {
            for ((hash, secret) in isolatedWrappedMap) {
                unwrapped[hash] = unwrapTombstoneProofBytesLocked(secret)?.takeIf { it.isNotEmpty() }
            }
        }
    }
    if (legacyWrappedMap.isNotEmpty()) {
        synchronized(keyStoreLock) {
            for ((hash, secret) in legacyWrappedMap) {
                if (!unwrapped.containsKey(hash)) {
                    val plain = unwrapSecretBytesLocked(secret)?.takeIf { it.isNotEmpty() }
                    unwrapped[hash] = plain
                    if (plain != null) {
                        legacyProofsToMigrate[hash] = plain.copyOf()
                    }
                }
            }
        }
    }
    for ((hash, legacyB64) in legacyPlainMap) {
        if (!unwrapped.containsKey(hash)) {
            val plain = CoupleCryptoEngine.decodeBase64OrNull(legacyB64)?.takeIf { it.isNotEmpty() }
            unwrapped[hash] = plain
            if (plain != null) {
                legacyProofsToMigrate[hash] = plain.copyOf()
            }
        }
    }
    // P2-R3-05: 老版本历史墓碑成功解包后，在释放 keyStoreLock 后按单向锁序原地重包装迁移至独立墓碑包装密钥，
    // 避免后续触发降级 clearSpaceMasterKey("*") 擦除旧主密钥种子时导致历史墓碑证明失效。
    if (legacyProofsToMigrate.isNotEmpty()) {
        val migratedCompacts = LinkedHashMap<String, String>(legacyProofsToMigrate.size)
        try {
            synchronized(tombstoneWrapLock) {
                for ((hash, plainCopy) in legacyProofsToMigrate) {
                    val compact = runCatching {
                        encodeWrappedSecretCompactImpl(wrapTombstoneProofBytesLocked(plainCopy))
                    }.getOrNull()
                    if (compact != null) {
                        migratedCompacts[hash] = compact
                    }
                }
            }
        } finally {
            for (buf in legacyProofsToMigrate.values) {
                Arrays.fill(buf, 0.toByte())
            }
        }
        if (migratedCompacts.isNotEmpty()) {
            synchronized(tombstoneLock) {
                val editor = tombstonePrefs.edit()
                var changed = false
                for ((hash, compact) in migratedCompacts) {
                    if (tombstonePrefs.getString(UNBOUND_TOMBSTONE_KEY_PREFIX + hash, null) != null) {
                        editor.putString(UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX + hash, compact)
                        editor.remove(UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX + hash)
                        changed = true
                    }
                }
                if (changed) {
                    editor.commit()
                }
            }
        }
    }
    val out = LinkedHashMap<String, ByteArray?>(orderedHashes.size)
    for (hash in orderedHashes) {
        out[hash] = unwrapped[hash]
    }
    return out
}

internal fun CoupleSyncChannelController.loadPersistedUnboundSpaceHashes(): Set<String> = loadPersistedUnboundSpaceEntriesImpl().keys

internal fun CoupleSyncChannelController.findPersistedUnboundTombstoneMs(targetHash: String): Long? {
    synchronized(tombstoneLock) {
        var matchedTimestamp: Long? = null
        for ((key, rawValue) in tombstonePrefs.getAll()) {
            if (!isTombstoneTimestampKey(key)) continue
            val storedHash = key.removePrefix(UNBOUND_TOMBSTONE_KEY_PREFIX)
            if (LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(
                    expectedSpaceIdHash = "__never_match__",
                    actualSpaceIdHash = targetHash,
                    unboundSpaceHashes = setOf(storedHash),
                ) == LanSyncProtocolSpec.HandshakeAuthDecision.SPACE_UNBOUND_410
            ) {
                matchedTimestamp = (rawValue as? String)?.toLongOrNull() ?: 0L
            }
        }
        return matchedTimestamp
    }
}

internal fun CoupleSyncChannelController.validateExplicitSpaceIdHash(raw: String): String {
    val clean = raw.trim()
    if (LanSyncProtocolSpec.containsForbiddenVaultKeyword(clean) || clean.contains("..")) {
        throw SecurityException("Unsafe spaceIdHash rejected")
    }
    require(LanSyncProtocolSpec.isSafeProtocolId(clean)) { "Unsafe spaceIdHash" }
    return clean
}

internal fun CoupleSyncChannelController.resolveSpaceIdHash(call: MethodCall): String {
    val explicit = call.argument<String>("spaceIdHash")?.trim().orEmpty()
    if (explicit.isNotEmpty()) {
        return validateExplicitSpaceIdHash(explicit)
    }
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    if (spaceId.isEmpty()) return ""
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId in LAN request")
    }
    return CoupleCryptoEngine.sha256Hex(spaceId.toByteArray(StandardCharsets.UTF_8)).take(32)
}

internal fun CoupleSyncChannelController.handleBuildPairingQrPayload(call: MethodCall): Map<String, Any?> {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val pubKeyB64 = call.argument<String>("ephemeralPubKeyBase64")
        ?: call.argument<String>("pubKeyBase64")
        ?: call.argument<String>("publicKeyB64")
        ?: throw IllegalArgumentException("Missing ephemeralPubKeyBase64")
    val pairingToken = call.argument<String>("pairingToken")?.trim().orEmpty()
    val deviceName = call.argument<String>("deviceName")?.trim().orEmpty()
    val diag = if (isLanInitialized()) {
        requireLanController().getLocalLanDiagnostics()
    } else {
        LanSyncServerController.collectLocalLanDiagnostics(appContext)
    }
    val explicitHost = call.argument<String>("host")?.trim()?.takeIf { it.isNotEmpty() }
    val explicitCandidates = call.argument<List<*>>("candidateHosts")
        ?.mapNotNull { (it as? String)?.trim() }
        ?.filter { it.isNotEmpty() && LanSyncProtocolSpec.isAllowedLanAddress(it) }
        .orEmpty()
    val orderedCandidates = LinkedHashSet<String>()
    if (explicitHost != null && LanSyncProtocolSpec.isAllowedLanAddress(explicitHost)) {
        orderedCandidates.add(explicitHost)
    }
    orderedCandidates.addAll(explicitCandidates)
    orderedCandidates.addAll(diag.allLanIps)
    val rawHost = explicitHost
        ?: diag.host
        ?: orderedCandidates.firstOrNull()
        ?: throw IllegalStateException("No available LAN IPv4 address for pairing QR")
    // P2-03: 未起服或传入 port == 0 时安全回落默认端口 48720，避免抛出未预期 IllegalArgumentException
    val explicitPort = call.argument<Number>("port")?.toInt()
    val runningPort = if (isLanInitialized()) requireLanController().getStatus().port else 0
    val rawPort = when {
        explicitPort != null && explicitPort in 1024..65535 -> explicitPort
        explicitPort != null && explicitPort != 0 -> explicitPort
        runningPort in 1024..65535 -> runningPort
        else -> LanSyncProtocolSpec.DEFAULT_LAN_PORT
    }
    val ttlMs = (call.argument<Number>("ttlMs")?.toLong() ?: LanSyncProtocolSpec.PAIRING_QR_TTL_MS)
        .coerceIn(30_000L, LanSyncProtocolSpec.PAIRING_QR_TTL_MS)
    val issuedAtMs = call.argument<Number>("issuedAtMs")?.toLong() ?: System.currentTimeMillis()
    val expiresAtMs = issuedAtMs + ttlMs
    val candidateList = orderedCandidates.toList().take(6)

    val qr = LanSyncProtocolSpec.PairingQrPayload(
        version = LanSyncProtocolSpec.PAIRING_QR_VERSION,
        spaceId = spaceId,
        host = rawHost,
        port = rawPort,
        ephemeralPubKeyBase64 = pubKeyB64,
        pairingToken = pairingToken,
        deviceName = deviceName,
        issuedAtMs = issuedAtMs,
        expiresAtMs = expiresAtMs,
        candidateHosts = candidateList,
    )
    val json = LanSyncProtocolSpec.encodePairingQrJson(qr)
    return mapOf(
        "ok" to true,
        "json" to json,
        "qrJson" to json,
        "host" to qr.host,
        "port" to qr.port,
        "candidateHosts" to candidateList,
        "gatewayIp" to diag.gateway,
        "issuedAtMs" to qr.issuedAtMs,
        "expiresAtMs" to qr.expiresAtMs,
    )
}
