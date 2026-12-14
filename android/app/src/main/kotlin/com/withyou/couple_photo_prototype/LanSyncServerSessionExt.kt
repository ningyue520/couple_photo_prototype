package com.withyou.couple_photo_prototype

import java.io.IOException
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.Arrays
import android.util.Log
import java.io.BufferedInputStream
import java.io.EOFException
import java.net.InetSocketAddress
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import kotlin.math.abs
import com.withyou.couple_photo_prototype.LanSyncServerController.UnverifiedSpaceUnboundException
import com.withyou.couple_photo_prototype.LanSyncServerController.ClockSkewAuthException
import com.withyou.couple_photo_prototype.LanSyncServerController.LanServerStatus
import com.withyou.couple_photo_prototype.LanSyncServerController.LocalLanDiagnostics
import com.withyou.couple_photo_prototype.LanSyncServerController.PeerSession
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.TAG
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.ACCEPT_POLL_TIMEOUT_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.CONNECT_TIMEOUT_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.FALLBACK_DIRECT_CONNECT_TIMEOUT_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.HANDSHAKE_TIMEOUT_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.IDLE_READ_TIMEOUT_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.CLOSE_FLUSH_TIMEOUT_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.IO_BUFFER_BYTES

internal fun LanSyncServerController.registerUnboundSpaceHashImpl(

    spaceIdHash: String,

    unbindKey: ByteArray?,
): Boolean {
    val clean = spaceIdHash.trim()
    if (!LanSyncProtocolSpec.isSafeProtocolId(clean)) return false
    val keyCopy = unbindKey?.takeIf { it.isNotEmpty() }?.copyOf()
    synchronized(unboundLock) {
        val previousKey = unboundTombstones[clean]
        if (keyCopy != null) {
            previousKey?.let { Arrays.fill(it, 0.toByte()) }
            unboundTombstones[clean] = keyCopy
        } else if (!unboundTombstones.containsKey(clean)) {
            unboundTombstones[clean] = null
        } else {
            // 刷新 LRU 热度并保留既有非空 unbindKey
            unboundTombstones[clean] = previousKey
        }
    }
    val evictExpected = synchronized(lifecycleLock) {
        if (constantTimeAsciiEquals(expectedSpaceIdHash, clean)) {
            expectedSpaceIdHash = ""
            expectedPairingToken = ""
            replaceGatewayFallbackUnbindKeyLocked(null)
            replaceLanAuthKeyLocked(null)
            replaceLanDiscoveryKeyLocked(null)
            seenAuthNonces.clear()
            true
        } else {
            false
        }
    }
    val toClose = ArrayList<PeerSession>()
    for (session in sessions.values) {
        if (evictExpected || constantTimeAsciiEquals(session.spaceIdHash, clean)) {
            toClose.add(session)
        }
    }
    for (session in toClose) {
        removeAndGracefullyCloseForUnbind(session)
    }
    return true
}

internal fun LanSyncServerController.setUnboundSpaceHashesImpl(hashes: Collection<String>) {
    val preservedKeys = HashMap<String, ByteArray>()
    val activeTombstones = HashSet<String>()
    synchronized(unboundLock) {
        for ((k, v) in unboundTombstones) {
            if (v != null && v.isNotEmpty()) {
                preservedKeys[k] = v.copyOf()
            }
        }
        clearUnboundTombstonesLocked()
        for (raw in hashes) {
            val clean = raw.trim()
            if (!LanSyncProtocolSpec.isSafeProtocolId(clean)) continue
            val existingKey = preservedKeys.remove(clean)
            unboundTombstones[clean] = existingKey
            activeTombstones.add(clean)
        }
    }
    for (leftover in preservedKeys.values) {
        Arrays.fill(leftover, 0.toByte())
    }
    if (activeTombstones.isNotEmpty()) {
        evictSessionsMatchingTombstones(activeTombstones)
    }
}

internal fun LanSyncServerController.setUnboundSpaceTombstonesImpl(tombstones: Map<String, ByteArray?>) {
    val activeTombstones = HashSet<String>()
    val preservedKeys = HashMap<String, ByteArray>()
    synchronized(unboundLock) {
        for ((k, v) in unboundTombstones) {
            if (v != null && v.isNotEmpty()) {
                preservedKeys[k] = v.copyOf()
            }
        }
        clearUnboundTombstonesLocked()
        for ((rawHash, rawKey) in tombstones) {
            val clean = rawHash.trim()
            if (!LanSyncProtocolSpec.isSafeProtocolId(clean)) continue
            val existingPreserved = preservedKeys.remove(clean)
            val effectiveKey = rawKey?.takeIf { it.isNotEmpty() }?.copyOf() ?: existingPreserved
            if (effectiveKey !== existingPreserved && existingPreserved != null) {
                Arrays.fill(existingPreserved, 0.toByte())
            }
            unboundTombstones[clean] = effectiveKey
            activeTombstones.add(clean)
        }
    }
    for (leftover in preservedKeys.values) {
        Arrays.fill(leftover, 0.toByte())
    }
    if (activeTombstones.isNotEmpty()) {
        evictSessionsMatchingTombstones(activeTombstones)
    }
}

