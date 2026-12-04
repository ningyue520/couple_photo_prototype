package com.withyou.couple_photo_prototype

import android.Manifest
import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.SoundPool
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import android.system.Os
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.WindowManager
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.Collections
import java.util.concurrent.Executors
import kotlin.math.abs

class MainActivity : FlutterActivity() {
    companion object {
        // A recreated Activity can overlap writes from the previous instance.
        private val storageExecutor = Executors.newSingleThreadExecutor()
    }

    private val mediaImport by lazy { MediaImportController(this) }
    private val audioImport by lazy { AudioImportController(this) }
    private val postcardExport by lazy { PostcardExportController(this) }
    private val backupArchive by lazy { BackupArchiveController(this, storageExecutor) }
    private var motionPlayer: MotionVideoPlayerController? = null

    private var tiltEvents: EventChannel.EventSink? = null
    private var tiltListener: SensorEventListener? = null
    private var soundEvents: EventChannel.EventSink? = null
    private var resumed = false
    private var player: MediaPlayer? = null
    private var prepared = false
    private var wantsAmbient = false
    private var stoppingAmbient = false
    private var muted = false
    private var hasFocus = false
    private var focusInterrupted = false
    private var audioFocusRequest: Any? = null
    private var ambientTargetVolume = 0.45f
    private var ambientGeneration = 0
    @Volatile
    private var lastStorageError: String? = null
    private var volume = 0f
    private var fade: ValueAnimator? = null
    private var fadeInMs = 600L
    private var soundPool: SoundPool? = null
    private val sfxIds = mutableMapOf<String, Int>()
    private val loadedSfxIds = Collections.synchronizedSet(mutableSetOf<Int>())
    private val audioManager by lazy { getSystemService(Context.AUDIO_SERVICE) as AudioManager }
    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        runOnUiThread {
            when (change) {
                AudioManager.AUDIOFOCUS_GAIN -> {
                    focusInterrupted = false
                    hasFocus = true
                    updatePlayback()
                    soundEvents?.success(mapOf("type" to "audio_focus_gained"))
                }
                AudioManager.AUDIOFOCUS_LOSS -> {
                    interruptPlayback()
                    soundEvents?.success(mapOf("type" to "audio_focus_lost"))
                }
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT, AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                    hasFocus = false
                    focusInterrupted = true
                    interruptPlayback(abandonFocus = false)
                    soundEvents?.success(mapOf("type" to "audio_focus_lost"))
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        mediaImport.restore(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            window.decorView.setRequestedFrameRate(View.REQUESTED_FRAME_RATE_CATEGORY_HIGH)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            @Suppress("DEPRECATION")
            val screen = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display
            } else {
                windowManager.defaultDisplay
            }
            if (screen != null) {
                val current = screen.mode
                val best = screen.supportedModes.filter {
                    it.physicalWidth == current.physicalWidth &&
                        it.physicalHeight == current.physicalHeight
                }.maxByOrNull { it.refreshRate }
                if (best != null) {
                    window.attributes = window.attributes.apply {
                        preferredDisplayModeId = best.modeId
                    }
                }
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "couple_photo_prototype/wakelock").setMethodCallHandler { call, result ->
            when (call.method) {
                "enable" -> { window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON); result.success(null) }
                "disable" -> { window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON); result.success(null) }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, "couple_photo_prototype/tilt").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                unregisterTilt()
                tiltEvents = events
                registerTilt()
            }
            override fun onCancel(arguments: Any?) { tiltEvents = null; unregisterTilt() }
        })
        initSoundPool()
        EventChannel(messenger, "couple_photo_prototype/sound_events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                soundEvents = events
            }
            override fun onCancel(arguments: Any?) {
                soundEvents = null
            }
        })
        MethodChannel(messenger, "couple_photo_prototype/sound").setMethodCallHandler { call, result ->
            when (call.method) {
                "startAmbient" -> {
                    val customAudioPath = call.argument<String>("customAudioPath")?.trim()?.takeIf { it.isNotEmpty() }
                    val defaultFadeIn = if (customAudioPath != null) 900L else 600L
                    fadeInMs = duration(call.argument<Number>("fadeInMs"), defaultFadeIn)
                    ambientGeneration++
                    wantsAmbient = true
                    releasePlayer()
                    prepareAmbient(customAudioPath, allowFallback = true)
                    result.success(null)
                }
                "switchAmbient" -> {
                    val customAudioPath = call.argument<String>("customAudioPath")?.trim()?.takeIf { it.isNotEmpty() }
                    val fadeOutMs = duration(call.argument<Number>("fadeOutMs"), 280L)
                    val nextFadeInMs = duration(call.argument<Number>("fadeInMs"), if (customAudioPath != null) 900L else 600L)
                    switchAmbient(customAudioPath, fadeOutMs, nextFadeInMs)
                    result.success(null)
                }
                "pauseAmbient" -> {
                    ambientGeneration++
                    wantsAmbient = false
                    fadeOut(duration(call.argument<Number>("fadeOutMs"), 320))
                    result.success(null)
                }
                "resumeAmbient" -> {
                    if (player != null && !stoppingAmbient) {
                        fadeInMs = duration(call.argument<Number>("fadeInMs"), 600)
                        wantsAmbient = true
                        updatePlayback()
                    }
                    result.success(null)
                }
                "stopAmbient" -> {
                    ambientGeneration++
                    wantsAmbient = false
                    stoppingAmbient = true
                    fadeOut(duration(call.argument<Number>("fadeOutMs"), 320))
                    result.success(null)
                }
                "setMuted" -> {
                    muted = call.argument<Boolean>("muted") ?: false
                    if (muted) interruptPlayback() else updatePlayback()
                    result.success(null)
                }
                "playSfx" -> {
                    val name = call.argument<String>("name")
                    if (!muted && resumed && name != null) sfxIds[name]?.let { sampleId ->
                        if (loadedSfxIds.contains(sampleId)) {
                            val level = if (name == "glass_tap") 0.35f else 0.52f
                            soundPool?.play(sampleId, level, level, 1, 0, 1f)
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "couple_photo_prototype/storage").setMethodCallHandler { call, result ->
            val fileName = sanitizeStorageFileName(call.argument<String>("fileName"))
            when (call.method) {
                "read" -> storageExecutor.execute {
                    val file = File(filesDir, fileName)
                    val backup = File(filesDir, "$fileName.bak")
                    try {
                        val outcome = readStateWithBackup(file, backup)
                        runOnUiThread {
                            if (outcome.hasError) {
                                result.error("READ_FAILED", "Could not read the saved state.", null)
                            } else {
                                result.success(outcome.content)
                            }
                        }
                    } catch (error: Throwable) {
                        val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                        lastStorageError = code
                        ErrorClassifier.DiagnosticRing.record("storage", "read", code)
                        runOnUiThread {
                            result.error("READ_FAILED", "Could not read the saved state.", null)
                        }
                    }
                }
                "write" -> {
                    val content = call.argument<String>("content")
                    if (content == null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    storageExecutor.execute {
                        val file = File(filesDir, fileName)
                        val backup = File(filesDir, "$fileName.bak")
                        val temporary = File(filesDir, "$fileName.tmp")
                        val backupTemp = File(filesDir, "$fileName.bak.tmp")
                        val success = try {
                            if (file.exists() && file.length() > 0L) {
                                try {
                                    val existing = file.readText(Charsets.UTF_8)
                                    if (isValidJsonObject(existing)) {
                                        backupTemp.outputStream().use { stream ->
                                            stream.write(existing.toByteArray(Charsets.UTF_8))
                                            stream.fd.sync()
                                        }
                                        Os.rename(backupTemp.absolutePath, backup.absolutePath)
                                    }
                                } catch (_: Exception) {
                                    backupTemp.delete()
                                }
                            }
                            temporary.outputStream().use { stream ->
                                stream.write(content.toByteArray(Charsets.UTF_8))
                                stream.fd.sync()
                            }
                            Os.rename(temporary.absolutePath, file.absolutePath)
                            lastStorageError = null
                            true
                        } catch (error: Throwable) {
                            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                            lastStorageError = code
                            ErrorClassifier.DiagnosticRing.record("storage", "write", code)
                            temporary.delete()
                            backupTemp.delete()
                            false
                        }
                        runOnUiThread { result.success(success) }
                    }
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, "couple_photo_prototype/media_progress").setStreamHandler(object : EventChannel.StreamHandler {
            private var activeSink: EventChannel.EventSink? = null
            private var activeToken: Any? = null

            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                activeSink = events
                activeToken = arguments
                mediaImport.setProgressSink(events, arguments)
            }

            override fun onCancel(arguments: Any?) {
                if (arguments != null) {
                    if (activeToken == arguments) {
                        activeSink = null
                        activeToken = null
                    }
                    mediaImport.clearProgressSink(null, arguments)
                } else {
                    val sink = activeSink
                    activeSink = null
                    activeToken = null
                    mediaImport.clearProgressSink(sink, null)
                }
            }
        })
        MethodChannel(messenger, "couple_photo_prototype/media").setMethodCallHandler { call, result ->
            when (call.method) {
                "pickPhotos" -> {
                    val spaceSaver = call.argument<Boolean>("spaceSaver") ?: false
                    mediaImport.pick(result, false, spaceSaver)
                }
                "capturePhoto" -> mediaImport.capture(result, false)
                "pickPhotosDetailed" -> {
                    val spaceSaver = call.argument<Boolean>("spaceSaver") ?: false
                    mediaImport.pick(result, true, spaceSaver)
                }
                "capturePhotoDetailed" -> mediaImport.capture(result, true)
                "listPendingImports" -> mediaImport.pending(result)
                "acknowledgeImport" -> mediaImport.acknowledge(call.argument<String>("operationId"), result)
                "deletePhotoFile" -> mediaImport.delete(call.argument<String>("path"), result)
                "pickAudio" -> audioImport.pick(result)
                "exportDiagnostics" -> result.success(ErrorClassifier.DiagnosticRing.snapshot())
                "saveImageToGallery" -> postcardExport.save(
                    call.argument<ByteArray>("bytes"), call.argument<String>("fileName"), result
                )
                "shareImage" -> postcardExport.share(
                    call.argument<ByteArray>("bytes"), call.argument<String>("fileName"),
                    call.argument<String>("text"), result
                )
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "couple_photo_prototype/haptics").setMethodCallHandler { call, result ->
            if (call.method == "play") { playHaptic(call.argument<String>("cue")); result.success(null) }
            else result.notImplemented()
        }
        MethodChannel(messenger, BackupArchiveController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
            backupArchive.onMethodCall(call, result)
        }
        EventChannel(messenger, BackupArchiveController.EVENT_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            private var activeSink: EventChannel.EventSink? = null
            private var activeToken: Any? = null

            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                activeSink = events
                activeToken = arguments
                backupArchive.setProgressSink(events, arguments)
            }

            override fun onCancel(arguments: Any?) {
                if (arguments != null) {
                    if (activeToken == arguments) {
                        activeSink = null
                        activeToken = null
                    }
                    backupArchive.clearProgressSink(null, arguments)
                } else {
                    val sink = activeSink
                    activeSink = null
                    activeToken = null
                    backupArchive.clearProgressSink(sink, null)
                }
            }
        })
        motionPlayer?.disposeAll()
        val motionController = MotionVideoPlayerController(this, flutterEngine.renderer)
        motionPlayer = motionController
        MethodChannel(messenger, MotionVideoPlayerController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
            motionController.onMethodCall(call, result)
        }
        EventChannel(messenger, MotionVideoPlayerController.EVENT_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                motionController.setEventSink(events)
            }
            override fun onCancel(arguments: Any?) {
                motionController.setEventSink(null)
            }
        })
    }

    private data class ReadOutcome(val content: String?, val hasError: Boolean)

    private fun isValidJsonObject(raw: String): Boolean {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return false
        return try {
            JSONObject(trimmed)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun readStateWithBackup(file: File, backup: File): ReadOutcome {
        var primaryText: String? = null
        var primaryReadFailed = false
        if (file.exists()) {
            try {
                primaryText = file.readText(Charsets.UTF_8)
                if (isValidJsonObject(primaryText)) {
                    return ReadOutcome(content = primaryText, hasError = false)
                }
            } catch (_: Exception) {
                primaryReadFailed = true
            }
        }
        val backupExists = backup.exists()
        if (backupExists) {
            try {
                val backupText = backup.readText(Charsets.UTF_8)
                if (isValidJsonObject(backupText)) {
                    return ReadOutcome(content = backupText, hasError = false)
                }
            } catch (_: Exception) {
            }
        }
        if (primaryText != null) {
            // 主备均不健康但主文件可读出文本时交由 Dart 抛 FormatException 并阻断覆盖写。
            return ReadOutcome(content = primaryText, hasError = false)
        }
        if (primaryReadFailed || backupExists) {
            return ReadOutcome(content = null, hasError = true)
        }
        return ReadOutcome(content = null, hasError = false)
    }

    private fun sanitizeStorageFileName(raw: String?): String {
        if (raw.isNullOrBlank()) return "memories_state.json"
        val safe = raw.trim()
        if (safe.contains('/') || safe.contains('\\') || safe.contains("..")) {
            return "memories_state.json"
        }
        return if (Regex("^[A-Za-z0-9_.-]+$").matches(safe)) safe else "memories_state.json"
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        postcardExport.onRequestPermissionsResult(requestCode, grantResults)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        mediaImport.save(outState)
        super.onSaveInstanceState(outState)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (!mediaImport.onActivityResult(requestCode, resultCode, data) &&
            !backupArchive.onActivityResult(requestCode, resultCode, data)
        ) {
            audioImport.onActivityResult(requestCode, resultCode, data)
        }
    }

    private fun duration(value: Number?, default: Long): Long = (value?.toLong() ?: default).coerceIn(0, 10000)

    private fun registerTilt() {
        if (!resumed || tiltEvents == null || tiltListener != null) return
        val manager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return
        val sensor = manager.getDefaultSensor(Sensor.TYPE_GRAVITY) ?: manager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
        var x = 0.0
        var y = 0.0
        var lastX = 0.0
        var lastY = 0.0
        var lastTime = 0L
        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                val rawX = (-event.values[0] / 5.5).coerceIn(-1.0, 1.0)
                val rawY = ((event.values[1] - 4.5) / 5.5).coerceIn(-1.0, 1.0)
                val now = SystemClock.elapsedRealtime()
                val first = lastTime == 0L
                x = if (first) rawX else x * 0.84 + rawX * 0.16
                y = if (first) rawY else y * 0.84 + rawY * 0.16
                if (first || (now - lastTime >= 33 &&
                        (abs(x - lastX) > 0.018 || abs(y - lastY) > 0.018))
                ) {
                    lastX = x
                    lastY = y
                    lastTime = now
                    tiltEvents?.success(listOf(x, y))
                }
            }
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        if (manager.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_UI)) tiltListener = listener
    }

    private fun unregisterTilt() {
        tiltListener?.let { (getSystemService(Context.SENSOR_SERVICE) as? SensorManager)?.unregisterListener(it) }
        tiltListener = null
    }

    private fun assetKey(path: String) = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(path)

    private fun initSoundPool() {
        soundPool?.release()
        sfxIds.clear()
        loadedSfxIds.clear()
        val pool = SoundPool.Builder().setMaxStreams(4).setAudioAttributes(
            AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
        ).build()
        pool.setOnLoadCompleteListener { _, sampleId, status ->
            if (status == 0) {
                loadedSfxIds.add(sampleId)
            }
        }
        soundPool = pool
        for ((name, path) in mapOf("shutter" to "assets/audio/sfx_shutter.ogg", "sparkle" to "assets/audio/sfx_sparkle.ogg", "glass_tap" to "assets/audio/sfx_glass_tap.ogg")) {
            try { assets.openFd(assetKey(path)).use { sfxIds[name] = pool.load(it, 1) } } catch (_: Exception) {}
        }
    }

    private fun resolveValidCustomAudioFile(rawPath: String?): File? {
        if (rawPath.isNullOrBlank()) return null
        return try {
            val audioDir = File(filesDir, "user_audio").canonicalFile
            val target = File(rawPath).canonicalFile
            if (target.parentFile == audioDir && target.isFile && target.canRead() && target.length() > 0L) {
                target
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun switchAmbient(customPath: String?, fadeOutMs: Long, nextFadeInMs: Long) {
        val gen = ++ambientGeneration
        val current = player
        val canSmoothFade = current != null &&
            prepared &&
            !muted &&
            resumed &&
            fadeOutMs > 0L &&
            try { current.isPlaying } catch (_: IllegalStateException) { false }

        stoppingAmbient = false
        wantsAmbient = true

        if (canSmoothFade) {
            animateVolume(current, 0f, fadeOutMs) {
                if (gen != ambientGeneration || !wantsAmbient || stoppingAmbient) return@animateVolume
                releasePlayer()
                fadeInMs = nextFadeInMs
                prepareAmbient(customPath, allowFallback = true)
            }
        } else {
            releasePlayer()
            fadeInMs = nextFadeInMs
            prepareAmbient(customPath, allowFallback = true)
        }
    }

    private fun triggerCustomBgmFallback(reasonCode: String) {
        ErrorClassifier.DiagnosticRing.record("sound", "custom_bgm_fallback", reasonCode)
        runOnUiThread {
            soundEvents?.success(mapOf("type" to "custom_bgm_fallback"))
        }
        releasePlayer()
        fadeInMs = 600L
        prepareAmbient(customPath = null, allowFallback = false)
    }

    private fun prepareAmbient(customPath: String? = null, allowFallback: Boolean = true) {
        val customFile = if (customPath != null) {
            val validated = resolveValidCustomAudioFile(customPath)
            if (validated == null) {
                if (allowFallback) {
                    triggerCustomBgmFallback(ErrorClassifier.CODE_DECODE_FAILED)
                }
                return
            }
            validated
        } else {
            null
        }

        val next = MediaPlayer()
        player = next
        prepared = false
        ambientTargetVolume = if (customFile != null) 0.32f else 0.45f
        try {
            next.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build(),
            )
            if (customFile != null) {
                next.setDataSource(customFile.absolutePath)
            } else {
                assets.openFd(assetKey("assets/audio/seaside_ambient.ogg")).use {
                    next.setDataSource(it.fileDescriptor, it.startOffset, it.length)
                }
            }
            next.isLooping = true
            next.setOnPreparedListener {
                if (player === next) {
                    prepared = true
                    updatePlayback()
                }
            }
            next.setOnErrorListener { _, _, _ ->
                if (player === next) {
                    if (customFile != null && allowFallback) {
                        triggerCustomBgmFallback(ErrorClassifier.CODE_DECODE_FAILED)
                    } else {
                        ErrorClassifier.DiagnosticRing.record("sound", "ambient_error", ErrorClassifier.CODE_DECODE_FAILED)
                        releasePlayer()
                    }
                }
                true
            }
            next.prepareAsync()
        } catch (error: Exception) {
            if (player === next) {
                if (customFile != null && allowFallback) {
                    triggerCustomBgmFallback(ErrorClassifier.CODE_DECODE_FAILED)
                } else {
                    ErrorClassifier.DiagnosticRing.record(
                        "sound",
                        "ambient_prepare",
                        ErrorClassifier.classify(error, ErrorClassifier.CODE_DECODE_FAILED),
                    )
                    releasePlayer()
                }
            }
        }
    }

    private fun requestAmbientAudioFocus(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val request = (audioFocusRequest as? AudioFocusRequest)
                ?: AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                            .build(),
                    )
                    .setOnAudioFocusChangeListener(focusListener)
                    .build()
                    .also { audioFocusRequest = it }
            audioManager.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        } else {
            @Suppress("DEPRECATION")
            audioManager.requestAudioFocus(
                focusListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN,
            ) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        }
    }

    private fun abandonAmbientAudioFocus() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            (audioFocusRequest as? AudioFocusRequest)?.let {
                audioManager.abandonAudioFocusRequest(it)
            }
            audioFocusRequest = null
        } else {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(focusListener)
        }
    }

    private fun updatePlayback() {
        val current = player ?: return
        if (!prepared || !wantsAmbient || muted || !resumed || focusInterrupted) return
        if (!hasFocus) hasFocus = requestAmbientAudioFocus()
        if (!hasFocus) return
        try {
            fade?.cancel()
            if (!current.isPlaying) { volume = 0f; current.setVolume(0f, 0f); current.start() }
            animateVolume(current, ambientTargetVolume, fadeInMs) {}
        } catch (_: IllegalStateException) { releasePlayer() }
    }

    private fun animateVolume(current: MediaPlayer, target: Float, duration: Long, end: () -> Unit) {
        fade?.cancel()
        val animator = ValueAnimator.ofFloat(volume, target)
        fade = animator
        animator.duration = duration
        animator.addUpdateListener {
            if (player === current) {
                volume = it.animatedValue as Float
                try { current.setVolume(volume, volume) } catch (_: IllegalStateException) {}
            }
        }
        animator.addListener(object : AnimatorListenerAdapter() {
            private var cancelled = false
            override fun onAnimationCancel(animation: Animator) { cancelled = true }
            override fun onAnimationEnd(animation: Animator) {
                if (fade === animator) fade = null
                if (!cancelled && player === current) end()
            }
        })
        animator.start()
    }

    private fun fadeOut(duration: Long) {
        val current = player
        if (current == null || !prepared) {
            if (stoppingAmbient) releasePlayer()
            return
        }
        animateVolume(current, 0f, duration) {
            interruptPlayback()
        }
    }

    private fun interruptPlayback(abandonFocus: Boolean = true) {
        if (stoppingAmbient) releasePlayer() else pauseImmediately(abandonFocus)
    }

    private fun pauseImmediately(abandonFocus: Boolean = true) {
        fade?.cancel(); fade = null
        try { if (prepared && player?.isPlaying == true) player?.pause() } catch (_: IllegalStateException) {}
        volume = 0f
        if (abandonFocus) {
            if (hasFocus || focusInterrupted) abandonAmbientAudioFocus()
            hasFocus = false
            focusInterrupted = false
        }
    }

    private fun releasePlayer() {
        stoppingAmbient = false
        pauseImmediately()
        player?.release()
        player = null
        prepared = false
    }

    private fun resolveVibrator(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }

    private fun playHaptic(cue: String?) {
        if (cue !in setOf("light_tap", "glass_switch", "magnetic_snap", "sparkle_charge", "polaroid_drop")) return
        @Suppress("DEPRECATION")
        if (Settings.System.getInt(contentResolver, Settings.System.HAPTIC_FEEDBACK_ENABLED, 1) == 0) return
        val vibrator = resolveVibrator()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && vibrator?.hasVibrator() == true && checkSelfPermission(Manifest.permission.VIBRATE) == PackageManager.PERMISSION_GRANTED) {
            try {
                val effect = when (cue) {
                    "magnetic_snap" -> VibrationEffect.createWaveform(longArrayOf(0, 14, 28, 20), intArrayOf(0, 140, 0, 210), -1)
                    "glass_switch" -> VibrationEffect.createOneShot(12, 85)
                    "sparkle_charge" -> VibrationEffect.createOneShot(12, 55)
                    "polaroid_drop" -> VibrationEffect.createOneShot(22, 110)
                    else -> VibrationEffect.createOneShot(10, 55)
                }
                vibrator.vibrate(effect)
                return
            } catch (_: SecurityException) {}
        }
        window.decorView.performHapticFeedback(if (cue == "magnetic_snap" || cue == "polaroid_drop") HapticFeedbackConstants.LONG_PRESS else HapticFeedbackConstants.KEYBOARD_TAP)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        registerTilt()
        updatePlayback()
        mediaImport.onHostResumed()
        audioImport.onHostResumed()
        backupArchive.onHostResumed()
        postcardExport.onHostResumed()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && resumed) {
            mediaImport.onHostWindowFocusGained()
            audioImport.onHostWindowFocusGained()
            backupArchive.onHostWindowFocusGained()
        } else if (!hasFocus) {
            mediaImport.onHostPaused()
            audioImport.onHostPaused()
            backupArchive.onHostPaused()
        }
    }
    override fun onPause() {
        resumed = false
        unregisterTilt()
        interruptPlayback()
        motionPlayer?.pauseActive()
        mediaImport.onHostPaused()
        audioImport.onHostPaused()
        backupArchive.onHostPaused()
        postcardExport.onHostPaused()
        super.onPause()
    }
    override fun onDestroy() {
        mediaImport.dispose()
        audioImport.dispose()
        postcardExport.dispose()
        backupArchive.dispose()
        motionPlayer?.disposeAll()
        motionPlayer = null
        soundEvents = null
        tiltEvents = null
        unregisterTilt()
        releasePlayer()
        soundPool?.release()
        soundPool = null
        sfxIds.clear()
        loadedSfxIds.clear()
        super.onDestroy()
    }
}
