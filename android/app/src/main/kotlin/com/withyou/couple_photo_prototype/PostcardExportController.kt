package com.withyou.couple_photo_prototype

import android.Manifest
import android.content.ClipData
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File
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
        private const val SHARE_GRACE_MS = 24 * 60 * 60 * 1000L
        private val worker = ThreadPoolExecutor(1, 1, 0, TimeUnit.SECONDS, ArrayBlockingQueue(2))
        private val mainHandler = Handler(Looper.getMainLooper())
        private val pngSignature = byteArrayOf(-119, 80, 78, 71, 13, 10, 26, 10)
    }

    private data class PendingSave(
        val token: String,
        val bytes: ByteArray,
        val name: String,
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
                fail(current.result, "permission_denied")
            }
        }
        pendingResumeCheck = check
        mainHandler.postDelayed(check, 700L)
    }

    private fun valid(bytes: ByteArray?): Boolean = bytes != null &&
        bytes.size in pngSignature.size..MAX_BYTES && pngSignature.indices.all { bytes[it] == pngSignature[it] }

    private fun fileName(raw: String?): String {
        val base = (raw ?: "withyou_postcard.png").take(100)
            .replace(Regex("[^A-Za-z0-9_-]"), "_").trim('_')
        return "${base.ifEmpty { "withyou_postcard" }}_${UUID.randomUUID()}.png"
    }

    private fun fail(result: MethodChannel.Result, code: String) {
        ErrorClassifier.DiagnosticRing.record("postcard", "save", code)
        result.success(mapOf("ok" to false, "errorCode" to code))
    }

    fun save(bytes: ByteArray?, rawName: String?, result: MethodChannel.Result) {
        if (!valid(bytes)) return fail(result, "invalid_image")
        val save = PendingSave(UUID.randomUUID().toString(), bytes!!, fileName(rawName), result)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
            activity.checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED
        ) {
            if (pendingSave != null) return fail(result, "busy")
            pendingSave = save
            try {
                activity.requestPermissions(arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE), REQUEST_WRITE)
            } catch (_: Throwable) {
                pendingSave = null
                fail(result, "permission_unavailable")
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
        else fail(save.result, "permission_denied")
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
            fail(save.result, "busy")
        } catch (t: Throwable) {
            fail(save.result, ErrorClassifier.classify(t, "save_failed"))
        }
    }

    private fun complete(result: MethodChannel.Result, ok: Boolean, errorCode: String = "save_failed") {
        activity.runOnUiThread {
            if (ok) result.success(mapOf("ok" to true, "label" to "Pictures/WithYou"))
            else fail(result, errorCode)
        }
    }

    private fun saveModern(save: PendingSave) {
        val resolver = activity.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, save.name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/png")
            put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/WithYou")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        var uri: android.net.Uri? = null
        var published = false
        var failureCode = "save_failed"
        try {
            uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            if (uri != null) {
                val stream = resolver.openOutputStream(uri) ?: throw java.io.IOException("No output")
                stream.use { it.write(save.bytes); it.flush() }
                values.clear()
                values.put(MediaStore.Images.Media.IS_PENDING, 0)
                published = resolver.update(uri, values, null, null) == 1
            } else {
                failureCode = ErrorClassifier.CODE_IO_ERROR
            }
        } catch (t: Throwable) {
            failureCode = ErrorClassifier.classify(t, "save_failed")
            ErrorClassifier.DiagnosticRing.record("postcard", "save_modern", failureCode)
            published = false
        } finally {
            if (!published && uri != null) try { resolver.delete(uri, null, null) } catch (_: Throwable) {}
        }
        complete(save.result, published, failureCode)
    }

    @Suppress("DEPRECATION")
    private fun saveLegacy(save: PendingSave) {
        var file: File? = null
        var failureCode = "save_failed"
        try {
            if (Environment.getExternalStorageState() != Environment.MEDIA_MOUNTED) throw java.io.IOException("Unavailable")
            val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES), "WithYou")
            if (!dir.isDirectory && !dir.mkdirs()) throw java.io.IOException("Unavailable")
            val target = File(dir, save.name)
            if (!target.createNewFile()) throw java.io.IOException("Already exists")
            file = target
            target.outputStream().use { it.write(save.bytes); it.flush(); it.fd.sync() }
            val completed = AtomicBoolean(false)
            val fallbackRunnable = Runnable {
                if (completed.compareAndSet(false, true)) {
                    complete(save.result, target.isFile && target.length() > 0L, "save_failed")
                }
            }
            mainHandler.postDelayed(fallbackRunnable, 4000L)
            MediaScannerConnection.scanFile(activity.applicationContext, arrayOf(target.absolutePath), arrayOf("image/png")) { _, uri ->
                mainHandler.removeCallbacks(fallbackRunnable)
                if (completed.compareAndSet(false, true)) {
                    if (uri == null) target.delete()
                    complete(save.result, uri != null, "save_failed")
                }
            }
        } catch (t: Throwable) {
            failureCode = ErrorClassifier.classify(t, "save_failed")
            ErrorClassifier.DiagnosticRing.record("postcard", "save_legacy", failureCode)
            file?.delete()
            complete(save.result, false, failureCode)
        }
    }

    fun share(bytes: ByteArray?, rawName: String?, shareText: String?, result: MethodChannel.Result) {
        if (!valid(bytes)) { result.success(false); return }
        try {
            worker.execute {
                var file: File? = null
                try {
                    val dir = File(activity.cacheDir, "shared_postcards")
                    if (!dir.isDirectory && !dir.mkdirs()) throw java.io.IOException("Unavailable")
                    val cutoff = System.currentTimeMillis() - SHARE_GRACE_MS
                    dir.listFiles()?.filter { it.isFile && it.lastModified() in 1 until cutoff }?.forEach { it.delete() }
                    val target = File(dir, fileName(rawName))
                    file = target
                    target.outputStream().use { it.write(bytes!!); it.flush() }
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
                        } catch (_: Throwable) { target.delete(); false }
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
}
