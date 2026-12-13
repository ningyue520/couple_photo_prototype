package com.withyou.couple_photo_prototype

import android.content.Context
import android.net.nsd.NsdManager
import android.net.wifi.WifiManager
import java.io.IOException
import java.net.DatagramSocket
import java.net.InetAddress
import java.util.Arrays
import java.util.concurrent.TimeUnit
import android.net.nsd.NsdServiceInfo
import android.util.Log
import java.lang.reflect.Proxy
import java.net.DatagramPacket
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.SocketTimeoutException
import java.util.concurrent.CountDownLatch
import com.withyou.couple_photo_prototype.LanSyncServerController.DiscoveredPeer
import com.withyou.couple_photo_prototype.LanSyncServerController.LocalLanDiagnostics
import com.withyou.couple_photo_prototype.LanSyncServerController.UdpPeerRateBucket
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.TAG
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.NSD_RESOLVE_TIMEOUT_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.UDP_RECV_POLL_TIMEOUT_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.UDP_BEACON_INTERVAL_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.UDP_BEACON_SLEEP_SLICE_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.UDP_RATE_LIMIT_WINDOW_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.UDP_MAX_PACKETS_PER_IP_PER_WINDOW
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.UDP_PONG_COOLDOWN_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.DISCOVERED_PEER_TTL_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.MAX_DISCOVERED_PEERS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.MAX_CONCURRENT_NSD_RESOLVES

internal fun LanSyncServerController.startDiscoveryImpl(onDiscovered: ((DiscoveredPeer) -> Unit)?): Boolean {
    if (onDiscovered != null) {
        onPeerDiscoveredListener = onDiscovered
    }
    synchronized(lifecycleLock) {
        if (closed.get()) return false
        val alreadyDiscovering = discovering.get()
        discovering.set(true)
        discoveryStartedAtMs.set(System.currentTimeMillis())
        acquireMulticastLockSafe()
        registerNetworkChangeMonitorSafe()

        val udpActive = startUdpDiscoveryLocked()
        val nsdActive = if (nsdDiscoveryListener != null) {
            true
        } else {
            startNsdDiscoveryLocked()
        }

        if (alreadyDiscovering) {
            triggerRescanLocked()
            return nsdActive || udpActive
        }
        if (!nsdActive && !udpActive) {
            discovering.set(false)
            unregisterNetworkChangeMonitorSafe()
            releaseMulticastLockSafe()
            return false
        }
        return true
    }
}

internal fun LanSyncServerController.triggerRescanImpl(): Boolean {
    synchronized(lifecycleLock) {
        if (closed.get() || !running.get()) return false
        if (!discovering.get()) {
            return startDiscovery()
        }
        return triggerRescanLocked()
    }
}

internal fun LanSyncServerController.triggerRescanLocked(): Boolean {
    discoveryStartedAtMs.set(System.currentTimeMillis())
    rescanNonce.incrementAndGet()
    boundHost = findLocalLanIpAddress()
    pruneStaleDiscoveredPeersNow()
    if (nsdDiscoveryListener == null) {
        startNsdDiscoveryLocked()
    }
    val udpOk = startUdpDiscoveryLocked()
    if (udpOk) {
        executeIoSafely { sendUdpProbeBurstOnce() }
    }
    return udpOk || nsdDiscoveryListener != null
}

internal fun LanSyncServerController.startNsdDiscoveryLocked(): Boolean {
    val nsd = getNsdManagerOrNull() ?: return false
    val listener = object : NsdManager.DiscoveryListener {
        override fun onDiscoveryStarted(regType: String) {
            // NSD 发现已就绪；实际发现总开关由 discovering 维护（与 UDP 双引擎解耦）
        }

        override fun onServiceFound(serviceInfo: NsdServiceInfo) {
            if (!discovering.get() || closed.get()) return
            val type = serviceInfo.serviceType ?: return
            if (!type.contains("_withyousync._tcp")) return
            val name = serviceInfo.serviceName ?: return
            if (name == registeredServiceName) return
            resolveDiscoveredServiceAsync(nsd, serviceInfo)
        }

        override fun onServiceLost(serviceInfo: NsdServiceInfo) {
            val name = serviceInfo.serviceName ?: return
            pendingNsdResolves.remove(name)
            synchronized(discoveredPeersLock) {
                discoveredPeers.remove(name)
            }
        }

        override fun onDiscoveryStopped(serviceType: String) {
            synchronized(lifecycleLock) {
                if (nsdDiscoveryListener === this) {
                    nsdDiscoveryListener = null
                }
            }
        }

        override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
            synchronized(lifecycleLock) {
                if (nsdDiscoveryListener === this) {
                    nsdDiscoveryListener = null
                }
            }
            runCatching { nsd.stopServiceDiscovery(this) }
        }

        override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
            synchronized(lifecycleLock) {
                if (nsdDiscoveryListener === this) {
                    nsdDiscoveryListener = null
                }
            }
        }
    }
    return try {
        nsdDiscoveryListener = listener
        nsd.discoverServices(
            LanSyncProtocolSpec.SERVICE_TYPE,
            NsdManager.PROTOCOL_DNS_SD,
            listener,
        )
        true
    } catch (t: Throwable) {
        Log.w(TAG, "NSD startDiscovery failed (falling back to UDP discovery): ${t.javaClass.simpleName}")
        nsdDiscoveryListener = null
        false
    }
}

