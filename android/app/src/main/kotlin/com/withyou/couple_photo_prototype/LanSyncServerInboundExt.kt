package com.withyou.couple_photo_prototype

import java.io.IOException
import java.io.InputStream
import java.net.ServerSocket
import java.net.Socket
import java.util.Arrays
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.net.SocketTimeoutException
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.RejectedExecutionException
import com.withyou.couple_photo_prototype.LanSyncServerController.PeerSession
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.HANDSHAKE_TIMEOUT_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.IDLE_READ_TIMEOUT_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.FRAME_BODY_TIMEOUT_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.UNBIND_GRACEFUL_FLUSH_WINDOW_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.IO_BUFFER_BYTES
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.INITIAL_FRAGMENT_BUFFER_BYTES
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.FRAGMENT_BUFFER_SHRINK_THRESHOLD_BYTES
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.IO_MAX_POOL_SIZE
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.MAX_CONCURRENT_PEERS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.MAX_PRE_AUTH_CONNECTIONS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.MAX_INBOUND_PER_PEER
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.MAX_MISSED_PONGS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.MAX_EMPTY_CONTINUATION_FRAMES
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.PING_PAYLOAD

// =========================================================================
// 内部网络循环与辅助逻辑
// =========================================================================
internal fun LanSyncServerController.executeDaemonLoopSafely(task: () -> Unit): Boolean {
    if (closed.get() || daemonLoopExecutor.isShutdown) return false
    return try {
        daemonLoopExecutor.execute(task)
        true
    } catch (_: RejectedExecutionException) {
        false
    } catch (_: Throwable) {
        false
    }
}

internal fun LanSyncServerController.executeIoSafely(task: () -> Unit): Boolean {
    if (closed.get() || ioExecutor.isShutdown) return false
    return try {
        ioExecutor.execute(task)
        true
    } catch (_: RejectedExecutionException) {
        false
    } catch (_: Throwable) {
        false
    }
}

internal fun LanSyncServerController.tryAcquirePreAuthSlot(): Boolean {
    while (true) {
        val current = preAuthConnections.get()
        if (current >= MAX_PRE_AUTH_CONNECTIONS) return false
        if (preAuthConnections.compareAndSet(current, current + 1)) return true
    }
}

internal fun LanSyncServerController.acceptLoop(srv: ServerSocket) {
    while (running.get() && !closed.get() && !srv.isClosed) {
        try {
            val clientSocket = srv.accept()
            // R1-S-04: 接管 Socket 第一时间设置握手读超时，杜绝排队慢连接无超时挂死
            runCatching { clientSocket.soTimeout = HANDSHAKE_TIMEOUT_MS }
            if (!running.get() || closed.get()) {
                runCatching { clientSocket.close() }
                break
            }
            val remoteIp = clientSocket.inetAddress?.hostAddress
            if (!LanSyncProtocolSpec.isAllowedLanAddress(remoteIp)) {
                runCatching { clientSocket.close() }
                continue
            }
            if (sessions.size >= MAX_CONCURRENT_PEERS * 2 || ioExecutor.activeCount >= IO_MAX_POOL_SIZE) {
                runCatching { clientSocket.close() }
                continue
            }
            if (!tryAcquirePreAuthSlot()) {
                runCatching { clientSocket.close() }
                continue
            }
            if (!executeIoSafely { handleInboundClient(clientSocket, preAuthAcquired = true) }) {
                preAuthConnections.decrementAndGet()
                runCatching { clientSocket.close() }
            }
        } catch (_: SocketTimeoutException) {
            // 轮询退出检查，正常继续
        } catch (_: IOException) {
            if (!running.get() || closed.get()) break
        } catch (_: Throwable) {
            if (!running.get() || closed.get()) break
        }
    }
}

internal fun LanSyncServerController.recordAndCheckAuthNonceLocked(nonce: String, nowMs: Long): Boolean {
    val expireBefore = nowMs - LanSyncProtocolSpec.AUTH_REPLAY_WINDOW_MS * 2L
    val it = seenAuthNonces.entries.iterator()
    while (it.hasNext()) {
        val entry = it.next()
        if (entry.value < expireBefore) {
            it.remove()
        } else {
            break
        }
    }
    if (seenAuthNonces.containsKey(nonce)) {
        return false
    }
    seenAuthNonces[nonce] = nowMs
    return true
}

