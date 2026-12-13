package com.withyou.couple_photo_prototype

import android.content.Context
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.Socket
import java.io.File
import java.net.Inet4Address
import java.net.NetworkInterface
import java.nio.charset.StandardCharsets
import java.util.Locale
import com.withyou.couple_photo_prototype.LanSyncServerController.DiscoveredPeer
import com.withyou.couple_photo_prototype.LanSyncServerController.LocalLanDiagnostics
import com.withyou.couple_photo_prototype.LanSyncServerController.LanInterfaceKind
import com.withyou.couple_photo_prototype.LanSyncServerController.InterfaceIpv4Candidate
import com.withyou.couple_photo_prototype.LanSyncServerController.WifiNetworkInfo
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.DISCOVERED_PEER_TTL_MS
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.TRANSPORT_CELLULAR
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.TRANSPORT_WIFI
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.TRANSPORT_VPN
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.VPN_OR_CELLULAR_IFACE_PREFIXES
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.HOTSPOT_IFACE_PREFIXES
import com.withyou.couple_photo_prototype.LanSyncServerController.Companion.PREFERRED_LAN_IFACE_PREFIXES

internal object LanSyncNetworkHelpers {
    internal fun classifyInterfaceName(ifaceName: String?): LanInterfaceKind {
        val lower = ifaceName?.trim()?.lowercase(Locale.ROOT).orEmpty()
        if (lower.isEmpty()) return LanInterfaceKind.OTHER
        if (VPN_OR_CELLULAR_IFACE_PREFIXES.any { lower.startsWith(it) }) {
            return LanInterfaceKind.VPN_OR_CELLULAR
        }
        if (HOTSPOT_IFACE_PREFIXES.any { lower.startsWith(it) }) {
            return LanInterfaceKind.HOTSPOT
        }
        if (PREFERRED_LAN_IFACE_PREFIXES.any { lower.startsWith(it) }) {
            return LanInterfaceKind.PREFERRED_LAN
        }
        return LanInterfaceKind.OTHER
    }

    internal fun orderLocalLanIpCandidates(candidates: List<InterfaceIpv4Candidate>): List<String> {
        val hotspotPrivate = LinkedHashSet<String>()
        val wifiOrEthPrivate = LinkedHashSet<String>()
        val fallbackPrivate = LinkedHashSet<String>()
        val fallbackLinkLocal = LinkedHashSet<String>()
        for (entry in candidates) {
            if (entry.isPointToPoint) continue
            val ip = entry.ipv4.trim()
            if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
            val kind = classifyInterfaceName(entry.ifaceName)
            if (kind == LanInterfaceKind.VPN_OR_CELLULAR) continue
            // B-07: 非明确 Wi-Fi / 热点网卡上的 /30~/32 点对点子网掩码（典型代理 TUN 虚拟网段如 172.19.0.1/30、10.0.0.2/32）一票否决
            if (kind == LanInterfaceKind.OTHER && entry.prefixLength in 30..32) continue
            when {
                ip.startsWith("169.254.") -> fallbackLinkLocal.add(ip)
                kind == LanInterfaceKind.HOTSPOT -> hotspotPrivate.add(ip)
                kind == LanInterfaceKind.PREFERRED_LAN -> wifiOrEthPrivate.add(ip)
                else -> fallbackPrivate.add(ip)
            }
        }
        val ordered = ArrayList<String>(
            hotspotPrivate.size + wifiOrEthPrivate.size + fallbackPrivate.size + fallbackLinkLocal.size,
        )
        ordered.addAll(hotspotPrivate)
        for (ip in wifiOrEthPrivate) {
            if (!ordered.contains(ip)) ordered.add(ip)
        }
        for (ip in fallbackPrivate) {
            if (!ordered.contains(ip)) ordered.add(ip)
        }
        for (ip in fallbackLinkLocal) {
            if (!ordered.contains(ip)) ordered.add(ip)
        }
        return ordered
    }

    internal fun ipv4ToIntOrNull(ipv4: String?): Int? {
        val clean = ipv4?.trim().orEmpty()
        val parts = clean.split('.')
        if (parts.size != 4) return null
        var result = 0
        for (part in parts) {
            if (part.isEmpty() || part.length > 3) return null
            val octet = part.toIntOrNull() ?: return null
            if (octet !in 0..255) return null
            result = (result shl 8) or octet
        }
        return result
    }