internal fun LanSyncServerController.stopDiscoveryImpl() {
    synchronized(lifecycleLock) {
        stopDiscoveryLocked()
    }
}

internal fun LanSyncServerController.stopDiscoveryLocked() {
    discovering.set(false)
    stopUdpDiscoveryLocked()
    unregisterNetworkChangeMonitorSafe()
    val listener = nsdDiscoveryListener
    nsdDiscoveryListener = null
    if (listener != null) {
        runCatching { getNsdManagerOrNull()?.stopServiceDiscovery(listener) }
    }
    releaseMulticastLockSafe()
}


// =========================================================================
// Android NsdManager 服务广播与解析（严格私网白名单过滤 + 有界去重防风暴）
// =========================================================================
internal fun LanSyncServerController.getNsdManagerOrNull(): NsdManager? =
    runCatching { appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager }.getOrNull()

internal fun LanSyncServerController.registerNsdServiceSafe(peerId: String, port: Int) {
    val nsd = getNsdManagerOrNull() ?: return
    val desiredName = "${LanSyncProtocolSpec.SERVICE_NAME_PREFIX}$peerId".take(60)
    val serviceInfo = NsdServiceInfo().apply {
        serviceName = desiredName
        serviceType = LanSyncProtocolSpec.SERVICE_TYPE
        this.port = port
    }
    val listener = object : NsdManager.RegistrationListener {
        override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {
            registeredServiceName = serviceInfo.serviceName
        }

        override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
            registeredServiceName = null
        }

        override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) {
            registeredServiceName = null
        }

        override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
            registeredServiceName = null
        }
    }
    runCatching {
        nsdRegistrationListener = listener
        nsd.registerService(serviceInfo, NsdManager.PROTOCOL_DNS_SD, listener)
    }.onFailure {
        nsdRegistrationListener = null
        Log.w(TAG, "NSD registerService failed: ${it.javaClass.simpleName}")
    }
}

internal fun LanSyncServerController.unregisterNsdServiceSafe() {
    val listener = nsdRegistrationListener
    nsdRegistrationListener = null
    registeredServiceName = null
    if (listener != null) {
        runCatching { getNsdManagerOrNull()?.unregisterService(listener) }
    }
}

internal fun LanSyncServerController.tryAcquireNsdResolveSlot(): Boolean {
    while (true) {
        val cur = nsdResolveInFlight.get()
        if (cur >= MAX_CONCURRENT_NSD_RESOLVES) return false
        if (nsdResolveInFlight.compareAndSet(cur, cur + 1)) return true
    }
}

internal fun LanSyncServerController.isSelfLocalAddress(candidateIp: String): Boolean {
    val clean = candidateIp.trim().removePrefix("[").removeSuffix("]").substringBefore('%')
    if (clean.isEmpty()) return false
    if (clean == "127.0.0.1" || clean == "::1" || clean == "0:0:0:0:0:0:0:1") {
        return true
    }
    val currentBound = boundHost?.trim()
    if (!currentBound.isNullOrEmpty() && currentBound.equals(clean, ignoreCase = true)) {
        return true
    }
    return runCatching {
        val interfaces = NetworkInterface.getNetworkInterfaces() ?: return@runCatching false
        while (interfaces.hasMoreElements()) {
            val iface = interfaces.nextElement()
            if (!iface.isUp) continue
            val addrs = iface.inetAddresses
            while (addrs.hasMoreElements()) {
                val ip = addrs.nextElement().hostAddress?.substringBefore('%') ?: continue
                if (ip.equals(clean, ignoreCase = true)) return@runCatching true
            }
        }
        false
    }.getOrDefault(false)
}


