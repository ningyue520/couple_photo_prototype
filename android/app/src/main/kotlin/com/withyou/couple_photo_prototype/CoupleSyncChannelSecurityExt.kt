package com.withyou.couple_photo_prototype

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.plugin.common.MethodCall
import java.io.ByteArrayInputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.util.Arrays
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.WrappedSecret
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.CloudSessionTokenRecord
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.ZeroizableByteArrayOutputStream
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.WRAP_BACKEND_PIN_PREF
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.TOMBSTONE_WRAP_BACKEND_PIN_PREF
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.CLOUD_SESSION_KEYSTORE_ALIAS
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.CLOUD_SESSION_FALLBACK_SEED_FILE
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.CLOUD_SESSION_WRAP_BACKEND_PIN_PREF
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.CLOUD_SESSION_ENTRY_PREFIX
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.CLOUD_SESSION_RECORD_FORMAT_VERSION
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.MAX_CLOUD_SESSION_FIELD_BYTES
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.MAX_CLOUD_SESSION_PAYLOAD_BYTES
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.ANDROID_KEYSTORE_PROVIDER
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.KEYSTORE_ALIAS
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.TOMBSTONE_KEYSTORE_ALIAS
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.DEVICE_REVOCATION_PREFS_NAME
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.REVOCATION_MARKER_PREFIX
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.MAX_REVOCATION_MARKERS
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.AES_GCM_TRANSFORMATION
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.GCM_TAG_BITS
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.FALLBACK_PBKDF2_ITERATIONS
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.FALLBACK_SEED_FILE
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.TOMBSTONE_FALLBACK_SEED_FILE
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.WRAP_MODE_KEYSTORE_GCM
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.WRAP_MODE_FALLBACK_PBKDF2
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.TOMBSTONE_WRAP_MODE_KEYSTORE_GCM
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.CLOUD_SESSION_WRAP_MODE_KEYSTORE_GCM
import com.withyou.couple_photo_prototype.CoupleSyncChannelController.Companion.CLOUD_SESSION_WRAP_MODE_FALLBACK_PBKDF2

internal fun CoupleSyncChannelController.validateRevocationMarkerId(raw: String, fieldName: String): String {
    val clean = raw.trim()
    require(clean.isNotEmpty() && clean.length <= 128) { "Invalid $fieldName" }
    require(!clean.contains('|') && !clean.contains('\r') && !clean.contains('\n')) {
        "Unsafe characters in $fieldName"
    }
    if (SyncSecurityGuard.isVaultOrUnsafePath(clean)) {
        throw SecurityException("Blocked unsafe $fieldName")
    }
    return clean
}

internal fun CoupleSyncChannelController.handleSaveDeviceRevocationMarker(call: MethodCall): Map<String, Any?> {
    val spaceId = validateRevocationMarkerId(
        call.argument<String>("spaceId") ?: throw IllegalArgumentException("Missing spaceId"),
        "spaceId",
    )
    val deviceId = validateRevocationMarkerId(
        call.argument<String>("deviceId") ?: throw IllegalArgumentException("Missing deviceId"),
        "deviceId",
    )
    val rawReason = call.argument<String>("reason")?.trim().orEmpty()
        .replace('\r', ' ')
        .replace('\n', ' ')
        .take(128)
    val cleanReason = rawReason.ifEmpty { "DEVICE_REVOKED" }
    val revokedAtMs = extractOptionalLongArg(call, "revokedAtMs")
        ?.takeIf { it > 0L }
        ?: System.currentTimeMillis()
    val markerKey = "$REVOCATION_MARKER_PREFIX$spaceId|$deviceId"
    val markerValue = "$revokedAtMs|$cleanReason"

    synchronized(revocationMarkerLock) {
        val allMap = revocationMarkerPrefs.getAll()
        val allEntries = allMap.entries
            .filter { it.key.startsWith(REVOCATION_MARKER_PREFIX) && it.value is String }
        val editor = revocationMarkerPrefs.edit()
        if (allEntries.size >= MAX_REVOCATION_MARKERS && !allMap.containsKey(markerKey)) {
            val oldestKey = allEntries.minByOrNull { entry ->
                (entry.value as String).substringBefore('|').toLongOrNull() ?: 0L
            }?.key
            if (oldestKey != null) {
                editor.remove(oldestKey)
            }
        }
        val committed = editor.putString(markerKey, markerValue).commit()
        if (!committed) {
            throw IOException("Failed to synchronously commit device revocation marker")
        }
    }
    return mapOf(
        "ok" to true,
        "spaceId" to spaceId,
        "deviceId" to deviceId,
        "reason" to cleanReason,
        "revokedAtMs" to revokedAtMs,
    )
}

