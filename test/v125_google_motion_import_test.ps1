$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$kotlinDir = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype'
$parserSource = Join-Path $kotlinDir 'MotionPhotoParser.kt'
$importSource = Join-Path $kotlinDir 'MediaImportController.kt'
$fingerSource = Join-Path $kotlinDir 'MediaFingerprintAndThumbEngine.kt'

foreach ($f in @($parserSource, $importSource, $fingerSource)) {
    if (!(Test-Path $f)) { throw "Required Kotlin source not found: $f" }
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
if (!$kotlinVersion) { throw 'Could not find cached Kotlin compiler toolchain in Gradle caches' }

$stdlib = Find-Jar 'org.jetbrains.kotlin' 'kotlin-stdlib' $kotlinVersion
$compiler = @(
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-compiler-embeddable' $kotlinVersion),
    $stdlib,
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-script-runtime' $kotlinVersion),
    (Find-Jar 'org.jetbrains.kotlin' 'kotlin-reflect' $kotlinVersion),
    (Find-Any-Version-Jar 'org.jetbrains.kotlinx' 'kotlinx-coroutines-core-jvm' @('1.9.0', '1.8.1', '1.8.0', '1.7.1')),
    (Find-Any-Version-Jar 'org.jetbrains' 'annotations' @('23.0.0', '13.0'))
) -join ';'

# Symbol-based Kotlin declaration extractor (no fragile line numbers).
function Extract-KotlinDecl([string[]]$lines, [string]$regexPattern) {
    $startIdx = -1
    for ($i = 0; $i -lt $lines.Length; $i++) {
        if ($lines[$i] -match $regexPattern) {
            $startIdx = $i
            break
        }
    }
    if ($startIdx -lt 0) {
        throw "Could not locate Kotlin declaration matching: $regexPattern"
    }
    $braceDepth = 0
    $sawOpenBrace = $false
    $out = New-Object System.Collections.Generic.List[string]
    for ($i = $startIdx; $i -lt $lines.Length; $i++) {
        $line = $lines[$i]
        $out.Add($line)
        $inString = $false
        $escape = $false
        for ($c = 0; $c -lt $line.Length; $c++) {
            $ch = $line[$c]
            if ($escape) { $escape = $false; continue }
            if ($ch -eq '\') { $escape = $true; continue }
            if ($ch -eq '"') { $inString = !$inString; continue }
            if (!$inString) {
                if ($ch -eq '/' -and ($c + 1) -lt $line.Length -and $line[$c + 1] -eq '/') { break }
                if ($ch -eq '{') { $braceDepth++; $sawOpenBrace = $true }
                elseif ($ch -eq '}') { $braceDepth-- }
            }
        }
        if ($sawOpenBrace -and $braceDepth -le 0) {
            break
        }
        if (!$sawOpenBrace -and $i -gt $startIdx -and $line.Trim() -eq '') {
            break
        }
    }
    return ($out -join "`n") + "`n"
}

function Extract-MediaFingerprintMath([string[]]$lines) {
    $block = Extract-KotlinDecl $lines '^\s*internal\s+object\s+MediaFingerprintMath\b'
    return $block
}

$importLines = [IO.File]::ReadAllLines($importSource, [Text.UTF8Encoding]::new($false))
$fingerLines = [IO.File]::ReadAllLines($fingerSource, [Text.UTF8Encoding]::new($false))

# Extract ALL top-level production helpers verbatim from MediaImportController.kt (from interruptedImportIndices to EOF).
$topStart = -1
for ($i = 0; $i -lt $importLines.Length; $i++) {
    if ($importLines[$i] -match '^internal\s+fun\s+interruptedImportIndices\b') {
        $topStart = $i
        break
    }
}
if ($topStart -lt 0) { throw 'Could not locate top-level helpers in MediaImportController.kt' }
$topLevelProdHelpers = ($importLines[$topStart..($importLines.Length - 1)] -join "`n") + "`n"

$copyMethod = Extract-KotlinDecl $importLines '^\s*private\s+fun\s+copyStreamSyncedAndHash\('
$commitMethod = Extract-KotlinDecl $importLines '^\s*private\s+fun\s+commitStagedFileIntoPhotosDir\('
$importFileMethod = Extract-KotlinDecl $importLines '^\s*private\s+fun\s+importFile\('
$cleanupMethod = Extract-KotlinDecl $importLines '^\s*private\s+fun\s+cleanupCommittedImportOnRecordFailure\('
$itemErrorLine = ($importLines | Where-Object { $_ -match '^\s*private\s+fun\s+itemError\(' } | Select-Object -First 1)
if (!$itemErrorLine) { throw 'Could not locate itemError in MediaImportController.kt' }
$fingerMathCode = Extract-MediaFingerprintMath $fingerLines

$tempParent = Join-Path $root 'build/v125/google-5239-import'
New-Item -ItemType Directory -Force -Path $tempParent | Out-Null
$temp = Join-Path $tempParent ('native-motion-import-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $temp | Out-Null

try {
    $jsonStubKt = Join-Path $temp 'OrgJsonStub.kt'
    $jsonStubSource = @'
package org.json

class JSONArray(private val list: List<Any?> = emptyList()) {
    fun length(): Int = list.size
    fun get(index: Int): Any? = list[index]
}

class JSONObject(private val map: Map<String, Any?> = emptyMap()) {
    companion object {
        val NULL: Any = Any()
    }
    fun keys(): Iterator<String> = map.keys.iterator()
    fun get(key: String): Any? = map[key]
}
'@
    [IO.File]::WriteAllText($jsonStubKt, $jsonStubSource, [Text.UTF8Encoding]::new($false))

    $stubsKt = Join-Path $temp 'AndroidImportStubs.kt'
    $stubsSource = @'
// Explicit host stub boundary:
// - Production MotionPhotoParser.kt is compiled verbatim.
// - Production MediaImportController.kt methods (importFile, copyStreamSyncedAndHash,
//   commitStagedFileIntoPhotosDir, cleanupCommittedImportOnRecordFailure, itemError)
//   and top-level helpers (evaluateReadyImportJournalMap, findExactImportMatch,
//   canExactSkipImport, interruptedImportIndices, commitStagedFileAtomically, etc.)
//   are compiled from source by symbol extraction.
// - Android framework APIs (MediaMetadataRetriever, BitmapFactory, Os.rename,
//   ContentResolver/Uri) are represented by deterministic host stubs below.
package android.media

import java.io.File

class MediaMetadataRetriever {
    companion object {
        const val METADATA_KEY_DURATION = 9
        const val METADATA_KEY_HAS_AUDIO = 16
        const val METADATA_KEY_HAS_VIDEO = 17
        const val METADATA_KEY_VIDEO_WIDTH = 18
        const val METADATA_KEY_VIDEO_HEIGHT = 19

        @Volatile
        var nextOverride: ((File) -> Map<Int, String?>?)? = null
    }

    private var file: File? = null

    fun setDataSource(path: String) {
        val target = File(path)
        require(target.isFile && target.length() >= 32L) { "Invalid test media file" }
        file = target
    }

    fun extractMetadata(keyCode: Int): String? {
        val f = file ?: return null
        val custom = nextOverride
        if (custom != null) {
            val map = custom(f) ?: return null
            return map[keyCode]
        }
        return when (keyCode) {
            METADATA_KEY_HAS_VIDEO -> "yes"
            METADATA_KEY_VIDEO_WIDTH -> "1080"
            METADATA_KEY_VIDEO_HEIGHT -> "1440"
            METADATA_KEY_DURATION -> "1850"
            METADATA_KEY_HAS_AUDIO -> "yes"
            else -> null
        }
    }

    fun release() {
        file = null
    }
}
'@
    [IO.File]::WriteAllText($stubsKt, $stubsSource, [Text.UTF8Encoding]::new($false))

    $harnessKt = Join-Path $temp 'V125GoogleMotionImportHarness.kt'
    $harnessTemplate = @'
package com.withyou.couple_photo_prototype

import android.media.MediaMetadataRetriever
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.nio.charset.StandardCharsets
import java.security.MessageDigest

typealias Uri = File

internal interface CodedError {
    val errorCode: String
}

private class CodedMediaException(
    override val errorCode: String,
    message: String,
) : IOException(message), CodedError

object ErrorClassifier {
    const val CODE_DISK_FULL = "disk_full"
    const val CODE_PERMISSION_DENIED = "permission_denied"
    const val CODE_IO_ERROR = "io_error"

    fun classify(t: Throwable?, fallback: String = CODE_IO_ERROR): String {
        var cur = t
        var depth = 0
        while (cur != null && depth < 16) {
            if (cur is CodedError) return cur.errorCode
            val msg = cur.message?.lowercase().orEmpty()
            if (msg.contains("no space") || msg.contains("disk full") || msg.contains("enospc")) {
                return CODE_DISK_FULL
            }
            if (msg.contains("permission denied") || msg.contains("eacces")) {
                return CODE_PERMISSION_DENIED
            }
            cur = cur.cause
            depth++
        }
        return fallback
    }

    object DiagnosticRing {
        fun record(vararg args: String) {}
    }
}

object BitmapFactory {
    class Options {
        var inJustDecodeBounds: Boolean = false
        var outWidth: Int = 1080
        var outHeight: Int = 1440
    }

    fun decodeFile(path: String, opt: Options) {
        val f = File(path)
        if (!f.isFile || f.length() < 4L) {
            opt.outWidth = 0
            opt.outHeight = 0
        }
    }
}

object MediaFingerprintAndThumbEngine {
    data class ThumbAndHashResult(val sha256: String?)

    fun getOrBuildThumbnail(context: Any, sourceFile: File, knownSha256: String?): ThumbAndHashResult? =
        ThumbAndHashResult(knownSha256 ?: MediaFingerprintMath.computeSha256(sourceFile))
}

object Os {
    var faultMode: String = ""
    var faultHits: Int = 0

    fun reset() {
        faultMode = ""
        faultHits = 0
    }

    fun rename(source: String, destination: String) {
        val isCompanionTarget = destination.endsWith(".motion.mp4")
        val isCommitPart = source.endsWith(".commit.part")
        if (isCompanionTarget && (faultMode == "both" || (faultMode == "direct" && !isCommitPart))) {
            faultHits++
            throw IOException("Injected companion rename failure (mode=$faultMode)")
        }
        val src = File(source)
        val dst = File(destination)
        if (!src.renameTo(dst)) {
            throw IOException("File.renameTo failed: $source -> $destination")
        }
    }
}

__FINGER_MATH__

__TOP_LEVEL_HELPERS__

object MotionImportProductionRunner {
    private const val COPY_BUFFER_SIZE = 32 * 1024
    private const val MAX_SINGLE_PHOTO_BYTES = 128L * 1024L * 1024L
    private const val SPACE_SAFETY_MARGIN_BYTES = 32L * 1024L * 1024L
    private const val SPACE_SAVER_TRIGGER_EDGE = 4096

    object activity {
        object contentResolver {
            fun openInputStream(uri: Uri): InputStream? = if (uri.isFile) uri.inputStream() else null
        }
    }

    private lateinit var photosDir: File
    private lateinit var importTmpDir: File
    private val mediaDeletionLock = Any()

    private fun <T> withImportSharedAccess(block: () -> T): T = block()
    private fun isSafeLocalSharedUri(uri: Uri): Boolean = uri.isFile
    private fun queryMediaStoreDateTaken(uri: Uri): Long? = null
    private fun transcodeHighResStillIfNeeded(
        id: String,
        index: Int,
        sourceFile: File,
        rawWidth: Int,
        rawHeight: Int,
        stagingDir: File,
    ): File? = null

    private fun evictUnsharedThumbnail(file: File) {}
    private fun evictWidgetThumbBestEffort(context: Any, path: String?) {}

    private fun recordForFile(
        file: File,
        mediaStoreTakenMs: Long?,
        allowMotionDetection: Boolean,
        precomputedSha256: String?,
        precomputedCandidates: List<MotionPhotoParser.EmbeddedVideoRange>?,
        precomputedMotionMeta: MotionPhotoParser.MotionMediaMetadata?,
        precomputedThumbResult: MediaFingerprintAndThumbEngine.ThumbAndHashResult?,
    ): Map<String, Any>? {
        val meta = precomputedMotionMeta ?: MotionPhotoParser.MotionMediaMetadata(MotionPhotoParser.MEDIA_TYPE_STILL)
        val record = mutableMapOf<String, Any>(
            "path" to file.absolutePath,
            "width" to 1080,
            "height" to 1440,
            "fileSizeBytes" to file.length(),
            "mediaType" to meta.mediaType,
        )
        val sha = precomputedSha256 ?: MediaFingerprintMath.computeSha256(file)
        if (sha.isNotEmpty()) record["sha256"] = sha
        if (meta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO && !meta.motionVideoPath.isNullOrEmpty()) {
            record["motionVideoPath"] = meta.motionVideoPath
            if (meta.motionDurationMs != null && meta.motionDurationMs > 0) {
                record["motionDurationMs"] = meta.motionDurationMs
            }
        }
        return record
    }

__COPY_METHOD__

__COMMIT_METHOD__

__IMPORT_FILE_METHOD__

__CLEANUP_METHOD__

__ITEM_ERROR_LINE__

    private fun writeUInt32BE(out: ByteArrayOutputStream, value: Int) {
        out.write((value ushr 24) and 0xFF)
        out.write((value ushr 16) and 0xFF)
        out.write((value ushr 8) and 0xFF)
        out.write(value and 0xFF)
    }

    private fun buildBox(type: String, payload: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        writeUInt32BE(out, 8 + payload.size)
        out.write(type.toByteArray(StandardCharsets.US_ASCII))
        out.write(payload)
        return out.toByteArray()
    }

    private fun buildSyntheticMp4(payloadByte: Byte = 0x41, payloadLen: Int = 128): ByteArray {
        val ftypPayload = ByteArrayOutputStream().apply {
            write("mp42".toByteArray(StandardCharsets.US_ASCII))
            writeUInt32BE(this, 0)
            write("isom".toByteArray(StandardCharsets.US_ASCII))
            write("mp42".toByteArray(StandardCharsets.US_ASCII))
        }.toByteArray()
        return ByteArrayOutputStream().apply {
            write(buildBox("ftyp", ftypPayload))
            write(buildBox("moov", ByteArray(48) { 0x42 }))
            write(buildBox("mdat", ByteArray(payloadLen) { ((it + payloadByte.toInt()) and 0xFF).toByte() }))
        }.toByteArray()
    }

    private fun buildJpeg(xmpXml: String? = null, bodySeed: Byte = 0x55): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(0xFF); out.write(0xD8)
        if (xmpXml != null) {
            val header = "http://ns.adobe.com/xap/1.0/\u0000".toByteArray(StandardCharsets.ISO_8859_1)
            val body = xmpXml.toByteArray(StandardCharsets.UTF_8)
            val segLen = 2 + header.size + body.size
            out.write(0xFF); out.write(0xE1)
            out.write((segLen ushr 8) and 0xFF)
            out.write(segLen and 0xFF)
            out.write(header)
            out.write(body)
        }
        out.write(0xFF); out.write(0xDA)
        out.write(0x00); out.write(0x08)
        out.write(byteArrayOf(0x01, 0x01, 0x00, 0x00, 0x3F, 0x00))
        out.write(ByteArray(40) { bodySeed })
        out.write(0xFF); out.write(0xD9)
        return out.toByteArray()
    }

    private fun buildLivePhoto(mp4: ByteArray, bodySeed: Byte = 0x55): ByteArray {
        val xmp = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
              <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                <rdf:Description GCamera:MotionPhoto="1" GCamera:MotionPhotoVersion="1">
                  <Container:Directory>
                    <rdf:Seq>
                      <rdf:li rdf:parseType="Resource">
                        <Container:Item Item:Mime="image/jpeg" Item:Semantic="Primary"/>
                      </rdf:li>
                      <rdf:li rdf:parseType="Resource">
                        <Container:Item Item:Mime="video/mp4" Item:Semantic="MotionPhoto" Item:Length="${mp4.size}" Item:Padding="0"/>
                      </rdf:li>
                    </rdf:Seq>
                  </Container:Directory>
                </rdf:Description>
              </rdf:RDF>
            </x:xmpmeta>
        """.trimIndent()
        return buildJpeg(xmp, bodySeed) + mp4
    }

    @JvmStatic
    fun main(args: Array<String>) {
        val base = File(args.single())
        photosDir = File(base, "user_photos").apply { mkdirs() }
        importTmpDir = File(base, "media_import_tmp").apply { mkdirs() }
        val sourcesDir = File(base, "external_sources").apply { mkdirs() }

        var passed = 0
        val failures = mutableListOf<String>()
        fun checkCase(name: String, condition: Boolean, detail: String = "") {
            if (condition) {
                passed++
                println("[PASS] $name")
            } else {
                val msg = "[FAIL] $name: $detail"
                println(msg)
                failures.add(msg)
            }
        }

        val mp4A = buildSyntheticMp4(0x11, 144)
        val liveBytesA = buildLivePhoto(mp4A, 0x55)
        val stillBytesA = buildJpeg(null, 0x61)
        val stillBytesDifferent = buildJpeg(null, 0x72)

        val liveSrc = File(sourcesDir, "IMG_LIVE.jpg").apply { writeBytes(liveBytesA) }
        val stillSrc = File(sourcesDir, "IMG_STILL.jpg").apply { writeBytes(stillBytesA) }
        val sameNameDiffSrc = File(sourcesDir, "alt/IMG_STILL.jpg").apply {
            parentFile.mkdirs()
            writeBytes(stillBytesDifferent)
        }
        val expectedLiveSha = MediaFingerprintMath.computeSha256(liveSrc)
        val expectedMp4Sha = MediaFingerprintMath.computeSha256(File(base, "ref_mp4.bin").apply { writeBytes(mp4A) })
        val expectedStillSha = MediaFingerprintMath.computeSha256(stillSrc)
        val expectedDiffSha = MediaFingerprintMath.computeSha256(sameNameDiffSrc)

        fun photoFile(op: String, idx: Int) = File(photosDir, "$op.$idx.photo")
        fun companionFile(op: String, idx: Int) = MotionPhotoParser.companionVideoFile(photoFile(op, idx))
        fun evalJournal(op: String, items: List<Map<String, Any>>) =
            evaluateReadyImportJournalMap(
                mapOf(
                    "operationId" to op,
                    "batchId" to "batch_$op",
                    "chunkIndex" to 0,
                    "attemptId" to 0,
                    "sourceIndices" to items.map { it["index"] },
                    "items" to items,
                ),
            )

        // 1. Normal still photo import
        run {
            val res = importFile("op_still", 0, null, stillSrc)
            val rec = res["record"] as? Map<*, *>
            val committed = photoFile("op_still", 0)
            checkCase(
                "01_normal_still_import",
                rec != null &&
                    rec["mediaType"] == MotionPhotoParser.MEDIA_TYPE_STILL &&
                    rec["motionVideoPath"] == null &&
                    committed.isFile &&
                    !companionFile("op_still", 0).exists() &&
                    MediaFingerprintMath.computeSha256(committed) == expectedStillSha &&
                    importTmpDir.listFiles().orEmpty().isEmpty(),
                "res=$res",
            )
        }

        // 2. True playable live photo import
        run {
            val res = importFile("op_live", 0, null, liveSrc)
            val rec = res["record"] as? Map<*, *>
            val committed = photoFile("op_live", 0)
            val comp = companionFile("op_live", 0)
            checkCase(
                "02_true_playable_live_import",
                rec != null &&
                    rec["mediaType"] == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                    rec["motionVideoPath"] == comp.absolutePath &&
                    committed.isFile &&
                    comp.isFile &&
                    MediaFingerprintMath.computeSha256(committed) == expectedLiveSha &&
                    MediaFingerprintMath.computeSha256(comp) == expectedMp4Sha &&
                    importTmpDir.listFiles().orEmpty().isEmpty(),
                "res=$res",
            )
        }

        // 3. Valid live photo with companion extraction write failure (temp path blocked by directory)
        //    MUST fail cleanly, NOT silently degrade to still, NOT write final photo, and preserve user source.
        run {
            val blocker = File(importTmpDir, "op_extract_fail.0.motion.part").apply { mkdirs() }
            File(blocker, "guard").writeText("block")
            val res = importFile("op_extract_fail", 0, null, liveSrc)
            val committed = photoFile("op_extract_fail", 0)
            val comp = companionFile("op_extract_fail", 0)
            checkCase(
                "03_live_extraction_io_failure_never_degrades_to_still",
                !res.containsKey("record") &&
                    res["skipped"] != true &&
                    (res["errorCode"] as? String)?.isNotBlank() == true &&
                    !committed.exists() &&
                    !comp.exists() &&
                    liveSrc.isFile &&
                    MediaFingerprintMath.computeSha256(liveSrc) == expectedLiveSha,
                "res=$res committed=${committed.exists()} comp=${comp.exists()}",
            )
            blocker.deleteRecursively()
        }

        // 4. Valid live photo extraction failure MUST NOT exact-skip even when an identical-hash degraded still exists in album;
        //    retrying once failure clears succeeds as full live photo.
        run {
            val priorDegraded = File(photosDir, "prior_degraded.0.photo").apply { writeBytes(liveBytesA) }
            val priorCandidates = listOf(
                mapOf(
                    "photoId" to "photo_prior_degraded",
                    "sha256" to expectedLiveSha,
                    "path" to priorDegraded.absolutePath,
                ),
            )
            // Block target stagingMotionVideo with an empty directory (causes extraction rename failure while
            // leaving stagingMotionTemp absent, exposing whether old code falsely falls through into exact-skip!).
            val blocker = File(importTmpDir, "op_no_skip.0.motion.mp4").apply { mkdirs() }
            val failedRes = importFile("op_no_skip", 0, null, liveSrc, exactSkipCandidates = priorCandidates)
            checkCase(
                "04a_live_extraction_failure_never_exact_skips",
                !failedRes.containsKey("record") &&
                    failedRes["skipped"] != true &&
                    (failedRes["errorCode"] as? String)?.isNotBlank() == true &&
                    !photoFile("op_no_skip", 0).exists(),
                "failedRes=$failedRes",
            )
            blocker.deleteRecursively()

            val retryRes = importFile("op_no_skip", 1, null, liveSrc, exactSkipCandidates = priorCandidates)
            val retryRec = retryRes["record"] as? Map<*, *>
            val comp = companionFile("op_no_skip", 1)
            checkCase(
                "04b_live_retry_recovers_full_pair_without_skip",
                retryRec != null &&
                    retryRec["mediaType"] == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                    comp.isFile &&
                    MediaFingerprintMath.computeSha256(comp) == expectedMp4Sha,
                "retryRes=$retryRes",
            )
        }

        // 5. Legal same-album exact duplicate still skips cleanly; cross-album & same-name different bytes import normally.
        run {
            val existingStill = photoFile("op_still", 0)
            val sameAlbumCandidates = listOf(
                mapOf(
                    "photoId" to "photo_existing_still",
                    "sha256" to expectedStillSha,
                    "path" to existingStill.absolutePath,
                ),
            )
            val skipRes = importFile("op_dup", 0, null, stillSrc, exactSkipCandidates = sameAlbumCandidates)
            checkCase(
                "05a_same_album_exact_duplicate_still_skips",
                skipRes["skipped"] == true &&
                    skipRes["matchedPhotoId"] == "photo_existing_still" &&
                    skipRes["matchedOriginalSha256"] == expectedStillSha &&
                    !photoFile("op_dup", 0).exists() &&
                    MediaFingerprintMath.computeSha256(existingStill) == expectedStillSha,
                "skipRes=$skipRes",
            )

            // Cross-album (empty target album candidates) imports a fresh copy
            val crossRes = importFile("op_cross", 0, null, stillSrc, exactSkipCandidates = emptyList<Any>())
            val crossFile = photoFile("op_cross", 0)
            checkCase(
                "05b_cross_album_still_imports_fresh_copy",
                crossRes.containsKey("record") &&
                    crossRes["skipped"] != true &&
                    crossFile.isFile &&
                    MediaFingerprintMath.computeSha256(crossFile) == expectedStillSha,
                "crossRes=$crossRes",
            )

            // Same filename with different bytes imports normally
            val diffRes = importFile("op_diff", 0, null, sameNameDiffSrc, exactSkipCandidates = sameAlbumCandidates)
            val diffFile = photoFile("op_diff", 0)
            checkCase(
                "05c_same_name_different_bytes_never_skips",
                diffRes.containsKey("record") &&
                    diffRes["skipped"] != true &&
                    diffFile.isFile &&
                    MediaFingerprintMath.computeSha256(diffFile) == expectedDiffSha,
                "diffRes=$diffRes",
            )
        }

        // 6. Ambiguous companion (stripped XMP shell + unplayable videoProbe null) gracefully imports as still without leaving garbage.
        run {
            val shellXmp = """
                <x:xmpmeta xmlns:x="adobe:ns:meta/">
                  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                    <rdf:Description GCamera:MotionPhoto="1" GCamera:MicroVideoOffset="2048"/>
                  </rdf:RDF>
                </x:xmpmeta>
            """.trimIndent()
            val shellSrc = File(sourcesDir, "IMG_SHELL.jpg").apply { writeBytes(buildJpeg(shellXmp, 0x33)) }
            val shellRes = importFile("op_ambig", 0, null, shellSrc)
            val shellRec = shellRes["record"] as? Map<*, *>
            checkCase(
                "06a_ambiguous_stripped_shell_imports_as_still",
                shellRec != null &&
                    shellRec["mediaType"] == MotionPhotoParser.MEDIA_TYPE_STILL &&
                    !companionFile("op_ambig", 0).exists() &&
                    photoFile("op_ambig", 0).readBytes().contentEquals(shellSrc.readBytes()),
                "shellRes=$shellRes",
            )

            // Unplayable candidate (probe rejects duration=0 / null) -> no I/O fault, degrades cleanly to still.
            MediaMetadataRetriever.nextOverride = { null }
            val probeRejectRes = importFile("op_ambig", 1, null, liveSrc)
            MediaMetadataRetriever.nextOverride = null
            val probeRejectRec = probeRejectRes["record"] as? Map<*, *>
            checkCase(
                "06b_ambiguous_unplayable_probe_imports_as_still_cleanly",
                probeRejectRec != null &&
                    probeRejectRec["mediaType"] == MotionPhotoParser.MEDIA_TYPE_STILL &&
                    !companionFile("op_ambig", 1).exists() &&
                    photoFile("op_ambig", 1).readBytes().contentEquals(liveBytesA),
                "probeRejectRes=$probeRejectRes",
            )
        }

        // 7. Commit stage: direct rename fails, fallback copy + atomic rename succeeds with identical digests.
        run {
            Os.reset()
            Os.faultMode = "direct"
            val res = importFile("op_fallback", 0, null, liveSrc)
            val rec = res["record"] as? Map<*, *>
            val committed = photoFile("op_fallback", 0)
            val comp = companionFile("op_fallback", 0)
            checkCase(
                "07_move_failed_copy_fallback_succeeded",
                Os.faultHits == 1 &&
                    rec != null &&
                    rec["mediaType"] == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                    MediaFingerprintMath.computeSha256(committed) == expectedLiveSha &&
                    MediaFingerprintMath.computeSha256(comp) == expectedMp4Sha &&
                    photosDir.listFiles().orEmpty().none { it.name.endsWith(".commit.part") },
                "hits=${Os.faultHits} res=$res",
            )
            Os.reset()
        }

        // 8. Commit stage: both direct rename and fallback rename fail -> rolls back entire pair with zero residue.
        run {
            Os.reset()
            Os.faultMode = "both"
            val res = importFile("op_both_fail", 0, null, liveSrc)
            val committed = photoFile("op_both_fail", 0)
            val comp = companionFile("op_both_fail", 0)
            checkCase(
                "08_both_move_and_copy_fail_rolls_back_pair",
                Os.faultHits == 2 &&
                    res["errorCode"] == "commit_failed" &&
                    !committed.exists() &&
                    !comp.exists() &&
                    photosDir.listFiles().orEmpty().none { it.name.endsWith(".commit.part") } &&
                    importTmpDir.listFiles().orEmpty().isEmpty() &&
                    liveSrc.isFile,
                "hits=${Os.faultHits} res=$res",
            )
            Os.reset()
        }

        // 9. Destination collision preserves existing photo + companion bytes untouched.
        run {
            val existingPhoto = photoFile("op_live", 0)
            val existingComp = companionFile("op_live", 0)
            val res = importFile("op_live", 0, null, liveSrc)
            checkCase(
                "09_destination_collision_preserves_existing_pair",
                res["errorCode"] == "commit_failed" &&
                    existingPhoto.isFile &&
                    existingComp.isFile &&
                    MediaFingerprintMath.computeSha256(existingPhoto) == expectedLiveSha &&
                    MediaFingerprintMath.computeSha256(existingComp) == expectedMp4Sha,
                "res=$res",
            )
        }

        // 10. Partial batch interruption & restart recovery + retry without duplicate ingestion.
        run {
            val okLive = importFile("op_part", 0, null, liveSrc)
            val okStill = importFile("op_part", 1, null, stillSrc)
            val knownIndices = setOf(0, 1)
            val missing = interruptedImportIndices(total = 4, known = knownIndices, capture = false)
            val mixedItems = listOf(
                okLive,
                okStill,
                mapOf("index" to 2, "errorCode" to "interrupted"),
                mapOf("index" to 3, "errorCode" to "interrupted"),
            )
            val evalPartial = evalJournal("op_part", mixedItems)
            checkCase(
                "10a_partial_batch_interruption_preserves_completed_and_indices",
                missing == listOf(2, 3) &&
                    evalPartial.envelope != null &&
                    evalPartial.envelope["status"] == "partial" &&
                    (evalPartial.envelope["items"] as List<*>).size == 4,
                "missing=$missing eval=$evalPartial",
            )

            // Retry only interrupted indices: still photo already in album skips without duplicate copy;
            // new distinct photo imports cleanly.
            val existingAlbumCandidates = listOf(
                mapOf(
                    "photoId" to "p_part_still",
                    "sha256" to expectedStillSha,
                    "path" to photoFile("op_part", 1).absolutePath,
                ),
            )
            val retryDupStill = importFile("op_part_retry", 0, null, stillSrc, exactSkipCandidates = existingAlbumCandidates)
            val retryNewStill = importFile("op_part_retry", 1, null, sameNameDiffSrc, exactSkipCandidates = existingAlbumCandidates)
            checkCase(
                "10b_retry_does_not_duplicate_completed_still",
                retryDupStill["skipped"] == true &&
                    !photoFile("op_part_retry", 0).exists() &&
                    retryNewStill.containsKey("record") &&
                    photoFile("op_part_retry", 1).isFile,
                "retryDup=$retryDupStill retryNew=$retryNewStill",
            )
        }

        // 11. Recovery journal companion integrity: missing, directory, 0-byte empty, and truncated MP4 MUST NOT succeed!
        run {
            val okLive = importFile("op_rec", 0, null, liveSrc)
            val comp = companionFile("op_rec", 0)
            val photo = photoFile("op_rec", 0)

            // 11a: missing companion
            check(comp.delete())
            val evalMissing = evalJournal("op_rec", listOf(okLive))
            checkCase(
                "11a_recovery_rejects_missing_companion",
                evalMissing.envelope == null && evalMissing.hasUnavailableMedia,
                "evalMissing=$evalMissing",
            )

            // 11b: directory at companion path
            check(comp.mkdirs())
            val evalDir = evalJournal("op_rec", listOf(okLive))
            checkCase(
                "11b_recovery_rejects_directory_companion",
                evalDir.envelope == null && evalDir.hasUnavailableMedia,
                "evalDir=$evalDir",
            )
            check(comp.delete())

            // 11c: 0-byte empty companion (known 5238 counterexample!)
            comp.writeBytes(byteArrayOf())
            val evalEmpty = evalJournal("op_rec", listOf(okLive))
            checkCase(
                "11c_recovery_rejects_empty_zero_byte_companion",
                evalEmpty.envelope == null && evalEmpty.hasUnavailableMedia,
                "evalEmpty=$evalEmpty",
            )

            // 11d: truncated companion (half of valid MP4 bytes)
            comp.writeBytes(mp4A.copyOf(mp4A.size / 2))
            val evalTrunc = evalJournal("op_rec", listOf(okLive))
            checkCase(
                "11d_recovery_rejects_truncated_companion",
                evalTrunc.envelope == null && evalTrunc.hasUnavailableMedia,
                "evalTrunc=$evalTrunc",
            )

            // 11e: restore full companion -> now succeeds cleanly, original photo untouched throughout.
            comp.writeBytes(mp4A)
            val evalRestored = evalJournal("op_rec", listOf(okLive))
            checkCase(
                "11e_recovery_accepts_intact_companion_and_preserves_original",
                evalRestored.envelope != null &&
                    evalRestored.envelope["status"] == "success" &&
                    MediaFingerprintMath.computeSha256(photo) == expectedLiveSha &&
                    MediaFingerprintMath.computeSha256(comp) == expectedMp4Sha,
                "evalRestored=$evalRestored",
            )
        }

        println("SUMMARY passed=$passed failed=${failures.size}")
        if (failures.isNotEmpty()) {
            throw AssertionError("V125 Google Motion Import suite failed (${failures.size} failure(s)):\n" + failures.joinToString("\n"))
        }
    }
}
'@
    $harnessSource = $harnessTemplate.
        Replace('__FINGER_MATH__', $fingerMathCode).
        Replace('__TOP_LEVEL_HELPERS__', $topLevelProdHelpers).
        Replace('__COPY_METHOD__', $copyMethod).
        Replace('__COMMIT_METHOD__', $commitMethod).
        Replace('__IMPORT_FILE_METHOD__', $importFileMethod).
        Replace('__CLEANUP_METHOD__', $cleanupMethod).
        Replace('__ITEM_ERROR_LINE__', $itemErrorLine)
    [IO.File]::WriteAllText($harnessKt, $harnessSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -classpath $stdlib -d $classesDir $jsonStubKt $stubsKt $parserSource $harnessKt
    if ($LASTEXITCODE -ne 0) { throw "Kotlin compilation failed with exit code $LASTEXITCODE" }

    $runDir = Join-Path $temp 'runtime'
    New-Item -ItemType Directory -Force -Path $runDir | Out-Null
    & java -cp ($classesDir + ';' + $stdlib) com.withyou.couple_photo_prototype.MotionImportProductionRunner $runDir
    if ($LASTEXITCODE -ne 0) { throw "Native motion import verification failed with exit code $LASTEXITCODE" }
} finally {
    if (Test-Path $temp) {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