@Suppress("DEPRECATION")
internal fun LanSyncServerController.resolveDiscoveredServiceAsync(nsd: NsdManager, foundInfo: NsdServiceInfo) {
    val svcKey = foundInfo.serviceName?.trim().orEmpty()
    if (svcKey.isEmpty() || svcKey == registeredServiceName) return
    if (pendingNsdResolves.size >= MAX_DISCOVERED_PEERS) return
    if (!pendingNsdResolves.add(svcKey)) return
    if (!tryAcquireNsdResolveSlot()) {
        pendingNsdResolves.remove(svcKey)
        return
    }
    val scheduled = executeIoSafely {
        try {
            synchronized(nsdResolveLock) {
                if (!discovering.get() || closed.get()) return@executeIoSafely
                val latch = CountDownLatch(1)
                val dispatched = runCatching {
                    nsd.resolveService(
                        foundInfo,
                        object : NsdManager.ResolveListener {
                            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                                latch.countDown()
                            }

                            override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                                try {
                                    val resolvedHost = serviceInfo.host?.hostAddress ?: return
                                    val resolvedPort = serviceInfo.port
                                    if (!LanSyncProtocolSpec.isAllowedLanAddress(resolvedHost)) return
                                    if (resolvedPort !in 1024..65535) return
                                    val svcName = serviceInfo.serviceName ?: return
                                    if (svcName == registeredServiceName) return
                                    if (running.get() && resolvedPort == boundPort && isSelfLocalAddress(resolvedHost)) {
                                        return
                                    }
                                    val extractedPeer = svcName
                                        .removePrefix(LanSyncProtocolSpec.SERVICE_NAME_PREFIX)
                                        .takeIf { LanSyncProtocolSpec.isSafePeerId(it) }
                                        ?: "lan-peer-$resolvedPort"
                                    val peer = DiscoveredPeer(
                                        serviceName = svcName,
                                        host = resolvedHost,
                                        port = resolvedPort,
                                        peerId = extractedPeer,
                                        discoveredAtMs = System.currentTimeMillis(),
                                    )
                                    synchronized(discoveredPeersLock) {
                                        discoveredPeers[svcName] = peer
                                    }
                                    runCatching { onPeerDiscoveredListener?.invoke(peer) }
                                } finally {
                                    latch.countDown()
                                }
                            }
                        },
                    )
                    true
                }.getOrDefault(false)
                if (dispatched) {
                    runCatching { latch.await(NSD_RESOLVE_TIMEOUT_MS, TimeUnit.MILLISECONDS) }
                }
            }
        } finally {
            pendingNsdResolves.remove(svcKey)
            nsdResolveInFlight.decrementAndGet()
        }
    }
    if (!scheduled) {
        pendingNsdResolves.remove(svcKey)
        nsdResolveInFlight.decrementAndGet()
    }
}

internal fun LanSyncServerController.acquireMulticastLockSafe() {
    runCatching {
        val wifi = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
        val lock = multicastLock ?: wifi.createMulticastLock("withyou-lan-nsd").apply {
            setReferenceCounted(false)
            multicastLock = this
        }
        if (!lock.isHeld) {
            lock.acquire()
        }
    }
}

internal fun LanSyncServerController.releaseMulticastLockSafe() {
    runCatching {
        val lock = multicastLock
        multicastLock = null
        if (lock != null && lock.isHeld) {
            lock.release()
        }
    }
}


// =========================================================================
// V11.7 受控 UDP 48721 局域网广播 + 热点默认网关单播 Probe + 切网监听
// 严格仅在 running && discovering && expectedSpaceIdHash 非空期间运行，单人 0 发包
// =========================================================================
internal fun LanSyncServerController.replaceGatewayFallbackUnbindKeyLocked(newKey: ByteArray?) {
    val old = gatewayFallbackUnbindKey
    gatewayFallbackUnbindKey = newKey?.takeIf { it.isNotEmpty() }?.copyOf()
    if (old != null) {
        Arrays.fill(old, 0.toByte())
    }
}

internal fun LanSyncServerController.copyGatewayFallbackUnbindKey(): ByteArray? = synchronized(lifecycleLock) {
    gatewayFallbackUnbindKey?.copyOf()
}

internal fun LanSyncServerController.replaceLanAuthKeyLocked(newKey: ByteArray?) {
    val old = expectedLanAuthKey
    expectedLanAuthKey = newKey?.takeIf { it.isNotEmpty() }?.copyOf()
    if (old != null) {
        Arrays.fill(old, 0.toByte())
    }
}

internal fun LanSyncServerController.copyLanAuthKey(): ByteArray? = synchronized(lifecycleLock) {
    expectedLanAuthKey?.copyOf()
}

internal fun LanSyncServerController.replaceLanDiscoveryKeyLocked(newKey: ByteArray?) {
    val old = expectedLanDiscoveryKey
    expectedLanDiscoveryKey = newKey?.takeIf { it.isNotEmpty() }?.copyOf()
    if (old != null) {
        Arrays.fill(old, 0.toByte())
    }
}

internal fun LanSyncServerController.copyLanDiscoveryKey(): ByteArray? = synchronized(lifecycleLock) {
    expectedLanDiscoveryKey?.copyOf()
}

internal fun LanSyncServerController.allowUdpPacketFromIp(senderIp: String, nowMs: Long): Boolean = synchronized(udpRateLimitLock) {
    val bucket = udpRateLimitByIp[senderIp]
    if (bucket == null || nowMs - bucket.windowStartMs >= UDP_RATE_LIMIT_WINDOW_MS) {
        udpRateLimitByIp[senderIp] = UdpPeerRateBucket(
            windowStartMs = nowMs,
            packetCount = 1,
            lastPongAtMs = bucket?.lastPongAtMs ?: 0L,
        )
        true
    } else if (bucket.packetCount < UDP_MAX_PACKETS_PER_IP_PER_WINDOW) {
        bucket.packetCount++
        true
    } else {
        false
    }
}