internal fun LanSyncServerController.handleInboundClient(socket: Socket, preAuthAcquired: Boolean) {
    var preAuthReleased = !preAuthAcquired
    fun releasePreAuthSlot() {
        if (!preAuthReleased) {
            preAuthReleased = true
            preAuthConnections.decrementAndGet()
        }
    }

    val remoteHost = socket.inetAddress?.hostAddress
    if (!LanSyncProtocolSpec.isAllowedLanAddress(remoteHost)) {
        releasePreAuthSlot()
        runCatching { socket.close() }
        return
    }
    try {
        socket.tcpNoDelay = true
        val handshakeDeadlineNanos = System.nanoTime() + HANDSHAKE_TIMEOUT_MS * 1_000_000L
        socket.soTimeout = HANDSHAKE_TIMEOUT_MS
        val bufferedInput = BufferedInputStream(socket.getInputStream(), IO_BUFFER_BYTES)
        val headerBytes = readHttpHeaderBlock(bufferedInput, socket, handshakeDeadlineNanos)
        recordTraffic(sent = 0L, received = headerBytes.size.toLong())

        val rawHeaders = String(headerBytes, StandardCharsets.US_ASCII)
        val handshake = LanSyncProtocolSpec.parseClientHandshakeRequest(rawHeaders)
        if (handshake == null) {
            val reject = "HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n"
                .toByteArray(StandardCharsets.US_ASCII)
            runCatching {
                socket.getOutputStream().write(reject)
                socket.getOutputStream().flush()
                recordTraffic(sent = reject.size.toLong(), received = 0L)
            }
            runCatching { socket.close() }
            return
        }

        // R1-D-32 & R1-S-02: 在 lifecycleLock 内原子完成空间/墓碑复检 + WS 双向 Challenge-Response 验签 +
        // 防重放 nonce 登记 + 仅认证通过后的 V11.7 切网热替换收集与新会话占位，杜绝未认证踢线与 TOCTOU 竞态。
        val output = socket.getOutputStream()
        val tombstoneHashesSnapshot = getUnboundSpaceHashesSnapshot()
        var authOutcome = LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403
        var forbiddenAuthError: String? = null
        var forbiddenServerTsMs: Long? = null
        var forbiddenServerPeerId: String? = null
        var forbiddenServerMac: String? = null
        var serverStopped = false
        var registeredSession: PeerSession? = null
        var serverMacHex = ""
        var responseLocalPeerId = ""
        val staleSessionsToKick = ArrayList<PeerSession>()

        synchronized(lifecycleLock) {
            if (!running.get() || closed.get()) {
                serverStopped = true
            } else {
                authOutcome = LanSyncProtocolSpec.evaluateInboundSpaceAuthorization(
                    expectedSpaceIdHash = expectedSpaceIdHash,
                    actualSpaceIdHash = handshake.spaceIdHash,
                    unboundSpaceHashes = tombstoneHashesSnapshot,
                    requireExpectedSpaceHash = true,
                    expectedPairingToken = expectedPairingToken,
                    actualPairingToken = handshake.pairingToken,
                )
                val activeAuthKey = expectedLanAuthKey
                // P0-07: 待配对期间若对端已凭正式 spaceMasterKey 派生 lanAuthKey 发起合法双向 HMAC 鉴权，
                // 即使未携带临时 pairingToken 也允许进入强密码学验签并升级放行，根治 pair_ack 回连 403 竞态。
                val allowMutualAuthUpgrade = authOutcome == LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403 &&
                    activeAuthKey != null &&
                    activeAuthKey.isNotEmpty() &&
                    handshake.authMac.isNotEmpty() &&
                    LanSyncProtocolSpec.canUpgradePairingWithValidMutualAuth(
                        expectedSpaceIdHash = expectedSpaceIdHash,
                        actualSpaceIdHash = handshake.spaceIdHash,
                        expectedPairingToken = expectedPairingToken,
                        actualPairingToken = handshake.pairingToken,
                        unboundSpaceHashes = tombstoneHashesSnapshot,
                    )
                var sessionAuthenticated = false
                if (authOutcome == LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED || allowMutualAuthUpgrade) {
                    if (activeAuthKey != null && activeAuthKey.isNotEmpty()) {
                        val nowMs = System.currentTimeMillis()
                        when (
                            LanSyncProtocolSpec.evaluateClientHandshakeMac(
                                lanAuthKey = activeAuthKey,
                                spaceIdHash = handshake.spaceIdHash,
                                peerId = handshake.peerId,
                                clientKey = handshake.clientKey,
                                authTsMs = handshake.authTsMs,
                                authNonce = handshake.authNonce,
                                actualMacHex = handshake.authMac,
                                nowMs = nowMs,
                            )
                        ) {
                            LanSyncProtocolSpec.ClientHandshakeMacCheckResult.VALID -> {
                                val nonceFresh = recordAndCheckAuthNonceLocked(handshake.authNonce, nowMs)
                                if (!nonceFresh) {
                                    authOutcome = LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403
                                } else {
                                    authOutcome = LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED
                                    sessionAuthenticated = true
                                    serverMacHex = LanSyncProtocolSpec.computeServerHandshakeMacHex(
                                        lanAuthKey = activeAuthKey,
                                        spaceIdHash = handshake.spaceIdHash,
                                        serverPeerId = localPeerId,
                                        clientPeerId = handshake.peerId,
                                        clientKey = handshake.clientKey,
                                        authTsMs = handshake.authTsMs,
                                        authNonce = handshake.authNonce,
                                    )
                                }
                            }
                            LanSyncProtocolSpec.ClientHandshakeMacCheckResult.CLOCK_SKEW -> {
                                authOutcome = LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403
                                forbiddenAuthError = LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW
                                forbiddenServerTsMs = nowMs
                                forbiddenServerPeerId = localPeerId
                                forbiddenServerMac = runCatching {
                                    LanSyncProtocolSpec.computeClockSkewServerMacHex(
                                        lanAuthKey = activeAuthKey,
                                        spaceIdHash = handshake.spaceIdHash,
                                        serverPeerId = localPeerId,
                                        clientPeerId = handshake.peerId,
                                        clientKey = handshake.clientKey,
                                        authTsMs = handshake.authTsMs,
                                        authNonce = handshake.authNonce,
                                        serverTsMs = nowMs,
                                    )
                                }.getOrNull()
                            }
                            LanSyncProtocolSpec.ClientHandshakeMacCheckResult.INVALID -> {
                                authOutcome = LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403
                            }
                        }
                    }
                }
                if (authOutcome == LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED) {
                    responseLocalPeerId = localPeerId
                    val candidateSession = PeerSession(
                        sessionKey = buildSessionKey(handshake.peerId, isClientRole = false),
                        peerId = handshake.peerId,
                        remoteHost = remoteHost!!,
                        spaceIdHash = handshake.spaceIdHash,
                        socket = socket,
                        output = output,
                        isClientRole = false,
                        authenticated = sessionAuthenticated,
                        proofNonce = handshake.authNonce,
                    )
                    // 仅在密码学/令牌鉴权通过后，才允许 V11.7 切网热替换旧入站会话，绝不让未认证连接触碰现有伴侣会话
                    val existingSamePeerInbound = sessions.values.filter {
                        it.peerId == handshake.peerId && !it.isClientRole && it.isAlive()
                    }
                    for (stale in existingSamePeerInbound) {
                        if (stale.remoteHost != remoteHost) {
                            staleSessionsToKick.add(stale)
                        }
                    }
                    val remainingSameHost = existingSamePeerInbound
                        .filter { it.remoteHost == remoteHost }
                        .sortedBy { it.lastActiveAtMs.get() }
                    if (remainingSameHost.size >= MAX_INBOUND_PER_PEER) {
                        val excessCount = remainingSameHost.size - MAX_INBOUND_PER_PEER + 1
                        for (idx in 0 until excessCount) {
                            staleSessionsToKick.add(remainingSameHost[idx])
                        }
                    }
                    val previous = sessions.put(candidateSession.sessionKey, candidateSession)
                    if (previous != null && previous !== candidateSession) {
                        staleSessionsToKick.add(previous)
                    }
                    registeredSession = candidateSession
                }
            }
        }

        if (serverStopped) {
            runCatching { socket.close() }
            return
        }

        when (authOutcome) {
            LanSyncProtocolSpec.HandshakeAuthDecision.SPACE_UNBOUND_410 -> {
                val unbindKey = findUnboundTombstoneKeyCopy(handshake.spaceIdHash)
                val proofHex = try {
                    if (unbindKey != null && unbindKey.isNotEmpty()) {
                        LanSyncProtocolSpec.computeUnbindProofHex(
                            unbindKey = unbindKey,
                            spaceIdHash = handshake.spaceIdHash,
                            clientSecWebSocketKey = handshake.clientKey,
                        )
                    } else {
                        null
                    }
                } finally {
                    unbindKey?.let { Arrays.fill(it, 0.toByte()) }
                }
                val gone = LanSyncProtocolSpec.buildSpaceUnboundHandshakeResponse(proofHex)
                    .toByteArray(StandardCharsets.US_ASCII)
                runCatching {
                    output.write(gone)
                    output.flush()
                    recordTraffic(sent = gone.size.toLong(), received = 0L)
                }
                runCatching { socket.close() }
                return
            }
            LanSyncProtocolSpec.HandshakeAuthDecision.FORBIDDEN_403 -> {
                val forbidden = LanSyncProtocolSpec.buildForbiddenHandshakeResponse(
                    authError = forbiddenAuthError,
                    serverTsMs = forbiddenServerTsMs,
                    serverPeerId = forbiddenServerPeerId,
                    serverMac = forbiddenServerMac,
                ).toByteArray(StandardCharsets.US_ASCII)
                runCatching {
                    output.write(forbidden)
                    output.flush()
                    recordTraffic(sent = forbidden.size.toLong(), received = 0L)
                }
                runCatching { socket.close() }
                return
            }
            LanSyncProtocolSpec.HandshakeAuthDecision.AUTHORIZED -> Unit
        }

        val candidateSession = registeredSession ?: run {
            runCatching { socket.close() }
            return
        }

        try {
            val responseBytes = LanSyncProtocolSpec.buildServerHandshakeResponse(
                secWebSocketKey = handshake.clientKey,
                serverPeerId = responseLocalPeerId,
                serverMac = serverMacHex,
            ).toByteArray(StandardCharsets.US_ASCII)
            output.write(responseBytes)
            output.flush()
            recordTraffic(sent = responseBytes.size.toLong(), received = 0L)
            socket.soTimeout = IDLE_READ_TIMEOUT_MS
        } catch (writeErr: Throwable) {
            sessions.remove(candidateSession.sessionKey, candidateSession)
            candidateSession.closeQuietly()
            throw writeErr
        }

        // 101 握手已成功落网后，在锁外平滑关闭被热替换的旧会话（此时 candidateSession 已在线，避免 UI 假断连闪烁）
        for (stale in staleSessionsToKick) {
            removeAndNotifyDisconnect(stale)
        }

        releasePreAuthSlot()
        runCatching { onPeerConnectedListener?.invoke(candidateSession.peerId, candidateSession.remoteHost, true) }
        readFrameLoop(candidateSession, bufferedInput)
    } catch (_: Throwable) {
        runCatching { socket.close() }
    } finally {
        releasePreAuthSlot()
    }
}

