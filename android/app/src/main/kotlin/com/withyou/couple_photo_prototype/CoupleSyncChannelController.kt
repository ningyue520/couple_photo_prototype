package com.withyou.couple_photo_prototype

import android.content.Context
import android.content.SharedPreferences
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.security.SecureRandom
import java.util.Arrays
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/**
 * 《与你同框》V11.0 情侣双人共管 Android 原生总控通道控制器。
 *
 * 工程红线与隔离设计：
 * - 在 `MainActivity.kt` 中采用 `by lazy` 延迟实例化，且本类内部对数据库、缩略图金字塔、LAN 与 WebDAV
 *   全部实行二次懒加载——单人未配对态 0 网络唤醒、0 `NsdManager` 注册、0 `ServerSocket` 监听；
 * - 所有传入的路径、实体列与同步 OpLog 均强制经 [SyncSecurityGuard] 与 [CoupleSyncChannelSpec] 守卫，
 *   100% 物理拦截暗室（Vault）数据与路径穿越；
 * - 所有空间主密钥通过 Android Keystore (`AES/GCM/NoPadding` 256-bit) 硬件加密包装后存入私有 SharedPreferences，
 *   不支持 Keystore 的极端 ROM 自动降级为应用沙盒随机种子 + PBKDF2-HMAC-SHA256 + AES-256-GCM 密文落盘，绝不崩溃；
 * - 全量耗时操作在后台线程池执行，所有 MethodChannel / EventChannel 回调切回主线程安全派发。
 */