    private fun intToIpv4BigEndian(value: Int): String {
        val b0 = (value ushr 24) and 0xFF
        val b1 = (value ushr 16) and 0xFF
        val b2 = (value ushr 8) and 0xFF
        val b3 = value and 0xFF
        return "$b0.$b1.$b2.$b3"
    }

    internal fun computeDirectedBroadcastIpv4(ipv4: String, prefixLength: Int): String? {
        if (prefixLength !in 8..30) return null
        val ipInt = ipv4ToIntOrNull(ipv4) ?: return null
        val mask = (-1) shl (32 - prefixLength)
        val bcastInt = ipInt or mask.inv()
        return intToIpv4BigEndian(bcastInt)
    }

    internal fun isIpv4InSubnet(targetIpv4: String, localIpv4: String, prefixLength: Int = 24): Boolean {
        val targetInt = ipv4ToIntOrNull(targetIpv4) ?: return false
        val localInt = ipv4ToIntOrNull(localIpv4) ?: return false
        val safePrefix = if (prefixLength in 8..30) prefixLength else 24
        val mask = (-1) shl (32 - safePrefix)
        return (targetInt and mask) == (localInt and mask)
    }

    internal fun inferHotspotGatewayCandidates(candidates: List<InterfaceIpv4Candidate>): List<String> {
        val localIps = candidates.map { it.ipv4.trim() }.toSet()
        val out = LinkedHashSet<String>()
        for (entry in candidates) {
            val ip = entry.ipv4.trim()
            if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
            if (ip.startsWith("169.254.") || ip.startsWith("10.0.2.")) continue
            val kind = classifyInterfaceName(entry.ifaceName)
            if (kind == LanInterfaceKind.VPN_OR_CELLULAR || kind == LanInterfaceKind.HOTSPOT) continue
            val parts = ip.split('.')
            if (parts.size != 4) continue
            if (parts[3] == "1") continue
            val inferred = "${parts[0]}.${parts[1]}.${parts[2]}.1"
            if (inferred !in localIps && LanSyncProtocolSpec.isAllowedLanAddress(inferred)) {
                out.add(inferred)
            }
        }
        return ArrayList(out)
    }

    internal fun selectPreferredWifiGateway(

        wifiNetworkGateways: List<Pair<String?, String>>,

        dhcpGateway: String?,

        procRouteGateway: String?,

        localCandidates: List<InterfaceIpv4Candidate>,
): String? {
        val localIps = localCandidates.map { it.ipv4.trim() }.toSet()
        for ((ifaceName, rawGw) in wifiNetworkGateways) {
            if (classifyInterfaceName(ifaceName) == LanInterfaceKind.VPN_OR_CELLULAR) continue
            val gw = rawGw.trim()
            if (gw.isNotEmpty() && gw !in localIps && LanSyncProtocolSpec.isAllowedLanAddress(gw)) {
                return gw
            }
        }
        val cleanDhcp = dhcpGateway?.trim().orEmpty()
        if (cleanDhcp.isNotEmpty() && cleanDhcp !in localIps && LanSyncProtocolSpec.isAllowedLanAddress(cleanDhcp)) {
            return cleanDhcp
        }
        val cleanProc = procRouteGateway?.trim().orEmpty()
        if (cleanProc.isNotEmpty() && cleanProc !in localIps && LanSyncProtocolSpec.isAllowedLanAddress(cleanProc)) {
            return cleanProc
        }
        return inferHotspotGatewayCandidates(localCandidates).firstOrNull()
    }

    internal fun isPeerReachableFromLocalCandidates(
        peerHost: String,
        localCandidates: List<InterfaceIpv4Candidate>,
        gatewayCandidates: List<String> = emptyList(),
    ): Boolean {
        val cleanHost = peerHost.trim()
        if (cleanHost.isEmpty()) return false
        if (ipv4ToIntOrNull(cleanHost) == null) return true // IPv6 Link-Local/ULA 暂不做 IPv4 子网过滤
        val validLocals = localCandidates.filter {
            classifyInterfaceName(it.ifaceName) != LanInterfaceKind.VPN_OR_CELLULAR &&
                LanSyncProtocolSpec.isAllowedLanAddress(it.ipv4)
        }
        if (validLocals.isEmpty()) return false
        if (gatewayCandidates.any { it.equals(cleanHost, ignoreCase = true) }) return true
        return validLocals.any { local ->
            isIpv4InSubnet(cleanHost, local.ipv4, local.prefixLength)
        }
    }