internal fun LanSyncServerController.readFrameLoop(session: PeerSession, input: InputStream) {
    var fragmentBuffer = ByteArrayOutputStream(INITIAL_FRAGMENT_BUFFER_BYTES)
    var fragmentedOpcode = -1
    var emptyContinuationCount = 0
    var missedPongs = 0
    try {
        while (!session.closed.get() && !session.closing.get()) {
            val frame = try {
                LanSyncProtocolSpec.decodeFrame(
                    input = input,
                    requireMasked = !session.isClientRole,
                    maxPayloadBytes = LanSyncProtocolSpec.MAX_WS_FRAME_BYTES,
                    frameBodyTimeoutMs = FRAME_BODY_TIMEOUT_MS,
                )
            } catch (_: SocketTimeoutException) {
                if (missedPongs >= MAX_MISSED_PONGS) {
                    break
                }
                missedPongs++
                // 空闲心跳保活：发 PING 写成功绝不反向 touch() 掩盖半开连接
                if (!writeSessionFrame(
                        session = session,
                        opcode = LanSyncProtocolSpec.OPCODE_PING,
                        payload = PING_PAYLOAD,
                        updateActivityTimestamp = false,
                    )
                ) {
                    break
                }
                continue
            } ?: break

            missedPongs = 0
            val approxWireReceived = estimateFrameWireBytes(frame.payload.size, frame.masked)
            session.touch()
            recordTraffic(sent = 0L, received = approxWireReceived)

            when (frame.opcode) {
                LanSyncProtocolSpec.OPCODE_PING -> {
                    writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_PONG, frame.payload)
                }
                LanSyncProtocolSpec.OPCODE_PONG -> {
                    // 已重置 missedPongs = 0，完成心跳确认
                }
                LanSyncProtocolSpec.OPCODE_CLOSE -> {
                    writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_CLOSE, ByteArray(0))
                    break
                }
                LanSyncProtocolSpec.OPCODE_BINARY, LanSyncProtocolSpec.OPCODE_TEXT -> {
                    if (frame.fin && fragmentedOpcode < 0) {
                        dispatchInboundPayload(session, frame.payload)
                    } else if (!frame.fin && fragmentedOpcode < 0) {
                        fragmentBuffer.reset()
                        fragmentBuffer.write(frame.payload)
                        fragmentedOpcode = frame.opcode
                        emptyContinuationCount = 0
                    } else {
                        // 违反分片顺序，关闭异常连接
                        break
                    }
                }
                LanSyncProtocolSpec.OPCODE_CONTINUATION -> {
                    if (fragmentedOpcode < 0) break
                    if (frame.payload.isEmpty() && !frame.fin) {
                        emptyContinuationCount++
                        if (emptyContinuationCount > MAX_EMPTY_CONTINUATION_FRAMES) {
                            break
                        }
                    } else {
                        emptyContinuationCount = 0
                    }
                    if (fragmentBuffer.size() + frame.payload.size > LanSyncProtocolSpec.MAX_WS_FRAME_BYTES) {
                        break
                    }
                    fragmentBuffer.write(frame.payload)
                    if (frame.fin) {
                        val assembled = fragmentBuffer.toByteArray()
                        if (assembled.size > FRAGMENT_BUFFER_SHRINK_THRESHOLD_BYTES) {
                            fragmentBuffer = ByteArrayOutputStream(INITIAL_FRAGMENT_BUFFER_BYTES)
                        } else {
                            fragmentBuffer.reset()
                        }
                        fragmentedOpcode = -1
                        emptyContinuationCount = 0
                        dispatchInboundPayload(session, assembled)
                    }
                }
                else -> break
            }
        }
    } catch (_: Throwable) {
        // 任何解码、越界、断连异常均优雅收敛，绝不崩溃
    } finally {
        removeAndNotifyDisconnect(session)
    }
}