class CoupleSyncChannelController(
    context: Context,
    private val sharedStorageGuard: ((() -> Any?) -> Any?)? = null,
) {
    internal val appContext: Context = context.applicationContext
    internal val mainHandler = Handler(Looper.getMainLooper())
    internal val secureRandom = SecureRandom()
    private val disposed = AtomicBoolean(false)

    internal val keyStoreLock = Any()
    internal val keyPrefs: SharedPreferences by lazy {
        appContext.getSharedPreferences(SPACE_KEY_PREFS_NAME, Context.MODE_PRIVATE)
    }

    // 独立于空间主密钥存储，且使用独立 Keystore Alias 与 Fallback Seed，
    // 确保 clearSpaceMasterKey("*") 销毁主密钥种子时绝不摧毁墓碑内已包装的 unbindKey（P0-NET-01）
    internal val tombstoneLock = Any()
    internal val tombstoneWrapLock = Any()
    internal val tombstonePrefs: SharedPreferences by lazy {
        appContext.getSharedPreferences(UNBOUND_TOMBSTONE_PREFS_NAME, Context.MODE_PRIVATE)
    }

    // V11.8 R2: 物理隔离的独立云端会话安全存储（独立 Prefs / Keystore Alias / Fallback Seed / 锁与后端 Pin）
    internal val cloudSessionLock = Any()
    internal val cloudSessionPrefs: SharedPreferences by lazy {
        appContext.getSharedPreferences(CLOUD_SESSION_PREFS_NAME, Context.MODE_PRIVATE)
    }

    // V11.8-5187 P1-1: 独立于主快照文件锁与存储冻结门控的轻量设备撤权围栏（同步 commit 落盘）
    internal val revocationMarkerLock = Any()
    internal val revocationMarkerPrefs: SharedPreferences by lazy {
        appContext.getSharedPreferences(DEVICE_REVOCATION_PREFS_NAME, Context.MODE_PRIVATE)
    }

    internal val snapshotLock = Any()
    internal val syncBlobLocks = ConcurrentHashMap<String, Any>()
    internal val syncBlobEvictLock = Any()
    internal val tempFileSeq = AtomicLong(0L)

    @Volatile
    internal var inMemoryFallbackSeed: ByteArray? = null

    @Volatile
    internal var inMemoryTombstoneFallbackSeed: ByteArray? = null

    @Volatile
    private var inMemoryCloudSessionFallbackSeed: ByteArray? = null

    internal val eventSinkLock = Any()
    internal val internalEventTokenSeq = AtomicLong(1_000_000L)
    @Volatile
    internal var eventSink: EventChannel.EventSink? = null
    @Volatile
    internal var activeEventToken: Long = 0L
    internal val inflightEventBytes = AtomicLong(0L)
    internal val droppedBackpressureEvents = AtomicLong(0L)

    @Suppress("UNCHECKED_CAST")
    internal fun <T> withGateShared(block: () -> T): T {
        val guard = sharedStorageGuard ?: return block()
        return guard { block() } as T
    }

    internal fun lockForSyncBlob(key: String): Any =
        syncBlobLocks.computeIfAbsent(key) { Any() }

    // 二次懒加载：按需创建各子引擎，绝不提前占用数据库/网络资源（使用进程级单例杜绝 Activity 旋转跨实例竞态）
    internal val dbInitialized = AtomicBoolean(false)
    internal val relationalDb: LibraryRelationalDb by lazy {
        dbInitialized.set(true)
        LibraryRelationalDb.getInstance(appContext)
    }

    internal val thumbCache: ThumbPyramidCache by lazy {
        ThumbPyramidCache.getInstance(appContext)
    }

    internal val hostBackgrounded = AtomicBoolean(false)
    internal val lanListenerLifecycleLock = Any()
    internal var lanListenerOwner: String? = null
    @Volatile
    internal var activeLanSpaceId: String? = null
    @Volatile
    internal var activeWebDavSpaceId: String? = null

    private val lanInitialized = AtomicBoolean(false)
    private val lanController: LanSyncServerController by lazy {
        lanInitialized.set(true)
        LanSyncServerController(
            context = appContext,
            onTraffic = { sent, recv ->
                handleTransportTraffic("lan", sent, recv)
            },
            onInboundFrame = { peerId, bytes ->
                // 契约 5：仅透传单份 payloadBytes，彻底消除 bytes + payloadBytes + bytesBase64 三倍拷贝 OOM
                emitEvent(
                    mapOf(
                        "type" to "lan_frame",
                        "peerId" to peerId,
                        "payloadBytes" to bytes,
                        "receivedAtMs" to System.currentTimeMillis(),
                    ),
                )
            },
        ).also { controller ->
            val persisted = loadPersistedUnboundSpaceEntries()
            controller.setUnboundSpaceHashes(persisted.keys)
            for ((hash, unbindKey) in persisted) {
                if (unbindKey != null) {
                    controller.registerUnboundSpaceHash(hash, unbindKey)
                }
            }
            controller.setOnSpaceUnboundListener { host, port, spaceIdHash, statusCode ->
                emitEvent(
                    mapOf(
                        "type" to "lan_space_unbound",
                        "spaceUnbound" to true,
                        "verified" to true,
                        "verifiedCryptographically" to true,
                        "unbindProofVerified" to true,
                        "statusCode" to statusCode,
                        "errorCode" to LanSyncProtocolSpec.STATUS_SPACE_UNBOUND,
                        "host" to host,
                        "port" to port,
                        "spaceIdHash" to spaceIdHash,
                        "detectedAtMs" to System.currentTimeMillis(),
                    ),
                )
            }
            controller.setOnPeerConnectedListener { peerId, remoteHost, isInbound ->
                emitEvent(
                    mapOf(
                        "type" to "lan_peer_connected",
                        "peerId" to peerId,
                        "deviceId" to peerId,
                        "host" to remoteHost,
                        "remoteHost" to remoteHost,
                        "inbound" to isInbound,
                        "connectedAtMs" to System.currentTimeMillis(),
                    ),
                )
            }
            controller.setOnPeerDisconnectedListener { peerId ->
                emitEvent(
                    mapOf(
                        "type" to "lan_peer_disconnected",
                        "peerId" to peerId,
                        "deviceId" to peerId,
                        "disconnectedAtMs" to System.currentTimeMillis(),
                    ),
                )
            }
            controller.setOnServerStoppedListener { reason, disconnectedPeers ->
                emitEvent(
                    mapOf(
                        "type" to "lan_server_stopped",
                        "reason" to reason,
                        "disconnectedPeers" to disconnectedPeers,
                        "stoppedAtMs" to System.currentTimeMillis(),
                    ),
                )
            }
            controller.setOnAuthDiagnosticListener { code, host, port, details ->
                // P1-NET-06: 网关直连兜底遇到 CLOCK_SKEW 或未验签 410 时透传 lan_auth_error 诊断事件，绝不静默吞错
                val payload = LinkedHashMap<String, Any?>()
                payload["type"] = "lan_auth_error"
                payload["authError"] = code
                payload["errorCode"] = code
                payload["host"] = host
                payload["port"] = port
                payload["detectedAtMs"] = System.currentTimeMillis()
                for ((k, v) in details) {
                    if (k != "type") payload[k] = v
                }
                emitEvent(payload)
            }
            controller.setOnLocalNetworkChangedListener { diag ->
                val resolvedHost = diag.host.orEmpty()
                val resolvedGateway = diag.gateway.orEmpty()
                emitEvent(
                    mapOf(
                        "type" to "lan_network_changed",
                        "host" to resolvedHost,
                        "boundHost" to resolvedHost,
                        "port" to diag.port,
                        "serverRunning" to diag.serverRunning,
                        "hasReachableLanIp" to diag.hasReachableLanIp,
                        "isLikelyEmulatorNat" to diag.isLikelyEmulatorNat,
                        "gateway" to resolvedGateway,
                        "gatewayIp" to resolvedGateway,
                        "allLanIps" to diag.allLanIps,
                        "candidateHosts" to diag.allLanIps,
                        "changedAtMs" to System.currentTimeMillis(),
                    ),
                )
                val allPeers = controller.getStatus().discoveredPeers.map { p ->
                    mapOf(
                        "serviceName" to p.serviceName,
                        "peerId" to p.peerId,
                        "deviceId" to p.peerId,
                        "deviceName" to p.serviceName,
                        "host" to p.host,
                        "port" to p.port,
                        "discoveredAtMs" to p.discoveredAtMs,
                        "isOnline" to true,
                    )
                }
                emitEvent(
                    mapOf(
                        "type" to "lan_peers",
                        "peers" to allPeers,
                        "discoveredPeers" to allPeers,
                    ),
                )
            }
            controller.setOnPeerDiscoveredListener { peer ->
                val allPeers = controller.getStatus().discoveredPeers.map { p ->
                    mapOf(
                        "serviceName" to p.serviceName,
                        "peerId" to p.peerId,
                        "deviceId" to p.peerId,
                        "deviceName" to p.serviceName,
                        "host" to p.host,
                        "port" to p.port,
                        "discoveredAtMs" to p.discoveredAtMs,
                        "isOnline" to true,
                    )
                }
                emitEvent(
                    mapOf(
                        "type" to "lan_peers",
                        "peers" to allPeers,
                        "discoveredPeers" to allPeers,
                    ),
                )
                emitEvent(
                    mapOf(
                        "type" to "lan_peer_discovered",
                        "serviceName" to peer.serviceName,
                        "peerId" to peer.peerId,
                        "deviceId" to peer.peerId,
                        "host" to peer.host,
                        "port" to peer.port,
                        "discoveredAtMs" to peer.discoveredAtMs,
                    ),
                )
            }
        }
    }

    internal val webDavInitialized = AtomicBoolean(false)
    internal val webDavController: WebDavSyncController by lazy {
        webDavInitialized.set(true)
        WebDavSyncController(
            context = appContext,
            onTraffic = { sent, recv ->
                handleTransportTraffic("webdav", sent, recv)
            },
        )
    }

    internal fun getLanControllerForTest(): LanSyncServerController = lanController

    internal fun getWebDavControllerForTest(): WebDavSyncController = webDavController

    internal val dbExecutor: ExecutorService = Executors.newSingleThreadExecutor(
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-sync-db").apply { isDaemon = true }
        },
    )

    // 单线程 FIFO 快照与凭据持久化队列，根除多线程并发乱序旧快照覆写新状态
    internal val snapshotExecutor: ExecutorService = Executors.newSingleThreadExecutor(
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-sync-snapshot").apply { isDaemon = true }
        },
    )

    internal val ioThreadSeq = AtomicInteger(0)
    // 有界 I/O 线程池替代无界 newCachedThreadPool，防止并发大图/同步请求耗尽线程 OOM
    private val ioExecutor: ExecutorService = ThreadPoolExecutor(
        2,
        8,
        30L,
        TimeUnit.SECONDS,
        LinkedBlockingQueue(128),
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-sync-io-${ioThreadSeq.incrementAndGet()}").apply {
                isDaemon = true
            }
        },
    ).apply {
        allowCoreThreadTimeOut(true)
    }

    internal val lanControlThreadSeq = AtomicInteger(0)
    // P1-05: 独立快速控制执行器（专供 stopLanService / onHostBackgrounded / getLanStatus / rescan），
    // 与可能阻塞数秒的大图编码、WebDAV 或 TCP 连接 ioExecutor 物理隔离，彻底杜绝停服排队饿死。
    private val lanControlExecutor: ExecutorService = ThreadPoolExecutor(
        1,
        2,
        30L,
        TimeUnit.SECONDS,
        LinkedBlockingQueue(32),
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-sync-ctrl-${lanControlThreadSeq.incrementAndGet()}").apply {
                isDaemon = true
            }
        },
    ).apply {
        allowCoreThreadTimeOut(true)
    }

    internal fun isDisposedFlag(): Boolean = disposed.get()
    internal fun markDisposedFlag(): Boolean = disposed.compareAndSet(false, true)
    internal fun isLanInitialized(): Boolean = lanInitialized.get()
    internal fun requireLanController(): LanSyncServerController = lanController
    internal fun ioExecutorRef(): ExecutorService = ioExecutor
    internal fun lanControlExecutorRef(): ExecutorService = lanControlExecutor
    internal fun readCloudSessionFallbackSeed(): ByteArray? = inMemoryCloudSessionFallbackSeed
    internal fun writeCloudSessionFallbackSeed(seed: ByteArray?) { inMemoryCloudSessionFallbackSeed = seed }


    internal class ExclusiveBindingLockedException(message: String) : RuntimeException(message)


    internal data class ExclusiveBindingLockRecord(
        val spaceIdHash: String,
        val partnerMemberIdHash: String,
        val lockedAtMs: Long,
    )


    internal class DerivedLanKeys(
        val unbindKey: ByteArray,
        val lanAuthKey: ByteArray,
        val lanDiscoveryKey: ByteArray,
    ) {
        fun zeroize() {
            CoupleCryptoEngine.zeroize(unbindKey, lanAuthKey, lanDiscoveryKey)
        }
    }


    internal data class WrappedSecret(
        val mode: String,
        val saltBase64: String,
        val ivBase64: String,
        val ciphertextBase64: String,
    )


    // =========================================================================
    // V11.8 R2: 物理隔离的原生 Keystore 加密云端会话安全存储
    // =========================================================================

    internal data class CloudSessionTokenRecord(
        val spaceId: String,
        val memberId: String,
        val deviceId: String,
        val baseUrl: String,
        val accessToken: String,
        val refreshToken: String,
        val accessTokenExpiresAtMs: Long,
        val refreshTokenExpiresAtMs: Long,
    )


    internal class ZeroizableByteArrayOutputStream(size: Int) : ByteArrayOutputStream(size) {
        fun zeroizeInternalBuffer() {
            Arrays.fill(buf, 0.toByte())
        }
    }


    fun setEventSink(sink: EventChannel.EventSink?, token: Long = 0L) {
        synchronized(eventSinkLock) {
            eventSink = sink
            activeEventToken = if (sink == null) {
                0L
            } else if (token > 0L) {
                token
            } else {
                internalEventTokenSeq.incrementAndGet()
            }
        }
    }


    fun clearEventSink(sink: EventChannel.EventSink? = null, token: Long = 0L) {
        synchronized(eventSinkLock) {
            val matches = when {
                token > 0L && sink != null -> activeEventToken == token && eventSink === sink
                token > 0L -> activeEventToken == token
                sink != null -> eventSink === sink
                else -> true
            }
            if (matches) {
                eventSink = null
                activeEventToken = 0L
            }
        }
    }


    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed.get()) {
            replyError(result, "DISPOSED", "CoupleSyncChannelController has been disposed")
            return
        }
        when (call.method) {
            // =================================================================
            // 0. 能力探测（绝对纯静态返回，单人态 0 网络唤醒）
            // =================================================================
            "getCapabilities" -> mainHandler.post {
                runCatching {
                    result.success(
                        mapOf(
                            "available" to true,
                            "cryptoEngine" to "x25519_hkdf_aes256gcm",
                            "relationalDb" to true,
                            "thumbPyramid" to true,
                            "lanTransport" to true,
                            "lanUnbindTombstone" to true,
                            "webDavTransport" to true,
                            "qrScanner" to true,
                            "coupleSpaceSnapshot" to true,
                            "syncBlobCache" to true,
                            "syncBlobTierCompat" to true,
                            "verifiedLanUnbind" to true,
                            "storageGateGuarded" to (sharedStorageGuard != null),
                            "exclusiveBindingLock" to true,
                            "pairingReceiptMac" to true,
                            "cloudUnbindProof" to true,
                            "lanMutualAuth" to true,
                            "lanAuthenticatedUdpDiscovery" to true,
                            "lanServerStoppedEvent" to true,
                            "lanCandidateHosts" to true,
                            "orphanBindingLockReset" to true,
                            "cloudSessionSecureStorage" to true,
                            "boundSafetyEmblemsV2" to true,
                            "webDavCommitGenerationGuard" to true,
                            "deviceRevocationMarker" to true,
                            "protocolVersion" to CoupleCryptoEngine.PROTOCOL_VERSION,
                        ),
                    )
                }
            }

            // =================================================================
            // 1. E2EE 密码学原语与空间主密钥 Keystore 包装
            // =================================================================
            "generateKeyPair" -> runAsync(ioExecutor, result) { handleGenerateKeyPair() }
            "deriveSharedKey" -> runAsync(ioExecutor, result) { handleDeriveSharedKey(call) }
            "encryptEnvelope" -> runAsync(ioExecutor, result) { handleEncryptEnvelope(call) }
            "decryptEnvelope" -> runAsync(ioExecutor, result) { handleDecryptEnvelope(call) }
            "encryptChunk" -> runAsync(ioExecutor, result) { handleEncryptChunk(call) }
            "decryptChunk" -> runAsync(ioExecutor, result) { handleDecryptChunk(call) }
            "deriveSafetyEmblems" -> runAsync(ioExecutor, result) { handleDeriveSafetyEmblems(call) }
            "computePairingReceiptMac" -> runAsync(snapshotExecutor, result) { handleComputePairingReceiptMac(call) }
            "verifyPairingReceiptMac" -> runAsync(snapshotExecutor, result) { handleVerifyPairingReceiptMac(call) }
            "computeCloudUnbindProof" -> runAsync(snapshotExecutor, result) { handleComputeCloudUnbindProof(call) }
            "verifyCloudUnbindProof" -> runAsync(snapshotExecutor, result) { handleVerifyCloudUnbindProof(call) }
            "sealExclusiveBindingPartner" -> runAsync(snapshotExecutor, result) { handleSealExclusiveBindingPartner(call) }
            "storeSpaceMasterKey" -> runAsync(snapshotExecutor, result) { handleStoreSpaceMasterKey(call) }
            "loadSpaceMasterKey" -> runAsync(snapshotExecutor, result) { handleLoadSpaceMasterKey(call) }
            "exportSpaceMasterKeyForDeviceAuth", "exportSameAccountDeviceAuthBundle" ->
                runAsync(snapshotExecutor, result) { handleExportSpaceMasterKeyForDeviceAuth(call) }
            "getExclusiveBindingLock" -> runAsync(snapshotExecutor, result) { handleGetExclusiveBindingLock() }
            "clearSpaceMasterKey" -> runAsync(snapshotExecutor, result) { handleClearSpaceMasterKey(call) }
            "forceResetOrphanExclusiveBindingLock" ->
                runAsync(snapshotExecutor, result) { handleForceResetOrphanExclusiveBindingLock() }
            "saveCloudSessionTokens" -> runAsync(snapshotExecutor, result) { handleSaveCloudSessionTokens(call) }
            "loadCloudSessionTokens" -> runAsync(snapshotExecutor, result) { handleLoadCloudSessionTokens(call) }
            "clearCloudSessionTokens" -> runAsync(snapshotExecutor, result) { handleClearCloudSessionTokens(call) }
            "saveDeviceRevocationMarker" -> runAsync(snapshotExecutor, result) { handleSaveDeviceRevocationMarker(call) }
            "loadDeviceRevocationMarker" -> runAsync(ioExecutor, result) { handleLoadDeviceRevocationMarker(call) }
            "clearDeviceRevocationMarker" -> runAsync(snapshotExecutor, result) { handleClearDeviceRevocationMarker(call) }

            // =================================================================
            // 2. 真·行级 SQLite WAL 关系型存储与流量审计
            // =================================================================
            "upsertEntityRow" -> runAsync(dbExecutor, result) { handleUpsertEntityRow(call) }
            "deleteEntityRow" -> runAsync(dbExecutor, result) { handleDeleteEntityRow(call) }
            "clearRelationalDb" -> runAsync(dbExecutor, result) { handleClearRelationalDb() }
            "appendSyncOp" -> runAsync(dbExecutor, result) { handleAppendSyncOp(call) }
            "queryOpsAfterSeq" -> runAsync(dbExecutor, result) { handleQueryOpsAfterSeq(call) }
            "upsertPeerCursor" -> runAsync(dbExecutor, result) { handleUpsertPeerCursor(call) }
            "getPeerCursor" -> runAsync(dbExecutor, result) { handleGetPeerCursor(call) }
            "importLegacySnapshot" -> runAsync(dbExecutor, result) { handleImportLegacySnapshot(call) }
            "recordTraffic" -> runAsync(dbExecutor, result) { handleRecordTraffic(call) }
            "readTrafficAuditSummary" -> runAsync(dbExecutor, result) { handleReadTrafficAuditSummary(call) }
            "upsertBlobManifest" -> runAsync(dbExecutor, result) { handleUpsertBlobManifest(call) }
            "queryPendingBlobs" -> runAsync(dbExecutor, result) { handleQueryPendingBlobs(call) }

            // =================================================================
            // 3. 多级磁盘 WebP 缩略图金字塔
            // =================================================================
            "getOrBuildThumb" -> runAsync(ioExecutor, result) { handleGetOrBuildThumb(call) }
            "evictThumbBySha256" -> runAsync(ioExecutor, result) { handleEvictThumbBySha256(call) }
            "clearThumbPyramid" -> runAsync(ioExecutor, result) { handleClearThumbPyramid() }
            "evictThumbBudget" -> runAsync(ioExecutor, result) { withGateShared { thumbCache.evictToBudget().toMap() } }
            "pruneThumbOrphans" -> runAsync(ioExecutor, result) { handlePruneThumbOrphans(call) }
            "thumbStats" -> runAsync(ioExecutor, result) { withGateShared { thumbCache.stats().toMap() } }

            // =================================================================
            // 4. LAN 毫秒级实时直连通道（兼容标准名与 Dart 适配器别名）
            // =================================================================
            "startLanDiscoveryAndServer", "lanStartServer" -> runAsync(ioExecutor, result) { handleStartLan(call) }
            "lanStartDiscovery" -> runAsync(ioExecutor, result) {
                ensureNotDisposed()
                mapOf("ok" to lanController.startDiscovery())
            }
            "stopLanService", "lanStop" -> runAsync(lanControlExecutor, result) { handleStopLan(call) }
            "connectLanPeer", "lanConnectPeer" -> runAsync(ioExecutor, result) { handleConnectLanPeer(call) }
            "sendLanFrame", "lanSendEnvelopes", "lanSendCoViewSignal", "lanSendBlob" ->
                runAsync(ioExecutor, result) { handleSendLanFrame(call) }
            "listDiscoveredPeers", "lanGetStatus", "getLanStatus" ->
                runAsync(lanControlExecutor, result) { handleListDiscoveredPeers() }
            "rescanLanPeers", "lanRescan" -> runAsync(lanControlExecutor, result) { handleRescanLanPeers() }
            "getLocalLanAddress", "lanGetLocalAddress" ->
                runAsync(lanControlExecutor, result) { handleGetLocalLanAddress() }
            "markSpaceUnboundTombstone", "lanMarkSpaceUnboundTombstone" ->
                runAsync(snapshotExecutor, result) { handleMarkSpaceUnboundTombstone(call) }
            "isSpaceUnboundTombstone", "lanIsSpaceUnboundTombstone" ->
                runAsync(snapshotExecutor, result) { handleIsSpaceUnboundTombstone(call) }
            "buildPairingQrPayload" -> runAsync(ioExecutor, result) { handleBuildPairingQrPayload(call) }

            // =================================================================
            // 4.5 CoupleSpaceStore 原子持久化与同步媒体 Blob 本地缓存（零外联）
            // =================================================================
            "saveCoupleSpaceSnapshot" -> runAsync(snapshotExecutor, result) { handleSaveCoupleSpaceSnapshot(call) }
            "loadCoupleSpaceSnapshot" -> runAsync(snapshotExecutor, result) { handleLoadCoupleSpaceSnapshot() }
            "clearCoupleSpaceSnapshot" -> runAsync(snapshotExecutor, result) { handleClearCoupleSpaceSnapshot() }
            "writeSyncBlob" -> runAsync(ioExecutor, result) { handleWriteSyncBlob(call) }
            "readSyncBlob" -> runAsync(ioExecutor, result) { handleReadSyncBlob(call) }
            "resolveSyncBlobPath" -> runAsync(ioExecutor, result) { handleResolveSyncBlobPath(call) }
            "evictSyncBlob" -> runAsync(ioExecutor, result) { handleEvictSyncBlob(call) }
            "clearSyncBlobs" -> runAsync(ioExecutor, result) { handleClearSyncBlobs() }
            "buildSyncMediaBytes" -> runAsync(ioExecutor, result) { handleBuildSyncMediaBytes(call) }
            "readAndEncryptSyncBlob" -> runAsync(ioExecutor, result) { handleReadAndEncryptSyncBlob(call) }
            "decryptAndWriteSyncBlob" -> runAsync(ioExecutor, result) { handleDecryptAndWriteSyncBlob(call) }
            "clearAllForRestore" -> runAsync(snapshotExecutor, result) {
                val clearCreds = call.argument<Boolean>("clearCredentials") ?: true
                clearAllForRestore(clearCredentials = clearCreds)
                mapOf("ok" to true)
            }

            // =================================================================
            // 5. WebDAV 异地零知识加密同步通道（兼容标准名与 Dart 适配器别名）
            // =================================================================
            "saveWebDavConfig", "webdavSaveConfig" -> runAsync(ioExecutor, result) { handleSaveWebDavConfig(call) }
            "webDavEnsureDirs", "webdavEnsureDirs" -> runAsync(ioExecutor, result) { handleWebDavEnsureDirs(call) }
            "probeWebDavCredentials", "webdavProbeCredentials" -> runAsync(ioExecutor, result) { handleProbeWebDavCredentials(call) }
            "testWebDavConnection", "webdavTestConnection" -> runAsync(ioExecutor, result) { handleTestWebDavConnection(call) }
            "webDavListOps", "webdavListOpLogs" -> runAsync(ioExecutor, result) { handleWebDavListOps(call) }
            "webDavPutEncrypted", "webdavPutOpLog", "webdavPutBlob" ->
                runAsync(ioExecutor, result) { handleWebDavPutEncrypted(call) }
            "webDavGetEncrypted", "webdavGetOpLog", "webdavGetBlob" ->
                runAsync(ioExecutor, result) { handleWebDavGetEncrypted(call) }
            "webDavDelete", "webdavDelete" -> runAsync(ioExecutor, result) { handleWebDavDelete(call) }
            "invalidateWebDavCommitGeneration", "webdavInvalidateCommitGeneration" -> runAsync(snapshotExecutor, result) { handleInvalidateWebDavCommitGeneration(call) }
            "clearWebDavConfig", "webdavClearConfig" -> runAsync(ioExecutor, result) { handleClearWebDavConfig(call) }

            else -> mainHandler.post { result.notImplemented() }
        }
    }


    /**
     * 宿主退入后台（`MainActivity.onStop()`）时异步停用 LAN 服务、NSD 广播发现与 `MulticastLock`，
     * 严防切后台后端口监听与组播锁驻留耗电。
     */
    fun onHostBackgrounded() {
        hostBackgrounded.set(true)
        if (disposed.get()) return
        runCatching {
            lanControlExecutor.execute {
                synchronized(lanListenerLifecycleLock) {
                    if (hostBackgrounded.get() && !disposed.get() && lanInitialized.get()) {
                        runCatching { lanController.stop("backgrounded") }
                        lanListenerOwner = null
                    }
                }
            }
        }
    }


    fun onHostForegrounded() {
        hostBackgrounded.set(false)
    }


    /**
     * 整库恢复（排他维护窗口内）及冷启自愈全量清理 V11 同步态、关系库、金字塔缓存、同步 Blob 与凭据，
     * 彻底阻断恢复历史离线备份后三源撕裂与残留配对会话跨空间污染。
     */
    fun clearAllForRestore(clearCredentials: Boolean = true) {
        if (lanInitialized.get()) {
            runCatching { lanController.stop() }
        }
        runCatching {
            if (dbInitialized.get()) {
                relationalDb.clearAll()
            } else {
                deleteRelationalDbFiles()
            }
        }
        runCatching { ThumbPyramidCache.clearAllInDir(appContext.cacheDir) }
        runCatching { clearCoupleSpaceSnapshotFiles() }
        runCatching { clearSyncBlobsDir() }
        if (clearCredentials) {
            synchronized(keyStoreLock) {
                runCatching { keyPrefs.edit().clear().commit() }
                inMemoryFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                inMemoryFallbackSeed = null
                wipeSeedVariants(appContext.filesDir, FALLBACK_SEED_FILE)
                deleteKeystoreAliasSafe()
            }
            synchronized(tombstoneLock) {
                runCatching { tombstonePrefs.edit().clear().commit() }
            }
            synchronized(tombstoneWrapLock) {
                inMemoryTombstoneFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                inMemoryTombstoneFallbackSeed = null
                wipeSeedVariants(appContext.filesDir, TOMBSTONE_FALLBACK_SEED_FILE)
                deleteKeystoreAliasSafe(TOMBSTONE_KEYSTORE_ALIAS)
            }
            runCatching { clearAllCloudSessionTokensInternal() }
            runCatching { clearDeviceRevocationMarkersInternal(spaceId = "*", deviceId = "") }
            runCatching { clearWebDavConfigInternal() }
        }
    }


    /**
     * 释放 LAN 服务与后台线程池（幂等安全，绝不在主线程同步写网或先关库后停池导致 ANR/句柄泄漏）：
     * 1. 先拒收新任务并关闭线程池；
     * 2. P1-NET-07: 在独立守护线程中**优先立即调用 `lanController.close()` 释放 TCP 48720 / UDP 48721 端口**，
     *    杜绝 Activity 重建期因等待 2.2s 线程池排空导致新实例绑定 UDP 48721 碰撞退回随机端口；
     * 3. 随后排空在途存储/控制任务并零化内存种子。
     */
    internal fun ensureNotDisposed() {
        if (disposed.get()) {
            throw IllegalStateException("CoupleSyncChannelController has been disposed")
        }
    }


    fun dispose() {
        if (!disposed.compareAndSet(false, true)) return
        clearEventSink()
        activeLanSpaceId = null
        activeWebDavSpaceId = null
        runCatching { dbExecutor.shutdown() }
        runCatching { snapshotExecutor.shutdown() }
        runCatching { lanControlExecutor.shutdown() }
        runCatching { ioExecutor.shutdown() }
        val initiallyInitializedLan = lanInitialized.get()
        Thread(
            {
                if (initiallyInitializedLan) {
                    runCatching { lanController.close() }
                }
                runCatching { dbExecutor.awaitTermination(600L, TimeUnit.MILLISECONDS) }
                runCatching { snapshotExecutor.awaitTermination(600L, TimeUnit.MILLISECONDS) }
                runCatching { lanControlExecutor.awaitTermination(400L, TimeUnit.MILLISECONDS) }
                runCatching { ioExecutor.awaitTermination(600L, TimeUnit.MILLISECONDS) }
                runCatching { dbExecutor.shutdownNow() }
                runCatching { snapshotExecutor.shutdownNow() }
                runCatching { lanControlExecutor.shutdownNow() }
                runCatching { ioExecutor.shutdownNow() }
                // P1-R3-02: 排空并中断在途任务后二次幂等复检，兜底关闭在 dispose() 并发窗口内刚完成懒初始化的 LanSyncServerController
                runCatching { lanControlExecutor.awaitTermination(150L, TimeUnit.MILLISECONDS) }
                runCatching { ioExecutor.awaitTermination(150L, TimeUnit.MILLISECONDS) }
                if (lanInitialized.get()) {
                    runCatching { lanController.close() }
                }
                synchronized(keyStoreLock) {
                    inMemoryFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                    inMemoryFallbackSeed = null
                }
                synchronized(tombstoneWrapLock) {
                    inMemoryTombstoneFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                    inMemoryTombstoneFallbackSeed = null
                }
                synchronized(cloudSessionLock) {
                    inMemoryCloudSessionFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
                    inMemoryCloudSessionFallbackSeed = null
                }
            },
            "withyou-sync-dispose",
        ).apply {
            isDaemon = true
            start()
        }
    }

    private fun loadPersistedUnboundSpaceEntries(): Map<String, ByteArray?> = loadPersistedUnboundSpaceEntriesImpl()

    private fun handleStartLan(call: MethodCall): Map<String, Any?> = handleStartLanImpl(call)

    private fun handleConnectLanPeer(call: MethodCall): Map<String, Any> = handleConnectLanPeerImpl(call)

    private fun wrapSecretBytesLocked(plainBytes: ByteArray): WrappedSecret = wrapSecretBytesLockedImpl(plainBytes)

    private fun encodeWrappedSecretCompact(wrapped: WrappedSecret): String = encodeWrappedSecretCompactImpl(wrapped)

    companion object {
        const val METHOD_CHANNEL = CoupleSyncChannelSpec.METHOD_CHANNEL
        const val EVENT_CHANNEL = CoupleSyncChannelSpec.EVENT_CHANNEL

        internal const val TAG = "CoupleSyncChannel"
        internal const val SPACE_KEY_PREFS_NAME = "withyou_couple_space_keys_v1"
        internal const val WRAP_BACKEND_PIN_PREF = "space_key_wrap_backend_pin_v1"
        internal const val LOCK_SPACE_ID_HASH_PREF = "exclusive_binding_lock_space_id_hash"
        internal const val LOCK_PARTNER_ID_HASH_PREF = "exclusive_binding_lock_partner_member_id_hash"
        internal const val LOCK_LOCKED_AT_PREF = "exclusive_binding_lock_locked_at_ms"
        internal const val UNBOUND_TOMBSTONE_PREFS_NAME = "withyou_unbound_tombstones_v1"
        internal const val UNBOUND_TOMBSTONE_KEY_PREFIX = "tombstone_"
        internal const val UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX = "tombstone_key_"
        internal const val UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX = "tombstone_key_wrap_"
        internal const val TOMBSTONE_WRAP_BACKEND_PIN_PREF = "tombstone_wrap_backend_pin_v1"
        internal const val CLOUD_SESSION_PREFS_NAME = "withyou_cloud_session_secure_v1"
        internal const val CLOUD_SESSION_KEYSTORE_ALIAS = "withyou_cloud_session_wrap_v1"
        internal const val CLOUD_SESSION_FALLBACK_SEED_FILE = ".withyou_cloud_session_seed.bin"
        internal const val CLOUD_SESSION_WRAP_BACKEND_PIN_PREF = "cloud_session_wrap_backend_pin_v1"
        internal const val CLOUD_SESSION_ENTRY_PREFIX = "cs_"
        internal const val CLOUD_SESSION_RECORD_FORMAT_VERSION = 1
        internal const val MAX_CLOUD_SESSION_FIELD_BYTES = 16 * 1024
        internal const val MAX_CLOUD_SESSION_PAYLOAD_BYTES = 64 * 1024
        internal const val ANDROID_KEYSTORE_PROVIDER = "AndroidKeyStore"
        internal const val KEYSTORE_ALIAS = "withyou_couple_master_wrap_v1"
        internal const val TOMBSTONE_KEYSTORE_ALIAS = "withyou_couple_tombstone_wrap_v1"
        internal const val WEBDAV_KEYSTORE_ALIAS = "withyou_webdav_cred_key_v1"
        internal const val DEVICE_REVOCATION_PREFS_NAME = "withyou_device_revocation_markers_v1"
        internal const val REVOCATION_MARKER_PREFIX = "rev|"
        internal const val MAX_REVOCATION_MARKERS = 128
        internal val HEX_HASH_32_OR_64_REGEX = Regex("^[0-9a-f]{32}([0-9a-f]{32})?$")
        internal const val MAX_INFLIGHT_EVENT_BYTES = 32L * 1024L * 1024L
        internal const val EVENT_BACKPRESSURE_WAIT_MAX_MS = 200L
        internal const val EVENT_BACKPRESSURE_POLL_SLICE_MS = 10L
        internal const val AES_GCM_TRANSFORMATION = "AES/GCM/NoPadding"
        internal const val GCM_TAG_BITS = 128
        internal const val FALLBACK_PBKDF2_ITERATIONS = 60_000
        internal const val FALLBACK_SEED_FILE = ".withyou_space_key_seed.bin"
        internal const val TOMBSTONE_FALLBACK_SEED_FILE = ".withyou_tombstone_seed.bin"
        internal const val WRAP_MODE_KEYSTORE_GCM = "keystore_aes_gcm_v1"
        internal const val WRAP_MODE_FALLBACK_PBKDF2 = "pbkdf2_fallback_v1"
        internal const val TOMBSTONE_WRAP_MODE_KEYSTORE_GCM = "tomb_ks_aes_gcm_v1"
        internal const val TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2 = "tomb_pbkdf2_fb_v1"
        internal const val CLOUD_SESSION_WRAP_MODE_KEYSTORE_GCM = "cs_ks_aes_gcm_v1"
        internal const val CLOUD_SESSION_WRAP_MODE_FALLBACK_PBKDF2 = "cs_pbkdf2_fb_v1"

        /**
         * P1-R3-01: 严格识别 `tombstonePrefs` 中的真实墓碑时间戳键（`tombstone_<spaceIdHash>`），
         * 排除 `TOMBSTONE_WRAP_BACKEND_PIN_PREF`、`tombstone_key_*` 与 `tombstone_key_wrap_*`，
         * 防止元数据与证明密钥被误当成 `ts=0L` 的假墓碑载入或优先淘汰。
         */
        fun isTombstoneTimestampKey(key: String): Boolean {
            if (!key.startsWith(UNBOUND_TOMBSTONE_KEY_PREFIX)) return false
            if (key == TOMBSTONE_WRAP_BACKEND_PIN_PREF) return false
            if (key.startsWith(UNBOUND_TOMBSTONE_PROOF_WRAPPED_PREFIX)) return false
            if (key.startsWith(UNBOUND_TOMBSTONE_PROOF_KEY_PREFIX)) return false
            return true
        }
    }
}