    internal fun pruneStaleOrUnreachablePeers(
        peers: Map<String, DiscoveredPeer>,
        activeConnectedPeerIds: Set<String>,
        localCandidates: List<InterfaceIpv4Candidate>,
        gatewayCandidates: List<String>,
        nowMs: Long,
        ttlMs: Long = DISCOVERED_PEER_TTL_MS,
    ): List<String> {
        val staleKeys = ArrayList<String>()
        for ((key, peer) in peers) {
            if (peer.peerId in activeConnectedPeerIds) continue
            val expired = ttlMs > 0L && (nowMs - peer.discoveredAtMs) > ttlMs
            val unreachable = localCandidates.isNotEmpty() &&
                !isPeerReachableFromLocalCandidates(peer.host, localCandidates, gatewayCandidates)
            if (expired || unreachable) {
                staleKeys.add(key)
            }
        }
        return staleKeys
    }

    internal fun collectLocalInterfaceIpv4Candidates(): List<InterfaceIpv4Candidate> {
        return try {
            val out = ArrayList<InterfaceIpv4Candidate>()
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return emptyList()
            while (interfaces.hasMoreElements()) {
                val iface = interfaces.nextElement()
                val isPtp = runCatching { iface.isPointToPoint }.getOrDefault(false)
                if (!iface.isUp || iface.isLoopback || iface.isVirtual || isPtp) continue
                val ifaceName = iface.name?.lowercase(Locale.ROOT).orEmpty()
                if (classifyInterfaceName(ifaceName) == LanInterfaceKind.VPN_OR_CELLULAR) continue
                for (ifAddr in iface.interfaceAddresses) {
                    val addr = ifAddr.address
                    if (addr !is Inet4Address || addr.isLoopbackAddress) continue
                    val ip = addr.hostAddress ?: continue
                    if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
                    out.add(
                        InterfaceIpv4Candidate(
                            ifaceName = ifaceName,
                            ipv4 = ip,
                            prefixLength = ifAddr.networkPrefixLength.toInt(),
                            isPointToPoint = isPtp,
                        ),
                    )
                }
            }
            out
        } catch (_: Throwable) {
            emptyList()
        }
    }

    internal fun hasIndependentNonWifiLanInterface(

        localCandidates: List<InterfaceIpv4Candidate>,

        wifiIfaceName: String?,

        wifiSubnets: List<Pair<String, Int>>,
): Boolean {
        val cleanWifiIface = wifiIfaceName?.trim()?.lowercase(Locale.ROOT).orEmpty()
        for (entry in localCandidates) {
            val ip = entry.ipv4.trim()
            if (!LanSyncProtocolSpec.isAllowedLanAddress(ip) || ip.startsWith("169.254.")) continue
            val kind = classifyInterfaceName(entry.ifaceName)
            if (kind == LanInterfaceKind.VPN_OR_CELLULAR) continue
            val entryIface = entry.ifaceName.trim().lowercase(Locale.ROOT)
            // P2-R3-02: 先排除上游 STA Wi-Fi 自身网卡，防双天线 ROM 将上游 STA 命名为 wlan1/swlan0 时误判为独立热点
            if (cleanWifiIface.isNotEmpty() && entryIface == cleanWifiIface) continue
            if (kind == LanInterfaceKind.HOTSPOT) return true
            val differentIface = cleanWifiIface.isNotEmpty() && entryIface.isNotEmpty() && entryIface != cleanWifiIface
            val outsideWifiSubnets = wifiSubnets.isNotEmpty() &&
                wifiSubnets.none { (subIp, subPrefix) -> isIpv4InSubnet(ip, subIp, subPrefix) }
            if (outsideWifiSubnets && (differentIface || cleanWifiIface.isEmpty())) {
                return true
            }
        }
        return false
    }

    internal fun shouldBindTcpSocketToWifiNetwork(

        targetHost: String,

        wifiSubnets: List<Pair<String, Int>>,

        wifiGatewayIpv4: String?,

        inLocalHotspotSubnet: Boolean,
): Boolean {
        if (inLocalHotspotSubnet) return false
        val cleanTarget = targetHost.trim()
        if (cleanTarget.isEmpty()) return false
        if (wifiSubnets.isEmpty()) return true
        if (wifiSubnets.any { (subIp, subPrefix) -> isIpv4InSubnet(cleanTarget, subIp, subPrefix) }) {
            return true
        }
        if (!wifiGatewayIpv4.isNullOrBlank() && wifiGatewayIpv4.trim().equals(cleanTarget, ignoreCase = true)) {
            return true
        }
        return false
    }


