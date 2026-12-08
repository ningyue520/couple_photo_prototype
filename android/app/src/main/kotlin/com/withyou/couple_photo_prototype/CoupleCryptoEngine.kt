package com.withyou.couple_photo_prototype

import java.math.BigInteger
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Arrays
import java.util.Locale
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * 《与你同框》V11.0 端到端零知识加密与安全守卫引擎（纯 JVM / Kotlin，零 Android 依赖，兼容 minSdk = 24）。
 *
 * 模块组成：
 * 1. [X25519Pure]：严格遵循 RFC 7748 的纯 Kotlin X25519 密钥交换（BigInteger Montgomery ladder，
 *    含 scalar clamping、清除 u-coordinate bit 255、小端编解码、以及低阶点全零共享密钥硬拒绝）；
 * 2. [CoupleCryptoEngine]：RFC 5869 HKDF-SHA256、AES-256-GCM 零知识信封（`[1B version=1][12B IV][ct+16B tag]`）、
 *    媒体分块 AAD 绑定流式加解密（防分块乱序/替换）以及 4 枚默契安全纹章指纹确定性派生；
 * 3. [SyncSecurityGuard]：暗室（Vault）路径、路径穿越（`..`）、控制字符与绝对系统路径外泄硬拦截守卫。
 *
 * 所有编解码均规避 API 26+ 的 `java.util.Base64` 与 `java.nio.file`，确保 Android 7.0 (API 24)–Android 16 全量兼容。
 */
object X25519Pure {
    const val KEY_SIZE_BYTES = 32

    /** 素数域模数 p = 2^255 - 19 */
    private val FIELD_PRIME: BigInteger = BigInteger.ONE.shiftLeft(255).subtract(BigInteger.valueOf(19L))

    /** 费马小定理求逆指数 p - 2 = 2^255 - 21 */
    private val FIELD_PRIME_MINUS_2: BigInteger = FIELD_PRIME.subtract(BigInteger.valueOf(2L))

    /** Curve25519 Montgomery 常数 a24 = (486662 - 2) / 4 = 121665 */
    private val A24: BigInteger = BigInteger.valueOf(121665L)

    /** RFC 7748 标准基点 u = 9（32 字节小端编码） */
    private val BASEPOINT_U: ByteArray = ByteArray(KEY_SIZE_BYTES).apply {
        this[0] = 9.toByte()
    }

    private val secureRandom = SecureRandom()

    data class KeyPair(
        val privateKey: ByteArray,
        val publicKey: ByteArray,
    ) {
        override fun equals(other: Any?): Boolean {
            if (this === other) return true
            if (other !is KeyPair) return false
            return privateKey.contentEquals(other.privateKey) && publicKey.contentEquals(other.publicKey)
        }

        override fun hashCode(): Int = 31 * privateKey.contentHashCode() + publicKey.contentHashCode()
    }

    /**
     * 生成 32 字节安全随机 X25519 私钥，并按 RFC 7748 Section 5 规范完成 clamping。
     */
    fun generatePrivateKey(): ByteArray {
        val raw = ByteArray(KEY_SIZE_BYTES)
        secureRandom.nextBytes(raw)
        return clampScalar(raw)
    }

    /**
     * 生成一对 X25519 密钥（私钥 + 对应 32 字节公钥）。
     */
    fun generateKeyPair(): KeyPair {
        val priv = generatePrivateKey()
        val pub = publicFromPrivate(priv)
        return KeyPair(privateKey = priv, publicKey = pub)
    }

    /**
     * 按 RFC 7748 Section 5 对 32 字节标量执行 clamping：
     * - 清除字节 0 最低 3 位（bit 0, 1, 2）；
     * - 清除字节 31 最高位（bit 255）；
     * - 置位字节 31 次高位（bit 254）。
     */
    fun clampScalar(rawPriv32: ByteArray): ByteArray {
        require(rawPriv32.size == KEY_SIZE_BYTES) {
            "X25519 private key must be $KEY_SIZE_BYTES bytes, got ${rawPriv32.size}"
        }
        val clamped = rawPriv32.copyOf(KEY_SIZE_BYTES)
        clamped[0] = (clamped[0].toInt() and 0xF8).toByte()
        clamped[31] = ((clamped[31].toInt() and 0x7F) or 0x40).toByte()
        return clamped
    }

    /**
     * 从 32 字节私钥派生 32 字节 X25519 公钥：`X25519(priv32, basepoint=9)`。
     */
    fun publicFromPrivate(priv32: ByteArray): ByteArray {
        require(priv32.size == KEY_SIZE_BYTES) {
            "X25519 private key must be $KEY_SIZE_BYTES bytes, got ${priv32.size}"
        }
        return scalarmult(priv32, BASEPOINT_U)
    }

    /**
     * 计算 X25519 共享密钥并执行全零低阶点检查（RFC 7748 Section 6.1）：
     * 若对方公钥属于低阶点导致共享密钥全零，立即抛出 [IllegalArgumentException]，严禁返回全零密钥。
     */
    fun sharedSecret(priv32: ByteArray, peerPub32: ByteArray): ByteArray {
        require(priv32.size == KEY_SIZE_BYTES) {
            "X25519 private key must be $KEY_SIZE_BYTES bytes, got ${priv32.size}"
        }
        require(peerPub32.size == KEY_SIZE_BYTES) {
            "X25519 peer public key must be $KEY_SIZE_BYTES bytes, got ${peerPub32.size}"
        }
        val secret = scalarmult(priv32, peerPub32)
        if (isAllZeroConstantTime(secret)) {
            Arrays.fill(secret, 0.toByte())
            throw IllegalArgumentException("X25519 shared secret is all-zero (rejected low-order peer public key)")
        }
        return secret
    }