internal fun LanSyncServerController.allowUdpPongToIp(senderIp: String, nowMs: Long): Boolean = synchronized(udpRateLimitLock) {
    val bucket = udpRateLimitByIp[senderIp] ?: UdpPeerRateBucket(
        windowStartMs = nowMs,
        packetCount = 1,
        lastPongAtMs = 0L,
    ).also { udpRateLimitByIp[senderIp] = it }
    if (nowMs - bucket.lastPongAtMs < UDP_PONG_COOLDOWN_MS) {
        false
    } else {
        bucket.lastPongAtMs = nowMs
        true
    }
}

internal fun LanSyncServerController.startUdpDiscoveryLocked(): Boolean {
    if (!running.get() || closed.get()) return false
    if (expectedSpaceIdHash.isEmpty() || boundPort !in 1024..65535) return false
    if (udpDiscoveryRunning.get() && udpSocket?.isClosed == false) return true

    val sock = try {
        DatagramSocket(null).apply {
            reuseAddress = true
            broadcast = true
            soTimeout = UDP_RECV_POLL_TIMEOUT_MS
            try {
                bind(InetSocketAddress(LanSyncProtocolSpec.UDP_DISCOVERY_PORT))
            } catch (_: IOException) {
                bind(InetSocketAddress(0))
            }
        }
    } catch (t: Throwable) {
        Log.w(TAG, "UDP discovery socket bind failed: ${t.javaClass.simpleName}")
        return false
    }

    // P0-02 + P1-NET-02: 仅当本机无独立热点/第二局域网口（不仅查 HOTSPOT_IFACE_PREFIXES，
    // 亦校验是否存在不在 wifiNetInfo.ipv4Subnets 且网卡名异于 wifiNetInfo.interfaceName 的非蜂窝活跃接口）时，
    // 才将主 udpSocket 绑定到活跃 Wi-Fi Network；存在独立热点/第二 LAN 口时主 socket 保持通配绑定防 netd 隔离。
    val wifiNetInfo = LanSyncServerController.findWifiNetworkInfo(appContext)
    val localCandidates = LanSyncServerController.collectLocalInterfaceIpv4Candidates()
    val hasIndependentLanIface = LanSyncServerController.hasIndependentNonWifiLanInterface(
        localCandidates = localCandidates,
        wifiIfaceName = wifiNetInfo?.interfaceName,
        wifiSubnets = wifiNetInfo?.ipv4Subnets.orEmpty(),
    )
    if (!hasIndependentLanIface && wifiNetInfo != null) {
        LanSyncServerController.bindDatagramSocketToNetworkObject(wifiNetInfo.network, sock)
    }

    val myGen = udpDiscoveryGen.incrementAndGet()
    udpSocket = sock
    udpDiscoveryRunning.set(true)
    val recvScheduled = executeDaemonLoopSafely { udpReceiveLoop(sock, myGen) }
    val beaconScheduled = executeDaemonLoopSafely { udpBeaconLoop(sock, myGen) }
    if (!recvScheduled || !beaconScheduled) {
        if (udpDiscoveryGen.get() == myGen) {
            udpDiscoveryRunning.set(false)
            udpSocket = null
        }
        runCatching { sock.close() }
        return false
    }
    return true
}

internal fun LanSyncServerController.stopUdpDiscoveryLocked() {
    udpDiscoveryGen.incrementAndGet()
    udpDiscoveryRunning.set(false)
    val sock = udpSocket
    udpSocket = null
    if (sock != null) {
        runCatching { sock.close() }
    }
}

internal fun LanSyncServerController.startNetworkWatcherLocked() {
    if (!running.get() || closed.get()) return
    if (!networkWatcherRunning.compareAndSet(false, true)) return
    val myGen = networkWatcherGen.incrementAndGet()
    if (!executeDaemonLoopSafely { networkWatchLoop(myGen) }) {
        if (networkWatcherGen.get() == myGen) {
            networkWatcherRunning.set(false)
        }
    }
}


/**
 * P0-03 + P1-NET-01 + V11.8-P1-1: 轻量周期检测本机网卡与 Wi-Fi 网关指纹变化（带代际令牌防停启竞态泄漏与误杀）：
 * 解决关闭 Wi-Fi（所有非蜂窝 LAN IPv4 变空）、重新连回 Wi-Fi、开启手机个人热点（SoftAP）或切网时
 * Android 不稳定触发 DefaultNetwork 回调的死角，100% 派发 `onLocalNetworkChangedListener`。
 */
