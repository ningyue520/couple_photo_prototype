package com.withyou.couple_photo_prototype

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.system.Os
import androidx.core.content.FileProvider
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.FilterOutputStream
import java.io.IOException
import java.io.OutputStream
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.text.SimpleDateFormat
import java.util.Arrays
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.zip.Deflater
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream
import javax.crypto.KeyGenerator
import javax.crypto.Mac
import javax.crypto.SecretKey
import javax.crypto.spec.SecretKeySpec

/**
 * 火漆信封 `voice/` 条目白名单校验、体积/魔数防伪与原子解包辅助器（纯 JVM 可测，零 Android UI 依赖）。
 */
internal object WaxEnvelopeVoiceCodec {
    const val VOICE_ENTRY_PREFIX = "voice/"
    private const val COPY_BUF_SIZE = 16 * 1024

    /**
     * 扩展 `WaxEnvelopeCrypto.isSafeZipEntryName`：
     * 除既有根 JSON / `media/` / `motions/` / `audio/` 外，严格放行单层 `voice/<validVoiceFileName>`，
     * 彻底阻断 Zip Slip（`..`）、反斜杠、空字符、多级子目录与非法扩展名。
     */
    fun isSafeEnvelopeZipEntryName(rawName: String?): Boolean {
        if (WaxEnvelopeCrypto.isSafeZipEntryName(rawName)) return true
        if (rawName.isNullOrBlank()) return false
        if (rawName.contains('\u0000') || rawName.contains('\\') || rawName.contains("..")) return false
        if (!rawName.startsWith(VOICE_ENTRY_PREFIX)) return false
        val leaf = rawName.removePrefix(VOICE_ENTRY_PREFIX)
        if (leaf.contains('/')) return false
        return VoiceNoteSupport.isValidVoiceFileName(leaf)
    }

    /** 校验公开语音目录中的单个文件是否满足白名单、非符号逃逸、2MB 体积上限与 M4A `ftyp` 魔数。 */
    fun resolvePackablePublicVoiceFile(voiceDir: File, rawNameOrPath: String?): Pair<String, File>? {
        val safeName = VoiceNoteSupport.extractValidVoiceFileName(rawNameOrPath) ?: return null
        return try {
            val dirCanon = voiceDir.canonicalFile
            val candidate = File(dirCanon, safeName).canonicalFile
            if (candidate.parentFile != dirCanon) return null
            if (!VoiceNoteSupport.isValidM4aFile(candidate)) return null
            safeName to candidate
        } catch (_: Exception) {
            null
        }
    }

    /**
     * 从火漆信封 ZIP 中安全提取单个 `voice/` 条目至临时文件：
     * 1. Zip Slip + 单层 `voice/` + 白名单 `^vn_[a-zA-Z0-9_-]{8,64}\.m4a$` 校验；
     * 2. 流式字节上限严格卡死 `MAX_VOICE_FILE_BYTES` (2MB)，防 Zip Bomb；
     * 3. 落盘后强检 ISO-BMFF `ftyp` 魔数（`VoiceNoteSupport.isValidM4aFile`）；
     * 4. 若声明了期望 `expectedSha256` 则校验摘要一致。
     */
    fun extractAndValidateVoiceEntry(
        zf: ZipFile,
        entryName: String,
        tempDest: File,
        expectedSha256: String? = null,
        onBytesRead: (Long) -> Unit = {},
    ): Pair<String, String> {
        if (!isSafeEnvelopeZipEntryName(entryName) || !entryName.startsWith(VOICE_ENTRY_PREFIX)) {
            throw WaxEnvelopeCrypto.EnvelopeException(
                WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                "Unsafe voice entry name: $entryName",
            )
        }
        val leafName = entryName.removePrefix(VOICE_ENTRY_PREFIX)
        if (!VoiceNoteSupport.isValidVoiceFileName(leafName)) {
            throw WaxEnvelopeCrypto.EnvelopeException(
                WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                "Invalid voice file name in envelope: $leafName",
            )
        }
        val entry = zf.getEntry(entryName)
            ?: throw WaxEnvelopeCrypto.EnvelopeException(
                WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                "Missing declared voice entry: $entryName",
            )
        if (entry.size < 0L || entry.size > VoiceNoteSupport.MAX_VOICE_FILE_BYTES.toLong()) {
            throw WaxEnvelopeCrypto.EnvelopeException(
                WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                "Voice entry size invalid or exceeds 2MB limit",
            )
        }
        tempDest.parentFile?.mkdirs()
        var succeeded = false
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            zf.getInputStream(entry).use { input ->
                FileOutputStream(tempDest).use { fos ->
                    val out = BufferedOutputStream(fos, COPY_BUF_SIZE)
                    try {
                        val buf = ByteArray(COPY_BUF_SIZE)
                        while (true) {
                            val n = input.read(buf)
                            if (n <= 0) break
                            total += n.toLong()
                            onBytesRead(n.toLong())
                            if (total > VoiceNoteSupport.MAX_VOICE_FILE_BYTES.toLong()) {
                                throw WaxEnvelopeCrypto.EnvelopeException(
                                    WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                                    "Voice entry stream exceeds 2MB size limit",
                                )
                            }
                            out.write(buf, 0, n)
                            digest.update(buf, 0, n)
                        }
                        out.flush()
                        fos.flush()
                        try { fos.fd.sync() } catch (_: Exception) {}
                    } finally {
                        try { out.close() } catch (_: Exception) {}
                    }
                }
            }
            if (!VoiceNoteSupport.isValidM4aFile(tempDest)) {
                throw WaxEnvelopeCrypto.EnvelopeException(
                    WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                    "Voice entry failed M4A ftyp header validation",
                )
            }
            val actualSha = bytesToHex(digest.digest())
            val normExpected = WaxEnvelopeCrypto.normalizeSha256(expectedSha256)
            if (normExpected.isNotEmpty() && !actualSha.equals(normExpected, ignoreCase = true)) {
                throw WaxEnvelopeCrypto.EnvelopeException(
                    WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                    "Voice entry SHA-256 checksum mismatch",
                )
            }
            succeeded = true
            return leafName to actualSha
        } finally {
            if (!succeeded) {
                try { tempDest.delete() } catch (_: Exception) {}
            }
        }
    }

    /**
     * 将已通过校验的语音临时文件原子落盘至 `targetVoiceDir`：
     * - 同名文件不存在：直接同目录 `.part` + `fsync` + 原子重命名；
     * - 同名文件已存在且 SHA-256 一致：幂等复用不重复写入；
     * - 同名文件已存在但内容不同：分配新合法 `vn_<uuid>.m4a` 防覆盖本机已有留声。
     * 返回 `(finalFileName, newlyCreatedFileOrNull)`。
     */
    fun commitValidatedVoiceToPublicDir(
        validatedTempFile: File,
        originalFileName: String,
        actualSha256: String,
        targetVoiceDir: File,
        atomicRename: (File, File) -> Unit = ::defaultRename,
    ): Pair<String, File?> {
        if (!VoiceNoteSupport.isValidVoiceFileName(originalFileName)) {
            throw WaxEnvelopeCrypto.EnvelopeException(
                WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                "Invalid target voice file name",
            )
        }
        val dirCanon = targetVoiceDir.apply { mkdirs() }.canonicalFile
        var targetName = originalFileName
        var targetFile = File(dirCanon, targetName).canonicalFile
        if (targetFile.parentFile != dirCanon) {
            throw WaxEnvelopeCrypto.EnvelopeException(
                WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                "Voice target escapes user_voice directory",
            )
        }
        if (targetFile.isFile) {
            val existingSha = try { VoiceNoteSupport.sha256Hex(targetFile) } catch (_: Exception) { "" }
            if (existingSha.equals(actualSha256, ignoreCase = true)) {
                return targetName to null
            }
            targetName = VoiceNoteSupport.generateVoiceFileName()
            targetFile = File(dirCanon, targetName).canonicalFile
        }
        val partFile = File(dirCanon, ".$targetName.${UUID.randomUUID().toString().take(8)}.part")
        var committed = false
        try {
            BufferedInputStream(FileInputStream(validatedTempFile), COPY_BUF_SIZE).use { input ->
                FileOutputStream(partFile).use { fos ->
                    val buf = ByteArray(COPY_BUF_SIZE)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        fos.write(buf, 0, n)
                    }
                    fos.flush()
                    try { fos.fd.sync() } catch (_: Exception) {}
                }
            }
            atomicRename(partFile, targetFile)
            committed = true
            return targetName to targetFile
        } finally {
            if (!committed) {
                try { partFile.delete() } catch (_: Exception) {}
            }
        }
    }

    private fun defaultRename(src: File, dst: File) {
        if (dst.exists()) dst.delete()
        if (!src.renameTo(dst)) {
            throw IOException("Failed to rename ${src.name} to ${dst.name}")
        }
    }

    private fun bytesToHex(bytes: ByteArray): String {
        val digits = "0123456789abcdef"
        val out = CharArray(bytes.size * 2)
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            out[i * 2] = digits[v ushr 4]
            out[i * 2 + 1] = digits[v and 0x0F]
        }
        return String(out)
    }
}

/**
 * 「火漆信封」单册协作包（`.withyou-album`）与离线时光胶囊信（`.withyou-capsule`）原生通道控制器。
 *
 * 通道：`couple_photo_prototype/envelope`
 * - `exportSingleAlbum`
 * - `exportTimeCapsule`
 * - `inspectEnvelope`
 * - `unlockEnvelope`
 * - `commitEnvelopeImport`
 * - `cancelEnvelopeSession`
 * - `consumePendingEnvelopeUri`
 */