    /**
     * 纯 RFC 7748 Section 5 标量乘法 `X25519(k, u)`（支持官方 Section 6.1 测试向量直检）。
     */
    fun scalarmult(scalar32: ByteArray, uCoordinate32: ByteArray): ByteArray {
        require(scalar32.size == KEY_SIZE_BYTES) {
            "X25519 scalar must be $KEY_SIZE_BYTES bytes, got ${scalar32.size}"
        }
        require(uCoordinate32.size == KEY_SIZE_BYTES) {
            "X25519 u-coordinate must be $KEY_SIZE_BYTES bytes, got ${uCoordinate32.size}"
        }

        val clampedScalar = clampScalar(scalar32)
        val k = decodeLittleEndianUnsigned(clampedScalar)
        val u = decodeUCoordinate(uCoordinate32).mod(FIELD_PRIME)

        val x1 = u
        var x2 = BigInteger.ONE
        var z2 = BigInteger.ZERO
        var x3 = u
        var z3 = BigInteger.ONE
        var swap = 0

        for (t in 254 downTo 0) {
            val kt = if (k.testBit(t)) 1 else 0
            swap = swap xor kt
            if (swap != 0) {
                val tmpX = x2
                x2 = x3
                x3 = tmpX
                val tmpZ = z2
                z2 = z3
                z3 = tmpZ
            }
            swap = kt

            val a = x2.add(z2).mod(FIELD_PRIME)
            val aa = a.multiply(a).mod(FIELD_PRIME)
            val b = x2.subtract(z2).mod(FIELD_PRIME)
            val bb = b.multiply(b).mod(FIELD_PRIME)
            val e = aa.subtract(bb).mod(FIELD_PRIME)
            val c = x3.add(z3).mod(FIELD_PRIME)
            val d = x3.subtract(z3).mod(FIELD_PRIME)
            val da = d.multiply(a).mod(FIELD_PRIME)
            val cb = c.multiply(b).mod(FIELD_PRIME)

            val daPlusCb = da.add(cb).mod(FIELD_PRIME)
            x3 = daPlusCb.multiply(daPlusCb).mod(FIELD_PRIME)

            val daMinusCb = da.subtract(cb).mod(FIELD_PRIME)
            z3 = x1.multiply(daMinusCb.multiply(daMinusCb).mod(FIELD_PRIME)).mod(FIELD_PRIME)

            x2 = aa.multiply(bb).mod(FIELD_PRIME)
            z2 = e.multiply(aa.add(A24.multiply(e)).mod(FIELD_PRIME)).mod(FIELD_PRIME)
        }

        if (swap != 0) {
            val tmpX = x2
            x2 = x3
            x3 = tmpX
            val tmpZ = z2
            z2 = z3
            z3 = tmpZ
        }

        // 遵循 RFC 7748: x_2 * (z_2^(p - 2)) mod p；当 z_2 == 0 时 0^(p-2) = 0 不会抛异常
        val z2Inv = z2.modPow(FIELD_PRIME_MINUS_2, FIELD_PRIME)
        val outU = x2.multiply(z2Inv).mod(FIELD_PRIME)
        Arrays.fill(clampedScalar, 0.toByte())
        return encodeUCoordinate(outU)
    }

    /**
     * 解码 32 字节小端 u 坐标，并按 RFC 7748 清除最高位 bit 255（最后字节 `& 0x7F`）。
     */
    internal fun decodeUCoordinate(u32: ByteArray): BigInteger {
        val masked = u32.copyOf(KEY_SIZE_BYTES)
        masked[31] = (masked[31].toInt() and 0x7F).toByte()
        return decodeLittleEndianUnsigned(masked)
    }

    private fun decodeLittleEndianUnsigned(le32: ByteArray): BigInteger {
        val be = ByteArray(le32.size)
        for (i in le32.indices) {
            be[i] = le32[le32.size - 1 - i]
        }
        return BigInteger(1, be)
    }

    internal fun encodeUCoordinate(u: BigInteger): ByteArray {
        val normalized = u.mod(FIELD_PRIME)
        val be = normalized.toByteArray()
        val out = ByteArray(KEY_SIZE_BYTES)
        var dst = 0
        var src = be.size - 1
        while (src >= 0 && dst < KEY_SIZE_BYTES) {
            out[dst] = be[src]
            dst++
            src--
        }
        return out
    }

    /** 常时全零检查，避免短路泄露共享密钥字节信息。 */
    internal fun isAllZeroConstantTime(bytes: ByteArray): Boolean {
        var acc = 0
        for (b in bytes) {
            acc = acc or (b.toInt() and 0xFF)
        }
        return acc == 0
    }
}

/**
 * 端到端零知识加密引擎：HKDF-SHA256、AES-256-GCM 零知识信封、媒体分块流式加解密与 4 枚默契安全纹章指纹。
 */
object CoupleCryptoEngine {
    const val PROTOCOL_VERSION = 1
    const val ENVELOPE_VERSION_1: Byte = 1.toByte()
    const val KEY_SIZE_BYTES = 32
    const val HMAC_SHA256_BYTES = 32
    const val GCM_IV_BYTES = 12
    const val GCM_TAG_BYTES = 16
    const val GCM_TAG_BITS = 128
    const val ENVELOPE_HEADER_BYTES = 1 + GCM_IV_BYTES
    const val MIN_ENVELOPE_BYTES = ENVELOPE_HEADER_BYTES + GCM_TAG_BYTES
    const val SAFETY_EMBLEM_COUNT = 4
    const val SAFETY_CHECK_CODE_LENGTH = 8
    const val SAFETY_EMBLEM_V2_PROTOCOL_VERSION = 2
    const val SAFETY_EMBLEM_V2_SCOPE = "identity_and_space_key"

    private const val HMAC_ALGORITHM = "HmacSHA256"
    private const val AES_GCM_TRANSFORMATION = "AES/GCM/NoPadding"
    private const val BASE64_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    private const val SAFETY_CODE_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
    private val HEX_CHARS = "0123456789abcdef".toCharArray()
    private val SHA256_HEX_REGEX = Regex("^[0-9a-f]{64}$")

    private val SAFETY_EMBLEM_SALT = "withyou-v11-safety-emblem-salt".toByteArray(StandardCharsets.UTF_8)
    private val SAFETY_EMBLEM_INFO = "withyou:v11:safety-emblems:v1".toByteArray(StandardCharsets.UTF_8)
    private val SAFETY_EMBLEM_V2_SALT = "withyou-v11-safety-emblem-v2-salt".toByteArray(StandardCharsets.UTF_8)