internal fun CoupleSyncChannelController.handleLoadDeviceRevocationMarker(call: MethodCall): Map<String, Any?> {
    val rawSpaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val rawDeviceId = call.argument<String>("deviceId")?.trim().orEmpty()
    val filterSpaceId = if (rawSpaceId.isNotEmpty()) validateRevocationMarkerId(rawSpaceId, "spaceId") else ""
    val filterDeviceId = if (rawDeviceId.isNotEmpty()) validateRevocationMarkerId(rawDeviceId, "deviceId") else ""

    val matchedSpaceIds = LinkedHashSet<String>()
    var latestReason: String? = null
    var latestRevokedAtMs: Long? = null

    synchronized(revocationMarkerLock) {
        val snapshot = revocationMarkerPrefs.getAll()
        for ((k, v) in snapshot) {
            if (!k.startsWith(REVOCATION_MARKER_PREFIX)) continue
            val strVal = v as? String ?: continue
            val keyBody = k.removePrefix(REVOCATION_MARKER_PREFIX)
            val sepIdx = keyBody.indexOf('|')
            if (sepIdx <= 0 || sepIdx >= keyBody.length - 1) continue
            val entrySpaceId = keyBody.substring(0, sepIdx)
            val entryDeviceId = keyBody.substring(sepIdx + 1)
            if (filterSpaceId.isNotEmpty() && entrySpaceId != filterSpaceId) continue
            if (filterDeviceId.isNotEmpty() && entryDeviceId != filterDeviceId) continue

            matchedSpaceIds.add(entrySpaceId)
            val valSep = strVal.indexOf('|')
            val ts = if (valSep > 0) strVal.substring(0, valSep).toLongOrNull() ?: 0L else 0L
            val reason = if (valSep > 0 && valSep + 1 < strVal.length) {
                strVal.substring(valSep + 1)
            } else {
                "DEVICE_REVOKED"
            }
            if (latestRevokedAtMs == null || ts >= latestRevokedAtMs) {
                latestRevokedAtMs = ts
                latestReason = reason
            }
        }
    }

    val out = LinkedHashMap<String, Any?>()
    out["ok"] = true
    out["revoked"] = matchedSpaceIds.isNotEmpty()
    out["revokedSpaceIds"] = matchedSpaceIds.toList()
    if (latestReason != null) {
        out["reason"] = latestReason
    }
    if (latestRevokedAtMs != null) {
        out["revokedAtMs"] = latestRevokedAtMs
    }
    return out
}

internal fun CoupleSyncChannelController.handleClearDeviceRevocationMarker(call: MethodCall): Map<String, Any?> {
    val rawSpaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    val rawDeviceId = call.argument<String>("deviceId")?.trim().orEmpty()
    val spaceId = when {
        rawSpaceId.isEmpty() || rawSpaceId == "*" -> rawSpaceId
        else -> validateRevocationMarkerId(rawSpaceId, "spaceId")
    }
    val deviceId = if (rawDeviceId.isNotEmpty()) validateRevocationMarkerId(rawDeviceId, "deviceId") else ""
    val cleared = clearDeviceRevocationMarkersInternal(spaceId = spaceId, deviceId = deviceId)
    return mapOf(
        "ok" to true,
        "clearedCount" to cleared,
    )
}

internal fun CoupleSyncChannelController.clearDeviceRevocationMarkersInternal(spaceId: String, deviceId: String): Int {
    synchronized(revocationMarkerLock) {
        val prefs = appContext.getSharedPreferences(DEVICE_REVOCATION_PREFS_NAME, Context.MODE_PRIVATE)
        val allKeys = prefs.getAll().keys.filter { it.startsWith(REVOCATION_MARKER_PREFIX) }
        if (allKeys.isEmpty()) return 0
        val editor = prefs.edit()
        var removed = 0
        val clearAll = spaceId == "*" || (spaceId.isEmpty() && deviceId.isEmpty())
        for (k in allKeys) {
            if (clearAll) {
                editor.remove(k)
                removed++
            } else {
                val body = k.removePrefix(REVOCATION_MARKER_PREFIX)
                val sepIdx = body.indexOf('|')
                if (sepIdx <= 0 || sepIdx >= body.length - 1) continue
                val entrySpace = body.substring(0, sepIdx)
                val entryDevice = body.substring(sepIdx + 1)
                val matchSpace = spaceId.isEmpty() || entrySpace == spaceId
                val matchDevice = deviceId.isEmpty() || entryDevice == deviceId
                if (matchSpace && matchDevice) {
                    editor.remove(k)
                    removed++
                }
            }
        }
        if (removed > 0) {
            editor.commit()
        }
        return removed
    }
}

internal fun CoupleSyncChannelController.extractOptionalLongArg(call: MethodCall, vararg keys: String): Long? {
    for (key in keys) {
        val raw = call.argument<Any>(key) ?: continue
        return when (raw) {
            is Number -> raw.toLong()
            is String -> raw.trim().takeIf { it.isNotEmpty() }?.toLongOrNull()
                ?: throw IllegalArgumentException("Invalid numeric argument for $key")
            else -> throw IllegalArgumentException("Invalid numeric argument type for $key")
        }
    }
    return null
}

internal fun CoupleSyncChannelController.wipeSeedVariants(dir: File, baseName: String) {
    wipeFileSafe(File(dir, baseName))
    wipeFileSafe(File(dir, "$baseName.bak"))
    wipeFileSafe(File(dir, "$baseName.tmp"))
    dir.listFiles()?.forEach { child ->
        if (child.isFile && child.name.startsWith("$baseName.") && child.name.endsWith(".tmp")) {
            wipeFileSafe(child)
        }
    }
}

internal fun CoupleSyncChannelController.wipeFileSafe(file: File) {
    runCatching {
        if (file.isFile) {
            val len = file.length()
            if (len > 0L) {
                runCatching {
                    RandomAccessFile(file, "rw").use { raf ->
                        val buf = ByteArray(4096)
                        var remaining = len
                        raf.seek(0L)
                        while (remaining > 0L) {
                            val chunk = minOf(remaining, buf.size.toLong()).toInt()
                            raf.write(buf, 0, chunk)
                            remaining -= chunk.toLong()
                        }
                        runCatching { raf.fd.sync() }
                    }
                }
            }
            file.delete()
        }
    }
}