internal fun LanSyncServerController.networkWatchLoop(myGen: Long) {
    try {
        // 若在 startServer 与 networkWatchLoop 线程启动之间就发生了断网/换网，第一时间补发变化事件
        pollLocalNetworkChangeNow()
        while (networkWatcherGen.get() == myGen && networkWatcherRunning.get() && running.get() && !closed.get()) {
            val intervalMs = networkWatchIntervalMs.coerceAtLeast(20L)
            val sliceMs = minOf(UDP_BEACON_SLEEP_SLICE_MS, intervalMs).coerceAtLeast(10L)
            val deadlineMs = System.currentTimeMillis() + intervalMs
            while (System.currentTimeMillis() < deadlineMs) {
                if (networkWatcherGen.get() != myGen || !networkWatcherRunning.get() || !running.get() || closed.get()) {
                    return
                }
                try {
                    Thread.sleep(sliceMs)
                } catch (_: InterruptedException) {
                    return
                }
            }
            if (networkWatcherGen.get() != myGen || !networkWatcherRunning.get() || !running.get() || closed.get()) {
                return
            }
            pollLocalNetworkChangeNow()
        }
    } finally {
        if (networkWatcherGen.get() == myGen) {
            networkWatcherRunning.set(false)
        }
    }
}

internal fun LanSyncServerController.pollLocalNetworkChangeNowImpl(): Boolean {
    if (!running.get() || closed.get()) return false
    val allIps = findLocalLanIpAddresses()
    val gateway = if (allIps.isEmpty()) null else findDefaultGatewayIpv4()
    val nextFingerprint = buildNetworkFingerprint(allIps, gateway)
    val changed = synchronized(networkChangeLock) {
        val prev = lastObservedNetworkFingerprint
        if (prev == null) {
            lastObservedNetworkFingerprint = nextFingerprint
            val currentHost = allIps.firstOrNull()
            boundHost != currentHost
        } else if (prev == nextFingerprint) {
            false
        } else {
            lastObservedNetworkFingerprint = nextFingerprint
            true
        }
    }
    if (changed) {
        handleLocalNetworkChanged(allIps, gateway)
    }
    return changed
}

internal fun LanSyncServerController.handleLocalNetworkChanged(
    allIps: List<String> = findLocalLanIpAddresses(),
    gateway: String? = if (allIps.isEmpty()) null else findDefaultGatewayIpv4(),
) {
    if (!running.get() || closed.get()) return
    discoveryStartedAtMs.set(System.currentTimeMillis())
    val refreshedHost = allIps.firstOrNull()
    val hasReachableLanIp = !refreshedHost.isNullOrBlank() && allIps.isNotEmpty()
    val effectiveGateway = if (hasReachableLanIp) gateway else null
    boundHost = refreshedHost
    if (hasReachableLanIp) {
        pruneStaleDiscoveredPeersNow()
    } else {
        // 关闭 Wi-Fi 导致所有非蜂窝私网 IPv4 消失时，清空旧网段发现缓存，避免向 Dart 回送陈旧节点
        synchronized(discoveredPeersLock) {
            discoveredPeers.clear()
        }
    }

    val diag = LocalLanDiagnostics(
        host = refreshedHost,
        port = if (running.get()) boundPort else 0,
        serverRunning = running.get(),
        gateway = effectiveGateway,
        allLanIps = allIps,
        isLikelyEmulatorNat = LanSyncProtocolSpec.isLikelyEmulatorNat(allIps, effectiveGateway),
    )

    var shouldSendProbe = false
    synchronized(lifecycleLock) {
        if (!running.get() || closed.get()) return
        unregisterNsdServiceSafe()
        if (hasReachableLanIp) {
            if (advertiseNsdEnabled) {
                registerNsdServiceSafe(localPeerId, boundPort)
            }
            if (discovering.get()) {
                val prevNsd = nsdDiscoveryListener
                nsdDiscoveryListener = null
                if (prevNsd != null) {
                    runCatching { getNsdManagerOrNull()?.stopServiceDiscovery(prevNsd) }
                }
                startNsdDiscoveryLocked()
                // 切网或开/关热点重新获得可达 IPv4 时重建 UDP socket 以适配最新网络绑定，并触发一轮 UDP 刷新
                if (expectedSpaceIdHash.isNotEmpty()) {
                    stopUdpDiscoveryLocked()
                    if (startUdpDiscoveryLocked()) {
                        shouldSendProbe = true
                    }
                }
            }
        } else if (discovering.get()) {
            // 无可达 LAN IPv4 时停掉旧 UDP socket，待恢复 Wi-Fi / 开启热点时自动重建并立刻触发刷新
            stopUdpDiscoveryLocked()
        }
    }
    if (shouldSendProbe) {
        udpRefreshTriggerCount.incrementAndGet()
        executeIoSafely { sendUdpProbeBurstOnce() }
    }
    runCatching { onLocalNetworkChangedListener?.invoke(diag) }
}

