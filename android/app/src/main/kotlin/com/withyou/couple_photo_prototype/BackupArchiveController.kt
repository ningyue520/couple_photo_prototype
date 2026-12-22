package com.withyou.couple_photo_prototype

import android.app.Activity
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import java.lang.reflect.Method
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.text.SimpleDateFormat
import java.util.Arrays
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ExecutorService
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.KeyGenerator
import javax.crypto.Mac
import javax.crypto.SecretKey
import javax.crypto.spec.SecretKeySpec

/**
 * R1-S-17: 加密整库备份（WYE1）错口令防爆破持久化冷却存储（按加密文件头盐/指纹索引）：
 * - 以 `sha256("backup_throttle_v1|" || salt || baseNonce || keyCheckCiphertext)` 绑定具体加密归档，
 *   重选同一文件、取消后重开会话或重启应用均无法清零冷却计数器；
 * - 磁盘状态文件受 HMAC-SHA256 完整性校验保护（Android 真机优先 AndroidKeyStore，JVM 单测/降级走私有 32B 随机种子），
 *   检测到手工篡改立即 Fail-Closed 施加惩罚冷却；
 * - 结合单调时钟 `elapsedRealtimeMs` 与 `bootCount` 双锚点，阻断系统挂钟回拨绕过冷却。
 */
internal object BackupPassphraseThrottleStore {
    private const val FILE_NAME = ".withyou_backup_passphrase_throttle_v1.dat"
    private const val SEED_FILE_NAME = ".withyou_backup_throttle_seed.bin"
    private const val HEADER_V1_LEGACY = "V1"
    private const val HEADER_V1_KS = "V1|ks"
    private const val HEADER_V1_FB = "V1|fb"
    private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
    private const val KEYSTORE_ALIAS = "withyou_backup_throttle_hmac_v1"
    private const val HMAC_ALG = "HmacSHA256"
    private const val MAX_ENTRIES = 64
    private const val FREE_ATTEMPTS = 3
    private const val MAX_COOLDOWN_MS = 300_000L
    private const val TAMPER_PENALTY_COOLDOWN_MS = 10_000L
    private const val CLOCK_ROLLBACK_GRACE_MS = 5_000L
    private val HEX_64_REGEX = Regex("^[0-9a-f]{64}$")
    private val HEX_CHARS = "0123456789abcdef".toCharArray()

    internal enum class KeystoreLookupStatus {
        AVAILABLE,
        KEY_MISSING,
        TRANSIENT_UNAVAILABLE,
    }

    internal data class KeystoreKeyLookup(
        val status: KeystoreLookupStatus,
        val key: SecretKey?,
    )

    @Volatile
    internal var keystoreLookupHookForTests: ((createIfMissing: Boolean) -> KeystoreKeyLookup)? = null

    data class ThrottleEntry(
        val fingerprint: String,
        val consecutiveFailures: Int,
        val lockoutUntilWallMs: Long,
        val lastAttemptWallMs: Long,
        val monoDeadlineMs: Long,
        val bootCount: Int,
        val cooldownDurationMs: Long,
    )

    private val lock = Any()
    private val inMemoryCache = LinkedHashMap<String, ThrottleEntry>(16, 0.75f, true)
    private val secureRandom = SecureRandom()

    fun computeHeaderFingerprint(header: Wye1CryptoStream.Wye1HeaderInfo): String {
        val md = MessageDigest.getInstance("SHA-256")
        md.update("backup_throttle_v1|".toByteArray(StandardCharsets.UTF_8))
        md.update(header.salt)
        md.update('|'.code.toByte())
        md.update(header.baseNonce)
        md.update('|'.code.toByte())
        md.update(header.keyCheckCiphertext)
        return bytesToLowerHex(md.digest())
    }

    fun computeFileFingerprintOrNull(file: File): String? {
        if (!file.isFile || !Wye1CryptoStream.isWye1File(file)) return null
        return try {
            computeHeaderFingerprint(Wye1CryptoStream.readHeader(file))
        } catch (_: Throwable) {
            null
        }
    }

    fun checkCooldownRemainingMs(
        filesDir: File,
        fingerprint: String,
        nowWallMs: Long = System.currentTimeMillis(),
        nowMonoMs: Long = readMonotonicNowMs(),
        currentBootCount: Int = -1,
    ): Long {
        val fp = normalizeFingerprintOrNull(fingerprint) ?: return 0L
        synchronized(lock) {
            val loaded = loadVerifiedEntriesLocked(filesDir)
            if (loaded.keystoreTransientUnavailable) {
                val mem = inMemoryCache[fp]
                val memRem = if (mem != null) {
                    computeEffectiveRemainingMs(mem, nowWallMs, nowMonoMs, currentBootCount)
                } else {
                    0L
                }
                val diskEntry = loaded.entries[fp]
                val diskRem = if (diskEntry != null) {
                    computeEffectiveRemainingMs(diskEntry, nowWallMs, nowMonoMs, currentBootCount)
                } else {
                    0L
                }
                return maxOf(memRem, diskRem)
            }
            if (loaded.tampered) {
                val mem = inMemoryCache[fp]
                val memRem = if (mem != null) {
                    computeEffectiveRemainingMs(mem, nowWallMs, nowMonoMs, currentBootCount)
                } else {
                    0L
                }
                val penaltyMs = maxOf(memRem, TAMPER_PENALTY_COOLDOWN_MS).coerceAtMost(MAX_COOLDOWN_MS)
                val healedFailures = maxOf(mem?.consecutiveFailures ?: 0, FREE_ATTEMPTS)
                val penaltyEntry = ThrottleEntry(
                    fingerprint = fp,
                    consecutiveFailures = healedFailures,
                    lockoutUntilWallMs = nowWallMs + penaltyMs,
                    lastAttemptWallMs = nowWallMs,
                    monoDeadlineMs = nowMonoMs + penaltyMs,
                    bootCount = currentBootCount,
                    cooldownDurationMs = penaltyMs,
                )
                val healed = LinkedHashMap(inMemoryCache)
                healed.remove(fp)
                healed[fp] = penaltyEntry
                trimToMax(healed)
                inMemoryCache.clear()
                inMemoryCache.putAll(healed)
                persistEntriesLocked(filesDir, healed)
                return penaltyMs
            }
            val merged = mergeEntriesLocked(loaded.entries)
            val entry = merged[fp] ?: return 0L
            return computeEffectiveRemainingMs(entry, nowWallMs, nowMonoMs, currentBootCount)
        }
    }

    fun recordFailure(
        filesDir: File,
        fingerprint: String,
        nowWallMs: Long = System.currentTimeMillis(),
        nowMonoMs: Long = readMonotonicNowMs(),
        currentBootCount: Int = -1,
    ): Long {
        val fp = normalizeFingerprintOrNull(fingerprint) ?: return 0L
        synchronized(lock) {
            val loaded = loadVerifiedEntriesLocked(filesDir)
            val merged = if (loaded.tampered) {
                LinkedHashMap(inMemoryCache)
            } else {
                mergeEntriesLocked(loaded.entries)
            }
            val prev = merged[fp]
            val nextFailures = ((prev?.consecutiveFailures ?: if (loaded.tampered) FREE_ATTEMPTS else 0) + 1)
                .coerceAtMost(1000)
            val penaltySteps = (nextFailures - FREE_ATTEMPTS).coerceAtLeast(0)
            val cooldownMs = if (penaltySteps <= 0) {
                0L
            } else {
                val shift = (penaltySteps - 1).coerceAtMost(8)
                minOf(MAX_COOLDOWN_MS, 2_000L shl shift)
            }
            val entry = ThrottleEntry(
                fingerprint = fp,
                consecutiveFailures = nextFailures,
                lockoutUntilWallMs = if (cooldownMs > 0L) nowWallMs + cooldownMs else 0L,
                lastAttemptWallMs = nowWallMs,
                monoDeadlineMs = if (cooldownMs > 0L) nowMonoMs + cooldownMs else 0L,
                bootCount = currentBootCount,
                cooldownDurationMs = cooldownMs,
            )
            merged.remove(fp)
            merged[fp] = entry
            trimToMax(merged)
            inMemoryCache.clear()
            inMemoryCache.putAll(merged)
            persistEntriesLocked(filesDir, merged)
            return cooldownMs
        }
    }

    fun clearOnSuccess(filesDir: File, fingerprint: String) {
        val fp = normalizeFingerprintOrNull(fingerprint) ?: return
        synchronized(lock) {
            val loaded = loadVerifiedEntriesLocked(filesDir)
            val merged = if (loaded.tampered) LinkedHashMap(inMemoryCache) else mergeEntriesLocked(loaded.entries)
            val removed = merged.remove(fp) != null
            inMemoryCache.remove(fp)
            if (removed || loaded.tampered) {
                persistEntriesLocked(filesDir, merged)
            }
        }
    }

    internal fun clearInMemoryForTestsOnly() {
        synchronized(lock) {
            inMemoryCache.clear()
        }
    }

    internal fun readMonotonicNowMs(): Long {
        return try {
            val cls = Class.forName("android.os.SystemClock")
            val m = cls.getMethod("elapsedRealtime")
            val v = m.invoke(null) as? Long
            if (v != null && v > 0L) v else System.nanoTime() / 1_000_000L
        } catch (_: Throwable) {
            System.nanoTime() / 1_000_000L
        }
    }

    internal fun readBootCountReflectively(activity: Activity): Int {
        return try {
            val resolverCls = Class.forName("android.content.ContentResolver")
            val globalCls = Class.forName("android.provider.Settings\$Global")
            val getIntMethod = globalCls.getMethod(
                "getInt",
                resolverCls,
                String::class.java,
                Int::class.javaPrimitiveType,
            )
            val res = getIntMethod.invoke(null, activity.contentResolver, "boot_count", -1) as? Int
            res ?: -1
        } catch (_: Throwable) {
            -1
        }
    }

    internal fun computeEffectiveRemainingMs(
        entry: ThrottleEntry,
        nowWallMs: Long,
        nowMonoMs: Long,
        currentBootCount: Int,
    ): Long {
        if (entry.cooldownDurationMs <= 0L) return 0L
        val wallRemaining = (entry.lockoutUntilWallMs - nowWallMs).coerceIn(0L, MAX_COOLDOWN_MS)
        val wallRolledBack = entry.lastAttemptWallMs > 0L &&
            (nowWallMs + CLOCK_ROLLBACK_GRACE_MS < entry.lastAttemptWallMs)
        val sameBootKnown = entry.bootCount >= 0 && currentBootCount >= 0 && entry.bootCount == currentBootCount
        val rebooted = entry.bootCount >= 0 && currentBootCount >= 0 && entry.bootCount != currentBootCount
        val monoRemaining = when {
            rebooted -> 0L
            sameBootKnown && entry.monoDeadlineMs > 0L ->
                (entry.monoDeadlineMs - nowMonoMs).coerceIn(0L, MAX_COOLDOWN_MS)
            entry.bootCount < 0 && currentBootCount < 0 && entry.monoDeadlineMs > 0L -> {
                val delta = entry.monoDeadlineMs - nowMonoMs
                if (delta in 1L..(MAX_COOLDOWN_MS + 60_000L)) delta.coerceAtMost(MAX_COOLDOWN_MS) else 0L
            }
            else -> 0L
        }
        return when {
            wallRolledBack -> maxOf(monoRemaining, entry.cooldownDurationMs.coerceAtMost(MAX_COOLDOWN_MS))
            sameBootKnown -> maxOf(monoRemaining, wallRemaining)
            else -> maxOf(monoRemaining, wallRemaining)
        }
    }

