package com.withyou.couple_photo_prototype

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class M4NativeGateTest {
    @Test
    fun searchFacetsIntersectAndBindCitySeparately() {
        val city = "杭州_%'"
        val (condition, values) = SearchIndexTokenizer.buildFacetWhereClause(
            SearchIndexTokenizer.SearchFacetFilter(hasWhisper = true, hasVoice = true, isMotion = true, city = city),
        )
        assertTrue(condition.contains("p.has_whisper = 1 AND p.has_voice = 1 AND p.is_motion = 1"))
        assertFalse(condition.contains(city))
        assertEquals(listOf(city, "%杭州\\_\\%'%"), values)
    }

    @Test
    fun encryptedBeaconHidesDeviceIdentityAndRejectsInvalidKeysAndCiphertext() {
        val device = "dev_private_tablet"
        val key = ByteArray(32) { 11 }
        val epoch = 50_000L
        val packet = LanSyncProtocolDiscovery.encodeEncryptedUdpDiscoveryPacket(true, key, device, 48_300, epoch)
        assertFalse(packet.toString(Charsets.US_ASCII).contains(device))
        val decoded = LanSyncProtocolDiscovery.decodeEncryptedUdpDiscoveryPacket(packet, packet.size, key)
        assertNotNull(decoded)
        assertEquals(device, decoded?.peerId)
        assertEquals(epoch, decoded?.epochMinute)
        assertNull(LanSyncProtocolDiscovery.decodeEncryptedUdpDiscoveryPacket(packet, packet.size, ByteArray(32) { 12 }))
        val corrupted = packet.copyOf().apply { this[lastIndex] = (last().toInt() xor 1).toByte() }
        assertNull(LanSyncProtocolDiscovery.decodeEncryptedUdpDiscoveryPacket(corrupted, corrupted.size, key))
    }

    @Test
    fun migrationInvitationsRejectPublicHostsAndUntrustedPaths() {
        val secret = "2a".repeat(32)
        val accepted = LanDeviceMigration.Invitation.decode("wym1:192.168.2.5:48999:$secret")
        assertEquals("192.168.2.5", accepted.host)
        assertEquals(48999, accepted.port)
        listOf("8.8.8.8", "127.0.0.1", "192.168.2.05", "bad.example", "192.168.2.5/extra").forEach { host ->
            assertThrows(IllegalArgumentException::class.java) {
                LanDeviceMigration.Invitation.decode("wym1:$host:48999:$secret")
            }
        }
    }
}
