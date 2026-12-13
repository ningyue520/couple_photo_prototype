$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$parserSource = Join-Path $root 'android/app/src/main/kotlin/com/withyou/couple_photo_prototype/MotionPhotoParser.kt'
if (!(Test-Path $parserSource)) { throw "MotionPhotoParser.kt not found at $parserSource" }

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

$temp = Join-Path ([IO.Path]::GetTempPath()) ('motion-parser-test-' + [guid]::NewGuid())
New-Item -ItemType Directory $temp | Out-Null
try {
    $stubsKt = Join-Path $temp 'AndroidStubs.kt'
    $stubsSource = @'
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
        var nextOverride: ((File) -> Map<Int, String?>)? = null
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
            return custom(f)[keyCode]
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

    $testKt = Join-Path $temp 'MotionParserTest.kt'
    $testSource = @'
import android.media.MediaMetadataRetriever
import com.withyou.couple_photo_prototype.MotionPhotoParser
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.charset.StandardCharsets

object MotionParserTest {
    private fun writeUInt32BE(out: ByteArrayOutputStream, value: Int) {
        out.write((value ushr 24) and 0xFF)
        out.write((value ushr 16) and 0xFF)
        out.write((value ushr 8) and 0xFF)
        out.write(value and 0xFF)
    }

    private fun writeUInt32LE(out: ByteArrayOutputStream, value: Int) {
        out.write(value and 0xFF)
        out.write((value ushr 8) and 0xFF)
        out.write((value ushr 16) and 0xFF)
        out.write((value ushr 24) and 0xFF)
    }

    private fun buildBox(type: String, payload: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        writeUInt32BE(out, 8 + payload.size)
        out.write(type.toByteArray(StandardCharsets.US_ASCII))
        out.write(payload)
        return out.toByteArray()
    }

    private fun buildSyntheticMp4(brand: String = "mp42", mdatPayload: ByteArray = ByteArray(96) { (it + 1).toByte() }): ByteArray {
        val ftypPayload = ByteArrayOutputStream().apply {
            write(brand.toByteArray(StandardCharsets.US_ASCII))
            writeUInt32BE(this, 0)
            write("isom".toByteArray(StandardCharsets.US_ASCII))
            write("mp42".toByteArray(StandardCharsets.US_ASCII))
        }.toByteArray()
        val ftyp = buildBox("ftyp", ftypPayload)
        val moov = buildBox("moov", ByteArray(48) { 0x42 })
        val mdat = buildBox("mdat", mdatPayload)
        return ByteArrayOutputStream().apply {
            write(ftyp)
            write(moov)
            write(mdat)
        }.toByteArray()
    }

    private fun buildJpegWithOptionalXmp(xmpXml: String?): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(0xFF); out.write(0xD8) // SOI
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
        // Minimal SOS + dummy entropy data + EOI
        out.write(0xFF); out.write(0xDA)
        out.write(0x00); out.write(0x08)
        out.write(byteArrayOf(0x01, 0x01, 0x00, 0x00, 0x3F, 0x00))
        out.write(ByteArray(40) { 0x55 })
        out.write(0xFF); out.write(0xD9) // EOI
        return out.toByteArray()
    }

    private fun buildGif(frameCount: Int, embedDecoy0x2CInData: Boolean = false): ByteArray {
        val out = ByteArrayOutputStream()
        out.write("GIF89a".toByteArray(StandardCharsets.US_ASCII))
        // Logical Screen Descriptor: 10x10, GCT flag=1 (size N=0 -> 2 colors = 6 bytes)
        out.write(byteArrayOf(10, 0, 10, 0, 0x80.toByte(), 0, 0))
        out.write(ByteArray(6) { 0x11 }) // Global Color Table

        // Application Extension (NETSCAPE2.0)
        out.write(0x21); out.write(0xFF)
        out.write(11)
        out.write("NETSCAPE2.0".toByteArray(StandardCharsets.US_ASCII))
        out.write(3); out.write(byteArrayOf(1, 0, 0))
        out.write(0) // sub-block terminator

        repeat(frameCount) {
            // Graphic Control Extension
            out.write(0x21); out.write(0xF9)
            out.write(4)
            out.write(byteArrayOf(0x04, 0x0A, 0x00, 0x00))
            out.write(0)
            // Image Descriptor (0x2C)
            out.write(0x2C)
            out.write(byteArrayOf(0, 0, 0, 0, 10, 0, 10, 0, 0x00))
            out.write(0x02) // LZW min code size
            val data = if (embedDecoy0x2CInData) {
                byteArrayOf(0x2C, 0x2C, 0x2C, 0x04, 0x05)
            } else {
                byteArrayOf(0x01, 0x02, 0x03)
            }
            out.write(data.size)
            out.write(data)
            out.write(0) // sub-block terminator
        }
        out.write(0x3B) // Trailer
        return out.toByteArray()
    }

    private fun buildWebp(vp8xFlags: Int?, includeAnim: Boolean, anmfCount: Int): ByteArray {
        val body = ByteArrayOutputStream()
        body.write("WEBP".toByteArray(StandardCharsets.US_ASCII))
        fun appendChunk(fourCC: String, payload: ByteArray) {
            body.write(fourCC.toByteArray(StandardCharsets.US_ASCII))
            writeUInt32LE(body, payload.size)
            body.write(payload)
            if (payload.size % 2 == 1) {
                body.write(0) // RIFF odd-size padding byte
            }
        }
        if (vp8xFlags != null) {
            val vp8x = ByteArray(10)
            vp8x[0] = vp8xFlags.toByte()
            appendChunk("VP8X", vp8x)
        }
        if (includeAnim) {
            appendChunk("ANIM", ByteArray(6) { 0x00 })
        }
        if (anmfCount == 0 && vp8xFlags == null) {
            appendChunk("VP8 ", ByteArray(15) { 0x22 }) // odd size to also exercise padding
        } else {
            repeat(anmfCount) { idx ->
                // Odd length ANMF payload to test RIFF even-byte alignment
                appendChunk("ANMF", ByteArray(17 + idx) { (0x30 + idx).toByte() })
            }
        }
        val bodyBytes = body.toByteArray()
        val riff = ByteArrayOutputStream()
        riff.write("RIFF".toByteArray(StandardCharsets.US_ASCII))
        writeUInt32LE(riff, bodyBytes.size)
        riff.write(bodyBytes)
        return riff.toByteArray()
    }

    private fun buildPng(apngNumFrames: Int?): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A))
        fun writeChunk(type: String, data: ByteArray) {
            writeUInt32BE(out, data.size)
            out.write(type.toByteArray(StandardCharsets.US_ASCII))
            out.write(data)
            writeUInt32BE(out, 0) // dummy CRC for parser test
        }
        // Minimal IHDR (13 bytes)
        val ihdr = ByteArrayOutputStream().apply {
            writeUInt32BE(this, 16)
            writeUInt32BE(this, 16)
            write(byteArrayOf(8, 6, 0, 0, 0))
        }.toByteArray()
        writeChunk("IHDR", ihdr)
        if (apngNumFrames != null) {
            val actl = ByteArrayOutputStream().apply {
                writeUInt32BE(this, apngNumFrames)
                writeUInt32BE(this, 0) // num_plays
            }.toByteArray()
            writeChunk("acTL", actl)
        }
        writeChunk("IDAT", byteArrayOf(0x78, 0x9C.toByte(), 0x03, 0x00, 0x00, 0x00, 0x00, 0x01))
        writeChunk("IEND", ByteArray(0))
        return out.toByteArray()
    }

    @JvmStatic
    fun main(args: Array<String>) {
        val dir = File(args[0])
        var passed = 0
        fun assertTrue(name: String, condition: Boolean, detail: String = "") {
            if (!condition) {
                throw AssertionError("FAILED [$name]: $detail")
            }
            passed++
            println("[PASS] $name")
        }

        // 1. XMP V2 Motion Photo (Container:Directory + Container:Item)
        run {
            val mp4 = buildSyntheticMp4(mdatPayload = ByteArray(120) { 0x7A })
            val xmpV2 = """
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
            val photoBytes = buildJpegWithOptionalXmp(xmpV2) + mp4
            val photoFile = File(dir, "op1.0.photo").apply { writeBytes(photoBytes) }
            val candidates = MotionPhotoParser.findEmbeddedVideoCandidates(photoFile)
            assertTrue(
                "XMP V2 candidate source & length",
                candidates.isNotEmpty() &&
                    candidates.first().source == MotionPhotoParser.SOURCE_XMP_V2 &&
                    candidates.first().length == mp4.size.toLong(),
                "got=$candidates",
            )
            val meta = MotionPhotoParser.inspectAndExtract(photoFile)
            val sandbox = File(dir, "sync_blobs/${"ab".repeat(32)}/motion").apply { mkdirs() }
            val target = File(sandbox, "shared.motion.mp4")
            val extracted = MotionPhotoParser.inspectAndExtract(photoFile, target, File(sandbox, "part.tmp"))
            assertTrue("C07 shared embedded MP4 intact with audio", extracted.hasMotionAudio == true &&
                target.readBytes().contentEquals(mp4) && photoFile.readBytes().contentEquals(photoBytes), "shared")
            val companion = MotionPhotoParser.companionVideoFile(photoFile)
            val tempPart = MotionPhotoParser.companionTempFile(photoFile)
            assertTrue(
                "XMP V2 extract & MediaMetadataRetriever metadata",
                meta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                    meta.motionVideoPath == companion.absolutePath &&
                    meta.motionDurationMs == 1850 &&
                    meta.hasMotionAudio == true &&
                    companion.isFile &&
                    !tempPart.exists() &&
                    companion.readBytes().contentEquals(mp4) &&
                    photoFile.readBytes().contentEquals(photoBytes),
                "meta=$meta",
            )
        }

        // 2. XMP V2 with multi-item + Padding (GainMap before MotionPhoto, plus trailing padding)
        run {
            val mp4 = buildSyntheticMp4(mdatPayload = ByteArray(104) { 0x51 })
            val gainMap = ByteArray(32) { 0x33 }
            val trailingPad = ByteArray(16) { 0x00 }
            val xmpV2Multi = """
                <x:xmpmeta xmlns:x="adobe:ns:meta/">
                  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                    <rdf:Description Camera:MotionPhoto="1">
                      <Container:Directory>
                        <rdf:Seq>
                          <rdf:li rdf:parseType="Resource" Item:Mime="image/jpeg" Item:Semantic="Primary"/>
                          <rdf:li rdf:parseType="Resource" Item:Mime="image/jpeg" Item:Semantic="GainMap" Item:Length="${gainMap.size}" Item:Padding="0"/>
                          <rdf:li rdf:parseType="Resource" Item:Mime="video/mp4" Item:Semantic="MotionPhoto" Item:Length="${mp4.size}" Item:Padding="${trailingPad.size}"/>
                        </rdf:Seq>
                      </Container:Directory>
                    </rdf:Description>
                  </rdf:RDF>
                </x:xmpmeta>
            """.trimIndent()
            val photoFile = File(dir, "op1.1.photo").apply {
                writeBytes(buildJpegWithOptionalXmp(xmpV2Multi) + gainMap + mp4 + trailingPad)
            }
            val meta = MotionPhotoParser.inspectAndExtract(
                photoFile = photoFile,
                videoProbe = { MotionPhotoParser.MotionVideoInfo(durationMs = 2400, hasAudio = false) },
            )
            val companion = MotionPhotoParser.companionVideoFile(photoFile)
            assertTrue(
                "XMP V2 multi-item with padding",
                meta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                    meta.motionDurationMs == 2400 &&
                    meta.hasMotionAudio == false &&
                    companion.readBytes().contentEquals(mp4),
                "meta=$meta",
            )
        }

        // 3. XMP V1 MicroVideo (GCamera:MicroVideo="1" + GCamera:MicroVideoOffset)
        run {
            val mp4 = buildSyntheticMp4(brand = "isom", mdatPayload = ByteArray(136) { 0x2B })
            val xmpV1 = """
                <x:xmpmeta xmlns:x="adobe:ns:meta/">
                  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                    <rdf:Description GCamera:MicroVideo="1" GCamera:MicroVideoVersion="1" GCamera:MicroVideoOffset="${mp4.size}"/>
                  </rdf:RDF>
                </x:xmpmeta>
            """.trimIndent()
            val photoFile = File(dir, "op2.0.photo").apply {
                writeBytes(buildJpegWithOptionalXmp(xmpV1) + mp4)
            }
            val candidates = MotionPhotoParser.findEmbeddedVideoCandidates(photoFile)
            assertTrue(
                "XMP V1 candidate source & exact range",
                candidates.isNotEmpty() &&
                    candidates.first().source == MotionPhotoParser.SOURCE_XMP_V1 &&
                    candidates.first().length == mp4.size.toLong(),
                "got=$candidates",
            )
            val meta = MotionPhotoParser.inspectAndExtract(
                photoFile = photoFile,
                videoProbe = { MotionPhotoParser.MotionVideoInfo(durationMs = 1520, hasAudio = true) },
            )
            assertTrue(
                "XMP V1 extract success",
                meta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                    meta.motionDurationMs == 1520 &&
                    meta.hasMotionAudio == true &&
                    MotionPhotoParser.companionVideoFile(photoFile).readBytes().contentEquals(mp4),
                "meta=$meta",
            )
        }

        // 4. 尾部 MP4 ftyp 兜底（无 XMP + 三星 MotionPhoto_Data + 尾部非 MP4 SEFT trailer）
        run {
            val mp4 = buildSyntheticMp4(brand = "mp42", mdatPayload = ByteArray(160) { 0x6C })
            val samsungMarker = "MotionPhoto_Data".toByteArray(StandardCharsets.US_ASCII)
            val seftTrailer = "SEFT_VENDOR_TAIL_DATA_1234".toByteArray(StandardCharsets.US_ASCII)
            val photoFile = File(dir, "op3.0.photo").apply {
                writeBytes(buildJpegWithOptionalXmp(null) + samsungMarker + mp4 + seftTrailer)
            }
            val candidates = MotionPhotoParser.findEmbeddedVideoCandidates(photoFile)
            assertTrue(
                "MP4 ftyp tail fallback & SEFT trim",
                candidates.isNotEmpty() &&
                    candidates.first().source == MotionPhotoParser.SOURCE_MP4_FTYP_SCAN &&
                    candidates.first().length == mp4.size.toLong(),
                "got=$candidates, expectedLen=${mp4.size}",
            )
            val meta = MotionPhotoParser.inspectAndExtract(
                photoFile = photoFile,
                videoProbe = { MotionPhotoParser.MotionVideoInfo(durationMs = 2100, hasAudio = true) },
            )
            assertTrue(
                "MP4 ftyp tail extract exact payload",
                meta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                    MotionPhotoParser.companionVideoFile(photoFile).readBytes().contentEquals(mp4),
                "meta=$meta",
            )
        }

        // 5. XMP 偏移错误时自动降级触发 ftyp 二级兜底
        run {
            val mp4 = buildSyntheticMp4(brand = "mp42", mdatPayload = ByteArray(88) { 0x19 })
            val brokenXmp = """
                <x:xmpmeta xmlns:x="adobe:ns:meta/">
                  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                    <rdf:Description MiCamera:MicroVideo="1" MiCamera:MicroVideoOffset="999999"/>
                  </rdf:RDF>
                </x:xmpmeta>
            """.trimIndent()
            val photoFile = File(dir, "op3.1.photo").apply {
                writeBytes(buildJpegWithOptionalXmp(brokenXmp) + mp4)
            }
            val candidates = MotionPhotoParser.findEmbeddedVideoCandidates(photoFile)
            assertTrue(
                "Invalid XMP offset falls back to ftyp scan",
                candidates.isNotEmpty() &&
                    candidates.first().source == MotionPhotoParser.SOURCE_MP4_FTYP_SCAN &&
                    candidates.first().length == mp4.size.toLong(),
                "got=$candidates",
            )
        }

        // 6a. 损坏尾部（截断 MP4 box）安全降级 still 且不损坏原图
        run {
            val ftyp = buildBox("ftyp", "mp42\u0000\u0000\u0000\u0000isommp42".toByteArray(StandardCharsets.ISO_8859_1))
            val truncatedMdatHeader = ByteArrayOutputStream().apply {
                writeUInt32BE(this, 50_000) // declares 50KB but only 8 bytes remain
                write("mdat".toByteArray(StandardCharsets.US_ASCII))
                write(ByteArray(8) { 0x7F })
            }.toByteArray()
            val badTail = ftyp + truncatedMdatHeader
            val xmpV1 = """
                <x:xmpmeta xmlns:x="adobe:ns:meta/">
                  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                    <rdf:Description GCamera:MicroVideo="1" GCamera:MicroVideoOffset="${badTail.size}"/>
                  </rdf:RDF>
                </x:xmpmeta>
            """.trimIndent()
            val originalBytes = buildJpegWithOptionalXmp(xmpV1) + badTail
            val photoFile = File(dir, "op4.0.photo").apply { writeBytes(originalBytes) }
            val meta = MotionPhotoParser.inspectAndExtract(photoFile)
            val companion = MotionPhotoParser.companionVideoFile(photoFile)
            val tempPart = MotionPhotoParser.companionTempFile(photoFile)
            assertTrue(
                "Corrupt truncated tail degrades safely to still",
                meta.mediaType == MotionPhotoParser.MEDIA_TYPE_STILL &&
                    meta.motionVideoPath == null &&
                    !companion.exists() &&
                    !tempPart.exists() &&
                    photoFile.readBytes().contentEquals(originalBytes),
                "meta=$meta",
            )
        }

        // 6b. 解码器探针校验失败时安全清理临时/无效文件并优雅降级 still
        run {
            val mp4 = buildSyntheticMp4(mdatPayload = ByteArray(100) { 0x44 })
            val originalBytes = buildJpegWithOptionalXmp(null) + mp4
            val photoFile = File(dir, "op4.1.photo").apply { writeBytes(originalBytes) }
            val meta = MotionPhotoParser.inspectAndExtract(
                photoFile = photoFile,
                videoProbe = { null },
            )
            val companion = MotionPhotoParser.companionVideoFile(photoFile)
            val tempPart = MotionPhotoParser.companionTempFile(photoFile)
            assertTrue(
                "Decoder probe failure cleans companion files & degrades to still",
                meta.mediaType == MotionPhotoParser.MEDIA_TYPE_STILL &&
                    meta.motionVideoPath == null &&
                    !companion.exists() &&
                    !tempPart.exists() &&
                    photoFile.readBytes().contentEquals(originalBytes),
                "meta=$meta",
            )
        }

        // 7. 多帧 GIF vs 单帧 GIF（含图像子块内 0x2C 干扰字节）
        run {
            val multiGif = File(dir, "op5.0.photo").apply { writeBytes(buildGif(frameCount = 2)) }
            val singleGifWithDecoy = File(dir, "op5.1.photo").apply {
                writeBytes(buildGif(frameCount = 1, embedDecoy0x2CInData = true))
            }
            val multiMeta = MotionPhotoParser.inspectAndExtract(multiGif)
            val singleMeta = MotionPhotoParser.inspectAndExtract(singleGifWithDecoy)
            assertTrue(
                "Multi-frame GIF detected as animated_gif",
                multiMeta.mediaType == MotionPhotoParser.MEDIA_TYPE_ANIMATED_GIF &&
                    multiMeta.motionVideoPath == null,
                "meta=$multiMeta",
            )
            assertTrue(
                "Single-frame GIF with 0x2C payload decoy classified as still",
                singleMeta.mediaType == MotionPhotoParser.MEDIA_TYPE_STILL,
                "meta=$singleMeta",
            )
        }

        // 8. 多帧 WebP vs 单帧 WebP（VP8 静态、VP8X 单 ANMF、VP8X 无 Animation 标志）
        run {
            val multiWebp = File(dir, "op6.0.photo").apply {
                writeBytes(buildWebp(vp8xFlags = 0x02, includeAnim = true, anmfCount = 2))
            }
            val singleStillWebp = File(dir, "op6.1.photo").apply {
                writeBytes(buildWebp(vp8xFlags = null, includeAnim = false, anmfCount = 0))
            }
            val singleAnmfWebp = File(dir, "op6.2.photo").apply {
                writeBytes(buildWebp(vp8xFlags = 0x02, includeAnim = true, anmfCount = 1))
            }
            val noAnimFlagWebp = File(dir, "op6.3.photo").apply {
                writeBytes(buildWebp(vp8xFlags = 0x00, includeAnim = false, anmfCount = 2))
            }
            assertTrue(
                "Multi-frame WebP detected as animated_webp",
                MotionPhotoParser.inspectAndExtract(multiWebp).mediaType == MotionPhotoParser.MEDIA_TYPE_ANIMATED_WEBP,
            )
            assertTrue(
                "Static VP8 WebP classified as still",
                MotionPhotoParser.inspectAndExtract(singleStillWebp).mediaType == MotionPhotoParser.MEDIA_TYPE_STILL,
            )
            assertTrue(
                "Single-frame ANMF WebP classified as still",
                MotionPhotoParser.inspectAndExtract(singleAnmfWebp).mediaType == MotionPhotoParser.MEDIA_TYPE_STILL,
            )
            assertTrue(
                "WebP without VP8X animation flag or ANIM classified as still",
                MotionPhotoParser.inspectAndExtract(noAnimFlagWebp).mediaType == MotionPhotoParser.MEDIA_TYPE_STILL,
            )
        }

        // 9. 普通 HEIC 静态图不误判（ftypheic 位于 offset 0）
        run {
            val heicFtyp = buildBox("ftyp", "heic\u0000\u0000\u0000\u0000mif1heic".toByteArray(StandardCharsets.ISO_8859_1))
            val heicFile = File(dir, "op7.0.photo").apply {
                writeBytes(heicFtyp + buildBox("meta", ByteArray(40)) + buildBox("mdat", ByteArray(64)))
            }
            assertTrue(
                "Static HEIC classified as still",
                MotionPhotoParser.inspectAndExtract(heicFile).mediaType == MotionPhotoParser.MEDIA_TYPE_STILL,
            )
        }

        // 10. 断点恢复幂等复用 + 坏伴生文件自愈重提
        run {
            val mp4 = buildSyntheticMp4(mdatPayload = ByteArray(110) { 0x61 })
            val photoFile = File(dir, "op8.0.photo").apply { writeBytes(buildJpegWithOptionalXmp(null) + mp4) }
            val companion = MotionPhotoParser.companionVideoFile(photoFile)

            // 预置一个合法伴生文件，检验直接复用
            companion.writeBytes(mp4)
            var probeCalls = 0
            val reused = MotionPhotoParser.inspectAndExtract(photoFile) {
                probeCalls++
                MotionPhotoParser.MotionVideoInfo(durationMs = 3100, hasAudio = true)
            }
            assertTrue(
                "Idempotent reuse of existing companion video",
                reused.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                    reused.motionDurationMs == 3100 &&
                    probeCalls == 1,
                "reused=$reused, probeCalls=$probeCalls",
            )

            // 破坏已有伴生文件，检验删除后幂等重新提取
            companion.writeBytes(byteArrayOf(0x01, 0x02, 0x03))
            val recovered = MotionPhotoParser.inspectAndExtract(photoFile) { f ->
                if (f.readBytes().contentEquals(mp4)) {
                    MotionPhotoParser.MotionVideoInfo(durationMs = 2900, hasAudio = false)
                } else {
                    null
                }
            }
            assertTrue(
                "Corrupt companion self-heals via idempotent re-extraction",
                recovered.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                    recovered.motionDurationMs == 2900 &&
                    recovered.hasMotionAudio == false &&
                    companion.readBytes().contentEquals(mp4),
                "recovered=$recovered",
            )
        }

        // 11. Android MediaMetadataRetriever 探针校验（无视频轨/0时长拒绝）
        run {
            val mp4 = buildSyntheticMp4()
            val sample = File(dir, "probe.motion.mp4").apply { writeBytes(mp4) }
            MediaMetadataRetriever.nextOverride = {
                mapOf(
                    MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO to "yes",
                    MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH to "1080",
                    MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT to "1920",
                    MediaMetadataRetriever.METADATA_KEY_DURATION to "0",
                    MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO to null,
                )
            }
            val zeroDuration = MotionPhotoParser.probeWithAndroidMediaMetadataRetriever(sample)
            MediaMetadataRetriever.nextOverride = null
            assertTrue(
                "MediaMetadataRetriever rejects zero-duration video",
                zeroDuration == null,
                "got=$zeroDuration",
            )
        }

        // 12. 国产机实况 JPEG（尾部附带缩略图以 FF D9 结尾，验证不再被 isJpegEndingAtEoi 过早短路）
        run {
            val mp4 = buildSyntheticMp4(brand = "mp42", mdatPayload = ByteArray(144) { 0x3D })
            val vendorThumbTail = buildJpegWithOptionalXmp(null) // 末字节为 FF D9
            val meizuXmp = """
                <x:xmpmeta xmlns:x="adobe:ns:meta/">
                  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                    <rdf:Description Meizu:LivePhoto="1" Meizu:MotionPhoto="1"/>
                  </rdf:RDF>
                </x:xmpmeta>
            """.trimIndent()
            val oemJpegWithEoiTail = File(dir, "op9.0.photo").apply {
                writeBytes(buildJpegWithOptionalXmp(meizuXmp) + mp4 + vendorThumbTail)
            }
            val meta = MotionPhotoParser.inspectAndExtract(
                photoFile = oemJpegWithEoiTail,
                videoProbe = { MotionPhotoParser.MotionVideoInfo(durationMs = 1920, hasAudio = true) },
            )
            assertTrue(
                "Domestic OEM MotionPhoto ending with FF D9 trailer is not short-circuited",
                meta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                    MotionPhotoParser.companionVideoFile(oemJpegWithEoiTail).readBytes().contentEquals(mp4),
                "meta=$meta",
            )
            assertTrue(
                "probeMediaKind detects domestic OEM MotionPhoto ending with FF D9",
                MotionPhotoParser.probeMediaKind(oemJpegWithEoiTail) == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO,
            )

            // 无 XMP 但带 OEM 尾部缩略图（末字节 FF D9）的国产实况同样不短路
            val noXmpOemLive = File(dir, "op9.1.photo").apply {
                writeBytes(buildJpegWithOptionalXmp(null) + "LIVE_OEM_HDR".toByteArray(StandardCharsets.US_ASCII) + mp4 + vendorThumbTail)
            }
            assertTrue(
                "No-XMP OEM MotionPhoto ending with FF D9 detected via fallback",
                MotionPhotoParser.probeMediaKind(noXmpOemLive) == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO,
            )

            // 普通静态 JPEG 仍准确归类 still
            val plainJpeg = File(dir, "op9.2.photo").apply {
                writeBytes(buildJpegWithOptionalXmp(null))
            }
            assertTrue(
                "Plain static JPEG ending at EOI remains still",
                MotionPhotoParser.inspectAndExtract(plainJpeg).mediaType == MotionPhotoParser.MEDIA_TYPE_STILL,
            )
        }

        // 13. 国产 OEM XMP 偏移边界误差容错（MicroVideoOffset/LivePhotoOffset 偏差与前置标记）
        run {
            val mp4 = buildSyntheticMp4(brand = "isom", mdatPayload = ByteArray(112) { 0x5A })
            val prefixTag = "OPPO_LIVE_PAD_16".toByteArray(StandardCharsets.US_ASCII)
            val shiftedOffset = mp4.size + prefixTag.size // 指向 prefixTag 而非 ftyp
            val xmp = """
                <x:xmpmeta xmlns:x="adobe:ns:meta/">
                  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                    <rdf:Description Oplus:LivePhoto="1" Oplus:LivePhotoOffset="$shiftedOffset"/>
                  </rdf:RDF>
                </x:xmpmeta>
            """.trimIndent()
            val file = File(dir, "op10.0.photo").apply {
                writeBytes(buildJpegWithOptionalXmp(xmp) + prefixTag + mp4)
            }
            val candidates = MotionPhotoParser.findEmbeddedVideoCandidates(file)
            assertTrue(
                "OEM offset boundary tolerance aligns to embedded ftyp",
                candidates.isNotEmpty() && candidates.first().length == mp4.size.toLong(),
                "got=$candidates",
            )
        }

        // 14. 多帧 APNG vs 单帧 APNG vs 静态 PNG
        run {
            val multiApng = File(dir, "op11.0.photo").apply { writeBytes(buildPng(apngNumFrames = 4)) }
            val singleApng = File(dir, "op11.1.photo").apply { writeBytes(buildPng(apngNumFrames = 1)) }
            val staticPng = File(dir, "op11.2.photo").apply { writeBytes(buildPng(apngNumFrames = null)) }
            assertTrue(
                "Multi-frame APNG detected as animated_png",
                MotionPhotoParser.inspectAndExtract(multiApng).mediaType == MotionPhotoParser.MEDIA_TYPE_ANIMATED_PNG &&
                    MotionPhotoParser.probeMediaKind(multiApng) == MotionPhotoParser.MEDIA_TYPE_ANIMATED_PNG,
            )
            assertTrue(
                "Single-frame APNG classified as still",
                MotionPhotoParser.inspectAndExtract(singleApng).mediaType == MotionPhotoParser.MEDIA_TYPE_STILL,
            )
            assertTrue(
                "Static PNG classified as still",
                MotionPhotoParser.inspectAndExtract(staticPng).mediaType == MotionPhotoParser.MEDIA_TYPE_STILL,
            )
        }

        // 15. HEIC/HEIF 实况容器（静态 HEIC 头 + 尾部伴生 MP4 视频）
        run {
            val heicFtyp = buildBox("ftyp", "heic\u0000\u0000\u0000\u0000mif1heic".toByteArray(StandardCharsets.ISO_8859_1))
            val heicBody = heicFtyp + buildBox("meta", ByteArray(48)) + buildBox("mdat", ByteArray(80))
            val mp4 = buildSyntheticMp4(brand = "mp42", mdatPayload = ByteArray(128) { 0x66 })
            val liveHeic = File(dir, "op12.0.photo").apply { writeBytes(heicBody + mp4) }
            val meta = MotionPhotoParser.inspectAndExtract(
                photoFile = liveHeic,
                videoProbe = { MotionPhotoParser.MotionVideoInfo(durationMs = 1750, hasAudio = false) },
            )
            assertTrue(
                "HEIC Live/Motion photo extracts companion MP4",
                meta.mediaType == MotionPhotoParser.MEDIA_TYPE_MOTION_PHOTO &&
                    MotionPhotoParser.companionVideoFile(liveHeic).readBytes().contentEquals(mp4),
                "meta=$meta",
            )
        }

        println("Motion parser matrix passed ($passed assertions)")
    }
}
'@
    [IO.File]::WriteAllText($testKt, $testSource, [Text.UTF8Encoding]::new($false))

    $classesDir = Join-Path $temp 'classes'
    & java -cp $compiler org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -classpath $stdlib -d $classesDir $stubsKt $parserSource $testKt
    if ($LASTEXITCODE -ne 0) { throw 'Kotlin compilation failed' }

    & java -cp ($classesDir + ';' + $stdlib) MotionParserTest $temp
    if ($LASTEXITCODE -ne 0) { throw 'Motion parser matrix failed' }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
