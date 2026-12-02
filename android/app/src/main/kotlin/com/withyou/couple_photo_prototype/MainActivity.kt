package com.withyou.couple_photo_prototype

import android.Manifest
import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.BitmapFactory
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.ExifInterface
import android.media.MediaPlayer
import android.media.SoundPool
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.provider.MediaStore
import android.provider.Settings
import android.system.Os
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.WindowManager
import androidx.core.content.FileProvider
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.abs

class MainActivity : FlutterActivity() {
    companion object {
        // A recreated Activity can overlap writes from the previous instance.
        private val storageExecutor = Executors.newSingleThreadExecutor()
        private const val REQ_PICK_PHOTOS = 4101
        private const val REQ_CAPTURE_PHOTO = 4102
    }

    private var pendingMediaResult: MethodChannel.Result? = null
    private var pendingCaptureFile: File? = null

    private var tiltEvents: EventChannel.EventSink? = null
    private var tiltListener: SensorEventListener? = null
    private var resumed = false
    private var player: MediaPlayer? = null
    private var prepared = false
    private var wantsAmbient = false
    private var stoppingAmbient = false
    private var muted = false
    private var hasFocus = false
    private var focusInterrupted = false
    private var volume = 0f
    private var fade: ValueAnimator? = null
    private var fadeInMs = 600L
    private var soundPool: SoundPool? = null
    private val sfxIds = mutableMapOf<String, Int>()
    private val audioManager by lazy { getSystemService(Context.AUDIO_SERVICE) as AudioManager }
    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                focusInterrupted = false
                hasFocus = true
                updatePlayback()
            }
            AudioManager.AUDIOFOCUS_LOSS -> interruptPlayback()
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT, AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                hasFocus = false
                focusInterrupted = true
                interruptPlayback(abandonFocus = false)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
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
        MethodChannel(messenger, "couple_photo_prototype/sound").setMethodCallHandler { call, result ->
            when (call.method) {
                "startAmbient" -> {
                    fadeInMs = duration(call.argument<Number>("fadeInMs"), 600)
                    wantsAmbient = true
                    releasePlayer()
                    prepareAmbient()
                    result.success(null)
                }
                "pauseAmbient" -> {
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
                    if (!muted && resumed && name != null) sfxIds[name]?.let {
                        val level = if (name == "glass_tap") 0.35f else 0.52f
                        soundPool?.play(it, level, level, 1, 0, 1f)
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
                    try {
                        val value = if (file.exists()) file.readText(Charsets.UTF_8) else null
                        runOnUiThread { result.success(value) }
                    } catch (_: IOException) {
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
                        val temporary = File(filesDir, "$fileName.tmp")
                        val success = try {
                            temporary.outputStream().use { stream ->
                                stream.write(content.toByteArray(Charsets.UTF_8))
                                stream.fd.sync()
                            }
                            Os.rename(temporary.absolutePath, file.absolutePath)
                            true
                        } catch (_: Exception) {
                            temporary.delete()
                            false
                        }
                        runOnUiThread { result.success(success) }
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "couple_photo_prototype/media").setMethodCallHandler { call, result ->
            when (call.method) {
                "pickPhotos" -> launchPhotoPicker(result)
                "capturePhoto" -> launchCameraCapture(result)
                "deletePhotoFile" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    storageExecutor.execute {
                        val deleted = deleteUserPhotoFile(path)
                        runOnUiThread { result.success(deleted) }
                    }
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "couple_photo_prototype/haptics").setMethodCallHandler { call, result ->
            if (call.method == "play") { playHaptic(call.argument<String>("cue")); result.success(null) }
            else result.notImplemented()
        }
    }

    private fun sanitizeStorageFileName(raw: String?): String {
        if (raw.isNullOrBlank()) return "memories_state.json"
        val safe = raw.trim()
        if (safe.contains('/') || safe.contains('\\') || safe.contains("..")) {
            return "memories_state.json"
        }
        return if (Regex("^[A-Za-z0-9_.-]+$").matches(safe)) safe else "memories_state.json"
    }

    private fun userPhotosDir(): File {
        val dir = File(filesDir, "user_photos")
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    private fun launchPhotoPicker(result: MethodChannel.Result) {
        if (pendingMediaResult != null) {
            result.error("busy", "A media operation is already in progress.", null)
            return
        }
        pendingMediaResult = result
        try {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                    putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, 30)
                }
            } else {
                Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "image/*"
                    putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                }
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_PICK_PHOTOS)
        } catch (_: Exception) {
            try {
                val fallback = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "image/*"
                    putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                }
                @Suppress("DEPRECATION")
                startActivityForResult(fallback, REQ_PICK_PHOTOS)
            } catch (e: Exception) {
                pendingMediaResult = null
                result.error("picker_unavailable", e.message, null)
            }
        }
    }

    private fun launchCameraCapture(result: MethodChannel.Result) {
        if (pendingMediaResult != null) {
            result.error("busy", "A media operation is already in progress.", null)
            return
        }
        try {
            val file = File(userPhotosDir(), "cam_${System.currentTimeMillis()}.jpg")
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                putExtra(MediaStore.EXTRA_OUTPUT, uri)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            pendingMediaResult = result
            pendingCaptureFile = file
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_CAPTURE_PHOTO)
        } catch (e: Exception) {
            pendingCaptureFile?.delete()
            pendingCaptureFile = null
            pendingMediaResult = null
            result.error("camera_unavailable", e.message, null)
        }
    }

    private fun deleteUserPhotoFile(path: String): Boolean {
        return try {
            val baseDir = userPhotosDir().canonicalFile
            val target = File(path).canonicalFile
            target.parentFile == baseDir && (!target.exists() || (target.isFile && target.delete()))
        } catch (_: Exception) {
            false
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val callback = pendingMediaResult ?: return
        if (requestCode == REQ_PICK_PHOTOS) {
            pendingMediaResult = null
            if (resultCode != Activity.RESULT_OK || data == null) {
                callback.success(emptyList<Map<String, Any>>())
                return
            }
            val uris = mutableListOf<Uri>()
            val clip = data.clipData
            if (clip != null) {
                for (i in 0 until clip.itemCount) {
                    clip.getItemAt(i).uri?.let { uris.add(it) }
                }
            } else {
                data.data?.let { uris.add(it) }
            }
            if (uris.isEmpty()) {
                callback.success(emptyList<Map<String, Any>>())
                return
            }
            storageExecutor.execute {
                val baseTs = System.currentTimeMillis()
                val imported = uris.mapIndexedNotNull { idx, uri ->
                    copyUriToUserPhoto(uri, baseTs, idx)
                }
                runOnUiThread { callback.success(imported) }
            }
        } else if (requestCode == REQ_CAPTURE_PHOTO) {
            pendingMediaResult = null
            val captureFile = pendingCaptureFile
            pendingCaptureFile = null
            if (resultCode != Activity.RESULT_OK || captureFile == null) {
                captureFile?.delete()
                callback.success(null)
                return
            }
            storageExecutor.execute {
                if (!captureFile.exists() || captureFile.length() <= 0L) {
                    captureFile.delete()
                    runOnUiThread { callback.success(null) }
                    return@execute
                }
                val record = inspectLocalPhotoFile(captureFile, System.currentTimeMillis())
                runOnUiThread { callback.success(record) }
            }
        }
    }

    private fun copyUriToUserPhoto(uri: Uri, baseTs: Long, index: Int): Map<String, Any>? {
        return try {
            val ext = when (contentResolver.getType(uri)?.lowercase(Locale.ROOT)) {
                "image/png" -> "png"
                "image/webp" -> "webp"
                else -> "jpg"
            }
            val dest = File(userPhotosDir(), "photo_${baseTs}_$index.$ext")
            contentResolver.openInputStream(uri)?.use { input ->
                dest.outputStream().use { output ->
                    input.copyTo(output)
                }
            } ?: return null
            if (!dest.exists() || dest.length() <= 0L) {
                dest.delete()
                return null
            }
            inspectLocalPhotoFile(dest, baseTs + index)
        } catch (_: Exception) {
            null
        }
    }

    private fun inspectLocalPhotoFile(file: File, timestampMs: Long): Map<String, Any> {
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, opts)
        var width = opts.outWidth.coerceAtLeast(1)
        var height = opts.outHeight.coerceAtLeast(1)
        try {
            val exif = ExifInterface(file.absolutePath)
            val orientation = exif.getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL
            )
            if (orientation == ExifInterface.ORIENTATION_ROTATE_90 ||
                orientation == ExifInterface.ORIENTATION_ROTATE_270 ||
                orientation == ExifInterface.ORIENTATION_TRANSPOSE ||
                orientation == ExifInterface.ORIENTATION_TRANSVERSE
            ) {
                val tmp = width
                width = height
                height = tmp
            }
        } catch (_: Exception) {}
        val aspectHint = if (width >= height) "landscape" else "portrait"
        val now = Date(timestampMs)
        val dateLabel = SimpleDateFormat("yyyy.MM.dd", Locale.US).format(now)
        val timeLabel = SimpleDateFormat("HH:mm", Locale.US).format(now)
        return mapOf(
            "path" to file.absolutePath,
            "width" to width,
            "height" to height,
            "aspectHint" to aspectHint,
            "dateLabel" to dateLabel,
            "timeLabel" to timeLabel,
            "createdAtMs" to timestampMs,
        )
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
                if (first || (now - lastTime >= 16 &&
                        (abs(x - lastX) > 0.004 || abs(y - lastY) > 0.004))
                ) {
                    lastX = x
                    lastY = y
                    lastTime = now
                    tiltEvents?.success(listOf(x, y))
                }
            }
            override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
        }
        if (manager.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_GAME)) tiltListener = listener
    }

    private fun unregisterTilt() {
        tiltListener?.let { (getSystemService(Context.SENSOR_SERVICE) as? SensorManager)?.unregisterListener(it) }
        tiltListener = null
    }

    private fun assetKey(path: String) = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(path)

    private fun initSoundPool() {
        val pool = SoundPool.Builder().setMaxStreams(4).setAudioAttributes(
            AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
        ).build()
        soundPool = pool
        for ((name, path) in mapOf("shutter" to "assets/audio/sfx_shutter.ogg", "sparkle" to "assets/audio/sfx_sparkle.ogg", "glass_tap" to "assets/audio/sfx_glass_tap.ogg")) {
            try { assets.openFd(assetKey(path)).use { sfxIds[name] = pool.load(it, 1) } } catch (_: Exception) {}
        }
    }

    private fun prepareAmbient() {
        val next = MediaPlayer()
        player = next
        prepared = false
        try {
            next.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            assets.openFd(assetKey("assets/audio/seaside_ambient.ogg")).use { next.setDataSource(it.fileDescriptor, it.startOffset, it.length) }
            next.isLooping = true
            next.setOnPreparedListener {
                if (player === next) { prepared = true; updatePlayback() }
            }
            next.setOnErrorListener { _, _, _ ->
                if (player === next) releasePlayer()
                true
            }
            next.prepareAsync()
        } catch (_: Exception) { if (player === next) releasePlayer() }
    }

    @Suppress("DEPRECATION")
    private fun updatePlayback() {
        val current = player ?: return
        if (!prepared || !wantsAmbient || muted || !resumed || focusInterrupted) return
        if (!hasFocus) hasFocus = audioManager.requestAudioFocus(focusListener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        if (!hasFocus) return
        try {
            fade?.cancel()
            if (!current.isPlaying) { volume = 0f; current.setVolume(0f, 0f); current.start() }
            animateVolume(current, 0.45f, fadeInMs) {}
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

    @Suppress("DEPRECATION")
    private fun pauseImmediately(abandonFocus: Boolean = true) {
        fade?.cancel(); fade = null
        try { if (prepared && player?.isPlaying == true) player?.pause() } catch (_: IllegalStateException) {}
        volume = 0f
        if (abandonFocus) {
            if (hasFocus || focusInterrupted) audioManager.abandonAudioFocus(focusListener)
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

    private fun playHaptic(cue: String?) {
        if (cue !in setOf("light_tap", "glass_switch", "magnetic_snap", "sparkle_charge", "polaroid_drop")) return
        if (Settings.System.getInt(contentResolver, Settings.System.HAPTIC_FEEDBACK_ENABLED, 1) == 0) return
        val vibrator = getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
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

    override fun onResume() { super.onResume(); resumed = true; registerTilt(); updatePlayback() }
    override fun onPause() {
        resumed = false
        unregisterTilt()
        interruptPlayback()
        super.onPause()
    }
    override fun onDestroy() {
        tiltEvents = null
        unregisterTilt()
        releasePlayer()
        soundPool?.release()
        soundPool = null
        sfxIds.clear()
        super.onDestroy()
    }
}