class WaxEnvelopeController(
    private val activity: Activity,
    private val storageGate: StorageMaintenanceGate,
    private val vaultController: VaultSecurityController,
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/envelope"
        const val REQUEST_SAVE_ENVELOPE_SAF = 7621
        const val REQUEST_OPEN_ENVELOPE_SAF = 7622

        private const val ENVELOPES_CACHE_DIR = "shared_envelopes"
        private const val SESSIONS_CACHE_DIR = "envelope_sessions"
        private const val PRIVATE_WORK_DIR = "envelope_work"
        private const val EXPIRE_CACHE_MS = 24L * 60L * 60L * 1000L
        private const val SPACE_SAFETY_MARGIN_BYTES = 32L * 1024L * 1024L
        private const val SHARE_COPY_TRIGGER_EDGE = 4096
        private const val SHARE_COPY_TARGET_EDGE = 3840
        private const val SHARE_COPY_MAX_DECODE_PIXELS = 24_000_000L
        private const val SHARE_COPY_JPEG_QUALITY = 92
        private const val COPY_BUF_SIZE = 32 * 1024
        private const val MAX_MANIFEST_JSON_BYTES = 4L * 1024L * 1024L
        private const val MAX_PAYLOAD_JSON_BYTES = 16L * 1024L * 1024L
        private const val SAF_RESUME_RECLAIM_DELAY_MS = 1200L
        private const val MULTI_WINDOW_RECLAIM_GRACE_MS = 2500L

        private val ALLOWED_AUDIO_EXTS = setOf("mp3", "m4a", "ogg", "aac", "flac", "wav", "opus", "audio")

        private val PRESERVED_EXIF_TAGS = listOf(
            ExifInterface.TAG_DATETIME_ORIGINAL,
            ExifInterface.TAG_DATETIME_DIGITIZED,
            ExifInterface.TAG_DATETIME,
            ExifInterface.TAG_OFFSET_TIME_ORIGINAL,
            ExifInterface.TAG_OFFSET_TIME,
            ExifInterface.TAG_MAKE,
            ExifInterface.TAG_MODEL,
            ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM,
            ExifInterface.TAG_FOCAL_LENGTH,
            ExifInterface.TAG_F_NUMBER,
            ExifInterface.TAG_EXPOSURE_TIME,
            ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY,
            ExifInterface.TAG_GPS_LATITUDE,
            ExifInterface.TAG_GPS_LATITUDE_REF,
            ExifInterface.TAG_GPS_LONGITUDE,
            ExifInterface.TAG_GPS_LONGITUDE_REF,
        )

        private val worker = Executors.newSingleThreadExecutor()
        private val mainHandler = Handler(Looper.getMainLooper())
        private val activeWorkDirNames = ConcurrentHashMap.newKeySet<String>()
        private val activeExportFileNames = ConcurrentHashMap.newKeySet<String>()

        private fun monotonicNowMs(): Long = WaxPassphraseThrottleStore.readMonotonicNowMs()
    }

    private class NonClosingOutputStream(delegate: OutputStream) : FilterOutputStream(delegate) {
        override fun write(b: ByteArray, off: Int, len: Int) {
            out.write(b, off, len)
        }

        override fun close() {
            out.flush()
        }
    }

    private class ExtractionBudget(private val maxBytes: Long) {
        private var consumed: Long = 0L

        fun consume(delta: Long) {
            if (delta <= 0L) return
            if (delta > maxBytes - consumed) {
                throw WaxEnvelopeCrypto.EnvelopeException(
                    WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                    "Envelope extraction exceeds total size limit",
                )
            }
            consumed += delta
        }
    }

    private data class PendingSafExport(
        val tempFile: File,
        val summaryPayload: Map<String, Any?>,
        val result: MethodChannel.Result,
        val token: String = UUID.randomUUID().toString(),
        val launchedAtMonoMs: Long = monotonicNowMs(),
    )

    private data class PendingOpenSaf(
        val result: MethodChannel.Result,
        val token: String = UUID.randomUUID().toString(),
        val launchedAtMonoMs: Long = monotonicNowMs(),
    )

    private data class EnvelopeSession(
        val sessionId: String,
        val sessionDir: File,
        val sourceFile: File,
        val encrypted: Boolean,
        @Volatile var decryptedZipFile: File?,
        @Volatile var headerInfo: WaxEnvelopeCrypto.EnvelopeHeaderInfo?,
        @Volatile var manifestJson: JSONObject?,
        val throttleFingerprint: String? = null,
        val createdAtMs: Long = System.currentTimeMillis(),
    )

    private val appContext = activity.applicationContext
    private val sessions = ConcurrentHashMap<String, EnvelopeSession>()

    @Volatile
    private var pendingEnvelopeUri: String? = null
    @Volatile
    private var pendingSafExport: PendingSafExport? = null
    @Volatile
    private var pendingOpenSaf: PendingOpenSaf? = null
    @Volatile
    private var disposed = false
    private var pendingResumeCheck: Runnable? = null

    fun onHostPaused() {
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        pendingResumeCheck = null
    }

    fun onHostResumed() = scheduleSafResumeRecoveryIfEligible()

    fun onHostWindowFocusGained() = scheduleSafResumeRecoveryIfEligible()

    /** 切后台时立即清理已解密明文 ZIP 与非活跃私密工作区临时文件，杜绝明文滞留。 */
    fun onAppBackgrounded() {
        worker.execute {
            for (session in sessions.values) {
                val dec = session.decryptedZipFile
                if (dec != null && dec !== session.sourceFile && dec.isFile) {
                    try { VaultCryptoEngine.secureDeletePlainFile(dec) } catch (_: Exception) {
                        try { dec.delete() } catch (_: Exception) {}
                    }
                    session.decryptedZipFile = null
                }
            }
            val workRoot = privateWorkDir()
            workRoot.listFiles()?.forEach { dir ->
                if (!activeWorkDirNames.contains(dir.name)) {
                    secureWipeDirectoryBestEffort(dir)
                }
            }
        }
    }

    private fun isHostEligibleForSafReclaim(launchedAtMonoMs: Long): Boolean {
        if (!activity.hasWindowFocus()) return false
        val inMultiWindow = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && activity.isInMultiWindowMode
        if (!inMultiWindow) return true
        return launchedAtMonoMs > 0L && (monotonicNowMs() - launchedAtMonoMs) >= MULTI_WINDOW_RECLAIM_GRACE_MS
    }

    private fun scheduleSafResumeRecoveryIfEligible() {
        val exportPending = pendingSafExport
        val openPending = pendingOpenSaf
        if ((exportPending == null && openPending == null) || !activity.hasWindowFocus()) return
        val expectedExportToken = exportPending?.token
        val expectedOpenToken = openPending?.token
        pendingResumeCheck?.let { mainHandler.removeCallbacks(it) }
        val inMultiWindow = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && activity.isInMultiWindowMode
        val delayMs = if (inMultiWindow) MULTI_WINDOW_RECLAIM_GRACE_MS else SAF_RESUME_RECLAIM_DELAY_MS
        val check = Runnable {
            pendingResumeCheck = null
            if (disposed) return@Runnable
            if (expectedExportToken != null) {
                val cur = pendingSafExport
                if (cur != null && cur.token == expectedExportToken && isHostEligibleForSafReclaim(cur.launchedAtMonoMs)) {
                    pendingSafExport = null
                    val fileToDelete = cur.tempFile
                    worker.execute {
                        activeExportFileNames.remove(fileToDelete.name)
                        try { fileToDelete.delete() } catch (_: Exception) {}
                    }
                    ErrorClassifier.DiagnosticRing.record("wax_envelope", "saf_export_reclaim", ErrorClassifier.CODE_CANCELLED)
                    try { cur.result.success(mapOf("status" to "cancelled")) } catch (_: Exception) {}
                }
            }
            if (expectedOpenToken != null) {
                val cur = pendingOpenSaf
                if (cur != null && cur.token == expectedOpenToken && isHostEligibleForSafReclaim(cur.launchedAtMonoMs)) {
                    pendingOpenSaf = null
                    ErrorClassifier.DiagnosticRing.record("wax_envelope", "saf_open_reclaim", ErrorClassifier.CODE_CANCELLED)
                    try { cur.result.success(mapOf("status" to "cancelled")) } catch (_: Exception) {}
                }
            }
        }
        pendingResumeCheck = check
        mainHandler.postDelayed(check, delayMs)
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            result.success(mapOf("status" to "cancelled"))
            return
        }
        when (call.method) {
            "exportSingleAlbum" -> handleExportSingleAlbum(call, result)
            "exportTimeCapsule" -> handleExportTimeCapsule(call, result)
            "inspectEnvelope" -> {
                val uri = call.argument<String>("uri")?.trim()?.takeIf { it.isNotEmpty() }
                handleInspectEnvelope(uri, result)
            }
            "unlockEnvelope" -> {
                val sessionId = call.argument<String>("sessionId")?.trim().orEmpty()
                val passphrase = call.argument<String>("passphrase") ?: ""
                handleUnlockEnvelope(sessionId, passphrase, result)
            }
            "commitEnvelopeImport" -> {
                val sessionId = call.argument<String>("sessionId")?.trim().orEmpty()
                val existingSha256List = call.argument<List<*>>("existingSha256List")
                    ?.mapNotNull { it?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }
                    ?: emptyList()
                val importToVault = call.argument<Boolean>("importToVault") ?: false
                handleCommitEnvelopeImport(sessionId, existingSha256List, importToVault, result)
            }
            "cancelEnvelopeSession" -> {
                val sessionId = call.argument<String>("sessionId")?.trim().orEmpty()
                destroySession(sessionId)
                result.success(mapOf("ok" to true))
            }
            "consumePendingEnvelopeUri" -> {
                val consumed = pendingEnvelopeUri
                pendingEnvelopeUri = null
                result.success(mapOf("uri" to consumed))
            }
            else -> result.notImplemented()
        }
    }

    /** 捕获外部文件管理器/微信点击 `.withyou-album` 或 `.withyou-capsule` 的 `ACTION_VIEW` URI（严禁 substring 绕过）。 */
    fun captureEnvelopeIntent(intent: Intent?) {
        if (intent == null) return
        if (intent.action != Intent.ACTION_VIEW) return
        val dataUri = intent.data ?: return
        val uriText = dataUri.toString().trim()
        if (uriText.isEmpty() || uriText.indexOf('\u0000') >= 0) return
        val scheme = dataUri.scheme?.lowercase(Locale.US) ?: ""
        if (scheme != "content" && scheme != "file") return
        val ownAuthority = "${appContext.packageName}.fileprovider"
        if (scheme == "content" && dataUri.authority.equals(ownAuthority, ignoreCase = true)) {
            return
        }
        val rawPath = dataUri.path.orEmpty()
        if (rawPath.contains("..") || rawPath.contains('\\') || rawPath.indexOf('\u0000') >= 0) {
            return
        }
        val pathLeaf = rawPath.substringAfterLast('/')
        val lastSeg = dataUri.lastPathSegment?.substringAfterLast('/') ?: ""
        val displayName = if (scheme == "content") queryContentDisplayName(dataUri) else null
        val pathMatches = WaxEnvelopeCrypto.isEnvelopeFileName(pathLeaf) ||
            WaxEnvelopeCrypto.isEnvelopeFileName(lastSeg) ||
            WaxEnvelopeCrypto.isEnvelopeFileName(displayName)
        if (!pathMatches) return
        pendingEnvelopeUri = uriText
        intent.data = null
    }

    private fun queryContentDisplayName(uri: Uri): String? = try {
        appContext.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0)?.trim() else null
        }
    } catch (_: Exception) {
        null
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == REQUEST_SAVE_ENVELOPE_SAF) {
            onHostPaused()
            val pending = pendingSafExport ?: return true
            pendingSafExport = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                worker.execute {
                    activeExportFileNames.remove(pending.tempFile.name)
                    try { pending.tempFile.delete() } catch (_: Exception) {}
                }
                if (!disposed) {
                    try { pending.result.success(mapOf("status" to "cancelled")) } catch (_: Exception) {}
                }
                return true
            }
            val targetUri = data.data!!
            worker.execute {
                var writeCompleted = false
                val payload = try {
                    activity.contentResolver.openOutputStream(targetUri, "w")?.use { out ->
                        BufferedInputStream(FileInputStream(pending.tempFile), COPY_BUF_SIZE).use { input ->
                            val buf = ByteArray(COPY_BUF_SIZE)
                            while (true) {
                                val n = input.read(buf)
                                if (n <= 0) break
                                out.write(buf, 0, n)
                            }
                            out.flush()
                        }
                    } ?: throw IOException("Could not open destination SAF stream")
                    writeCompleted = true
                    pending.summaryPayload.toMutableMap().apply {
                        put("status", "ok")
                        put("filePath", targetUri.toString())
                    }
                } catch (error: Throwable) {
                    if (!writeCompleted) {
                        try { DocumentsContract.deleteDocument(activity.contentResolver, targetUri) } catch (_: Throwable) {}
                    }
                    val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("wax_envelope", "save_saf", code)
                    mapOf("status" to "failure", "errorCode" to code)
                } finally {
                    activeExportFileNames.remove(pending.tempFile.name)
                    try { pending.tempFile.delete() } catch (_: Exception) {}
                }
                postResult(pending.result, payload)
            }
            return true
        }
        if (requestCode == REQUEST_OPEN_ENVELOPE_SAF) {
            onHostPaused()
            val pending = pendingOpenSaf ?: return true
            pendingOpenSaf = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                if (!disposed) {
                    try { pending.result.success(mapOf("status" to "cancelled")) } catch (_: Exception) {}
                }
                return true
            }
            val selectedUri = data.data!!.toString()
            inspectUriOnWorker(selectedUri, pending.result)
            return true
        }
        return false
    }

    fun purgeExpiredCaches() {
        worker.execute {
            val now = System.currentTimeMillis()
            val envDir = envelopesCacheDir()
            envDir.listFiles()?.forEach { f ->
                if (!activeExportFileNames.contains(f.name) && now - f.lastModified() > EXPIRE_CACHE_MS) {
                    try { f.deleteRecursively() } catch (_: Exception) {}
                }
            }
            val workDir = privateWorkDir()
            workDir.listFiles()?.forEach { d ->
                if (!activeWorkDirNames.contains(d.name) && now - d.lastModified() > EXPIRE_CACHE_MS) {
                    secureWipeDirectoryBestEffort(d)
                }
            }
            val sessDir = sessionsCacheDir()
            sessDir.listFiles()?.forEach { d ->
                if (d.isDirectory && !sessions.containsKey(d.name) && now - d.lastModified() > EXPIRE_CACHE_MS) {
                    secureWipeDirectoryBestEffort(d)
                }
            }
        }
    }

    fun dispose() {
        disposed = true
        onHostPaused()
        pendingSafExport?.let { pending ->
            worker.execute {
                activeExportFileNames.remove(pending.tempFile.name)
                try { pending.tempFile.delete() } catch (_: Exception) {}
            }
            try { pending.result.success(mapOf("status" to "cancelled")) } catch (_: Exception) {}
        }
        pendingSafExport = null
        pendingOpenSaf?.let { pending ->
            try { pending.result.success(mapOf("status" to "cancelled")) } catch (_: Exception) {}
        }
        pendingOpenSaf = null
        for (id in sessions.keys.toList()) {
            destroySession(id)
        }
    }

    private fun envelopesCacheDir(): File = File(appContext.cacheDir, ENVELOPES_CACHE_DIR).apply { mkdirs() }
    private fun sessionsCacheDir(): File = File(appContext.cacheDir, SESSIONS_CACHE_DIR).apply { mkdirs() }
    private fun privateWorkDir(): File = File(appContext.cacheDir, PRIVATE_WORK_DIR).apply { mkdirs() }
    private fun userPhotosDir(): File = File(appContext.filesDir, "user_photos").apply { mkdirs() }
    private fun userAudioDir(): File = File(appContext.filesDir, "user_audio").apply { mkdirs() }
    private fun userVoiceDir(): File = File(appContext.filesDir, VoiceNoteSupport.USER_VOICE_DIR_NAME).apply { mkdirs() }

    private fun handleExportSingleAlbum(call: MethodCall, result: MethodChannel.Result) {
        if (storageGate.isExclusiveActive) {
            result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_RESTORE_IN_PROGRESS))
            return
        }
        val albumPayloadJson = call.argument<String>("albumPayloadJson")?.trim().orEmpty()
        val whispersJson = call.argument<String>("whispersJson")?.trim().orEmpty()
        val photoPaths = call.argument<List<*>>("photoPaths")
            ?.mapNotNull { it?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }
            ?: emptyList()
        val motionPaths = call.argument<List<*>>("motionPaths")
            ?.mapNotNull { it?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }
            ?: emptyList()
        val audioPath = call.argument<String>("audioPath")?.trim()?.takeIf { it.isNotEmpty() }
        val explicitVoiceNames = LinkedHashSet<String>().apply {
            call.argument<List<*>>("voiceFileNames")
                ?.mapNotNull { it?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }
                ?.forEach(::add)
            call.argument<List<*>>("voicePaths")
                ?.mapNotNull { it?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }
                ?.forEach(::add)
        }
        val greeting = call.argument<String>("greeting")?.trim().orEmpty()
        val senderLabel = call.argument<String>("senderLabel")?.trim().orEmpty()
        val themeId = call.argument<String>("themeId")?.trim().orEmpty().ifEmpty { "warm_paper" }
        val passphrase = call.argument<String>("passphrase")?.trim().orEmpty()
        val compressCopyForShare = call.argument<Boolean>("compressCopyForShare") ?: false
        val deliveryMode = call.argument<String>("deliveryMode")?.trim()?.lowercase() ?: "share"

        if (albumPayloadJson.isEmpty()) {
            result.success(mapOf("status" to "failure", "errorCode" to WaxEnvelopeCrypto.ERR_INVALID_ARGUMENT))
            return
        }

        worker.execute {
            val outcome = try {
                exportAlbumOnWorker(
                    albumPayloadJson = albumPayloadJson,
                    whispersJson = whispersJson,
                    photoPaths = photoPaths,
                    motionPaths = motionPaths,
                    audioPath = audioPath,
                    voiceFileNames = explicitVoiceNames.toList(),
                    greeting = greeting,
                    senderLabel = senderLabel,
                    themeId = themeId,
                    passphrase = passphrase,
                    compressCopyForShare = compressCopyForShare,
                    deliveryMode = deliveryMode,
                )
            } catch (error: Throwable) {
                val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                ErrorClassifier.DiagnosticRing.record("wax_envelope", "export_album", code)
                ExportOutcome(
                    payload = mapOf("status" to "failure", "errorCode" to code),
                    outputFile = null,
                    suggestedFileName = null,
                )
            }
            deliverExportOutcome(outcome, deliveryMode, result)
        }
    }

    private fun handleExportTimeCapsule(call: MethodCall, result: MethodChannel.Result) {
        if (storageGate.isExclusiveActive) {
            result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_RESTORE_IN_PROGRESS))
            return
        }
        val capsulePayloadJson = call.argument<String>("capsulePayloadJson")?.trim().orEmpty()
        val photoPaths = call.argument<List<*>>("photoPaths")
            ?.mapNotNull { it?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }
            ?: emptyList()
        val explicitVoiceNames = LinkedHashSet<String>().apply {
            VoiceNoteSupport.extractValidVoiceFileName(call.argument<String>("voiceFileName"))?.let(::add)
            call.argument<List<*>>("voiceFileNames")
                ?.mapNotNull { VoiceNoteSupport.extractValidVoiceFileName(it?.toString()) }
                ?.forEach(::add)
            call.argument<List<*>>("voicePaths")
                ?.mapNotNull { VoiceNoteSupport.extractValidVoiceFileName(it?.toString()) }
                ?.forEach(::add)
        }
        val greeting = call.argument<String>("greeting")?.trim().orEmpty()
        val senderLabel = call.argument<String>("senderLabel")?.trim().orEmpty()
        val themeId = call.argument<String>("themeId")?.trim().orEmpty().ifEmpty { "warm_paper" }
        val unlockAtMs = call.argument<Number>("unlockAtMs")?.toLong() ?: 0L
        val sealStyle = call.argument<String>("sealStyle")?.trim().orEmpty().ifEmpty { "amber_hearts" }
        val passphrase = call.argument<String>("passphrase")?.trim().orEmpty()
        val deliveryMode = call.argument<String>("deliveryMode")?.trim()?.lowercase() ?: "share"

        if (capsulePayloadJson.isEmpty()) {
            result.success(mapOf("status" to "failure", "errorCode" to WaxEnvelopeCrypto.ERR_INVALID_ARGUMENT))
            return
        }

        worker.execute {
            val outcome = try {
                exportCapsuleOnWorker(
                    capsulePayloadJson = capsulePayloadJson,
                    photoPaths = photoPaths,
                    voiceFileNames = explicitVoiceNames.toList(),
                    greeting = greeting,
                    senderLabel = senderLabel,
                    themeId = themeId,
                    unlockAtMs = unlockAtMs,
                    sealStyle = sealStyle,
                    passphrase = passphrase,
                )
            } catch (error: Throwable) {
                val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                ErrorClassifier.DiagnosticRing.record("wax_envelope", "export_capsule", code)
                ExportOutcome(
                    payload = mapOf("status" to "failure", "errorCode" to code),
                    outputFile = null,
                    suggestedFileName = null,
                )
            }
            deliverExportOutcome(outcome, deliveryMode, result)
        }
    }

    private data class ExportOutcome(
        val payload: Map<String, Any?>,
        val outputFile: File?,
        val suggestedFileName: String?,
    )

    private fun deliverExportOutcome(
        outcome: ExportOutcome,
        deliveryMode: String,
        result: MethodChannel.Result,
    ) {
        val outFile = outcome.outputFile
        if (outFile == null || outcome.payload["status"] != "ok") {
            outFile?.delete()
            postResult(result, outcome.payload)
            return
        }

        mainHandler.post {
            if (disposed) {
                worker.execute {
                    activeExportFileNames.remove(outFile.name)
                    try { outFile.delete() } catch (_: Exception) {}
                }
                return@post
            }
            if (deliveryMode == "save_saf") {
                if (pendingSafExport != null) {
                    worker.execute {
                        activeExportFileNames.remove(outFile.name)
                        try { outFile.delete() } catch (_: Exception) {}
                    }
                    try { result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_BUSY)) } catch (_: Exception) {}
                    return@post
                }
                pendingSafExport = PendingSafExport(
                    tempFile = outFile,
                    summaryPayload = outcome.payload,
                    result = result,
                )
                try {
                    val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "application/octet-stream"
                        putExtra(Intent.EXTRA_TITLE, outcome.suggestedFileName ?: outFile.name)
                    }
                    @Suppress("DEPRECATION")
                    activity.startActivityForResult(intent, REQUEST_SAVE_ENVELOPE_SAF)
                } catch (error: Throwable) {
                    pendingSafExport = null
                    worker.execute {
                        activeExportFileNames.remove(outFile.name)
                        try { outFile.delete() } catch (_: Exception) {}
                    }
                    try {
                        result.success(
                            mapOf(
                                "status" to "failure",
                                "errorCode" to ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
                            ),
                        )
                    } catch (_: Exception) {}
                }
            } else {
                // deliveryMode == "share"
                try {
                    val uri = FileProvider.getUriForFile(
                        activity,
                        "${activity.packageName}.fileprovider",
                        outFile,
                    )
                    val shareIntent = Intent(Intent.ACTION_SEND).apply {
                        type = "application/octet-stream"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        putExtra(Intent.EXTRA_SUBJECT, outcome.suggestedFileName ?: outFile.name)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    val chooser = Intent.createChooser(shareIntent, "寄出火漆信封").apply {
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    activity.startActivity(chooser)
                    activeExportFileNames.remove(outFile.name)
                    try { result.success(outcome.payload) } catch (_: Exception) {}
                } catch (error: Throwable) {
                    worker.execute {
                        activeExportFileNames.remove(outFile.name)
                        try { outFile.delete() } catch (_: Exception) {}
                    }
                    try {
                        result.success(
                            mapOf(
                                "status" to "failure",
                                "errorCode" to ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
                            ),
                        )
                    } catch (_: Exception) {}
                }
            }
        }
    }

    private data class PlannedMediaSource(
        val rawPath: String,
        val file: File,
        val isVault: Boolean,
        val sizeBytes: Long,
    )

    private data class PlannedVoiceSource(
        val publicVoiceName: String,
        val file: File,
        val isVault: Boolean,
        val sizeBytes: Long,
    )

    private fun exportAlbumOnWorker(
        albumPayloadJson: String,
        whispersJson: String,
        photoPaths: List<String>,
        motionPaths: List<String>,
        audioPath: String?,
        voiceFileNames: List<String>,
        greeting: String,
        senderLabel: String,
        themeId: String,
        passphrase: String,
        compressCopyForShare: Boolean,
        deliveryMode: String,
    ): ExportOutcome {
        val envDir = envelopesCacheDir()
        val workRoot = privateWorkDir()
        if (envDir.usableSpace < SPACE_SAFETY_MARGIN_BYTES || workRoot.usableSpace < SPACE_SAFETY_MARGIN_BYTES) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_DISK_FULL, "Insufficient cache space")
        }

        val albumJsonObj = try { JSONObject(albumPayloadJson) } catch (_: Exception) { JSONObject() }
        val whispersJsonObj = if (whispersJson.isNotEmpty()) {
            try { JSONObject(whispersJson) } catch (_: Exception) { null }
        } else {
            null
        }
        val voiceToPhotoIdMap = collectVoiceToPhotoIdMapping(albumJsonObj, whispersJsonObj)
        val declaredVoiceRaw = LinkedHashSet<String>().apply {
            voiceFileNames.forEach(::add)
            addAll(VoiceNoteSupport.collectVoiceFileNamesFromJson(albumJsonObj))
            addAll(VoiceNoteSupport.collectVoiceFileNamesFromJson(whispersJsonObj))
            addAll(voiceToPhotoIdMap.keys)
        }
        val albumTitle = albumJsonObj.optString("title", "").trim().ifEmpty { "与你同框相册" }
        val whisperCount = WaxEnvelopeCrypto.countWhispersInSnapshotJson(whispersJson)

        val workTempDir = File(workRoot, "build_${UUID.randomUUID()}").apply { mkdirs() }
        activeWorkDirNames.add(workTempDir.name)
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val finalFile = File(envDir, "withyou_album_${stamp}_${UUID.randomUUID().toString().take(6)}.withyou-album")
        val partFile = File(envDir, "${finalFile.name}.part")
        activeExportFileNames.add(finalFile.name)
        activeExportFileNames.add(partFile.name)
        var vaultSession: Triple<ByteArray, VaultMode, Long>? = null
        var committed = false

        fun ensureVaultSession(): Triple<ByteArray, VaultMode, Long> {
            val existing = vaultSession
            if (existing != null) {
                assertVaultSessionUnchanged(existing)
                return existing
            }
            val acquired = vaultController.copyUnlockedSessionWithEpochOrNull()
                ?: throw WaxEnvelopeCrypto.EnvelopeException(
                    WaxEnvelopeCrypto.ERR_VAULT_LOCKED,
                    "Vault must be unlocked to seal vault album",
                )
            vaultSession = acquired
            assertVaultSessionUnchanged(acquired)
            return acquired
        }

        try {
            // 阶段 1：短持锁规划全部可打包源并校验暗室强制加密红线（全程绝不写明文 plain.zip）
            val plannedPhotos = mutableListOf<PlannedMediaSource>()
            val plannedMotions = mutableListOf<PlannedMediaSource>()
            var plannedAudio: PlannedMediaSource? = null
            val plannedVoices = mutableListOf<PlannedVoiceSource>()
            var containsVaultMedia = false

            val publicVoiceDir = userVoiceDir()
            storageGate.withSharedAccess {
                for (rawPath in photoPaths.distinct()) {
                    val pub = resolvePublicUserFile(rawPath)
                    if (pub != null) {
                        plannedPhotos.add(PlannedMediaSource(rawPath, pub, isVault = false, sizeBytes = pub.length()))
                    } else if (looksLikeVaultPath(rawPath)) {
                        containsVaultMedia = true
                        if (passphrase.isEmpty()) {
                            throw WaxEnvelopeCrypto.EnvelopeException(
                                WaxEnvelopeCrypto.ERR_WRONG_PASSPHRASE,
                                "Passphrase is required when exporting vault media",
                            )
                        }
                        val session = ensureVaultSession()
                        val wyvm = resolveVaultMediaFileForSession(rawPath, session.second) ?: continue
                        plannedPhotos.add(PlannedMediaSource(rawPath, wyvm, isVault = true, sizeBytes = wyvm.length()))
                    }
                }
                for (rawPath in motionPaths.distinct()) {
                    val pub = resolvePublicUserFile(rawPath)
                    if (pub != null) {
                        plannedMotions.add(PlannedMediaSource(rawPath, pub, isVault = false, sizeBytes = pub.length()))
                    } else if (looksLikeVaultPath(rawPath)) {
                        containsVaultMedia = true
                        if (passphrase.isEmpty()) {
                            throw WaxEnvelopeCrypto.EnvelopeException(
                                WaxEnvelopeCrypto.ERR_WRONG_PASSPHRASE,
                                "Passphrase is required when exporting vault media",
                            )
                        }
                        val session = ensureVaultSession()
                        val wyvm = resolveVaultMediaFileForSession(rawPath, session.second) ?: continue
                        plannedMotions.add(PlannedMediaSource(rawPath, wyvm, isVault = true, sizeBytes = wyvm.length()))
                    }
                }
                if (audioPath != null) {
                    val pubAudio = resolvePublicUserFile(audioPath)
                    if (pubAudio != null) {
                        plannedAudio = PlannedMediaSource(audioPath, pubAudio, isVault = false, sizeBytes = pubAudio.length())
                    } else if (looksLikeVaultPath(audioPath)) {
                        containsVaultMedia = true
                        if (passphrase.isEmpty()) {
                            throw WaxEnvelopeCrypto.EnvelopeException(
                                WaxEnvelopeCrypto.ERR_WRONG_PASSPHRASE,
                                "Passphrase is required when exporting vault media",
                            )
                        }
                        val session = ensureVaultSession()
                        val wyvm = resolveVaultMediaFileForSession(audioPath, session.second)
                        if (wyvm != null) {
                            plannedAudio = PlannedMediaSource(audioPath, wyvm, isVault = true, sizeBytes = wyvm.length())
                        }
                    }
                }

                val seenPublicVoiceNames = LinkedHashSet<String>()
                for (rawVoice in declaredVoiceRaw) {
                    val pubVoice = WaxEnvelopeVoiceCodec.resolvePackablePublicVoiceFile(publicVoiceDir, rawVoice)
                    if (pubVoice != null) {
                        if (seenPublicVoiceNames.add(pubVoice.first)) {
                            plannedVoices.add(
                                PlannedVoiceSource(
                                    publicVoiceName = pubVoice.first,
                                    file = pubVoice.second,
                                    isVault = false,
                                    sizeBytes = pubVoice.second.length(),
                                ),
                            )
                        }
                        continue
                    }
                    // 尝试解析暗室留声密文（支持公开名关联 photoId -> vv_<photoId>.voice.wyvm，或直接 .voice.wyvm）
                    val targetPublicName = resolveTargetPublicVoiceName(rawVoice)
                    val vaultMode = vaultSession?.second ?: vaultController.copyUnlockedSessionWithEpochOrNull()?.also {
                        vaultSession = it
                    }?.second
                    val candidateWyvm = if (vaultMode != null) {
                        resolveVaultVoiceCandidate(
                            rawVoice = rawVoice,
                            publicVoiceName = targetPublicName,
                            associatedPhotoIds = voiceToPhotoIdMap[targetPublicName].orEmpty(),
                            mode = vaultMode,
                        )
                    } else {
                        null
                    }
                    if (candidateWyvm != null) {
                        containsVaultMedia = true
                        if (passphrase.isEmpty()) {
                            throw WaxEnvelopeCrypto.EnvelopeException(
                                WaxEnvelopeCrypto.ERR_WRONG_PASSPHRASE,
                                "Passphrase is required when exporting vault voice",
                            )
                        }
                        ensureVaultSession()
                        if (seenPublicVoiceNames.add(targetPublicName)) {
                            plannedVoices.add(
                                PlannedVoiceSource(
                                    publicVoiceName = targetPublicName,
                                    file = candidateWyvm,
                                    isVault = true,
                                    sizeBytes = candidateWyvm.length(),
                                ),
                            )
                        }
                    }
                }
            }

            if (containsVaultMedia && passphrase.isEmpty()) {
                throw WaxEnvelopeCrypto.EnvelopeException(
                    WaxEnvelopeCrypto.ERR_WRONG_PASSPHRASE,
                    "Passphrase is required when exporting vault media",
                )
            }

            val encrypted = passphrase.isNotEmpty()
            var estimatedPlainBytes = albumPayloadJson.toByteArray(StandardCharsets.UTF_8).size.toLong() +
                whispersJson.toByteArray(StandardCharsets.UTF_8).size.toLong()
            plannedPhotos.forEach { estimatedPlainBytes += it.sizeBytes }
            plannedMotions.forEach { estimatedPlainBytes += it.sizeBytes }
            plannedAudio?.let { estimatedPlainBytes += it.sizeBytes }
            plannedVoices.forEach { estimatedPlainBytes += it.sizeBytes }

            if (envDir.usableSpace < estimatedPlainBytes + SPACE_SAFETY_MARGIN_BYTES) {
                throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_DISK_FULL, "Insufficient cache space for envelope")
            }

            val createdAtMs = System.currentTimeMillis()
            val coverMeta = WaxEnvelopeCrypto.sanitizeCoverMeta(
                JSONObject().apply {
                    put("packageType", WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM)
                    put("greeting", greeting)
                    put("senderLabel", senderLabel)
                    put("themeId", themeId)
                    put("albumTitle", albumTitle)
                    put("photoCount", plannedPhotos.size)
                    put("motionCount", plannedMotions.size)
                    put("whisperCount", whisperCount)
                    put("hasBgm", plannedAudio != null)
                    put("estimatedBytes", estimatedPlainBytes)
                    put("createdAtMs", createdAtMs)
                },
            )

            val manifestPhotos = JSONArray()
            val manifestMotions = JSONArray()
            val manifestVoices = JSONArray()
            var manifestAudio: JSONObject? = null
            var exportedPhotoCount = 0
            var exportedMotionCount = 0
            var exportedVoiceCount = 0

            // 阶段 2：零明文直套加密流写出（单文件极短持 storageGate 拷贝/硬链接，压缩与加密全在锁外）
            FileOutputStream(partFile).use { fos ->
                val encOut: OutputStream? = if (encrypted) {
                    WaxEnvelopeCrypto.openEncryptingOutputStream(
                        delegate = NonClosingOutputStream(fos),
                        packageType = WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM,
                        coverMeta = coverMeta,
                        passphrase = passphrase,
                    )
                } else {
                    null
                }
                val zipUnderlying: OutputStream = encOut ?: fos
                val zos = ZipOutputStream(BufferedOutputStream(NonClosingOutputStream(zipUnderlying), COPY_BUF_SIZE))
                try {
                    zos.setLevel(Deflater.NO_COMPRESSION)

                    // 1. 写入照片（统一强制 .photo 扩展名，彻底杜绝 .jpg/.tmp 污染）
                    for ((idx, src) in plannedPhotos.withIndex()) {
                        val prepared = prepareExportMediaForPacking(
                            src = src,
                            workTempDir = workTempDir,
                            vaultSessionProvider = ::ensureVaultSession,
                        ) ?: continue
                        var fileToPack = prepared.file
                        var tempCompressed: File? = null
                        try {
                            if (compressCopyForShare && !prepared.isMotionOrAnimated) {
                                tempCompressed = maybeCreateCompressedShareCopy(prepared.file, workTempDir, idx)
                                if (tempCompressed != null) {
                                    fileToPack = tempCompressed
                                }
                            }
                            if (src.isVault) {
                                ensureVaultSession()
                            }
                            val fileName = "p_${idx.toString().padStart(4, '0')}.photo"
                            val entryName = "media/$fileName"
                            val sha256 = writeFileToZipAndHash(zos, entryName, fileToPack)
                            manifestPhotos.put(
                                JSONObject().apply {
                                    put("entryName", entryName)
                                    put("fileName", fileName)
                                    put("originalPath", src.rawPath)
                                    put("sha256", sha256)
                                    put("sizeBytes", fileToPack.length())
                                },
                            )
                            exportedPhotoCount++
                        } finally {
                            if (tempCompressed != null) {
                                if (src.isVault) {
                                    VaultCryptoEngine.secureDeletePlainFile(tempCompressed)
                                } else {
                                    try { tempCompressed.delete() } catch (_: Exception) {}
                                }
                            }
                            cleanupPreparedTemp(prepared, secureWipe = src.isVault)
                        }
                    }

                    // 2. 写入实况伴生视频（统一强制 .motion.mp4 扩展名）
                    for ((idx, src) in plannedMotions.withIndex()) {
                        val prepared = prepareExportMediaForPacking(
                            src = src,
                            workTempDir = workTempDir,
                            vaultSessionProvider = ::ensureVaultSession,
                        ) ?: continue
                        try {
                            if (src.isVault) {
                                ensureVaultSession()
                            }
                            val fileName = "m_${idx.toString().padStart(4, '0')}.motion.mp4"
                            val entryName = "motions/$fileName"
                            val sha256 = writeFileToZipAndHash(zos, entryName, prepared.file)
                            manifestMotions.put(
                                JSONObject().apply {
                                    put("entryName", entryName)
                                    put("fileName", fileName)
                                    put("originalPath", src.rawPath)
                                    put("sha256", sha256)
                                    put("sizeBytes", prepared.file.length())
                                },
                            )
                            exportedMotionCount++
                        } finally {
                            cleanupPreparedTemp(prepared, secureWipe = src.isVault)
                        }
                    }

                    // 3. 写入可选相册专属 BGM
                    val audioSrc = plannedAudio
                    if (audioSrc != null) {
                        val preparedAudio = prepareExportMediaForPacking(
                            src = audioSrc,
                            workTempDir = workTempDir,
                            vaultSessionProvider = ::ensureVaultSession,
                        )
                        if (preparedAudio != null) {
                            try {
                                if (audioSrc.isVault) {
                                    ensureVaultSession()
                                }
                                val ext = sanitizeAudioExt(
                                    if (audioSrc.isVault) "m4a" else audioSrc.file.extension,
                                    "m4a",
                                )
                                val fileName = "bgm.$ext"
                                val entryName = "audio/$fileName"
                                val sha256 = writeFileToZipAndHash(zos, entryName, preparedAudio.file)
                                manifestAudio = JSONObject().apply {
                                    put("entryName", entryName)
                                    put("fileName", fileName)
                                    put("originalPath", audioSrc.rawPath)
                                    put("sha256", sha256)
                                    put("sizeBytes", preparedAudio.file.length())
                                }
                            } finally {
                                cleanupPreparedTemp(preparedAudio, secureWipe = audioSrc.isVault)
                            }
                        }
                    }

                    // 3.5 写入公开及暗室留声语音（暗室语音在 envelope_work 瞬态解密打包后立即覆写擦除）
                    for (voiceSrc in plannedVoices) {
                        val tempVoice: File
                        val shouldSecureWipe: Boolean
                        if (voiceSrc.isVault) {
                            val session = ensureVaultSession()
                            tempVoice = File(workTempDir, "dec_voice_${UUID.randomUUID()}.m4a")
                            storageGate.withSharedAccess {
                                assertVaultSessionUnchanged(session)
                                VaultCryptoEngine.decryptWyvmToFile(voiceSrc.file, tempVoice, session.first)
                            }
                            shouldSecureWipe = true
                        } else {
                            tempVoice = stagePublicFileShortLocked(voiceSrc.file, workTempDir)
                            shouldSecureWipe = false
                        }
                        try {
                            if (!VoiceNoteSupport.isValidM4aFile(tempVoice)) continue
                            if (voiceSrc.isVault) ensureVaultSession()
                            val entryName = "${WaxEnvelopeVoiceCodec.VOICE_ENTRY_PREFIX}${voiceSrc.publicVoiceName}"
                            val sha256 = writeFileToZipAndHash(zos, entryName, tempVoice)
                            manifestVoices.put(
                                JSONObject().apply {
                                    put("entryName", entryName)
                                    put("fileName", voiceSrc.publicVoiceName)
                                    put("sha256", sha256)
                                    put("sizeBytes", tempVoice.length())
                                },
                            )
                            exportedVoiceCount++
                        } finally {
                            if (shouldSecureWipe) {
                                VaultCryptoEngine.secureDeletePlainFile(tempVoice)
                            } else {
                                try { tempVoice.delete() } catch (_: Exception) {}
                            }
                        }
                    }

                    // 4. 写入业务 JSON 与 manifest.json
                    zos.setLevel(Deflater.DEFAULT_COMPRESSION)
                    writeBytesToZip(zos, "album_payload.json", albumPayloadJson.toByteArray(StandardCharsets.UTF_8))
                    if (whispersJson.isNotEmpty()) {
                        writeBytesToZip(zos, "whispers.json", whispersJson.toByteArray(StandardCharsets.UTF_8))
                    }

                    val manifestCover = WaxEnvelopeCrypto.sanitizeCoverMeta(
                        JSONObject().apply {
                            put("packageType", WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM)
                            put("greeting", greeting)
                            put("senderLabel", senderLabel)
                            put("themeId", themeId)
                            put("albumTitle", albumTitle)
                            put("photoCount", exportedPhotoCount)
                            put("motionCount", exportedMotionCount)
                            put("whisperCount", whisperCount)
                            put("hasBgm", manifestAudio != null)
                            put("createdAtMs", createdAtMs)
                        },
                    )
                    val manifest = JSONObject().apply {
                        put("formatVersion", WaxEnvelopeCrypto.FORMAT_VERSION)
                        put("packageType", WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM)
                        put("albumTitle", albumTitle)
                        put("photoCount", exportedPhotoCount)
                        put("motionCount", exportedMotionCount)
                        put("whisperCount", whisperCount)
                        put("voiceCount", exportedVoiceCount)
                        put("hasBgm", manifestAudio != null)
                        put("coverMeta", manifestCover)
                        put("photos", manifestPhotos)
                        put("motions", manifestMotions)
                        if (manifestVoices.length() > 0) put("voices", manifestVoices)
                        if (manifestAudio != null) put("audio", manifestAudio)
                    }
                    writeBytesToZip(zos, "manifest.json", manifest.toString().toByteArray(StandardCharsets.UTF_8))

                    // 严守关流前刷盘顺序：zos.finish -> zos.flush -> encOut.close(不关fos) -> fos.flush -> fos.fd.sync
                    zos.finish()
                    zos.flush()
                    if (encOut != null) {
                        encOut.close()
                    }
                    fos.flush()
                    try { fos.fd.sync() } catch (_: Exception) {}
                } finally {
                    try { zos.close() } catch (_: Exception) {}
                    if (encOut != null) {
                        try { encOut.close() } catch (_: Exception) {}
                    }
                }
            }

            Os.rename(partFile.absolutePath, finalFile.absolutePath)
            committed = true
            val safeTitle = albumTitle.replace(Regex("[\\\\/:*?\"<>|\\s]+"), "_").take(28).ifEmpty { "withyou_album" }
            val suggestedName = "${safeTitle}.withyou-album"
            val summary = mapOf<String, Any?>(
                "status" to "ok",
                "photoCount" to exportedPhotoCount,
                "motionCount" to exportedMotionCount,
                "voiceCount" to exportedVoiceCount,
                "estimatedBytes" to finalFile.length(),
                "encrypted" to encrypted,
                "filePath" to finalFile.absolutePath,
            )
            return ExportOutcome(payload = summary, outputFile = finalFile, suggestedFileName = suggestedName)
        } finally {
            vaultSession?.first?.let { Arrays.fill(it, 0.toByte()) }
            activeWorkDirNames.remove(workTempDir.name)
            secureWipeDirectoryBestEffort(workTempDir)
            activeExportFileNames.remove(partFile.name)
            try { partFile.delete() } catch (_: Exception) {}
            if (!committed) {
                activeExportFileNames.remove(finalFile.name)
                try { finalFile.delete() } catch (_: Exception) {}
            }
        }
    }

    private fun exportCapsuleOnWorker(
        capsulePayloadJson: String,
        photoPaths: List<String>,
        voiceFileNames: List<String>,
        greeting: String,
        senderLabel: String,
        themeId: String,
        unlockAtMs: Long,
        sealStyle: String,
        passphrase: String,
    ): ExportOutcome {
        val envDir = envelopesCacheDir()
        val workRoot = privateWorkDir()
        if (envDir.usableSpace < SPACE_SAFETY_MARGIN_BYTES || workRoot.usableSpace < SPACE_SAFETY_MARGIN_BYTES) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_DISK_FULL, "Insufficient cache space")
        }

        val capsuleObj = try {
            JSONObject(capsulePayloadJson)
        } catch (_: Exception) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_INVALID_ARGUMENT, "Invalid capsulePayloadJson")
        }
        val payloadUnlockAtMs = capsuleObj.optLong("unlockAtMs", 0L)
        if (unlockAtMs > 0L && payloadUnlockAtMs > 0L && unlockAtMs != payloadUnlockAtMs) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_INVALID_ARGUMENT, "Mismatched capsule unlockAtMs")
        }
        val effectiveUnlockAtMs = if (unlockAtMs > 0L) unlockAtMs else payloadUnlockAtMs
        if (effectiveUnlockAtMs <= 0L) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_INVALID_ARGUMENT, "Invalid capsule unlockAtMs")
        }
        capsuleObj.put("unlockAtMs", effectiveUnlockAtMs)
        val normalizedCapsuleJson = capsuleObj.toString()

        val declaredVoiceNames = LinkedHashSet<String>().apply {
            voiceFileNames.mapNotNull(VoiceNoteSupport::extractValidVoiceFileName).forEach(::add)
            addAll(VoiceNoteSupport.collectVoiceFileNamesFromJson(capsuleObj))
        }
        val capsuleTitle = capsuleObj.optString("title", "").trim().ifEmpty { "时光胶囊信" }

        val workTempDir = File(workRoot, "build_cap_${UUID.randomUUID()}").apply { mkdirs() }
        activeWorkDirNames.add(workTempDir.name)
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val finalFile = File(envDir, "withyou_capsule_${stamp}_${UUID.randomUUID().toString().take(6)}.withyou-capsule")
        val partFile = File(envDir, "${finalFile.name}.part")
        activeExportFileNames.add(finalFile.name)
        activeExportFileNames.add(partFile.name)
        var committed = false

        try {
            val plannedPhotos = mutableListOf<PlannedMediaSource>()
            val plannedVoices = mutableListOf<PlannedVoiceSource>()
            val publicVoiceDir = userVoiceDir()

            storageGate.withSharedAccess {
                for (rawPath in photoPaths.distinct()) {
                    // 时光胶囊附图仅允许公开图库路径及已校验白名单的双人同步图缓存，严禁打包暗室密文
                    val isSyncBlobUri = rawPath.trim().startsWith("sync://blob/", ignoreCase = true)
                    if (!isSyncBlobUri &&
                        (!VisionLabelMapper.isAllowedVisionPath(rawPath) ||
                            VisionLabelMapper.isContentUri(rawPath) ||
                            VisionLabelMapper.isFlutterAssetPath(rawPath))
                    ) {
                        continue
                    }
                    val file = resolvePublicUserFile(rawPath) ?: continue
                    plannedPhotos.add(PlannedMediaSource(rawPath, file, isVault = false, sizeBytes = file.length()))
                }
                for (voiceName in declaredVoiceNames) {
                    val resolvedVoice = WaxEnvelopeVoiceCodec.resolvePackablePublicVoiceFile(publicVoiceDir, voiceName)
                        ?: continue
                    plannedVoices.add(
                        PlannedVoiceSource(
                            publicVoiceName = resolvedVoice.first,
                            file = resolvedVoice.second,
                            isVault = false,
                            sizeBytes = resolvedVoice.second.length(),
                        ),
                    )
                }
            }

            val encrypted = passphrase.isNotEmpty()
            var estimatedPlainBytes = normalizedCapsuleJson.toByteArray(StandardCharsets.UTF_8).size.toLong()
            plannedPhotos.forEach { estimatedPlainBytes += it.sizeBytes }
            plannedVoices.forEach { estimatedPlainBytes += it.sizeBytes }
            if (envDir.usableSpace < estimatedPlainBytes + SPACE_SAFETY_MARGIN_BYTES) {
                throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_DISK_FULL, "Insufficient cache space for capsule")
            }

            val createdAtMs = System.currentTimeMillis()
            val coverMeta = WaxEnvelopeCrypto.sanitizeCoverMeta(
                JSONObject().apply {
                    put("packageType", WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE)
                    put("greeting", greeting.ifEmpty { capsuleTitle })
                    put("senderLabel", senderLabel)
                    put("themeId", themeId)
                    put("albumTitle", capsuleTitle)
                    put("photoCount", plannedPhotos.size)
                    put("unlockAtMs", effectiveUnlockAtMs)
                    put("sealStyle", sealStyle)
                    put("estimatedBytes", estimatedPlainBytes)
                    put("createdAtMs", createdAtMs)
                },
            )

            val manifestPhotos = JSONArray()
            val manifestVoices = JSONArray()
            var exportedPhotoCount = 0
            var exportedVoiceCount = 0

            FileOutputStream(partFile).use { fos ->
                val encOut: OutputStream? = if (encrypted) {
                    WaxEnvelopeCrypto.openEncryptingOutputStream(
                        delegate = NonClosingOutputStream(fos),
                        packageType = WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE,
                        coverMeta = coverMeta,
                        passphrase = passphrase,
                    )
                } else {
                    null
                }
                val zipUnderlying: OutputStream = encOut ?: fos
                val zos = ZipOutputStream(BufferedOutputStream(NonClosingOutputStream(zipUnderlying), COPY_BUF_SIZE))
                try {
                    zos.setLevel(Deflater.NO_COMPRESSION)

                    for ((idx, src) in plannedPhotos.withIndex()) {
                        val stagedPhoto = stagePublicFileShortLocked(src.file, workTempDir)
                        try {
                            val fileName = "c_${idx.toString().padStart(3, '0')}.photo"
                            val entryName = "media/$fileName"
                            val sha256 = writeFileToZipAndHash(zos, entryName, stagedPhoto)
                            manifestPhotos.put(
                                JSONObject().apply {
                                    put("entryName", entryName)
                                    put("fileName", fileName)
                                    put("originalPath", src.rawPath)
                                    put("sha256", sha256)
                                    put("sizeBytes", stagedPhoto.length())
                                },
                            )
                            exportedPhotoCount++
                        } finally {
                            try { stagedPhoto.delete() } catch (_: Exception) {}
                        }
                    }

                    for (voiceSrc in plannedVoices) {
                        val stagedVoice = stagePublicFileShortLocked(voiceSrc.file, workTempDir)
                        try {
                            if (!VoiceNoteSupport.isValidM4aFile(stagedVoice)) continue
                            val entryName = "${WaxEnvelopeVoiceCodec.VOICE_ENTRY_PREFIX}${voiceSrc.publicVoiceName}"
                            val sha256 = writeFileToZipAndHash(zos, entryName, stagedVoice)
                            manifestVoices.put(
                                JSONObject().apply {
                                    put("entryName", entryName)
                                    put("fileName", voiceSrc.publicVoiceName)
                                    put("sha256", sha256)
                                    put("sizeBytes", stagedVoice.length())
                                },
                            )
                            exportedVoiceCount++
                        } finally {
                            try { stagedVoice.delete() } catch (_: Exception) {}
                        }
                    }

                    zos.setLevel(Deflater.DEFAULT_COMPRESSION)
                    writeBytesToZip(zos, "capsule_payload.json", normalizedCapsuleJson.toByteArray(StandardCharsets.UTF_8))

                    val manifestCover = WaxEnvelopeCrypto.sanitizeCoverMeta(
                        JSONObject().apply {
                            put("packageType", WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE)
                            put("greeting", greeting.ifEmpty { capsuleTitle })
                            put("senderLabel", senderLabel)
                            put("themeId", themeId)
                            put("albumTitle", capsuleTitle)
                            put("photoCount", exportedPhotoCount)
                            put("unlockAtMs", effectiveUnlockAtMs)
                            put("sealStyle", sealStyle)
                            put("createdAtMs", createdAtMs)
                        },
                    )
                    val manifest = JSONObject().apply {
                        put("formatVersion", WaxEnvelopeCrypto.FORMAT_VERSION)
                        put("packageType", WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE)
                        put("albumTitle", capsuleTitle)
                        put("photoCount", exportedPhotoCount)
                        put("motionCount", 0)
                        put("whisperCount", 0)
                        put("voiceCount", exportedVoiceCount)
                        put("hasBgm", false)
                        put("unlockAtMs", effectiveUnlockAtMs)
                        put("sealStyle", sealStyle)
                        put("coverMeta", manifestCover)
                        put("photos", manifestPhotos)
                        put("motions", JSONArray())
                        if (manifestVoices.length() > 0) put("voices", manifestVoices)
                    }
                    writeBytesToZip(zos, "manifest.json", manifest.toString().toByteArray(StandardCharsets.UTF_8))

                    zos.finish()
                    zos.flush()
                    if (encOut != null) {
                        encOut.close()
                    }
                    fos.flush()
                    try { fos.fd.sync() } catch (_: Exception) {}
                } finally {
                    try { zos.close() } catch (_: Exception) {}
                    if (encOut != null) {
                        try { encOut.close() } catch (_: Exception) {}
                    }
                }
            }

            Os.rename(partFile.absolutePath, finalFile.absolutePath)
            committed = true
            val safeTitle = capsuleTitle.replace(Regex("[\\\\/:*?\"<>|\\s]+"), "_").take(28).ifEmpty { "time_capsule" }
            val suggestedName = "${safeTitle}.withyou-capsule"
            val summary = mapOf<String, Any?>(
                "status" to "ok",
                "photoCount" to exportedPhotoCount,
                "voiceCount" to exportedVoiceCount,
                "estimatedBytes" to finalFile.length(),
                "encrypted" to encrypted,
                "filePath" to finalFile.absolutePath,
            )
            return ExportOutcome(payload = summary, outputFile = finalFile, suggestedFileName = suggestedName)
        } finally {
            activeWorkDirNames.remove(workTempDir.name)
            secureWipeDirectoryBestEffort(workTempDir)
            activeExportFileNames.remove(partFile.name)
            try { partFile.delete() } catch (_: Exception) {}
            if (!committed) {
                activeExportFileNames.remove(finalFile.name)
                try { finalFile.delete() } catch (_: Exception) {}
            }
        }
    }

    private fun handleInspectEnvelope(uriStr: String?, result: MethodChannel.Result) {
        if (uriStr.isNullOrEmpty()) {
            if (pendingOpenSaf != null) {
                result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_BUSY))
                return
            }
            pendingOpenSaf = PendingOpenSaf(result = result)
            try {
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "*/*"
                }
                @Suppress("DEPRECATION")
                activity.startActivityForResult(intent, REQUEST_OPEN_ENVELOPE_SAF)
            } catch (error: Throwable) {
                pendingOpenSaf = null
                result.success(
                    mapOf(
                        "status" to "failure",
                        "errorCode" to ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
                    ),
                )
            }
            return
        }
        inspectUriOnWorker(uriStr, result)
    }

    private fun inspectUriOnWorker(uriStr: String, result: MethodChannel.Result) {
        worker.execute {
            val sessionId = UUID.randomUUID().toString()
            val sessionDir = File(sessionsCacheDir(), sessionId).apply { mkdirs() }
            val sourceFile = File(sessionDir, "source.pkg")
            var keepSession = false
            val payload = try {
                copyInputUriToFile(uriStr, sourceFile)
                val kind = WaxEnvelopeCrypto.detectContainerKind(sourceFile)
                when (kind) {
                    WaxEnvelopeCrypto.ContainerKind.INVALID -> {
                        mapOf(
                            "status" to "failure",
                            "encrypted" to false,
                            "errorCode" to WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                        )
                    }
                    WaxEnvelopeCrypto.ContainerKind.WYE1 -> {
                        val header = WaxEnvelopeCrypto.readWye1Header(sourceFile)
                        if (header.packageType == WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE) {
                            val coverUnlock = header.coverMeta.optLong("unlockAtMs", 0L)
                            if (coverUnlock <= 0L) {
                                throw WaxEnvelopeCrypto.EnvelopeException(
                                    WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                                    "Missing valid unlockAtMs in encrypted capsule header",
                                )
                            }
                        }
                        val throttleFp = WaxPassphraseThrottleStore.computeHeaderFingerprint(header)
                        val session = EnvelopeSession(
                            sessionId = sessionId,
                            sessionDir = sessionDir,
                            sourceFile = sourceFile,
                            encrypted = true,
                            decryptedZipFile = null,
                            headerInfo = header,
                            manifestJson = null,
                            throttleFingerprint = throttleFp,
                        )
                        sessions[sessionId] = session
                        keepSession = true
                        val activeCooldownMs = WaxPassphraseThrottleStore.checkCooldownRemainingMs(
                            filesDir = appContext.filesDir,
                            fingerprint = throttleFp,
                            currentBootCount = WaxPassphraseThrottleStore.readBootCountReflectively(activity),
                        )
                        val inspectResp = buildInspectPayload(
                            status = "needs_passphrase",
                            sessionId = sessionId,
                            encrypted = true,
                            packageType = header.packageType,
                            coverMeta = header.coverMeta,
                            manifest = null,
                            fileBytes = sourceFile.length(),
                        ).toMutableMap()
                        if (activeCooldownMs > 0L) {
                            inspectResp["cooldownRemainingMs"] = activeCooldownMs
                        }
                        inspectResp
                    }
                    WaxEnvelopeCrypto.ContainerKind.ZIP -> {
                        val manifest = validateAndReadManifestFromZip(sourceFile)
                        val packageType = manifest.optString("packageType", "")
                        if (!WaxEnvelopeCrypto.isSupportedPackageType(packageType)) {
                            throw WaxEnvelopeCrypto.EnvelopeException(
                                WaxEnvelopeCrypto.ERR_UNSUPPORTED_VERSION,
                                "Unsupported envelope type: $packageType",
                            )
                        }
                        if (packageType == WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE) {
                            validateCapsuleUnlockAtConsistency(
                                headerCoverMeta = null,
                                manifest = manifest,
                                zipFile = sourceFile,
                            )
                        }
                        val session = EnvelopeSession(
                            sessionId = sessionId,
                            sessionDir = sessionDir,
                            sourceFile = sourceFile,
                            encrypted = false,
                            decryptedZipFile = sourceFile,
                            headerInfo = null,
                            manifestJson = manifest,
                        )
                        sessions[sessionId] = session
                        keepSession = true
                        buildInspectPayload(
                            status = "ready",
                            sessionId = sessionId,
                            encrypted = false,
                            packageType = packageType,
                            coverMeta = manifest.optJSONObject("coverMeta") ?: JSONObject(),
                            manifest = manifest,
                            fileBytes = sourceFile.length(),
                        )
                    }
                }
            } catch (error: Throwable) {
                val code = ErrorClassifier.classify(error, WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE)
                ErrorClassifier.DiagnosticRing.record("wax_envelope", "inspect", code)
                mapOf("status" to "failure", "encrypted" to false, "errorCode" to code)
            } finally {
                if (!keepSession) {
                    secureWipeDirectoryBestEffort(sessionDir)
                }
            }
            postResult(result, payload)
        }
    }

    private fun handleUnlockEnvelope(sessionId: String, passphrase: String, result: MethodChannel.Result) {
        val session = sessions[sessionId]
        if (session == null || !session.sourceFile.isFile) {
            result.success(mapOf("status" to "failure", "encrypted" to true, "errorCode" to WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE))
            return
        }
        worker.execute {
            val payload = try {
                val header = session.headerInfo ?: WaxEnvelopeCrypto.readWye1Header(session.sourceFile).also {
                    session.headerInfo = it
                }
                val throttleFp = session.throttleFingerprint
                    ?: WaxPassphraseThrottleStore.computeHeaderFingerprint(header)
                val currentBoot = WaxPassphraseThrottleStore.readBootCountReflectively(activity)
                val remainingCooldown = WaxPassphraseThrottleStore.checkCooldownRemainingMs(
                    filesDir = appContext.filesDir,
                    fingerprint = throttleFp,
                    currentBootCount = currentBoot,
                )
                if (remainingCooldown > 0L) {
                    val cooldownPayload = buildInspectPayload(
                        status = "needs_passphrase",
                        sessionId = sessionId,
                        encrypted = true,
                        packageType = header.packageType,
                        coverMeta = header.coverMeta,
                        manifest = null,
                        fileBytes = session.sourceFile.length(),
                        errorCode = WaxEnvelopeCrypto.ERR_WRONG_PASSPHRASE,
                    ).toMutableMap()
                    cooldownPayload["cooldownRemainingMs"] = remainingCooldown
                    postResult(result, cooldownPayload)
                    return@execute
                }

                val key = WaxEnvelopeCrypto.verifyPassphraseFast(header, passphrase)
                WaxPassphraseThrottleStore.clearOnSuccess(appContext.filesDir, throttleFp)

                session.sessionDir.mkdirs()
                val usable = session.sessionDir.usableSpace
                if (usable < SPACE_SAFETY_MARGIN_BYTES) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_DISK_FULL, "Insufficient cache space to unlock envelope")
                }
                val maxDecryptBytes = minOf(
                    WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES,
                    usable - SPACE_SAFETY_MARGIN_BYTES,
                )
                val decryptedZip = File(session.sessionDir, "decrypted.zip")
                val encryptedPayloadBytes = (session.sourceFile.length() - header.dataStartOffset).coerceAtLeast(0L)
                if (encryptedPayloadBytes > maxDecryptBytes) {
                    throw WaxEnvelopeCrypto.EnvelopeException(
                        if (encryptedPayloadBytes > WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES) {
                            WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE
                        } else {
                            WaxEnvelopeCrypto.ERR_DISK_FULL
                        },
                        "Encrypted envelope payload exceeds available space or size limit",
                    )
                }
                WaxEnvelopeCrypto.decryptToFile(
                    encryptedFile = session.sourceFile,
                    header = header,
                    key = key,
                    destFile = decryptedZip,
                )
                if (decryptedZip.length() > maxDecryptBytes) {
                    VaultCryptoEngine.secureDeletePlainFile(decryptedZip)
                    throw WaxEnvelopeCrypto.EnvelopeException(
                        if (decryptedZip.length() > WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES) {
                            WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE
                        } else {
                            WaxEnvelopeCrypto.ERR_DISK_FULL
                        },
                        "Decrypted envelope exceeds available space or size limit",
                    )
                }
                val manifest = try {
                    validateAndReadManifestFromZip(decryptedZip)
                } catch (error: Throwable) {
                    VaultCryptoEngine.secureDeletePlainFile(decryptedZip)
                    throw error
                }
                val packageType = manifest.optString("packageType", header.packageType)
                if (!WaxEnvelopeCrypto.isSupportedPackageType(packageType) || packageType != header.packageType) {
                    VaultCryptoEngine.secureDeletePlainFile(decryptedZip)
                    throw WaxEnvelopeCrypto.EnvelopeException(
                        WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                        "Envelope packageType mismatch",
                    )
                }
                if (packageType == WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE) {
                    try {
                        validateCapsuleUnlockAtConsistency(
                            headerCoverMeta = header.coverMeta,
                            manifest = manifest,
                            zipFile = decryptedZip,
                        )
                    } catch (error: Throwable) {
                        VaultCryptoEngine.secureDeletePlainFile(decryptedZip)
                        throw error
                    }
                }
                session.decryptedZipFile = decryptedZip
                session.manifestJson = manifest
                buildInspectPayload(
                    status = "ready",
                    sessionId = sessionId,
                    encrypted = true,
                    packageType = packageType,
                    coverMeta = manifest.optJSONObject("coverMeta") ?: header.coverMeta,
                    manifest = manifest,
                    fileBytes = decryptedZip.length(),
                )
            } catch (error: WaxEnvelopeCrypto.EnvelopeException) {
                if (error.errorCode == WaxEnvelopeCrypto.ERR_WRONG_PASSPHRASE) {
                    val header = session.headerInfo
                    val throttleFp = session.throttleFingerprint
                        ?: header?.let { WaxPassphraseThrottleStore.computeHeaderFingerprint(it) }
                    val cooldownMs = if (throttleFp != null) {
                        WaxPassphraseThrottleStore.recordFailure(
                            filesDir = appContext.filesDir,
                            fingerprint = throttleFp,
                            currentBootCount = WaxPassphraseThrottleStore.readBootCountReflectively(activity),
                        )
                    } else {
                        0L
                    }
                    val resp = buildInspectPayload(
                        status = "needs_passphrase",
                        sessionId = sessionId,
                        encrypted = true,
                        packageType = header?.packageType ?: WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM,
                        coverMeta = header?.coverMeta ?: JSONObject(),
                        manifest = null,
                        fileBytes = session.sourceFile.length(),
                        errorCode = WaxEnvelopeCrypto.ERR_WRONG_PASSPHRASE,
                    ).toMutableMap()
                    if (cooldownMs > 0L) {
                        resp["cooldownRemainingMs"] = cooldownMs
                    }
                    resp
                } else {
                    mapOf("status" to "failure", "encrypted" to true, "errorCode" to error.errorCode)
                }
            } catch (error: Throwable) {
                val code = ErrorClassifier.classify(error, WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE)
                mapOf("status" to "failure", "encrypted" to true, "errorCode" to code)
            }
            postResult(result, payload)
        }
    }

    private fun handleCommitEnvelopeImport(
        sessionId: String,
        existingSha256List: List<String>,
        importToVault: Boolean,
        result: MethodChannel.Result,
    ) {
        if (storageGate.isExclusiveActive) {
            result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_RESTORE_IN_PROGRESS))
            return
        }
        val session = sessions[sessionId]
        val zipFile = session?.decryptedZipFile
        val manifest = session?.manifestJson
        if (session == null || zipFile == null || !zipFile.isFile || manifest == null) {
            result.success(mapOf("status" to "failure", "errorCode" to WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE))
            return
        }

        worker.execute {
            var commitSucceeded = false
            val payload = try {
                val res = commitSessionOnWorker(session, zipFile, manifest, existingSha256List, importToVault)
                commitSucceeded = (res["status"] as? String) == "ok"
                res
            } catch (error: Throwable) {
                val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                ErrorClassifier.DiagnosticRing.record("wax_envelope", "commit", code)
                mapOf("status" to "failure", "errorCode" to code)
            } finally {
                // 仅在提交成功时销毁 session；失败（如空间不足/暗室未解锁/恢复冲突）保留 session 供重试，
                // 取消或退出页面时通过 cancelEnvelopeSession 显式销毁，避免重试必报文件损坏。
                if (commitSucceeded) {
                    destroySession(sessionId)
                }
            }
            postResult(result, payload)
        }
    }

    private data class StagedCommitFile(
        val stagedFile: File,
        val targetFile: File,
        val isVault: Boolean,
    )

    private fun commitSessionOnWorker(
        session: EnvelopeSession,
        zipFile: File,
        manifest: JSONObject,
        existingSha256List: List<String>,
        importToVault: Boolean,
    ): Map<String, Any?> {
        val packageType = manifest.optString("packageType", WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM)
        val createdFiles = mutableListOf<File>()
        val createdPartFiles = mutableListOf<File>()
        var vaultSession: Triple<ByteArray, VaultMode, Long>? = null

        if (importToVault) {
            vaultSession = vaultController.copyUnlockedSessionWithEpochOrNull()
                ?: throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_VAULT_LOCKED, "Vault is locked")
            assertVaultSessionUnchanged(vaultSession)
        }

        val batchId = "env_${UUID.randomUUID().toString().replace("-", "").take(12)}"
        val extractTmpDir = File(privateWorkDir(), "extract_${batchId}_${UUID.randomUUID().toString().take(6)}").apply {
            mkdirs()
        }
        activeWorkDirNames.add(extractTmpDir.name)

        try {
            val photosDir = userPhotosDir()
            val audioDir = userAudioDir()
            val publicVoiceDir = userVoiceDir()
            if (photosDir.usableSpace < SPACE_SAFETY_MARGIN_BYTES) {
                throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_DISK_FULL, "Insufficient storage space")
            }

            val manifestPhotoRefs = parseManifestPhotoRefs(manifest.optJSONArray("photos"))
            val dedupPlan = if (importToVault || packageType == WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE) {
                WaxEnvelopeCrypto.DeduplicationPlan(toImport = manifestPhotoRefs, skippedDuplicates = emptyList())
            } else {
                WaxEnvelopeCrypto.planSha256Deduplication(manifestPhotoRefs, existingSha256List.toSet())
            }
            val seenPublicShas = HashSet<String>(existingSha256List.size + manifestPhotoRefs.size)
            for (s in existingSha256List) {
                val norm = WaxEnvelopeCrypto.normalizeSha256(s)
                if (norm.isNotEmpty()) seenPublicShas.add(norm)
            }
            var extraSkippedDuplicates = 0

            val importedPhotoFiles = LinkedHashMap<String, String>()
            val importedPhotoSha256s = LinkedHashMap<String, String>()
            val importedMotionFiles = LinkedHashMap<String, String>()
            val importedVoiceFiles = LinkedHashMap<String, String>()
            var importedAudioPath: String? = null
            var albumPayloadJson: String? = null
            var whispersJson: String? = null
            var capsulePayloadJson: String? = null

            val extractionBudget = ExtractionBudget(WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES)
            val stagedRegularCommits = mutableListOf<StagedCommitFile>()
            val stagedPublicVoices = mutableListOf<Triple<File, String, String>>() // (validatedTemp, leafName, actualSha)
            val stagedPublicVoiceEntryKeys = LinkedHashMap<String, String>() // leafName -> entryName

            val targetVaultDir = vaultSession?.let { (_, mode, _) ->
                File(File(appContext.filesDir, "vault_media"), mode.wireValue).apply { mkdirs() }
            }

            // 阶段 A（storageGate 锁外）：全量解压、流式计算实测 SHA-256、核对 manifest 与媒体头，暗室预加密至暂存区
            ZipFile(zipFile).use { zf ->
                albumPayloadJson = readOptionalZipEntryUtf8Bounded(zf, "album_payload.json", MAX_PAYLOAD_JSON_BYTES, extractionBudget)
                whispersJson = readOptionalZipEntryUtf8Bounded(zf, "whispers.json", MAX_PAYLOAD_JSON_BYTES, extractionBudget)
                capsulePayloadJson = readOptionalZipEntryUtf8Bounded(zf, "capsule_payload.json", MAX_PAYLOAD_JSON_BYTES, extractionBudget)

                if (packageType == WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE) {
                    validateCapsuleUnlockAtConsistency(
                        headerCoverMeta = session.headerInfo?.coverMeta,
                        manifest = manifest,
                        capsulePayloadJson = capsulePayloadJson,
                    )
                }

                // 1. 提取未去重的照片（单趟实测 SHA-256 + 体积/哈希/图像头强校验 + 公开强制 .photo 后缀）
                for ((idx, ref) in dedupPlan.toImport.withIndex()) {
                    if (!WaxEnvelopeCrypto.isSafeZipEntryName(ref.entryName)) {
                        throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Unsafe entry")
                    }
                    val entry = zf.getEntry(ref.entryName) ?: continue
                    val plainTmp = File(extractTmpDir, "photo_${idx}.tmp")
                    val (_, actualSha) = extractZipEntryWithBudgetAndHash(
                        zf = zf,
                        entry = entry,
                        dest = plainTmp,
                        budget = extractionBudget,
                        expectedSize = ref.sizeBytes.takeIf { it > 0L },
                        expectedSha256 = ref.sha256.takeIf { it.isNotBlank() },
                    )
                    if (!isValidDecodedImage(plainTmp)) {
                        VaultCryptoEngine.secureDeletePlainFile(plainTmp)
                        throw WaxEnvelopeCrypto.EnvelopeException(
                            WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                            "Unreadable photo in envelope: ${ref.entryName}",
                        )
                    }

                    val targetPath: String = if (importToVault && vaultSession != null && targetVaultDir != null) {
                        assertVaultSessionUnchanged(vaultSession)
                        try {
                            val wyvmName = "${batchId}_p${idx}.wyvm"
                            val stagedWyvm = File(extractTmpDir, wyvmName)
                            VaultCryptoEngine.encryptFileToWyvm(
                                sourceFile = plainTmp,
                                destFile = stagedWyvm,
                                dek = vaultSession.first,
                                atomicRename = { src, dst -> Os.rename(src.absolutePath, dst.absolutePath) },
                            )
                            assertVaultSessionUnchanged(vaultSession)
                            stagedRegularCommits.add(
                                StagedCommitFile(
                                    stagedFile = stagedWyvm,
                                    targetFile = File(targetVaultDir, wyvmName),
                                    isVault = true,
                                ),
                            )
                            wyvmName
                        } finally {
                            VaultCryptoEngine.secureDeletePlainFile(plainTmp)
                        }
                    } else {
                        // 公开相册按实测 SHA-256 二次校正去重，拦截缺省或伪造 manifest sha256 的重复图
                        if (packageType != WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE && !seenPublicShas.add(actualSha)) {
                            try { plainTmp.delete() } catch (_: Exception) {}
                            extraSkippedDuplicates++
                            continue
                        }
                        val finalPhoto = File(photosDir, "${batchId}_p${idx}.photo")
                        stagedRegularCommits.add(
                            StagedCommitFile(
                                stagedFile = plainTmp,
                                targetFile = finalPhoto,
                                isVault = false,
                            ),
                        )
                        finalPhoto.absolutePath
                    }

                    if (ref.originalPath.isNotEmpty()) {
                        importedPhotoFiles[ref.originalPath] = targetPath
                        importedPhotoSha256s[ref.originalPath] = actualSha
                    }
                    importedPhotoFiles[ref.entryName] = targetPath
                    importedPhotoSha256s[ref.entryName] = actualSha
                    importedPhotoSha256s[targetPath] = actualSha
                }

                // 2. 提取实况伴生视频（核对 manifest size/sha256 + MP4 ftyp 头校验 + 统一 .motion.mp4 后缀）
                val motionsArr = manifest.optJSONArray("motions")
                if (motionsArr != null) {
                    for (i in 0 until motionsArr.length()) {
                        val obj = motionsArr.optJSONObject(i) ?: continue
                        val entryName = obj.optString("entryName", "").trim()
                        val origPath = obj.optString("originalPath", "").trim()
                        val expectedSize = obj.optLong("sizeBytes", 0L).takeIf { it > 0L }
                        val expectedSha = obj.optString("sha256", "").trim().takeIf { it.isNotEmpty() }
                        if (!WaxEnvelopeCrypto.isSafeZipEntryName(entryName)) continue
                        val entry = zf.getEntry(entryName) ?: continue
                        val plainTmp = File(extractTmpDir, "motion_${i}.tmp")
                        extractZipEntryWithBudgetAndHash(
                            zf = zf,
                            entry = entry,
                            dest = plainTmp,
                            budget = extractionBudget,
                            expectedSize = expectedSize,
                            expectedSha256 = expectedSha,
                        )
                        if (!isValidMp4Header(plainTmp)) {
                            VaultCryptoEngine.secureDeletePlainFile(plainTmp)
                            throw WaxEnvelopeCrypto.EnvelopeException(
                                WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                                "Invalid MP4 header for motion video: $entryName",
                            )
                        }
                        val targetPath: String = if (importToVault && vaultSession != null && targetVaultDir != null) {
                            assertVaultSessionUnchanged(vaultSession)
                            try {
                                val wyvmName = "${batchId}_m${i}.wyvm"
                                val stagedWyvm = File(extractTmpDir, wyvmName)
                                VaultCryptoEngine.encryptFileToWyvm(
                                    sourceFile = plainTmp,
                                    destFile = stagedWyvm,
                                    dek = vaultSession.first,
                                    atomicRename = { src, dst -> Os.rename(src.absolutePath, dst.absolutePath) },
                                )
                                assertVaultSessionUnchanged(vaultSession)
                                stagedRegularCommits.add(
                                    StagedCommitFile(
                                        stagedFile = stagedWyvm,
                                        targetFile = File(targetVaultDir, wyvmName),
                                        isVault = true,
                                    ),
                                )
                                wyvmName
                            } finally {
                                VaultCryptoEngine.secureDeletePlainFile(plainTmp)
                            }
                        } else {
                            val finalMotion = File(photosDir, "${batchId}_m${i}.motion.mp4")
                            stagedRegularCommits.add(
                                StagedCommitFile(
                                    stagedFile = plainTmp,
                                    targetFile = finalMotion,
                                    isVault = false,
                                ),
                            )
                            finalMotion.absolutePath
                        }
                        if (origPath.isNotEmpty()) {
                            importedMotionFiles[origPath] = targetPath
                        }
                        importedMotionFiles[entryName] = targetPath
                    }
                }

                // 3. 提取可选相册 BGM（核对 manifest size/sha256 + 非空校验）
                val audioObj = manifest.optJSONObject("audio")
                if (audioObj != null) {
                    val entryName = audioObj.optString("entryName", "").trim()
                    val fileName = audioObj.optString("fileName", "bgm.m4a")
                    val expectedSize = audioObj.optLong("sizeBytes", 0L).takeIf { it > 0L }
                    val expectedSha = audioObj.optString("sha256", "").trim().takeIf { it.isNotEmpty() }
                    if (WaxEnvelopeCrypto.isSafeZipEntryName(entryName)) {
                        val entry = zf.getEntry(entryName)
                        if (entry != null) {
                            val plainTmp = File(extractTmpDir, "audio_bgm.tmp")
                            extractZipEntryWithBudgetAndHash(
                                zf = zf,
                                entry = entry,
                                dest = plainTmp,
                                budget = extractionBudget,
                                expectedSize = expectedSize,
                                expectedSha256 = expectedSha,
                            )
                            if (!plainTmp.isFile || plainTmp.length() <= 0L) {
                                VaultCryptoEngine.secureDeletePlainFile(plainTmp)
                                throw WaxEnvelopeCrypto.EnvelopeException(
                                    WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                                    "Empty BGM entry in envelope",
                                )
                            }
                            if (importToVault && vaultSession != null && targetVaultDir != null) {
                                assertVaultSessionUnchanged(vaultSession)
                                try {
                                    val wyvmName = "${batchId}_bgm.wyvm"
                                    val stagedWyvm = File(extractTmpDir, wyvmName)
                                    VaultCryptoEngine.encryptFileToWyvm(
                                        sourceFile = plainTmp,
                                        destFile = stagedWyvm,
                                        dek = vaultSession.first,
                                        atomicRename = { src, dst -> Os.rename(src.absolutePath, dst.absolutePath) },
                                    )
                                    assertVaultSessionUnchanged(vaultSession)
                                    stagedRegularCommits.add(
                                        StagedCommitFile(
                                            stagedFile = stagedWyvm,
                                            targetFile = File(targetVaultDir, wyvmName),
                                            isVault = true,
                                        ),
                                    )
                                    importedAudioPath = wyvmName
                                } finally {
                                    VaultCryptoEngine.secureDeletePlainFile(plainTmp)
                                }
                            } else {
                                val ext = sanitizeAudioExt(File(fileName).extension, "m4a")
                                val finalAudio = File(audioDir, "${batchId}_bgm.$ext")
                                stagedRegularCommits.add(
                                    StagedCommitFile(
                                        stagedFile = plainTmp,
                                        targetFile = finalAudio,
                                        isVault = false,
                                    ),
                                )
                                importedAudioPath = finalAudio.absolutePath
                            }
                        }
                    }
                }

                // 4. 提取可选留声语音（严格 Zip Slip + 白名单 + 2MB 上限 + M4A ftyp 魔数 + 全会话预算）
                val voiceRefs = LinkedHashMap<String, String?>()
                val voicesArr = manifest.optJSONArray("voices")
                if (voicesArr != null) {
                    for (i in 0 until voicesArr.length()) {
                        val obj = voicesArr.optJSONObject(i) ?: continue
                        val entryName = obj.optString("entryName", "").trim()
                        if (entryName.isNotEmpty()) {
                            val sha = obj.optString("sha256", "").trim().takeIf { it.isNotEmpty() }
                            voiceRefs[entryName] = sha
                        }
                    }
                }
                val allEntries = zf.entries()
                while (allEntries.hasMoreElements()) {
                    val e = allEntries.nextElement()
                    if (!e.isDirectory && e.name.startsWith(WaxEnvelopeVoiceCodec.VOICE_ENTRY_PREFIX)) {
                        voiceRefs.putIfAbsent(e.name, null)
                    }
                }

                if (voiceRefs.isNotEmpty()) {
                    var voiceIdx = 0
                    for ((entryName, expectedSha) in voiceRefs) {
                        val plainTmp = File(extractTmpDir, "voice_${voiceIdx++}.tmp")
                        val (leafName, actualSha) = WaxEnvelopeVoiceCodec.extractAndValidateVoiceEntry(
                            zf = zf,
                            entryName = entryName,
                            tempDest = plainTmp,
                            expectedSha256 = expectedSha,
                            onBytesRead = extractionBudget::consume,
                        )
                        if (importToVault && vaultSession != null && targetVaultDir != null) {
                            assertVaultSessionUnchanged(vaultSession)
                            try {
                                // 按批次 batchId 隔离命名（vv_<batchId>_<leafName>.voice.wyvm），绝不覆盖本机已有文件或回滚误删
                                val wyvmName = "vv_${batchId}_${leafName}.voice.wyvm"
                                if (!VaultCryptoEngine.isSafeVaultFileName(wyvmName)) {
                                    throw WaxEnvelopeCrypto.EnvelopeException(
                                        WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                                        "Unsafe batch-isolated vault voice name",
                                    )
                                }
                                val stagedWyvm = File(extractTmpDir, wyvmName)
                                VaultCryptoEngine.encryptFileToWyvm(
                                    sourceFile = plainTmp,
                                    destFile = stagedWyvm,
                                    dek = vaultSession.first,
                                    atomicRename = { src, dst -> Os.rename(src.absolutePath, dst.absolutePath) },
                                )
                                assertVaultSessionUnchanged(vaultSession)
                                stagedRegularCommits.add(
                                    StagedCommitFile(
                                        stagedFile = stagedWyvm,
                                        targetFile = File(targetVaultDir, wyvmName),
                                        isVault = true,
                                    ),
                                )
                                importedVoiceFiles[leafName] = wyvmName
                                importedVoiceFiles[entryName] = wyvmName
                            } finally {
                                VaultCryptoEngine.secureDeletePlainFile(plainTmp)
                            }
                        } else {
                            stagedPublicVoices.add(Triple(plainTmp, leafName, actualSha))
                            stagedPublicVoiceEntryKeys[leafName] = entryName
                        }
                    }
                }
            }

            // 阶段 B（毫秒级极短持有 storageGate）：将已通过全量校验的暂存文件原子提交到正式存储目录
            storageGate.withSharedAccess {
                if (importToVault && vaultSession != null) {
                    assertVaultSessionUnchanged(vaultSession)
                }
                for (item in stagedRegularCommits) {
                    if (item.isVault && vaultSession != null) {
                        assertVaultSessionUnchanged(vaultSession)
                    }
                    commitStagedFileAtomically(
                        stagedFile = item.stagedFile,
                        targetFile = item.targetFile,
                        createdPartFiles = createdPartFiles,
                        createdFiles = createdFiles,
                    )
                }
                for ((validatedTmp, leafName, actualSha) in stagedPublicVoices) {
                    val (finalName, createdVoiceFile) = WaxEnvelopeVoiceCodec.commitValidatedVoiceToPublicDir(
                        validatedTempFile = validatedTmp,
                        originalFileName = leafName,
                        actualSha256 = actualSha,
                        targetVoiceDir = publicVoiceDir,
                        atomicRename = { src, dst -> Os.rename(src.absolutePath, dst.absolutePath) },
                    )
                    if (createdVoiceFile != null) {
                        createdFiles.add(createdVoiceFile)
                    }
                    importedVoiceFiles[leafName] = finalName
                    stagedPublicVoiceEntryKeys[leafName]?.let { entryKey ->
                        importedVoiceFiles[entryKey] = finalName
                    }
                }
            }

            return mapOf(
                "status" to "ok",
                "packageType" to packageType,
                "importedPhotoFiles" to importedPhotoFiles,
                "importedPhotoSha256s" to importedPhotoSha256s,
                "importedMotionFiles" to importedMotionFiles,
                "importedVoiceFiles" to importedVoiceFiles,
                "importedAudioPath" to importedAudioPath,
                "albumPayloadJson" to albumPayloadJson,
                "whispersJson" to whispersJson,
                "capsulePayloadJson" to capsulePayloadJson,
                "skippedDuplicateCount" to (dedupPlan.skippedDuplicates.size + extraSkippedDuplicates),
            )
        } catch (error: Throwable) {
            // 100% 原子回滚：任一步失败立即删除本批次已写入的所有正式与 .part 文件，绝不污染现有图库或本机暗室
            for (p in createdPartFiles) {
                try { p.delete() } catch (_: Exception) {}
            }
            for (f in createdFiles) {
                try { f.delete() } catch (_: Exception) {}
            }
            throw error
        } finally {
            vaultSession?.first?.let { Arrays.fill(it, 0.toByte()) }
            activeWorkDirNames.remove(extractTmpDir.name)
            secureWipeDirectoryBestEffort(extractTmpDir)
        }
    }

    private fun buildInspectPayload(
        status: String,
        sessionId: String,
        encrypted: Boolean,
        packageType: String,
        coverMeta: JSONObject,
        manifest: JSONObject?,
        fileBytes: Long,
        errorCode: String? = null,
    ): Map<String, Any?> {
        val coverMap = WaxEnvelopeCrypto.jsonObjectToMap(coverMeta)
        val albumTitle = manifest?.optString("albumTitle", "")?.takeIf { it.isNotEmpty() }
            ?: coverMeta.optString("albumTitle", "")
        val photoCount = manifest?.optInt("photoCount", -1)?.takeIf { it >= 0 }
            ?: coverMeta.optInt("photoCount", 0)
        val motionCount = manifest?.optInt("motionCount", -1)?.takeIf { it >= 0 }
            ?: coverMeta.optInt("motionCount", 0)
        val whisperCount = manifest?.optInt("whisperCount", -1)?.takeIf { it >= 0 }
            ?: coverMeta.optInt("whisperCount", 0)
        val voiceCount = manifest?.optInt("voiceCount", -1)?.takeIf { it >= 0 }
            ?: manifest?.optJSONArray("voices")?.length()
            ?: coverMeta.optInt("voiceCount", 0)
        val hasBgm = if (manifest != null && manifest.has("hasBgm")) {
            manifest.optBoolean("hasBgm", false)
        } else {
            coverMeta.optBoolean("hasBgm", false)
        }
        val unlockAtMs = manifest?.optLong("unlockAtMs", 0L)?.takeIf { it > 0L }
            ?: coverMeta.optLong("unlockAtMs", 0L).takeIf { it > 0L }
        val sealStyle = manifest?.optString("sealStyle", "")?.takeIf { it.isNotEmpty() }
            ?: coverMeta.optString("sealStyle", "").takeIf { it.isNotEmpty() }

        val map = mutableMapOf<String, Any?>(
            "status" to status,
            "sessionId" to sessionId,
            "packageType" to packageType,
            "encrypted" to encrypted,
            "coverMeta" to coverMap,
            "albumTitle" to albumTitle,
            "photoCount" to photoCount,
            "motionCount" to motionCount,
            "whisperCount" to whisperCount,
            "voiceCount" to voiceCount,
            "hasBgm" to hasBgm,
            "estimatedBytes" to fileBytes,
            "unlockAtMs" to unlockAtMs,
            "sealStyle" to sealStyle,
        )
        if (errorCode != null) {
            map["errorCode"] = errorCode
        }
        return map
    }

    private fun validateAndReadManifestFromZip(zipFile: File): JSONObject {
        ZipFile(zipFile).use { zf ->
            var count = 0
            var totalBytes = 0L
            var manifestEntry: ZipEntry? = null
            val seenNames = HashSet<String>()
            val entries = zf.entries()
            while (entries.hasMoreElements()) {
                val e = entries.nextElement()
                count++
                if (count > WaxEnvelopeCrypto.MAX_ZIP_ENTRIES) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Too many entries")
                }
                if (e.isDirectory || !WaxEnvelopeVoiceCodec.isSafeEnvelopeZipEntryName(e.name)) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Unsafe entry: ${e.name}")
                }
                if (!seenNames.add(e.name)) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Duplicate entry: ${e.name}")
                }
                val entrySize = e.size
                if (entrySize < 0L) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Unknown entry size rejected: ${e.name}")
                }
                if (entrySize > WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES - totalBytes) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Envelope exceeds size limit")
                }
                totalBytes += entrySize
                if (e.name == "manifest.json") {
                    manifestEntry = e
                }
            }
            val me = manifestEntry
                ?: throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Missing manifest.json")
            val text = readZipEntryUtf8Bounded(zf, me, MAX_MANIFEST_JSON_BYTES, budget = null)
            val json = try {
                JSONObject(text)
            } catch (_: Exception) {
                throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Malformed manifest.json")
            }
            val fmtVer = json.optInt("formatVersion", -1)
            if (fmtVer != WaxEnvelopeCrypto.FORMAT_VERSION) {
                throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_UNSUPPORTED_VERSION, "Unsupported formatVersion: $fmtVer")
            }
            return json
        }
    }

    private fun validateCapsuleUnlockAtConsistency(
        headerCoverMeta: JSONObject?,
        manifest: JSONObject,
        zipFile: File? = null,
        capsulePayloadJson: String? = null,
    ) {
        val headerUnlock = headerCoverMeta?.optLong("unlockAtMs", 0L) ?: 0L
        val manifestUnlock = manifest.optLong("unlockAtMs", 0L)
        val manifestCoverUnlock = manifest.optJSONObject("coverMeta")?.optLong("unlockAtMs", 0L) ?: 0L

        val payloadStr = capsulePayloadJson ?: if (zipFile != null) {
            ZipFile(zipFile).use { zf ->
                readOptionalZipEntryUtf8Bounded(zf, "capsule_payload.json", MAX_PAYLOAD_JSON_BYTES, budget = null)
            }
        } else {
            null
        }
        val payloadUnlock = if (!payloadStr.isNullOrBlank()) {
            try {
                JSONObject(payloadStr).optLong("unlockAtMs", 0L)
            } catch (_: Exception) {
                throw WaxEnvelopeCrypto.EnvelopeException(
                    WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                    "Malformed capsule_payload.json",
                )
            }
        } else {
            0L
        }

        val positives = listOf(headerUnlock, manifestUnlock, manifestCoverUnlock, payloadUnlock).filter { it > 0L }
        if (positives.isEmpty()) {
            throw WaxEnvelopeCrypto.EnvelopeException(
                WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                "Missing valid unlockAtMs in time capsule",
            )
        }
        val expected = positives.first()
        if (positives.any { it != expected }) {
            throw WaxEnvelopeCrypto.EnvelopeException(
                WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                "Inconsistent unlockAtMs across capsule header/manifest/payload",
            )
        }
    }

    private fun parseManifestPhotoRefs(arr: JSONArray?): List<WaxEnvelopeCrypto.ManifestPhotoRef> {
        if (arr == null) return emptyList()
        val out = ArrayList<WaxEnvelopeCrypto.ManifestPhotoRef>(arr.length())
        for (i in 0 until arr.length()) {
            val obj = arr.optJSONObject(i) ?: continue
            val entryName = obj.optString("entryName", "").trim()
            if (entryName.isEmpty()) continue
            out.add(
                WaxEnvelopeCrypto.ManifestPhotoRef(
                    entryName = entryName,
                    fileName = obj.optString("fileName", File(entryName).name),
                    originalPath = obj.optString("originalPath", ""),
                    sha256 = obj.optString("sha256", ""),
                    sizeBytes = obj.optLong("sizeBytes", 0L).coerceAtLeast(0L),
                ),
            )
        }
        return out
    }

    private fun readOptionalZipEntryUtf8Bounded(
        zf: ZipFile,
        name: String,
        maxBytes: Long,
        budget: ExtractionBudget?,
    ): String? {
        val entry = zf.getEntry(name) ?: return null
        return readZipEntryUtf8Bounded(zf, entry, maxBytes, budget)
    }

    private fun readZipEntryUtf8Bounded(
        zf: ZipFile,
        entry: ZipEntry,
        maxBytes: Long,
        budget: ExtractionBudget?,
    ): String {
        if (entry.size < 0L || entry.size > maxBytes) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "JSON entry size invalid or too large: ${entry.name}")
        }
        val baos = ByteArrayOutputStream(minOf(entry.size.coerceAtLeast(256L), 64L * 1024L).toInt())
        var total = 0L
        zf.getInputStream(entry).use { input ->
            val buf = ByteArray(8192)
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                total += n.toLong()
                if (total > maxBytes) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "JSON entry exceeds limit: ${entry.name}")
                }
                budget?.consume(n.toLong())
                baos.write(buf, 0, n)
            }
        }
        return baos.toString(StandardCharsets.UTF_8.name())
    }

    private fun extractZipEntryWithBudgetAndHash(
        zf: ZipFile,
        entry: ZipEntry,
        dest: File,
        budget: ExtractionBudget,
        expectedSize: Long?,
        expectedSha256: String?,
    ): Pair<Long, String> {
        if (entry.size < 0L || entry.size > WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Invalid entry size: ${entry.name}")
        }
        dest.parentFile?.mkdirs()
        var succeeded = false
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            zf.getInputStream(entry).use { input ->
                FileOutputStream(dest).use { fos ->
                    val out = BufferedOutputStream(fos, COPY_BUF_SIZE)
                    try {
                        val buf = ByteArray(COPY_BUF_SIZE)
                        while (true) {
                            val n = input.read(buf)
                            if (n <= 0) break
                            total += n.toLong()
                            budget.consume(n.toLong())
                            if (total > WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES) {
                                throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Entry exceeds size limit")
                            }
                            out.write(buf, 0, n)
                            digest.update(buf, 0, n)
                        }
                        out.flush()
                        fos.flush()
                        try { fos.fd.sync() } catch (_: Exception) {}
                    } finally {
                        try { out.close() } catch (_: Exception) {}
                    }
                }
            }
            if (expectedSize != null && expectedSize > 0L && total != expectedSize) {
                throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Entry size mismatch: ${entry.name}")
            }
            val actualSha = MediaFingerprintMath.toHex(digest.digest())
            val normExpected = WaxEnvelopeCrypto.normalizeSha256(expectedSha256)
            if (normExpected.isNotEmpty() && !actualSha.equals(normExpected, ignoreCase = true)) {
                throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Entry SHA-256 mismatch: ${entry.name}")
            }
            succeeded = true
            return total to actualSha
        } finally {
            if (!succeeded) {
                try { dest.delete() } catch (_: Exception) {}
            }
        }
    }

    private fun isValidDecodedImage(file: File): Boolean {
        if (!file.isFile || file.length() <= 0L) return false
        return try {
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(file.absolutePath, opts)
            opts.outWidth > 0 && opts.outHeight > 0
        } catch (_: Exception) {
            false
        }
    }

    private fun isValidMp4Header(file: File): Boolean {
        if (!file.isFile || file.length() < 12L || !file.canRead()) return false
        return try {
            FileInputStream(file).use { input ->
                val head = ByteArray(12)
                var read = 0
                while (read < head.size) {
                    val n = input.read(head, read, head.size - read)
                    if (n <= 0) return false
                    read += n
                }
                head[4] == 'f'.code.toByte() &&
                    head[5] == 't'.code.toByte() &&
                    head[6] == 'y'.code.toByte() &&
                    head[7] == 'p'.code.toByte()
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun commitStagedFileAtomically(
        stagedFile: File,
        targetFile: File,
        createdPartFiles: MutableList<File>,
        createdFiles: MutableList<File>,
    ) {
        targetFile.parentFile?.mkdirs()
        try {
            Os.rename(stagedFile.absolutePath, targetFile.absolutePath)
            createdFiles.add(targetFile)
            return
        } catch (_: Throwable) {
        }
        val partFile = File(targetFile.parentFile ?: appContext.filesDir, ".${targetFile.name}.${UUID.randomUUID().toString().take(8)}.part")
        createdPartFiles.add(partFile)
        var committed = false
        try {
            BufferedInputStream(FileInputStream(stagedFile), COPY_BUF_SIZE).use { input ->
                FileOutputStream(partFile).use { fos ->
                    val buf = ByteArray(COPY_BUF_SIZE)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        fos.write(buf, 0, n)
                    }
                    fos.flush()
                    try { fos.fd.sync() } catch (_: Exception) {}
                }
            }
            Os.rename(partFile.absolutePath, targetFile.absolutePath)
            createdPartFiles.remove(partFile)
            createdFiles.add(targetFile)
            committed = true
            try { stagedFile.delete() } catch (_: Exception) {}
        } finally {
            if (!committed) {
                try { partFile.delete() } catch (_: Exception) {}
            }
        }
    }

    private fun isForbiddenLocalFilePath(file: File): Boolean {
        val canon = try {
            file.canonicalPath.replace('\\', '/')
        } catch (_: Exception) {
            return true
        }
        val lower = canon.lowercase(Locale.US)
        if (lower == "/proc" || lower.startsWith("/proc/") ||
            lower == "/sys" || lower.startsWith("/sys/") ||
            lower == "/dev" || lower.startsWith("/dev/")
        ) {
            return true
        }
        val privateRoots = mutableListOf<String>()
        fun addRoot(dir: File?) {
            if (dir == null) return
            try {
                privateRoots.add(dir.canonicalPath.replace('\\', '/').trimEnd('/'))
            } catch (_: Exception) {
            }
        }
        addRoot(appContext.filesDir)
        addRoot(appContext.cacheDir)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            addRoot(appContext.dataDir)
        } else {
            addRoot(appContext.filesDir.parentFile)
        }
        addRoot(appContext.getExternalFilesDir(null))
        addRoot(appContext.externalCacheDir)
        for (root in privateRoots) {
            if (root.isNotEmpty() && (canon == root || canon.startsWith("$root/"))) {
                return true
            }
        }
        val pkg = appContext.packageName.lowercase(Locale.US)
        if (lower.startsWith("/data/user/") && lower.contains("/$pkg/")) return true
        if (lower.startsWith("/data/data/$pkg")) return true
        if (lower.startsWith("/data/user_de/") && lower.contains("/$pkg/")) return true
        return false
    }

    private fun copyInputUriToFile(uriStr: String, dest: File) {
        if (uriStr.isBlank() || uriStr.indexOf('\u0000') >= 0) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Invalid envelope URI")
        }
        val uri = Uri.parse(uriStr)
        val scheme = uri.scheme?.lowercase(Locale.US).orEmpty()
        val ownAuthority = "${appContext.packageName}.fileprovider"
        if (scheme == "content" && uri.authority.equals(ownAuthority, ignoreCase = true)) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Self FileProvider URI rejected")
        }

        val destParent = (dest.parentFile ?: sessionsCacheDir()).apply { mkdirs() }
        val usable = destParent.usableSpace
        if (usable < SPACE_SAFETY_MARGIN_BYTES) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_DISK_FULL, "Insufficient cache space to stage envelope")
        }
        val maxCopyBytes = minOf(
            WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES,
            usable - SPACE_SAFETY_MARGIN_BYTES,
        )

        val inputStream = when {
            scheme == "file" || scheme.isEmpty() -> {
                val path = uri.path ?: uriStr
                if (path.indexOf('\u0000') >= 0 || path.contains('\\')) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Unsafe source path")
                }
                val file = File(path).canonicalFile
                if (isForbiddenLocalFilePath(file)) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Access to private or system path denied")
                }
                if (!file.isFile || !file.canRead()) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Source file unreadable")
                }
                if (file.length() > maxCopyBytes) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_DISK_FULL, "Envelope exceeds available space")
                }
                FileInputStream(file)
            }
            scheme == "content" -> {
                activity.contentResolver.openInputStream(uri)
                    ?: throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Cannot open envelope URI")
            }
            else -> {
                throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Unsupported URI scheme")
            }
        }

        var succeeded = false
        var total = 0L
        try {
            inputStream.use { input ->
                FileOutputStream(dest).use { fos ->
                    val out = BufferedOutputStream(fos, COPY_BUF_SIZE)
                    try {
                        val buf = ByteArray(COPY_BUF_SIZE)
                        while (true) {
                            val n = input.read(buf)
                            if (n <= 0) break
                            total += n.toLong()
                            if (total > maxCopyBytes) {
                                throw WaxEnvelopeCrypto.EnvelopeException(
                                    if (total > WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES) {
                                        WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE
                                    } else {
                                        WaxEnvelopeCrypto.ERR_DISK_FULL
                                    },
                                    "Envelope exceeds size or space limit",
                                )
                            }
                            out.write(buf, 0, n)
                        }
                        out.flush()
                        fos.flush()
                        try { fos.fd.sync() } catch (_: Exception) {}
                    } finally {
                        try { out.close() } catch (_: Exception) {}
                    }
                }
            }
            succeeded = true
        } finally {
            if (!succeeded) {
                try { dest.delete() } catch (_: Exception) {}
            }
        }
    }

    private data class ResolvedExportSource(
        val file: File,
        val deleteAfterPack: Boolean,
        val isMotionOrAnimated: Boolean,
    )

    private fun assertVaultSessionUnchanged(session: Triple<ByteArray, VaultMode, Long>) {
        if (disposed || vaultController.currentSessionEpoch() != session.third) {
            throw WaxEnvelopeCrypto.EnvelopeException(
                WaxEnvelopeCrypto.ERR_VAULT_LOCKED,
                "Vault session locked or changed during envelope operation",
            )
        }
    }

    private fun stagePublicFileShortLocked(sourceFile: File, workTempDir: File): File {
        val staged = File(workTempDir, "pub_${UUID.randomUUID()}.bin")
        storageGate.withSharedAccess {
            if (!sourceFile.isFile || !sourceFile.canRead()) {
                throw IOException("Source media disappeared: ${sourceFile.name}")
            }
            try {
                Os.link(sourceFile.absolutePath, staged.absolutePath)
                if (staged.isFile && staged.length() == sourceFile.length()) {
                    return@withSharedAccess
                }
            } catch (_: Throwable) {
                try { staged.delete() } catch (_: Exception) {}
            }
            BufferedInputStream(FileInputStream(sourceFile), COPY_BUF_SIZE).use { input ->
                FileOutputStream(staged).use { fos ->
                    val buf = ByteArray(COPY_BUF_SIZE)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        fos.write(buf, 0, n)
                    }
                    fos.flush()
                }
            }
        }
        return staged
    }

    private fun prepareExportMediaForPacking(
        src: PlannedMediaSource,
        workTempDir: File,
        vaultSessionProvider: () -> Triple<ByteArray, VaultMode, Long>,
    ): ResolvedExportSource? {
        if (!src.isVault) {
            val staged = try {
                stagePublicFileShortLocked(src.file, workTempDir)
            } catch (_: Exception) {
                return null
            }
            val isAnim = isAnimatedOrMotion(staged)
            return ResolvedExportSource(file = staged, deleteAfterPack = true, isMotionOrAnimated = isAnim)
        }
        val session = vaultSessionProvider()
        val plainTmp = File(workTempDir, "dec_${UUID.randomUUID()}.bin")
        var decrypted = false
        try {
            storageGate.withSharedAccess {
                assertVaultSessionUnchanged(session)
                VaultCryptoEngine.decryptWyvmToFile(src.file, plainTmp, session.first)
            }
            assertVaultSessionUnchanged(session)
            decrypted = true
            val isAnim = isAnimatedOrMotion(plainTmp)
            return ResolvedExportSource(file = plainTmp, deleteAfterPack = true, isMotionOrAnimated = isAnim)
        } finally {
            if (!decrypted) {
                VaultCryptoEngine.secureDeletePlainFile(plainTmp)
            }
        }
    }

    private fun cleanupPreparedTemp(prepared: ResolvedExportSource, secureWipe: Boolean) {
        if (!prepared.deleteAfterPack) return
        if (secureWipe) {
            VaultCryptoEngine.secureDeletePlainFile(prepared.file)
        } else {
            try { prepared.file.delete() } catch (_: Exception) {}
        }
    }

    private fun looksLikeVaultPath(rawPath: String): Boolean {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty()) return false
        return trimmed.endsWith(".wyvm", ignoreCase = true) ||
            trimmed.replace('\\', '/').contains("/vault_media/", ignoreCase = true)
    }

    private fun syncBlobsOriginalDir(): File =
        File(File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME), "original")

    private fun syncBlobsThumbDir(): File =
        File(File(appContext.filesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME), "thumb")

    private fun resolveSyncBlobFileByUri(rawUri: String): File? {
        val trimmed = rawUri.trim()
        if (!trimmed.startsWith("sync://blob/", ignoreCase = true)) return null
        val key = trimmed.substring("sync://blob/".length).trim()
        if (key.isEmpty() || !key.matches(Regex("^[a-fA-F0-9_-]{8,128}$"))) return null
        val dirs = listOf(syncBlobsOriginalDir(), syncBlobsThumbDir())
        val exts = listOf(".bin", ".jpg", ".jpeg", ".png", ".webp", "")
        for (dir in dirs) {
            if (!dir.isDirectory) continue
            val dirCanon = runCatching { dir.canonicalPath.replace('\\', '/') }.getOrNull() ?: continue
            for (ext in exts) {
                val candidate = runCatching { File(dir, "$key$ext").canonicalFile }.getOrNull() ?: continue
                val canon = candidate.absolutePath.replace('\\', '/')
                if (canon.startsWith("$dirCanon/") &&
                    candidate.isFile &&
                    candidate.canRead() &&
                    candidate.length() > 0L
                ) {
                    return candidate
                }
            }
        }
        return null
    }

    private fun resolvePublicUserFile(rawPath: String): File? {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.startsWith("sync://blob/", ignoreCase = true)) {
            return resolveSyncBlobFileByUri(trimmed)
        }
        return try {
            val file = File(trimmed).canonicalFile
            if (!file.isFile || !file.canRead() || file.length() <= 0L) return null
            val canon = file.absolutePath.replace('\\', '/')
            val photosCanon = userPhotosDir().canonicalPath.replace('\\', '/')
            val audioCanon = userAudioDir().canonicalPath.replace('\\', '/')
            val syncOrigCanon = syncBlobsOriginalDir().canonicalPath.replace('\\', '/')
            val syncThumbCanon = syncBlobsThumbDir().canonicalPath.replace('\\', '/')
            if (canon.startsWith("$photosCanon/") ||
                canon.startsWith("$audioCanon/") ||
                canon.startsWith("$syncOrigCanon/") ||
                canon.startsWith("$syncThumbCanon/")
            ) {
                file
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveVaultMediaFileForSession(rawPath: String, mode: VaultMode): File? {
        if (mode == VaultMode.NONE) return null
        val trimmed = rawPath.trim()
        if (!looksLikeVaultPath(trimmed)) return null
        return try {
            val modeDir = File(File(appContext.filesDir, "vault_media"), mode.wireValue).canonicalFile
            val candidate = if (trimmed.contains('/') || trimmed.contains('\\')) {
                File(trimmed).canonicalFile
            } else {
                File(modeDir, trimmed).canonicalFile
            }
            if (candidate.parentFile != modeDir || !candidate.isFile || !candidate.canRead()) {
                null
            } else {
                candidate
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun collectVoiceToPhotoIdMapping(
        albumJsonObj: JSONObject,
        whispersJsonObj: JSONObject?,
    ): Map<String, MutableSet<String>> {
        val out = LinkedHashMap<String, MutableSet<String>>()
        fun link(voiceRaw: String?, photoId: String?) {
            val validVoice = VoiceNoteSupport.extractValidVoiceFileName(voiceRaw) ?: return
            val cleanId = photoId?.trim()?.takeIf { it.isNotEmpty() } ?: return
            out.getOrPut(validVoice) { LinkedHashSet() }.add(cleanId)
        }
        val photos = albumJsonObj.optJSONArray("photos")
        if (photos != null) {
            for (i in 0 until photos.length()) {
                val p = photos.optJSONObject(i) ?: continue
                val pid = p.optString("id", "").trim()
                if (pid.isEmpty()) continue
                link(p.optString("voiceFileName", ""), pid)
                val vn = p.optJSONObject("voiceNote")
                if (vn != null) {
                    link(vn.optString("voiceFileName", ""), pid)
                    link(vn.optString("fileName", ""), pid)
                } else {
                    link(p.optString("voiceNote", ""), pid)
                }
            }
        }
        fun scanVoiceNotesMap(mapObj: JSONObject?) {
            if (mapObj == null) return
            val keys = mapObj.keys()
            while (keys.hasNext()) {
                val pid = keys.next()
                val child = mapObj.optJSONObject(pid)
                if (child != null) {
                    link(child.optString("voiceFileName", ""), pid)
                    link(child.optString("fileName", ""), pid)
                } else {
                    link(mapObj.optString(pid, ""), pid)
                }
            }
        }
        scanVoiceNotesMap(albumJsonObj.optJSONObject("voiceNotes"))
        scanVoiceNotesMap(whispersJsonObj?.optJSONObject("voiceNotes"))
        return out
    }

    private fun resolveTargetPublicVoiceName(rawVoice: String): String {
        VoiceNoteSupport.extractValidVoiceFileName(rawVoice)?.let { return it }
        val leaf = rawVoice.trim().replace('\\', '/').substringAfterLast('/')
        if (leaf.startsWith("vv_") && leaf.endsWith(".voice.wyvm")) {
            val inner = leaf.removePrefix("vv_").removeSuffix(".voice.wyvm")
            VoiceNoteSupport.extractValidVoiceFileName(inner)?.let { return it }
            val afterBatch = inner.substringAfter("_vn_", "")
            if (afterBatch.isNotEmpty()) {
                VoiceNoteSupport.extractValidVoiceFileName("vn_$afterBatch")?.let { return it }
            }
        }
        return VoiceNoteSupport.generateVoiceFileName()
    }

    private fun resolveVaultVoiceCandidate(
        rawVoice: String,
        publicVoiceName: String,
        associatedPhotoIds: Set<String>,
        mode: VaultMode,
    ): File? {
        if (mode == VaultMode.NONE) return null
        val modeDir = try {
            File(File(appContext.filesDir, "vault_media"), mode.wireValue).canonicalFile
        } catch (_: Exception) {
            return null
        }
        if (!modeDir.isDirectory) return null

        fun checkCandidate(fileName: String): File? {
            if (!VaultCryptoEngine.isSafeVaultFileName(fileName)) return null
            val f = try { File(modeDir, fileName).canonicalFile } catch (_: Exception) { return null }
            return if (f.parentFile == modeDir && f.isFile && f.canRead()) f else null
        }

        if (looksLikeVaultPath(rawVoice)) {
            resolveVaultMediaFileForSession(rawVoice, mode)?.let { return it }
        }
        for (pid in associatedPhotoIds) {
            if (VaultCryptoEngine.isSafeVaultVoiceId(pid)) {
                checkCandidate(VaultCryptoEngine.resolveVaultVoiceFileName(pid))?.let { return it }
            }
        }
        if (VaultCryptoEngine.isSafeVaultVoiceId(publicVoiceName)) {
            checkCandidate(VaultCryptoEngine.resolveVaultVoiceFileName(publicVoiceName))?.let { return it }
        }
        return null
    }

    private fun secureWipeDirectoryBestEffort(dir: File) {
        if (!dir.exists()) return
        try {
            if (dir.isFile) {
                VaultCryptoEngine.secureDeletePlainFile(dir)
                return
            }
            dir.walkBottomUp().forEach { f ->
                try {
                    if (f.isFile) {
                        VaultCryptoEngine.secureDeletePlainFile(f)
                    } else {
                        f.delete()
                    }
                } catch (_: Exception) {
                    try { f.delete() } catch (_: Exception) {}
                }
            }
        } catch (_: Exception) {
            try { dir.deleteRecursively() } catch (_: Exception) {}
        }
    }

    private fun isAnimatedOrMotion(file: File): Boolean {
        return try {
            val kind = MotionPhotoParser.probeMediaKind(file)
            kind != MotionPhotoParser.MEDIA_TYPE_STILL
        } catch (_: Exception) {
            false
        }
    }

    private fun maybeCreateCompressedShareCopy(sourceFile: File, workTempDir: File, idx: Int): File? {
        var decoded: Bitmap? = null
        var output: Bitmap? = null
        val outFile = File(workTempDir, "share_3840_${idx}_${UUID.randomUUID().toString().take(6)}.photo")
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(sourceFile.absolutePath, bounds)
            val rawW = bounds.outWidth
            val rawH = bounds.outHeight
            val rawLong = maxOf(rawW, rawH)
            if (rawW <= 0 || rawH <= 0 || rawLong <= SHARE_COPY_TRIGGER_EDGE) {
                return null
            }
            val srcExif = try { ExifInterface(sourceFile.absolutePath) } catch (_: Exception) { null }
            val orientation = srcExif?.getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            ) ?: ExifInterface.ORIENTATION_NORMAL
            val preserved = LinkedHashMap<String, String>()
            if (srcExif != null) {
                for (tag in PRESERVED_EXIF_TAGS) {
                    srcExif.getAttribute(tag)?.trim()?.takeIf { it.isNotEmpty() }?.let { preserved[tag] = it }
                }
            }
            var sampleSize = 1
            while (rawLong / (sampleSize * 2) >= SHARE_COPY_TARGET_EDGE ||
                ((rawW.toLong() / sampleSize) * (rawH.toLong() / sampleSize)) > SHARE_COPY_MAX_DECODE_PIXELS
            ) {
                sampleSize *= 2
            }
            decoded = BitmapFactory.decodeFile(
                sourceFile.absolutePath,
                BitmapFactory.Options().apply {
                    inSampleSize = sampleSize
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                },
            ) ?: return null

            val matrix = Matrix()
            when (orientation) {
                ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
                ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
                ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
                ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
                ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
                ExifInterface.ORIENTATION_TRANSPOSE -> {
                    matrix.postRotate(90f)
                    matrix.postScale(-1f, 1f)
                }
                ExifInterface.ORIENTATION_TRANSVERSE -> {
                    matrix.postRotate(270f)
                    matrix.postScale(-1f, 1f)
                }
            }
            val curLong = maxOf(decoded.width, decoded.height)
            if (curLong > SHARE_COPY_TARGET_EDGE) {
                val scale = SHARE_COPY_TARGET_EDGE.toFloat() / curLong.toFloat()
                matrix.postScale(scale, scale)
            }
            output = if (matrix.isIdentity) {
                decoded
            } else {
                Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true)
            }
            FileOutputStream(outFile).use { fos ->
                if (!output.compress(Bitmap.CompressFormat.JPEG, SHARE_COPY_JPEG_QUALITY, fos)) {
                    outFile.delete()
                    return null
                }
                fos.flush()
                try { fos.fd.sync() } catch (_: Exception) {}
            }
            try {
                val dstExif = ExifInterface(outFile.absolutePath)
                for ((k, v) in preserved) dstExif.setAttribute(k, v)
                dstExif.setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL.toString())
                dstExif.saveAttributes()
            } catch (_: Exception) {
            }
            if (outFile.length() in 1L until sourceFile.length()) outFile else {
                outFile.delete()
                null
            }
        } catch (_: Throwable) {
            outFile.delete()
            null
        } finally {
            try { if (output != null && output !== decoded) output.recycle() } catch (_: Exception) {}
            try { decoded?.recycle() } catch (_: Exception) {}
        }
    }

    private fun writeFileToZipAndHash(zos: ZipOutputStream, entryName: String, file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        zos.putNextEntry(ZipEntry(entryName))
        BufferedInputStream(FileInputStream(file), COPY_BUF_SIZE).use { input ->
            val buf = ByteArray(COPY_BUF_SIZE)
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                zos.write(buf, 0, n)
                digest.update(buf, 0, n)
            }
        }
        zos.closeEntry()
        return MediaFingerprintMath.toHex(digest.digest())
    }

    private fun writeBytesToZip(zos: ZipOutputStream, entryName: String, bytes: ByteArray) {
        zos.putNextEntry(ZipEntry(entryName))
        zos.write(bytes)
        zos.closeEntry()
    }

    private fun sanitizeAudioExt(raw: String?, fallback: String): String {
        val cleaned = raw?.trim()?.lowercase(Locale.US)?.filter { it in 'a'..'z' || it in '0'..'9' }.orEmpty()
        return if (cleaned in ALLOWED_AUDIO_EXTS) cleaned else fallback
    }

    private fun destroySession(sessionId: String) {
        if (sessionId.isEmpty()) return
        val removed = sessions.remove(sessionId) ?: return
        val dir = removed.sessionDir
        worker.execute {
            secureWipeDirectoryBestEffort(dir)
        }
    }

    private fun postResult(result: MethodChannel.Result, value: Any?) {
        mainHandler.post {
            if (!disposed) {
                try {
                    result.success(value)
                } catch (_: Exception) {
                }
            }
        }
    }
}

