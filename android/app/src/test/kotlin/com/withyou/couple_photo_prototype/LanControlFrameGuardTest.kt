package com.withyou.couple_photo_prototype

import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Test

class LanControlFrameGuardTest {
    private val sealed = """{"algorithm":"AES-256-GCM","keyVersion":1,"nonceB64":"abc","ciphertextB64":"def","authTagB64":"ghi","senderMemberId":"a","senderDeviceId":"b","envelopeId":"ctrl_x","sentAtMs":1}"""
    private fun frame(kind: String) = """{"frameKind":"$kind","sealed":$sealed}"""

    private fun reject(json: String?, kind: String = "blob_get", peer: String? = "peer") {
        val failure = assertThrows(SecurityException::class.java) {
            LanControlFrameGuard.requirePayload(kind, json?.toByteArray(), peer)
        }
        assertEquals("Unsealed LAN control frame rejected", failure.message)
    }

    @Test fun rejectsPlainAndMissingPayloads() {
        reject(null)
        reject("""{"frameKind":"blob_get","blobHash":"abc"}""")
        reject("""{"frameKind":"blob_get"}""")
        reject("""{"frameKind":"blob_get","sealed":null}""")
        reject(frame("blob_get"), peer = null)
    }

    @Test fun rejectsInjectedMetadataAndInvalidJson() {
        val valid = frame("blob_get")
        reject(valid.replace(""""algorithm"""", """"aadB64":"","algorithm""""))
        reject(valid.replace(""""sealed"""", """"tier":"original","sealed""""))
        reject(valid.replace(""""sealed"""", """"frameKind":"blob_get","sealed""""))
        reject(valid + "{}")
        reject(valid, "blob_resume_query")
    }

    @Test fun nativeEnvelopeRejectsTamperedGcmTag() {
        val key = CoupleCryptoEngine.randomBytes(32)
        val aad = "ctrl_test".toByteArray()
        val plain = """{"kind":"blob_get","seq":1}""".toByteArray()
        val encrypted = CoupleCryptoEngine.encryptEnvelope(key, plain, aad)
        org.junit.Assert.assertArrayEquals(plain, CoupleCryptoEngine.decryptEnvelope(key, encrypted, aad))
        encrypted[encrypted.lastIndex] = (encrypted.last().toInt() xor 1).toByte()
        assertThrows(javax.crypto.AEADBadTagException::class.java) {
            CoupleCryptoEngine.decryptEnvelope(key, encrypted, aad)
        }
    }

    @Test fun allFiveKindsRequireSealing() {
        for (kind in listOf("blob_get", "blob_resume_query", "blob_resume_reply", "blob_has_query", "blob_has_reply")) {
            reject("""{"frameKind":"$kind"}""", kind)
            val bytes = frame(kind).toByteArray()
            assertSame(bytes, LanControlFrameGuard.requirePayload(kind, bytes, "peer"))
        }
    }

    @Test fun mediaRequiresMatchingDirectedSealedDescriptor() {
        for (kind in listOf("blob_chunk_end", "blob_chunk_part", "blob_put", "blob_response")) {
            val descriptor = frame(kind)
            val withData = descriptor.dropLast(1) + ""","data":"YWJjZA=="}"""
            val end = kind == "blob_chunk_end"
            val valid = if (end) descriptor else withData
            val bytes = valid.toByteArray()
            assertSame(bytes, LanControlFrameGuard.requirePayload(kind, bytes, "peer"))
            reject(if (end) withData else descriptor, kind)
            reject(valid, kind, null)
            if (!end) reject(valid.replace("YWJjZA==", "not valid"), kind)
            reject(valid.dropLast(1) + ""","transferId":"bt_leaked"}""", kind)
            reject("""{"frameKind":"$kind","spaceId":"leaked"}""", kind)
            reject(valid, "sync_hello")
            reject(valid, "unknown")
        }
    }

    @Test fun acceptsFullSizeMediaAndRejectsMalformedTails() {
        for ((kind, size) in listOf("blob_chunk_part" to 1048576, "blob_response" to 6291456)) {
            val data = java.util.Base64.getEncoder().encodeToString(ByteArray(size))
            val prefix = frame(kind).dropLast(1) + ",\"data\": \""
            val bytes = (prefix + data + "\"}").toByteArray()
            assertSame(bytes, LanControlFrameGuard.requirePayload(kind, bytes, "peer"))
            for (tail in listOf("!", "===", " A", "=A", "\\", "中")) {
                reject(prefix + data + tail + "\"}", kind)
            }
            reject(prefix + "\"}", kind)
            reject(prefix + data, kind)
            reject(prefix + data + "\",\"data\":\"QQ==\"}", kind)
        }
    }

    @Test fun allowsOtherKnownHeadersWithoutRelabelingMedia() {
        for (kind in listOf("sync_hello", "envelopes", "co_view", "space_unbound", "pair_ack")) {
            val json = """{"protocolVersion":1,"frameKind":"$kind","spaceId":"x"}"""
            val bytes = json.toByteArray()
            assertSame(bytes, LanControlFrameGuard.requirePayload(kind, bytes, null))
            reject(json.dropLast(1) + ""","frameKind":"blob_put"}""", kind)
        }
    }
}
