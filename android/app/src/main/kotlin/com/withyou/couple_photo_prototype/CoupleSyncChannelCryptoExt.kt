package com.withyou.couple_photo_prototype

import android.content.SharedPreferences
import io.flutter.plugin.common.MethodCall
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Arrays
import java.util.Locale
import javax.crypto.spec.SecretKeySpec
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.ExclusiveBindingLockedException
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.ExclusiveBindingLockRecord
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.WrappedSecret
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.LOCK_SPACE_ID_HASH_PREF
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.LOCK_PARTNER_ID_HASH_PREF
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.LOCK_LOCKED_AT_PREF
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.HEX_HASH_32_OR_64_REGEX
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.FALLBACK_SEED_FILE

// =========================================================================
// 1. E2EE 方法实现
// =========================================================================
internal fun CoupleSyncChannelController.handleGenerateKeyPair(): Map<String, Any> {
    val kp = X25519Pure.generateKeyPair()
    val privB64 = CoupleCryptoEngine.encodeBase64(kp.privateKey)
    val pubB64 = CoupleCryptoEngine.encodeBase64(kp.publicKey)
    return mapOf(
        "privateKey" to kp.privateKey,
        "publicKey" to kp.publicKey,
        "privateKeyBase64" to privB64,
        "publicKeyBase64" to pubB64,
        "privateKeyB64" to privB64,
        "publicKeyB64" to pubB64,
    )
}

internal fun CoupleSyncChannelController.handleDeriveSharedKey(call: MethodCall): Map<String, Any> {
    val priv = requireBytesArg(call, "privateKey", "privateKeyBase64")
    val peerPub = requireBytesArg(call, "peerPublicKey", "peerPublicKeyBase64")
    val salt = optionalBytesArg(call, "salt", "saltBase64")
    val infoStr = call.argument<String>("info")?.takeIf { it.isNotEmpty() }
        ?: CoupleSyncChannelSpec.DEFAULT_DERIVE_INFO
    val info = optionalBytesArg(call, "infoBytes", "infoBase64")
        ?: infoStr.toByteArray(StandardCharsets.UTF_8)
    val length = (call.argument<Number>("length")?.toInt() ?: CoupleCryptoEngine.KEY_SIZE_BYTES)
        .coerceIn(16, 64)

    val shared = X25519Pure.sharedSecret(priv, peerPub)
    val derived = CoupleCryptoEngine.hkdfDeriveKey(shared, salt, info, length)
    return try {
        mapOf(
            "sharedSecretBase64" to CoupleCryptoEngine.encodeBase64(shared),
            "derivedKey" to derived,
            "derivedKeyBase64" to CoupleCryptoEngine.encodeBase64(derived),
        )
    } finally {
        CoupleCryptoEngine.zeroize(priv, shared)
    }
}

internal fun CoupleSyncChannelController.handleEncryptEnvelope(call: MethodCall): Map<String, Any?> {
    val opsJson = call.argument<String>("opsJson")
    val spaceId = call.argument<String>("spaceId")?.trim()
    if (opsJson != null && !spaceId.isNullOrEmpty()) {
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in encryptEnvelope")
        }
        SyncSecurityGuard.assertSyncPayloadSafe(payloadJson = opsJson)
        val storedMaster = loadStoredSpaceMasterKeyBytes(spaceId)
            ?: throw IllegalStateException("Space master key not found for $spaceId")
        val keyVersion = call.argument<Number>("keyVersion")?.toInt() ?: 1
        if (keyVersion < 1) {
            CoupleCryptoEngine.zeroize(storedMaster)
            throw IllegalArgumentException("Invalid envelope keyVersion: $keyVersion")
        }
        val envelopeId = call.argument<String>("envelopeId")?.trim().orEmpty()
        val senderMemberId = call.argument<String>("senderMemberId")?.trim().orEmpty()
        val senderDeviceId = call.argument<String>("senderDeviceId")?.trim().orEmpty()
        val sentAtMs = call.argument<Number>("sentAtMs")?.toLong() ?: System.currentTimeMillis()
        val aadBytes = if (envelopeId.isNotEmpty() && sentAtMs > 0L) {
            CoupleSyncChannelSpec.buildExtendedEnvelopeAadBytes(
                spaceId = spaceId,
                keyVersion = keyVersion,
                senderMemberId = senderMemberId,
                senderDeviceId = senderDeviceId,
                envelopeId = envelopeId,
                sentAtMs = sentAtMs,
            )
        } else {
            CoupleSyncChannelSpec.buildEnvelopeAadBytes(
                spaceId = spaceId,
                keyVersion = keyVersion,
                senderMemberId = senderMemberId,
                senderDeviceId = senderDeviceId,
            )
        }
        val derivedKey = deriveSpaceAesKey32(storedMaster, spaceId, keyVersion)
        val plainBytes = opsJson.toByteArray(StandardCharsets.UTF_8)
        return try {
            val blob = CoupleCryptoEngine.encryptEnvelope(
                key32 = derivedKey,
                plaintext = plainBytes,
                aad = aadBytes,
            )
            val iv = blob.copyOfRange(1, CoupleCryptoEngine.ENVELOPE_HEADER_BYTES)
            val ctAndTag = blob.copyOfRange(CoupleCryptoEngine.ENVELOPE_HEADER_BYTES, blob.size)
            val ctOnly = ctAndTag.copyOfRange(0, ctAndTag.size - CoupleCryptoEngine.GCM_TAG_BYTES)
            val tag = ctAndTag.copyOfRange(ctAndTag.size - CoupleCryptoEngine.GCM_TAG_BYTES, ctAndTag.size)
            // 契约 5：结构化信封不再返回冗余 blob / blobBase64，彻底根治 5.7× 载荷膨胀
            mapOf(
                "protocolVersion" to CoupleCryptoEngine.PROTOCOL_VERSION,
                "envelopeId" to envelopeId,
                "spaceId" to spaceId,
                "senderMemberId" to senderMemberId,
                "senderDeviceId" to senderDeviceId,
                "keyVersion" to keyVersion,
                "sentAtMs" to sentAtMs,
                "nonceB64" to CoupleCryptoEngine.encodeBase64(iv),
                "ciphertextB64" to CoupleCryptoEngine.encodeBase64(ctOnly),
                "aadB64" to CoupleCryptoEngine.encodeBase64(aadBytes),
                "authTagB64" to CoupleCryptoEngine.encodeBase64(tag),
                "contentDigest" to CoupleCryptoEngine.sha256Hex(ctOnly),
            )
        } finally {
            CoupleCryptoEngine.zeroize(storedMaster, derivedKey, plainBytes)
        }
    }

    val key = requireBytesArg(call, "key", "keyBase64")
    val plaintext = requireBytesArg(call, "plaintext", "plaintextBase64")
    val aad = optionalBytesArg(call, "aad", "aadBase64")
        ?: call.argument<String>("aadText")?.toByteArray(StandardCharsets.UTF_8)
    return try {
        val blob = CoupleCryptoEngine.encryptEnvelope(key, plaintext, aad)
        mapOf(
            "blob" to blob,
            "blobBase64" to CoupleCryptoEngine.encodeBase64(blob),
        )
    } finally {
        CoupleCryptoEngine.zeroize(key)
    }
}