    /** 16 枚高辨识度浪漫默契安全纹章目录（双端确定性无放回选 4 枚用于防中间人目视核对）。 */
    val SAFETY_EMBLEM_CATALOG: List<String> = listOf(
        "wax_rose",
        "crescent_moon",
        "paper_crane",
        "warm_lantern",
        "sea_shell",
        "pine_cone",
        "starlight_compass",
        "sakura_petal",
        "polaroid_frame",
        "vintage_key",
        "hourglass_sand",
        "clover_leaf",
        "cloud_whale",
        "sunflower_seed",
        "music_vinyl",
        "coffee_cup",
    )

    /** V11.8 R6 跨端统一 16 枚安全纹章词表（严格按顺序与 Dart `SyncCryptoHelper.emblemCatalog` 对齐）。 */
    val SAFETY_EMBLEM_CATALOG_V2: List<String> = listOf(
        "moon",
        "pine",
        "shell",
        "spark",
        "lantern",
        "wave",
        "leaf",
        "bell",
        "cloud",
        "compass",
        "feather",
        "pearl",
        "bridge",
        "lotus",
        "prism",
        "kite",
    )

    private val BASE64_DECODE_TABLE = IntArray(128) { -1 }.apply {
        for (i in BASE64_ALPHABET.indices) {
            this[BASE64_ALPHABET[i].code] = i
        }
    }

    private val secureRandom = SecureRandom()

    data class SafetyFingerprint(
        val emblemIds: List<String>,
        val checkCode: String,
        val digestHex: String,
    ) {
        val formattedCheckCode: String
            get() = if (checkCode.length == 8) {
                "${checkCode.substring(0, 4)}-${checkCode.substring(4, 8)}"
            } else {
                checkCode
            }

        fun toMap(): Map<String, Any> = mapOf(
            "emblemIds" to emblemIds,
            "checkCode" to checkCode,
            "formattedCheckCode" to formattedCheckCode,
            "digestHex" to digestHex,
        )
    }

    /** V11.8 R6 空间主密钥 + 双方身份公钥强绑定安全纹章 V2 指纹。 */
    data class BoundSafetyFingerprint(
        val protocolVersion: Int = SAFETY_EMBLEM_V2_PROTOCOL_VERSION,
        val scope: String = SAFETY_EMBLEM_V2_SCOPE,
        val emblemIds: List<String>,
        val checkCode: String,
        val commitmentHex: String,
        val keyVersion: Int,
    ) {
        val formattedCheckCode: String
            get() = if (checkCode.length == 8) {
                "${checkCode.substring(0, 4)}-${checkCode.substring(4, 8)}"
            } else {
                checkCode
            }

        fun toMap(): Map<String, Any> = mapOf(
            "protocolVersion" to protocolVersion,
            "scope" to scope,
            "emblemIds" to emblemIds,
            "checkCode" to checkCode,
            "formattedCheckCode" to formattedCheckCode,
            "commitmentHex" to commitmentHex,
            "keyVersion" to keyVersion,
        )
    }

    fun randomBytes(length: Int): ByteArray {
        require(length >= 0) { "length must be non-negative" }
        val out = ByteArray(length)
        if (length > 0) secureRandom.nextBytes(out)
        return out
    }

    fun zeroize(vararg arrays: ByteArray?) {
        for (arr in arrays) {
            if (arr != null) Arrays.fill(arr, 0.toByte())
        }
    }

    fun constantTimeEquals(a: ByteArray, b: ByteArray): Boolean = MessageDigest.isEqual(a, b)

    /**
     * RFC 5869 HKDF-Extract(salt, IKM) -> PRK (32 bytes)。
     * 当 `salt` 为 null 或空数组时，按 RFC 5869 Section 2.2 默认使用 32 字节全零数组。
     */
    fun hkdfExtract(salt: ByteArray?, ikm: ByteArray): ByteArray {
        val effectiveSalt = if (salt == null || salt.isEmpty()) ByteArray(HMAC_SHA256_BYTES) else salt
        val mac = Mac.getInstance(HMAC_ALGORITHM)
        mac.init(SecretKeySpec(effectiveSalt, HMAC_ALGORITHM))
        return mac.doFinal(ikm)
    }

    /**
     * RFC 5869 HKDF-Expand(PRK, info, L) -> OKM (`length` bytes, 1..8160)。
     */
    fun hkdfExpand(prk: ByteArray, info: ByteArray?, length: Int): ByteArray {
        require(prk.isNotEmpty()) { "HKDF PRK must not be empty" }
        require(length in 1..(255 * HMAC_SHA256_BYTES)) {
            "HKDF output length must be in 1..${255 * HMAC_SHA256_BYTES}, got $length"
        }
        val blocks = (length + HMAC_SHA256_BYTES - 1) / HMAC_SHA256_BYTES
        val okm = ByteArray(length)
        val mac = Mac.getInstance(HMAC_ALGORITHM)
        val keySpec = SecretKeySpec(prk, HMAC_ALGORITHM)
        var previousBlock = ByteArray(0)
        var offset = 0
        for (counter in 1..blocks) {
            mac.init(keySpec)
            if (previousBlock.isNotEmpty()) {
                mac.update(previousBlock)
            }
            if (info != null && info.isNotEmpty()) {
                mac.update(info)
            }
            mac.update(counter.toByte())
            previousBlock = mac.doFinal()
            val copyLen = minOf(HMAC_SHA256_BYTES, length - offset)
            System.arraycopy(previousBlock, 0, okm, offset, copyLen)
            offset += copyLen
        }
        Arrays.fill(previousBlock, 0.toByte())
        return okm
    }

    /** 一步执行 HKDF-SHA256 Extract + Expand。 */
    fun hkdfDeriveKey(
        ikm: ByteArray,
        salt: ByteArray?,
        info: ByteArray?,
        length: Int = KEY_SIZE_BYTES,
    ): ByteArray {
        val prk = hkdfExtract(salt, ikm)
        return try {
            hkdfExpand(prk, info, length)
        } finally {
            Arrays.fill(prk, 0.toByte())
        }
    }

