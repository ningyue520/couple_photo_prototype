package com.withyou.couple_photo_prototype

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.system.Os
import androidx.annotation.Keep
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.ThreadFactory
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/**
 * V9.0「留声同框」离线 AAC 语音录制、实时声波采样与受控播放原生控制器。
 *
 * - 通道：`couple_photo_prototype/voice_note` + `couple_photo_prototype/voice_note_events`
 * - 录音规格：AAC-LC / 64kbps / 44.1kHz / Mono（`.m4a`），先写 `.tmp` 再原子 `Os.rename` 至 `filesDir/user_voice/vn_<uuid>.m4a`
 * - 音频焦点：录音申请 `AUDIOFOCUS_GAIN_TRANSIENT`，播放申请 `AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK`，自动礼让剧场 BGM
 * - 暗室安全：暗室语音临时解密仅落 `cacheDir/vault_voice_tmp/`，停播、锁暗室、退后台或销毁时第一时间彻底抹除
 */
@Keep
class VoiceNoteController(
    private val activity: Activity,
    private val storageGate: StorageMaintenanceGate,
    private val vaultController: VaultSecurityController,
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/voice_note"
        const val EVENT_CHANNEL = "couple_photo_prototype/voice_note_events"
        const val REQUEST_RECORD_AUDIO_PERMISSION = 7631

        private const val RECORD_BITRATE_BPS = 64_000
        private const val RECORD_SAMPLE_RATE_HZ = 44_100
        private const val RECORD_CHANNELS = 1
        private const val AMPLITUDE_POLL_INTERVAL_MS = 50L
        private const val PLAYBACK_POLL_INTERVAL_MS = 80L
        private const val MIN_FREE_SPACE_BYTES = 4L * 1024L * 1024L
        private const val STALE_TMP_AGE_MS = 10L * 60L * 1000L
    }

    private val appContext: Context = activity.applicationContext
    private val voiceDir: File by lazy {
        File(appContext.filesDir, VoiceNoteSupport.USER_VOICE_DIR_NAME).apply { mkdirs() }
    }
    private val audioManager: AudioManager by lazy {
        appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioSeq = AtomicInteger(1)
    private val ioExecutor = Executors.newSingleThreadExecutor(
        ThreadFactory { runnable ->
            Thread(runnable, "withyou-voice-${ioSeq.getAndIncrement()}").apply { isDaemon = true }
        },
    )

    @Volatile
    private var disposed = false
    @Volatile
    private var eventSink: EventChannel.EventSink? = null
    private var pendingPermissionResult: MethodChannel.Result? = null

    // ---- 录音会话态（统一在主线程读写，activeTempFileName 供后台清理跳过） ----
    private var mediaRecorder: MediaRecorder? = null
    private var isRecording = false
    private var recordTempFile: File? = null
    @Volatile
    private var activeRecordingTempName: String? = null
    private var recordTargetFileName: String? = null
    private var recordStartRealtimeMs: Long = 0L
    private var recordMaxDurationMs: Int = VoiceNoteSupport.MAX_DURATION_MS
    private var recordAutoStopping = false
    private val recordSamples = ArrayList<Float>(128)
    private var recordFocusRequest: Any? = null
    private val recordFocusListener = AudioManager.OnAudioFocusChangeListener { change ->
        if (change == AudioManager.AUDIOFOCUS_LOSS) {
            runOnMainThread {
                if (isRecording) {
                    cancelRecordingInternal(emitCancelled = true, reason = "audio_focus_lost")
                }
            }
        }
    }
    private val amplitudePollRunnable = object : Runnable {
        override fun run() {
            if (!isRecording || disposed) return
            val elapsedMs = (SystemClock.elapsedRealtime() - recordStartRealtimeMs).toInt().coerceAtLeast(0)
            val rawAmplitude = try {
                mediaRecorder?.maxAmplitude ?: 0
            } catch (_: Exception) {
                0
            }
            val level = VoiceNoteSupport.normalizeAmplitude(rawAmplitude)
            recordSamples.add(level)
            emitEvent(
                mapOf(
                    "type" to "amplitude",
                    "level" to level.toDouble(),
                    "elapsedMs" to elapsedMs,
                ),
            )
            if (elapsedMs >= recordMaxDurationMs) {
                handleAutoStopRecording()
            } else {
                mainHandler.postDelayed(this, AMPLITUDE_POLL_INTERVAL_MS)
            }
        }
    }

    // ---- 播放会话态（受主线程与 playbackGeneration 共同保护） ----
    private val playbackGeneration = AtomicLong(0L)
    private var mediaPlayer: MediaPlayer? = null
    private var playbackPrepared = false
    private var playbackLogicalName: String? = null
    private var playbackVaultId: String? = null
    private var playbackIsVault = false
    private var playbackDurationMs = 0
    private var playbackVaultTempFile: File? = null
    private var playbackFocusRequest: Any? = null
    private val playbackFocusListener = AudioManager.OnAudioFocusChangeListener { change ->
        runOnMainThread {
            val mp = mediaPlayer ?: return@runOnMainThread
            when (change) {
                AudioManager.AUDIOFOCUS_LOSS,
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
                -> {
                    stopPlaybackInternal(emitCompleted = true, reason = "audio_focus_lost")
                }
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                    try {
                        mp.setVolume(0.25f, 0.25f)
                    } catch (_: Exception) {
                    }
                }
                AudioManager.AUDIOFOCUS_GAIN -> {
                    try {
                        mp.setVolume(1.0f, 1.0f)
                    } catch (_: Exception) {
                    }
                }
            }
        }
    }
    private val playbackPollRunnable = object : Runnable {
        override fun run() {
            val mp = mediaPlayer ?: return
            if (!playbackPrepared || disposed) return
            val playing = try {
                mp.isPlaying
            } catch (_: Exception) {
                false
            }
            if (!playing) return
            val pos = safeCurrentPosition(mp)
            val dur = playbackDurationMs.coerceAtLeast(safeDuration(mp))
            playbackDurationMs = dur
            emitEvent(
                mapOf(
                    "type" to "playback_progress",
                    "voiceFileName" to (playbackLogicalName ?: ""),
                    "positionMs" to pos,
                    "durationMs" to dur,
                    "isPlaying" to true,
                ),
            )
            mainHandler.postDelayed(this, PLAYBACK_POLL_INTERVAL_MS)
        }
    }

    fun setEventSink(sink: EventChannel.EventSink?) {
        runOnMainThread {
            eventSink = sink
        }
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            result.error("disposed", "VoiceNoteController is disposed.", null)
            return
        }
        when (call.method) {
            "checkPermission" -> {
                result.success(hasRecordAudioPermission())
            }
            "requestPermission" -> {
                handleRequestPermission(result)
            }
            "startRecording" -> {
                val maxDurationMs = call.argument<Number>("maxDurationMs")?.toInt()
                result.success(handleStartRecording(maxDurationMs))
            }
            "stopRecording" -> {
                handleStopRecording(result)
            }
            "cancelRecording" -> {
                cancelRecordingInternal(emitCancelled = false, reason = "cancelled")
                result.success(true)
            }
            "play" -> {
                val voiceFileName = call.argument<String>("voiceFileName")
                val positionMs = call.argument<Number>("positionMs")?.toInt()
                    ?: call.argument<Number>("startPositionMs")?.toInt()
                    ?: 0
                val isVault = call.argument<Boolean>("isVault") ?: false
                val vaultId = call.argument<String>("vaultId")
                handlePlay(
                    voiceFileName = voiceFileName,
                    positionMs = positionMs.coerceAtLeast(0),
                    isVault = isVault,
                    vaultId = vaultId,
                    result = result,
                )
            }
            "pause" -> {
                result.success(handlePause())
            }
            "seek" -> {
                val positionMs = call.argument<Number>("positionMs")?.toInt() ?: 0
                result.success(handleSeek(positionMs))
            }
            "stop" -> {
                stopPlaybackInternal(emitCompleted = false, reason = "stopped")
                result.success(true)
            }
            "deleteVoiceFile" -> {
                val voiceFileName = call.argument<String>("voiceFileName")
                handleDeleteVoiceFile(voiceFileName, result)
            }
            "pruneOrphanVoiceFiles" -> {
                val rawList = call.argument<List<*>>("referencedFileNames")
                    ?.mapNotNull { it as? String }
                    ?: emptyList()
                handlePruneOrphanVoiceFiles(rawList, result)
            }
            else -> result.notImplemented()
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        @Suppress("UNUSED_PARAMETER") permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_RECORD_AUDIO_PERMISSION) return false
        val pending = pendingPermissionResult
        pendingPermissionResult = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        pending?.success(granted)
        return true
    }

    /** 供 `MainActivity.onPause()` 调用：安全停止录音与播放，释放麦克风/解码器/音频焦点并抹除暗室临时语音。 */
    fun onHostPause() {
        runOnMainThread {
            if (isRecording) {
                cancelRecordingInternal(emitCancelled = true, reason = "host_paused")
            }
            stopPlaybackInternal(emitCompleted = true, reason = "host_paused")
            purgeVaultVoiceTempBestEffort()
        }
    }

    /** 供暗室锁定 / 退后台 / 整库恢复调用：立即阻断并停播暗室语音，彻底抹除 `cacheDir/vault_voice_tmp/`。 */
    fun onVaultLocked() {
        playbackGeneration.incrementAndGet()
        runOnMainThread {
            if (playbackIsVault || playbackVaultTempFile != null) {
                stopPlaybackInternal(emitCompleted = true, reason = "vault_locked")
            }
            purgeVaultVoiceTempBestEffort()
        }
    }

    /** 供 `MainActivity.onDestroy()` 调用：释放所有原生硬件资源、回调与临时文件。 */
    fun dispose() {
        disposed = true
        playbackGeneration.incrementAndGet()
        val pendingPerm = pendingPermissionResult
        pendingPermissionResult = null
        try {
            pendingPerm?.success(false)
        } catch (_: Exception) {
        }
        mainHandler.removeCallbacks(amplitudePollRunnable)
        mainHandler.removeCallbacks(playbackPollRunnable)
        cancelRecordingInternal(emitCancelled = false, reason = "disposed")
        stopPlaybackInternal(emitCompleted = false, reason = "disposed")
        purgeVaultVoiceTempBestEffort()
        eventSink = null
        ioExecutor.shutdownNow()
    }

    // =========================================================================
    // 权限申请
    // =========================================================================

    private fun hasRecordAudioPermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    private fun handleRequestPermission(result: MethodChannel.Result) {
        if (hasRecordAudioPermission()) {
            result.success(true)
            return
        }
        pendingPermissionResult?.let { previous ->
            try {
                previous.success(false)
            } catch (_: Exception) {
            }
        }
        pendingPermissionResult = result
        try {
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.RECORD_AUDIO),
                REQUEST_RECORD_AUDIO_PERMISSION,
            )
        } catch (error: Throwable) {
            pendingPermissionResult = null
            ErrorClassifier.DiagnosticRing.record(
                "voice_note",
                "request_permission",
                ErrorClassifier.classify(error, ErrorClassifier.CODE_PERMISSION_DENIED),
            )
            result.success(false)
        }
    }

    // =========================================================================
    // 离线 AAC 录制（44.1kHz / 64kbps / Mono / 60s 上限 / 原子提交）
    // =========================================================================

    private fun handleStartRecording(requestedMaxDurationMs: Int?): Map<String, Any> {
        if (!hasRecordAudioPermission()) {
            ErrorClassifier.DiagnosticRing.record("voice_note", "start_record", ErrorClassifier.CODE_PERMISSION_DENIED)
            return mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_PERMISSION_DENIED)
        }
        if (storageGate.isExclusiveActive) {
            ErrorClassifier.DiagnosticRing.record("voice_note", "start_record", ErrorClassifier.CODE_RESTORE_IN_PROGRESS)
            return mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_RESTORE_IN_PROGRESS)
        }
        if (isRecording) {
            return mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_BUSY)
        }
        if (!voiceDir.isDirectory && !voiceDir.mkdirs()) {
            return mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_IO_ERROR)
        }
        if (voiceDir.usableSpace in 1L until MIN_FREE_SPACE_BYTES) {
            ErrorClassifier.DiagnosticRing.record("voice_note", "start_record", ErrorClassifier.CODE_DISK_FULL)
            return mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_DISK_FULL)
        }

        // 录音前优雅停止语音播放并申请瞬态焦点，自动 duck/暂停背景剧场 BGM
        stopPlaybackInternal(emitCompleted = true, reason = "recording_started")
        requestRecordAudioFocus()

        val effectiveMax = (requestedMaxDurationMs ?: VoiceNoteSupport.MAX_DURATION_MS)
            .coerceIn(VoiceNoteSupport.MIN_DURATION_MS, VoiceNoteSupport.MAX_DURATION_MS)
        val targetName = VoiceNoteSupport.generateVoiceFileName()
        val tmpFile = File(voiceDir, ".$targetName.tmp")
        if (tmpFile.exists()) {
            tmpFile.delete()
        }

        var recorder: MediaRecorder? = null
        return try {
            recorder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(appContext)
            } else {
                @Suppress("DEPRECATION")
                MediaRecorder()
            }
            recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            recorder.setAudioEncodingBitRate(RECORD_BITRATE_BPS)
            recorder.setAudioSamplingRate(RECORD_SAMPLE_RATE_HZ)
            recorder.setAudioChannels(RECORD_CHANNELS)
            recorder.setMaxDuration(effectiveMax)
            recorder.setMaxFileSize(VoiceNoteSupport.MAX_VOICE_FILE_BYTES.toLong())
            recorder.setOutputFile(tmpFile.absolutePath)
            recorder.setOnInfoListener { _, what, _ ->
                if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_DURATION_REACHED ||
                    what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_FILESIZE_REACHED
                ) {
                    runOnMainThread { handleAutoStopRecording() }
                }
            }
            recorder.setOnErrorListener { _, _, _ ->
                runOnMainThread {
                    ErrorClassifier.DiagnosticRing.record("voice_note", "record_runtime", ErrorClassifier.CODE_IO_ERROR)
                    cancelRecordingInternal(emitCancelled = true, reason = "record_error")
                }
            }
            recorder.prepare()
            recorder.start()

            mediaRecorder = recorder
            isRecording = true
            recordTempFile = tmpFile
            activeRecordingTempName = tmpFile.name
            recordTargetFileName = targetName
            recordStartRealtimeMs = SystemClock.elapsedRealtime()
            recordMaxDurationMs = effectiveMax
            recordAutoStopping = false
            recordSamples.clear()

            mainHandler.removeCallbacks(amplitudePollRunnable)
            mainHandler.postDelayed(amplitudePollRunnable, AMPLITUDE_POLL_INTERVAL_MS)

            ErrorClassifier.DiagnosticRing.record("voice_note", "start_record", "ok")
            mapOf("ok" to true)
        } catch (error: Throwable) {
            try { recorder?.reset() } catch (_: Exception) {}
            try { recorder?.release() } catch (_: Exception) {}
            try { tmpFile.delete() } catch (_: Exception) {}
            abandonRecordAudioFocus()
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("voice_note", "start_record", code)
            mapOf("ok" to false, "errorCode" to code)
        }
    }

    private fun handleStopRecording(result: MethodChannel.Result) {
        if (!isRecording) {
            result.success(mapOf("ok" to false, "errorCode" to "not_recording"))
            return
        }
        finalizeRecordingAsync(isAutoStopped = false) { payload ->
            result.success(payload)
        }
    }

    private fun handleAutoStopRecording() {
        if (!isRecording || recordAutoStopping) return
        recordAutoStopping = true
        finalizeRecordingAsync(isAutoStopped = true) { payload ->
            if (payload["ok"] == true) {
                val event = LinkedHashMap<String, Any?>(payload)
                event["type"] = "record_auto_stopped"
                emitEvent(event)
            } else {
                emitEvent(
                    mapOf(
                        "type" to "record_cancelled",
                        "reason" to (payload["errorCode"] ?: "record_failed"),
                    ),
                )
            }
        }
    }

    private fun finalizeRecordingAsync(
        isAutoStopped: Boolean,
        onComplete: (Map<String, Any>) -> Unit,
    ) {
        mainHandler.removeCallbacks(amplitudePollRunnable)
        val recorder = mediaRecorder
        val tmpFile = recordTempFile
        val targetName = recordTargetFileName
        val elapsedMs = (SystemClock.elapsedRealtime() - recordStartRealtimeMs).toInt().coerceAtLeast(0)
        val maxLimit = recordMaxDurationMs
        val samplesCopy = ArrayList<Float>(recordSamples)

        mediaRecorder = null
        isRecording = false
        recordTempFile = null
        recordTargetFileName = null
        recordAutoStopping = false
        recordSamples.clear()

        var stopSucceeded = false
        try {
            recorder?.setOnInfoListener(null)
            recorder?.setOnErrorListener(null)
            recorder?.stop()
            stopSucceeded = true
        } catch (_: Throwable) {
            stopSucceeded = false
        } finally {
            try { recorder?.reset() } catch (_: Exception) {}
            try { recorder?.release() } catch (_: Exception) {}
            abandonRecordAudioFocus()
        }

        if (tmpFile == null || targetName == null || !VoiceNoteSupport.isValidVoiceFileName(targetName)) {
            activeRecordingTempName = null
            try { tmpFile?.delete() } catch (_: Exception) {}
            onComplete(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_IO_ERROR))
            return
        }

        if (!isAutoStopped && elapsedMs < VoiceNoteSupport.MIN_DURATION_MS) {
            activeRecordingTempName = null
            try { tmpFile.delete() } catch (_: Exception) {}
            onComplete(mapOf("ok" to false, "errorCode" to "too_short"))
            return
        }

        if (!stopSucceeded) {
            activeRecordingTempName = null
            try { tmpFile.delete() } catch (_: Exception) {}
            val code = if (elapsedMs < VoiceNoteSupport.MIN_DURATION_MS) "too_short" else ErrorClassifier.CODE_IO_ERROR
            ErrorClassifier.DiagnosticRing.record("voice_note", "stop_record", code)
            onComplete(mapOf("ok" to false, "errorCode" to code))
            return
        }

        ioExecutor.execute {
            val payload: Map<String, Any> = try {
                if (!tmpFile.isFile || tmpFile.length() < 12L) {
                    tmpFile.delete()
                    mapOf("ok" to false, "errorCode" to "too_short")
                } else if (tmpFile.length() > VoiceNoteSupport.MAX_VOICE_FILE_BYTES.toLong()) {
                    tmpFile.delete()
                    mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_AUDIO_TOO_LARGE)
                } else if (!VoiceNoteSupport.isValidM4aFile(tmpFile)) {
                    tmpFile.delete()
                    mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_UNSUPPORTED_AUDIO)
                } else {
                    val probedDuration = probeDurationMs(tmpFile)
                    val resolvedDuration = (if (probedDuration > 0) probedDuration else elapsedMs)
                        .coerceIn(0, maxLimit)
                    if (!isAutoStopped && resolvedDuration < VoiceNoteSupport.MIN_DURATION_MS) {
                        tmpFile.delete()
                        mapOf("ok" to false, "errorCode" to "too_short")
                    } else {
                        val finalDuration = resolvedDuration.coerceIn(VoiceNoteSupport.MIN_DURATION_MS, maxLimit)
                        val finalFile = File(voiceDir, targetName)
                        storageGate.withSharedAccess {
                            try {
                                FileOutputStream(tmpFile, true).use { fos ->
                                    fos.fd.sync()
                                }
                            } catch (_: Exception) {
                            }
                            Os.rename(tmpFile.absolutePath, finalFile.absolutePath)
                        }
                        val sha256 = VoiceNoteSupport.sha256Hex(finalFile)
                        val fileSizeBytes = finalFile.length()
                        val waveformBars = VoiceNoteSupport
                            .resampleWaveform(samplesCopy, VoiceNoteSupport.DEFAULT_WAVEFORM_BARS)
                            .map { it.toDouble() }
                        ErrorClassifier.DiagnosticRing.record("voice_note", "stop_record", "ok")
                        mapOf(
                            "ok" to true,
                            "voiceFileName" to targetName,
                            "durationMs" to finalDuration,
                            "waveformBars" to waveformBars,
                            "sha256" to sha256,
                            "fileSizeBytes" to fileSizeBytes,
                        )
                    }
                }
            } catch (error: Throwable) {
                try { tmpFile.delete() } catch (_: Exception) {}
                val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                ErrorClassifier.DiagnosticRing.record("voice_note", "stop_record", code)
                mapOf("ok" to false, "errorCode" to code)
            } finally {
                activeRecordingTempName = null
            }
            runOnMainThread {
                onComplete(payload)
            }
        }
    }

    private fun cancelRecordingInternal(emitCancelled: Boolean, reason: String) {
        mainHandler.removeCallbacks(amplitudePollRunnable)
        val recorder = mediaRecorder
        val tmpFile = recordTempFile
        val wasRecording = isRecording || recorder != null

        mediaRecorder = null
        isRecording = false
        recordTempFile = null
        activeRecordingTempName = null
        recordTargetFileName = null
        recordAutoStopping = false
        recordSamples.clear()

        if (recorder != null) {
            try { recorder.setOnInfoListener(null) } catch (_: Exception) {}
            try { recorder.setOnErrorListener(null) } catch (_: Exception) {}
            try { recorder.stop() } catch (_: Exception) {}
            try { recorder.reset() } catch (_: Exception) {}
            try { recorder.release() } catch (_: Exception) {}
        }
        try { tmpFile?.delete() } catch (_: Exception) {}
        abandonRecordAudioFocus()

        if (wasRecording && emitCancelled) {
            emitEvent(
                mapOf(
                    "type" to "record_cancelled",
                    "reason" to reason,
                ),
            )
        }
    }

    // =========================================================================
    // 语音播放（支持公开 user_voice/ 与暗室受控临时解密播放）
    // =========================================================================

    private fun handlePlay(
        voiceFileName: String?,
        positionMs: Int,
        isVault: Boolean,
        vaultId: String?,
        result: MethodChannel.Result,
    ) {
        if (isRecording) {
            result.success(false)
            return
        }
        val trimmedName = voiceFileName?.trim().orEmpty()
        val trimmedVaultId = vaultId?.trim()?.takeIf { it.isNotEmpty() }

        // 若同一条语音正处于暂停态且无需重开暗室解密，直接续播
        val existingMp = mediaPlayer
        val sameLogicalKey = if (isVault) {
            playbackIsVault && playbackVaultId == (trimmedVaultId ?: trimmedName) && playbackLogicalName == (trimmedName.ifEmpty { trimmedVaultId ?: "" })
        } else {
            !playbackIsVault && playbackLogicalName == trimmedName
        }
        if (existingMp != null && playbackPrepared && sameLogicalKey && !isPlayingSafe(existingMp)) {
            if (!requestPlaybackAudioFocus()) {
                result.success(false)
                return
            }
            try {
                if (positionMs > 0) {
                    val dur = playbackDurationMs.coerceAtLeast(safeDuration(existingMp))
                    val targetPos = if (dur > 0) positionMs.coerceIn(0, dur) else positionMs
                    existingMp.seekTo(targetPos)
                }
                existingMp.setVolume(1.0f, 1.0f)
                existingMp.start()
                startPlaybackProgressPolling()
                result.success(true)
                return
            } catch (_: Exception) {
                // 失败则回落到重新加载播放
            }
        }

        // 先停止旧播放并清理一切旧暗室临时明文
        stopPlaybackInternal(emitCompleted = false, reason = "superseded")
        val gen = playbackGeneration.incrementAndGet()

        if (!isVault && !VoiceNoteSupport.isValidVoiceFileName(trimmedName)) {
            ErrorClassifier.DiagnosticRing.record("voice_note", "play", ErrorClassifier.CODE_INVALID_FILE_NAME)
            result.success(false)
            return
        }
        val effectiveVaultId = if (isVault) {
            val candidate = trimmedVaultId ?: trimmedName
            if (!VaultCryptoEngine.isSafeVaultVoiceId(candidate)) {
                ErrorClassifier.DiagnosticRing.record("voice_note", "play_vault", ErrorClassifier.CODE_INVALID_FILE_NAME)
                result.success(false)
                return
            }
            candidate
        } else {
            null
        }
        val logicalName = if (isVault) (trimmedName.ifEmpty { effectiveVaultId!! }) else trimmedName

        ioExecutor.execute {
            var tempVaultFile: File? = null
            val sourceFile: File? = try {
                if (isVault) {
                    val decrypted = vaultController.decryptVoiceToTempForPlayback(
                        vaultId = effectiveVaultId!!,
                        cacheDir = appContext.cacheDir,
                    )
                    tempVaultFile = decrypted
                    if (!VoiceNoteSupport.isValidM4aFile(decrypted)) {
                        secureDeleteFile(decrypted)
                        tempVaultFile = null
                        null
                    } else {
                        decrypted
                    }
                } else {
                    resolvePublicVoiceFile(trimmedName)?.takeIf { VoiceNoteSupport.isValidM4aFile(it) }
                }
            } catch (error: Throwable) {
                tempVaultFile?.let(::secureDeleteFile)
                tempVaultFile = null
                ErrorClassifier.DiagnosticRing.record(
                    "voice_note",
                    if (isVault) "play_vault" else "play",
                    ErrorClassifier.classify(error, ErrorClassifier.CODE_DECODE_FAILED),
                )
                null
            }

            if (sourceFile == null || disposed || playbackGeneration.get() != gen) {
                tempVaultFile?.let(::secureDeleteFile)
                runOnMainThread { result.success(false) }
                return@execute
            }

            var preparedPlayer: MediaPlayer? = null
            var durationMs = 0
            try {
                val mp = MediaPlayer()
                preparedPlayer = mp
                mp.setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build(),
                )
                mp.setDataSource(sourceFile.absolutePath)
                mp.prepare()
                durationMs = safeDuration(mp)
            } catch (error: Throwable) {
                try { preparedPlayer?.reset() } catch (_: Exception) {}
                try { preparedPlayer?.release() } catch (_: Exception) {}
                tempVaultFile?.let(::secureDeleteFile)
                ErrorClassifier.DiagnosticRing.record(
                    "voice_note",
                    "play_prepare",
                    ErrorClassifier.classify(error, ErrorClassifier.CODE_DECODE_FAILED),
                )
                runOnMainThread { result.success(false) }
                return@execute
            }

            val readyPlayer = preparedPlayer
            val readyTempFile = tempVaultFile
            runOnMainThread {
                if (disposed || playbackGeneration.get() != gen || isRecording) {
                    try { readyPlayer.reset() } catch (_: Exception) {}
                    try { readyPlayer.release() } catch (_: Exception) {}
                    readyTempFile?.let(::secureDeleteFile)
                    result.success(false)
                    return@runOnMainThread
                }

                if (!requestPlaybackAudioFocus()) {
                    try { readyPlayer.reset() } catch (_: Exception) {}
                    try { readyPlayer.release() } catch (_: Exception) {}
                    readyTempFile?.let(::secureDeleteFile)
                    result.success(false)
                    return@runOnMainThread
                }

                mediaPlayer = readyPlayer
                playbackPrepared = true
                playbackLogicalName = logicalName
                playbackVaultId = effectiveVaultId
                playbackIsVault = isVault
                playbackDurationMs = durationMs
                playbackVaultTempFile = readyTempFile

                readyPlayer.setOnCompletionListener {
                    if (mediaPlayer !== readyPlayer) return@setOnCompletionListener
                    val finishedDuration = playbackDurationMs
                    val finishedName = playbackLogicalName ?: ""
                    stopPlaybackInternal(emitCompleted = false, reason = "completed")
                    emitEvent(
                        mapOf(
                            "type" to "playback_completed",
                            "voiceFileName" to finishedName,
                            "positionMs" to finishedDuration,
                            "durationMs" to finishedDuration,
                        ),
                    )
                }
                readyPlayer.setOnErrorListener { _, _, _ ->
                    if (mediaPlayer !== readyPlayer) return@setOnErrorListener true
                    val failedName = playbackLogicalName ?: ""
                    ErrorClassifier.DiagnosticRing.record("voice_note", "playback", ErrorClassifier.CODE_DECODE_FAILED)
                    stopPlaybackInternal(emitCompleted = false, reason = "error")
                    emitEvent(
                        mapOf(
                            "type" to "playback_completed",
                            "voiceFileName" to failedName,
                            "errorCode" to ErrorClassifier.CODE_DECODE_FAILED,
                        ),
                    )
                    true
                }

                try {
                    if (positionMs > 0) {
                        val target = if (durationMs > 0) positionMs.coerceIn(0, durationMs) else positionMs
                        readyPlayer.seekTo(target)
                    }
                    readyPlayer.setVolume(1.0f, 1.0f)
                    readyPlayer.start()
                    emitEvent(
                        mapOf(
                            "type" to "playback_progress",
                            "voiceFileName" to logicalName,
                            "positionMs" to safeCurrentPosition(readyPlayer),
                            "durationMs" to durationMs,
                            "isPlaying" to true,
                        ),
                    )
                    startPlaybackProgressPolling()
                    result.success(true)
                } catch (error: Throwable) {
                    ErrorClassifier.DiagnosticRing.record(
                        "voice_note",
                        "play_start",
                        ErrorClassifier.classify(error, ErrorClassifier.CODE_DECODE_FAILED),
                    )
                    stopPlaybackInternal(emitCompleted = false, reason = "start_failed")
                    result.success(false)
                }
            }
        }
    }

    private fun handlePause(): Boolean {
        val mp = mediaPlayer ?: return false
        if (!playbackPrepared) return false
        mainHandler.removeCallbacks(playbackPollRunnable)
        return try {
            if (mp.isPlaying) {
                mp.pause()
            }
            abandonPlaybackAudioFocus()
            emitEvent(
                mapOf(
                    "type" to "playback_progress",
                    "voiceFileName" to (playbackLogicalName ?: ""),
                    "positionMs" to safeCurrentPosition(mp),
                    "durationMs" to playbackDurationMs,
                    "isPlaying" to false,
                ),
            )
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun handleSeek(positionMs: Int): Boolean {
        val mp = mediaPlayer ?: return false
        if (!playbackPrepared) return false
        return try {
            val dur = playbackDurationMs.coerceAtLeast(safeDuration(mp))
            playbackDurationMs = dur
            val target = if (dur > 0) positionMs.coerceIn(0, dur) else positionMs.coerceAtLeast(0)
            mp.seekTo(target)
            emitEvent(
                mapOf(
                    "type" to "playback_progress",
                    "voiceFileName" to (playbackLogicalName ?: ""),
                    "positionMs" to target,
                    "durationMs" to dur,
                    "isPlaying" to isPlayingSafe(mp),
                ),
            )
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun stopPlaybackInternal(emitCompleted: Boolean, reason: String) {
        mainHandler.removeCallbacks(playbackPollRunnable)
        playbackGeneration.incrementAndGet()
        val mp = mediaPlayer
        val wasActive = mp != null
        val prevName = playbackLogicalName ?: ""
        val prevDuration = playbackDurationMs
        val tempFile = playbackVaultTempFile

        mediaPlayer = null
        playbackPrepared = false
        playbackLogicalName = null
        playbackVaultId = null
        playbackIsVault = false
        playbackDurationMs = 0
        playbackVaultTempFile = null

        if (mp != null) {
            try { mp.setOnCompletionListener(null) } catch (_: Exception) {}
            try { mp.setOnErrorListener(null) } catch (_: Exception) {}
            try {
                if (mp.isPlaying) {
                    mp.stop()
                }
            } catch (_: Exception) {}
            try { mp.reset() } catch (_: Exception) {}
            try { mp.release() } catch (_: Exception) {}
        }
        tempFile?.let(::secureDeleteFile)
        abandonPlaybackAudioFocus()

        if (wasActive && emitCompleted) {
            emitEvent(
                mapOf(
                    "type" to "playback_completed",
                    "voiceFileName" to prevName,
                    "durationMs" to prevDuration,
                    "reason" to reason,
                ),
            )
        }
    }

    private fun startPlaybackProgressPolling() {
        mainHandler.removeCallbacks(playbackPollRunnable)
        mainHandler.postDelayed(playbackPollRunnable, PLAYBACK_POLL_INTERVAL_MS)
    }

    // =========================================================================
    // 文件删除与孤儿清理
    // =========================================================================

    private fun handleDeleteVoiceFile(voiceFileName: String?, result: MethodChannel.Result) {
        val clean = voiceFileName?.trim()
        if (!VoiceNoteSupport.isValidVoiceFileName(clean)) {
            result.success(false)
            return
        }
        val safeName = clean!!
        if (!playbackIsVault && playbackLogicalName == safeName) {
            stopPlaybackInternal(emitCompleted = true, reason = "deleted")
        }
        ioExecutor.execute {
            val deleted = try {
                storageGate.withSharedAccess {
                    val target = resolvePublicVoiceFile(safeName)
                    target != null && target.delete()
                }
            } catch (_: Throwable) {
                false
            }
            runOnMainThread { result.success(deleted) }
        }
    }

    private fun handlePruneOrphanVoiceFiles(
        referencedFileNames: List<String>,
        result: MethodChannel.Result,
    ) {
        val allowedRefs = referencedFileNames
            .mapNotNull { VoiceNoteSupport.extractValidVoiceFileName(it) }
            .toSet()
        ioExecutor.execute {
            val removedCount = try {
                storageGate.withSharedAccess {
                    val dir = voiceDir
                    if (!dir.isDirectory) {
                        0
                    } else {
                        val now = System.currentTimeMillis()
                        val activeTmp = activeRecordingTempName
                        val playingPublic = if (!playbackIsVault) playbackLogicalName else null
                        var count = 0
                        dir.listFiles()?.forEach { file ->
                            if (!file.isFile) return@forEach
                            val name = file.name
                            if (name == activeTmp || name == playingPublic) return@forEach
                            if (name.endsWith(".tmp")) {
                                if (now - file.lastModified() > STALE_TMP_AGE_MS && file.delete()) {
                                    count++
                                }
                                return@forEach
                            }
                            if (VoiceNoteSupport.isValidVoiceFileName(name) && name !in allowedRefs) {
                                if (file.delete()) {
                                    count++
                                }
                            }
                        }
                        count
                    }
                }
            } catch (_: Throwable) {
                0
            }
            runOnMainThread { result.success(removedCount) }
        }
    }

    // =========================================================================
    // 音频焦点与辅助方法
    // =========================================================================

    private fun requestRecordAudioFocus(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val req = (recordFocusRequest as? AudioFocusRequest)
                    ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                        .setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_MEDIA)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                                .build(),
                        )
                        .setOnAudioFocusChangeListener(recordFocusListener)
                        .build()
                        .also { recordFocusRequest = it }
                audioManager.requestAudioFocus(req) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            } else {
                @Suppress("DEPRECATION")
                audioManager.requestAudioFocus(
                    recordFocusListener,
                    AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT,
                ) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            }
        } catch (_: Exception) {
            true
        }
    }

    private fun abandonRecordAudioFocus() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                (recordFocusRequest as? AudioFocusRequest)?.let {
                    audioManager.abandonAudioFocusRequest(it)
                }
                recordFocusRequest = null
            } else {
                @Suppress("DEPRECATION")
                audioManager.abandonAudioFocus(recordFocusListener)
            }
        } catch (_: Exception) {
        }
    }

    private fun requestPlaybackAudioFocus(): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val req = (playbackFocusRequest as? AudioFocusRequest)
                    ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                        .setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_MEDIA)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                                .build(),
                        )
                        .setOnAudioFocusChangeListener(playbackFocusListener)
                        .build()
                        .also { playbackFocusRequest = it }
                audioManager.requestAudioFocus(req) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            } else {
                @Suppress("DEPRECATION")
                audioManager.requestAudioFocus(
                    playbackFocusListener,
                    AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK,
                ) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            }
        } catch (_: Exception) {
            true
        }
    }

    private fun abandonPlaybackAudioFocus() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                (playbackFocusRequest as? AudioFocusRequest)?.let {
                    audioManager.abandonAudioFocusRequest(it)
                }
                playbackFocusRequest = null
            } else {
                @Suppress("DEPRECATION")
                audioManager.abandonAudioFocus(playbackFocusListener)
            }
        } catch (_: Exception) {
        }
    }

    private fun resolvePublicVoiceFile(voiceFileName: String): File? {
        if (!VoiceNoteSupport.isValidVoiceFileName(voiceFileName)) return null
        return try {
            val dirCanon = voiceDir.canonicalFile
            val target = File(dirCanon, voiceFileName).canonicalFile
            if (target.parentFile == dirCanon && target.isFile && target.canRead()) {
                target
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun probeDurationMs(file: File): Int {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(file.absolutePath)
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toIntOrNull() ?: 0
        } catch (_: Exception) {
            0
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun purgeVaultVoiceTempBestEffort() {
        try {
            VaultCryptoEngine.purgeVaultVoiceTemp(appContext.cacheDir)
        } catch (_: Exception) {
        }
    }

    private fun secureDeleteFile(file: File) {
        try {
            if (file.isFile) {
                val len = file.length().coerceAtMost(VoiceNoteSupport.MAX_VOICE_FILE_BYTES.toLong())
                if (len > 0L) {
                    val zeros = ByteArray(minOf(len, 16 * 1024L).toInt())
                    FileOutputStream(file).use { out ->
                        var remaining = len
                        while (remaining > 0L) {
                            val chunk = minOf(remaining, zeros.size.toLong()).toInt()
                            out.write(zeros, 0, chunk)
                            remaining -= chunk.toLong()
                        }
                        out.flush()
                    }
                }
                file.delete()
            }
        } catch (_: Exception) {
            try { file.delete() } catch (_: Exception) {}
        }
    }

    private fun isPlayingSafe(mp: MediaPlayer): Boolean = try {
        mp.isPlaying
    } catch (_: Exception) {
        false
    }

    private fun safeCurrentPosition(mp: MediaPlayer): Int = try {
        mp.currentPosition.coerceAtLeast(0)
    } catch (_: Exception) {
        0
    }

    private fun safeDuration(mp: MediaPlayer): Int = try {
        mp.duration.coerceAtLeast(0)
    } catch (_: Exception) {
        0
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        runOnMainThread {
            if (!disposed) {
                try {
                    eventSink?.success(payload)
                } catch (_: Exception) {
                }
            }
        }
    }

    private fun runOnMainThread(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }
}
