$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$waxCryptoSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/WaxEnvelopeCrypto.kt'
$errorClassifierSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/ErrorClassifier.kt'
$lunarSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/LunarCalendarEngine.kt'
$widgetSupportSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/WidgetSnapshotSupport.kt'

foreach ($src in @($waxCryptoSource, $errorClassifierSource, $lunarSource, $widgetSupportSource)) {
    if (!(Test-Path $src)) { throw "Required source file not found: $src" }
}

$cache = Join-Path $env:USERPROFILE '.gradle/caches/modules-2/files-2.1'
function Find-Jar($group, $name, $version) {
    $dir = Join-Path $cache "$group/$name/$version"
    if (!(Test-Path $dir)) { return $null }
    $jar = Get-ChildItem $dir -Filter "$name-$version.jar" -Recurse | Select-Object -First 1
    if (!$jar) { return $null }
    return $jar.FullName
}

function Find-Any-Version-Jar($group, $name, $preferredVersions) {
    foreach ($v in $preferredVersions) {
        $found = Find-Jar $group $name $v
        if ($found) { return $found }
    }
    $groupDir = Join-Path $cache "$group/$name"
    if (!(Test-Path $groupDir)) { throw "Missing cached ${group}:${name}" }
    $jar = Get-ChildItem $groupDir -Filter "$name-*.jar" -Recurse |
        Where-Object { $_.Name -notmatch '(-sources|-javadoc)\.jar$' } |
        Sort-Object FullName -Descending |
        Select-Object -First 1
    if (!$jar) { throw "Missing cached jar for ${group}:${name}" }
    return $jar.FullName
}

$kotlinVersion = $null
foreach ($candidateVersion in @('2.4.20', '2.3.20')) {
    $c = Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $candidateVersion
    $s = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $candidateVersion
    $r = Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $candidateVersion
    $ref = Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $candidateVersion
    if ($c -and $s -and $r -and $ref) {
        $kotlinVersion = $candidateVersion
        break
    }
}
if (!$kotlinVersion) { throw 'Could not find a complete cached Kotlin compiler toolchain in Gradle caches' }

$stdlib = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $kotlinVersion
$compiler = @(
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $kotlinVersion),
    $stdlib,
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $kotlinVersion),
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $kotlinVersion),
    (Find-Any-Version-Jar 'org.jetbrains.kotlinx' 'kotlinx-coroutines-core-jvm' @('1.9.0', '1.8.1', '1.8.0', '1.7.1')),
    (Find-Any-Version-Jar 'org.jetbrains' 'annotations' @('23.0.0', '13.0'))
) -join ';'