internal fun LanSyncServerController.evictSessionsMatchingTombstones(tombstoneHashes: Set<String>) {
    if (tombstoneHashes.isEmpty()) return
    val evictExpected = synchronized(lifecycleLock) {
        val currentExpected = expectedSpaceIdHash
        if (currentExpected.isNotEmpty() &&
            tombstoneHashes.any { constantTimeAsciiEquals(currentExpected, it) }
        ) {
            expectedSpaceIdHash = ""
            expectedPairingToken = ""
            authenticatedClockOffsetMs = 0L
            replaceGatewayFallbackUnbindKeyLocked(null)
            replaceLanAuthKeyLocked(null)
            replaceLanDiscoveryKeyLocked(null)
            seenAuthNonces.clear()
            true
        } else {
            false
        }
    }
    val toClose = ArrayList<PeerSession>()
    for (session in sessions.values) {
        if (evictExpected ||
            (session.spaceIdHash.isNotEmpty() &&
                tombstoneHashes.any { constantTimeAsciiEquals(session.spaceIdHash, it) })
        ) {
            toClose.add(session)
        }
    }
    for (session in toClose) {
        removeAndGracefullyCloseForUnbind(session)
    }
}

internal fun LanSyncServerController.isUnboundSpaceHashImpl(spaceHash: String): Boolean {
    val clean = spaceHash.trim()
    if (clean.isEmpty()) return false
    val snapshot = getUnboundSpaceHashesSnapshot()
    return LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(
        expectedSpaceIdHash = "__never_match__",
        actualSpaceIdHash = clean,
        unboundSpaceHashes = snapshot,
    ) == LanSyncProtocolSpec.HandshakeAuthDecision.SPACE_UNBOUND_410
}