    internal fun isHostInLocalHotspotSubnet(targetHost: String): Boolean {
        if (ipv4ToIntOrNull(targetHost) == null) return false
        val hotspotEntries = collectLocalInterfaceIpv4Candidates().filter {
            classifyInterfaceName(it.ifaceName) == LanInterfaceKind.HOTSPOT
        }
        return hotspotEntries.any { isIpv4InSubnet(targetHost, it.ipv4, it.prefixLength) }
    }

    internal fun findWifiNetwork(context: Context?, targetHost: String? = null): Any? =
        findWifiNetworkInfo(context, targetHost)?.network

    internal fun findWifiNetworkInfo(context: Context?, targetHost: String? = null): WifiNetworkInfo? {
        if (context == null) return null
        return runCatching {
            val cm = context.applicationContext.getSystemService("connectivity") ?: return@runCatching null
            val allNets = cm.javaClass.getMethod("getAllNetworks").invoke(cm) as? Array<*>
                ?: return@runCatching null
            val netClass = Class.forName("android.net.Network")
            val getCapsMethod = cm.javaClass.getMethod("getNetworkCapabilities", netClass)
            val getLpMethod = cm.javaClass.getMethod("getLinkProperties", netClass)

            var fallbackCandidate: WifiNetworkInfo? = null
            for (net in allNets) {
                if (net == null) continue
                val caps = runCatching { getCapsMethod.invoke(cm, net) }.getOrNull() ?: continue
                val hasTransport = caps.javaClass.getMethod("hasTransport", Int::class.javaPrimitiveType)
                val isWifi = (hasTransport.invoke(caps, TRANSPORT_WIFI) as? Boolean) == true
                val isCellular = (hasTransport.invoke(caps, TRANSPORT_CELLULAR) as? Boolean) == true
                val isVpn = (hasTransport.invoke(caps, TRANSPORT_VPN) as? Boolean) == true
                if (!isWifi || isCellular || isVpn) continue

                val lp = runCatching { getLpMethod.invoke(cm, net) }.getOrNull()
                val ifaceName = lp?.let {
                    runCatching { it.javaClass.getMethod("getInterfaceName").invoke(it) as? String }.getOrNull()
                }
                if (classifyInterfaceName(ifaceName) == LanInterfaceKind.VPN_OR_CELLULAR) continue

                val subnets = ArrayList<Pair<String, Int>>()
                if (lp != null) {
                    val linkAddrs = runCatching {
                        lp.javaClass.getMethod("getLinkAddresses").invoke(lp) as? Iterable<*>
                    }.getOrNull()
                    if (linkAddrs != null) {
                        for (la in linkAddrs) {
                            if (la == null) continue
                            val addr = runCatching {
                                la.javaClass.getMethod("getAddress").invoke(la) as? Inet4Address
                            }.getOrNull() ?: continue
                            val ip = addr.hostAddress?.trim().orEmpty()
                            if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
                            val prefix = runCatching {
                                (la.javaClass.getMethod("getPrefixLength").invoke(la) as? Int) ?: 24
                            }.getOrDefault(24)
                            subnets.add(ip to prefix)
                        }
                    }
                }

                val gatewayIp = lp?.let { extractGatewayFromLinkProperties(it) }
                val matchesTarget = !targetHost.isNullOrBlank() &&
                    subnets.any { (ip, prefix) -> isIpv4InSubnet(targetHost, ip, prefix) }
                val info = WifiNetworkInfo(
                    network = net,
                    interfaceName = ifaceName,
                    ipv4Subnets = subnets,
                    gatewayIpv4 = gatewayIp,
                    matchesTargetSubnet = matchesTarget,
                )
                if (matchesTarget) return@runCatching info
                if (fallbackCandidate == null || (fallbackCandidate.ipv4Subnets.isEmpty() && subnets.isNotEmpty())) {
                    fallbackCandidate = info
                }
            }
            fallbackCandidate
        }.getOrNull()
    }