internal fun CoupleSyncChannelController.deleteKeystoreAliasSafe(alias: String = KEYSTORE_ALIAS) {
    runCatching {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
        ks.load(null)
        if (ks.containsAlias(alias)) {
            ks.deleteEntry(alias)
        }
    }
}

internal fun CoupleSyncChannelController.spaceKeyPref(spaceId: String, suffix: String): String = "sk_${spaceId}_$suffix"

internal fun CoupleSyncChannelController.wrapSecretBytesLockedImpl(plainBytes: ByteArray): WrappedSecret {
    val pinnedBackend = keyPrefs.getString(WRAP_BACKEND_PIN_PREF, null)
    val hasKeystoreProvider = runCatching {
        KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
        true
    }.getOrDefault(false)

    if (pinnedBackend == WRAP_MODE_KEYSTORE_GCM || (pinnedBackend == null && hasKeystoreProvider)) {
        val ksResult = runCatching {
            val key = getOrCreateMasterWrapKeyLocked()
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val iv = cipher.iv
            val ct = cipher.doFinal(plainBytes)
            WrappedSecret(
                mode = WRAP_MODE_KEYSTORE_GCM,
                saltBase64 = "",
                ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
                ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
            )
        }
        if (ksResult.isSuccess) {
            if (pinnedBackend == null) {
                keyPrefs.edit().putString(WRAP_BACKEND_PIN_PREF, WRAP_MODE_KEYSTORE_GCM).commit()
            }
            return ksResult.getOrThrow()
        }
        if (pinnedBackend == WRAP_MODE_KEYSTORE_GCM) {
            throw IllegalStateException(
                "AndroidKeyStore transient failure while Keystore backend is pinned; refusing silent fallback",
                ksResult.exceptionOrNull(),
            )
        }
    }

    val salt = ByteArray(16).also { secureRandom.nextBytes(it) }
    val iv = ByteArray(12).also { secureRandom.nextBytes(it) }
    val keyBytes = deriveFallbackKeyLocked(salt)
    return try {
        val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
        val ct = cipher.doFinal(plainBytes)
        if (pinnedBackend == null) {
            keyPrefs.edit().putString(WRAP_BACKEND_PIN_PREF, WRAP_MODE_FALLBACK_PBKDF2).commit()
        }
        WrappedSecret(
            mode = WRAP_MODE_FALLBACK_PBKDF2,
            saltBase64 = CoupleCryptoEngine.encodeBase64(salt),
            ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
            ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
        )
    } finally {
        Arrays.fill(keyBytes, 0.toByte())
    }
}

internal fun CoupleSyncChannelController.unwrapSecretBytesLocked(wrapped: WrappedSecret): ByteArray? {
    val iv = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ivBase64) ?: return null
    val ct = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ciphertextBase64) ?: return null
    return when (wrapped.mode) {
        WRAP_MODE_KEYSTORE_GCM -> runCatching {
            // 解包绝不调用 getOrCreate，避免别名丢失时静默生成新随机 Key 永久破坏状态诊断
            val key = getExistingMasterWrapKeyLocked() ?: return@runCatching null
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
            cipher.doFinal(ct)
        }.getOrNull()

        WRAP_MODE_FALLBACK_PBKDF2 -> runCatching {
            val salt = CoupleCryptoEngine.decodeBase64OrNull(wrapped.saltBase64) ?: return null
            val keyBytes = deriveFallbackKeyLocked(salt)
            try {
                val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
                cipher.doFinal(ct)
            } finally {
                Arrays.fill(keyBytes, 0.toByte())
            }
        }.getOrNull()

        else -> null
    }
}

internal fun CoupleSyncChannelController.getExistingMasterWrapKeyLocked(): SecretKey? {
    val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
    ks.load(null)
    return ks.getKey(KEYSTORE_ALIAS, null) as? SecretKey
}

internal fun CoupleSyncChannelController.getOrCreateMasterWrapKeyLocked(): SecretKey {
    getExistingMasterWrapKeyLocked()?.let { return it }
    val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE_PROVIDER)
    val spec = KeyGenParameterSpec.Builder(
        KEYSTORE_ALIAS,
        KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
    )
        .setKeySize(256)
        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
        .setRandomizedEncryptionRequired(true)
        .build()
    gen.init(spec)
    return gen.generateKey()
}

internal fun CoupleSyncChannelController.deriveFallbackKeyLocked(salt: ByteArray): ByteArray {
    val seed = getOrCreateFallbackSeedLocked()
    val chars = CoupleCryptoEngine.encodeBase64(seed).toCharArray()
    return try {
        val spec = PBEKeySpec(chars, salt, FALLBACK_PBKDF2_ITERATIONS, 256)
        SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
    } finally {
        Arrays.fill(seed, 0.toByte())
        Arrays.fill(chars, '\u0000')
    }
}