@Throws(IOException::class)
internal fun LanSyncServerController.startServerImpl(

    localPeerId: String,

    preferredPort: Int,

    advertiseNsd: Boolean,

    expectedSpaceIdHash: String,

    expectedPairingToken: String,

    gatewayUnbindKey: ByteArray?,

    lanAuthKey: ByteArray?,

    lanDiscoveryKey: ByteArray?,
): Int {
    require(LanSyncProtocolSpec.isSafePeerId(localPeerId)) { "Unsafe localPeerId: $localPeerId" }
    require(preferredPort == 0 || preferredPort in 1024..65535) {
        "preferredPort must be 0 or in 1024..65535"
    }
    val cleanSpaceHash = expectedSpaceIdHash.trim()
    if (cleanSpaceHash.isNotEmpty()) {
        require(LanSyncProtocolSpec.isSafeProtocolId(cleanSpaceHash)) { "Unsafe expectedSpaceIdHash" }
    }
    val cleanPairingToken = expectedPairingToken.trim()
    if (cleanPairingToken.isNotEmpty()) {
        require(LanSyncProtocolSpec.isSafeProtocolId(cleanPairingToken)) { "Unsafe expectedPairingToken" }
    }

    val staleSessionsToKick = ArrayList<PeerSession>()
    var shouldSendProbeBurstAfterHotUpdate = false
    var wasHotUpdate = false
    val resultPort: Int = synchronized(lifecycleLock) {
        if (closed.get()) {
            throw IOException("LanSyncServerController has been closed")
        }
        val prevAuthKeyCopy = expectedLanAuthKey?.copyOf()
        val hadLanAuthKey = prevAuthKeyCopy != null && prevAuthKeyCopy.isNotEmpty()
        val hasNewLanAuthKey = lanAuthKey != null && lanAuthKey.isNotEmpty()
        val authKeyUpgraded = !hadLanAuthKey && hasNewLanAuthKey
        val authKeyRotated = hadLanAuthKey && hasNewLanAuthKey &&
            !MessageDigest.isEqual(prevAuthKeyCopy, lanAuthKey)
        prevAuthKeyCopy?.let { Arrays.fill(it, 0.toByte()) }

        replaceGatewayFallbackUnbindKeyLocked(gatewayUnbindKey)
        replaceLanAuthKeyLocked(lanAuthKey)
        replaceLanDiscoveryKeyLocked(lanDiscoveryKey)
        if (running.get()) {
            wasHotUpdate = true
            val prevSpaceHash = this.expectedSpaceIdHash
            val prevPeerId = this.localPeerId
            val prevBoundHost = this.boundHost
            this.localPeerId = localPeerId
            this.expectedSpaceIdHash = cleanSpaceHash
            this.expectedPairingToken = cleanPairingToken
            this.advertiseNsdEnabled = advertiseNsd
            if (!advertiseNsd && nsdRegistrationListener != null) unregisterNsdServiceSafe()
            val refreshedIps = findLocalLanIpAddresses()
            val refreshedHost = refreshedIps.firstOrNull()
            val refreshedGw = if (refreshedIps.isEmpty()) null else findDefaultGatewayIpv4()
            val refreshedFingerprint = buildNetworkFingerprint(refreshedIps, refreshedGw)
            // V11.8-P1-3: 运行中热更新绝不静默覆写 lastObservedNetworkFingerprint，
            // 避免吞掉尚未感知的断网/恢复/切热点通知；统一交由锁外 pollLocalNetworkChangeNow() 原子比对并派发事件。
            val hasPendingNetworkChange = synchronized(networkChangeLock) {
                val prevFp = lastObservedNetworkFingerprint
                if (prevFp == null) {
                    val baselineFp = buildNetworkFingerprint(listOfNotNull(prevBoundHost), null)
                    lastObservedNetworkFingerprint = baselineFp
                    baselineFp != refreshedFingerprint
                } else {
                    prevFp != refreshedFingerprint
                }
            }
            this.boundHost = refreshedHost
            val spaceChanged = prevSpaceHash != cleanSpaceHash
            if (spaceChanged) {
                authenticatedClockOffsetMs = 0L
            }
            if (spaceChanged || authKeyUpgraded || authKeyRotated) {
                seenAuthNonces.clear()
                for (session in sessions.values) {
                    val kickForSpace = spaceChanged && !constantTimeAsciiEquals(session.spaceIdHash, cleanSpaceHash)
                    val kickForAuthUpgrade = hasNewLanAuthKey && !session.authenticated
                    val kickForAuthRotation = authKeyRotated
                    if (kickForSpace || kickForAuthUpgrade || kickForAuthRotation) {
                        staleSessionsToKick.add(session)
                    }
                }
            }
            if (!hasPendingNetworkChange) {
                pruneStaleDiscoveredPeersNow()
                if (advertiseNsd &&
                    (nsdRegistrationListener == null || prevPeerId != localPeerId || prevBoundHost != refreshedHost)
                ) {
                    unregisterNsdServiceSafe()
                    if (!refreshedHost.isNullOrBlank()) {
                        registerNsdServiceSafe(localPeerId, boundPort)
                    }
                }
                if (discovering.get() && cleanSpaceHash.isNotEmpty() && !refreshedHost.isNullOrBlank()) {
                    if (startUdpDiscoveryLocked()) {
                        shouldSendProbeBurstAfterHotUpdate = true
                    }
                }
            } else if (refreshedIps.isEmpty()) {
                synchronized(discoveredPeersLock) {
                    discoveredPeers.clear()
                }
            }
            startNetworkWatcherLocked()
            boundPort
        } else {
            this.localPeerId = localPeerId
            this.expectedSpaceIdHash = cleanSpaceHash
            this.expectedPairingToken = cleanPairingToken
            this.advertiseNsdEnabled = advertiseNsd
            authenticatedClockOffsetMs = 0L
            seenAuthNonces.clear()
            var createdSocket: ServerSocket? = null
            try {
                val initialIps = findLocalLanIpAddresses()
                val detectedLanIp = initialIps.firstOrNull()
                val initialGw = if (initialIps.isEmpty()) null else findDefaultGatewayIpv4()
                val socket = ServerSocket().apply {
                    reuseAddress = true
                    soTimeout = ACCEPT_POLL_TIMEOUT_MS
                }
                createdSocket = socket
                // 永远绑定通配 0.0.0.0（覆盖 Wi-Fi + 手机热点 AP + 桥接网卡，入站仍有私网白名单与空间哈希强鉴权）
                // preferredPort == 0 时优先尝试固定默认端口 48720，冲突时平滑回退随机端口 0。
                if (preferredPort == 0) {
                    try {
                        socket.bind(InetSocketAddress(LanSyncProtocolSpec.DEFAULT_LAN_PORT))
                    } catch (_: IOException) {
                        socket.bind(InetSocketAddress(0))
                    }
                } else {
                    socket.bind(InetSocketAddress(preferredPort))
                }
                serverSocket = socket
                boundHost = detectedLanIp
                boundPort = socket.localPort
                synchronized(networkChangeLock) {
                    lastObservedNetworkFingerprint = buildNetworkFingerprint(initialIps, initialGw)
                }
                running.set(true)

                if (!executeDaemonLoopSafely { acceptLoop(socket) }) {
                    throw IOException("Failed to schedule LAN acceptLoop on bounded daemon loop executor")
                }
                if (advertiseNsd && !detectedLanIp.isNullOrBlank()) {
                    registerNsdServiceSafe(localPeerId, boundPort)
                }
                startNetworkWatcherLocked()
                boundPort
            } catch (t: Throwable) {
                running.set(false)
                networkWatcherRunning.set(false)
                serverSocket = null
                boundHost = null
                boundPort = 0
                unregisterNsdServiceSafe()
                runCatching { createdSocket?.close() }
                if (t is IOException) throw t
                throw IOException("Failed to start LAN server: ${t.message}", t)
            }
        }
    }
    for (stale in staleSessionsToKick) {
        removeAndNotifyDisconnect(stale)
    }
    val hotUpdateDispatchedNetworkChange = if (wasHotUpdate) {
        pollLocalNetworkChangeNow()
    } else {
        false
    }
    if (!hotUpdateDispatchedNetworkChange && shouldSendProbeBurstAfterHotUpdate) {
        executeIoSafely { sendUdpProbeBurstOnce() }
    }
    return resultPort
}