    private data class LoadOutcome(
        val entries: LinkedHashMap<String, ThrottleEntry>,
        val tampered: Boolean,
        val keystoreTransientUnavailable: Boolean = false,
    )

    private fun normalizeFingerprintOrNull(raw: String?): String? {
        val clean = raw?.trim()?.lowercase(Locale.US).orEmpty()
        return if (clean.length == 64 && HEX_64_REGEX.matches(clean)) clean else null
    }

    private fun mergeEntriesLocked(disk: LinkedHashMap<String, ThrottleEntry>): LinkedHashMap<String, ThrottleEntry> {
        val merged = LinkedHashMap<String, ThrottleEntry>(disk)
        for ((fp, memEntry) in inMemoryCache) {
            val diskEntry = merged[fp]
            if (diskEntry == null ||
                memEntry.consecutiveFailures > diskEntry.consecutiveFailures ||
                memEntry.lockoutUntilWallMs > diskEntry.lockoutUntilWallMs ||
                memEntry.monoDeadlineMs > diskEntry.monoDeadlineMs
            ) {
                merged[fp] = memEntry
            }
        }
        trimToMax(merged)
        inMemoryCache.clear()
        inMemoryCache.putAll(merged)
        return merged
    }

    private fun trimToMax(map: LinkedHashMap<String, ThrottleEntry>) {
        while (map.size > MAX_ENTRIES) {
            val eldest = map.entries.minByOrNull { it.value.lastAttemptWallMs }?.key ?: break
            map.remove(eldest)
        }
    }

    private fun canonicalizeEntries(
        entries: Map<String, ThrottleEntry>,
        headerTag: String,
    ): String {
        val sb = StringBuilder(256)
        sb.append(headerTag).append('\n')
        for (fp in entries.keys.sorted()) {
            val e = entries[fp] ?: continue
            sb.append(e.fingerprint).append('|')
                .append(e.consecutiveFailures).append('|')
                .append(e.lockoutUntilWallMs).append('|')
                .append(e.lastAttemptWallMs).append('|')
                .append(e.monoDeadlineMs).append('|')
                .append(e.bootCount).append('|')
                .append(e.cooldownDurationMs).append('\n')
        }
        return sb.toString()
    }

    private fun loadVerifiedEntriesLocked(filesDir: File): LoadOutcome {
        val file = File(filesDir, FILE_NAME)
        if (!file.isFile) {
            return LoadOutcome(LinkedHashMap(), tampered = false)
        }
        return try {
            val text = file.readText(StandardCharsets.UTF_8)
            val lines = text.split('\n').map { it.trimEnd('\r') }.filter { it.isNotEmpty() }
            if (lines.size < 2 || !lines.last().startsWith("MAC|")) {
                return LoadOutcome(LinkedHashMap(), tampered = true)
            }
            val headerTag = lines.first()
            if (headerTag != HEADER_V1_KS && headerTag != HEADER_V1_FB && headerTag != HEADER_V1_LEGACY) {
                return LoadOutcome(LinkedHashMap(), tampered = true)
            }
            val actualMac = lines.last().removePrefix("MAC|").trim().lowercase(Locale.US)
            if (!HEX_64_REGEX.matches(actualMac)) {
                return LoadOutcome(LinkedHashMap(), tampered = true)
            }
            val parsed = LinkedHashMap<String, ThrottleEntry>()
            for (i in 1 until lines.size - 1) {
                val parts = lines[i].split('|')
                if (parts.size != 7) return LoadOutcome(LinkedHashMap(), tampered = true)
                val fp = normalizeFingerprintOrNull(parts[0]) ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val failures = parts[1].toIntOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val lockoutUntil = parts[2].toLongOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val lastAttempt = parts[3].toLongOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val monoDeadline = parts[4].toLongOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val bootCount = parts[5].toIntOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val cooldownDur = parts[6].toLongOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                if (failures < 0 || cooldownDur < 0L) return LoadOutcome(LinkedHashMap(), tampered = true)
                parsed[fp] = ThrottleEntry(
                    fingerprint = fp,
                    consecutiveFailures = failures,
                    lockoutUntilWallMs = lockoutUntil,
                    lastAttemptWallMs = lastAttempt,
                    monoDeadlineMs = monoDeadline,
                    bootCount = bootCount,
                    cooldownDurationMs = cooldownDur,
                )
            }
            val payloadBytes = canonicalizeEntries(parsed, headerTag).toByteArray(StandardCharsets.UTF_8)
            val actualMacBytes = actualMac.toByteArray(StandardCharsets.US_ASCII)
            when (headerTag) {
                HEADER_V1_KS -> {
                    val lookup = lookupKeystoreHmacKey(createIfMissing = false)
                    when (lookup.status) {
                        KeystoreLookupStatus.TRANSIENT_UNAVAILABLE ->
                            LoadOutcome(parsed, tampered = false, keystoreTransientUnavailable = true)
                        KeystoreLookupStatus.KEY_MISSING ->
                            LoadOutcome(LinkedHashMap(), tampered = true)
                        KeystoreLookupStatus.AVAILABLE -> {
                            val key = lookup.key ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                            val expectedMac = computeHmacWithKeyOrNull(key, payloadBytes)
                                ?: return LoadOutcome(parsed, tampered = false, keystoreTransientUnavailable = true)
                            if (MessageDigest.isEqual(expectedMac.toByteArray(StandardCharsets.US_ASCII), actualMacBytes)) {
                                LoadOutcome(parsed, tampered = false)
                            } else {
                                LoadOutcome(LinkedHashMap(), tampered = true)
                            }
                        }
                    }
                }
                HEADER_V1_FB -> {
                    val expectedMac = computeHmacWithFallbackSeedOrNull(filesDir, payloadBytes, createIfMissing = false)
                        ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                    if (MessageDigest.isEqual(expectedMac.toByteArray(StandardCharsets.US_ASCII), actualMacBytes)) {
                        LoadOutcome(parsed, tampered = false)
                    } else {
                        LoadOutcome(LinkedHashMap(), tampered = true)
                    }
                }
                else -> {
                    // 向下兼容旧 V1 头（未携带 ks/fb 标识）
                    val lookup = lookupKeystoreHmacKey(createIfMissing = false)
                    var ksTransient = false
                    if (lookup.status == KeystoreLookupStatus.AVAILABLE && lookup.key != null) {
                        val expectedKs = computeHmacWithKeyOrNull(lookup.key, payloadBytes)
                        if (expectedKs == null) {
                            ksTransient = true
                        } else if (MessageDigest.isEqual(expectedKs.toByteArray(StandardCharsets.US_ASCII), actualMacBytes)) {
                            return LoadOutcome(parsed, tampered = false)
                        }
                    } else if (lookup.status == KeystoreLookupStatus.TRANSIENT_UNAVAILABLE) {
                        ksTransient = true
                    }
                    val expectedFb = computeHmacWithFallbackSeedOrNull(filesDir, payloadBytes, createIfMissing = false)
                    if (expectedFb != null &&
                        MessageDigest.isEqual(expectedFb.toByteArray(StandardCharsets.US_ASCII), actualMacBytes)
                    ) {
                        LoadOutcome(parsed, tampered = false)
                    } else if (ksTransient) {
                        LoadOutcome(parsed, tampered = false, keystoreTransientUnavailable = true)
                    } else {
                        LoadOutcome(LinkedHashMap(), tampered = true)
                    }
                }
            }
        } catch (_: Throwable) {
            LoadOutcome(LinkedHashMap(), tampered = true)
        }
    }

    private val osRenameMethod: Method? by lazy {
        try {
            Class.forName("android.system.Os")
                .getMethod("rename", String::class.java, String::class.java)
                .takeIf { java.lang.reflect.Modifier.isStatic(it.modifiers) }
        } catch (_: Throwable) {
            null
        }
    }

    internal fun atomicReplaceBytes(
        target: File,
        payload: ByteArray,
        atomicRenamer: ((File, File) -> Boolean)? = null,
    ): Boolean {
        val parent = target.parentFile
        if (parent != null && !parent.exists()) {
            parent.mkdirs()
        }
        val tmp = File(parent ?: File("."), "${target.name}.${UUID.randomUUID()}.tmp")
        var replaced = false
        return try {
            FileOutputStream(tmp).use { fos ->
                fos.write(payload)
                fos.flush()
                try { fos.fd.sync() } catch (_: Throwable) {}
            }
            replaced = if (atomicRenamer != null) {
                atomicRenamer(tmp, target)
            } else {
                atomicRenameFileSafe(tmp, target)
            }
            replaced
        } catch (_: Throwable) {
            false
        } finally {
            if (!replaced) {
                try { if (tmp.exists()) tmp.delete() } catch (_: Throwable) {}
            }
        }
    }

    private fun atomicRenameFileSafe(source: File, target: File): Boolean {
        if (!source.isFile) return false
        val renameMethod = osRenameMethod
        if (renameMethod != null) {
            // Android API 24+: same-directory Os.rename atomically replaces target without ever
            // deleting target beforehand or falling back to non-atomic in-place FileOutputStream.
            return try {
                renameMethod.invoke(null, source.absolutePath, target.absolutePath)
                true
            } catch (_: Throwable) {
                false
            }
        }
        if (source.renameTo(target)) return true
        if (!target.exists() || target.isDirectory) return false
        val parent = target.parentFile ?: File(".")
        val oldBackup = File(parent, ".${target.name}.${UUID.randomUUID().toString().take(8)}.old.rename.tmp")
        if (!target.renameTo(oldBackup)) return false
        if (source.renameTo(target)) {
            try { oldBackup.delete() } catch (_: Throwable) {}
            return true
        }
        try { oldBackup.renameTo(target) } catch (_: Throwable) {}
        return false
    }

    private fun persistEntriesLocked(filesDir: File, entries: Map<String, ThrottleEntry>) {
        try {
            if (!filesDir.exists()) filesDir.mkdirs()
            val signed = buildSignedPayloadLocked(filesDir, entries) ?: return
            val fullPayload = signed.toByteArray(StandardCharsets.UTF_8)
            val target = File(filesDir, FILE_NAME)
            atomicReplaceBytes(target, fullPayload)
        } catch (_: Throwable) {
        }
    }