internal fun LanSyncServerController.dispatchInboundPayload(session: PeerSession, payload: ByteArray) {
    if (LanSyncProtocolSpec.hasPacketMagic(payload)) {
        when (payload[4]) {
            LanSyncProtocolSpec.PACKET_TYPE_APP_DATA -> {
                val appBytes = LanSyncProtocolSpec.decodeAppDataPacket(payload) ?: return
                runCatching { emitInboundFrameCallback(session.peerId, appBytes) }
            }
            LanSyncProtocolSpec.PACKET_TYPE_BLOB_CHUNK -> {
                val chunk = LanSyncProtocolSpec.decodeBlobChunk(payload) ?: return
                runCatching { onBlobChunkReceivedListener?.invoke(session.peerId, chunk) }
                val nextOffset = chunk.offset + chunk.data.size.toLong()
                val ackPacket = LanSyncProtocolSpec.encodeBlobAck(chunk.transferId, nextOffset)
                writeSessionFrame(session, LanSyncProtocolSpec.OPCODE_BINARY, ackPacket)
            }
            LanSyncProtocolSpec.PACKET_TYPE_BLOB_ACK -> {
                val ack = LanSyncProtocolSpec.decodeBlobAck(payload) ?: return
                synchronized(ackOffsetsLock) {
                    val cur = lastAckedOffsets[ack.transferId] ?: 0L
                    lastAckedOffsets[ack.transferId] = if (ack.ackedOffset > cur) ack.ackedOffset else cur
                }
            }
        }
        return
    }
    runCatching { emitInboundFrameCallback(session.peerId, payload) }
}