internal fun CoupleSyncChannelController.getOrCreateFallbackSeedLocked(): ByteArray {
    val dir = appContext.filesDir
    val file = File(dir, FALLBACK_SEED_FILE)
    if (file.isFile && file.length() == 32L) {
        val existing = runCatching { file.readBytes() }.getOrNull()
        if (existing != null && existing.size == 32) {
            inMemoryFallbackSeed = existing.copyOf()
            return existing
        }
    }
    val cached = inMemoryFallbackSeed
    if (cached != null && cached.size == 32) return cached.copyOf()
    val fresh = ByteArray(32).also { secureRandom.nextBytes(it) }
    inMemoryFallbackSeed = fresh.copyOf()
    runCatching {
        if (!dir.exists()) dir.mkdirs()
        writeBytesAtomically(file, fresh, preserveHealthyBackup = false)
    }
    return fresh
}


/**
 * P0-NET-01: 必须在持有 `tombstoneWrapLock` 内调用，专用于包装离线 410 墓碑 `unbindKey`：
 * 使用独立的 `TOMBSTONE_KEYSTORE_ALIAS` 与 `.withyou_tombstone_seed.bin`，与空间主密钥存储 100% 物理隔离。
 */
internal fun CoupleSyncChannelController.wrapTombstoneProofBytesLocked(plainBytes: ByteArray): WrappedSecret {
    val pinnedBackend = synchronized(tombstoneLock) {
        tombstonePrefs.getString(TOMBSTONE_WRAP_BACKEND_PIN_PREF, null)
    }
    val hasKeystoreProvider = runCatching {
        KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
        true
    }.getOrDefault(false)

    if (pinnedBackend == TOMBSTONE_WRAP_MODE_KEYSTORE_GCM || (pinnedBackend == null && hasKeystoreProvider)) {
        val ksResult = runCatching {
            val key = getOrCreateKeystoreWrapKeyLocked(TOMBSTONE_KEYSTORE_ALIAS)
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val iv = cipher.iv
            val ct = cipher.doFinal(plainBytes)
            WrappedSecret(
                mode = TOMBSTONE_WRAP_MODE_KEYSTORE_GCM,
                saltBase64 = "",
                ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
                ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
            )
        }
        if (ksResult.isSuccess) {
            if (pinnedBackend == null) {
                synchronized(tombstoneLock) {
                    tombstonePrefs.edit().putString(TOMBSTONE_WRAP_BACKEND_PIN_PREF, TOMBSTONE_WRAP_MODE_KEYSTORE_GCM).commit()
                }
            }
            return ksResult.getOrThrow()
        }
        if (pinnedBackend == TOMBSTONE_WRAP_MODE_KEYSTORE_GCM) {
            throw IllegalStateException(
                "AndroidKeyStore transient failure for tombstone wrap key; refusing silent fallback",
                ksResult.exceptionOrNull(),
            )
        }
    }

    val salt = ByteArray(16).also { secureRandom.nextBytes(it) }
    val iv = ByteArray(12).also { secureRandom.nextBytes(it) }
    val keyBytes = deriveTombstoneFallbackKeyLocked(salt)
    return try {
        val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
        val ct = cipher.doFinal(plainBytes)
        if (pinnedBackend == null) {
            synchronized(tombstoneLock) {
                tombstonePrefs.edit().putString(TOMBSTONE_WRAP_BACKEND_PIN_PREF, TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2).commit()
            }
        }
        WrappedSecret(
            mode = TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2,
            saltBase64 = CoupleCryptoEngine.encodeBase64(salt),
            ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
            ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
        )
    } finally {
        Arrays.fill(keyBytes, 0.toByte())
    }
}

internal fun CoupleSyncChannelController.unwrapTombstoneProofBytesLocked(wrapped: WrappedSecret): ByteArray? {
    val iv = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ivBase64) ?: return null
    val ct = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ciphertextBase64) ?: return null
    return when (wrapped.mode) {
        TOMBSTONE_WRAP_MODE_KEYSTORE_GCM -> runCatching {
            val key = getExistingKeystoreWrapKeyLocked(TOMBSTONE_KEYSTORE_ALIAS) ?: return@runCatching null
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
            cipher.doFinal(ct)
        }.getOrNull()

        TOMBSTONE_WRAP_MODE_FALLBACK_PBKDF2 -> runCatching {
            val salt = CoupleCryptoEngine.decodeBase64OrNull(wrapped.saltBase64) ?: return null
            val keyBytes = deriveTombstoneFallbackKeyLocked(salt)
            try {
                val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
                cipher.doFinal(ct)
            } finally {
                Arrays.fill(keyBytes, 0.toByte())
            }
        }.getOrNull()

        else -> null
    }
}

internal fun CoupleSyncChannelController.getExistingKeystoreWrapKeyLocked(alias: String): SecretKey? {
    val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
    ks.load(null)
    return ks.getKey(alias, null) as? SecretKey
}

internal fun CoupleSyncChannelController.getOrCreateKeystoreWrapKeyLocked(alias: String): SecretKey {
    getExistingKeystoreWrapKeyLocked(alias)?.let { return it }
    val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE_PROVIDER)
    val spec = KeyGenParameterSpec.Builder(
        alias,
        KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
    )
        .setKeySize(256)
        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
        .setRandomizedEncryptionRequired(true)
        .build()
    gen.init(spec)
    return gen.generateKey()
}

