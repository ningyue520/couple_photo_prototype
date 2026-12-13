package com.withyou.couple_photo_prototype

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.ThreadFactory
import java.util.concurrent.atomic.AtomicReference

/**
 * 轻量化原生单实例动态视频纹理播放器。
 *
 * 直接基于 Android 原生 `MediaPlayer` 与 Flutter `TextureRegistry.SurfaceTextureEntry` 实现，
 * 严格保持全局单活跃实例，不主动申请音频焦点，避免打断剧场环境音。
 */
internal class MotionVideoPlayerController(
    context: Context,
    private val textureRegistry: TextureRegistry,
) {
    companion object {
        const val METHOD_CHANNEL = "couple_photo_prototype/motion_player"
        const val EVENT_CHANNEL = "couple_photo_prototype/motion_player_events"
        private const val ERROR_PREPARE_FAILED = "MOTION_PREPARE_FAILED"
        private val metaExecutor = Executors.newSingleThreadExecutor(
            ThreadFactory { runnable ->
                Thread(runnable, "motion-meta").apply { isDaemon = true }
            },
        )
    }

    private data class RotationMeta(
        val width: Int,
        val height: Int,
        val rotation: Int,
    )

    private class PlayerSession(
        val file: File,
        val textureEntry: TextureRegistry.SurfaceTextureEntry,
        val surface: Surface,
        val mediaPlayer: MediaPlayer,
        var muted: Boolean,
        var pendingPrepareResult: MethodChannel.Result?,
        initialRotationMeta: RotationMeta? = null,
    ) {
        val textureId: Long = textureEntry.id()
        var prepared: Boolean = false
        var disposed: Boolean = false
        var firstFrameEmitted: Boolean = false
        var displayWidth: Int = 0
        var displayHeight: Int = 0
        var durationMs: Int = 0
        val rotationMetaRef = AtomicReference<RotationMeta?>(initialRotationMeta)
    }

    private val appContext = context.applicationContext
    private val photosDir: File by lazy { File(appContext.filesDir, "user_photos").apply { mkdirs() } }
    private val mainHandler = Handler(Looper.getMainLooper())

    private var activeSession: PlayerSession? = null
    private var eventSink: EventChannel.EventSink? = null

    fun setEventSink(sink: EventChannel.EventSink?) {
        runOnMainThread {
            eventSink = sink
        }
    }

    fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "prepare" -> handlePrepare(
                path = call.argument<String>("path"),
                muted = call.argument<Boolean>("muted") ?: true,
                looping = call.argument<Boolean>("looping") ?: false,
                motionWidth = call.argument<Number>("motionWidth")?.toInt(),
                motionHeight = call.argument<Number>("motionHeight")?.toInt(),
                motionRotation = call.argument<Number>("motionRotation")?.toInt(),
                result = result,
            )
            "play" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                result.success(handlePlay(textureId))
            }
            "pause" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                result.success(handlePause(textureId))
            }
            "seekTo" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                val positionMs = call.argument<Number>("positionMs")?.toInt()
                result.success(handleSeekTo(textureId, positionMs))
            }
            "setMuted" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                val muted = call.argument<Boolean>("muted")
                result.success(handleSetMuted(textureId, muted))
            }
            "dispose" -> {
                val textureId = call.argument<Number>("textureId")?.toLong()
                result.success(handleDispose(textureId))
            }
            else -> result.notImplemented()
        }
    }

    /** 供 `MainActivity.onPause()` 调用：暂停当前活跃播放并通知 Flutter 同步状态，避免后台消耗硬件解码器。 */
    fun pauseActive() {
        runOnMainThread {
            val session = activeSession ?: return@runOnMainThread
            if (!session.prepared || session.disposed) return@runOnMainThread
            try {
                if (session.mediaPlayer.isPlaying) {
                    session.mediaPlayer.pause()
                    emitEvent(
                        mapOf(
                            "textureId" to session.textureId,
                            "type" to "paused_by_lifecycle",
                        ),
                    )
                }
            } catch (_: IllegalStateException) {
            }
        }
    }

    /** 供 `MainActivity.onDestroy()` 调用：释放事件通道与当前活跃播放器，杜绝 Surface 泄漏。 */
    fun disposeAll() {
        runOnMainThread {
            eventSink = null
            releaseActiveSession(cancelMessage = "Activity destroyed before preparation completed")
        }
    }

    private fun handlePrepare(
        path: String?,
        muted: Boolean,
        looping: Boolean,
        motionWidth: Int?,
        motionHeight: Int?,
        motionRotation: Int?,
        result: MethodChannel.Result,
    ) {
        // 严格单活跃实例：先释放旧活跃实例并结束其未完成的准备回调。
        releaseActiveSession(cancelMessage = "Superseded by a newer motion player prepare request")

        val videoFile = validatePhotoDirFile(path)
        if (videoFile == null) {
            ErrorClassifier.DiagnosticRing.record("motion_player", "prepare", ErrorClassifier.CODE_PERMISSION_DENIED)
            result.error(
                ERROR_PREPARE_FAILED,
                "Motion video file does not exist or is outside user_photos.",
                null,
            )
            return
        }

        val initialRotationMeta = if (
            motionWidth != null && motionWidth > 0 &&
            motionHeight != null && motionHeight > 0 &&
            motionRotation != null
        ) {
            RotationMeta(
                width = motionWidth,
                height = motionHeight,
                rotation = ((motionRotation % 360) + 360) % 360,
            )
        } else {
            null
        }

        var textureEntry: TextureRegistry.SurfaceTextureEntry? = null
        var surface: Surface? = null
        var mediaPlayer: MediaPlayer? = null

        try {
            textureEntry = textureRegistry.createSurfaceTexture()
            surface = Surface(textureEntry.surfaceTexture())
            mediaPlayer = MediaPlayer()

            val session = PlayerSession(
                file = videoFile,
                textureEntry = textureEntry,
                surface = surface,
                mediaPlayer = mediaPlayer,
                muted = muted,
                pendingPrepareResult = result,
                initialRotationMeta = initialRotationMeta,
            )
            activeSession = session

            if (initialRotationMeta == null) {
                metaExecutor.execute {
                    if (session.disposed || activeSession !== session) return@execute
                    val meta = readRotationMeta(videoFile)
                    session.rotationMetaRef.set(meta)
                    runOnMainThread {
                        if (activeSession !== session || session.disposed) return@runOnMainThread
                        val currentW = if (session.prepared) safeVideoWidth(session.mediaPlayer) else session.displayWidth
                        val currentH = if (session.prepared) safeVideoHeight(session.mediaPlayer) else session.displayHeight
                        val resolved = resolveDisplaySize(session, currentW, currentH)
                        if (resolved.first > 0 && resolved.second > 0) {
                            session.displayWidth = resolved.first
                            session.displayHeight = resolved.second
                        }
                    }
                }
            }

            mediaPlayer.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                    .build(),
            )
            mediaPlayer.setSurface(surface)
            mediaPlayer.isLooping = looping
            applyVolume(mediaPlayer, muted)

            mediaPlayer.setOnVideoSizeChangedListener { mp, width, height ->
                if (activeSession !== session || session.disposed) return@setOnVideoSizeChangedListener
                val resolved = resolveDisplaySize(session, width, height)
                if (resolved.first > 0 && resolved.second > 0) {
                    session.displayWidth = resolved.first
                    session.displayHeight = resolved.second
                }
                if (session.durationMs <= 0 && session.prepared) {
                    session.durationMs = safeDuration(mp)
                }
            }

            mediaPlayer.setOnPreparedListener { mp ->
                if (activeSession !== session || session.disposed) return@setOnPreparedListener
                session.prepared = true
                applyVolume(mp, session.muted)
                val resolved = resolveDisplaySize(session, mp.videoWidth, mp.videoHeight)
                session.displayWidth = resolved.first
                session.displayHeight = resolved.second
                session.durationMs = safeDuration(mp)

                val pending = session.pendingPrepareResult
                session.pendingPrepareResult = null
                pending?.success(
                    mapOf(
                        "textureId" to session.textureId,
                        "width" to session.displayWidth,
                        "height" to session.displayHeight,
                        "durationMs" to session.durationMs,
                    ),
                )
            }

            mediaPlayer.setOnInfoListener { mp, what, _ ->
                if (activeSession !== session || session.disposed) return@setOnInfoListener false
                if (what == MediaPlayer.MEDIA_INFO_VIDEO_RENDERING_START && !session.firstFrameEmitted) {
                    session.firstFrameEmitted = true
                    if (session.displayWidth <= 0 || session.displayHeight <= 0) {
                        val resolved = resolveDisplaySize(session, mp.videoWidth, mp.videoHeight)
                        session.displayWidth = resolved.first
                        session.displayHeight = resolved.second
                    }
                    if (session.durationMs <= 0) {
                        session.durationMs = safeDuration(mp)
                    }
                    emitEvent(
                        mapOf(
                            "textureId" to session.textureId,
                            "playerId" to session.textureId,
                            "type" to "first_frame",
                            "width" to session.displayWidth,
                            "height" to session.displayHeight,
                            "durationMs" to session.durationMs,
                        ),
                    )
                }
                false
            }

            mediaPlayer.setOnCompletionListener {
                if (activeSession !== session || session.disposed) return@setOnCompletionListener
                emitEvent(
                    mapOf(
                        "textureId" to session.textureId,
                        "type" to "completed",
                        "durationMs" to session.durationMs,
                    ),
                )
            }

            mediaPlayer.setOnErrorListener { _, what, extra ->
                if (activeSession !== session || session.disposed) return@setOnErrorListener true
                val message = "MediaPlayer error (what=$what, extra=$extra)"
                val pending = session.pendingPrepareResult
                if (pending != null) {
                    ErrorClassifier.DiagnosticRing.record("motion_player", "prepare", ErrorClassifier.CODE_DECODE_FAILED)
                    session.pendingPrepareResult = null
                    releaseSessionResources(session)
                    if (activeSession === session) {
                        activeSession = null
                    }
                    pending.error(ERROR_PREPARE_FAILED, message, null)
                } else {
                    ErrorClassifier.DiagnosticRing.record("motion_player", "playback", ErrorClassifier.CODE_DECODE_FAILED)
                    emitEvent(
                        mapOf(
                            "textureId" to session.textureId,
                            "type" to "error",
                            "message" to message,
                        ),
                    )
                }
                true
            }

            mediaPlayer.setDataSource(videoFile.absolutePath)
            mediaPlayer.prepareAsync()
        } catch (error: Exception) {
            ErrorClassifier.DiagnosticRing.record(
                "motion_player",
                "prepare",
                ErrorClassifier.classify(error, ErrorClassifier.CODE_DECODE_FAILED),
            )
            val existing = activeSession
            if (existing != null && existing.mediaPlayer === mediaPlayer) {
                existing.pendingPrepareResult = null
                releaseSessionResources(existing)
                activeSession = null
            } else {
                try { mediaPlayer?.reset() } catch (_: Exception) {}
                try { mediaPlayer?.release() } catch (_: Exception) {}
                try { surface?.release() } catch (_: Exception) {}
                try { textureEntry?.release() } catch (_: Exception) {}
            }
            result.error(
                ERROR_PREPARE_FAILED,
                error.message ?: "Failed to prepare motion video player.",
                null,
            )
        }
    }

    private fun handlePlay(textureId: Long?): Boolean {
        val session = activeSession ?: return false
        if (textureId == null || session.textureId != textureId || !session.prepared || session.disposed) {
            return false
        }
        return try {
            applyVolume(session.mediaPlayer, session.muted)
            if (!session.mediaPlayer.isPlaying) {
                session.mediaPlayer.start()
            }
            true
        } catch (_: IllegalStateException) {
            false
        }
    }

    private fun handlePause(textureId: Long?): Boolean {
        val session = activeSession ?: return false
        if (textureId == null || session.textureId != textureId || !session.prepared || session.disposed) {
            return false
        }
        return try {
            if (session.mediaPlayer.isPlaying) {
                session.mediaPlayer.pause()
            }
            true
        } catch (_: IllegalStateException) {
            false
        }
    }

    private fun handleSeekTo(textureId: Long?, positionMs: Int?): Boolean {
        val session = activeSession ?: return false
        if (textureId == null || positionMs == null || session.textureId != textureId || !session.prepared || session.disposed) {
            return false
        }
        return try {
            val targetMs = if (session.durationMs > 0) {
                positionMs.coerceIn(0, session.durationMs)
            } else {
                positionMs.coerceAtLeast(0)
            }
            session.mediaPlayer.seekTo(targetMs)
            true
        } catch (_: IllegalStateException) {
            false
        }
    }

    private fun handleSetMuted(textureId: Long?, muted: Boolean?): Boolean {
        val session = activeSession ?: return false
        if (textureId == null || muted == null || session.textureId != textureId || session.disposed) {
            return false
        }
        session.muted = muted
        return try {
            applyVolume(session.mediaPlayer, muted)
            true
        } catch (_: IllegalStateException) {
            false
        }
    }

    private fun handleDispose(textureId: Long?): Boolean {
        val session = activeSession
        if (session == null) {
            return textureId == null
        }
        if (textureId != null && session.textureId != textureId) {
            return false
        }
        releaseActiveSession(cancelMessage = "Motion player disposed before preparation completed")
        return true
    }

    private fun releaseActiveSession(cancelMessage: String) {
        val session = activeSession ?: return
        activeSession = null
        val pending = session.pendingPrepareResult
        session.pendingPrepareResult = null
        releaseSessionResources(session)
        pending?.error(ERROR_PREPARE_FAILED, cancelMessage, null)
    }

    private fun releaseSessionResources(session: PlayerSession) {
        if (session.disposed) return
        session.disposed = true
        val mp = session.mediaPlayer
        try { mp.setOnPreparedListener(null) } catch (_: Exception) {}
        try { mp.setOnInfoListener(null) } catch (_: Exception) {}
        try { mp.setOnCompletionListener(null) } catch (_: Exception) {}
        try { mp.setOnErrorListener(null) } catch (_: Exception) {}
        try { mp.setOnVideoSizeChangedListener(null) } catch (_: Exception) {}
        try {
            if (session.prepared && mp.isPlaying) {
                mp.stop()
            }
        } catch (_: Exception) {}
        try { mp.setSurface(null) } catch (_: Exception) {}
        try { mp.reset() } catch (_: Exception) {}
        try { mp.release() } catch (_: Exception) {}
        try { session.surface.release() } catch (_: Exception) {}
        try { session.textureEntry.release() } catch (_: Exception) {}
    }

    private fun validatePhotoDirFile(rawPath: String?): File? {
        if (rawPath.isNullOrBlank()) return null
        return try {
            val target = File(rawPath).canonicalFile
            val allowedDir = photosDir.canonicalFile
            val root = File(allowedDir.parentFile, "sync_blobs")
            val relative = target.relativeToOrNull(root)?.invariantSeparatorsPath.orEmpty()
            if (Regex("[a-f0-9]{64}/motion/[a-f0-9]{64}[.]motion[.]mp4").matches(relative) &&
                target.path == rawPath && target.isFile && target.canRead()) return target
            if (target.parentFile == allowedDir && target.isFile && target.canRead()) {
                target
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveDisplaySize(session: PlayerSession, playerWidth: Int, playerHeight: Int): Pair<Int, Int> {
        val meta = session.rotationMetaRef.get()
        if (meta == null) {
            return playerWidth.coerceAtLeast(0) to playerHeight.coerceAtLeast(0)
        }
        var width = if (playerWidth > 0) playerWidth else meta.width
        var height = if (playerHeight > 0) playerHeight else meta.height
        val rotated90 = meta.rotation == 90 || meta.rotation == 270
        if (rotated90 && width > 0 && height > 0) {
            val alreadySwapped = meta.width > 0 && meta.height > 0 &&
                width == meta.height && height == meta.width
            if (!alreadySwapped) {
                val previous = width
                width = height
                height = previous
            }
        }
        return width to height
    }

    private fun safeVideoWidth(mp: MediaPlayer): Int = try {
        mp.videoWidth.coerceAtLeast(0)
    } catch (_: Exception) {
        0
    }

    private fun safeVideoHeight(mp: MediaPlayer): Int = try {
        mp.videoHeight.coerceAtLeast(0)
    } catch (_: Exception) {
        0
    }

    private fun readRotationMeta(file: File): RotationMeta {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(file.absolutePath)
            val width = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
            val height = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
            val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
            RotationMeta(width = width, height = height, rotation = ((rotation % 360) + 360) % 360)
        } catch (_: Exception) {
            RotationMeta(width = 0, height = 0, rotation = 0)
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun safeDuration(mp: MediaPlayer): Int = try {
        mp.duration.coerceAtLeast(0)
    } catch (_: Exception) {
        0
    }

    private fun applyVolume(mp: MediaPlayer, muted: Boolean) {
        val level = if (muted) 0f else 1f
        mp.setVolume(level, level)
    }

    private fun emitEvent(payload: Map<String, Any>) {
        runOnMainThread {
            eventSink?.success(payload)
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