internal fun CoupleSyncChannelController.handleDecryptEnvelope(call: MethodCall): Any {
    val envelopeMap = call.argument<Map<*, *>>("envelope")
    val spaceId = call.argument<String>("spaceId")?.trim()
    if (envelopeMap != null && !spaceId.isNullOrEmpty()) {
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in decryptEnvelope")
        }
        val storedMaster = loadStoredSpaceMasterKeyBytes(spaceId)
            ?: throw IllegalStateException("Space master key not found for $spaceId")
        var derivedKey: ByteArray? = null
        var legacyDerivedKey: ByteArray? = null
        return try {
            val keyVersion = (envelopeMap["keyVersion"] as? Number)?.toInt() ?: 1
            if (keyVersion < 1) {
                throw SecurityException("Invalid envelope keyVersion: $keyVersion")
            }
            derivedKey = deriveSpaceAesKey32(storedMaster, spaceId, keyVersion)
            try {
                CoupleSyncChannelSpec.verifyAndDecryptStructuredEnvelope(
                    expectedSpaceId = spaceId,
                    envelopeMap = envelopeMap,
                    derivedKey32 = derivedKey,
                )
            } catch (firstErr: Throwable) {
                // 仅向后兼容未绑定 spaceId 的历史 v11.0 密文，仍强制执行完整 AAD 与 GCM 验签
                val legacyKey = deriveLegacySpaceAesKey32(storedMaster, keyVersion)
                legacyDerivedKey = legacyKey
                CoupleSyncChannelSpec.verifyAndDecryptStructuredEnvelope(
                    expectedSpaceId = spaceId,
                    envelopeMap = envelopeMap,
                    derivedKey32 = legacyKey,
                )
            }
        } finally {
            CoupleCryptoEngine.zeroize(storedMaster, derivedKey, legacyDerivedKey)
        }
    }

    val key = requireBytesArg(call, "key", "keyBase64")
    val blob = requireBytesArg(call, "blob", "blobBase64")
    val aad = optionalBytesArg(call, "aad", "aadBase64")
        ?: call.argument<String>("aadText")?.toByteArray(StandardCharsets.UTF_8)
    return try {
        val plaintext = CoupleCryptoEngine.decryptEnvelope(key, blob, aad)
        mapOf(
            "plaintext" to plaintext,
            "plaintextBase64" to CoupleCryptoEngine.encodeBase64(plaintext),
        )
    } finally {
        CoupleCryptoEngine.zeroize(key)
    }
}

internal fun CoupleSyncChannelController.resolveChunkAesKey32(call: MethodCall): ByteArray {
    val explicit = optionalBytesArg(call, "key", "keyBase64")
    if (explicit != null) return explicit
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    if (spaceId.isEmpty()) {
        throw IllegalArgumentException("Missing key / keyBase64 or spaceId")
    }
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId in chunk crypto")
    }
    val storedMaster = loadStoredSpaceMasterKeyBytes(spaceId)
        ?: throw IllegalStateException("Space master key not found for $spaceId")
    val keyVersion = call.argument<Number>("keyVersion")?.toInt() ?: 1
    if (keyVersion < 1) {
        CoupleCryptoEngine.zeroize(storedMaster)
        throw IllegalArgumentException("Invalid chunk keyVersion: $keyVersion")
    }
    return try {
        deriveSpaceAesKey32(storedMaster, spaceId, keyVersion)
    } finally {
        CoupleCryptoEngine.zeroize(storedMaster)
    }
}


/**
 * 契约 2：同时兼容原生标准参数名（`blobSha256`/`plaintext`/`plaintextChunk`）与 Dart 侧别名
 * （`spaceId`/`blobHash`/`plainBytes`），支持在原生 Keystore 直接派生密钥加密，避免明文主密钥出 Keystore。
 */