    private fun extractGatewayFromLinkProperties(lp: Any): String? {
        return runCatching {
            val routes = lp.javaClass.getMethod("getRoutes").invoke(lp) as? Iterable<*>
                ?: return@runCatching null
            var fallbackNonDefaultGateway: String? = null
            for (route in routes) {
                if (route == null) continue
                val gwAddr = runCatching {
                    route.javaClass.getMethod("getGateway").invoke(route) as? Inet4Address
                }.getOrNull() ?: continue
                val host = gwAddr.hostAddress?.trim().orEmpty()
                if (host == "0.0.0.0" || !LanSyncProtocolSpec.isAllowedLanAddress(host)) continue
                val isDefault = (runCatching {
                    route.javaClass.getMethod("isDefaultRoute").invoke(route) as? Boolean
                }.getOrNull()) == true
                if (isDefault) return@runCatching host
                if (fallbackNonDefaultGateway == null) {
                    fallbackNonDefaultGateway = host
                }
            }
            fallbackNonDefaultGateway
        }.getOrNull()
    }


    private fun collectWifiNetworkGatewaysFromConnectivityManager(context: Context): List<Pair<String?, String>> {
        val out = ArrayList<Pair<String?, String>>()
        runCatching {
            val cm = context.applicationContext.getSystemService("connectivity") ?: return@runCatching
            val allNets = cm.javaClass.getMethod("getAllNetworks").invoke(cm) as? Array<*>
                ?: return@runCatching
            val netClass = Class.forName("android.net.Network")
            val getCapsMethod = cm.javaClass.getMethod("getNetworkCapabilities", netClass)
            val getLpMethod = cm.javaClass.getMethod("getLinkProperties", netClass)
            for (net in allNets) {
                if (net == null) continue
                val caps = runCatching { getCapsMethod.invoke(cm, net) }.getOrNull() ?: continue
                val hasTransport = caps.javaClass.getMethod("hasTransport", Int::class.javaPrimitiveType)
                val isWifi = (hasTransport.invoke(caps, TRANSPORT_WIFI) as? Boolean) == true
                val isCellular = (hasTransport.invoke(caps, TRANSPORT_CELLULAR) as? Boolean) == true
                val isVpn = (hasTransport.invoke(caps, TRANSPORT_VPN) as? Boolean) == true
                if (!isWifi || isCellular || isVpn) continue
                val lp = runCatching { getLpMethod.invoke(cm, net) }.getOrNull() ?: continue
                val ifaceName = runCatching {
                    lp.javaClass.getMethod("getInterfaceName").invoke(lp) as? String
                }.getOrNull()
                if (classifyInterfaceName(ifaceName) == LanInterfaceKind.VPN_OR_CELLULAR) continue
                val gw = extractGatewayFromLinkProperties(lp)
                if (!gw.isNullOrEmpty()) {
                    out.add(ifaceName to gw)
                }
            }
        }
        return out
    }

    internal fun bindSocketToNetworkObject(network: Any, socket: Socket): Boolean = runCatching {
        network.javaClass.getMethod("bindSocket", Socket::class.java).invoke(network, socket)
        true
    }.getOrDefault(false)

    internal fun bindDatagramSocketToNetworkObject(network: Any, socket: DatagramSocket): Boolean = runCatching {
        network.javaClass.getMethod("bindSocket", DatagramSocket::class.java).invoke(network, socket)
        true
    }.getOrDefault(false)

    internal fun findLocalLanIpAddress(): String? = findLocalLanIpAddresses().firstOrNull()

    internal fun findLocalLanIpAddresses(): List<String> =
        orderLocalLanIpCandidates(collectLocalInterfaceIpv4Candidates())

    internal fun findLocalBroadcastAddresses(): List<InetAddress> {
        val out = LinkedHashSet<InetAddress>()
        runCatching {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return@runCatching
            while (interfaces.hasMoreElements()) {
                val iface = interfaces.nextElement()
                val isPtp = runCatching { iface.isPointToPoint }.getOrDefault(false)
                if (!iface.isUp || iface.isLoopback || iface.isVirtual || isPtp) continue
                val ifaceName = iface.name?.lowercase(Locale.ROOT).orEmpty()
                if (classifyInterfaceName(ifaceName) == LanInterfaceKind.VPN_OR_CELLULAR) continue
                for (ifAddr in iface.interfaceAddresses) {
                    val addr = ifAddr.address
                    if (addr !is Inet4Address || addr.isLoopbackAddress) continue
                    val ip = addr.hostAddress ?: continue
                    if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
                    val bcast = ifAddr.broadcast
                    if (bcast is Inet4Address && !bcast.isLoopbackAddress && bcast.hostAddress != "0.0.0.0") {
                        out.add(bcast)
                    } else {
                        val prefixLen = ifAddr.networkPrefixLength.toInt()
                        val computed = computeDirectedBroadcastIpv4(ip, prefixLen)
                            ?: if (ip.startsWith("192.168.")) computeDirectedBroadcastIpv4(ip, 24) else null
                        if (computed != null) {
                            runCatching { InetAddress.getByName(computed) }.getOrNull()?.let { out.add(it) }
                        }
                    }
                }
            }
        }
        runCatching { InetAddress.getByName("255.255.255.255") }.getOrNull()?.let { out.add(it) }
        return ArrayList(out)
    }