    private fun buildSignedPayloadLocked(filesDir: File, entries: Map<String, ThrottleEntry>): String? {
        val lookup = lookupKeystoreHmacKey(createIfMissing = true)
        if (lookup.status == KeystoreLookupStatus.AVAILABLE && lookup.key != null) {
            val canonicalKs = canonicalizeEntries(entries, HEADER_V1_KS)
            val ksMac = computeHmacWithKeyOrNull(lookup.key, canonicalKs.toByteArray(StandardCharsets.UTF_8))
            if (ksMac != null) {
                return "${canonicalKs}MAC|$ksMac\n"
            }
        }
        val canonicalFb = canonicalizeEntries(entries, HEADER_V1_FB)
        val fbMac = computeHmacWithFallbackSeedOrNull(
            filesDir,
            canonicalFb.toByteArray(StandardCharsets.UTF_8),
            createIfMissing = true,
        ) ?: return null
        return "${canonicalFb}MAC|$fbMac\n"
    }

    private fun computeHmacWithKeyOrNull(key: SecretKey, payload: ByteArray): String? {
        return try {
            val mac = Mac.getInstance(HMAC_ALG)
            mac.init(key)
            bytesToLowerHex(mac.doFinal(payload))
        } catch (_: Throwable) {
            null
        }
    }

    private fun computeHmacWithFallbackSeedOrNull(
        filesDir: File,
        payload: ByteArray,
        createIfMissing: Boolean,
    ): String? {
        val seed = if (createIfMissing) {
            getOrCreateFallbackSeedBytes(filesDir) ?: return null
        } else {
            readExistingFallbackSeedBytesOrNull(filesDir) ?: return null
        }
        return try {
            val mac = Mac.getInstance(HMAC_ALG)
            mac.init(SecretKeySpec(seed, HMAC_ALG))
            bytesToLowerHex(mac.doFinal(payload))
        } catch (_: Throwable) {
            null
        } finally {
            Arrays.fill(seed, 0.toByte())
        }
    }

    private fun lookupKeystoreHmacKey(createIfMissing: Boolean): KeystoreKeyLookup {
        keystoreLookupHookForTests?.let { return it(createIfMissing) }
        val ks = try {
            KeyStore.getInstance(KEYSTORE_PROVIDER)
        } catch (_: java.security.KeyStoreException) {
            return KeystoreKeyLookup(KeystoreLookupStatus.KEY_MISSING, null)
        } catch (_: Throwable) {
            return KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
        }
        try {
            ks.load(null)
        } catch (_: Throwable) {
            return KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
        }
        val hasAlias = try {
            ks.containsAlias(KEYSTORE_ALIAS)
        } catch (_: Throwable) {
            return KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
        }
        if (hasAlias) {
            return try {
                val existing = ks.getKey(KEYSTORE_ALIAS, null) as? SecretKey
                if (existing != null) {
                    KeystoreKeyLookup(KeystoreLookupStatus.AVAILABLE, existing)
                } else {
                    KeystoreKeyLookup(KeystoreLookupStatus.KEY_MISSING, null)
                }
            } catch (_: java.security.UnrecoverableKeyException) {
                KeystoreKeyLookup(KeystoreLookupStatus.KEY_MISSING, null)
            } catch (_: Throwable) {
                KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
            }
        }
        if (!createIfMissing) {
            return KeystoreKeyLookup(KeystoreLookupStatus.KEY_MISSING, null)
        }
        return try {
            val specBuilderCls = Class.forName("android.security.keystore.KeyGenParameterSpec\$Builder")
            val keyPropsCls = Class.forName("android.security.keystore.KeyProperties")
            val purposeSign = keyPropsCls.getField("PURPOSE_SIGN").getInt(null)
            val purposeVerify = keyPropsCls.getField("PURPOSE_VERIFY").getInt(null)
            val digestSha256 = keyPropsCls.getField("DIGEST_SHA256").get(null) as String
            val builder = specBuilderCls.getConstructor(String::class.java, Int::class.javaPrimitiveType)
                .newInstance(KEYSTORE_ALIAS, purposeSign or purposeVerify)
            specBuilderCls.getMethod("setDigests", Array<String>::class.java)
                .invoke(builder, arrayOf(digestSha256) as Any)
            val spec = specBuilderCls.getMethod("build").invoke(builder) as java.security.spec.AlgorithmParameterSpec
            val keyGen = KeyGenerator.getInstance(HMAC_ALG, KEYSTORE_PROVIDER)
            keyGen.init(spec)
            val generated = keyGen.generateKey()
            if (generated != null) {
                KeystoreKeyLookup(KeystoreLookupStatus.AVAILABLE, generated)
            } else {
                KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
            }
        } catch (_: ClassNotFoundException) {
            KeystoreKeyLookup(KeystoreLookupStatus.KEY_MISSING, null)
        } catch (_: Throwable) {
            KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
        }
    }

    private fun readExistingFallbackSeedBytesOrNull(filesDir: File): ByteArray? {
        val seedFile = File(filesDir, SEED_FILE_NAME)
        if (!seedFile.isFile || seedFile.length() != 32L) return null
        return try {
            val existing = seedFile.readBytes()
            if (existing.size == 32) existing else null
        } catch (_: Throwable) {
            null
        }
    }

    private fun getOrCreateFallbackSeedBytes(filesDir: File): ByteArray? {
        val seedFile = File(filesDir, SEED_FILE_NAME)
        if (seedFile.isFile && seedFile.length() == 32L) {
            try {
                val existing = seedFile.readBytes()
                if (existing.size == 32) return existing
            } catch (_: Throwable) {
            }
        }
        val fresh = ByteArray(32).also { secureRandom.nextBytes(it) }
        // Do not sign durable state with a value that failed to reach disk.
        return if (atomicReplaceBytes(seedFile, fresh)) fresh else null
    }

    private fun bytesToLowerHex(bytes: ByteArray): String {
        val out = CharArray(bytes.size * 2)
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            out[i * 2] = HEX_CHARS[v ushr 4]
            out[i * 2 + 1] = HEX_CHARS[v and 0x0F]
        }
        return String(out)
    }
}

/**
 * Android 原生整库离线备份与恢复控制器：
 * - 支持 V7.0 `WYE1` 256KB 分块 AES-256-GCM 零明文落盘流式加密导出与 `<50ms` 错口令快检解锁；
 * - 支持暗室分舱导出与受保护恢复（恢复无暗室老包默认不触碰本机暗室）；
 * - 接入 `StorageMaintenanceGate` 共享/独占写盘闸门与 `restore_tx.json` 两阶段事务崩溃自愈。
 */
internal interface MigrationChannels {
    data class Offer(
        val server: java.net.ServerSocket,
        val invitation: String,
        val send: ((java.net.Socket) -> Unit, (java.io.OutputStream, String) -> Unit) -> Unit,
    )

    fun elapsedRealtime(): Long = System.nanoTime() / 1_000_000
    fun listen(): Offer
    fun receive(invitation: String, onSocket: (java.net.Socket) -> Unit, install: (java.io.InputStream, String) -> Unit)
}