@Throws(IOException::class)
internal fun LanSyncServerController.connectToPeerImpl(

    host: String,

    port: Int,

    localPeerId: String,

    remotePeerIdHint: String?,

    spaceIdHash: String,

    unbindKey: ByteArray?,

    pairingToken: String,

    lanAuthKey: ByteArray?,
): String {
    if (closed.get()) {
        throw IOException("LanSyncServerController has been closed")
    }
    if (!LanSyncProtocolSpec.isAllowedLanAddress(host)) {
        throw SecurityException("Blocked non-LAN target host: $host")
    }
    require(port in 1024..65535) { "LAN peer port out of range: $port" }
    require(LanSyncProtocolSpec.isSafePeerId(localPeerId)) { "Unsafe localPeerId" }
    if (remotePeerIdHint != null) {
        require(LanSyncProtocolSpec.isSafePeerId(remotePeerIdHint)) { "Unsafe remotePeerIdHint" }
    }
    val cleanPairingToken = pairingToken.trim()
    if (cleanPairingToken.isNotEmpty()) {
        require(LanSyncProtocolSpec.isSafeProtocolId(cleanPairingToken)) { "Unsafe pairingToken" }
    }

    val cleanHost = host.trim().removePrefix("[").removeSuffix("]")
    val currentBoundPort = boundPort
    if (running.get() &&
        currentBoundPort in 1024..65535 &&
        port == currentBoundPort &&
        isSelfLocalAddress(cleanHost)
    ) {
        throw IllegalArgumentException("Blocked self-connection to local LAN server ($cleanHost:$port)")
    }

    val effectiveAuthKey = lanAuthKey?.takeIf { it.isNotEmpty() }
    val cleanSpaceHash = spaceIdHash.trim()
    val initialClockOffset = if (effectiveAuthKey != null && cleanSpaceHash.isNotEmpty()) {
        authenticatedClockOffsetMs
    } else {
        0L
    }
    return connectToPeerAttempt(
        cleanHost = cleanHost,
        port = port,
        localPeerId = localPeerId,
        remotePeerIdHint = remotePeerIdHint,
        cleanSpaceHash = cleanSpaceHash,
        unbindKey = unbindKey,
        cleanPairingToken = cleanPairingToken,
        effectiveAuthKey = effectiveAuthKey,
        clockOffsetMs = initialClockOffset,
        allowClockSkewRetry = true,
    )
}