    internal fun findDefaultGatewayIpv4(context: Context?): String? {
        val localCandidates = collectLocalInterfaceIpv4Candidates()
        if (orderLocalLanIpCandidates(localCandidates).isEmpty()) {
            return null
        }
        val wifiGateways = if (context != null) {
            collectWifiNetworkGatewaysFromConnectivityManager(context)
        } else {
            emptyList()
        }
        val dhcpGateway = if (context != null) {
            runCatching {
                val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE)
                    ?: return@runCatching null
                val dhcpInfo = wifi.javaClass.getMethod("getDhcpInfo").invoke(wifi) ?: return@runCatching null
                val gwInt = (dhcpInfo.javaClass.getField("gateway").get(dhcpInfo) as? Int) ?: 0
                if (gwInt == 0) return@runCatching null
                val ip = intToIpv4LittleEndian(gwInt)
                if (LanSyncProtocolSpec.isAllowedLanAddress(ip)) ip else null
            }.getOrNull()
        } else {
            null
        }
        val procGateway = readDefaultGatewayFromProcRoute()
        return selectPreferredWifiGateway(
            wifiNetworkGateways = wifiGateways,
            dhcpGateway = dhcpGateway,
            procRouteGateway = procGateway,
            localCandidates = localCandidates,
        )
    }

    internal fun findCandidateGatewayIpv4s(context: Context?): List<String> {
        val out = LinkedHashSet<String>()
        val primary = findDefaultGatewayIpv4(context)
        if (!primary.isNullOrEmpty() && LanSyncProtocolSpec.isAllowedLanAddress(primary)) {
            out.add(primary)
        }
        val localCandidates = collectLocalInterfaceIpv4Candidates()
        for (inferred in inferHotspotGatewayCandidates(localCandidates)) {
            out.add(inferred)
        }
        return ArrayList(out)
    }

    internal fun collectLocalLanDiagnostics(context: Context?): LocalLanDiagnostics {
        val allIps = findLocalLanIpAddresses()
        val gw = if (allIps.isEmpty()) null else findDefaultGatewayIpv4(context)
        return LocalLanDiagnostics(
            host = allIps.firstOrNull(),
            port = 0,
            serverRunning = false,
            gateway = gw,
            allLanIps = allIps,
            isLikelyEmulatorNat = LanSyncProtocolSpec.isLikelyEmulatorNat(allIps, gw),
        )
    }


    private fun intToIpv4LittleEndian(value: Int): String {
        val b0 = value and 0xFF
        val b1 = (value ushr 8) and 0xFF
        val b2 = (value ushr 16) and 0xFF
        val b3 = (value ushr 24) and 0xFF
        return "$b0.$b1.$b2.$b3"
    }


    private fun readDefaultGatewayFromProcRoute(): String? {
        return runCatching {
            val file = File("/proc/net/route")
            if (!file.isFile || !file.canRead()) return@runCatching null
            val lines = file.readLines(StandardCharsets.US_ASCII)
            var fallbackOtherGateway: String? = null
            for (i in 1 until lines.size) {
                val cols = lines[i].trim().split(Regex("""\s+"""))
                if (cols.size < 4) continue
                val ifaceName = cols[0].lowercase(Locale.ROOT)
                val kind = classifyInterfaceName(ifaceName)
                if (kind == LanInterfaceKind.VPN_OR_CELLULAR) continue
                val destHex = cols[1]
                val gwHex = cols[2]
                if (destHex != "00000000" || gwHex == "00000000" || gwHex.length != 8) continue
                val gwLong = gwHex.toLongOrNull(16) ?: continue
                val ip = intToIpv4LittleEndian(gwLong.toInt())
                if (!LanSyncProtocolSpec.isAllowedLanAddress(ip)) continue
                if (kind == LanInterfaceKind.PREFERRED_LAN || kind == LanInterfaceKind.HOTSPOT) {
                    return@runCatching ip
                }
                if (fallbackOtherGateway == null) {
                    fallbackOtherGateway = ip
                }
            }
            fallbackOtherGateway
        }.getOrNull()
    }
}