internal fun CoupleSyncChannelController.deriveTombstoneFallbackKeyLocked(salt: ByteArray): ByteArray {
    val seed = getOrCreateTombstoneFallbackSeedLocked()
    val chars = CoupleCryptoEngine.encodeBase64(seed).toCharArray()
    return try {
        val spec = PBEKeySpec(chars, salt, FALLBACK_PBKDF2_ITERATIONS, 256)
        SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
    } finally {
        Arrays.fill(seed, 0.toByte())
        Arrays.fill(chars, '\u0000')
    }
}

internal fun CoupleSyncChannelController.getOrCreateTombstoneFallbackSeedLocked(): ByteArray {
    val dir = appContext.filesDir
    val file = File(dir, TOMBSTONE_FALLBACK_SEED_FILE)
    if (file.isFile && file.length() == 32L) {
        val existing = runCatching { file.readBytes() }.getOrNull()
        if (existing != null && existing.size == 32) {
            inMemoryTombstoneFallbackSeed = existing.copyOf()
            return existing
        }
    }
    val cached = inMemoryTombstoneFallbackSeed
    if (cached != null && cached.size == 32) return cached.copyOf()
    val fresh = ByteArray(32).also { secureRandom.nextBytes(it) }
    inMemoryTombstoneFallbackSeed = fresh.copyOf()
    runCatching {
        if (!dir.exists()) dir.mkdirs()
        writeBytesAtomically(file, fresh, preserveHealthyBackup = false)
    }
    return fresh
}

internal fun CoupleSyncChannelController.cloudSessionPref(spaceIdHash: String, suffix: String): String =
    "${CLOUD_SESSION_ENTRY_PREFIX}${spaceIdHash}_$suffix"

internal fun CoupleSyncChannelController.buildCloudSessionAad(spaceIdHash: String): ByteArray =
    "withyou:v11.8:cloud-session:$spaceIdHash".toByteArray(StandardCharsets.UTF_8)

internal fun CoupleSyncChannelController.encodeCloudSessionRecord(record: CloudSessionTokenRecord): ByteArray {
    val baos = ZeroizableByteArrayOutputStream(512)
    return try {
        val dos = DataOutputStream(baos)
        dos.writeByte('W'.code)
        dos.writeByte('C'.code)
        dos.writeByte('S'.code)
        dos.writeByte(CLOUD_SESSION_RECORD_FORMAT_VERSION)

        fun writeUtf8Field(fieldName: String, value: String) {
            val bytes = value.toByteArray(StandardCharsets.UTF_8)
            try {
                if (bytes.size > MAX_CLOUD_SESSION_FIELD_BYTES) {
                    throw IllegalArgumentException("Cloud session field $fieldName exceeds size limit")
                }
                dos.writeInt(bytes.size)
                dos.write(bytes)
            } finally {
                Arrays.fill(bytes, 0.toByte())
            }
        }

        writeUtf8Field("spaceId", record.spaceId)
        writeUtf8Field("memberId", record.memberId)
        writeUtf8Field("deviceId", record.deviceId)
        writeUtf8Field("baseUrl", record.baseUrl)
        writeUtf8Field("accessToken", record.accessToken)
        writeUtf8Field("refreshToken", record.refreshToken)
        dos.writeLong(record.accessTokenExpiresAtMs)
        dos.writeLong(record.refreshTokenExpiresAtMs)
        dos.flush()

        val encoded = baos.toByteArray()
        if (encoded.size > MAX_CLOUD_SESSION_PAYLOAD_BYTES) {
            CoupleCryptoEngine.zeroize(encoded)
            throw IllegalArgumentException("Cloud session payload exceeds size limit")
        }
        encoded
    } finally {
        baos.zeroizeInternalBuffer()
    }
}

internal fun CoupleSyncChannelController.decodeCloudSessionRecordOrNull(plainBytes: ByteArray): CloudSessionTokenRecord? {
    if (plainBytes.size < 4 + 6 * 4 + 2 * 8 || plainBytes.size > MAX_CLOUD_SESSION_PAYLOAD_BYTES) {
        return null
    }
    if (plainBytes[0] != 'W'.code.toByte() ||
        plainBytes[1] != 'C'.code.toByte() ||
        plainBytes[2] != 'S'.code.toByte() ||
        (plainBytes[3].toInt() and 0xFF) != CLOUD_SESSION_RECORD_FORMAT_VERSION
    ) {
        return null
    }
    return runCatching {
        val bais = ByteArrayInputStream(plainBytes, 4, plainBytes.size - 4)
        val dis = DataInputStream(bais)

        fun readUtf8Field(): String {
            val len = dis.readInt()
            if (len < 0 || len > MAX_CLOUD_SESSION_FIELD_BYTES || len > bais.available()) {
                throw IOException("Malformed cloud session field length")
            }
            val buf = ByteArray(len)
            try {
                dis.readFully(buf)
                return String(buf, StandardCharsets.UTF_8)
            } finally {
                Arrays.fill(buf, 0.toByte())
            }
        }

        val spaceId = readUtf8Field()
        val memberId = readUtf8Field()
        val deviceId = readUtf8Field()
        val baseUrl = readUtf8Field()
        val accessToken = readUtf8Field()
        val refreshToken = readUtf8Field()
        val accessTokenExpiresAtMs = dis.readLong()
        val refreshTokenExpiresAtMs = dis.readLong()
        if (bais.available() != 0) {
            return@runCatching null
        }
        CloudSessionTokenRecord(
            spaceId = spaceId,
            memberId = memberId,
            deviceId = deviceId,
            baseUrl = baseUrl,
            accessToken = accessToken,
            refreshToken = refreshToken,
            accessTokenExpiresAtMs = accessTokenExpiresAtMs,
            refreshTokenExpiresAtMs = refreshTokenExpiresAtMs,
        )
    }.getOrNull()
}


