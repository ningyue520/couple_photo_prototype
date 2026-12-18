package com.withyou.couple_photo_prototype

import java.io.File
import java.awt.image.BufferedImage
import javax.imageio.ImageIO

fun main(args: Array<String>) {
    val dir = File(args[0])
    val original = File(dir, "original.jpg")
    ImageIO.write(BufferedImage(7, 9, BufferedImage.TYPE_INT_RGB), "jpg", original)
    val image = original.readBytes()
    fun marker(id: Int, payload: ByteArray): ByteArray {
        val len = payload.size + 2
        return byteArrayOf(0xff.toByte(), id.toByte(), (len shr 8).toByte(), len.toByte()) + payload
    }
    val expectedExif = byteArrayOf(69,120,105,102,0,0,77,77,0,42,0,0,0,8,0,1,1,18,0,3,0,0,0,1,0,6,0,0,0,0,0,0)
    val sensitive = "GPS SECRET DEVICE XMP".toByteArray()
    val exif = byteArrayOf(69,120,105,102,0,0,77,77,0,42,0,0,0,8,0,2,
        1,18,0,3,0,0,0,1,0,6,0,0,
        0x88.toByte(),0x25,0,4,0,0,0,1,0,0,0,38,
        0,0,0,0) + sensitive
    val source = File(dir, "source.jpg")
    val raw = image.copyOfRange(0,2) + marker(0xe1,exif) + marker(0xe1,sensitive) +
        marker(0xfe,sensitive) + image.copyOfRange(2,image.size) + sensitive
    source.writeBytes(raw)
    val dest = File(dir, "safe.jpg")
    PrivateJpegCopy.validate(source)
    PrivateJpegCopy.write(source,dest)
    check(source.readBytes().contentEquals(raw))
    val safe = dest.readBytes()
    check(!String(safe, Charsets.ISO_8859_1).contains("SECRET"))
    check(ImageIO.read(dest) != null)
    check(safe.toList().windowed(expectedExif.size).any { it.toByteArray().contentEquals(expectedExif) })
    check(safe.takeLast(2).toByteArray().contentEquals(byteArrayOf(-1,-39)))
    val bad = File(dir,"bad.jpg")
    bad.writeBytes(raw.copyOf(30))
    val failed = File(dir,"failed.jpg")
    check(runCatching { PrivateJpegCopy.validate(bad) }.isFailure)
    try { PrivateJpegCopy.write(bad,failed); error("Truncated image accepted") }
    catch (_: java.io.IOException) { check(!failed.exists()) }
    val icc = File(dir,"icc.jpg")
    icc.writeBytes(image.copyOfRange(0,2) + marker(0xe2,"ICC_PROFILE\u0000secret".toByteArray()) + image.copyOfRange(2,image.size))
    check(runCatching { PrivateJpegCopy.validate(icc) }.isFailure)
    try { PrivateJpegCopy.write(icc,failed); error("ICC accepted") }
    catch (_: java.io.IOException) { check(!failed.exists()) }
    val png = File(dir,"fake.png").apply { writeText("NOT A JPEG") }
    try { PrivateJpegCopy.write(png,failed); error("PNG accepted") }
    catch (_: java.io.IOException) { check(!failed.exists()) }
    val existing = File(dir,"existing.jpg").apply { writeText("keep") }
    try { PrivateJpegCopy.write(source,existing); error("Existing destination overwritten") }
    catch (_: java.io.IOException) { check(existing.readText() == "keep") }
    val pngImage = File(dir, "original.png")
    ImageIO.write(BufferedImage(7, 9, BufferedImage.TYPE_INT_ARGB), "png", pngImage)
    val bytes = pngImage.readBytes()
    fun withChunk(kind: String): ByteArray {
        val body = kind.toByteArray() + sensitive
        val crc = java.util.zip.CRC32().apply { update(body) }
        val chunk = java.nio.ByteBuffer.allocate(body.size + 8)
            .putInt(sensitive.size).put(body).putInt(crc.value.toInt()).array()
        return bytes.copyOfRange(0, 33) + chunk + bytes.copyOfRange(33, bytes.size)
    }
    val copy = File(dir, "copy.png")
    pngImage.writeBytes(withChunk("tEXt") + sensitive)
    PrivatePngCopy.validate(pngImage)
    PrivatePngCopy.write(pngImage, copy)
    check(copy.readBytes().contentEquals(bytes))
    check(ImageIO.read(copy).height == 9)
    for (invalid in listOf(withChunk("acTL"), withChunk("iCCP"), withChunk("eXIf"),
        bytes.copyOf(28), bytes.clone().apply { this[30] = (this[30].toInt() xor 1).toByte() })) {
        pngImage.writeBytes(invalid)
        check(runCatching { PrivatePngCopy.validate(pngImage) }.isFailure)
        try { PrivatePngCopy.write(pngImage, failed); error("Unsupported PNG accepted") }
        catch (_: java.io.IOException) { check(!failed.exists()) }
    }
    println("Private JPEG and PNG copy tests passed")
}