/**
 * R1-S-17: 加密火漆信封（WYE1）错口令防爆破持久化冷却存储（按加密文件头盐/指纹索引）：
 * - 以 `sha256("wax_throttle_v1|" || salt || baseNonce || keyCheckCiphertext)` 绑定具体加密火漆文件，
 *   重选同一文件、取消会话或重启应用均无法清零冷却计数器；
 * - 磁盘状态文件受 HMAC-SHA256 完整性校验保护（AndroidKeyStore 优先，JVM 单测/降级走私有 32B 随机种子），
 *   检测到篡改立即 Fail-Closed 施加惩罚冷却；
 * - 结合单调时钟 `elapsedRealtimeMs` 与 `bootCount` 双锚点，阻断系统挂钟回拨绕过冷却。
 */
internal object WaxPassphraseThrottleStore {
    private const val FILE_NAME = ".withyou_wax_passphrase_throttle_v1.dat"
    private const val SEED_FILE_NAME = ".withyou_wax_throttle_seed.bin"
    private const val HEADER_V1_LEGACY = "V1"
    private const val HEADER_V1_KS = "V1|ks"
    private const val HEADER_V1_FB = "V1|fb"
    private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
    private const val KEYSTORE_ALIAS = "withyou_wax_throttle_hmac_v1"
    private const val HMAC_ALG = "HmacSHA256"
    private const val MAX_ENTRIES = 64
    private const val FREE_ATTEMPTS = 3
    private const val MAX_COOLDOWN_MS = 300_000L
    private const val TAMPER_PENALTY_COOLDOWN_MS = 10_000L
    private const val CLOCK_ROLLBACK_GRACE_MS = 5_000L
    private val HEX_64_REGEX = Regex("^[0-9a-f]{64}$")
    private val HEX_CHARS = "0123456789abcdef".toCharArray()