/**
 * 必须在单线程 FIFO `snapshotExecutor` 内执行：
 * 加密持久化指定 `spaceId` 的云端会话凭据，使用同步 `.commit()` 落盘，严防 refresh token rotation 并发乱序写回旧 token。
 */
internal fun CoupleSyncChannelController.handleSaveCloudSessionTokens(call: MethodCall): Boolean = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    if (spaceId.isEmpty()) {
        throw IllegalArgumentException("Missing spaceId")
    }
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId rejected")
    }
    val memberId = call.argument<String>("memberId")?.trim().orEmpty()
    val deviceId = call.argument<String>("deviceId")?.trim().orEmpty()
    val baseUrl = CoupleSyncChannelSpec.normalizeCloudSessionBaseUrl(call.argument<String>("baseUrl"))
    val accessToken = call.argument<String>("accessToken")?.trim().orEmpty()
    val refreshToken = call.argument<String>("refreshToken")?.trim().orEmpty()
    val accessTokenExpiresAtMs = call.argument<Number>("accessTokenExpiresAtMs")?.toLong() ?: 0L
    val refreshTokenExpiresAtMs = call.argument<Number>("refreshTokenExpiresAtMs")?.toLong() ?: 0L

    val record = CloudSessionTokenRecord(
        spaceId = spaceId,
        memberId = memberId,
        deviceId = deviceId,
        baseUrl = baseUrl,
        accessToken = accessToken,
        refreshToken = refreshToken,
        accessTokenExpiresAtMs = accessTokenExpiresAtMs,
        refreshTokenExpiresAtMs = refreshTokenExpiresAtMs,
    )
    val plainBytes = encodeCloudSessionRecord(record)
    val spaceIdHash = computeLockHash(spaceId)
    val aad = buildCloudSessionAad(spaceIdHash)
    try {
        synchronized(cloudSessionLock) {
            val pinnedBackend = cloudSessionPrefs.getString(CLOUD_SESSION_WRAP_BACKEND_PIN_PREF, null)
            val wrapped = wrapCloudSessionBytesLocked(plainBytes, aad, pinnedBackend)
            val editor = cloudSessionPrefs.edit()
                .putString(cloudSessionPref(spaceIdHash, "mode"), wrapped.mode)
                .putString(cloudSessionPref(spaceIdHash, "salt"), wrapped.saltBase64)
                .putString(cloudSessionPref(spaceIdHash, "iv"), wrapped.ivBase64)
                .putString(cloudSessionPref(spaceIdHash, "ct"), wrapped.ciphertextBase64)
            if (pinnedBackend == null) {
                editor.putString(CLOUD_SESSION_WRAP_BACKEND_PIN_PREF, wrapped.mode)
            }
            val committed = editor.commit()
            if (!committed) {
                throw IOException("Failed to synchronously commit cloud session tokens")
            }
            true
        }
    } finally {
        CoupleCryptoEngine.zeroize(plainBytes)
    }
}


/**
 * 解密读取指定 `spaceId` 的云端会话凭据：
 * - 记录不存在、解密失败、或调用方提供了非空 `baseUrl`/`deviceId` 与存档不匹配时返回 `null`；
 * - `baseUrl` 规范化去尾斜杠并忽略 scheme/host 大小写比较。
 */
internal fun CoupleSyncChannelController.handleLoadCloudSessionTokens(call: MethodCall): Map<String, Any?>? = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    if (spaceId.isEmpty()) {
        return@withGateShared null
    }
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId rejected")
    }
    val expectedBaseUrl = CoupleSyncChannelSpec.normalizeCloudSessionBaseUrl(call.argument<String>("baseUrl"))
    val expectedDeviceId = call.argument<String>("deviceId")?.trim().orEmpty()
    val spaceIdHash = computeLockHash(spaceId)
    val aad = buildCloudSessionAad(spaceIdHash)

    val plainBytes = synchronized(cloudSessionLock) {
        val mode = cloudSessionPrefs.getString(cloudSessionPref(spaceIdHash, "mode"), null)
            ?: return@synchronized null
        val salt = cloudSessionPrefs.getString(cloudSessionPref(spaceIdHash, "salt"), "") ?: ""
        val iv = cloudSessionPrefs.getString(cloudSessionPref(spaceIdHash, "iv"), null)
            ?: return@synchronized null
        val ct = cloudSessionPrefs.getString(cloudSessionPref(spaceIdHash, "ct"), null)
            ?: return@synchronized null
        val pinnedBackend = cloudSessionPrefs.getString(CLOUD_SESSION_WRAP_BACKEND_PIN_PREF, null)
        val wrapped = WrappedSecret(
            mode = mode,
            saltBase64 = salt,
            ivBase64 = iv,
            ciphertextBase64 = ct,
        )
        unwrapCloudSessionBytesLocked(wrapped, aad, pinnedBackend)
    } ?: return@withGateShared null

    val record = try {
        decodeCloudSessionRecordOrNull(plainBytes)
    } finally {
        CoupleCryptoEngine.zeroize(plainBytes)
    } ?: return@withGateShared null

    if (record.spaceId != spaceId) {
        return@withGateShared null
    }
    if (expectedBaseUrl.isNotEmpty() &&
        CoupleSyncChannelSpec.normalizeCloudSessionBaseUrl(record.baseUrl) != expectedBaseUrl
    ) {
        return@withGateShared null
    }
    if (expectedDeviceId.isNotEmpty() && record.deviceId != expectedDeviceId) {
        return@withGateShared null
    }

    mapOf(
        "spaceId" to record.spaceId,
        "memberId" to record.memberId,
        "deviceId" to record.deviceId,
        "baseUrl" to record.baseUrl,
        "accessToken" to record.accessToken,
        "refreshToken" to record.refreshToken,
        "accessTokenExpiresAtMs" to record.accessTokenExpiresAtMs,
        "refreshTokenExpiresAtMs" to record.refreshTokenExpiresAtMs,
    )
}