    /** 从空间主密钥按用途域标签派生独立 32 字节子密钥（如 `oplog` / `media` / `capsule`）。 */
    fun derivePurposeSubkey(
        spaceMasterKey32: ByteArray,
        purpose: String,
        keyEpoch: Int = 1,
    ): ByteArray {
        require(spaceMasterKey32.size == KEY_SIZE_BYTES) {
            "Space master key must be $KEY_SIZE_BYTES bytes"
        }
        val safePurpose = purpose.trim()
        require(safePurpose.isNotEmpty()) { "Key derivation purpose must not be blank" }
        val salt = "withyou:v11:epoch:$keyEpoch".toByteArray(StandardCharsets.UTF_8)
        val info = "withyou:v11:subkey:$safePurpose".toByteArray(StandardCharsets.UTF_8)
        return hkdfDeriveKey(spaceMasterKey32, salt, info, KEY_SIZE_BYTES)
    }

    /**
     * AES-256-GCM 零知识信封加密。
     * 输出二进制格式：`[1B version=1][12B random IV][ciphertext + 16B GCM tag]`。
     */
    fun encryptEnvelope(
        key32: ByteArray,
        plaintext: ByteArray,
        aad: ByteArray? = null,
    ): ByteArray {
        require(key32.size == KEY_SIZE_BYTES) { "AES-256 key must be $KEY_SIZE_BYTES bytes, got ${key32.size}" }
        val iv = randomBytes(GCM_IV_BYTES)
        return try {
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key32, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
            if (aad != null && aad.isNotEmpty()) {
                cipher.updateAAD(aad)
            }
            val ciphertextAndTag = cipher.doFinal(plaintext)
            val out = ByteArray(1 + GCM_IV_BYTES + ciphertextAndTag.size)
            out[0] = ENVELOPE_VERSION_1
            System.arraycopy(iv, 0, out, 1, GCM_IV_BYTES)
            System.arraycopy(ciphertextAndTag, 0, out, ENVELOPE_HEADER_BYTES, ciphertextAndTag.size)
            out
        } finally {
            Arrays.fill(iv, 0.toByte())
        }
    }

