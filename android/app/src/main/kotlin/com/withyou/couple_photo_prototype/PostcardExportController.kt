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
        private val worker = ThreadPoolExecutor(1, 1, 0, TimeUnit.SECONDS, ArrayBlockingQueue(6))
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
    )

    private var pendingSave: PendingSave? = null
    private var pendingResumeCheck: Runnable? = null

    fun onHostPaused() {
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        pendingResumeCheck = null
    }

    fun onHostResumed() {
        val current = pendingSave ?: return
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        val check = Runnable {
            pendingResumeCheck = null
            if (pendingSave === current) {
                pendingSave = null
                fail(current.result, ErrorClassifier.CODE_PERMISSION_DENIED)
            }
        }
        pendingResumeCheck = check
        mainHandler.postDelayed(check, 700L)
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
            else -> "image/png" to "png"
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
            // 显式纵深拦截暗室、状态库、恢复事务、备份暂存及明文缩略图缓存
            if (normalizedLower.contains("/vault_media/") ||
                normalizedLower.contains("/vault_header") ||
                normalizedLower.contains("/vault_state") ||
                normalizedLower.contains("/library_state") ||
                normalizedLower.contains("/memories_state") ||
                normalizedLower.contains("/rituals_state") ||
                normalizedLower.contains("/restore_tx") ||
                normalizedLower.contains("/backup_staging/") ||
                normalizedLower.contains("/thumb_cache/")
            ) {
                return null
            }
            val allowedCacheDirs = listOf(
                File(activity.cacheDir, "shared_postcards").canonicalFile,
                File(activity.cacheDir, "shared_exports").canonicalFile,
                File(activity.cacheDir, "camera_cache").canonicalFile,
            )
            for (dir in allowedCacheDirs) {
                val prefix = dir.path + File.separator
                if (path.startsWith(prefix)) {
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
        result.success(mapOf("ok" to false, "errorCode" to code))
    }

    fun save(bytes: ByteArray?, rawName: String?, result: MethodChannel.Result) {
        if (bytes == null || !validPng(bytes)) return fail(result, "invalid_image")
        val save = PendingSave(
            token = UUID.randomUUID().toString(),
            bytes = bytes,
            sourceFile = null,
            name = pngFileName(rawName),
            mimeType = "image/png",
            result = result,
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
        )
        requestPermissionOrEnqueue(save)
    }

    private fun requestPermissionOrEnqueue(save: PendingSave) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
            activity.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED
        ) {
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
        enqueueSave(save)
    }

    fun onRequestPermissionsResult(requestCode: Int, grants: IntArray) {
        if (requestCode != REQUEST_WRITE) return
        onHostPaused()
        val save = pendingSave ?: return
        pendingSave = null
        if (grants.firstOrNull() == PackageManager.PERMISSION_GRANTED) enqueueSave(save)
        else fail(save.result, ErrorClassifier.CODE_PERMISSION_DENIED)
    }

    fun dispose() {
        onHostPaused()
        pendingSave?.let { fail(it.result, "permission_unavailable") }
        pendingSave = null
    }

    private fun enqueueSave(save: PendingSave) {
        try {
            worker.execute {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) saveModern(save) else saveLegacy(save)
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
        activity.runOnUiThread {
            if (ok) result.success(mapOf("ok" to true, "label" to label))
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
                    if (uri == null) target.delete()
                    complete(
                        save.result,
                        ok = uri != null,
                        label = label,
                        errorCode = if (uri != null) "ok" else "save_failed",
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

    fun share(bytes: ByteArray?, rawName: String?, shareText: String?, result: MethodChannel.Result) {
        if (bytes == null || !validPng(bytes)) {
            result.success(false)
            return
        }
        try {
            worker.execute {
                var file: File? = null
                try {
                    val dir = File(activity.cacheDir, "shared_postcards")
                    if (!dir.isDirectory && !dir.mkdirs()) throw IOException("Unavailable")
                    val cutoff = System.currentTimeMillis() - SHARE_GRACE_MS
                    dir.listFiles()?.filter { it.isFile && it.lastModified() in 1 until cutoff }?.forEach { it.delete() }
                    val target = File(dir, pngFileName(rawName))
                    file = target
                    target.outputStream().use { it.write(bytes); it.flush() }
                    activity.runOnUiThread {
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
                        result.success(launched)
                    }
                } catch (t: Throwable) {
                    ErrorClassifier.DiagnosticRing.record("postcard", "share", ErrorClassifier.classify(t))
                    file?.delete()
                    activity.runOnUiThread { result.success(false) }
                }
            }
        } catch (_: RejectedExecutionException) {
            ErrorClassifier.DiagnosticRing.record("postcard", "share", ErrorClassifier.CODE_BUSY)
            result.success(false)
        } catch (t: Throwable) {
            ErrorClassifier.DiagnosticRing.record("postcard", "share_submit", ErrorClassifier.classify(t))
            result.success(false)
        }
    }

    /**
     * 文件路径级流式分享：将应用私有文件安全拷贝至 `cacheDir/shared_exports/` 后通过 FileProvider 分享。
     */
    fun shareFile(
        tempFilePath: String?,
        rawName: String?,
        mimeType: String?,
        shareText: String?,
        result: MethodChannel.Result,
    ) {
        val sourceFile = validateAppOwnedSourceFile(tempFilePath)
        if (sourceFile == null) {
            return fail(result, ErrorClassifier.CODE_PERMISSION_DENIED, "share_file")
        }
        val (resolvedMime, ext) = resolveMimeAndExtension(mimeType, rawName, sourceFile)
        val exportName = sanitizeExportFileName(rawName ?: sourceFile.nameWithoutExtension, ext)
        try {
            worker.execute {
                var targetFile: File? = null
                try {
                    val dir = File(activity.cacheDir, "shared_exports")
                    if (!dir.isDirectory && !dir.mkdirs()) throw IOException("Could not create shared_exports directory")
                    val cutoff = System.currentTimeMillis() - SHARE_GRACE_MS
                    dir.listFiles()?.filter { it.isFile && it.lastModified() in 1 until cutoff }?.forEach { it.delete() }
                    val target = File(dir, exportName)
                    targetFile = target
                    val buffer = ByteArray(COPY_BUFFER_SIZE)
                    BufferedInputStream(FileInputStream(sourceFile), COPY_BUFFER_SIZE).use { input ->
                        target.outputStream().use { out ->
                            while (true) {
                                val read = input.read(buffer)
                                if (read <= 0) break
                                out.write(buffer, 0, read)
                            }
                            out.flush()
                        }
                    }
                    activity.runOnUiThread {
                        try {
                            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", target)
                            val intent = Intent(Intent.ACTION_SEND).apply {
                                type = resolvedMime
                                putExtra(Intent.EXTRA_STREAM, uri)
                                if (!shareText.isNullOrBlank()) putExtra(Intent.EXTRA_TEXT, shareText.take(4096))
                                clipData = ClipData.newRawUri("export", uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            activity.startActivity(Intent.createChooser(intent, "分享回忆"))
                            result.success(mapOf("ok" to true))
                        } catch (t: Throwable) {
                            target.delete()
                            val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                            fail(result, code, "share_file")
                        }
                    }
                } catch (t: Throwable) {
                    val code = ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("postcard", "share_file", code)
                    targetFile?.delete()
                    activity.runOnUiThread {
                        result.success(mapOf("ok" to false, "errorCode" to code))
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            fail(result, ErrorClassifier.CODE_BUSY, "share_file")
        } catch (t: Throwable) {
            fail(result, ErrorClassifier.classify(t, ErrorClassifier.CODE_IO_ERROR), "share_file")
        }
    }
}