/**
 * 清理云端会话安全存储：
 * - `spaceId` 为空或 `"*"` 时清空整个 `CLOUD_SESSION_PREFS_NAME`、删除独立 Keystore Alias 并物理覆写擦除 fallback seed；
 * - 否则删除指定 `spaceId` 条目，若删除后已无剩余条目也一并完整清理。
 */
internal fun CoupleSyncChannelController.handleClearCloudSessionTokens(call: MethodCall): Boolean = withGateShared {
    val spaceId = call.argument<String>("spaceId")?.trim().orEmpty()
    if (spaceId.isEmpty() || spaceId == "*") {
        clearAllCloudSessionTokensInternal()
        return@withGateShared true
    }
    if (!CoupleSyncChannelSpec.isSafeSpaceId(spaceId)) {
        throw SecurityException("Unsafe spaceId rejected")
    }
    val spaceIdHash = computeLockHash(spaceId)
    synchronized(cloudSessionLock) {
        val committed = cloudSessionPrefs.edit()
            .remove(cloudSessionPref(spaceIdHash, "mode"))
            .remove(cloudSessionPref(spaceIdHash, "salt"))
            .remove(cloudSessionPref(spaceIdHash, "iv"))
            .remove(cloudSessionPref(spaceIdHash, "ct"))
            .commit()
        if (!committed) {
            throw IOException("Failed to synchronously clear cloud session tokens")
        }
        val hasRemainingEntries = cloudSessionPrefs.getAll().keys.any {
            it.startsWith(CLOUD_SESSION_ENTRY_PREFIX)
        }
        if (!hasRemainingEntries) {
            runCatching { cloudSessionPrefs.edit().clear().commit() }
            readCloudSessionFallbackSeed()?.let { Arrays.fill(it, 0.toByte()) }
            writeCloudSessionFallbackSeed(null)
            wipeSeedVariants(appContext.filesDir, CLOUD_SESSION_FALLBACK_SEED_FILE)
            deleteKeystoreAliasSafe(CLOUD_SESSION_KEYSTORE_ALIAS)
        }
    }
    true
}

internal fun CoupleSyncChannelController.clearAllCloudSessionTokensInternal() {
    synchronized(cloudSessionLock) {
        runCatching { cloudSessionPrefs.edit().clear().commit() }
        readCloudSessionFallbackSeed()?.let { Arrays.fill(it, 0.toByte()) }
        writeCloudSessionFallbackSeed(null)
        wipeSeedVariants(appContext.filesDir, CLOUD_SESSION_FALLBACK_SEED_FILE)
        deleteKeystoreAliasSafe(CLOUD_SESSION_KEYSTORE_ALIAS)
    }
}


/**
 * 必须在持有 `cloudSessionLock` 内调用：
 * - 已锁定 Keystore 后端的设备遇瞬态异常直接抛错，绝不静默降级到沙盒 PBKDF2；
 * - 仅在无 AndroidKeyStore Provider（如纯 JVM 单测或极端无 Keystore ROM）或首次 Keystore 不可用时受控降级。
 */
internal fun CoupleSyncChannelController.wrapCloudSessionBytesLocked(

    plainBytes: ByteArray,

    aad: ByteArray,

    pinnedBackend: String?,
): WrappedSecret {
    val hasKeystoreProvider = runCatching {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
        ks.load(null)
        true
    }.getOrDefault(false)

    if (pinnedBackend == CLOUD_SESSION_WRAP_MODE_KEYSTORE_GCM ||
        (pinnedBackend == null && hasKeystoreProvider)
    ) {
        val ksResult = runCatching {
            val key = getOrCreateCloudSessionKeystoreKeyLocked()
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, key)
            if (aad.isNotEmpty()) {
                cipher.updateAAD(aad)
            }
            val iv = cipher.iv
            val ct = cipher.doFinal(plainBytes)
            WrappedSecret(
                mode = CLOUD_SESSION_WRAP_MODE_KEYSTORE_GCM,
                saltBase64 = "",
                ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
                ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
            )
        }
        if (ksResult.isSuccess) {
            return ksResult.getOrThrow()
        }
        if (pinnedBackend == CLOUD_SESSION_WRAP_MODE_KEYSTORE_GCM) {
            throw IllegalStateException(
                "AndroidKeyStore transient failure for cloud session wrap key; refusing silent fallback",
                ksResult.exceptionOrNull(),
            )
        }
    }

    val salt = ByteArray(16).also { secureRandom.nextBytes(it) }
    val iv = ByteArray(12).also { secureRandom.nextBytes(it) }
    val keyBytes = deriveCloudSessionFallbackKeyLocked(salt, createSeedIfMissing = true)
        ?: throw IOException("Unable to derive cloud session fallback key")
    return try {
        val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
        if (aad.isNotEmpty()) {
            cipher.updateAAD(aad)
        }
        val ct = cipher.doFinal(plainBytes)
        WrappedSecret(
            mode = CLOUD_SESSION_WRAP_MODE_FALLBACK_PBKDF2,
            saltBase64 = CoupleCryptoEngine.encodeBase64(salt),
            ivBase64 = CoupleCryptoEngine.encodeBase64(iv),
            ciphertextBase64 = CoupleCryptoEngine.encodeBase64(ct),
        )
    } finally {
        Arrays.fill(keyBytes, 0.toByte())
    }
}