$temp = Join-Path ([IO.Path]::GetTempPath()) ('v80-m4-wax-envelope-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $jsonStubKt = Join-Path $temp 'JsonStub.kt'
    $jsonStubSource = @'
package org.json

class JSONException(message: String) : Exception(message)

private class MiniJsonParser(private val src: String) {
    private var idx = 0

    fun parseRootObject(): LinkedHashMap<String, Any?> {
        skipWs()
        val obj = parseObject()
        skipWs()
        if (idx != src.length) throw JSONException("Unexpected trailing content at $idx")
        return obj
    }

    private fun skipWs() {
        while (idx < src.length && src[idx] in " \t\r\n") idx++
    }

    private fun parseValue(): Any? {
        skipWs()
        if (idx >= src.length) throw JSONException("Unexpected EOF")
        return when (val ch = src[idx]) {
            '{' -> JSONObject(parseObject())
            '[' -> JSONArray(parseArray())
            '"' -> parseString()
            't' -> { expectLiteral("true"); true }
            'f' -> { expectLiteral("false"); false }
            'n' -> { expectLiteral("null"); null }
            '-', in '0'..'9' -> parseNumber()
            else -> throw JSONException("Unexpected char '$ch' at $idx")
        }
    }

    private fun parseObject(): LinkedHashMap<String, Any?> {
        expectChar('{')
        val map = LinkedHashMap<String, Any?>()
        skipWs()
        if (idx < src.length && src[idx] == '}') { idx++; return map }
        while (true) {
            skipWs()
            val key = parseString()
            skipWs()
            expectChar(':')
            map[key] = parseValue()
            skipWs()
            if (idx >= src.length) throw JSONException("Unterminated object")
            when (src[idx]) {
                ',' -> idx++
                '}' -> { idx++; return map }
                else -> throw JSONException("Expected ',' or '}' at $idx")
            }
        }
    }

    private fun parseArray(): ArrayList<Any?> {
        expectChar('[')
        val list = ArrayList<Any?>()
        skipWs()
        if (idx < src.length && src[idx] == ']') { idx++; return list }
        while (true) {
            list.add(parseValue())
            skipWs()
            if (idx >= src.length) throw JSONException("Unterminated array")
            when (src[idx]) {
                ',' -> idx++
                ']' -> { idx++; return list }
                else -> throw JSONException("Expected ',' or ']' at $idx")
            }
        }
    }

    private fun parseString(): String {
        expectChar('"')
        val sb = StringBuilder()
        while (idx < src.length) {
            val ch = src[idx++]
            when (ch) {
                '"' -> return sb.toString()
                '\\' -> {
                    if (idx >= src.length) throw JSONException("Unterminated escape")
                    when (val esc = src[idx++]) {
                        '"' -> sb.append('"')
                        '\\' -> sb.append('\\')
                        '/' -> sb.append('/')
                        'b' -> sb.append('\b')
                        'f' -> sb.append('\u000C')
                        'n' -> sb.append('\n')
                        'r' -> sb.append('\r')
                        't' -> sb.append('\t')
                        'u' -> {
                            val hex = src.substring(idx, idx + 4)
                            sb.append(hex.toInt(16).toChar())
                            idx += 4
                        }
                        else -> throw JSONException("Unknown escape \\$esc")
                    }
                }
                else -> sb.append(ch)
            }
        }
        throw JSONException("Unterminated string")
    }

    private fun parseNumber(): Number {
        val start = idx
        if (src[idx] == '-') idx++
        while (idx < src.length && src[idx] in '0'..'9') idx++
        var isFloat = false
        if (idx < src.length && src[idx] == '.') {
            isFloat = true
            idx++
            while (idx < src.length && src[idx] in '0'..'9') idx++
        }
        val raw = src.substring(start, idx)
        return if (isFloat) raw.toDouble() else {
            val v = raw.toLong()
            if (v in Int.MIN_VALUE..Int.MAX_VALUE) v.toInt() else v
        }
    }

    private fun expectChar(expected: Char) {
        if (idx >= src.length || src[idx] != expected) throw JSONException("Expected '$expected' at $idx")
        idx++
    }

    private fun expectLiteral(literal: String) {
        if (!src.startsWith(literal, idx)) throw JSONException("Expected '$literal' at $idx")
        idx += literal.length
    }
}

private fun escapeJsonString(value: String): String {
    val sb = StringBuilder(value.length + 2)
    sb.append('"')
    for (ch in value) {
        when (ch) {
            '"' -> sb.append("\\\"")
            '\\' -> sb.append("\\\\")
            '\b' -> sb.append("\\b")
            '\u000C' -> sb.append("\\f")
            '\n' -> sb.append("\\n")
            '\r' -> sb.append("\\r")
            '\t' -> sb.append("\\t")
            else -> if (ch.code < 0x20) sb.append(String.format("\\u%04x", ch.code)) else sb.append(ch)
        }
    }
    sb.append('"')
    return sb.toString()
}

private fun formatJsonValue(v: Any?): String = when (v) {
    null, JSONObject.NULL -> "null"
    is JSONObject -> v.toString()
    is JSONArray -> v.toString()
    is String -> escapeJsonString(v)
    is Number, is Boolean -> v.toString()
    else -> escapeJsonString(v.toString())
}

class JSONObject {
    companion object {
        val NULL: Any = object : Any() { override fun toString(): String = "null" }
    }
    private val map: LinkedHashMap<String, Any?>
    constructor() { map = LinkedHashMap() }
    constructor(raw: String) { map = MiniJsonParser(raw).parseRootObject() }
    internal constructor(backing: LinkedHashMap<String, Any?>) { map = backing }

    fun put(key: String, value: Any?): JSONObject {
        if (value == null) map.remove(key) else map[key] = value
        return this
    }
    fun opt(key: String): Any? = map[key]
    fun has(key: String): Boolean = map.containsKey(key)
    fun isNull(key: String): Boolean = !map.containsKey(key) || map[key] == null || map[key] === NULL
    fun keys(): Iterator<String> = map.keys.iterator()
    fun optString(key: String, fallback: String = ""): String =
        when (val v = map[key]) { null, NULL -> fallback; else -> v.toString() }
    fun optInt(key: String, fallback: Int = 0): Int = when (val v = map[key]) {
        is Number -> v.toInt()
        is String -> v.toIntOrNull() ?: fallback
        else -> fallback
    }
    fun optLong(key: String, fallback: Long = 0L): Long = when (val v = map[key]) {
        is Number -> v.toLong()
        is String -> v.toLongOrNull() ?: fallback
        else -> fallback
    }
    fun optBoolean(key: String, fallback: Boolean = false): Boolean = when (val v = map[key]) {
        is Boolean -> v
        is String -> when (v.lowercase()) { "true" -> true; "false" -> false; else -> fallback }
        else -> fallback
    }
    fun optJSONObject(key: String): JSONObject? = map[key] as? JSONObject
    fun optJSONArray(key: String): JSONArray? = map[key] as? JSONArray
    override fun toString(): String = map.entries.joinToString(",", "{", "}") { (k, v) ->
        "${escapeJsonString(k)}:${formatJsonValue(v)}"
    }
}

class JSONArray {
    private val list: ArrayList<Any?>
    constructor() { list = ArrayList() }
    internal constructor(backing: ArrayList<Any?>) { list = backing }
    fun length(): Int = list.size
    fun put(value: Any?): JSONArray { list.add(value); return this }
    fun opt(index: Int): Any? = if (index in 0 until list.size) list[index] else null
    fun optInt(index: Int, fallback: Int = 0): Int = when (val v = opt(index)) {
        is Number -> v.toInt()
        is String -> v.toIntOrNull() ?: fallback
        else -> fallback
    }
    fun optJSONObject(index: Int): JSONObject? = opt(index) as? JSONObject
    override fun toString(): String = list.joinToString(",", "[", "]") { formatJsonValue(it) }
}
'@
    [IO.File]::WriteAllText($jsonStubKt, $jsonStubSource, [Text.UTF8Encoding]::new($false))

    $androidErrnoStubKt = Join-Path $temp 'AndroidErrnoStub.kt'
    $androidErrnoStubSource = @'
package android.system

object OsConstants {
    const val ENOSPC: Int = 28
    const val EDQUOT: Int = 122
    const val EACCES: Int = 13
    const val EPERM: Int = 1
}

class ErrnoException(functionName: String, val errno: Int) : Exception(functionName)
'@
    [IO.File]::WriteAllText($androidErrnoStubKt, $androidErrnoStubSource, [Text.UTF8Encoding]::new($false))

    $androidSqliteStubKt = Join-Path $temp 'AndroidSqliteStub.kt'
    $androidSqliteStubSource = @'
package android.database.sqlite

class SQLiteFullException(message: String = "disk full") : RuntimeException(message)
'@
    [IO.File]::WriteAllText($androidSqliteStubKt, $androidSqliteStubSource, [Text.UTF8Encoding]::new($false))

    $testKt = Join-Path $temp 'V80M4WaxEnvelopeAndCapsuleTest.kt'
    $testSource = @'
import com.withyou.couple_photo_prototype.LunarCalendarEngine
import com.withyou.couple_photo_prototype.WaxEnvelopeCrypto
import com.withyou.couple_photo_prototype.WaxEnvelopeCrypto.ContainerKind
import com.withyou.couple_photo_prototype.WaxEnvelopeCrypto.EnvelopeException
import com.withyou.couple_photo_prototype.WaxEnvelopeCrypto.ManifestPhotoRef
import com.withyou.couple_photo_prototype.WidgetSnapshotSupport
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.util.Calendar
import java.util.Random

object V80M4WaxEnvelopeAndCapsuleTest {
    @JvmStatic
    fun main(args: Array<String>) {
        var passed = 0
        fun assertTrue(name: String, condition: Boolean, detail: String = "") {
            if (!condition) throw AssertionError("FAILED [$name]: $detail")
            passed++
            println("[PASS] $name")
        }

        val workDir = File(System.getProperty("java.io.tmpdir"), "wax-m4-unit-${System.nanoTime()}").apply { mkdirs() }
        try {
            // 1. 入口魔数检测（WYE1 / ZIP / INVALID）
            val zipMagicFile = File(workDir, "plain.withyou-album").apply {
                writeBytes(byteArrayOf(0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00))
            }
            val invalidFile = File(workDir, "fake.withyou-album").apply {
                writeBytes("NOT_AN_ENVELOPE_HEADER".toByteArray())
            }
            assertTrue(
                "Detects PK\\x03\\x04 ZIP magic and rejects forged container magic",
                WaxEnvelopeCrypto.detectContainerKind(zipMagicFile) == ContainerKind.ZIP &&
                    WaxEnvelopeCrypto.detectContainerKind(invalidFile) == ContainerKind.INVALID,
            )

            // 2. 文件后缀校验（仅放行 .withyou-album / .withyou-capsule）
            assertTrue(
                "Accepts .withyou-album and .withyou-capsule extensions and rejects generic files",
                WaxEnvelopeCrypto.isEnvelopeFileName("trip.withyou-album") &&
                    WaxEnvelopeCrypto.isEnvelopeFileName("letter_2027.WITHYOU-CAPSULE") &&
                    !WaxEnvelopeCrypto.isEnvelopeFileName("archive.zip") &&
                    !WaxEnvelopeCrypto.isEnvelopeFileName("payload.bin"),
            )

            // 3. coverMeta 脱敏过滤（剔除敏感 body / filePath 字段）
            val rawCover = JSONObject().apply {
                put("greeting", "给未来的我们")
                put("senderLabel", "林栀")
                put("themeId", "warm_paper")
                put("albumTitle", "海边慢记")
                put("photoCount", 6)
                put("unlockAtMs", 1800000000000L)
                put("sealStyle", "amber_hearts")
                put("body", "绝不应泄露到明文头的信件正文")
                put("filePath", "/data/files/vault_media/secret.wyvm")
            }
            val sanitizedCover = WaxEnvelopeCrypto.sanitizeCoverMeta(rawCover)
            assertTrue(
                "Sanitizes coverMeta to exclude body and private file paths",
                sanitizedCover.optString("greeting") == "给未来的我们" &&
                    sanitizedCover.optInt("photoCount") == 6 &&
                    !sanitizedCover.has("body") &&
                    !sanitizedCover.has("filePath"),
            )

            // 4. WYE1 多分块（> 600KB，跨 3 块）加解密往返：single_album_delta & time_capsule
            val plainPayload = ByteArray(620 * 1024)
            Random(20261205L).nextBytes(plainPayload)
            val plainSrc = File(workDir, "plain_big.zip").apply { writeBytes(plainPayload) }
            val encAlbum = File(workDir, "out.withyou-album")
            val decAlbum = File(workDir, "dec_big.zip")

            WaxEnvelopeCrypto.encryptFile(
                plainSourceFile = plainSrc,
                encryptedDestFile = encAlbum,
                packageType = WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM,
                coverMeta = rawCover,
                passphrase = "520131",
                iterations = 15_000,
            )
            assertTrue(
                "Encrypted .withyou-album starts with WYE1 magic",
                WaxEnvelopeCrypto.detectContainerKind(encAlbum) == ContainerKind.WYE1,
            )

            val header = WaxEnvelopeCrypto.readWye1Header(encAlbum)
            assertTrue(
                "Reads WYE1 plaintext coverMeta without passphrase",
                header.packageType == WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM &&
                    header.coverMeta.optString("greeting") == "给未来的我们" &&
                    !header.coverMeta.has("body"),
            )

            val key = WaxEnvelopeCrypto.verifyPassphraseFast(header, "520131")
            WaxEnvelopeCrypto.decryptToFile(encAlbum, header, key, decAlbum)
            assertTrue(
                "Multi-chunk WYE1 decrypts byte-for-byte identical to 620KB source",
                decAlbum.readBytes().contentEquals(plainPayload),
            )

            // 5. 错口令秒判 wrong_passphrase
            val t0 = System.nanoTime()
            var wrongCode = ""
            try {
                WaxEnvelopeCrypto.verifyPassphraseFast(header, "000000")
            } catch (e: EnvelopeException) {
                wrongCode = e.errorCode
            }
            val elapsedMs = (System.nanoTime() - t0) / 1_000_000.0
            assertTrue(
                "Wrong passphrase rejected immediately with wrong_passphrase (${String.format("%.1f", elapsedMs)}ms)",
                wrongCode == WaxEnvelopeCrypto.ERR_WRONG_PASSPHRASE,
                "code=$wrongCode",
            )

            // 6. 明文 coverMeta AAD 防篡改校验（篡改明文头 1 字节必须拒收）
            val tamperedHeaderFile = File(workDir, "tampered_header.withyou-album")
            val rawEncBytes = encAlbum.readBytes()
            val headerSliceStr = String(rawEncBytes, 8, header.headerBytes.size, Charsets.UTF_8)
            val titlePos = headerSliceStr.indexOf("warm_paper")
            assertTrue("Locates themeId inside plaintext header for tamper test", titlePos > 0)
            rawEncBytes[8 + titlePos] = 'X'.code.toByte()
            tamperedHeaderFile.writeBytes(rawEncBytes)
            val tamperedHeader = WaxEnvelopeCrypto.readWye1Header(tamperedHeaderFile)
            var tamperCode = ""
            try {
                WaxEnvelopeCrypto.verifyPassphraseFast(tamperedHeader, "520131")
            } catch (e: EnvelopeException) {
                tamperCode = e.errorCode
            }
            assertTrue(
                "Tampering 1 byte of coverMeta AAD fails authentication",
                tamperCode == WaxEnvelopeCrypto.ERR_WRONG_PASSPHRASE,
                "code=$tamperCode",
            )

            // 7. 密文截断 & 尾部追加脏数据拦截
            val truncatedFile = File(workDir, "truncated.withyou-album").apply {
                val all = encAlbum.readBytes()
                writeBytes(all.copyOf(all.size - 64))
            }
            var truncCode = ""
            try {
                val th = WaxEnvelopeCrypto.readWye1Header(truncatedFile)
                val tk = WaxEnvelopeCrypto.verifyPassphraseFast(th, "520131")
                WaxEnvelopeCrypto.decryptToFile(truncatedFile, th, tk, File(workDir, "trunc_out.zip"))
            } catch (e: EnvelopeException) {
                truncCode = e.errorCode
            }
            assertTrue(
                "Truncated WYE1 ciphertext rejected with corrupt_archive",
                truncCode == WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                "code=$truncCode",
            )

            val trailingFile = File(workDir, "trailing.withyou-album").apply {
                FileOutputStream(this).use { out ->
                    out.write(encAlbum.readBytes())
                    out.write(byteArrayOf(0x01, 0x02, 0x03))
                }
            }
            var trailCode = ""
            try {
                val th = WaxEnvelopeCrypto.readWye1Header(trailingFile)
                val tk = WaxEnvelopeCrypto.verifyPassphraseFast(th, "520131")
                WaxEnvelopeCrypto.decryptToFile(trailingFile, th, tk, File(workDir, "trail_out.zip"))
            } catch (e: EnvelopeException) {
                trailCode = e.errorCode
            }
            assertTrue(
                "Trailing unauthenticated bytes rejected with corrupt_archive",
                trailCode == WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                "code=$trailCode",
            )

            // 8. 时光胶囊 .withyou-capsule 封装往返
            val encCapsule = File(workDir, "future.withyou-capsule")
            val decCapsule = File(workDir, "dec_capsule.zip")
            val capsulePayload = "TIME_CAPSULE_ZIP_BYTES".toByteArray()
            val capSrc = File(workDir, "cap_src.zip").apply { writeBytes(capsulePayload) }
            WaxEnvelopeCrypto.encryptFile(
                plainSourceFile = capSrc,
                encryptedDestFile = encCapsule,
                packageType = WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE,
                coverMeta = rawCover,
                passphrase = "888666",
                iterations = 15_000,
            )
            val capHeader = WaxEnvelopeCrypto.readWye1Header(encCapsule)
            val capKey = WaxEnvelopeCrypto.verifyPassphraseFast(capHeader, "888666")
            WaxEnvelopeCrypto.decryptToFile(encCapsule, capHeader, capKey, decCapsule)
            assertTrue(
                "Time capsule WYE1 preserves packageType, unlockAtMs, sealStyle and payload",
                capHeader.packageType == WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE &&
                    capHeader.coverMeta.optLong("unlockAtMs") == 1800000000000L &&
                    capHeader.coverMeta.optString("sealStyle") == "amber_hearts" &&
                    decCapsule.readBytes().contentEquals(capsulePayload),
            )

            // 9. Zip Slip 防御与白名单校验
            assertTrue(
                "Blocks Zip Slip traversal and non-whitelisted ZIP entries",
                WaxEnvelopeCrypto.isSafeZipEntryName("manifest.json") &&
                    WaxEnvelopeCrypto.isSafeZipEntryName("album_payload.json") &&
                    WaxEnvelopeCrypto.isSafeZipEntryName("capsule_payload.json") &&
                    WaxEnvelopeCrypto.isSafeZipEntryName("media/p_0001.photo") &&
                    WaxEnvelopeCrypto.isSafeZipEntryName("motions/m_0001.mp4") &&
                    WaxEnvelopeCrypto.isSafeZipEntryName("audio/bgm.m4a") &&
                    !WaxEnvelopeCrypto.isSafeZipEntryName("../evil.json") &&
                    !WaxEnvelopeCrypto.isSafeZipEntryName("media/../../vault_header.json") &&
                    !WaxEnvelopeCrypto.isSafeZipEntryName("/etc/passwd") &&
                    !WaxEnvelopeCrypto.isSafeZipEntryName("media\\p_0001.photo") &&
                    !WaxEnvelopeCrypto.isSafeZipEntryName("unknown/p.photo"),
            )

            // 10. SHA-256 增量去重规划
            val shaA = "a".repeat(64)
            val shaB = "b".repeat(64)
            val plan = WaxEnvelopeCrypto.planSha256Deduplication(
                manifestPhotos = listOf(
                    ManifestPhotoRef("media/p_0000.photo", "p_0000.photo", "/p0", shaA, 100),
                    ManifestPhotoRef("media/p_0001.photo", "p_0001.photo", "/p1", shaB, 100),
                    ManifestPhotoRef("media/p_0002.photo", "p_0002.photo", "/p2", shaB.uppercase(), 100), // 包内重复
                    ManifestPhotoRef("media/p_0003.photo", "p_0003.photo", "/p3", "", 100), // 无 hash 不误丢
                ),
                existingSha256Set = setOf(shaA.uppercase()),
            )
            assertTrue(
                "Deduplicates by SHA-256 against existing library and intra-package duplicates",
                plan.toImport.size == 2 &&
                    plan.skippedDuplicates.size == 2 &&
                    plan.toImport.map { it.fileName } == listOf("p_0001.photo", "p_0003.photo"),
                "toImport=${plan.toImport.map { it.fileName }}, skipped=${plan.skippedDuplicates.size}",
            )

            // 11. WorkManager 时光胶囊到期提醒评估（无纪念日场景亦能独立触发）
            // 10.5. whispersJson 计数契约校验（兼容 Dart snapshotInteractions 真实结构与扁平兼容结构）
            val realDartWhispers = """{"hearts":{"p1":5,"p2":1},"whispers":{"p1":[{"text":"海风很温柔"},{"text":"下次再来"}],"p2":[{"text":"一起看日落"}]}}"""
            val legacyFlatWhispers = """{"p1":[{"text":"hi"}],"p2":{"whispers":[{"text":"ok"}]}}"""
            val heartsOnlyJson = """{"hearts":{"p1":3},"whispers":{}}"""
            assertTrue(
                "Counts whispers accurately from real Dart snapshotInteractions JSON and legacy shapes",
                WaxEnvelopeCrypto.countWhispersInSnapshotJson(realDartWhispers) == 3 &&
                    WaxEnvelopeCrypto.countWhispersInSnapshotJson(legacyFlatWhispers) == 2 &&
                    WaxEnvelopeCrypto.countWhispersInSnapshotJson(heartsOnlyJson) == 0 &&
                    WaxEnvelopeCrypto.countWhispersInSnapshotJson("") == 0 &&
                    WaxEnvelopeCrypto.countWhispersInSnapshotJson("{invalid") == 0,
                "real=${WaxEnvelopeCrypto.countWhispersInSnapshotJson(realDartWhispers)}",
            )
            val today = LunarCalendarEngine.SolarDate(2026, 12, 5)
            val dueCal = Calendar.getInstance().apply { set(2026, Calendar.DECEMBER, 5, 10, 0, 0) }
            val futureCal = Calendar.getInstance().apply { set(2027, Calendar.MAY, 20, 10, 0, 0) }
            val remindersJson = JSONObject().apply {
                put("coupleLabel", "林栀与陈屿")
                put(
                    "capsules",
                    JSONArray().apply {
                        put(JSONObject().apply {
                            put("id", "cap_due_1")
                            put("title", "给一周年后的你")
                            put("unlockAtMs", dueCal.timeInMillis)
                        })
                        put(JSONObject().apply {
                            put("id", "cap_future_2")
                            put("title", "明年的信")
                            put("unlockAtMs", futureCal.timeInMillis)
                        })
                    },
                )
            }
            val dueReminders = WidgetSnapshotSupport.evaluateDueReminders(remindersJson, today)
            assertTrue(
                "Triggers offline reminder for due time capsule even without anniversaries and skips future capsules",
                dueReminders.size == 1 &&
                    dueReminders[0].anniversaryId == "capsule_cap_due_1" &&
                    dueReminders[0].dedupKey == "capsule:cap_due_1:2026.12.05" &&
                    dueReminders[0].notificationTitle.contains("时光胶囊"),
                "due=$dueReminders",
            )

            println("ALL $passed V8.0-M4 WAX ENVELOPE & CAPSULE TESTS PASSED")
        } finally {
            workDir.deleteRecursively()
        }
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler `
        -no-stdlib -no-reflect -classpath $stdlib -d $classesDir `
        $jsonStubKt `
        $androidErrnoStubKt `
        $androidSqliteStubKt `
        $errorClassifierSource `
        $lunarSource `
        $widgetSupportSource `
        $waxCryptoSource `
        $testKt
    if ($LASTEXITCODE -ne 0) {
        throw "Kotlin compilation failed with exit code $LASTEXITCODE"
    }

    & java -cp ($classesDir + ';' + $stdlib) V80M4WaxEnvelopeAndCapsuleTest
    if ($LASTEXITCODE -ne 0) {
        throw "V80M4WaxEnvelopeAndCapsuleTest failed with exit code $LASTEXITCODE"
    }
} finally {
    if (Test-Path $temp) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