internal fun CoupleSyncChannelController.handleEncryptChunk(call: MethodCall): Map<String, Any> {
    val key = resolveChunkAesKey32(call)
    val rawBlobKey = (call.argument<String>("blobSha256") ?: call.argument<String>("blobHash"))
        ?.trim()
        ?: run {
            CoupleCryptoEngine.zeroize(key)
            throw IllegalArgumentException("Missing blobSha256 / blobHash")
        }
    val blobSha256 = try {
        CoupleCryptoEngine.deriveLogicalBlobSha256(rawBlobKey)
    } catch (t: Throwable) {
        CoupleCryptoEngine.zeroize(key)
        throw t
    }
    val chunkIndex = call.argument<Number>("chunkIndex")?.toInt() ?: 0
    val isFinal = call.argument<Boolean>("isFinal")
    val totalChunks = call.argument<Number>("totalChunks")?.toInt()
    val plaintext = optionalBytesArg(call, "plaintextChunk", "plaintextChunkBase64")
        ?: optionalBytesArg(call, "plainBytes", "plainBytesBase64")
        ?: requireBytesArg(call, "plaintext", "plaintextBase64")
    val extraAad = optionalBytesArg(call, "extraAad", "extraAadBase64")
        ?: optionalBytesArg(call, "aad", "aadBase64")
    return try {
        val encrypted = CoupleCryptoEngine.encryptChunk(
            key32 = key,
            blobSha256 = blobSha256,
            chunkIndex = chunkIndex,
            plaintextChunk = plaintext,
            extraAad = extraAad,
            isFinal = isFinal,
            totalChunks = totalChunks,
        )
        // 仅返回单份 ByteArray 语义键（Dart 优先读 encryptedBytes，原生旧调用读 chunk）；避免大块重复 Base64 OOM
        val out = LinkedHashMap<String, Any>(3)
        out["ok"] = true
        val preferEncryptedBytesKey = call.argument<Any>("plainBytes") != null || call.argument<String>("blobHash") != null
        if (preferEncryptedBytesKey) {
            out["encryptedBytes"] = encrypted
        } else {
            out["chunk"] = encrypted
            if (encrypted.size <= 1024 * 1024) {
                out["chunkBase64"] = CoupleCryptoEngine.encodeBase64(encrypted)
            }
        }
        out
    } finally {
        CoupleCryptoEngine.zeroize(key, plaintext)
    }
}


/**
 * 契约 2：兼容 `blobSha256`/`blobHash`、`encryptedChunk`/`encryptedBytes`/`chunk` 及 `spaceId` 原生密钥托管解密。
 */
internal fun CoupleSyncChannelController.handleDecryptChunk(call: MethodCall): Map<String, Any> {
    val key = resolveChunkAesKey32(call)
    val rawBlobKey = (call.argument<String>("blobSha256") ?: call.argument<String>("blobHash"))
        ?.trim()
        ?: run {
            CoupleCryptoEngine.zeroize(key)
            throw IllegalArgumentException("Missing blobSha256 / blobHash")
        }
    val blobSha256 = try {
        CoupleCryptoEngine.deriveLogicalBlobSha256(rawBlobKey)
    } catch (t: Throwable) {
        CoupleCryptoEngine.zeroize(key)
        throw t
    }
    val chunkIndex = call.argument<Number>("chunkIndex")?.toInt() ?: 0
    val isFinal = call.argument<Boolean>("isFinal")
    val totalChunks = call.argument<Number>("totalChunks")?.toInt()
    val encrypted = optionalBytesArg(call, "encryptedChunk", "encryptedChunkBase64")
        ?: optionalBytesArg(call, "encryptedBytes", "encryptedBytesBase64")
        ?: requireBytesArg(call, "chunk", "chunkBase64")
    val extraAad = optionalBytesArg(call, "extraAad", "extraAadBase64")
        ?: optionalBytesArg(call, "aad", "aadBase64")
    return try {
        val plaintext = try {
            CoupleCryptoEngine.decryptChunk(
                key32 = key,
                blobSha256 = blobSha256,
                chunkIndex = chunkIndex,
                encryptedChunk = encrypted,
                extraAad = extraAad,
                isFinal = isFinal,
                totalChunks = totalChunks,
            )
        } catch (firstErr: Throwable) {
            val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
            if (spaceId.isNotEmpty() && optionalBytesArg(call, "key", "keyBase64") == null) {
                val storedMaster = loadStoredSpaceMasterKeyBytes(spaceId)
                if (storedMaster != null) {
                    val keyVersion = call.argument<Number>("keyVersion")?.toInt() ?: 1
                    val legacyKey = deriveLegacySpaceAesKey32(storedMaster, keyVersion)
                    try {
                        CoupleCryptoEngine.decryptChunk(
                            key32 = legacyKey,
                            blobSha256 = blobSha256,
                            chunkIndex = chunkIndex,
                            encryptedChunk = encrypted,
                            extraAad = extraAad,
                            isFinal = isFinal,
                            totalChunks = totalChunks,
                        )
                    } finally {
                        CoupleCryptoEngine.zeroize(storedMaster, legacyKey)
                    }
                } else {
                    throw firstErr
                }
            } else {
                throw firstErr
            }
        }
        val out = LinkedHashMap<String, Any>(3)
        out["ok"] = true
        val preferPlainBytesKey = call.argument<Any>("encryptedBytes") != null || call.argument<String>("blobHash") != null
        if (preferPlainBytesKey) {
            out["plainBytes"] = plaintext
        } else {
            out["plaintext"] = plaintext
            if (plaintext.size <= 1024 * 1024) {
                out["plaintextBase64"] = CoupleCryptoEngine.encodeBase64(plaintext)
            }
        }
        out
    } finally {
        CoupleCryptoEngine.zeroize(key)
    }
}