    /**
     * AES-256-GCM 零知识信封解密。
     * 严格校验长度、版本头 `version=1`、AAD 及 128-bit GCM 认证标签。
     */
    fun decryptEnvelope(
        key32: ByteArray,
        blob: ByteArray,
        aad: ByteArray? = null,
    ): ByteArray {
        require(key32.size == KEY_SIZE_BYTES) { "AES-256 key must be $KEY_SIZE_BYTES bytes, got ${key32.size}" }
        require(blob.size >= MIN_ENVELOPE_BYTES) {
            "Envelope too short: expected >= $MIN_ENVELOPE_BYTES bytes, got ${blob.size}"
        }
        val version = blob[0]
        require(version == ENVELOPE_VERSION_1) {
            "Unsupported envelope version: ${version.toInt() and 0xFF}"
        }
        val iv = blob.copyOfRange(1, ENVELOPE_HEADER_BYTES)
        return try {
            val cipher = Cipher.getInstance(AES_GCM_TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key32, "AES"), GCMParameterSpec(GCM_TAG_BITS, iv))
            if (aad != null && aad.isNotEmpty()) {
                cipher.updateAAD(aad)
            }
            cipher.doFinal(blob, ENVELOPE_HEADER_BYTES, blob.size - ENVELOPE_HEADER_BYTES)
        } finally {
            Arrays.fill(iv, 0.toByte())
        }
    }

    /**
     * 将照片、语音留声（`voice_*.m4a`）或时间胶囊（`capsule:<id>`）逻辑键统一规范为 64 位小写 hex：
     * - 若输入本身已是合法 64-hex 照片哈希，原样返回小写（保持既有照片分片 AAD 100% 不变）；
     * - 否则在通过安全校验（拒绝空串、空字节、路径穿越与暗室特征）后返回 `sha256Hex(trimmed)`，
     *   与 Dart 侧 `CoupleSpaceStore.canonicalChunkBlobHash` 逐比特一致。
     */
    fun deriveLogicalBlobSha256(logicalKey: String): String {
        val trimmed = logicalKey.trim()
        require(trimmed.isNotEmpty()) { "Logical blob key must not be empty" }
        val lower = trimmed.lowercase(Locale.US)
        if (SHA256_HEX_REGEX.matches(lower)) {
            return lower
        }
        if (trimmed.indexOf('\u0000') >= 0 ||
            lower.contains("..") ||
            lower.contains('/') ||
            lower.contains('\\') ||
            lower.contains("vault") ||
            lower.contains("decoy") ||
            lower.contains(".wyv")
        ) {
            throw SecurityException("Unsafe logical blob key rejected")
        }
        return sha256Hex(trimmed.toByteArray(StandardCharsets.UTF_8))
    }

    /**
     * 构造媒体分块 AEAD 附加认证数据（AAD），强绑定 `blobSha256 + chunkIndex`（防乱序、防跨文件拼接篡改）；
     * 可选绑定 `isFinal` 与 `totalChunks` 防末尾截断。
     */
    fun buildChunkAad(
        blobSha256: String,
        chunkIndex: Int,
        extraAad: ByteArray? = null,
        isFinal: Boolean? = null,
        totalChunks: Int? = null,
    ): ByteArray {
        val normalizedSha = blobSha256.trim().lowercase(Locale.US)
        require(SHA256_HEX_REGEX.matches(normalizedSha)) {
            "blobSha256 must be a valid 64-char hex SHA-256"
        }
        require(chunkIndex >= 0) { "chunkIndex must be non-negative, got $chunkIndex" }
        if (totalChunks != null) {
            require(totalChunks > 0 && chunkIndex < totalChunks) {
                "Invalid totalChunks=$totalChunks for chunkIndex=$chunkIndex"
            }
        }
        val baseStr = buildString {
            append("withyou:v11:chunk:")
            append(normalizedSha)
            append(':')
            append(chunkIndex)
            if (isFinal != null) {
                append(":final=")
                append(if (isFinal) '1' else '0')
            }
            if (totalChunks != null) {
                append(":total=")
                append(totalChunks)
            }
        }
        val base = baseStr.toByteArray(StandardCharsets.UTF_8)
        if (extraAad == null || extraAad.isEmpty()) return base
        val merged = ByteArray(base.size + 1 + extraAad.size)
        System.arraycopy(base, 0, merged, 0, base.size)
        merged[base.size] = '|'.code.toByte()
        System.arraycopy(extraAad, 0, merged, base.size + 1, extraAad.size)
        return merged
    }

    /**
     * 媒体流式分块加密：每块使用独立随机 12B IV，并将 `blobSha256 + chunkIndex`（及可选 `isFinal`/`totalChunks`）绑定为 GCM AAD。
     */
    fun encryptChunk(
        key32: ByteArray,
        blobSha256: String,
        chunkIndex: Int,
        plaintextChunk: ByteArray,
        extraAad: ByteArray? = null,
        isFinal: Boolean? = null,
        totalChunks: Int? = null,
    ): ByteArray {
        val aad = buildChunkAad(blobSha256, chunkIndex, extraAad, isFinal = isFinal, totalChunks = totalChunks)
        return encryptEnvelope(key32, plaintextChunk, aad)
    }

    /**
     * 媒体流式分块解密：若分块被调换顺序、跨文件替换、截断或内容被篡改，GCM 标签验证立即失败。
     */
    fun decryptChunk(
        key32: ByteArray,
        blobSha256: String,
        chunkIndex: Int,
        encryptedChunk: ByteArray,
        extraAad: ByteArray? = null,
        isFinal: Boolean? = null,
        totalChunks: Int? = null,
    ): ByteArray {
        val aad = buildChunkAad(blobSha256, chunkIndex, extraAad, isFinal = isFinal, totalChunks = totalChunks)
        return decryptEnvelope(key32, encryptedChunk, aad)
    }

    /**
     * 从 32 字节空间主密钥确定性派生 **4 枚互不重复的默契安全纹章 + 8 字符易读校验码**，
     * 供情侣双方配对时面对面或语音核对，彻底防范中间人攻击。
     */
    fun deriveSafetyEmblems(spaceMasterKey32: ByteArray): SafetyFingerprint {
        require(spaceMasterKey32.size == KEY_SIZE_BYTES) {
            "Space master key must be $KEY_SIZE_BYTES bytes, got ${spaceMasterKey32.size}"
        }
        val derived = hkdfDeriveKey(
            ikm = spaceMasterKey32,
            salt = SAFETY_EMBLEM_SALT,
            info = SAFETY_EMBLEM_INFO,
            length = 32,
        )
        try {
            // 无放回确定性抽取 4 枚互不重复纹章（从前 8 字节每 2 字节取无符号 16-bit 索引，消除模偏置）
            val pool = SAFETY_EMBLEM_CATALOG.toMutableList()
            val emblems = ArrayList<String>(SAFETY_EMBLEM_COUNT)
            for (i in 0 until SAFETY_EMBLEM_COUNT) {
                val hi = derived[i * 2].toInt() and 0xFF
                val lo = derived[i * 2 + 1].toInt() and 0xFF
                val idx = ((hi shl 8) or lo) % pool.size
                emblems.add(pool.removeAt(idx))
            }

            // 从第 8..15 字节按标准 Crockford Base32 32 字符易读字母表派生 8 位校验码（跳过易混淆 I/L/O/U）
            val codeBuilder = StringBuilder(SAFETY_CHECK_CODE_LENGTH)
            for (i in 0 until SAFETY_CHECK_CODE_LENGTH) {
                val idx = (derived[8 + i].toInt() and 0xFF) and 0x1F
                codeBuilder.append(SAFETY_CODE_ALPHABET[idx])
            }

            val digestHex = toHex(derived.copyOfRange(16, 32))
            return SafetyFingerprint(
                emblemIds = emblems,
                checkCode = codeBuilder.toString(),
                digestHex = digestHex,
            )
        } finally {
            Arrays.fill(derived, 0.toByte())
        }
    }

    /**
     * V11.8 R6：基于空间主密钥 + `spaceId` + 双方排序公钥 + `keyVersion` 的 RFC 5869 HKDF-SHA256
     * 跨端确定性安全纹章 V2 派生，同时绑定身份公钥与活跃空间密钥（防仅验证公钥却持不同空间密钥的中间人/静默降级）。
     */
    fun deriveBoundSafetyEmblemsV2(
        spaceMasterKey32: ByteArray,
        spaceId: String,
        publicKeyA: String,
        publicKeyB: String,
        keyVersion: Int = 1,
    ): BoundSafetyFingerprint {
        require(spaceMasterKey32.size == KEY_SIZE_BYTES) {
            "Space master key must be $KEY_SIZE_BYTES bytes, got ${spaceMasterKey32.size}"
        }
        val sid = spaceId.trim()
        require(sid.isNotEmpty()) { "spaceId must not be blank" }
        val pkA = publicKeyA.trim()
        val pkB = publicKeyB.trim()
        require(pkA.isNotEmpty() && pkB.isNotEmpty()) {
            "publicKeyA and publicKeyB must not be blank"
        }
        val keys = listOf(pkA, pkB).sorted()
        val ver = maxOf(1, keyVersion)
        val info = "withyou:v11:safety-emblems:v2|$sid|v$ver|${keys[0]}|${keys[1]}"
            .toByteArray(StandardCharsets.UTF_8)
        val okm = hkdfDeriveKey(
            ikm = spaceMasterKey32,
            salt = SAFETY_EMBLEM_V2_SALT,
            info = info,
            length = 32,
        )
        try {
            val commitmentBytes = okm.copyOfRange(0, 16)
            val commitmentHex = try {
                toHex(commitmentBytes)
            } finally {
                Arrays.fill(commitmentBytes, 0.toByte())
            }

            val remaining = SAFETY_EMBLEM_CATALOG_V2.toMutableList()
            val emblems = ArrayList<String>(SAFETY_EMBLEM_COUNT)
            for (i in 0 until SAFETY_EMBLEM_COUNT) {
                val idx = (((okm[i * 2].toInt() and 0xFF) shl 8) or (okm[i * 2 + 1].toInt() and 0xFF)) % remaining.size
                emblems.add(remaining.removeAt(idx))
            }

            // okm[8..12] 共 5 字节 = 40 bits，按大端顺序每 5-bit 映射 1 个 Crockford Base32 字符，得到 8 位确认码
            var bits40 = 0L
            for (i in 0 until 5) {
                bits40 = (bits40 shl 8) or (okm[8 + i].toLong() and 0xFFL)
            }
            val codeBuilder = StringBuilder(SAFETY_CHECK_CODE_LENGTH)
            for (j in 0 until SAFETY_CHECK_CODE_LENGTH) {
                val shift = (SAFETY_CHECK_CODE_LENGTH - 1 - j) * 5
                val idx = ((bits40 ushr shift) and 0x1FL).toInt()
                codeBuilder.append(SAFETY_CODE_ALPHABET[idx])
            }

            return BoundSafetyFingerprint(
                protocolVersion = SAFETY_EMBLEM_V2_PROTOCOL_VERSION,
                scope = SAFETY_EMBLEM_V2_SCOPE,
                emblemIds = emblems,
                checkCode = codeBuilder.toString(),
                commitmentHex = commitmentHex,
                keyVersion = ver,
            )
        } finally {
            Arrays.fill(okm, 0.toByte())
        }
    }

    fun sha256Hex(bytes: ByteArray): String = toHex(MessageDigest.getInstance("SHA-256").digest(bytes))

    fun toHex(bytes: ByteArray): String {
        val out = CharArray(bytes.size * 2)
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            out[i * 2] = HEX_CHARS[v ushr 4]
            out[i * 2 + 1] = HEX_CHARS[v and 0x0F]
        }
        return String(out)
    }

    fun fromHex(hex: String): ByteArray {
        val clean = hex.trim().lowercase(Locale.US)
        require(clean.length % 2 == 0) { "Hex string length must be even" }
        val out = ByteArray(clean.length / 2)
        var i = 0
        while (i < clean.length) {
            val hi = Character.digit(clean[i], 16)
            val lo = Character.digit(clean[i + 1], 16)
            require(hi >= 0 && lo >= 0) { "Invalid hex character at index $i" }
            out[i / 2] = ((hi shl 4) or lo).toByte()
            i += 2
        }
        return out
    }

    /** API 24+ 兼容 RFC 4648 Base64 编码。 */
    fun encodeBase64(bytes: ByteArray): String {
        if (bytes.isEmpty()) return ""
        val sb = StringBuilder(((bytes.size + 2) / 3) * 4)
        var i = 0
        while (i < bytes.size) {
            val b0 = bytes[i].toInt() and 0xFF
            val hasB1 = i + 1 < bytes.size
            val hasB2 = i + 2 < bytes.size
            val b1 = if (hasB1) bytes[i + 1].toInt() and 0xFF else 0
            val b2 = if (hasB2) bytes[i + 2].toInt() and 0xFF else 0
            val triple = (b0 shl 16) or (b1 shl 8) or b2
            sb.append(BASE64_ALPHABET[(triple ushr 18) and 0x3F])
            sb.append(BASE64_ALPHABET[(triple ushr 12) and 0x3F])
            sb.append(if (hasB1) BASE64_ALPHABET[(triple ushr 6) and 0x3F] else '=')
            sb.append(if (hasB2) BASE64_ALPHABET[triple and 0x3F] else '=')
            i += 3
        }
        return sb.toString()
    }

    /** API 24+ 兼容严格 RFC 4648 Base64 解码；非法返回 `null`。 */
    fun decodeBase64OrNull(raw: String): ByteArray? {
        val cleaned = raw.filterNot { it == '\r' || it == '\n' || it == ' ' || it == '\t' }
        if (cleaned.isEmpty()) return ByteArray(0)
        if (cleaned.length % 4 != 0) return null
        val padCount = when {
            cleaned.endsWith("==") -> 2
            cleaned.endsWith("=") -> 1
            else -> 0
        }
        val outLen = (cleaned.length / 4) * 3 - padCount
        val out = ByteArray(outLen)
        var outIdx = 0
        var i = 0
        while (i < cleaned.length) {
            val c0 = decodeBase64Char(cleaned[i])
            val c1 = decodeBase64Char(cleaned[i + 1])
            if (c0 < 0 || c1 < 0) return null
            val ch2 = cleaned[i + 2]
            val ch3 = cleaned[i + 3]
            val isLastQuad = (i + 4 == cleaned.length)
            val c2 = if (ch2 == '=' && isLastQuad && ch3 == '=') 0 else decodeBase64Char(ch2)
            val c3 = if (ch3 == '=' && isLastQuad) 0 else decodeBase64Char(ch3)
            if (c2 < 0 || c3 < 0) return null
            // RFC 4648 Section 3.5: 非零 padding 余位严禁接受（防 Base64 畸形/多态编码）
            if (isLastQuad) {
                if (padCount == 2 && (c1 and 0x0F) != 0) return null
                if (padCount == 1 && (c2 and 0x03) != 0) return null
            }
            val triple = (c0 shl 18) or (c1 shl 12) or (c2 shl 6) or c3
            if (outIdx < outLen) out[outIdx++] = ((triple ushr 16) and 0xFF).toByte()
            if (outIdx < outLen) out[outIdx++] = ((triple ushr 8) and 0xFF).toByte()
            if (outIdx < outLen) out[outIdx++] = (triple and 0xFF).toByte()
            i += 4
        }
        return out
    }

    private fun decodeBase64Char(ch: Char): Int {
        val code = ch.code
        return if (code in 0..127) BASE64_DECODE_TABLE[code] else -1
    }
}