internal fun LanSyncServerController.udpReceiveLoop(sock: DatagramSocket, myGen: Long) {
    val buf = ByteArray(LanSyncProtocolSpec.MAX_UDP_DISCOVERY_PACKET_BYTES)
    while (udpDiscoveryGen.get() == myGen && udpDiscoveryRunning.get() && running.get() && discovering.get() && !closed.get() && !sock.isClosed) {
        try {
            val datagram = DatagramPacket(buf, buf.size)
            sock.receive(datagram)
            if (udpDiscoveryGen.get() != myGen || !udpDiscoveryRunning.get() || !running.get() || !discovering.get() || closed.get()) {
                break
            }
            handleIncomingUdpDatagram(sock, datagram)
        } catch (_: SocketTimeoutException) {
            // 正常超时轮询退出条件
        } catch (_: IOException) {
            if (udpDiscoveryGen.get() != myGen || !udpDiscoveryRunning.get() || closed.get() || sock.isClosed) break
        } catch (_: Throwable) {
            if (udpDiscoveryGen.get() != myGen || !udpDiscoveryRunning.get() || closed.get() || sock.isClosed) break
        }
    }
}

internal fun LanSyncServerController.handleIncomingUdpDatagram(replySock: DatagramSocket, datagram: DatagramPacket) {
    val senderIp = datagram.address?.hostAddress?.substringBefore('%') ?: return
    if (!LanSyncProtocolSpec.isAllowedLanAddress(senderIp)) return
    val nowMs = System.currentTimeMillis()
    if (!allowUdpPacketFromIp(senderIp, nowMs)) return

    val discKey = copyLanDiscoveryKey()
    try {
        val isProbe: Boolean
        val remotePeerId: String
        val remoteWsPort: Int
        val packetAuthenticated: Boolean
        if (discKey != null && discKey.isNotEmpty()) {
            // R1-S-02: 持有 lanDiscoveryKey 时强制只接受并验签时间轮转认证包，拒收任何明文静态包
            val authPacket = LanSyncProtocolDiscovery.decodeEncryptedUdpDiscoveryPacket(
                datagram.data,
                datagram.length,
                discKey,
            ) ?: LanSyncProtocolSpec.decodeAuthenticatedUdpDiscoveryPacket(
                datagram.data,
                datagram.length,
            ) ?: return
            val offset = authenticatedClockOffsetMs
            val validNow = LanSyncProtocolSpec.verifyAuthenticatedUdpDiscoveryPacket(authPacket, discKey, nowMs)
            val validCalibrated = !validNow && offset != 0L &&
                LanSyncProtocolSpec.verifyAuthenticatedUdpDiscoveryPacket(authPacket, discKey, nowMs + offset)
            if (!validNow && !validCalibrated) {
                return
            }
            isProbe = authPacket.isProbe
            remotePeerId = authPacket.peerId
            remoteWsPort = authPacket.wsPort
            packetAuthenticated = true
        } else {
            val packet = LanSyncProtocolSpec.decodeUdpDiscoveryPacket(datagram.data, datagram.length) ?: return
            val expectedHash = expectedSpaceIdHash
            if (expectedHash.isEmpty() || !constantTimeAsciiEquals(packet.spaceIdHash, expectedHash)) {
                return
            }
            isProbe = packet.isProbe
            remotePeerId = packet.peerId
            remoteWsPort = packet.wsPort
            packetAuthenticated = false
        }

        if (remotePeerId == localPeerId) return
        if (remoteWsPort == boundPort && isSelfLocalAddress(senderIp)) return

        // R1-S-16: 严禁未认证 UDP 包覆盖已连接活跃伴侣 Peer 的端点地址，防范 udp:<peerId> 劫持
        if (!packetAuthenticated) {
            val connectedDifferentHost = sessions.values.any {
                it.isAlive() && it.peerId == remotePeerId && it.remoteHost != senderIp
            }
            if (connectedDifferentHost) return
        }

        val svcKey = "udp:$remotePeerId"
        val peer = DiscoveredPeer(
            serviceName = "${LanSyncProtocolSpec.SERVICE_NAME_PREFIX}$remotePeerId",
            host = senderIp,
            port = remoteWsPort,
            peerId = remotePeerId,
            discoveredAtMs = nowMs,
        )
        synchronized(discoveredPeersLock) {
            discoveredPeers[svcKey] = peer
        }
        runCatching { onPeerDiscoveredListener?.invoke(peer) }

        // 收到 PROBE 且未触及单源回复限频时向来源 IP:Port 单播 PONG（防 UDP 反射放大）
        if (isProbe && boundPort in 1024..65535 && allowUdpPongToIp(senderIp, nowMs)) {
            val effectiveNowMs = nowMs + authenticatedClockOffsetMs
            val pongBytes = if (discKey != null && discKey.isNotEmpty()) {
                runCatching {
                    LanSyncProtocolDiscovery.encodeEncryptedUdpDiscoveryPacket(
                        isProbe = false,
                        discoveryKey = discKey,
                        peerId = localPeerId,
                        wsPort = boundPort,
                        epochMinute = effectiveNowMs / LanSyncProtocolSpec.UDP_EPOCH_BUCKET_MS,
                    )
                }.getOrNull()
            } else {
                val expectedHash = expectedSpaceIdHash
                if (expectedHash.isNotEmpty()) {
                    runCatching {
                        LanSyncProtocolSpec.encodeUdpDiscoveryPacket(
                            isProbe = false,
                            spaceIdHash = expectedHash,
                            peerId = localPeerId,
                            wsPort = boundPort,
                        )
                    }.getOrNull()
                } else {
                    null
                }
            }
            if (pongBytes != null && !replySock.isClosed) {
                val replyPort = if (datagram.port in 1..65535) {
                    datagram.port
                } else {
                    LanSyncProtocolSpec.UDP_DISCOVERY_PORT
                }
                runCatching {
                    replySock.send(DatagramPacket(pongBytes, pongBytes.size, datagram.address, replyPort))
                }
            }
        }
    } finally {
        discKey?.let { Arrays.fill(it, 0.toByte()) }
    }
}