internal fun CoupleSyncChannelController.handleDeriveSafetyEmblems(call: MethodCall): Map<String, Any> {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val publicKeyA = call.argument<String>("publicKeyA")?.trim().orEmpty()
    val publicKeyB = call.argument<String>("publicKeyB")?.trim().orEmpty()
    if (spaceId.isNotEmpty() && publicKeyA.isNotEmpty() && publicKeyB.isNotEmpty()) {
        if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
            throw SecurityException("Unsafe spaceId in deriveSafetyEmblems")
        }
        if (publicKeyA.length > 512 || publicKeyB.length > 512 ||
            publicKeyA.any { it.code < 0x20 || it.code == 0x7F } ||
            publicKeyB.any { it.code < 0x20 || it.code == 0x7F }
        ) {
            throw SecurityException("Unsafe public key in deriveSafetyEmblems")
        }
        val keyVersion = (call.argument<Number>("keyVersion")?.toInt() ?: 1).coerceAtLeast(1)
        val rawKey = optionalBytesArg(call, "spaceMasterKey", "spaceMasterKeyBase64")
            ?: optionalBytesArg(call, "key", "keyBase64")
            ?: (loadStoredSpaceMasterKeyBytes(spaceId)
                ?: throw IllegalStateException("Space master key not found for $spaceId"))
        var derivedKey32: ByteArray? = null
        return try {
            val effectiveKey32 = if (rawKey.size == CoupleCryptoEngine.KEY_SIZE_BYTES) {
                rawKey
            } else {
                MessageDigest.getInstance("SHA-256").digest(rawKey).also { derivedKey32 = it }
            }
            val bound = CoupleCryptoEngine.deriveBoundSafetyEmblemsV2(
                spaceMasterKey32 = effectiveKey32,
                spaceId = spaceId,
                publicKeyA = publicKeyA,
                publicKeyB = publicKeyB,
                keyVersion = keyVersion,
            )
            mapOf(
                "ok" to true,
                "protocolVersion" to bound.protocolVersion,
                "scope" to bound.scope,
                "emblemIds" to bound.emblemIds,
                "checkCode" to bound.checkCode,
                "formattedCheckCode" to bound.formattedCheckCode,
                "commitmentHex" to bound.commitmentHex,
                "keyVersion" to bound.keyVersion,
            )
        } finally {
            CoupleCryptoEngine.zeroize(rawKey, derivedKey32)
        }
    }

    val key = optionalBytesArg(call, "spaceMasterKey", "spaceMasterKeyBase64")
        ?: optionalBytesArg(call, "key", "keyBase64")
        ?: run {
            if (spaceId.isEmpty()) {
                throw IllegalArgumentException("Missing spaceMasterKey / key / spaceId")
            }
            if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
                throw SecurityException("Unsafe spaceId in deriveSafetyEmblems")
            }
            loadStoredSpaceMasterKeyBytes(spaceId)
                ?: throw IllegalStateException("Space master key not found for $spaceId")
        }
    return try {
        CoupleCryptoEngine.deriveSafetyEmblems(key).toMap()
    } finally {
        CoupleCryptoEngine.zeroize(key)
    }
}

internal fun CoupleSyncChannelController.computeLockHash(raw: String): String =
    CoupleCryptoEngine.sha256Hex(raw.toByteArray(StandardCharsets.UTF_8)).take(32)

internal fun CoupleSyncChannelController.validateExplicitPartnerHashOrThrow(raw: String): String {
    val clean = raw.trim().lowercase(Locale.US)
    if (clean.isEmpty()) return ""
    if (SyncSecurityGuard.isVaultOrUnsafePath(clean) || !HEX_HASH_32_OR_64_REGEX.matches(clean)) {
        throw SecurityException("Unsafe or malformed partnerMemberIdHash rejected")
    }
    return clean
}

internal fun CoupleSyncChannelController.encodeBase64UrlWithPadding(raw: ByteArray): String =
    CoupleCryptoEngine.encodeBase64(raw).replace('+', '-').replace('/', '_')

internal fun CoupleSyncChannelController.computeSpaceKeyFingerprint(spaceId: String, masterKey: ByteArray): String {
    val material = "fp:${spaceId.trim()}:${encodeBase64UrlWithPadding(masterKey)}"
    return CoupleCryptoEngine.sha256Hex(material.toByteArray(StandardCharsets.UTF_8)).take(16)
}

internal fun CoupleSyncChannelController.hmacSha256Hex(keyBytes: ByteArray, canonicalMessage: String): String {
    val mac = javax.crypto.Mac.getInstance("HmacSHA256")
    mac.init(SecretKeySpec(keyBytes, "HmacSHA256"))
    val digest = mac.doFinal(canonicalMessage.toByteArray(StandardCharsets.UTF_8))
    val chars = CharArray(digest.size * 2)
    val hex = "0123456789abcdef"
    for (i in digest.indices) {
        val v = digest[i].toInt() and 0xFF
        chars[i * 2] = hex[v ushr 4]
        chars[i * 2 + 1] = hex[v and 0x0F]
    }
    return String(chars)
}

internal fun CoupleSyncChannelController.handleComputePairingReceiptMac(call: MethodCall): Map<String, Any> = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val challengeCode = call.argument<String>("challengeCode")?.trim().orEmpty()
    val partnerMemberId = call.argument<String>("partnerMemberId")?.trim().orEmpty()
    val partnerPublicKeyB64 = call.argument<String>("partnerPublicKeyB64")?.trim().orEmpty()
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId in computePairingReceiptMac")
    }
    if (challengeCode.isEmpty() || partnerMemberId.isEmpty() || partnerPublicKeyB64.isEmpty()) {
        throw IllegalArgumentException("Missing challengeCode / partnerMemberId / partnerPublicKeyB64")
    }
    val master = loadStoredSpaceMasterKeyBytes(spaceId)
        ?: throw IllegalStateException("Space master key not found for $spaceId")
    try {
        val canonical = "withyou:v11.2:pair_ack|$spaceId|$challengeCode|$partnerMemberId|$partnerPublicKeyB64"
        val macHex = hmacSha256Hex(master, canonical)
        mapOf("ok" to true, "ackMac" to macHex)
    } finally {
        CoupleCryptoEngine.zeroize(master)
    }
}