/**
 * 暗室（Vault）硬隔离与路径穿越/系统路径外泄拦截守卫（零 Android 依赖）。
 *
 * 工程铁律：
 * - 暗室任何文件、状态、作用域与元数据 0% 允许进入同步队列；
 * - 任何路径穿越（`..`、URL 编码变体）、控制字符（`< 0x20` / `0x7F`）、绝对系统路径（`/data/...`、`C:\...`、`file://` 等）一律硬拦截。
 */
object SyncSecurityGuard {
    private val WINDOWS_DRIVE_REGEX = Regex("^[a-zA-Z]:")
    private val URI_SCHEME_REGEX = Regex("^[a-zA-Z][a-zA-Z0-9+.-]*://")
    private val FORBIDDEN_VAULT_TOKENS = listOf(
        "vault",
        ".wyv",
        ".wyvm",
        "vault_media",
        "vault_state",
        "vault_header",
        "vault_voice_tmp",
        "vault_staging",
        "vault_transfer_journal",
        "vault_hmac_fallback",
        "private_vault",
        "decoy",
        "keystore",
        "master_key",
        "space_key_seed",
        "tombstone_seed",
        "webdav_seed",
        "cloud_session_seed",
        "backup_staging",
        "backup_restore_tmp",
        "backup_rollback_tmp",
        "restore_rb_tmp",
        "restore_tx",
        "envelope_work",
        "envelope_sessions",
        "shared_envelopes",
    )
    private val FORBIDDEN_SYSTEM_PATH_FRAGMENTS = listOf(
        "/data/user/",
        "/data/user_de/",
        "/data/data/",
        "/storage/emulated/",
        "/sdcard/",
        "/system/",
        "/proc/",
        "/etc/",
        "/dev/",
        "/sys/",
        "shared_prefs/",
        "/databases/",
        "/no_backup/",
    )
    private val FORBIDDEN_PAYLOAD_PATTERNS = listOf(
        "vault_media",
        "vault_state",
        "vault_header",
        "vault_voice_tmp",
        "vault_staging",
        "vault_transfer_journal",
        ".vault_hmac_fallback",
        "private_vault",
        "vault/",
        "/vault",
        ".wyv",
        ".wyvm",
        "withyou_state_wal",
        ".withyou_space_key_seed",
        ".withyou_tombstone_seed",
        ".withyou_webdav_seed",
        ".withyou_cloud_session_seed",
        "backup_staging",
        "backup_restore_tmp",
        "backup_rollback_tmp",
        ".restore_rb_tmp",
        "restore_tx.json",
        "envelope_work",
        "envelope_sessions",
        "shared_envelopes",
        "\"syncscope\":\"vault\"",
        "\"sync_scope\":\"vault\"",
        "\"scope\":\"vault\"",
        "\"syncscope\":\"decoy\"",
        "\"sync_scope\":\"decoy\"",
        "\"scope\":\"decoy\"",
        "\"isvault\":true",
        "\"is_vault\":true",
        "\"vaultmode\":\"primary\"",
        "\"vaultmode\":\"decoy\"",
        "\"vault_mode\":\"primary\"",
        "\"vault_mode\":\"decoy\"",
        "/data/user/",
        "/data/data/",
        "/data/user_de/",
        "/storage/emulated/",
        "/sdcard/",
        "\"/dev/",
        "\"/sys/",
        "\"/proc/",
        "\"file:/",
        "\"content://",
        "%2e%2e",
        "%252e",
    )