internal fun LanSyncServerController.writeSessionFrame(
    session: PeerSession,
    opcode: Int,
    payload: ByteArray,
    updateActivityTimestamp: Boolean = true,
): Boolean {
    if (session.closed.get() || session.closing.get()) return false
    val encoded = try {
        val maskKey = if (session.isClientRole) {
            ByteArray(4).also { secureRandom.nextBytes(it) }
        } else {
            null
        }
        LanSyncProtocolSpec.encodeFrame(
            payload = payload,
            opcode = opcode,
            fin = true,
            maskKey = maskKey,
        )
    } catch (_: IllegalArgumentException) {
        // 单帧参数超限等非法参数错误仅拒绝本次发送，不误杀健康连接
        return false
    }

    return try {
        synchronized(session.writeLock) {
            if (session.closed.get() || session.closing.get()) return false
            session.output.write(encoded)
            session.output.flush()
        }
        if (updateActivityTimestamp) {
            session.touch()
        }
        recordTraffic(sent = encoded.size.toLong(), received = 0L)
        true
    } catch (_: Throwable) {
        removeAndNotifyDisconnect(session)
        false
    }
}

internal fun LanSyncServerController.removeAndNotifyDisconnect(session: PeerSession) {
    val removed = sessions.remove(session.sessionKey, session)
    session.closeQuietly()
    if (removed && !hasActiveSessionForPeer(session.peerId)) {
        runCatching { onPeerDisconnectedListener?.invoke(session.peerId) }
    }
}