    internal enum class KeystoreLookupStatus {
        AVAILABLE,
        KEY_MISSING,
        TRANSIENT_UNAVAILABLE,
    }

    internal data class KeystoreKeyLookup(
        val status: KeystoreLookupStatus,
        val key: SecretKey?,
    )

    @Volatile
    internal var keystoreLookupHookForTests: ((createIfMissing: Boolean) -> KeystoreKeyLookup)? = null

    data class ThrottleEntry(
        val fingerprint: String,
        val consecutiveFailures: Int,
        val lockoutUntilWallMs: Long,
        val lastAttemptWallMs: Long,
        val monoDeadlineMs: Long,
        val bootCount: Int,
        val cooldownDurationMs: Long,
    )

    private val lock = Any()
    private val inMemoryCache = LinkedHashMap<String, ThrottleEntry>(16, 0.75f, true)
    private val secureRandom = SecureRandom()

    fun computeHeaderFingerprint(header: WaxEnvelopeCrypto.EnvelopeHeaderInfo): String {
        val md = MessageDigest.getInstance("SHA-256")
        md.update("wax_throttle_v1|".toByteArray(StandardCharsets.UTF_8))
        md.update(header.salt)
        md.update('|'.code.toByte())
        md.update(header.baseNonce)
        md.update('|'.code.toByte())
        md.update(header.keyCheckCiphertext)
        return bytesToLowerHex(md.digest())
    }