    private val JSON_PATH_TRAVERSAL_REGEX = Regex("""(?:^|["/\\])\.\.(?:/|\\)""")

    /** 精准识别路径穿越片段（如 `"../secret"`、`a/../b`、`..\secret`），避免误伤普通用户备注中的省略号接斜杠（如 `".../今天"`）。 */
    private fun containsPathTraversalSequence(compactLower: String): Boolean =
        JSON_PATH_TRAVERSAL_REGEX.containsMatchIn(compactLower)

    /**
     * 逐字符循环解码 `%HH` 百分号编码（最多 4 轮），遇到孤立非法 `%` 保留原字符不中断解码，
     * 彻底封堵 `%252e%252e`、`100%_%76ault` 等多重/畸形编码逃逸。
     */
    internal fun decodePercentEscapesRepeatedly(raw: String, maxRounds: Int = 4): String {
        var current = raw
        for (round in 0 until maxRounds) {
            if (!current.contains('%')) break
            val sb = StringBuilder(current.length)
            var changed = false
            var i = 0
            while (i < current.length) {
                val ch = current[i]
                if (ch == '%' && i + 2 < current.length) {
                    val hi = Character.digit(current[i + 1], 16)
                    val lo = Character.digit(current[i + 2], 16)
                    if (hi >= 0 && lo >= 0) {
                        val decoded = ((hi shl 4) or lo).toChar()
                        sb.append(decoded)
                        changed = true
                        i += 3
                        continue
                    }
                }
                sb.append(ch)
                i++
            }
            if (!changed) break
            current = sb.toString()
        }
        return current
    }

    /**
     * 检查给定路径是否属于暗室路径、路径穿越、含控制字符或绝对系统路径外泄。
     * 返回 `true` 表示**危险/必须拦截**；返回 `false` 表示通过路径安全校验。
     */
    fun isVaultOrUnsafePath(rawPath: String?): Boolean {
        if (rawPath.isNullOrBlank()) return true
        val decodedChain = listOf(rawPath, decodePercentEscapesRepeatedly(rawPath))
        for (candidate in decodedChain) {
            for (ch in candidate) {
                if (ch.code < 0x20 || ch.code == 0x7F) return true
            }
            val trimmed = candidate.trim()
            if (trimmed.isEmpty()) return true
            if (trimmed.startsWith("/") || trimmed.startsWith("\\") || trimmed.startsWith("~")) return true
            if (trimmed.contains('\\')) return true
            if (WINDOWS_DRIVE_REGEX.containsMatchIn(trimmed) || URI_SCHEME_REGEX.containsMatchIn(trimmed)) return true
            if (trimmed.contains("..") || trimmed.contains(':')) return true

            val lower = trimmed.lowercase(Locale.US)
            if (lower.contains("%2e") || lower.contains("%2f") || lower.contains("%5c") || lower.contains("%00") || lower.contains("%25")) {
                return true
            }
            if (FORBIDDEN_VAULT_TOKENS.any { lower.contains(it) }) {
                return true
            }
            if (FORBIDDEN_SYSTEM_PATH_FRAGMENTS.any { lower.contains(it) }) {
                return true
            }
            val segments = lower.split('/')
            for (seg in segments) {
                if (seg.isEmpty() || seg == "." || seg == "..") return true
            }
        }
        return false
    }

