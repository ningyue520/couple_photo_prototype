package com.withyou.couple_photo_prototype

import android.content.Context
import android.net.nsd.NsdManager
import android.net.wifi.WifiManager
import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.SecureRandom
import java.util.Arrays
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/**
 * V11.0 Android 原生局域网毫秒级实时传输引擎。
 *
 * 架构与安全设计：
 * - 单人未配对态构造即静默，物理 0 字节外联；仅在显式调用 `startServer` / `startDiscovery` / `connectToPeer` 时启用网络；
 * - 使用 Android `NsdManager` 自动广播与发现同 Wi-Fi / 热点下的伴侣设备（`_withyousync._tcp.`）；
 * - 使用纯 JDK `ServerSocket` / `Socket` 运行 RFC 6455 WebSocket 密文帧收发与 `WYL1` 断点续传分片流，
 *   不走明文 `HttpURLConnection`，100% 满足 `android:usesCleartextTraffic="false"`；
 * - 所有目标连接地址与 NSD 解析结果均经 [LanSyncProtocolSpec.isAllowedLanAddress] 严格白名单过滤，杜绝 SSRF；
 * - 所有异常与超时均有界防护，资源优雅释放，精准统计发送/接收字节并回调 [onTraffic]。
 */
class LanSyncServerController(
    context: Context,
    private val onTraffic: (sent: Long, received: Long) -> Unit,
    private val onInboundFrame: (peerId: String, bytes: ByteArray) -> Unit,
) : Closeable {

    class UnverifiedSpaceUnboundException(
        val spaceIdHash: String,
        message: String = "Unverified 410 SPACE_UNBOUND rejected",
    ) : IOException(message)

    /** 客户端 WS 握手被对端合法认证返回 403 `CLOCK_SKEW` 且无法自动校准时抛出的结构化异常（继承 SecurityException 保持兼容）。 */
    class ClockSkewAuthException(
        val host: String,
        val port: Int,
        val authError: String = LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW,
        val serverTsMs: Long? = null,
        val localTsMs: Long = System.currentTimeMillis(),
        message: String = "Invalid RFC 6455 server handshake response (HTTP 403, $authError)",
    ) : SecurityException(message)

    data class DiscoveredPeer(
        val serviceName: String,
        val host: String,
        val port: Int,
        val peerId: String,
        val discoveredAtMs: Long,
    )

    data class LanServerStatus(
        val running: Boolean,
        val boundHost: String?,
        val port: Int,
        val serviceName: String?,
        val connectedPeers: List<String>,
        val discoveredPeers: List<DiscoveredPeer>,
        val totalSentBytes: Long,
        val totalReceivedBytes: Long,
    )

    data class LocalLanDiagnostics(
        val host: String?,
        val port: Int,
        val serverRunning: Boolean,
        val gateway: String?,
        val allLanIps: List<String>,
        val isLikelyEmulatorNat: Boolean,
    ) {
        val hasReachableLanIp: Boolean
            get() = !host.isNullOrBlank() && allLanIps.isNotEmpty()
    }

    internal class PeerSession(
        val sessionKey: String,
        val peerId: String,
        val remoteHost: String,
        val spaceIdHash: String,
        val socket: Socket,
        val output: OutputStream,
        val isClientRole: Boolean,
        val authenticated: Boolean = false,
        val proofNonce: String = "",
        val connectedAtMs: Long = System.currentTimeMillis(),
    ) {
        val writeLock = Any()
        val closing = AtomicBoolean(false)
        val closed = AtomicBoolean(false)
        val lastActiveAtMs = AtomicLong(connectedAtMs)

        fun touch() {
            lastActiveAtMs.set(System.currentTimeMillis())
        }

        fun isAlive(): Boolean = !closed.get() && !closing.get() && !socket.isClosed

        fun closeQuietly() {
            closing.set(true)
            if (closed.compareAndSet(false, true)) {
                runCatching { socket.close() }
            }
        }
    }

    internal val appContext: Context = context.applicationContext
    internal val secureRandom = SecureRandom()

    internal val running = AtomicBoolean(false)
    internal val closed = AtomicBoolean(false)
    internal val discovering = AtomicBoolean(false)
    internal val totalSentBytes = AtomicLong(0L)
    internal val totalReceivedBytes = AtomicLong(0L)
    internal val preAuthConnections = AtomicInteger(0)
    internal val nsdResolveInFlight = AtomicInteger(0)
    internal val sessionSeq = AtomicLong(0L)

    @Volatile
    internal var serverSocket: ServerSocket? = null

    @Volatile
    internal var localPeerId: String = "local"

    @Volatile
    internal var expectedSpaceIdHash: String = ""

    @Volatile
    internal var expectedPairingToken: String = ""

    @Volatile
    internal var boundHost: String? = null

    @Volatile
    internal var boundPort: Int = 0

    @Volatile
    internal var registeredServiceName: String? = null

    @Volatile
    internal var nsdRegistrationListener: NsdManager.RegistrationListener? = null

    @Volatile
    internal var nsdDiscoveryListener: NsdManager.DiscoveryListener? = null

    @Volatile
    internal var multicastLock: WifiManager.MulticastLock? = null

    @Volatile
    internal var udpSocket: DatagramSocket? = null

    @Volatile
    internal var networkActiveListenerProxy: Any? = null

    @Volatile
    internal var gatewayFallbackUnbindKey: ByteArray? = null

    @Volatile
    internal var expectedLanAuthKey: ByteArray? = null

    @Volatile
    internal var expectedLanDiscoveryKey: ByteArray? = null

    internal val udpDiscoveryRunning = AtomicBoolean(false)
    internal val udpDiscoveryGen = AtomicLong(0L)
    internal val networkWatcherRunning = AtomicBoolean(false)
    internal val networkWatcherGen = AtomicLong(0L)
    internal val rescanNonce = AtomicInteger(0)
    internal val lastGatewayDirectProbeMs = AtomicLong(0L)
    internal val discoveryStartedAtMs = AtomicLong(0L)
    @Volatile
    internal var authenticatedClockOffsetMs: Long = 0L
    @Volatile
    internal var lastObservedNetworkFingerprint: String? = null
    @Volatile
    internal var advertiseNsdEnabled: Boolean = true

    internal var localLanIpsProvider: () -> List<String> = { Companion.findLocalLanIpAddresses() }
    internal var defaultGatewayProvider: () -> String? = { Companion.findDefaultGatewayIpv4(appContext) }
    internal var networkWatchIntervalMs: Long = NETWORK_WATCH_INTERVAL_MS
    internal val udpRefreshTriggerCount = AtomicInteger(0)

    @Volatile
    internal var onPeerDiscoveredListener: ((DiscoveredPeer) -> Unit)? = null

    @Volatile
    internal var onBlobChunkReceivedListener: ((peerId: String, chunk: LanSyncProtocolSpec.BlobChunkPacket) -> Unit)? = null

    @Volatile
    internal var onSpaceUnboundListener: ((host: String, port: Int, spaceIdHash: String, statusCode: Int) -> Unit)? = null

    @Volatile
    internal var onPeerConnectedListener: ((peerId: String, remoteHost: String, isInbound: Boolean) -> Unit)? = null

    @Volatile
    internal var onPeerDisconnectedListener: ((peerId: String) -> Unit)? = null

    @Volatile
    internal var onServerStoppedListener: ((reason: String, disconnectedPeers: List<String>) -> Unit)? = null

    @Volatile
    internal var onLocalNetworkChangedListener: ((LocalLanDiagnostics) -> Unit)? = null

    @Volatile
    internal var onAuthDiagnosticListener: ((code: String, host: String, port: Int, details: Map<String, Any?>) -> Unit)? = null

    internal val nsdResolveLock = Any()
    internal val lifecycleLock = Any()
    internal val networkChangeLock = Any()
    internal val unboundLock = Any()
    internal val ackOffsetsLock = Any()
    internal val discoveredPeersLock = Any()
    internal val udpRateLimitLock = Any()

    internal class UdpPeerRateBucket(
        var windowStartMs: Long,
        var packetCount: Int,
        var lastPongAtMs: Long,
    )

    // Key 为 "$peerId#in#$connId" 或 "$peerId#out#$connId"，防双端互连互踢及未验证重复 peerId 顶替真伴侣
    internal val sessions = ConcurrentHashMap<String, PeerSession>()
    internal val pendingNsdResolves = ConcurrentHashMap.newKeySet<String>()

    internal val seenAuthNonces = object : LinkedHashMap<String, Long>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Long>?): Boolean =
            size > LanSyncProtocolSpec.MAX_SEEN_AUTH_NONCES
    }

    internal val udpRateLimitByIp = object : LinkedHashMap<String, UdpPeerRateBucket>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, UdpPeerRateBucket>?): Boolean =
            size > MAX_UDP_RATE_LIMIT_IPS
    }

    internal val discoveredPeers = object : LinkedHashMap<String, DiscoveredPeer>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, DiscoveredPeer>?): Boolean =
            size > MAX_DISCOVERED_PEERS
    }

    internal val lastAckedOffsets = object : LinkedHashMap<String, Long>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Long>?): Boolean =
            size > MAX_ACKED_OFFSETS
    }

    internal val unboundTombstones = object : LinkedHashMap<String, ByteArray?>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ByteArray?>?): Boolean {
            if (size > LanSyncProtocolSpec.MAX_UNBOUND_TOMBSTONES) {
                eldest?.value?.let { Arrays.fill(it, 0.toByte()) }
                return true
            }
            return false
        }
    }

    internal val threadSeq = AtomicInteger(0)
    internal val daemonLoopSeq = AtomicInteger(0)
    // 独立常驻后台循环执行器（专供 acceptLoop / udpReceiveLoop / udpBeaconLoop / networkWatchLoop），与连接读写 ioExecutor 严格物理隔离
    internal val daemonLoopExecutor: ThreadPoolExecutor = ThreadPoolExecutor(
        DAEMON_LOOP_POOL_SIZE,
        DAEMON_LOOP_POOL_SIZE,
        IO_KEEP_ALIVE_SECONDS,
        TimeUnit.SECONDS,
        ArrayBlockingQueue(16),
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-lan-loop-${daemonLoopSeq.incrementAndGet()}").apply {
                isDaemon = true
            }
        },
        ThreadPoolExecutor.AbortPolicy(),
    ).apply {
        allowCoreThreadTimeOut(true)
    }

    internal val ioExecutor: ThreadPoolExecutor = ThreadPoolExecutor(
        IO_CORE_POOL_SIZE,
        IO_MAX_POOL_SIZE,
        IO_KEEP_ALIVE_SECONDS,
        TimeUnit.SECONDS,
        ArrayBlockingQueue(IO_QUEUE_CAPACITY),
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-lan-${threadSeq.incrementAndGet()}").apply {
                isDaemon = true
            }
        },
        ThreadPoolExecutor.AbortPolicy(),
    ).apply {
        allowCoreThreadTimeOut(true)
    }

    internal fun emitTrafficCallback(sent: Long, received: Long) = onTraffic(sent, received)
    internal fun emitInboundFrameCallback(peerId: String, bytes: ByteArray) = onInboundFrame(peerId, bytes)
    internal fun triggerGatewayDirectFallbackInternal() = maybeAttemptGatewayDirectFallback()


    fun setOnPeerDiscoveredListener(listener: ((DiscoveredPeer) -> Unit)?) {
        onPeerDiscoveredListener = listener
    }


    fun setOnBlobChunkReceivedListener(
        listener: ((peerId: String, chunk: LanSyncProtocolSpec.BlobChunkPacket) -> Unit)?,
    ) {
        onBlobChunkReceivedListener = listener
    }


    fun setOnSpaceUnboundListener(
        listener: ((host: String, port: Int, spaceIdHash: String, statusCode: Int) -> Unit)?,
    ) {
        onSpaceUnboundListener = listener
    }


    fun setOnPeerConnectedListener(
        listener: ((peerId: String, remoteHost: String, isInbound: Boolean) -> Unit)?,
    ) {
        onPeerConnectedListener = listener
    }


    fun setOnPeerDisconnectedListener(listener: ((peerId: String) -> Unit)?) {
        onPeerDisconnectedListener = listener
    }


    fun setOnServerStoppedListener(
        listener: ((reason: String, disconnectedPeers: List<String>) -> Unit)?,
    ) {
        onServerStoppedListener = listener
    }


    fun setOnLocalNetworkChangedListener(
        listener: ((LocalLanDiagnostics) -> Unit)?,
    ) {
        onLocalNetworkChangedListener = listener
    }


    fun setOnAuthDiagnosticListener(
        listener: ((code: String, host: String, port: Int, details: Map<String, Any?>) -> Unit)?,
    ) {
        onAuthDiagnosticListener = listener
    }


    fun getUnboundSpaceHashesSnapshot(): Set<String> = synchronized(unboundLock) {
        HashSet(unboundTombstones.keys)
    }


    fun getLastAckedOffset(transferId: String): Long = synchronized(ackOffsetsLock) {
        lastAckedOffsets[transferId] ?: 0L
    }


    /** 查询本机首选局域网私网 IPv4（仅返回通过 [LanSyncProtocolSpec.isAllowedLanAddress] 的非 VPN/非蜂窝活动网卡地址）。 */
    fun findLocalLanIpAddress(): String? = findLocalLanIpAddresses().firstOrNull()


    /** 查询本机全部活跃局域网私网 IPv4（热点 AP 优先，其次 Wi-Fi/桥接/有线）。 */
    fun findLocalLanIpAddresses(): List<String> = localLanIpsProvider()


    /** 只读查询本机默认网关 IPv4（供热点客户端定位热点主机与模拟器识别 NAT 网关）。 */
    fun findDefaultGatewayIpv4(): String? = defaultGatewayProvider()


    /**
     * 干净停止服务端、设备发现与全部活动连接（幂等、异常不崩溃）。
     * 绝不在调用线程阻塞执行网络 `output.write/flush`，确保主线程 `onStop`/`onDestroy` 零 ANR 与零 `NetworkOnMainThreadException`。
     */
    fun stop(reason: String = "stopped") {
        stopInternal(immediateClose = false, reason = reason)
    }


    override fun close() {
        closed.set(true)
        stopInternal(immediateClose = true, reason = "closed")
        synchronized(unboundLock) {
            clearUnboundTombstonesLocked()
        }
        runCatching { daemonLoopExecutor.shutdownNow() }
        runCatching { ioExecutor.shutdownNow() }
    }


    // Both directions may be connected. A replacement of either authenticated socket revokes proofs.
    internal fun proofSession(peer: String): String? = sessions.values
        .filter { it.peerId == peer && it.authenticated && it.isAlive() && it.proofNonce.isNotEmpty() }
        .map { it.proofNonce }.sorted().joinToString(".").ifEmpty { null }

    internal fun hasActiveSessionForPeer(peerId: String): Boolean =
        sessions.values.any { it.peerId == peerId && it.isAlive() }


    /**
     * 注册已解绑旧空间的哈希墓碑及可选认证密钥（有界 LRU 上限 256）。
     * 命中入站握手时返回 `410 Gone + X-WithYou-Status: SPACE_UNBOUND`（若已登记 `unbindKey` 则附带 HMAC 证明头），
     * 并在登记时立即关闭匹配该空间的活跃会话。
     */
    fun registerUnboundSpaceHash(
        spaceIdHash: String,
        unbindKey: ByteArray? = null,
    ): Boolean = registerUnboundSpaceHashImpl(spaceIdHash, unbindKey)

    fun setUnboundSpaceHashes(hashes: Collection<String>) = setUnboundSpaceHashesImpl(hashes)

    fun setUnboundSpaceTombstones(tombstones: Map<String, ByteArray?>) = setUnboundSpaceTombstonesImpl(tombstones)

    fun isUnboundSpaceHash(spaceHash: String): Boolean = isUnboundSpaceHashImpl(spaceHash)


    /**
     * 启动本地 RFC 6455 WebSocket 服务端，并按需通过 NSD 广播 `_withyousync._tcp.` 服务。
     * 返回实际绑定的本地监听端口。
     */
    @Throws(IOException::class)
    fun startServer(
        localPeerId: String,
        preferredPort: Int = 0,
        advertiseNsd: Boolean = true,
        expectedSpaceIdHash: String = "",
        expectedPairingToken: String = "",
        gatewayUnbindKey: ByteArray? = null,
        lanAuthKey: ByteArray? = null,
        lanDiscoveryKey: ByteArray? = null,
    ): Int = startServerImpl(localPeerId, preferredPort, advertiseNsd, expectedSpaceIdHash, expectedPairingToken, gatewayUnbindKey, lanAuthKey, lanDiscoveryKey)


    /** 开启同局域网 `_withyousync._tcp.` NSD + 受控 UDP 48721 广播/默认网关单播双引擎设备发现。 */
    fun startDiscovery(onDiscovered: ((DiscoveredPeer) -> Unit)? = null): Boolean = startDiscoveryImpl(onDiscovered)


    /** 主动触发一次切网/手动立即重扫：立刻广播 UDP Probe + 向热点默认网关发单播 Probe，并按需拉起 NSD。 */
    fun triggerRescan(): Boolean = triggerRescanImpl()

    fun stopDiscovery() = stopDiscoveryImpl()


    /**
     * 主动发起局域网 RFC 6455 WebSocket 直连。
     * - 严格拦截公网 IP、环回地址、云元数据与非 IP 域名（防 SSRF）；
     * - 收到 `410 SPACE_UNBOUND` 时必须用 `unbindKey` 对 `X-WithYou-Unbind-Proof` 执行常时 HMAC 验签，
     *   仅验签通过才触发 [onSpaceUnboundListener] 并抛出 [LanSyncProtocolSpec.SpaceUnboundException]；
     *   未认证或验签失败一律抛出 [UnverifiedSpaceUnboundException] 断连。
     */
    @Throws(IOException::class)
    fun connectToPeer(
        host: String,
        port: Int,
        localPeerId: String,
        remotePeerIdHint: String? = null,
        spaceIdHash: String = "",
        unbindKey: ByteArray? = null,
        pairingToken: String = "",
        lanAuthKey: ByteArray? = null,
    ): String = connectToPeerImpl(host, port, localPeerId, remotePeerIdHint, spaceIdHash, unbindKey, pairingToken, lanAuthKey)


    /**
     * 发送单帧 E2EE 密文二进制载荷给指定伴侣设备。
     * 当指定非空 `peerId` 时，严格只路由到匹配该 `peerId` 的活跃会话，严禁跨设备回退。
     */
    fun sendFrame(peerId: String, encryptedBytes: ByteArray): Boolean = sendFrameImpl(peerId, encryptedBytes)


    /** 广播密文帧给当前所有已连接的同局域网设备（按 peerId 去重并支持同设备备用连接回退），返回成功送达设备数。 */
    fun broadcastFrame(encryptedBytes: ByteArray): Int = broadcastFrameImpl(encryptedBytes)


    /**
     * 通过 WebSocket 二进制通道执行断点续传密文分片流发送。
     * - 支持从 `resumeOffset` 续传；输入流短于 `resumeOffset` 时抛出 [EOFException] 严禁返回倒退值；
     * - 每次分片精确统计实际线上传输字节数并回调 [onTraffic]；
     * - 发生连接中断时返回已发送偏移量以便上层记录断点。
     */
    @Throws(IOException::class)
    fun sendEncryptedStreamResumable(
        peerId: String,
        transferId: String,
        input: InputStream,
        totalBytes: Long,
        resumeOffset: Long = 0L,
        chunkSize: Int = LanSyncProtocolSpec.DEFAULT_CHUNK_SIZE_BYTES,
        onProgress: ((sentBytes: Long, totalBytes: Long) -> Unit)? = null,
    ): Long = sendEncryptedStreamResumableImpl(peerId, transferId, input, totalBytes, resumeOffset, chunkSize, onProgress)

    fun disconnectPeer(peerId: String) = disconnectPeerImpl(peerId)

    fun getStatus(): LanServerStatus = getStatusImpl()


    /** 获取完整本机局域网诊断信息（绝不建 socket 或触发外联）。 */
    fun getLocalLanDiagnostics(): LocalLanDiagnostics = getLocalLanDiagnosticsImpl()

    /** P1-NET: 立即以当前 Provider 轮询一次网络变化并返回是否触发了事件。 */
    internal fun pollLocalNetworkChangeNow(): Boolean = pollLocalNetworkChangeNowImpl()

    private fun maybeAttemptGatewayDirectFallback() {
        if (!running.get() || !discovering.get() || closed.get()) return
        if (sessions.values.any { it.isAlive() }) return
        // P0-03: 先清理超过 TTL 或跨网段不可达的陈旧发现缓存，绝不因旧缓存永久跳过热点网关直连兜底
        pruneStaleDiscoveredPeersNow()
        val hasReachableDiscovered = synchronized(discoveredPeersLock) { discoveredPeers.isNotEmpty() }
        if (hasReachableDiscovered) return
        val now = System.currentTimeMillis()
        if (now - discoveryStartedAtMs.get() < GATEWAY_DIRECT_FALLBACK_DELAY_MS) return
        val prevAttempt = lastGatewayDirectProbeMs.get()
        if (now - prevAttempt < GATEWAY_DIRECT_RETRY_COOLDOWN_MS) return
        val gateways = findCandidateGatewayIpv4s(appContext)
            .filter { LanSyncProtocolSpec.isAllowedLanAddress(it) && !isSelfLocalAddress(it) }
        if (gateways.isEmpty()) return
        val spaceHash = expectedSpaceIdHash
        if (spaceHash.isEmpty()) return
        if (!lastGatewayDirectProbeMs.compareAndSet(prevAttempt, now)) return

        executeIoSafely {
            val unbindKey = copyGatewayFallbackUnbindKey()
            val authKey = copyLanAuthKey()
            try {
                for (gw in gateways) {
                    if (!running.get() || closed.get() || sessions.values.any { it.isAlive() }) return@executeIoSafely
                    try {
                        val connectedPeer = connectToPeer(
                            host = gw,
                            port = LanSyncProtocolSpec.DEFAULT_LAN_PORT,
                            localPeerId = localPeerId,
                            spaceIdHash = spaceHash,
                            unbindKey = unbindKey,
                            lanAuthKey = authKey,
                        )
                        val peer = DiscoveredPeer(
                            serviceName = "${LanSyncProtocolSpec.SERVICE_NAME_PREFIX}$connectedPeer",
                            host = gw,
                            port = LanSyncProtocolSpec.DEFAULT_LAN_PORT,
                            peerId = connectedPeer,
                            discoveredAtMs = System.currentTimeMillis(),
                        )
                        synchronized(discoveredPeersLock) {
                            discoveredPeers["gw:$connectedPeer"] = peer
                        }
                        runCatching { onPeerDiscoveredListener?.invoke(peer) }
                        return@executeIoSafely
                    } catch (skew: ClockSkewAuthException) {
                        // P1-NET-06 & P2-R3-03: 绝不静默吞掉网关兜底触发的 CLOCK_SKEW，立即向 Flutter 上报带 spaceIdHash 的诊断事件
                        runCatching {
                            onAuthDiagnosticListener?.invoke(
                                LanSyncProtocolSpec.AUTH_ERROR_CLOCK_SKEW,
                                gw,
                                LanSyncProtocolSpec.DEFAULT_LAN_PORT,
                                mapOf(
                                    "authError" to skew.authError,
                                    "serverTsMs" to skew.serverTsMs,
                                    "localTsMs" to skew.localTsMs,
                                    "spaceIdHash" to spaceHash,
                                    "source" to "gateway_fallback",
                                ),
                            )
                        }
                        return@executeIoSafely
                    } catch (unverified: UnverifiedSpaceUnboundException) {
                        // P1-NET-06: 网关兜底遇到未验签 410 时上报 lan_auth_error 核实提示（绝不静默丢弃、绝不伪装成已验签解绑）
                        runCatching {
                            onAuthDiagnosticListener?.invoke(
                                "UNVERIFIED_SPACE_UNBOUND",
                                gw,
                                LanSyncProtocolSpec.DEFAULT_LAN_PORT,
                                mapOf(
                                    "unverifiedSpaceUnbound" to true,
                                    "verified" to false,
                                    "statusCode" to LanSyncProtocolSpec.HTTP_STATUS_GONE,
                                    "spaceIdHash" to unverified.spaceIdHash,
                                    "source" to "gateway_fallback",
                                ),
                            )
                        }
                        return@executeIoSafely
                    } catch (_: LanSyncProtocolSpec.SpaceUnboundException) {
                        // 已由 connectToPeer 触发 onSpaceUnboundListener，停止继续试其他网关
                        return@executeIoSafely
                    } catch (_: Throwable) {
                        // 当前候选网关未运行服务或拒连时继续尝试下一候选，绝不影响本地监听与继续发现
                    }
                }
            } finally {
                if (unbindKey != null) {
                    Arrays.fill(unbindKey, 0.toByte())
                }
                if (authKey != null) {
                    Arrays.fill(authKey, 0.toByte())
                }
            }
        }
    }

    enum class LanInterfaceKind {
        VPN_OR_CELLULAR,
        HOTSPOT,
        PREFERRED_LAN,
        OTHER,
    }

    data class InterfaceIpv4Candidate(
        val ifaceName: String,
        val ipv4: String,
        val prefixLength: Int = -1,
        val isPointToPoint: Boolean = false,
    )

    internal data class WifiNetworkInfo(
        val network: Any,
        val interfaceName: String?,
        val ipv4Subnets: List<Pair<String, Int>>,
        val gatewayIpv4: String?,
        val matchesTargetSubnet: Boolean,
    )

    companion object {
        internal const val TAG = "LanSyncServerController"
        internal const val ACCEPT_POLL_TIMEOUT_MS = 1_500
        internal const val CONNECT_TIMEOUT_MS = 5_000
        internal const val FALLBACK_DIRECT_CONNECT_TIMEOUT_MS = 2_500
        internal const val HANDSHAKE_TIMEOUT_MS = 5_000
        internal const val IDLE_READ_TIMEOUT_MS = 30_000
        internal const val FRAME_BODY_TIMEOUT_MS = 30_000L
        internal const val CLOSE_FLUSH_TIMEOUT_MS = 200
        internal const val UNBIND_GRACEFUL_FLUSH_WINDOW_MS = 80L
        internal const val NSD_RESOLVE_TIMEOUT_MS = 3_000L
        internal const val IO_BUFFER_BYTES = 16 * 1024
        internal const val INITIAL_FRAGMENT_BUFFER_BYTES = 4 * 1024
        internal const val FRAGMENT_BUFFER_SHRINK_THRESHOLD_BYTES = 256 * 1024
        // P1-NET-01: 放宽常驻后台循环槽位至 8（acceptLoop/udpReceive/udpBeacon/networkWatch + 切网/重启过渡裕量），配合 allowCoreThreadTimeOut 空闲零线程
        internal const val DAEMON_LOOP_POOL_SIZE = 8
        // 对齐并发连接读写与短任务上限（独立于常驻循环 daemonLoopExecutor），配合 allowCoreThreadTimeOut(true) 空闲零线程
        internal const val IO_MAX_POOL_SIZE = 32
        internal const val IO_CORE_POOL_SIZE = IO_MAX_POOL_SIZE
        internal const val IO_KEEP_ALIVE_SECONDS = 30L
        internal const val IO_QUEUE_CAPACITY = 32
        internal const val UDP_RECV_POLL_TIMEOUT_MS = 1_000
        internal const val UDP_BEACON_INTERVAL_MS = 2_500L
        internal const val NETWORK_WATCH_INTERVAL_MS = 1_000L
        internal const val UDP_BEACON_SLEEP_SLICE_MS = 250L
        internal const val UDP_RATE_LIMIT_WINDOW_MS = 1_000L
        internal const val UDP_MAX_PACKETS_PER_IP_PER_WINDOW = 8
        internal const val UDP_PONG_COOLDOWN_MS = 400L
        internal const val MAX_UDP_RATE_LIMIT_IPS = 128
        internal const val GATEWAY_DIRECT_FALLBACK_DELAY_MS = 3_000L
        internal const val GATEWAY_DIRECT_RETRY_COOLDOWN_MS = 12_000L
        const val DISCOVERED_PEER_TTL_MS = 20_000L
        internal const val MAX_CONCURRENT_PEERS = 8
        internal const val MAX_PRE_AUTH_CONNECTIONS = 8
        internal const val MAX_INBOUND_PER_PEER = 2
        internal const val MAX_ACKED_OFFSETS = 256
        internal const val MAX_DISCOVERED_PEERS = 64
        internal const val MAX_CONCURRENT_NSD_RESOLVES = 4
        internal const val MAX_MISSED_PONGS = 2
        internal const val MAX_EMPTY_CONTINUATION_FRAMES = 4
        internal const val TRANSPORT_CELLULAR = 0
        internal const val TRANSPORT_WIFI = 1
        internal const val TRANSPORT_VPN = 4
        internal val PING_PAYLOAD = byteArrayOf('w'.code.toByte(), 'y'.code.toByte())

        // P0-03(b) / B-07: 全面补齐国内/国际 Android 蜂窝、VPN、代理 TUN（Clash/Mihomo/Sing-box/V2Ray/ZeroTier）与虚拟容器前缀，严防虚拟网卡污染局域网地址
        internal val VPN_OR_CELLULAR_IFACE_PREFIXES = listOf(
            "tun",
            "tap",
            "ppp",
            "rmnet",
            "v4-rmnet",
            "r_rmnet",
            "ccmni",
            "v4-ccmni",
            "clat",
            "iwlan",
            "epdg",
            "wg",
            "utun",
            "tailscale",
            "ipsec",
            "pdp",
            "v4-pdp",
            "wwan",
            "v4-wwan",
            "seth_lte",
            "balong",
            "qmi",
            "dummy",
            "lo",
            "clash",
            "meta",
            "sing",
            "mihomo",
            "v2ray",
            "xray",
            "nekobox",
            "vpn",
            "zerotier",
            "zt",
            "nebula",
            "docker",
            "virbr",
            "veth",
        )

        // P0-03(a): 全面覆盖小米/华为/OPPO/vivo/三星/高通/联发科 SoftAP 热点网卡前缀
        internal val HOTSPOT_IFACE_PREFIXES = listOf(
            "softap",
            "ap_br",
            "ap",
            "swlan",
            "wlan1",
            "wlan2",
            "br0",
            "bridge",
            "p2p",
            "uap",
            "sap",
            "tether",
            "rndis",
        )

        internal val PREFERRED_LAN_IFACE_PREFIXES = listOf(
            "softap",
            "ap_br",
            "ap",
            "swlan",
            "wlan",
            "br",
            "bridge",
            "p2p",
            "uap",
            "sap",
            "tether",
            "rndis",
            "eth",
            "en",
        )


        /** 纯函数分类网卡类型：蜂窝/VPN 黑名单最高优先一票否决，其次热点 SoftAP，其次 Wi-Fi/桥接/有线，最后其他。 */
        fun classifyInterfaceName(ifaceName: String?): LanInterfaceKind = LanSyncNetworkHelpers.classifyInterfaceName(ifaceName)


        /**
         * 纯函数排序与过滤候选局域网 IPv4：
         * - 严格屏蔽蜂窝/VPN 黑名单及非私网地址；
         * - 按 热点 AP > Wi-Fi/桥接/有线 > 其他私网 > 169.254.* 排序并去重，确保并发 Wi-Fi+热点时完整保留全部候选。
         */
        fun orderLocalLanIpCandidates(candidates: List<InterfaceIpv4Candidate>): List<String> = LanSyncNetworkHelpers.orderLocalLanIpCandidates(candidates)


        /** 解析点分十进制 IPv4 为 32 位大端 Int；非法格式返回 null。 */
        fun ipv4ToIntOrNull(ipv4: String?): Int? = LanSyncNetworkHelpers.ipv4ToIntOrNull(ipv4)


        /**
         * P0-03(c): 当 `InterfaceAddress.broadcast == null` 时，按 IPv4 与 `prefixLength`（8..30）
         * 通过位运算精确计算子网定向广播地址（如 `192.168.43.1/24` -> `192.168.43.255`、`172.20.10.2/28` -> `172.20.10.15`）。
         */
        fun computeDirectedBroadcastIpv4(ipv4: String, prefixLength: Int): String? = LanSyncNetworkHelpers.computeDirectedBroadcastIpv4(ipv4, prefixLength)


        /** 判断目标 IPv4 与本地 IPv4 是否位于同一子网（支持精确 prefixLength，默认 /24）。 */
        fun isIpv4InSubnet(targetIpv4: String, localIpv4: String, prefixLength: Int = 24): Boolean = LanSyncNetworkHelpers.isIpv4InSubnet(targetIpv4, localIpv4, prefixLength)


        /**
         * P0-02(b): 根据本机作为客户端连入的 Wi-Fi/LAN 私网 IPv4 推断常见热点默认网关（如 `x.x.x.1`：
         * `192.168.43.1` / `192.168.137.1` / `172.20.10.1`），自动跳过热点 AP 本机自身、本机已是 `.1`、
         * `169.254.*` 链路本地地址及 Android 模拟器 `10.0.2.*`。
         */
        fun inferHotspotGatewayCandidates(candidates: List<InterfaceIpv4Candidate>): List<String> = LanSyncNetworkHelpers.inferHotspotGatewayCandidates(candidates)


        /**
         * 纯函数从多来源挑选安全的 Wi-Fi 局域网默认网关：
         * 1. `ConnectivityManager.allNetworks` 中含 `TRANSPORT_WIFI` 的非蜂窝/非 VPN 网卡网关；
         * 2. `WifiManager.dhcpInfo.gateway`（过滤 0 与本机 IP）；
         * 3. `/proc/net/route` 非黑名单网卡默认路由；
         * 4. 根据当前 Wi-Fi 本机 IPv4 推断的热点 `.1` 网关兜底。
         */
        fun selectPreferredWifiGateway(
            wifiNetworkGateways: List<Pair<String?, String>>,
            dhcpGateway: String?,
            procRouteGateway: String?,
            localCandidates: List<InterfaceIpv4Candidate>,
        ): String? = LanSyncNetworkHelpers.selectPreferredWifiGateway(wifiNetworkGateways, dhcpGateway, procRouteGateway, localCandidates)


        /** 判断已发现 Peer 地址是否仍在本机当前任一活跃局域网子网或候选网关可达范围内。 */
        fun isPeerReachableFromLocalCandidates(
            peerHost: String,
            localCandidates: List<InterfaceIpv4Candidate>,
            gatewayCandidates: List<String> = emptyList(),
        ): Boolean = LanSyncNetworkHelpers.isPeerReachableFromLocalCandidates(peerHost, localCandidates, gatewayCandidates)


        /**
         * 纯函数筛出应清理的陈旧/跨网段不可达 `discoveredPeers` 键集合（P0-03(d)）：
         * - 正在活跃连通的 peer 保留；
         * - 超过 `ttlMs`（默认 20 秒）或与当前本机网卡网段不再可达的条目一律清理。
         */
        fun pruneStaleOrUnreachablePeers(
            peers: Map<String, DiscoveredPeer>,
            activeConnectedPeerIds: Set<String>,
            localCandidates: List<InterfaceIpv4Candidate>,
            gatewayCandidates: List<String>,
            nowMs: Long,
            ttlMs: Long = DISCOVERED_PEER_TTL_MS,
        ): List<String> = LanSyncNetworkHelpers.pruneStaleOrUnreachablePeers(peers, activeConnectedPeerIds, localCandidates, gatewayCandidates, nowMs, ttlMs)


        /** 枚举本机全部活跃非黑名单网卡的私网 IPv4 与前缀长度。 */
        fun collectLocalInterfaceIpv4Candidates(): List<InterfaceIpv4Candidate> = LanSyncNetworkHelpers.collectLocalInterfaceIpv4Candidates()


        /**
         * P1-NET-02: 判断本机是否存在独立于上游 Wi-Fi 之外的热点 AP / 第二局域网口：
         * - 命中 `HOTSPOT_IFACE_PREFIXES` 直接返回 true；
         * - 若存在任意活跃非蜂窝/非 VPN 且非 `169.254.*` 的局域网接口，其接口名不同于 `wifiIfaceName`
         *   且其 IPv4 不落入 `wifiSubnets` 中（覆盖 `wlan3`/`priv_ap0`/`wifi_ap0` 等非白名单厂商热点网卡名），亦返回 true。
         */
        fun hasIndependentNonWifiLanInterface(
            localCandidates: List<InterfaceIpv4Candidate>,
            wifiIfaceName: String?,
            wifiSubnets: List<Pair<String, Int>>,
        ): Boolean = LanSyncNetworkHelpers.hasIndependentNonWifiLanInterface(localCandidates, wifiIfaceName, wifiSubnets)


        /**
         * P1-NET-02: 精准决策 TCP 连接是否应显式 `bindSocket` 到上游 Wi-Fi Network：
         * - 目标已处于本机热点 AP 子网 -> false（直接走本地热点直连路由）；
         * - 目标落入该 Wi-Fi 子网、或等于该 Wi-Fi 网关、或该 Wi-Fi LinkProperties 未回报子网信息 -> true；
         * - 目标已知与上游 Wi-Fi 跨网段（例如热点客户端 `192.168.43.88` vs 上游 Wi-Fi `192.168.1.50/24`）-> false（直连避免白等 5s）。
         */
        fun shouldBindTcpSocketToWifiNetwork(
            targetHost: String,
            wifiSubnets: List<Pair<String, Int>>,
            wifiGatewayIpv4: String?,
            inLocalHotspotSubnet: Boolean,
        ): Boolean = LanSyncNetworkHelpers.shouldBindTcpSocketToWifiNetwork(targetHost, wifiSubnets, wifiGatewayIpv4, inLocalHotspotSubnet)


        /**
         * P0-02(a): 封装 `findWifiNetwork(context)`（零编译期 Android ConnectivityManager 依赖，反射调用 API 24+）：
         * 遍历 `ConnectivityManager.allNetworks`，挑选具备 `TRANSPORT_WIFI` 且非 `TRANSPORT_CELLULAR` / 非 `TRANSPORT_VPN`
         * 且接口名不在黑名单的活跃 Wi-Fi `android.net.Network` 对象，供 `bindSocket` 突破 Android 10+ 蜂窝路由劫持。
         */
        fun findWifiNetwork(context: Context?, targetHost: String? = null): Any? = LanSyncNetworkHelpers.findWifiNetwork(context, targetHost)

        internal fun findWifiNetworkInfo(context: Context?, targetHost: String? = null): WifiNetworkInfo? = LanSyncNetworkHelpers.findWifiNetworkInfo(context, targetHost)

        internal fun bindSocketToNetworkObject(network: Any, socket: Socket): Boolean = LanSyncNetworkHelpers.bindSocketToNetworkObject(network, socket)

        internal fun bindDatagramSocketToNetworkObject(network: Any, socket: DatagramSocket): Boolean = LanSyncNetworkHelpers.bindDatagramSocketToNetworkObject(network, socket)


        /**
         * 纯只读查询本机首选局域网私网 IPv4（绝不建 socket、绝不发包、绝不唤醒 NSD/ServerSocket）。
         * 严格排除蜂窝与 VPN 虚拟网卡且绝不兜底返回蜂窝/VPN 地址；
         * 优先返回热点 AP 网卡 (`softap*`/`ap_br*`/`ap*`/`swlan*`/`wlan1`/`wlan2`/`br0`/`bridge*`/`p2p*`/`uap*`/`sap*`/`tether*`/`rndis*`)，
         * 其次 Wi-Fi/桥接/有线 (`wlan*`/`br*`/`eth*`/`en*`)，再其次其他非 VPN 私网 IP，最后 169.254.*。
         */
        fun findLocalLanIpAddress(): String? = LanSyncNetworkHelpers.findLocalLanIpAddress()


        /**
         * 纯只读返回本机全部活跃局域网私网 IPv4 列表（按热点 AP > Wi-Fi/桥接/有线 > 其他私网 > 169.254.* 排序，已去重）。
         */
        fun findLocalLanIpAddresses(): List<String> = LanSyncNetworkHelpers.findLocalLanIpAddresses()


        /**
         * P0-03(c): 收集本机全部活跃局域网/热点网卡的 IPv4 定向广播地址 + 255.255.255.255（严格排除 VPN/蜂窝/回环）。
         * 当 `ifAddr.broadcast == null` 且 `networkPrefixLength in 8..30` 时，自动用位运算精确计算子网定向广播地址。
         */
        fun findLocalBroadcastAddresses(): List<InetAddress> = LanSyncNetworkHelpers.findLocalBroadcastAddresses()


        /**
         * P0-02(b): 纯只读探测安全的 Wi-Fi / 局域网默认网关 IPv4（严禁盲信蜂窝 `activeNetwork`！）：
         * 1. 遍历 `ConnectivityManager.allNetworks` 中含 `TRANSPORT_WIFI`（非蜂窝/非 VPN）的 `LinkProperties` 网关；
         * 2. 回退 `WifiManager.dhcpInfo.gateway`（过滤 0 且验证私网段）；
         * 3. 回退 `/proc/net/route` 非蜂窝/非 VPN 网卡默认路由；
         * 4. 最终根据当前 Wi-Fi 本机 IPv4 推断常见热点网关 `.1`（如 `192.168.43.1` / `192.168.137.1` / `172.20.10.1`）兜底。
         */
        fun findDefaultGatewayIpv4(context: Context?): String? = LanSyncNetworkHelpers.findDefaultGatewayIpv4(context)


        /** 纯只读收集全部候选局域网/热点网关 IPv4（真实首选 Wi-Fi 网关 + 推断 `.1` 热点网关，已去重）。 */
        fun findCandidateGatewayIpv4s(context: Context?): List<String> = LanSyncNetworkHelpers.findCandidateGatewayIpv4s(context)


        /** 纯只读收集本机局域网诊断快照（不初始化 Controller、不建 socket、单人 0 字节外联）。 */
        fun collectLocalLanDiagnostics(context: Context?): LocalLanDiagnostics = LanSyncNetworkHelpers.collectLocalLanDiagnostics(context)
    }
}