@Throws(IOException::class)
internal fun LanSyncServerController.connectToPeerAttempt(

    cleanHost: String,

    port: Int,

    localPeerId: String,

    remotePeerIdHint: String?,

    cleanSpaceHash: String,

    unbindKey: ByteArray?,

    cleanPairingToken: String,

    effectiveAuthKey: ByteArray?,

    clockOffsetMs: Long,

    allowClockSkewRetry: Boolean,
): String {
    val hostHeader = if (cleanHost.contains(':')) "[$cleanHost]:$port" else "$cleanHost:$port"
    val socket = openConnectedLanSocket(cleanHost, port)
    var registeredSession: PeerSession? = null
    var retryWithClockOffsetMs: Long? = null
    try {
        val handshakeDeadlineNanos = System.nanoTime() + HANDSHAKE_TIMEOUT_MS * 1_000_000L
        socket.soTimeout = HANDSHAKE_TIMEOUT_MS

        val clientKey = LanSyncProtocolSpec.generateWebSocketClientKey(secureRandom)
        var authTsMs = 0L
        var authNonce = ""
        var authMac = ""
        if (effectiveAuthKey != null && cleanSpaceHash.isNotEmpty()) {
            authTsMs = (System.currentTimeMillis() + clockOffsetMs).coerceAtLeast(1L)
            authNonce = LanSyncProtocolSpec.generateAuthNonceHex(secureRandom)
            authMac = LanSyncProtocolSpec.computeClientHandshakeMacHex(
                lanAuthKey = effectiveAuthKey,
                spaceIdHash = cleanSpaceHash,
                peerId = localPeerId,
                clientKey = clientKey,
                authTsMs = authTsMs,
                authNonce = authNonce,
            )
        }
        val requestText = LanSyncProtocolSpec.buildClientHandshakeRequest(
            hostHeader = hostHeader,
            path = "/sync/v1",
            clientKey = clientKey,
            peerId = localPeerId,
            spaceIdHash = cleanSpaceHash,
            pairingToken = cleanPairingToken,
            authTsMs = authTsMs,
            authNonce = authNonce,
            authMac = authMac,
        )
        val requestBytes = requestText.toByteArray(StandardCharsets.US_ASCII)
        val output = socket.getOutputStream()
        output.write(requestBytes)
        output.flush()
        recordTraffic(sent = requestBytes.size.toLong(), received = 0L)

        val bufferedInput = BufferedInputStream(socket.getInputStream(), IO_BUFFER_BYTES)
        val responseHeaderBytes = readHttpHeaderBlock(bufferedInput, socket, handshakeDeadlineNanos)
        recordTraffic(sent = 0L, received = responseHeaderBytes.size.toLong())
        val responseHeaders = String(responseHeaderBytes, StandardCharsets.US_ASCII)
        val responseStatus = LanSyncProtocolSpec.parseServerHandshakeResponse(responseHeaders, clientKey)
        if (responseStatus.spaceUnbound) {
            val proofVerified = LanSyncProtocolSpec.verifyUnbindProof(
                unbindKey = unbindKey,
                spaceIdHash = cleanSpaceHash,
                clientSecWebSocketKey = clientKey,
                proofHeader = responseStatus.unbindProof,
            )
            if (proofVerified) {
                runCatching {
                    onSpaceUnboundListener?.invoke(cleanHost, port, cleanSpaceHash, responseStatus.statusCode)
                }
                throw LanSyncProtocolSpec.SpaceUnboundException(
                    host = cleanHost,
                    port = port,
                    spaceIdHash = cleanSpaceHash,
                    statusCode = responseStatus.statusCode,
                )
            } else {
                Log.w(TAG, "Rejected unverified 410 SPACE_UNBOUND handshake response on port $port")
                throw UnverifiedSpaceUnboundException(cleanSpaceHash)
            }
        }
        if (!responseStatus.accepted) {
            if (responseStatus.statusCode == LanSyncProtocolSpec.HTTP_STATUS_FORBIDDEN &&
                responseStatus.authError == LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW
            ) {
                val localNowMs = System.currentTimeMillis()
                val serverTsMs = responseStatus.serverTsMs
                if (allowClockSkewRetry &&
                    effectiveAuthKey != null &&
                    cleanSpaceHash.isNotEmpty() &&
                    serverTsMs != null &&
                    responseStatus.serverPeerId.isNotEmpty() &&
                    abs(serverTsMs - localNowMs) <= LanSyncProtocolSpec.MAX_AUTHENTICATED_CLOCK_OFFSET_MS &&
                    LanSyncProtocolSpec.verifyClockSkewServerMac(
                        lanAuthKey = effectiveAuthKey,
                        spaceIdHash = cleanSpaceHash,
                        serverPeerId = responseStatus.serverPeerId,
                        clientPeerId = localPeerId,
                        clientKey = clientKey,
                        authTsMs = authTsMs,
                        authNonce = authNonce,
                        serverTsMs = serverTsMs,
                        actualServerMacHex = responseStatus.serverMac,
                    )
                ) {
                    val calibratedOffset = serverTsMs - localNowMs
                    authenticatedClockOffsetMs = calibratedOffset
                    retryWithClockOffsetMs = calibratedOffset
                } else {
                    throw ClockSkewAuthException(
                        host = cleanHost,
                        port = port,
                        authError = LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW,
                        serverTsMs = serverTsMs,
                        localTsMs = localNowMs,
                    )
                }
            } else {
                val errSuffix = responseStatus.authError?.let { ", $it" }.orEmpty()
                throw SecurityException(
                    "Invalid RFC 6455 server handshake response (HTTP ${responseStatus.statusCode}$errSuffix)",
                )
            }
        }

        if (retryWithClockOffsetMs != null) {
            runCatching { socket.close() }
            return connectToPeerAttempt(
                cleanHost = cleanHost,
                port = port,
                localPeerId = localPeerId,
                remotePeerIdHint = remotePeerIdHint,
                cleanSpaceHash = cleanSpaceHash,
                unbindKey = unbindKey,
                cleanPairingToken = cleanPairingToken,
                effectiveAuthKey = effectiveAuthKey,
                clockOffsetMs = retryWithClockOffsetMs,
                allowClockSkewRetry = false,
            )
        }

        if (effectiveAuthKey != null && cleanSpaceHash.isNotEmpty()) {
            val serverMacValid = LanSyncProtocolSpec.verifyServerHandshakeMac(
                lanAuthKey = effectiveAuthKey,
                spaceIdHash = cleanSpaceHash,
                serverPeerId = responseStatus.serverPeerId,
                clientPeerId = localPeerId,
                clientKey = clientKey,
                authTsMs = authTsMs,
                authNonce = authNonce,
                actualServerMacHex = responseStatus.serverMac,
            )
            if (!serverMacValid) {
                throw SecurityException("LAN server failed mutual challenge-response authentication")
            }
        }

        val peerId = responseStatus.serverPeerId.takeIf { it.isNotEmpty() }
            ?: extractPeerIdFromHeaders(responseHeaders)
            ?: remotePeerIdHint
            ?: "lan_${cleanHost.replace(':', '_').replace('.', '_')}_$port"
        val safePeerId = if (LanSyncProtocolSpec.isSafePeerId(peerId)) peerId else "lan-peer-$port"

        socket.soTimeout = IDLE_READ_TIMEOUT_MS
        val session = PeerSession(
            sessionKey = buildSessionKey(safePeerId, isClientRole = true),
            peerId = safePeerId,
            remoteHost = cleanHost,
            spaceIdHash = cleanSpaceHash,
            socket = socket,
            output = output,
            isClientRole = true,
            proofNonce = authNonce,
            authenticated = effectiveAuthKey != null && cleanSpaceHash.isNotEmpty(),
        )
        if (!registerSession(session)) {
            throw IOException("LanSyncServerController stopped or closed during connectToPeer")
        }
        registeredSession = session
        if (!executeIoSafely { readFrameLoop(session, bufferedInput) }) {
            removeAndNotifyDisconnect(session)
            registeredSession = null
            throw IOException("Failed to schedule LAN readFrameLoop on bounded IO executor")
        }
        runCatching { onPeerConnectedListener?.invoke(safePeerId, cleanHost, false) }
        return safePeerId
    } catch (t: Throwable) {
        if (registeredSession != null) {
            removeAndNotifyDisconnect(registeredSession)
        } else {
            runCatching { socket.close() }
        }
        if (t is IOException || t is SecurityException || t is IllegalArgumentException) throw t
        throw IOException("Failed to connect LAN peer: ${t.message}", t)
    }
}