internal fun CoupleSyncChannelController.handleVerifyPairingReceiptMac(call: MethodCall): Map<String, Any> = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val challengeCode = call.argument<String>("challengeCode")?.trim().orEmpty()
    val partnerMemberId = call.argument<String>("partnerMemberId")?.trim().orEmpty()
    val partnerPublicKeyB64 = call.argument<String>("partnerPublicKeyB64")?.trim().orEmpty()
    val actualMac = call.argument<String>("ackMac")?.trim()?.lowercase(Locale.US).orEmpty()
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId in verifyPairingReceiptMac")
    }
    if (challengeCode.isEmpty() || partnerMemberId.isEmpty() || partnerPublicKeyB64.isEmpty() || actualMac.length != 64) {
        return@withGateShared mapOf("ok" to true, "verified" to false)
    }
    val master = loadStoredSpaceMasterKeyBytes(spaceId)
        ?: return@withGateShared mapOf("ok" to true, "verified" to false)
    try {
        val canonical = "withyou:v11.2:pair_ack|$spaceId|$challengeCode|$partnerMemberId|$partnerPublicKeyB64"
        val expectedRaw = hmacSha256Hex(master, canonical)
        val matchedRaw = constantTimeEqualsAscii(expectedRaw, actualMac)
        val matched = if (matchedRaw) {
            true
        } else {
            // 兼容历史采用 base64UrlEncode(masterKey) UTF-8 字符串作为 HMAC key 的旧端回执
            val b64UrlBytes = encodeBase64UrlWithPadding(master).toByteArray(StandardCharsets.UTF_8)
            try {
                val expectedLegacy = hmacSha256Hex(b64UrlBytes, canonical)
                constantTimeEqualsAscii(expectedLegacy, actualMac)
            } finally {
                CoupleCryptoEngine.zeroize(b64UrlBytes)
            }
        }
        mapOf("ok" to true, "verified" to matched)
    } finally {
        CoupleCryptoEngine.zeroize(master)
    }
}

internal fun CoupleSyncChannelController.handleComputeCloudUnbindProof(call: MethodCall): Map<String, Any> = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val unboundByMemberId = call.argument<String>("unboundByMemberId")?.trim().orEmpty()
    val unboundAtMs = call.argument<Number>("unboundAtMs")?.toLong() ?: 0L
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId in computeCloudUnbindProof")
    }
    if (unboundByMemberId.isEmpty() || unboundAtMs <= 0L) {
        throw IllegalArgumentException("Missing unboundByMemberId or invalid unboundAtMs")
    }
    val master = loadStoredSpaceMasterKeyBytes(spaceId)
        ?: throw IllegalStateException("Space master key not found for $spaceId")
    try {
        val canonical = "withyou:v11.2:cloud_unbind|$spaceId|$unboundByMemberId|$unboundAtMs"
        val proofHex = hmacSha256Hex(master, canonical)
        mapOf("ok" to true, "unbindProof" to proofHex)
    } finally {
        CoupleCryptoEngine.zeroize(master)
    }
}

internal fun CoupleSyncChannelController.handleVerifyCloudUnbindProof(call: MethodCall): Map<String, Any> = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val unboundByMemberId = call.argument<String>("unboundByMemberId")?.trim().orEmpty()
    val unboundAtMs = call.argument<Number>("unboundAtMs")?.toLong() ?: 0L
    val actualProof = call.argument<String>("unbindProof")?.trim()?.lowercase(Locale.US).orEmpty()
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId in verifyCloudUnbindProof")
    }
    if (unboundByMemberId.isEmpty() || unboundAtMs <= 0L || actualProof.length != 64) {
        return@withGateShared mapOf("ok" to true, "verified" to false)
    }
    val master = loadStoredSpaceMasterKeyBytes(spaceId)
        ?: return@withGateShared mapOf("ok" to true, "verified" to false)
    try {
        val canonical = "withyou:v11.2:cloud_unbind|$spaceId|$unboundByMemberId|$unboundAtMs"
        val expectedHex = hmacSha256Hex(master, canonical)
        mapOf("ok" to true, "verified" to constantTimeEqualsAscii(expectedHex, actualProof))
    } finally {
        CoupleCryptoEngine.zeroize(master)
    }
}

internal fun CoupleSyncChannelController.handleSealExclusiveBindingPartner(call: MethodCall): Map<String, Any> = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId rejected")
    }
    val spaceIdHash = computeLockHash(spaceId)
    if (findPersistedUnboundTombstoneMs(spaceIdHash) != null) {
        throw ExclusiveBindingLockedException("Space $spaceIdHash has been unbound and tombstoned")
    }
    val partnerMemberId = call.argument<String>("partnerMemberId")?.trim().orEmpty()
    val explicitPartnerHash = validateExplicitPartnerHashOrThrow(
        call.argument<String>("partnerMemberIdHash")?.trim().orEmpty(),
    )
    val partnerHash = when {
        explicitPartnerHash.isNotEmpty() -> explicitPartnerHash
        partnerMemberId.isNotEmpty() -> computeLockHash(partnerMemberId)
        else -> ""
    }
    val lockedAtMs = call.argument<Number>("lockedAtMs")?.toLong()?.takeIf { it > 0L }
        ?: System.currentTimeMillis()
    val resultTriple = synchronized(keyStoreLock) {
        val activeLock = readExclusiveBindingLockLocked()
        if (activeLock != null && !constantTimeEqualsAscii(activeLock.spaceIdHash, spaceIdHash)) {
            throw ExclusiveBindingLockedException(
                "Hardware exclusive binding lock is active for another space; cannot seal partner for $spaceIdHash",
            )
        }
        val master = loadStoredSpaceMasterKeyBytesLocked(spaceId)
            ?: throw IllegalStateException("Space master key not found for $spaceId")
        try {
            val fp = computeSpaceKeyFingerprint(spaceId, master)
            val finalPartnerHash = partnerHash.ifEmpty { activeLock?.partnerMemberIdHash.orEmpty() }
            val finalLockedAtMs = activeLock?.lockedAtMs?.takeIf { it > 0L } ?: lockedAtMs
            val committed = keyPrefs.edit()
                .putString(LOCK_SPACE_ID_HASH_PREF, spaceIdHash)
                .putString(LOCK_PARTNER_ID_HASH_PREF, finalPartnerHash)
                .putString(LOCK_LOCKED_AT_PREF, finalLockedAtMs.toString())
                .commit()
            if (!committed) {
                throw IOException("Failed to commit exclusive binding partner seal")
            }
            Triple(finalPartnerHash, finalLockedAtMs, fp)
        } finally {
            CoupleCryptoEngine.zeroize(master)
        }
    }
    mapOf(
        "ok" to true,
        "spaceId" to spaceId,
        "spaceIdHash" to spaceIdHash,
        "partnerMemberIdHash" to resultTriple.first,
        "lockedAtMs" to resultTriple.second,
        "spaceKeyFingerprint" to resultTriple.third,
    )
}