/**
 * P0-05: 解绑驱逐活跃会话时，立即将其移出 sessions 并标记 closing（零延迟阻断新业务帧并通知断连），
 * 但在后台先 flush 输出流 + 发送 RFC 6455 Close 帧 + shutdownOutput 优雅发 FIN 并留出短排空窗，
 * 防止立刻 TCP RST 撕毁刚写入内核缓冲区的 `spaceUnbind` 控制帧。
 */
internal fun LanSyncServerController.removeAndGracefullyCloseForUnbind(session: PeerSession) {
    val removed = sessions.remove(session.sessionKey, session)
    session.closing.set(true)
    if (removed && !hasActiveSessionForPeer(session.peerId)) {
        runCatching { onPeerDisconnectedListener?.invoke(session.peerId) }
    }
    val scheduled = executeIoSafely {
        runCatching {
            synchronized(session.writeLock) {
                if (!session.closed.get() && !session.socket.isClosed) {
                    session.output.flush()
                }
            }
        }
        sendBestEffortCloseFrame(session)
        runCatching {
            if (!session.socket.isClosed) {
                session.socket.shutdownOutput()
            }
        }
        runCatching { Thread.sleep(UNBIND_GRACEFUL_FLUSH_WINDOW_MS) }
        session.closeQuietly()
    }
    if (!scheduled) {
        sendBestEffortCloseFrame(session)
        session.closeQuietly()
    }
}

internal fun LanSyncServerController.buildSessionKey(peerId: String, isClientRole: Boolean): String {
    val id = sessionSeq.incrementAndGet()
    return if (isClientRole) "$peerId#out#$id" else "$peerId#in#$id"
}


/**
 * 解析可写对端会话列表（按优先级排序）：
 * - 当指定非空 `peerId` 时，严格仅返回精确匹配 `session.peerId == targetPeer` 的活跃会话（最新活跃优先），
 *   严禁回退到其他设备的连接（彻底消除跨设备路由劫持）；
 * - 仅当 `targetPeer.isEmpty()` 时，才按入站优先、出站次之的顺序返回活跃会话。
 */
internal fun LanSyncServerController.resolveWritableSessionsForPeer(peerId: String?): List<PeerSession> {
    val targetPeer = peerId?.trim().orEmpty()
    val byRecent = compareByDescending<PeerSession> { it.lastActiveAtMs.get() }
        .thenByDescending { it.connectedAtMs }
    if (targetPeer.isNotEmpty()) {
        val exact = ArrayList<PeerSession>(2)
        for (session in sessions.values) {
            if (session.isAlive() && session.peerId == targetPeer) {
                exact.add(session)
            }
        }
        exact.sortWith(byRecent)
        return exact
    }
    val inboundFallbacks = ArrayList<PeerSession>(4)
    val outboundFallbacks = ArrayList<PeerSession>(4)
    for (session in sessions.values) {
        if (!session.isAlive()) continue
        if (!session.isClientRole) {
            inboundFallbacks.add(session)
        } else {
            outboundFallbacks.add(session)
        }
    }
    inboundFallbacks.sortWith(byRecent)
    outboundFallbacks.sortWith(byRecent)
    val ordered = ArrayList<PeerSession>(inboundFallbacks.size + outboundFallbacks.size)
    ordered.addAll(inboundFallbacks)
    ordered.addAll(outboundFallbacks)
    return ordered
}

