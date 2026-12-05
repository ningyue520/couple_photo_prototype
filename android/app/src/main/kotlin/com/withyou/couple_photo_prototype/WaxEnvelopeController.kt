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
import android.system.Os
import androidx.core.content.FileProvider
import androidx.exifinterface.media.ExifInterface
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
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
        if (entry.size > VoiceNoteSupport.MAX_VOICE_FILE_BYTES.toLong()) {
            throw WaxEnvelopeCrypto.EnvelopeException(
                WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE,
                "Voice entry exceeds 2MB size limit",
            )
        }
        tempDest.parentFile?.mkdirs()
        var succeeded = false
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            zf.getInputStream(entry).use { input ->
                FileOutputStream(tempDest).use { fos ->
                    BufferedOutputStream(fos, COPY_BUF_SIZE).use { out ->
                        val buf = ByteArray(COPY_BUF_SIZE)
                        while (true) {
                            val n = input.read(buf)
                            if (n <= 0) break
                            total += n.toLong()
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
                    }
                    try { fos.fd.sync() } catch (_: Exception) {}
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
        private const val EXPIRE_CACHE_MS = 24L * 60L * 60L * 1000L
        private const val SPACE_SAFETY_MARGIN_BYTES = 32L * 1024L * 1024L
        private const val SHARE_COPY_TRIGGER_EDGE = 4096
        private const val SHARE_COPY_TARGET_EDGE = 3840
        private const val SHARE_COPY_JPEG_QUALITY = 92
        private const val COPY_BUF_SIZE = 32 * 1024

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
    }

    private data class PendingSafExport(
        val tempFile: File,
        val summaryPayload: Map<String, Any?>,
        val result: MethodChannel.Result,
    )

    private data class EnvelopeSession(
        val sessionId: String,
        val sessionDir: File,
        val sourceFile: File,
        val encrypted: Boolean,
        var decryptedZipFile: File?,
        var headerInfo: WaxEnvelopeCrypto.EnvelopeHeaderInfo?,
        var manifestJson: JSONObject?,
        val createdAtMs: Long = System.currentTimeMillis(),
    )

    private val appContext = activity.applicationContext
    private val sessions = ConcurrentHashMap<String, EnvelopeSession>()

    @Volatile
    private var pendingEnvelopeUri: String? = null
    @Volatile
    private var pendingSafExport: PendingSafExport? = null
    @Volatile
    private var pendingOpenSafResult: MethodChannel.Result? = null
    @Volatile
    private var disposed = false

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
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

    /** 捕获外部文件管理器/微信点击 `.withyou-album` 或 `.withyou-capsule` 的 `ACTION_VIEW` URI。 */
    fun captureEnvelopeIntent(intent: Intent?) {
        if (intent == null) return
        if (intent.action != Intent.ACTION_VIEW) return
        val dataUri = intent.data ?: return
        val uriText = dataUri.toString().trim()
        if (uriText.isEmpty()) return
        val scheme = dataUri.scheme?.lowercase() ?: ""
        if (scheme != "content" && scheme != "file") return
        val lastSeg = dataUri.lastPathSegment ?: ""
        val pathMatches = WaxEnvelopeCrypto.isEnvelopeFileName(uriText) ||
            WaxEnvelopeCrypto.isEnvelopeFileName(lastSeg) ||
            uriText.contains("withyou-album", ignoreCase = true) ||
            uriText.contains("withyou-capsule", ignoreCase = true)
        if (!pathMatches) return
        pendingEnvelopeUri = uriText
        intent.data = null
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode == REQUEST_SAVE_ENVELOPE_SAF) {
            val pending = pendingSafExport ?: return true
            pendingSafExport = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                pending.tempFile.delete()
                pending.result.success(mapOf("status" to "cancelled"))
                return true
            }
            val targetUri = data.data!!
            worker.execute {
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
                    pending.summaryPayload.toMutableMap().apply {
                        put("status", "ok")
                        put("filePath", targetUri.toString())
                    }
                } catch (error: Throwable) {
                    val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("wax_envelope", "save_saf", code)
                    mapOf("status" to "failure", "errorCode" to code)
                } finally {
                    pending.tempFile.delete()
                }
                postResult(pending.result, payload)
            }
            return true
        }
        if (requestCode == REQUEST_OPEN_ENVELOPE_SAF) {
            val pending = pendingOpenSafResult ?: return true
            pendingOpenSafResult = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                pending.success(mapOf("status" to "cancelled"))
                return true
            }
            val selectedUri = data.data!!.toString()
            inspectUriOnWorker(selectedUri, pending)
            return true
        }
        return false
    }

    fun purgeExpiredCaches() {
        worker.execute {
            val now = System.currentTimeMillis()
            val envDir = envelopesCacheDir()
            envDir.listFiles()?.forEach { f ->
                if (now - f.lastModified() > EXPIRE_CACHE_MS) {
                    try { f.deleteRecursively() } catch (_: Exception) {}
                }
            }
            val sessDir = sessionsCacheDir()
            sessDir.listFiles()?.forEach { d ->
                if (d.isDirectory && !sessions.containsKey(d.name) && now - d.lastModified() > EXPIRE_CACHE_MS) {
                    try { d.deleteRecursively() } catch (_: Exception) {}
                }
            }
        }
    }

    fun dispose() {
        disposed = true
        pendingSafExport?.let {
            it.tempFile.delete()
            try { it.result.success(mapOf("status" to "cancelled")) } catch (_: Exception) {}
        }
        pendingSafExport = null
        pendingOpenSafResult?.let {
            try { it.success(mapOf("status" to "cancelled")) } catch (_: Exception) {}
        }
        pendingOpenSafResult = null
        for (id in sessions.keys.toList()) {
            destroySession(id)
        }
    }

    private fun envelopesCacheDir(): File = File(appContext.cacheDir, ENVELOPES_CACHE_DIR).apply { mkdirs() }
    private fun sessionsCacheDir(): File = File(appContext.cacheDir, SESSIONS_CACHE_DIR).apply { mkdirs() }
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
                ?.mapNotNull { VoiceNoteSupport.extractValidVoiceFileName(it?.toString()) }
                ?.forEach(::add)
            call.argument<List<*>>("voicePaths")
                ?.mapNotNull { VoiceNoteSupport.extractValidVoiceFileName(it?.toString()) }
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
                outFile.delete()
                return@post
            }
            if (deliveryMode == "save_saf") {
                if (pendingSafExport != null) {
                    outFile.delete()
                    result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_BUSY))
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
                    outFile.delete()
                    result.success(
                        mapOf(
                            "status" to "failure",
                            "errorCode" to ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
                        ),
                    )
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
                    result.success(outcome.payload)
                } catch (error: Throwable) {
                    outFile.delete()
                    result.success(
                        mapOf(
                            "status" to "failure",
                            "errorCode" to ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
                        ),
                    )
                }
            }
        }
    }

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
        if (envDir.usableSpace in 1L until SPACE_SAFETY_MARGIN_BYTES) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_DISK_FULL, "Insufficient cache space")
        }

        val albumJsonObj = try { JSONObject(albumPayloadJson) } catch (_: Exception) { JSONObject() }
        val whispersJsonObj = if (whispersJson.isNotEmpty()) {
            try { JSONObject(whispersJson) } catch (_: Exception) { null }
        } else {
            null
        }
        val declaredVoiceNames = LinkedHashSet<String>().apply {
            voiceFileNames.mapNotNull(VoiceNoteSupport::extractValidVoiceFileName).forEach(::add)
            addAll(VoiceNoteSupport.collectVoiceFileNamesFromJson(albumJsonObj))
            addAll(VoiceNoteSupport.collectVoiceFileNamesFromJson(whispersJsonObj))
        }
        val albumTitle = albumJsonObj.optString("title", "").trim().ifEmpty { "与你同框相册" }
        val whisperCount = WaxEnvelopeCrypto.countWhispersInSnapshotJson(whispersJson)

        val workTempDir = File(envDir, "build_${UUID.randomUUID()}").apply { mkdirs() }
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val finalFile = File(envDir, "withyou_album_${stamp}_${UUID.randomUUID().toString().take(6)}.withyou-album")
        var vaultSession: Pair<ByteArray, VaultMode>? = null
        var committed = false

        try {
            val encrypted = passphrase.isNotEmpty()
            val stagingZip = if (encrypted) File(workTempDir, "plain.zip") else finalFile

            val manifestPhotos = JSONArray()
            val manifestMotions = JSONArray()
            val manifestVoices = JSONArray()
            var manifestAudio: JSONObject? = null
            var exportedPhotoCount = 0
            var exportedMotionCount = 0
            var exportedVoiceCount = 0

            storageGate.withSharedAccess {
                FileOutputStream(stagingZip).use { fos ->
                    ZipOutputStream(BufferedOutputStream(fos, COPY_BUF_SIZE)).use { zos ->
                        zos.setLevel(Deflater.NO_COMPRESSION)

                        // 1. 写入照片（支持公开目录及已解锁暗室密文流式解密导出）
                        for ((idx, rawPath) in photoPaths.distinct().withIndex()) {
                            val resolved = resolveExportSourceFile(rawPath, workTempDir) {
                                if (vaultSession == null) {
                                    vaultSession = vaultController.copyUnlockedSessionOrNull()
                                }
                                vaultSession
                            } ?: continue

                            var fileToPack = resolved.file
                            var tempCompressed: File? = null
                            if (compressCopyForShare && !resolved.isMotionOrAnimated) {
                                tempCompressed = maybeCreateCompressedShareCopy(resolved.file, workTempDir, idx)
                                if (tempCompressed != null) {
                                    fileToPack = tempCompressed
                                }
                            }
                            try {
                                val ext = sanitizeExt(fileToPack.extension, "photo")
                                val fileName = "p_${idx.toString().padStart(4, '0')}.$ext"
                                val entryName = "media/$fileName"
                                val sha256 = writeFileToZipAndHash(zos, entryName, fileToPack)
                                manifestPhotos.put(
                                    JSONObject().apply {
                                        put("entryName", entryName)
                                        put("fileName", fileName)
                                        put("originalPath", rawPath)
                                        put("sha256", sha256)
                                        put("sizeBytes", fileToPack.length())
                                    },
                                )
                                exportedPhotoCount++
                            } finally {
                                tempCompressed?.delete()
                                if (resolved.deleteAfterPack) resolved.file.delete()
                            }
                        }

                        // 2. 写入实况伴生视频
                        for ((idx, rawPath) in motionPaths.distinct().withIndex()) {
                            val resolved = resolveExportSourceFile(rawPath, workTempDir) {
                                if (vaultSession == null) {
                                    vaultSession = vaultController.copyUnlockedSessionOrNull()
                                }
                                vaultSession
                            } ?: continue
                            try {
                                val fileName = "m_${idx.toString().padStart(4, '0')}.mp4"
                                val entryName = "motions/$fileName"
                                val sha256 = writeFileToZipAndHash(zos, entryName, resolved.file)
                                manifestMotions.put(
                                    JSONObject().apply {
                                        put("entryName", entryName)
                                        put("fileName", fileName)
                                        put("originalPath", rawPath)
                                        put("sha256", sha256)
                                        put("sizeBytes", resolved.file.length())
                                    },
                                )
                                exportedMotionCount++
                            } finally {
                                if (resolved.deleteAfterPack) resolved.file.delete()
                            }
                        }

                        // 3. 写入可选相册专属 BGM
                        if (audioPath != null) {
                            val resolvedAudio = resolveExportSourceFile(audioPath, workTempDir) {
                                if (vaultSession == null) {
                                    vaultSession = vaultController.copyUnlockedSessionOrNull()
                                }
                                vaultSession
                            }
                            if (resolvedAudio != null) {
                                try {
                                    val ext = sanitizeExt(resolvedAudio.file.extension, "m4a")
                                    val fileName = "bgm.$ext"
                                    val entryName = "audio/$fileName"
                                    val sha256 = writeFileToZipAndHash(zos, entryName, resolvedAudio.file)
                                    manifestAudio = JSONObject().apply {
                                        put("entryName", entryName)
                                        put("fileName", fileName)
                                        put("originalPath", audioPath)
                                        put("sha256", sha256)
                                        put("sizeBytes", resolvedAudio.file.length())
                                    }
                                } finally {
                                    if (resolvedAudio.deleteAfterPack) resolvedAudio.file.delete()
                                }
                            }
                        }

                        // 3.5 写入声明且存在合法白名单的公开留声语音（filesDir/user_voice/ -> voice/）
                        val publicVoiceDir = userVoiceDir()
                        for (voiceName in declaredVoiceNames) {
                            val resolvedVoice = WaxEnvelopeVoiceCodec.resolvePackablePublicVoiceFile(publicVoiceDir, voiceName)
                                ?: continue
                            val (safeVoiceName, voiceFile) = resolvedVoice
                            val entryName = "${WaxEnvelopeVoiceCodec.VOICE_ENTRY_PREFIX}$safeVoiceName"
                            val sha256 = writeFileToZipAndHash(zos, entryName, voiceFile)
                            manifestVoices.put(
                                JSONObject().apply {
                                    put("entryName", entryName)
                                    put("fileName", safeVoiceName)
                                    put("sha256", sha256)
                                    put("sizeBytes", voiceFile.length())
                                },
                            )
                            exportedVoiceCount++
                        }

                        // 4. 写入业务 JSON 与 manifest.json
                        writeBytesToZip(zos, "album_payload.json", albumPayloadJson.toByteArray(StandardCharsets.UTF_8))
                        if (whispersJson.isNotEmpty()) {
                            writeBytesToZip(zos, "whispers.json", whispersJson.toByteArray(StandardCharsets.UTF_8))
                        }

                        val coverMeta = WaxEnvelopeCrypto.sanitizeCoverMeta(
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
                                put("createdAtMs", System.currentTimeMillis())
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
                            put("coverMeta", coverMeta)
                            put("photos", manifestPhotos)
                            put("motions", manifestMotions)
                            if (manifestVoices.length() > 0) put("voices", manifestVoices)
                            if (manifestAudio != null) put("audio", manifestAudio)
                        }
                        writeBytesToZip(zos, "manifest.json", manifest.toString().toByteArray(StandardCharsets.UTF_8))
                    }
                    try { fos.fd.sync() } catch (_: Exception) {}
                }
            }

            if (encrypted) {
                val coverMeta = WaxEnvelopeCrypto.sanitizeCoverMeta(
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
                        put("estimatedBytes", stagingZip.length())
                        put("createdAtMs", System.currentTimeMillis())
                    },
                )
                WaxEnvelopeCrypto.encryptFile(
                    plainSourceFile = stagingZip,
                    encryptedDestFile = finalFile,
                    packageType = WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM,
                    coverMeta = coverMeta,
                    passphrase = passphrase,
                )
            }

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
            workTempDir.deleteRecursively()
            if (!committed) finalFile.delete()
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
        if (envDir.usableSpace in 1L until SPACE_SAFETY_MARGIN_BYTES) {
            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_DISK_FULL, "Insufficient cache space")
        }

        val capsuleObj = try { JSONObject(capsulePayloadJson) } catch (_: Exception) { JSONObject() }
        val declaredVoiceNames = LinkedHashSet<String>().apply {
            voiceFileNames.mapNotNull(VoiceNoteSupport::extractValidVoiceFileName).forEach(::add)
            addAll(VoiceNoteSupport.collectVoiceFileNamesFromJson(capsuleObj))
        }
        val capsuleTitle = capsuleObj.optString("title", "").trim().ifEmpty { "时光胶囊信" }

        val workTempDir = File(envDir, "build_cap_${UUID.randomUUID()}").apply { mkdirs() }
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        val finalFile = File(envDir, "withyou_capsule_${stamp}_${UUID.randomUUID().toString().take(6)}.withyou-capsule")
        var committed = false

        try {
            val encrypted = passphrase.isNotEmpty()
            val stagingZip = if (encrypted) File(workTempDir, "plain_capsule.zip") else finalFile
            val manifestPhotos = JSONArray()
            val manifestVoices = JSONArray()
            var exportedPhotoCount = 0
            var exportedVoiceCount = 0

            storageGate.withSharedAccess {
                FileOutputStream(stagingZip).use { fos ->
                    ZipOutputStream(BufferedOutputStream(fos, COPY_BUF_SIZE)).use { zos ->
                        zos.setLevel(Deflater.NO_COMPRESSION)

                        for ((idx, rawPath) in photoPaths.distinct().withIndex()) {
                            // 时光胶囊附图仅允许公开图库路径，严禁打包暗室密文
                            if (!VisionLabelMapper.isAllowedVisionPath(rawPath) ||
                                VisionLabelMapper.isContentUri(rawPath) ||
                                VisionLabelMapper.isFlutterAssetPath(rawPath)
                            ) {
                                continue
                            }
                            val file = resolvePublicUserFile(rawPath) ?: continue
                            val ext = sanitizeExt(file.extension, "photo")
                            val fileName = "c_${idx.toString().padStart(3, '0')}.$ext"
                            val entryName = "media/$fileName"
                            val sha256 = writeFileToZipAndHash(zos, entryName, file)
                            manifestPhotos.put(
                                JSONObject().apply {
                                    put("entryName", entryName)
                                    put("fileName", fileName)
                                    put("originalPath", rawPath)
                                    put("sha256", sha256)
                                    put("sizeBytes", file.length())
                                },
                            )
                            exportedPhotoCount++
                        }

                        // 写入声明且合法的公开时光胶囊伴信语音（严禁打包暗室密文）
                        val publicVoiceDir = userVoiceDir()
                        for (voiceName in declaredVoiceNames) {
                            val resolvedVoice = WaxEnvelopeVoiceCodec.resolvePackablePublicVoiceFile(publicVoiceDir, voiceName)
                                ?: continue
                            val (safeVoiceName, voiceFile) = resolvedVoice
                            val entryName = "${WaxEnvelopeVoiceCodec.VOICE_ENTRY_PREFIX}$safeVoiceName"
                            val sha256 = writeFileToZipAndHash(zos, entryName, voiceFile)
                            manifestVoices.put(
                                JSONObject().apply {
                                    put("entryName", entryName)
                                    put("fileName", safeVoiceName)
                                    put("sha256", sha256)
                                    put("sizeBytes", voiceFile.length())
                                },
                            )
                            exportedVoiceCount++
                        }

                        writeBytesToZip(zos, "capsule_payload.json", capsulePayloadJson.toByteArray(StandardCharsets.UTF_8))

                        val coverMeta = WaxEnvelopeCrypto.sanitizeCoverMeta(
                            JSONObject().apply {
                                put("packageType", WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE)
                                put("greeting", greeting.ifEmpty { capsuleTitle })
                                put("senderLabel", senderLabel)
                                put("themeId", themeId)
                                put("albumTitle", capsuleTitle)
                                put("photoCount", exportedPhotoCount)
                                put("unlockAtMs", unlockAtMs)
                                put("sealStyle", sealStyle)
                                put("createdAtMs", System.currentTimeMillis())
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
                            put("unlockAtMs", unlockAtMs)
                            put("sealStyle", sealStyle)
                            put("coverMeta", coverMeta)
                            put("photos", manifestPhotos)
                            put("motions", JSONArray())
                            if (manifestVoices.length() > 0) put("voices", manifestVoices)
                        }
                        writeBytesToZip(zos, "manifest.json", manifest.toString().toByteArray(StandardCharsets.UTF_8))
                    }
                    try { fos.fd.sync() } catch (_: Exception) {}
                }
            }

            if (encrypted) {
                val coverMeta = WaxEnvelopeCrypto.sanitizeCoverMeta(
                    JSONObject().apply {
                        put("packageType", WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE)
                        put("greeting", greeting.ifEmpty { capsuleTitle })
                        put("senderLabel", senderLabel)
                        put("themeId", themeId)
                        put("albumTitle", capsuleTitle)
                        put("photoCount", exportedPhotoCount)
                        put("unlockAtMs", unlockAtMs)
                        put("sealStyle", sealStyle)
                        put("estimatedBytes", stagingZip.length())
                        put("createdAtMs", System.currentTimeMillis())
                    },
                )
                WaxEnvelopeCrypto.encryptFile(
                    plainSourceFile = stagingZip,
                    encryptedDestFile = finalFile,
                    packageType = WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE,
                    coverMeta = coverMeta,
                    passphrase = passphrase,
                )
            }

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
            workTempDir.deleteRecursively()
            if (!committed) finalFile.delete()
        }
    }

    private fun handleInspectEnvelope(uriStr: String?, result: MethodChannel.Result) {
        if (uriStr.isNullOrEmpty()) {
            if (pendingOpenSafResult != null) {
                result.success(mapOf("status" to "failure", "errorCode" to ErrorClassifier.CODE_BUSY))
                return
            }
            pendingOpenSafResult = result
            try {
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "*/*"
                }
                @Suppress("DEPRECATION")
                activity.startActivityForResult(intent, REQUEST_OPEN_ENVELOPE_SAF)
            } catch (error: Throwable) {
                pendingOpenSafResult = null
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
                        val session = EnvelopeSession(
                            sessionId = sessionId,
                            sessionDir = sessionDir,
                            sourceFile = sourceFile,
                            encrypted = true,
                            decryptedZipFile = null,
                            headerInfo = header,
                            manifestJson = null,
                        )
                        sessions[sessionId] = session
                        keepSession = true
                        buildInspectPayload(
                            status = "needs_passphrase",
                            sessionId = sessionId,
                            encrypted = true,
                            packageType = header.packageType,
                            coverMeta = header.coverMeta,
                            manifest = null,
                            fileBytes = sourceFile.length(),
                        )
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
                    sessionDir.deleteRecursively()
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
                val key = WaxEnvelopeCrypto.verifyPassphraseFast(header, passphrase)
                val decryptedZip = File(session.sessionDir, "decrypted.zip")
                WaxEnvelopeCrypto.decryptToFile(session.sourceFile, header, key, decryptedZip)
                val manifest = validateAndReadManifestFromZip(decryptedZip)
                val packageType = manifest.optString("packageType", header.packageType)
                if (!WaxEnvelopeCrypto.isSupportedPackageType(packageType)) {
                    decryptedZip.delete()
                    throw WaxEnvelopeCrypto.EnvelopeException(
                        WaxEnvelopeCrypto.ERR_UNSUPPORTED_VERSION,
                        "Unsupported envelope packageType",
                    )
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
                    buildInspectPayload(
                        status = "needs_passphrase",
                        sessionId = sessionId,
                        encrypted = true,
                        packageType = header?.packageType ?: WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM,
                        coverMeta = header?.coverMeta ?: JSONObject(),
                        manifest = null,
                        fileBytes = session.sourceFile.length(),
                        errorCode = WaxEnvelopeCrypto.ERR_WRONG_PASSPHRASE,
                    )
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
            val payload = try {
                commitSessionOnWorker(session, zipFile, manifest, existingSha256List, importToVault)
            } catch (error: Throwable) {
                val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                ErrorClassifier.DiagnosticRing.record("wax_envelope", "commit", code)
                mapOf("status" to "failure", "errorCode" to code)
            } finally {
                destroySession(sessionId)
            }
            postResult(result, payload)
        }
    }

    private fun commitSessionOnWorker(
        session: EnvelopeSession,
        zipFile: File,
        manifest: JSONObject,
        existingSha256List: List<String>,
        importToVault: Boolean,
    ): Map<String, Any?> {
        val packageType = manifest.optString("packageType", WaxEnvelopeCrypto.PACKAGE_TYPE_SINGLE_ALBUM)
        val createdFiles = mutableListOf<File>()
        var vaultSession: Pair<ByteArray, VaultMode>? = null

        if (importToVault) {
            vaultSession = vaultController.copyUnlockedSessionOrNull()
                ?: throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_VAULT_LOCKED, "Vault is locked")
        }

        try {
            val photosDir = userPhotosDir()
            if (photosDir.usableSpace in 1L until SPACE_SAFETY_MARGIN_BYTES) {
                throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_DISK_FULL, "Insufficient storage space")
            }

            val manifestPhotoRefs = parseManifestPhotoRefs(manifest.optJSONArray("photos"))
            val dedupPlan = if (importToVault || packageType == WaxEnvelopeCrypto.PACKAGE_TYPE_TIME_CAPSULE) {
                WaxEnvelopeCrypto.DeduplicationPlan(toImport = manifestPhotoRefs, skippedDuplicates = emptyList())
            } else {
                WaxEnvelopeCrypto.planSha256Deduplication(manifestPhotoRefs, existingSha256List.toSet())
            }

            val importedPhotoFiles = LinkedHashMap<String, String>()
            val importedMotionFiles = LinkedHashMap<String, String>()
            val importedVoiceFiles = LinkedHashMap<String, String>()
            var importedAudioPath: String? = null
            var albumPayloadJson: String? = null
            var whispersJson: String? = null
            var capsulePayloadJson: String? = null

            val batchId = "env_${UUID.randomUUID().toString().replace("-", "").take(12)}"
            val extractTmpDir = File(session.sessionDir, "extract_tmp").apply { mkdirs() }

            ZipFile(zipFile).use { zf ->
                albumPayloadJson = readOptionalZipEntryUtf8(zf, "album_payload.json")
                whispersJson = readOptionalZipEntryUtf8(zf, "whispers.json")
                capsulePayloadJson = readOptionalZipEntryUtf8(zf, "capsule_payload.json")

                val targetVaultDir = vaultSession?.let { (_, mode) ->
                    File(File(appContext.filesDir, "vault_media"), mode.wireValue).apply { mkdirs() }
                }

                storageGate.withSharedAccess {
                    // 1. 提取未去重的照片
                    for ((idx, ref) in dedupPlan.toImport.withIndex()) {
                        if (!WaxEnvelopeCrypto.isSafeZipEntryName(ref.entryName)) {
                            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Unsafe entry")
                        }
                        val entry = zf.getEntry(ref.entryName) ?: continue
                        val targetPath: String = if (importToVault && vaultSession != null && targetVaultDir != null) {
                            val plainTmp = File(extractTmpDir, "vp_$idx.tmp")
                            extractZipEntryToFile(zf, entry, plainTmp)
                            try {
                                val wyvmName = "${batchId}_p${idx}.wyvm"
                                val wyvmFile = File(targetVaultDir, wyvmName)
                                VaultCryptoEngine.encryptFileToWyvm(
                                    sourceFile = plainTmp,
                                    destFile = wyvmFile,
                                    dek = vaultSession.first,
                                    atomicRename = { src, dst -> Os.rename(src.absolutePath, dst.absolutePath) },
                                )
                                createdFiles.add(wyvmFile)
                                wyvmName
                            } finally {
                                plainTmp.delete()
                            }
                        } else {
                            val ext = sanitizeExt(File(ref.fileName).extension, "photo")
                            val partFile = File(photosDir, "${batchId}_p${idx}.part")
                            val finalPhoto = File(photosDir, "${batchId}_p${idx}.$ext")
                            extractZipEntryToFile(zf, entry, partFile)
                            Os.rename(partFile.absolutePath, finalPhoto.absolutePath)
                            createdFiles.add(finalPhoto)
                            finalPhoto.absolutePath
                        }

                        if (ref.originalPath.isNotEmpty()) {
                            importedPhotoFiles[ref.originalPath] = targetPath
                        }
                        importedPhotoFiles[ref.entryName] = targetPath
                    }

                    // 2. 提取实况伴生视频
                    val motionsArr = manifest.optJSONArray("motions")
                    if (motionsArr != null) {
                        for (i in 0 until motionsArr.length()) {
                            val obj = motionsArr.optJSONObject(i) ?: continue
                            val entryName = obj.optString("entryName", "")
                            val origPath = obj.optString("originalPath", "")
                            if (!WaxEnvelopeCrypto.isSafeZipEntryName(entryName)) continue
                            val entry = zf.getEntry(entryName) ?: continue
                            val targetPath: String = if (importToVault && vaultSession != null && targetVaultDir != null) {
                                val plainTmp = File(extractTmpDir, "vm_$i.tmp")
                                extractZipEntryToFile(zf, entry, plainTmp)
                                try {
                                    val wyvmName = "${batchId}_m${i}.wyvm"
                                    val wyvmFile = File(targetVaultDir, wyvmName)
                                    VaultCryptoEngine.encryptFileToWyvm(
                                        sourceFile = plainTmp,
                                        destFile = wyvmFile,
                                        dek = vaultSession.first,
                                        atomicRename = { src, dst -> Os.rename(src.absolutePath, dst.absolutePath) },
                                    )
                                    createdFiles.add(wyvmFile)
                                    wyvmName
                                } finally {
                                    plainTmp.delete()
                                }
                            } else {
                                val partFile = File(photosDir, "${batchId}_m${i}.mp4.part")
                                val finalMotion = File(photosDir, "${batchId}_m${i}.motion.mp4")
                                extractZipEntryToFile(zf, entry, partFile)
                                Os.rename(partFile.absolutePath, finalMotion.absolutePath)
                                createdFiles.add(finalMotion)
                                finalMotion.absolutePath
                            }
                            if (origPath.isNotEmpty()) {
                                importedMotionFiles[origPath] = targetPath
                            }
                            importedMotionFiles[entryName] = targetPath
                        }
                    }

                    // 3. 提取可选相册 BGM
                    val audioObj = manifest.optJSONObject("audio")
                    if (audioObj != null) {
                        val entryName = audioObj.optString("entryName", "")
                        val fileName = audioObj.optString("fileName", "bgm.m4a")
                        if (WaxEnvelopeCrypto.isSafeZipEntryName(entryName)) {
                            val entry = zf.getEntry(entryName)
                            if (entry != null) {
                                if (importToVault && vaultSession != null && targetVaultDir != null) {
                                    val plainTmp = File(extractTmpDir, "va_bgm.tmp")
                                    extractZipEntryToFile(zf, entry, plainTmp)
                                    try {
                                        val wyvmName = "${batchId}_bgm.wyvm"
                                        val wyvmFile = File(targetVaultDir, wyvmName)
                                        VaultCryptoEngine.encryptFileToWyvm(
                                            sourceFile = plainTmp,
                                            destFile = wyvmFile,
                                            dek = vaultSession.first,
                                            atomicRename = { src, dst -> Os.rename(src.absolutePath, dst.absolutePath) },
                                        )
                                        createdFiles.add(wyvmFile)
                                        importedAudioPath = wyvmName
                                    } finally {
                                        plainTmp.delete()
                                    }
                                } else {
                                    val ext = sanitizeExt(File(fileName).extension, "m4a")
                                    val partFile = File(userAudioDir(), "${batchId}_bgm.$ext.part")
                                    val finalAudio = File(userAudioDir(), "${batchId}_bgm.$ext")
                                    extractZipEntryToFile(zf, entry, partFile)
                                    Os.rename(partFile.absolutePath, finalAudio.absolutePath)
                                    createdFiles.add(finalAudio)
                                    importedAudioPath = finalAudio.absolutePath
                                }
                            }
                        }
                    }

                    // 4. 提取可选留声语音（严格 Zip Slip + 白名单 + 2MB 上限 + M4A ftyp 魔数校验，100% 兼容 V8 旧信封）
                    val voiceRefs = LinkedHashMap<String, String?>() // entryName -> expectedSha256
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
                    // 同时兜底扫描归档中所有 voice/ 条目，防止未在 manifest 声明的恶意 voice/ 绕过校验
                    val allEntries = zf.entries()
                    while (allEntries.hasMoreElements()) {
                        val e = allEntries.nextElement()
                        if (!e.isDirectory && e.name.startsWith(WaxEnvelopeVoiceCodec.VOICE_ENTRY_PREFIX)) {
                            voiceRefs.putIfAbsent(e.name, null)
                        }
                    }

                    if (voiceRefs.isNotEmpty()) {
                        val publicVoiceDir = userVoiceDir()
                        var voiceIdx = 0
                        for ((entryName, expectedSha) in voiceRefs) {
                            val plainTmp = File(extractTmpDir, "voice_${voiceIdx++}.tmp")
                            try {
                                val (leafName, actualSha) = WaxEnvelopeVoiceCodec.extractAndValidateVoiceEntry(
                                    zf = zf,
                                    entryName = entryName,
                                    tempDest = plainTmp,
                                    expectedSha256 = expectedSha,
                                )
                                val targetMapped: String = if (importToVault && vaultSession != null && targetVaultDir != null) {
                                    // 零明文直入暗室：以原合法文件名对应的规范暗室密文名预加密落盘，由 VaultStore.encryptVoiceToVault 原子绑定至条目 vaultId
                                    val wyvmName = VaultCryptoEngine.resolveVaultVoiceFileName(leafName)
                                    val wyvmFile = File(targetVaultDir, wyvmName)
                                    VaultCryptoEngine.encryptFileToWyvm(
                                        sourceFile = plainTmp,
                                        destFile = wyvmFile,
                                        dek = vaultSession.first,
                                        atomicRename = { src, dst -> Os.rename(src.absolutePath, dst.absolutePath) },
                                    )
                                    createdFiles.add(wyvmFile)
                                    wyvmName
                                } else {
                                    val (finalName, createdVoiceFile) = WaxEnvelopeVoiceCodec.commitValidatedVoiceToPublicDir(
                                        validatedTempFile = plainTmp,
                                        originalFileName = leafName,
                                        actualSha256 = actualSha,
                                        targetVoiceDir = publicVoiceDir,
                                        atomicRename = { src, dst -> Os.rename(src.absolutePath, dst.absolutePath) },
                                    )
                                    if (createdVoiceFile != null) {
                                        createdFiles.add(createdVoiceFile)
                                    }
                                    finalName
                                }
                                importedVoiceFiles[leafName] = targetMapped
                                importedVoiceFiles[entryName] = targetMapped
                            } finally {
                                plainTmp.delete()
                            }
                        }
                    }
                }
            }

            return mapOf(
                "status" to "ok",
                "packageType" to packageType,
                "importedPhotoFiles" to importedPhotoFiles,
                "importedMotionFiles" to importedMotionFiles,
                "importedVoiceFiles" to importedVoiceFiles,
                "importedAudioPath" to importedAudioPath,
                "albumPayloadJson" to albumPayloadJson,
                "whispersJson" to whispersJson,
                "capsulePayloadJson" to capsulePayloadJson,
                "skippedDuplicateCount" to dedupPlan.skippedDuplicates.size,
            )
        } catch (error: Throwable) {
            // 100% 原子回滚：任一步失败立即删除本批次已写入的所有文件，绝不污染现有图库
            for (f in createdFiles) {
                try { f.delete() } catch (_: Exception) {}
            }
            throw error
        } finally {
            vaultSession?.first?.let { Arrays.fill(it, 0.toByte()) }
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
            val entries = zf.entries()
            while (entries.hasMoreElements()) {
                val e = entries.nextElement()
                count++
                if (count > WaxEnvelopeCrypto.MAX_ZIP_ENTRIES) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Too many entries")
                }
                if (!WaxEnvelopeVoiceCodec.isSafeEnvelopeZipEntryName(e.name)) {
                    throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Unsafe entry: ${e.name}")
                }
                val entrySize = e.size
                if (entrySize > 0L) {
                    totalBytes += entrySize
                    if (totalBytes > WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES) {
                        throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Envelope exceeds size limit")
                    }
                }
                if (e.name == "manifest.json") {
                    manifestEntry = e
                }
            }
            val me = manifestEntry
                ?: throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Missing manifest.json")
            val text = zf.getInputStream(me).use { it.readBytes().toString(StandardCharsets.UTF_8) }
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

    private fun readOptionalZipEntryUtf8(zf: ZipFile, name: String): String? {
        val entry = zf.getEntry(name) ?: return null
        return zf.getInputStream(entry).use { it.readBytes().toString(StandardCharsets.UTF_8) }
    }

    private fun extractZipEntryToFile(zf: ZipFile, entry: ZipEntry, dest: File) {
        var total = 0L
        zf.getInputStream(entry).use { input ->
            FileOutputStream(dest).use { fos ->
                BufferedOutputStream(fos, COPY_BUF_SIZE).use { out ->
                    val buf = ByteArray(COPY_BUF_SIZE)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        total += n.toLong()
                        if (total > WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES) {
                            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Entry exceeds size limit")
                        }
                        out.write(buf, 0, n)
                    }
                    out.flush()
                }
                try { fos.fd.sync() } catch (_: Exception) {}
            }
        }
    }

    private fun copyInputUriToFile(uriStr: String, dest: File) {
        val uri = Uri.parse(uriStr)
        val inputStream = if (uri.scheme.equals("file", ignoreCase = true) || uri.scheme.isNullOrEmpty()) {
            val path = uri.path ?: uriStr
            val file = File(path).canonicalFile
            if (!file.isFile || !file.canRead()) {
                throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Source file unreadable")
            }
            FileInputStream(file)
        } else {
            activity.contentResolver.openInputStream(uri)
                ?: throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Cannot open envelope URI")
        }
        var total = 0L
        inputStream.use { input ->
            FileOutputStream(dest).use { fos ->
                BufferedOutputStream(fos, COPY_BUF_SIZE).use { out ->
                    val buf = ByteArray(COPY_BUF_SIZE)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        total += n.toLong()
                        if (total > WaxEnvelopeCrypto.MAX_TOTAL_UNCOMPRESSED_BYTES) {
                            throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_CORRUPT_ARCHIVE, "Envelope too large")
                        }
                        out.write(buf, 0, n)
                    }
                    out.flush()
                }
                try { fos.fd.sync() } catch (_: Exception) {}
            }
        }
    }

    private data class ResolvedExportSource(
        val file: File,
        val deleteAfterPack: Boolean,
        val isMotionOrAnimated: Boolean,
    )

    private fun resolveExportSourceFile(
        rawPath: String,
        workTempDir: File,
        vaultSessionProvider: () -> Pair<ByteArray, VaultMode>?,
    ): ResolvedExportSource? {
        // 1. 优先检查公开目录文件（user_photos / user_audio）
        val publicFile = resolvePublicUserFile(rawPath)
        if (publicFile != null) {
            val isAnim = isAnimatedOrMotion(publicFile)
            return ResolvedExportSource(file = publicFile, deleteAfterPack = false, isMotionOrAnimated = isAnim)
        }
        // 2. 若为暗室密文文件名或暗室路径，则须校验暗室已解锁后流式解密至私有临时文件（打包后立即删除）
        val vaultCandidate = resolveVaultMediaFile(rawPath, vaultSessionProvider) ?: return null
        val (wyvmFile, dek) = vaultCandidate
        val plainTmp = File(workTempDir, "dec_${UUID.randomUUID()}.tmp")
        VaultCryptoEngine.decryptWyvmToFile(wyvmFile, plainTmp, dek)
        val isAnim = isAnimatedOrMotion(plainTmp)
        return ResolvedExportSource(file = plainTmp, deleteAfterPack = true, isMotionOrAnimated = isAnim)
    }

    private fun resolvePublicUserFile(rawPath: String): File? {
        return try {
            val file = File(rawPath).canonicalFile
            if (!file.isFile || !file.canRead() || file.length() <= 0L) return null
            val canon = file.absolutePath.replace('\\', '/')
            val photosCanon = userPhotosDir().canonicalPath.replace('\\', '/')
            val audioCanon = userAudioDir().canonicalPath.replace('\\', '/')
            if (canon.startsWith("$photosCanon/") || canon.startsWith("$audioCanon/")) file else null
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveVaultMediaFile(
        rawPath: String,
        vaultSessionProvider: () -> Pair<ByteArray, VaultMode>?,
    ): Pair<File, ByteArray>? {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty()) return null
        val looksVault = trimmed.endsWith(".wyvm", ignoreCase = true) ||
            trimmed.replace('\\', '/').contains("/vault_media/", ignoreCase = true)
        if (!looksVault) return null
        val session = vaultSessionProvider()
            ?: throw WaxEnvelopeCrypto.EnvelopeException(WaxEnvelopeCrypto.ERR_VAULT_LOCKED, "Vault must be unlocked to seal vault album")
        val (dek, mode) = session
        val modeDir = File(File(appContext.filesDir, "vault_media"), mode.wireValue).canonicalFile
        val candidate = if (trimmed.contains('/') || trimmed.contains('\\')) {
            File(trimmed).canonicalFile
        } else {
            File(modeDir, trimmed).canonicalFile
        }
        if (candidate.parentFile != modeDir || !candidate.isFile || !candidate.canRead()) {
            return null
        }
        return candidate to dek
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
        val outFile = File(workTempDir, "share_3840_$idx.jpg")
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(sourceFile.absolutePath, bounds)
            val rawLong = maxOf(bounds.outWidth, bounds.outHeight)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0 || rawLong <= SHARE_COPY_TRIGGER_EDGE) {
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
            while (rawLong / (sampleSize * 2) >= SHARE_COPY_TARGET_EDGE) {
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

    private fun sanitizeExt(raw: String?, fallback: String): String {
        val cleaned = raw?.trim()?.lowercase()?.filter { it in 'a'..'z' || it in '0'..'9' }.orEmpty()
        return if (cleaned.length in 1..10) cleaned else fallback
    }

    private fun destroySession(sessionId: String) {
        if (sessionId.isEmpty()) return
        val removed = sessions.remove(sessionId)
        try {
            removed?.sessionDir?.deleteRecursively()
        } catch (_: Exception) {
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