internal class BackupArchiveController(
    private val activity: Activity,
    private val storageExecutor: ExecutorService,
    private val sharedStorageGuard: (() -> Unit) -> Unit = { it() },
    private val exclusiveStorageGuard: (() -> Unit) -> Unit = { it() },
    private val onClearThumbCache: () -> Unit = {},
    private val onVaultReplaced: () -> Unit = {},
    private val onInvalidateStateWal: () -> Unit = {},
    private val stateReader: ((String) -> ByteArray?)? = null,
    private val migration: MigrationChannels? = null,
) {
    @Volatile private var migrationServer: java.net.ServerSocket? = null
    @Volatile private var migrationSocket: java.net.Socket? = null
    @Volatile private var migrationSendStatus = "idle"
    @Volatile private var migrationSendCancelled = false

    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/backup"
        const val EVENT_CHANNEL = "couple_photo_prototype/backup_progress"
        const val EXPORT_REQUEST = 4201
        const val INSPECT_REQUEST = 4202

        private const val STAGING_EXPIRE_MS = 24L * 60L * 60L * 1000L
        private const val MAX_URI_SESSION_CACHE = 32
        private const val MAX_SESSION_FINGERPRINT_CACHE = 64
        private const val MULTI_WINDOW_RECLAIM_GRACE_MS = 2_500L

        private val backupExecutor = ThreadPoolExecutor(1, 1, 0L, TimeUnit.SECONDS, ArrayBlockingQueue(4))
        private val mainHandler = Handler(Looper.getMainLooper())
        private val globalBusy = AtomicBoolean(false)
        private val activeExportTempNames = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        private val activeDecryptedTempNames = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()

        private val sessionFingerprintLock = Any()
        private val sessionToFingerprintMap = LinkedHashMap<String, String>(16, 0.75f, true)

        private val uriParseMethod: Method? by lazy {
            try {
                Uri::class.java.getMethod("parse", String::class.java)
            } catch (_: Throwable) {
                null
            }
        }

        private val documentsContractDeleteMethod: Method? by lazy {
            try {
                val resolverClass = Class.forName("android.content.ContentResolver")
                Class.forName("android.provider.DocumentsContract")
                    .getMethod("deleteDocument", resolverClass, Uri::class.java)
            } catch (_: Throwable) {
                null
            }
        }

        private fun monotonicNowMs(): Long = BackupPassphraseThrottleStore.readMonotonicNowMs()

        private fun rememberSessionFingerprint(sessionId: String, fingerprint: String) {
            synchronized(sessionFingerprintLock) {
                while (sessionToFingerprintMap.size >= MAX_SESSION_FINGERPRINT_CACHE &&
                    !sessionToFingerprintMap.containsKey(sessionId)
                ) {
                    val eldest = sessionToFingerprintMap.entries.firstOrNull()?.key ?: break
                    sessionToFingerprintMap.remove(eldest)
                }
                sessionToFingerprintMap[sessionId] = fingerprint
            }
        }

        private fun lookupSessionFingerprint(sessionId: String): String? = synchronized(sessionFingerprintLock) {
            sessionToFingerprintMap[sessionId]
        }

        private fun removeSessionFingerprint(sessionId: String) {
            synchronized(sessionFingerprintLock) {
                sessionToFingerprintMap.remove(sessionId)
            }
        }

        fun recoverIncompleteRestoreIfNeeded(filesDir: File): Boolean =
            BackupArchiveEngine.recoverIncompleteRestoreIfNeeded(filesDir)

        fun hasPendingRestoreTransaction(filesDir: File): Boolean =
            BackupArchiveEngine.hasPendingRestoreTransaction(filesDir)

        fun inspectPendingRestorePhase(filesDir: File): String? =
            BackupArchiveEngine.inspectPendingRestorePhase(filesDir)

        fun requiresImportWriteGate(filesDir: File): Boolean =
            BackupArchiveEngine.requiresImportWriteGate(filesDir)

        fun recoverIncompleteRestoreDetailed(
            filesDir: File,
            onInvalidateStateWal: () -> Unit = {},
            onInvalidateWalCacheOnly: (() -> Unit)? = null,
            onVaultReplaced: () -> Unit = {},
        ): BackupArchiveEngine.TxRecoveryResult =
            BackupArchiveEngine.recoverIncompleteRestoreDetailed(
                filesDir = filesDir,
                onInvalidateStateWal = onInvalidateStateWal,
                onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
                onVaultReplaced = onVaultReplaced,
            )

        fun resolveUnverifiedCommittedCleanup(
            filesDir: File,
            resolution: BackupArchiveEngine.UnverifiedLegacyCleanupResolution =
                BackupArchiveEngine.UnverifiedLegacyCleanupResolution.KEEP_ALL_UNVERIFIED,
            verifiedStaleFileDigests: Map<String, String> = emptyMap(),
            onInvalidateStateWal: () -> Unit = {},
            onInvalidateWalCacheOnly: (() -> Unit)? = null,
            onVaultReplaced: () -> Unit = {},
        ): BackupArchiveEngine.TxRecoveryResult =
            BackupArchiveEngine.resolveUnverifiedCommittedCleanup(
                filesDir = filesDir,
                resolution = resolution,
                verifiedStaleFileDigests = verifiedStaleFileDigests,
                onInvalidateStateWal = onInvalidateStateWal,
                onInvalidateWalCacheOnly = onInvalidateWalCacheOnly,
                onVaultReplaced = onVaultReplaced,
            )

        internal fun buildCommitRestorePayload(
            outcome: BackupArchiveEngine.TxRecoveryResult,
        ): Map<String, Any> =
            if (outcome.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING) {
                val map = mutableMapOf<String, Any>(
                    "status" to "success",
                    "cleanupPending" to true,
                    "committedCleanupPending" to true,
                    "errorCode" to (outcome.errorCode ?: BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING),
                    "failedCleanupCount" to outcome.failedItems.size,
                )
                if (outcome.verificationRequired) {
                    map["verificationRequired"] = true
                    map["unverifiedCleanupCount"] = outcome.unverifiedItems.size
                }
                if (outcome.writeGateRequired) {
                    map["writeGateRequired"] = true
                }
                map
            } else {
                mapOf("status" to "success")
            }

        /**
         * 立即清理暂存目录中所有非在途的已解密明文 ZIP（`*.decrypted.withyou`）。
         * 仅在冷启动（`includeExportTemp = true`）时顺带清理非活跃的未完成导出临时包（`*.export.tmp`），
         * 防止切后台（`onStop`）或 `dispose` 误删正在进行中的导出或解密临时归档。
         */
        fun purgeDecryptedStagingFiles(cacheDir: File, includeExportTemp: Boolean = false) {
            val dir = File(cacheDir, "backup_staging")
            if (!dir.isDirectory) return
            dir.listFiles()?.filter { file ->
                if (!file.isFile) return@filter false
                if (file.name.endsWith(".decrypted.withyou")) {
                    !activeDecryptedTempNames.contains(file.name)
                } else {
                    includeExportTemp &&
                        file.name.endsWith(".export.tmp") &&
                        !activeExportTempNames.contains(file.name)
                }
            }?.forEach {
                try { it.delete() } catch (_: Exception) {}
            }
        }
    }

    private val filesDir: File by lazy { activity.filesDir }
    private val stagingDir: File by lazy { File(activity.cacheDir, "backup_staging").apply { mkdirs() } }
    private val restoreTmpRoot: File by lazy { File(filesDir, "backup_restore_tmp").apply { mkdirs() } }
    private val rollbackTmpRoot: File by lazy { File(filesDir, "backup_rollback_tmp").apply { mkdirs() } }

    private val busy: AtomicBoolean
        get() = globalBusy
    @Volatile
    private var disposed = false
    @Volatile
    private var runningInBackground = false
    @Volatile
    private var pendingRequestCode: Int? = null
    @Volatile
    private var pendingResult: MethodChannel.Result? = null
    @Volatile
    private var pendingToken: String? = null
    @Volatile
    private var pendingLaunchedAtMonoMs: Long = 0L
    @Volatile
    private var pendingExportPassphrase: String? = null
    @Volatile
    private var pendingIncludeVault: Boolean = false
    @Volatile
    private var progressSink: EventChannel.EventSink? = null
    @Volatile
    private var progressSinkToken: Any? = null
    private var pendingResumeCheck: Runnable? = null
    private val uriSessionLock = Any()
    private val uriToSessionMap = LinkedHashMap<String, String>(16, 0.75f, true)

    fun setProgressSink(sink: EventChannel.EventSink?, token: Any? = null) {
        progressSink = sink
        progressSinkToken = token
    }

    fun clearProgressSink(sink: EventChannel.EventSink?, token: Any? = null) {
        if (token != null) {
            if (progressSinkToken == token) {
                progressSink = null
                progressSinkToken = null
            }
        } else if (sink == null || progressSink === sink) {
            progressSink = null
            progressSinkToken = null
        }
    }

    private fun isHostEligibleForResumeRecovery(): Boolean {
        if (!activity.hasWindowFocus()) return false
        val inMultiWindow = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
            activity.isInMultiWindowMode
        if (!inMultiWindow) return true
        val launchedAt = pendingLaunchedAtMonoMs
        return launchedAt > 0L && (monotonicNowMs() - launchedAt) >= MULTI_WINDOW_RECLAIM_GRACE_MS
    }

    fun onHostPaused() {
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        pendingResumeCheck = null
    }

    fun onHostResumed() = scheduleResumeRecoveryIfEligible()

    fun onHostWindowFocusGained() = scheduleResumeRecoveryIfEligible()

    private fun scheduleResumeRecoveryIfEligible() {
        val token = pendingToken ?: return
        if (pendingRequestCode == null || pendingResult == null || !activity.hasWindowFocus()) return
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        val inMultiWindow = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && activity.isInMultiWindowMode
        val delayMs = if (inMultiWindow) MULTI_WINDOW_RECLAIM_GRACE_MS else 1200L
        val check = Runnable {
            pendingResumeCheck = null
            if (disposed || !isHostEligibleForResumeRecovery()) return@Runnable
            if (pendingToken == token) {
                val callback = pendingResult
                pendingResult = null
                pendingRequestCode = null
                pendingToken = null
                pendingLaunchedAtMonoMs = 0L
                pendingExportPassphrase = null
                pendingIncludeVault = false
                busy.set(false)
                if (callback != null) {
                    ErrorClassifier.DiagnosticRing.record("backup", "resume_recover", ErrorClassifier.CODE_CANCELLED)
                    try { callback.success(mapOf("status" to "cancelled")) } catch (_: Exception) {}
                }
            }
        }
        pendingResumeCheck = check
        mainHandler.postDelayed(check, delayMs)
    }

    private fun reclaimStaleAwaitingIfPossible() {
        if (!busy.get() || runningInBackground || pendingToken == null) return
        if (!activity.hasWindowFocus()) return
        onHostPaused()
        val callback = pendingResult
        pendingResult = null
        pendingRequestCode = null
        pendingToken = null
        pendingLaunchedAtMonoMs = 0L
        pendingExportPassphrase = null
        pendingIncludeVault = false
        busy.set(false)
        if (callback != null) {
            ErrorClassifier.DiagnosticRing.record("backup", "stale_reclaim", ErrorClassifier.CODE_CANCELLED)
            try { callback.success(mapOf("status" to "cancelled")) } catch (_: Exception) {}
        }
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "preflightLanMigration" -> {
                val history = call.argument<String>("exchangeHistoryJson")
                try {
                    backupExecutor.execute {
                        try {
                            var snapshot: Map<String, Any>? = null
                            // preflightLanMigration 全程纯只读统计，使用共享锁避免冻结全局写入
                            sharedStorageGuard {
                                snapshot = BackupArchiveEngine.preflightLanMigration(filesDir, stateReader, history)
                            }
                            postResult(result, checkNotNull(snapshot))
                        } catch (error: Exception) {
                            postResult(result, mapOf("errorCode" to ((error as? BackupArchiveEngine.BackupException)?.errorCode ?: "io_error")))
                        }
                    }
                } catch (_: RejectedExecutionException) {
                    result.success(mapOf("errorCode" to "busy"))
                }
            }
            "startLanMigration" -> startLanMigration(call.argument<String>("exchangeHistoryJson"), result)
            "getLanMigrationStatus" -> result.success(migrationSendStatus)
            "cancelLanMigration" -> {
                stopLanMigration()
                result.success(true)
            }
            "receiveLanMigration" -> receiveLanMigration(call.argument<String>("invitation"), result)
            "exportBackup" -> {
                val passphrase = call.argument<String>("passphrase")?.takeIf { it.isNotEmpty() }
                val includeVault = call.argument<Boolean>("includeVault") ?: false
                launchExport(passphrase, includeVault, result)
            }
            "inspectBackup" -> {
                val rawUri = call.argument<String>("uri")?.trim()?.takeIf { it.isNotEmpty() }
                if (rawUri != null) {
                    inspectDirectUri(rawUri, result)
                } else {
                    launchInspect(result)
                }
            }
            "unlockInspectBackup" -> {
                val rawSessionId = resolveSessionIdArg(
                    call.argument<String>("sessionId"),
                    call.argument<String>("uri"),
                )
                val passphrase = call.argument<String>("passphrase")
                unlockInspectBackup(rawSessionId, passphrase, result)
            }
            "commitRestore" -> {
                val rawSessionId = resolveSessionIdArg(
                    call.argument<String>("sessionId"),
                    call.argument<String>("uri"),
                )
                val passphrase = call.argument<String>("passphrase")?.takeIf { it.isNotEmpty() }
                val replaceLocalVault = call.argument<Boolean>("replaceLocalVault") ?: false
                commitRestore(rawSessionId, passphrase, replaceLocalVault, result)
            }
            "cancelRestore" -> {
                val rawSessionId = resolveSessionIdArg(
                    call.argument<String>("sessionId"),
                    call.argument<String>("uri"),
                )
                cancelRestore(rawSessionId, result)
            }
            else -> result.notImplemented()
        }
    }

    private fun stopLanMigration() {
        migrationSendCancelled = true
        runCatching { migrationServer?.close() }
        runCatching { migrationSocket?.close() }
    }

    private fun startLanMigration(exchangeHistoryJson: String?, result: MethodChannel.Result) {
        val transport = migration ?: run {
            result.notImplemented()
            return
        }
        if (!busy.compareAndSet(false, true)) {
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        runningInBackground = true
        migrationSendCancelled = false
        migrationSendStatus = "waiting"
        try {
            backupExecutor.execute {
                var offered = false
                try {
                    val history = BackupArchiveEngine.mergeMigrationExchangeHistory(null, exchangeHistoryJson)
                    BackupArchiveEngine.requireArchivedVoiceFiles(history, File(filesDir, "user_voice"))
                    exclusiveStorageGuard {
                        val check = BackupArchiveEngine.preflightLanMigration(filesDir, stateReader, exchangeHistoryJson)
                        if ((check["missing"] as List<*>).isNotEmpty()) {
                            throw BackupArchiveEngine.BackupException("migration_missing_originals", "Missing originals")
                        }
                    }
                    val (server, invitation, send) = transport.listen()
                    migrationServer = server
                    server.use {
                        if (migrationSendCancelled) return@use
                        postResult(result, mapOf("status" to "ready", "invitation" to invitation))
                        offered = true
                        send({ socket ->
                            migrationSocket = socket
                            if (migrationSendCancelled) socket.close()
                        }) { output, passphrase ->
                            migrationSendStatus = "sending"
                            val encrypted = Wye1CryptoStream.openEncryptingOutputStream(
                                delegate = output,
                                passphrase = passphrase,
                                schemaVersion = BackupArchiveEngine.SCHEMA_VERSION,
                            )
                            var finished = false
                            try {
                                BackupArchiveEngine.exportLibrarySnapshotToTempFile(
                                    filesDir = filesDir,
                                    tempArchiveFile = File(filesDir, "backup_export_tmp/${UUID.randomUUID()}.migration"),
                                    includeVault = true,
                                    migrationProgress = migrationMeter(transport, "export"),
                                    runExclusiveSnapshot = exclusiveStorageGuard,
                                    stateReader = stateReader,
                                    streamOutput = encrypted,
                                    exchangeHistoryJson = exchangeHistoryJson,
                                )
                                Wye1CryptoStream.finishEncryptingStreamWithoutClosingUnderlying(encrypted)
                                finished = true
                            } finally {
                                if (!finished) Wye1CryptoStream.abortEncryptingStreamQuietly(encrypted)
                            }
                        }
                        migrationSendStatus = "success"
                    }
                    if (!offered) postResult(result, mapOf("status" to "cancelled"))
                } catch (error: Exception) {
                    val code = (error as? BackupArchiveEngine.BackupException)?.errorCode ?: "io_error"
                    migrationSendStatus = if (migrationSendCancelled) "cancelled" else "failure:$code"
                    if (!offered) {
                        postResult(result, mapOf("status" to if (migrationSendCancelled) "cancelled" else "failure", "errorCode" to code))
                    }
                } finally {
                    migrationServer = null
                    migrationSocket = null
                    runningInBackground = false
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            migrationSendStatus = "failure"
            runningInBackground = false
            busy.set(false)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
        }
    }

    private fun receiveLanMigration(raw: String?, result: MethodChannel.Result) {
        val transport = migration ?: run {
            result.notImplemented()
            return
        }
        if (raw.isNullOrEmpty() || raw.length >= 128) {
            result.success(mapOf("status" to "failure", "errorCode" to "migration_invalid_code"))
            return
        }
        if (!busy.compareAndSet(false, true)) {
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        runningInBackground = true
        migrationSendCancelled = false
        try {
            backupExecutor.execute {
                val sessionId = UUID.randomUUID().toString()
                var commitOutcome: BackupArchiveEngine.TxRecoveryResult? = null
                try {
                    transport.receive(raw, { socket ->
                        migrationSocket = socket
                        if (migrationSendCancelled) socket.close()
                    }) { input, passphrase ->
                        val (_, archive) = Wye1CryptoStream.openDecryptingInputStream(input, passphrase, filesDir.usableSpace)
                        archive.use {
                            commitOutcome = BackupArchiveEngine.commitRestoreArchive(
                                archiveFile = null,
                                archiveInput = archive,
                                filesDir = filesDir,
                                sandboxDir = File(restoreTmpRoot, sessionId),
                                rollbackDir = File(rollbackTmpRoot, sessionId),
                                availableSpaceBytes = filesDir.usableSpace,
                                imageValidator = ::isDecodableImageFile,
                                runExclusiveSwap = { swap ->
                                    storageExecutor.submit {
                                        exclusiveStorageGuard {
                                            if (migrationSendCancelled) throw java.io.IOException("Migration cancelled")
                                            swap()
                                        }
                                    }.get()
                                },
                                migrationProgress = migrationMeter(transport, "restore"),
                                replaceLocalVault = true,
                                sessionId = sessionId,
                                onVaultReplaced = {
                                    try {
                                        invokeContextHookReflectively(
                                            "com.withyou.couple_photo_prototype.VaultSecurityController",
                                            "markCrossDeviceMigrationPending",
                                        )
                                    } finally {
                                        onVaultReplaced()
                                    }
                                },
                                onInvalidateStateWal = {
                                    try {
                                        invokeContextHookReflectively(
                                            "com.withyou.couple_photo_prototype.LibraryStateDb",
                                            "clearAllForContext",
                                        )
                                    } finally {
                                        onInvalidateStateWal()
                                    }
                                },
                                onInvalidateWalCacheOnly = {
                                    invokeContextHookReflectively(
                                        "com.withyou.couple_photo_prototype.LibraryStateDb",
                                        "clearAllForContext",
                                    )
                                },
                            )
                        }
                    }
                    runCatching { onClearThumbCache() }
                    val finalOutcome = commitOutcome
                        ?: BackupArchiveEngine.TxRecoveryResult(BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED)
                    if (finalOutcome.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING) {
                        ErrorClassifier.DiagnosticRing.record(
                            "backup",
                            "receive_lan_migration",
                            finalOutcome.errorCode ?: BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING,
                        )
                    } else {
                        ErrorClassifier.DiagnosticRing.record("backup", "receive_lan_migration", "ok")
                    }
                    postResult(result, buildCommitRestorePayload(finalOutcome))
                } catch (error: Exception) {
                    val cause = error.cause as? BackupArchiveEngine.BackupException
                        ?: error as? BackupArchiveEngine.BackupException
                    val code = cause?.errorCode ?: ErrorClassifier.classify(error, "io_error")
                    val failureMap = mutableMapOf<String, Any>(
                        "status" to if (migrationSendCancelled) "cancelled" else "failure",
                        "errorCode" to code,
                        "rollbackIncomplete" to (code == ErrorClassifier.CODE_ROLLBACK_INCOMPLETE),
                    )
                    if (code == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING ||
                        code == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED
                    ) {
                        failureMap["cleanupPending"] = true
                        failureMap["committedCleanupPending"] = true
                        if (code == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED) {
                            failureMap["verificationRequired"] = true
                            failureMap["writeGateRequired"] = true
                        }
                    }
                    postResult(result, failureMap)
                } finally {
                    migrationSocket = null
                    runningInBackground = false
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            runningInBackground = false
            busy.set(false)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != EXPORT_REQUEST && requestCode != INSPECT_REQUEST) return false
        onHostPaused()
        val expected = pendingRequestCode
        val callback = pendingResult
        if (expected != requestCode || callback == null) return true
        val exportPassphrase = pendingExportPassphrase
        val includeVault = pendingIncludeVault
        pendingRequestCode = null
        pendingResult = null
        pendingToken = null
        pendingLaunchedAtMonoMs = 0L
        pendingExportPassphrase = null
        pendingIncludeVault = false

        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            busy.set(false)
            callback.success(mapOf("status" to "cancelled"))
            return true
        }

        runningInBackground = true
        try {
            backupExecutor.execute {
                try {
                    if (requestCode == EXPORT_REQUEST) {
                        runExportTask(uri, exportPassphrase, includeVault, callback)
                    } else {
                        runInspectTask(uri, null, callback)
                    }
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("backup", "activity_task", code)
                    postResult(callback, mapOf("status" to "failure", "errorCode" to code))
                } finally {
                    runningInBackground = false
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            runningInBackground = false
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "activity_result", ErrorClassifier.CODE_BUSY)
            callback.success(mapOf("status" to "failure", "errorCode" to "busy"))
        } catch (t: Throwable) {
            runningInBackground = false
            busy.set(false)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "activity_submit", code)
            callback.success(mapOf("status" to "failure", "errorCode" to code))
        }
        return true
    }

    fun dispose() {
        stopLanMigration()
        disposed = true
        onHostPaused()
        progressSink = null
        progressSinkToken = null
        val callback = pendingResult
        pendingResult = null
        pendingRequestCode = null
        pendingToken = null
        pendingLaunchedAtMonoMs = 0L
        pendingExportPassphrase = null
        pendingIncludeVault = false
        synchronized(uriSessionLock) {
            uriToSessionMap.clear()
        }
        try {
            purgeDecryptedStagingFiles(activity.cacheDir)
        } catch (_: Exception) {
        }
        if (callback != null && !runningInBackground) {
            busy.set(false)
            mainHandler.post {
                try {
                    callback.success(mapOf("status" to "cancelled"))
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun launchExport(
        passphrase: String?,
        includeVault: Boolean,
        result: MethodChannel.Result,
    ) {
        if (includeVault && passphrase.isNullOrEmpty()) {
            ErrorClassifier.DiagnosticRing.record("backup", "export", ErrorClassifier.CODE_WRONG_PASSPHRASE)
            result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_WRONG_PASSPHRASE))
            return
        }
        reclaimStaleAwaitingIfPossible()
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "export", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        val dateStamp = SimpleDateFormat("yyyyMMdd", Locale.US).format(Date())
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "application/octet-stream"
            putExtra(Intent.EXTRA_TITLE, "withyou-backup-$dateStamp.withyou")
        }
        pendingToken = UUID.randomUUID().toString()
        pendingLaunchedAtMonoMs = monotonicNowMs()
        pendingRequestCode = EXPORT_REQUEST
        pendingResult = result
        pendingExportPassphrase = passphrase
        pendingIncludeVault = includeVault
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, EXPORT_REQUEST)
        } catch (error: Exception) {
            pendingToken = null
            pendingLaunchedAtMonoMs = 0L
            pendingRequestCode = null
            pendingResult = null
            pendingExportPassphrase = null
            pendingIncludeVault = false
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "launch_export", ErrorClassifier.classify(error))
            result.success(mapOf("status" to "failure", "errorCode" to "io_error"))
        }
    }

    private fun launchInspect(result: MethodChannel.Result) {
        reclaimStaleAwaitingIfPossible()
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        pendingToken = UUID.randomUUID().toString()
        pendingLaunchedAtMonoMs = monotonicNowMs()
        pendingRequestCode = INSPECT_REQUEST
        pendingResult = result
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, INSPECT_REQUEST)
        } catch (error: Exception) {
            pendingToken = null
            pendingLaunchedAtMonoMs = 0L
            pendingRequestCode = null
            pendingResult = null
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "launch_inspect", ErrorClassifier.classify(error))
            result.success(mapOf("status" to "failure", "errorCode" to "io_error"))
        }
    }

    private fun inspectDirectUri(rawUri: String, result: MethodChannel.Result) {
        val uri = parseUriSafely(rawUri)
        if (uri == null) {
            result.success(mapOf("status" to "failure", "errorCode" to "corrupt_archive"))
            return
        }
        reclaimStaleAwaitingIfPossible()
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        runningInBackground = true
        try {
            backupExecutor.execute {
                try {
                    runInspectTask(uri, rawUri, result)
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("backup", "inspect_direct", code)
                    postResult(result, mapOf("status" to "failure", "errorCode" to code))
                } finally {
                    runningInBackground = false
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            runningInBackground = false
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
        } catch (t: Throwable) {
            runningInBackground = false
            busy.set(false)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "inspect_direct_submit", code)
            result.success(mapOf("status" to "failure", "errorCode" to code))
        }
    }

    private fun unlockInspectBackup(
        rawSessionId: String?,
        passphrase: String?,
        result: MethodChannel.Result,
    ) {
        val sessionId = rawSessionId?.trim()
        if (sessionId.isNullOrEmpty() || !isValidUuid(sessionId)) {
            ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", "invalid_session")
            result.success(mapOf("status" to "failure", "errorCode" to "invalid_session"))
            return
        }
        if (passphrase.isNullOrEmpty()) {
            ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", ErrorClassifier.CODE_WRONG_PASSPHRASE)
            result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_WRONG_PASSPHRASE))
            return
        }
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        runningInBackground = true
        try {
            backupExecutor.execute {
                stagingDir.mkdirs()
                val decryptedFile = File(stagingDir, "$sessionId.decrypted.withyou")
                activeDecryptedTempNames.add(decryptedFile.name)
                var resolvedFingerprint: String? = null
                try {
                    val staged = File(stagingDir, "$sessionId.withyou")
                    if (!staged.isFile) {
                        ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", "invalid_session")
                        postResult(result, mapOf("status" to "failure", "errorCode" to "invalid_session"))
                        return@execute
                    }
                    if (!Wye1CryptoStream.isWye1File(staged)) {
                        val summary = BackupArchiveEngine.inspectArchive(
                            archiveFile = staged,
                            availableSpaceBytes = filesDir.usableSpace,
                            onProgress = { processed, total -> emitProgress("inspect", processed, total) },
                        )
                        postResult(result, buildReadyInspectPayload(sessionId, summary, isEncrypted = false))
                        return@execute
                    }
                    resolvedFingerprint = resolveThrottleFingerprint(sessionId, staged)
                    if (resolvedFingerprint != null) {
                        val remaining = checkPassphraseCooldownRemainingMs(resolvedFingerprint)
                        if (remaining > 0L) {
                            ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", ErrorClassifier.CODE_WRONG_PASSPHRASE)
                            postResult(
                                result,
                                mapOf(
                                    "status" to "failure",
                                    "errorCode" to ErrorClassifier.CODE_WRONG_PASSPHRASE,
                                    "cooldownRemainingMs" to remaining,
                                ),
                            )
                            return@execute
                        }
                    }
                    val usableStaging = stagingDir.usableSpace
                    if (usableStaging <= BackupArchivePolicy.SPACE_SAFETY_MARGIN_BYTES) {
                        throw BackupArchiveEngine.BackupException(
                            "insufficient_space",
                            "Insufficient cache space to decrypt backup",
                        )
                    }
                    val maxBudget = (usableStaging - BackupArchivePolicy.SPACE_SAFETY_MARGIN_BYTES).coerceAtLeast(0L)
                    Wye1CryptoStream.decryptFileToFile(
                        encryptedFile = staged,
                        plainOutputFile = decryptedFile,
                        passphrase = passphrase,
                        maxOutputBytes = maxBudget,
                    )
                    resolvedFingerprint?.let { clearPassphraseThrottle(it) }
                    val summary = BackupArchiveEngine.inspectArchive(
                        archiveFile = decryptedFile,
                        availableSpaceBytes = filesDir.usableSpace,
                        onProgress = { processed, total -> emitProgress("inspect", processed, total) },
                    )
                    postResult(result, buildReadyInspectPayload(sessionId, summary, isEncrypted = true))
                } catch (error: BackupArchiveEngine.BackupException) {
                    decryptedFile.delete()
                    val failMap = mutableMapOf<String, Any>(
                        "status" to "failure",
                        "errorCode" to error.errorCode,
                    )
                    if (error.errorCode == ErrorClassifier.CODE_WRONG_PASSPHRASE && resolvedFingerprint != null) {
                        val nextCooldown = recordPassphraseFailure(resolvedFingerprint)
                        if (nextCooldown > 0L) {
                            failMap["cooldownRemainingMs"] = nextCooldown
                        }
                    }
                    ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", error.errorCode)
                    postResult(result, failMap)
                } catch (t: Throwable) {
                    decryptedFile.delete()
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", code)
                    postResult(result, mapOf("status" to "failure", "errorCode" to code))
                } finally {
                    activeDecryptedTempNames.remove(decryptedFile.name)
                    runningInBackground = false
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            runningInBackground = false
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
        } catch (t: Throwable) {
            runningInBackground = false
            busy.set(false)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "unlock_inspect_submit", code)
            result.success(mapOf("status" to "failure", "errorCode" to code))
        }
    }

    private fun commitRestore(
        rawSessionId: String?,
        passphrase: String?,
        replaceLocalVault: Boolean,
        result: MethodChannel.Result,
    ) {
        val sessionId = rawSessionId?.trim()
        if (sessionId.isNullOrEmpty() || !isValidUuid(sessionId)) {
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", "invalid_session")
            result.success(mapOf("status" to "failure", "errorCode" to "invalid_session"))
            return
        }
        if (!busy.compareAndSet(false, true)) {
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
            return
        }
        runningInBackground = true
        try {
            backupExecutor.execute {
                stagingDir.mkdirs()
                val staged = File(stagingDir, "$sessionId.withyou")
                val decrypted = File(stagingDir, "$sessionId.decrypted.withyou")
                activeDecryptedTempNames.add(decrypted.name)
                var commitFingerprint: String? = null
                try {
                    val archiveToCommit: File = when {
                        decrypted.isFile -> decrypted
                        staged.isFile && Wye1CryptoStream.isWye1File(staged) -> {
                            commitFingerprint = resolveThrottleFingerprint(sessionId, staged)
                            if (commitFingerprint != null) {
                                val remaining = checkPassphraseCooldownRemainingMs(commitFingerprint)
                                if (remaining > 0L) {
                                    ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", ErrorClassifier.CODE_WRONG_PASSPHRASE)
                                    postResult(
                                        result,
                                        mapOf(
                                            "status" to "failure",
                                            "errorCode" to ErrorClassifier.CODE_WRONG_PASSPHRASE,
                                            "cooldownRemainingMs" to remaining,
                                        ),
                                    )
                                    return@execute
                                }
                            }
                            if (passphrase.isNullOrEmpty()) {
                                throw BackupArchiveEngine.BackupException(
                                    ErrorClassifier.CODE_WRONG_PASSPHRASE,
                                    "Passphrase required to restore encrypted backup",
                                )
                            }
                            val usableStaging = stagingDir.usableSpace
                            if (usableStaging <= BackupArchivePolicy.SPACE_SAFETY_MARGIN_BYTES) {
                                throw BackupArchiveEngine.BackupException(
                                    "insufficient_space",
                                    "Insufficient cache space to decrypt backup",
                                )
                            }
                            val maxBudget = (usableStaging - BackupArchivePolicy.SPACE_SAFETY_MARGIN_BYTES)
                                .coerceAtLeast(0L)
                            Wye1CryptoStream.decryptFileToFile(
                                encryptedFile = staged,
                                plainOutputFile = decrypted,
                                passphrase = passphrase,
                                maxOutputBytes = maxBudget,
                            )
                            commitFingerprint?.let { clearPassphraseThrottle(it) }
                            decrypted
                        }
                        staged.isFile -> staged
                        else -> {
                            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", "invalid_session")
                            postResult(result, mapOf("status" to "failure", "errorCode" to "invalid_session"))
                            return@execute
                        }
                    }

                    val sandboxDir = File(restoreTmpRoot, sessionId)
                    val rollbackDir = File(rollbackTmpRoot, sessionId)
                    val commitOutcome = BackupArchiveEngine.commitRestoreArchive(
                        archiveFile = archiveToCommit,
                        filesDir = filesDir,
                        sandboxDir = sandboxDir,
                        rollbackDir = rollbackDir,
                        availableSpaceBytes = filesDir.usableSpace,
                        imageValidator = ::isDecodableImageFile,
                        videoValidator = BackupArchiveEngine::isReadableMotionVideoFile,
                        audioValidator = BackupArchiveEngine::isReadableAudioFile,
                        runExclusiveSwap = { swapBlock ->
                            // 统一全局锁序：先进入 storageExecutor 排空在途写盘，再进入 exclusiveStorageGuard（绝无 AB-BA 死锁）
                            storageExecutor.submit {
                                exclusiveStorageGuard {
                                    swapBlock()
                                }
                            }.get()
                        },
                        onProgress = { processed, total ->
                            emitProgress("restore", processed, total)
                        },
                        replaceLocalVault = replaceLocalVault,
                        sessionId = sessionId,
                        onVaultReplaced = {
                            // P0-N14: 在 exclusiveStorageGuard 排他写锁内先同步落盘异机迁移标志，杜绝异步逃逸竞态
                            try {
                                invokeContextHookReflectively(
                                    className = "com.withyou.couple_photo_prototype.VaultSecurityController",
                                    methodName = "markCrossDeviceMigrationPending",
                                )
                            } finally {
                                onVaultReplaced()
                            }
                        },
                        onInvalidateStateWal = {
                            // P0-N14 / V112-P0-03: 在 exclusiveStorageGuard 排他写锁内、删 txFile 之前同步清空 LibraryStateDb WAL 并触发宿主清理
                            try {
                                invokeContextHookReflectively(
                                    className = "com.withyou.couple_photo_prototype.LibraryStateDb",
                                    methodName = "clearAllForContext",
                                )
                            } finally {
                                onInvalidateStateWal()
                            }
                        },
                        onInvalidateWalCacheOnly = {
                            invokeContextHookReflectively(
                                className = "com.withyou.couple_photo_prototype.LibraryStateDb",
                                methodName = "clearAllForContext",
                            )
                        },
                    )
                    staged.delete()
                    decrypted.delete()
                    commitFingerprint?.let { clearPassphraseThrottle(it) }
                    removeSessionFingerprint(sessionId)
                    removeSessionMappings(sessionId)
                    try {
                        val pyramidDir = File(activity.cacheDir, "thumb_pyramid_v11")
                        if (pyramidDir.isDirectory) {
                            pyramidDir.listFiles()?.forEach { f ->
                                if (f.isFile) runCatching { f.delete() }
                            }
                        }
                    } catch (_: Throwable) {
                    }
                    try {
                        onClearThumbCache()
                    } catch (_: Exception) {
                    }
                    if (commitOutcome.status == BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING) {
                        ErrorClassifier.DiagnosticRing.record(
                            "backup",
                            "commit_restore",
                            commitOutcome.errorCode ?: BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING,
                        )
                    } else {
                        ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", "ok")
                    }
                    postResult(result, buildCommitRestorePayload(commitOutcome))
                } catch (error: BackupArchiveEngine.BackupException) {
                    ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", error.errorCode)
                    val failureMap = mutableMapOf<String, Any>(
                        "status" to "failure",
                        "errorCode" to error.errorCode,
                    )
                    if (error.errorCode == ErrorClassifier.CODE_WRONG_PASSPHRASE && commitFingerprint != null) {
                        val nextCooldown = recordPassphraseFailure(commitFingerprint)
                        if (nextCooldown > 0L) {
                            failureMap["cooldownRemainingMs"] = nextCooldown
                        }
                    }
                    if (error.errorCode == ErrorClassifier.CODE_ROLLBACK_INCOMPLETE) {
                        failureMap["rollbackIncomplete"] = true
                    }
                    if (error.errorCode == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING ||
                        error.errorCode == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED
                    ) {
                        failureMap["cleanupPending"] = true
                        failureMap["committedCleanupPending"] = true
                        if (error.errorCode == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED) {
                            failureMap["verificationRequired"] = true
                            failureMap["writeGateRequired"] = true
                        }
                    }
                    postResult(result, failureMap)
                } catch (t: Throwable) {
                    val cause = t.cause
                    val code = if (cause is BackupArchiveEngine.BackupException) {
                        cause.errorCode
                    } else {
                        ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    }
                    ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", code)
                    val failureMap = mutableMapOf<String, Any>(
                        "status" to "failure",
                        "errorCode" to code,
                    )
                    if (code == ErrorClassifier.CODE_ROLLBACK_INCOMPLETE) {
                        failureMap["rollbackIncomplete"] = true
                    }
                    if (code == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_PENDING ||
                        code == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED
                    ) {
                        failureMap["cleanupPending"] = true
                        failureMap["committedCleanupPending"] = true
                        if (code == BackupArchiveEngine.CODE_COMMITTED_CLEANUP_VERIFICATION_REQUIRED) {
                            failureMap["verificationRequired"] = true
                            failureMap["writeGateRequired"] = true
                        }
                    }
                    postResult(result, failureMap)
                } finally {
                    try { decrypted.delete() } catch (_: Exception) {}
                    activeDecryptedTempNames.remove(decrypted.name)
                    runningInBackground = false
                    busy.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            runningInBackground = false
            busy.set(false)
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore", ErrorClassifier.CODE_BUSY)
            result.success(mapOf("status" to "failure", "errorCode" to "busy"))
        } catch (t: Throwable) {
            runningInBackground = false
            busy.set(false)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "commit_restore_submit", code)
            result.success(mapOf("status" to "failure", "errorCode" to code))
        }
    }

    private fun cancelRestore(rawSessionId: String?, result: MethodChannel.Result) {
        val sessionId = rawSessionId?.trim()
        if (sessionId.isNullOrEmpty() || !isValidUuid(sessionId)) {
            result.success(false)
            return
        }
        // R1-S-17: 取消/重选会话严禁清除按加密文件头指纹持久化的防爆破冷却计数器
        removeSessionFingerprint(sessionId)
        removeSessionMappings(sessionId)
        try {
            backupExecutor.execute {
                val activeTxId = BackupArchiveEngine.activeTxSessionId(filesDir)
                val staged = File(stagingDir, "$sessionId.withyou")
                val decrypted = File(stagingDir, "$sessionId.decrypted.withyou")
                val sandbox = File(restoreTmpRoot, sessionId)
                val rollback = File(rollbackTmpRoot, sessionId)
                val deletedStaged = !staged.exists() || staged.delete()
                val deletedDecrypted = !decrypted.exists() || decrypted.delete()
                val deletedSandbox = !sandbox.exists() || sandbox.deleteRecursively()
                val deletedRollback = if (activeTxId == sessionId || BackupArchiveEngine.hasPendingRestoreTransaction(filesDir)) {
                    true
                } else {
                    !rollback.exists() || rollback.deleteRecursively()
                }
                postResult(result, deletedStaged && deletedDecrypted && deletedSandbox && deletedRollback)
            }
        } catch (_: RejectedExecutionException) {
            result.success(false)
        }
    }

    private fun runExportTask(
        uri: Uri,
        passphrase: String?,
        includeVault: Boolean,
        result: MethodChannel.Result,
    ) {
        stagingDir.mkdirs()
        cleanupExpiredStagingFiles()
        val tempExportFile = File(stagingDir, "${UUID.randomUUID()}.export.tmp")
        activeExportTempNames.add(tempExportFile.name)
        var exportCompleted = false
        try {
            // 1. 先在无锁状态下排空已排队的 storageExecutor 写入（统一锁序：绝不在持有闸门期间等待 storageExecutor）
            storageExecutor.submit { }.get()

            val usableStaging = stagingDir.usableSpace
            if (usableStaging <= BackupArchivePolicy.SPACE_SAFETY_MARGIN_BYTES) {
                throw BackupArchiveEngine.BackupException(
                    "insufficient_space",
                    "Insufficient space to stage private export archive",
                )
            }

            val isEncrypted = !passphrase.isNullOrEmpty()
            // 2. 通过 exclusiveStorageGuard 排他采集 WAL/JSON 统一真源与媒体硬链接快照后在锁外流式打包
            val summary = BackupArchiveEngine.exportLibrarySnapshotToTempFile(
                filesDir = filesDir,
                tempArchiveFile = tempExportFile,
                passphrase = passphrase,
                includeVault = includeVault,
                availableSpaceBytes = usableStaging,
                onProgress = { processed, total ->
                    emitProgress("export", processed, total)
                },
                runExclusiveSnapshot = exclusiveStorageGuard,
                stateReader = stateReader,
            )

            // 3. 排他闸门已释放后再流式复制到用户选择的 SAF URI，杜绝外部慢存储长占写盘闸门
            val outputStream = activity.contentResolver.openOutputStream(uri, "w")
                ?: activity.contentResolver.openOutputStream(uri)
                ?: throw BackupArchiveEngine.BackupException("io_error", "Could not open export destination")

            val buffer = ByteArray(32 * 1024)
            BufferedInputStream(FileInputStream(tempExportFile), 32 * 1024).use { input ->
                outputStream.use { out ->
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        out.write(buffer, 0, read)
                    }
                    out.flush()
                }
            }

            // Preserve a completed destination even if a provider fails during verification.
            exportCompleted = true
            // Some SAF providers allow creation but refuse subsequent reads.
            val savedInput = try { activity.contentResolver.openInputStream(uri) } catch (_: Exception) { null }
            val integrityVerified = if (savedInput == null) {
                false
            } else {
                savedInput.use { BackupArchiveEngine.verifyExportedCopy(tempExportFile, it, passphrase) }
                true
            }

            ErrorClassifier.DiagnosticRing.record("backup", "export", "ok", summary.photoCount + summary.customAudioCount)
            postResult(
                result,
                mapOf(
                    "status" to "success",
                    "integrityVerified" to integrityVerified,
                    "albumCount" to summary.albumCount,
                    "photoCount" to summary.photoCount,
                    "motionPhotoCount" to summary.motionPhotoCount,
                    "whisperCount" to summary.whisperCount,
                    "customAudioCount" to summary.customAudioCount,
                    "voiceNoteCount" to summary.voiceNoteCount,
                    "voiceNoteBytes" to summary.voiceNoteBytes,
                    "isEncrypted" to isEncrypted,
                    "encrypted" to isEncrypted,
                    "hasVault" to summary.hasVault,
                    "vaultItemCount" to summary.vaultItemCount,
                    "vaultAlbumCount" to summary.vaultAlbumCount,
                    "trashCount" to summary.trashCount,
                ),
            )
        } catch (error: BackupArchiveEngine.BackupException) {
            if (!exportCompleted) deleteSafDocumentBestEffort(uri)
            ErrorClassifier.DiagnosticRing.record("backup", "export", error.errorCode)
            postResult(result, mapOf("status" to "failure", "errorCode" to error.errorCode))
        } catch (t: Throwable) {
            if (!exportCompleted) deleteSafDocumentBestEffort(uri)
            val cause = t.cause
            val code = if (cause is BackupArchiveEngine.BackupException) {
                cause.errorCode
            } else {
                ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            }
            ErrorClassifier.DiagnosticRing.record("backup", "export", code)
            postResult(result, mapOf("status" to "failure", "errorCode" to code))
        } finally {
            try { tempExportFile.delete() } catch (_: Exception) {}
            activeExportTempNames.remove(tempExportFile.name)
        }
    }

    private fun deleteSafDocumentBestEffort(uri: Uri) {
        val deleteMethod = documentsContractDeleteMethod ?: return
        try {
            deleteMethod.invoke(null, activity.contentResolver, uri)
        } catch (_: Throwable) {
        }
    }

    private fun runInspectTask(uri: Uri, rawUriKey: String?, result: MethodChannel.Result) {
        stagingDir.mkdirs()
        cleanupExpiredStagingFiles()
        val sessionId = UUID.randomUUID().toString()
        val stagedFile = File(stagingDir, "$sessionId.withyou")
        try {
            // 同分区预留空间按 2 * declaredSize + 16MB（加密包需额外容纳解锁明文暂存或解压）；未知长度限制为可用余量一半
            val usableCache = stagingDir.usableSpace
            if (usableCache <= BackupArchivePolicy.SPACE_SAFETY_MARGIN_BYTES) {
                throw BackupArchiveEngine.BackupException("insufficient_space", "Not enough space to stage and inspect backup")
            }
            val declaredSize = queryUriSize(uri)
            val maxStagingBytes: Long
            if (declaredSize > 0L) {
                val doubleEstimated = if (declaredSize > Long.MAX_VALUE / 2L) Long.MAX_VALUE else declaredSize * 2L
                if (!BackupArchivePolicy.hasSufficientRestoreSpace(usableCache, doubleEstimated)) {
                    throw BackupArchiveEngine.BackupException("insufficient_space", "Not enough space to stage and inspect backup")
                }
                maxStagingBytes = (usableCache - BackupArchivePolicy.SPACE_SAFETY_MARGIN_BYTES).coerceAtLeast(0L)
            } else {
                maxStagingBytes = ((usableCache - BackupArchivePolicy.SPACE_SAFETY_MARGIN_BYTES) / 2L).coerceAtLeast(0L)
            }

            val input = activity.contentResolver.openInputStream(uri)
                ?: throw BackupArchiveEngine.BackupException("io_error", "Could not open selected backup file")
            emitProgress("inspect", 0, 100)
            input.use { source ->
                BackupArchiveEngine.copyStreamWithBudget(
                    source = source,
                    destFile = stagedFile,
                    maxBytes = maxStagingBytes,
                    onBytesCopied = { copied ->
                        if (declaredSize > 0L) {
                            emitProgress("inspect", ((copied * 50L) / declaredSize).toInt().coerceIn(0, 50), 100)
                        }
                    },
                )
            }

            if (rawUriKey != null) {
                rememberUriSessionMapping(rawUriKey, sessionId)
            }

            if (Wye1CryptoStream.isWye1File(stagedFile)) {
                val header = Wye1CryptoStream.readHeader(stagedFile)
                val fp = BackupPassphraseThrottleStore.computeHeaderFingerprint(header)
                rememberSessionFingerprint(sessionId, fp)
                val activeCooldownMs = checkPassphraseCooldownRemainingMs(fp)
                val inspectMap = mutableMapOf<String, Any>(
                    "status" to "ready",
                    "sessionId" to sessionId,
                    "isEncrypted" to true,
                    "encrypted" to true,
                    "requiresPassphrase" to true,
                    "schemaVersion" to header.schemaVersion,
                    "localHasVault" to hasLocalVaultFiles(),
                )
                if (activeCooldownMs > 0L) {
                    inspectMap["cooldownRemainingMs"] = activeCooldownMs
                }
                postResult(result, inspectMap)
                return
            }

            val summary = BackupArchiveEngine.inspectArchive(
                archiveFile = stagedFile,
                availableSpaceBytes = filesDir.usableSpace,
                onProgress = { processed, total ->
                    val base = if (declaredSize > 0L) 50 else 0
                    val span = 100 - base
                    val step = if (total > 0) (processed * span / total).coerceIn(0, span) else 0
                    emitProgress("inspect", (base + step).coerceIn(0, 100), 100)
                },
            )
            postResult(result, buildReadyInspectPayload(sessionId, summary, isEncrypted = false))
        } catch (error: BackupArchiveEngine.BackupException) {
            stagedFile.delete()
            removeSessionMappings(sessionId)
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", error.errorCode)
            postResult(result, mapOf("status" to "failure", "errorCode" to error.errorCode))
        } catch (t: Throwable) {
            stagedFile.delete()
            removeSessionMappings(sessionId)
            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("backup", "inspect", code)
            postResult(result, mapOf("status" to "failure", "errorCode" to code))
        }
    }

    private fun buildReadyInspectPayload(
        sessionId: String,
        summary: BackupArchiveEngine.InspectSummary,
        isEncrypted: Boolean,
    ): Map<String, Any> = mapOf(
        "status" to "ready",
        "sessionId" to sessionId,
        "albumCount" to summary.albumCount,
        "photoCount" to summary.photoCount,
        "motionPhotoCount" to summary.motionPhotoCount,
        "whisperCount" to summary.whisperCount,
        "customAudioCount" to summary.customAudioCount,
        "customAudioBytes" to summary.customAudioBytes,
        "voiceNoteCount" to summary.voiceNoteCount,
        "voiceNoteBytes" to summary.voiceNoteBytes,
        "exportedAtMs" to summary.exportedAtMs,
        "estimatedBytes" to summary.estimatedBytes,
        "trashCount" to summary.trashCount,
        "hasVault" to summary.hasVault,
        "vaultItemCount" to summary.vaultItemCount,
        "vaultAlbumCount" to summary.vaultAlbumCount,
        "schemaVersion" to summary.schemaVersion,
        "isEncrypted" to isEncrypted,
        "encrypted" to isEncrypted,
        "requiresPassphrase" to false,
        "localHasVault" to hasLocalVaultFiles(),
    )

    private fun hasLocalVaultFiles(): Boolean {
        if (File(filesDir, BackupArchiveEngine.ENTRY_VAULT_HEADER).isFile) return true
        if (File(filesDir, BackupArchiveEngine.ENTRY_VAULT_STATE_PRIMARY).isFile) return true
        val primaryDir = File(filesDir, "vault_media/primary")
        return primaryDir.isDirectory && (primaryDir.listFiles()?.any { it.isFile } == true)
    }

    private fun rememberUriSessionMapping(rawUriKey: String, sessionId: String) {
        synchronized(uriSessionLock) {
            while (uriToSessionMap.size >= MAX_URI_SESSION_CACHE && !uriToSessionMap.containsKey(rawUriKey)) {
                val eldest = uriToSessionMap.entries.firstOrNull()?.key ?: break
                uriToSessionMap.remove(eldest)
            }
            uriToSessionMap[rawUriKey] = sessionId
        }
    }

    private fun removeSessionMappings(sessionId: String) {
        synchronized(uriSessionLock) {
            val it = uriToSessionMap.entries.iterator()
            while (it.hasNext()) {
                if (it.next().value == sessionId) {
                    it.remove()
                }
            }
        }
    }

    private fun resolveSessionIdArg(sessionId: String?, uri: String?): String? {
        val direct = sessionId?.trim()?.takeIf { it.isNotEmpty() }
        if (direct != null) {
            if (isValidUuid(direct)) return direct
            synchronized(uriSessionLock) { uriToSessionMap[direct] }?.let { return it }
        }
        val uriKey = uri?.trim()?.takeIf { it.isNotEmpty() }
        if (uriKey != null) {
            if (isValidUuid(uriKey)) return uriKey
            synchronized(uriSessionLock) { uriToSessionMap[uriKey] }?.let { return it }
        }
        return direct ?: uriKey
    }

    private fun parseUriSafely(rawUri: String): Uri? {
        val method = uriParseMethod ?: return null
        return try {
            method.invoke(null, rawUri) as? Uri
        } catch (_: Throwable) {
            null
        }
    }

    private fun isDecodableImageFile(file: File): Boolean {
        if (!file.isFile || file.length() <= 0L) return false
        return try {
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, options)
            options.outWidth > 0 && options.outHeight > 0
        } catch (_: Exception) {
            false
        }
    }

    private fun queryUriSize(uri: Uri): Long = try {
        activity.contentResolver.openAssetFileDescriptor(uri, "r")?.use { it.length } ?: -1L
    } catch (_: Exception) {
        -1L
    }

    private fun cleanupExpiredStagingFiles() {
        val cutoff = System.currentTimeMillis() - STAGING_EXPIRE_MS
        val protectedTxSessionId = BackupArchiveEngine.activeTxSessionId(filesDir)
        stagingDir.listFiles()?.filter {
            it.isFile &&
                !activeExportTempNames.contains(it.name) &&
                !activeDecryptedTempNames.contains(it.name) &&
                it.lastModified() in 1L until cutoff
        }?.forEach { it.delete() }
        restoreTmpRoot.listFiles()?.filter {
            it.name != protectedTxSessionId && it.lastModified() in 1L until cutoff
        }?.forEach { it.deleteRecursively() }
        // An unreadable transaction cannot identify its only rollback copy.
        if (BackupArchiveEngine.hasPendingRestoreTransaction(filesDir)) return
        rollbackTmpRoot.listFiles()?.filter {
            it.name != protectedTxSessionId && it.lastModified() in 1L until cutoff
        }?.forEach { it.deleteRecursively() }
    }

    private fun isValidUuid(id: String): Boolean = try {
        UUID.fromString(id).toString() == id
    } catch (_: Exception) {
        false
    }

    private fun migrationMeter(transport: MigrationChannels, phase: String) =
        LanMigrationProgress(transport::elapsedRealtime) { values ->
            val payload = values + mapOf("phase" to phase, "processed" to values["transferredFiles"], "total" to values["totalFiles"])
            mainHandler.post { if (!disposed) runCatching { progressSink?.success(payload) } }
        }

    private fun emitProgress(phase: String, processed: Int, total: Int) {
        val payload = mapOf(
            "phase" to phase,
            "processed" to processed,
            "total" to total,
        )
        mainHandler.post {
            if (disposed) return@post
            try {
                progressSink?.success(payload)
            } catch (_: Exception) {
            }
        }
    }

    private fun resolveThrottleFingerprint(sessionId: String, stagedFile: File): String? {
        val cached = lookupSessionFingerprint(sessionId)
        if (cached != null) return cached
        val computed = BackupPassphraseThrottleStore.computeFileFingerprintOrNull(stagedFile) ?: return null
        rememberSessionFingerprint(sessionId, computed)
        return computed
    }

    private fun checkPassphraseCooldownRemainingMs(fingerprint: String): Long =
        BackupPassphraseThrottleStore.checkCooldownRemainingMs(
            filesDir = filesDir,
            fingerprint = fingerprint,
            currentBootCount = BackupPassphraseThrottleStore.readBootCountReflectively(activity),
        )

    private fun recordPassphraseFailure(fingerprint: String): Long =
        BackupPassphraseThrottleStore.recordFailure(
            filesDir = filesDir,
            fingerprint = fingerprint,
            currentBootCount = BackupPassphraseThrottleStore.readBootCountReflectively(activity),
        )

    private fun clearPassphraseThrottle(fingerprint: String) {
        BackupPassphraseThrottleStore.clearOnSuccess(filesDir = filesDir, fingerprint = fingerprint)
    }

    private fun invokeContextHookReflectively(className: String, methodName: String) {
        val ctxObj: Any = try {
            activity.javaClass.getMethod("getApplicationContext").invoke(activity) ?: activity
        } catch (_: Throwable) {
            activity
        }
        val contextCls = Class.forName("android.content.Context")
        check(contextCls.isInstance(ctxObj)) { "Restore hook context unavailable" }
        val targetCls = Class.forName(className)
        val direct = runCatching { targetCls.getMethod(methodName, contextCls) }.getOrNull()
        if (direct != null && java.lang.reflect.Modifier.isStatic(direct.modifiers)) {
            direct.invoke(null, ctxObj)
            return
        }
        val companionObj = targetCls.getField("Companion").get(null)
            ?: throw IllegalStateException("Restore hook unavailable")
        companionObj.javaClass.getMethod(methodName, contextCls).invoke(companionObj, ctxObj)
    }

    private fun postResult(result: MethodChannel.Result, payload: Any) {
        mainHandler.post {
            if (disposed) return@post
            try {
                result.success(payload)
            } catch (_: Exception) {
            }
        }
    }
}
