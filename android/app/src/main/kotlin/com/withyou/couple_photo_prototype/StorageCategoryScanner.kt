package com.withyou.couple_photo_prototype

import java.io.File
import java.io.IOException

/**
 * Measures only the requested directories. An unreadable or changing tree is
 * unknown, rather than a misleading zero or a partially measured total.
 */
internal object StorageCategoryScanner {
    fun measure(roots: List<File>): Long? {
        val visited = mutableSetOf<String>()
        return try {
            var total = 0L
            fun visit(file: File) {
                val parent = file.parentFile ?: throw IOException("missing parent")
                val expected = File(parent.canonicalFile, file.name).path
                val canonical = file.canonicalFile
                if (expected != canonical.path) throw IOException("linked path")
                if (!visited.add(canonical.path)) return
                if (!file.exists()) {
                    val names = parent.list() ?: throw IOException("unreadable parent")
                    if (names.contains(file.name)) throw IOException("unstable path")
                    return
                }
                if (!file.canRead()) throw IOException("unreadable path")
                if (file.isDirectory) {
                    val children = file.listFiles() ?: throw IOException("unreadable directory")
                    children.forEach(::visit)
                } else if (file.isFile) {
                    val length = file.length()
                    if (!file.isFile || length < 0) throw IOException("unstable file")
                    total = Math.addExact(total, length)
                } else {
                    throw IOException("unsupported file")
                }
            }
            roots.forEach(::visit)
            total
        } catch (_: IOException) {
            null
        } catch (_: SecurityException) {
            null
        } catch (_: ArithmeticException) {
            null
        }
    }
}