internal fun CoupleSyncChannelController.constantTimeEqualsAscii(a: String, b: String): Boolean {
    if (a.isEmpty() || b.isEmpty()) return false
    return java.security.MessageDigest.isEqual(
        a.toByteArray(StandardCharsets.US_ASCII),
        b.toByteArray(StandardCharsets.US_ASCII),
    )
}

internal fun CoupleSyncChannelController.readExclusiveBindingLockLocked(): ExclusiveBindingLockRecord? {
    val spaceHash = keyPrefs.getString(LOCK_SPACE_ID_HASH_PREF, null)?.trim().orEmpty()
    if (spaceHash.isNotEmpty()) {
        val partnerHash = keyPrefs.getString(LOCK_PARTNER_ID_HASH_PREF, null)?.trim().orEmpty()
        val lockedAtMs = keyPrefs.getString(LOCK_LOCKED_AT_PREF, null)?.toLongOrNull() ?: 0L
        return ExclusiveBindingLockRecord(
            spaceIdHash = spaceHash,
            partnerMemberIdHash = partnerHash,
            lockedAtMs = lockedAtMs,
        )
    }
    // 兼容 V11.0/V11.1 老升级设备：若 keyPrefs 已存有某空间主密钥但尚未写显式排他锁键，则自动推导锁定态
    val allKeys = keyPrefs.getAll().keys
    for (prefKey in allKeys) {
        if (prefKey.startsWith("sk_") && prefKey.endsWith("_ct")) {
            val legacySpaceId = prefKey.removePrefix("sk_").removeSuffix("_ct")
            if (legacySpaceId.isNotEmpty() && CoupleSyncChannelSpec.isSafeSpaceId(legacySpaceId)) {
                val derivedHash = computeLockHash(legacySpaceId)
                return ExclusiveBindingLockRecord(
                    spaceIdHash = derivedHash,
                    partnerMemberIdHash = "",
                    lockedAtMs = 0L,
                )
            }
        }
    }
    return null
}

internal fun CoupleSyncChannelController.extractSpaceIdFromKeyPrefOrNull(prefKey: String): String? {
    if (!prefKey.startsWith("sk_")) return null
    val suffix = when {
        prefKey.endsWith("_mode") -> "_mode"
        prefKey.endsWith("_salt") -> "_salt"
        prefKey.endsWith("_iv") -> "_iv"
        prefKey.endsWith("_ct") -> "_ct"
        else -> return null
    }
    return prefKey.removePrefix("sk_").removeSuffix(suffix).takeIf { it.isNotEmpty() }
}

internal fun CoupleSyncChannelController.removeMatchingOrAllSpaceKeyEntriesLocked(

    editor: SharedPreferences.Editor,

    targetSpaceIdHash: String?,

    removeAllSpaceKeys: Boolean,
): Int {
    var removed = 0
    for (prefKey in keyPrefs.getAll().keys) {
        val candidateSpaceId = extractSpaceIdFromKeyPrefOrNull(prefKey) ?: continue
        val shouldRemove = removeAllSpaceKeys ||
            (targetSpaceIdHash != null &&
                CoupleSyncChannelSpec.isSafeSpaceId(candidateSpaceId) &&
                constantTimeEqualsAscii(computeLockHash(candidateSpaceId), targetSpaceIdHash))
        if (shouldRemove) {
            editor.remove(prefKey)
            removed++
        }
    }
    return removed
}

internal fun CoupleSyncChannelController.clearExclusiveBindingLockIfMatches(spaceIdHash: String?) {
    synchronized(keyStoreLock) {
        val current = readExclusiveBindingLockLocked()
        val matches = current == null ||
            spaceIdHash.isNullOrEmpty() ||
            constantTimeEqualsAscii(current.spaceIdHash, spaceIdHash)
        if (matches) {
            val editor = keyPrefs.edit()
                .remove(LOCK_SPACE_ID_HASH_PREF)
                .remove(LOCK_PARTNER_ID_HASH_PREF)
                .remove(LOCK_LOCKED_AT_PREF)
            // P1-04: 同步清理匹配的 sk_*_ct，彻底杜绝删完显式锁键后被 readExclusiveBindingLockLocked() 的 legacy 推导借尸还魂
            removeMatchingOrAllSpaceKeyEntriesLocked(
                editor = editor,
                targetSpaceIdHash = spaceIdHash?.takeIf { it.isNotEmpty() },
                removeAllSpaceKeys = spaceIdHash.isNullOrEmpty(),
            )
            editor.commit()
        }
    }
}

internal fun CoupleSyncChannelController.handleForceResetOrphanExclusiveBindingLock(): Map<String, Any> = withGateShared {
    val clearedKeys = synchronized(keyStoreLock) {
        val editor = keyPrefs.edit()
            .remove(LOCK_SPACE_ID_HASH_PREF)
            .remove(LOCK_PARTNER_ID_HASH_PREF)
            .remove(LOCK_LOCKED_AT_PREF)
        val removedSpaceKeyEntries = removeMatchingOrAllSpaceKeyEntriesLocked(
            editor = editor,
            targetSpaceIdHash = null,
            removeAllSpaceKeys = true,
        )
        editor.commit()
        removedSpaceKeyEntries
    }
    mapOf(
        "ok" to true,
        "locked" to false,
        "clearedKeys" to clearedKeys,
    )
}

internal fun CoupleSyncChannelController.handleGetExclusiveBindingLock(): Map<String, Any?> {
    val lock = synchronized(keyStoreLock) { readExclusiveBindingLockLocked() }
    return if (lock == null) {
        mapOf(
            "locked" to false,
            "spaceIdHash" to "",
            "partnerMemberIdHash" to "",
            "lockedAtMs" to 0L,
        )
    } else {
        mapOf(
            "locked" to true,
            "spaceIdHash" to lock.spaceIdHash,
            "partnerMemberIdHash" to lock.partnerMemberIdHash,
            "lockedAtMs" to lock.lockedAtMs,
        )
    }
}