internal fun LanSyncServerController.registerSession(session: PeerSession): Boolean {
    synchronized(lifecycleLock) {
        val allowed = if (session.isClientRole) {
            !closed.get()
        } else {
            running.get() && !closed.get()
        }
        if (!allowed) {
            session.closeQuietly()
            return false
        }
        val previous = sessions.put(session.sessionKey, session)
        if (previous != null && previous !== session) {
            previous.closeQuietly()
        }
        return true
    }
}

internal fun LanSyncServerController.clearUnboundTombstonesLocked() {
    for (keyBytes in unboundTombstones.values) {
        keyBytes?.let { Arrays.fill(it, 0.toByte()) }
    }
    unboundTombstones.clear()
}

internal fun LanSyncServerController.findUnboundTombstoneKeyCopy(spaceIdHash: String): ByteArray? {
    val target = spaceIdHash.trim()
    if (target.isEmpty()) return null
    val targetBytes = target.toByteArray(StandardCharsets.US_ASCII)
    var matched: ByteArray? = null
    synchronized(unboundLock) {
        for ((k, v) in unboundTombstones) {
            val kBytes = k.toByteArray(StandardCharsets.US_ASCII)
            if (MessageDigest.isEqual(kBytes, targetBytes)) {
                matched = v?.copyOf()
            }
        }
    }
    return matched
}

internal fun LanSyncServerController.constantTimeAsciiEquals(a: String, b: String): Boolean {
    val left = a.trim()
    val right = b.trim()
    if (left.isEmpty() || right.isEmpty()) return false
    return MessageDigest.isEqual(
        left.toByteArray(StandardCharsets.US_ASCII),
        right.toByteArray(StandardCharsets.US_ASCII),
    )
}

internal fun LanSyncServerController.recordTraffic(sent: Long, received: Long) {
    val safeSent = sent.coerceAtLeast(0L)
    val safeReceived = received.coerceAtLeast(0L)
    if (safeSent == 0L && safeReceived == 0L) return
    if (safeSent > 0L) totalSentBytes.addAndGet(safeSent)
    if (safeReceived > 0L) totalReceivedBytes.addAndGet(safeReceived)
    runCatching { emitTrafficCallback(safeSent, safeReceived) }
}


@Throws(IOException::class)
internal fun LanSyncServerController.readHttpHeaderBlock(

    input: InputStream,

    socket: Socket,

    deadlineNanos: Long,
): ByteArray {
    val out = ByteArrayOutputStream(512)
    var state = 0
    while (out.size() < LanSyncProtocolSpec.MAX_HANDSHAKE_HEADER_BYTES) {
        val remainingMs = (deadlineNanos - System.nanoTime()) / 1_000_000L
        if (remainingMs <= 0L) {
            throw SocketTimeoutException("WebSocket handshake total deadline exceeded")
        }
        socket.soTimeout = remainingMs.coerceIn(1L, HANDSHAKE_TIMEOUT_MS.toLong()).toInt()
        val b = input.read()
        if (b < 0) throw EOFException("Unexpected EOF during WebSocket handshake")
        out.write(b)
        state = when {
            state == 0 && b == '\r'.code -> 1
            state == 1 && b == '\n'.code -> 2
            state == 2 && b == '\r'.code -> 3
            state == 3 && b == '\n'.code -> return out.toByteArray()
            b == '\r'.code -> 1
            else -> 0
        }
    }
    throw IOException("WebSocket handshake header exceeds ${LanSyncProtocolSpec.MAX_HANDSHAKE_HEADER_BYTES} bytes")
}

internal fun LanSyncServerController.extractPeerIdFromHeaders(rawHeaders: String): String? {
    for (line in rawHeaders.split("\r\n")) {
        val idx = line.indexOf(':')
        if (idx <= 0) continue
        val key = line.substring(0, idx).trim().lowercase(Locale.ROOT)
        if (key == "x-withyou-peer") {
            val value = line.substring(idx + 1).trim()
            if (LanSyncProtocolSpec.isSafePeerId(value)) return value
        }
    }
    return null
}

internal fun LanSyncServerController.estimateFrameWireBytes(payloadSize: Int, masked: Boolean): Long {
    val extLen = when {
        payloadSize <= 125 -> 0
        payloadSize <= 65535 -> 2
        else -> 8
    }
    val maskLen = if (masked) 4 else 0
    return (2 + extLen + maskLen + payloadSize).toLong()
}
