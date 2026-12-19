package com.withyou.couple_photo_prototype

import android.Manifest
import android.content.ClipData
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CompletableFuture
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

internal class PostcardExportController(private val activity: MainActivity) {
    companion object {
        private const val REQUEST_WRITE = 7421
        private const val MAX_BYTES = 20 * 1024 * 1024
        private const val COPY_BUFFER_SIZE = 32 * 1024
        private const val SHARE_GRACE_MS = 24 * 60 * 60 * 1000L
        private const val MAX_SHARE_CACHE_BYTES = 100L * 1024L * 1024L
        private const val SHARE_SPACE_MARGIN_BYTES = 4L * 1024L * 1024L
        private const val MAX_MULTI_SHARE_FILES = 50
        private const val WORKER_QUEUE_CAPACITY = 32
        private val worker = ThreadPoolExecutor(1, 1, 0, TimeUnit.SECONDS, ArrayBlockingQueue(WORKER_QUEUE_CAPACITY))
        private val mainHandler = Handler(Looper.getMainLooper())
        private val pngSignature = byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10)
    }

    private data class PendingSave(
        val token: String,
        val bytes: ByteArray?,
        val sourceFile: File?,
        val name: String,
        val mimeType: String,
        val result: MethodChannel.Result,
        val permissionOnly: Boolean = false,
        val publicationChannel: MethodChannel? = null,
    )

    private var pendingSave: PendingSave? = null
    private var pendingResumeCheck: Runnable? = null
    @Volatile
    private var disposed = false

    init {
        scheduleColdShareCacheCleanup()
    }

    private fun isFullscreenHostFocused(): Boolean {
        val inMultiWindow = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
            activity.isInMultiWindowMode
        return !inMultiWindow && activity.hasWindowFocus()
    }

    fun onHostPaused() {
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        pendingResumeCheck = null
    }

    fun onHostResumed() = scheduleResumeRecoveryIfEligible()

    fun onHostWindowFocusGained() = scheduleResumeRecoveryIfEligible()

    private fun scheduleResumeRecoveryIfEligible() {
        if (disposed) return
        val current = pendingSave ?: return
        if (!isFullscreenHostFocused()) return
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        val check = Runnable {
            pendingResumeCheck = null
            if (disposed || !isFullscreenHostFocused()) return@Runnable
            if (pendingSave === current) {
                pendingSave = null
                fail(current.result, ErrorClassifier.CODE_PERMISSION_DENIED)
            }
        }
        pendingResumeCheck = check
        mainHandler.postDelayed(check, 700L)
    }

    private fun scheduleColdShareCacheCleanup() {
        val appCacheDir = activity.applicationContext.cacheDir
        try {
            worker.execute {
                cleanupShareCacheDir(File(appCacheDir, "shared_postcards"), protectedFile = null)
                cleanupShareCacheDir(File(appCacheDir, "shared_exports"), protectedFile = null)
                cleanupShareCacheDir(File(appCacheDir, "export_cache"), protectedFile = null)
            }
        } catch (_: Throwable) {
        }
    }

    private fun cleanupShareCacheDir(dir: File, protectedFile: File?, protectedFiles: List<File> = emptyList()) {
        if (!dir.isDirectory) return
        val protectedCanonical = (protectedFiles + listOfNotNull(protectedFile)).mapNotNull {
            try { it.canonicalFile } catch (_: Exception) { null }
        }.toSet()
        val now = System.currentTimeMillis()
        val cutoff = now - SHARE_GRACE_MS
        val remaining = mutableListOf<File>()
        dir.listFiles()?.forEach { file ->
            if (!file.isFile) return@forEach
            val isProtected = try {
                file.canonicalFile in protectedCanonical
            } catch (_: Exception) {
                false
            }
            if (isProtected) {
                remaining.add(file)
                return@forEach
            }
            if (file.lastModified() in 1 until cutoff) {
                file.delete()
            } else {
                remaining.add(file)
            }
        }
        var totalBytes = remaining.sumOf { it.length() }
        if (totalBytes <= MAX_SHARE_CACHE_BYTES) return
        val targetBytes = (MAX_SHARE_CACHE_BYTES * 80L) / 100L
        val oldestFirst = remaining.sortedBy { it.lastModified() }
        for (file in oldestFirst) {
            if (totalBytes <= targetBytes) break
            val isProtected = try {
                file.canonicalFile in protectedCanonical
            } catch (_: Exception) {
                false
            }
            if (isProtected) continue
            val len = file.length()
            if (file.delete()) {
                totalBytes -= len
            }
        }
    }

    private fun safeSuccess(result: MethodChannel.Result, payload: Any?) {
        try {
            result.success(payload)
        } catch (_: Throwable) {
        }
    }

    private fun validPng(bytes: ByteArray?): Boolean = bytes != null &&
        bytes.size in pngSignature.size..MAX_BYTES &&
        pngSignature.indices.all { bytes[it] == pngSignature[it] }

    private fun pngFileName(raw: String?): String = sanitizeExportFileName(raw, "png")

    private fun sanitizeExportFileName(raw: String?, defaultExtension: String): String {
        val cleanExt = defaultExtension.trim().lowercase().replace(Regex("[^a-z0-9]"), "").ifEmpty { "bin" }
        val trimmed = (raw ?: "withyou_export").trim().substringAfterLast('/').substringAfterLast('\\')
        val withoutExt = if (trimmed.contains('.')) trimmed.substringBeforeLast('.') else trimmed
        val base = withoutExt.take(96).replace(Regex("[^A-Za-z0-9_-]"), "_").trim('_')
        return "${base.ifEmpty { "withyou_export" }}_${UUID.randomUUID()}.$cleanExt"
    }

    private fun sniffPhotoExtensionAndMime(sourceFile: File): Pair<String, String>? {
        return try {
            val head = ByteArray(12)
            val read = FileInputStream(sourceFile).use { it.read(head) }
            if (read >= 3 && head[0] == 0xFF.toByte() && head[1] == 0xD8.toByte() && head[2] == 0xFF.toByte()) {
                return "image/jpeg" to "jpg"
            }
            if (read >= 8 && pngSignature.indices.all { head[it] == pngSignature[it] }) {
                return "image/png" to "png"
            }
            if (read >= 12 &&
                head[0] == 'R'.code.toByte() && head[1] == 'I'.code.toByte() &&
                head[2] == 'F'.code.toByte() && head[3] == 'F'.code.toByte() &&
                head[8] == 'W'.code.toByte() && head[9] == 'E'.code.toByte() &&
                head[10] == 'B'.code.toByte() && head[11] == 'P'.code.toByte()
            ) {
                return "image/webp" to "webp"
            }
            null
        } catch (_: Throwable) {
            null
        }
    }

    private fun resolveMimeAndExtension(rawMime: String?, rawName: String?, sourceFile: File): Pair<String, String> {
        val normalizedMime = rawMime?.substringBefore(';')?.trim()?.lowercase()
        val extFromName = (rawName ?: sourceFile.name)
            .substringAfterLast('/', "")
            .substringAfterLast('\\', "")
            .substringAfterLast('.', "")
            .lowercase()
            .takeIf { it.isNotEmpty() && it.length <= 8 }

        return when {
            normalizedMime == "image/png" -> "image/png" to "png"
            normalizedMime == "image/jpeg" || normalizedMime == "image/jpg" -> "image/jpeg" to "jpg"
            normalizedMime == "image/webp" -> "image/webp" to "webp"
            normalizedMime == "video/mp4" -> "video/mp4" to "mp4"
            normalizedMime == "application/pdf" -> "application/pdf" to "pdf"
            !normalizedMime.isNullOrBlank() -> normalizedMime to (extFromName ?: "bin")
            extFromName == "jpg" || extFromName == "jpeg" -> "image/jpeg" to "jpg"
            extFromName == "webp" -> "image/webp" to "webp"
            extFromName == "mp4" -> "video/mp4" to "mp4"
            extFromName == "pdf" -> "application/pdf" to "pdf"
            extFromName == "png" -> "image/png" to "png"
            else -> sniffPhotoExtensionAndMime(sourceFile) ?: ("image/jpeg" to "jpg")
        }
    }

    private fun validateAppOwnedSourceFile(rawPath: String?): File? {
        val trimmed = rawPath?.trim()
        if (trimmed.isNullOrEmpty()) return null
        return try {
            val target = File(trimmed).canonicalFile
            if (!target.isFile || !target.canRead() || target.length() <= 0L) return null
            val path = target.path
            val normalizedLower = path.replace('\\', '/').lowercase()
            // 显式纵深拦截暗室、状态库、关系库、同步块、恢复事务、备份暂存及明文缩略图缓存
            if (normalizedLower.contains("/private_vault/") ||
                normalizedLower.contains("/vault_media/") ||
                normalizedLower.contains("/vault_thumbs/") ||
                normalizedLower.contains("/vault_staging/") ||
                normalizedLower.contains("/vault_voice_tmp/") ||
                normalizedLower.contains("/vault_header") ||
                normalizedLower.contains("/vault_state") ||
                normalizedLower.contains("/vault_transfer_journal") ||
                normalizedLower.contains("/.vault_hmac_fallback") ||
                normalizedLower.contains("/library_state") ||
                normalizedLower.contains("/memories_state") ||
                normalizedLower.contains("/rituals_state") ||
                normalizedLower.contains("/withyou_state_wal") ||
                normalizedLower.contains("/withyou_library_v11") ||
                normalizedLower.contains("/sync_blobs/") ||
                normalizedLower.contains("/.withyou_space_key_seed") ||
                normalizedLower.contains("/.withyou_webdav_seed") ||
                normalizedLower.contains("/restore_tx") ||
                normalizedLower.contains("/backup_staging/") ||
                normalizedLower.contains("/thumb_cache/") ||
                normalizedLower.contains("/thumb_pyramid_v11/") ||
                normalizedLower.contains("/envelope_work/") ||
                normalizedLower.contains("/envelope_sessions/") ||
                normalizedLower.contains("/shared_envelopes/") ||
                normalizedLower.contains("/sessions_cache/") ||
                normalizedLower.endsWith(".wyv") ||
                normalizedLower.endsWith(".wyvm") ||
                normalizedLower.endsWith(".enc")
            ) {
                return null
            }
            val allowedCacheDirs = listOf(
                File(activity.cacheDir, "shared_postcards").canonicalFile,
                File(activity.cacheDir, "shared_exports").canonicalFile,
                File(activity.cacheDir, "export_cache").canonicalFile,
                File(activity.cacheDir, "camera_cache").canonicalFile,
                File(activity.cacheDir, "overlay_camera_cache").canonicalFile,
            )
            for (dir in allowedCacheDirs) {
                if (target.parentFile == dir && !target.name.endsWith(".tmp") && !target.name.endsWith(".part")) {
                    return target
                }
            }
            val photosDirCanonical = File(activity.filesDir, "user_photos").canonicalFile
            if (target.parentFile == photosDirCanonical &&
                (target.name.endsWith(".photo") || target.name.endsWith(".motion.mp4"))
            ) {
                return target
            }
            null
        } catch (_: Exception) {
            null
        }
    }

    private fun fail(result: MethodChannel.Result, code: String, action: String = "save") {
        ErrorClassifier.DiagnosticRing.record("postcard", action, code)
        safeSuccess(result, mapOf("ok" to false, "errorCode" to code))
    }

    fun save(bytes: ByteArray?, rawName: String?, result: MethodChannel.Result, publicationChannel: MethodChannel? = null) {
        if (bytes == null || !validPng(bytes)) return fail(result, "invalid_image")
        val save = PendingSave(
            token = UUID.randomUUID().toString(),
            bytes = bytes,
            sourceFile = null,
            name = pngFileName(rawName),
            mimeType = "image/png",
            result = result,
            publicationChannel = publicationChannel,
        )
        requestPermissionOrEnqueue(save)
    }

    /**
     * 文件路径级导出到系统相册/视频/下载目录，避免大文件经 MethodChannel 传字节数组引发 OOM。
     */
    fun saveFileToGallery(
        tempFilePath: String?,
        rawName: String?,
        mimeType: String?,
        result: MethodChannel.Result,
        requirePreauthorized: Boolean = false,
        publicationChannel: MethodChannel? = null,
    ) {
        val sourceFile = validateAppOwnedSourceFile(tempFilePath)
        if (sourceFile == null) {
            return fail(result, ErrorClassifier.CODE_PERMISSION_DENIED, "save_file")
        }
        val (resolvedMime, ext) = resolveMimeAndExtension(mimeType, rawName, sourceFile)
        val save = PendingSave(
            token = UUID.randomUUID().toString(),
            bytes = null,
            sourceFile = sourceFile,
            name = sanitizeExportFileName(rawName ?: sourceFile.nameWithoutExtension, ext),
            mimeType = resolvedMime,
            result = result,
            publicationChannel = publicationChannel,
        )
        if (requirePreauthorized) {
            if (publicationChannel == null || !hasGalleryWritePermission()) {
                return fail(result, ErrorClassifier.CODE_PERMISSION_DENIED)
            }
            return enqueueSave(save)
        }
        requestPermissionOrEnqueue(save)
    }

    private fun hasGalleryWritePermission(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q ||
            activity.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED

    fun requestGalleryWritePermission(result: MethodChannel.Result) {
        if (disposed) return fail(result, "permission_unavailable")
        if (hasGalleryWritePermission()) return safeSuccess(result, true)
        requestPermissionOrEnqueue(PendingSave(
            token = UUID.randomUUID().toString(), bytes = null, sourceFile = null,
            name = "", mimeType = "", result = result, permissionOnly = true,
        ))
    }

    private fun requestPermissionOrEnqueue(save: PendingSave) {
        if (!hasGalleryWritePermission()) {
            if (pendingSave != null) return fail(save.result, ErrorClassifier.CODE_BUSY)
            pendingSave = save
            try {
                activity.requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), REQUEST_WRITE)
            } catch (_: Throwable) {
                pendingSave = null
                fail(save.result, "permission_unavailable")
            }
            return
        }
        if (save.permissionOnly) safeSuccess(save.result, true) else enqueueSave(save)
    }

    fun onRequestPermissionsResult(requestCode: Int, grants: IntArray) {
        if (requestCode != REQUEST_WRITE) return
        onHostPaused()
        val save = pendingSave ?: return
        pendingSave = null
        if (grants.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            if (save.permissionOnly) safeSuccess(save.result, true) else enqueueSave(save)
        }
        else fail(save.result, ErrorClassifier.CODE_PERMISSION_DENIED)
    }

    fun dispose() {
        disposed = true
        onHostPaused()
        pendingSave?.let { fail(it.result, "permission_unavailable") }
        pendingSave = null
    }

    // Wait only on the export worker. Flutter owns the live book selection.
    private fun canPublish(save: PendingSave): Boolean {
        val channel = save.publicationChannel ?: return true
        return hasGalleryWritePermission() && confirmAccess(channel) && hasGalleryWritePermission()
    }

    private fun confirmAccess(channel: MethodChannel): Boolean {
        if (disposed) return false
        val reply = CompletableFuture<Boolean>()
        mainHandler.post {
            if (disposed || reply.isDone) return@post
            try {
                channel.invokeMethod("canPublish", null, object : MethodChannel.Result {
                    override fun success(result: Any?) { reply.complete(result == true) }
                    override fun error(code: String, message: String?, details: Any?) { reply.complete(false) }
                    override fun notImplemented() { reply.complete(false) }
                })
            } catch (_: RuntimeException) {
                reply.complete(false)
            }
        }
        return try {
            reply.get(3, TimeUnit.SECONDS) && !disposed
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        } catch (_: Exception) {
            reply.cancel(false)
            false
        }
    }

    private fun enqueueSave(save: PendingSave) {
        if (disposed) {
            fail(save.result, "permission_unavailable")
            return
        }
        try {
            worker.execute {
                if (!canPublish(save)) {
                    complete(save.result, false, errorCode = ErrorClassifier.CODE_PERMISSION_DENIED)
                } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) saveModern(save) else saveLegacy(save)
            }
        } catch (_: RejectedExecutionException) {
            fail(save.result, ErrorClassifier.CODE_BUSY)
        } catch (t: Throwable) {
            fail(save.result, ErrorClassifier.classify(t, "save_failed"))
        }
    }

    private fun complete(
        result: MethodChannel.Result,
        ok: Boolean,
        label: String = "Pictures/WithYou",
        errorCode: String = "save_failed",
    ) {
        mainHandler.post {
            if (disposed) return@post
            if (ok) safeSuccess(result, mapOf("ok" to true, "label" to label))
            else fail(result, errorCode)
        }
    }

    private fun writeSavePayload(save: PendingSave, out: OutputStream) {
        val rawBytes = save.bytes
        if (rawBytes != null) {
            out.write(rawBytes)
            out.flush()
            return
        }
        val file = save.sourceFile ?: throw IOException("Missing export source file")
        val buffer = ByteArray(COPY_BUFFER_SIZE)
        BufferedInputStream(FileInputStream(file), COPY_BUFFER_SIZE).use { input ->
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                out.write(buffer, 0, read)
            }
        }
        out.flush()
    }

    private fun saveModern(save: PendingSave) {
        val resolver = activity.contentResolver
        val (collectionUri, relPath, label) = when {
            save.mimeType.startsWith("video/") -> Triple(
                MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                "${Environment.DIRECTORY_MOVIES}/WithYou",
                "Movies/WithYou",
            )
            save.mimeType.startsWith("image/") -> Triple(
                MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                "${Environment.DIRECTORY_PICTURES}/WithYou",
                "Pictures/WithYou",
            )
            else -> Triple(
                MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                "${Environment.DIRECTORY_DOWNLOADS}/WithYou",
                "Download/WithYou",
            )
        }
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, save.name)
            put(MediaStore.MediaColumns.MIME_TYPE, save.mimeType)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relPath)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        var uri: Uri? = null
        var published = false
        var errorCode = "save_failed"
        try {
            uri = resolver.insert(collectionUri, values)
            if (uri != null) {
                val stream = resolver.openOutputStream(uri) ?: throw IOException("No output")
                stream.use { writeSavePayload(save, it) }
                if (!canPublish(save)) throw SecurityException("Export revoked")
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                published = resolver.update(uri, values, null, null) == 1
                if (!published) {
                    errorCode = ErrorClassifier.CODE_IO_ERROR
                }
            } else {
                errorCode = ErrorClassifier.CODE_IO_ERROR
            }
        } catch (t: Throwable) {
            errorCode = ErrorClassifier.classify(t, "save_failed")
            ErrorClassifier.DiagnosticRing.record("postcard", "save_modern", errorCode)
            published = false
        } finally {
            if (!published && uri != null) try { resolver.delete(uri, null, null) } catch (_: Throwable) {}
        }
        complete(save.result, published, label = label, errorCode = errorCode)
    }

    @Suppress("DEPRECATION")
    private fun saveLegacy(save: PendingSave) {
        var file: File? = null
        val (publicDirType, label) = when {
            save.mimeType.startsWith("video/") -> Environment.DIRECTORY_MOVIES to "Movies/WithYou"
            save.mimeType.startsWith("image/") -> Environment.DIRECTORY_PICTURES to "Pictures/WithYou"
            else -> Environment.DIRECTORY_DOWNLOADS to "Download/WithYou"
        }
        try {
            if (Environment.getExternalStorageState() != Environment.MEDIA_MOUNTED) {
                throw IOException("External storage unavailable")
            }
            val dir = File(Environment.getExternalStoragePublicDirectory(publicDirType), "WithYou")
            if (!dir.isDirectory && !dir.mkdirs()) throw IOException("Could not create export directory")
            if (!canPublish(save)) throw SecurityException("Export revoked")
            val target = File(dir, save.name)
            if (!target.createNewFile()) throw IOException("Already exists")
            file = target
            target.outputStream().use { out ->
                writeSavePayload(save, out)
                try {
                    out.fd.sync()
                } catch (_: Exception) {
                }
            }
            if (!canPublish(save)) throw SecurityException("Export revoked")
            val completed = AtomicBoolean(false)
            val fallbackRunnable = Runnable {
                if (completed.compareAndSet(false, true)) {
                    val ok = target.isFile && target.length() > 0L
                    complete(
                        save.result,
                        ok = ok,
                        label = label,
                        errorCode = if (ok) "ok" else "save_failed",
                    )
                }
            }
            mainHandler.postDelayed(fallbackRunnable, 4000L)
            MediaScannerConnection.scanFile(
                activity.applicationContext,
                arrayOf(target.absolutePath),
                arrayOf(save.mimeType),
            ) { _, uri ->
                mainHandler.removeCallbacks(fallbackRunnable)
                if (completed.compareAndSet(false, true)) {
                    val fileIntact = target.isFile && target.length() > 0L
                    val succeeded = uri != null || fileIntact
                    if (!succeeded) {
                        target.delete()
                    }
                    complete(
                        save.result,
                        ok = succeeded,
                        label = label,
                        errorCode = if (succeeded) "ok" else "save_failed",
                    )
                }
            }
        } catch (t: Throwable) {
            val classified = ErrorClassifier.classify(t, "save_failed")
            ErrorClassifier.DiagnosticRing.record("postcard", "save_legacy", classified)
            file?.delete()
            complete(save.result, ok = false, label = label, errorCode = classified)
        }
    }

    fun share(bytes: ByteArray?, rawName: String?, shareText: String?, result: MethodChannel.Result, publicationChannel: MethodChannel? = null) {
        if (disposed || bytes == null || !validPng(bytes)) {
            safeSuccess(result, false)
            return
        }
        try {
            worker.execute {
                var file: File? = null
                try {
                    val dir = File(activity.cacheDir, "shared_postcards")
                    if (!dir.isDirectory && !dir.mkdirs()) throw IOException("Unavailable")
                    cleanupShareCacheDir(dir, protectedFile = null)
                    if (dir.usableSpace < bytes.size.toLong() + SHARE_SPACE_MARGIN_BYTES) {
                        throw IOException("ENOSPC: No space left on device")
                    }
                    val target = File(dir, pngFileName(rawName))
                    file = target
                    target.outputStream().use {
                        it.write(bytes)
                        it.flush()
                        try { it.fd.sync() } catch (_: Exception) {}
                    }
                    cleanupShareCacheDir(dir, protectedFile = target)
                    if (publicationChannel != null && !confirmAccess(publicationChannel)) throw SecurityException("Postcard revoked")
                    mainHandler.post {
                        if (disposed || activity.isFinishing || activity.isDestroyed) {
                            target.delete()
                            return@post
                        }
                        val launched = try {
                            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", target)
                            val intent = Intent(Intent.ACTION_SEND).apply {
                                type = "image/png"
                                putExtra(Intent.EXTRA_STREAM, uri)
                                if (!shareText.isNullOrBlank()) putExtra(Intent.EXTRA_TEXT, shareText.take(4096))
                                clipData = ClipData.newRawUri("postcard", uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            activity.startActivity(Intent.createChooser(intent, "分享回忆明信片"))
                            true
                        } catch (_: Throwable) {
                            target.delete()
                            false
                        }
                        safeSuccess(result, launched)
                    }
                } catch (t: Throwable) {
                    ErrorClassifier.DiagnosticRing.record("postcard", "share", ErrorClassifier.classify(t))
                    file?.delete()
                    mainHandler.post {
                        if (!disposed) safeSuccess(result, false)
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            ErrorClassifier.DiagnosticRing.record("postcard", "share", ErrorClassifier.CODE_BUSY)
            safeSuccess(result, false)
        } catch (t: Throwable) {
            ErrorClassifier.DiagnosticRing.record("postcard", "share_submit", ErrorClassifier.classify(t))
            safeSuccess(result, false)
        }
    }

    /**
     * 文件路径级流式分享：若源文件已在 `cacheDir/shared_exports/` 内则直接复用，
     * 否则安全拷贝至 `cacheDir/shared_exports/` 后通过 FileProvider 分享。
     */
    fun shareFile(
        tempFilePath: String?,
        rawName: String?,
        mimeType: String?,
        shareText: String?,
        result: MethodChannel.Result,
        privacy: Boolean = false,
        publicationChannel: MethodChannel? = null,
    ) {
        if (disposed) {
            return fail(result, ErrorClassifier.CODE_CANCELLED, "share_file")
        }
        if (tempFilePath.isNullOrBlank()) {
            return fail(result, ErrorClassifier.CODE_PERMISSION_DENIED, "share_file")
        }
        try {
            worker.execute {
                var createdCopy: File? = null
                try {
                    val sourceFile = validateAppOwnedSourceFile(tempFilePath)
                        ?: run {
                            mainHandler.post { fail(result, ErrorClassifier.CODE_PERMISSION_DENIED, "share_file") }
                            return@execute
                        }
                    val (resolvedMime, ext) = if (privacy) {
                        sniffPhotoExtensionAndMime(sourceFile)?.takeIf { it.second == "png" || it.second == "jpg" }
                            ?: run {
                                mainHandler.post { fail(result, ErrorClassifier.CODE_IO_ERROR, "share_file") }
                                return@execute
                            }
                    } else resolveMimeAndExtension(mimeType, rawName, sourceFile)
                    val exportName = if (privacy) "private_${UUID.randomUUID()}.$ext" else sanitizeExportFileName(rawName ?: sourceFile.nameWithoutExtension, ext)
                    val dir = File(activity.cacheDir, "shared_exports")
                    if (!dir.isDirectory && !dir.mkdirs()) throw IOException("Could not create shared_exports directory")
                    val canonicalShareDir = dir.canonicalFile
                    val reusedInPlace = !privacy && sourceFile.parentFile == canonicalShareDir &&
                        sourceFile.isFile &&
                        sourceFile.canRead()
                    cleanupShareCacheDir(dir, protectedFile = if (reusedInPlace || privacy) sourceFile else null)

                    val target: File = if (reusedInPlace) {
                        sourceFile
                    } else {
                        val neededBytes = sourceFile.length().coerceAtLeast(0L) + SHARE_SPACE_MARGIN_BYTES
                        if (dir.usableSpace < neededBytes) {
                            throw IOException("ENOSPC: No space left on device")
                        }
                        val copyTarget = File(dir, exportName)
                        createdCopy = copyTarget
                        if (privacy) {
                            if (ext == "png") PrivatePngCopy.write(sourceFile, copyTarget)
                            else PrivateJpegCopy.write(sourceFile, copyTarget)
                        } else {
                            val buffer = ByteArray(COPY_BUFFER_SIZE)
                            BufferedInputStream(FileInputStream(sourceFile), COPY_BUFFER_SIZE).use { input ->
                                copyTarget.outputStream().use { out ->
                                    while (true) {
                                        val read = input.read(buffer)
                                        if (read <= 0) break
                                        out.write(buffer, 0, read)
                                    }
                                    out.flush()
                                    try { out.fd.sync() } catch (_: Exception) {}
                                }
                            }
                        }
                        if (!privacy) cleanupShareCacheDir(dir, protectedFile = copyTarget)
                        copyTarget
                    }

                    if (publicationChannel != null && !confirmAccess(publicationChannel)) throw SecurityException("Share revoked")
                    mainHandler.post {
                        if (disposed || activity.isFinishing || activity.isDestroyed) {
                            createdCopy?.delete()
                            return@post
                        }
                        try {
                            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", target)
                            val intent = Intent(Intent.ACTION_SEND).apply {
                                type = resolvedMime
                                putExtra(Intent.EXTRA_STREAM, uri)
                                if (!privacy && !shareText.isNullOrBlank()) putExtra(Intent.EXTRA_TEXT, shareText.take(4096))
                                clipData = ClipData.newRawUri("export", uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            activity.startActivity(Intent.createChooser(intent, "分享回忆"))
                            safeSuccess(result, mapOf("ok" to true))
                        } catch (t: Throwable) {
                            createdCopy?.delete()
                            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                            fail(result, code, "share_file")
                        }
                    }
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("postcard", "share_file", code)
                    createdCopy?.delete()
                    mainHandler.post {
                        if (!disposed) {
                            safeSuccess(result, mapOf("ok" to false, "errorCode" to code))
                        }
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            fail(result, ErrorClassifier.CODE_BUSY, "share_file")
        } catch (t: Throwable) {
            fail(result, ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR), "share_file")
        }
    }

    /**
     * 多图流式分享：逐张通过应用沙盒与暗室隔离校验，拷贝至 `cacheDir/shared_exports/` 并拉起系统多图分享面板。
     */
    fun checkPrivatePhotos(paths: List<*>?, result: MethodChannel.Result) {
        if (disposed || paths == null || paths.size !in 1..MAX_MULTI_SHARE_FILES ||
            paths.any { it !is String || it.isBlank() } || paths.distinct().size != paths.size) {
            return safeSuccess(result, null)
        }
        try {
            worker.execute {
                val checks = paths.map { path ->
                    try {
                        val file = validateAppOwnedSourceFile(path as String) ?: return@map false
                        when (sniffPhotoExtensionAndMime(file)?.second) {
                            "jpg" -> PrivateJpegCopy.validate(file)
                            "png" -> PrivatePngCopy.validate(file)
                            else -> return@map false
                        }
                        true
                    } catch (_: Exception) {
                        false
                    }
                }
                mainHandler.post { safeSuccess(result, if (disposed) null else checks) }
            }
        } catch (_: java.util.concurrent.RejectedExecutionException) {
            safeSuccess(result, null)
        }
    }

    fun shareFiles(
        tempFilePaths: List<String>?,
        shareText: String?,
        result: MethodChannel.Result,
        privacy: Boolean = false,
        publicationChannel: MethodChannel? = null,
    ) {
        if (disposed) {
            return fail(result, ErrorClassifier.CODE_CANCELLED, "share_files")
        }
        val cleanPaths = tempFilePaths
            ?.mapNotNull { it.trim().takeIf { p -> p.isNotEmpty() } }
            ?.distinct()
            ?.take(MAX_MULTI_SHARE_FILES)
            ?: emptyList()
        if (cleanPaths.isEmpty()) {
            return fail(result, "invalid_argument", "share_files")
        }
        if (cleanPaths.size == 1) {
            return shareFile(cleanPaths.first(), null, null, shareText, result, privacy, publicationChannel)
        }
        try {
            worker.execute {
                val createdCopies = mutableListOf<File>()
                try {
                    val sources = mutableListOf<File>()
                    for (raw in cleanPaths) {
                        val validated = validateAppOwnedSourceFile(raw)
                        if (validated == null) {
                            mainHandler.post { fail(result, ErrorClassifier.CODE_PERMISSION_DENIED, "share_files") }
                            return@execute
                        }
                        sources.add(validated)
                    }
                    val dir = File(activity.cacheDir, "shared_exports")
                    if (!dir.isDirectory && !dir.mkdirs()) throw IOException("Could not create shared_exports directory")
                    val canonicalShareDir = dir.canonicalFile
                    cleanupShareCacheDir(dir, protectedFile = null, protectedFiles = if (privacy) sources else emptyList())
                    var totalNeededBytes = 0L
                    for (src in sources) {
                        val reused = !privacy && src.parentFile == canonicalShareDir && src.isFile && src.canRead()
                        if (!reused) {
                            totalNeededBytes += src.length().coerceAtLeast(0L)
                        }
                    }
                    if (totalNeededBytes > 0L && dir.usableSpace < totalNeededBytes + SHARE_SPACE_MARGIN_BYTES) {
                        throw IOException("ENOSPC: No space left on device")
                    }

                    val exportTargets = mutableListOf<File>()
                    val buffer = ByteArray(COPY_BUFFER_SIZE)
                    for ((index, src) in sources.withIndex()) {
                        val reusedInPlace = !privacy && src.parentFile == canonicalShareDir && src.isFile && src.canRead()
                        if (reusedInPlace) {
                            exportTargets.add(src)
                            continue
                        }
                        val (_, ext) = if (privacy) sniffPhotoExtensionAndMime(src) ?: throw IOException("Unsupported photo") else resolveMimeAndExtension(null, null, src)
                        val exportName = if (privacy) "private_${UUID.randomUUID()}.$ext" else sanitizeExportFileName("withyou_share_${index + 1}", ext)
                        val copyTarget = File(dir, exportName)
                        createdCopies.add(copyTarget)
                        if (privacy) {
                            if (ext == "png") PrivatePngCopy.write(src, copyTarget)
                            else PrivateJpegCopy.write(src, copyTarget)
                        } else {
                            BufferedInputStream(FileInputStream(src), COPY_BUFFER_SIZE).use { input ->
                                copyTarget.outputStream().use { out ->
                                    while (true) {
                                        val read = input.read(buffer)
                                        if (read <= 0) break
                                        out.write(buffer, 0, read)
                                    }
                                    out.flush()
                                    try { out.fd.sync() } catch (_: Exception) {}
                                }
                            }
                        }
                        exportTargets.add(copyTarget)
                    }

                    if (publicationChannel != null && !confirmAccess(publicationChannel)) throw SecurityException("Share revoked")
                    mainHandler.post {
                        if (disposed || activity.isFinishing || activity.isDestroyed) {
                            createdCopies.forEach { it.delete() }
                            return@post
                        }
                        try {
                            val uris = ArrayList<Uri>(exportTargets.size)
                            var combinedClip: ClipData? = null
                            for (target in exportTargets) {
                                val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", target)
                                uris.add(uri)
                                if (combinedClip == null) {
                                    combinedClip = ClipData.newRawUri("export", uri)
                                } else {
                                    combinedClip.addItem(ClipData.Item(uri))
                                }
                            }
                            val intent = Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                                type = "image/*"
                                putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                                if (!privacy && !shareText.isNullOrBlank()) putExtra(Intent.EXTRA_TEXT, shareText.take(4096))
                                if (combinedClip != null) clipData = combinedClip
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            activity.startActivity(Intent.createChooser(intent, "分享 ${uris.size} 张回忆"))
                            safeSuccess(result, mapOf("ok" to true))
                        } catch (t: Throwable) {
                            createdCopies.forEach { it.delete() }
                            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                            fail(result, code, "share_files")
                        }
                    }
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("postcard", "share_files", code)
                    createdCopies.forEach { it.delete() }
                    mainHandler.post {
                        if (!disposed) {
                            safeSuccess(result, mapOf("ok" to false, "errorCode" to code))
                        }
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            fail(result, ErrorClassifier.CODE_BUSY, "share_files")
        } catch (t: Throwable) {
            fail(result, ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR), "share_files")
        }
    }
}