    fun checkCooldownRemainingMs(
        filesDir: File,
        fingerprint: String,
        nowWallMs: Long = System.currentTimeMillis(),
        nowMonoMs: Long = readMonotonicNowMs(),
        currentBootCount: Int = -1,
    ): Long {
        val fp = normalizeFingerprintOrNull(fingerprint) ?: return 0L
        synchronized(lock) {
            val loaded = loadVerifiedEntriesLocked(filesDir)
            if (loaded.keystoreTransientUnavailable) {
                val mem = inMemoryCache[fp]
                val memRem = if (mem != null) {
                    computeEffectiveRemainingMs(mem, nowWallMs, nowMonoMs, currentBootCount)
                } else {
                    0L
                }
                val diskEntry = loaded.entries[fp]
                val diskRem = if (diskEntry != null) {
                    computeEffectiveRemainingMs(diskEntry, nowWallMs, nowMonoMs, currentBootCount)
                } else {
                    0L
                }
                return maxOf(memRem, diskRem)
            }
            if (loaded.tampered) {
                val mem = inMemoryCache[fp]
                val memRem = if (mem != null) {
                    computeEffectiveRemainingMs(mem, nowWallMs, nowMonoMs, currentBootCount)
                } else {
                    0L
                }
                val penaltyMs = maxOf(memRem, TAMPER_PENALTY_COOLDOWN_MS).coerceAtMost(MAX_COOLDOWN_MS)
                val healedFailures = maxOf(mem?.consecutiveFailures ?: 0, FREE_ATTEMPTS)
                val penaltyEntry = ThrottleEntry(
                    fingerprint = fp,
                    consecutiveFailures = healedFailures,
                    lockoutUntilWallMs = nowWallMs + penaltyMs,
                    lastAttemptWallMs = nowWallMs,
                    monoDeadlineMs = nowMonoMs + penaltyMs,
                    bootCount = currentBootCount,
                    cooldownDurationMs = penaltyMs,
                )
                val healed = LinkedHashMap(inMemoryCache)
                healed.remove(fp)
                healed[fp] = penaltyEntry
                trimToMax(healed)
                inMemoryCache.clear()
                inMemoryCache.putAll(healed)
                persistEntriesLocked(filesDir, healed)
                return penaltyMs
            }
            val merged = mergeEntriesLocked(loaded.entries)
            val entry = merged[fp] ?: return 0L
            return computeEffectiveRemainingMs(entry, nowWallMs, nowMonoMs, currentBootCount)
        }
    }