internal fun LanSyncServerController.udpBeaconLoop(sock: DatagramSocket, myGen: Long) {
    var lastObservedNonce = rescanNonce.get()
    while (udpDiscoveryGen.get() == myGen && udpDiscoveryRunning.get() && running.get() && discovering.get() && !closed.get() && !sock.isClosed) {
        try {
            pruneStaleDiscoveredPeersNow()
            sendUdpProbeBurstWithSocket(sock)

            // 3 秒无任何可达发现与活跃连接时，尝试向候选热点网关（真实 Wi-Fi 网关及推断 .1）:48720 直连兜底。
            triggerGatewayDirectFallbackInternal()

            val deadlineMs = System.currentTimeMillis() + UDP_BEACON_INTERVAL_MS
            while (System.currentTimeMillis() < deadlineMs) {
                if (udpDiscoveryGen.get() != myGen || !udpDiscoveryRunning.get() || !running.get() || !discovering.get() || closed.get() || sock.isClosed) {
                    return
                }
                val currentNonce = rescanNonce.get()
                if (currentNonce != lastObservedNonce) {
                    lastObservedNonce = currentNonce
                    break
                }
                try {
                    Thread.sleep(UDP_BEACON_SLEEP_SLICE_MS)
                } catch (_: InterruptedException) {
                    return
                }
            }
        } catch (_: Throwable) {
            if (udpDiscoveryGen.get() != myGen || !udpDiscoveryRunning.get() || closed.get() || sock.isClosed) break
        }
    }
}

internal fun LanSyncServerController.sendUdpProbeBurstOnce() {
    val sock = udpSocket ?: return
    if (!udpDiscoveryRunning.get() || !running.get() || !discovering.get() || closed.get() || sock.isClosed) {
        return
    }
    sendUdpProbeBurstWithSocket(sock)
}

internal fun LanSyncServerController.sendUdpProbeBurstWithSocket(sock: DatagramSocket) {
    val spaceHash = expectedSpaceIdHash
    val peerId = localPeerId
    val wsPort = boundPort
    if (spaceHash.isEmpty() || wsPort !in 1024..65535) return
    val discKey = copyLanDiscoveryKey()
    val effectiveNowMs = System.currentTimeMillis() + authenticatedClockOffsetMs
    val probeBytes = try {
        if (discKey != null && discKey.isNotEmpty()) {
            // Hide both the pairing space and the device identifier from passive LAN observers.
            runCatching {
                LanSyncProtocolDiscovery.encodeEncryptedUdpDiscoveryPacket(
                    isProbe = true,
                    discoveryKey = discKey,
                    peerId = peerId,
                    wsPort = wsPort,
                    epochMinute = effectiveNowMs / LanSyncProtocolSpec.UDP_EPOCH_BUCKET_MS,
                )
            }.getOrNull()
        } else {
            runCatching {
                LanSyncProtocolSpec.encodeUdpDiscoveryPacket(
                    isProbe = true,
                    spaceIdHash = spaceHash,
                    peerId = peerId,
                    wsPort = wsPort,
                )
            }.getOrNull()
        }
    } finally {
        discKey?.let { Arrays.fill(it, 0.toByte()) }
    } ?: return

    val targets = LinkedHashSet<InetAddress>()
    for (bcast in LanSyncServerController.findLocalBroadcastAddresses()) {
        targets.add(bcast)
    }
    for (gw in LanSyncServerController.findCandidateGatewayIpv4s(appContext)) {
        if (LanSyncProtocolSpec.isAllowedLanAddress(gw) && !isSelfLocalAddress(gw)) {
            runCatching { InetAddress.getByName(gw) }.getOrNull()?.let { targets.add(it) }
        }
    }

    for (target in targets) {
        if (!udpDiscoveryRunning.get() || closed.get() || sock.isClosed) break
        runCatching {
            sock.send(
                DatagramPacket(
                    probeBytes,
                    probeBytes.size,
                    target,
                    LanSyncProtocolSpec.UDP_DISCOVERY_PORT,
                ),
            )
        }
    }

    // P0-02 + P1-NET-02: 当本机存在独立热点/第二局域网口且同时连着上游 Wi-Fi 时，主 udpSocket 保持通配绑定，
    // 额外用短暂绑定到 Wi-Fi Network 的伴随 DatagramSocket 向 Wi-Fi 广播/网关探测并回收 PONG。
    val wifiNetInfo = LanSyncServerController.findWifiNetworkInfo(appContext)
    val hasIndependentLanIface = LanSyncServerController.hasIndependentNonWifiLanInterface(
        localCandidates = LanSyncServerController.collectLocalInterfaceIpv4Candidates(),
        wifiIfaceName = wifiNetInfo?.interfaceName,
        wifiSubnets = wifiNetInfo?.ipv4Subnets.orEmpty(),
    )
    if (hasIndependentLanIface && wifiNetInfo != null) {
        val wifiNet = wifiNetInfo.network
        runCatching {
            DatagramSocket(null).use { wifiSock ->
                wifiSock.reuseAddress = true
                wifiSock.broadcast = true
                wifiSock.soTimeout = 200
                wifiSock.bind(InetSocketAddress(0))
                if (LanSyncServerController.bindDatagramSocketToNetworkObject(wifiNet, wifiSock)) {
                    for (target in targets) {
                        if (!udpDiscoveryRunning.get() || closed.get()) break
                        runCatching {
                            wifiSock.send(
                                DatagramPacket(
                                    probeBytes,
                                    probeBytes.size,
                                    target,
                                    LanSyncProtocolSpec.UDP_DISCOVERY_PORT,
                                ),
                            )
                        }
                    }
                    val recvBuf = ByteArray(LanSyncProtocolSpec.MAX_UDP_DISCOVERY_PACKET_BYTES)
                    val recvPkt = DatagramPacket(recvBuf, recvBuf.size)
                    runCatching {
                        wifiSock.receive(recvPkt)
                        handleIncomingUdpDatagram(wifiSock, recvPkt)
                    }
                }
            }
        }
    }
}