/**
 * P0-02 + P1-NET-02: 建立面向局域网/热点的 TCP 连接，突破 Android 10+ 无外网热点默认路由被蜂窝劫持，
 * 同时严防热点双并发或非白名单热点网卡场景将热点客户端目标误绑到上游 Wi-Fi 干等 5s。
 */
@Throws(IOException::class)
internal fun LanSyncServerController.openConnectedLanSocket(cleanHost: String, port: Int): Socket {
    val targetAddr = InetAddress.getByName(cleanHost)
    val endpoint = InetSocketAddress(targetAddr, port)
    val inLocalHotspotSubnet = LanSyncNetworkHelpers.isHostInLocalHotspotSubnet(cleanHost)
    val wifiNetInfo = if (inLocalHotspotSubnet) null else LanSyncServerController.findWifiNetworkInfo(appContext, cleanHost)

    if (wifiNetInfo != null &&
        LanSyncServerController.shouldBindTcpSocketToWifiNetwork(
            targetHost = cleanHost,
            wifiSubnets = wifiNetInfo.ipv4Subnets,
            wifiGatewayIpv4 = wifiNetInfo.gatewayIpv4,
            inLocalHotspotSubnet = inLocalHotspotSubnet,
        )
    ) {
        val wifiSocket = Socket()
        var boundToWifi = false
        try {
            wifiSocket.tcpNoDelay = true
            boundToWifi = LanSyncServerController.bindSocketToNetworkObject(wifiNetInfo.network, wifiSocket)
            wifiSocket.connect(endpoint, CONNECT_TIMEOUT_MS)
            return wifiSocket
        } catch (wifiErr: IOException) {
            runCatching { wifiSocket.close() }
            if (!boundToWifi || wifiNetInfo.matchesTargetSubnet) {
                throw wifiErr
            }
            // 绑定 Wi-Fi 后目标不在该 Wi-Fi 子网内且连接失败：安全降级尝试一次直连
            val fallbackSocket = Socket()
            try {
                fallbackSocket.tcpNoDelay = true
                fallbackSocket.connect(endpoint, FALLBACK_DIRECT_CONNECT_TIMEOUT_MS)
                return fallbackSocket
            } catch (_: IOException) {
                runCatching { fallbackSocket.close() }
                throw wifiErr
            }
        } catch (t: Throwable) {
            runCatching { wifiSocket.close() }
            if (t is IOException) throw t
            throw IOException("Failed to connect LAN socket: ${t.message}", t)
        }
    }

    val directSocket = Socket()
    try {
        directSocket.tcpNoDelay = true
        directSocket.connect(endpoint, CONNECT_TIMEOUT_MS)
        return directSocket
    } catch (t: Throwable) {
        runCatching { directSocket.close() }
        if (t is IOException) throw t
        throw IOException("Failed to connect LAN socket: ${t.message}", t)
    }
}