    /** 检查同步结构化标量文本（如 opKind / actorMemberId / actorDeviceId / hlc / 实体主键）不含控制字符、穿越或暗室标记。 */
    fun assertSafeSyncIdentifierOrText(fieldName: String, raw: String?, allowSlash: Boolean = false) {
        if (raw == null) return
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) {
            throw SecurityException("Blocked sync payload: empty $fieldName")
        }
        val decoded = decodePercentEscapesRepeatedly(trimmed)
        for (candidate in listOf(trimmed, decoded)) {
            if (candidate.any { it.code < 0x20 || it.code == 0x7F }) {
                throw SecurityException("Blocked sync payload: control character in $fieldName")
            }
            if (candidate.contains("..") || candidate.contains('\\') || (!allowSlash && candidate.contains('/'))) {
                throw SecurityException("Blocked sync payload: unsafe path sequence in $fieldName")
            }
            val lower = candidate.lowercase(Locale.US)
            if (FORBIDDEN_VAULT_TOKENS.any { lower.contains(it) } ||
                FORBIDDEN_SYSTEM_PATH_FRAGMENTS.any { lower.contains(it) }
            ) {
                throw SecurityException("Blocked sync payload: forbidden vault or system token in $fieldName")
            }
        }
    }

    /**
     * 检查一段同步载荷（实体类型、ID、同步作用域、关联路径集合与 JSON 载荷）是否完全符合零暗室/零外泄铁律。
     * 命中任意违规条件立即抛出 [SecurityException]。
     */
    fun assertSyncPayloadSafe(
        entityType: String? = null,
        entityId: String? = null,
        syncScope: String? = null,
        relativePaths: Collection<String?> = emptyList(),
        payloadJson: String? = null,
    ) {
        if (syncScope != null) {
            val scopeLower = syncScope.trim().lowercase(Locale.US)
            if (scopeLower.contains("vault") || scopeLower.contains("decoy")) {
                throw SecurityException("Blocked sync payload: vault sync scope is strictly forbidden")
            }
        }
        if (entityType != null) {
            val typeLower = entityType.trim().lowercase(Locale.US)
            if (typeLower.isEmpty() || FORBIDDEN_VAULT_TOKENS.any { typeLower.contains(it) }) {
                throw SecurityException("Blocked sync payload: unsafe entity type")
            }
            if (typeLower.any { it.code < 0x20 || it.code == 0x7F } || typeLower.contains("..")) {
                throw SecurityException("Blocked sync payload: malformed entity type")
            }
        }
        if (entityId != null) {
            val idTrim = entityId.trim()
            val idLower = idTrim.lowercase(Locale.US)
            if (idTrim.isEmpty() ||
                idTrim.any { it.code < 0x20 || it.code == 0x7F } ||
                idTrim.contains("..") ||
                idTrim.contains('/') ||
                idTrim.contains('\\') ||
                FORBIDDEN_VAULT_TOKENS.any { idLower.contains(it) }
            ) {
                throw SecurityException("Blocked sync payload: unsafe entity id")
            }
        }
        for (path in relativePaths) {
            if (isVaultOrUnsafePath(path)) {
                throw SecurityException("Blocked sync payload: vault or unsafe relative path detected")
            }
        }
        if (payloadJson != null) {
            for (ch in payloadJson) {
                if (ch == '\u0000') {
                    throw SecurityException("Blocked sync payload: NUL byte detected in JSON payload")
                }
            }
            val decodedOnce = decodeJsonEscapesForInspection(payloadJson)
            val decodedTwice = decodeJsonEscapesForInspection(decodedOnce)
            val percentDecoded = decodePercentEscapesRepeatedly(decodedTwice)
            val candidates = listOf(payloadJson, decodedOnce, decodedTwice, percentDecoded)
            for (candidate in candidates) {
                if (candidate.indexOf('\u0000') >= 0) {
                    throw SecurityException("Blocked sync payload: escaped NUL byte detected in JSON payload")
                }
                val compactLower = candidate
                    .lowercase(Locale.US)
                    .filterNot { it == ' ' || it == '\t' || it == '\r' || it == '\n' }
                if (FORBIDDEN_PAYLOAD_PATTERNS.any { compactLower.contains(it) } ||
                    containsPathTraversalSequence(compactLower)
                ) {
                    throw SecurityException("Blocked sync payload: forbidden vault or absolute path token in JSON payload")
                }
            }
        }
    }

    /**
     * 解码 JSON 字符串转义（`\/`、`\\`、`\"`、`\uXXXX`）以供安全守卫审计，
     * 彻底阻断 `{"syncScope":"\u0076ault"}` 或 `/data\/user\/0\/...` 等编码绕过。
     */
    internal fun decodeJsonEscapesForInspection(raw: String): String {
        if (!raw.contains('\\')) return raw
        val sb = StringBuilder(raw.length)
        var i = 0
        while (i < raw.length) {
            val ch = raw[i]
            if (ch == '\\' && i + 1 < raw.length) {
                when (val next = raw[i + 1]) {
                    '/' -> {
                        sb.append('/')
                        i += 2
                    }
                    '\\' -> {
                        sb.append('\\')
                        i += 2
                    }
                    '"' -> {
                        sb.append('"')
                        i += 2
                    }
                    'u', 'U' -> {
                        if (i + 6 <= raw.length) {
                            val code = raw.substring(i + 2, i + 6).toIntOrNull(16)
                            if (code != null) {
                                sb.append(code.toChar())
                                i += 6
                                continue
                            }
                        }
                        sb.append(ch)
                        i++
                    }
                    else -> {
                        sb.append(ch)
                        i++
                    }
                }
            } else {
                sb.append(ch)
                i++
            }
        }
        return sb.toString()
    }
}