internal fun CoupleSyncChannelController.unwrapCloudSessionBytesLocked(

    wrapped: WrappedSecret,

    aad: ByteArray,

    pinnedBackend: String?,
): ByteArray? {
    if (pinnedBackend != null && wrapped.mode != pinnedBackend) return null
    val iv = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ivBase64) ?: return null
    val ct = CoupleCryptoEngine.decodeBase64OrNull(wrapped.ciphertextBase64) ?: return null
    return when (wrapped.mode) {
        CLOUD_SESSION_WRAP_MODE_KEYSTORE_GCM -> runCatching {
            val key = getExistingKeystoreWrapKeyLocked(CLOUD_SESSION_KEYSTORE_ALIAS) ?: return@runCatching null
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(GCM_TAG_BITS, iv))
            if (aad.isNotEmpty()) {
                cipher.updateAAD(aad)
            }
            cipher.doFinal(ct)
        }.getOrNull()

        CLOUD_SESSION_WRAP_MODE_FALLBACK_PBKDF2 -> runCatching {
            val salt = CoupleCryptoEngine.decodeBase64OrNull(wrapped.saltBase64)
                ?.takeIf { it.isNotEmpty() }
                ?: return@runCatching null
            val keyBytes = deriveCloudSessionFallbackKeyLocked(salt, createSeedIfMissing = false)
                ?: return@runCatching null
            try {
                val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
                cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(keyBytes, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
                if (aad.isNotEmpty()) {
                    cipher.updateAAD(aad)
                }
                cipher.doFinal(ct)
            } finally {
                Arrays.fill(keyBytes, 0.toByte())
            }
        }.getOrNull()

        else -> null
    }
}

internal fun CoupleSyncChannelController.getOrCreateCloudSessionKeystoreKeyLocked(): SecretKey {
    val ks = KeyStore.getInstance(ANDROID_KEYSTORE_PROVIDER)
    ks.load(null)
    if (ks.containsAlias(CLOUD_SESSION_KEYSTORE_ALIAS)) {
        return (ks.getKey(CLOUD_SESSION_KEYSTORE_ALIAS, null) as? SecretKey)
            ?: throw IOException("Existing Keystore alias $CLOUD_SESSION_KEYSTORE_ALIAS is temporarily unreadable; refusing overwrite")
    }
    val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE_PROVIDER)
    val spec = KeyGenParameterSpec.Builder(
        CLOUD_SESSION_KEYSTORE_ALIAS,
        KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
    )
        .setKeySize(256)
        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
        .setRandomizedEncryptionRequired(true)
        .build()
    gen.init(spec)
    return gen.generateKey()
}

internal fun CoupleSyncChannelController.deriveCloudSessionFallbackKeyLocked(salt: ByteArray, createSeedIfMissing: Boolean): ByteArray? {
    val seed = getCloudSessionFallbackSeedLocked(createIfMissing = createSeedIfMissing) ?: return null
    val chars = CoupleCryptoEngine.encodeBase64(seed).toCharArray()
    return try {
        val spec = PBEKeySpec(chars, salt, FALLBACK_PBKDF2_ITERATIONS, 256)
        SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
    } finally {
        Arrays.fill(seed, 0.toByte())
        Arrays.fill(chars, '\u0000')
    }
}

internal fun CoupleSyncChannelController.getCloudSessionFallbackSeedLocked(createIfMissing: Boolean): ByteArray? {
    val dir = appContext.filesDir
    val file = File(dir, CLOUD_SESSION_FALLBACK_SEED_FILE)
    if (file.isFile && file.length() == 32L) {
        val existing = runCatching { file.readBytes() }.getOrNull()
        if (existing != null && existing.size == 32) {
            readCloudSessionFallbackSeed()?.let { Arrays.fill(it, 0.toByte()) }
            writeCloudSessionFallbackSeed(existing.copyOf())
            return existing
        }
    }
    val cached = readCloudSessionFallbackSeed()
    if (cached != null && cached.size == 32) return cached.copyOf()
    if (!createIfMissing) return null
    val fresh = ByteArray(32).also { secureRandom.nextBytes(it) }
    if (!dir.exists()) dir.mkdirs()
    writeBytesAtomically(file, fresh, preserveHealthyBackup = false)
    readCloudSessionFallbackSeed()?.let { Arrays.fill(it, 0.toByte()) }
    writeCloudSessionFallbackSeed(fresh.copyOf())
    return fresh
}
