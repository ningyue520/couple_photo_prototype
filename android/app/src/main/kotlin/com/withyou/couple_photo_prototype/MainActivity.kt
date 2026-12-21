package com.withyou.couple_photo_prototype

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.Context
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.content.res.Configuration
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
import android.os.BatteryManager
import android.os.SystemClock
import android.system.Os
import android.view.View
import android.view.WindowManager
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.security.KeyStore
import java.util.Collections
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.abs

class MainActivity : FlutterFragmentActivity() {
    companion object {
        // A recreated Activity can overlap writes from the previous instance.
        private val storageExecutor = Executors.newSingleThreadExecutor()
        // Dedicated single-thread executor for enter/exitStorageFreeze so UI thread never blocks on 10s lock wait.
        private val freezeExecutor = Executors.newSingleThreadExecutor()
        private val storageGate = StorageMaintenanceGate()
        private val VALID_STORAGE_FILE_NAME_REGEX = Regex("^(?:library_state|memories_state|rituals_state|widget_snapshot|motion_playback_preferences|import_triage_state|import_report_history)\\.json$")

        /**
         * 严格白名单校验存储文件名（纯函数，支持 JVM 单测直接调用）：
         * - `raw == null` 向后兼容默认返回 `"memories_state.json"`；
         * - 仅放行应用状态、桌面组件快照与实况播放偏好文件，
         *   彻底拒绝暗室文件（`vault_header.json` / `vault_state_*.enc` / `.vault_hmac_fallback`）、事务日志（`restore_tx.json`）及路径穿越。
         */
        internal fun validateStorageFileName(raw: String?): String? {
            if (raw == null) return "memories_state.json"
            val safe = raw.trim()
            if (safe.isEmpty() || safe.length > 64) return null
            if (safe == "." || safe == ".." || safe.contains('/') || safe.contains('\\') || safe.contains("..")) {
                return null
            }
            return if (VALID_STORAGE_FILE_NAME_REGEX.matches(safe)) safe else null
        }
    }

    @Volatile
    private var mediaImportInitialized = false
    private val mediaImport by lazy {
        mediaImportInitialized = true
        MediaImportController(this, storageGate)
    }
    @Volatile
    private var localGalleryInitialized = false
    private val localGallery by lazy {
        localGalleryInitialized = true
        LocalMediaGalleryController(this)
    }
    @Volatile
    private var ritualsWidgetInitialized = false
    private val ritualsWidget by lazy {
        ritualsWidgetInitialized = true
        RitualsWidgetController(this, storageGate)
    }
    @Volatile
    private var overlayCameraInitialized = false
    private var overlayCameraTextureRegistry: TextureRegistry? = null
    private val overlayCamera by lazy {
        overlayCameraInitialized = true
        OverlayCameraController(this, storageGate).also { controller ->
            overlayCameraTextureRegistry?.let { controller.attachTextureRegistry(it) }
        }
    }
    @Volatile
    private var offlineVisionInitialized = false
    private val offlineVision by lazy {
        offlineVisionInitialized = true
        OfflineVisionIndexController(this, storageGate)
    }
    @Volatile
    private var audioImportInitialized = false
    private val audioImport by lazy {
        audioImportInitialized = true
        AudioImportController(this) { block -> storageGate.withSharedAccess(block) }
    }
    @Volatile
    private var postcardExportInitialized = false
    private val postcardExport by lazy {
        postcardExportInitialized = true
        PostcardExportController(this)
    }
    @Volatile
    private var backupArchiveInitialized = false
    private val backupArchive by lazy {
        backupArchiveInitialized = true
        BackupArchiveController(
            activity = this,
            migration = LanDeviceMigration(applicationContext),
            storageExecutor = storageExecutor,
            sharedStorageGuard = { block -> storageGate.withSharedAccess(block) },
            exclusiveStorageGuard = { block -> storageGate.withExclusiveAccess(block) },
            onClearThumbCache = {
                MediaFingerprintAndThumbEngine.clearThumbCache(this)
                try { ThumbPyramidCache.clearAllInDir(cacheDir) } catch (_: Throwable) {}
                if (ritualsWidgetInitialized) ritualsWidget.onBackupRestored()
                if (offlineVisionInitialized) offlineVision.clearSearchIndex()
                if (voiceNoteInitialized) voiceNote.onVaultLocked()
                VaultCryptoEngine.purgeVaultVoiceTemp(cacheDir)
            },
            onVaultReplaced = {
                runOnUiThread {
                    if (voiceNoteInitialized) voiceNote.onVaultLocked()
                    if (vaultControllerInitialized) vaultController.onVaultReplacedByBackupRestore()
                }
            },
            onInvalidateStateWal = {
                // P1-N2-07: 运行在排他事务锁内、删 txFile 之前，同步清净 WAL、增量 delta 与 V11 同步态（保持幂等、零 UI 线程操作）
                try { LibraryStateDb.clearAllForContext(applicationContext) } catch (_: Throwable) {}
                try { File(filesDir, "memories_state.delta.ndjson").delete() } catch (_: Throwable) {}
                try {
                    filesDir.listFiles()?.forEach { candidate ->
                        if (candidate.isFile &&
                            candidate.name.startsWith(".wal_stale_") &&
                            candidate.name.endsWith(".flag")
                        ) {
                            candidate.delete()
                        }
                    }
                } catch (_: Throwable) {}
                try { clearV11SyncArtifactsForRestore(applicationContext, filesDir, cacheDir) } catch (_: Throwable) {}
            },
        )
    }
    @Volatile
    private var vaultControllerInitialized = false
    private val vaultController by lazy {
        vaultControllerInitialized = true
        VaultSecurityController(this, storageGate)
    }
    @Volatile
    private var voiceNoteInitialized = false
    private val voiceNote by lazy {
        voiceNoteInitialized = true
        VoiceNoteController(this, storageGate, vaultController)
    }
    @Volatile
    private var waxEnvelopeInitialized = false
    private val waxEnvelope by lazy {
        waxEnvelopeInitialized = true
        WaxEnvelopeController(this, storageGate, vaultController)
    }
    @Volatile
    private var libraryStateDbInitialized = false
    private val libraryStateDb by lazy {
        libraryStateDbInitialized = true
        LibraryStateDb(applicationContext)
    }
    @Volatile
    private var hapticEngineInitialized = false
    private val hapticEngine by lazy {
        hapticEngineInitialized = true
        HapticCompositionEngine(this)
    }
    private val activityInstanceId = "act_${UUID.randomUUID().toString().replace("-", "")}"
    @Volatile
    private var activityDestroyed = false
    private val coupleSyncStreamTokenSeq = AtomicLong(0L)
    private val qrScannerStreamTokenSeq = AtomicLong(0L)
    @Volatile
    private var coupleSyncInitialized = false
    private val coupleSync by lazy {
        coupleSyncInitialized = true
        CoupleSyncChannelController(this) { block -> storageGate.withSharedAccess(block) }
    }
    @Volatile
    private var qrScannerInitialized = false
    private var qrScannerTextureRegistry: TextureRegistry? = null
    private val qrScanner by lazy {
        qrScannerInitialized = true
        QrScannerController(this, storageGate).also { controller ->
            qrScannerTextureRegistry?.let { controller.attachTextureRegistry(it) }
        }
    }
    private var motionPlayer: MotionVideoPlayerController? = null