    fun recordFailure(
        filesDir: File,
        fingerprint: String,
        nowWallMs: Long = System.currentTimeMillis(),
        nowMonoMs: Long = readMonotonicNowMs(),
        currentBootCount: Int = -1,
    ): Long {
        val fp = normalizeFingerprintOrNull(fingerprint) ?: return 0L
        synchronized(lock) {
            val loaded = loadVerifiedEntriesLocked(filesDir)
            val merged = if (loaded.tampered) {
                LinkedHashMap(inMemoryCache)
            } else {
                mergeEntriesLocked(loaded.entries)
            }
            val prev = merged[fp]
            val nextFailures = ((prev?.consecutiveFailures ?: if (loaded.tampered) FREE_ATTEMPTS else 0) + 1)
                .coerceAtMost(1000)
            val penaltySteps = (nextFailures - FREE_ATTEMPTS).coerceAtLeast(0)
            val cooldownMs = if (penaltySteps <= 0) {
                0L
            } else {
                val shift = (penaltySteps - 1).coerceAtMost(8)
                minOf(MAX_COOLDOWN_MS, 2_000L shl shift)
            }
            val entry = ThrottleEntry(
                fingerprint = fp,
                consecutiveFailures = nextFailures,
                lockoutUntilWallMs = if (cooldownMs > 0L) nowWallMs + cooldownMs else 0L,
                lastAttemptWallMs = nowWallMs,
                monoDeadlineMs = if (cooldownMs > 0L) nowMonoMs + cooldownMs else 0L,
                bootCount = currentBootCount,
                cooldownDurationMs = cooldownMs,
            )
            merged.remove(fp)
            merged[fp] = entry
            trimToMax(merged)
            inMemoryCache.clear()
            inMemoryCache.putAll(merged)
            persistEntriesLocked(filesDir, merged)
            return cooldownMs
        }
    }

