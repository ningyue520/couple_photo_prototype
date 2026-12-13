package com.withyou.couple_photo_prototype

import android.content.Context
import android.net.Network
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.FilterInputStream
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

internal class LanDeviceMigration(private val context: Context) : MigrationChannels {
    private companion object {
        const val PREFIX = "wym1"
        const val INVITE_TIMEOUT_MS = 120_000
        const val CONNECT_TIMEOUT_MS = 4_000
        const val TRANSFER_TIMEOUT_MS = 45_000
        val random = SecureRandom()
    }

    internal data class Invitation(val host: String, val port: Int, val secret: String) {
        fun encode(): String = "$PREFIX:$host:$port:$secret"

        companion object {
            fun decode(value: String): Invitation {
                require(value.length < 128)
                val parts = value.split(':')
                require(parts.size == 4 && parts[0] == PREFIX)
                val host = parts[1]
                val port = parts[2].toIntOrNull()
                require(isMigrationPrivateAddress(host) && port != null && port in 1024..65535)
                require(parts[3].length == 64 && parts[3].all { it in "0123456789abcdef" })
                return Invitation(host, port, parts[3])
            }
        }
    }

    override fun elapsedRealtime(): Long = android.os.SystemClock.elapsedRealtime()

    override fun listen(): MigrationChannels.Offer {
        val (server, invitation) = openListener()
        return MigrationChannels.Offer(server, invitation.encode()) { onSocket, writeArchive ->
            send(server, invitation, onSocket, writeArchive)
        }
    }

    private fun openListener(): Pair<ServerSocket, Invitation> {
        val wifiAddress = LanSyncNetworkHelpers.findWifiNetworkInfo(context)
            ?.ipv4Subnets?.firstOrNull { isMigrationPrivateAddress(it.first) }?.first
        val host = wifiAddress ?: LanSyncNetworkHelpers.findLocalLanIpAddresses().firstOrNull {
            isMigrationPrivateAddress(it) && LanSyncNetworkHelpers.isHostInLocalHotspotSubnet(it)
        } ?: throw BackupArchiveEngine.BackupException("migration_no_wifi", "No Wi-Fi or hotspot address")
        val server = ServerSocket()
        try {
            server.bind(InetSocketAddress(InetAddress.getByName(host), 0))
            val token = ByteArray(32).apply(random::nextBytes).joinToString("") { "%02x".format(it) }
            return server to Invitation(host, server.localPort, token)
        } catch (error: Exception) {
            server.close()
            throw error
        }
    }

    private fun send(
        server: ServerSocket,
        invitation: Invitation,
        onSocket: (Socket) -> Unit,
        writeArchive: (OutputStream, String) -> Unit,
    ) {
        val deadline = System.nanoTime() + INVITE_TIMEOUT_MS * 1_000_000L
        while (true) {
            val remainingMs = (deadline - System.nanoTime()) / 1_000_000L
            if (remainingMs <= 0) throw SocketTimeoutException("Migration invitation expired")
            server.soTimeout = remainingMs.toInt()
            server.accept().use { socket ->
                onSocket(socket)
                val remote = socket.inetAddress.hostAddress.orEmpty()
                if (!isMigrationPrivateAddress(remote) ||
                    (LanSyncNetworkHelpers.findWifiNetworkInfo(context, remote)?.matchesTargetSubnet != true &&
                        !LanSyncNetworkHelpers.isHostInLocalHotspotSubnet(remote))) return@use
                socket.soTimeout = CONNECT_TIMEOUT_MS
                val input = DataInputStream(socket.getInputStream())
                val output = DataOutputStream(socket.getOutputStream())
                val challenge = ByteArray(32).apply(random::nextBytes)
                val nonce = ByteArray(32)
                val receivedProof = ByteArray(32)
                try {
                    output.write(challenge)
                    input.readFully(nonce)
                    input.readFully(receivedProof)
                } catch (_: java.io.IOException) {
                    return@use
                }
                if (!MessageDigest.isEqual(proof(invitation, "receive", challenge, nonce), receivedProof)) return@use

                // Claim the invitation before reading any private files.
                server.close()
                socket.soTimeout = TRANSFER_TIMEOUT_MS
                writeArchive(output, passphrase(invitation, challenge, nonce))
                socket.shutdownOutput()
                input.readFully(receivedProof)
                if (!MessageDigest.isEqual(proof(invitation, "committed", challenge, nonce), receivedProof)) {
                    throw java.io.IOException("Migration was not confirmed by the receiver")
                }
                return
            }
        }
    }

    override fun receive(
        invitation: String,
        onSocket: (Socket) -> Unit,
        install: (InputStream, String) -> Unit,
    ) {
        val parsed = try {
            Invitation.decode(invitation)
        } catch (_: IllegalArgumentException) {
            throw BackupArchiveEngine.BackupException("migration_invalid_code", "Invalid migration invitation")
        }
        receiveArchive(parsed, onSocket, install)
    }

    private fun receiveArchive(
        invitation: Invitation,
        onSocket: (Socket) -> Unit,
        installArchive: (InputStream, String) -> Unit,
    ) {
        val wifi = LanSyncNetworkHelpers.findWifiNetworkInfo(context, invitation.host)
            ?.takeIf { it.matchesTargetSubnet }?.network as? Network
        val hotspot = LanSyncNetworkHelpers.isHostInLocalHotspotSubnet(invitation.host)
        if (wifi == null && !hotspot) {
            throw BackupArchiveEngine.BackupException("migration_no_wifi", "Peer is outside the local Wi-Fi or hotspot")
        }
        Socket().use { socket ->
            onSocket(socket)
            wifi?.bindSocket(socket)
            socket.connect(InetSocketAddress(InetAddress.getByName(invitation.host), invitation.port), CONNECT_TIMEOUT_MS)
            socket.soTimeout = TRANSFER_TIMEOUT_MS
            val input = DataInputStream(socket.getInputStream())
            val output = DataOutputStream(socket.getOutputStream())
            val challenge = ByteArray(32).also(input::readFully)
            val nonce = ByteArray(32).apply(random::nextBytes)
            output.write(nonce)
            output.write(proof(invitation, "receive", challenge, nonce))
            val archive = object : FilterInputStream(input) {
                override fun close() = Unit // Keep the reverse direction open for the commit receipt.
            }
            installArchive(archive, passphrase(invitation, challenge, nonce))
            runCatching { output.write(proof(invitation, "committed", challenge, nonce)) }
        }
    }

    private fun passphrase(invitation: Invitation, challenge: ByteArray, nonce: ByteArray): String =
        proof(invitation, "archive", challenge, nonce).joinToString("") { "%02x".format(it) }

    private fun proof(invitation: Invitation, role: String, challenge: ByteArray, nonce: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(invitation.secret.toByteArray(Charsets.US_ASCII), "HmacSHA256"))
        mac.update("$PREFIX/$role".toByteArray(Charsets.US_ASCII))
        mac.update(challenge)
        return mac.doFinal(nonce)
    }
}

private fun isMigrationPrivateAddress(host: String): Boolean {
    val parts = host.split('.')
    if (parts.size != 4) return false
    val octets = parts.map { octet ->
        val numeric = octet.toIntOrNull() ?: return false
        if (numeric !in 0..255 || numeric.toString() != octet) return false
        numeric
    }
    return octets[0] == 10 || (octets[0] == 172 && octets[1] in 16..31) ||
        (octets[0] == 192 && octets[1] == 168)
}