    private var tiltEvents: EventChannel.EventSink? = null
    private var tiltListener: SensorEventListener? = null
    private var soundEvents: EventChannel.EventSink? = null
    private var launchIntentEvents: EventChannel.EventSink? = null
    private var chargingReceiver: BroadcastReceiver? = null
    @Volatile
    private var pendingLaunchIntent: Map<String, Any?>? = null
    private var currentColorMode: String = LaunchIntentRules.COLOR_MODE_DEFAULT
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
                    wantsAmbient = false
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
        // 冷启动第一时间清理明文解密暂存并通过 storageExecutor 优先自愈未完成的整库恢复事务（先于一切 Dart 存储读写）
        val appContext = applicationContext
        val appFilesDir = filesDir
        val appCacheDir = cacheDir
        storageExecutor.execute {
            try {
                BackupArchiveController.purgeDecryptedStagingFiles(appCacheDir, includeExportTemp = true)
                VaultCryptoEngine.purgeVaultVoiceTemp(appCacheDir)
                if (BackupArchiveController.hasPendingRestoreTransaction(appFilesDir)) {
                    val outcome = storageGate.withExclusiveAccess {
                        val recovery = BackupArchiveController.recoverIncompleteRestoreDetailed(
                            filesDir = appFilesDir,
                            onInvalidateStateWal = {
                                LibraryStateDb.clearAllForContext(appContext)
                                clearV11SyncArtifactsForRestore(appContext, appFilesDir, appCacheDir)
                            },
                            onInvalidateWalCacheOnly = { LibraryStateDb.clearAllForContext(appContext) },
                            onVaultReplaced = { VaultSecurityController.markCrossDeviceMigrationPending(appContext) },
                        )
                        // Only the transaction engine knows which commit hooks have already run.
                        when (recovery.status) {
                            BackupArchiveEngine.TxRecoveryStatus.NO_TX -> Unit
                            BackupArchiveEngine.TxRecoveryStatus.ROLLBACK_INCOMPLETE ->
                                LibraryStateDb.clearAllForContext(appContext)
                            BackupArchiveEngine.TxRecoveryStatus.CLEANED_COMMITTED,
                            BackupArchiveEngine.TxRecoveryStatus.COMMITTED_CLEANUP_PENDING,
                            BackupArchiveEngine.TxRecoveryStatus.ROLLED_BACK,
                            BackupArchiveEngine.TxRecoveryStatus.ROLLED_BACK_CLEANUP_PENDING -> {
                                try { appContext.deleteDatabase(LibrarySearchIndexDb.DB_NAME) } catch (_: Exception) {}
                            }
                        }
                        recovery
                    }
                    if (outcome.cleanupPending || outcome.status == BackupArchiveEngine.TxRecoveryStatus.ROLLBACK_INCOMPLETE) {
                        ErrorClassifier.DiagnosticRing.record(
                            "backup", "cold_recover", outcome.errorCode ?: ErrorClassifier.CODE_IO_ERROR,
                        )
                    }
                    if (outcome.isCommitted || outcome.isRolledBack) {
                        MediaFingerprintAndThumbEngine.clearThumbCache(appContext)
                        try { ThumbPyramidCache.clearAllInDir(appCacheDir) } catch (_: Throwable) {}
                        WithYouWidgetRenderer.clearWidgetThumbs(appContext)
                    }
                } else {
                    val leftoverRbTmp = File(appFilesDir, BackupArchiveEngine.RESTORE_RB_TMP_DIR_NAME)
                    if (leftoverRbTmp.exists()) {
                        try { leftoverRbTmp.deleteRecursively() } catch (_: Exception) {}
                    }
                }
            } catch (error: Exception) {
                ErrorClassifier.DiagnosticRing.record(
                    "backup",
                    "cold_recover",
                    ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR),
                )
            }
        }
        if (savedInstanceState != null) {
            mediaImport.restore(savedInstanceState)
        }
        val launchedWithWidgetDeepLink = hasWidgetDeepLinkIntent(intent)
        if (launchedWithWidgetDeepLink) {
            ritualsWidget.setOnDeepLinkConsumedListener { clearPendingWidgetDeepLink() }
        }
        captureLaunchIntent(intent, dispatchLive = false)
        if (launchedWithWidgetDeepLink) {
            ritualsWidget.captureDeepLinkFromIntent(intent)
        }
        LaunchIntentParser.clearConsumedExtras(intent)
        if (isPotentialWaxEnvelopeIntent(intent)) {
            waxEnvelope.captureEnvelopeIntent(intent)
        }
        val waxCacheDir = applicationContext.cacheDir
        storageExecutor.execute {
            purgeExpiredWaxEnvelopeCachesQuietly(waxCacheDir)
        }
        applyPreferredHighRefreshRate()
    }

    private fun hasWidgetDeepLinkIntent(intent: Intent?): Boolean {
        if (intent == null) return false
        val extras = intent.extras
        if (extras != null &&
            (extras.containsKey("widget_photo_id") ||
                extras.containsKey("withyou_widget_photo_id") ||
                extras.containsKey("photoId") ||
                extras.containsKey("albumId"))
        ) {
            return true
        }
        val data = intent.data ?: return false
        return data.scheme.equals("withyou", ignoreCase = true)
    }

    private fun isPotentialWaxEnvelopeIntent(intent: Intent?): Boolean {
        if (intent == null) return false
        val action = intent.action ?: return false
        if (action != Intent.ACTION_VIEW && action != Intent.ACTION_SEND) return false
        if (intent.data != null) return true
        @Suppress("DEPRECATION")
        return intent.getParcelableExtra<android.net.Uri>(Intent.EXTRA_STREAM) != null
    }

    private fun purgeExpiredWaxEnvelopeCachesQuietly(appCacheDir: File) {
        try {
            val cutoff = System.currentTimeMillis() - 30L * 60L * 1000L
            for (dirName in listOf("wax_envelope_work", "wax_envelope_export")) {
                val dir = File(appCacheDir, dirName)
                if (!dir.isDirectory) continue
                dir.listFiles()?.forEach { child ->
                    try {
                        if (child.lastModified() < cutoff) {
                            if (child.isDirectory) child.deleteRecursively() else child.delete()
                        }
                    } catch (_: Throwable) {
                    }
                }
            }
        } catch (_: Throwable) {
        }
    }

    private data class RefreshApplyResult(
        val applied: Boolean,
        val appliedRefreshRate: Float?,
        val reason: String? = null,
    )

    private var displayRefreshPreference = RefreshPreferenceMode.HIGH

    /**
     * 全生命周期高刷协商（V11.2 / V12.0 M2 `P-08`）：
     * 筛选与当前物理分辨率一致的目标刷新率显示模式（日常锁定最高 120Hz+，时钟静止摆件切至 30–60Hz 省电），
     * 同步写入 `preferredDisplayModeId` 与 `preferredRefreshRate`，并在 Android 15+ 声明对应帧率类别。
     */
    private fun applyPreferredHighRefreshRate(): RefreshApplyResult {
        var frameCategoryApplied = false
        var modeApplied = false
        var appliedRate: Float? = null
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
                val category = if (displayRefreshPreference == RefreshPreferenceMode.AMBIENT_LOW_POWER) {
                    View.REQUESTED_FRAME_RATE_CATEGORY_LOW
                } else {
                    View.REQUESTED_FRAME_RATE_CATEGORY_HIGH
                }
                window.decorView.setRequestedFrameRate(category)
                frameCategoryApplied = true
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                @Suppress("DEPRECATION")
                val screen = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    display ?: windowManager.defaultDisplay
                } else {
                    windowManager.defaultDisplay
                }
                if (screen != null) {
                    val current = screen.mode
                    val candidates = screen.supportedModes.map {
                        RefreshModeCandidate(
                            modeId = it.modeId,
                            physicalWidth = it.physicalWidth,
                            physicalHeight = it.physicalHeight,
                            refreshRate = it.refreshRate,
                        )
                    }
                    val best = DisplayRefreshModeSelector.selectPreferredMode(
                        candidates = candidates,
                        currentWidth = current.physicalWidth,
                        currentHeight = current.physicalHeight,
                        preference = displayRefreshPreference,
                    )
                    if (best != null) {
                        val attrs = window.attributes
                        val needsUpdate = attrs.preferredDisplayModeId != best.modeId ||
                            abs(attrs.preferredRefreshRate - best.refreshRate) > 0.5f
                        if (needsUpdate) {
                            attrs.preferredDisplayModeId = best.modeId
                            attrs.preferredRefreshRate = best.refreshRate
                            window.attributes = attrs
                        }
                        modeApplied = true
                        appliedRate = best.refreshRate
                    }
                }
            }
            return if (frameCategoryApplied || modeApplied) {
                RefreshApplyResult(
                    applied = true,
                    appliedRefreshRate = appliedRate,
                )
            } else {
                RefreshApplyResult(
                    applied = false,
                    appliedRefreshRate = null,
                    reason = "unsupported_or_no_matching_mode",
                )
            }
        } catch (err: Throwable) {
            // 部分定制系统或虚拟显示屏不支持刷新率查询时安全降级并诚实汇报未应用。
            return RefreshApplyResult(
                applied = false,
                appliedRefreshRate = null,
                reason = err.javaClass.simpleName,
            )
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        requestViewportSync()
        applyPreferredHighRefreshRate()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        requestViewportSync()
        applyPreferredHighRefreshRate()
    }

    // Let FlutterView consume insets itself after the window manager commits its bounds.
    private fun requestViewportSync() {
        val decor = window.decorView
        decor.postOnAnimation {
            if (!isDestroyed && decor.isAttachedToWindow) {
                decor.requestApplyInsets()
                decor.requestLayout()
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
                            val level = when (name) {
                                "detent_click", "glass_tap" -> 0.32f
                                "paper_flip" -> 0.38f
                                "wax_crack", "brass_stamp" -> 0.48f
                                else -> 0.52f
                            }
                            soundPool?.play(sampleId, level, level, 1, 0, 1f)
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "couple_photo_prototype/storage").setMethodCallHandler { call, result ->
            when (call.method) {
                "read" -> {
                    val fileName = sanitizeStorageFileName(call.argument<String>("fileName"))
                    if (fileName == null) {
                        ErrorClassifier.DiagnosticRing.record("storage", "read", ErrorClassifier.CODE_INVALID_FILE_NAME)
                        result.error(ErrorClassifier.CODE_INVALID_FILE_NAME, "Invalid storage file name.", null)
                        return@setMethodCallHandler
                    }
                    storageExecutor.execute {
                        val file = File(filesDir, fileName)
                        val backup = File(filesDir, "$fileName.bak")
                        try {
                            val outcome = storageGate.withSharedAccess {
                                readStateWithWalAndBackup(fileName, file, backup)
                            }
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
                                result.error(
                                    if (code == ErrorClassifier.CODE_RESTORE_IN_PROGRESS) code else "READ_FAILED",
                                    "Could not read the saved state.",
                                    null,
                                )
                            }
                        }
                    }
                }
                "readDetailed" -> {
                    val fileName = sanitizeStorageFileName(call.argument<String>("fileName"))
                    if (fileName == null) {
                        ErrorClassifier.DiagnosticRing.record("storage", "read_detailed", ErrorClassifier.CODE_INVALID_FILE_NAME)
                        result.success(
                            mapOf(
                                "ok" to false,
                                "exists" to false,
                                "errorCode" to ErrorClassifier.CODE_INVALID_FILE_NAME,
                                "recoveredFromBackup" to false,
                            ),
                        )
                        return@setMethodCallHandler
                    }
                    storageExecutor.execute {
                        val file = File(filesDir, fileName)
                        val backup = File(filesDir, "$fileName.bak")
                        try {
                            val outcome = storageGate.withSharedAccess {
                                readStateWithWalAndBackup(fileName, file, backup)
                            }
                            if (outcome.hasError || outcome.errorCode != null) {
                                val resolvedCode = outcome.errorCode ?: ErrorClassifier.CODE_IO_ERROR
                                lastStorageError = resolvedCode
                                ErrorClassifier.DiagnosticRing.record("storage", "read_detailed", resolvedCode)
                            }
                            val payload = LibraryStateWalSpec.buildReadDetailedPayload(outcome)
                            runOnUiThread {
                                result.success(payload)
                            }
                        } catch (error: Throwable) {
                            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                            lastStorageError = code
                            ErrorClassifier.DiagnosticRing.record("storage", "read_detailed", code)
                            val existsNow = file.exists() || backup.exists()
                            runOnUiThread {
                                result.success(
                                    mapOf(
                                        "ok" to false,
                                        "exists" to existsNow,
                                        "errorCode" to code,
                                        "recoveredFromBackup" to false,
                                    ),
                                )
                            }
                        }
                    }
                }
                "write" -> {
                    val fileName = sanitizeStorageFileName(call.argument<String>("fileName"))
                    if (fileName == null) {
                        ErrorClassifier.DiagnosticRing.record("storage", "write", ErrorClassifier.CODE_INVALID_FILE_NAME)
                        result.error(ErrorClassifier.CODE_INVALID_FILE_NAME, "Invalid storage file name.", null)
                        return@setMethodCallHandler
                    }
                    val content = call.argument<String>("content")
                    if (content == null) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    storageExecutor.execute {
                        val errorCode = writeStateAtomic(fileName, content)
                        runOnUiThread { result.success(errorCode == null) }
                    }
                }
                "writeDetailed" -> {
                    val fileName = sanitizeStorageFileName(call.argument<String>("fileName"))
                    if (fileName == null) {
                        ErrorClassifier.DiagnosticRing.record("storage", "write_detailed", ErrorClassifier.CODE_INVALID_FILE_NAME)
                        result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_INVALID_FILE_NAME))
                        return@setMethodCallHandler
                    }
                    val content = call.argument<String>("content")
                    if (content == null) {
                        result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_IO_ERROR))
                        return@setMethodCallHandler
                    }
                    storageExecutor.execute {
                        val errorCode = writeStateAtomic(fileName, content)
                        runOnUiThread {
                            if (errorCode == null) {
                                result.success(mapOf("ok" to true))
                            } else {
                                result.success(mapOf("ok" to false, "errorCode" to errorCode))
                            }
                        }
                    }
                }
                "appendMemoryDelta" -> {
                    val fileName = sanitizeStorageFileName(call.argument<String>("fileName"))
                    if (fileName != "memories_state.json") {
                        ErrorClassifier.DiagnosticRing.record("storage", "append_delta", ErrorClassifier.CODE_INVALID_FILE_NAME)
                        result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_INVALID_FILE_NAME))
                        return@setMethodCallHandler
                    }
                    val entryJson = call.argument<String>("entryJson")?.trim()
                    if (entryJson.isNullOrEmpty() || entryJson.length > 64 * 1024 || entryJson.contains('\n') || entryJson.contains('\r')) {
                        result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_IO_ERROR))
                        return@setMethodCallHandler
                    }
                    storageExecutor.execute {
                        val errorCode = appendMemoryDeltaLine(entryJson)
                        runOnUiThread {
                            if (errorCode == null) {
                                result.success(mapOf("ok" to true))
                            } else {
                                result.success(mapOf("ok" to false, "errorCode" to errorCode))
                            }
                        }
                    }
                }
                "readMemoryDeltas" -> {
                    val fileName = sanitizeStorageFileName(call.argument<String>("fileName"))
                    if (fileName != "memories_state.json") {
                        result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_INVALID_FILE_NAME))
                        return@setMethodCallHandler
                    }
                    storageExecutor.execute {
                        val lines = readMemoryDeltaLines()
                        runOnUiThread {
                            if (lines != null) {
                                result.success(mapOf("ok" to true, "lines" to lines))
                            } else {
                                result.success(mapOf("ok" to false, "errorCode" to ErrorClassifier.CODE_IO_ERROR))
                            }
                        }
                    }
                }
                "enterStorageFreeze" -> dispatchEnterStorageFreeze(call, result, returnMap = false)
                "enterStorageFreezeLease" -> dispatchEnterStorageFreeze(call, result, returnMap = true)
                "exitStorageFreeze" -> dispatchExitStorageFreeze(call, result)
                "getDeviceMemoryTier" -> result.success(MediaFingerprintAndThumbEngine.getDeviceMemoryTier(this).toMap())
                "runStorageHealthAudit" -> dispatchStorageHealthAudit(call, result)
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
            val shareGuard = if (call.method == "shareFile" || call.method == "shareFiles" ||
                call.method == "shareImage" || call.method == "saveImageToGallery") {
                val name = call.argument<String>("publicationChannel")
                if ((name != null && !name.matches(Regex("couple_photo_prototype/share/[0-9]{1,20}_[0-9]{1,20}"))) ||
                    (name == null && call.argument<Boolean>("privacy") == true)) {
                    result.success(mapOf("ok" to false, "errorCode" to "permission_denied"))
                    return@setMethodCallHandler
                }
                name?.let { MethodChannel(messenger, it) }
            } else null
            when (call.method) {
                "pickPhotos" -> {
                    val spaceSaver = call.argument<Boolean>("spaceSaver") ?: false
                    val maxCount = call.argument<Number>("maxCount")?.toInt()
                        ?: MediaImportController.MAX_IMPORT_PHOTOS
                    mediaImport.pick(result, false, spaceSaver, maxCount)
                }
                "capturePhoto" -> mediaImport.capture(result, false)
                "pickPhotosDetailed" -> {
                    val spaceSaver = call.argument<Boolean>("spaceSaver") ?: false
                    val maxCount = call.argument<Number>("maxCount")?.toInt()
                        ?: MediaImportController.MAX_IMPORT_PHOTOS
                    mediaImport.pick(result, true, spaceSaver, maxCount)
                }
                "importUris" -> {
                    val uris = call.argument<List<*>>("uris")?.mapNotNull { it as? String } ?: emptyList()
                    val spaceSaver = call.argument<Boolean>("spaceSaver") ?: false
                    val maxCount = call.argument<Number>("maxCount")?.toInt()
                        ?: MediaImportController.MAX_IMPORT_PHOTOS
                    mediaImport.importUris(uris, result, false, spaceSaver, maxCount)
                }
                "importUrisDetailed" -> {
                    val uris = call.argument<List<*>>("uris")?.mapNotNull { it as? String } ?: emptyList()
                    val spaceSaver = call.argument<Boolean>("spaceSaver") ?: false
                    val maxCount = call.argument<Number>("maxCount")?.toInt()
                        ?: MediaImportController.MAX_IMPORT_PHOTOS
                    mediaImport.importUris(
                        uris, result, true, spaceSaver, maxCount,
                        operationId = call.argument<String>("operationId"),
                        batchId = call.argument<String>("batchId"),
                        chunkIndex = call.argument<Number>("chunkIndex")?.toInt(),
                        attemptId = call.argument<Number>("attemptId")?.toInt(),
                        sourceIndices = call.argument<List<*>>("sourceIndices")?.mapNotNull { (it as? Number)?.toInt() },
                        exactSkipCandidates = call.argument<List<*>>("exactSkipCandidates") ?: emptyList<Any>(),
                    )
                }
                "capturePhotoDetailed" -> mediaImport.capture(result, true)
                "listPendingImports" -> mediaImport.pending(result)
                "acknowledgeImport" -> mediaImport.acknowledge(call.argument<String>("operationId"), result)
                "deletePhotoFile" -> mediaImport.delete(call.argument<String>("path"), result)
                "pickAudio" -> audioImport.pick(result)
                "exportDiagnostics" -> result.success(ErrorClassifier.DiagnosticRing.snapshot())
                "saveImageToGallery" -> postcardExport.save(
                    call.argument<ByteArray>("bytes"),
                    call.argument<String>("fileName"),
                    result,
                    publicationChannel = shareGuard,
                )
                "shareImage" -> postcardExport.share(
                    call.argument<ByteArray>("bytes"),
                    call.argument<String>("fileName"),
                    call.argument<String>("text"),
                    result,
                    publicationChannel = shareGuard,
                )
                "saveFileToGallery" -> postcardExport.saveFileToGallery(
                    tempFilePath = call.argument<String>("filePath"),
                    rawName = call.argument<String>("fileName") ?: call.argument<String>("displayName"),
                    mimeType = call.argument<String>("mimeType"),
                    result = result,
                    requirePreauthorized = call.argument<Boolean>("requirePreauthorized") == true,
                    publicationChannel = call.argument<String>("publicationChannel")
                        ?.takeIf { it.matches(Regex("couple_photo_prototype/book/[0-9]{1,20}_[0-9]{1,20}")) }
                        ?.let { MethodChannel(messenger, it) },
                )
                "requestGalleryWritePermission" -> postcardExport.requestGalleryWritePermission(result)
                "shareFile" -> postcardExport.shareFile(
                    tempFilePath = call.argument<String>("filePath"),
                    rawName = call.argument<String>("fileName"),
                    mimeType = call.argument<String>("mimeType"),
                    shareText = call.argument<String>("text"),
                    result = result,
                    privacy = call.argument<Boolean>("privacy") == true,
                    publicationChannel = shareGuard,
                )
                "checkPrivatePhotos" -> postcardExport.checkPrivatePhotos(
                    call.argument<List<*>>("filePaths"), result,
                )
                "shareFiles" -> postcardExport.shareFiles(
                    tempFilePaths = call.argument<List<*>>("filePaths")?.mapNotNull { it as? String },
                    shareText = call.argument<String>("text"),
                    result = result,
                    privacy = call.argument<Boolean>("privacy") == true,
                    publicationChannel = shareGuard,
                )
                "getOrBuildThumbnail" -> mediaImport.getOrBuildThumbnail(
                    path = call.argument<String>("path"),
                    sha256 = call.argument<String>("sha256"),
                    maxEdge = call.argument<Number>("maxEdge")?.toInt()
                        ?: MediaFingerprintAndThumbEngine.DEFAULT_THUMB_SHORT_EDGE,
                    result = result,
                )
                "purgeOrphanMedia" -> mediaImport.purgeOrphanMedia(
                    activePaths = call.argument<List<*>>("activePaths")?.mapNotNull { it as? String },
                    dryRun = call.argument<Boolean>("dryRun") ?: false,
                    result = result,
                )
                "getPendingImportFiles" -> mediaImport.getPendingImportFiles(result)
                "clearPendingImportFiles" -> mediaImport.clearPendingImportFiles(result)
                "getExportCacheDir" -> {
                    val appContext = applicationContext
                    storageExecutor.execute {
                        try {
                            val dir = File(appContext.cacheDir, "shared_postcards")
                            if (!dir.isDirectory && !dir.mkdirs() && !dir.isDirectory) {
                                throw IOException("Failed to create export cache directory")
                            }
                            runOnUiThread {
                                try {
                                    result.success(dir.absolutePath)
                                } catch (_: Throwable) {
                                }
                            }
                        } catch (error: Throwable) {
                            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                            ErrorClassifier.DiagnosticRing.record("media", "get_export_cache_dir", code)
                            runOnUiThread {
                                try {
                                    result.error(code, "Could not prepare export cache directory.", null)
                                } catch (_: Throwable) {
                                }
                            }
                        }
                    }
                }
                "getUserPhotosDir" -> {
                    val appContext = applicationContext
                    storageExecutor.execute {
                        try {
                            val dir = storageGate.withSharedAccess {
                                val target = File(appContext.filesDir, "user_photos")
                                if (!target.isDirectory && !target.mkdirs() && !target.isDirectory) {
                                    throw IOException("Failed to create user_photos directory")
                                }
                                target
                            }
                            runOnUiThread {
                                try {
                                    result.success(dir.absolutePath)
                                } catch (_: Throwable) {
                                }
                            }
                        } catch (error: Throwable) {
                            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
                            ErrorClassifier.DiagnosticRing.record("media", "get_user_photos_dir", code)
                            runOnUiThread {
                                try {
                                    result.error(code, "Could not prepare user_photos directory.", null)
                                } catch (_: Throwable) {
                                }
                            }
                        }
                    }
                }
                "backfillPhotoGpsBatch" -> {
                    val paths = call.argument<List<*>>("paths")?.mapNotNull { it as? String } ?: emptyList()
                    mediaImport.backfillPhotoGpsBatch(paths, result)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "couple_photo_prototype/haptics").setMethodCallHandler { call, result ->
            if (call.method == "play") {
                hapticEngine.play(call.argument<String>("cue"), window.decorView)
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(messenger, "couple_photo_prototype/system_ux").setMethodCallHandler { call, result ->
            when (call.method) {
                "setPreferredColorMode" -> {
                    val requested = call.argument<String>("mode")
                    result.success(applyPreferredColorMode(requested))
                }
                "setDisplayRefreshMode" -> {
                    val requested = call.argument<String>("mode")
                    displayRefreshPreference = RefreshPreferenceMode.fromWire(requested)
                    val applyResult = applyPreferredHighRefreshRate()
                    result.success(
                        mapOf(
                            "ok" to applyResult.applied,
                            "mode" to displayRefreshPreference.wireName,
                            "appliedRefreshRate" to applyResult.appliedRefreshRate,
                            "reason" to applyResult.reason,
                        ),
                    )
                }
                "consumePendingLaunchIntent" -> {
                    val consumed = consumePendingLaunchIntent()
                    result.success(consumed)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, "couple_photo_prototype/charging_state").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                clearChargingReceiver()
                val listener = object : BroadcastReceiver() {
                    override fun onReceive(context: Context?, intent: Intent?) {
                        val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
                        events?.success(status == BatteryManager.BATTERY_STATUS_CHARGING ||
                            status == BatteryManager.BATTERY_STATUS_FULL)
                    }
                }
                ContextCompat.registerReceiver(
                    this@MainActivity, listener, IntentFilter(Intent.ACTION_BATTERY_CHANGED),
                    ContextCompat.RECEIVER_EXPORTED,
                )
                chargingReceiver = listener
            }

            override fun onCancel(arguments: Any?) {
                clearChargingReceiver()
            }
        })
        EventChannel(messenger, "couple_photo_prototype/launch_intents").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                launchIntentEvents = events
            }
            override fun onCancel(arguments: Any?) {
                launchIntentEvents = null
            }
        })
        MethodChannel(messenger, BackupArchiveController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getPendingImportReview" -> dispatchPendingImportReview(null, result)
                "resolvePendingImportReview" -> dispatchPendingImportReview(
                    call.argument<String>("reviewId").orEmpty(), result,
                )
                else -> backupArchive.onMethodCall(call, result)
            }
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
        vaultController.setOnVaultLockedListener { voiceNote.onVaultLocked() }
        vaultController.register(messenger, flutterEngine.renderer)
        MethodChannel(messenger, VoiceNoteController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
            voiceNote.onMethodCall(call, result)
        }
        EventChannel(messenger, VoiceNoteController.EVENT_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                voiceNote.setEventSink(events)
            }
            override fun onCancel(arguments: Any?) {
                voiceNote.setEventSink(null)
            }
        })
        MethodChannel(messenger, LocalMediaGalleryController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
            localGallery.onMethodCall(call, result)
        }
        MethodChannel(messenger, RitualsWidgetController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
            ritualsWidget.onMethodCall(call, result)
        }
        MethodChannel(messenger, OfflineVisionIndexController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
            offlineVision.onMethodCall(call, result)
        }
        MethodChannel(messenger, WaxEnvelopeController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
            waxEnvelope.onMethodCall(call, result)
        }
        overlayCameraTextureRegistry = flutterEngine.renderer
        if (overlayCameraInitialized) {
            overlayCamera.attachTextureRegistry(flutterEngine.renderer)
        }
        MethodChannel(messenger, OverlayCameraController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
            overlayCamera.onMethodCall(call, result)
        }
        EventChannel(messenger, OverlayCameraController.EVENT_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                overlayCamera.setEventSink(events)
            }
            override fun onCancel(arguments: Any?) {
                overlayCamera.setEventSink(null)
            }
        })
        MethodChannel(messenger, CoupleSyncChannelController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
            coupleSync.onMethodCall(call, result)
        }
        EventChannel(messenger, CoupleSyncChannelController.EVENT_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            private val subscriptionGate = EventChannelSubscriptionGate<EventChannel.EventSink> {
                coupleSyncStreamTokenSeq.incrementAndGet()
            }

            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                val handle = subscriptionGate.onListen(arguments, events)
                if (handle != null) {
                    coupleSync.setEventSink(handle.sink, handle.token)
                }
            }
            override fun onCancel(arguments: Any?) {
                val cancelled = subscriptionGate.onCancel(arguments)
                if (cancelled != null && coupleSyncInitialized) {
                    coupleSync.clearEventSink(cancelled.sink, cancelled.token)
                }
            }
        })
        qrScannerTextureRegistry = flutterEngine.renderer
        if (qrScannerInitialized) {
            qrScanner.attachTextureRegistry(flutterEngine.renderer)
        }
        MethodChannel(messenger, QrScannerController.METHOD_CHANNEL).setMethodCallHandler { call, result ->
            qrScanner.onMethodCall(call, result)
        }
        EventChannel(messenger, QrScannerController.EVENT_CHANNEL).setStreamHandler(object : EventChannel.StreamHandler {
            private var activeSink: EventChannel.EventSink? = null
            private var activeToken: Long = 0L

            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                val token = qrScannerStreamTokenSeq.incrementAndGet()
                activeSink = events
                activeToken = token
                qrScanner.setEventSink(events, token)
            }
            override fun onCancel(arguments: Any?) {
                val sink = activeSink
                val token = activeToken
                activeSink = null
                activeToken = 0L
                if (qrScannerInitialized) {
                    qrScanner.clearEventSink(sink, token)
                }
            }
        })
    }

    private fun wipeAndDeleteFileInPlace(file: File) {
        try {
            if (!file.isFile) return
            val len = file.length()
            if (len > 0L) {
                try {
                    RandomAccessFile(file, "rw").use { raf ->
                        val zeros = ByteArray(4096)
                        var remaining = len
                        raf.seek(0L)
                        while (remaining > 0L) {
                            val chunk = minOf(remaining, zeros.size.toLong()).toInt()
                            raf.write(zeros, 0, chunk)
                            remaining -= chunk.toLong()
                        }
                        try { raf.fd.sync() } catch (_: Throwable) {}
                    }
                } catch (_: Throwable) {
                }
            }
            file.delete()
        } catch (_: Throwable) {
        }
    }

    private val importReview = PendingImportReview()

    private fun dispatchPendingImportReview(reviewId: String?, result: MethodChannel.Result) {
        storageExecutor.execute {
            var response: Any? = if (reviewId == null) null else false
            try {
                storageGate.withExclusiveAccess {
                    VaultSecurityController.runIfGuestUnlocked(applicationContext) {
                        val session = BackupArchiveEngine.pendingReviewSession(filesDir)
                        if (reviewId == null) {
                            response = importReview.issue(session)
                        } else if (!MediaImportController.hasPendingNativeImport() &&
                            importReview.consume(session, reviewId)) {
                            val outcome = BackupArchiveController.resolveUnverifiedCommittedCleanup(
                                filesDir = filesDir,
                                resolution = BackupArchiveEngine.UnverifiedLegacyCleanupResolution.KEEP_ALL_UNVERIFIED,
                                onInvalidateStateWal = {
                                    LibraryStateDb.clearAllForContext(applicationContext)
                                    clearV11SyncArtifactsForRestore(applicationContext, filesDir, cacheDir)
                                },
                                onInvalidateWalCacheOnly = { LibraryStateDb.clearAllForContext(applicationContext) },
                                onVaultReplaced = { VaultSecurityController.markCrossDeviceMigrationPending(applicationContext) },
                            )
                            response = outcome.isCommitted && outcome.completedCleanly
                        }
                    }
                }
            } catch (_: Exception) {
                ErrorClassifier.DiagnosticRing.record("backup", "import_review", ErrorClassifier.CODE_IO_ERROR)
            }
            runOnUiThread { result.success(response) }
        }
    }

    private fun checkStateAccessDuringRestore(fileName: String) {
        if (fileName == "import_report_history.json" || fileName == "import_triage_state.json") {
            RestoreImportWriteGuard.requireNoPendingRestore(filesDir)
        } else if (BackupArchiveController.hasPendingRestoreTransaction(filesDir)) {
            val phase = BackupArchiveController.inspectPendingRestorePhase(filesDir)
            if (phase != BackupArchiveEngine.TX_PHASE_COMMITTED && phase != BackupArchiveEngine.TX_PHASE_ROLLED_BACK) {
                throw RestoreImportPendingException()
            }
        }
    }

    private fun clearV11SyncArtifactsForRestore(appContext: Context, appFilesDir: File, appCacheDir: File) {
        if (coupleSyncInitialized) {
            try { coupleSync.clearAllForRestore(clearCredentials = true) } catch (_: Throwable) {}
            return
        }
        try { appContext.deleteDatabase(LibraryRelationalSpec.DB_NAME) } catch (_: Throwable) {}
        try { ThumbPyramidCache.clearAllInDir(appCacheDir) } catch (_: Throwable) {}
        val snapshotName = CoupleSyncChannelSpec.COUPLE_SPACE_SNAPSHOT_FILE_NAME
        try { File(appFilesDir, snapshotName).delete() } catch (_: Throwable) {}
        try { File(appFilesDir, "$snapshotName.bak").delete() } catch (_: Throwable) {}
        try { File(appFilesDir, "$snapshotName.tmp").delete() } catch (_: Throwable) {}
        try {
            appFilesDir.listFiles()?.forEach { candidate ->
                if (candidate.isFile &&
                    candidate.name.startsWith("$snapshotName.") &&
                    candidate.name.endsWith(".tmp")
                ) {
                    try { candidate.delete() } catch (_: Throwable) {}
                }
            }
        } catch (_: Throwable) {
        }
        try { File(appFilesDir, CoupleSyncChannelSpec.SYNC_BLOBS_DIR_NAME).deleteRecursively() } catch (_: Throwable) {}
        try { appContext.getSharedPreferences("withyou_couple_space_keys_v1", Context.MODE_PRIVATE).edit().clear().commit() } catch (_: Throwable) {}
        try { appContext.getSharedPreferences("withyou_unbound_tombstones_v1", Context.MODE_PRIVATE).edit().clear().commit() } catch (_: Throwable) {}
        try { appContext.getSharedPreferences("withyou_webdav_secure_prefs", Context.MODE_PRIVATE).edit().clear().commit() } catch (_: Throwable) {}
        try { appContext.getSharedPreferences("withyou_cloud_session_secure_v1", Context.MODE_PRIVATE).edit().clear().commit() } catch (_: Throwable) {}
        try { appContext.getSharedPreferences("withyou_device_revocation_markers_v1", Context.MODE_PRIVATE).edit().clear().commit() } catch (_: Throwable) {}
        try {
            val ks = KeyStore.getInstance("AndroidKeyStore")
            ks.load(null)
            for (alias in listOf(
                "withyou_couple_master_wrap_v1",
                "withyou_couple_tombstone_wrap_v1",
                "withyou_cloud_session_wrap_v1",
                "withyou_webdav_cred_key_v1",
            )) {
                try {
                    if (ks.containsAlias(alias)) {
                        ks.deleteEntry(alias)
                    }
                } catch (_: Throwable) {
                }
            }
        } catch (_: Throwable) {
        }
        val seedBaseNames = listOf(
            ".withyou_space_key_seed.bin",
            ".withyou_tombstone_seed.bin",
            ".withyou_cloud_session_seed.bin",
            ".withyou_webdav_seed.bin",
        )
        for (seedBase in seedBaseNames) {
            wipeAndDeleteFileInPlace(File(appFilesDir, seedBase))
            wipeAndDeleteFileInPlace(File(appFilesDir, "$seedBase.bak"))
            wipeAndDeleteFileInPlace(File(appFilesDir, "$seedBase.tmp"))
        }
        try {
            appFilesDir.listFiles()?.forEach { candidate ->
                if (!candidate.isFile) return@forEach
                val matchesSeedTmpOrBak = seedBaseNames.any { seedBase ->
                    candidate.name.startsWith("$seedBase.") &&
                        (candidate.name.endsWith(".bak") || candidate.name.endsWith(".tmp"))
                }
                if (matchesSeedTmpOrBak) {
                    wipeAndDeleteFileInPlace(candidate)
                }
            }
        } catch (_: Throwable) {
        }
    }

    private fun dispatchEnterStorageFreeze(call: MethodCall, result: MethodChannel.Result, returnMap: Boolean) {
        val wantMap = returnMap || (call.argument<Boolean>("returnLease") == true)
        if (activityDestroyed) {
            try {
                result.success(if (wantMap) mapOf("ok" to false) else false)
            } catch (_: Throwable) {
            }
            return
        }
        freezeExecutor.execute {
            var leaseId: String? = null
            if (!activityDestroyed) {
                leaseId = try {
                    storageGate.enterExclusiveFreezeLease(ownerId = activityInstanceId)
                } catch (_: Exception) {
                    null
                }
                if (leaseId != null && (activityDestroyed || MediaImportController.hasPendingNativeImport())) {
                    try {
                        storageGate.exitExclusiveFreeze(leaseId)
                    } catch (_: Throwable) {
                    }
                    leaseId = null
                }
            }
            runOnUiThread {
                val finalLeaseId = if (activityDestroyed || MediaImportController.hasPendingNativeImport()) {
                    if (leaseId != null) {
                        try {
                            storageGate.exitExclusiveFreeze(leaseId)
                        } catch (_: Throwable) {
                        }
                    }
                    null
                } else {
                    leaseId
                }
                try {
                    if (wantMap) {
                        if (finalLeaseId != null) {
                            result.success(mapOf("ok" to true, "leaseId" to finalLeaseId))
                        } else {
                            result.success(mapOf("ok" to false))
                        }
                    } else {
                        result.success(finalLeaseId != null)
                    }
                } catch (_: Throwable) {
                }
            }
        }
    }

    private fun dispatchExitStorageFreeze(call: MethodCall, result: MethodChannel.Result) {
        val leaseId = call.argument<String>("leaseId")
        freezeExecutor.execute {
            try {
                storageGate.exitExclusiveFreeze(leaseId)
            } catch (_: Exception) {
            }
            runOnUiThread { result.success(true) }
        }
    }

    private fun dispatchStorageHealthAudit(call: MethodCall, result: MethodChannel.Result) {
        val referencedPhotos = call.argument<List<*>>("referencedPhotoNames")
            ?.mapNotNull { it as? String }
            ?.toSet()
        val referencedAudio = call.argument<List<*>>("referencedAudioNames")
            ?.mapNotNull { it as? String }
            ?.toSet()
        val activePaths = call.argument<List<*>>("activePaths")
            ?.mapNotNull { it as? String }
            ?.toSet()
        val dryRun = call.argument<Boolean>("dryRun") ?: false
        mediaImport.runStorageHealthAudit(
            referencedPhotoNames = referencedPhotos,
            referencedAudioNames = referencedAudio,
            activePaths = activePaths,
            dryRun = dryRun,
            result = result,
        )
    }

    /**
     * 原子单次写盘状态文件：先写 `.tmp` 并 `fd.sync()`，若原主文件首尾健康则直接 `Os.rename(file, backup)`，
     * 再 `Os.rename(tmp, file)`（仅 1 次数据写入与 1 次 fsync，零双倍拷贝损耗）。
     * 返回 `null` 表示成功，非空为归一化错误码。
     */
    private fun writeStateAtomic(fileName: String, content: String): String? {
        val file = File(filesDir, fileName)
        val backup = File(filesDir, "$fileName.bak")
        val temporary = File(filesDir, "$fileName.tmp")
        val staleWalFlag = LibraryStateWalSpec.staleWalFlagFile(filesDir, fileName)
        var movedOldToBackup = false
        var committedPrimary = false
        return try {
            storageGate.withSharedAccess {
                checkStateAccessDuringRestore(fileName)
                val payload = content.toByteArray(Charsets.UTF_8)
                if (filesDir.usableSpace < payload.size.toLong()) {
                    throw java.io.IOException("ENOSPC: snapshot staging")
                }
                temporary.outputStream().use { stream ->
                    stream.write(payload)
                    stream.flush()
                    stream.fd.sync()
                }
                if (file.isFile && looksLikeHealthyJsonObjectFile(file)) {
                    try {
                        Os.rename(file.absolutePath, backup.absolutePath)
                        movedOldToBackup = true
                    } catch (_: Exception) {
                        movedOldToBackup = false
                    }
                }
                Os.rename(temporary.absolutePath, file.absolutePath)
                committedPrimary = true
                if (fileName == "memories_state.json") {
                    try {
                        val deltaFile = File(filesDir, "memories_state.delta.ndjson")
                        if (deltaFile.exists()) deltaFile.delete()
                    } catch (_: Throwable) {}
                }
                // 主文件原子替换已是权威提交边界：WAL 镜像同步失败不得谎报整次写入失败，
                // 同时删除旧 WAL 行或落盘持久失效标记，严防重启后旧 WAL 覆盖新主文件。
                val walUpdatedAt = maxOf(System.currentTimeMillis(), file.lastModified())
                val walOk = try {
                    libraryStateDb.upsertDocument(fileName, content, walUpdatedAt).ok
                } catch (walError: Throwable) {
                    ErrorClassifier.DiagnosticRing.record(
                        "storage_wal",
                        "sync_after_commit",
                        ErrorClassifier.classify(walError, ErrorClassifier.CODE_IO_ERROR),
                    )
                    false
                }
                if (walOk) {
                    try { if (staleWalFlag.exists()) staleWalFlag.delete() } catch (_: Throwable) {}
                } else {
                    val deletedOldWal = try {
                        libraryStateDb.deleteDocument(fileName)
                    } catch (_: Throwable) {
                        false
                    }
                    if (!deletedOldWal) {
                        try { staleWalFlag.writeText(walUpdatedAt.toString()) } catch (_: Throwable) {}
                    } else {
                        try { if (staleWalFlag.exists()) staleWalFlag.delete() } catch (_: Throwable) {}
                    }
                }
                lastStorageError = null
            }
            null
        } catch (error: Throwable) {
            if (!committedPrimary && movedOldToBackup && !file.exists() && backup.isFile) {
                try {
                    Os.rename(backup.absolutePath, file.absolutePath)
                } catch (_: Throwable) {
                }
            }
            if (error !is RestoreImportPendingException) temporary.delete()
            if (committedPrimary) {
                // 主文件已提交，保底标记 WAL 过期并返回成功，绝不谎报写入失败。
                try { staleWalFlag.writeText(System.currentTimeMillis().toString()) } catch (_: Throwable) {}
                lastStorageError = null
                return null
            }
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            lastStorageError = code
            ErrorClassifier.DiagnosticRing.record("storage", "write", code)
            code
        }
    }

    /** B-12：向 `memories_state.delta.ndjson` 追加单行轻量增量 WAL 记录并 fsync，避免高频点赞触发全量重写大 JSON。 */
    private fun appendMemoryDeltaLine(entryJson: String): String? {
        val deltaFile = File(filesDir, "memories_state.delta.ndjson")
        return try {
            storageGate.withSharedAccess {
                checkStateAccessDuringRestore("memories_state.json")
                java.io.FileOutputStream(deltaFile, true).use { stream ->
                    stream.write((entryJson + "\n").toByteArray(Charsets.UTF_8))
                    stream.flush()
                    stream.fd.sync()
                }
            }
            null
        } catch (error: Throwable) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("storage", "append_delta", code)
            code
        }
    }

    /** B-12：读取尚未合并进 Checkpoint 的 `memories_state.delta.ndjson` 增量行列表。 */
    private fun readMemoryDeltaLines(): List<String>? {
        val deltaFile = File(filesDir, "memories_state.delta.ndjson")
        return try {
            storageGate.withSharedAccess {
                if (!deltaFile.isFile || deltaFile.length() <= 0L) {
                    emptyList()
                } else {
                    deltaFile.readLines(Charsets.UTF_8)
                        .map { it.trim() }
                        .filter { it.isNotEmpty() }
                }
            }
        } catch (error: Throwable) {
            val code = ErrorClassifier.classify(error, ErrorClassifier.CODE_IO_ERROR)
            ErrorClassifier.DiagnosticRing.record("storage", "read_delta", code)
            null
        }
    }

    /** O(1) 快速检查已有主文件首尾非空字节是否为 `{` 与 `}`，避免写盘前把大 JSON 全量读入内存。 */
    private fun looksLikeHealthyJsonObjectFile(file: File): Boolean {
        val len = file.length()
        if (len < 2L) return false
        return try {
            RandomAccessFile(file, "r").use { raf ->
                val headLen = minOf(len, 64L).toInt()
                val head = ByteArray(headLen)
                raf.seek(0L)
                raf.readFully(head)
                val firstNonWs = head.firstOrNull { !it.toInt().toChar().isWhitespace() }?.toInt()?.toChar()
                if (firstNonWs != '{') return false

                val tailLen = minOf(len, 64L).toInt()
                val tail = ByteArray(tailLen)
                raf.seek(len - tailLen.toLong())
                raf.readFully(tail)
                val lastNonWs = tail.lastOrNull { !it.toInt().toChar().isWhitespace() }?.toInt()?.toChar()
                lastNonWs == '}'
            }
        } catch (_: Exception) {
            false
        }
    }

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

    private fun readStateWithBackup(file: File, backup: File): LibraryStateWalSpec.DiskStateReadOutcome =
        LibraryStateWalSpec.evaluateDiskStateWithBackup(file, backup, ::isValidJsonObject)

    private fun sanitizeStorageFileName(raw: String?): String? = validateStorageFileName(raw)

    /**
     * SQLite WAL 透明镜像读 + 原子 JSON 回退：
     * - 优先命中 SHA-256 校验完整的 WAL 镜像（零大文件全量读盘）；
     * - 若磁盘 JSON 被外部/整库恢复更新、或 WAL 缺失/受损，自动降级调用 [readStateWithBackup] 并将健康文档回灌 WAL。
     */
    private fun readStateWithWalAndBackup(
        fileName: String,
        file: File,
        backup: File,
    ): LibraryStateWalSpec.DiskStateReadOutcome {
        val staleWalFlag = LibraryStateWalSpec.staleWalFlagFile(filesDir, fileName)
        checkStateAccessDuringRestore(fileName)
        val walStaleFlagged = staleWalFlag.isFile
        val walDoc = if (walStaleFlagged) null else libraryStateDb.readDocument(fileName)
        if (LibraryStateWalSpec.canUseWalFastPath(walDoc, file, walStaleFlagged = walStaleFlagged)) {
            libraryStateDb.recordWalHit()
            return LibraryStateWalSpec.DiskStateReadOutcome(
                content = walDoc!!.content,
                exists = true,
                hasError = false,
                errorCode = null,
                recoveredFromBackup = false,
            )
        }

        // readStateWithBackup 内部已对有效主文件或备份执行过一次 isValidJsonObject 校验，此处不再重复解析 JSON。
        val diskOutcome = readStateWithBackup(file, backup)
        val diskValid = !diskOutcome.hasError &&
            diskOutcome.errorCode == null &&
            diskOutcome.content != null
        val decision = LibraryStateWalSpec.selectPreferredContent(
            walContent = walDoc?.content,
            walSha256 = walDoc?.sha256,
            walUpdatedAtMs = walDoc?.updatedAtMs ?: 0L,
            jsonContent = diskOutcome.content,
            jsonValid = diskValid,
            jsonLastModifiedMs = if (diskOutcome.recoveredFromBackup) backup.lastModified() else file.lastModified(),
            recoveredFromBackup = diskOutcome.recoveredFromBackup,
            jsonFileExists = file.exists() || backup.exists(),
            walStaleFlagged = walStaleFlagged,
        )

        return when (decision.source) {
            LibraryStateWalSpec.ReadSource.SQLITE_WAL -> {
                libraryStateDb.recordWalHit()
                LibraryStateWalSpec.DiskStateReadOutcome(
                    content = decision.content,
                    exists = true,
                    hasError = false,
                    errorCode = null,
                    recoveredFromBackup = false,
                )
            }
            LibraryStateWalSpec.ReadSource.JSON_PRIMARY -> {
                libraryStateDb.recordJsonFallback()
                val healthyContent = decision.content
                if (decision.needsWalBackfill && healthyContent != null) {
                    val stamp = if (file.isFile && file.lastModified() > 0L) {
                        file.lastModified()
                    } else {
                        System.currentTimeMillis()
                    }
                    val backfilled = try {
                        libraryStateDb.upsertDocument(fileName, healthyContent, stamp).ok
                    } catch (_: Throwable) {
                        false
                    }
                    if (backfilled && staleWalFlag.exists()) {
                        try { staleWalFlag.delete() } catch (_: Throwable) {}
                    }
                }
                diskOutcome
            }
            else -> {
                libraryStateDb.recordJsonFallback()
                diskOutcome
            }
        }
    }

    private fun captureLaunchIntent(intent: Intent?, dispatchLive: Boolean): Boolean {
        val payload = LaunchIntentParser.extract(intent) ?: return false
        if (dispatchLive) {
            val sink = launchIntentEvents
            if (sink != null) {
                if (payload["type"] == LaunchIntentRules.TYPE_WIDGET_DEEPLINK) {
                    ritualsWidget.clearPendingDeepLink()
                    intent?.removeExtra(BaseWithYouAppWidgetProvider.EXTRA_DEEPLINK)
                    intent?.removeExtra(BaseWithYouAppWidgetProvider.EXTRA_TAB)
                    intent?.removeExtra(BaseWithYouAppWidgetProvider.EXTRA_ALBUM_ID)
                    intent?.removeExtra(BaseWithYouAppWidgetProvider.EXTRA_PHOTO_ID)
                }
                pendingLaunchIntent = null
                runOnUiThread {
                    try {
                        launchIntentEvents?.success(payload)
                    } catch (_: Throwable) {
                        pendingLaunchIntent = payload
                    }
                }
                return true
            }
        }
        pendingLaunchIntent = payload
        return false
    }

    private fun consumePendingLaunchIntent(): Map<String, Any?>? {
        val consumed = pendingLaunchIntent
        pendingLaunchIntent = null
        if (consumed?.get("type") == LaunchIntentRules.TYPE_WIDGET_DEEPLINK) {
            ritualsWidget.clearPendingDeepLink()
        }
        return consumed
    }

    private fun clearPendingWidgetDeepLink() {
        val current = pendingLaunchIntent
        if (current?.get("type") == LaunchIntentRules.TYPE_WIDGET_DEEPLINK) {
            pendingLaunchIntent = null
        }
    }

    private fun applyPreferredColorMode(rawMode: String?): Map<String, Any> {
        val requested = LaunchIntentRules.normalizeColorMode(rawMode)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            currentColorMode = LaunchIntentRules.COLOR_MODE_DEFAULT
            return mapOf(
                "ok" to true,
                "mode" to currentColorMode,
                "supported" to false,
            )
        }
        return try {
            val cfg = resources.configuration
            val supportsWide = cfg.isScreenWideColorGamut
            val supportsHdr = cfg.isScreenHdr
            var supported = true
            val appliedMode: String
            val androidMode: Int = when (requested) {
                LaunchIntentRules.COLOR_MODE_HDR -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && supportsHdr) {
                        appliedMode = LaunchIntentRules.COLOR_MODE_HDR
                        ActivityInfo.COLOR_MODE_HDR
                    } else if (supportsWide) {
                        appliedMode = LaunchIntentRules.COLOR_MODE_WIDE
                        ActivityInfo.COLOR_MODE_WIDE_COLOR_GAMUT
                    } else {
                        supported = false
                        appliedMode = LaunchIntentRules.COLOR_MODE_DEFAULT
                        ActivityInfo.COLOR_MODE_DEFAULT
                    }
                }
                LaunchIntentRules.COLOR_MODE_WIDE -> {
                    if (supportsWide) {
                        appliedMode = LaunchIntentRules.COLOR_MODE_WIDE
                        ActivityInfo.COLOR_MODE_WIDE_COLOR_GAMUT
                    } else {
                        supported = false
                        appliedMode = LaunchIntentRules.COLOR_MODE_DEFAULT
                        ActivityInfo.COLOR_MODE_DEFAULT
                    }
                }
                else -> {
                    appliedMode = LaunchIntentRules.COLOR_MODE_DEFAULT
                    ActivityInfo.COLOR_MODE_DEFAULT
                }
            }
            window.colorMode = androidMode
            currentColorMode = appliedMode
            mapOf(
                "ok" to true,
                "mode" to appliedMode,
                "supported" to supported,
            )
        } catch (_: Throwable) {
            currentColorMode = LaunchIntentRules.COLOR_MODE_DEFAULT
            mapOf(
                "ok" to false,
                "mode" to currentColorMode,
                "supported" to false,
            )
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val dispatchedLive = captureLaunchIntent(intent, dispatchLive = true)
        if (!dispatchedLive && (ritualsWidgetInitialized || hasWidgetDeepLinkIntent(intent))) {
            ritualsWidget.setOnDeepLinkConsumedListener { clearPendingWidgetDeepLink() }
            ritualsWidget.captureDeepLinkFromIntent(intent)
        }
        LaunchIntentParser.clearConsumedExtras(intent)
        if (waxEnvelopeInitialized || isPotentialWaxEnvelopeIntent(intent)) {
            waxEnvelope.captureEnvelopeIntent(intent)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (localGalleryInitialized && localGallery.onRequestPermissionsResult(requestCode, permissions, grantResults)) return
        if (ritualsWidgetInitialized && ritualsWidget.onRequestPermissionsResult(requestCode, permissions, grantResults)) return
        if (overlayCameraInitialized && overlayCamera.onRequestPermissionsResult(requestCode, permissions, grantResults)) return
        if (qrScannerInitialized && qrScanner.onRequestPermissionsResult(requestCode, permissions, grantResults)) return
        if (voiceNoteInitialized && voiceNote.onRequestPermissionsResult(requestCode, permissions, grantResults)) return
        if (postcardExportInitialized) {
            postcardExport.onRequestPermissionsResult(requestCode, grantResults)
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        if (mediaImportInitialized) {
            mediaImport.save(outState)
        }
        super.onSaveInstanceState(outState)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (!(mediaImportInitialized && mediaImport.onActivityResult(requestCode, resultCode, data)) &&
            !(backupArchiveInitialized && backupArchive.onActivityResult(requestCode, resultCode, data)) &&
            !(waxEnvelopeInitialized && waxEnvelope.onActivityResult(requestCode, resultCode, data)) &&
            !(qrScannerInitialized && qrScanner.onActivityResult(requestCode, resultCode, data))
        ) {
            if (audioImportInitialized) {
                audioImport.onActivityResult(requestCode, resultCode, data)
            }
        }
    }

    private fun duration(value: Number?, default: Long): Long = (value?.toLong() ?: default).coerceIn(0, 10000)

    private fun registerTilt() {
        if (!resumed || tiltEvents == null || tiltListener != null) return
        val manager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return
        val sensor = manager.getDefaultSensor(Sensor.TYPE_GRAVITY) ?: manager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
        var x = 0.0
        var y = 0.0
        var z = 1.0
        var lastX = 0.0
        var lastY = 0.0
        var lastZ = 1.0
        var lastTime = 0L
        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                val rawX = (-event.values[0] / 5.5).coerceIn(-1.0, 1.0)
                val rawY = ((event.values[1] - 4.5) / 5.5).coerceIn(-1.0, 1.0)
                val rawZ = if (event.values.size >= 3) {
                    (event.values[2] / 9.81).coerceIn(-1.0, 1.0)
                } else {
                    1.0
                }
                val now = SystemClock.elapsedRealtime()
                val first = lastTime == 0L
                x = if (first) rawX else x * 0.84 + rawX * 0.16
                y = if (first) rawY else y * 0.84 + rawY * 0.16
                z = if (first) rawZ else z * 0.84 + rawZ * 0.16
                if (first || (now - lastTime >= 33 &&
                        (abs(x - lastX) > 0.018 || abs(y - lastY) > 0.018 || abs(z - lastZ) > 0.03))
                ) {
                    lastX = x
                    lastY = y
                    lastZ = z
                    lastTime = now
                    tiltEvents?.success(listOf(x, y, z))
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
        val pool = SoundPool.Builder().setMaxStreams(6).setAudioAttributes(
            AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
        ).build()
        pool.setOnLoadCompleteListener { _, sampleId, status ->
            if (status == 0) {
                loadedSfxIds.add(sampleId)
            }
        }
        soundPool = pool
        val sfxAssets = linkedMapOf(
            "shutter" to "assets/audio/sfx_shutter.ogg",
            "sparkle" to "assets/audio/sfx_sparkle.ogg",
            "glass_tap" to "assets/audio/sfx_glass_tap.ogg",
            "detent_click" to "assets/audio/sfx_detent_click.ogg",
            "paper_flip" to "assets/audio/sfx_paper_flip.ogg",
            "wax_crack" to "assets/audio/sfx_wax_crack.ogg",
            "brass_stamp" to "assets/audio/sfx_brass_stamp.ogg",
        )
        for ((name, path) in sfxAssets) {
            try {
                assets.openFd(assetKey(path)).use { sfxIds[name] = pool.load(it, 1) }
            } catch (_: Exception) {
                // 缺失可选音效资源时安全跳过降级，绝不崩溃
            }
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

    override fun onStart() {
        if (coupleSyncInitialized) {
            coupleSync.onHostForegrounded()
        }
        super.onStart()
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        requestViewportSync()
        applyPreferredHighRefreshRate()
        registerTilt()
        updatePlayback()
        if (mediaImportInitialized) mediaImport.onHostResumed()
        if (audioImportInitialized) audioImport.onHostResumed()
        if (backupArchiveInitialized) backupArchive.onHostResumed()
        if (waxEnvelopeInitialized) {
            waxEnvelope.onHostResumed()
        }
        if (postcardExportInitialized) {
            postcardExport.onHostResumed()
        }
        if (vaultControllerInitialized) vaultController.onAppResumed()
        if (offlineVisionInitialized) offlineVision.onHostResumed()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && resumed) {
            if (mediaImportInitialized) mediaImport.onHostWindowFocusGained()
            if (audioImportInitialized) audioImport.onHostWindowFocusGained()
            if (backupArchiveInitialized) backupArchive.onHostWindowFocusGained()
            if (waxEnvelopeInitialized) {
                waxEnvelope.onHostWindowFocusGained()
            }
            if (postcardExportInitialized) {
                postcardExport.onHostWindowFocusGained()
            }
        } else if (!hasFocus) {
            if (mediaImportInitialized) mediaImport.onHostPaused()
            if (audioImportInitialized) audioImport.onHostPaused()
            if (backupArchiveInitialized) backupArchive.onHostPaused()
            if (waxEnvelopeInitialized) {
                waxEnvelope.onHostPaused()
            }
            if (postcardExportInitialized) {
                postcardExport.onHostPaused()
            }
        }
    }

    override fun onPause() {
        resumed = false
        unregisterTilt()
        interruptPlayback()
        motionPlayer?.pauseActive()
        if (voiceNoteInitialized) voiceNote.onHostPause()
        if (vaultControllerInitialized) vaultController.onAppPaused()
        if (overlayCameraInitialized) overlayCamera.onHostPaused()
        if (qrScannerInitialized) {
            qrScanner.onHostPaused()
        }
        if (offlineVisionInitialized) offlineVision.onHostPaused()
        if (mediaImportInitialized) mediaImport.onHostPaused()
        if (audioImportInitialized) audioImport.onHostPaused()
        if (backupArchiveInitialized) backupArchive.onHostPaused()
        if (waxEnvelopeInitialized) {
            waxEnvelope.onHostPaused()
        }
        if (postcardExportInitialized) {
            postcardExport.onHostPaused()
        }
        super.onPause()
    }
    override fun onStop() {
        // 仅在真正进入后台（onStop）时锁定并清零暗室内存 DEK，防止弹出 BiometricPrompt/通知栏触发 onPause 误取消认证
        if (vaultControllerInitialized) vaultController.onAppBackgrounded()
        if (voiceNoteInitialized) voiceNote.onVaultLocked()
        if (waxEnvelopeInitialized) {
            try { waxEnvelope.onAppBackgrounded() } catch (_: Throwable) {}
        }
        if (coupleSyncInitialized) {
            try { coupleSync.onHostBackgrounded() } catch (_: Throwable) {}
        }
        val appCacheDir = applicationContext.cacheDir
        storageExecutor.execute {
            try {
                BackupArchiveController.purgeDecryptedStagingFiles(appCacheDir)
            } catch (_: Exception) {
            }
        }
        super.onStop()
    }
    private fun clearChargingReceiver() {
        val listener = chargingReceiver ?: return
        chargingReceiver = null
        try { unregisterReceiver(listener) } catch (_: IllegalArgumentException) { }
    }

    override fun onDestroy() {
        clearChargingReceiver()
        activityDestroyed = true
        try { storageGate.releaseAllForOwner(activityInstanceId) } catch (_: Throwable) {}
        if (mediaImportInitialized) mediaImport.dispose()
        if (localGalleryInitialized) localGallery.dispose()
        if (ritualsWidgetInitialized) ritualsWidget.dispose()
        if (overlayCameraInitialized) overlayCamera.dispose()
        overlayCameraTextureRegistry = null
        if (offlineVisionInitialized) offlineVision.dispose()
        if (audioImportInitialized) audioImport.dispose()
        if (postcardExportInitialized) {
            postcardExport.dispose()
        }
        if (backupArchiveInitialized) backupArchive.dispose()
        if (waxEnvelopeInitialized) {
            waxEnvelope.dispose()
        }
        if (voiceNoteInitialized) voiceNote.dispose()
        if (vaultControllerInitialized) vaultController.dispose()
        motionPlayer?.disposeAll()
        motionPlayer = null
        launchIntentEvents = null
        soundEvents = null
        tiltEvents = null
        if (coupleSyncInitialized) {
            try { coupleSync.dispose() } catch (_: Throwable) {}
        }
        if (qrScannerInitialized) {
            try { qrScanner.dispose() } catch (_: Throwable) {}
        }
        qrScannerTextureRegistry = null
        if (libraryStateDbInitialized) {
            val stateDbToClose = libraryStateDb
            storageExecutor.execute {
                try { stateDbToClose.close() } catch (_: Throwable) {}
            }
        }
        unregisterTilt()
        releasePlayer()
        soundPool?.release()
        soundPool = null
        sfxIds.clear()
        loadedSfxIds.clear()
        super.onDestroy()
    }
}