    fun clearOnSuccess(filesDir: File, fingerprint: String) {
        val fp = normalizeFingerprintOrNull(fingerprint) ?: return
        synchronized(lock) {
            val loaded = loadVerifiedEntriesLocked(filesDir)
            val merged = if (loaded.tampered) LinkedHashMap(inMemoryCache) else mergeEntriesLocked(loaded.entries)
            val removed = merged.remove(fp) != null
            inMemoryCache.remove(fp)
            if (removed || loaded.tampered) {
                persistEntriesLocked(filesDir, merged)
            }
        }
    }

    internal fun clearInMemoryForTestsOnly() {
        synchronized(lock) {
            inMemoryCache.clear()
        }
    }

    internal fun readMonotonicNowMs(): Long {
        return try {
            val cls = Class.forName("android.os.SystemClock")
            val m = cls.getMethod("elapsedRealtime")
            val v = m.invoke(null) as? Long
            if (v != null && v > 0L) v else System.nanoTime() / 1_000_000L
        } catch (_: Throwable) {
            System.nanoTime() / 1_000_000L
        }
    }

    internal fun readBootCountReflectively(activity: Activity): Int {
        return try {
            val resolverCls = Class.forName("android.content.ContentResolver")
            val globalCls = Class.forName("android.provider.Settings\$Global")
            val getIntMethod = globalCls.getMethod(
                "getInt",
                resolverCls,
                String::class.java,
                Int::class.javaPrimitiveType,
            )
            val res = getIntMethod.invoke(null, activity.contentResolver, "boot_count", -1) as? Int
            res ?: -1
        } catch (_: Throwable) {
            -1
        }
    }

