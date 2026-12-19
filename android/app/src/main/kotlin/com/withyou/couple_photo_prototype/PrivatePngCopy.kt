package com.withyou.couple_photo_prototype

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.util.zip.CRC32

/** Streams static PNG pixels and standard color chunks without ancillary metadata. */
internal object PrivatePngCopy {
    private val signature = byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10)
    private val kept = setOf("IHDR", "PLTE", "IDAT", "IEND", "tRNS", "sRGB", "gAMA", "cHRM", "sBIT", "bKGD")

    fun write(source: File, destination: File) = process(source, destination)

    fun validate(source: File) = process(source, null)

    private fun process(source: File, destination: File?) {
        if (destination != null && !destination.createNewFile()) throw IOException("Destination already exists")
        try {
            DataInputStream(BufferedInputStream(source.inputStream())).use { input ->
                DataOutputStream(BufferedOutputStream(destination?.outputStream() ?: DiscardPhotoOutput)).use { output ->
                    val actual = ByteArray(8)
                    input.readFully(actual)
                    if (!actual.contentEquals(signature)) throw IOException("Unsupported image")
                    output.write(signature)
                    var sawHeader = false
                    var sawData = false
                    var dataFinished = false
                    val buffer = ByteArray(32768)
                    while (true) {
                        val size = input.readInt()
                        if (size < 0 || size > 256 * 1024 * 1024) throw IOException("Invalid PNG chunk size")
                        val typeBytes = ByteArray(4)
                        input.readFully(typeBytes)
                        val type = String(typeBytes, Charsets.US_ASCII)
                        if (typeBytes.any { (it.toInt() and 255) !in 65..90 && (it.toInt() and 255) !in 97..122 })
                            throw IOException("Invalid PNG chunk")
                        if (type in setOf("eXIf", "iCCP", "acTL", "fcTL", "fdAT"))
                            throw IOException("Unsupported profile or animation")
                        if (!sawHeader && (type != "IHDR" || size != 13)) throw IOException("Invalid PNG header")
                        if (sawHeader && type == "IHDR") throw IOException("Duplicate PNG header")
                        if (type == "IDAT") {
                            if (dataFinished) throw IOException("Noncontiguous PNG data")
                            sawData = true
                        } else if (sawData && type != "IEND") {
                            dataFinished = true
                        }
                        if (type == "IEND" && (!sawData || size != 0)) throw IOException("Incomplete PNG")
                        if (type !in kept && type[0].isUpperCase()) throw IOException("Unknown critical PNG chunk")
                        val retain = type in kept
                        val crc = CRC32()
                        crc.update(typeBytes)
                        if (retain) { output.writeInt(size); output.write(typeBytes) }
                        var remaining = size
                        while (remaining > 0) {
                            val count = minOf(remaining, buffer.size)
                            input.readFully(buffer, 0, count)
                            crc.update(buffer, 0, count)
                            if (retain) output.write(buffer, 0, count)
                            remaining -= count
                        }
                        val checksum = input.readInt()
                        if (crc.value != (checksum.toLong() and 0xffffffffL))
                            throw IOException("Invalid PNG checksum")
                        if (retain) output.writeInt(checksum)
                        if (type == "IHDR") sawHeader = true
                        if (type == "IEND") break
                    }
                }
            }
        } catch (t: Throwable) {
            destination?.delete()
            throw t
        }
    }
}