internal fun CoupleSyncChannelController.handleStoreSpaceMasterKey(call: MethodCall): Map<String, Any> = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId rejected")
    }
    val explicitKey = optionalBytesArg(call, "masterKey", "masterKeyBase64")
        ?: optionalBytesArg(call, "key", "keyBase64")
        ?: call.argument<String>("spaceKeyB64")?.trim()?.takeIf { it.isNotEmpty() }?.let { token ->
            // 严禁坏 Base64 静默转 UTF-8 乱码存作主密钥
            decodeFlexibleBase64OrNull(token)
                ?: throw IllegalArgumentException("Malformed base64 for spaceKeyB64")
        }
    // 契约 C：允许仅传 spaceId + partnerMemberId（不传明文主密钥）对已存在主密钥原地补锁并回传指纹
    if (explicitKey == null) {
        val hasPartnerArg = !call.argument<String>("partnerMemberId").isNullOrBlank() ||
            !call.argument<String>("partnerMemberIdHash").isNullOrBlank()
        if (hasPartnerArg) {
            return@withGateShared handleSealExclusiveBindingPartner(call)
        }
        throw IllegalArgumentException("Missing masterKey / spaceKeyB64")
    }
    val masterKey = explicitKey
    if (masterKey.size !in 16..128) {
        CoupleCryptoEngine.zeroize(masterKey)
        throw IllegalArgumentException("Space master key material length out of range: ${masterKey.size}")
    }
    val spaceIdHash = computeLockHash(spaceId)
    val partnerMemberId = call.argument<String>("partnerMemberId")?.trim().orEmpty()
    val explicitPartnerHash = validateExplicitPartnerHashOrThrow(
        call.argument<String>("partnerMemberIdHash")?.trim().orEmpty(),
    )
    val partnerHash = when {
        explicitPartnerHash.isNotEmpty() -> explicitPartnerHash
        partnerMemberId.isNotEmpty() -> computeLockHash(partnerMemberId)
        else -> ""
    }
    val lockedAtMs = call.argument<Number>("lockedAtMs")?.toLong()?.takeIf { it > 0L }
        ?: System.currentTimeMillis()
    try {
        if (findPersistedUnboundTombstoneMs(spaceIdHash) != null) {
            throw ExclusiveBindingLockedException("Space $spaceIdHash has been unbound and tombstoned")
        }
        val fingerprint = computeSpaceKeyFingerprint(spaceId, masterKey)
        val storageMode = synchronized(keyStoreLock) {
            val activeLock = readExclusiveBindingLockLocked()
            if (activeLock != null && !constantTimeEqualsAscii(activeLock.spaceIdHash, spaceIdHash)) {
                throw ExclusiveBindingLockedException(
                    "Hardware exclusive binding lock is active for another space; explicit unbind/clear is required before storing a new space master key",
                )
            }
            val wrapped = wrapSecretBytesLockedImpl(masterKey)
            val finalPartnerHash = partnerHash.ifEmpty { activeLock?.partnerMemberIdHash.orEmpty() }
            val finalLockedAtMs = activeLock?.lockedAtMs?.takeIf { it > 0L } ?: lockedAtMs
            val committed = keyPrefs.edit()
                .putString(spaceKeyPref(spaceId, "mode"), wrapped.mode)
                .putString(spaceKeyPref(spaceId, "salt"), wrapped.saltBase64)
                .putString(spaceKeyPref(spaceId, "iv"), wrapped.ivBase64)
                .putString(spaceKeyPref(spaceId, "ct"), wrapped.ciphertextBase64)
                .putString(LOCK_SPACE_ID_HASH_PREF, spaceIdHash)
                .putString(LOCK_PARTNER_ID_HASH_PREF, finalPartnerHash)
                .putString(LOCK_LOCKED_AT_PREF, finalLockedAtMs.toString())
                .commit()
            if (!committed) {
                throw IOException("Failed to commit space master key to SharedPreferences")
            }
            wrapped.mode
        }
        mapOf(
            "ok" to true,
            "spaceId" to spaceId,
            "spaceIdHash" to spaceIdHash,
            "spaceKeyFingerprint" to fingerprint,
            "storageMode" to storageMode,
        )
    } finally {
        CoupleCryptoEngine.zeroize(masterKey)
    }
}


/**
 * 安全探测空间主密钥是否已存入 Keystore（严防明文主密钥跨越 MethodChannel 边界泄露至 Dart 堆）。
 */
internal fun CoupleSyncChannelController.handleLoadSpaceMasterKey(call: MethodCall): Map<String, Any?> = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId rejected")
    }
    val plain = loadStoredSpaceMasterKeyBytes(spaceId)
    val hasValidKey = plain != null && plain.isNotEmpty()
    CoupleCryptoEngine.zeroize(plain)
    mapOf(
        "found" to hasValidKey,
        "hasKey" to hasValidKey,
        "spaceId" to spaceId,
    )
}


/**
 * 仅在用户主动添加本人第二台设备时短时导出主密钥：
 * 强校验硬件排他锁 spaceIdHash 一致且未落入解绑墓碑，导出后原生侧立即零化明文缓冲。
 */
internal fun CoupleSyncChannelController.handleExportSpaceMasterKeyForDeviceAuth(call: MethodCall): Map<String, Any?> = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId rejected")
    }
    val spaceIdHash = computeLockHash(spaceId)
    if (findPersistedUnboundTombstoneMs(spaceIdHash) != null) {
        throw ExclusiveBindingLockedException("Cannot export key for unbound space")
    }
    val activeLock = synchronized(keyStoreLock) { readExclusiveBindingLockLocked() }
    if (activeLock != null && !constantTimeEqualsAscii(activeLock.spaceIdHash, spaceIdHash)) {
        throw ExclusiveBindingLockedException("Exclusive binding lock mismatch during device auth export")
    }
    val plain = loadStoredSpaceMasterKeyBytes(spaceId)
        ?: return@withGateShared mapOf(
            "ok" to false,
            "found" to false,
            "hasKey" to false,
            "spaceId" to spaceId,
        )
    try {
        val keyB64 = CoupleCryptoEngine.encodeBase64(plain)
        val nowMs = System.currentTimeMillis()
        mapOf(
            "ok" to true,
            "found" to true,
            "hasKey" to true,
            "spaceId" to spaceId,
            "spaceIdHash" to spaceIdHash,
            "spaceKeyB64" to keyB64,
            "issuedAtMs" to nowMs,
            "expiresAtMs" to (nowMs + 10L * 60_000L),
        )
    } finally {
        CoupleCryptoEngine.zeroize(plain)
    }
}