internal fun LanSyncServerController.sendFrameImpl(peerId: String, encryptedBytes: ByteArray): Boolean {
    val wrapped = LanSyncProtocolSpec.encodeAppDataPacket(encryptedBytes)
    val candidates = resolveWritableSessionsForPeer(peerId)
    for (session in candidates) {
        if (writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_BINARY, wrapped)) {
            return true
        }
    }
    return false
}

internal fun LanSyncServerController.broadcastFrameImpl(encryptedBytes: ByteArray): Int {
    if (sessions.isEmpty()) return 0
    val wrapped = LanSyncProtocolSpec.encodeAppDataPacket(encryptedBytes)
    val groupedByPeer = LinkedHashMap<String, MutableList<PeerSession>>()
    for (session in sessions.values) {
        if (!session.isAlive()) continue
        groupedByPeer.getOrPut(session.peerId) { ArrayList(2) }.add(session)
    }
    var delivered = 0
    for (peerSessions in groupedByPeer.values) {
        peerSessions.sortByDescending { it.lastActiveAtMs.get() }
        for (session in peerSessions) {
            if (writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_BINARY, wrapped)) {
                delivered++
                break
            }
        }
    }
    return delivered
}

@Throws(IOException::class)
internal fun LanSyncServerController.sendEncryptedStreamResumableImpl(

    peerId: String,

    transferId: String,

    input: InputStream,

    totalBytes: Long,

    resumeOffset: Long,

    chunkSize: Int,

    onProgress: ((sentBytes: Long, totalBytes: Long) -> Unit)?,
): Long {
    require(LanSyncProtocolSpec.isSafeTransferId(transferId)) { "Unsafe transferId: $transferId" }
    require(totalBytes >= 0L && resumeOffset in 0L..totalBytes) {
        "Invalid stream range: resumeOffset=$resumeOffset, totalBytes=$totalBytes"
    }
    val safeChunkSize = chunkSize.coerceIn(
        LanSyncProtocolSpec.MIN_CHUNK_SIZE_BYTES,
        LanSyncProtocolSpec.MAX_CHUNK_SIZE_BYTES,
    )
    val session = resolveWritableSessionsForPeer(peerId).firstOrNull() ?: return resumeOffset

    var skipped = 0L
    while (skipped < resumeOffset) {
        val s = input.skip(resumeOffset - skipped)
        if (s <= 0L) {
            if (input.read() < 0) {
                throw EOFException("Input stream shorter than resumeOffset ($skipped < $resumeOffset)")
            }
            skipped += 1L
        } else {
            skipped += s
        }
    }

    var currentOffset = skipped
    val buffer = ByteArray(safeChunkSize)
    while (currentOffset < totalBytes && session.isAlive()) {
        val remaining = (totalBytes - currentOffset).coerceAtMost(safeChunkSize.toLong()).toInt()
        val read = input.read(buffer, 0, remaining)
        if (read <= 0) break
        val slice = if (read == buffer.size) buffer.copyOf() else buffer.copyOf(read)
        val chunkPacket = LanSyncProtocolSpec.encodeBlobChunk(
            transferId = transferId,
            offset = currentOffset,
            totalBytes = totalBytes,
            data = slice,
        )
        if (!writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_BINARY, chunkPacket)) {
            break
        }
        currentOffset += read.toLong()
        runCatching { onProgress?.invoke(currentOffset, totalBytes) }
    }
    return currentOffset
}

internal fun LanSyncServerController.disconnectPeerImpl(peerId: String) {
    val targetPeer = peerId.trim()
    if (targetPeer.isEmpty()) return
    val toClose = ArrayList<PeerSession>(2)
    for (session in sessions.values) {
        if (session.peerId == targetPeer) {
            toClose.add(session)
        }
    }
    for (session in toClose) {
        removeAndNotifyDisconnect(session)
    }
}