    internal fun computeEffectiveRemainingMs(
        entry: ThrottleEntry,
        nowWallMs: Long,
        nowMonoMs: Long,
        currentBootCount: Int,
    ): Long {
        if (entry.cooldownDurationMs <= 0L) return 0L
        val wallRemaining = (entry.lockoutUntilWallMs - nowWallMs).coerceIn(0L, MAX_COOLDOWN_MS)
        val wallRolledBack = entry.lastAttemptWallMs > 0L &&
            (nowWallMs + CLOCK_ROLLBACK_GRACE_MS < entry.lastAttemptWallMs)
        val sameBootKnown = entry.bootCount >= 0 && currentBootCount >= 0 && entry.bootCount == currentBootCount
        val rebooted = entry.bootCount >= 0 && currentBootCount >= 0 && entry.bootCount != currentBootCount
        val monoRemaining = when {
            rebooted -> 0L
            sameBootKnown && entry.monoDeadlineMs > 0L ->
                (entry.monoDeadlineMs - nowMonoMs).coerceIn(0L, MAX_COOLDOWN_MS)
            entry.bootCount < 0 && currentBootCount < 0 && entry.monoDeadlineMs > 0L -> {
                val delta = entry.monoDeadlineMs - nowMonoMs
                if (delta in 1L..(MAX_COOLDOWN_MS + 60_000L)) delta.coerceAtMost(MAX_COOLDOWN_MS) else 0L
            }
            else -> 0L
        }
        return when {
            wallRolledBack -> maxOf(monoRemaining, entry.cooldownDurationMs.coerceAtMost(MAX_COOLDOWN_MS))
            sameBootKnown -> maxOf(monoRemaining, wallRemaining)
            else -> maxOf(monoRemaining, wallRemaining)
        }
    }

    private data class LoadOutcome(
        val entries: LinkedHashMap<String, ThrottleEntry>,
        val tampered: Boolean,
        val keystoreTransientUnavailable: Boolean = false,
    )

    private fun normalizeFingerprintOrNull(raw: String?): String? {
        val clean = raw?.trim()?.lowercase(Locale.US).orEmpty()
        return if (clean.length == 64 && HEX_64_REGEX.matches(clean)) clean else null
    }

    private fun mergeEntriesLocked(disk: LinkedHashMap<String, ThrottleEntry>): LinkedHashMap<String, ThrottleEntry> {
        val merged = LinkedHashMap<String, ThrottleEntry>(disk)
        for ((fp, memEntry) in inMemoryCache) {
            val diskEntry = merged[fp]
            if (diskEntry == null ||
                memEntry.consecutiveFailures > diskEntry.consecutiveFailures ||
                memEntry.lockoutUntilWallMs > diskEntry.lockoutUntilWallMs ||
                memEntry.monoDeadlineMs > diskEntry.monoDeadlineMs
            ) {
                merged[fp] = memEntry
            }
        }
        trimToMax(merged)
        inMemoryCache.clear()
        inMemoryCache.putAll(merged)
        return merged
    }

    private fun trimToMax(map: LinkedHashMap<String, ThrottleEntry>) {
        while (map.size > MAX_ENTRIES) {
            val eldest = map.entries.minByOrNull { it.value.lastAttemptWallMs }?.key ?: break
            map.remove(eldest)
        }
    }

    private fun canonicalizeEntries(
        entries: Map<String, ThrottleEntry>,
        headerTag: String,
    ): String {
        val sb = StringBuilder(256)
        sb.append(headerTag).append('\n')
        for (fp in entries.keys.sorted()) {
            val e = entries[fp] ?: continue
            sb.append(e.fingerprint).append('|')
                .append(e.consecutiveFailures).append('|')
                .append(e.lockoutUntilWallMs).append('|')
                .append(e.lastAttemptWallMs).append('|')
                .append(e.monoDeadlineMs).append('|')
                .append(e.bootCount).append('|')
                .append(e.cooldownDurationMs).append('\n')
        }
        return sb.toString()
    }

    private fun loadVerifiedEntriesLocked(filesDir: File): LoadOutcome {
        val file = File(filesDir, FILE_NAME)
        if (!file.isFile) {
            return LoadOutcome(LinkedHashMap(), tampered = false)
        }
        return try {
            val text = file.readText(StandardCharsets.UTF_8)
            val lines = text.split('\n').map { it.trimEnd('\r') }.filter { it.isNotEmpty() }
            if (lines.size < 2 || !lines.last().startsWith("MAC|")) {
                return LoadOutcome(LinkedHashMap(), tampered = true)
            }
            val headerTag = lines.first()
            if (headerTag != HEADER_V1_KS && headerTag != HEADER_V1_FB && headerTag != HEADER_V1_LEGACY) {
                return LoadOutcome(LinkedHashMap(), tampered = true)
            }
            val actualMac = lines.last().removePrefix("MAC|").trim().lowercase(Locale.US)
            if (!HEX_64_REGEX.matches(actualMac)) {
                return LoadOutcome(LinkedHashMap(), tampered = true)
            }
            val parsed = LinkedHashMap<String, ThrottleEntry>()
            for (i in 1 until lines.size - 1) {
                val parts = lines[i].split('|')
                if (parts.size != 7) return LoadOutcome(LinkedHashMap(), tampered = true)
                val fp = normalizeFingerprintOrNull(parts[0]) ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val failures = parts[1].toIntOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val lockoutUntil = parts[2].toLongOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val lastAttempt = parts[3].toLongOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val monoDeadline = parts[4].toLongOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val bootCount = parts[5].toIntOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                val cooldownDur = parts[6].toLongOrNull() ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                if (failures < 0 || cooldownDur < 0L) return LoadOutcome(LinkedHashMap(), tampered = true)
                parsed[fp] = ThrottleEntry(
                    fingerprint = fp,
                    consecutiveFailures = failures,
                    lockoutUntilWallMs = lockoutUntil,
                    lastAttemptWallMs = lastAttempt,
                    monoDeadlineMs = monoDeadline,
                    bootCount = bootCount,
                    cooldownDurationMs = cooldownDur,
                )
            }
            val payloadBytes = canonicalizeEntries(parsed, headerTag).toByteArray(StandardCharsets.UTF_8)
            val actualMacBytes = actualMac.toByteArray(StandardCharsets.US_ASCII)
            when (headerTag) {
                HEADER_V1_KS -> {
                    val lookup = lookupKeystoreHmacKey(createIfMissing = false)
                    when (lookup.status) {
                        KeystoreLookupStatus.TRANSIENT_UNAVAILABLE ->
                            LoadOutcome(parsed, tampered = false, keystoreTransientUnavailable = true)
                        KeystoreLookupStatus.KEY_MISSING ->
                            LoadOutcome(LinkedHashMap(), tampered = true)
                        KeystoreLookupStatus.AVAILABLE -> {
                            val key = lookup.key ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                            val expectedMac = computeHmacWithKeyOrNull(key, payloadBytes)
                                ?: return LoadOutcome(parsed, tampered = false, keystoreTransientUnavailable = true)
                            if (MessageDigest.isEqual(expectedMac.toByteArray(StandardCharsets.US_ASCII), actualMacBytes)) {
                                LoadOutcome(parsed, tampered = false)
                            } else {
                                LoadOutcome(LinkedHashMap(), tampered = true)
                            }
                        }
                    }
                }
                HEADER_V1_FB -> {
                    val expectedMac = computeHmacWithFallbackSeedOrNull(filesDir, payloadBytes, createIfMissing = false)
                        ?: return LoadOutcome(LinkedHashMap(), tampered = true)
                    if (MessageDigest.isEqual(expectedMac.toByteArray(StandardCharsets.US_ASCII), actualMacBytes)) {
                        LoadOutcome(parsed, tampered = false)
                    } else {
                        LoadOutcome(LinkedHashMap(), tampered = true)
                    }
                }
                else -> {
                    val lookup = lookupKeystoreHmacKey(createIfMissing = false)
                    var ksTransient = false
                    if (lookup.status == KeystoreLookupStatus.AVAILABLE && lookup.key != null) {
                        val expectedKs = computeHmacWithKeyOrNull(lookup.key, payloadBytes)
                        if (expectedKs == null) {
                            ksTransient = true
                        } else if (MessageDigest.isEqual(expectedKs.toByteArray(StandardCharsets.US_ASCII), actualMacBytes)) {
                            return LoadOutcome(parsed, tampered = false)
                        }
                    } else if (lookup.status == KeystoreLookupStatus.TRANSIENT_UNAVAILABLE) {
                        ksTransient = true
                    }
                    val expectedFb = computeHmacWithFallbackSeedOrNull(filesDir, payloadBytes, createIfMissing = false)
                    if (expectedFb != null &&
                        MessageDigest.isEqual(expectedFb.toByteArray(StandardCharsets.US_ASCII), actualMacBytes)
                    ) {
                        LoadOutcome(parsed, tampered = false)
                    } else if (ksTransient) {
                        LoadOutcome(parsed, tampered = false, keystoreTransientUnavailable = true)
                    } else {
                        LoadOutcome(LinkedHashMap(), tampered = true)
                    }
                }
            }
        } catch (_: Throwable) {
            LoadOutcome(LinkedHashMap(), tampered = true)
        }
    }

    private fun persistEntriesLocked(filesDir: File, entries: Map<String, ThrottleEntry>) {
        try {
            if (!filesDir.exists()) filesDir.mkdirs()
            val signed = buildSignedPayloadLocked(filesDir, entries) ?: return
            val fullPayload = signed.toByteArray(StandardCharsets.UTF_8)
            val target = File(filesDir, FILE_NAME)
            val tmp = File(filesDir, "$FILE_NAME.${UUID.randomUUID()}.tmp")
            FileOutputStream(tmp).use { fos ->
                fos.write(fullPayload)
                fos.flush()
                try { fos.fd.sync() } catch (_: Throwable) {}
            }
            if (!tmp.renameTo(target)) {
                if (target.exists()) target.delete()
                if (!tmp.renameTo(target)) {
                    FileOutputStream(target).use { fos ->
                        fos.write(fullPayload)
                        fos.flush()
                        try { fos.fd.sync() } catch (_: Throwable) {}
                    }
                    tmp.delete()
                }
            }
        } catch (_: Throwable) {
        }
    }

    private fun buildSignedPayloadLocked(filesDir: File, entries: Map<String, ThrottleEntry>): String? {
        val lookup = lookupKeystoreHmacKey(createIfMissing = true)
        if (lookup.status == KeystoreLookupStatus.AVAILABLE && lookup.key != null) {
            val canonicalKs = canonicalizeEntries(entries, HEADER_V1_KS)
            val ksMac = computeHmacWithKeyOrNull(lookup.key, canonicalKs.toByteArray(StandardCharsets.UTF_8))
            if (ksMac != null) {
                return "${canonicalKs}MAC|$ksMac\n"
            }
        }
        val canonicalFb = canonicalizeEntries(entries, HEADER_V1_FB)
        val fbMac = computeHmacWithFallbackSeedOrNull(
            filesDir,
            canonicalFb.toByteArray(StandardCharsets.UTF_8),
            createIfMissing = true,
        ) ?: return null
        return "${canonicalFb}MAC|$fbMac\n"
    }

    private fun computeHmacWithKeyOrNull(key: SecretKey, payload: ByteArray): String? {
        return try {
            val mac = Mac.getInstance(HMAC_ALG)
            mac.init(key)
            bytesToLowerHex(mac.doFinal(payload))
        } catch (_: Throwable) {
            null
        }
    }

    private fun computeHmacWithFallbackSeedOrNull(
        filesDir: File,
        payload: ByteArray,
        createIfMissing: Boolean,
    ): String? {
        val seed = if (createIfMissing) {
            getOrCreateFallbackSeedBytes(filesDir)
        } else {
            readExistingFallbackSeedBytesOrNull(filesDir) ?: return null
        }
        return try {
            val mac = Mac.getInstance(HMAC_ALG)
            mac.init(SecretKeySpec(seed, HMAC_ALG))
            bytesToLowerHex(mac.doFinal(payload))
        } catch (_: Throwable) {
            null
        } finally {
            Arrays.fill(seed, 0.toByte())
        }
    }

    private fun lookupKeystoreHmacKey(createIfMissing: Boolean): KeystoreKeyLookup {
        keystoreLookupHookForTests?.let { return it(createIfMissing) }
        val ks = try {
            KeyStore.getInstance(KEYSTORE_PROVIDER)
        } catch (_: java.security.KeyStoreException) {
            return KeystoreKeyLookup(KeystoreLookupStatus.KEY_MISSING, null)
        } catch (_: Throwable) {
            return KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
        }
        try {
            ks.load(null)
        } catch (_: Throwable) {
            return KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
        }
        val hasAlias = try {
            ks.containsAlias(KEYSTORE_ALIAS)
        } catch (_: Throwable) {
            return KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
        }
        if (hasAlias) {
            return try {
                val existing = ks.getKey(KEYSTORE_ALIAS, null) as? SecretKey
                if (existing != null) {
                    KeystoreKeyLookup(KeystoreLookupStatus.AVAILABLE, existing)
                } else {
                    KeystoreKeyLookup(KeystoreLookupStatus.KEY_MISSING, null)
                }
            } catch (_: java.security.UnrecoverableKeyException) {
                KeystoreKeyLookup(KeystoreLookupStatus.KEY_MISSING, null)
            } catch (_: Throwable) {
                KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
            }
        }
        if (!createIfMissing) {
            return KeystoreKeyLookup(KeystoreLookupStatus.KEY_MISSING, null)
        }
        return try {
            val specBuilderCls = Class.forName("android.security.keystore.KeyGenParameterSpec\$Builder")
            val keyPropsCls = Class.forName("android.security.keystore.KeyProperties")
            val purposeSign = keyPropsCls.getField("PURPOSE_SIGN").getInt(null)
            val purposeVerify = keyPropsCls.getField("PURPOSE_VERIFY").getInt(null)
            val digestSha256 = keyPropsCls.getField("DIGEST_SHA256").get(null) as String
            val builder = specBuilderCls.getConstructor(String::class.java, Int::class.javaPrimitiveType)
                .newInstance(KEYSTORE_ALIAS, purposeSign or purposeVerify)
            specBuilderCls.getMethod("setDigests", Array<String>::class.java)
                .invoke(builder, arrayOf(digestSha256) as Any)
            val spec = specBuilderCls.getMethod("build").invoke(builder) as java.security.spec.AlgorithmParameterSpec
            val keyGen = KeyGenerator.getInstance(HMAC_ALG, KEYSTORE_PROVIDER)
            keyGen.init(spec)
            val generated = keyGen.generateKey()
            if (generated != null) {
                KeystoreKeyLookup(KeystoreLookupStatus.AVAILABLE, generated)
            } else {
                KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
            }
        } catch (_: ClassNotFoundException) {
            KeystoreKeyLookup(KeystoreLookupStatus.KEY_MISSING, null)
        } catch (_: Throwable) {
            KeystoreKeyLookup(KeystoreLookupStatus.TRANSIENT_UNAVAILABLE, null)
        }
    }

    private fun readExistingFallbackSeedBytesOrNull(filesDir: File): ByteArray? {
        val seedFile = File(filesDir, SEED_FILE_NAME)
        if (!seedFile.isFile || seedFile.length() != 32L) return null
        return try {
            val existing = seedFile.readBytes()
            if (existing.size == 32) existing else null
        } catch (_: Throwable) {
            null
        }
    }

    private fun getOrCreateFallbackSeedBytes(filesDir: File): ByteArray {
        val seedFile = File(filesDir, SEED_FILE_NAME)
        if (seedFile.isFile && seedFile.length() == 32L) {
            try {
                val existing = seedFile.readBytes()
                if (existing.size == 32) return existing
            } catch (_: Throwable) {
            }
        }
        val fresh = ByteArray(32).also { secureRandom.nextBytes(it) }
        try {
            if (!filesDir.exists()) filesDir.mkdirs()
            val tmp = File(filesDir, "$SEED_FILE_NAME.${UUID.randomUUID()}.tmp")
            FileOutputStream(tmp).use { fos ->
                fos.write(fresh)
                fos.flush()
                try { fos.fd.sync() } catch (_: Throwable) {}
            }
            if (!tmp.renameTo(seedFile)) {
                if (seedFile.exists()) seedFile.delete()
                if (!tmp.renameTo(seedFile)) {
                    FileOutputStream(seedFile).use { fos ->
                        fos.write(fresh)
                        fos.flush()
                        try { fos.fd.sync() } catch (_: Throwable) {}
                    }
                    tmp.delete()
                }
            }
        } catch (_: Throwable) {
        }
        return fresh
    }

    private fun bytesToLowerHex(bytes: ByteArray): String {
        val out = CharArray(bytes.size * 2)
        for (i in bytes.indices) {
            val v = bytes[i].toInt() and 0xFF
            out[i * 2] = HEX_CHARS[v ushr 4]
            out[i * 2 + 1] = HEX_CHARS[v and 0x0F]
        }
        return String(out)
    }
}
