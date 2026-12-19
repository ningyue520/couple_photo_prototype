package com.withyou.couple_photo_prototype

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.File
import java.io.IOException

/** A dry run follows the exact copy parser without writing an export. */
internal object DiscardPhotoOutput : java.io.OutputStream() {
    override fun write(value: Int) = Unit
    override fun write(bytes: ByteArray, offset: Int, length: Int) = Unit
}

/** Removes metadata and appended motion data while preserving JPEG image bytes. */
internal object PrivateJpegCopy {
    fun write(source: File, destination: File) = process(source, destination)

    fun validate(source: File) = process(source, null)

    private fun process(source: File, destination: File?) {
        if (destination != null && !destination.createNewFile()) throw IOException("Destination already exists")
        try {
            DataInputStream(BufferedInputStream(source.inputStream())).use { input ->
                BufferedOutputStream(destination?.outputStream() ?: DiscardPhotoOutput).use { output ->
                    fun byte(): Int = input.read().also { if (it < 0) throw IOException("Truncated JPEG") }
                    if (byte() != 0xff || byte() != 0xd8) throw IOException("Unsupported image")
                    output.write(0xff); output.write(0xd8)
                    var scan = false
                    var frame = false
                    var sawScan = false
                    var orientation: Int? = null
                    while (true) {
                        var marker: Int
                        if (scan) {
                            while (true) {
                                val b = byte()
                                if (b != 0xff) { output.write(b); continue }
                                var next = byte()
                                while (next == 0xff) { next = byte() }
                                if (next == 0x00 || next in 0xd0..0xd7) {
                                    output.write(0xff); output.write(next); continue
                                }
                                marker = next
                                break
                            }
                        } else {
                            if (byte() != 0xff) throw IOException("Invalid JPEG marker")
                            do { marker = byte() } while (marker == 0xff)
                        }
                        scan = false
                        if (marker == 0xd9) {
                            if (!frame || !sawScan) throw IOException("Incomplete JPEG")
                            output.write(0xff); output.write(marker)
                            break
                        }
                        if (marker == 0 || marker == 0xd8 || marker in 0xd0..0xd7 || marker == 0x01)
                            throw IOException("Invalid JPEG marker")
                        val length = (byte() shl 8) or byte()
                        if (length < 2) throw IOException("Invalid JPEG segment")
                        val data = ByteArray(length - 2)
                        input.readFully(data)
                        if (marker == 0xe2 && data.size >= 12 &&
                            data.copyOfRange(0, 12).contentEquals(byteArrayOf(73,67,67,95,80,82,79,70,73,76,69,0)))
                            throw IOException("Color profile requires supported conversion")
                        if (marker == 0xee) throw IOException("Unsupported color encoding")
                        if (marker == 0xe1 && data.size >= 6 &&
                            data.copyOfRange(0, 6).contentEquals(byteArrayOf(69,120,105,102,0,0))) {
                            val value = readOrientation(data)
                            if (value != null) {
                                if (orientation != null) throw IOException("Multiple orientations")
                                orientation = value
                                val exif = byteArrayOf(69,120,105,102,0,0, 77,77,0,42, 0,0,0,8,
                                    0,1, 1,18, 0,3, 0,0,0,1, 0,value.toByte(),0,0, 0,0,0,0)
                                output.write(0xff); output.write(0xe1)
                                output.write(0); output.write(exif.size + 2); output.write(exif)
                            }
                        }
                        if (marker in 0xc0..0xcf && marker !in listOf(0xc4, 0xc8, 0xcc)) {
                            if (marker !in listOf(0xc0, 0xc1, 0xc2) || frame || data.size < 6 ||
                                data[5].toInt() !in listOf(1, 3)) throw IOException("Unsupported JPEG frame")
                            frame = true
                        }
                        if (marker !in 0xe0..0xef && marker != 0xfe) {
                            output.write(0xff); output.write(marker)
                            output.write(length shr 8); output.write(length and 255); output.write(data)
                        }
                        if (marker == 0xda) {
                            if (!frame) throw IOException("Missing JPEG frame")
                            sawScan = true
                            scan = true
                        }
                    }
                }
            }
        } catch (t: Throwable) {
            destination?.delete()
            throw t
        }
    }

    private fun readOrientation(exif: ByteArray): Int? {
        val base = 6
        if (exif.size < base + 8) throw IOException("Invalid EXIF")
        val little = when {
            exif[base] == 73.toByte() && exif[base + 1] == 73.toByte() -> true
            exif[base] == 77.toByte() && exif[base + 1] == 77.toByte() -> false
            else -> throw IOException("Invalid EXIF byte order")
        }
        fun u16(i: Int): Int {
            if (i < 0 || i + 2 > exif.size) throw IOException("Invalid EXIF offset")
            val a = exif[i].toInt() and 255
            val b = exif[i + 1].toInt() and 255
            return if (little) a or (b shl 8) else (a shl 8) or b
        }
        fun u32(i: Int): Long {
            val a = u16(i).toLong(); val b = u16(i + 2).toLong()
            return if (little) a or (b shl 16) else (a shl 16) or b
        }
        if (u16(base + 2) != 42) throw IOException("Invalid EXIF header")
        val ifdOffset = u32(base + 4)
        if (ifdOffset > exif.size - base - 2L) throw IOException("Invalid EXIF directory")
        val ifd = base + ifdOffset.toInt()
        val count = u16(ifd)
        if (ifd.toLong() + 2L + 12L * count + 4L > exif.size) throw IOException("Invalid EXIF directory")
        var value: Int? = null
        for (n in 0 until count) {
            val entry = ifd + 2 + n * 12
            if (u16(entry) != 0x0112) continue
            if (value != null || u16(entry + 2) != 3 || u32(entry + 4) != 1L)
                throw IOException("Invalid EXIF orientation")
            value = u16(entry + 8)
            if (value !in 1..8) throw IOException("Invalid EXIF orientation")
        }
        return value
    }
}