internal fun CoupleSyncChannelController.loadStoredSpaceMasterKeyBytes(spaceId: String): ByteArray? =
    synchronized(keyStoreLock) { loadStoredSpaceMasterKeyBytesLocked(spaceId) }

internal fun CoupleSyncChannelController.loadStoredSpaceMasterKeyBytesLocked(spaceId: String): ByteArray? {
    val mode = keyPrefs.getString(spaceKeyPref(spaceId, "mode"), null) ?: return null
    val salt = keyPrefs.getString(spaceKeyPref(spaceId, "salt"), "") ?: ""
    val iv = keyPrefs.getString(spaceKeyPref(spaceId, "iv"), null) ?: return null
    val ct = keyPrefs.getString(spaceKeyPref(spaceId, "ct"), null) ?: return null
    val wrapped = WrappedSecret(mode = mode, saltBase64 = salt, ivBase64 = iv, ciphertextBase64 = ct)
    return unwrapSecretBytesLocked(wrapped)
}

internal fun CoupleSyncChannelController.loadStoredSpaceMasterKeyBytesByHash(spaceIdHash: String): ByteArray? {
    val target = spaceIdHash.trim()
    if (target.isEmpty()) return null
    return synchronized(keyStoreLock) {
        for (prefKey in keyPrefs.getAll().keys) {
            if (prefKey.startsWith("sk_") && prefKey.endsWith("_ct")) {
                val candidateSpaceId = prefKey.removePrefix("sk_").removeSuffix("_ct")
                if (candidateSpaceId.isNotEmpty() &&
                    CoupleSyncChannelSpec.isSafeSpaceId(candidateSpaceId) &&
                    constantTimeEqualsAscii(computeLockHash(candidateSpaceId), target)
                ) {
                    return@synchronized loadStoredSpaceMasterKeyBytesLocked(candidateSpaceId)
                }
            }
        }
        null
    }
}

internal fun CoupleSyncChannelController.deriveSpaceAesKey32(masterKeyMaterial: ByteArray, spaceId: String, keyVersion: Int): ByteArray =
    CoupleCryptoEngine.hkdfDeriveKey(
        ikm = masterKeyMaterial,
        salt = "withyou:v11:envelope:$spaceId:v$keyVersion".toByteArray(StandardCharsets.UTF_8),
        info = "withyou:v11:aes256gcm:$spaceId".toByteArray(StandardCharsets.UTF_8),
        length = CoupleCryptoEngine.KEY_SIZE_BYTES,
    )

internal fun CoupleSyncChannelController.deriveLegacySpaceAesKey32(masterKeyMaterial: ByteArray, keyVersion: Int): ByteArray =
    CoupleCryptoEngine.hkdfDeriveKey(
        ikm = masterKeyMaterial,
        salt = "withyou:v11:envelope:v$keyVersion".toByteArray(StandardCharsets.UTF_8),
        info = "withyou:v11:aes256gcm".toByteArray(StandardCharsets.UTF_8),
        length = CoupleCryptoEngine.KEY_SIZE_BYTES,
    )

internal fun CoupleSyncChannelController.handleClearSpaceMasterKey(call: MethodCall): Map<String, Any> = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim()
    val forceClearOrphanLock = call.argument<Boolean>("forceClearOrphanLock") == true
    val forceClearAll = call.argument<Boolean>("forceClearAll") == true
    synchronized(keyStoreLock) {
        if (spaceId.isNullOrEmpty() || spaceId == "*" || forceClearAll) {
            keyPrefs.edit().clear().commit()
            inMemoryFallbackSeed?.let { Arrays.fill(it, 0.toByte()) }
            inMemoryFallbackSeed = null
            wipeSeedVariants(appContext.filesDir, FALLBACK_SEED_FILE)
            deleteKeystoreAliasSafe()
        } else {
            if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
                throw SecurityException("Unsafe spaceId rejected")
            }
            val spaceIdHash = computeLockHash(spaceId)
            val activeLock = readExclusiveBindingLockLocked()
            val editor = keyPrefs.edit()
                .remove(spaceKeyPref(spaceId, "mode"))
                .remove(spaceKeyPref(spaceId, "salt"))
                .remove(spaceKeyPref(spaceId, "iv"))
                .remove(spaceKeyPref(spaceId, "ct"))
            val lockMatchesOrMissing = activeLock == null ||
                constantTimeEqualsAscii(activeLock.spaceIdHash, spaceIdHash)
            if (forceClearOrphanLock || lockMatchesOrMissing) {
                editor
                    .remove(LOCK_SPACE_ID_HASH_PREF)
                    .remove(LOCK_PARTNER_ID_HASH_PREF)
                    .remove(LOCK_LOCKED_AT_PREF)
                // P1-04: 显式解绑清空当前主密钥或强制清孤儿锁时，一并扫清全部残留 sk_*_ct，防止死砖死锁
                removeMatchingOrAllSpaceKeyEntriesLocked(
                    editor = editor,
                    targetSpaceIdHash = spaceIdHash,
                    removeAllSpaceKeys = true,
                )
            }
            editor.commit()
        }
    }
    val remainingLock = synchronized(keyStoreLock) { readExclusiveBindingLockLocked() }
    mapOf(
        "ok" to true,
        "locked" to (remainingLock != null),
    )
}
