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

    // ---- 录音会话态（主线程管理状态机，MediaRecorder 硬件管线与磁盘 I/O 全在 ioExecutor 串行执行） ----
    private val recordGeneration = AtomicLong(0L)
    private var mediaRecorder: MediaRecorder? = null
    private var isRecording = false
    private var isStartingRecording = false
    private var isFinalizingRecording = false
    private var activeRecordGeneration = 0L
    private var finalizingGeneration = 0L
    private val pendingFinalizeCallbacks = ArrayList<(Map<String, Any>) -> Unit>()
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
        if (change == AudioManager.AUDIOFOCUS_LOSS ||
            change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
        ) {
            runOnMainThread {
                if (isRecording || isStartingRecording) {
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
                handleAutoStopRecording(activeRecordGeneration)
            } else {
                mainHandler.postDelayed(this, AMPLITUDE_POLL_INTERVAL_MS)
            }
        }
    }

    // ---- 播放会话态（受主线程与 playbackGeneration 共同保护，跨线程字段加 @Volatile） ----
    private val playbackGeneration = AtomicLong(0L)
    private var mediaPlayer: MediaPlayer? = null
    private var playbackPrepared = false
    @Volatile
    private var playbackLogicalName: String? = null
    private var playbackVaultId: String? = null
    @Volatile
    private var playbackIsVault = false
    private var coViewMuted = false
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
                        if (!coViewMuted) mp.setVolume(0.25f, 0.25f)
                    } catch (_: Exception) {
                    }
                }
                AudioManager.AUDIOFOCUS_GAIN -> {
                    try {
                        if (!coViewMuted) mp.setVolume(1.0f, 1.0f)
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
                handleStartRecording(maxDurationMs, result)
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
                val explicitPositionMs = call.argument<Number>("positionMs")?.toInt()
                    ?: call.argument<Number>("startPositionMs")?.toInt()
                val isVault = call.argument<Boolean>("isVault") ?: false
                val vaultId = call.argument<String>("vaultId")
                handlePlay(
                    muted = !isVault && call.argument<Boolean>("coViewMuted") == true,
                    voiceFileName = voiceFileName,
                    positionMs = explicitPositionMs?.coerceAtLeast(0),
                    isVault = isVault,
                    vaultId = vaultId,
                    result = result,
                )
            }
            "muteCoViewVoice" -> {
                val matches = !playbackIsVault && playbackLogicalName != null &&
                    playbackLogicalName == call.argument<String>("voiceFileName")
                if (matches) {
                    coViewMuted = call.argument<Boolean>("muted") == true
                    val level = if (coViewMuted) 0f else 1f
                    mediaPlayer?.setVolume(level, level)
                }
                result.success(matches)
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
            if (isRecording || isStartingRecording) {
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
        recordGeneration.incrementAndGet()
        playbackGeneration.incrementAndGet()
        val pendingPerm = pendingPermissionResult
        pendingPermissionResult = null
        try {
            pendingPerm?.success(false)
        } catch (_: Exception) {
        }
        val staleFinalizeCallbacks = ArrayList(pendingFinalizeCallbacks)
        pendingFinalizeCallbacks.clear()
        isFinalizingRecording = false
        for (cb in staleFinalizeCallbacks) {
            try {
                cb(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_CANCELLED))
            } catch (_: Exception) {
            }
        }
        mainHandler.removeCallbacks(amplitudePollRunnable)
        mainHandler.removeCallbacks(playbackPollRunnable)
        cancelRecordingInternal(emitCancelled = false, reason = "disposed", releaseSynchronously = true)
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
    // 离线 AAC 录制（44.1kHz / 64kbps / Mono / 60s 上限 / 全异步 ioExecutor + 原子提交）
    // =========================================================================

    private fun handleStartRecording(requestedMaxDurationMs: Int?, result: MethodChannel.Result) {
        if (!hasRecordAudioPermission()) {
            ErrorClassifier.DiagnosticRing.record("voice_note", "start_record", ErrorClassifier.CODE_PERMISSION_DENIED)
            result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_PERMISSION_DENIED))
            return
        }
        if (storageGate.isExclusiveActive) {
            ErrorClassifier.DiagnosticRing.record("voice_note", "start_record", ErrorClassifier.CODE_RESTORE_IN_PROGRESS)
            result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_RESTORE_IN_PROGRESS))
            return
        }
        if (isRecording || isStartingRecording || isFinalizingRecording) {
            result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_BUSY))
            return
        }

        // 录音前优雅停止语音播放并申请瞬态焦点，自动 duck/暂停背景剧场 BGM
        stopPlaybackInternal(emitCompleted = true, reason = "recording_started")
        requestRecordAudioFocus()

        val effectiveMax = (requestedMaxDurationMs ?: VoiceNoteSupport.MAX_DURATION_MS)
            .coerceIn(VoiceNoteSupport.MIN_DURATION_MS, VoiceNoteSupport.MAX_DURATION_MS)
        val targetName = VoiceNoteSupport.generateVoiceFileName()
        val gen = recordGeneration.incrementAndGet()
        isStartingRecording = true
        activeRecordGeneration = gen
        recordAutoStopping = false
        recordSamples.clear()

        try {
            ioExecutor.execute {
                if (disposed || recordGeneration.get() != gen) {
                    runOnMainThread {
                        if (activeRecordGeneration == gen) {
                            isStartingRecording = false
                            abandonRecordAudioFocus()
                        }
                        result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_CANCELLED))
                    }
                    return@execute
                }

                val dir = voiceDir
                if (!dir.isDirectory && !dir.mkdirs()) {
                    runOnMainThread {
                        if (activeRecordGeneration == gen) {
                            isStartingRecording = false
                            abandonRecordAudioFocus()
                        }
                        result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_IO_ERROR))
                    }
                    return@execute
                }
                if (dir.usableSpace in 1L until MIN_FREE_SPACE_BYTES) {
                    ErrorClassifier.DiagnosticRing.record("voice_note", "start_record", ErrorClassifier.CODE_DISK_FULL)
                    runOnMainThread {
                        if (activeRecordGeneration == gen) {
                            isStartingRecording = false
                            abandonRecordAudioFocus()
                        }
                        result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_DISK_FULL))
                    }
                    return@execute
                }

                val tmpFile = File(dir, ".$targetName.tmp")
                if (tmpFile.exists()) {
                    try { tmpFile.delete() } catch (_: Exception) {}
                }
                if (recordGeneration.get() == gen) {
                    activeRecordingTempName = tmpFile.name
                }

                var recorder: MediaRecorder? = null
                try {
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
                            runOnMainThread { handleAutoStopRecording(gen) }
                        }
                    }
                    recorder.setOnErrorListener { _, _, _ ->
                        runOnMainThread {
                            if (activeRecordGeneration == gen && (isRecording || isStartingRecording)) {
                                ErrorClassifier.DiagnosticRing.record(
                                    "voice_note",
                                    "record_runtime",
                                    ErrorClassifier.CODE_IO_ERROR,
                                )
                                cancelRecordingInternal(emitCancelled = true, reason = "record_error")
                            }
                        }
                    }
                    recorder.prepare()
                    recorder.start()
                } catch (error: Throwable) {
                    releaseRecorderQuietly(recorder, stopFirst = false)
                    try { tmpFile.delete() } catch (_: Exception) {}
                    if (recordGeneration.get() == gen && activeRecordingTempName == tmpFile.name) {
                        activeRecordingTempName = null
                    }
                    val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("voice_note", "start_record", code)
                    runOnMainThread {
                        if (activeRecordGeneration == gen) {
                            isStartingRecording = false
                            abandonRecordAudioFocus()
                        }
                        result.success(mapOf("ok" to false, "errorCode" to code))
                    }
                    return@execute
                }

                if (disposed || recordGeneration.get() != gen) {
                    releaseRecorderQuietly(recorder, stopFirst = true)
                    try { tmpFile.delete() } catch (_: Exception) {}
                    if (recordGeneration.get() == gen && activeRecordingTempName == tmpFile.name) {
                        activeRecordingTempName = null
                    }
                    runOnMainThread {
                        if (activeRecordGeneration == gen) {
                            isStartingRecording = false
                            abandonRecordAudioFocus()
                        }
                        result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_CANCELLED))
                    }
                    return@execute
                }

                val readyRecorder = recorder
                val startedAtMs = SystemClock.elapsedRealtime()
                runOnMainThread {
                    if (disposed || recordGeneration.get() != gen) {
                        dispatchRecorderCleanup(readyRecorder, tmpFile, stopFirst = true)
                        result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_CANCELLED))
                        return@runOnMainThread
                    }

                    isStartingRecording = false
                    mediaRecorder = readyRecorder
                    isRecording = true
                    recordTempFile = tmpFile
                    activeRecordingTempName = tmpFile.name
                    recordTargetFileName = targetName
                    recordStartRealtimeMs = startedAtMs
                    recordMaxDurationMs = effectiveMax
                    recordAutoStopping = false
                    recordSamples.clear()

                    mainHandler.removeCallbacks(amplitudePollRunnable)
                    mainHandler.postDelayed(amplitudePollRunnable, AMPLITUDE_POLL_INTERVAL_MS)

                    ErrorClassifier.DiagnosticRing.record("voice_note", "start_record", "ok")
                    result.success(mapOf("ok" to true))
                }
            }
        } catch (_: Throwable) {
            if (activeRecordGeneration == gen) {
                isStartingRecording = false
                activeRecordingTempName = null
                abandonRecordAudioFocus()
            }
            result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_BUSY))
        }
    }

    private fun handleStopRecording(result: MethodChannel.Result) {
        if (isFinalizingRecording) {
            pendingFinalizeCallbacks.add { payload -> result.success(payload) }
            return
        }
        if (isStartingRecording) {
            cancelRecordingInternal(emitCancelled = false, reason = "too_short")
            result.success(mapOf("ok" to false, "errorCode" to "too_short"))
            return
        }
        if (!isRecording) {
            result.success(mapOf("ok" to false, "errorCode" to "not_recording"))
            return
        }
        finalizeRecordingAsync(isAutoStopped = false, expectedGen = activeRecordGeneration) { payload ->
            result.success(payload)
        }
    }

    private fun handleAutoStopRecording(expectedGen: Long? = null) {
        if (!isRecording || recordAutoStopping) return
        if (expectedGen != null && activeRecordGeneration != expectedGen) return
        recordAutoStopping = true
        finalizeRecordingAsync(isAutoStopped = true, expectedGen = activeRecordGeneration) { payload ->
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
        expectedGen: Long,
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

        isFinalizingRecording = true
        finalizingGeneration = expectedGen
        pendingFinalizeCallbacks.add(onComplete)

        val finishOnMain: (Map<String, Any>) -> Unit = { payload ->
            runOnMainThread {
                val callbacks = if (finalizingGeneration == expectedGen) {
                    isFinalizingRecording = false
                    ArrayList(pendingFinalizeCallbacks).also { pendingFinalizeCallbacks.clear() }
                } else {
                    emptyList()
                }
                for (cb in callbacks) {
                    try {
                        cb(payload)
                    } catch (_: Exception) {
                    }
                }
            }
        }

        try {
            ioExecutor.execute {
                val payload: Map<String, Any> = try {
                    var stopSucceeded = false
                    try {
                        recorder?.setOnInfoListener(null)
                        recorder?.setOnErrorListener(null)
                        recorder?.stop()
                        stopSucceeded = true
                    } catch (_: Throwable) {
                        stopSucceeded = false
                    } finally {
                        releaseRecorderQuietly(recorder, stopFirst = false)
                        runOnMainThread {
                            if (recordGeneration.get() == expectedGen) {
                                abandonRecordAudioFocus()
                            }
                        }
                    }

                    if (tmpFile == null || targetName == null || !VoiceNoteSupport.isValidVoiceFileName(targetName)) {
                        try { tmpFile?.delete() } catch (_: Exception) {}
                        mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_IO_ERROR)
                    } else if (!isAutoStopped && elapsedMs < VoiceNoteSupport.MIN_DURATION_MS) {
                        try { tmpFile.delete() } catch (_: Exception) {}
                        mapOf("ok" to false, "errorCode" to "too_short")
                    } else if (!stopSucceeded && !isAutoStopped) {
                        try { tmpFile.delete() } catch (_: Exception) {}
                        val code = if (elapsedMs < VoiceNoteSupport.MIN_DURATION_MS) {
                            "too_short"
                        } else {
                            ErrorClassifier.CODE_IO_ERROR
                        }
                        ErrorClassifier.DiagnosticRing.record("voice_note", "stop_record", code)
                        mapOf("ok" to false, "errorCode" to code)
                    } else if (!tmpFile.isFile || tmpFile.length() < 12L) {
                        try { tmpFile.delete() } catch (_: Exception) {}
                        val code = if (!stopSucceeded) ErrorClassifier.CODE_IO_ERROR else "too_short"
                        ErrorClassifier.DiagnosticRing.record("voice_note", "stop_record", code)
                        mapOf("ok" to false, "errorCode" to code)
                    } else if (tmpFile.length() > VoiceNoteSupport.MAX_VOICE_FILE_BYTES.toLong()) {
                        try { tmpFile.delete() } catch (_: Exception) {}
                        mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_AUDIO_TOO_LARGE)
                    } else if (!VoiceNoteSupport.isValidM4aFile(tmpFile)) {
                        try { tmpFile.delete() } catch (_: Exception) {}
                        val code = if (!stopSucceeded) ErrorClassifier.CODE_IO_ERROR else ErrorClassifier.CODE_UNSUPPORTED_AUDIO
                        ErrorClassifier.DiagnosticRing.record("voice_note", "stop_record", code)
                        mapOf("ok" to false, "errorCode" to code)
                    } else {
                        val probedDuration = probeDurationMs(tmpFile)
                        val resolvedDuration = (if (probedDuration > 0) probedDuration else elapsedMs)
                            .coerceIn(0, maxLimit)
                        val meetsDuration = if (!stopSucceeded) {
                            // 60s 自动停录由底层先行停录导致 stop() 抛异常时，需确认文件有效且时长达标方可提交
                            resolvedDuration >= VoiceNoteSupport.MIN_DURATION_MS
                        } else {
                            isAutoStopped || resolvedDuration >= VoiceNoteSupport.MIN_DURATION_MS
                        }
                        if (!meetsDuration) {
                            try { tmpFile.delete() } catch (_: Exception) {}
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
                    try { tmpFile?.delete() } catch (_: Exception) {}
                    val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                    ErrorClassifier.DiagnosticRing.record("voice_note", "stop_record", code)
                    mapOf("ok" to false, "errorCode" to code)
                } finally {
                    if (tmpFile != null &&
                        recordGeneration.get() == expectedGen &&
                        activeRecordingTempName == tmpFile.name
                    ) {
                        activeRecordingTempName = null
                    }
                }
                finishOnMain(payload)
            }
        } catch (_: Throwable) {
            releaseRecorderQuietly(recorder, stopFirst = false)
            try { tmpFile?.delete() } catch (_: Exception) {}
            if (tmpFile != null &&
                recordGeneration.get() == expectedGen &&
                activeRecordingTempName == tmpFile.name
            ) {
                activeRecordingTempName = null
            }
            abandonRecordAudioFocus()
            finishOnMain(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_IO_ERROR))
        }
    }

    private fun cancelRecordingInternal(
        emitCancelled: Boolean,
        reason: String,
        releaseSynchronously: Boolean = false,
    ) {
        mainHandler.removeCallbacks(amplitudePollRunnable)
        val recorder = mediaRecorder
        val tmpFile = recordTempFile
        val wasRecording = isRecording || isStartingRecording || recorder != null

        recordGeneration.incrementAndGet()
        mediaRecorder = null
        isRecording = false
        isStartingRecording = false
        recordTempFile = null
        activeRecordingTempName = null
        recordTargetFileName = null
        recordAutoStopping = false
        recordSamples.clear()

        if (recorder != null || tmpFile != null) {
            if (releaseSynchronously) {
                releaseRecorderQuietly(recorder, stopFirst = true)
                try { tmpFile?.delete() } catch (_: Exception) {}
            } else {
                dispatchRecorderCleanup(recorder, tmpFile, stopFirst = true)
            }
        }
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

    private fun releaseRecorderQuietly(recorder: MediaRecorder?, stopFirst: Boolean) {
        if (recorder == null) return
        try { recorder.setOnInfoListener(null) } catch (_: Exception) {}
        try { recorder.setOnErrorListener(null) } catch (_: Exception) {}
        if (stopFirst) {
            try { recorder.stop() } catch (_: Throwable) {}
        }
        try { recorder.reset() } catch (_: Exception) {}
        try { recorder.release() } catch (_: Exception) {}
    }

    private fun dispatchRecorderCleanup(
        recorder: MediaRecorder?,
        tmpFile: File?,
        stopFirst: Boolean,
    ) {
        if (recorder == null && tmpFile == null) return
        try {
            ioExecutor.execute {
                releaseRecorderQuietly(recorder, stopFirst = stopFirst)
                try { tmpFile?.delete() } catch (_: Exception) {}
            }
        } catch (_: Throwable) {
            releaseRecorderQuietly(recorder, stopFirst = stopFirst)
            try { tmpFile?.delete() } catch (_: Exception) {}
        }
    }

    // =========================================================================
    // 语音播放（支持公开 user_voice/ 与暗室受控临时解密播放）
    // =========================================================================

    private fun handlePlay(
        muted: Boolean,
        voiceFileName: String?,
        positionMs: Int?,
        isVault: Boolean,
        vaultId: String?,
        result: MethodChannel.Result,
    ) {
        if (isRecording || isStartingRecording || isFinalizingRecording) {
            result.success(false)
            return
        }
        val trimmedName = voiceFileName?.trim().orEmpty()
        val trimmedVaultId = vaultId?.trim()?.takeIf { it.isNotEmpty() }

        // 若同一条语音正处于暂停态且无需重开暗室解密，直接续播（显式 positionMs == 0 时支持 seekTo(0) 从头重播）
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
                if (positionMs != null) {
                    val dur = playbackDurationMs.coerceAtLeast(safeDuration(existingMp))
                    val targetPos = if (dur > 0) positionMs.coerceIn(0, dur) else positionMs.coerceAtLeast(0)
                    existingMp.seekTo(targetPos)
                }
                coViewMuted = muted
                val level = if (muted) 0f else 1f
                existingMp.setVolume(level, level)
                existingMp.start()
                val dur = playbackDurationMs.coerceAtLeast(safeDuration(existingMp))
                playbackDurationMs = dur
                emitEvent(
                    mapOf(
                        "type" to "playback_progress",
                        "voiceFileName" to (playbackLogicalName ?: ""),
                        "positionMs" to safeCurrentPosition(existingMp),
                        "durationMs" to dur,
                        "isPlaying" to true,
                    ),
                )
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
                if (disposed || playbackGeneration.get() != gen || isRecording || isStartingRecording || isFinalizingRecording) {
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
                    val failedPos = safeCurrentPosition(readyPlayer)
                    val failedDuration = playbackDurationMs
                    ErrorClassifier.DiagnosticRing.record("voice_note", "playback", ErrorClassifier.CODE_DECODE_FAILED)
                    stopPlaybackInternal(emitCompleted = false, reason = "error")
                    emitEvent(
                        mapOf(
                            "type" to "playback_error",
                            "voiceFileName" to failedName,
                            "positionMs" to failedPos,
                            "durationMs" to failedDuration,
                            "errorCode" to ErrorClassifier.CODE_DECODE_FAILED,
                        ),
                    )
                    true
                }

                try {
                    val requestedStartPos = (positionMs ?: 0).coerceAtLeast(0)
                    if (requestedStartPos > 0) {
                        val target = if (durationMs > 0) requestedStartPos.coerceIn(0, durationMs) else requestedStartPos
                        readyPlayer.seekTo(target)
                    }
                    coViewMuted = muted
                    val level = if (muted) 0f else 1f
                    readyPlayer.setVolume(level, level)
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
        val prevPos = if (mp != null) safeCurrentPosition(mp) else 0
        val prevDuration = playbackDurationMs
        val tempFile = playbackVaultTempFile

        mediaPlayer = null
        playbackPrepared = false
        coViewMuted = false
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
                    "type" to "playback_stopped",
                    "voiceFileName" to prevName,
                    "positionMs" to prevPos,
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