internal fun LanSyncServerController.getStatusImpl(): LanServerStatus {
    val discoveredSnapshot = synchronized(discoveredPeersLock) {
        ArrayList(discoveredPeers.values)
    }
    val isRunning = running.get()
    val currentHost = findLocalLanIpAddress()
    if (isRunning) {
        boundHost = currentHost
    }
    return LanServerStatus(
        running = isRunning,
        boundHost = currentHost,
        port = if (isRunning) boundPort else 0,
        serviceName = registeredServiceName,
        connectedPeers = sessions.values.filter { it.isAlive() }.map { it.peerId }.distinct(),
        discoveredPeers = discoveredSnapshot,
        totalSentBytes = totalSentBytes.get(),
        totalReceivedBytes = totalReceivedBytes.get(),
    )
}

internal fun LanSyncServerController.getLocalLanDiagnosticsImpl(): LocalLanDiagnostics {
    val isRunning = running.get()
    val allIps = findLocalLanIpAddresses()
    val preferredHost = allIps.firstOrNull()
    if (isRunning) {
        boundHost = preferredHost
    }
    val gateway = if (allIps.isEmpty()) null else findDefaultGatewayIpv4()
    return LocalLanDiagnostics(
        host = preferredHost,
        port = if (isRunning) boundPort else 0,
        serverRunning = isRunning,
        gateway = gateway,
        allLanIps = allIps,
        isLikelyEmulatorNat = LanSyncProtocolSpec.isLikelyEmulatorNat(allIps, gateway),
    )
}

internal fun LanSyncServerController.stopInternal(immediateClose: Boolean, reason: String = "stopped") {
    val srv: ServerSocket?
    val active: List<PeerSession>
    val wasRunning: Boolean
    synchronized(lifecycleLock) {
        wasRunning = running.getAndSet(false)
        networkWatcherGen.incrementAndGet()
        networkWatcherRunning.set(false)
        authenticatedClockOffsetMs = 0L
        stopDiscoveryLocked()
        unregisterNsdServiceSafe()
        replaceGatewayFallbackUnbindKeyLocked(null)
        replaceLanAuthKeyLocked(null)
        replaceLanDiscoveryKeyLocked(null)
        seenAuthNonces.clear()
        srv = serverSocket
        serverSocket = null
        boundHost = null
        boundPort = 0
        synchronized(networkChangeLock) {
            lastObservedNetworkFingerprint = null
        }
        expectedPairingToken = ""
        active = ArrayList(sessions.values)
        sessions.clear()
        pendingNsdResolves.clear()
        synchronized(discoveredPeersLock) {
            discoveredPeers.clear()
        }
        synchronized(ackOffsetsLock) {
            lastAckedOffsets.clear()
        }
        synchronized(udpRateLimitLock) {
            udpRateLimitByIp.clear()
        }
    }

    if (srv != null) {
        runCatching { srv.close() }
    }

    // P0-04: 停服清空 sessions 前后对每个已断开 peer 回调断连事件，并派发 lan_server_stopped 确保 Dart 状态零假阳性
    val disconnectedPeerIds = active.map { it.peerId }.distinct()
    for (peerId in disconnectedPeerIds) {
        runCatching { onPeerDisconnectedListener?.invoke(peerId) }
    }
    if (wasRunning || disconnectedPeerIds.isNotEmpty()) {
        runCatching { onServerStoppedListener?.invoke(reason, disconnectedPeerIds) }
    }

    if (active.isEmpty()) return

    for (session in active) {
        session.closing.set(true)
    }

    if (immediateClose || closed.get()) {
        for (session in active) {
            session.closeQuietly()
        }
        return
    }

    val scheduled = executeIoSafely {
        val deadlineNanos = System.nanoTime() + CLOSE_FLUSH_TIMEOUT_MS * 1_000_000L
        for (session in active) {
            if (System.nanoTime() < deadlineNanos) {
                sendBestEffortCloseFrame(session)
            }
            session.closeQuietly()
        }
    }
    if (!scheduled) {
        for (session in active) {
            session.closeQuietly()
        }
    }
}

internal fun LanSyncServerController.sendBestEffortCloseFrame(session: PeerSession) {
    if (session.closed.get() || session.socket.isClosed) return
    runCatching {
        session.socket.soTimeout = CLOSE_FLUSH_TIMEOUT_MS
        val maskKey = if (session.isClientRole) {
            ByteArray(4).also { secureRandom.nextBytes(it) }
        } else {
            null
        }
        val closeBytes = LanSyncProtocolSpec.encodeFrame(
            payload = ByteArray(0),
            opcode = LanSyncProtocolSpec.OPCODE_CLOSE,
            fin = true,
            maskKey = maskKey,
        )
        synchronized(session.writeLock) {
            if (!session.closed.get() && !session.socket.isClosed) {
                session.output.write(closeBytes)
                session.output.flush()
            }
        }
    }
}
