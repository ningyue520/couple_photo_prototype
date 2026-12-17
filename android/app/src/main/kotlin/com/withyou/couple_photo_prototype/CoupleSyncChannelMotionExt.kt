package com.withyou.couple_photo_prototype

import io.flutter.plugin.common.MethodCall
import java.io.File
import java.security.MessageDigest

// Take the video lock first. Recheck the original under the same lock used by cache eviction.
internal fun <T> withMediaPublicationLock(
    key: String, original: File?, lock: (String) -> Any, publish: () -> T,
): T? = synchronized(lock(key)) {
    if (original == null) return@synchronized publish()
    synchronized(lock("original_${original.nameWithoutExtension}")) {
        if (original.isFile && original == original.canonicalFile) publish() else null
    }
}

internal fun validateMotionFile(file: File) {
    require(file.isFile && file.length() in 16L..CoupleSyncChannelSpec.MAX_SYNC_BLOB_BYTES.toLong())
    val header = ByteArray(minOf(file.length(), 64L).toInt())
    file.inputStream().use { java.io.DataInputStream(it).readFully(header) }
    CoupleSyncChannelSpec.validateSyncBlobMagicHeader("motion", header)
    require(java.nio.ByteBuffer.wrap(header).int <= file.length())
}

internal fun localMotionFile(filesDir: File, path: String): File {
    require(CoupleSyncChannelSpec.isSafeLocalMediaPathForThumb(path.replace(File.separatorChar, '/')))
    val file = File(path)
    require(file == file.canonicalFile && file.parentFile == File(filesDir.canonicalFile, "user_photos"))
    require(file.name.endsWith(".motion.mp4"))
    validateMotionFile(file)
    return file
}

internal fun motionDigest(file: File): String {
    val digest = MessageDigest.getInstance("SHA-256")
    file.inputStream().buffered().use { input ->
        val buf = ByteArray(65536)
        while (true) {
            val count = input.read(buf)
            if (count < 0) break
            digest.update(buf, 0, count)
        }
    }
    return digest.digest().joinToString("") { "%02x".format(it) }
}

internal fun CoupleSyncChannelController.handleSyncMotion(call: MethodCall): Map<String, Any?> = withGateShared {
    val space = call.argument<String>("spaceId").orEmpty()
    require(CoupleSyncChannelSpec.isSafeSpaceId(space))
    val files = appContext.filesDir.canonicalFile
    val hash = ThumbPyramidSpec.normalizeSha256OrNull(call.argument<String>("motionBlobHash").orEmpty())
    if (call.method == "describeLocalMotion" || call.method == "encryptLocalMotion") {
        val source = localMotionFile(files, call.argument<String>("path").orEmpty())
        if (call.method == "describeLocalMotion") return@withGateShared mapOf("hash" to motionDigest(source))
        requireNotNull(hash)
        val temp = File.createTempFile("wys", ".tmp", appContext.cacheDir)
        try {
            val key = resolveChunkAesKey32(call)
            try {
                val stats = CoupleCryptoEngine.encryptFileToStreamedFile(key, hash, source, temp, chunkPlainBytes = 64 * 1024)
                require(stats.plaintextSha256 == hash && temp.length() <= 33L * 1024 * 1024)
                return@withGateShared mapOf("bytes" to temp.readBytes())
            } finally { key.fill(0) }
        } finally { temp.delete() }
    }
    val photo = requireNotNull(ThumbPyramidSpec.normalizeSha256OrNull(call.argument<String>("photoHash").orEmpty()))
    val original = File(files, "sync_blobs/original/$photo.bin")
    if (!original.isFile || original.canonicalFile != original) return@withGateShared emptyMap()
    val scope = CoupleCryptoEngine.sha256Hex(space.toByteArray())
    val dir = File(files, "sync_blobs/$scope/motion")
    require(dir == dir.canonicalFile && (dir.isDirectory || dir.mkdirs() || dir.isDirectory))
    val video = File(dir, "$photo.motion.mp4")
    val partial = File(dir, "$photo.tmp")
    withMediaPublicationLock(video.path, original, ::lockForSyncBlob) {
        require(video == video.canonicalFile && partial == partial.canonicalFile)
        if (call.method == "commitSyncedMotion") {
            requireNotNull(hash)
            val cipher = requireNotNull(call.argument<ByteArray>("bytes"))
            require(cipher.size in 28..33 * 1024 * 1024)
            val temp = File.createTempFile("wys", ".tmp", appContext.cacheDir)
            try {
                temp.writeBytes(cipher)
                val key = resolveChunkAesKey32(call)
                try {
                    CoupleCryptoEngine.decryptStreamedOrSingleFileToFile(
                        key, hash, temp, video, expectedPlainSha256 = hash,
                        headerValidator = { CoupleSyncChannelSpec.validateSyncBlobMagicHeader("motion", it) },
                    )
                } finally { key.fill(0) }
            } finally { temp.delete() }
        }
        val meta = MotionPhotoParser.inspectAndExtract(original, video, partial)
        if (meta.motionVideoPath.isNullOrEmpty()) return@withMediaPublicationLock emptyMap<String, Any?>()
        mapOf("motionVideoPath" to video.path, "motionDurationMs" to meta.motionDurationMs,
            "hasMotionAudio" to meta.hasMotionAudio, "motionWidth" to meta.motionWidth,
            "motionHeight" to meta.motionHeight, "motionRotation" to meta.motionRotation)
    } ?: emptyMap()
}