internal fun LanSyncServerController.pruneStaleDiscoveredPeersNow(): Boolean {
    val nowMs = System.currentTimeMillis()
    val activeConnectedPeerIds = sessions.values
        .filter { it.isAlive() }
        .map { it.peerId }
        .toSet()
    val localCandidates = LanSyncServerController.collectLocalInterfaceIpv4Candidates()
    val gatewayCandidates = LanSyncServerController.findCandidateGatewayIpv4s(appContext)
    val removedKeys = synchronized(discoveredPeersLock) {
        val staleKeys = LanSyncServerController.pruneStaleOrUnreachablePeers(
            peers = discoveredPeers,
            activeConnectedPeerIds = activeConnectedPeerIds,
            localCandidates = localCandidates,
            gatewayCandidates = gatewayCandidates,
            nowMs = nowMs,
            ttlMs = DISCOVERED_PEER_TTL_MS,
        )
        for (k in staleKeys) {
            discoveredPeers.remove(k)
        }
        staleKeys
    }
    return removedKeys.isNotEmpty()
}

internal fun LanSyncServerController.buildNetworkFingerprint(allIps: List<String>, gateway: String?): String {
    val ips = allIps.joinToString(",")
    val gw = if (allIps.isEmpty()) "" else gateway.orEmpty()
    return "$ips|$gw"
}


/**
 * 通过运行时反射注册 `ConnectivityManager.OnNetworkActiveListener`（零编译期依赖，兼容纯 JVM 单测），
 * 切网/连上热点时立即检测快照变化并触发重扫；[stopDiscoveryLocked] 与 [stopInternal] 必注销防泄漏。
 */
internal fun LanSyncServerController.registerNetworkChangeMonitorSafe() {
    if (networkActiveListenerProxy != null) return
    runCatching {
        val cm = appContext.getSystemService("connectivity") ?: return
        val listenerClass = Class.forName("android.net.ConnectivityManager\$OnNetworkActiveListener")
        val addMethod = cm.javaClass.getMethod("addDefaultNetworkActiveListener", listenerClass)
        val proxy = Proxy.newProxyInstance(
            listenerClass.classLoader,
            arrayOf(listenerClass),
        ) { _, method, _ ->
            if (method.name == "onNetworkActive" && running.get() && !closed.get()) {
                executeIoSafely {
                    if (!pollLocalNetworkChangeNow() && discovering.get()) {
                        triggerRescan()
                    }
                }
            }
            null
        }
        addMethod.invoke(cm, proxy)
        networkActiveListenerProxy = proxy
    }
}

internal fun LanSyncServerController.unregisterNetworkChangeMonitorSafe() {
    val proxy = networkActiveListenerProxy ?: return
    networkActiveListenerProxy = null
    runCatching {
        val cm = appContext.getSystemService("connectivity") ?: return
        val listenerClass = Class.forName("android.net.ConnectivityManager\$OnNetworkActiveListener")
        val removeMethod = cm.javaClass.getMethod("removeDefaultNetworkActiveListener", listenerClass)
        removeMethod.invoke(cm, proxy)
    }
}
